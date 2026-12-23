#!/usr/bin/env python3
"""Add a Manifest Merger rule that strips INTERNET from the final app Manifest."""

from __future__ import annotations

import argparse
import pathlib
import sys
import xml.parsers.expat

ANDROID_NS = "http://schemas.android.com/apk/res/android"
TOOLS_NS = "http://schemas.android.com/tools"
TARGET_PERMISSION = "android.permission.INTERNET"
REMOVE_RULE = "remove"


def inspect_manifest(data: bytes) -> tuple[list[tuple[int, int]], list[tuple[int, int]], bool]:
    """Return removable permission ranges, existing remove-rule ranges, and tools namespace."""
    parser = xml.parsers.expat.ParserCreate(namespace_separator="}")
    stack: list[tuple[str, int, str]] = []
    permissions: list[tuple[int, int]] = []
    remove_rules: list[tuple[int, int]] = []
    has_tools_namespace = False

    def local_name(name: str) -> str:
        return name.rsplit("}", 1)[-1]

    def start_namespace_decl(prefix: str | None, uri: str) -> None:
        nonlocal has_tools_namespace
        if prefix == "tools" and uri == TOOLS_NS:
            has_tools_namespace = True

    def start_element(name: str, attrs: dict[str, str]) -> None:
        is_permission = (
            local_name(name) in {"uses-permission", "uses-permission-sdk-23"}
            and attrs.get(f"{ANDROID_NS}}}name") == TARGET_PERMISSION
        )
        rule = attrs.get(f"{TOOLS_NS}}}node", "")
        kind = "remove-rule" if is_permission and rule == REMOVE_RULE else (
            "permission" if is_permission else ""
        )
        stack.append((name, parser.CurrentByteIndex, kind))

    def end_element(name: str) -> None:
        if not stack:
            raise ValueError("Malformed XML element stack")
        opened_name, start, kind = stack.pop()
        if opened_name != name:
            raise ValueError("Mismatched XML element")
        if not kind:
            return

        end = parser.CurrentByteIndex
        if data[end:end + 2] == b"</":
            closing_end = data.find(b">", end)
            if closing_end < 0:
                raise ValueError("Malformed closing tag")
            end = closing_end + 1
        elif data[max(start, end - 2):end] != b"/>":
            closing_end = data.find(b">", start)
            if closing_end < 0:
                raise ValueError("Malformed permission element")
            end = closing_end + 1

        (remove_rules if kind == "remove-rule" else permissions).append((start, end))

    parser.StartNamespaceDeclHandler = start_namespace_decl
    parser.StartElementHandler = start_element
    parser.EndElementHandler = end_element
    parser.Parse(data, True)
    return sorted(permissions), sorted(remove_rules), has_tools_namespace


def add_remove_rule(data: bytes) -> bytes:
    permissions, rules, has_tools_namespace = inspect_manifest(data)
    if not has_tools_namespace:
        raise ValueError('Manifest must declare xmlns:tools="http://schemas.android.com/tools"')

    updated = data
    # Remove explicit app-level declarations; the tools rule below blocks lower-priority
    # library manifests from reintroducing the permission during manifest merging.
    for start, end in reversed(permissions):
        while end < len(updated) and updated[end:end + 1] in (b" ", b"\\t"):
            end += 1
        updated = updated[:start] + updated[end:]

    _, rules, _ = inspect_manifest(updated)
    if len(rules) > 1:
        for start, end in reversed(rules[1:]):
            while end < len(updated) and updated[end:end + 1] in (b" ", b"\\t"):
                end += 1
            updated = updated[:start] + updated[end:]

    if not rules:
        # Insert immediately before </manifest>, after all existing top-level declarations.
        closing = updated.rfind(b"</manifest>")
        if closing < 0:
            raise ValueError("Manifest closing tag not found")
        newline = b"\\r\\n" if b"\\r\\n" in updated else b"\\n"
        rule = (
            b'    <uses-permission android:name="android.permission.INTERNET" '
            b'tools:node="remove" />'
            + newline
            + newline
        )
        updated = updated[:closing] + rule + updated[closing:]

    # Parse the result and ensure exactly one remove directive remains.
    permissions, rules, _ = inspect_manifest(updated)
    if permissions or len(rules) != 1:
        raise ValueError("Failed to establish a single INTERNET removal rule")
    return updated


def main() -> int:
    cli = argparse.ArgumentParser()
    cli.add_argument("manifest", type=pathlib.Path)
    cli.add_argument("--verify", action="store_true")
    args = cli.parse_args()

    if not args.manifest.is_file():
        print(f"ERROR: Manifest not found: {args.manifest}", file=sys.stderr)
        return 1

    original = args.manifest.read_bytes()
    try:
        permissions, rules, has_tools_namespace = inspect_manifest(original)
    except (xml.parsers.expat.ExpatError, ValueError) as exc:
        print(f"ERROR: Invalid AndroidManifest.xml: {exc}", file=sys.stderr)
        return 1

    if args.verify:
        if permissions or len(rules) != 1 or not has_tools_namespace:
            print(
                "ERROR: Expected exactly one tools:node=\"remove\" rule for INTERNET "
                "and no explicit INTERNET permission declaration.",
                file=sys.stderr,
            )
            return 1
        print("Verified: INTERNET is blocked from the merged Manifest.")
        return 0

    try:
        updated = add_remove_rule(original)
        # A second pass proves the patch is idempotent.
        if add_remove_rule(updated) != updated:
            raise ValueError("Patch is not idempotent")
    except (xml.parsers.expat.ExpatError, ValueError) as exc:
        print(f"ERROR: Could not patch AndroidManifest.xml: {exc}", file=sys.stderr)
        return 1

    if updated != original:
        args.manifest.write_bytes(updated)
        print("Added Manifest Merger removal rule for INTERNET.")
    else:
        print("Manifest Merger removal rule already present; no change.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
