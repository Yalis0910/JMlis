from typing import List, Optional

from fastapi import APIRouter, Body, HTTPException, Query
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, Field

from app.api.v2.common import ok
from app.core.executor import run_blocking
from app.services.jm_adapter import jm_adapter

router = APIRouter(prefix="/user", tags=["user"])


class LoginBody(BaseModel):
    username: str
    password: str
    impl: str = "api"


class FavoriteTagsBody(BaseModel):
    tags: List[str] = Field(default_factory=list)


class FavoriteFolderBody(BaseModel):
    type: str
    folder_id: Optional[str] = None
    folder_name: Optional[str] = None
    album_id: Optional[str] = None


@router.post("/login")
async def login(body: LoginBody):
    try:
        status = await run_blocking(jm_adapter.login, body.username, body.password, body.impl)
        return ok(status, "登录成功")
    except Exception as exc:
        raise HTTPException(status_code=400, detail=f"登录失败: {exc}")


@router.post("/logout")
async def logout():
    await run_blocking(jm_adapter.logout)
    return ok(None, "已登出")


@router.get("/status")
async def get_status():
    data = await run_blocking(jm_adapter.get_user_status)
    return ok(data)


@router.get("/favorites")
async def get_favorites(
    page: int = Query(1, ge=1),
    folder_id: str = Query("0"),
    order_by: str = Query("mr"),
):
    try:
        data = await run_blocking(jm_adapter.get_favorites, page, folder_id, order_by)
        return ok(data)
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.post("/favorites/folder")
async def manage_favorite_folder(body: FavoriteFolderBody):
    try:
        data = await run_blocking(
            jm_adapter.manage_favorite_folder,
            body.type,
            body.folder_id,
            body.folder_name,
            body.album_id,
        )
        return ok(data, "收藏夹操作成功")
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.post("/favorites/{album_id}")
async def add_favorite(album_id: str, folder_id: str = Body("0", embed=True)):
    try:
        await run_blocking(jm_adapter.add_favorite, album_id, folder_id)
        return ok(None, "已添加到收藏")
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.delete("/favorites/{album_id}")
async def remove_favorite(album_id: str):
    try:
        await run_blocking(jm_adapter.remove_favorite, album_id)
        return ok(None, "已取消收藏")
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.get("/favorite-tags")
async def get_favorite_tags():
    try:
        tags = await run_blocking(jm_adapter.get_favorite_tags)
        return ok({"tags": tags, "total": len(tags)})
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.post("/favorite-tags")
async def add_favorite_tags(body: FavoriteTagsBody):
    try:
        tags = await run_blocking(jm_adapter.add_favorite_tags, body.tags)
        return ok({"tags": tags, "total": len(tags)}, "已添加到云端收藏标签")
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.delete("/favorite-tags")
async def remove_favorite_tags(
    tag: Optional[str] = Query(default=None),
    tags: Optional[List[str]] = Query(default=None),
    body: Optional[FavoriteTagsBody] = Body(default=None),
):
    merged: List[str] = []
    if tag:
        merged.append(tag)
    if tags:
        merged.extend(tags)
    if body and body.tags:
        merged.extend(body.tags)
    try:
        next_tags = await run_blocking(jm_adapter.remove_favorite_tags, merged)
        return ok({"tags": next_tags, "total": len(next_tags)}, "已从云端收藏标签移除")
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.get("/daily")
async def get_daily_info():
    try:
        data = await run_blocking(jm_adapter.get_daily_info)
        return ok(data)
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.post("/checkin")
async def daily_checkin():
    try:
        data = await run_blocking(jm_adapter.daily_checkin)
        return ok(data, data.get("msg") or "签到完成")
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.get("/favorites/export")
async def export_favorites():
    try:
        csv_text = await run_blocking(jm_adapter.export_favorites_csv)
        return StreamingResponse(
            iter([csv_text]),
            media_type="text/csv; charset=utf-8",
            headers={"Content-Disposition": "attachment; filename=jm_favorites.csv"},
        )
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.get("/tracking")
async def get_cloud_tracking_list(page: int = Query(1, ge=1)):
    try:
        data = await run_blocking(jm_adapter.get_cloud_tracking_list, page)
        return ok(data)
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.get("/tracking/{album_id}")
async def get_cloud_tracking_status(album_id: str):
    try:
        data = await run_blocking(jm_adapter.get_cloud_tracking_status, album_id)
        return ok(data)
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.post("/tracking/{album_id}")
async def toggle_cloud_tracking(album_id: str):
    try:
        data = await run_blocking(jm_adapter.toggle_cloud_tracking, album_id)
        return ok(data, "已开启云端连载追踪" if data.get("is_tracking") else "已取消云端连载追踪")
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))
