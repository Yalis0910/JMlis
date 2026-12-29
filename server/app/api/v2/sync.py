import time
from typing import Any, Dict, List, Optional

from fastapi import APIRouter, HTTPException, Query
from pydantic import BaseModel, Field

_MAX_SAFE_INT = 2_147_483_647
_MAX_SAFE_TS = 9_007_199_254_740_991

from app.api.v2.common import ok
from app.core.executor import run_blocking
from app.db.database import db as default_db
from app.db.repositories import (
    BookmarkRepository,
    HistoryRepository,
    PreferenceRepository,
    ShelfRepository,
    TrackedRepository,
)
from app.services.jm_adapter import jm_adapter

router = APIRouter(prefix="/sync", tags=["sync"])
history_repo = HistoryRepository()
bookmark_repo = BookmarkRepository()
shelf_repo = ShelfRepository()
tracked_repo = TrackedRepository()
pref_repo = PreferenceRepository()


class HistoryItemBody(BaseModel):
    album_id: str
    photo_id: str
    source: str = "online"
    title: str = ""
    chapter_title: str = ""
    cover_url: str = ""
    page_index: int = Field(default=0, ge=0, le=_MAX_SAFE_INT)
    total_pages: int = Field(default=0, ge=0, le=_MAX_SAFE_INT)
    scroll_ratio: Optional[float] = Field(default=None, ge=0.0, le=1.0)
    updated_at: Optional[int] = Field(default=None, ge=0, le=_MAX_SAFE_TS)
    deleted: bool = False


class MergeHistoryBody(BaseModel):
    items: List[HistoryItemBody]
    since_ms: int = Field(default=0, ge=0, le=_MAX_SAFE_TS)


class BookmarkItemBody(BaseModel):
    bookmark_id: Optional[str] = None
    album_id: str
    photo_id: str
    source: str = "online"
    title: str = ""
    chapter_title: str = ""
    cover_url: str = ""
    page_index: int = Field(default=0, ge=0, le=_MAX_SAFE_INT)
    note: str = ""
    created_at: Optional[int] = Field(default=None, ge=0, le=_MAX_SAFE_TS)
    updated_at: Optional[int] = Field(default=None, ge=0, le=_MAX_SAFE_TS)
    deleted: bool = False


class MergeBookmarksBody(BaseModel):
    items: List[BookmarkItemBody]
    since_ms: int = Field(default=0, ge=0, le=_MAX_SAFE_TS)


class ShelfBody(BaseModel):
    shelf_id: Optional[str] = None
    name: str
    description: str = ""


class ShelfItemBody(BaseModel):
    album_id: str
    title: str = ""
    author: str = ""
    cover_url: str = ""
    tags: List[str] = []


@router.get("/history")
async def list_history(limit: int = Query(100, ge=1, le=500)):
    items = await history_repo.list_history(limit=limit)
    return ok(items)


@router.put("/history")
async def upsert_history(body: HistoryItemBody):
    saved = await history_repo.upsert(body.model_dump())
    return ok(saved)


@router.post("/history/merge")
async def merge_history(body: MergeHistoryBody):
    """App 外出直连阅读后回连局域网，按 updated_at LWW 双向同步进度。"""
    for item in body.items:
        await history_repo.upsert(item.model_dump())
    server_changes = await history_repo.list_all_including_deleted(since_ms=body.since_ms)
    return ok({"items": server_changes, "server_time_ms": int(time.time() * 1000)})


@router.delete("/history/{album_id}")
async def delete_history_item(album_id: str):
    await history_repo.soft_delete(album_id)
    return ok(None, "已删除阅读记录")


@router.delete("/history")
async def clear_history():
    await history_repo.clear_all()
    return ok(None, "阅读历史已清空")


# ---------- 阅读书签 (Bookmarks) ----------


@router.get("/bookmarks")
async def list_bookmarks(album_id: Optional[str] = Query(default=None), limit: int = Query(200, ge=1, le=500)):
    items = await bookmark_repo.list_bookmarks(album_id=album_id, limit=limit)
    return ok(items)


@router.put("/bookmarks")
async def upsert_bookmark(body: BookmarkItemBody):
    saved = await bookmark_repo.upsert(body.model_dump())
    return ok(saved, "书签已保存")


@router.post("/bookmarks/merge")
async def merge_bookmarks(body: MergeBookmarksBody):
    for item in body.items:
        await bookmark_repo.upsert(item.model_dump())
    server_changes = await bookmark_repo.list_all_including_deleted(since_ms=body.since_ms)
    return ok({"items": server_changes, "server_time_ms": int(time.time() * 1000)})


@router.delete("/bookmarks/{bookmark_id}")
async def delete_bookmark(bookmark_id: str):
    await bookmark_repo.soft_delete(bookmark_id)
    return ok(None, "已移除书签")


# ---------- 本地书单 / 收藏标签 (Local Shelves) ----------


@router.get("/shelves")
async def list_shelves():
    return ok(await shelf_repo.list_shelves())


class MergeShelfRecordBody(BaseModel):
    shelf_id: str
    name: str = ""
    description: str = ""
    created_at: Optional[int] = None
    updated_at: Optional[int] = None
    deleted: bool = False


class MergeShelfItemRecordBody(BaseModel):
    shelf_id: str
    album_id: str
    title: str = ""
    author: str = ""
    cover_url: str = ""
    tags: List[str] = []
    added_at: Optional[int] = None
    updated_at: Optional[int] = None
    deleted: bool = False


class MergeShelvesBody(BaseModel):
    shelves: List[MergeShelfRecordBody] = []
    items: List[MergeShelfItemRecordBody] = []


@router.get("/shelves/snapshot")
async def get_shelves_snapshot():
    shelves = await shelf_repo.list_shelves()
    snapshot = []
    for s in shelves:
        items = await shelf_repo.list_shelf_items(s["shelf_id"])
        snapshot.append({**s, "items": items})
    return ok(snapshot)


@router.post("/shelves/merge")
async def merge_shelves(body: MergeShelvesBody):
    snapshot = await shelf_repo.merge_shelves(
        [s.model_dump() for s in body.shelves],
        [it.model_dump() for it in body.items],
    )
    return ok({"snapshot": snapshot, "server_time_ms": int(time.time() * 1000)})


@router.post("/shelves")
async def upsert_shelf(body: ShelfBody):
    try:
        saved = await shelf_repo.upsert_shelf(body.shelf_id, body.name, body.description)
        return ok(saved, "本地书单已保存")
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.delete("/shelves/{shelf_id}")
async def delete_shelf(shelf_id: str):
    await shelf_repo.delete_shelf(shelf_id)
    return ok(None, "本地书单已删除")


@router.get("/shelves/by-album/{album_id}")
async def list_album_shelves(album_id: str):
    return ok(await shelf_repo.list_album_shelf_ids(album_id))


@router.get("/shelves/{shelf_id}/items")
async def list_shelf_items(shelf_id: str):
    return ok(await shelf_repo.list_shelf_items(shelf_id))


@router.post("/shelves/{shelf_id}/items")
async def add_shelf_item(shelf_id: str, body: ShelfItemBody):
    saved = await shelf_repo.add_item(shelf_id, body.model_dump())
    return ok(saved, "已加入本地书单")


@router.delete("/shelves/{shelf_id}/items/{album_id}")
async def remove_shelf_item(shelf_id: str, album_id: str):
    await shelf_repo.remove_item(shelf_id, album_id)
    return ok(None, "已从本地书单移除")


# ---------- 追漫更新检测 (Tracked Comics) ----------


class TrackComicBody(BaseModel):
    album_id: str
    title: str = ""
    cover_url: str = ""
    known_chapter_count: int = Field(default=1, ge=0, le=_MAX_SAFE_INT)
    latest_photo_id: str = ""
    has_update: bool = False
    last_checked_at: Optional[int] = Field(default=None, ge=0, le=_MAX_SAFE_TS)
    updated_at: Optional[int] = Field(default=None, ge=0, le=_MAX_SAFE_TS)
    deleted: bool = False


@router.get("/tracked")
async def list_tracked_comics():
    return ok(await tracked_repo.list_tracked())


@router.post("/tracked")
async def track_comic(body: TrackComicBody):
    saved = await tracked_repo.upsert_tracked(body.model_dump())
    return ok(saved, "已加入追漫更新列表")


@router.delete("/tracked/{album_id}")
async def untrack_comic(album_id: str):
    await tracked_repo.remove_tracked(album_id)
    return ok(None, "已取消追漫追踪")


@router.post("/tracked/{album_id}/ack")
async def ack_tracked_update(
    album_id: str,
    known_chapter_count: Optional[int] = Query(default=None),
    latest_photo_id: Optional[str] = Query(default=None),
):
    updated = await tracked_repo.ack_update(album_id, known_chapter_count, latest_photo_id)
    if not updated:
        raise HTTPException(status_code=404, detail="未追踪该漫画")
    return ok(updated, "已标记为最新进度")


@router.post("/tracked/check")
async def check_tracked_updates(album_id: Optional[str] = Query(default=None)):
    items = await tracked_repo.list_tracked()
    if album_id:
        items = [it for it in items if str(it["album_id"]) == str(album_id)]

    updated_list = []
    errors = []
    now_ms = int(time.time() * 1000)

    for item in items:
        aid = str(item["album_id"])
        try:
            jm_adapter._invalidate_album_cache(aid)
            detail = await run_blocking(jm_adapter.get_album_detail, aid)
            eps = detail.get("episodes") or []
            latest_count = max(1, len(eps))
            latest_pid = str(eps[-1]["photo_id"]) if eps else str(aid)
            prev_count = int(item.get("known_chapter_count") or 1)
            prev_pid = str(item.get("latest_photo_id") or "")
            has_update = (
                bool(item.get("has_update"))
                or latest_count > prev_count
                or (bool(prev_pid) and latest_pid != prev_pid)
            )
            saved = await tracked_repo.upsert_tracked(
                {
                    "album_id": aid,
                    "title": detail.get("title") or item.get("title") or "",
                    "cover_url": detail.get("cover_url") or item.get("cover_url") or "",
                    "known_chapter_count": latest_count if not has_update else prev_count,
                    "latest_photo_id": latest_pid,
                    "has_update": has_update,
                    "last_checked_at": now_ms,
                }
            )
            saved["remote_chapter_count"] = latest_count
            updated_list.append(saved)
        except Exception as exc:
            errors.append({"album_id": aid, "error": str(exc)})

    new_count = sum(1 for x in updated_list if x.get("has_update"))
    return ok(
        {"checked": len(updated_list), "updates": new_count, "items": updated_list, "errors": errors},
        f"已检查 {len(updated_list)} 部作品，发现 {new_count} 部有更新" if updated_list else "暂无追踪作品",
    )


class MergeTrackedBody(BaseModel):
    items: List[TrackComicBody] = []
    since_ms: int = Field(default=0, ge=0, le=_MAX_SAFE_TS)


class PreferencesBody(BaseModel):
    blocked_tags: Optional[List[str]] = None
    updated_at: Optional[int] = Field(default=None, ge=0, le=_MAX_SAFE_TS)
    blocked_tags_updated_at: Optional[int] = Field(default=None, ge=0, le=_MAX_SAFE_TS)
    local_favorite_tags: Optional[List[str]] = None
    local_favorite_tags_updated_at: Optional[int] = Field(default=None, ge=0, le=_MAX_SAFE_TS)
    merge: bool = False


@router.post("/tracked/merge")
async def merge_tracked_comics(body: MergeTrackedBody):
    for item in body.items:
        aid = str(item.album_id).strip()
        if not aid:
            continue
        await tracked_repo.upsert_tracked(item.model_dump(), lww=True)
    active = await tracked_repo.list_tracked()
    changes = await tracked_repo.list_tracked_changes(since_ms=body.since_ms)
    return ok({"items": active, "changes": changes, "server_time_ms": int(time.time() * 1000)})


@router.post("/tracked/import-cloud")
async def import_cloud_tracked_comics():
    """从当前登录 JM 账号的云端连载追踪列表同步到本地追漫列表（不覆盖已有本地章节记录）。"""
    try:
        all_existing = await tracked_repo.list_tracked(include_deleted=True)
        existing_by_id = {str(it["album_id"]): it for it in all_existing}
        existing_ids = {str(it["album_id"]) for it in all_existing if not it.get("deleted")}
        imported_count = 0
        total_cloud = 0
        has_explicit_total = False
        seen_cloud_ids = set()

        for p in range(1, 6):
            res = await run_blocking(jm_adapter.get_cloud_tracking_list, p)
            if res.get("has_total"):
                has_explicit_total = True
            total_cloud = max(total_cloud, int(res.get("total") or 0))
            page_items = res.get("items") or []
            if not page_items:
                break
            new_in_page = 0
            for item in page_items:
                aid = str(item.get("album_id") or "").strip()
                if not aid or aid in seen_cloud_ids:
                    continue
                seen_cloud_ids.add(aid)
                new_in_page += 1
                if aid not in existing_ids:
                    prev_row = existing_by_id.get(aid)
                    await tracked_repo.upsert_tracked(
                        {
                            "album_id": aid,
                            "title": item.get("title") or "",
                            "cover_url": item.get("cover_url") or f"/api/v2/media/cover/{aid}",
                            "known_chapter_count": int(prev_row.get("known_chapter_count") or 1) if prev_row else 1,
                            "latest_photo_id": str(prev_row.get("latest_photo_id") or "") if prev_row else "",
                            "has_update": bool(prev_row.get("has_update")) if prev_row else False,
                        }
                    )
                    imported_count += 1
                    existing_ids.add(aid)
            if new_in_page == 0 or (has_explicit_total and len(seen_cloud_ids) >= total_cloud):
                break

        items = await tracked_repo.list_tracked()
        return ok(
            {
                "imported": imported_count,
                "total_cloud": total_cloud,
                "items": items,
            },
            f"已同步 {imported_count} 部云端追漫作品到本地" if imported_count else "云端追漫作品已全部在本地列表中",
        )
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.get("/preferences")
async def get_preferences():
    return ok(await pref_repo.get_all_preferences())


@router.put("/preferences")
async def update_preferences(body: PreferencesBody):
    if body.blocked_tags is not None:
        blocked_ts = (
            body.blocked_tags_updated_at
            if body.blocked_tags_updated_at is not None
            else body.updated_at
        )
        await pref_repo.set_blocked_tags(
            body.blocked_tags,
            updated_at=blocked_ts,
            merge=body.merge,
        )
    if body.local_favorite_tags is not None:
        fav_ts = (
            body.local_favorite_tags_updated_at
            if body.local_favorite_tags_updated_at is not None
            else body.updated_at
        )
        await pref_repo.set_local_favorite_tags(
            body.local_favorite_tags,
            updated_at=fav_ts,
            merge=body.merge,
        )
    saved = await pref_repo.get_all_preferences()
    return ok(saved, "偏好设置已同步")


# ---------- 数据备份与恢复 (Backup / Restore) ----------


class BackupShelfItemBody(BaseModel):
    shelf_id: Optional[str] = None
    album_id: str
    title: str = ""
    author: str = ""
    cover_url: str = ""
    tags: List[str] = []
    added_at: Optional[int] = Field(default=None, ge=0, le=_MAX_SAFE_TS)
    updated_at: Optional[int] = Field(default=None, ge=0, le=_MAX_SAFE_TS)
    deleted: bool = False


class BackupShelfBody(BaseModel):
    shelf_id: Optional[str] = None
    name: str = ""
    description: str = ""
    created_at: Optional[int] = Field(default=None, ge=0, le=_MAX_SAFE_TS)
    updated_at: Optional[int] = Field(default=None, ge=0, le=_MAX_SAFE_TS)
    deleted: bool = False
    items: List[BackupShelfItemBody] = []


class BackupRestoreBody(BaseModel):
    version: int = Field(default=1, ge=1, le=_MAX_SAFE_INT)
    history: List[HistoryItemBody] = []
    bookmarks: List[BookmarkItemBody] = []
    shelves: List[BackupShelfBody] = []
    tracked: List[TrackComicBody] = []
    blocked_tags: List[str] = []
    blocked_tags_updated_at: Optional[int] = Field(default=None, ge=0, le=_MAX_SAFE_TS)
    local_favorite_tags: List[str] = []
    local_favorite_tags_updated_at: Optional[int] = Field(default=None, ge=0, le=_MAX_SAFE_TS)


@router.get("/backup")
async def export_backup():
    history = await history_repo.list_all_for_backup()
    bookmarks = await bookmark_repo.list_all_for_backup()
    shelves_full = await shelf_repo.list_all_shelves_for_backup()
    tracked = await tracked_repo.list_tracked(include_deleted=True)
    prefs = await pref_repo.get_all_preferences()
    return ok(
        {
            "version": 1,
            "exported_at": int(time.time() * 1000),
            "history": history,
            "bookmarks": bookmarks,
            "shelves": shelves_full,
            "tracked": tracked,
            "blocked_tags": prefs["blocked_tags"],
            "blocked_tags_updated_at": prefs["blocked_tags_updated_at"],
            "local_favorite_tags": prefs["local_favorite_tags"],
            "local_favorite_tags_updated_at": prefs["local_favorite_tags_updated_at"],
        }
    )


@router.post("/restore")
async def restore_backup(body: BackupRestoreBody):
    h_count = 0
    b_count = 0
    s_count = 0
    t_count = 0

    shelf_records: List[Dict[str, Any]] = []
    shelf_item_records: List[Dict[str, Any]] = []
    for s in body.shelves:
        name = str(s.name or "").strip()
        sid = str(s.shelf_id or "").strip()
        if not name and not sid:
            continue
        if not sid:
            import uuid
            sid = f"shelf_{uuid.uuid4().hex[:10]}"
        shelf_records.append(
            {
                "shelf_id": sid,
                "name": name or "未命名书单",
                "description": str(s.description or ""),
                "created_at": s.created_at,
                "updated_at": s.updated_at,
                "deleted": s.deleted,
            }
        )
        s_count += 1
        for it in s.items:
            aid = str(it.album_id or "").strip()
            if aid:
                shelf_item_records.append(
                    {
                        **it.model_dump(),
                        "shelf_id": it.shelf_id or sid,
                    }
                )

    async with default_db.connect() as conn:
        await conn.execute("BEGIN IMMEDIATE")
        for h in body.history:
            if str(h.album_id or "").strip():
                await history_repo.upsert(h.model_dump(), conn=conn)
                h_count += 1

        for b in body.bookmarks:
            if str(b.album_id or "").strip() and str(b.photo_id or "").strip():
                await bookmark_repo.upsert(b.model_dump(), conn=conn)
                b_count += 1

        if shelf_records or shelf_item_records:
            await shelf_repo.merge_shelves(shelf_records, shelf_item_records, conn=conn)

        for tr in body.tracked:
            if str(tr.album_id or "").strip():
                await tracked_repo.upsert_tracked(tr.model_dump(), lww=True, conn=conn)
                t_count += 1

        if body.blocked_tags_updated_at is not None:
            await pref_repo.set_blocked_tags(
                body.blocked_tags,
                updated_at=body.blocked_tags_updated_at,
                merge=False,
                conn=conn,
            )
        elif body.blocked_tags:
            await pref_repo.set_blocked_tags(body.blocked_tags, merge=True, conn=conn)

        if body.local_favorite_tags_updated_at is not None:
            await pref_repo.set_local_favorite_tags(
                body.local_favorite_tags,
                updated_at=body.local_favorite_tags_updated_at,
                merge=False,
                conn=conn,
            )
        elif body.local_favorite_tags:
            await pref_repo.set_local_favorite_tags(body.local_favorite_tags, merge=True, conn=conn)

        await conn.commit()

    return ok(
        {
            "imported_history": h_count,
            "imported_bookmarks": b_count,
            "imported_shelves": s_count,
            "imported_tracked": t_count,
            "imported_blocked_tags": len(body.blocked_tags),
            "imported_local_favorite_tags": len(body.local_favorite_tags),
        },
        f"恢复完成：历史 {h_count} 条、书签 {b_count} 条、书单 {s_count} 个、追漫 {t_count} 部",
    )
