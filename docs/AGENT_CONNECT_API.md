# INSPOT Agent Connect — API & Protocol Reference (`v1.0`)

INSPOT Agent Connect provides a standardized, local-only interface allowing coding and creative agents (**Codex**, **Claude Code**, **Antigravity**, **WorkBuddy**, and any MCP-compatible host) to query and work with your local INSPOT library safely.

---

## 1. Architecture Overview

```text
┌────────────────────────┐   MCP (stdio / JSON-RPC 2.0)   ┌────────────────────────────┐
│ Codex / Claude Code /  │ ◄────────────────────────────► │  inspo-agent (Native Swift)│
│ Antigravity / WorkBuddy│   or CLI (Structured JSON)     │  Shared: InspoAgentKit     │
└────────────────────────┘                                └─────────────┬──────────────┘
                                                                        │ HTTP/1.1 (127.0.0.1 only)
                                                                        │ /api/v1/*
                                                                        ▼
                                                          ┌────────────────────────────┐
                                                          │ INSPOT.app                 │
                                                          │ LocalAPIServer             │
                                                          │   └─ AgentConnectService   │
                                                          │       ├─ Store (SwiftData) │
                                                          │       ├─ AssetSearchEngine │
                                                          │       ├─ Vision / AVFound. │
                                                          │       └─ LibraryActions    │
                                                          └────────────────────────────┘
```

- **Zero external servers or paid APIs**: Everything runs on-device using SwiftData, Apple Vision (`VNGenerateImageFeaturePrintRequest`), AVFoundation (`AVAssetImageGenerator`), and bundled `ffmpeg` fallback.
- **Single source of truth**: Both the `inspo-agent` CLI and `inspo-agent mcp` stdio server share `InspoAgentKit` (`AgentClient`), which communicates with INSPOT's versioned `/api/v1/*` loopback API.
- **Backward compatible**: All legacy `/api/*` endpoints used by the Chrome extension, existing `~/Pictures/InspoShelf.library` libraries, `~/Library/Application Support/INSPOT` paths, and legacy `insposhelf_*` / `insposhelf://*` MCP names remain fully supported.

---

## 2. Security & Permission Model

| Guard | Default | Details |
| --- | --- | --- |
| Loopback binding | Always `127.0.0.1` | `LocalAPIServer` binds strictly to IPv4 loopback; never listens on `0.0.0.0` or LAN. |
| DNS rebinding & CORS defense | Always enforced | `/api/v1/*` rejects non-loopback `Host` headers, rejects all browser `Origin` headers, and emits no CORS headers. |
| Read-Only default | `allowWrite = false` | All read endpoints work out of the box; `POST /api/v1/assets/import` returns `403 WRITE_NOT_AUTHORIZED` unless explicitly enabled in **Settings → Agent Connect**. |
| Local write token | `0600` file | Random 256-bit hex token stored in `~/Library/Application Support/INSPOT/agent-connect.json` (`chmod 600`), rotatable in Settings. |
| Client hard lock | Optional `--read-only` | Pass `--read-only` (or `INSPO_READ_ONLY=1`) to hide & block `inspot_import_assets` on a per-agent basis. |
| Export path safety | Always enforced | Rejects system directories (`/System`, `/Library`, `/usr`, `/bin`, `/sbin`, `/etc`, `/Applications`, etc.) and avoids overwriting files by default. |

---

## 3. Versioned Local HTTP API (`v1.0`)

Base URL: `http://127.0.0.1:41597` (configurable via `INSPO_API_PORT`).
Every response uses a consistent versioned JSON envelope and `X-INSPOT-API-Version: 1.0` header (plus `X-InspoShelf-API-Version: 1.0` for backward compatibility):

```json
{
  "ok": true,
  "apiVersion": "1.0",
  "data": { ... }
}
```

Errors return:

```json
{
  "ok": false,
  "apiVersion": "1.0",
  "error": {
    "code": "WRITE_NOT_AUTHORIZED",
    "message": "INSPOT is running in read-only mode...",
    "hint": "Open INSPOT Settings -> Agent Connect..."
  }
}
```

### Endpoints

| Method & Path | Permission | Description |
| --- | --- | --- |
| `GET /api/v1/health` | Read | App version, API version, library path, item stats, active permissions, and local engine availability. |
| `GET /api/v1/folders` | Read | Nested folder tree (`path`, `depth`, `itemCount`, `recursiveItemCount`, `palette`), smart folders (`?includeSmartFolders=true`), and summary counts. |
| `GET /api/v1/assets/search` | Read | Multi-dimensional search (`q`, `kind`, `folder`, `includeSubfolders`, `tags`, `color`, `platform`, `format`, `orientation`, `minRating`, `sort`, `order`, `limit`, `offset`, `includeTrashed`). |
| `GET /api/v1/selection` | Read | Current sidebar view, active folder, search query, selected assets, and selected inspiration site in the INSPOT window. |
| `GET /api/v1/assets/{id}` | Read | Full asset detail (supports exact UUID or unambiguous prefix). Optional `?ensureThumbnail=true`. |
| `GET /api/v1/assets/{id}/similar` | Read | Visually & semantically similar assets via on-device Apple Vision feature prints + dominant color palette + Vision labels + tags (`?limit=10&kind=all`). |
| `GET /api/v1/assets/{id}/keyframes` | Read | Video keyframes via AVFoundation (`ffmpeg` fallback). Params: `count` (1–16), `timestamps` (comma-separated seconds), `maxWidth` (160–1920), `format` (`jpeg`/`png`), `includeBase64` (`true`/`false`). |
| `POST /api/v1/assets/export` | Export | Non-destructively copy assets to `destinationDir` (or default `~/Library/Application Support/INSPOT/AgentExports/export-<timestamp>`). Body: `{ assetIds, useSelection, destinationDir, preserveFilenames, includeMetadataJson, overwrite }`. |
| `POST /api/v1/assets/import` | **Write + Bearer Token** | Import local `paths`, web `imageUrl` (+ `pageUrl`), or `linkUrl` with optional `folderId`/`folderName`, `title`, `tags`, `note`, `rating`, `sourceUrl`. Requires `Authorization: Bearer <writeToken>` and `allowWrite == true`. |

---

## 4. CLI Reference (`inspo-agent`)

Default binary path: `~/Library/Application Support/INSPOT/bin/inspo-agent` (preserved for zero-breakage upgrades; also accessible via `~/Library/Application Support/INSPOT/bin/inspo-agent` symlink)
Optional PATH symlink: `~/.local/bin/inspo-agent` (one-click installable in **Settings → Agent Connect**).

All commands emit deterministic JSON to `stdout`:

```json
{
  "ok": true,
  "apiVersion": "1.0",
  "command": "search",
  "data": { ... }
}
```

### Exit Codes

- `0`: Success
- `1`: Operational / API error
- `2`: Invalid CLI usage / argument
- `3`: Permission denied (`AGENT_DISABLED`, `WRITE_NOT_AUTHORIZED`, `--read-only`, non-loopback host)
- `4`: INSPOT app unreachable

### Commands

```bash
inspo-agent doctor
inspo-agent health
inspo-agent folders [--no-smart]
inspo-agent search [query] [--kind image|video|svg|link] [--folder NAME_OR_ID] [--tag t1,t2] [--color blue|#1E88E5] [--platform pinterest] [--format png] [--orientation landscape|portrait|square] [--min-rating 4] [--sort dateAdded|name|size|rating] [--order desc|asc] [--limit 30] [--offset 0]
inspo-agent selection
inspo-agent asset <id> [--ensure-thumbnail]
inspo-agent similar <id> [--limit 10] [--kind all|same|image|video]
inspo-agent keyframes <id> [--count 6] [--timestamps 0.5,2.0,5.0] [--max-width 640] [--format jpeg|png] [--include-base64]
inspo-agent export [--ids id1,id2 | --selection] [--dest /path] [--with-metadata] [--overwrite]
inspo-agent import [--paths /a.png,/b.jpg | --image-url URL | --link-url URL] [--folder NAME_OR_ID] [--title NAME] [--tags a,b] [--note TEXT] [--rating 5]
inspo-agent config <claude-code|codex|antigravity|workbuddy|generic> [--read-only]
inspo-agent mcp [--read-only]
inspo-agent version
```

---

## 5. MCP Server Reference (`inspo-agent mcp`)

- **Transport**: Standard `stdio` (newline-delimited JSON-RPC 2.0). Never writes non-JSON output to `stdout`.
- **Protocol versions**: Negotiates `2025-03-26` and `2024-11-05`.
- **Tools** (legacy `insposhelf_*` aliases are also accepted):
  1. `inspot_health` (read-only)
  2. `inspot_list_folders` (read-only)
  3. `inspot_search_assets` (read-only)
  4. `inspot_get_selection` (read-only)
  5. `inspot_get_asset` (read-only)
  6. `inspot_find_similar` (read-only)
  7. `inspot_get_video_keyframes` (read-only; supports `includeImages: true` to return native MCP `image` content blocks!)
  8. `inspot_export_assets` (non-destructive export)
  9. `inspot_import_assets` (write-authorized only; omitted when `--read-only` is set)
- **Resources** (legacy `insposhelf://*` URIs are also accepted):
  - `inspot://health`
  - `inspot://folders`
  - `inspot://selection`

---

## 6. Agent Configuration Examples

See [`AgentConnect/examples/`](../AgentConnect/examples/) or use **INSPOT Settings → Agent Connect** for one-click MCP config and `SKILL.md` installation:

- **Claude Code**: `AgentConnect/examples/claude-code.json` or `claude mcp add --transport stdio inspot -- "$HOME/Library/Application Support/INSPOT/bin/inspo-agent" mcp`
- **Codex**: `AgentConnect/examples/codex.toml` (`~/.codex/config.toml`)
- **Antigravity**: `AgentConnect/examples/antigravity.json` (`~/.gemini/antigravity/mcp_config.json`)
- **WorkBuddy**: `AgentConnect/examples/workbuddy.json`
- **Generic MCP (Cursor / Windsurf / Claude Desktop)**: `AgentConnect/examples/generic-mcp.json`
