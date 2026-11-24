<p align="center">
  <img src="docs/app_icon.png" width="148" height="148" alt="KinFx Manga Icon" />
</p>

<h1 align="center">KinFx Manga for iPad Pro</h1>

<p align="center">
  <strong>A native iPadOS 18+ SwiftUI manga &amp; webtoon reader engineered with Apple HIG aesthetics, source-agnostic JSON import/export, and full Model Context Protocol (MCP) automation.</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Platform-iPadOS_18%2B-0A0C10?style=flat-square&logo=apple" />
  <img src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift" />
  <img src="https://img.shields.io/badge/Protocol-MCP_Ready-6E56CF?style=flat-square" />
  <img src="https://img.shields.io/badge/License-MIT-22C55E?style=flat-square" />
</p>

---

## Overview

**KinFx Manga** is a pure SwiftUI / UIKit comic and webtoon reader designed specifically for **iPad Pro (11-inch & 13-inch)**. Inspired by Apple Books and Apple TV+ dark-mode design language (`#0A0C10` deep obsidian surfaces, `.ultraThinMaterial` translucent chrome, and pure SF Symbols), it focuses on 120Hz fluid gestures, zero-lag page preloading, and AI-assisted library management via **MCP (Model Context Protocol)**.

> **Legal & Clean Architecture Notice:**
> This repository is **100% source-agnostic** and ships with **zero pre-bundled third-party scrapers or copyrighted content**. Users bring their own sources and libraries via portable JSON import/export bundles or register custom sources dynamically through the built-in MCP server.

---

## Key Features

### 1. Apple HIG iPad Pro Reading Experience
- **4 Reading Modes**:
  - **RTL Paged (日漫右至左)** — Native 120Hz paging with cover-page alignment.
  - **Two-Page Spread RTL (iPad 雙頁跨頁)** — Side-by-side spread pairing with a *"Solo First Page (首頁單獨顯示)"* toggle so double-page spreads never misalign.
  - **Vertical Webtoon (垂直條漫)** — Continuous vertical strip with two specialized iPad Pro sizing modes:
    - **Fit-Height Mode (`跟高度 · 單頁適配螢幕高`)**: Scales each vertical page to fit comfortably within 92% of the iPad Pro viewport height instead of stretching edge-to-edge.
    - **Custom Width Ratio (`自訂頁寬比例 45%–100%`)**: Live slider + quick presets (`50%`, `65%`, `80%`, `100%`) with configurable page gaps (`0pt`, `6pt`, `16pt`).
  - **LTR Paged (美漫左至右)**.
- **Full iPadOS Gestures & Hardware Keyboard**:
  - 1-finger horizontal swipe page turning + left/right 25% edge tap zones (center 50% toggles HUD).
  - 2-finger pinch-to-zoom (`1.0x–4.5x`) + 1-finger pan when zoomed + double-tap `2.5x` smart zoom at tap location.
  - 1-finger vertical pull-down (`>90pt`) to dismiss the reader.
  - Full **Magic Keyboard** support (`←`, `→`, `↑`, `↓`, `Space`) and hands-free auto-advance timer.
- **Zero-Lag 220MB RAM Pre-Decoder (`MangaImageMemoryCache`)**:
  - Pre-fetches and decodes (`UIImage.preparingForDisplay()`) up to **10 pages ahead + 2 pages behind** in background threads so scrolling and page flips never stutter.

### 2. Bookshelf & Exact Page Resume
- **Uniform 3:4 Poster Grid**: Strictly aligned 3:4 cards with 2-to-6 column density control (via toolbar slider or direct **2-finger pinch gesture** on the bookshelf).
- **Sort by Website Update Date (`最新更新`)**: Sorts strictly by upstream chapter release date (`YYYY-MM-DD`), alongside `最近閱讀`, `最新收藏`, `書名`, and `圖源`.
- **Per-Chapter Page Memory (`chapterProgress`)**: Remembers the exact page index (`P.XX`) for every chapter and automatically scrolls/jumps back to that exact page on resume.

### 3. Portable JSON Import / Export (Bring Your Own Sources)
- In the **「圖源與備份 (Sources & Backup)」** tab, you can:
  - **Export** your entire bookshelf, custom folders, reading progress, and custom source definitions to a single JSON bundle (or copy directly to the clipboard).
  - **Import** any JSON backup bundle or custom source definition in one tap.
  - See [`examples/sample_backup_bundle.json`](examples/sample_backup_bundle.json) for the schema.

### 4. Model Context Protocol (MCP) Integration
Comes with a ready-to-use FastMCP server ([`mcp_server/kinfx_manga_mcp.py`](mcp_server/kinfx_manga_mcp.py)) so Claude Desktop, Cursor, or Hermes Agent can manage your iPad Pro library directly:
- `manga_list_sources` / `manga_add_custom_source` / `manga_remove_custom_source`
- `manga_search`
- `manga_list_bookshelf` / `manga_add_bookmark` / `manga_remove_bookmark`
- `manga_organize_bookshelf` (create/rename folders, batch-move books)
- `manga_export_backup` / `manga_import_backup`

---

## Project Structure

```text
.
├── KinFxManga.xcodeproj/        # Xcode 16+ / Swift 6 iPadOS project
├── KinFxManga/
│   ├── KinFxMangaApp.swift      # Root TabView (.sidebarAdaptable)
│   ├── MangaModelsAndStore.swift# Codable models, API client, Library & Download stores
│   ├── LibraryAndExploreViews.swift # Bookshelf, Explore, Global Search & Detail sheet
│   ├── ReaderAndCookieViews.swift   # 4-mode Reader, RAM cache, Import/Export & Cookie Browser
│   └── Assets.xcassets/         # Dark-mode iPad Pro AppIcon set
├── server/
│   └── app.py                   # Clean, source-agnostic FastAPI reference server
├── mcp_server/
│   └── kinfx_manga_mcp.py       # FastMCP server for AI agent automation
└── examples/
    └── sample_backup_bundle.json# Example portable backup & custom source JSON
```

---

## Quick Start

### 1. Run the Reference Backend Server (Optional, for MCP & Multi-Device Sync)
```bash
pip install fastapi uvicorn fastmcp pillow
uvicorn server.app:app --host 0.0.0.0 --port 8900
```

### 2. Connect the MCP Server to Claude / Cursor / Hermes
Add to your MCP configuration:
```json
{
  "mcpServers": {
    "kinfx-manga": {
      "command": "python3",
      "args": ["/path/to/kinfx-manga/mcp_server/kinfx_manga_mcp.py"],
      "env": {
        "KINFX_MANGA_SERVER": "http://127.0.0.1:8900"
      }
    }
  }
}
```

### 3. Build & Install on iPad Pro
1. Open `KinFxManga.xcodeproj` in **Xcode 16+**.
2. Select your Development Team under **Signing & Capabilities**.
3. Connect your iPad Pro and press **Run (`⌘R`)**.

---

## License

Released under the [MIT License](LICENSE).
