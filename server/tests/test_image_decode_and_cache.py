import math
import time
from io import BytesIO
from pathlib import Path

from PIL import Image

from app.services.image_proxy import ImageDiskCache, decode_scrambled_image, detect_image_mime, fetch_cover_sync


def _scramble_for_test(img: Image.Image, num: int) -> bytes:
    """按禁漫服务端算法反向将正常图切割打乱，用于校验 decode_scrambled_image 还原度。"""
    w, h = img.size
    scrambled = Image.new("RGB", (w, h))
    over = h % num
    for i in range(num):
        move = math.floor(h / num)
        y_src = move * i + (0 if i == 0 else over)
        y_dst = h - (move * (i + 1)) - over
        if i == 0:
            move += over
        scrambled.paste(img.crop((0, y_src, w, y_src + move)), (0, y_dst, w, y_dst + move))
    buf = BytesIO()
    scrambled.save(buf, format="PNG")
    return buf.getvalue()


def test_decode_scrambled_image_restores_strip_order():
    # 构造上红下蓝渐变的垂直测试图，确保条带重排可被精确验证
    w, h = 40, 103  # 刻意使用不能被 6 整除的高度测试 remainder (over) 处理
    orig = Image.new("RGB", (w, h))
    for y in range(h):
        color = (255, 0, 0) if y < h // 2 else (0, 0, 255)
        for x in range(w):
            orig.putpixel((x, y), color)

    scrambled_bytes = _scramble_for_test(orig, num=6)
    restored_bytes = decode_scrambled_image(scrambled_bytes, num=6)
    restored = Image.open(BytesIO(restored_bytes)).convert("RGB")

    assert restored.size == (w, h)
    top_pixel = restored.getpixel((20, 5))
    bottom_pixel = restored.getpixel((20, h - 5))
    assert top_pixel[0] > 200 and top_pixel[2] < 50
    assert bottom_pixel[2] > 200 and bottom_pixel[0] < 50


def test_image_disk_cache_lru_eviction(tmp_path: Path):
    cache = ImageDiskCache(cache_dir=tmp_path, max_files=2, max_size_mb=10)
    cache.put("k1", b"a" * 100)
    time.sleep(0.02)
    cache.put("k2", b"b" * 100)
    time.sleep(0.02)
    # 访问 k1 刷新其 mtime，因此新增 k3 时应淘汰 k2
    assert cache.get("k1") == b"a" * 100
    time.sleep(0.02)
    cache.put("k3", b"c" * 100)

    assert cache.get("k1") == b"a" * 100
    assert cache.get("k2") is None
    assert cache.get("k3") == b"c" * 100


def test_fetch_cover_sync_without_resp_headers_and_detect_mime(tmp_path: Path, monkeypatch):
    from app.services import image_proxy
    from app.services.jm_adapter import jm_adapter

    test_cache = ImageDiskCache(cache_dir=tmp_path / "cache", max_files=10, max_size_mb=10)
    monkeypatch.setattr(image_proxy, "image_cache", test_cache)

    buf = BytesIO()
    Image.new("RGB", (24, 32), color=(180, 40, 80)).save(buf, format="JPEG")
    jpeg_bytes = buf.getvalue()

    class FakeJmImageResp:
        def __init__(self, data: bytes):
            self.content = data
            self.http_code = 200

        def require_success(self):
            return None

    class FakeClient:
        def get_jm_image(self, _url: str):
            return FakeJmImageResp(jpeg_bytes)

    monkeypatch.setattr(jm_adapter, "get_client", lambda *args, **kwargs: FakeClient())

    data, mime = fetch_cover_sync("422866", size="_3x4")
    assert data == jpeg_bytes
    assert mime == "image/jpeg"

    # 命中缓存后仍返回正确 MIME
    cached_data, cached_mime = fetch_cover_sync("422866", size="_3x4")
    assert cached_data == jpeg_bytes
    assert cached_mime == "image/jpeg"
    assert detect_image_mime(b"\x89PNG\r\n\x1a\nxxxx") == "image/png"


def test_async_singleflight_and_etag_304(tmp_path: Path, monkeypatch):
    import asyncio
    from fastapi.testclient import TestClient
    import app.main as main_mod
    from app.core.config import config_manager
    from app.services import image_proxy
    from app.services.jm_adapter import jm_adapter

    config_manager.configure_data_dir(tmp_path / "data")
    test_cache = ImageDiskCache(cache_dir=tmp_path / "cache", max_files=20, max_size_mb=10)
    monkeypatch.setattr(image_proxy, "image_cache", test_cache)

    buf = BytesIO()
    Image.new("RGB", (32, 32), color=(40, 140, 200)).save(buf, format="JPEG")
    jpeg_bytes = buf.getvalue()
    fetch_calls = {"count": 0}

    class FakeJmImageResp:
        def __init__(self, data: bytes):
            self.content = data
            self.http_code = 200

        def require_success(self):
            return None

    class FakeClient:
        def get_jm_image(self, _url: str):
            fetch_calls["count"] += 1
            time.sleep(0.05)
            return FakeJmImageResp(jpeg_bytes)

    monkeypatch.setattr(jm_adapter, "get_client", lambda *args, **kwargs: FakeClient())

    async def _run_concurrent():
        results = await asyncio.gather(
            *[image_proxy.fetch_cover_async("999001", size="") for _ in range(5)]
        )
        assert len(results) == 5
        assert all(r[0] == jpeg_bytes for r in results)

    asyncio.run(_run_concurrent())
    # Singleflight 应将 5 个并发请求合并为 1 次上游拉取
    assert fetch_calls["count"] == 1

    with TestClient(main_mod.app) as client:
        r1 = client.get("/api/v2/media/cover/999001")
        assert r1.status_code == 200
        etag = r1.headers.get("etag")
        assert etag
        r2 = client.get("/api/v2/media/cover/999001", headers={"If-None-Match": etag})
        assert r2.status_code == 304


def test_fetch_raw_page_sync_cdn_fallback(monkeypatch):
    from jmcomic.jm_option import JmModuleConfig
    from app.services import image_proxy
    from app.services.jm_adapter import jm_adapter

    buf = BytesIO()
    Image.new("RGB", (24, 24), color=(10, 120, 180)).save(buf, format="PNG")
    png_bytes = buf.getvalue()

    seen_urls = []

    class FakeResp:
        def __init__(self, data: bytes):
            self.content = data
            self.http_code = 200

        def require_success(self):
            return None

    class FakeClient:
        def get_jm_image(self, url: str):
            seen_urls.append(url)
            if "bad-cdn.example" in url:
                raise RuntimeError("CDN timeout")
            return FakeResp(png_bytes)

    monkeypatch.setattr(jm_adapter, "get_client", lambda *args, **kwargs: FakeClient())
    monkeypatch.setattr(JmModuleConfig, "DOMAIN_IMAGE_LIST", ["good-cdn.example"])
    monkeypatch.setattr(
        image_proxy.socket,
        "getaddrinfo",
        lambda host, port: [(2, 1, 6, "", ("93.184.216.34", 0))],
    )

    raw, num, mime = image_proxy._fetch_raw_page_sync(
        "https://bad-cdn.example/media/photos/12345/00001.webp",
        "220980",
    )
    assert raw == png_bytes
    assert num == 0
    assert mime == "image/png"
    assert len(seen_urls) == 2
    assert "bad-cdn.example" in seen_urls[0]
    assert "good-cdn.example" in seen_urls[1]


def test_gif_and_animated_webp_skip_descrambling(monkeypatch):
    from jmcomic.jm_option import JmModuleConfig
    from app.services import image_proxy
    from app.services.jm_adapter import jm_adapter

    f1 = Image.new("RGB", (16, 32), color=(255, 0, 0))
    f2 = Image.new("RGB", (16, 32), color=(0, 255, 0))

    gif_buf = BytesIO()
    f1.save(gif_buf, format="GIF", save_all=True, append_images=[f2], duration=100, loop=0)
    gif_bytes = gif_buf.getvalue()
    assert decode_scrambled_image(gif_bytes, num=12) == gif_bytes

    webp_buf = BytesIO()
    f1.save(webp_buf, format="WEBP", save_all=True, append_images=[f2], duration=100, loop=0)
    webp_bytes = webp_buf.getvalue()
    assert decode_scrambled_image(webp_bytes, num=12) == webp_bytes

    class FakeResp:
        def __init__(self, data: bytes):
            self.content = data
            self.http_code = 200

        def require_success(self):
            return None

    class FakeClient:
        def get_jm_image(self, _url: str):
            return FakeResp(gif_bytes)

    monkeypatch.setattr(jm_adapter, "get_client", lambda *args, **kwargs: FakeClient())
    monkeypatch.setattr(JmModuleConfig, "DOMAIN_IMAGE_LIST", [])

    raw, num, mime = image_proxy._fetch_raw_page_sync(
        "https://cdn-msp2.jmapiproxy2.cc/media/photos/279111/00001.GIF?v=1",
        "220980",
    )
    assert raw == gif_bytes
    assert num == 0
    assert mime == "image/gif"


def test_fetch_asset_uncached_sync_cdn_fallback(monkeypatch):
    import socket
    from jmcomic.jm_option import JmModuleConfig
    from app.services import image_proxy
    from app.services.jm_adapter import jm_adapter

    buf = BytesIO()
    Image.new("RGB", (24, 32), color=(30, 90, 150)).save(buf, format="JPEG")
    jpeg_bytes = buf.getvalue()

    monkeypatch.setattr(
        socket,
        "getaddrinfo",
        lambda host, _port: [(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("1.1.1.1", 0))],
    )

    seen_urls = []

    class FakeResp:
        def __init__(self, data: bytes, status_code: int = 200):
            self.content = data
            self.status_code = status_code
            self.headers = {}

    class FakePostman:
        def get(self, url: str, **_kwargs):
            seen_urls.append(url)
            if "bad-novel-cdn.example" in url:
                return FakeResp(b"<html>WAF</html>", 200)
            return FakeResp(jpeg_bytes, 200)

    class FakeClient:
        postman = FakePostman()

    monkeypatch.setattr(jm_adapter, "get_client", lambda *args, **kwargs: FakeClient())
    monkeypatch.setattr(
        JmModuleConfig,
        "DOMAIN_IMAGE_LIST",
        ["bad-novel-cdn.example", "good-novel-cdn.example"],
    )

    data, mime = image_proxy._fetch_asset_uncached_sync("/media/novels/13_tmb.jpg")
    assert data == jpeg_bytes
    assert mime == "image/jpeg"
    assert len(seen_urls) == 2
    assert "bad-novel-cdn.example" in seen_urls[0]
    assert "good-novel-cdn.example" in seen_urls[1]
