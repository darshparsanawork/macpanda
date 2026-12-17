#!/usr/bin/env bash
# MacPanda installer.
#
# One line, no developer tools needed (downloads the latest release):
#   curl -fsSL https://raw.githubusercontent.com/darshparsanawork/macpanda/main/install.sh | bash
#
# From a clone (builds from source with Apple's free Command Line Tools):
#   ./install.sh                build + install to /Applications + launch
#   ./install.sh --bundle-only  only build build/MacPanda.app
#   ./install.sh --release      install the latest GitHub release even inside a clone
#
#   SIGN_IDENTITY="…"  sign with your own certificate      CLIPSHOT_ADHOC / MACPANDA_ADHOC=1 → ad-hoc
set -euo pipefail

APP="MacPanda"
BUNDLE_ID="com.macpanda.app"
REPO="darshparsanawork/macpanda"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || pwd)"
MODE="source"
[[ -f "$SCRIPT_DIR/Package.swift" ]] || MODE="release"
BUNDLE_ONLY=0
for a in "$@"; do
  case "$a" in
    --bundle-only) BUNDLE_ONLY=1 ;;
    --release) MODE="release" ;;
  esac
done

bold=$'\033[1m'; dim=$'\033[2m'; green=$'\033[32m'; red=$'\033[31m'; yellow=$'\033[33m'; reset=$'\033[0m'
step() { printf "%s▸%s %s\n" "$bold" "$reset" "$*"; }
ok()   { printf "  %s✓%s %s\n" "$green" "$reset" "$*"; }
warn() { printf "  %s!%s %s\n" "$yellow" "$reset" "$*"; }
die()  { printf "%s✗ %s%s\n" "$red" "$*" "$reset" >&2; exit 1; }

printf "\n%s  🐼 %s installer%s\n\n" "$bold" "$APP" "$reset"

# 1. Preflight ----------------------------------------------------------------
step "Checking your Mac"
[[ "$(uname -s)" == "Darwin" ]] || die "MacPanda is a macOS app — run this on a Mac."
OS_VER="$(sw_vers -productVersion)"; OS_MAJOR="${OS_VER%%.*}"
(( OS_MAJOR >= 14 )) || die "macOS 14 Sonoma or newer is required (you have $OS_VER)."
ok "macOS $OS_VER on $(uname -m)"

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
APP_SRC=""

if [[ "$MODE" == "release" ]]; then
  # 2a. Download the latest release ------------------------------------------
  step "Downloading the latest release"
  URL="https://github.com/$REPO/releases/latest/download/$APP.zip"
  curl -fL --progress-bar "$URL" -o "$WORK/$APP.zip" || die "Download failed ($URL)."
  ditto -x -k "$WORK/$APP.zip" "$WORK/unzipped" || die "The download is damaged."
  APP_SRC="$WORK/unzipped/$APP.app"
  [[ -d "$APP_SRC" ]] || die "Release archive doesn't contain $APP.app."
  ok "$(defaults read "$APP_SRC/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null || echo latest) downloaded"
else
  # 2b. Build from source ------------------------------------------------------
  if ! xcrun --find swift >/dev/null 2>&1; then
    warn "Apple's Command Line Tools are not installed."
    xcode-select --install >/dev/null 2>&1 || true
    die "A system dialog has opened to install them (free, ~5 min). Re-run ./install.sh when it finishes — or install the ready-made release with: curl -fsSL https://raw.githubusercontent.com/$REPO/main/install.sh | bash"
  fi
  ok "Swift $(swift --version 2>/dev/null | head -1 | sed -E 's/.*Swift version ([0-9.]+).*/\1/')"
  ROOT="$SCRIPT_DIR"
  BUILD_DIR="$ROOT/build"
  step "Building (release${MACPANDA_UNIVERSAL:+, universal})"
  cd "$ROOT"
  START=$(date +%s)
  mkdir -p "$BUILD_DIR"
  LOG="$BUILD_DIR/build.log"
  ARCH_FLAGS=()
  [[ "${MACPANDA_UNIVERSAL:-0}" == "1" ]] && ARCH_FLAGS=(--arch arm64 --arch x86_64)   # needs full Xcode
  if ! { swift build -c release --product "$APP" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} \
         && swift build -c release --product macpanda-battery-helper ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} \
         && swift build -c release --product macpanda-statusline ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} \
         && swift build -c release --product macpanda-finder ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}; } >"$LOG" 2>&1; then
    grep -E "error:" "$LOG" | head -20 >&2 || tail -30 "$LOG" >&2
    die "Build failed — full log: build/build.log"
  fi
  BIN_DIR="$(swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)"
  ok "Compiled in $(( $(date +%s) - START ))s"

  step "Assembling $APP.app"
  APP_SRC="$BUILD_DIR/$APP.app"
  rm -rf "$APP_SRC"
  mkdir -p "$APP_SRC/Contents/MacOS" "$APP_SRC/Contents/Resources"
  cp "$BIN_DIR/$APP" "$APP_SRC/Contents/MacOS/$APP"
  # Optional battery helper: shipped inside the app, installed as a LaunchDaemon only on request.
  mkdir -p "$APP_SRC/Contents/Library/LaunchServices"
  cp "$BIN_DIR/macpanda-battery-helper" "$APP_SRC/Contents/Library/LaunchServices/macpanda-battery-helper"
  strip -x "$APP_SRC/Contents/Library/LaunchServices/macpanda-battery-helper" 2>/dev/null || true
  cp "$ROOT/Resources/Info.plist" "$APP_SRC/Contents/Info.plist"
  # The Claude Code status-line bridge. (The login agent is written by MacPanda itself on first launch.)
  cp "$BIN_DIR/macpanda-statusline" "$APP_SRC/Contents/MacOS/macpanda-statusline"
  strip -x "$APP_SRC/Contents/MacOS/macpanda-statusline" 2>/dev/null || true
  # Finder extension: the "MacPanda ▸" item in Finder's right-click menu.
  APPEX="$APP_SRC/Contents/PlugIns/MacPandaFinder.appex"
  mkdir -p "$APPEX/Contents/MacOS"
  cp "$BIN_DIR/macpanda-finder" "$APPEX/Contents/MacOS/macpanda-finder"
  strip -x "$APPEX/Contents/MacOS/macpanda-finder" 2>/dev/null || true
  cp "$ROOT/Resources/FinderExtension/Info.plist" "$APPEX/Contents/Info.plist"
  cp "$ROOT/Resources/AppIcon.icns" "$APP_SRC/Contents/Resources/AppIcon.icns"
  if [[ -n "${MACPANDA_VERSION:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${MACPANDA_VERSION#v}" "$APP_SRC/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${MACPANDA_VERSION#v}" "$APPEX/Contents/Info.plist"
  fi
  strip -x "$APP_SRC/Contents/MacOS/$APP" 2>/dev/null || true

  # Signing: a stable identity keeps the Screen Recording permission across updates.
  KC="$HOME/Library/Keychains/macpanda-signing.keychain-db"
  KC_ARGS=()
  if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    IDENTITY="$SIGN_IDENTITY"
  elif [[ "${MACPANDA_ADHOC:-${CLIPSHOT_ADHOC:-0}}" == "1" ]]; then
    IDENTITY="-"
  else
    bash "$ROOT/scripts/create-signing-cert.sh" >/dev/null || die "Couldn't create the local signing identity (set MACPANDA_ADHOC=1 to skip)."
    security unlock-keychain -p macpanda-local "$KC" >/dev/null 2>&1 || true
    IDENTITY="MacPanda Signing"
    KC_ARGS=(--keychain "$KC")
  fi
  # Nested code first (the helpers), then the bundle.
  codesign --force --sign "$IDENTITY" ${KC_ARGS[@]+"${KC_ARGS[@]}"} --identifier "com.macpanda.statusline" --timestamp=none \
    "$APP_SRC/Contents/MacOS/macpanda-statusline" >/dev/null 2>&1 || die "Code signing the status-line bridge failed."
  codesign --force --sign "$IDENTITY" ${KC_ARGS[@]+"${KC_ARGS[@]}"} --identifier "com.macpanda.battery-helper" --timestamp=none \
    "$APP_SRC/Contents/Library/LaunchServices/macpanda-battery-helper" >/dev/null 2>&1 || die "Code signing the battery helper failed."
  codesign --force --sign "$IDENTITY" ${KC_ARGS[@]+"${KC_ARGS[@]}"} --identifier "com.macpanda.app.finder" --timestamp=none \
    --entitlements "$ROOT/Resources/FinderExtension/entitlements.plist" "$APPEX" >/dev/null 2>&1 || die "Code signing the Finder extension failed."
  codesign --force --sign "$IDENTITY" ${KC_ARGS[@]+"${KC_ARGS[@]}"} --identifier "$BUNDLE_ID" --timestamp=none "$APP_SRC" >/dev/null 2>&1 \
    || die "Code signing failed (identity: $IDENTITY)."
  if [[ "$IDENTITY" == "-" ]]; then ok "Signed (ad-hoc)"; else ok "Signed with: $IDENTITY"; fi
  ok "$(du -sh "$APP_SRC" | cut -f1) app bundle at build/$APP.app"
  if (( BUNDLE_ONLY )); then printf "\n%sDone.%s\n" "$green" "$reset"; exit 0; fi
fi

# 3. Install --------------------------------------------------------------------
step "Installing"
DEST="/Applications"
[[ -w "$DEST" ]] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; }

# Retire the old "Clipshot" build if it's here (MacPanda replaces it).
if [[ -d "/Applications/Clipshot.app" || -d "$HOME/Applications/Clipshot.app" ]]; then
  osascript -e 'quit app "Clipshot"' >/dev/null 2>&1 || true; sleep 0.5; pkill -x Clipshot 2>/dev/null || true
  rm -rf "/Applications/Clipshot.app" "$HOME/Applications/Clipshot.app"
  tccutil reset ScreenCapture com.clipshot.app >/dev/null 2>&1 || true
  ok "Replaced the old Clipshot app"
fi

if pgrep -x "$APP" >/dev/null 2>&1; then
  # Unload the login agent first so launchd doesn't restart the old copy while it's being replaced.
  launchctl bootout "gui/$(id -u)/com.macpanda.agent" >/dev/null 2>&1 || true
  osascript -e "quit app \"$APP\"" >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x "$APP" >/dev/null || break; sleep 0.2; done
  pkill -x "$APP" 2>/dev/null || true
fi
OLD_REQ="$(codesign -dr - "$DEST/$APP.app" 2>/dev/null | grep designated || true)"
rm -rf "$DEST/$APP.app"
ditto "$APP_SRC" "$DEST/$APP.app"
xattr -dr com.apple.quarantine "$DEST/$APP.app" 2>/dev/null || true
NEW_REQ="$(codesign -dr - "$DEST/$APP.app" 2>/dev/null | grep designated || true)"
if [[ -n "$OLD_REQ" && "$OLD_REQ" != "$NEW_REQ" ]]; then
  # Signature identity changed: the old Screen Recording grant no longer matches — clear it so macOS asks cleanly.
  tccutil reset ScreenCapture "$BUNDLE_ID" >/dev/null 2>&1 || true
  warn "Signature changed: re-enable Screen Recording for $APP when asked."
fi

# Spotlight (⌘Space → MacPanda) and Finder's right-click menu, right away.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST/$APP.app" >/dev/null 2>&1 || true
mdimport "$DEST/$APP.app" >/dev/null 2>&1 || true
# The Finder extension (MacPanda ▸ in the right-click menu): register and switch it on.
APPEX_DEST="$DEST/$APP.app/Contents/PlugIns/MacPandaFinder.appex"
pluginkit -a "$APPEX_DEST" >/dev/null 2>&1 || true
pluginkit -e use -i com.macpanda.app.finder >/dev/null 2>&1 || true
# Older versions added three Services; there's one now ("MacPanda…"), shown only where the extension isn't.
for svc in "Convert to PNG with MacPanda - quickPNG" "Compress with MacPanda - quickCompress" "Convert & Split with MacPanda - openFileTools"; do
  defaults write pbs NSServicesStatus -dict-add "$BUNDLE_ID - $svc" '{ "enabled_context_menu" = 0; "enabled_services_menu" = 0; }' >/dev/null 2>&1 || true
done
/System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true
ok "Installed to $DEST/$APP.app (Spotlight + Finder menu registered)"

# 4. Launch -----------------------------------------------------------------------
step "Launching"
open "$DEST/$APP.app"
ok "$APP is running in your menu bar (🐼)"

cat <<EOF

  ${bold}Next:${reset}
   1. Allow ${bold}Screen Recording${reset} when asked, then pick ${bold}Relaunch${reset}.
   2. ${bold}⌘⇧3${reset} area · ${bold}⌘⇧4${reset} full screen · ${bold}⌘⇧2${reset} copy text · ${bold}⌘⇧1${reset} pick color
      (the Dashboard offers to take ⌘⇧3/⌘⇧4 over from macOS's screenshot tool).
   3. In Finder: right-click files → ${bold}Convert & Split with MacPanda${reset}.
   4. Everything else: menu-bar 🐼 → Open Dashboard, or ⌘Space → "MacPanda".

  ${dim}Uninstall: curl -fsSL https://raw.githubusercontent.com/$REPO/main/uninstall.sh | bash${reset}

EOF
