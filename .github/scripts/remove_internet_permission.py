#!/usr/bin/env python3
"""Remove INTERNET permission declarations without rewriting the Manifest."""

from __future__ import annotations

import argparse
import pathlib
import sys
import xml.parsers.expat

ANDROID_NS = "http://schemas.android.com/apk/res/android"
TARGET_PERMISSION = "android.permission.INTERNET"


def permission_ranges(data: bytes) -> list[tuple[int, int]]:
    parser = xml.parsers.expat.ParserCreate(namespace_separator="}")
    stack: list[tuple[str, int, bool]] = []
    ranges: list[tuple[int, int]] = []

    def local_name(name: str) -> str:
        return name.rsplit("}", 1)[-1]

    def start_element(name: str, attrs: dict[str, str]) -> None:
        is_target = (
            local_name(name) in {"uses-permission", "uses-permission-sdk-23"}
            and attrs.get(f"{ANDROID_NS}}}name") == TARGET_PERMISSION
        )
        stack.append((name, parser.CurrentByteIndex, is_target))

    def end_element(name: str) -> None:
        if not stack:
            raise ValueError("Malformed XML element stack")
        opened_name, start, is_target = stack.pop()
        if opened_name != name:
            raise ValueError("Mismatched XML element")
        if not is_target:
            return

        end = parser.CurrentByteIndex
        if data[end:end + 2] == b"</":
            closing_end = data.find(b">", end)
            if closing_end < 0:
                raise ValueError("Malformed closing tag")
            end = closing_end + 1
        elif data[max(start, end - 2):end] == b"/>":
            pass
        else:
            # Expat reports the position immediately after a self-closing tag.
            closing_end = data.find(b">", start)
            if closing_end < 0:
                raise ValueError("Malformed permission element")
            end = closing_end + 1

        ranges.append((start, end))

    parser.StartElementHandler = start_element
    parser.EndElementHandler = end_element
    parser.Parse(data, True)
    return sorted(ranges)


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
        ranges = permission_ranges(original)
    except (xml.parsers.expat.ExpatError, ValueError) as exc:
        print(f"ERROR: Invalid AndroidManifest.xml: {exc}", file=sys.stderr)
        return 1

    if args.verify:
        if ranges:
            print(
                f"ERROR: {len(ranges)} INTERNET permission declaration(s) remain.",
                file=sys.stderr,
            )
            return 1
        print("Verified: INTERNET permission is absent.")
        return 0

    if not ranges:
        print("No INTERNET permission declaration found; already patched.")
        return 0

    updated = original
    for start, end in reversed(ranges):
        # Consume only the declaration and its trailing horizontal whitespace;
        # retain line endings and all unrelated XML bytes.
        while end < len(updated) and updated[end:end + 1] in (b" ", b"\t"):
            end += 1
        updated = updated[:start] + updated[end:]

    # Validate the edited XML and ensure no matching permission remains.
    try:
        remaining = permission_ranges(updated)
    except (xml.parsers.expat.ExpatError, ValueError) as exc:
        print(f"ERROR: Patched Manifest is invalid: {exc}", file=sys.stderr)
        return 1
    if remaining:
        print("ERROR: INTERNET permission removal was incomplete.", file=sys.stderr)
        return 1

    args.manifest.write_bytes(updated)
    print(f"Removed {len(ranges)} INTERNET permission declaration(s).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
