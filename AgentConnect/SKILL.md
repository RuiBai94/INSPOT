---
name: inspot
description: Connect to the local INSPOT visual inspiration library on macOS to search assets, inspect current selection, query metadata, find visually similar items, extract video keyframes, list folders, export files, and (when authorized) import new assets via MCP stdio or the inspo-agent CLI.
---

# INSPOT Agent Connect

Use INSPOT's standardized **Agent Connect** layer (MCP `stdio` server `inspot` or the structured-JSON CLI `inspo-agent`) to interact with the user's local inspiration library on macOS.

All communication stays strictly local on `127.0.0.1:41597` (`API v1.0`). No cloud API, external server, or public port is used.

## Security & Permission Rules

1. **Read-only by default**: Searching, reading selection, inspecting metadata, finding similar items, listing folders, and extracting video keyframes work immediately with zero library mutation.
2. **Export is non-destructive**: `inspot_export_assets` copies original files to a local directory without altering the library.
3. **Write/import requires explicit user authorization**: `inspot_import_assets` is disabled by default (`403 WRITE_NOT_AUTHORIZED`). Only call it when the user explicitly asks to save/import assets into INSPOT. If rejected, instruct the user to enable **Settings → Agent Connect → Allow Agent Import (Write Access)**.

## Preferred Tool Workflow (MCP)

Use the MCP tools exposed by `inspot` whenever available (legacy `insposhelf_*` tool names remain accepted as aliases for backward compatibility):

| User Intent | MCP Tool | Notes |
| --- | --- | --- |
| Check app status / troubleshoot | `inspot_health` | Verifies app running, library path, counts, permissions |
| Browse folder tree & smart folders | `inspot_list_folders` | Returns hierarchy, paths, counts, and folder palettes |
| "What did I select?" / "Look at this asset" | `inspot_get_selection` | Reads current selection & active view in INSPOT UI |
| Find references by keyword, tag, color, format, rating, platform | `inspot_search_assets` | Supports multi-word AND queries, hex/English/Chinese colors, Vision labels |
| Inspect full metadata & file path | `inspot_get_asset` | Pass `ensureThumbnail: true` if you need a cached thumbnail path |
| Find visual / palette / tag matches | `inspot_find_similar` | Local Apple Vision feature prints + dominant color + tags/labels |
| Analyze a video reference | `inspot_get_video_keyframes` | Extracts frames via AVFoundation (ffmpeg fallback); pass `includeImages: true` to view frames inline |
| Copy assets into a working project | `inspot_export_assets` | Supports `useSelection: true` and `includeMetadataJson: true` |
| Import generated/collected assets into library | `inspot_import_assets` | Requires user-enabled Write Access in Settings |

### Best Practices for Visual Tasks

- When the user says *"use my selected references"* or *"analyze the video I'm looking at"*, call `inspot_get_selection` first.
- For video assets, call `inspot_get_video_keyframes` with `count: 6` (or specific `timestamps`) and `maxWidth: 640` (use `includeImages: true` in multimodal MCP hosts to visually inspect frames directly).
- When searching by color, pass either hex (`#1E88E5`), English (`blue`, `orange`), or Chinese (`蓝色`, `红色`).
- After finding a strong reference, call `inspot_find_similar` to pull visually coherent moodboard siblings.
- When exporting into a user's project directory, prefer `overwrite: false` and `includeMetadataJson: true` so provenance URLs and color palettes stay attached.

## CLI Fallback (`inspo-agent`)

If MCP is not configured in the current environment, use the identical underlying `inspo-agent` binary (located at `~/Library/Application Support/INSPOT/bin/inspo-agent` or `~/.local/bin/inspo-agent`). Every command returns structured JSON (`{"ok": true, "apiVersion": "1.0", "command": "...", "data": ...}`):

```bash
# Diagnose connection & permissions
inspo-agent doctor

# List folders & smart folders
inspo-agent folders

# Read current INSPOT selection
inspo-agent selection

# Search assets (text, color, kind, rating, folder)
inspo-agent search "editorial poster" --kind image --color blue --min-rating 4 --limit 20

# Inspect one asset
inspo-agent asset <ASSET_UUID> --ensure-thumbnail

# Find visually similar assets
inspo-agent similar <ASSET_UUID> --limit 8

# Extract 6 keyframes from a video asset
inspo-agent keyframes <VIDEO_UUID> --count 6 --max-width 640

# Export selected assets with manifest.json
inspo-agent export --selection --dest ./references --with-metadata

# Import files (only when Write Access is enabled in INSPOT Settings)
inspo-agent import --paths ./concept.png --folder "Design Inspo" --tags "ai,concept"
```

## Troubleshooting

- If `APP_UNREACHABLE` is returned, verify INSPOT is running (`open -a INSPOT`) and run `inspo-agent doctor`.
- If `AGENT_DISABLED` is returned, ask the user to enable **INSPOT Settings → Agent Connect**.
- If `WRITE_NOT_AUTHORIZED` is returned, do **not** attempt workarounds; ask the user to enable **Allow Agent Import (Write Access)** in **INSPOT Settings → Agent Connect**.
