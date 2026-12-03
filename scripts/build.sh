#!/bin/bash
# build.sh | Build MailFilter.app + MailKit extension (arm64); supports ad-hoc or Developer ID signing + notarization | 2026-12-01
# Usage: bash scripts/build.sh [--notarize]

START=$(date +%s); echo "started $(date +%H:%M:%S) build.sh $*"
STATUS="ERROR: build.sh stopped early"
fin(){ echo "$STATUS"; echo "finished $(date +%H:%M:%S) (total $(( ($(date +%s)-START)/60 )) min $(( ($(date +%s)-START)%60 )) s)"; }
trap fin EXIT
set -euo pipefail
step(){ STATUS="ERROR: failed at: $1"; echo; echo "==> $1"; }

cd "$(dirname "$0")/.."
VERSION="${VERSION:-1.5.0}"
BUILD="${BUILD:-$(date +%Y%m%d%H%M)}"
BUNDLE_ID="${BUNDLE_ID:-io.github.kfattic.mailfilter}"
TEAM_ID="${TEAM_ID:-}"
SIGNING_IDENTITY="${SIGNING_IDENTITY:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
FEED_URL="${FEED_URL:-https://github.com/kfattic/MailFilter-Public/releases/latest/download/appcast.xml}"
SPARKLE_PUBLIC_KEY="${SPARKLE_PUBLIC_KEY:-}"
APP="dist/MailFilter.app"
EXE="MailFilter"
NOTARIZE=0
[ "${1:-}" = "--notarize" ] && NOTARIZE=1
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

if [ -n "$TEAM_ID" ]; then
  APP_GROUP="${TEAM_ID}.${BUNDLE_ID}"
else
  APP_GROUP="${BUNDLE_ID}"
fi

step "test"
swift test --disable-sandbox 2>&1 | grep -E "Test run|passed|failed|error:" || true
swift test --disable-sandbox >/dev/null 2>&1 || { STATUS="ERROR: tests failed"; exit 1; }

step "build release (arm64-apple-macosx26.0)"
swift build -c release --disable-sandbox --product "$EXE" --triple arm64-apple-macosx26.0 2>&1 | grep -E "error|warning: |Build complete" || true
BIN=".build/arm64-apple-macosx/release/$EXE"
[ -f "$BIN" ] || { STATUS="ERROR: release binary missing at $BIN"; exit 1; }

step "bundle app & MailKit extension"
W=$(mktemp -d -t mfbuild) || exit 1
mkdir -p dist "$W/app/Contents/MacOS" "$W/app/Contents/Resources" "$W/app/Contents/Frameworks"
mkdir -p "$W/app/Contents/PlugIns/MailFilterExtension.appex/Contents/MacOS"
cp "$BIN" "$W/app/Contents/MacOS/$EXE"

EXT_APPEX="$W/app/Contents/PlugIns/MailFilterExtension.appex"
EXT_BIN="$EXT_APPEX/Contents/MacOS/MailFilterExtension"
swiftc -O -swift-version 5 -target arm64-apple-macosx26.0 -parse-as-library \
  -framework Foundation -framework MailKit -framework FoundationModels \
  -Xlinker -e -Xlinker _NSExtensionMain \
  Sources/MailFilterCore/Models.swift \
  Sources/MailFilterCore/PromptBuilder.swift \
  Sources/MailFilterCore/AIClassifier.swift \
  Sources/MailFilterCore/MailKitEvent.swift \
  Sources/MailFilterCore/RFC822Snippet.swift \
  Sources/MailFilterCore/UnsubscribeSupport.swift \
  Sources/MailFilterExtension/MailFilterExtension.swift \
  -o "$EXT_BIN"

cat > "$EXT_APPEX/Contents/Info.plist" <<EXTPLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>MailFilter</string>
  <key>CFBundleDisplayName</key><string>MailFilter</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID.extension</string>
  <key>CFBundleExecutable</key><string>MailFilterExtension</string>
  <key>CFBundlePackageType</key><string>XPC!</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>MailFilterAppGroupID</key><string>$APP_GROUP</string>
  <key>NSExtension</key>
  <dict>
    <key>NSExtensionPointIdentifier</key><string>com.apple.email.extension</string>
    <key>NSExtensionPrincipalClass</key><string>MailFilterExtension</string>
    <key>NSExtensionAttributes</key>
    <dict>
      <key>MEExtensionCapabilities</key>
      <array>
        <string>MEMessageActionHandler</string>
      </array>
    </dict>
  </dict>
</dict></plist>
EXTPLIST

SPK=$(ls -d .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-*/Sparkle.framework | head -1)
[ -d "$SPK" ] || { STATUS="ERROR: Sparkle.framework not found"; exit 1; }
ditto "$SPK" "$W/app/Contents/Frameworks/Sparkle.framework"
install_name_tool -add_rpath @executable_path/../Frameworks "$W/app/Contents/MacOS/$EXE" 2>/dev/null || true
cp Resources/AppIcon.icns "$W/app/Contents/Resources/"

SPARKLE_KEYS=""
if [ -n "$SPARKLE_PUBLIC_KEY" ]; then
  SPARKLE_KEYS="  <key>SUPublicEDKey</key><string>$SPARKLE_PUBLIC_KEY</string>
  <key>SUFeedURL</key><string>$FEED_URL</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUScheduledCheckInterval</key><integer>14400</integer>
  <key>SUAutomaticallyUpdate</key><false/>
  <key>SUEnableSystemProfiling</key><false/>
  <key>SUVerifyUpdateBeforeExtraction</key><true/>"
fi

cat > "$W/app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>MailFilter</string>
  <key>CFBundleDisplayName</key><string>MailFilter</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$EXE</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>MailFilterAppGroupID</key><string>$APP_GROUP</string>
  <key>NSAppleEventsUsageDescription</key><string>MailFilter inspects recent Inbox headers in Mail.app and moves filtered emails to your chosen folder on-device.</string>
  <key>NSContactsUsageDescription</key><string>MailFilter never filters mail from people in your Contacts. Contacts stay on this Mac.</string>
$SPARKLE_KEYS
</dict></plist>
PLIST

cat > "$W/entitlements.plist" <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.automation.apple-events</key><true/>
  <key>com.apple.security.personal-information.addressbook</key><true/>
  <key>com.apple.security.application-groups</key>
  <array><string>$APP_GROUP</string></array>
</dict></plist>
ENT

cat > "$W/ext-entitlements.plist" <<EXTENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.app-sandbox</key><true/>
  <key>com.apple.security.application-groups</key>
  <array><string>$APP_GROUP</string></array>
</dict></plist>
EXTENT

[ -d "$APP" ] && mv "$APP" "$W/old.app"
mv "$W/app" "$APP"

if [ -n "$SIGNING_IDENTITY" ]; then
  step "sign (Developer ID + hardened runtime)"
  F="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
  for x in "$F/XPCServices/Installer.xpc" "$F/XPCServices/Downloader.xpc" "$F/Autoupdate" "$F/Updater.app" "$APP/Contents/Frameworks/Sparkle.framework"; do
    ent=""
    [[ "$x" == *Downloader.xpc ]] && ent="--preserve-metadata=entitlements"
    codesign --force --options runtime --timestamp $ent --sign "$SIGNING_IDENTITY" "$x"
  done
  codesign --force --options runtime --timestamp --entitlements "$W/ext-entitlements.plist" --sign "$SIGNING_IDENTITY" "$APP/Contents/PlugIns/MailFilterExtension.appex"
  codesign --force --options runtime --timestamp --entitlements "$W/entitlements.plist" --sign "$SIGNING_IDENTITY" "$APP"
else
  step "sign (ad-hoc local build)"
  codesign --force --entitlements "$W/ext-entitlements.plist" --sign - "$APP/Contents/PlugIns/MailFilterExtension.appex"
  codesign --force --entitlements "$W/entitlements.plist" --sign - "$APP"
fi

codesign --verify --strict --deep "$APP"

if [ "$NOTARIZE" -eq 1 ]; then
  [ -n "$NOTARY_PROFILE" ] || { STATUS="ERROR: set NOTARY_PROFILE when using --notarize"; exit 1; }
  step "notarize ($NOTARY_PROFILE)"
  ZIP="dist/MailFilter-$VERSION.zip"
  [ -f "$ZIP" ] && mv "$ZIP" "$W/old.zip"
  ditto -c -k --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1 | tee "$W/notary.txt" | grep -E "id:|status:|Processing complete" | tail -4
  grep -q "status: Accepted" "$W/notary.txt" || { STATUS="ERROR: notarization not accepted"; exit 1; }
  step "staple"
  xcrun stapler staple "$APP" | tail -1
  mv "$ZIP" "$W/unstapled.zip"
  ditto -c -k --keepParent "$APP" "$ZIP"
  spctl -a -vv "$APP" 2>&1 | head -2
fi

STATUS="OK    built $APP $VERSION ($BUILD)"
