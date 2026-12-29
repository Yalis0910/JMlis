import asyncio
import json
from typing import List, Optional

from fastapi import APIRouter, HTTPException
from fastapi.responses import StreamingResponse
from pydantic import BaseModel

from app.api.v2.common import ok
from app.services.download_service import download_manager

router = APIRouter(prefix="/download", tags=["download"])


class CreateDownloadBody(BaseModel):
    album_id: str
    photo_id: Optional[str] = None
    download_type: str = "folder"
    package_mode: str = "album"


class BatchDownloadItem(BaseModel):
    album_id: str
    photo_id: Optional[str] = None
    download_type: Optional[str] = None
    package_mode: Optional[str] = None


class BatchDownloadBody(BaseModel):
    items: List[BatchDownloadItem]
    download_type: str = "folder"
    package_mode: str = "album"


@router.post("/tasks")
async def create_download(body: CreateDownloadBody):
    try:
        task = await download_manager.start_download(
            album_id=body.album_id,
            download_type=body.download_type,
            photo_id=body.photo_id,
            package_mode=body.package_mode,
        )
        dedup = bool(task.pop("_deduplicated", False))
        msg = "该任务已在队列中，已复用现有任务" if dedup else "下载任务已创建"
        return ok(task, msg)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.post("/batch")
async def create_batch_download(body: BatchDownloadBody):
    try:
        tasks = await download_manager.start_batch_download(
            items=[it.model_dump() for it in body.items],
            default_download_type=body.download_type,
            default_package_mode=body.package_mode,
        )
        return ok(tasks, f"已入队 {len(tasks)} 个下载任务")
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.get("/tasks")
async def list_tasks():
    return ok(await download_manager.list_tasks())


@router.get("/tasks/{task_id}")
async def get_task(task_id: str):
    task = await download_manager.get_task(task_id)
    if not task:
        raise HTTPException(status_code=404, detail="任务不存在")
    return ok(task)


@router.post("/tasks/{task_id}/cancel")
async def cancel_task(task_id: str):
    await download_manager.cancel_task(task_id)
    return ok(None, "任务已取消")


@router.post("/tasks/{task_id}/retry")
async def retry_task(task_id: str):
    try:
        task = await download_manager.retry_task(task_id)
        return ok(task, "任务已重新加入排队")
    except KeyError as exc:
        raise HTTPException(status_code=404, detail=str(exc))


@router.delete("/tasks/{task_id}")
async def delete_task(task_id: str):
    await download_manager.delete_task(task_id)
    return ok(None, "任务记录已删除")


@router.post("/clear-finished")
async def clear_finished():
    await download_manager.clear_finished()
    return ok(None, "已完成记录已清空")


@router.get("/events")
async def download_events():
    """SSE 实时推送下载任务状态，替代轮询。"""
    queue = download_manager.subscribe()

    async def event_stream():
        try:
            initial = await download_manager.list_tasks()
            yield f"event: snapshot\ndata: {json.dumps(initial, ensure_ascii=False)}\n\n"
            while True:
                try:
                    msg = await asyncio.wait_for(queue.get(), timeout=20.0)
                    yield f"event: {msg['event']}\ndata: {json.dumps(msg['data'], ensure_ascii=False)}\n\n"
                except asyncio.TimeoutError:
                    yield ": keepalive\n\n"
        finally:
            download_manager.unsubscribe(queue)

    return StreamingResponse(
        event_stream(),
        media_type="text/event-stream",
        headers={
            "Cache-Control": "no-cache",
            "X-Accel-Buffering": "no",
        },
    )
