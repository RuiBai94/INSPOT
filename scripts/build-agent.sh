#!/bin/bash
# Builds the native Swift `inspo-agent` CLI & MCP stdio server (Release)
# and installs it to ~/Library/Application Support/INSPOT/bin/inspo-agent.
set -euo pipefail

cd "$(dirname "$0")/.."

echo "Building inspo-agent (Release)..."
swift build --package-path Packages/InspoAgent -c release --product inspo-agent

BIN_SRC="Packages/InspoAgent/.build/release/inspo-agent"
if [ ! -x "$BIN_SRC" ]; then
    echo "Build failed: $BIN_SRC not found." >&2
    exit 1
fi

BIN_DST="$HOME/Library/Application Support/INSPOT/bin/inspo-agent"
DOCS_DST="$HOME/Library/Application Support/INSPOT/AgentConnect"
mkdir -p "$(dirname "$BIN_DST")" "$DOCS_DST"

cp -f "$BIN_SRC" "$BIN_DST"
chmod +x "$BIN_DST"
rsync -a --delete --exclude ".DS_Store" AgentConnect/ "$DOCS_DST/"

echo "Installed inspo-agent to $BIN_DST"
echo "Synced AgentConnect docs & SKILL.md to $DOCS_DST"
