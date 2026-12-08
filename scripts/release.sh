#!/bin/zsh
# Builds a release of Tidy, signs it with a Developer ID, has Apple notarize it, and writes
# dist/Tidy-<version>.dmg and dist/Tidy-<version>.zip, ready to attach to a GitHub Release.
# It never touches ~/Applications/Tidy.app.
#
# usage: scripts/release.sh            build, sign, notarize, staple
#        scripts/release.sh --check    only check the setup (signing identity, notary profile, tools)
#
# env (required):
#   TIDY_VERSION          e.g. 1.0.0
#   TIDY_DEVELOPER_ID     the signing identity, e.g. "Developer ID Application: Your Name (TEAMID1234)"
#                         (list yours with: security find-identity -p codesigning -v)
#   TIDY_NOTARY_PROFILE   a notarytool keychain profile, made once with:
#                         xcrun notarytool store-credentials <profile> --apple-id <you@example.com> --team-id <TEAMID1234>
# env (optional):
#   TIDY_REPO             GitHub owner/repo the release is published to (default benlouisx/tidy); the
#                         update feed points at https://github.com/<repo>/releases/download/v<version>/Tidy-<version>.zip
#   TIDY_APPCAST          the update feed to add this release to (default ../tidy-site/appcast.xml)
#
# Updates (Sparkle): the zip is signed with Tidy's update key (private half in the login keychain,
# account "here.tidy.mac"; public half in scripts/sparkle-public-key.txt) and added to the appcast.
# Publish the GitHub release with the tag v<version> BEFORE deploying the site, so the feed never
# points at a download that isn't there yet.
#
# Upload both files to the release. A download link of the form
#   https://github.com/<owner>/<repo>/releases/latest/download/Tidy.dmg
# always serves the newest release, so the script also writes copies named Tidy.dmg and Tidy.zip.
set -euo pipefail
cd "$(dirname "$0")/.."

ROOT="$PWD"
SCRATCH="$HOME/Library/Caches/tidy-mac-build"
SPARKLE_BIN="$SCRATCH/artifacts/sparkle/Sparkle/bin"
SPARKLE_ACCOUNT="here.tidy.mac"
REPO="${TIDY_REPO:-benlouisx/tidy}"
APPCAST="${TIDY_APPCAST:-$ROOT/../tidy-site/appcast.xml}"
DIST="$ROOT/dist"
ENTITLEMENTS="$ROOT/scripts/Tidy.entitlements"
CHECK_ONLY=0
[[ "${1:-}" == "--check" ]] && CHECK_ONLY=1

fail() { print -u2 "release: $1"; exit 1; }
step() { print "\n== $1"; }

step "Checking the setup"
problems=0
for tool in swift codesign xcrun hdiutil ditto; do
  command -v $tool >/dev/null || { print "  missing tool: $tool"; problems=1; }
done
xcrun --find notarytool >/dev/null 2>&1 || { print "  notarytool not found (install Xcode or its command line tools)"; problems=1; }
xcrun --find stapler >/dev/null 2>&1 || { print "  stapler not found"; problems=1; }
[[ -n "${TIDY_VERSION:-}" ]] || { print "  TIDY_VERSION is not set"; problems=1; }
if [[ -z "${TIDY_DEVELOPER_ID:-}" ]]; then
  print "  TIDY_DEVELOPER_ID is not set"; problems=1
elif ! security find-identity -p codesigning -v | grep -qF "\"$TIDY_DEVELOPER_ID\""; then
  print "  signing identity not in the keychain: $TIDY_DEVELOPER_ID"; problems=1
fi
if [[ -z "${TIDY_NOTARY_PROFILE:-}" ]]; then
  print "  TIDY_NOTARY_PROFILE is not set"; problems=1
elif ! xcrun notarytool history --keychain-profile "$TIDY_NOTARY_PROFILE" >/dev/null 2>&1; then
  print "  notary profile not usable: $TIDY_NOTARY_PROFILE"; problems=1
fi
[[ -x "$SPARKLE_BIN/sign_update" ]] || swift package resolve --scratch-path "$SCRATCH" >/dev/null 2>&1 || true
if [[ ! -x "$SPARKLE_BIN/sign_update" ]]; then
  print "  Sparkle's tools not found (swift package resolve --scratch-path $SCRATCH)"; problems=1
elif [[ ! -f "$ROOT/scripts/sparkle-public-key.txt" ]]; then
  print "  no update key yet: $SPARKLE_BIN/generate_keys --account $SPARKLE_ACCOUNT, then save the public key it prints to scripts/sparkle-public-key.txt"; problems=1
elif [[ "$("$SPARKLE_BIN/generate_keys" --account "$SPARKLE_ACCOUNT" -p 2>/dev/null | tr -d '[:space:]')" != "$(tr -d '[:space:]' < "$ROOT/scripts/sparkle-public-key.txt")" ]]; then
  print "  the update key in the keychain (account $SPARKLE_ACCOUNT) doesn't match scripts/sparkle-public-key.txt"; problems=1
fi
[[ -f "$APPCAST" ]] || { print "  update feed not found: $APPCAST (make one with scripts/appcast.py --appcast <path> --init)"; problems=1; }
# the release must be exactly the published source: no uncommitted changes
if git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 && [[ -n "$(git -C "$ROOT" status --porcelain)" ]]; then
  print "  uncommitted changes in $ROOT: commit them first, so the release matches the source on GitHub"; problems=1
fi
(( problems )) && fail "setup incomplete, see above"
print "  ready: Tidy $TIDY_VERSION, signed as \"$TIDY_DEVELOPER_ID\", notarized with profile $TIDY_NOTARY_PROFILE"
(( CHECK_ONLY )) && exit 0

step "Building"
TIDY_VERSION="$TIDY_VERSION" TIDY_STAGE_ONLY=1 "$ROOT/scripts/build-app.sh" release
APP_STAGE="$SCRATCH/Tidy.app"
[[ -d "$APP_STAGE" ]] || fail "no app at $APP_STAGE"

WORK="$SCRATCH/release-$TIDY_VERSION"
rm -rf "$WORK"; mkdir -p "$WORK" "$DIST"
APP="$WORK/Tidy.app"
ditto "$APP_STAGE" "$APP"

step "Signing the app (hardened runtime)"
# Sparkle's helpers, then Sparkle, then the app: inside out, each with the hardened runtime
devsign() { codesign --force --options runtime --timestamp --sign "$TIDY_DEVELOPER_ID" "$@"; }
SPK="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
devsign "$SPK/XPCServices/Installer.xpc"
devsign --preserve-metadata=entitlements "$SPK/XPCServices/Downloader.xpc"
devsign "$SPK/Autoupdate"
devsign "$SPK/Updater.app"
devsign "$APP/Contents/Frameworks/Sparkle.framework"
codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$TIDY_DEVELOPER_ID" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
# a release never carries the development checks
if nm "$APP/Contents/MacOS/Tidy" 2>/dev/null | grep -q DevChecks; then print "  development code found in the release build"; exit 1; fi
# and runs on both kinds of Mac
ARCHS="$(lipo -archs "$APP/Contents/MacOS/Tidy")"
[[ "$ARCHS" == *arm64* && "$ARCHS" == *x86_64* ]] || fail "not a universal build ($ARCHS)"

step "Notarizing the app"
ditto -c -k --keepParent "$APP" "$WORK/Tidy-notarize.zip"
xcrun notarytool submit "$WORK/Tidy-notarize.zip" --keychain-profile "$TIDY_NOTARY_PROFILE" --wait
xcrun stapler staple "$APP"

step "Packing the zip"
ZIP="$DIST/Tidy-$TIDY_VERSION.zip"
rm -f "$ZIP"; ditto -c -k --keepParent "$APP" "$ZIP"

step "Making, signing and notarizing the disk image"
DMG="$DIST/Tidy-$TIDY_VERSION.dmg"
DMG_SRC="$WORK/dmg"
mkdir -p "$DMG_SRC"; ditto "$APP" "$DMG_SRC/Tidy.app"; ln -s /Applications "$DMG_SRC/Applications"
rm -f "$DMG"
hdiutil create -volname "Tidy" -srcfolder "$DMG_SRC" -ov -format UDZO "$DMG" >/dev/null
codesign --force --timestamp --sign "$TIDY_DEVELOPER_ID" "$DMG"
xcrun notarytool submit "$DMG" --keychain-profile "$TIDY_NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG"

step "Checking Gatekeeper accepts both"
spctl --assess --type execute --verbose=2 "$APP"
spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"

step "Signing the update and adding it to the feed"
SIGNATURE="$("$SPARKLE_BIN/sign_update" --account "$SPARKLE_ACCOUNT" "$ZIP")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$APP/Contents/Info.plist")"
python3 -I "$ROOT/scripts/appcast.py" --appcast "$APPCAST" --version "$TIDY_VERSION" --build "$BUILD" \
  --url "https://github.com/$REPO/releases/download/v$TIDY_VERSION/Tidy-$TIDY_VERSION.zip" --signature "$SIGNATURE"

cp -f "$DMG" "$DIST/Tidy.dmg"; cp -f "$ZIP" "$DIST/Tidy.zip"
( cd "$DIST" && shasum -a 256 "Tidy-$TIDY_VERSION.dmg" "Tidy-$TIDY_VERSION.zip" > "Tidy-$TIDY_VERSION.sha256" )

step "Done"
print "  $DMG"
print "  $ZIP"
print "  $DIST/Tidy-$TIDY_VERSION.sha256"
print "  plus Tidy.dmg and Tidy.zip for the releases/latest/download link"
print "  update feed: $APPCAST now lists Tidy $TIDY_VERSION"
print "  next: publish the GitHub release v$TIDY_VERSION with these files, THEN deploy the site"
