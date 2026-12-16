#!/usr/bin/env bash
# Build Gliph for Apple Vision Pro and put an install page for it on this Mac's
# Tailscale name, so a headset on the tailnet installs it from Safari.
#
#   mobile/tools/publish-vision.sh    # prints https://<mac>.ts.net:8447/
#
# The twin of publish-ipad.sh (port 8444): a development build of the
# GliphVision target, pinned to prod. The headset must be registered on the
# team (KF53B4S5HD) before the build, or visionOS refuses the install: Xcode
# registers a device the first time it is paired. Keep Tailscale on, on the
# headset, until the install finishes.
set -euo pipefail

KEY_ID="${ASC_KEY_ID:-H9PLG58DB9}"
ISSUER="${ASC_ISSUER:-d5f5385b-5e34-4d70-925d-0debd3a3e090}"
KEY="$HOME/.appstoreconnect/private_keys/AuthKey_$KEY_ID.p8"
ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TS=/Applications/Tailscale.app/Contents/MacOS/Tailscale
LOCAL_PORT=18774
HTTPS_PORT=8447
SITE="${TMPDIR:-/tmp}/gliph-vision-site"
OUT="${TMPDIR:-/tmp}/gliph-vision"
APP="$OUT/Build/Products/Release-xros/Gliph.app"
ICONS="$ROOT/mobile/Resources/Assets.xcassets/AppIcon.appiconset"

[ -f "$KEY" ] || { echo "no ASC key at $KEY" >&2; exit 1; }
cd "$ROOT/mobile"
xcodegen generate
# First, not only as the build phase: Xcode plans a build before that runs.
tools/build-core.sh
rm -rf "$OUT"
# The build number is the publish time, so every publish is a newer build.
xcodebuild -project Gliph.xcodeproj -scheme GliphVision -configuration Release \
  GLIPH_SERVER="${GLIPH_SERVER:-https://gliph.sh}" CURRENT_PROJECT_VERSION="$(date +%s)" \
  -destination "generic/platform=visionOS" -derivedDataPath "$OUT" \
  -allowProvisioningUpdates -authenticationKeyPath "$KEY" \
  -authenticationKeyID "$KEY_ID" -authenticationKeyIssuerID "$ISSUER" build \
  >"$OUT.log" 2>&1 || { grep -E "error:|\*\* BUILD" "$OUT.log" >&2; echo "build failed (log: $OUT.log)" >&2; exit 1; }
[ -d "$APP" ] || { echo "no app at $APP" >&2; exit 1; }

HOST=$("$TS" status --json | python3 -c "import json,sys; print(json.load(sys.stdin)['Self']['DNSName'].rstrip('.'))")
BASE="https://$HOST:$HTTPS_PORT"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$APP/Info.plist")
COMMIT=$(git -C "$ROOT" rev-parse --short HEAD)
# Which devices the profile lets install it: the headset has to be in this list.
DEVICES=$(security cms -D -i "$APP/embedded.mobileprovision" | plutil -extract ProvisionedDevices json -o - - 2>/dev/null || true)

rm -rf "$SITE" && mkdir -p "$SITE/Payload"
cp -cR "$APP" "$SITE/Payload/"
(cd "$SITE" && zip -qry -1 Gliph.ipa Payload && rm -rf Payload)
cp "$ICONS/Icon-App-60x60@3x.png" "$SITE/icon.png"
cp "$ICONS/Icon-App-1024x1024@1x.png" "$SITE/icon-1024.png"
# Gliph's type, latin subsets from the web client's own copies (fonts.css).
cp "$ROOT/web/public/fonts/g/abrilfatface-0.woff2" "$SITE/abril.woff2"
cp "$ROOT/web/public/fonts/g/inter-6.woff2" "$SITE/inter.woff2"
cp "$ROOT/web/public/fonts/g/jetbrainsmono-8.woff2" "$SITE/mono.woff2"

cat > "$SITE/manifest.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>items</key><array><dict>
<key>assets</key><array><dict><key>kind</key><string>software-package</string><key>url</key><string>$BASE/Gliph.ipa?$COMMIT-$BUILD</string></dict><dict><key>kind</key><string>display-image</string><key>url</key><string>$BASE/icon.png</string></dict><dict><key>kind</key><string>full-size-image</string><key>url</key><string>$BASE/icon-1024.png</string></dict></array>
<key>metadata</key><dict><key>bundle-identifier</key><string>chat.gliph.mobile</string><key>bundle-version</key><string>$BUILD</string><key>kind</key><string>software</string><key>title</key><string>Gliph</string></dict>
</dict></array></dict></plist>
PLIST

SIZE=$(du -m "$SITE/Gliph.ipa" | cut -f1)
cat > "$SITE/index.html" <<HTML
<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1"><meta name=theme-color content="#1a2138"><title>Install Gliph for Apple Vision Pro</title><style>@font-face{font-family:"Abril Fatface";src:url(abril.woff2) format("woff2")}@font-face{font-family:Inter;font-weight:100 900;src:url(inter.woff2) format("woff2")}@font-face{font-family:"JetBrains Mono";src:url(mono.woff2) format("woff2")}.mono{font-family:"JetBrains Mono",ui-monospace,Menlo,monospace;font-size:13px}.pri{display:inline-block;background:#5b86d6;color:#f5f1e8;padding:10px 24px;border-radius:9999px;font-weight:600;text-decoration:none;box-shadow:inset 0 1px 0 rgb(255 255 255/22%);transition:transform .07s ease,background .18s ease}.pri:hover{background:color-mix(in srgb,#5b86d6 82%,#1a2138)}.pri:active{transform:scale(.965)}</style><link rel=apple-touch-icon href=icon.png>
<body style="margin:0;min-height:100vh;display:grid;place-items:center;text-align:center;background:#e9e3d2;color:#23262e;font:15px/1.5 Inter,system-ui,-apple-system,sans-serif">
<main style="background:#f5f1e8;border:1.5px solid #c2bba6;border-radius:18px;padding:32px 40px;margin:16px"><img src="icon.png" width=96 height=96 alt="" style="border-radius:22px;display:block;margin:0 auto 12px"><h1 style="font:400 34px/1 'Abril Fatface',Georgia,serif;color:#d94f75;margin:0 0 6px">gliph</h1><p style="margin:0 0 6px">for Apple Vision Pro</p><p class=mono style="color:#383c4a;margin:0 0 20px">$VERSION ($BUILD) · $COMMIT · $SIZE MB</p>
<a class=pri href="itms-services://?action=download-manifest&amp;url=$BASE/manifest.plist">Install</a>
<p style="color:#a29c88;font-size:13px;margin:16px 0 0">Keep Tailscale on until the install finishes.</p></main>
HTML

# The old server holds the deleted directory open, so it has to go.
pkill -f "http.server $LOCAL_PORT" 2>/dev/null || true
nohup python3 -m http.server "$LOCAL_PORT" --bind 127.0.0.1 --directory "$SITE" >"$SITE.log" 2>&1 </dev/null &
disown
# Check the server answers with this build's page before the link goes out.
for _ in $(seq 20); do
  curl -fs "http://127.0.0.1:$LOCAL_PORT/manifest.plist" | grep -q "$COMMIT-$BUILD" && break
  sleep 0.25
done
curl -fs "http://127.0.0.1:$LOCAL_PORT/manifest.plist" | grep -q "$COMMIT-$BUILD" \
  || { echo "the server on 127.0.0.1:$LOCAL_PORT is not serving this build (log: $SITE.log)" >&2; exit 1; }
"$TS" serve --bg --https="$HTTPS_PORT" "http://127.0.0.1:$LOCAL_PORT" >/dev/null
echo "devices in the profile: ${DEVICES:-none (not a development profile?)}"
echo "$BASE/"
