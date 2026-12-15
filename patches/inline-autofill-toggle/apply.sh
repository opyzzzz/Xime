#!/usr/bin/env bash
set -euo pipefail

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || {
  echo "请在 Xime Git 工作区内执行。" >&2
  exit 1
}
BRANCH="$(git -C "$ROOT" branch --show-current)"
if [[ "$BRANCH" != "main" && "${ALLOW_NON_MAIN:-0}" != "1" ]]; then
  echo "为避免误改功能分支，默认只允许在 main 上应用补丁（当前：$BRANCH）。" >&2
  echo "如需在其他分支测试，可设置 ALLOW_NON_MAIN=1。" >&2
  exit 1
fi
if [[ -n "$(git -C "$ROOT" status --porcelain)" ]]; then
  echo "工作区不干净；请先提交或暂存现有改动。" >&2
  exit 1
fi

python3 - "$ROOT" <<'PY'
from pathlib import Path
import sys

root = Path(sys.argv[1])
files = {
    "prefs": root / "app/src/main/java/com/kingzcheung/xime/settings/SettingsPreferences.kt",
    "ui": root / "app/src/main/java/com/kingzcheung/xime/ui/settings/LayoutDisplaySettingsScreen.kt",
    "service": root / "app/src/main/java/com/kingzcheung/xime/service/XimeInputMethodService.kt",
    "strings_default": root / "app/src/main/res/values/strings.xml",
    "strings_hk": root / "app/src/main/res/values-zh-rHK/strings.xml",
    "strings_mo": root / "app/src/main/res/values-zh-rMO/strings.xml",
}
for path in files.values():
    if not path.is_file():
        raise SystemExit(f"目标文件不存在：{path}")

contents = {key: path.read_text(encoding="utf-8") for key, path in files.items()}
markers = [
    "INLINE_AUTOFILL_TOGGLE:PREF_KEY",
    "INLINE_AUTOFILL_TOGGLE:PREF_ACCESSORS",
    "INLINE_AUTOFILL_TOGGLE:UI_STATE",
    "INLINE_AUTOFILL_TOGGLE:UI_CONTROL",
    "INLINE_AUTOFILL_TOGGLE:SERVICE_GATE",
    "INLINE_AUTOFILL_TOGGLE:STRINGS_DEFAULT",
    "INLINE_AUTOFILL_TOGGLE:STRINGS_HK",
    "INLINE_AUTOFILL_TOGGLE:STRINGS_MO",
]
base_markers = markers[:5]
all_text = "\\n".join(contents.values())
present = [m for m in markers if f"// BEGIN {m}" in all_text]
base_present = [m for m in base_markers if f"// BEGIN {m}" in all_text]
if len(present) == len(markers):
    print("补丁已完整应用，无需重复操作。")
    raise SystemExit(0)
if base_present and len(base_present) != len(base_markers):
    raise SystemExit("检测到不完整的核心补丁标记；为避免破坏文件，已停止。")
legacy_patch = len(base_present) == len(base_markers)

def insert_once(text, anchor, addition, label):
    count = text.count(anchor)
    if count != 1:
        raise SystemExit(f"{label}：定位锚点应恰好出现 1 次，实际 {count} 次；未写入文件。")
    return text.replace(anchor, anchor + addition, 1)

def ensure_resource(text, marker, entries, label):
    begin = f"    <!-- BEGIN {marker} -->"
    end = f"    <!-- END {marker} -->"
    if begin in text or end in text:
        if text.count(begin) != 1 or text.count(end) != 1:
            raise SystemExit(f"{label}：资源标记不完整或重复。")
        return text
    block = "\\n" + begin + "\\n" + entries + "\\n" + end + "\\n"
    return insert_once(text, "</resources>", block, label)

def replace_or_already(text, old, new, label):
    old_count, new_count = text.count(old), text.count(new)
    if old_count == 1 and new_count == 0:
        return text.replace(old, new, 1)
    if old_count == 0 and new_count == 1:
        return text
    raise SystemExit(f"{label}：旧/新文案匹配数量异常（old={old_count}, new={new_count}）。")

if legacy_patch:
    contents["ui"] = replace_or_already(
        contents["ui"],
        'title = tr(R.string.inline_autofill_suggestions_title),',
        'title = tr(R.string.inline_autofill_suggestions_title),',
        "Inline autofill title migration",
    )
    contents["ui"] = replace_or_already(
        contents["ui"],
        'subtitle = tr(R.string.inline_autofill_suggestions_summary),',
        'subtitle = tr(R.string.inline_autofill_suggestions_summary),',
        "Inline autofill summary migration",
    )

contents["strings_default"] = ensure_resource(
    contents["strings_default"],
    "INLINE_AUTOFILL_TOGGLE:STRINGS_DEFAULT",
    '''    <string name="inline_autofill_suggestions_title">内联自动填充建议</string>
    <string name="inline_autofill_suggestions_summary">默认开启，关闭后使用系统自动填充建议</string>''',
    "Simplified Chinese autofill strings",
)
contents["strings_hk"] = ensure_resource(
    contents["strings_hk"],
    "INLINE_AUTOFILL_TOGGLE:STRINGS_HK",
    '''    <string name="inline_autofill_suggestions_title">內嵌自動填入建議</string>
    <string name="inline_autofill_suggestions_summary">預設開啟，關閉後使用系統自動填入建議</string>''',
    "Traditional Chinese (Hong Kong) autofill strings",
)
contents["strings_mo"] = ensure_resource(
    contents["strings_mo"],
    "INLINE_AUTOFILL_TOGGLE:STRINGS_MO",
    '''    <string name="inline_autofill_suggestions_title">內嵌自動填入建議</string>
    <string name="inline_autofill_suggestions_summary">預設開啟，關閉後使用系統自動填入建議</string>''',
    "Traditional Chinese (Macau) autofill strings",
)

contents["prefs"] = insert_once(
    contents["prefs"],
    '    const val KEY_HARDWARE_KEYBOARD_DETECTION_ENABLED = "hardware_keyboard_detection_enabled"\n',
    '''
    // BEGIN INLINE_AUTOFILL_TOGGLE:PREF_KEY
    const val KEY_INLINE_AUTOFILL_SUGGESTIONS_ENABLED = "inline_autofill_suggestions_enabled"
    // END INLINE_AUTOFILL_TOGGLE:PREF_KEY
''',
    "Preferences Key",
)

prefs_anchor = '''    fun setHardwareKeyboardDetectionEnabled(context: Context, enabled: Boolean) {
        getPrefs(context).edit().putBoolean(KEY_HARDWARE_KEYBOARD_DETECTION_ENABLED, enabled).apply()
    }
'''
contents["prefs"] = insert_once(
    contents["prefs"],
    prefs_anchor,
    '''
    // BEGIN INLINE_AUTOFILL_TOGGLE:PREF_ACCESSORS
    fun isInlineAutofillSuggestionsEnabled(context: Context): Boolean =
        getPrefs(context).getBoolean(KEY_INLINE_AUTOFILL_SUGGESTIONS_ENABLED, true)

    fun setInlineAutofillSuggestionsEnabled(context: Context, enabled: Boolean) {
        getPrefs(context).edit()
            .putBoolean(KEY_INLINE_AUTOFILL_SUGGESTIONS_ENABLED, enabled)
            .apply()
    }
    // END INLINE_AUTOFILL_TOGGLE:PREF_ACCESSORS
''',
    "Preferences accessors",
)

ui_state_anchor = '''    var showComments by remember {
        mutableStateOf(SettingsPreferences.showCandidateComments(context))
    }
'''
contents["ui"] = insert_once(
    contents["ui"],
    ui_state_anchor,
    '''
    // BEGIN INLINE_AUTOFILL_TOGGLE:UI_STATE
    var inlineAutofillSuggestionsEnabled by remember {
        mutableStateOf(SettingsPreferences.isInlineAutofillSuggestionsEnabled(context))
    }
    // END INLINE_AUTOFILL_TOGGLE:UI_STATE
''',
    "Settings UI state",
)

# Anchor the toggle to the stable "实体键盘检测" setting, not the trailing market card.
# Upstream v3.6.0-alpha.1 uses SettingsToggleItem; newer main uses SettingCard.
new_ui_anchor = '''            item {
                SettingCard(
                    title = tr(R.string.s_shitijianpanjiance),
                    subtitle = tr(R.string.s_guanbihoubujianceshitijianpan_6aaf1),
                    onClick = {
                        val enabled = !hardwareKeyboardDetection
                        hardwareKeyboardDetection = enabled
                        SettingsPreferences.setHardwareKeyboardDetectionEnabled(context, enabled)
                    },
                    trailing = {
                        SettingSwitch(
                            checked = hardwareKeyboardDetection,
                            onCheckedChange = { enabled ->
                                hardwareKeyboardDetection = enabled
                                SettingsPreferences.setHardwareKeyboardDetectionEnabled(
                                    context, enabled
                                )
                            }
                        )
                    }
                )
            }
'''
old_ui_anchor = '''                    SettingsToggleItem(
                        icon = Icons.TwoTone.Keyboard,
                        title = tr(R.string.s_shitijianpanjiance),
                        subtitle = tr(R.string.s_guanbihoubujianceshitijianpan_6aaf1),
                        checked = hardwareKeyboardDetection,
                        onCheckedChange = { enabled ->
                            hardwareKeyboardDetection = enabled
                            SettingsPreferences.setHardwareKeyboardDetectionEnabled(context, enabled)
                        }
                    )
'''
if contents["ui"].count(new_ui_anchor) == 1:
    contents["ui"] = insert_once(
        contents["ui"],
        new_ui_anchor,
        '''            item {
                // BEGIN INLINE_AUTOFILL_TOGGLE:UI_CONTROL
                SettingCard(
                    title = tr(R.string.inline_autofill_suggestions_title),
                    subtitle = tr(R.string.inline_autofill_suggestions_summary),
                    onClick = {
                        val enabled = !inlineAutofillSuggestionsEnabled
                        inlineAutofillSuggestionsEnabled = enabled
                        SettingsPreferences.setInlineAutofillSuggestionsEnabled(context, enabled)
                    },
                    trailing = {
                        SettingSwitch(
                            checked = inlineAutofillSuggestionsEnabled,
                            onCheckedChange = { enabled ->
                                inlineAutofillSuggestionsEnabled = enabled
                                SettingsPreferences.setInlineAutofillSuggestionsEnabled(context, enabled)
                            }
                        )
                    }
                )
                // END INLINE_AUTOFILL_TOGGLE:UI_CONTROL
            }

''',
        "Settings UI control after 实体键盘检测 (SettingCard)",
    )
elif contents["ui"].count(old_ui_anchor) == 1:
    contents["ui"] = insert_once(
        contents["ui"],
        old_ui_anchor,
        '''                    SectionDivider()
                    // BEGIN INLINE_AUTOFILL_TOGGLE:UI_CONTROL
                    SettingsToggleItem(
                        icon = Icons.TwoTone.Keyboard,
                        title = tr(R.string.inline_autofill_suggestions_title),
                        subtitle = tr(R.string.inline_autofill_suggestions_summary),
                        checked = inlineAutofillSuggestionsEnabled,
                        onCheckedChange = { enabled ->
                            inlineAutofillSuggestionsEnabled = enabled
                            SettingsPreferences.setInlineAutofillSuggestionsEnabled(context, enabled)
                        }
                    )
                    // END INLINE_AUTOFILL_TOGGLE:UI_CONTROL
''',
        "Settings UI control after 实体键盘检测 (SettingsToggleItem)",
    )
else:
    raise SystemExit(
        "Settings UI control：未能唯一识别“实体键盘检测”卡片；"
        f"SettingCard={contents['ui'].count(new_ui_anchor)}, "
        f"SettingsToggleItem={contents['ui'].count(old_ui_anchor)}"
    )

service_anchor = '''        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
        if (inlineSuggestionManager == null) return null
'''
contents["service"] = insert_once(
    contents["service"],
    service_anchor,
    '''        // BEGIN INLINE_AUTOFILL_TOGGLE:SERVICE_GATE
        if (!SettingsPreferences.isInlineAutofillSuggestionsEnabled(this)) return null
        // END INLINE_AUTOFILL_TOGGLE:SERVICE_GATE
''',
    "Inline suggestions service gate",
)

contents["strings_default"] = ensure_resource(
    contents["strings_default"],
    "INLINE_AUTOFILL_TOGGLE:STRINGS_DEFAULT",
    '''    <string name="inline_autofill_suggestions_title">内联自动填充建议</string>
    <string name="inline_autofill_suggestions_summary">默认开启，关闭后使用系统自动填充建议</string>''',
    "Simplified Chinese autofill strings",
)
contents["strings_hk"] = ensure_resource(
    contents["strings_hk"],
    "INLINE_AUTOFILL_TOGGLE:STRINGS_HK",
    '''    <string name="inline_autofill_suggestions_title">內嵌自動填入建議</string>
    <string name="inline_autofill_suggestions_summary">預設開啟，關閉後使用系統自動填入建議</string>''',
    "Traditional Chinese (Hong Kong) autofill strings",
)
contents["strings_mo"] = ensure_resource(
    contents["strings_mo"],
    "INLINE_AUTOFILL_TOGGLE:STRINGS_MO",
    '''    <string name="inline_autofill_suggestions_title">內嵌自動填入建議</string>
    <string name="inline_autofill_suggestions_summary">預設開啟，關閉後使用系統自動填入建議</string>''',
    "Traditional Chinese (Macau) autofill strings",
)

# 所有定位和重复执行检查均通过后才写文件，避免部分应用。
for key, path in files.items():
    path.write_text(contents[key], encoding="utf-8", newline="")

print("补丁已应用：Preferences、设置界面、IME 请求入口。")
print("建议执行：./gradlew assembleDebug")
PY
