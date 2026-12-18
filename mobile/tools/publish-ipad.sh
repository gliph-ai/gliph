#!/usr/bin/env bash
# Build Gliph and put it on the install page on this Mac's Tailscale name, so an
# iPad (or iPhone) on the tailnet installs it from Safari, from anywhere.
#
#   mobile/tools/publish-ipad.sh    # prints https://<mac>.ts.net:8444/
#
# Same development build as deploy-device.sh. publish-site.sh makes the page,
# which also holds the Apple Vision Pro build. An upgrade install keeps the app's data.
set -euo pipefail

ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="${TMPDIR:-/tmp}/gliph-device/Build/Products/${GLIPH_CONFIG:-Release}-iphoneos/Gliph.app"

# The build number is the publish time, so every publish is a newer build to iOS
# and a new IPA URL (the working tree is built, not a commit).
GLIPH_BUILD=$(date +%s) "$ROOT/mobile/tools/deploy-device.sh" --no-install

exec "$ROOT/mobile/tools/publish-site.sh" ios "$APP"
