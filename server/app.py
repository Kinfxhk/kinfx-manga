#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""KinFx Manga — Clean, Source-Agnostic Reference Backend (FastAPI).

This open-source server ships with ZERO pre-bundled third-party scrapers.
Users can:
  - Import & export custom source definitions (`custom_sources.json`)
  - Import & export bookshelf backups (`library.json`)
  - Manage folders, bookmarks, and reading progress via the iPad Pro app or MCP tools
  - Optionally enable local AI Manga Translation & Typesetting (via any OpenAI-compatible VLM endpoint)
"""

from __future__ import annotations

from datetime import datetime
import hashlib
import html as htmlmod
import io
import json
import math
import os
from pathlib import Path
import re
import threading
import time
from urllib.parse import quote
import urllib.request

from fastapi import FastAPI, Body, Query
from fastapi.responses import JSONResponse, Response

app = FastAPI(title="KinFx Manga Server (Open Source Edition)")

DATA_DIR = Path(os.environ.get("KINFX_MANGA_DATA", Path.home() / ".local/share/kinfx-manga-oss"))
DATA_DIR.mkdir(parents=True, exist_ok=True)
CUSTOM_SOURCES_PATH = DATA_DIR / "custom_sources.json"
LIBRARY_PATH = DATA_DIR / "library.json"
COOKIES_PATH = DATA_DIR / "site_cookies.json"
IMG_CACHE_DIR = DATA_DIR / "img_cache"
IMG_CACHE_DIR.mkdir(parents=True, exist_ok=True)

DEFAULT_FOLDERS = ["重點收藏", "追緊連載", "奇幻・冒險", "科幻・懸疑", "戀愛・校園", "輕鬆・日常", "已完結經典"]
_LOCK = threading.Lock()


def _strip_emoji(s: str) -> str:
    return re.sub(r"[\U0001F300-\U0001FAFF\u2600-\u27BF]+", "", s or "").strip()


def _clean_html(text: str) -> str:
    return htmlmod.unescape(re.sub(r"<[^>]+>", "", text or "")).strip()


def _load_custom_sources() -> list[dict]:
    if not CUSTOM_SOURCES_PATH.exists():
        return []
    try:
        return json.loads(CUSTOM_SOURCES_PATH.read_text(encoding="utf-8"))
    except Exception:
        return []


def _save_custom_sources(sources: list[dict]) -> None:
    tmp = CUSTOM_SOURCES_PATH.with_suffix(".tmp")
    tmp.write_text(json.dumps(sources, ensure_ascii=False, indent=2), encoding="utf-8")
    tmp.replace(CUSTOM_SOURCES_PATH)


def _load_library() -> dict:
    if not LIBRARY_PATH.exists():
        return {"folders": list(DEFAULT_FOLDERS), "bookmarks": [], "mcp_log": []}
    try:
        d = json.loads(LIBRARY_PATH.read_text(encoding="utf-8"))
        folders = [_strip_emoji(f) for f in (d.get("folders") or DEFAULT_FOLDERS)]
        folders = [f for f in dict.fromkeys(folders) if f] or list(DEFAULT_FOLDERS)
        bms = d.get("bookmarks") or []
        return {"folders": folders, "bookmarks": bms, "mcp_log": (d.get("mcp_log") or [])[:50]}
    except Exception:
        return {"folders": list(DEFAULT_FOLDERS), "bookmarks": [], "mcp_log": []}


def _save_library(lib: dict) -> None:
    tmp = LIBRARY_PATH.with_suffix(".tmp")
    tmp.write_text(json.dumps(lib, ensure_ascii=False, indent=2), encoding="utf-8")
    tmp.replace(LIBRARY_PATH)


def _append_mcp_log(lib: dict, action: str, detail: str) -> None:
    logs = lib.setdefault("mcp_log", [])
    logs.insert(0, {"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "action": action, "detail": detail})
    del logs[50:]


def _http_get(url: str, referer: str = "", timeout: int = 15) -> bytes:
    headers = {
        "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
    }
    if referer:
        headers["Referer"] = referer
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


def _custom_list(src_cfg: dict, category: str, page: int, query: str) -> list[dict]:
    if src_cfg.get("static_items"):
        items = src_cfg["static_items"]
        if query:
            items = [x for x in items if query.lower() in (x.get("title", "") + " " + " ".join(x.get("tags") or [])).lower()]
        return items

    sid = src_cfg["id"]
    dom = src_cfg.get("domain", "").rstrip("/")
    if query and src_cfg.get("search_url"):
        url = src_cfg["search_url"].format(q=quote(query), page=page, category=category)
    else:
        url = (src_cfg.get("list_url") or dom).format(page=page, category=category, q=quote(query))
    raw_html = _http_get(url, referer=dom + "/").decode("utf-8", errors="ignore")
    pat = src_cfg.get("card_regex") or r'href="[^"]*?/(\d+)/?"[^>]*>.*?<img[^>]+src="([^"]+)"[^>]*alt="([^"]+)"'
    items = []
    seen = set()
    for m in re.finditer(pat, raw_html, re.S):
        groups = m.groups()
        if len(groups) < 3:
            continue
        cid, cover, title = groups[0], groups[1], _clean_html(groups[2])
        if cid in seen or not title:
            continue
        seen.add(cid)
        if cover.startswith("//"):
            cover = "https:" + cover
        elif cover.startswith("/"):
            cover = dom + cover
        items.append({
            "id": cid,
            "source": sid,
            "title": title,
            "subtitle": src_cfg.get("name", sid),
            "updated_at": time.strftime("%Y-%m-%d"),
            "cover": f"/manga/api/img?source={sid}&referer={quote(dom + '/')}&url={quote(cover)}",
            "raw_cover": cover,
            "tags": [src_cfg.get("name", sid)],
            "language": "中文",
        })
    return items


@app.get("/api/health")
def api_health():
    return {"ok": True, "service": "kinfx-manga-oss"}


@app.get("/manga/api/sources")
def api_sources():
    return {"ok": True, "sources": _load_custom_sources()}


@app.get("/manga/api/custom-sources")
def api_get_custom_sources():
    return {"ok": True, "custom_sources": _load_custom_sources()}


@app.post("/manga/api/custom-sources")
def api_add_custom_source(body: dict = Body(...)):
    sid = re.sub(r"[^a-zA-Z0-9_-]", "", (body.get("id") or "").strip().lower())
    name = _strip_emoji(body.get("name") or sid)
    domain = (body.get("domain") or "").strip().rstrip("/")
    if not sid or not domain:
        return JSONResponse({"ok": False, "error": "id and domain are required"}, 400)
    entry = {
        "id": sid,
        "name": name,
        "badge": _strip_emoji(body.get("badge") or "自訂源"),
        "adult": bool(body.get("adult", False)),
        "domain": domain,
        "list_url": body.get("list_url") or f"{domain}/?page={{page}}",
        "search_url": body.get("search_url") or f"{domain}/search?q={{q}}&page={{page}}",
        "card_regex": body.get("card_regex") or "",
        "categories": body.get("categories") or [{"id": "latest", "title": "最新更新"}],
        "static_items": body.get("static_items") or [],
        "has_cookies": False,
        "cookie_count": 0,
        "custom": True,
    }
    with _LOCK:
        sources = [x for x in _load_custom_sources() if x.get("id") != sid]
        sources.append(entry)
        _save_custom_sources(sources)
        lib = _load_library()
        _append_mcp_log(lib, "新增漫畫源", f"{name} ({domain})")
        _save_library(lib)
    return {"ok": True, "source": entry, "total_custom": len(sources)}


@app.delete("/manga/api/custom-sources/{source_id}")
def api_delete_custom_source(source_id: str):
    with _LOCK:
        sources = _load_custom_sources()
        kept = [x for x in sources if x.get("id") != source_id]
        _save_custom_sources(kept)
    return {"ok": True, "deleted": len(sources) - len(kept)}


@app.get("/manga/api/list")
def api_list(source: str = Query(""), category: str = Query("latest"), page: int = Query(1, ge=1), q: str = Query("")):
    custom = next((x for x in _load_custom_sources() if x.get("id") == source), None)
    if not custom:
        return {"ok": True, "source": source, "page": page, "items": []}
    try:
        items = _custom_list(custom, category, page, q)
        return {"ok": True, "source": source, "page": page, "items": items}
    except Exception as exc:
        return {"ok": False, "error": str(exc), "items": []}


@app.get("/manga/api/detail")
def api_detail(source: str = Query(...), id: str = Query(...)):
    lib = _load_library()
    for b in lib.get("bookmarks") or []:
        it = b.get("item") or {}
        if it.get("source") == source and str(it.get("id")) == str(id):
            return {
                "ok": True,
                "detail": {
                    **it,
                    "chapters": it.get("chapters") or [{"id": id, "title": "第 1 話", "updated_at": it.get("updated_at") or ""}],
                },
            }
    return {
        "ok": True,
        "detail": {
            "id": id,
            "source": source,
            "title": id,
            "subtitle": source,
            "author": "未知作者",
            "authors": ["未知作者"],
            "updated_at": time.strftime("%Y-%m-%d"),
            "status": "連載中",
            "cover": "",
            "tags": [],
            "chapters": [{"id": id, "title": "第 1 話", "updated_at": time.strftime("%Y-%m-%d")}],
        },
    }


@app.get("/manga/api/pages")
def api_pages(source: str = Query(...), chapter_id: str = Query(...)):
    return {"ok": True, "source": source, "chapter_id": chapter_id, "pages": []}


@app.get("/manga/api/img")
def api_img(source: str = Query("custom"), url: str = Query(...), referer: str | None = Query(None)):
    cache_key = hashlib.sha256(f"{source}_{url}".encode()).hexdigest()[:28] + ".jpg"
    cache_file = IMG_CACHE_DIR / cache_key
    if cache_file.exists() and cache_file.stat().st_size > 200:
        return Response(content=cache_file.read_bytes(), media_type="image/jpeg")
    try:
        raw = _http_get(url, referer=referer or "")
        cache_file.write_bytes(raw)
        return Response(content=raw, media_type="image/jpeg")
    except Exception:
        return Response(status_code=404)


@app.get("/manga/api/library")
def api_get_library():
    return {"ok": True, **_load_library()}


def _read_time(bookmark: dict) -> float:
    value = bookmark.get("lastReadAt")
    if isinstance(value, (float, int)):
        return value
    if isinstance(value, str):
        try:
            return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
        except (ValueError, OverflowError, OSError):
            pass
    return -math.inf


@app.post("/manga/api/library/sync")
def api_sync_library(body: dict = Body(...)):
    with _LOCK:
        lib = _load_library()
        client_folders = [_strip_emoji(f) for f in (body.get("folders") or []) if _strip_emoji(f)]
        lib["folders"] = list(dict.fromkeys(lib["folders"] + client_folders))
        by_key = {f"{(b.get('item') or {}).get('source')}|{(b.get('item') or {}).get('id')}": b for b in lib["bookmarks"]}
        for cb in (body.get("bookmarks") or []):
            it = cb.get("item") or {}
            k = f"{it.get('source', '')}|{it.get('id', '')}"
            if k == "|":
                continue
            if k not in by_key:
                by_key[k] = cb
            else:
                srv = by_key[k]
                # A reader can deliberately move backwards. Keep the latest resume position.
                srv_cp = srv.get("chapterProgress") or {}
                client_cp = cb.get("chapterProgress") or {}
                if _read_time(cb) > _read_time(srv):
                    for field in ("lastReadAt", "lastChapterID", "lastChapterTitle", "lastPageIndex", "totalPages"):
                        if field in cb:
                            srv[field] = cb[field]
                    if it.get("subtitle"):
                        srv["item"]["subtitle"] = it["subtitle"]
                    srv["chapterProgress"] = {**srv_cp, **client_cp}
                else:
                    srv["chapterProgress"] = {**client_cp, **srv_cp}
        lib["bookmarks"] = list(by_key.values())
        _save_library(lib)
    return {"ok": True, **lib}


@app.post("/manga/api/library/bookmark")
def api_add_bookmark(body: dict = Body(...)):
    source = (body.get("source") or "custom").strip()
    cid = str(body.get("id") or body.get("comic_id") or "").strip()
    folder = _strip_emoji(body.get("folder") or DEFAULT_FOLDERS[0]) or DEFAULT_FOLDERS[0]
    item = body.get("item") or {
        "id": cid,
        "source": source,
        "title": body.get("title") or cid,
        "subtitle": body.get("subtitle") or source,
        "author": body.get("author") or "",
        "updated_at": body.get("updated_at") or time.strftime("%Y-%m-%d"),
        "cover": body.get("cover") or "",
        "tags": body.get("tags") or [],
        "language": "中文",
    }
    now_iso = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    bm = {
        "item": item,
        "categoryFolder": folder,
        "addedAt": now_iso,
        "lastReadAt": None,
        "lastChapterID": None,
        "lastChapterTitle": None,
        "lastPageIndex": 0,
        "totalPages": 0,
        "chapterProgress": {},
    }
    with _LOCK:
        lib = _load_library()
        if folder not in lib["folders"]:
            lib["folders"].append(folder)
        key = f"{item['source']}|{item['id']}"
        kept = [b for b in lib["bookmarks"] if f"{(b.get('item') or {}).get('source')}|{(b.get('item') or {}).get('id')}" != key]
        kept.insert(0, bm)
        lib["bookmarks"] = kept
        _append_mcp_log(lib, "加入書櫃", f"《{item['title']}》 → [{folder}]")
        _save_library(lib)
    return {"ok": True, "bookmark": bm, "total_bookmarks": len(lib["bookmarks"])}


@app.delete("/manga/api/library/bookmark")
def api_remove_bookmark(source: str = Query(...), id: str = Query(...)):
    key = f"{source}|{id}"
    with _LOCK:
        lib = _load_library()
        before = len(lib["bookmarks"])
        lib["bookmarks"] = [
            b for b in lib["bookmarks"]
            if f"{(b.get('item') or {}).get('source')}|{(b.get('item') or {}).get('id')}" != key
        ]
        _save_library(lib)
    return {"ok": True, "removed": before - len(lib["bookmarks"])}


@app.post("/manga/api/library/organize")
def api_organize_library(body: dict = Body(default={})):
    with _LOCK:
        lib = _load_library()
        for f in (body.get("add_folders") or []):
            cf = _strip_emoji(f)
            if cf and cf not in lib["folders"]:
                lib["folders"].append(cf)
        for rf in (body.get("remove_folders") or []):
            crf = _strip_emoji(rf)
            lib["folders"] = [x for x in lib["folders"] if x != crf]
        move_map = {}
        for m in (body.get("moves") or []):
            cid = m.get("composite_id") or f"{m.get('source', '')}|{m.get('id', '')}"
            tf = _strip_emoji(m.get("folder") or "")
            if cid and tf:
                move_map[cid] = tf
                if tf not in lib["folders"]:
                    lib["folders"].append(tf)
        moved = 0
        for b in lib["bookmarks"]:
            it = b.get("item") or {}
            k = f"{it.get('source', '')}|{it.get('id', '')}"
            if k in move_map:
                b["categoryFolder"] = move_map[k]
                moved += 1
        _save_library(lib)
    return {"ok": True, "moved": moved, **lib}


@app.post("/manga/api/library/refresh-updates")
def api_refresh_updates(body: dict = Body(default={})):
    lib = _load_library()
    return {"ok": True, "refreshed": 0, **lib}


@app.get("/manga/api/backup/export")
def api_export_backup():
    lib = _load_library()
    return {
        "version": 1,
        "exportedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "folders": lib["folders"],
        "bookmarks": lib["bookmarks"],
        "customSources": _load_custom_sources(),
    }


@app.post("/manga/api/backup/import")
def api_import_backup(body: dict = Body(...)):
    with _LOCK:
        lib = _load_library()
        for f in (body.get("folders") or []):
            cf = _strip_emoji(f)
            if cf and cf not in lib["folders"]:
                lib["folders"].append(cf)
        by_key = {f"{(b.get('item') or {}).get('source')}|{(b.get('item') or {}).get('id')}": b for b in lib["bookmarks"]}
        added_books = 0
        for bm in (body.get("bookmarks") or []):
            it = bm.get("item") or {}
            k = f"{it.get('source', '')}|{it.get('id', '')}"
            if k != "|" and k not in by_key:
                by_key[k] = bm
                added_books += 1
        lib["bookmarks"] = list(by_key.values())
        _save_library(lib)

        sources = _load_custom_sources()
        src_by_id = {s.get("id"): s for s in sources}
        added_sources = 0
        for cs in (body.get("customSources") or body.get("custom_sources") or []):
            sid = cs.get("id")
            if sid and sid not in src_by_id:
                src_by_id[sid] = cs
                added_sources += 1
        _save_custom_sources(list(src_by_id.values()))
    return {"ok": True, "imported_books": added_books, "imported_sources": added_sources}
