#!/usr/bin/env bash
# Put a built Gliph.app on the install page on this Mac's Tailscale name. One page
# holds both builds, each in its own folder: ios/ and vision/.
#
#   mobile/tools/publish-site.sh ios|vision <Gliph.app>    # prints https://<mac>.ts.net:8444/
#
# Called by publish-ipad.sh and publish-vision.sh after their build. A device must
# be registered on the team before the build, or it refuses the install. Keep
# Tailscale on, on the device, until the install finishes.
# Port 8443 is another app's install page; this one is 8444.
set -euo pipefail

SLOT="${1:-}"
APP="${2:-}"
case "$SLOT" in ios|vision) ;; *) SLOT= ;; esac
[ -n "$SLOT" ] && [ -d "$APP" ] || { echo "usage: publish-site.sh ios|vision <Gliph.app>" >&2; exit 2; }
ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TS=/Applications/Tailscale.app/Contents/MacOS/Tailscale
LOCAL_PORT=18772
HTTPS_PORT=8444
SITE="${TMPDIR:-/tmp}/gliph-ota-site"
ICONS="$ROOT/mobile/Resources/Assets.xcassets/AppIcon.appiconset"

HOST=$("$TS" status --json | python3 -c "import json,sys; print(json.load(sys.stdin)['Self']['DNSName'].rstrip('.'))")
BASE="https://$HOST:$HTTPS_PORT"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$APP/Info.plist")
COMMIT=$(git -C "$ROOT" rev-parse --short HEAD)
# Which devices the profile lets install it: the device has to be in this list.
DEVICES=$(security cms -D -i "$APP/embedded.mobileprovision" | plutil -extract ProvisionedDevices json -o - - 2>/dev/null || true)

# Made next to the live folder and moved in when complete. Each IPA has its build
# in its name and the one before it stays, so an install that is under way gets
# the package its manifest names.
NEW="$SITE/.$SLOT.new"
rm -rf "$NEW" && mkdir -p "$NEW/Payload" "$SITE/$SLOT"
cp -cR "$APP" "$NEW/Payload/"
(cd "$NEW" && zip -qry -1 Gliph.ipa Payload && rm -rf Payload)
cp "$ICONS/Icon-App-60x60@3x.png" "$SITE/icon.png"
cp "$ICONS/Icon-App-1024x1024@1x.png" "$SITE/icon-1024.png"
# Gliph's type, latin subsets from the web client's own copies (fonts.css).
cp "$ROOT/web/public/fonts/g/abrilfatface-0.woff2" "$SITE/abril.woff2"
cp "$ROOT/web/public/fonts/g/inter-6.woff2" "$SITE/inter.woff2"
cp "$ROOT/web/public/fonts/g/jetbrainsmono-8.woff2" "$SITE/mono.woff2"

cat > "$NEW/manifest.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>items</key><array><dict>
<key>assets</key><array><dict><key>kind</key><string>software-package</string><key>url</key><string>$BASE/$SLOT/Gliph-$BUILD.ipa?$COMMIT-$BUILD</string></dict><dict><key>kind</key><string>display-image</string><key>url</key><string>$BASE/icon.png</string></dict><dict><key>kind</key><string>full-size-image</string><key>url</key><string>$BASE/icon-1024.png</string></dict></array>
<key>metadata</key><dict><key>bundle-identifier</key><string>chat.gliph.mobile</string><key>bundle-version</key><string>$BUILD</string><key>kind</key><string>software</string><key>title</key><string>Gliph</string></dict>
</dict></array></dict></plist>
PLIST
echo "$VERSION ($BUILD) · $COMMIT · $(du -m "$NEW/Gliph.ipa" | cut -f1) MB" > "$NEW/meta"
mv "$NEW/Gliph.ipa" "$SITE/$SLOT/Gliph-$BUILD.ipa"
mv "$NEW/manifest.plist" "$NEW/meta" "$SITE/$SLOT/"
rm -rf "$NEW"
/bin/ls -t "$SITE/$SLOT"/Gliph-*.ipa | tail -n +3 | while read -r f; do rm -f "$f"; done

# The page lists every build that is there, so the other one stays on it.
section() {
  [ -f "$SITE/$1/meta" ] || return 0
  echo "<section><h2>$2</h2><p class=mono>$(cat "$SITE/$1/meta")</p><a class=pri href=\"itms-services://?action=download-manifest&amp;url=$BASE/$1/manifest.plist\">Install</a></section>"
}
cat > "$SITE/index.html" <<HTML
<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1"><meta name=theme-color content="#1a2138"><title>Install Gliph</title><style>@font-face{font-family:"Abril Fatface";src:url(abril.woff2) format("woff2")}@font-face{font-family:Inter;font-weight:100 900;src:url(inter.woff2) format("woff2")}@font-face{font-family:"JetBrains Mono";src:url(mono.woff2) format("woff2")}section{margin:24px 0 0}h2{font-size:17px;margin:0 0 4px}.mono{font-family:"JetBrains Mono",ui-monospace,Menlo,monospace;font-size:13px;color:#383c4a;margin:0 0 12px}.pri{display:inline-block;background:#2f60bb;color:#f5f1e8;padding:10px 24px;border-radius:9999px;font-weight:600;text-decoration:none;box-shadow:inset 0 1px 0 rgb(255 255 255/22%);transition:transform .07s ease,background .18s ease}.pri:hover{background:color-mix(in srgb,#2f60bb 82%,#1a2138)}.pri:focus-visible{outline:2px solid #2f60bb;outline-offset:2px}.pri:active{transform:scale(.965)}</style><link rel=apple-touch-icon href=icon.png>
<body style="margin:0;min-height:100vh;display:grid;place-items:center;text-align:center;background:#e9e3d2;color:#23262e;font:15px/1.5 Inter,system-ui,-apple-system,sans-serif">
<main style="background:#f5f1e8;border:1.5px solid #c2bba6;border-radius:18px;padding:32px 40px;margin:16px"><img src="icon.png" width=96 height=96 alt="" style="border-radius:22px;display:block;margin:0 auto 12px"><h1 style="font:400 34px/1 'Abril Fatface',Georgia,serif;color:#d94f75;margin:0">gliph</h1>
$(section ios "iPhone and iPad")
$(section vision "Apple Vision Pro")
<p style="color:#6a6453;font-size:13px;margin:24px 0 0">Keep Tailscale on until the install finishes.</p></main>
HTML

# Check the server answers with this build before the link goes out; start it when it is not there.
serves() { curl -fs "http://127.0.0.1:$LOCAL_PORT/$SLOT/manifest.plist" | grep -q "$COMMIT-$BUILD"; }
if ! serves; then
  pkill -f "http.server $LOCAL_PORT" 2>/dev/null || true
  nohup python3 -m http.server "$LOCAL_PORT" --bind 127.0.0.1 --directory "$SITE" >"$SITE.log" 2>&1 </dev/null &
  disown
  for _ in $(seq 20); do serves && break; sleep 0.25; done
fi
serves || { echo "the server on 127.0.0.1:$LOCAL_PORT is not serving this build (log: $SITE.log)" >&2; exit 1; }
"$TS" serve --bg --https="$HTTPS_PORT" "http://127.0.0.1:$LOCAL_PORT" >/dev/null
# The Vision Pro build had its own page on 8447: a saved link there must not install an old build.
"$TS" serve --https=8447 off >/dev/null 2>&1 || true
echo "devices in the profile: ${DEVICES:-none (not a development profile?)}"
echo "$BASE/"
