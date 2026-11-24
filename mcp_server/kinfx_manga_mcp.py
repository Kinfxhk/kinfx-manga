#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""KinFx Manga MCP Server (Open Source Edition).

Allows AI agents (Claude Desktop, Cursor, Hermes Agent) to manage the iPad Pro
manga bookshelf, import/export backups, and register custom manga sources via MCP.
"""

from __future__ import annotations

import json
import os
from typing import Any
import urllib.parse
import urllib.request

try:
    from fastmcp import FastMCP
except ImportError:
    from mcp.server.fastmcp import FastMCP

mcp = FastMCP("kinfx-manga")

SERVER_URL = os.environ.get("KINFX_MANGA_SERVER", "http://127.0.0.1:8900").rstrip("/")


def _api_get(path: str, params: dict[str, Any] | None = None) -> dict[str, Any]:
    qs = ("?" + urllib.parse.urlencode(params)) if params else ""
    req = urllib.request.Request(f"{SERVER_URL}{path}{qs}", headers={"Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.loads(r.read().decode("utf-8"))


def _api_request(method: str, path: str, body: dict[str, Any] | None = None, params: dict[str, Any] | None = None) -> dict[str, Any]:
    qs = ("?" + urllib.parse.urlencode(params)) if params else ""
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req = urllib.request.Request(
        f"{SERVER_URL}{path}{qs}",
        data=data,
        headers={"Content-Type": "application/json", "Accept": "application/json"},
        method=method,
    )
    with urllib.request.urlopen(req, timeout=25) as r:
        return json.loads(r.read().decode("utf-8"))


@mcp.tool()
def manga_list_sources() -> dict[str, Any]:
    """List all custom manga sources registered in the KinFx Manga server."""
    return _api_get("/manga/api/sources")


@mcp.tool()
def manga_add_custom_source(
    id: str,
    name: str,
    domain: str,
    badge: str = "自訂源",
    list_url: str = "",
    search_url: str = "",
    card_regex: str = "",
) -> dict[str, Any]:
    """Register a new custom manga source dynamically."""
    return _api_request(
        "POST",
        "/manga/api/custom-sources",
        {
            "id": id,
            "name": name,
            "domain": domain,
            "badge": badge,
            "list_url": list_url,
            "search_url": search_url,
            "card_regex": card_regex,
        },
    )


@mcp.tool()
def manga_remove_custom_source(source_id: str) -> dict[str, Any]:
    """Remove a registered custom manga source by its ID."""
    return _api_request("DELETE", f"/manga/api/custom-sources/{source_id}")


@mcp.tool()
def manga_search(query: str, source: str = "") -> dict[str, Any]:
    """Search across registered custom manga sources."""
    return _api_get("/manga/api/list", {"source": source, "q": query, "page": 1})


@mcp.tool()
def manga_list_bookshelf(folder: str = "") -> dict[str, Any]:
    """List all bookmarked manga and category folders on the iPad Pro bookshelf."""
    lib = _api_get("/manga/api/library")
    if folder:
        lib["bookmarks"] = [b for b in (lib.get("bookmarks") or []) if b.get("categoryFolder") == folder]
    return lib


@mcp.tool()
def manga_add_bookmark(
    source: str,
    comic_id: str,
    title: str,
    folder: str = "重點收藏",
    author: str = "",
    cover: str = "",
) -> dict[str, Any]:
    """Add a manga to a specific category folder on the iPad Pro bookshelf."""
    return _api_request(
        "POST",
        "/manga/api/library/bookmark",
        {"source": source, "id": comic_id, "title": title, "folder": folder, "author": author, "cover": cover},
    )


@mcp.tool()
def manga_remove_bookmark(source: str, comic_id: str) -> dict[str, Any]:
    """Remove a manga from the iPad Pro bookshelf."""
    return _api_request("DELETE", "/manga/api/library/bookmark", params={"source": source, "id": comic_id})


@mcp.tool()
def manga_organize_bookshelf(
    add_folders: list[str] | None = None,
    remove_folders: list[str] | None = None,
    moves: list[dict[str, str]] | None = None,
) -> dict[str, Any]:
    """Create/remove category folders or batch-move books between folders."""
    return _api_request(
        "POST",
        "/manga/api/library/organize",
        {"add_folders": add_folders or [], "remove_folders": remove_folders or [], "moves": moves or []},
    )


@mcp.tool()
def manga_export_backup() -> dict[str, Any]:
    """Export the entire bookshelf, folders, reading progress, and custom sources as a portable JSON bundle."""
    return _api_get("/manga/api/backup/export")


@mcp.tool()
def manga_import_backup(bundle: dict[str, Any]) -> dict[str, Any]:
    """Import a portable JSON backup bundle (folders, bookmarks, and customSources)."""
    return _api_request("POST", "/manga/api/backup/import", bundle)


if __name__ == "__main__":
    mcp.run()
