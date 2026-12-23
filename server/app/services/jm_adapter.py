from collections import OrderedDict
from concurrent.futures import ThreadPoolExecutor
import csv
from datetime import datetime, timedelta, timezone
import html
import io
import ipaddress
import json
import logging
import math
import re
import threading
import time
from html.parser import HTMLParser
from typing import Any, Callable, Dict, List, Optional, Tuple
from urllib.parse import urlparse

from jmcomic import JmMagicConstants, JmOption, JmcomicText

from app.core.config import config_manager
from app.core.security import decrypt_secret, encrypt_secret
from app.db.repositories import album_meta_cache_repo
from app.services.jm_extra import JMNovelCreatorMixin

logger = logging.getLogger("jm_panel.adapter")


def _safe_int(value: Any, default: int = 0) -> int:
    try:
        if value is None or isinstance(value, bool):
            return default
        if isinstance(value, (int, float)):
            return int(value)
        text = str(value).strip()
        return int(float(text)) if text else default
    except (TypeError, ValueError):
        return default


def _safe_float(value: Any, default: float = 0.0) -> float:
    try:
        if value is None or isinstance(value, bool):
            return default
        text = str(value).strip()
        return float(text) if text else default
    except (TypeError, ValueError):
        return default


class _PlainTextHTMLParser(HTMLParser):
    """将禁漫接口返回的 HTML 片段安全清洗为纯文本。"""

    _BLOCK_END_TAGS = {"div", "p", "li", "blockquote", "tr", "h1", "h2", "h3", "h4", "h5", "h6"}

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self._chunks: List[str] = []
        self._skip_depth = 0

    def handle_starttag(self, tag: str, attrs: list[tuple[str, Optional[str]]]) -> None:
        t = tag.lower()
        if t in ("script", "style"):
            self._skip_depth += 1
        elif t == "br" and self._skip_depth == 0:
            self._chunks.append("\n")
        elif t == "img" and self._skip_depth == 0:
            alt = dict(attrs).get("alt") or ""
            if alt.strip():
                self._chunks.append(alt.strip())

    def handle_endtag(self, tag: str) -> None:
        t = tag.lower()
        if t in ("script", "style"):
            if self._skip_depth > 0:
                self._skip_depth -= 1
        elif t in self._BLOCK_END_TAGS and self._skip_depth == 0:
            if self._chunks and not self._chunks[-1].endswith("\n"):
                self._chunks.append("\n")

    def handle_data(self, data: str) -> None:
        if self._skip_depth == 0 and data:
            self._chunks.append(data)

    def get_text(self) -> str:
        raw = "".join(self._chunks).replace("\r\n", "\n").replace("\r", "\n").replace("\xa0", " ")
        lines = [re.sub(r"[ \t]+", " ", line).strip() for line in raw.split("\n")]
        cleaned = "\n".join(lines)
        return re.sub(r"\n{3,}", "\n\n", cleaned).strip()


def clean_html_text(raw: Any) -> str:
    """剥离 HTML 标签并解码字符实体，保留正常换行与文本内容。"""
    if raw is None:
        return ""
    text = str(raw)
    if not text:
        return ""
    if "<" not in text and "&" not in text:
        return text.strip()
    parser = _PlainTextHTMLParser()
    parser.feed(text)
    parser.close()
    result = parser.get_text()
    # 处理双重转义实体（如 &amp;nbsp; -> &nbsp;）
    if "&" in result:
        result = html.unescape(result).replace("\xa0", " ").strip()
    return result


def _cover_proxy_url(album_id: str) -> str:
    return f"/api/v2/media/cover/{album_id}"


def _format_page_albums(page_obj) -> Dict[str, Any]:
    albums = []
    for aid, info in page_obj.content:
        aid_str = str(aid)
        item = {
            "album_id": aid_str,
            "title": info.get("name", ""),
            "author": info.get("author", "") if isinstance(info.get("author"), str) else ", ".join(info.get("author") or []),
            "tags": info.get("tags", []) or [],
            "cover_url": _cover_proxy_url(aid_str),
        }
        cat_val = info.get("category")
        cat_title = str((cat_val.get("title") if isinstance(cat_val, dict) else cat_val) or "").strip()
        if cat_title:
            item["category"] = cat_title
        for key in ("update_date", "views", "likes", "page_count"):
            if info.get(key) not in (None, ""):
                item[key] = info[key]
        albums.append(item)

    return {
        "albums": albums,
        "total": int(getattr(page_obj, "total", len(albums)) or 0),
        "page_count": int(getattr(page_obj, "page_count", 1) or 1),
        "page_size": int(getattr(page_obj, "page_size", len(albums) or 20) or 20),
    }


def _normalize_raw_album_list(items: Any) -> List[Dict[str, Any]]:
    if not isinstance(items, list):
        return []
    out = []
    for it in items:
        if not isinstance(it, dict):
            continue
        aid = str(it.get("id") or it.get("album_id") or "")
        if not aid:
            continue
        author_val = it.get("author", "")
        if isinstance(author_val, list):
            author_val = ", ".join(str(x) for x in author_val)
        cat = it.get("category")
        cat_title = str((cat.get("title") if isinstance(cat, dict) else cat) or "").strip()
        out.append(
            {
                "album_id": aid,
                "title": str(it.get("name") or it.get("title") or "").strip(),
                "author": str(author_val or ""),
                "tags": it.get("tags") if isinstance(it.get("tags"), list) else [],
                "category": cat_title,
                "cover_url": _cover_proxy_url(aid),
            }
        )
    return out


class JMProtocolAdapter(JMNovelCreatorMixin):
    """封装 jmcomic 客户端池、会话持久化和扩展 APP 接口。"""

    _clean_html = staticmethod(clean_html_text)
    _to_int = staticmethod(_safe_int)

    def __init__(self) -> None:
        self._lock = threading.RLock()
        self._anon_clients: Dict[str, Any] = {}
        self._user_client: Any = None
        self._api_user_client: Any = None
        self._html_user_client: Any = None
        self._user_impl: str = "api"
        self._username: str = ""
        self._password_enc: str = ""
        self._login_time: float = 0.0
        self._session_domain: str = ""
        self._avoid_session_domain: str = ""
        self._profile: Dict[str, Any] = {}
        self._paged_cache: Dict[Tuple[Any, ...], Tuple[float, Dict[str, Any]]] = {}
        self._paged_cache_ttl: float = 60.0
        self._meta_cache: "OrderedDict[Tuple[Any, ...], Tuple[float, Dict[str, Any]]]" = OrderedDict()
        self._meta_cache_max: int = 256
        self._album_tags_mem: "OrderedDict[Tuple[str, str], Tuple[float, Dict[str, Any]]]" = OrderedDict()
        self._album_tags_mem_max: int = 4096
        self._tag_enrich_sem = threading.Semaphore(2)
        self._tag_enrich_pool: Optional[ThreadPoolExecutor] = None
        self._tag_enrich_blocked_until: float = 0.0
        self._html_enrich_blocked_until: float = 0.0
        self._html_enrich_failures: int = 0
        self._auth_generation: int = 0
        self._auth_refresh_event: Optional[threading.Event] = None
        self._cached_scramble_id: Optional[str] = None
        self._cached_scramble_id_ts: float = 0.0
        self._scramble_id_ttl: float = 86400.0
        self._restore_session()

    def _get_tag_enrich_pool(self) -> ThreadPoolExecutor:
        with self._lock:
            pool = getattr(self, "_tag_enrich_pool", None)
            if pool is None:
                pool = ThreadPoolExecutor(max_workers=2, thread_name_prefix="jm-tag-enrich")
                self._tag_enrich_pool = pool
            return pool

    def _bump_auth_generation_locked(self) -> int:
        gen = int(getattr(self, "_auth_generation", 0)) + 1
        self._auth_generation = gen
        return gen

    def _ensure_meta_cache(self) -> "OrderedDict[Tuple[Any, ...], Tuple[float, Dict[str, Any]]]":
        cache = getattr(self, "_meta_cache", None)
        if cache is None:
            cache = OrderedDict()
            self._meta_cache = cache
        return cache

    def _meta_get(self, key: Tuple[Any, ...]) -> Optional[Dict[str, Any]]:
        now = time.monotonic()
        with self._lock:
            cache = self._ensure_meta_cache()
            hit = cache.get(key)
            if not hit:
                return None
            exp, data = hit
            if now >= exp:
                cache.pop(key, None)
                return None
            cache.move_to_end(key)
            return data

    def _meta_set(self, key: Tuple[Any, ...], data: Dict[str, Any], ttl: float) -> Dict[str, Any]:
        exp = time.monotonic() + ttl
        max_items = getattr(self, "_meta_cache_max", 256)
        with self._lock:
            cache = self._ensure_meta_cache()
            cache[key] = (exp, data)
            cache.move_to_end(key)
            while len(cache) > max_items:
                cache.popitem(last=False)
        return data

    def _meta_invalidate(self, key: Optional[Tuple[Any, ...]] = None) -> None:
        with self._lock:
            cache = getattr(self, "_meta_cache", None)
            if cache is None:
                return
            if key is None:
                cache.clear()
            else:
                cache.pop(key, None)

    def _build_option(self, impl: Optional[str] = None, cookies: Optional[Dict[str, str]] = None) -> JmOption:
        option = config_manager.load_jm_option()
        settings = config_manager.get_settings()
        option.client.impl = impl or settings.client_impl or "api"
        if cookies:
            option.update_cookies(cookies)
        return option

    def _ensure_pinned_image_domains(self) -> None:
        config_manager.apply_pinned_image_domains()

    def reset_clients(self) -> None:
        with self._lock:
            self._bump_auth_generation_locked()
            self._anon_clients.clear()
            self._user_client = None
            self._api_user_client = None
            self._html_user_client = None
            self._session_domain = ""
            self._avoid_session_domain = ""
            self._paged_cache.clear()
            self._meta_cache.clear()
            self._cached_scramble_id = None
            self._cached_scramble_id_ts = 0.0

    def get_client(self, impl: Optional[str] = None, prefer_auth: bool = True):
        need_refresh = False
        with self._lock:
            settings = config_manager.get_settings()
            target_impl = impl or settings.client_impl or "api"

            if prefer_auth and self._user_client is not None and (impl is None or impl == self._user_impl):
                return self._user_client

            if prefer_auth and self._user_client is None and self._username and self._password_enc:
                need_refresh = True

        if need_refresh:
            self.refresh_session()

        with self._lock:
            settings = config_manager.get_settings()
            target_impl = impl or settings.client_impl or "api"
            if prefer_auth and self._user_client is not None and (impl is None or impl == self._user_impl):
                return self._user_client
            if target_impl not in self._anon_clients:
                opt = self._build_option(impl=target_impl)
                self._anon_clients[target_impl] = opt.new_jm_client()
                self._ensure_pinned_image_domains()
            return self._anon_clients[target_impl]

    def get_api_client(self, prefer_auth: bool = True):
        return self.get_client(impl="api", prefer_auth=prefer_auth)

    def get_html_client(self, prefer_auth: bool = True):
        return self.get_client(impl="html", prefer_auth=prefer_auth)

    # ---------- 会话与认证 ----------

    @staticmethod
    def _is_credential_error(exc: Exception) -> bool:
        msg = str(exc)
        return any(
            k in msg
            for k in (
                "密碼",
                "密码",
                "帳號",
                "账号",
                "驗證碼",
                "验证码",
                "不存在",
                "錯誤",
                "错误",
                "封鎖",
                "封禁",
            )
        )

    def _api_login_on_verified_domain(
        self,
        client,
        username: str,
        password: str,
        *,
        prefer_skip_domain: str = "",
    ) -> Tuple[Any, str]:
        """在单个域名上执行 APP 端登录并立即校验鉴权接口可用性，避免分片会话错位或半死节点。"""
        raw_domains = list(getattr(client, "domain_list", None) or [])
        orig_domains: List[str] = []
        seen = set()
        for d in raw_domains:
            clean = str(d or "").strip()
            if clean and clean not in seen:
                seen.add(clean)
                orig_domains.append(clean)

        if not orig_domains or not hasattr(client, "req_api"):
            resp = client.login(username, password)
            return resp, (orig_domains[0] if orig_domains else "")

        skip_dom = str(prefer_skip_domain or "").strip()
        if skip_dom and skip_dom in orig_domains and len(orig_domains) > 1:
            candidates = [d for d in orig_domains if d != skip_dom] + [skip_dom]
        else:
            candidates = list(orig_domains)

        orig_retry = getattr(client, "retry_times", None)
        last_exc: Optional[Exception] = None
        fallback_result: Optional[Tuple[Any, str, Dict[str, str]]] = None

        try:
            for dom in candidates:
                client.domain_list = [dom]
                if orig_retry is not None:
                    client.retry_times = 0
                try:
                    client["cookies"] = {}
                except Exception:
                    pass

                try:
                    resp = client.login(username, password)
                except Exception as exc:
                    if self._is_credential_error(exc):
                        raise
                    logger.warning("JM APP 登录节点 %s 失败: %s", dom, exc)
                    last_exc = exc
                    continue

                login_cookies: Dict[str, str] = {}
                try:
                    raw_ck = client["cookies"]
                    if raw_ck:
                        login_cookies = dict(raw_ck)
                except Exception:
                    login_cookies = {}
                if fallback_result is None:
                    fallback_result = (resp, dom, login_cookies)

                verified = False
                check_info = ""
                try:
                    check = client.req_api(
                        "/favorite",
                        params={"page": 1, "folder_id": "0", "o": "mr"},
                        require_success=False,
                    )
                    http_code = int(getattr(check, "http_code", 0) or 0)
                    payload: Any = None
                    raw_text = getattr(check, "text", "")
                    if isinstance(raw_text, str) and raw_text.strip():
                        try:
                            payload = json.loads(raw_text)
                        except Exception:
                            payload = None
                    if payload is None:
                        payload = getattr(check, "model_data", None)
                    if (
                        200 <= http_code < 300
                        and isinstance(payload, dict)
                        and payload.get("code") in (200, 0, None)
                    ):
                        verified = True
                    else:
                        code_val = payload.get("code") if isinstance(payload, dict) else None
                        check_info = f"http={http_code} code={code_val}"
                except Exception as check_exc:
                    check_info = str(check_exc)

                if verified:
                    client.domain_list = [dom] + [d for d in orig_domains if d != dom]
                    fail_map = getattr(client, "_domain_fail_count", None)
                    if isinstance(fail_map, dict):
                        fail_map.pop(dom, None)
                    return resp, dom

                logger.warning("JM APP 登录节点 %s 鉴权校验未通过 (%s)，尝试下一节点", dom, check_info)

            if fallback_result is not None:
                fb_resp, fb_dom, fb_cookies = fallback_result
                try:
                    client["cookies"] = dict(fb_cookies)
                except Exception:
                    pass
                client.domain_list = [fb_dom] + [d for d in orig_domains if d != fb_dom]
                return fb_resp, fb_dom

            if last_exc is not None:
                raise last_exc
            raise RuntimeError("所有 JM API 节点均无法完成登录")
        finally:
            if orig_retry is not None:
                client.retry_times = orig_retry

    def login(self, username: str, password: str, impl: str = "api") -> Dict[str, Any]:
        # 在锁内快照代际，网络登录放锁外执行，避免慢登录/风控冻结全局 _lock
        with self._lock:
            start_gen = int(getattr(self, "_auth_generation", 0))
        opt = self._build_option(impl=impl)
        client = opt.new_jm_client()
        session_domain = ""
        if impl == "html":
            resp = self._html_login_with_redirect(client, username, password)
        else:
            resp, session_domain = self._api_login_on_verified_domain(client, username, password)

        profile: Dict[str, Any] = {"username": username}
        if impl == "api" and hasattr(resp, "res_data") and isinstance(resp.res_data, dict):
            data = resp.res_data
            profile = {
                "uid": str(data.get("uid", "")),
                "username": data.get("username", username),
                "email": data.get("email", ""),
                "photo": data.get("photo", ""),
                "coin": _safe_int(data.get("coin"), 0),
                "level": _safe_int(data.get("level"), 1),
                "level_name": str(data.get("level_name", "") or ""),
                "exp": str(data.get("exp", "0") or "0"),
                "exp_percent": _safe_float(data.get("expPercent", data.get("exp_percent")), 0.0),
                "album_favorites": _safe_int(data.get("album_favorites"), 0),
                "album_favorites_max": _safe_int(data.get("album_favorites_max"), 0),
            }

        with self._lock:
            # 若登录在途期间发生登出/重登录/配置重置，拒绝用过期登录覆盖当前会话
            if int(getattr(self, "_auth_generation", 0)) != start_gen:
                raise RuntimeError("登录期间会话或网络配置已变更，请重试")
            self._bump_auth_generation_locked()
            self._user_client = client
            self._api_user_client = client if impl == "api" else None
            self._html_user_client = client if impl == "html" else None
            self._user_impl = impl
            self._session_domain = session_domain
            self._avoid_session_domain = ""
            self._username = profile.get("username") or username
            self._password_enc = encrypt_secret(password)
            self._login_time = time.time()
            self._profile = profile
            self._paged_cache.clear()
            self._meta_cache.clear()
            self._cached_scramble_id = None
            self._cached_scramble_id_ts = 0.0
            self._save_session()
            return self.get_user_status()

    def logout(self) -> None:
        with self._lock:
            self._bump_auth_generation_locked()
            self._user_client = None
            self._api_user_client = None
            self._html_user_client = None
            self._session_domain = ""
            self._avoid_session_domain = ""
            self._username = ""
            self._password_enc = ""
            self._login_time = 0.0
            self._profile = {}
            self._paged_cache.clear()
            self._meta_cache.clear()
            self._cached_scramble_id = None
            self._cached_scramble_id_ts = 0.0
            if config_manager.session_path.exists():
                config_manager.session_path.unlink(missing_ok=True)

    def refresh_session(self) -> bool:
        wait_event: Optional[threading.Event] = None
        result_box: Dict[str, bool] = {"ok": False}
        is_leader = False
        avoid_domain = ""
        with self._lock:
            if not self._username or not self._password_enc:
                return False
            existing_state = getattr(self, "_auth_refresh_state", None)
            if existing_state is not None:
                wait_event, result_box = existing_state
            else:
                wait_event = threading.Event()
                result_box = {"ok": False}
                self._auth_refresh_state = (wait_event, result_box)
                is_leader = True
                username = self._username
                password_enc = self._password_enc
                user_impl = self._user_impl
                avoid_domain = getattr(self, "_avoid_session_domain", "") or ""
                self._avoid_session_domain = ""
                start_gen = int(getattr(self, "_auth_generation", 0))

        if not is_leader:
            completed = wait_event.wait(timeout=30.0)
            if not completed:
                return False
            return bool(result_box.get("ok"))

        try:
            password = decrypt_secret(password_enc)
            opt = self._build_option(impl=user_impl)
            client = opt.new_jm_client()
            session_domain = ""
            if user_impl == "html":
                self._html_login_with_redirect(client, username, password)
            else:
                _, session_domain = self._api_login_on_verified_domain(
                    client,
                    username,
                    password,
                    prefer_skip_domain=avoid_domain,
                )
            with self._lock:
                # 若刷新期间发生 logout / login / reset_clients，丢弃过期结果避免覆盖
                if int(getattr(self, "_auth_generation", 0)) != start_gen:
                    ok_now = self._user_client is not None
                    result_box["ok"] = ok_now
                    return ok_now
                self._bump_auth_generation_locked()
                self._user_client = client
                self._api_user_client = client if user_impl == "api" else None
                self._html_user_client = client if user_impl == "html" else None
                self._session_domain = session_domain
                self._login_time = time.time()
                self._save_session()
            result_box["ok"] = True
            return True
        except Exception as exc:
            logger.warning("自动刷新 JM 登录会话失败: %s", exc)
            result_box["ok"] = False
            return False
        finally:
            with self._lock:
                cur_state = getattr(self, "_auth_refresh_state", None)
                if cur_state is not None and cur_state[0] is wait_event:
                    self._auth_refresh_state = None
                wait_event.set()

    def get_user_status(self) -> Dict[str, Any]:
        with self._lock:
            return {
                "is_logged_in": self._user_client is not None or bool(self._username and self._password_enc),
                "username": self._username,
                "impl": self._user_impl,
                "login_time": self._login_time,
                "profile": self._profile,
            }

    def _save_session(self) -> None:
        if self._user_client is None:
            return
        try:
            cookies = dict(self._user_client["cookies"])
            payload = {
                "username": self._username,
                "impl": self._user_impl,
                "cookies": cookies,
                "password_enc": self._password_enc,
                "login_time": self._login_time,
                "session_domain": getattr(self, "_session_domain", "") or "",
                "profile": self._profile,
            }
            config_manager.session_path.parent.mkdir(parents=True, exist_ok=True)
            config_manager.session_path.write_text(
                json.dumps(payload, ensure_ascii=False, indent=2),
                encoding="utf-8",
            )
        except Exception as exc:
            logger.warning("保存 session.json 失败: %s", exc)

    def _restore_session(self) -> None:
        path = config_manager.session_path
        if not path.exists():
            return
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
            cookies = data.get("cookies") or {}
            if not cookies:
                return
            impl = data.get("impl", "api")
            opt = self._build_option(impl=impl, cookies=cookies)
            client = opt.new_jm_client()
            session_domain = str(data.get("session_domain") or "").strip()
            if session_domain:
                cur_domains = list(getattr(client, "domain_list", None) or [])
                if cur_domains:
                    client.domain_list = [session_domain] + [d for d in cur_domains if d != session_domain]
            self._user_client = client
            self._user_impl = impl
            self._session_domain = session_domain
            self._username = data.get("username", "")
            self._password_enc = data.get("password_enc", "")
            self._login_time = float(data.get("login_time", 0.0))
            self._profile = data.get("profile", {})
        except Exception as exc:
            logger.warning("恢复 session.json 失败: %s", exc)
            path.unlink(missing_ok=True)

    # ---------- 漫画标签元信息持久化缓存 & 按需补全 ----------

    def _tags_mem_key(self, album_id: str) -> Tuple[str, str]:
        return (str(config_manager.db_path), str(album_id).strip())

    def _ensure_album_tags_mem(self) -> "OrderedDict[Tuple[str, str], Tuple[float, Dict[str, Any]]]":
        cache = getattr(self, "_album_tags_mem", None)
        if cache is None:
            cache = OrderedDict()
            self._album_tags_mem = cache
        return cache

    def _cache_album_meta_items(
        self, items: List[Dict[str, Any]], *, force_save_empty: bool = False
    ) -> None:
        if not items:
            return
        empty_lookup_ids: List[str] = []
        if force_save_empty:
            with self._lock:
                mem = self._ensure_album_tags_mem()
                for it in items:
                    if not isinstance(it, dict):
                        continue
                    aid = str(it.get("album_id") or "").strip()
                    raw_tags = [str(t).strip() for t in (it.get("tags") or []) if str(t).strip()]
                    if aid and not raw_tags and self._tags_mem_key(aid) not in mem:
                        empty_lookup_ids.append(aid)
        db_existing_map = (
            album_meta_cache_repo.get_many_sync(empty_lookup_ids) if empty_lookup_ids else {}
        )

        to_persist: List[Dict[str, Any]] = []
        now = time.monotonic()
        max_items = getattr(self, "_album_tags_mem_max", 4096)

        with self._lock:
            mem = self._ensure_album_tags_mem()
            for it in items:
                if not isinstance(it, dict):
                    continue
                aid = str(it.get("album_id") or "").strip()
                if not aid:
                    continue
                raw_tags = [str(t).strip() for t in (it.get("tags") or []) if str(t).strip()]
                if not raw_tags and not force_save_empty:
                    continue
                raw_authors = it.get("authors")
                if raw_authors is None:
                    author_str = str(it.get("author") or "").strip()
                    authors = [a.strip() for a in author_str.split(",") if a.strip()] if author_str else []
                else:
                    authors = [str(a).strip() for a in raw_authors if str(a).strip()]
                category = str(it.get("category") or "").strip()

                key = self._tags_mem_key(aid)
                existing = mem.get(key)
                db_hit = db_existing_map.get(aid)
                if existing and not raw_tags and existing[1].get("tags"):
                    # 不让空 tags 覆盖内存里已有的非空 tags
                    entry_tags = existing[1]["tags"]
                elif not raw_tags and db_hit and db_hit.get("tags"):
                    # 不让空 tags 遮蔽 SQLite 里已有的非空 tags
                    entry_tags = list(db_hit["tags"])
                else:
                    entry_tags = raw_tags
                entry = {
                    "tags": entry_tags,
                    "authors": authors or (existing[1].get("authors", []) if existing else (db_hit.get("authors", []) if db_hit else [])),
                    "category": category or (existing[1].get("category", "") if existing else (db_hit.get("category", "") if db_hit else "")),
                }
                ttl = (14 * 86400.0) if entry["tags"] else 3600.0
                mem[key] = (now + ttl, entry)
                mem.move_to_end(key)
                while len(mem) > max_items:
                    mem.popitem(last=False)
                to_persist.append(
                    {
                        "album_id": aid,
                        "tags": entry["tags"],
                        "authors": entry["authors"],
                        "category": entry["category"],
                    }
                )

        if to_persist:
            album_meta_cache_repo.upsert_many_sync(to_persist)

    def _lookup_cached_album_meta(self, album_ids: List[str]) -> Dict[str, Dict[str, Any]]:
        clean_ids = []
        seen = set()
        for raw in album_ids:
            aid = str(raw or "").strip()
            if aid and aid not in seen:
                seen.add(aid)
                clean_ids.append(aid)
        if not clean_ids:
            return {}

        now = time.monotonic()
        hits: Dict[str, Dict[str, Any]] = {}
        misses: List[str] = []
        with self._lock:
            mem = self._ensure_album_tags_mem()
            for aid in clean_ids:
                key = self._tags_mem_key(aid)
                item = mem.get(key)
                if item and now < item[0]:
                    mem.move_to_end(key)
                    hits[aid] = item[1]
                else:
                    if item:
                        mem.pop(key, None)
                    misses.append(aid)

        if misses:
            db_hits = album_meta_cache_repo.get_many_sync(misses)
            if db_hits:
                max_items = getattr(self, "_album_tags_mem_max", 4096)
                with self._lock:
                    mem = self._ensure_album_tags_mem()
                    for aid, meta in db_hits.items():
                        tags = meta.get("tags") or []
                        entry = {
                            "tags": tags,
                            "authors": meta.get("authors") or [],
                            "category": meta.get("category") or "",
                        }
                        ttl = 14 * 86400.0 if tags else 3600.0
                        key = self._tags_mem_key(aid)
                        mem[key] = (now + ttl, entry)
                        mem.move_to_end(key)
                        while len(mem) > max_items:
                            mem.popitem(last=False)
                        hits[aid] = entry
        return hits

    def _hydrate_album_list_tags(self, albums: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
        if not albums:
            return albums
        self._cache_album_meta_items(albums, force_save_empty=False)
        need_ids = [
            str(it.get("album_id") or "").strip()
            for it in albums
            if isinstance(it, dict) and not (it.get("tags") or []) and it.get("album_id")
        ]
        if not need_ids:
            return albums
        cached_map = self._lookup_cached_album_meta(need_ids)
        if not cached_map:
            return albums
        for idx, it in enumerate(albums):
            if not isinstance(it, dict):
                continue
            aid = str(it.get("album_id") or "").strip()
            meta = cached_map.get(aid)
            if not meta:
                continue
            cloned: Optional[Dict[str, Any]] = None
            if not (it.get("tags") or []) and meta.get("tags"):
                cloned = {**it, "tags": list(meta["tags"])}
            if not str(it.get("author") or "").strip() and meta.get("authors"):
                cloned = cloned or {**it}
                cloned["author"] = ", ".join(meta["authors"])
            if not str(it.get("category") or "").strip() and meta.get("category"):
                cloned = cloned or {**it}
                cloned["category"] = meta["category"]
            if cloned is not None:
                albums[idx] = cloned
        return albums

    def _fetch_html_list_tags(
        self, html_hint: Dict[str, Any], target_ids: Optional[set] = None
    ) -> List[Dict[str, Any]]:
        kind = str(html_hint.get("kind") or "").strip().lower()
        if kind not in ("latest", "ranking", "filter", "search"):
            return []
        if time.monotonic() < getattr(self, "_html_enrich_blocked_until", 0.0):
            return []

        page = max(1, _safe_int(html_hint.get("page"), 1))
        page_size = max(5, min(80, _safe_int(html_hint.get("page_size"), 40)))
        start_idx = (page - 1) * page_size
        end_idx = page * page_size - 1
        html_page_start = start_idx // 20 + 1
        html_page_end = end_idx // 20 + 1
        html_pages = list(range(html_page_start, min(html_page_end, html_page_start + 1) + 1))

        collected: List[Dict[str, Any]] = []
        try:
            html_client = self.get_html_client(prefer_auth=False)
            for hp in html_pages:
                if kind == "latest":
                    res = html_client.categories_filter(
                        page=hp,
                        time=JmMagicConstants.TIME_ALL,
                        category="0",
                        order_by=JmMagicConstants.ORDER_BY_LATEST,
                        sub_category=None,
                    )
                elif kind == "ranking":
                    ranking_type = str(html_hint.get("ranking_type") or "all")
                    category = str(html_hint.get("category") or "0")
                    cat, sub_cat, _ = self._normalize_category_request(category, None, force_html=True)
                    if cat == "禁漫漢化組":
                        t_range, order_by = self._RANKING_SEARCH_PARAMS.get(
                            ranking_type, (JmMagicConstants.TIME_ALL, JmMagicConstants.ORDER_BY_VIEW)
                        )
                        res = html_client.search_site(
                            search_query="禁漫漢化組",
                            page=hp,
                            order_by=order_by,
                            time=t_range,
                            category="0",
                            sub_category=None,
                        )
                    else:
                        t_range, order_by = self._RANKING_SEARCH_PARAMS.get(
                            ranking_type, (JmMagicConstants.TIME_ALL, JmMagicConstants.ORDER_BY_VIEW)
                        )
                        res = html_client.categories_filter(
                            page=hp,
                            time=t_range,
                            category=cat,
                            order_by=order_by,
                            sub_category=sub_cat,
                        )
                elif kind == "filter":
                    category = str(html_hint.get("category") or "0")
                    sub_category = html_hint.get("sub_category") or None
                    time_range = str(html_hint.get("time_range") or "a")
                    order_by = str(html_hint.get("order_by") or "mv")
                    cat, sub_cat, _ = self._normalize_category_request(category, sub_category, force_html=True)
                    t = JmMagicConstants.TIME_ALL if time_range in ("ALL", "", "a") else time_range
                    if cat == "禁漫漢化組":
                        res = html_client.search_site(
                            search_query="禁漫漢化組",
                            page=hp,
                            order_by=order_by,
                            time=t,
                            category="0",
                            sub_category=None,
                        )
                    else:
                        res = html_client.categories_filter(
                            page=hp,
                            time=t,
                            category=cat,
                            order_by=order_by,
                            sub_category=sub_cat,
                        )
                else:  # search
                    query = str(html_hint.get("query") or "").strip()
                    if not query:
                        return []
                    search_type = str(html_hint.get("search_type") or "all")
                    order_by = str(html_hint.get("order_by") or "mr")
                    time_range = str(html_hint.get("time_range") or "a")
                    category = str(html_hint.get("category") or "0")
                    sub_category = html_hint.get("sub_category") or None
                    cat, sub_cat, _ = self._normalize_category_request(category, sub_category, force_html=True)
                    method_name_map = {
                        "all": "search_site",
                        "work": "search_work",
                        "author": "search_author",
                        "tag": "search_tag",
                        "actor": "search_actor",
                    }
                    fn = getattr(html_client, method_name_map.get(search_type, "search_site"))
                    res = fn(
                        search_query=query,
                        page=hp,
                        order_by=order_by,
                        time=time_range,
                        category=cat,
                        sub_category=sub_cat,
                    )
                formatted = _format_page_albums(res)
                page_albums = formatted.get("albums") or []
                collected.extend(page_albums)
                if len(page_albums) < 20:
                    break
                if target_ids is not None:
                    found_ids = {str(it.get("album_id") or "").strip() for it in collected}
                    if target_ids.issubset(found_ids):
                        break
            with self._lock:
                self._html_enrich_failures = 0
        except Exception as exc:
            logger.debug("HTML 列表批量补全标签降级 (%s): %s", kind, exc)
            msg = str(exc).lower()
            is_rate_limit = any(k in msg for k in ("429", "too many", "cloudflare", "restricted"))
            with self._lock:
                fails = int(getattr(self, "_html_enrich_failures", 0)) + 1
                self._html_enrich_failures = fails
                if is_rate_limit or fails >= 3:
                    self._html_enrich_blocked_until = time.monotonic() + 60.0
                    self._html_enrich_failures = 0
            return collected
        finally:
            if collected:
                self._cache_album_meta_items(collected, force_save_empty=True)

        return collected

    def enrich_album_tags(
        self,
        album_ids: List[str],
        fetch_missing: bool = True,
        html_hint: Optional[Dict[str, Any]] = None,
        max_fetch: int = 16,
    ) -> Dict[str, Any]:
        clean_ids: List[str] = []
        seen = set()
        for raw in album_ids:
            aid = str(raw or "").strip()
            if aid and aid not in seen:
                seen.add(aid)
                clean_ids.append(aid)
            if len(clean_ids) >= 80:
                break

        if not clean_ids:
            return {
                "tags_map": {},
                "attempted_ids": [],
                "truncated": False,
                "cached": 0,
                "fetched": 0,
                "circuit_open": False,
            }

        cached_meta = self._lookup_cached_album_meta(clean_ids)
        tags_map: Dict[str, List[str]] = {
            aid: list(meta.get("tags") or []) for aid, meta in cached_meta.items()
        }
        attempted_ids: List[str] = list(tags_map.keys())
        cached_count = len(tags_map)
        missing_ids = [aid for aid in clean_ids if aid not in tags_map]
        fetched_count = 0

        if fetch_missing and missing_ids and isinstance(html_hint, dict):
            html_albums = self._fetch_html_list_tags(html_hint, target_ids=set(missing_ids))
            if html_albums:
                for it in html_albums:
                    aid = str(it.get("album_id") or "").strip()
                    if aid in seen and aid not in tags_map:
                        tags_map[aid] = [str(t).strip() for t in (it.get("tags") or []) if str(t).strip()]
                        attempted_ids.append(aid)
                        fetched_count += 1
                missing_ids = [aid for aid in clean_ids if aid not in tags_map]

        # 仅针对纯数字 JM 车号执行单本详情补全，避免 novel:<id> 等非漫画 ID 误触发限流熔断
        detail_candidates = [aid for aid in missing_ids if aid.isdigit()]
        circuit_open = time.monotonic() < getattr(self, "_tag_enrich_blocked_until", 0.0)
        truncated = False
        if fetch_missing and detail_candidates and not circuit_open:
            cap = max(0, min(16, int(max_fetch)))
            targets = detail_candidates[:cap]
            truncated = len(detail_candidates) > len(targets)
            if targets:
                sem = getattr(self, "_tag_enrich_sem", None) or threading.Semaphore(2)
                consecutive_failures = 0
                fail_lock = threading.Lock()
                abort_flag = False

                def _fetch_one(aid: str) -> Tuple[str, Optional[List[str]]]:
                    nonlocal consecutive_failures, abort_flag
                    if abort_flag:
                        return aid, None
                    acquired = sem.acquire(timeout=8.0)
                    if not acquired:
                        return aid, None
                    try:
                        if abort_flag:
                            return aid, None
                        detail = self.get_album_detail(aid)
                        tags = [str(t).strip() for t in (detail.get("tags") or []) if str(t).strip()]
                        self._cache_album_meta_items([detail], force_save_empty=True)
                        with fail_lock:
                            consecutive_failures = 0
                        return aid, tags
                    except Exception as exc:
                        msg = str(exc).lower()
                        with fail_lock:
                            consecutive_failures += 1
                            if "429" in msg or "too many" in msg or "cloudflare" in msg or consecutive_failures >= 3:
                                abort_flag = True
                                self._tag_enrich_blocked_until = time.monotonic() + 60.0
                                circuit_open_local = True
                            else:
                                circuit_open_local = False
                        if circuit_open_local:
                            logger.warning("标签批量补全触发限流熔断 (60s): %s", exc)
                        return aid, None
                    finally:
                        sem.release()

                pool = self._get_tag_enrich_pool()
                futures = [pool.submit(_fetch_one, aid) for aid in targets]
                for fut in futures:
                    try:
                        aid, fetched_tags = fut.result(timeout=15.0)
                    except Exception:
                        continue
                    if fetched_tags is not None:
                        tags_map[aid] = fetched_tags
                        attempted_ids.append(aid)
                        fetched_count += 1
                circuit_open = time.monotonic() < getattr(self, "_tag_enrich_blocked_until", 0.0)

        return {
            "tags_map": tags_map,
            "attempted_ids": attempted_ids,
            "truncated": truncated,
            "cached": cached_count,
            "fetched": fetched_count,
            "circuit_open": circuit_open,
        }

    # ---------- 发现 / 首页 / 每周必看 / 排行 / 分类 ----------

    def get_promote(self, page: int = 1) -> Dict[str, Any]:
        cache_key = ("promote", page)
        cached = self._meta_get(cache_key)
        if cached is not None:
            for sec in cached.get("sections") or []:
                self._hydrate_album_list_tags(sec.get("albums") or [])
            return cached
        client = self.get_api_client()
        resp = client.req_api("/promote", params={"page": page})
        raw = resp.res_data
        sections = []
        if isinstance(raw, list):
            for sec in raw:
                if not isinstance(sec, dict):
                    continue
                albums = self._hydrate_album_list_tags(_normalize_raw_album_list(sec.get("content")))
                sections.append(
                    {
                        "id": str(sec.get("id", "")),
                        "title": str(sec.get("title", "")),
                        "slug": str(sec.get("slug", "")),
                        "type": str(sec.get("type", "")),
                        "filter_val": str(sec.get("filter_val") or ""),
                        "albums": albums,
                    }
                )
        return self._meta_set(cache_key, {"sections": sections}, ttl=120.0)

    def get_promote_list(self, promote_id: str, page: int = 1) -> Dict[str, Any]:
        client = self.get_api_client()
        resp = client.req_api("/promote_list", params={"id": promote_id, "page": page})
        data = resp.res_data if isinstance(resp.res_data, dict) else {}
        albums = self._hydrate_album_list_tags(_normalize_raw_album_list(data.get("list")))
        raw_total = int(data.get("total") or 0)
        page_size = 27
        if not albums:
            page_count = max(1, page)
        elif len(albums) < page_size:
            page_count = page
        elif raw_total > page_size:
            # 上游 /promote_list 的 total 包含首屏约 27~30 条，分页列表实际为 total - 27 条
            page_count = max(page + 1, math.ceil((raw_total - page_size) / page_size))
        elif raw_total > 0:
            page_count = max(page, math.ceil(raw_total / page_size))
        else:
            page_count = page + 1
        total = max(raw_total, (page - 1) * page_size + len(albums))
        return {
            "albums": albums,
            "total": total,
            "page": page,
            "page_count": page_count,
            "page_size": page_size,
        }

    def get_latest(self, page: int = 1) -> Dict[str, Any]:
        cache_key = ("latest", page)
        cached = self._meta_get(cache_key)
        if cached is not None:
            self._hydrate_album_list_tags(cached.get("albums") or [])
            return cached
        client = self.get_api_client()
        resp = client.req_api("/latest", params={"page": page})
        albums = self._hydrate_album_list_tags(_normalize_raw_album_list(resp.res_data))
        return self._meta_set(
            cache_key,
            {
                "albums": albums,
                "page": page,
                "page_size": len(albums) or 80,
                "has_next": len(albums) >= 40,
            },
            ttl=120.0,
        )

    def get_week_categories(self) -> Dict[str, Any]:
        client = self.get_api_client()
        resp = client.req_api("/week")
        data = resp.res_data if isinstance(resp.res_data, dict) else {}

        raw_cats = data.get("categories", []) or []
        categories = []
        for c in raw_cats:
            if not isinstance(c, dict):
                continue
            cid = str(c.get("id", "")).strip()
            title = str(c.get("title") or "").strip()
            time_str = str(c.get("time") or "").strip()
            label = f"{time_str} · {title}" if (time_str and title) else (title or time_str or f"第{cid}期")
            categories.append({**c, "id": cid, "title": label, "time": time_str})

        type_fallbacks = {"manga": "日漫", "hanman": "韩漫", "another": "其他"}
        raw_types = data.get("type", []) or []
        types = []
        for t in raw_types:
            if not isinstance(t, dict):
                continue
            tid = str(t.get("id", "")).strip()
            title = str(t.get("title") or "").strip() or type_fallbacks.get(tid, tid)
            types.append({**t, "id": tid, "title": title})

        return {
            "categories": categories,
            "types": types,
        }

    def get_week_filter(self, category_id: str, type_id: str = "manga") -> Dict[str, Any]:
        client = self.get_api_client()
        resp = client.req_api("/week/filter", params={"id": category_id, "type": type_id})
        data = resp.res_data if isinstance(resp.res_data, dict) else {}
        albums = self._hydrate_album_list_tags(_normalize_raw_album_list(data.get("list")))
        return {
            "albums": albums,
            "total": int(data.get("total") or 0),
        }

    def get_categories_meta(self) -> Dict[str, Any]:
        cache_key = ("categories_meta",)
        cached = self._meta_get(cache_key)
        if cached is not None:
            return cached
        client = self.get_api_client()
        resp = client.req_api("/categories")
        data = resp.res_data if isinstance(resp.res_data, dict) else {}
        sub_categories: Dict[str, List[Dict[str, str]]] = {
            "doujin": [
                {"slug": JmMagicConstants.SUB_DOUJIN_CHINESE, "name": "汉化"},
                {"slug": JmMagicConstants.SUB_DOUJIN_JAPANESE, "name": "日语"},
                {"slug": JmMagicConstants.SUB_DOUJIN_CG, "name": "CG"},
                {"slug": "no_mosaic", "name": "去码"},
                {"slug": "coloring", "name": "上色"},
            ],
            "single": [
                {"slug": JmMagicConstants.SUB_SINGLE_CHINESE, "name": "汉化"},
                {"slug": JmMagicConstants.SUB_SINGLE_JAPANESE, "name": "日语"},
                {"slug": JmMagicConstants.SUB_SINGLE_YOUTH, "name": "青年"},
                {"slug": "no_mosaic", "name": "去码"},
                {"slug": "coloring", "name": "上色"},
            ],
            "short": [
                {"slug": JmMagicConstants.SUB_SHORT_CHINESE, "name": "汉化"},
                {"slug": JmMagicConstants.SUB_SHORT_JAPANESE, "name": "日语"},
                {"slug": "no_mosaic", "name": "去码"},
                {"slug": "coloring", "name": "上色"},
            ],
            "another": [
                {"slug": JmMagicConstants.SUB_ANOTHER_OTHER, "name": "其他"},
                {"slug": JmMagicConstants.SUB_ANOTHER_3D, "name": "3D"},
                {"slug": JmMagicConstants.SUB_ANOTHER_COSPLAY, "name": "Cosplay"},
            ],
            "hanman": [
                {"slug": JmMagicConstants.SUB_CHINESE, "name": "汉化"},
            ],
            "meiman": [
                {"slug": "irodori", "name": "IRODORI"},
                {"slug": "fakku", "name": "FAKKU"},
                {"slug": "18scan", "name": "18scan"},
                {"slug": "manhwa", "name": "Manhwa"},
                {"slug": "comic", "name": "Comic"},
                {"slug": "other", "name": "Other"},
            ],
        }
        raw_cats = []
        dynamic_sub_categories: Dict[str, List[Dict[str, str]]] = {}
        allowed_search_slugs = {"another_cosplay", "3D", "禁漫漢化組"}
        for c in data.get("categories", []) or []:
            if not isinstance(c, dict):
                continue
            slug = str(c.get("slug") or "").strip()
            # type == "search" 为 APP 端搜索快捷词（Cosplay / 3D / 禁漫漢化組），仅保留已适配路由的项
            if c.get("type") == "search" and slug not in allowed_search_slugs:
                continue
            parsed_subs: List[Dict[str, str]] = []
            seen_sub_slugs = set()
            for sc in c.get("sub_categories") or []:
                if not isinstance(sc, dict):
                    continue
                sc_slug = str(sc.get("slug") or "").strip()
                sc_name = str(sc.get("name") or sc.get("title") or "").strip()
                if not sc_slug or sc_slug in seen_sub_slugs:
                    continue
                seen_sub_slugs.add(sc_slug)
                parsed_subs.append(
                    {
                        "cid": str(sc.get("CID") or sc.get("cid") or sc.get("id") or "").strip(),
                        "slug": sc_slug,
                        "name": sc_name or sc_slug,
                    }
                )
            cat_key = slug or str(c.get("id") or "").strip()
            if cat_key and parsed_subs:
                existing = sub_categories.get(cat_key, [])
                merged_subs = list(parsed_subs)
                for ex in existing:
                    if ex["slug"] not in seen_sub_slugs:
                        seen_sub_slugs.add(ex["slug"])
                        merged_subs.append(ex)
                dynamic_sub_categories[cat_key] = merged_subs
            cat_item = dict(c)
            if parsed_subs:
                cat_item["sub_categories"] = parsed_subs
            if "total_albums" in c and c.get("total_albums") is not None:
                cat_item["total_albums"] = str(c.get("total_albums"))
            raw_cats.append(cat_item)

        merged_sub_categories = {**sub_categories, **dynamic_sub_categories}

        blocks: List[Dict[str, Any]] = []
        for b in data.get("blocks", []) or []:
            if not isinstance(b, dict):
                continue
            title = str(b.get("title") or "").strip()
            raw_content = b.get("content") if isinstance(b.get("content"), list) else []
            tags: List[str] = []
            seen_tags = set()
            for entry in raw_content:
                text = (
                    str(entry.get("name") or entry.get("title") or "").strip()
                    if isinstance(entry, dict)
                    else str(entry or "").strip()
                )
                if text and text not in seen_tags:
                    seen_tags.add(text)
                    tags.append(text)
            blocks.append(
                {
                    "title": title,
                    "content": raw_content,
                    "tags": tags,
                }
            )

        return self._meta_set(
            ("categories_meta",),
            {
                "categories": raw_cats,
                "blocks": blocks,
                "sub_categories": merged_sub_categories,
            },
            ttl=1800.0,
        )

    def get_hot_tags(self) -> List[str]:
        """获取官方热门搜索关键词（优先调用 /hot_tags，异常或空响应时回退分类 blocks）。"""
        cache_key = ("hot_tags",)
        cached = self._meta_get(cache_key)
        if cached is not None and isinstance(cached.get("tags"), list):
            return list(cached["tags"])

        tags: List[str] = []
        seen = set()

        def _append_tag(raw_item: Any) -> None:
            val = (
                str(raw_item.get("name") or raw_item.get("tag") or raw_item.get("title") or "").strip()
                if isinstance(raw_item, dict)
                else str(raw_item or "").strip()
            )
            if val and val not in seen:
                seen.add(val)
                tags.append(val)

        try:
            client = self.get_api_client()
            resp = client.req_api("/hot_tags")
            raw = getattr(resp, "res_data", None)
            if isinstance(raw, list):
                for item in raw:
                    _append_tag(item)
            elif isinstance(raw, dict):
                raw_list = raw.get("list") or raw.get("tags") or raw.get("data") or []
                if isinstance(raw_list, list):
                    for item in raw_list:
                        _append_tag(item)
        except Exception as exc:
            logger.warning("获取 /hot_tags 失败，将回退分类标签区块: %s", exc)

        if not tags:
            try:
                meta = self.get_categories_meta()
                for block in meta.get("blocks") or []:
                    for item in block.get("tags") or block.get("content") or []:
                        _append_tag(item)
                        if len(tags) >= 24:
                            break
                    if len(tags) >= 24:
                        break
            except Exception:
                pass

        if tags:
            self._meta_set(cache_key, {"tags": tags}, ttl=600.0)
        return list(tags)

    def _fetch_virtual_paged(
        self,
        cache_key_base: Tuple[Any, ...],
        page: int,
        page_size: int,
        is_html: bool,
        fetch_upstream: Callable[[int], Dict[str, Any]],
    ) -> Dict[str, Any]:
        """将上游固定页大小（API 端 80 条 / HTML 端 20 条）映射为指定 page_size（默认 40）并缓存 60s。"""
        target_size = max(5, min(80, int(page_size)))
        upstream_size = 20 if is_html else 80

        if upstream_size <= target_size:
            upstream_page = page
            offset = 0
        else:
            upstream_page = ((page - 1) * target_size) // upstream_size + 1
            offset = ((page - 1) * target_size) % upstream_size

        now = time.monotonic()
        full_key = (*cache_key_base, upstream_page)
        cached_entry: Optional[Dict[str, Any]] = None
        with self._lock:
            hit = self._paged_cache.get(full_key)
            if hit and (now - hit[0]) < self._paged_cache_ttl:
                cached_entry = hit[1]

        if cached_entry is None:
            cached_entry = fetch_upstream(upstream_page)
            with self._lock:
                if len(self._paged_cache) >= 64:
                    expired = [k for k, (ts, _) in self._paged_cache.items() if (now - ts) >= self._paged_cache_ttl]
                    for k in expired:
                        self._paged_cache.pop(k, None)
                    if len(self._paged_cache) >= 64:
                        oldest_key = min(self._paged_cache, key=lambda k: self._paged_cache[k][0])
                        self._paged_cache.pop(oldest_key, None)
                self._paged_cache[full_key] = (now, cached_entry)

        all_albums = cached_entry.get("albums") or []
        raw_total = int(cached_entry.get("total") or 0)
        if upstream_size <= target_size:
            eff_size = int(cached_entry.get("page_size") or len(all_albums) or target_size)
            eff_total = max(raw_total, len(all_albums))
            eff_pages = int(cached_entry.get("page_count") or max(1, math.ceil(eff_total / max(1, eff_size))))
            return {
                "albums": all_albums,
                "total": eff_total,
                "page_count": eff_pages,
                "page_size": eff_size,
            }

        sliced = all_albums[offset : offset + target_size]
        eff_total = max(raw_total, (upstream_page - 1) * upstream_size + len(all_albums))
        eff_pages = max(1, math.ceil(eff_total / target_size)) if eff_total > 0 else 1
        return {
            "albums": sliced,
            "total": eff_total,
            "page_count": eff_pages,
            "page_size": target_size,
        }

    _RANKING_SEARCH_PARAMS: Dict[str, Tuple[str, str]] = {
        "day": (JmMagicConstants.TIME_TODAY, JmMagicConstants.ORDER_BY_VIEW),
        "week": (JmMagicConstants.TIME_WEEK, JmMagicConstants.ORDER_BY_VIEW),
        "month": (JmMagicConstants.TIME_MONTH, JmMagicConstants.ORDER_BY_VIEW),
        "all": (JmMagicConstants.TIME_ALL, JmMagicConstants.ORDER_BY_VIEW),
        "likes": (JmMagicConstants.TIME_ALL, JmMagicConstants.ORDER_BY_LIKE),
        "latest": (JmMagicConstants.TIME_ALL, JmMagicConstants.ORDER_BY_LATEST),
    }

    @staticmethod
    def _normalize_category_request(
        category: str,
        sub_category: Optional[str] = None,
        *,
        force_html: bool = False,
    ) -> Tuple[str, Optional[str], bool]:
        """规范化分类与副分类参数，兼容旧 slug 并按 API/HTML 实现路由 Cosplay 与 3D。"""
        cat = "0" if category in ("ALL", "") else category
        if cat == "english_site":
            cat = "meiman"
        elif cat == "doujin_cosplay":
            cat = "another_cosplay"
        elif cat == "禁漫汉化组":
            cat = "禁漫漢化組"

        impl = config_manager.get_settings().client_impl or "api"
        sub_cat = sub_category or None
        use_html = force_html or bool(sub_cat)

        if cat == "3D" and not sub_cat:
            cat, sub_cat = "another", "3d"
            use_html = True
        elif cat == "another_cosplay" and not sub_cat and (use_html or impl == "html"):
            cat, sub_cat = "another", "cosplay"
            use_html = True

        return cat, sub_cat, use_html

    def get_ranking(
        self,
        ranking_type: str,
        page: int = 1,
        category: str = "0",
        page_size: int = 40,
    ) -> Dict[str, Any]:
        if ranking_type not in self._RANKING_SEARCH_PARAMS:
            raise ValueError(f"不支持的排行类型: {ranking_type}")
        cat, sub_cat, use_html = self._normalize_category_request(category)
        if cat == "禁漫漢化組":
            # 禁漫漢化組在网页端无独立分类页、API 分类日/周/月榜为空，统一路由到站内搜索
            t_range, order_by = self._RANKING_SEARCH_PARAMS[ranking_type]
            return self.search(
                query="禁漫漢化組",
                search_type="all",
                page=page,
                order_by=order_by,
                time_range=t_range,
                page_size=page_size,
            )
        is_html = use_html or (config_manager.get_settings().client_impl == "html")
        client = self.get_html_client() if use_html else self.get_client()

        def _fetch(up_page: int) -> Dict[str, Any]:
            if ranking_type == "day":
                res = (
                    client.categories_filter(up_page, JmMagicConstants.TIME_TODAY, cat, JmMagicConstants.ORDER_BY_VIEW, sub_cat)
                    if sub_cat
                    else client.day_ranking(page=up_page, category=cat)
                )
            elif ranking_type == "week":
                res = (
                    client.categories_filter(up_page, JmMagicConstants.TIME_WEEK, cat, JmMagicConstants.ORDER_BY_VIEW, sub_cat)
                    if sub_cat
                    else client.week_ranking(page=up_page, category=cat)
                )
            elif ranking_type == "month":
                res = (
                    client.categories_filter(up_page, JmMagicConstants.TIME_MONTH, cat, JmMagicConstants.ORDER_BY_VIEW, sub_cat)
                    if sub_cat
                    else client.month_ranking(page=up_page, category=cat)
                )
            elif ranking_type == "all":
                res = client.categories_filter(
                    page=up_page,
                    time=JmMagicConstants.TIME_ALL,
                    category=cat,
                    order_by=JmMagicConstants.ORDER_BY_VIEW,
                    sub_category=sub_cat,
                )
            elif ranking_type == "likes":
                res = client.categories_filter(
                    page=up_page,
                    time=JmMagicConstants.TIME_ALL,
                    category=cat,
                    order_by=JmMagicConstants.ORDER_BY_LIKE,
                    sub_category=sub_cat,
                )
            elif ranking_type == "latest":
                res = client.categories_filter(
                    page=up_page,
                    time=JmMagicConstants.TIME_ALL,
                    category=cat,
                    order_by=JmMagicConstants.ORDER_BY_LATEST,
                    sub_category=sub_cat,
                )
            else:
                raise ValueError(f"不支持的排行类型: {ranking_type}")
            return _format_page_albums(res)

        res = self._fetch_virtual_paged(
            ("ranking", ranking_type, cat, sub_cat or "", "html" if is_html else "api"),
            page,
            page_size,
            is_html,
            _fetch,
        )
        self._hydrate_album_list_tags(res.get("albums") or [])
        return res

    def get_category_filter(
        self,
        page: int = 1,
        time_range: str = "a",
        category: str = "0",
        order_by: str = "mv",
        sub_category: Optional[str] = None,
        page_size: int = 40,
    ) -> Dict[str, Any]:
        # 副分类、评分(tr)与评论数(md)排序仅网页端支持，自动切换 HTML 客户端
        force_html = order_by in (
            JmMagicConstants.ORDER_BY_SCORE,
            JmMagicConstants.ORDER_BY_COMMENT,
        )
        cat, sub_cat, use_html = self._normalize_category_request(
            category, sub_category, force_html=force_html
        )
        t = JmMagicConstants.TIME_ALL if time_range in ("ALL", "", "a") else time_range
        if cat == "禁漫漢化組":
            return self.search(
                query="禁漫漢化組",
                search_type="all",
                page=page,
                order_by=order_by,
                time_range=t,
                page_size=page_size,
            )
        is_html = use_html or (config_manager.get_settings().client_impl == "html")
        client = self.get_html_client() if use_html else self.get_client()

        def _fetch(up_page: int) -> Dict[str, Any]:
            res = client.categories_filter(
                page=up_page,
                time=t,
                category=cat,
                order_by=order_by,
                sub_category=sub_cat,
            )
            return _format_page_albums(res)

        res = self._fetch_virtual_paged(
            ("filter", t, cat, order_by, sub_cat or "", "html" if is_html else "api"),
            page,
            page_size,
            is_html,
            _fetch,
        )
        self._hydrate_album_list_tags(res.get("albums") or [])
        return res

    # ---------- 搜索 ----------

    def search(
        self,
        query: str,
        search_type: str = "all",
        page: int = 1,
        order_by: str = "mr",
        time_range: str = "a",
        category: str = "0",
        sub_category: Optional[str] = None,
        page_size: int = 40,
    ) -> Dict[str, Any]:
        # 分类/副分类及评分/评论排序仅 HTML 客户端支持，否则优先用当前默认客户端
        force_html = (
            (category not in ("0", "ALL", ""))
            or bool(sub_category)
            or order_by in (JmMagicConstants.ORDER_BY_SCORE, JmMagicConstants.ORDER_BY_COMMENT)
        )
        cat, sub_cat, use_html = self._normalize_category_request(
            category, sub_category, force_html=force_html
        )
        is_html = use_html or (config_manager.get_settings().client_impl == "html")
        client = self.get_html_client() if use_html else self.get_client()

        method_name_map = {
            "all": "search_site",
            "work": "search_work",
            "author": "search_author",
            "tag": "search_tag",
            "actor": "search_actor",
        }
        fn = getattr(client, method_name_map.get(search_type, "search_site"))

        def _fetch(up_page: int) -> Dict[str, Any]:
            res = fn(
                search_query=query,
                page=up_page,
                order_by=order_by,
                time=time_range,
                category=cat,
                sub_category=sub_cat,
            )
            return _format_page_albums(res)

        res = self._fetch_virtual_paged(
            ("search", query, search_type, order_by, time_range, cat, sub_cat or "", "html" if is_html else "api"),
            page,
            page_size,
            is_html,
            _fetch,
        )
        self._hydrate_album_list_tags(res.get("albums") or [])
        return res

    # ---------- 漫画详情 / 章节 / 评论 ----------

    def get_album_detail(self, album_id: str) -> Dict[str, Any]:
        impl = config_manager.get_settings().client_impl or "api"
        cache_key = ("album", str(album_id), self._username or "", impl)
        cached = self._meta_get(cache_key)
        if cached is not None:
            return cached
        client = self.get_client()
        album = client.get_album_detail(album_id)
        episodes = [
            {
                "photo_id": str(pid),
                "index": int(pindex),
                "name": str(pname).strip(),
            }
            for pid, pindex, pname in album.episode_list
        ]
        if not str(getattr(album, "name", "") or "").strip() and not episodes:
            from jmcomic import MissingAlbumPhotoException

            raise MissingAlbumPhotoException(f"不存在车号 {album_id}", {"error_jmid": str(album_id)})
        related = self._hydrate_album_list_tags(_normalize_raw_album_list(getattr(album, "related_list", None)))
        detail_payload = {
            "album_id": str(album.album_id),
            "title": album.name,
            "authors": album.authors,
            "tags": album.tags,
            "actors": album.actors,
            "works": album.works,
            "description": clean_html_text(album.description),
            "page_count": album.page_count,
            "views": album.views,
            "likes": album.likes,
            "comment_count": album.comment_count,
            "pub_date": album.pub_date,
            "update_date": album.update_date,
            "episodes": episodes,
            "related": related,
            "cover_url": _cover_proxy_url(str(album.album_id)),
            "is_favorite": bool(getattr(album, "is_favorite", False)),
            "liked": bool(getattr(album, "liked", False)),
        }
        self._cache_album_meta_items([detail_payload], force_save_empty=True)
        return self._meta_set(cache_key, detail_payload, ttl=180.0)

    def fetch_nonempty_photo_detail(
        self,
        photo_id: str,
        client=None,
        *,
        fetch_album: bool = False,
        fetch_scramble_id: bool = True,
    ):
        """获取章节详情，并在主 API 节点返回空图片列表时自动尝试备用域名或 HTML 客户端。"""
        target = client or self.get_client()
        photo = target.get_photo_detail(
            photo_id,
            fetch_album=fetch_album,
            fetch_scramble_id=fetch_scramble_id,
        )
        if len(photo) > 0:
            return photo

        target_key = getattr(target, "client_key", None)
        if target_key != "html":
            domains = list(getattr(target, "domain_list", None) or [])
            for dom in domains[1:]:
                try:
                    opt = self._build_option(impl="api")
                    opt.client.domain = [dom]
                    alt_client = opt.new_jm_client()
                    alt_photo = alt_client.get_photo_detail(
                        photo_id,
                        fetch_album=False,
                        fetch_scramble_id=fetch_scramble_id,
                    )
                    if len(alt_photo) > 0:
                        if getattr(photo, "from_album", None) is not None and getattr(alt_photo, "from_album", None) is None:
                            alt_photo.from_album = photo.from_album
                        logger.info("章节 %s 主节点图片为空，已自动切换备用 API 域名 %s (%d 页)", photo_id, dom, len(alt_photo))
                        return alt_photo
                except Exception:
                    continue

            try:
                html_client = self.get_html_client(prefer_auth=False)
                html_photo = html_client.get_photo_detail(
                    photo_id,
                    fetch_album=False,
                    fetch_scramble_id=fetch_scramble_id,
                )
                if len(html_photo) > 0:
                    if getattr(photo, "from_album", None) is not None and getattr(html_photo, "from_album", None) is None:
                        html_photo.from_album = photo.from_album
                    logger.info("章节 %s API 图片为空，已自动回退 HTML 客户端 (%d 页)", photo_id, len(html_photo))
                    return html_photo
            except Exception:
                pass

        return photo

    def get_photo_detail(self, photo_id: str) -> Dict[str, Any]:
        impl = config_manager.get_settings().client_impl or "api"
        cache_key = ("photo", str(photo_id), impl)
        cached = self._meta_get(cache_key)
        if cached is not None:
            return cached
        now_mono = time.monotonic()
        with self._lock:
            cached_sid = getattr(self, "_cached_scramble_id", None)
            cached_sid_ts = float(getattr(self, "_cached_scramble_id_ts", 0.0) or 0.0)
            sid_ttl = float(getattr(self, "_scramble_id_ttl", 86400.0) or 86400.0)
            if cached_sid and (now_mono - cached_sid_ts) < sid_ttl:
                reuse_sid = cached_sid
            else:
                reuse_sid = None
        client = self.get_client()
        photo = self.fetch_nonempty_photo_detail(
            photo_id,
            client=client,
            fetch_album=False,
            fetch_scramble_id=(reuse_sid is None),
        )
        raw_sid = getattr(photo, "scramble_id", None)
        if raw_sid:
            scramble_id = str(raw_sid).strip()
            if scramble_id:
                with self._lock:
                    self._cached_scramble_id = scramble_id
                    self._cached_scramble_id_ts = time.monotonic()
        else:
            scramble_id = reuse_sid or ""
        from urllib.parse import quote

        images = []
        for i in range(len(photo)):
            img = photo.getindex(i)
            raw_url = img.download_url
            sid_q = f"&scramble_id={quote(str(scramble_id))}" if scramble_id else ""
            images.append(
                {
                    "index": img.index,
                    "filename": img.filename,
                    "raw_url": raw_url,
                    "proxy_url": f"/api/v2/media/image?url={quote(raw_url, safe='')}{sid_q}",
                    "scramble_id": str(scramble_id),
                }
            )

        payload = {
            "photo_id": str(photo.photo_id),
            "album_id": str(photo.album_id),
            "name": photo.name,
            "sort": photo.sort,
            "scramble_id": str(scramble_id),
            "image_count": len(photo),
            "images": images,
        }
        if images:
            return self._meta_set(cache_key, payload, ttl=300.0)
        return payload

    def get_comments(self, album_id: str, page: int = 1) -> Dict[str, Any]:
        client = self.get_api_client()
        resp = client.req_api(
            "/forum",
            params={"mode": "manhua", "aid": str(album_id), "page": page},
        )
        data = resp.res_data if isinstance(resp.res_data, dict) else {}
        raw_list = data.get("list", []) or []
        comments = []
        for c in raw_list:
            if not isinstance(c, dict):
                continue
            replies = []
            for rep in (c.get("replys") or c.get("replies") or []):
                if not isinstance(rep, dict):
                    continue
                replies.append(
                    {
                        "cid": str(rep.get("CID") or rep.get("cid") or rep.get("id") or ""),
                        "username": str(rep.get("username") or rep.get("nickname") or ""),
                        "content": clean_html_text(rep.get("content", "")),
                        "addtime": str(rep.get("addtime", "")),
                        "photo": str(rep.get("photo", "")),
                    }
                )
            expinfo = c.get("expinfo") if isinstance(c.get("expinfo"), dict) else {}
            comments.append(
                {
                    "cid": str(c.get("CID") or c.get("cid") or c.get("id") or ""),
                    "username": str(c.get("username") or c.get("nickname") or ""),
                    "level": expinfo.get("level") if expinfo else None,
                    "level_name": str(expinfo.get("level_name") or ""),
                    "content": clean_html_text(c.get("content", "")),
                    "likes": str(c.get("likes", "0")),
                    "addtime": str(c.get("addtime", "")),
                    "spoiler": str(c.get("spoiler", "0")) == "1",
                    "replies": replies,
                }
            )
        return {
            "comments": comments,
            "total": int(data.get("total") or len(comments)),
            "page": page,
        }

    def get_forum_comments(self, page: int = 1) -> Dict[str, Any]:
        client = self.get_client()
        res = client.forum_pagination(page=page)
        comments = []
        for c in getattr(res, "content", []) or []:
            raw = getattr(c, "raw_data", {}) or {}
            expinfo = raw.get("expinfo") if isinstance(raw, dict) else None
            replies = []
            for rep in getattr(c, "replies", []) or []:
                rep_raw = getattr(rep, "raw_data", {}) or {}
                replies.append(
                    {
                        "cid": str(getattr(rep, "comment_id", "") or ""),
                        "username": str(getattr(rep, "username", None) or getattr(rep, "nickname", None) or ""),
                        "content": clean_html_text(getattr(rep, "content", "")),
                        "addtime": str(getattr(rep, "created_at", "") or ""),
                        "photo": str(rep_raw.get("photo", "") if isinstance(rep_raw, dict) else ""),
                    }
                )
            album_id = str(getattr(c, "album_id", None) or (raw.get("AID") if isinstance(raw, dict) else "") or "")
            likes_val = getattr(c, "likes", None)
            comments.append(
                {
                    "cid": str(getattr(c, "comment_id", "") or ""),
                    "album_id": album_id,
                    "username": str(getattr(c, "username", None) or getattr(c, "nickname", None) or ""),
                    "level": expinfo.get("level") if isinstance(expinfo, dict) else None,
                    "level_name": expinfo.get("level_name") if isinstance(expinfo, dict) else "",
                    "content": clean_html_text(getattr(c, "content", "")),
                    "likes": str(likes_val if likes_val is not None else "0"),
                    "addtime": str(getattr(c, "created_at", "") or ""),
                    "spoiler": bool(getattr(c, "is_spoiler", False)),
                    "replies": replies,
                }
            )
        total = getattr(res, "total", None)
        page_count = getattr(res, "page_count", None)
        return {
            "comments": comments,
            "total": int(total if total is not None else len(comments)),
            "page": page,
            "page_count": int(page_count or 1),
        }

    def post_comment(self, album_id: str, comment: str, comment_id: Optional[str] = None, spoiler: bool = False) -> Dict[str, Any]:
        if not self._username:
            raise PermissionError("请先登录账号后再发表评论")
        if self._user_impl == "html" and self._user_client is not None:
            html_client = self._user_client
        elif self._password_enc:
            html_client = self._get_html_auth_client()
        else:
            html_client = self.get_html_client(prefer_auth=False)

        resp = html_client.album_comment(
            video_id=album_id,
            comment=comment,
            status="true" if spoiler else "false",
            comment_id=comment_id,
        )
        impl = config_manager.get_settings().client_impl or "api"
        self._meta_invalidate(("album", str(album_id), self._username or "", impl))
        return resp.json()

    # ---------- 收藏管理 ----------

    def _require_auth_client(self):
        need_refresh = False
        with self._lock:
            if self._user_client is not None:
                return self._user_client
            if self._username and self._password_enc:
                need_refresh = True
        if need_refresh:
            self.refresh_session()
        with self._lock:
            if self._user_client is None:
                raise PermissionError("未登录，请先登录 JM 账号")
            return self._user_client

    def _is_auth_exc(self, exc: Exception) -> bool:
        msg = str(exc)
        return "401" in msg or "登入" in msg or "登录" in msg or "登錄" in msg or "Unauthorized" in msg

    def _is_html_retryable_exc(self, exc: Exception) -> bool:
        msg = str(exc)
        return self._is_auth_exc(exc) or any(
            marker in msg for marker in ("301", "302", "307", "308", "Expecting value")
        )

    def _run_with_auth_retry(self, fn: Callable[[Any], Any]):
        client = self._require_auth_client()
        try:
            return fn(client)
        except Exception as exc:
            if self._is_auth_exc(exc):
                with self._lock:
                    self._avoid_session_domain = getattr(self, "_session_domain", "") or ""
                if self.refresh_session():
                    with self._lock:
                        if getattr(self, "_user_impl", "api") != "html":
                            self._html_user_client = None
                    return fn(self._require_auth_client())
            raise

    def _resolve_html_client_domain(self, html_client) -> None:
        """探测网页端域名的 301/302 最终落地域名，避免 POST(/login 等) 命中永久重定向失败。"""
        try:
            probe = html_client.get("/")
            final_url = getattr(probe, "url", "") or ""
            final_host = urlparse(final_url).netloc.strip()
            if not final_host or "google." in final_host.lower():
                return
            current_domains = list(getattr(html_client, "domain_list", []) or [])
            if not current_domains or current_domains[0] != final_host:
                html_client.domain_list = [final_host] + [d for d in current_domains if d != final_host]
        except Exception as exc:
            logger.debug("探测网页端重定向域名失败（将继续使用现有域名）: %s", exc)

    def _extract_api_cookies(self) -> Dict[str, str]:
        client = self._user_client
        if client is None:
            return {}
        try:
            raw = client["cookies"]
            return dict(raw) if raw else {}
        except Exception:
            return {}

    def _raise_friendly_html_login_error(self, exc: Exception) -> None:
        resp = (getattr(exc, "context", None) or {}).get("resp")
        status_flag = None
        if resp is not None:
            body_preview = (getattr(resp, "text", "") or "")[:300]
            logger.warning(
                "JM 网页端登录失败: http=%s url=%s body=%s",
                getattr(resp, "status_code", None),
                getattr(resp, "url", None),
                body_preview,
            )
            try:
                parsed = resp.json()
                if isinstance(parsed, dict):
                    status_flag = parsed.get("status")
            except Exception:
                pass
        if status_flag == 5 or "登录失败：登录失败" in str(exc):
            raise RuntimeError(
                "禁漫网页端触发了登录解封验证（status=5 / 图形验证码），无法自动登录网页端；"
                "请先在浏览器打开禁漫网页版完成一次登录解封后再试，或暂用默认收藏夹。"
            ) from exc

    def _html_login_with_redirect(self, html_client, username: str, password: str):
        self._resolve_html_client_domain(html_client)
        try:
            return html_client.login(username, password)
        except Exception as exc:
            msg = str(exc)
            if any(code in msg for code in ("301", "302", "307", "308")):
                self._resolve_html_client_domain(html_client)
                try:
                    return html_client.login(username, password)
                except Exception as retry_exc:
                    self._raise_friendly_html_login_error(retry_exc)
                    raise
            self._raise_friendly_html_login_error(exc)
            raise

    def _get_html_auth_client(self, force_login: bool = False):
        api_cookies: Dict[str, str] = {}
        with self._lock:
            if self._user_impl == "html" and self._user_client is not None:
                return self._user_client
            if not force_login and self._html_user_client is not None:
                return self._html_user_client
            if not force_login and self._user_impl == "api":
                api_cookies = self._extract_api_cookies()
            username = self._username
            password_enc = self._password_enc
            start_gen = int(getattr(self, "_auth_generation", 0))

        if not force_login and api_cookies.get("AVS"):
            opt = self._build_option(impl="html", cookies=api_cookies)
            html_client = opt.new_jm_client()
            self._resolve_html_client_domain(html_client)
            return html_client
        if not username or not password_enc:
            raise PermissionError("未登录，请先登录 JM 账号")
        opt = self._build_option(impl="html")
        html_client = opt.new_jm_client()
        self._html_login_with_redirect(html_client, username, decrypt_secret(password_enc))
        with self._lock:
            if int(getattr(self, "_auth_generation", 0)) == start_gen:
                self._html_user_client = html_client
                return html_client
            raise PermissionError("登录会话已变更，请重试当前操作")

    def get_favorites(self, page: int = 1, folder_id: str = "0", order_by: str = "mr") -> Dict[str, Any]:
        res = self._run_with_auth_retry(
            lambda client: client.favorite_folder(
                page=page,
                folder_id=folder_id,
                order_by=order_by,
                username=self._username,
            )
        )
        formatted = _format_page_albums(res)
        formatted["folders"] = [
            {"folder_id": str(fid), "name": str(fname)}
            for fid, fname in res.iter_folder_id_name()
        ]
        return formatted

    def _invalidate_album_cache(self, album_id: str) -> None:
        aid = str(album_id)
        with self._lock:
            cache = getattr(self, "_meta_cache", None)
            if not cache:
                return
            keys = [k for k in cache if len(k) >= 2 and k[0] == "album" and k[1] == aid]
            for k in keys:
                cache.pop(k, None)

    def add_favorite(self, album_id: str, folder_id: str = "0") -> None:
        try:
            self._add_favorite_inner(album_id, folder_id)
        finally:
            self._invalidate_album_cache(album_id)

    def _add_favorite_inner(self, album_id: str, folder_id: str = "0") -> None:
        if self._user_impl == "api":
            client = self._require_auth_client()
            if hasattr(client, "req_api"):
                payload: Dict[str, Any] = {"aid": str(album_id)}
                if folder_id not in ("0", ""):
                    payload["fid"] = str(folder_id)

                def _api_add(c):
                    resp = c.req_api("/favorite", get=False, data=payload)
                    if hasattr(c, "require_resp_status_ok"):
                        c.require_resp_status_ok(resp)
                    data = getattr(resp, "res_data", None) or {}
                    actual_type = data.get("type") if isinstance(data, dict) else getattr(getattr(resp, "model_data", None), "type", "")
                    if actual_type == "add":
                        return
                    if actual_type == "remove":
                        # 移动端 /favorite 为 Toggle 接口；已收藏时先移除再以目标 fid 重新加入即可完成移动
                        resp2 = c.req_api("/favorite", get=False, data=payload)
                        if hasattr(c, "require_resp_status_ok"):
                            c.require_resp_status_ok(resp2)
                        data2 = getattr(resp2, "res_data", None) or {}
                        actual_type2 = data2.get("type") if isinstance(data2, dict) else getattr(getattr(resp2, "model_data", None), "type", "")
                        if actual_type2 == "add":
                            return
                        msg2 = data2.get("msg") if isinstance(data2, dict) else ""
                        raise RuntimeError(msg2 or "移动到指定收藏夹失败")
                    msg = data.get("msg") if isinstance(data, dict) else ""
                    raise RuntimeError(msg or "加入收藏失败")

                self._run_with_auth_retry(_api_add)
                return

        try:
            self._run_with_auth_retry(lambda client: client.add_favorite_album(album_id=album_id, folder_id=folder_id))
        except Exception as exc:
            msg = str(exc)
            if self._user_impl == "api" and "收藏操作不符合预期" in msg:
                self.remove_favorite(album_id)
                self._run_with_auth_retry(lambda client: client.add_favorite_album(album_id=album_id, folder_id=folder_id))
                return
            if self._user_impl == "html" and ("已經在您最喜愛的清單" in msg or "已经在您最喜爱的清单" in msg):
                self.remove_favorite(album_id)
                self._run_with_auth_retry(lambda client: client.add_favorite_album(album_id=album_id, folder_id=folder_id))
                return
            raise

    def remove_favorite(self, album_id: str) -> None:
        def _do(client):
            if hasattr(client, "delete_favorite_album"):
                client.delete_favorite_album(album_id=album_id)
            else:
                client.remove_favorite_album(album_id=album_id)

        self._run_with_auth_retry(_do)
        self._invalidate_album_cache(album_id)

    @staticmethod
    def _prepare_folder_op_payload(
        op_type: str,
        *,
        item_field: str,
        folder_id: Optional[str] = None,
        folder_name: Optional[str] = None,
        item_id: Optional[str] = None,
    ) -> tuple[str, Dict[str, Any]]:
        """校验并构造云端收藏夹管理请求载荷（增/改/删/移）。"""
        op = str(op_type or "").strip().lower()
        if op == "rename":
            op = "edit"
        if op not in ("add", "edit", "del", "move"):
            raise ValueError("收藏夹操作类型仅支持 add / edit / del / move")

        fid = str(folder_id).strip() if folder_id is not None else ""
        fname = str(folder_name).strip() if folder_name is not None else ""
        tid = str(item_id).strip() if item_id is not None else ""

        if op in ("add", "edit") and not fname:
            raise ValueError("收藏夹名称不能为空")
        if op in ("edit", "del") and (not fid or fid == "0"):
            raise ValueError("请选择有效的自定义收藏夹")
        if op == "move":
            if not tid:
                raise ValueError("目标作品 ID 不能为空")
            if not fid:
                fid = "0"

        payload: Dict[str, Any] = {"type": op}
        if fid:
            payload["folder_id"] = fid
        if fname:
            payload["folder_name"] = fname
        if tid:
            payload[item_field] = tid
        return op, payload

    @staticmethod
    def _extract_and_check_folder_result(resp: Any, fallback_msg: str) -> Dict[str, Any]:
        data = getattr(resp, "res_data", None)
        if not isinstance(data, dict):
            raise RuntimeError(fallback_msg)
        if "status" in data and data.get("status") is not None:
            raw_status = data.get("status")
            if isinstance(raw_status, bool):
                ok_status = raw_status
            else:
                ok_status = str(raw_status).strip().lower() in ("ok", "success", "1", "true")
            if not ok_status:
                msg = str(data.get("msg") or data.get("errorMsg") or "").strip()
                raise RuntimeError(msg or fallback_msg)
        if "code" in data and data.get("code") is not None:
            code_str = str(data.get("code")).strip()
            if code_str not in ("", "0", "200"):
                msg = str(data.get("msg") or data.get("errorMsg") or "").strip()
                raise RuntimeError(msg or fallback_msg)
        if data.get("error") or data.get("errorMsg"):
            msg = str(data.get("msg") or data.get("errorMsg") or data.get("error") or "").strip()
            raise RuntimeError(msg or fallback_msg)
        if not data:
            raise RuntimeError(fallback_msg)
        return data

    def _ensure_album_favorited(self, client, aid: str) -> bool:
        """确保本子处于已云端收藏状态；返回调用前是否已收藏。"""
        was_fav: Optional[bool] = None
        try:
            detail_resp = client.req_api("/album", params={"id": aid})
            detail_data = getattr(detail_resp, "res_data", None)
            if isinstance(detail_data, dict) and isinstance(detail_data.get("is_favorite"), bool):
                was_fav = detail_data["is_favorite"]
        except Exception as exc:
            if self._is_auth_exc(exc):
                raise
            was_fav = None

        if was_fav is True:
            return True

        resp = client.req_api("/favorite", get=False, data={"aid": aid})
        data = self._extract_and_check_folder_result(resp, "漫画收藏操作失败")
        if str(data.get("type") or "").strip().lower() == "remove":
            # 移动端 /favorite 为 Toggle 接口；若误触取消收藏则立即补回
            resp2 = client.req_api("/favorite", get=False, data={"aid": aid})
            self._extract_and_check_folder_result(resp2, "漫画收藏操作失败")
            return True
        return False

    def manage_favorite_folder(
        self,
        op_type: str,
        folder_id: Optional[str] = None,
        folder_name: Optional[str] = None,
        album_id: Optional[str] = None,
    ) -> Dict[str, Any]:
        """管理云端漫画收藏夹（add/edit/del/move）。"""
        self._require_auth_client()
        op, payload = self._prepare_folder_op_payload(
            op_type,
            item_field="aid",
            folder_id=folder_id,
            folder_name=folder_name,
            item_id=album_id,
        )
        aid = payload.get("aid", "")

        def _do(c):
            if op == "move" and aid:
                self._ensure_album_favorited(c, aid)
            resp = c.req_api("/favorite_folder", get=False, data=payload)
            return self._extract_and_check_folder_result(resp, "漫画收藏夹操作失败")

        res = self._run_api_with_auth_retry(_do)
        if aid:
            self._invalidate_album_cache(aid)
        return res

    def _get_api_auth_client(self, force_login: bool = False):
        """确保拿到带登录态的 JmApiClient（即便当前主会话采用 html 通道）。"""
        with self._lock:
            if not force_login and self._user_impl == "api" and self._user_client is not None:
                return self._user_client
            if not force_login and getattr(self, "_api_user_client", None) is not None:
                return self._api_user_client
            if not force_login and self._user_client is not None and hasattr(self._user_client, "req_api"):
                return self._user_client
            if not self._username or not self._password_enc:
                if self._user_client is None:
                    raise PermissionError("未登录，请先登录 JM 账号")
                raise PermissionError("当前登录会话缺少密码凭据，请重新登录后使用 APP 通道能力")
            username = self._username
            password_enc = self._password_enc
            start_gen = int(getattr(self, "_auth_generation", 0))
        opt = self._build_option(impl="api")
        api_client = opt.new_jm_client()
        self._api_login_on_verified_domain(api_client, username, decrypt_secret(password_enc))
        with self._lock:
            if int(getattr(self, "_auth_generation", 0)) == start_gen:
                self._api_user_client = api_client
                return api_client
            raise PermissionError("登录会话已变更，请重试当前操作")

    def _run_api_with_auth_retry(self, fn: Callable[[Any], Any]):
        client = self._get_api_auth_client()
        try:
            return fn(client)
        except Exception as exc:
            if self._is_auth_exc(exc):
                if getattr(self, "_user_impl", "api") == "api":
                    with self._lock:
                        self._avoid_session_domain = getattr(self, "_session_domain", "") or ""
                    if self.refresh_session():
                        return fn(self._get_api_auth_client())
                elif getattr(self, "_username", "") and getattr(self, "_password_enc", ""):
                    return fn(self._get_api_auth_client(force_login=True))
            raise

    def _invalidate_favorite_tags_cache(self) -> None:
        self._meta_invalidate(("favorite_tags", getattr(self, "_username", "") or ""))

    def get_favorite_tags(self) -> List[Dict[str, str]]:
        """获取当前登录账号的云端收藏标签列表。"""
        self._require_auth_client()
        cache_key = ("favorite_tags", getattr(self, "_username", "") or "")
        cached = self._meta_get(cache_key)
        if cached is not None and isinstance(cached.get("tags"), list):
            return list(cached["tags"])

        resp = self._run_api_with_auth_retry(lambda c: c.req_api("/tags_favorite"))
        data = getattr(resp, "res_data", None)
        if not isinstance(data, dict):
            data = {}
        raw_list = data.get("list")
        tags: List[Dict[str, str]] = []
        seen = set()
        if isinstance(raw_list, list):
            for item in raw_list:
                if not isinstance(item, dict):
                    continue
                tag = str(item.get("tag") or "").strip()
                if not tag or tag in seen:
                    continue
                seen.add(tag)
                tags.append(
                    {
                        "tag": tag,
                        "updated_at": str(item.get("updated_at") or "").strip(),
                    }
                )
        self._meta_set(cache_key, {"tags": tags}, ttl=60.0)
        return list(tags)

    def _update_favorite_tags(self, op_type: str, tags: List[str]) -> List[Dict[str, str]]:
        self._require_auth_client()
        cleaned: List[str] = []
        seen = set()
        for raw in tags:
            val = str(raw or "").strip()
            if val and val not in seen:
                seen.add(val)
                cleaned.append(val)
        if not cleaned:
            raise ValueError("标签不能为空")

        def _do(c):
            resp = c.req_api(
                "/tags_favorite_update",
                get=False,
                data={"type": op_type, "tags": ",".join(cleaned)},
            )
            data = getattr(resp, "res_data", None)
            if isinstance(data, dict):
                status = str(data.get("status") or "").strip().lower()
                if status != "ok":
                    msg = str(data.get("msg") or "").strip()
                    raise RuntimeError(msg or "更新云端收藏标签失败")
            return resp

        self._run_api_with_auth_retry(_do)
        self._invalidate_favorite_tags_cache()
        return self.get_favorite_tags()

    def add_favorite_tags(self, tags: List[str]) -> List[Dict[str, str]]:
        return self._update_favorite_tags("add", tags)

    def remove_favorite_tags(self, tags: List[str]) -> List[Dict[str, str]]:
        return self._update_favorite_tags("remove", tags)

    # ---------- 云端连载追踪 ----------

    @staticmethod
    def _parse_bool_flag(raw: Any) -> bool:
        if isinstance(raw, bool):
            return raw
        if isinstance(raw, (int, float)):
            return raw != 0
        if isinstance(raw, str):
            return raw.strip().lower() in ("true", "1", "yes")
        if isinstance(raw, dict):
            for k in ("tracking", "is_tracking", "sertracking", "status", "result"):
                if k in raw:
                    return JMProtocolAdapter._parse_bool_flag(raw[k])
        return False

    def get_cloud_tracking_status(self, album_id: str) -> Dict[str, Any]:
        """查询指定本子在 JM 云端账号的连载追踪状态。"""
        self._require_auth_client()
        aid = str(album_id).strip()

        def _do(c):
            resp = c.req_api("/album_sertracking", params={"id": aid})
            try:
                raw = resp.res_data
            except Exception:
                raw = getattr(resp, "decoded_data", "")
            return self._parse_bool_flag(raw)

        is_tracking = self._run_api_with_auth_retry(_do)
        return {"album_id": aid, "is_tracking": bool(is_tracking)}

    def toggle_cloud_tracking(self, album_id: str) -> Dict[str, Any]:
        """切换指定本子的 JM 云端连载追踪状态。"""
        self._require_auth_client()
        aid = str(album_id).strip()
        if not aid:
            raise ValueError("album_id 不能为空")
        self._run_api_with_auth_retry(
            lambda c: c.req_api("/album_sertracking", get=False, data={"id": aid})
        )
        uname = getattr(self, "_username", "") or ""
        self._meta_invalidate(("cloud_tracking_list", uname, 1))
        return self.get_cloud_tracking_status(aid)

    def get_cloud_tracking_list(self, page: int = 1) -> Dict[str, Any]:
        """获取 JM 官方账号云端连载追踪列表。"""
        self._require_auth_client()
        p = max(1, int(page))

        def _do(c):
            resp = c.req_api("/album_tracking", get=False, data={"page": str(p)})
            return getattr(resp, "res_data", None)

        raw = self._run_api_with_auth_retry(_do)
        data = raw if isinstance(raw, dict) else {}
        total = _safe_int(data.get("totalCnt") or data.get("total"), 0)
        items: List[Dict[str, Any]] = []
        for node in data.get("item") or []:
            if not isinstance(node, dict):
                continue
            aid = str(node.get("id") or node.get("album_id") or "").strip()
            if not aid:
                continue
            items.append(
                {
                    "album_id": aid,
                    "title": clean_html_text(node.get("name") or node.get("title") or ""),
                    "cover_url": _cover_proxy_url(aid),
                    "update_at": str(node.get("update_at") or "").strip(),
                }
            )
        return {
            "items": items,
            "total": max(total, len(items)),
            "has_total": total > 0,
            "page": p,
        }

    def get_daily_info(self) -> Dict[str, Any]:
        client = self._require_auth_client()
        if not hasattr(client, "get_daily"):
            raise RuntimeError("当前客户端不支持查询每日签到日历")
        resp = self._run_with_auth_retry(lambda c: c.get_daily())
        raw = resp.res_data if isinstance(getattr(resp, "res_data", None), dict) else None
        if raw is None and hasattr(resp, "json"):
            try:
                parsed = resp.json()
                raw = parsed if isinstance(parsed, dict) else {}
            except Exception:
                raw = {}
        raw = raw or {}

        days: List[Dict[str, Any]] = []
        if isinstance(raw.get("record"), list):
            for week in raw["record"]:
                if not isinstance(week, list):
                    continue
                for cell in week:
                    if not isinstance(cell, dict):
                        continue
                    label = str(cell.get("date") or "").strip()
                    if not label:
                        continue
                    days.append(
                        {
                            "day": _safe_int(label, 0),
                            "label": label,
                            "signed": cell.get("signed"),
                            "bonus": bool(cell.get("bonus")),
                        }
                    )
            signed_count = sum(1 for d in days if d["signed"] is True)
            today_day = datetime.now(timezone(timedelta(hours=8))).day
            checked_in_today = bool(
                raw.get("error") == "finished"
                or any(d["day"] == today_day and d["signed"] is True for d in days)
            )
            return {
                "daily_id": str(raw.get("daily_id") or ""),
                "event_name": str(raw.get("event_name") or "每日签到"),
                "progress_text": str(raw.get("currentProgress") or ""),
                "streak_days": signed_count,
                "checked_in_today": checked_in_today,
                "rewards": {
                    "three_days_coin": str(raw.get("three_days_coin") or ""),
                    "three_days_exp": str(raw.get("three_days_exp") or ""),
                    "seven_days_coin": str(raw.get("seven_days_coin") or ""),
                    "seven_days_exp": str(raw.get("seven_days_exp") or ""),
                },
                "days": days,
            }

        signed_set = {_safe_int(x, 0) for x in (raw.get("dateArray") or []) if _safe_int(x, 0) > 0}
        miss_set = {_safe_int(x, 0) for x in (raw.get("dateMiss") or []) if _safe_int(x, 0) > 0}
        event_set = set()
        for dt_str in raw.get("dateEvent") or []:
            text = str(dt_str or "").strip()
            if len(text) >= 10 and text[8:10].isdigit():
                event_set.add(_safe_int(text[8:10], 0))
        all_nums = sorted(signed_set | miss_set | event_set)
        for num in all_nums:
            signed_val: Optional[bool] = True if num in signed_set else (False if num in miss_set else None)
            days.append(
                {
                    "day": num,
                    "label": f"{num:02d}",
                    "signed": signed_val,
                    "bonus": num in event_set,
                }
            )
        return {
            "daily_id": "",
            "event_name": "本月签到活动",
            "progress_text": "",
            "streak_days": _safe_int(raw.get("oldStep"), len(signed_set)),
            "checked_in_today": raw.get("error") == "finished",
            "rewards": {
                "three_days_coin": "",
                "three_days_exp": "",
                "seven_days_coin": "",
                "seven_days_exp": "",
            },
            "days": days,
        }

    def daily_checkin(self) -> Dict[str, Any]:
        client = self._require_auth_client()
        if not hasattr(client, "daily_checkin"):
            raise RuntimeError("当前协议通道不支持每日签到")
        res = self._run_with_auth_retry(lambda c: c.daily_checkin())
        return {
            "code": int(getattr(res, "code", 0)),
            "msg": str(getattr(res, "msg", "")),
            "already_checked_in": int(getattr(res, "code", 0)) == 1,
        }

    def export_favorites_csv(self) -> str:
        client = self._require_auth_client()
        out = io.StringIO()
        writer = csv.writer(out)
        writer.writerow(["folder_id", "folder_name", "album_id", "title", "author"])
        root = client.favorite_folder(page=1, username=self._username)
        folders = [("0", "全部")] + [(str(fid), str(fname)) for fid, fname in root.iter_folder_id_name()]
        for fid, fname in folders:
            for page_data in client.favorite_folder_gen(folder_id=fid, username=self._username):
                for aid, info in page_data.content:
                    writer.writerow([fid, fname, aid, info.get("name", ""), info.get("author", "")])
        return out.getvalue()

    def test_domains(self) -> Dict[str, Any]:
        self._ensure_pinned_image_domains()
        api_client = self.get_api_client(prefer_auth=False)
        html_client = self.get_html_client(prefer_auth=False)
        from jmcomic.jm_option import JmModuleConfig

        return {
            "api_domains": list(api_client.get_domain_list()),
            "html_domains": list(html_client.get_domain_list()),
            "image_domains": list(JmModuleConfig.DOMAIN_IMAGE_LIST or []),
        }

    def probe_domains(self) -> Dict[str, List[Dict[str, Any]]]:
        from concurrent.futures import ThreadPoolExecutor
        from curl_cffi import requests as curl_requests
        from jmcomic import JmCryptoTool
        from jmcomic.jm_option import JmModuleConfig

        domains = self.test_domains()
        settings = config_manager.get_settings()
        proxies = None
        if settings.proxy_enabled and settings.proxy_url:
            proxy_uri = config_manager._effective_proxy_for_option(settings)
            if isinstance(proxy_uri, str) and proxy_uri:
                proxies = {"http": proxy_uri, "https": proxy_uri}

        def _probe_one(kind: str, dom: str) -> Dict[str, Any]:
            clean_dom = str(dom).strip().split("/")[0]
            started = time.monotonic()
            try:
                if kind == "api":
                    ts = int(time.time())
                    token, tokenparam = JmCryptoTool.token_and_tokenparam(ts)
                    headers = dict(JmModuleConfig.APP_HEADERS_TEMPLATE)
                    headers.update({"token": token, "tokenparam": tokenparam})
                    url = f"https://{clean_dom}/setting"
                elif kind == "html":
                    headers = JmModuleConfig.new_html_headers(clean_dom)
                    url = f"https://{clean_dom}/"
                else:
                    headers = {**JmModuleConfig.APP_HEADERS_TEMPLATE, **JmModuleConfig.APP_HEADERS_IMAGE}
                    url = f"https://{clean_dom}/media/albums/blank.jpg"

                if kind == "image":
                    resp = curl_requests.head(
                        url,
                        proxies=proxies,
                        headers=headers,
                        impersonate="chrome",
                        timeout=8,
                    )
                    used_fallback_get = False
                    if int(resp.status_code) in (403, 405, 501):
                        started = time.monotonic()
                        resp = curl_requests.get(
                            url,
                            proxies=proxies,
                            headers={**headers, "Range": "bytes=0-1023"},
                            impersonate="chrome",
                            timeout=8,
                        )
                        used_fallback_get = True
                    latency_ms = int((time.monotonic() - started) * 1000)
                    status = int(resp.status_code)
                    headers_map = getattr(resp, "headers", None) or {}
                    content_type = str(headers_map.get("content-type") or "").lower()
                    is_html = "text/html" in content_type
                    if used_fallback_get:
                        ok_resp = 200 <= status < 400 and not is_html and len(resp.content or b"") > 0
                    else:
                        ok_resp = 200 <= status < 400 and not is_html
                    error = "" if ok_resp else ("Blocked HTML" if is_html else f"HTTP {status}")
                    return {
                        "domain": clean_dom,
                        "reachable": ok_resp,
                        "latency_ms": latency_ms if ok_resp else None,
                        "status_code": status,
                        "error": error,
                    }

                resp = curl_requests.get(
                    url,
                    proxies=proxies,
                    headers=headers,
                    impersonate="chrome",
                    timeout=7,
                )
                latency_ms = int((time.monotonic() - started) * 1000)
                status = int(resp.status_code)
                if kind == "html" and "Restricted Access" in (resp.text or ""):
                    return {
                        "domain": clean_dom,
                        "reachable": False,
                        "latency_ms": latency_ms,
                        "status_code": status,
                        "error": "地区受限 (Restricted Access)",
                    }
                ok_resp = 200 <= status < 400
                return {
                    "domain": clean_dom,
                    "reachable": ok_resp,
                    "latency_ms": latency_ms if ok_resp else None,
                    "status_code": status,
                    "error": "" if ok_resp else f"HTTP {status}",
                }
            except Exception as exc:
                return {
                    "domain": clean_dom,
                    "reachable": False,
                    "latency_ms": None,
                    "status_code": None,
                    "error": str(exc) or exc.__class__.__name__,
                }

        jobs: List[Tuple[str, str]] = []
        for kind_key, list_key in (("api", "api_domains"), ("html", "html_domains"), ("image", "image_domains")):
            for dom in domains.get(list_key, []):
                if dom:
                    jobs.append((kind_key, str(dom)))

        grouped: Dict[str, List[Dict[str, Any]]] = {"api": [], "html": [], "image": []}
        if jobs:
            with ThreadPoolExecutor(max_workers=min(8, len(jobs))) as pool:
                for (kind_key, _), res in zip(jobs, pool.map(lambda pair: _probe_one(pair[0], pair[1]), jobs)):
                    grouped[kind_key].append(res)

        for kind_key in grouped:
            grouped[kind_key].sort(
                key=lambda r: (
                    not r["reachable"],
                    r["latency_ms"] if r["latency_ms"] is not None else 999999,
                )
            )
        return grouped

    @staticmethod
    def _validate_domain_host(raw: str) -> str:
        clean = str(raw or "").strip()
        if not clean:
            raise ValueError("域名不能为空")
        if "://" in clean or any(ch in clean for ch in ("/", "\\", "?", "#", "@", " ", "\t", "\r", "\n")):
            raise ValueError(f"非法域名格式: {clean}")
        parsed = urlparse(f"https://{clean}")
        host = (parsed.hostname or "").strip().lower().rstrip(".")
        if not host or parsed.port is not None:
            raise ValueError(f"域名不应包含端口或无效主机名: {clean}")
        if host == "localhost" or host.endswith((".local", ".internal", ".localhost")):
            raise ValueError(f"禁止置顶本地或内网域名: {clean}")
        try:
            ip_obj = ipaddress.ip_address(host)
            if isinstance(ip_obj, ipaddress.IPv6Address):
                raise ValueError(f"禁止置顶 IPv6 字面量地址: {clean}")
            if not ip_obj.is_global or ip_obj.is_private or ip_obj.is_loopback or ip_obj.is_link_local:
                raise ValueError(f"禁止置顶私网或回环 IP: {clean}")
        except ValueError as exc:
            if "禁止置顶" in str(exc):
                raise
            # 拒绝纯数字/缩写 IPv4、连续点号或首尾横线等非标准域名
            parts = host.split(".")
            if (
                len(host) > 253
                or len(parts) < 2
                or any(not re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label) for label in parts)
            ):
                raise ValueError(f"非法域名格式: {clean}")
            if all(p.isdigit() or p.startswith("0x") for p in parts):
                raise ValueError(f"禁止置顶非标准 IP 地址: {clean}")
        return host

    def pin_domain(
        self,
        kind: str,
        domain: Optional[str] = None,
        order: Optional[List[str]] = None,
    ) -> Dict[str, Any]:
        if kind not in ("api", "html", "image"):
            raise ValueError("kind 必须是 api / html / image")

        current_all = self.test_domains()
        existing = current_all.get(f"{kind}_domains", [])
        merged: List[str] = []
        seen = set()

        if order:
            for item in order:
                raw_item = str(item).strip()
                if not raw_item:
                    continue
                clean = self._validate_domain_host(raw_item)
                if clean not in seen:
                    seen.add(clean)
                    merged.append(clean)
        elif domain:
            clean = self._validate_domain_host(domain)
            seen.add(clean)
            merged.append(clean)

        for item in existing:
            clean = str(item).strip().lower()
            if clean and clean not in seen:
                seen.add(clean)
                merged.append(clean)

        if not merged:
            raise ValueError("没有可置顶的域名")

        if kind == "image":
            config_manager.update_settings({"pinned_image_domains": merged})
            config_manager.apply_pinned_image_domains(merged)
        else:
            opt_dict = config_manager.get_option_dict()
            raw_domain = (opt_dict.get("client") or {}).get("domain")
            if isinstance(raw_domain, dict):
                domain_map = {
                    "api": list(raw_domain.get("api") or []),
                    "html": list(raw_domain.get("html") or []),
                }
            elif isinstance(raw_domain, list) and raw_domain:
                domain_map = {"api": list(raw_domain), "html": []}
            else:
                domain_map = {"api": [], "html": []}
            domain_map[kind] = merged
            config_manager.update_option_dict({"client": {"domain": domain_map}})
            if kind == "api":
                from jmcomic.jm_option import JmModuleConfig

                JmModuleConfig.DOMAIN_API_UPDATED_LIST = list(merged)

            with self._lock:
                self._anon_clients.pop(kind, None)
                if self._user_client is not None and self._user_impl == kind:
                    self._user_client.set_domain_list(merged)
                    fail_dict = getattr(self._user_client, "_domain_fail_count", None)
                    if isinstance(fail_dict, dict):
                        fail_dict.clear()
                if kind == "api" and getattr(self, "_api_user_client", None) is not None:
                    self._api_user_client.set_domain_list(merged)
                    fail_dict_api = getattr(self._api_user_client, "_domain_fail_count", None)
                    if isinstance(fail_dict_api, dict):
                        fail_dict_api.clear()
                if kind == "html" and self._html_user_client is not None:
                    self._html_user_client.set_domain_list(merged)
                    fail_dict2 = getattr(self._html_user_client, "_domain_fail_count", None)
                    if isinstance(fail_dict2, dict):
                        fail_dict2.clear()

        return self.test_domains()


jm_adapter = JMProtocolAdapter()
