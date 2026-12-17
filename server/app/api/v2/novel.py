from typing import Optional

from fastapi import APIRouter, Body, HTTPException, Query
from pydantic import BaseModel

from app.api.v2.common import ok
from app.core.executor import run_blocking
from app.services.jm_adapter import jm_adapter

router = APIRouter(prefix="/novel", tags=["novel"])


class NovelCommentBody(BaseModel):
    comment: str
    comment_id: Optional[str] = None
    chapter_id: Optional[str] = None


class NovelFavoriteFolderBody(BaseModel):
    type: str
    folder_id: Optional[str] = None
    folder_name: Optional[str] = None
    novel_id: Optional[str] = None


@router.get("/list")
async def get_novel_list(
    order: str = Query("mr"),
    page: int = Query(1, ge=1),
):
    try:
        data = await run_blocking(jm_adapter.get_novel_list, order, page)
        return ok(data)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.get("/search")
async def search_novels(
    q: str = Query(..., min_length=1),
    page: int = Query(1, ge=1),
):
    try:
        data = await run_blocking(jm_adapter.search_novels, q, page)
        return ok(data)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.get("/favorites")
async def get_novel_favorites(
    page: int = Query(1, ge=1),
    folder_id: str = Query(""),
    order: str = Query("mr"),
):
    try:
        data = await run_blocking(jm_adapter.get_novel_favorites, page, folder_id, order)
        return ok(data)
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.post("/favorites/folder")
async def manage_novel_favorite_folder(body: NovelFavoriteFolderBody):
    try:
        data = await run_blocking(
            jm_adapter.manage_novel_favorite_folder,
            body.type,
            body.folder_id,
            body.folder_name,
            body.novel_id,
        )
        return ok(data, "小说收藏夹操作成功")
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.get("/chapter/{chapter_id}")
async def get_novel_chapter(
    chapter_id: str,
    lang: str = Query("0"),
):
    try:
        data = await run_blocking(jm_adapter.get_novel_chapter, chapter_id, lang)
        return ok(data)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.get("/{novel_id}")
async def get_novel_detail(novel_id: str):
    try:
        data = await run_blocking(jm_adapter.get_novel_detail, novel_id)
        return ok(data)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.post("/{novel_id}/like")
async def toggle_novel_like(novel_id: str):
    try:
        data = await run_blocking(jm_adapter.toggle_novel_like, novel_id)
        return ok(data, "已更新小说点赞状态")
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.post("/{novel_id}/favorite")
async def toggle_novel_favorite(
    novel_id: str,
    folder_id: Optional[str] = Body(default=None, embed=True),
):
    try:
        data = await run_blocking(jm_adapter.toggle_novel_favorite, novel_id, folder_id)
        return ok(data, "已更新小说收藏状态")
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.get("/{novel_id}/comments")
async def get_novel_comments(
    novel_id: str,
    chapter_id: Optional[str] = Query(default=None),
    page: int = Query(1, ge=1),
):
    try:
        data = await run_blocking(jm_adapter.get_novel_comments, novel_id, chapter_id, page)
        return ok(data)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.post("/{novel_id}/comments")
async def post_novel_comment(novel_id: str, body: NovelCommentBody):
    try:
        data = await run_blocking(
            jm_adapter.post_novel_comment,
            novel_id,
            body.comment,
            body.comment_id,
            body.chapter_id,
        )
        return ok(data, "评论已提交")
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))
