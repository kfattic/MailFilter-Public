#!/bin/bash
# publish-github-release.sh | Sign zip with Sparkle EdDSA key, build appcast.xml, and upload GitHub Release assets | 2026-12-01
# Usage: bash scripts/publish-github-release.sh VERSION [NOTES_HTML]

START=$(date +%s); echo "started $(date +%H:%M:%S) publish-github-release.sh $*"
STATUS="ERROR: stopped early"
fin(){ echo "$STATUS"; echo "finished $(date +%H:%M:%S) (total $(( ($(date +%s)-START)/60 )) min $(( ($(date +%s)-START)%60 )) s)"; }
trap fin EXIT
set -euo pipefail

cd "$(dirname "$0")/.."
VERSION="${1:?version}"
NOTES="${2:-<li>MailFilter $VERSION</li>}"
NOTES_MD="${3:-$(python3 -c '
import html, re, sys
s = sys.argv[1]
items = re.findall(r"<li[^>]*>(.*?)</li>", s, flags=re.I | re.S)
if not items:
    items = [s]
out = []
for it in items:
    it = re.sub(r"<b[^>]*>(.*?)</b>", r"**\1**", it, flags=re.I | re.S)
    it = re.sub(r"<[^>]+>", "", it)
    it = html.unescape(" ".join(it.split()))
    if it:
        out.append("- " + it)
print("\n".join(out) if out else s)
' "$NOTES")}"
REPO="${GITHUB_REPO:-kfattic/MailFilter-Public}"
ZIP="dist/MailFilter-$VERSION.zip"
PKG="dist/MailFilter-$VERSION.pkg"
SVC="${SPARKLE_KEYCHAIN_SERVICE:?set SPARKLE_KEYCHAIN_SERVICE}"
ACCT="${SPARKLE_KEYCHAIN_ACCOUNT:-ed25519}"

[ -f "$ZIP" ] || { STATUS="ERROR: $ZIP missing"; exit 1; }
[ -f "$PKG" ] || { STATUS="ERROR: $PKG missing"; exit 1; }

W=$(mktemp -d -t mfgh) || exit 1
ditto -x -k "$ZIP" "$W/x"
A="$W/x/MailFilter.app"
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$A/Contents/Info.plist")
xcrun stapler validate "$A" >/dev/null 2>&1 || { STATUS="ERROR: app in zip not stapled"; exit 1; }
spctl -a "$A" 2>/dev/null || { STATUS="ERROR: Gatekeeper rejects app in zip"; exit 1; }

SIGN=".build/artifacts/sparkle/Sparkle/bin/sign_update"
SIG=$(/usr/bin/security find-generic-password -s "$SVC" -a "$ACCT" -w | "$SIGN" --ed-key-file - "$ZIP") || { STATUS="ERROR: sign_update failed"; exit 1; }
[[ "$SIG" == *'sparkle:edSignature="'*'length="'* ]] || { STATUS="ERROR: unexpected sign_update output"; exit 1; }

NOW=$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")
DL="https://github.com/$REPO/releases/download/v$VERSION/MailFilter-$VERSION.zip"
cat > "$W/appcast.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>MailFilter</title>
    <item>
      <title>MailFilter $VERSION</title>
      <pubDate>$NOW</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <description><![CDATA[<ul>$NOTES</ul>]]></description>
      <enclosure url="$DL" type="application/octet-stream" $SIG />
    </item>
  </channel>
</rss>
EOF

if gh release view "v$VERSION" --repo "$REPO" >/dev/null 2>&1; then
  gh release upload "v$VERSION" "$ZIP" "$PKG" "$W/appcast.xml" --repo "$REPO" --clobber
  gh release edit "v$VERSION" --repo "$REPO" --title "MailFilter $VERSION" --notes "$NOTES_MD"
else
  gh release create "v$VERSION" "$ZIP" "$PKG" "$W/appcast.xml" --repo "$REPO" --title "MailFilter $VERSION" --notes "$NOTES_MD"
fi

STATUS="OK    GitHub Release v$VERSION published on $REPO with appcast.xml"
