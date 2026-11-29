#!/bin/bash
# Build INSPOT (Debug) and launch it. Usage: ./run.sh
set -euo pipefail
cd "$(dirname "$0")"

echo "Building INSPOT..."
xcodebuild -project Shelf.xcodeproj -scheme Shelf -configuration Debug \
  -derivedDataPath build/dd build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)"

APP="build/dd/Build/Products/Debug/INSPOT.app"
if [ ! -d "$APP" ]; then
  echo "Build failed, no app produced." >&2
  exit 1
fi

pkill -x INSPOT 2>/dev/null || true
open "$APP"
echo "Launched: $APP"
