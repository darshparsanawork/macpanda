#!/usr/bin/env bash
# Removes MacPanda, its preferences and permission entry, and gives ⌘⇧3/⌘⇧4/⌘⇧5 back to macOS.
set -euo pipefail
APP="MacPanda"; BUNDLE_ID="com.macpanda.app"

launchctl bootout "gui/$(id -u)/com.macpanda.agent" >/dev/null 2>&1 || true
rm -f "$HOME/Library/LaunchAgents/com.macpanda.agent.plist"
osascript -e "quit app \"$APP\"" >/dev/null 2>&1 || true
sleep 0.5
pkill -x "$APP" 2>/dev/null || true

for d in "/Applications" "$HOME/Applications"; do
  [[ -d "$d/$APP.app" ]] && rm -rf "$d/$APP.app" && echo "✓ Removed $d/$APP.app"
done

# Battery Helper (only present if you set a limit below 80%): stop it (it restores normal
# charging as it exits) and remove it. Needs your admin password.
if [[ -f /Library/LaunchDaemons/com.macpanda.battery-helper.plist ]]; then
  echo "Removing the Battery Helper (macOS will ask for your password)…"
  sudo launchctl bootout system/com.macpanda.battery-helper 2>/dev/null || true
  sudo /Library/PrivilegedHelperTools/com.macpanda.battery-helper --restore >/dev/null 2>&1 || true
  sudo rm -f /Library/LaunchDaemons/com.macpanda.battery-helper.plist /Library/PrivilegedHelperTools/com.macpanda.battery-helper \
    "/Library/Application Support/MacPanda/battery-helper.json"
  echo "✓ Battery Helper removed, normal charging restored"
fi
rm -rf /Users/Shared/MacPanda 2>/dev/null || true

# Claude Code status lines: put back what was there before MacPanda's AI Usage bridge.
for dir in "$HOME/.claude" "$HOME"/.claude-*; do
  s="$dir/settings.json"
  [[ -f "$s" ]] && grep -q macpanda-statusline "$s" 2>/dev/null || continue
  if [[ -s "$dir/.macpanda-statusline-chain" ]]; then
    plutil -replace statusLine.command -string "$(cat "$dir/.macpanda-statusline-chain")" "$s" 2>/dev/null || true
  else
    plutil -remove statusLine "$s" 2>/dev/null || true
  fi
  rm -f "$dir/.macpanda-statusline-chain"
  echo "✓ Restored Claude Code's status line in $dir"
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
