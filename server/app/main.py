import os
from contextlib import asynccontextmanager
from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware

from app.api.v2.router import api_v2_router
from app.core.config import APP_VERSION, config_manager
from app.db.database import db
from app.services.download_service import download_manager
from app.services.library_service import library_service


@asynccontextmanager
async def lifespan(_app: FastAPI):
    config_manager.get_settings()
    config_manager.apply_pinned_image_domains()
    config_manager.ensure_option_file()
    config_manager.apply_pinned_api_domains()
    await db.init()
    await download_manager.startup(start_dispatcher=False)
    await library_service.scan()
    download_manager.start_dispatcher()
    yield


app = FastAPI(
    title="JMlis Server",
    description="JMlis 本地/局域网统一服务端 API v2",
    version=APP_VERSION,
    lifespan=lifespan,
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=False,
    allow_methods=["*"],
    allow_headers=["*"],
)

app.include_router(api_v2_router)


@app.get("/health")
async def legacy_health():
    return {"status": "ok", "version": APP_VERSION}


@app.get("/")
async def root_info():
    return {
        "service": "JMlis Server",
        "mode": "headless",
        "version": APP_VERSION,
        "health": "/health",
        "docs": "/docs",
        "note": "JMlis 无头局域网服务端已运行，请使用 JMlis Windows / Android 客户端连接。",
    }


def start():
    import uvicorn

    settings = config_manager.get_settings()
    dev = os.environ.get("JM_DEV", "0") == "1"
    uvicorn.run(
        "app.main:app",
        host=settings.host,
        port=settings.port,
        reload=dev,
    )


if __name__ == "__main__":
    start()
