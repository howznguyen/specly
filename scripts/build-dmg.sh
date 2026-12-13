#!/usr/bin/env bash
set -euo pipefail

# Build a styled, Retina drag-to-Applications Specly.dmg and its .sha256 checksum.
# Usage:
#   scripts/build-dmg.sh <path-to-Specly.app> [output-dmg-path]

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <path-to-Specly.app> [output-dmg-path]" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_PATH="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
OUT_DMG="${2:-$SCRIPT_DIR/../dist/Specly.dmg}"
OUT_DIR="$(dirname "$OUT_DMG")"
mkdir -p "$OUT_DIR"
OUT_DMG="$(cd "$OUT_DIR" && pwd)/$(basename "$OUT_DMG")"

if [[ ! -d "$APP_PATH" ]]; then
  echo "Error: app bundle not found at $APP_PATH" >&2
  exit 1
fi

BG_PNG="$SCRIPT_DIR/dmg-assets/background.png"
VOL_ICON="$APP_PATH/Contents/Resources/AppIcon.icns"

rm -f "$OUT_DMG" "$OUT_DMG.sha256"

DMGBUILD_CMD=()
if command -v dmgbuild >/dev/null 2>&1; then
  DMGBUILD_CMD=(dmgbuild)
elif command -v uvx >/dev/null 2>&1; then
  DMGBUILD_CMD=(uvx --from dmgbuild dmgbuild)
elif python3 -c "import dmgbuild" >/dev/null 2>&1; then
  DMGBUILD_CMD=(python3 -m dmgbuild)
else
  echo "Error: dmgbuild not found. Install with 'uv tool install dmgbuild' or 'pip install dmgbuild'." >&2
  exit 1
fi

DEFINES=(
  -D "app=$APP_PATH"
  -D "width=660"
  -D "height=400"
  -D "icon_size=120"
  -D "app_x=175"
  -D "app_y=203"
  -D "apps_x=485"
  -D "apps_y=203"
)

if [[ -f "$BG_PNG" ]]; then
  DEFINES+=(-D "background=$BG_PNG")
fi
if [[ -f "$VOL_ICON" ]]; then
  DEFINES+=(-D "volicon=$VOL_ICON")
fi

echo "Building styled Retina DMG -> $OUT_DMG"
"${DMGBUILD_CMD[@]}" -s "$SCRIPT_DIR/dmg-settings.py" "${DEFINES[@]}" "Specly" "$OUT_DMG"

# Write standard shasum-compatible .sha256 file beside the DMG
(
  cd "$(dirname "$OUT_DMG")"
  shasum -a 256 "$(basename "$OUT_DMG")" > "$(basename "$OUT_DMG").sha256"
)

echo "Done:"
ls -lh "$OUT_DMG" "$OUT_DMG.sha256"
cat "$OUT_DMG.sha256"
