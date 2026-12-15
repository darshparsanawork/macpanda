#!/usr/bin/env bash
# Removes MacPanda, its preferences and permission entry, and gives ⌘⇧3/⌘⇧4/⌘⇧5 back to macOS.
set -euo pipefail
APP="MacPanda"; BUNDLE_ID="com.macpanda.app"

osascript -e "quit app \"$APP\"" >/dev/null 2>&1 || true
sleep 0.5
pkill -x "$APP" 2>/dev/null || true

for d in "/Applications" "$HOME/Applications"; do
  [[ -d "$d/$APP.app" ]] && rm -rf "$d/$APP.app" && echo "✓ Removed $d/$APP.app"
done

# Restore macOS's own screenshot shortcuts (MacPanda may have taken them over).
for e in "28 51 20 1179648" "29 51 20 1441792" "30 52 21 1179648" "31 52 21 1441792" "184 53 23 1179648"; do
  set -- $e
  defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add "$1" \
    "{enabled = 1; value = { parameters = ($2, $3, $4); type = standard; }; }" 2>/dev/null || true
done
/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings -u 2>/dev/null || true
echo "✓ ⌘⇧3 / ⌘⇧4 / ⌘⇧5 belong to macOS again"

defaults delete "$BUNDLE_ID" >/dev/null 2>&1 && echo "✓ Removed preferences" || true
tccutil reset ScreenCapture "$BUNDLE_ID" >/dev/null 2>&1 && echo "✓ Cleared Screen Recording permission" || true
/System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true
echo "MacPanda uninstalled. Your screenshots and converted files were not touched."
