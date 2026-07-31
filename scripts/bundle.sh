#!/bin/bash
# Assemble OpenDiskLens.app by hand. There is no Xcode on this machine, so nothing
# does this for us.
#
# Order matters: Info.plist, PkgInfo and Resources must all be final BEFORE
# codesign runs, because codesign seals them into _CodeSignature/CodeResources.
# Touching them afterwards yields "a sealed resource is missing or invalid",
# which silently breaks the Full Disk Access grant.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${CONFIG:-release}"
APP_NAME="OpenDiskLens"
BUILD_DIR="$ROOT/build"
APP="$BUILD_DIR/$APP_NAME.app"
BIN="$(cd "$ROOT" && swift build -c "$CONFIG" --show-bin-path)/$APP_NAME"

if [[ ! -x "$BIN" ]]; then
  echo "error: $BIN not found — run 'make build' first" >&2
  exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Icon: sips + iconutil only. No actool, no Assets.car.
# Tahoe force-masks every app icon into the system squircle, so the source art
# must be full-bleed square with no self-drawn corner radius.
SRC_ICON="$ROOT/Resources/icon-1024.png"
if [[ -f "$SRC_ICON" ]]; then
  ICONSET="$BUILD_DIR/AppIcon.iconset"
  rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  for size in 16 32 64 128 256 512; do
    sips -z $size $size "$SRC_ICON" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z $((size*2)) $((size*2)) "$SRC_ICON" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
  done
  cp "$SRC_ICON" "$ICONSET/icon_512x512@2x.png"
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
  rm -rf "$ICONSET"
else
  echo "note: $SRC_ICON absent — bundling without an icon"
fi

# Sign LAST, and prefer the stable self-signed identity.
#
# This is the difference between a Full Disk Access grant that survives rebuilds
# and one that silently dies on every build. Measured on this machine:
#   with "OpenDiskLens Dev": designated => identifier "com.erickesp.opendisklens"
#                                      and certificate leaf = H"ed5c..."
#   with ad-hoc (-):     designated => cdhash H"9e5a..."
# The first depends on the bundle id and the certificate, so recompiling changes
# nothing. The second depends on the exact binary, so every edit makes macOS see
# a brand-new program — while System Settings keeps showing the stale toggle ON.
DEV_IDENTITY="OpenDiskLens Dev"
if [[ -n "${OPENDISKLENS_SIGN_IDENTITY:-}" ]]; then
  IDENTITY="$OPENDISKLENS_SIGN_IDENTITY"
elif security find-identity -p codesigning 2>/dev/null | grep -q "$DEV_IDENTITY"; then
  IDENTITY="$DEV_IDENTITY"
else
  IDENTITY="-"
  echo "note: no \"$DEV_IDENTITY\" identity — falling back to ad-hoc."
  echo "      Run scripts/make-dev-cert.sh so Full Disk Access survives rebuilds."
fi

codesign --force --sign "$IDENTITY" "$APP"

echo "built $APP  (signed with: $IDENTITY)"
codesign -d --requirements - "$APP" 2>&1 | grep designated | sed 's/^/  /' || true
