# Changelog

All notable changes to **INSPOT** are documented in this file.
Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and Semantic Versioning.

## [1.0.0] - 2026-11-29

### Added
- **INSPOT Brand & Visual Identity**: Native macOS app icon (`AppIcon` 16–1024 px), Light/Dark Retina transparent menu bar icon (`MenuBarIcon`), and unified INSPOT branding across app UI, Settings, About panel, Chrome/Safari extensions, and installers.
- **Visual Inspiration Library**: Eagle-style local library storage (`~/Pictures/INSPOT.library`), unlimited nested folders with custom icons and extracted palettes, 5-star ratings, tags, notes, source URLs, Trash with soft-delete/restore, and one-click Eagle `.library` migration.
- **Smart Folders & Visual Search**: Dynamic rule-based Smart Folders, on-device Apple Vision semantic tags and dominant color search (hex, English, and Chinese color terms), Organize hub (Uncategorized / Untagged / Tags), and `Option + Space` global Quick Shelf panel.
- **Inspiration Sites Gallery**: Dedicated curated gallery for saving design studios and artist websites with automatic viewport screenshots, categories, and ratings.
- **Chrome MV3 Extension**: Universal drag-to-collect folder picker with spring-loaded hover-to-expand subfolders, automatic high-res URL upgrading (Pinterest, Behance, Dribbble, Unsplash), right-click capture, and one-click Save Website to Inspiration Sites.
- **Agent Connect (`v1.0` — CLI + MCP `stdio`)**: Standardized local-only loopback interface (`127.0.0.1:41597`) and native Swift `inspo-agent` binary supporting Codex, Claude Code, Antigravity, WorkBuddy, and generic MCP hosts; includes search, selection read, detail query, Apple Vision visual similarity, native AVFoundation video keyframe extraction, safe export, explicit-authorization import (`0600` local token), `SKILL.md`, one-click Settings setup, and live diagnostics.

### Improved
- **Filter Bar & View Switching**: Pinned high-visibility **Clear Filters** (`✕ 清除筛选`) and **Save Smart Folder** actions on the trailing edge of the filter bar so they never require horizontal scrolling; added dedicated filter-empty states with one-click reset; automatically resets transient filters and search when switching sidebar folders/views.
- **Apple-Native Interactions & Performance**: Finder-style click-outside-to-confirm inline rename (`InlineRenameField`), smooth native trackpad horizontal swipe navigation in full-screen Lightbox with neighbor preloading, off-main-thread thumbnail/snapshot/search optimizations, and complete bilingual (`en` / `zh-Hans`) localization.
