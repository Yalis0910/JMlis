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

_PHOTO_PATH_RE = re.compile(r"^/media/photos/(\d+)/[^/]+")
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
        while True:
            fut = self._inflight.get(full_key)
            if fut is not None:
                try:
                    return await asyncio.shield(fut)
                except asyncio.CancelledError:
                    # 若等待者自身被取消，必须原样上抛，不可吞掉取消信号
                    cur_task = asyncio.current_task()
                    if cur_task is not None and hasattr(cur_task, "cancelling") and cur_task.cancelling() > 0:
                        raise
                    # 仅当 leader 被取消而等待者自身仍存活时重试成为新 leader
                    if not fut.cancelled():
                        raise
                    continue

            fut = loop.create_future()
            # 防止 leader 失败且无等待者时产生 "Future exception was never retrieved" 警告
            fut.add_done_callback(lambda f: f.exception() if not f.cancelled() else None)
            self._inflight[full_key] = fut
            try:
                res = await coro_factory()
                if not fut.done():
                    fut.set_result(res)
                return res
            except asyncio.CancelledError:
                if not fut.done():
                    fut.cancel()
                raise
            except BaseException as exc:
                if not fut.done():
                    fut.set_exception(exc)
                raise
            finally:
                if self._inflight.get(full_key) is fut:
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
        # filename -> (size_bytes, last_utime_epoch, cached_etag)
        self._index: "OrderedDict[str, Tuple[int, float, Optional[str]]]" = OrderedDict()
        self._total_bytes: int = 0
        self.cache_dir.mkdir(parents=True, exist_ok=True)
        with self._lock:
            self._rebuild_index_locked()

    def configure(self, cache_dir: str, max_files: int, max_size_mb: int) -> None:
        evicted: list[Path] = []
        with self._lock:
            self.cache_dir = Path(cache_dir)
            self.max_files = max(50, int(max_files))
            self.max_size_mb = max(32, int(max_size_mb))
            self.cache_dir.mkdir(parents=True, exist_ok=True)
            self._rebuild_index_locked()
            evicted = self._collect_evictions_locked()
        self._unlink_paths(evicted)

    def _rebuild_index_locked(self) -> None:
        self._index.clear()
        self._total_bytes = 0
        if not self.cache_dir.exists():
            return
        entries = []
        for p in self.cache_dir.iterdir():
            if not p.is_file():
                continue
            if ".tmp." in p.name:
                try:
                    p.unlink(missing_ok=True)
                except OSError:
                    pass
                continue
            try:
                st = p.stat()
                entries.append((st.st_mtime, p.name, st.st_size))
            except OSError:
                continue
        entries.sort(key=lambda item: item[0])
        for mtime, name, size in entries:
            self._index[name] = (size, mtime, None)
            self._total_bytes += size

    def _path_for(self, key: str) -> Path:
        digest = hashlib.sha256(key.encode("utf-8")).hexdigest()
        return self.cache_dir / f"{digest}.img"

    def get_with_etag(self, key: str) -> Optional[Tuple[bytes, str]]:
        path = self._path_for(key)
        name = path.name
        now = time.time()
        cached_etag: Optional[str] = None
        should_utime = False
        with self._lock:
            meta = self._index.get(name)
            if meta is None:
                if not path.is_file():
                    return None
                try:
                    st = path.stat()
                    meta = (st.st_size, st.st_mtime, None)
                    self._index[name] = meta
                    self._total_bytes += st.st_size
                except OSError:
                    return None
            elif not path.is_file():
                self._index.pop(name, None)
                self._total_bytes = max(0, self._total_bytes - meta[0])
                return None

            size, last_mtime, cached_etag = meta
            if now - last_mtime >= _UTIME_THROTTLE_SECONDS:
                should_utime = True
                last_mtime = now
            self._index[name] = (size, last_mtime, cached_etag)
            self._index.move_to_end(name)

        if should_utime:
            try:
                os.utime(path, None)
            except OSError:
                pass

        try:
            data = path.read_bytes()
        except OSError as exc:
            logger.warning("读取图片缓存失败: %s", exc)
            with self._lock:
                removed = self._index.pop(name, None)
                if removed is not None:
                    self._total_bytes = max(0, self._total_bytes - removed[0])
            return None

        if cached_etag is None:
            cached_etag = compute_image_etag(data)
            with self._lock:
                cur = self._index.get(name)
                if cur is not None:
                    self._index[name] = (cur[0], cur[1], cached_etag)
        return data, cached_etag

    def get(self, key: str) -> Optional[bytes]:
        hit = self.get_with_etag(key)
        return hit[0] if hit is not None else None

    def put(self, key: str, content: bytes, *, etag: Optional[str] = None) -> str:
        path = self._path_for(key)
        name = path.name
        now = time.time()
        size = len(content)
        resolved_etag = etag or compute_image_etag(content)
        tmp_path = path.with_name(f"{name}.tmp.{threading.get_ident()}.{time.time_ns()}")
        evicted: list[Path] = []
        try:
            self.cache_dir.mkdir(parents=True, exist_ok=True)
            tmp_path.write_bytes(content)
            os.replace(tmp_path, path)
            with self._lock:
                prev = self._index.pop(name, None)
                if prev is not None:
                    self._total_bytes = max(0, self._total_bytes - prev[0])
                self._index[name] = (size, now, resolved_etag)
                self._total_bytes += size
                evicted = self._collect_evictions_locked()
        except OSError as exc:
            logger.warning("写入图片缓存失败: %s", exc)
            try:
                tmp_path.unlink(missing_ok=True)
            except OSError:
                pass
        if evicted:
            self._unlink_paths(evicted)
        return resolved_etag

    def _collect_evictions_locked(self) -> list[Path]:
        limit_bytes = self.max_size_mb * 1024 * 1024
        evicted: list[Path] = []
        while self._index and (len(self._index) > self.max_files or self._total_bytes > limit_bytes):
            oldest_name, (sz, _, _) = self._index.popitem(last=False)
            self._total_bytes = max(0, self._total_bytes - sz)
            evicted.append(self.cache_dir / oldest_name)
        return evicted

    @staticmethod
    def _unlink_paths(paths: list[Path]) -> None:
        for p in paths:
            try:
                p.unlink(missing_ok=True)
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

    with Image.open(BytesIO(content)) as raw_img:
        if getattr(raw_img, "is_animated", False):
            return content
        img = raw_img.convert("RGB") if raw_img.mode not in ("RGB", "RGBA") else raw_img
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
    # method=1 相比 Pillow 默认 method=4 编码提速 3~5 倍且保持相近画质与体积
    decoded.save(buf, format="WEBP", quality=92, method=1)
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
    raw = str(url or "").strip()
    if not raw:
        return None
    parsed = urlsplit(raw)
    path = parsed.path or ""
    if ".." in path.split("/"):
        return None
    m = _PHOTO_PATH_RE.match(path)
    return m.group(1) if m else None


def _resolve_page_cache_key(url: str, scramble_id: Optional[str]) -> Tuple[str, str]:
    normalized_url = _normalize_and_validate_image_url(url)
    photo_id = parse_photo_id_from_url(normalized_url)
    if not photo_id:
        raise ValueError("无法从图片 URL 中解析 photo_id")
    sid = scramble_id
    if not sid:
        client = jm_adapter.get_client()
        if hasattr(client, "get_scramble_id"):
            sid = str(client.get_scramble_id(photo_id))
        else:
            sid = str(jm_adapter.get_api_client().get_scramble_id(photo_id))
    return sid, f"page|{normalized_url}|{sid}"


def _build_image_request_headers(client: object) -> Dict[str, str]:
    is_api_fn = getattr(client, "is_api", None)
    if callable(is_api_fn) and is_api_fn():
        return {**JmModuleConfig.APP_HEADERS_TEMPLATE, **JmModuleConfig.APP_HEADERS_IMAGE}
    return JmModuleConfig.new_html_headers()


def _fetch_raw_page_sync(url: str, sid: str) -> Tuple[bytes, int, str]:
    # 先做语法与私网 IP 校验（允许主域名暂未解析，以便后续自动回退到白名单备用图床 CDN）
    normalized_url = _validate_remote_http_url(url, allow_unresolved_dns=True)
    if not parse_photo_id_from_url(normalized_url):
        raise ValueError("无法从图片 URL 中解析 photo_id")

    client = jm_adapter.get_client(prefer_auth=False)
    parsed = urlsplit(normalized_url)
    pinned = [str(d).strip().split("/")[0] for d in (config_manager.get_settings().pinned_image_domains or []) if str(d).strip()]
    candidates = []
    if parsed.scheme and parsed.netloc:
        for clean_dom in pinned:
            alt_url = urlunsplit((parsed.scheme, clean_dom, parsed.path, parsed.query, parsed.fragment))
            if alt_url not in candidates:
                candidates.append(alt_url)
    if normalized_url not in candidates:
        candidates.append(normalized_url)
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
            validated_candidate = _normalize_and_validate_image_url(candidate_url)
            if hasattr(client, "postman") and hasattr(client.postman, "get"):
                content = _fetch_via_postman_no_redirect(
                    client,
                    validated_candidate,
                    headers=_build_image_request_headers(client),
                    allow_unresolved_dns=False,
                )
            else:
                resp = client.get_jm_image(validated_candidate)
                resp.require_success()
                content = getattr(resp, "content", b"") or b""
                if not content:
                    raise ValueError("图片响应数据为空")
                if len(content) > _MAX_ASSET_BYTES:
                    raise ValueError("图片体积超出限制")
                if not detect_image_mime(content, fallback=""):
                    raise ValueError("目标资源不是受支持的图片格式")

            num = JmImageTool.get_num_by_url(sid, validated_candidate)
            clean_url = validated_candidate.split("?", 1)[0].split("#", 1)[0].lower()
            mime = detect_image_mime(content, fallback="image/webp")
            if (
                num == 0
                or clean_url.endswith(".gif")
                or mime == "image/gif"
                or JmcomicClient.img_is_not_need_to_decode(validated_candidate, None)
            ):
                return content, 0, mime
            return content, num, "image/webp"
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
    """异步执行图片代理：I/O 拉取与 CPU 解码池分离 + Singleflight 去重 + 缓存 ETag。"""
    sid, cache_key = await run_blocking(_resolve_page_cache_key, url, scramble_id)
    cached = await run_blocking(image_cache.get_with_etag, cache_key)
    if cached is not None:
        data, etag = cached
        return data, detect_image_mime(data, fallback="image/webp"), etag

    async def _work() -> Tuple[bytes, str, str]:
        again = await run_blocking(image_cache.get_with_etag, cache_key)
        if again is not None:
            data, etag = again
            return data, detect_image_mime(data, fallback="image/webp"), etag
        raw_bytes, num, mime = await run_blocking(_fetch_raw_page_sync, url, sid)
        if num == 0:
            etag = await run_blocking(image_cache.put, cache_key, raw_bytes)
            return raw_bytes, mime, etag
        decoded = await run_cpu(decode_scrambled_image, raw_bytes, num)
        etag = await run_blocking(image_cache.put, cache_key, decoded)
        return decoded, detect_image_mime(decoded, fallback="image/webp"), etag

    return await _async_inflight.run(cache_key, _work)


def _fetch_cover_uncached_sync(album_id: str, size: str) -> Tuple[bytes, str]:
    client = jm_adapter.get_client(prefer_auth=False)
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
    """异步拉取封面，附带 Singleflight 去重与缓存 ETag。"""
    cache_key = f"cover|{album_id}|{size}"
    cached = await run_blocking(image_cache.get_with_etag, cache_key)
    if cached is not None:
        data, etag = cached
        return data, detect_image_mime(data, fallback="image/jpeg"), etag

    async def _work() -> Tuple[bytes, str, str]:
        again = await run_blocking(image_cache.get_with_etag, cache_key)
        if again is not None:
            data, etag = again
            return data, detect_image_mime(data, fallback="image/jpeg"), etag
        content, content_type = await run_blocking(_fetch_cover_uncached_sync, album_id, size)
        etag = await run_blocking(image_cache.put, cache_key, content)
        return content, content_type, etag

    return await _async_inflight.run(cache_key, _work)


_BLOCKED_HOST_SUFFIXES = (".local", ".internal", ".localhost")
_MAX_ASSET_BYTES = 20 * 1024 * 1024
_MAX_ASSET_REDIRECTS = 3
_DNS_CACHE_TTL_SECONDS = 300.0
_DNS_CACHE_MAX_SIZE = 512
_DNS_CACHE_LOCK = threading.Lock()
_DNS_VERIFIED_CACHE: "OrderedDict[str, float]" = OrderedDict()


def clear_dns_validation_cache() -> None:
    """清空 SSRF 公网域名 DNS 校验缓存（主要用于测试隔离）。"""
    with _DNS_CACHE_LOCK:
        _DNS_VERIFIED_CACHE.clear()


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


def _looks_like_ipv4_literal(host: str) -> bool:
    parts = host.split(".")
    if not (1 <= len(parts) <= 4):
        return False
    for p in parts:
        if not p:
            return False
        low = p.lower()
        if low.startswith("0x"):
            if len(low) == 2 or not all(ch in "0123456789abcdef" for ch in low[2:]):
                return False
        elif not p.isdigit():
            return False
    return True


def _validate_remote_http_url(raw_url: str, *, allow_unresolved_dns: bool = False) -> str:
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

    if _looks_like_ipv4_literal(host):
        try:
            canonical = ipaddress.IPv4Address(socket.inet_aton(host))
        except OSError as exc:
            raise ValueError("拒绝访问非标准 IP 地址") from exc
        if str(canonical) != host or _is_disallowed_ip(canonical):
            raise ValueError("拒绝访问私网或非标准 IP 地址")
        return raw

    try:
        ip_val = ipaddress.ip_address(host)
        if _is_disallowed_ip(ip_val):
            raise ValueError("拒绝访问私网或保留 IP 地址")
    except ValueError as exc:
        if "拒绝访问" in str(exc):
            raise
        now_mono = time.monotonic()
        with _DNS_CACHE_LOCK:
            cached_exp = _DNS_VERIFIED_CACHE.get(host)
            if cached_exp is not None:
                if now_mono < cached_exp:
                    _DNS_VERIFIED_CACHE.move_to_end(host)
                    return raw
                _DNS_VERIFIED_CACHE.pop(host, None)
        try:
            infos = socket.getaddrinfo(host, None)
            if not infos:
                raise ValueError("目标域名未解析到有效地址")
            for info in infos:
                addr = info[4][0].split("%", 1)[0]
                ip_resolved = ipaddress.ip_address(addr)
                if _is_disallowed_ip(ip_resolved):
                    raise ValueError("目标域名解析到私网或保留 IP 地址")
            # 仅缓存已完整通过公网校验的域名，避免私网/失败结果被错误缓存
            with _DNS_CACHE_LOCK:
                _DNS_VERIFIED_CACHE[host] = time.monotonic() + _DNS_CACHE_TTL_SECONDS
                _DNS_VERIFIED_CACHE.move_to_end(host)
                while len(_DNS_VERIFIED_CACHE) > _DNS_CACHE_MAX_SIZE:
                    _DNS_VERIFIED_CACHE.popitem(last=False)
        except socket.gaierror as gai_exc:
            if "." not in host:
                raise ValueError("目标域名无法解析") from gai_exc
            # 仅在启用代理（交由远程代理解析）、命中已知 JM 图床白名单域名或显式允许时放行
            known_hosts = {
                str(d).strip().lower().split("/")[0].split(":")[0].rstrip(".")
                for d in (
                    list(JmModuleConfig.DOMAIN_IMAGE_LIST or [])
                    + list(config_manager.get_settings().pinned_image_domains or [])
                )
                if str(d).strip()
            }
            if (
                not allow_unresolved_dns
                and not config_manager.get_settings().proxy_enabled
                and host not in known_hosts
            ):
                raise ValueError("目标域名无法解析") from gai_exc

    return raw


def _normalize_and_validate_asset_url(raw_url: str) -> str:
    return _validate_remote_http_url(raw_url, allow_unresolved_dns=False)


def _normalize_and_validate_image_url(raw_url: str) -> str:
    return _validate_remote_http_url(raw_url, allow_unresolved_dns=False)


def _fetch_via_postman_no_redirect(
    client: object,
    start_url: str,
    *,
    headers: Dict[str, str],
    allow_unresolved_dns: bool,
) -> bytes:
    current_url = start_url
    for _ in range(_MAX_ASSET_REDIRECTS + 1):
        resp = client.postman.get(
            current_url,
            headers=headers,
            allow_redirects=False,
            cookies={},
        )
        status = int(getattr(resp, "status_code", 200) or 200)
        if status in (301, 302, 303, 307, 308):
            resp_headers = getattr(resp, "headers", None) or {}
            location = resp_headers.get("location") or resp_headers.get("Location") or ""
            if not location:
                raise ValueError("重定向响应缺少目标地址")
            current_url = _validate_remote_http_url(
                urljoin(current_url, str(location)),
                allow_unresolved_dns=False,
            )
            continue
        if status != 200:
            raise RuntimeError(f"HTTP 状态异常: {status}")
        content = getattr(resp, "content", b"") or b""
        if not content:
            raise ValueError("资源响应数据为空")
        if len(content) > _MAX_ASSET_BYTES:
            raise ValueError("媒体资源体积超出限制")
        if not detect_image_mime(content, fallback=""):
            raise ValueError("目标资源不是受支持的图片格式")
        return content

    raise ValueError("媒体资源重定向次数过多")


def _build_asset_candidate_urls(normalized_url: str) -> list:
    candidates = []
    parsed = urlsplit(normalized_url)
    pinned = [
        str(d).strip().split("/")[0]
        for d in (config_manager.get_settings().pinned_image_domains or [])
        if str(d).strip()
    ]
    can_rewrite = parsed.scheme and parsed.netloc and (parsed.path or "").startswith("/media/")
    if can_rewrite:
        for clean_dom in pinned:
            alt_url = urlunsplit((parsed.scheme, clean_dom, parsed.path, parsed.query, parsed.fragment))
            if alt_url not in candidates:
                candidates.append(alt_url)
    if normalized_url not in candidates:
        candidates.append(normalized_url)
    if can_rewrite:
        for dom in JmModuleConfig.DOMAIN_IMAGE_LIST or []:
            clean_dom = str(dom).strip().split("/")[0]
            if not clean_dom or clean_dom == parsed.netloc:
                continue
            alt_url = urlunsplit((parsed.scheme, clean_dom, parsed.path, parsed.query, parsed.fragment))
            if alt_url not in candidates:
                candidates.append(alt_url)
            if len(candidates) >= 3:
                break
    return candidates


def _fetch_asset_uncached_sync(url: str) -> Tuple[bytes, str]:
    client = jm_adapter.get_client(prefer_auth=False)
    current_url = _normalize_and_validate_asset_url(url)
    candidates = _build_asset_candidate_urls(current_url)

    last_exc: Optional[Exception] = None
    for candidate_url in candidates:
        try:
            validated_candidate = _normalize_and_validate_asset_url(candidate_url)
            if hasattr(client, "postman") and hasattr(client.postman, "get"):
                content = _fetch_via_postman_no_redirect(
                    client,
                    validated_candidate,
                    headers=JmModuleConfig.new_html_headers(),
                    allow_unresolved_dns=False,
                )
                return content, detect_image_mime(content, fallback="image/jpeg")

            resp = client.get_jm_image(validated_candidate)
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
        except ValueError as exc:
            msg = str(exc)
            if any(k in msg for k in ("拒绝访问", "私网", "保留 IP", "本地", "不支持", "重定向")):
                raise
            last_exc = exc
        except Exception as exc:
            last_exc = exc

    raise last_exc or RuntimeError(f"媒体资源拉取失败: url={url}")


async def fetch_asset_async(url: str) -> Tuple[bytes, str, str]:
    """安全拉取小说封面/创作者头像等通用媒体资源（SSRF 校验 + Singleflight + LRU + 缓存 ETag）。"""
    normalized = await run_blocking(_normalize_and_validate_asset_url, url)
    cache_key = f"asset|{normalized}"
    cached = await run_blocking(image_cache.get_with_etag, cache_key)
    if cached is not None:
        data, etag = cached
        return data, detect_image_mime(data, fallback="image/jpeg"), etag

    async def _work() -> Tuple[bytes, str, str]:
        again = await run_blocking(image_cache.get_with_etag, cache_key)
        if again is not None:
            data, etag = again
            return data, detect_image_mime(data, fallback="image/jpeg"), etag
        content, content_type = await run_blocking(_fetch_asset_uncached_sync, normalized)
        etag = await run_blocking(image_cache.put, cache_key, content)
        return content, content_type, etag

    return await _async_inflight.run(cache_key, _work)
