#!/usr/bin/env bash
# Build Gliph for Apple Vision Pro and put it on the install page on this Mac's
# Tailscale name, so a headset on the tailnet installs it from Safari.
#
#   mobile/tools/publish-vision.sh    # prints https://<mac>.ts.net:8444/
#
# The twin of publish-ipad.sh: a development build of the GliphVision target,
# pinned to prod. publish-site.sh makes the page, which also holds the iPhone build.
set -euo pipefail

KEY_ID="${ASC_KEY_ID:-H9PLG58DB9}"
ISSUER="${ASC_ISSUER:-d5f5385b-5e34-4d70-925d-0debd3a3e090}"
KEY="$HOME/.appstoreconnect/private_keys/AuthKey_$KEY_ID.p8"
ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="${TMPDIR:-/tmp}/gliph-vision"
APP="$OUT/Build/Products/Release-xros/Gliph.app"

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

exec "$ROOT/mobile/tools/publish-site.sh" vision "$APP"
