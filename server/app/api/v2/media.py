from typing import Optional

from fastapi import APIRouter, Header, HTTPException, Query
from fastapi.responses import Response

from app.services.image_proxy import fetch_and_decode_image_async, fetch_asset_async, fetch_cover_async

router = APIRouter(prefix="/media", tags=["media"])

_CACHE_HEADERS = {"Cache-Control": "public, max-age=1209600"}


def _etag_matches(if_none_match: Optional[str], etag: str) -> bool:
    if not if_none_match:
        return False
    if if_none_match.strip() == "*":
        return True
    for raw in if_none_match.split(","):
        cand = raw.strip()
        if cand.startswith("W/"):
            cand = cand[2:].strip()
        if cand == etag:
            return True
    return False


@router.get("/image")
async def proxy_image(
    url: str = Query(...),
    scramble_id: Optional[str] = Query(default=None),
    if_none_match: Optional[str] = Header(default=None),
):
    try:
        content, media_type, etag = await fetch_and_decode_image_async(url, scramble_id)
        headers = {**_CACHE_HEADERS, "ETag": etag}
        if _etag_matches(if_none_match, etag):
            return Response(status_code=304, headers=headers)
        return Response(content=content, media_type=media_type, headers=headers)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"图片加载失败: {exc}")


@router.get("/cover/{album_id}")
async def proxy_cover(
    album_id: str,
    size: str = Query(""),
    if_none_match: Optional[str] = Header(default=None),
):
    try:
        content, media_type, etag = await fetch_cover_async(album_id, size)
        headers = {**_CACHE_HEADERS, "ETag": etag}
        if _etag_matches(if_none_match, etag):
            return Response(status_code=304, headers=headers)
        return Response(content=content, media_type=media_type, headers=headers)
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"封面加载失败: {exc}")


@router.get("/asset")
async def proxy_asset(
    url: str = Query(...),
    if_none_match: Optional[str] = Header(default=None),
):
    try:
        content, media_type, etag = await fetch_asset_async(url)
        headers = {**_CACHE_HEADERS, "ETag": etag}
        if _etag_matches(if_none_match, etag):
            return Response(status_code=304, headers=headers)
        return Response(content=content, media_type=media_type, headers=headers)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"媒体资源加载失败: {exc}")
