#!/bin/bash
# Unified build script for INSPOT.
# Supports both editions from a single core codebase:
#   bash scripts/build.sh dev [release|debug] [--zip]
#   bash scripts/build.sh public [release|debug] [--zip]
set -euo pipefail

cd "$(dirname "$0")/.."

DEFAULT_EDITION="public"
if [ -f "Config/Dev.xcconfig" ]; then
    DEFAULT_EDITION="dev"
fi

EDITION="${1:-$DEFAULT_EDITION}"
CONFIG_RAW="${2:-release}"
MAKE_ZIP=0
for arg in "$@"; do
    if [ "$arg" = "--zip" ]; then
        MAKE_ZIP=1
    fi
done

case "$EDITION" in
    public)
        XCCONFIG="Config/Public.xcconfig"
        SUPPORT_DIR="$HOME/Library/Application Support/INSPOT"
        ;;
    *)
        echo "Usage: $0 [public] [release|debug] [--zip]" >&2
        exit 2
        ;;
esac

case "$CONFIG_RAW" in
    release|Release) CONFIGURATION="Release"; SWIFT_CONFIG="release" ;;
    debug|Debug)     CONFIGURATION="Debug";   SWIFT_CONFIG="debug" ;;
    *)
        echo "Invalid configuration: $CONFIG_RAW (expected release or debug)" >&2
        exit 2
        ;;
esac

if [ ! -f "$XCCONFIG" ]; then
    echo "Missing xcconfig: $XCCONFIG" >&2
    exit 1
fi

DD_DIR="build/dd-${EDITION}"
OUT_DIR="build/dist/${EDITION}"
APP_OUT="${OUT_DIR}/INSPOT.app"

echo "=== Building INSPOT (${EDITION} / ${CONFIGURATION}) ==="

echo "1/4 Building inspo-agent (${SWIFT_CONFIG})..."
swift build --package-path Packages/InspoAgent -c "$SWIFT_CONFIG" --product inspo-agent
AGENT_BIN="Packages/InspoAgent/.build/${SWIFT_CONFIG}/inspo-agent"
if [ ! -x "$AGENT_BIN" ]; then
    echo "Build failed: $AGENT_BIN missing." >&2
    exit 1
fi

echo "2/4 Building INSPOT.app (${CONFIGURATION}, ${XCCONFIG})..."
xcodebuild -project Shelf.xcodeproj -scheme Shelf -configuration "$CONFIGURATION" \
    -xcconfig "$XCCONFIG" \
    -derivedDataPath "$DD_DIR" \
    build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)"

APP_SRC="${DD_DIR}/Build/Products/${CONFIGURATION}/INSPOT.app"
if [ ! -d "$APP_SRC" ]; then
    echo "Build failed: $APP_SRC not found." >&2
    exit 1
fi

echo "3/4 Assembling self-contained bundle at ${APP_OUT}..."
mkdir -p "$OUT_DIR"
rm -rf "$APP_OUT"
ditto "$APP_SRC" "$APP_OUT"

mkdir -p "$APP_OUT/Contents/Resources/bin" \
         "$APP_OUT/Contents/Resources/ChromeExtension" \
         "$APP_OUT/Contents/Resources/AgentConnect"

cp -f "$AGENT_BIN" "$APP_OUT/Contents/Resources/bin/inspo-agent"
chmod +x "$APP_OUT/Contents/Resources/bin/inspo-agent"
rsync -a --delete --exclude ".DS_Store" ChromeExtension/ "$APP_OUT/Contents/Resources/ChromeExtension/"
rsync -a --delete --exclude ".DS_Store" AgentConnect/ "$APP_OUT/Contents/Resources/AgentConnect/"


codesign --force --deep -s - "$APP_OUT"

if [ "$MAKE_ZIP" -eq 1 ]; then
    ZIP_NAME="INSPOT-macOS.zip"
    ZIP_PATH="${OUT_DIR}/${ZIP_NAME}"
    echo "4/4 Packaging ${ZIP_PATH}..."
    rm -f "$ZIP_PATH"
    ditto -c -k --sequesterRsrc --keepParent "$APP_OUT" "$ZIP_PATH"
    ls -lh "$ZIP_PATH"
else
    echo "4/4 Built bundle: ${APP_OUT}"
fi
