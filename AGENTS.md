# AGENTS.md — INSPOT Engineering & Iteration Guide

This file is the authoritative technical handbook for any human developer or AI coding agent working on **INSPOT**. Reading this file gives you everything needed to modify, test, build, and release INSPOT without relying on prior chat history.

---

## 1. Product Identity & Platform Baseline

- **App Name**: `INSPOT`
- **Target Platform**: macOS 26+ (Apple Silicon), Swift 6 (`SWIFT_STRICT_CONCURRENCY = complete`), SwiftUI + SwiftData + Liquid Glass.
- **Core Audience**: Designers, illustrators, and visual artists managing local inspiration assets and collaborating with AI agents (Codex, Claude Code, Antigravity, WorkBuddy).
- **Design Language**: Native macOS Liquid Glass. Do **not** alter the brand logo glyph or palette, and preserve calm, responsive Apple HIG interactions (Finder-style click-outside inline rename, pinned Clear Filters, auto-reset filters on view change, native trackpad swipe in Lightbox).

---

## 2. Repository & Module Map

- `Shelf.xcodeproj` uses `PBXFileSystemSynchronizedRootGroup` for `Shelf/` — any new `.swift` or asset file created inside `Shelf/` is automatically compiled by Xcode (no manual pbxproj file registration needed).
- **`Shelf/App/`**: `ShelfApp.swift` (scenes, menus, `MenuBarExtra` with `MenuBarIcon`), `AppState.swift` (observable window state, filters, view-switch auto-reset), `RootView.swift` (split view, inspector, keyboard shortcuts, Lightbox overlay), `ShelfServices.swift` (Finder Services).
- **`Shelf/Models/`**: SwiftData entities — `Asset`, `ShelfCategory` (nested folders), `SmartFolder`, `InspirationSite`, `ItemKind`. Never break SwiftData schema backward compatibility without migration!
- **`Shelf/Storage/`**:
  - `LibraryLocation.swift` (library bundle & Application Support paths)
  - `ResourceBootstrap.swift` (seeds bundled `ChromeExtension`, `AgentConnect`, and `inspo-agent` on app launch)
  - `LibraryStorage.swift`, `ImportService.swift`, `ThumbnailStore.swift`, `ThumbnailCache.swift`, `AssetSearchEngine.swift`, `VisionTagger.swift`, `EagleImporter.swift`, `AssetDragHelper.swift`, `SiteSnapshotService.swift`, `LinkPreviewService.swift`, `MoodboardExporter.swift`
- **`Shelf/Capture/`**: `LocalAPIServer.swift` (`127.0.0.1:41597` loopback-only HTTP/1.1 server), `CaptureService.swift`, `WebDropHandler.swift`, `ScreenshotCollector.swift`.
- **`Shelf/AgentConnect/`**: `AgentConnectConfig.swift` (`0600` local write token + permissions), `AgentConnectService.swift` (`/api/v1/*` business logic, Vision visual similarity, AVFoundation video keyframes, safe export, authorized import), `AgentConnectInstaller.swift` (one-click MCP/SKILL setup & live stdio diagnostics).
- **`Shelf/Features/`**:
  - `Library/`: `LibrarySidebar`, `LibraryContentView`, `LibraryToolbar`, `FilterBarView`, `AssetGridView`, `AssetListView`, `AssetThumbnail`, `HoverVideoPreview`, `LightboxView`, `InspirationSitesView`, `TagsBrowserView`, `SmartFolderEditorSheet`, `QuickClassifySheet`, `InlineRenameField`, `MultiSelectActionBar`, `AssetContextMenu`, `EagleImportSheet`, `AddLinkSheet`, `SymbolPickerSheet`.
  - `Inspector/`: `InspectorPane.swift`
  - `QuickShelf/`: `QuickShelfPanel.swift`, `QuickShelfView.swift` (`⌥Space` global panel)
  - `Settings/`: `SettingsView.swift`, `AgentConnectSettingsView.swift`
  - `Onboarding/`: `WelcomeSheet.swift`, `ExtensionOnboardingSheet.swift`, `SetupChecklistCard.swift`
- **`Packages/InspoCore/`**: Pure Swift core library (URL HD upgraders, srcset/HTML extractors, pasteboard drop resolver, Eagle `.library` parser, `AgentProtocol` wire contract).
- **`Packages/InspoAgent/`**: Native Swift CLI (`inspo-agent`) + MCP `stdio` server (`InspoAgentKit` shared between CLI and MCP).
- **`Packages/ShelfUI/`**: Shared Liquid Glass components & tokens (`MasonryLayout`, `EmptyState`, `SearchField`, `GlassSegmentedControl`, etc.).
- **`ChromeExtension/`**: MV3 browser extension (universal drag-to-collect folder card with hover-to-expand subfolders, right-click image capture, one-click Save Website to Inspiration Sites).
- **`AgentConnect/` & `docs/`**: Standard `SKILL.md`, client config examples (`claude-code.json`, `codex.toml`, `antigravity.json`, `workbuddy.json`, `generic-mcp.json`), and `AGENT_CONNECT_API.md`.

---

## 3. Local-First Build & Configuration

- Build configuration lives in `Config/Public.xcconfig` (`INSPOT_BUNDLE_ID = app.inspot.INSPOT`).
- Application Support path: `~/Library/Application Support/INSPOT` (holds synced `ChromeExtension/`, `AgentConnect/`, `bin/inspo-agent`, and `0600` `agent-connect.json`).
- Default user library: `~/Pictures/INSPOT.library` (customizable via Settings or `INSPO_LIBRARY_PATH`).

---

## 4. Coding, Localization & Security Invariants

1. **Swift 6 Strict Concurrency**: Keep UI state on `@MainActor`; push image decoding, Vision requests, AVFoundation keyframe extraction, and file I/O off the main thread (`Task.detached` / actors). Never perform synchronous disk I/O inside SwiftUI `body`.
2. **Bilingual Localization (`en` + `zh-Hans`)**:
   - Every user-facing string added to `Shelf/` MUST have both `en` and `zh-Hans` entries in `Shelf/Resources/Localizable.xcstrings`.
   - Always run `python3 scripts/check-l10n.py` and verify **0 missing `zh-Hans` translations**.
3. **Local-First Security (Agent Connect & Local API)**:
   - `LocalAPIServer` MUST bind strictly to `127.0.0.1` (never `0.0.0.0`).
   - `/api/v1/*` MUST enforce loopback `Host` check, reject browser `Origin` headers, default to `allowWrite = false`, and require the `0600` Bearer token for `POST /api/v1/assets/import`.
   - `inspo-agent mcp` MUST keep `stdout` 100% pure newline-delimited JSON-RPC 2.0 (diagnostics/errors go to `stderr` only).
   - Never break existing `/api/*` endpoints used by `ChromeExtension/` or existing `/api/v1/*` JSON schemas.

---

## 5. Verification Commands

Run before every commit or release:

```bash
# 1. Localization & Chrome extension JS checks
python3 scripts/check-l10n.py
node --check ChromeExtension/content.js ChromeExtension/background.js ChromeExtension/popup.js

# 2. SwiftPM unit tests
swift test --package-path Packages/InspoCore
swift test --package-path Packages/InspoAgent

# 3. Build & install locally
bash scripts/install.sh            # Builds & installs /Applications/INSPOT.app

# 4. Live Agent Connect E2E verification (requires running INSPOT.app)
bash scripts/test-agent-connect.sh
```

---

## 6. Building a Release Archive

```bash
bash scripts/build.sh public release --zip
# Produces build/dist/public/INSPOT-macOS.zip
```
