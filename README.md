# INSPOT

**面向设计师、插画师与视觉艺术家的 macOS 原生灵感素材库与 AI 智能体协作工作台。**  
采用 macOS 原生 Liquid Glass 设计语言，100% 本地运行、零云端依赖，集成了无感网页高清收图、多级文件夹与色板、动态智能文件夹、Apple Vision 本机视觉检索、灵感站画廊，以及开箱即用的 **Agent Connect（MCP + CLI）**。

> **English Summary**: **INSPOT** is a local-first, native macOS (SwiftUI / SwiftData / Liquid Glass) visual inspiration library built for designers and artists. It features Eagle-style local library storage, nested folders with extracted palettes, dynamic Smart Folders, on-device Apple Vision visual & color search, an Inspiration Sites gallery, a privacy-minimal Chrome MV3 drag-to-collect extension (automatic HD upgrading for Pinterest, Behance, Dribbble, and Unsplash), one-click `.library` migration, and standardized **Agent Connect** (MCP `stdio` + JSON CLI) for **Codex**, **Claude Code**, **Antigravity**, and **WorkBuddy**.

---

## 快速安装到你的 Mac / Installation

> **系统要求**：macOS 26+（Apple Silicon）。安装包体积仅约 **3.4 MB**，已内置应用本体、Chrome 扩展与 `inspo-agent`（CLI + MCP Server）。

### 方式一：直接下载安装包（推荐设计师与艺术家，无需 Xcode，30 秒装好）

1. 前往 [**Releases 最新版本**](https://github.com/RuiBai94/INSPOT/releases/latest) 下载 **`INSPOT-macOS.zip`**。
2. 双击解压，将 **`INSPOT.app`** 拖入 **`应用程序（/Applications）`** 文件夹。
3. **首次打开解除 macOS 未签名隔离提示**（二选一）：
   - **终端一条命令（最省心）**：打开「终端」粘贴运行：
     ```bash
     xattr -cr /Applications/INSPOT.app && open /Applications/INSPOT.app
     ```
   - 或在「系统设置 → 隐私与安全性」底部点击 **「仍要打开」**。
4. 启动 INSPOT 后，软件会自动在 `~/Library/Application Support/INSPOT/` 释放 **Chrome 浏览器扩展** 与 **`inspo-agent`**，无需任何额外安装步骤。

### 方式二：从源码一键编译安装（开发者 / 需要自行定制）

需要 Xcode 26+：
```bash
git clone https://github.com/RuiBai94/INSPOT.git
cd INSPOT
bash scripts/install.sh
```
脚本会自动编译 `inspo-agent` 与 Release 版 `INSPOT.app`，安装到 `/Applications/INSPOT.app`，同步扩展与 Agent 配置并自动启动。

---

## 配置浏览器扩展（Chrome，30 秒完成）

安装并启动 INSPOT 后：
1. 在 Chrome 地址栏打开 `chrome://extensions`。
2. 打开右上角 **开发者模式**。
3. 点击 **加载已解压的扩展程序**，选择目录：
   ```text
   ~/Library/Application Support/INSPOT/ChromeExtension
   ```
   > **更快捷的方式**：直接在 INSPOT 顶部菜单点击 **「帮助 → 设置浏览器扩展…」** 或 **「设置 → 浏览器扩展 → 显示文件夹」**，一键定位到该目录。

加载后即可在 Pinterest、Behance、Dribbble、Unsplash 或任意网页上：
- **拖拽图片**：鼠标旁弹出毛玻璃文件夹卡片（主文件夹默认折叠，悬停自动展开子文件夹），松手直接归类入库，并自动升级抓取高清原图与出处链接。
- **右键或点击扩展图标**：一键将当前创意网站保存到 **「灵感站」**。

---

## 连接你的 AI Agent（Codex / Claude Code / Antigravity / WorkBuddy）

INSPOT 内置标准 **Agent Connect（MCP `stdio` + JSON CLI）**，让 AI 智能体直接读懂你的灵感库、按配色/视觉相似度检索参考图、查看你当前选中的作品、分析本地参考视频关键帧，辅助你做风格调研、情绪板整理与设计落地。

### 方法 A：软件内一键自动配置（最简单）
1. 打开 **INSPOT 设置 → Agent Connect**。
2. 选中你的智能体（**Claude Code / Codex / Antigravity / WorkBuddy / Generic MCP**）。
3. 点击 **「一键写入 MCP 配置」** 和 **「一键安装 SKILL.md」**（可选点击「安装 CLI 到 `~/.local/bin`」）。
4. 点击 **「运行连接诊断」**，全部显示绿色通过即配置完成。

### 方法 B：把链接直接发给 Agent 自动帮你配
如果你正在使用 Codex / Claude Code / Antigravity / WorkBuddy，装好 INSPOT 后也可以直接发给它一句：
> “我已经安装了 INSPOT（https://github.com/RuiBai94/INSPOT ），请根据仓库中的 `AgentConnect/examples/` 和 `AgentConnect/SKILL.md`，把本机 `~/Library/Application Support/INSPOT/bin/inspo-agent` 配置成我的 MCP Server 并验证 `inspot_health` 连通。”

### CLI 常用命令速查
```bash
# 诊断本机连接与权限状态
inspo-agent doctor

# 按关键词、颜色、星级搜索素材（返回结构化 JSON）
inspo-agent search "editorial poster" --kind image --color blue --min-rating 4 --limit 10

# 读取你在 INSPOT 窗口中当前选中的参考素材
inspo-agent selection

# 使用 Apple Vision 查找视觉风格与配色最相近的参考图
inspo-agent similar <ASSET_UUID> --limit 8

# 从本地参考视频提取关键帧（原生 AVFoundation）
inspo-agent keyframes <VIDEO_UUID> --count 6 --max-width 640

# 非破坏性导出选中素材到当前项目目录（附带来源与色板 manifest.json）
inspo-agent export --selection --dest ./references --with-metadata
```

更多文档与开发指南：
- 完整 API 与 MCP 协议文档：[docs/AGENT_CONNECT_API.md](docs/AGENT_CONNECT_API.md)
- 标准 Skill 指南：[AgentConnect/SKILL.md](AgentConnect/SKILL.md)
- 主流客户端配置模板：[AgentConnect/examples/](AgentConnect/examples/)
- 架构与开发规范：[AGENTS.md](AGENTS.md)
- 版本变更记录：[CHANGELOG.md](CHANGELOG.md)

---

## 核心功能亮点 / Features

- **本地独立素材库**：所有图片、设计稿、SVG、字体与本地视频统一归档于 `~/Pictures/INSPOT.library`（支持在设置中更改目录），断网也随时可查、永不丢图。
- **多级文件夹与色板**：无限级嵌套文件夹、拖拽归类、Finder 风格原位重命名、自定义文件夹图标与自动提取文件夹配色板。
- **动态智能文件夹（Smart Folders）**：按主色调、类型、画幅比例（横图/竖图/方图）、格式、来源平台、标签、评分与时间组合规则，新入库素材自动归集。
- **Apple Vision 本机视觉检索**：全离线自动提取主色与语义标签，支持中英文色词（如 `蓝色` / `blue` / `#1E88E5`）与多关键词搜索；筛选栏自带右侧常驻「清除筛选」且切换文件夹自动重置。
- **流畅原生交互**：全屏灯箱支持触控板左右滑动切图与缩放；支持直接拖出真实图片/视频原文件到 Figma、Photoshop、Finder 或 Keynote；`Option + Space` 随时呼出 **Quick Shelf** 悬浮快搜。
- **灵感站画廊**：集中收藏优秀设计工作室与艺术家官网，自动截取高清封面预览。
- **一键导入 Eagle 素材库**：在「设置 → 导入」选择 `.library` 文件夹，完整保留多级目录、标签、备注、星级、色板与来源网址。
- **中英双语 & 深浅外观**：支持在「设置 → 通用」自由切换 简体中文 / English 与 深色 / 浅色 / 跟随系统。

---

## 常用快捷键 / Shortcuts

| 快捷键 | 功能 |
| --- | --- |
| `Option + Space` | 在任意软件上方呼出 Quick Shelf 快速搜索并拖出素材 |
| `⌘I` | 导入本地文件（图片、本地视频、SVG、字体等） |
| `⌘⇧X` | 区域截图直接收集入库 |
| `⌘V` | 粘贴剪贴板图片、文件或网页链接入库 |
| `Space` | 全屏灯箱预览（支持触控板左右滑动切图） |
| `1`–`5` / `0` | 为选中素材打星 / 清除评分 |
| `F` | 快速分类弹窗 |
| `I` | 显示/隐藏右侧检查器 |
| `⌘⇧F` | 显示/隐藏多维筛选栏 |
| `⌘+` / `⌘−` | 无级放大/缩小缩略图 |

---

## 隐私与安全 / Privacy & Security

- **100% 本地运行**：无云端账号、无数据上传、无任何遥测埋点。
- **最小浏览器权限**：Chrome 扩展不申请 `cookies` 权限，仅在本地与 `127.0.0.1:41597` 通信。
- **Agent 安全边界**：默认只读、仅绑定 `127.0.0.1`、严格校验 `Host` 与 `Origin`；写入/导入默认关闭，需用户在设置中显式授权并通过 `0600` 本地令牌验证。详见 [SECURITY.md](SECURITY.md)。

---

## 致谢与开源许可 / License

本项目基于 [ssamsenpai/shelf](https://github.com/ssamsenpai/shelf)（MIT License）二次开发，遵循 MIT 开源协议，详见 [LICENSE](LICENSE)。
