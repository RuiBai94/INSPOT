#!/bin/bash
# Builds INSPOT (Release), installs it to /Applications/INSPOT.app,
# syncs the Chrome extension & Agent Connect runtime, and launches the app.
# Usage: bash scripts/install.sh [dev|public]
set -euo pipefail

cd "$(dirname "$0")/.."

DEFAULT_EDITION="public"
if [ -f "Config/Dev.xcconfig" ]; then
    DEFAULT_EDITION="dev"
fi
EDITION="${1:-$DEFAULT_EDITION}"

bash scripts/build.sh "$EDITION" release

APP_SRC="build/dist/${EDITION}/INSPOT.app"
APP_DST="/Applications/INSPOT.app"

SUPPORT_DIR="$HOME/Library/Application Support/INSPOT"

echo "Installing ${EDITION} build to ${APP_DST}..."
pkill -x INSPOT 2>/dev/null || true
sleep 0.5

rm -rf "$APP_DST"
ditto "$APP_SRC" "$APP_DST"

BIN_DST="$SUPPORT_DIR/bin"
EXT_DST="$SUPPORT_DIR/ChromeExtension"
AGENT_DST="$SUPPORT_DIR/AgentConnect"
mkdir -p "$BIN_DST" "$EXT_DST" "$AGENT_DST"

cp -f "$APP_DST/Contents/Resources/bin/inspo-agent" "$BIN_DST/inspo-agent"
chmod +x "$BIN_DST/inspo-agent"
rsync -a --delete --exclude ".DS_Store" ChromeExtension/ "$EXT_DST/"
rsync -a --delete --exclude ".DS_Store" AgentConnect/ "$AGENT_DST/"


echo "Launching INSPOT..."
open "$APP_DST"
echo "Done! Installed (${EDITION}) at ${APP_DST}"
echo "Chrome extension folder: ${EXT_DST}"
echo "Agent Connect binary: ${BIN_DST}/inspo-agent"
