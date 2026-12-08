#!/bin/zsh
# Builds Tidy.app and installs it to ~/Applications. The build folder lives in ~/Library/Caches, outside
# iCloud Desktop sync, which adds file data that breaks code signing.
# usage: scripts/build-app.sh [debug|release]
# env:   TIDY_VERSION         version string (default 0.1.0)
#        TIDY_STAGE_ONLY=1    build the bundle in the cache folder and stop: no signing, no install, and no
#                             test hooks (scripts/release.sh uses this). Always universal (Apple silicon + Intel).
#        TIDY_UNIVERSAL=1     a universal local build too, to try the Intel half under Rosetta
#        TIDY_SIGN_IDENTITY, TIDY_SIGN_KEYCHAIN, TIDY_SIGN_PASSWORD_FILE   optional local signing identity (see below)
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
SCRATCH="$HOME/Library/Caches/tidy-mac-build"
APP="$HOME/Applications/Tidy.app"
VERSION="${TIDY_VERSION:-0.1.0}"
# Updates (Sparkle): the public half of the update-signing key. The private half stays in the login
# keychain (account "here.tidy.mac") and signs each release in scripts/release.sh. Until this file
# exists the app is built without an update feed, so it never checks.
SPARKLE_KEY_FILE="scripts/sparkle-public-key.txt"
SPARKLE_KEY=""
[[ -f "$SPARKLE_KEY_FILE" ]] && SPARKLE_KEY="$(tr -d '[:space:]' < "$SPARKLE_KEY_FILE")"
UPDATE_KEYS=""
if [[ -n "$SPARKLE_KEY" ]]; then
  UPDATE_KEYS="<key>SUFeedURL</key><string>https://tidy.here/appcast.xml</string>
  <key>SUPublicEDKey</key><string>${SPARKLE_KEY}</string>"
fi

if [[ ! -f Resources/AppIcon.icns ]]; then
  ICONSET="$SCRATCH/AppIcon.iconset"
  rm -rf "$ICONSET"
  swift scripts/make-icon.swift "$ICONSET"
  iconutil -c icns "$ICONSET" -o Resources/AppIcon.icns
fi

# Local builds get the test and demo hooks (launch flags, TIDY_* variables; Sources/Tidy/App/Dev.swift).
# The release build (TIDY_STAGE_ONLY, from scripts/release.sh) leaves them out.
DEV_FLAGS=(-Xswiftc -DTIDY_DEV)
[[ -n "${TIDY_STAGE_ONLY:-}" ]] && DEV_FLAGS=()
# Releases run on Apple silicon and Intel Macs, macOS 14 and later (LSMinimumSystemVersion below).
ARCH_FLAGS=()
[[ -n "${TIDY_STAGE_ONLY:-}${TIDY_UNIVERSAL:-}" ]] && ARCH_FLAGS=(--arch arm64 --arch x86_64)
swift build -c "$CONFIG" --scratch-path "$SCRATCH" --product Tidy "${DEV_FLAGS[@]}" "${ARCH_FLAGS[@]}"
BIN="$(swift build -c "$CONFIG" --scratch-path "$SCRATCH" --show-bin-path "${DEV_FLAGS[@]}" "${ARCH_FLAGS[@]}")/Tidy"

STAGE="$SCRATCH/Tidy.app"
rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp "$BIN" "$STAGE/Contents/MacOS/Tidy"
cp Resources/AppIcon.icns "$STAGE/Contents/Resources/AppIcon.icns"
# Sparkle goes in Contents/Frameworks, and the app looks for it there
mkdir -p "$STAGE/Contents/Frameworks"
ditto "$(dirname "$BIN")/Sparkle.framework" "$STAGE/Contents/Frameworks/Sparkle.framework"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$STAGE/Contents/MacOS/Tidy"
cat > "$STAGE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>here.tidy.mac</string>
  <key>CFBundleName</key><string>Tidy</string>
  <key>CFBundleDisplayName</key><string>Tidy</string>
  <key>CFBundleExecutable</key><string>Tidy</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSAppleEventsUsageDescription</key><string>Tidy closes duplicate Finder windows and arranges the rest.</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>© 2026 Ben Louis</string>
  ${UPDATE_KEYS}
  <key>SUEnableAutomaticChecks</key><false/>
  <key>SUEnableSystemProfiling</key><false/>
</dict>
</plist>
PLIST

xattr -cr "$STAGE"
if [[ -n "${TIDY_STAGE_ONLY:-}" ]]; then
  echo "Staged $STAGE (unsigned)"
  exit 0
fi
# For development, sign with a local self-signed identity in its own keychain when one exists, so every
# build has the same designated requirement and macOS remembers folder access and Accessibility across
# rebuilds. Without it, fall back to ad-hoc signing (macOS then asks again after each build).
SIGN_ID="${TIDY_SIGN_IDENTITY:-Tidy Local Signing}"
SIGN_KC="${TIDY_SIGN_KEYCHAIN:-$HOME/Library/Keychains/tidy-signing.keychain-db}"
SIGN_PW="${TIDY_SIGN_PASSWORD_FILE:-$HOME/Library/Application Support/Tidy Dev Signing/keychain-password}"
if [[ -f "$SIGN_KC" && -f "$SIGN_PW" ]]; then
  security unlock-keychain -p "$(cat "$SIGN_PW")" "$SIGN_KC"
  sign() { codesign --force --keychain "$SIGN_KC" --sign "$SIGN_ID" --timestamp=none "$@"; }
else
  sign() { codesign --force --sign - --timestamp=none "$@"; }
fi
# Sparkle's helpers first, then the framework, then the app (inside out, as codesign wants)
SPK="$STAGE/Contents/Frameworks/Sparkle.framework/Versions/B"
sign "$SPK/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$SPK/XPCServices/Downloader.xpc"
sign "$SPK/Autoupdate"
sign "$SPK/Updater.app"
sign "$STAGE/Contents/Frameworks/Sparkle.framework"
sign "$STAGE"
mkdir -p "$HOME/Applications"
rm -rf "$APP"
ditto "$STAGE" "$APP"
codesign --verify --verbose=1 "$APP"
echo "Installed $APP"
