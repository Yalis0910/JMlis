from pathlib import Path
from typing import Optional

import aiosqlite

from app.core.config import config_manager

SCHEMA_SQL = """
PRAGMA journal_mode=WAL;
PRAGMA synchronous=NORMAL;
PRAGMA busy_timeout=5000;
PRAGMA temp_store=MEMORY;

CREATE TABLE IF NOT EXISTS reading_history (
    album_id TEXT PRIMARY KEY,
    photo_id TEXT NOT NULL,
    source TEXT NOT NULL DEFAULT 'online',
    title TEXT NOT NULL DEFAULT '',
    chapter_title TEXT NOT NULL DEFAULT '',
    cover_url TEXT NOT NULL DEFAULT '',
    page_index INTEGER NOT NULL DEFAULT 0,
    total_pages INTEGER NOT NULL DEFAULT 0,
    scroll_ratio REAL NOT NULL DEFAULT 0.0,
    updated_at INTEGER NOT NULL,
    deleted INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_history_updated ON reading_history(deleted, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_history_updated_at ON reading_history(updated_at DESC);

CREATE TABLE IF NOT EXISTS bookmarks (
    bookmark_id TEXT PRIMARY KEY,
    album_id TEXT NOT NULL,
    photo_id TEXT NOT NULL,
    source TEXT NOT NULL DEFAULT 'online',
    title TEXT NOT NULL DEFAULT '',
    chapter_title TEXT NOT NULL DEFAULT '',
    cover_url TEXT NOT NULL DEFAULT '',
    page_index INTEGER NOT NULL DEFAULT 0,
    note TEXT NOT NULL DEFAULT '',
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    deleted INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_bookmarks_album ON bookmarks(album_id, deleted, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_bookmarks_updated_at ON bookmarks(updated_at DESC);

CREATE TABLE IF NOT EXISTS local_shelves (
    shelf_id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    deleted INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_shelves_updated ON local_shelves(deleted, updated_at DESC);

CREATE TABLE IF NOT EXISTS local_shelf_items (
    shelf_id TEXT NOT NULL,
    album_id TEXT NOT NULL,
    title TEXT NOT NULL DEFAULT '',
    author TEXT NOT NULL DEFAULT '',
    cover_url TEXT NOT NULL DEFAULT '',
    tags_json TEXT NOT NULL DEFAULT '[]',
    added_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    deleted INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (shelf_id, album_id)
);

CREATE INDEX IF NOT EXISTS idx_shelf_items_album ON local_shelf_items(album_id, deleted);

CREATE TABLE IF NOT EXISTS download_tasks (
    task_id TEXT PRIMARY KEY,
    album_id TEXT NOT NULL,
    photo_id TEXT,
    title TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'pending',
    download_type TEXT NOT NULL DEFAULT 'folder',
    package_mode TEXT NOT NULL DEFAULT 'album',
    progress INTEGER NOT NULL DEFAULT 0,
    completed_count INTEGER NOT NULL DEFAULT 0,
    total_count INTEGER NOT NULL DEFAULT 0,
    current_chapter_index INTEGER NOT NULL DEFAULT 0,
    total_chapters INTEGER NOT NULL DEFAULT 0,
    output_path TEXT NOT NULL DEFAULT '',
    error TEXT,
    created_at REAL NOT NULL,
    updated_at REAL NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_download_created ON download_tasks(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_download_status ON download_tasks(status);

CREATE TABLE IF NOT EXISTS local_library (
    album_id TEXT PRIMARY KEY,
    title TEXT NOT NULL DEFAULT '',
    author TEXT NOT NULL DEFAULT '',
    tags_json TEXT NOT NULL DEFAULT '[]',
    path TEXT NOT NULL,
    format TEXT NOT NULL DEFAULT 'folder',
    chapter_count INTEGER NOT NULL DEFAULT 1,
    page_count INTEGER NOT NULL DEFAULT 0,
    cover_path TEXT NOT NULL DEFAULT '',
    size_bytes INTEGER NOT NULL DEFAULT 0,
    from_jmlis INTEGER NOT NULL DEFAULT 0,
    scanned_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS recent_searches (
    query TEXT PRIMARY KEY,
    updated_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS tracked_comics (
    album_id TEXT PRIMARY KEY,
    title TEXT NOT NULL DEFAULT '',
    cover_url TEXT NOT NULL DEFAULT '',
    known_chapter_count INTEGER NOT NULL DEFAULT 1,
    latest_photo_id TEXT NOT NULL DEFAULT '',
    has_update INTEGER NOT NULL DEFAULT 0,
    last_checked_at INTEGER NOT NULL DEFAULT 0,
    updated_at INTEGER NOT NULL,
    deleted INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_tracked_updated ON tracked_comics(deleted, updated_at DESC);

CREATE TABLE IF NOT EXISTS sync_preferences (
    pref_key TEXT PRIMARY KEY,
    value_json TEXT NOT NULL,
    updated_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS album_meta_cache (
    album_id TEXT PRIMARY KEY,
    authors_json TEXT NOT NULL DEFAULT '[]',
    tags_json TEXT NOT NULL DEFAULT '[]',
    category TEXT NOT NULL DEFAULT '',
    updated_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_album_meta_updated ON album_meta_cache(updated_at DESC);
"""


class Database:
    def __init__(self, db_path: Optional[Path] = None):
        self._custom_db_path = db_path

    @property
    def db_path(self) -> Path:
        return self._custom_db_path or config_manager.db_path

    async def init(self) -> None:
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        async with aiosqlite.connect(self.db_path) as db:
            await db.executescript(SCHEMA_SQL)
            cur = await db.execute("PRAGMA table_info(reading_history)")
            cols = {row[1] for row in await cur.fetchall()}
            if "source" not in cols:
                await db.execute(
                    "ALTER TABLE reading_history ADD COLUMN source TEXT NOT NULL DEFAULT 'online'"
                )
            if "scroll_ratio" not in cols:
                await db.execute(
                    "ALTER TABLE reading_history ADD COLUMN scroll_ratio REAL NOT NULL DEFAULT 0.0"
                )
            cur_tr = await db.execute("PRAGMA table_info(tracked_comics)")
            tr_cols = {row[1] for row in await cur_tr.fetchall()}
            if "deleted" not in tr_cols:
                await db.execute(
                    "ALTER TABLE tracked_comics ADD COLUMN deleted INTEGER NOT NULL DEFAULT 0"
                )
            cur_dl = await db.execute("PRAGMA table_info(download_tasks)")
            dl_cols = {row[1] for row in await cur_dl.fetchall()}
            if "package_mode" not in dl_cols:
                await db.execute(
                    "ALTER TABLE download_tasks ADD COLUMN package_mode TEXT NOT NULL DEFAULT 'album'"
                )
            cur_lib = await db.execute("PRAGMA table_info(local_library)")
            lib_cols = {row[1] for row in await cur_lib.fetchall()}
            if "from_jmlis" not in lib_cols:
                await db.execute(
                    "ALTER TABLE local_library ADD COLUMN from_jmlis INTEGER NOT NULL DEFAULT 0"
                )
            await db.commit()

    def connect(self) -> aiosqlite.Connection:
        return aiosqlite.connect(self.db_path, timeout=15.0)


db = Database()
