from fastapi import APIRouter, HTTPException, Query

from app.api.v2.common import ok
from app.core.executor import run_blocking
from app.services.jm_adapter import jm_adapter

router = APIRouter(prefix="/creator", tags=["creator"])


@router.get("/authors")
async def get_creator_authors(
    page: int = Query(1, ge=1),
    q: str = Query(""),
):
    try:
        data = await run_blocking(jm_adapter.get_creator_authors, page, q)
        return ok(data)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.get("/works")
async def get_creator_works(
    page: int = Query(1, ge=1),
    q: str = Query(""),
    lang: str = Query(""),
    source: str = Query(""),
):
    try:
        data = await run_blocking(jm_adapter.get_creator_works, page, q, lang, source)
        return ok(data)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.get("/author/{creator_id}")
async def get_creator_author_works(
    creator_id: str,
    page: int = Query(1, ge=1),
    lang: str = Query(""),
    source: str = Query(""),
):
    try:
        data = await run_blocking(jm_adapter.get_creator_author_works, creator_id, page, lang, source)
        return ok(data)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.get("/work/{work_id}/info")
async def get_creator_work_info(work_id: str):
    try:
        data = await run_blocking(jm_adapter.get_creator_work_info, work_id)
        return ok(data)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.get("/work/{work_id}")
async def get_creator_work_detail(work_id: str):
    try:
        data = await run_blocking(jm_adapter.get_creator_work_detail, work_id)
        return ok(data)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))
