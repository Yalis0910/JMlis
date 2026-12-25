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


def test_dns_validation_cache_hits_public_and_never_caches_private(monkeypatch):
    import socket
    import pytest
    from app.services import image_proxy

    image_proxy.clear_dns_validation_cache()
    calls = {"count": 0}

    def fake_getaddrinfo(host, _port):
        calls["count"] += 1
        if host == "private.example":
            return [(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("192.168.1.5", 0))]
        return [(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("1.1.1.1", 0))]

    monkeypatch.setattr(socket, "getaddrinfo", fake_getaddrinfo)

    url = "https://pub-cache-test.example/media/albums/1_3x4.jpg"
    assert image_proxy._validate_remote_http_url(url) == url
    assert image_proxy._validate_remote_http_url(url) == url
    assert calls["count"] == 1

    # 私网域名每次都必须拒绝，且绝不进入缓存
    priv_url = "https://private.example/secret.jpg"
    with pytest.raises(ValueError):
        image_proxy._validate_remote_http_url(priv_url)
    with pytest.raises(ValueError):
        image_proxy._validate_remote_http_url(priv_url)
    assert calls["count"] == 3

    image_proxy.clear_dns_validation_cache()


def test_photo_detail_reuses_cached_scramble_id(monkeypatch):
    from types import SimpleNamespace
    from app.services.jm_adapter import JMProtocolAdapter

    adapter = JMProtocolAdapter()
    adapter.reset_clients()
    seen_fetch_flags = []

    class FakeImage:
        def __init__(self, idx: int):
            self.index = idx
            self.filename = f"0000{idx}.webp"
            self.download_url = f"https://cdn.example/media/photos/100/0000{idx}.webp"

    class FakePhoto:
        def __init__(self, pid: str, sid):
            self.photo_id = pid
            self.album_id = "100"
            self.name = f"Chapter {pid}"
            self.sort = 1
            self.scramble_id = sid
            self._imgs = [FakeImage(1)]

        def __len__(self):
            return len(self._imgs)

        def getindex(self, i):
            return self._imgs[i]

    def fake_fetch(photo_id, client=None, fetch_album=False, fetch_scramble_id=True):
        seen_fetch_flags.append((str(photo_id), bool(fetch_scramble_id)))
        return FakePhoto(str(photo_id), "220980" if fetch_scramble_id else None)

    monkeypatch.setattr(adapter, "get_client", lambda *args, **kwargs: SimpleNamespace())
    monkeypatch.setattr(adapter, "fetch_nonempty_photo_detail", fake_fetch)

    first = adapter.get_photo_detail("101")
    second = adapter.get_photo_detail("102")
    assert first["scramble_id"] == "220980"
    assert second["scramble_id"] == "220980"
    assert seen_fetch_flags == [("101", True), ("102", False)]
    assert "scramble_id=220980" in second["images"][0]["proxy_url"]

    adapter.reset_clients()
    third = adapter.get_photo_detail("103")
    assert third["scramble_id"] == "220980"
    assert seen_fetch_flags[-1] == ("103", True)


def test_probe_domains_image_head_fallback_and_html_rejection(monkeypatch):
    from curl_cffi import requests as curl_requests
    from app.services.jm_adapter import JMProtocolAdapter

    calls = []

    class FakeResp:
        def __init__(self, status_code: int, content_type: str = "image/jpeg", content: bytes = b"", text: str = ""):
            self.status_code = status_code
            self.headers = {"content-type": content_type}
            self.content = content
            self.text = text

    def fake_head(url, proxies=None, headers=None, impersonate=None, timeout=None):
        calls.append(("HEAD", url, headers, timeout))
        if "head-ok.example" in url:
            return FakeResp(200, "image/jpeg", b"")
        if "head-405.example" in url:
            return FakeResp(405, "text/plain", b"")
        if "head-html.example" in url:
            return FakeResp(200, "text/html; charset=utf-8", b"<html>blocked</html>")
        return FakeResp(503, "text/plain", b"")

    def fake_get(url, proxies=None, headers=None, impersonate=None, timeout=None):
        calls.append(("GET", url, headers, timeout))
        if "head-405.example" in url:
            return FakeResp(206, "image/jpeg", b"\xff\xd8\xff")
        return FakeResp(200, "application/json", b"{}", "{}")

    adapter = JMProtocolAdapter()
    monkeypatch.setattr(
        adapter,
        "test_domains",
        lambda: {
            "api_domains": ["api.example"],
            "html_domains": [],
            "image_domains": ["head-ok.example", "head-405.example", "head-html.example"],
        },
    )
    monkeypatch.setattr(curl_requests, "head", fake_head)
    monkeypatch.setattr(curl_requests, "get", fake_get)

    grouped = adapter.probe_domains()
    by_dom = {item["domain"]: item for item in grouped["image"]}

    assert by_dom["head-ok.example"]["reachable"] is True
    assert by_dom["head-ok.example"]["status_code"] == 200
    head_ok_calls = [c for c in calls if c[0] == "HEAD" and "head-ok.example" in c[1]]
    assert len(head_ok_calls) == 1
    assert head_ok_calls[0][1].endswith("/media/albums/blank.jpg")

    assert by_dom["head-405.example"]["reachable"] is True
    assert by_dom["head-405.example"]["status_code"] == 206

    assert by_dom["head-html.example"]["reachable"] is False
    assert by_dom["head-html.example"]["error"] == "Blocked HTML"

    fallback_get = [c for c in calls if c[0] == "GET" and "head-405.example" in c[1]]
    assert len(fallback_get) == 1
    assert fallback_get[0][2]["Range"] == "bytes=0-1023"
    assert fallback_get[0][3] == 8

    api_get = [c for c in calls if c[0] == "GET" and "api.example" in c[1]]
    assert len(api_get) == 1
    assert api_get[0][3] == 7


def test_image_disk_cache_cached_etag_and_temp_cleanup(tmp_path: Path):
    from app.services.image_proxy import compute_image_etag

    stale_tmp = tmp_path / "orphan.img.tmp.123.456"
    stale_tmp.write_bytes(b"partial")

    cache = ImageDiskCache(cache_dir=tmp_path, max_files=10, max_size_mb=10)
    assert not stale_tmp.exists()

    payload = b"\xff\xd8\xff\xe0hello-cached-image"
    put_etag = cache.put("page|test|1", payload)
    assert put_etag == compute_image_etag(payload)

    hit = cache.get_with_etag("page|test|1")
    assert hit is not None
    assert hit[0] == payload
    assert hit[1] == put_etag

    # Cold restart should lazily repopulate ETag on first hit.
    reopened = ImageDiskCache(cache_dir=tmp_path, max_files=10, max_size_mb=10)
    reopened_hit = reopened.get_with_etag("page|test|1")
    assert reopened_hit is not None
    assert reopened_hit[0] == payload
    assert reopened_hit[1] == put_etag

