import asyncio
from collections import OrderedDict
import hashlib
import ipaddress
import logging
import math
import os
import re
import socket
import threading
import time
from io import BytesIO
from pathlib import Path
from typing import Dict, Optional, Tuple
from urllib.parse import urljoin, urlsplit, urlunsplit

from jmcomic import JmcomicClient, JmcomicText
from jmcomic.jm_option import JmModuleConfig
from jmcomic.jm_toolkit import JmImageTool
from PIL import Image

from app.core.config import config_manager
from app.core.executor import run_blocking, run_cpu
from app.services.jm_adapter import jm_adapter

logger = logging.getLogger("jm_panel.image")

_PHOTO_URL_RE = re.compile(r"/media/photos/(\d+)/")
_UTIME_THROTTLE_SECONDS = 60.0


def compute_image_etag(data: bytes) -> str:
    """基于图片内容生成轻量强 ETag，支持客户端 304 协商缓存。"""
    return f'"{hashlib.blake2b(data, digest_size=16).hexdigest()}"'


class _SyncSingleflight:
    """同步调用按 key 合并在途请求，避免并发击穿缓存重复拉取/解码。"""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._inflight: Dict[str, Tuple[threading.Event, list]] = {}

    def run(self, key: str, fn):
        with self._lock:
            existing = self._inflight.get(key)
            if existing is None:
                ev = threading.Event()
                box: list = [None, None]  # [result, exc]
                self._inflight[key] = (ev, box)
                leader = True
            else:
                ev, box = existing
                leader = False

        if not leader:
            ev.wait()
            if box[1] is not None:
                raise box[1]
            return box[0]

        try:
            res = fn()
            box[0] = res
            return res
        except BaseException as exc:
            box[1] = exc
            raise
        finally:
            with self._lock:
                self._inflight.pop(key, None)
            ev.set()


class _AsyncSingleflight:
    """协程调用按 (loop_id, key) 合并在途请求。"""

    def __init__(self) -> None:
        self._inflight: Dict[Tuple[int, str], asyncio.Future] = {}

    async def run(self, key: str, coro_factory):
        loop = asyncio.get_running_loop()
        full_key = (id(loop), key)
        fut = self._inflight.get(full_key)
        if fut is not None:
            return await asyncio.shield(fut)

        fut = loop.create_future()
        self._inflight[full_key] = fut
        try:
            res = await coro_factory()
            if not fut.done():
                fut.set_result(res)
            return res
        except BaseException as exc:
            if not fut.done():
                fut.set_exception(exc)
            raise
        finally:
            self._inflight.pop(full_key, None)


_sync_inflight = _SyncSingleflight()
_async_inflight = _AsyncSingleflight()


class ImageDiskCache:
    """线程安全的 O(1) LRU 图片磁盘缓存（同时受文件数与总容量上限约束）。"""

    def __init__(self, cache_dir: Path, max_files: int = 5000, max_size_mb: int = 2048):
        self.cache_dir = Path(cache_dir)
        self.max_files = max_files
        self.max_size_mb = max_size_mb
        self._lock = threading.Lock()
        # filename -> (size_bytes, last_utime_epoch)
        self._index: "OrderedDict[str, Tuple[int, float]]" = OrderedDict()
        self._total_bytes: int = 0
        self.cache_dir.mkdir(parents=True, exist_ok=True)
        with self._lock:
            self._rebuild_index_locked()

    def configure(self, cache_dir: str, max_files: int, max_size_mb: int) -> None:
        with self._lock:
            self.cache_dir = Path(cache_dir)
            self.max_files = max(50, int(max_files))
            self.max_size_mb = max(32, int(max_size_mb))
            self.cache_dir.mkdir(parents=True, exist_ok=True)
            self._rebuild_index_locked()
            self._evict_if_needed_locked()

    def _rebuild_index_locked(self) -> None:
        self._index.clear()
        self._total_bytes = 0
        if not self.cache_dir.exists():
            return
        entries = []
        for p in self.cache_dir.iterdir():
            if not p.is_file():
                continue
            try:
                st = p.stat()
                entries.append((st.st_mtime, p.name, st.st_size))
            except OSError:
                continue
        entries.sort(key=lambda item: item[0])
        for mtime, name, size in entries:
            self._index[name] = (size, mtime)
            self._total_bytes += size

    def _path_for(self, key: str) -> Path:
        digest = hashlib.sha256(key.encode("utf-8")).hexdigest()
        return self.cache_dir / f"{digest}.img"

    def get(self, key: str) -> Optional[bytes]:
        path = self._path_for(key)
        name = path.name
        now = time.time()
        with self._lock:
            meta = self._index.get(name)
            if meta is None:
                if not path.is_file():
                    return None
                try:
                    st = path.stat()
                    meta = (st.st_size, st.st_mtime)
                    self._index[name] = meta
                    self._total_bytes += st.st_size
                except OSError:
                    return None
            elif not path.is_file():
                self._index.pop(name, None)
                self._total_bytes = max(0, self._total_bytes - meta[0])
                return None

            size, last_mtime = meta
            if now - last_mtime >= _UTIME_THROTTLE_SECONDS:
                try:
                    os.utime(path, None)
                    last_mtime = now
                except OSError:
                    pass
            self._index[name] = (size, last_mtime)
            self._index.move_to_end(name)

        try:
            return path.read_bytes()
        except OSError as exc:
            logger.warning("读取图片缓存失败: %s", exc)
            with self._lock:
                removed = self._index.pop(name, None)
                if removed is not None:
                    self._total_bytes = max(0, self._total_bytes - removed[0])
            return None

    def put(self, key: str, content: bytes) -> None:
        path = self._path_for(key)
        name = path.name
        now = time.time()
        size = len(content)
        try:
            with self._lock:
                self.cache_dir.mkdir(parents=True, exist_ok=True)
                path.write_bytes(content)
                prev = self._index.pop(name, None)
                if prev is not None:
                    self._total_bytes = max(0, self._total_bytes - prev[0])
                self._index[name] = (size, now)
                self._total_bytes += size
                self._evict_if_needed_locked()
        except OSError as exc:
            logger.warning("写入图片缓存失败: %s", exc)

    def _evict_if_needed_locked(self) -> None:
        limit_bytes = self.max_size_mb * 1024 * 1024
        while self._index and (len(self._index) > self.max_files or self._total_bytes > limit_bytes):
            oldest_name, (sz, _) = self._index.popitem(last=False)
            self._total_bytes = max(0, self._total_bytes - sz)
            try:
                (self.cache_dir / oldest_name).unlink(missing_ok=True)
            except OSError:
                pass

    def clear(self) -> None:
        with self._lock:
            self._index.clear()
            self._total_bytes = 0
            if not self.cache_dir.exists():
                return
            for p in self.cache_dir.iterdir():
                if p.is_file():
                    p.unlink(missing_ok=True)

    def stats(self) -> dict:
        with self._lock:
            return {
                "cache_dir": str(self.cache_dir),
                "file_count": len(self._index),
                "size_mb": round(self._total_bytes / 1024 / 1024, 2),
                "max_files": self.max_files,
                "max_size_mb": self.max_size_mb,
            }


def _create_default_cache() -> ImageDiskCache:
    s = config_manager.get_settings()
    return ImageDiskCache(
        cache_dir=Path(s.image_cache_dir),
        max_files=s.image_cache_max_files,
        max_size_mb=s.image_cache_max_size_mb,
    )


image_cache = _create_default_cache()


def decode_scrambled_image(content: bytes, num: int) -> bytes:
    """将禁漫条带打乱的图片重排还原，输出 WEBP 字节流（动图与 GIF 原样透传）。"""
    if num <= 0 or content.startswith(b"GIF8"):
        return content

    img = Image.open(BytesIO(content))
    if getattr(img, "is_animated", False):
        return content
    if img.mode not in ("RGB", "RGBA"):
        img = img.convert("RGB")
    w, h = img.size

    decoded = Image.new(img.mode, (w, h))
    over = h % num
    for i in range(num):
        move = math.floor(h / num)
        y_src = h - (move * (i + 1)) - over
        y_dst = move * i
        if i == 0:
            move += over
        else:
            y_dst += over
        decoded.paste(
            img.crop((0, y_src, w, y_src + move)),
            (0, y_dst, w, y_dst + move),
        )

    buf = BytesIO()
    decoded.save(buf, format="WEBP", quality=92)
    return buf.getvalue()


def detect_image_mime(data: bytes, fallback: str = "image/jpeg") -> str:
    """根据图片魔数推断真实 MIME 类型，避免依赖底层响应对象的 headers 属性。"""
    if data.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return "image/png"
    if len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    if data.startswith(b"GIF8"):
        return "image/gif"
    if len(data) >= 12 and data[4:12] in (b"ftypavif", b"ftypavis"):
        return "image/avif"
    return fallback


def parse_photo_id_from_url(url: str) -> Optional[str]:
    m = _PHOTO_URL_RE.search(url)
    return m.group(1) if m else None


def _resolve_page_cache_key(url: str, scramble_id: Optional[str]) -> Tuple[str, str]:
    photo_id = parse_photo_id_from_url(url)
    if not photo_id:
        raise ValueError("无法从图片 URL 中解析 photo_id")
    sid = scramble_id
    if not sid:
        client = jm_adapter.get_client()
        if hasattr(client, "get_scramble_id"):
            sid = str(client.get_scramble_id(photo_id))
        else:
            sid = str(jm_adapter.get_api_client().get_scramble_id(photo_id))
    return sid, f"page|{url}|{sid}"


def _fetch_raw_page_sync(url: str, sid: str) -> Tuple[bytes, int, str]:
    client = jm_adapter.get_client()
    parsed = urlsplit(url)
    pinned = [str(d).strip().split("/")[0] for d in (config_manager.get_settings().pinned_image_domains or []) if str(d).strip()]
    candidates = []
    if parsed.scheme and parsed.netloc:
        for clean_dom in pinned:
            alt_url = urlunsplit((parsed.scheme, clean_dom, parsed.path, parsed.query, parsed.fragment))
            if alt_url not in candidates:
                candidates.append(alt_url)
    if url not in candidates:
        candidates.append(url)
    if parsed.scheme and parsed.netloc:
        for dom in JmModuleConfig.DOMAIN_IMAGE_LIST or []:
            clean_dom = str(dom).strip().split("/")[0]
            if not clean_dom or clean_dom == parsed.netloc:
                continue
            alt_url = urlunsplit((parsed.scheme, clean_dom, parsed.path, parsed.query, parsed.fragment))
            if alt_url not in candidates:
                candidates.append(alt_url)
            if len(candidates) >= 3:
                break

    last_exc: Optional[Exception] = None
    for candidate_url in candidates:
        try:
            resp = client.get_jm_image(candidate_url)
            resp.require_success()
            if not resp.content:
                raise ValueError("图片响应数据为空")
            num = JmImageTool.get_num_by_url(sid, candidate_url)
            clean_url = candidate_url.split("?", 1)[0].split("#", 1)[0].lower()
            if (
                num == 0
                or clean_url.endswith(".gif")
                or detect_image_mime(resp.content, fallback="") == "image/gif"
                or JmcomicClient.img_is_not_need_to_decode(candidate_url, resp)
            ):
                return resp.content, 0, detect_image_mime(resp.content, fallback="image/webp")
            return resp.content, num, "image/webp"
        except Exception as exc:
            last_exc = exc

    raise last_exc or RuntimeError(f"图片拉取失败: url={url}")


def fetch_and_decode_image_sync(url: str, scramble_id: Optional[str] = None) -> Tuple[bytes, str]:
    """同步执行图片拉取与反混淆（含同 key 并发去重）。"""
    sid, cache_key = _resolve_page_cache_key(url, scramble_id)
    cached = image_cache.get(cache_key)
    if cached is not None:
        return cached, detect_image_mime(cached, fallback="image/webp")

    def _work() -> Tuple[bytes, str]:
        again = image_cache.get(cache_key)
        if again is not None:
            return again, detect_image_mime(again, fallback="image/webp")
        raw_bytes, num, mime = _fetch_raw_page_sync(url, sid)
        if num == 0:
            image_cache.put(cache_key, raw_bytes)
            return raw_bytes, mime
        decoded = decode_scrambled_image(raw_bytes, num)
        image_cache.put(cache_key, decoded)
        return decoded, detect_image_mime(decoded, fallback="image/webp")

    return _sync_inflight.run(cache_key, _work)


async def fetch_and_decode_image_async(url: str, scramble_id: Optional[str] = None) -> Tuple[bytes, str, str]:
    """异步执行图片代理：I/O 拉取与 CPU 解码池分离 + Singleflight 去重 + ETag。"""
    sid, cache_key = await run_blocking(_resolve_page_cache_key, url, scramble_id)
    cached = await run_blocking(image_cache.get, cache_key)
    if cached is not None:
        return cached, detect_image_mime(cached, fallback="image/webp"), compute_image_etag(cached)

    async def _work() -> Tuple[bytes, str, str]:
        again = await run_blocking(image_cache.get, cache_key)
        if again is not None:
            return again, detect_image_mime(again, fallback="image/webp"), compute_image_etag(again)
        raw_bytes, num, mime = await run_blocking(_fetch_raw_page_sync, url, sid)
        if num == 0:
            await run_blocking(image_cache.put, cache_key, raw_bytes)
            return raw_bytes, mime, compute_image_etag(raw_bytes)
        decoded = await run_cpu(decode_scrambled_image, raw_bytes, num)
        await run_blocking(image_cache.put, cache_key, decoded)
        return decoded, detect_image_mime(decoded, fallback="image/webp"), compute_image_etag(decoded)

    return await _async_inflight.run(cache_key, _work)


def _fetch_cover_uncached_sync(album_id: str, size: str) -> Tuple[bytes, str]:
    client = jm_adapter.get_client()
    domains = list(dict.fromkeys(JmModuleConfig.DOMAIN_IMAGE_LIST or []))
    candidate_domains = domains[:3] if domains else [None]
    candidate_sizes = [size] if size in ("", "_3x4") else [size, ""]
    if size == "_3x4":
        candidate_sizes.append("")

    last_exc: Optional[Exception] = None
    for sz in candidate_sizes:
        for dom in candidate_domains:
            try:
                cover_url = JmcomicText.get_album_cover_url(album_id, image_domain=dom, size=sz)
                resp = client.get_jm_image(cover_url)
                resp.require_success()
                if not resp.content:
                    raise ValueError("封面响应数据为空")
                content_type = detect_image_mime(resp.content, fallback="image/jpeg")
                return resp.content, content_type
            except Exception as exc:
                last_exc = exc

    raise last_exc or RuntimeError(f"封面拉取失败: album_id={album_id}")


def fetch_cover_sync(album_id: str, size: str = "") -> Tuple[bytes, str]:
    """同步拉取漫画封面并走磁盘缓存（多 CDN 域名回退 + Singleflight 去重）。"""
    cache_key = f"cover|{album_id}|{size}"
    cached = image_cache.get(cache_key)
    if cached is not None:
        return cached, detect_image_mime(cached, fallback="image/jpeg")

    def _work() -> Tuple[bytes, str]:
        again = image_cache.get(cache_key)
        if again is not None:
            return again, detect_image_mime(again, fallback="image/jpeg")
        content, content_type = _fetch_cover_uncached_sync(album_id, size)
        image_cache.put(cache_key, content)
        return content, content_type

    return _sync_inflight.run(cache_key, _work)


async def fetch_cover_async(album_id: str, size: str = "") -> Tuple[bytes, str, str]:
    """异步拉取封面，附带 Singleflight 去重与 ETag。"""
    cache_key = f"cover|{album_id}|{size}"
    cached = await run_blocking(image_cache.get, cache_key)
    if cached is not None:
        return cached, detect_image_mime(cached, fallback="image/jpeg"), compute_image_etag(cached)

    async def _work() -> Tuple[bytes, str, str]:
        again = await run_blocking(image_cache.get, cache_key)
        if again is not None:
            return again, detect_image_mime(again, fallback="image/jpeg"), compute_image_etag(again)
        content, content_type = await run_blocking(_fetch_cover_uncached_sync, album_id, size)
        await run_blocking(image_cache.put, cache_key, content)
        return content, content_type, compute_image_etag(content)

    return await _async_inflight.run(cache_key, _work)


_BLOCKED_HOST_SUFFIXES = (".local", ".internal", ".localhost")
_MAX_ASSET_BYTES = 20 * 1024 * 1024
_MAX_ASSET_REDIRECTS = 3


def _is_disallowed_ip(ip_obj: ipaddress._BaseAddress) -> bool:
    if isinstance(ip_obj, ipaddress.IPv6Address) and ip_obj.ipv4_mapped is not None:
        if _is_disallowed_ip(ip_obj.ipv4_mapped):
            return True
    return bool(
        not ip_obj.is_global
        or ip_obj.is_private
        or ip_obj.is_loopback
        or ip_obj.is_link_local
        or ip_obj.is_multicast
        or ip_obj.is_reserved
        or ip_obj.is_unspecified
    )


def _normalize_and_validate_asset_url(raw_url: str) -> str:
    raw = str(raw_url or "").strip()
    if not raw:
        raise ValueError("图片 URL 不能为空")
    if raw.startswith("//"):
        raw = f"https:{raw}"
    elif "://" not in raw:
        domains = list(dict.fromkeys(JmModuleConfig.DOMAIN_IMAGE_LIST or []))
        dom = str(domains[0]).strip().split("/")[0] if domains else "cdn-msp2.jmapiproxy3.cc"
        raw = f"https://{dom}/{raw.lstrip('/')}"

    parsed = urlsplit(raw)
    if parsed.scheme.lower() not in ("http", "https") or not parsed.netloc:
        raise ValueError("不支持的资源 URL 协议")
    if parsed.username or parsed.password:
        raise ValueError("不支持包含认证信息的资源 URL")
    host = (parsed.hostname or "").strip().lower().rstrip(".")
    if not host or host == "localhost" or host.endswith(_BLOCKED_HOST_SUFFIXES):
        raise ValueError("拒绝访问本地或内网资源地址")
    try:
        ip_val = ipaddress.ip_address(host)
        if _is_disallowed_ip(ip_val):
            raise ValueError("拒绝访问私网或保留 IP 地址")
    except ValueError as exc:
        if "拒绝访问" in str(exc):
            raise
        try:
            infos = socket.getaddrinfo(host, None)
            if not infos:
                raise ValueError("目标域名未解析到有效地址")
            for info in infos:
                addr = info[4][0].split("%", 1)[0]
                ip_resolved = ipaddress.ip_address(addr)
                if _is_disallowed_ip(ip_resolved):
                    raise ValueError("目标域名解析到私网或保留 IP 地址")
        except socket.gaierror as gai_exc:
            # 仅在启用代理且目标为多段公网域名时允许交由代理侧解析，其余情况严格拒绝
            if not config_manager.get_settings().proxy_enabled or "." not in host:
                raise ValueError("目标域名无法解析") from gai_exc

    return raw


def _fetch_asset_uncached_sync(url: str) -> Tuple[bytes, str]:
    client = jm_adapter.get_client(prefer_auth=False)
    current_url = _normalize_and_validate_asset_url(url)

    for _ in range(_MAX_ASSET_REDIRECTS + 1):
        if hasattr(client, "postman") and hasattr(client.postman, "get"):
            resp = client.postman.get(
                current_url,
                headers=JmModuleConfig.new_html_headers(),
                allow_redirects=False,
                cookies={},
            )
            status = int(getattr(resp, "status_code", 200) or 200)
            if status in (301, 302, 303, 307, 308):
                headers = getattr(resp, "headers", None) or {}
                location = headers.get("location") or headers.get("Location") or ""
                if not location:
                    raise ValueError("重定向响应缺少目标地址")
                current_url = _normalize_and_validate_asset_url(urljoin(current_url, str(location)))
                continue
            if status != 200:
                raise RuntimeError(f"HTTP 状态异常: {status}")
            content = getattr(resp, "content", b"") or b""
        else:
            resp = client.get_jm_image(current_url)
            resp.require_success()
            content = resp.content or b""

        if not content:
            raise ValueError("资源响应数据为空")
        if len(content) > _MAX_ASSET_BYTES:
            raise ValueError("媒体资源体积超出限制")
        content_type = detect_image_mime(content, fallback="")
        if not content_type:
            raise ValueError("目标资源不是受支持的图片格式")
        return content, content_type

    raise ValueError("媒体资源重定向次数过多")


async def fetch_asset_async(url: str) -> Tuple[bytes, str, str]:
    """安全拉取小说封面/创作者头像等通用媒体资源（SSRF 校验 + Singleflight + LRU + ETag）。"""
    normalized = await run_blocking(_normalize_and_validate_asset_url, url)
    cache_key = f"asset|{normalized}"
    cached = await run_blocking(image_cache.get, cache_key)
    if cached is not None:
        return cached, detect_image_mime(cached, fallback="image/jpeg"), compute_image_etag(cached)

    async def _work() -> Tuple[bytes, str, str]:
        again = await run_blocking(image_cache.get, cache_key)
        if again is not None:
            return again, detect_image_mime(again, fallback="image/jpeg"), compute_image_etag(again)
        content, content_type = await run_blocking(_fetch_asset_uncached_sync, normalized)
        await run_blocking(image_cache.put, cache_key, content)
        return content, content_type, compute_image_etag(content)

    return await _async_inflight.run(cache_key, _work)
