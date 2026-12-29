from pathlib import Path
from typing import List, Optional
from urllib.parse import quote

from fastapi import APIRouter, BackgroundTasks, HTTPException, Query
from fastapi.responses import FileResponse, Response
from pydantic import BaseModel

from app.api.v2.common import ok
from app.services.library_service import library_service

router = APIRouter(prefix="/library", tags=["library"])


class ScrapeMetaBody(BaseModel):
    jm_album_id: Optional[str] = None


class UpdateMetaBody(BaseModel):
    title: Optional[str] = None
    author: Optional[str] = None
    tags: Optional[List[str]] = None


class BatchScrapeBody(BaseModel):
    album_ids: Optional[List[str]] = None


class BatchDeleteBody(BaseModel):
    album_ids: List[str]
    remove_files: bool = False


@router.get("")
async def list_library():
    items = await library_service.list_items()
    return ok(items)


@router.post("/scan")
async def scan_library():
    items = await library_service.scan()
    return ok({"count": len(items), "items": items}, f"扫描完成，共发现 {len(items)} 本本地漫画")


@router.post("/batch-scrape")
async def batch_scrape_library(body: Optional[BatchScrapeBody] = None):
    target_ids = [str(x).strip() for x in (body.album_ids if body and body.album_ids else []) if str(x).strip()]
    if not target_ids:
        all_items = await library_service.list_items()
        placeholder_tags = {"本地目录", "本地ZIP", "本地CBZ", "本地PDF"}
        target_ids = [
            str(it["album_id"])
            for it in all_items
            if str(it["album_id"]).isdigit()
            and (
                not str(it.get("author") or "").strip()
                or set(it.get("tags") or []).issubset(placeholder_tags)
            )
        ]

    scraped: List[dict] = []
    errors: List[dict] = []
    for aid in target_ids:
        try:
            updated = await library_service.scrape_metadata(aid)
            scraped.append(updated)
        except Exception as exc:
            errors.append({"album_id": aid, "error": str(exc)})

    return ok(
        {"scraped": len(scraped), "failed": len(errors), "items": scraped, "errors": errors},
        f"批量刮削完成：成功 {len(scraped)} 本，失败 {len(errors)} 本",
    )


@router.post("/batch-delete")
async def batch_delete_library(body: BatchDeleteBody):
    deleted = 0
    for aid in body.album_ids:
        clean = str(aid).strip()
        if not clean:
            continue
        await library_service.delete_item(clean, remove_files=body.remove_files)
        deleted += 1
    return ok({"deleted": deleted}, f"已移除 {deleted} 本本地漫画")


@router.get("/{album_id}")
async def get_library_detail(album_id: str):
    detail = await library_service.get_detail(album_id)
    if not detail:
        raise HTTPException(status_code=404, detail="本地漫画不存在")
    return ok(detail)


@router.get("/{album_id}/cover")
async def get_library_cover(album_id: str):
    try:
        content, mime = await library_service.read_cover_bytes(album_id)
        return Response(content=content, media_type=mime, headers={"Cache-Control": "public, max-age=86400"})
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc))


@router.get("/{album_id}/chapters/{chapter_id}")
async def get_library_chapter_pages(album_id: str, chapter_id: str):
    try:
        pages = await library_service.get_chapter_pages(album_id, chapter_id)
        return ok({"album_id": album_id, "chapter_id": chapter_id, "pages": pages})
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc))


@router.get("/{album_id}/page/{chapter_id}/{page_index}")
async def get_library_page_image(album_id: str, chapter_id: str, page_index: int):
    try:
        content, mime = await library_service.read_page_bytes(album_id, chapter_id, page_index)
        return Response(content=content, media_type=mime, headers={"Cache-Control": "public, max-age=86400"})
    except (FileNotFoundError, IndexError) as exc:
        raise HTTPException(status_code=404, detail=str(exc))


@router.get("/{album_id}/export")
async def export_library_item(
    album_id: str,
    background_tasks: BackgroundTasks,
    inline: bool = Query(False),
    format: str = Query("zip"),
    chapter_id: Optional[str] = Query(default=None),
):
    try:
        file_path, filename, media_type, is_temp = await library_service.prepare_export(
            album_id,
            export_format=format,
            chapter_id=chapter_id,
        )
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc))

    if is_temp:
        background_tasks.add_task(lambda p: Path(p).unlink(missing_ok=True), str(file_path))

    disposition = "inline" if inline else "attachment"
    encoded_name = quote(filename)
    headers = {
        "Content-Disposition": f"{disposition}; filename*=UTF-8''{encoded_name}",
    }
    return FileResponse(path=str(file_path), media_type=media_type, headers=headers)


@router.post("/{album_id}/scrape")
async def scrape_library_item(album_id: str, body: Optional[ScrapeMetaBody] = None):
    try:
        updated = await library_service.scrape_metadata(album_id, body.jm_album_id if body else None)
        return ok(updated, "元信息刮削并保存成功")
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc))
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"刮削失败: {exc}")


@router.patch("/{album_id}/meta")
async def update_library_meta(album_id: str, body: UpdateMetaBody):
    try:
        updated = await library_service.update_metadata(
            album_id,
            title=body.title,
            author=body.author,
            tags=body.tags,
        )
        return ok(updated, "本地元信息已保存")
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc))


@router.delete("/{album_id}")
async def delete_library_item(album_id: str, remove_files: bool = Query(False)):
    await library_service.delete_item(album_id, remove_files=remove_files)
    return ok(None, "已从本地书库移除")
