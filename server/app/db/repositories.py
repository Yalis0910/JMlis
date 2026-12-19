import contextlib
import json
import sqlite3
import threading
import time
import uuid
from typing import Any, Dict, List, Optional, Set
from urllib.parse import parse_qsl, urlencode, urlsplit

import aiosqlite

from app.db.database import Database, db as default_db


def sanitize_sync_cover_url(raw_url: Any) -> str:
    """将本地服务端媒体/书库封面地址规范化为无主机与无 token 的相对路径。"""
    raw = str(raw_url or "").strip()
    if not raw:
        return ""
    parsed = urlsplit(raw)
    path = parsed.path or ""
    if not (path.startswith("/api/v2/media/") or path.startswith("/api/v2/library/")):
        return raw
    kept_params = [(k, v) for k, v in parse_qsl(parsed.query, keep_blank_values=True) if k.lower() != "token"]
    query = urlencode(kept_params)
    return f"{path}?{query}" if query else path


def _clamp_scroll_ratio(raw: Any) -> float:
    try:
        val = float(raw or 0.0)
    except (TypeError, ValueError):
        return 0.0
    if val != val:  # NaN guard
        return 0.0
    return max(0.0, min(1.0, val))


def _sanitize_row_cover(row_dict: Dict[str, Any]) -> Dict[str, Any]:
    if "cover_url" in row_dict:
        row_dict["cover_url"] = sanitize_sync_cover_url(row_dict.get("cover_url"))
    if "scroll_ratio" in row_dict:
        row_dict["scroll_ratio"] = _clamp_scroll_ratio(row_dict.get("scroll_ratio"))
    return row_dict


class HistoryRepository:
    def __init__(self, database: Database = default_db):
        self.db = database

    @staticmethod
    def _normalize_row(row: aiosqlite.Row) -> Dict[str, Any]:
        d = _sanitize_row_cover(dict(row))
        lib_from_jmlis = d.pop("lib_from_jmlis", None)
        lib_format = d.pop("lib_format", None)
        if lib_from_jmlis is not None:
            d["from_jmlis"] = bool(lib_from_jmlis)
            d["local_format"] = lib_format or None
        else:
            d["from_jmlis"] = None
            d["local_format"] = None
        return d

    async def list_history(self, limit: int = 100) -> List[Dict[str, Any]]:
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            cursor = await conn.execute(
                """
                SELECT h.album_id, h.photo_id, h.source, h.title, h.chapter_title, h.cover_url,
                       h.page_index, h.total_pages, h.scroll_ratio, h.updated_at, h.deleted,
                       l.from_jmlis AS lib_from_jmlis, l.format AS lib_format
                FROM reading_history h
                LEFT JOIN local_library l ON h.album_id = l.album_id
                WHERE h.deleted = 0
                ORDER BY h.updated_at DESC
                LIMIT ?
                """,
                (limit,),
            )
            rows = await cursor.fetchall()
            return [self._normalize_row(r) for r in rows]

    async def list_all_including_deleted(self, since_ms: int = 0) -> List[Dict[str, Any]]:
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            cursor = await conn.execute(
                """
                SELECT h.album_id, h.photo_id, h.source, h.title, h.chapter_title, h.cover_url,
                       h.page_index, h.total_pages, h.scroll_ratio, h.updated_at, h.deleted,
                       l.from_jmlis AS lib_from_jmlis, l.format AS lib_format
                FROM reading_history h
                LEFT JOIN local_library l ON h.album_id = l.album_id
                WHERE h.updated_at > ?
                ORDER BY h.updated_at DESC
                """,
                (since_ms,),
            )
            rows = await cursor.fetchall()
            return [self._normalize_row(r) for r in rows]

    async def upsert(self, item: Dict[str, Any]) -> Dict[str, Any]:
        now_ms = int(item.get("updated_at") or time.time() * 1000)
        album_id = str(item["album_id"])
        source = str(item.get("source") or "online")
        if source not in ("online", "local", "offline"):
            source = "online"
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            cur = await conn.execute(
                "SELECT updated_at FROM reading_history WHERE album_id = ?",
                (album_id,),
            )
            existing = await cur.fetchone()
            if existing and existing["updated_at"] > now_ms:
                # LWW: 本地已有更新的记录，保留较新版本
                cur2 = await conn.execute(
                    "SELECT * FROM reading_history WHERE album_id = ?",
                    (album_id,),
                )
                row = await cur2.fetchone()
                return _sanitize_row_cover(dict(row))

            await conn.execute(
                """
                INSERT INTO reading_history (
                    album_id, photo_id, source, title, chapter_title, cover_url,
                    page_index, total_pages, scroll_ratio, updated_at, deleted
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(album_id) DO UPDATE SET
                    photo_id = excluded.photo_id,
                    source = excluded.source,
                    title = CASE WHEN excluded.title != '' THEN excluded.title ELSE reading_history.title END,
                    chapter_title = CASE WHEN excluded.chapter_title != '' THEN excluded.chapter_title ELSE reading_history.chapter_title END,
                    cover_url = CASE WHEN excluded.cover_url != '' THEN excluded.cover_url ELSE reading_history.cover_url END,
                    page_index = excluded.page_index,
                    total_pages = CASE WHEN excluded.total_pages > 0 THEN excluded.total_pages ELSE reading_history.total_pages END,
                    scroll_ratio = excluded.scroll_ratio,
                    updated_at = excluded.updated_at,
                    deleted = excluded.deleted
                """,
                (
                    album_id,
                    str(item.get("photo_id") or album_id),
                    source,
                    item.get("title") or "",
                    item.get("chapter_title") or "",
                    sanitize_sync_cover_url(item.get("cover_url")),
                    int(item.get("page_index") or 0),
                    int(item.get("total_pages") or 0),
                    _clamp_scroll_ratio(item.get("scroll_ratio")),
                    now_ms,
                    1 if item.get("deleted") else 0,
                ),
            )
            await conn.commit()
            cur2 = await conn.execute(
                "SELECT * FROM reading_history WHERE album_id = ?",
                (album_id,),
            )
            row = await cur2.fetchone()
            return _sanitize_row_cover(dict(row))

    async def soft_delete(self, album_id: str) -> None:
        now_ms = int(time.time() * 1000)
        async with self.db.connect() as conn:
            await conn.execute(
                """
                UPDATE reading_history
                SET deleted = 1, updated_at = ?
                WHERE album_id = ?
                """,
                (now_ms, str(album_id)),
            )
            await conn.commit()

    async def clear_all(self) -> None:
        now_ms = int(time.time() * 1000)
        async with self.db.connect() as conn:
            await conn.execute(
                "UPDATE reading_history SET deleted = 1, updated_at = ?",
                (now_ms,),
            )
            await conn.commit()


class DownloadRepository:
    def __init__(self, database: Database = default_db):
        self.db = database

    async def mark_interrupted_on_boot(self) -> None:
        now = time.time()
        async with self.db.connect() as conn:
            await conn.execute(
                """
                UPDATE download_tasks
                SET status = 'failed', error = '服务重启，任务中断', updated_at = ?
                WHERE status = 'running'
                """,
                (now,),
            )
            await conn.commit()

    async def upsert_task(self, task: Dict[str, Any]) -> None:
        async with self.db.connect() as conn:
            await conn.execute(
                """
                INSERT INTO download_tasks (
                    task_id, album_id, photo_id, title, status, download_type, package_mode,
                    progress, completed_count, total_count,
                    current_chapter_index, total_chapters, output_path,
                    error, created_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(task_id) DO UPDATE SET
                    title = excluded.title,
                    status = excluded.status,
                    package_mode = excluded.package_mode,
                    progress = excluded.progress,
                    completed_count = excluded.completed_count,
                    total_count = excluded.total_count,
                    current_chapter_index = excluded.current_chapter_index,
                    total_chapters = excluded.total_chapters,
                    output_path = excluded.output_path,
                    error = excluded.error,
                    updated_at = excluded.updated_at
                """,
                (
                    task["task_id"],
                    str(task["album_id"]),
                    task.get("photo_id"),
                    task.get("title", ""),
                    task.get("status", "pending"),
                    task.get("download_type", "folder"),
                    task.get("package_mode", "album"),
                    int(task.get("progress", 0)),
                    int(task.get("completed_count", 0)),
                    int(task.get("total_count", 0)),
                    int(task.get("current_chapter_index", 0)),
                    int(task.get("total_chapters", 0)),
                    task.get("output_path", ""),
                    task.get("error"),
                    float(task.get("created_at", time.time())),
                    float(task.get("updated_at", time.time())),
                ),
            )
            await conn.commit()

    async def list_tasks(self, limit: int = 200) -> List[Dict[str, Any]]:
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            cur = await conn.execute(
                "SELECT * FROM download_tasks ORDER BY created_at DESC LIMIT ?",
                (limit,),
            )
            return [dict(r) for r in await cur.fetchall()]

    async def get_task(self, task_id: str) -> Optional[Dict[str, Any]]:
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            cur = await conn.execute(
                "SELECT * FROM download_tasks WHERE task_id = ?",
                (task_id,),
            )
            row = await cur.fetchone()
            return dict(row) if row else None

    async def delete_task(self, task_id: str) -> None:
        async with self.db.connect() as conn:
            await conn.execute("DELETE FROM download_tasks WHERE task_id = ?", (task_id,))
            await conn.commit()

    async def clear_finished(self) -> None:
        async with self.db.connect() as conn:
            await conn.execute("DELETE FROM download_tasks WHERE status NOT IN ('running', 'pending')")
            await conn.commit()

    async def list_completed_album_ids(self) -> Set[str]:
        async with self.db.connect() as conn:
            cur = await conn.execute(
                "SELECT DISTINCT album_id FROM download_tasks WHERE status = 'completed'"
            )
            return {str(row[0]).strip() for row in await cur.fetchall() if row[0]}


class LibraryRepository:
    def __init__(self, database: Database = default_db):
        self.db = database

    async def replace_all(self, items: List[Dict[str, Any]]) -> None:
        now = int(time.time())
        rows = [
            (
                str(item["album_id"]),
                item.get("title", ""),
                item.get("author", ""),
                json.dumps(item.get("tags", []), ensure_ascii=False),
                item["path"],
                item.get("format", "folder"),
                int(item.get("chapter_count", 1)),
                int(item.get("page_count", 0)),
                item.get("cover_path", ""),
                int(item.get("size_bytes", 0)),
                1 if item.get("from_jmlis") else 0,
                int(item.get("scanned_at", now)),
            )
            for item in items
        ]
        async with self.db.connect() as conn:
            await conn.execute("DELETE FROM local_library")
            if rows:
                await conn.executemany(
                    """
                    INSERT INTO local_library (
                        album_id, title, author, tags_json, path, format,
                        chapter_count, page_count, cover_path, size_bytes, from_jmlis, scanned_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    rows,
                )
            await conn.commit()

    async def list_items(self) -> List[Dict[str, Any]]:
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            cur = await conn.execute("SELECT * FROM local_library ORDER BY scanned_at DESC, title ASC")
            out = []
            for r in await cur.fetchall():
                d = dict(r)
                d["tags"] = json.loads(d.pop("tags_json", "[]"))
                d["from_jmlis"] = bool(d.get("from_jmlis"))
                out.append(d)
            return out

    async def get_item(self, album_id: str) -> Optional[Dict[str, Any]]:
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            cur = await conn.execute("SELECT * FROM local_library WHERE album_id = ?", (str(album_id),))
            row = await cur.fetchone()
            if not row:
                return None
            d = dict(row)
            d["tags"] = json.loads(d.pop("tags_json", "[]"))
            d["from_jmlis"] = bool(d.get("from_jmlis"))
            return d

    async def delete_item(self, album_id: str) -> None:
        async with self.db.connect() as conn:
            await conn.execute("DELETE FROM local_library WHERE album_id = ?", (str(album_id),))
            await conn.commit()

    async def update_item_meta(
        self,
        album_id: str,
        title: str,
        author: str,
        tags: List[str],
        from_jmlis: Optional[bool] = None,
    ) -> Optional[Dict[str, Any]]:
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            if from_jmlis is None:
                await conn.execute(
                    """
                    UPDATE local_library
                    SET title = ?, author = ?, tags_json = ?
                    WHERE album_id = ?
                    """,
                    (title, author, json.dumps(tags, ensure_ascii=False), str(album_id)),
                )
            else:
                await conn.execute(
                    """
                    UPDATE local_library
                    SET title = ?, author = ?, tags_json = ?, from_jmlis = ?
                    WHERE album_id = ?
                    """,
                    (title, author, json.dumps(tags, ensure_ascii=False), 1 if from_jmlis else 0, str(album_id)),
                )
            await conn.commit()
            cur = await conn.execute("SELECT * FROM local_library WHERE album_id = ?", (str(album_id),))
            row = await cur.fetchone()
            if not row:
                return None
            d = dict(row)
            d["tags"] = json.loads(d.pop("tags_json", "[]"))
            d["from_jmlis"] = bool(d.get("from_jmlis"))
            return d


class BookmarkRepository:
    def __init__(self, database: Database = default_db):
        self.db = database

    async def list_bookmarks(self, album_id: Optional[str] = None, limit: int = 200) -> List[Dict[str, Any]]:
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            if album_id:
                cur = await conn.execute(
                    """
                    SELECT * FROM bookmarks
                    WHERE deleted = 0 AND album_id = ?
                    ORDER BY updated_at DESC
                    LIMIT ?
                    """,
                    (str(album_id), limit),
                )
            else:
                cur = await conn.execute(
                    """
                    SELECT * FROM bookmarks
                    WHERE deleted = 0
                    ORDER BY updated_at DESC
                    LIMIT ?
                    """,
                    (limit,),
                )
            return [_sanitize_row_cover(dict(r)) for r in await cur.fetchall()]

    async def list_all_including_deleted(self, since_ms: int = 0) -> List[Dict[str, Any]]:
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            cur = await conn.execute(
                "SELECT * FROM bookmarks WHERE updated_at > ? ORDER BY updated_at DESC",
                (since_ms,),
            )
            return [_sanitize_row_cover(dict(r)) for r in await cur.fetchall()]

    async def upsert(self, item: Dict[str, Any]) -> Dict[str, Any]:
        now_ms = int(item.get("updated_at") or time.time() * 1000)
        album_id = str(item["album_id"])
        photo_id = str(item["photo_id"])
        page_index = int(item.get("page_index") or 0)
        source = str(item.get("source") or "online")
        if source not in ("online", "local", "offline"):
            source = "online"
        bookmark_id = str(item.get("bookmark_id") or f"{source}:{album_id}:{photo_id}:{page_index}")
        created_at = int(item.get("created_at") or now_ms)

        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            cur = await conn.execute(
                "SELECT updated_at FROM bookmarks WHERE bookmark_id = ?",
                (bookmark_id,),
            )
            existing = await cur.fetchone()
            if existing and existing["updated_at"] > now_ms:
                cur2 = await conn.execute(
                    "SELECT * FROM bookmarks WHERE bookmark_id = ?",
                    (bookmark_id,),
                )
                return _sanitize_row_cover(dict(await cur2.fetchone()))

            await conn.execute(
                """
                INSERT INTO bookmarks (
                    bookmark_id, album_id, photo_id, source, title, chapter_title,
                    cover_url, page_index, note, created_at, updated_at, deleted
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(bookmark_id) DO UPDATE SET
                    title = CASE WHEN excluded.title != '' THEN excluded.title ELSE bookmarks.title END,
                    chapter_title = CASE WHEN excluded.chapter_title != '' THEN excluded.chapter_title ELSE bookmarks.chapter_title END,
                    cover_url = CASE WHEN excluded.cover_url != '' THEN excluded.cover_url ELSE bookmarks.cover_url END,
                    note = excluded.note,
                    updated_at = excluded.updated_at,
                    deleted = excluded.deleted
                """,
                (
                    bookmark_id,
                    album_id,
                    photo_id,
                    source,
                    item.get("title") or "",
                    item.get("chapter_title") or "",
                    sanitize_sync_cover_url(item.get("cover_url")),
                    page_index,
                    item.get("note") or "",
                    created_at,
                    now_ms,
                    1 if item.get("deleted") else 0,
                ),
            )
            await conn.commit()
            cur2 = await conn.execute(
                "SELECT * FROM bookmarks WHERE bookmark_id = ?",
                (bookmark_id,),
            )
            return _sanitize_row_cover(dict(await cur2.fetchone()))

    async def soft_delete(self, bookmark_id: str) -> None:
        now_ms = int(time.time() * 1000)
        async with self.db.connect() as conn:
            await conn.execute(
                "UPDATE bookmarks SET deleted = 1, updated_at = ? WHERE bookmark_id = ?",
                (now_ms, bookmark_id),
            )
            await conn.commit()


class ShelfRepository:
    def __init__(self, database: Database = default_db):
        self.db = database

    async def list_shelves(self) -> List[Dict[str, Any]]:
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            cur = await conn.execute(
                """
                SELECT s.shelf_id, s.name, s.description, s.created_at, s.updated_at,
                       COUNT(i.album_id) AS item_count
                FROM local_shelves s
                LEFT JOIN local_shelf_items i
                    ON s.shelf_id = i.shelf_id AND i.deleted = 0
                WHERE s.deleted = 0
                GROUP BY s.shelf_id
                ORDER BY s.updated_at DESC, s.name ASC
                """
            )
            return [dict(r) for r in await cur.fetchall()]

    async def upsert_shelf(self, shelf_id: Optional[str], name: str, description: str = "") -> Dict[str, Any]:
        now_ms = int(time.time() * 1000)
        sid = shelf_id or f"shelf_{uuid.uuid4().hex[:10]}"
        clean_name = name.strip()
        if not clean_name:
            raise ValueError("书单名称不能为空")
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            await conn.execute(
                """
                INSERT INTO local_shelves (shelf_id, name, description, created_at, updated_at, deleted)
                VALUES (?, ?, ?, ?, ?, 0)
                ON CONFLICT(shelf_id) DO UPDATE SET
                    name = excluded.name,
                    description = excluded.description,
                    updated_at = excluded.updated_at,
                    deleted = 0
                """,
                (sid, clean_name, description.strip(), now_ms, now_ms),
            )
            await conn.commit()
            cur = await conn.execute("SELECT * FROM local_shelves WHERE shelf_id = ?", (sid,))
            row = dict(await cur.fetchone())
            cur_cnt = await conn.execute(
                "SELECT COUNT(*) FROM local_shelf_items WHERE shelf_id = ? AND deleted = 0",
                (sid,),
            )
            row["item_count"] = (await cur_cnt.fetchone())[0]
            return row

    async def delete_shelf(self, shelf_id: str) -> None:
        now_ms = int(time.time() * 1000)
        async with self.db.connect() as conn:
            await conn.execute(
                "UPDATE local_shelves SET deleted = 1, updated_at = ? WHERE shelf_id = ?",
                (now_ms, shelf_id),
            )
            await conn.execute(
                "UPDATE local_shelf_items SET deleted = 1, updated_at = ? WHERE shelf_id = ?",
                (now_ms, shelf_id),
            )
            await conn.commit()

    async def list_shelf_items(self, shelf_id: str) -> List[Dict[str, Any]]:
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            cur = await conn.execute(
                """
                SELECT shelf_id, album_id, title, author, cover_url, tags_json, added_at, updated_at
                FROM local_shelf_items
                WHERE shelf_id = ? AND deleted = 0
                ORDER BY added_at DESC
                """,
                (shelf_id,),
            )
            out = []
            for r in await cur.fetchall():
                d = _sanitize_row_cover(dict(r))
                d["tags"] = json.loads(d.pop("tags_json", "[]"))
                out.append(d)
            return out

    async def add_item(self, shelf_id: str, item: Dict[str, Any]) -> Dict[str, Any]:
        now_ms = int(time.time() * 1000)
        album_id = str(item["album_id"])
        raw_cover = sanitize_sync_cover_url(item.get("cover_url"))
        if not raw_cover and not album_id.startswith("novel:"):
            raw_cover = f"/api/v2/media/cover/{album_id}"
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            await conn.execute(
                """
                INSERT INTO local_shelf_items (
                    shelf_id, album_id, title, author, cover_url, tags_json, added_at, updated_at, deleted
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0)
                ON CONFLICT(shelf_id, album_id) DO UPDATE SET
                    title = CASE WHEN excluded.title != '' THEN excluded.title ELSE local_shelf_items.title END,
                    author = CASE WHEN excluded.author != '' THEN excluded.author ELSE local_shelf_items.author END,
                    cover_url = CASE WHEN excluded.cover_url != '' THEN excluded.cover_url ELSE local_shelf_items.cover_url END,
                    tags_json = CASE WHEN excluded.tags_json != '[]' THEN excluded.tags_json ELSE local_shelf_items.tags_json END,
                    updated_at = excluded.updated_at,
                    deleted = 0
                """,
                (
                    shelf_id,
                    album_id,
                    item.get("title") or "",
                    item.get("author") or "",
                    raw_cover,
                    json.dumps(item.get("tags") or [], ensure_ascii=False),
                    now_ms,
                    now_ms,
                ),
            )
            await conn.execute(
                "UPDATE local_shelves SET updated_at = ? WHERE shelf_id = ?",
                (now_ms, shelf_id),
            )
            await conn.commit()
            cur = await conn.execute(
                "SELECT * FROM local_shelf_items WHERE shelf_id = ? AND album_id = ?",
                (shelf_id, album_id),
            )
            d = _sanitize_row_cover(dict(await cur.fetchone()))
            d["tags"] = json.loads(d.pop("tags_json", "[]"))
            return d

    async def remove_item(self, shelf_id: str, album_id: str) -> None:
        now_ms = int(time.time() * 1000)
        async with self.db.connect() as conn:
            await conn.execute(
                "UPDATE local_shelf_items SET deleted = 1, updated_at = ? WHERE shelf_id = ? AND album_id = ?",
                (now_ms, shelf_id, str(album_id)),
            )
            await conn.commit()

    async def list_album_shelf_ids(self, album_id: str) -> List[str]:
        async with self.db.connect() as conn:
            cur = await conn.execute(
                """
                SELECT i.shelf_id
                FROM local_shelf_items i
                INNER JOIN local_shelves s ON i.shelf_id = s.shelf_id AND s.deleted = 0
                WHERE i.album_id = ? AND i.deleted = 0
                """,
                (str(album_id),),
            )
            return [row[0] for row in await cur.fetchall()]

    async def merge_shelves(
        self,
        shelves: List[Dict[str, Any]],
        items: List[Dict[str, Any]],
    ) -> List[Dict[str, Any]]:
        """按 updated_at LWW 双向合并本地书单与书单条目（含 deleted tombstones）。"""
        now_ms = int(time.time() * 1000)
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            for s in shelves:
                sid = str(s.get("shelf_id") or "").strip()
                if not sid:
                    continue
                cur = await conn.execute(
                    "SELECT updated_at FROM local_shelves WHERE shelf_id = ?",
                    (sid,),
                )
                existing = await cur.fetchone()
                in_ts = int(s.get("updated_at") or now_ms)
                if existing and int(existing["updated_at"] or 0) > in_ts:
                    continue
                name = str(s.get("name") or "").strip() or "未命名书单"
                desc = str(s.get("description") or "").strip()
                created_at = int(s.get("created_at") or in_ts)
                deleted = 1 if s.get("deleted") else 0
                await conn.execute(
                    """
                    INSERT INTO local_shelves (shelf_id, name, description, created_at, updated_at, deleted)
                    VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT(shelf_id) DO UPDATE SET
                        name = excluded.name,
                        description = excluded.description,
                        updated_at = excluded.updated_at,
                        deleted = excluded.deleted
                    """,
                    (sid, name, desc, created_at, in_ts, deleted),
                )

            for it in items:
                sid = str(it.get("shelf_id") or "").strip()
                aid = str(it.get("album_id") or "").strip()
                if not sid or not aid:
                    continue
                cur = await conn.execute(
                    "SELECT updated_at FROM local_shelf_items WHERE shelf_id = ? AND album_id = ?",
                    (sid, aid),
                )
                existing = await cur.fetchone()
                in_ts = int(it.get("updated_at") or now_ms)
                if existing and int(existing["updated_at"] or 0) > in_ts:
                    continue
                added_at = int(it.get("added_at") or in_ts)
                deleted = 1 if it.get("deleted") else 0
                raw_cover = sanitize_sync_cover_url(it.get("cover_url"))
                if not raw_cover and not aid.startswith("novel:"):
                    raw_cover = f"/api/v2/media/cover/{aid}"
                await conn.execute(
                    """
                    INSERT INTO local_shelf_items (
                        shelf_id, album_id, title, author, cover_url, tags_json, added_at, updated_at, deleted
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(shelf_id, album_id) DO UPDATE SET
                        title = CASE WHEN excluded.title != '' THEN excluded.title ELSE local_shelf_items.title END,
                        author = CASE WHEN excluded.author != '' THEN excluded.author ELSE local_shelf_items.author END,
                        cover_url = CASE WHEN excluded.cover_url != '' THEN excluded.cover_url ELSE local_shelf_items.cover_url END,
                        tags_json = CASE WHEN excluded.tags_json != '[]' THEN excluded.tags_json ELSE local_shelf_items.tags_json END,
                        updated_at = excluded.updated_at,
                        deleted = excluded.deleted
                    """,
                    (
                        sid,
                        aid,
                        str(it.get("title") or ""),
                        str(it.get("author") or ""),
                        raw_cover,
                        json.dumps(it.get("tags") or [], ensure_ascii=False),
                        added_at,
                        in_ts,
                        deleted,
                    ),
                )
            await conn.commit()

        active_shelves = await self.list_shelves()
        snapshot: List[Dict[str, Any]] = []
        for s in active_shelves:
            s_items = await self.list_shelf_items(s["shelf_id"])
            snapshot.append({**s, "items": s_items})
        return snapshot


class TrackedRepository:
    def __init__(self, database: Database = default_db):
        self.db = database

    async def list_tracked(self, include_deleted: bool = False) -> List[Dict[str, Any]]:
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            where = "" if include_deleted else "WHERE deleted = 0 "
            cur = await conn.execute(
                f"SELECT * FROM tracked_comics {where}ORDER BY has_update DESC, updated_at DESC"
            )
            return [_sanitize_row_cover(dict(r)) for r in await cur.fetchall()]

    async def get_tracked(self, album_id: str) -> Optional[Dict[str, Any]]:
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            cur = await conn.execute(
                "SELECT * FROM tracked_comics WHERE album_id = ? AND deleted = 0",
                (str(album_id),),
            )
            row = await cur.fetchone()
            return _sanitize_row_cover(dict(row)) if row else None

    async def upsert_tracked(self, item: Dict[str, Any], *, lww: bool = False) -> Dict[str, Any]:
        now_ms = int(time.time() * 1000)
        aid = str(item["album_id"])
        in_ts = int(item.get("updated_at") or now_ms)
        deleted = 1 if item.get("deleted") else 0
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            if lww:
                cur_ex = await conn.execute(
                    "SELECT * FROM tracked_comics WHERE album_id = ?",
                    (aid,),
                )
                existing = await cur_ex.fetchone()
                if existing and int(existing["updated_at"] or 0) > in_ts:
                    return _sanitize_row_cover(dict(existing))

            clean_cover = sanitize_sync_cover_url(item.get("cover_url")) or f"/api/v2/media/cover/{aid}"
            await conn.execute(
                """
                INSERT INTO tracked_comics (
                    album_id, title, cover_url, known_chapter_count,
                    latest_photo_id, has_update, last_checked_at, updated_at, deleted
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(album_id) DO UPDATE SET
                    title = CASE WHEN excluded.title != '' THEN excluded.title ELSE tracked_comics.title END,
                    cover_url = CASE WHEN excluded.cover_url != '' THEN excluded.cover_url ELSE tracked_comics.cover_url END,
                    known_chapter_count = excluded.known_chapter_count,
                    latest_photo_id = CASE WHEN excluded.latest_photo_id != '' THEN excluded.latest_photo_id ELSE tracked_comics.latest_photo_id END,
                    has_update = excluded.has_update,
                    last_checked_at = excluded.last_checked_at,
                    updated_at = excluded.updated_at,
                    deleted = excluded.deleted
                """,
                (
                    aid,
                    item.get("title") or "",
                    clean_cover,
                    max(1, int(item.get("known_chapter_count") or 1)),
                    str(item.get("latest_photo_id") or ""),
                    1 if item.get("has_update") else 0,
                    int(item.get("last_checked_at") or now_ms),
                    in_ts,
                    deleted,
                ),
            )
            await conn.commit()
            cur = await conn.execute("SELECT * FROM tracked_comics WHERE album_id = ?", (aid,))
            return _sanitize_row_cover(dict(await cur.fetchone()))

    async def remove_tracked(self, album_id: str) -> None:
        now_ms = int(time.time() * 1000)
        async with self.db.connect() as conn:
            await conn.execute(
                "UPDATE tracked_comics SET deleted = 1, updated_at = ? WHERE album_id = ?",
                (now_ms, str(album_id)),
            )
            await conn.commit()

    async def list_tracked_changes(self, since_ms: int = 0) -> List[Dict[str, Any]]:
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            cur = await conn.execute(
                "SELECT * FROM tracked_comics WHERE updated_at >= ? ORDER BY updated_at DESC",
                (since_ms,),
            )
            return [_sanitize_row_cover(dict(r)) for r in await cur.fetchall()]

    async def ack_update(self, album_id: str, known_chapter_count: Optional[int] = None, latest_photo_id: Optional[str] = None) -> Optional[Dict[str, Any]]:
        now_ms = int(time.time() * 1000)
        aid = str(album_id)
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            cur = await conn.execute("SELECT * FROM tracked_comics WHERE album_id = ?", (aid,))
            existing = await cur.fetchone()
            if not existing:
                return None
            next_cnt = int(known_chapter_count) if known_chapter_count is not None else existing["known_chapter_count"]
            next_pid = str(latest_photo_id) if latest_photo_id is not None else existing["latest_photo_id"]
            await conn.execute(
                """
                UPDATE tracked_comics
                SET has_update = 0, known_chapter_count = ?, latest_photo_id = ?, updated_at = ?
                WHERE album_id = ?
                """,
                (max(1, next_cnt), next_pid, now_ms, aid),
            )
            await conn.commit()
            cur2 = await conn.execute("SELECT * FROM tracked_comics WHERE album_id = ?", (aid,))
            return _sanitize_row_cover(dict(await cur2.fetchone()))


class PreferenceRepository:
    """持久化轻量跨端偏好设置（如屏蔽词黑名单 blocked_tags 与本地收藏标签 local_favorite_tags）。"""

    PREF_BLOCKED_TAGS = "blocked_tags"
    PREF_LOCAL_FAVORITE_TAGS = "local_favorite_tags"

    def __init__(self, database: Database = default_db):
        self.db = database

    @staticmethod
    def _clean_tags(tags: List[str]) -> List[str]:
        cleaned: List[str] = []
        seen = set()
        for raw in tags:
            val = str(raw).strip()
            if val and val.lower() not in seen:
                seen.add(val.lower())
                cleaned.append(val)
        return cleaned

    async def _get_tag_pref(self, pref_key: str) -> Dict[str, Any]:
        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            cur = await conn.execute(
                "SELECT value_json, updated_at FROM sync_preferences WHERE pref_key = ?",
                (pref_key,),
            )
            row = await cur.fetchone()
            if not row:
                return {"tags": [], "updated_at": 0}
            try:
                tags = json.loads(row["value_json"])
                if not isinstance(tags, list):
                    tags = []
            except Exception:
                tags = []
            return {
                "tags": [str(t).strip() for t in tags if str(t).strip()],
                "updated_at": int(row["updated_at"] or 0),
            }

    async def _set_tag_pref(
        self,
        pref_key: str,
        tags: List[str],
        updated_at: Optional[int] = None,
        merge: bool = False,
    ) -> Dict[str, Any]:
        now_ms = int(updated_at) if updated_at is not None else int(time.time() * 1000)
        cleaned = self._clean_tags(tags)

        async with self.db.connect() as conn:
            conn.row_factory = aiosqlite.Row
            cur = await conn.execute(
                "SELECT value_json, updated_at FROM sync_preferences WHERE pref_key = ?",
                (pref_key,),
            )
            existing = await cur.fetchone()
            if existing:
                existing_ts = int(existing["updated_at"] or 0)
                if merge:
                    try:
                        prev_list = json.loads(existing["value_json"]) or []
                    except Exception:
                        prev_list = []
                    cleaned = self._clean_tags([*prev_list, *cleaned])
                    now_ms = max(now_ms, existing_ts, int(time.time() * 1000))
                elif existing_ts > now_ms:
                    return await self._get_tag_pref(pref_key)

            await conn.execute(
                """
                INSERT INTO sync_preferences (pref_key, value_json, updated_at)
                VALUES (?, ?, ?)
                ON CONFLICT(pref_key) DO UPDATE SET
                    value_json = excluded.value_json,
                    updated_at = excluded.updated_at
                """,
                (pref_key, json.dumps(cleaned, ensure_ascii=False), now_ms),
            )
            await conn.commit()
            return {"tags": cleaned, "updated_at": now_ms}

    async def get_blocked_tags(self) -> Dict[str, Any]:
        res = await self._get_tag_pref(self.PREF_BLOCKED_TAGS)
        return {"blocked_tags": res["tags"], "updated_at": res["updated_at"]}

    async def set_blocked_tags(
        self,
        tags: List[str],
        updated_at: Optional[int] = None,
        merge: bool = False,
    ) -> Dict[str, Any]:
        res = await self._set_tag_pref(self.PREF_BLOCKED_TAGS, tags, updated_at=updated_at, merge=merge)
        return {"blocked_tags": res["tags"], "updated_at": res["updated_at"]}

    async def get_local_favorite_tags(self) -> Dict[str, Any]:
        res = await self._get_tag_pref(self.PREF_LOCAL_FAVORITE_TAGS)
        return {"local_favorite_tags": res["tags"], "updated_at": res["updated_at"]}

    async def set_local_favorite_tags(
        self,
        tags: List[str],
        updated_at: Optional[int] = None,
        merge: bool = False,
    ) -> Dict[str, Any]:
        res = await self._set_tag_pref(self.PREF_LOCAL_FAVORITE_TAGS, tags, updated_at=updated_at, merge=merge)
        return {"local_favorite_tags": res["tags"], "updated_at": res["updated_at"]}

    async def get_all_preferences(self) -> Dict[str, Any]:
        blocked = await self.get_blocked_tags()
        local_fav = await self.get_local_favorite_tags()
        return {
            "blocked_tags": blocked["blocked_tags"],
            "updated_at": blocked["updated_at"],
            "blocked_tags_updated_at": blocked["updated_at"],
            "local_favorite_tags": local_fav["local_favorite_tags"],
            "local_favorite_tags_updated_at": local_fav["updated_at"],
        }


class AlbumMetaCacheRepository:
    """持久化漫画元数据缓存（tags / authors / category），供列表回填与批量补全使用。"""

    _TABLE_SQL = """
    CREATE TABLE IF NOT EXISTS album_meta_cache (
        album_id TEXT PRIMARY KEY,
        authors_json TEXT NOT NULL DEFAULT '[]',
        tags_json TEXT NOT NULL DEFAULT '[]',
        category TEXT NOT NULL DEFAULT '',
        updated_at INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_album_meta_updated ON album_meta_cache(updated_at DESC);
    """

    def __init__(self, database: Database = default_db):
        self.db = database
        self._init_lock = threading.Lock()
        self._initialized_paths: set[str] = set()

    def _connect_sync(self) -> sqlite3.Connection:
        db_path = self.db.db_path
        db_path.parent.mkdir(parents=True, exist_ok=True)
        path_key = str(db_path)
        need_init = not db_path.exists()
        conn = sqlite3.connect(path_key, timeout=10.0)
        try:
            conn.row_factory = sqlite3.Row
            conn.execute("PRAGMA busy_timeout=5000;")
            with self._init_lock:
                if need_init or path_key not in self._initialized_paths:
                    conn.executescript(self._TABLE_SQL)
                    self._initialized_paths.add(path_key)
            return conn
        except Exception:
            conn.close()
            raise

    def get_many_sync(
        self, album_ids: List[str], max_age_sec: int = 14 * 86400
    ) -> Dict[str, Dict[str, Any]]:
        clean_ids = [str(aid).strip() for aid in album_ids if str(aid).strip()]
        if not clean_ids:
            return {}
        min_ts = int((time.time() - max_age_sec) * 1000) if max_age_sec > 0 else 0
        out: Dict[str, Dict[str, Any]] = {}
        try:
            with contextlib.closing(self._connect_sync()) as conn, conn:
                for idx in range(0, len(clean_ids), 200):
                    chunk = clean_ids[idx : idx + 200]
                    placeholders = ",".join("?" for _ in chunk)
                    cur = conn.execute(
                        f"""
                        SELECT album_id, authors_json, tags_json, category, updated_at
                        FROM album_meta_cache
                        WHERE album_id IN ({placeholders}) AND updated_at >= ?
                        """,
                        (*chunk, min_ts),
                    )
                    for row in cur.fetchall():
                        try:
                            tags = json.loads(row["tags_json"])
                            if not isinstance(tags, list):
                                tags = []
                        except Exception:
                            tags = []
                        try:
                            authors = json.loads(row["authors_json"])
                            if not isinstance(authors, list):
                                authors = []
                        except Exception:
                            authors = []
                        out[str(row["album_id"])] = {
                            "album_id": str(row["album_id"]),
                            "tags": [str(t).strip() for t in tags if str(t).strip()],
                            "authors": [str(a).strip() for a in authors if str(a).strip()],
                            "category": str(row["category"] or "").strip(),
                            "updated_at": int(row["updated_at"] or 0),
                        }
        except Exception:
            return out
        return out

    def upsert_many_sync(self, items: List[Dict[str, Any]]) -> None:
        if not items:
            return
        now_ms = int(time.time() * 1000)
        rows = []
        for it in items:
            aid = str(it.get("album_id") or "").strip()
            if not aid:
                continue
            tags = [str(t).strip() for t in (it.get("tags") or []) if str(t).strip()]
            raw_authors = it.get("authors")
            if raw_authors is None:
                author_str = str(it.get("author") or "").strip()
                authors = [a.strip() for a in author_str.split(",") if a.strip()] if author_str else []
            else:
                authors = [str(a).strip() for a in raw_authors if str(a).strip()]
            category = str(it.get("category") or "").strip()
            rows.append(
                (
                    aid,
                    json.dumps(authors, ensure_ascii=False),
                    json.dumps(tags, ensure_ascii=False),
                    category,
                    now_ms,
                )
            )
        if not rows:
            return
        try:
            with contextlib.closing(self._connect_sync()) as conn, conn:
                conn.executemany(
                    """
                    INSERT INTO album_meta_cache (album_id, authors_json, tags_json, category, updated_at)
                    VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(album_id) DO UPDATE SET
                        authors_json = CASE
                            WHEN excluded.authors_json != '[]' THEN excluded.authors_json
                            ELSE album_meta_cache.authors_json
                        END,
                        tags_json = CASE
                            WHEN excluded.tags_json != '[]' THEN excluded.tags_json
                            ELSE album_meta_cache.tags_json
                        END,
                        category = CASE
                            WHEN excluded.category != '' THEN excluded.category
                            ELSE album_meta_cache.category
                        END,
                        updated_at = excluded.updated_at
                    """,
                    rows,
                )
                conn.commit()
        except Exception:
            pass


album_meta_cache_repo = AlbumMetaCacheRepository()

