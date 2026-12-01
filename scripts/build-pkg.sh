#!/bin/bash
# build-pkg.sh | Build signed + notarized productbuild installer .pkg | 2026-12-01
# Usage: bash scripts/build-pkg.sh

START=$(date +%s); echo "started $(date +%H:%M:%S) build-pkg.sh"
STATUS="ERROR: build-pkg.sh stopped early"
fin(){ echo "$STATUS"; echo "finished $(date +%H:%M:%S) (total $(( ($(date +%s)-START)/60 )) min $(( ($(date +%s)-START)%60 )) s)"; }
trap fin EXIT
set -euo pipefail

cd "$(dirname "$0")/.."
APP="dist/MailFilter.app"
W=$(mktemp -d -t mfpkg) || exit 1
V=$(defaults read "$PWD/$APP/Contents/Info.plist" CFBundleShortVersionString)
B=$(defaults read "$PWD/$APP/Contents/Info.plist" CFBundleVersion)
BUNDLE_ID=$(defaults read "$PWD/$APP/Contents/Info.plist" CFBundleIdentifier)
INSTALLER_IDENTITY="${INSTALLER_IDENTITY:?set INSTALLER_IDENTITY}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

RR="$W/resources"
R="$RR/en.lproj"
mkdir -p "$R"

for p in welcome readme conclusion; do
  python3 - "Installer/$p.html" "$R/$p.html" "$V" "$B" <<'PY'
import sys
s = open(sys.argv[1]).read()
css = open("Installer/style.css").read()
s = s.replace('<link rel="stylesheet" href="style.css">', '<style>' + css + '</style>')
svg = open("Icon/icon.svg").read().split("?>")[-1].strip().replace('width="1024" height="1024"', 'width="64" height="64" style="flex:none"')
s = s.replace('<img src="icon.png" alt="">', svg)
s = s.replace("__VERSION__", sys.argv[3]).replace("__BUILD__", sys.argv[4])
open(sys.argv[2], "w").write(s)
PY
done

cp Installer/background-light.png "$RR/background.png"
cp Installer/background-dark.png "$RR/background-dark.png"

mkdir -p "$W/root/Applications" "$W/scripts"
ditto "$APP" "$W/root/Applications/MailFilter.app"

cat > "$W/scripts/preinstall" <<'SH'
#!/bin/bash
if /usr/bin/pgrep -x MailFilter >/dev/null 2>&1; then
  /usr/bin/osascript -e 'tell application "MailFilter" to quit' 2>/dev/null || true
  sleep 1
fi
exit 0
SH

cat > "$W/scripts/postinstall" <<'SH'
#!/bin/bash
U=$(/usr/bin/stat -f %Su /dev/console)
[ -n "$U" ] && [ "$U" != "root" ] && /usr/sbin/chown -R "$U":admin "/Applications/MailFilter.app" && /bin/chmod -R g+w "/Applications/MailFilter.app"
exit 0
SH
chmod 755 "$W/scripts/preinstall" "$W/scripts/postinstall"

pkgbuild --root "$W/root" --scripts "$W/scripts" --identifier "$BUNDLE_ID.pkg" --version "$V.$B" --install-location / "$W/MailFilter.pkg" | tail -1

cat > "$W/distribution.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
  <title>MailFilter</title>
  <organization>$BUNDLE_ID</organization>
  <background file="background.png" alignment="bottomleft" scaling="none"/>
  <background-darkAqua file="background-dark.png" alignment="bottomleft" scaling="none"/>
  <welcome file="welcome.html" mime-type="text/html"/>
  <readme file="readme.html" mime-type="text/html"/>
  <conclusion file="conclusion.html" mime-type="text/html"/>
  <options customize="never" require-scripts="false" hostArchitectures="arm64"/>
  <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
  <volume-check><allowed-os-versions><os-version min="26.0"/></allowed-os-versions></volume-check>
  <choices-outline><line choice="app"/></choices-outline>
  <choice id="app" title="MailFilter" visible="false"><pkg-ref id="$BUNDLE_ID.pkg"/></choice>
  <pkg-ref id="$BUNDLE_ID.pkg" version="$V.$B" onConclusion="none">MailFilter.pkg</pkg-ref>
</installer-gui-script>
XML

PKG="dist/MailFilter-$V.pkg"
[ -f "$PKG" ] && mv "$PKG" "$W/old.pkg"
productbuild --distribution "$W/distribution.xml" --resources "$RR" --package-path "$W" \
  --sign "$INSTALLER_IDENTITY" --timestamp "$PKG" | tail -1

if [ -n "$NOTARY_PROFILE" ]; then
  xcrun notarytool submit "$PKG" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1 | tee "$W/n.txt" | grep -E "status:" | tail -1
  grep -q "status: Accepted" "$W/n.txt" || { STATUS="ERROR: pkg notarization not accepted"; exit 1; }
  xcrun stapler staple "$PKG" | tail -1
  spctl -a -vv -t install "$PKG" 2>&1 | head -2
fi

STATUS="OK    $PKG ($V build $B) built"
