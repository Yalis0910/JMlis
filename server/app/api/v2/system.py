import ipaddress
import socket
import time
from typing import Any, Dict, List, Optional
from urllib.parse import urlencode

from curl_cffi import requests as curl_requests
from fastapi import APIRouter, Body, Depends, Header, HTTPException, Query, Request
from jmcomic import JmCryptoTool, JmModuleConfig
from pydantic import BaseModel

from app.api.v2.common import ok
from app.core.config import APP_VERSION, build_proxy_uri, config_manager
from app.core.executor import run_blocking
from app.core.security import hash_pin, issue_panel_token, pin_unlock_limiter, require_panel_access, verify_pin
from app.services.image_proxy import image_cache
from app.services.jm_adapter import jm_adapter

router = APIRouter(prefix="/system", tags=["system"])
_protected = [Depends(require_panel_access)]


class PinSetupBody(BaseModel):
    enabled: bool
    pin: Optional[str] = None


class PinUnlockBody(BaseModel):
    pin: str


class ProxyTestBody(BaseModel):
    proxy_url: str = ""
    proxy_username: str = ""
    proxy_password: str = ""


class DomainPinBody(BaseModel):
    kind: str
    domain: Optional[str] = None
    order: Optional[List[str]] = None


def _probe_proxy_sync(proxy_uri: str) -> Dict[str, Any]:
    proxies = {"http": proxy_uri, "https": proxy_uri}
    try:
        live_domains = list(jm_adapter.get_api_client(prefer_auth=False).get_domain_list())
    except Exception:
        live_domains = []
    candidate_domains = (live_domains or list(JmModuleConfig.DOMAIN_API_LIST))[:2]
    jm_targets = [f"https://{domain}/setting" for domain in candidate_domains]
    fallback_target = "https://www.gstatic.com/generate_204"
    last_error = "无可用响应"

    for idx, target in enumerate(jm_targets + [fallback_target]):
        is_jm = idx < len(jm_targets)
        headers = None
        if is_jm:
            ts = int(time.time())
            token, tokenparam = JmCryptoTool.token_and_tokenparam(ts)
            headers = dict(JmModuleConfig.APP_HEADERS_TEMPLATE)
            headers.update({"token": token, "tokenparam": tokenparam})
        started = time.monotonic()
        try:
            resp = curl_requests.get(
                target,
                proxies=proxies,
                headers=headers,
                impersonate="chrome",
                timeout=8,
            )
            latency_ms = int((time.monotonic() - started) * 1000)
            status = int(resp.status_code)
            if status == 407:
                return {
                    "reachable": False,
                    "jm_reachable": False,
                    "latency_ms": latency_ms,
                    "status_code": status,
                    "target": target,
                    "message": "代理认证失败 (HTTP 407)，请检查代理用户名与密码",
                }
            if 200 <= status < 400:
                if is_jm:
                    return {
                        "reachable": True,
                        "jm_reachable": True,
                        "latency_ms": latency_ms,
                        "status_code": status,
                        "target": target,
                        "message": f"代理连通正常，已成功访问禁漫接口 ({latency_ms}ms · HTTP {status})",
                    }
                return {
                    "reachable": True,
                    "jm_reachable": False,
                    "latency_ms": latency_ms,
                    "status_code": status,
                    "target": target,
                    "message": f"代理已连通 ({latency_ms}ms · HTTP {status})，但禁漫接口暂不可达（{last_error}）",
                }
            last_error = f"HTTP {status}"
        except Exception as exc:
            last_error = str(exc) or exc.__class__.__name__

    return {
        "reachable": False,
        "jm_reachable": False,
        "latency_ms": 0,
        "status_code": None,
        "target": jm_targets[0] if jm_targets else fallback_target,
        "message": f"代理连接失败：{last_error}",
    }


@router.get("/health")
async def health():
    settings = config_manager.get_settings()
    return ok(
        {
            "status": "ok",
            "version": APP_VERSION,
            "pin_enabled": bool(settings.pin_enabled and settings.pin_hash),
        }
    )


@router.post("/unlock")
async def unlock_panel(body: PinUnlockBody, request: Request):
    settings = config_manager.get_settings()
    if not settings.pin_enabled or not settings.pin_hash:
        return ok({"token": ""})
    client_ip = (request.client.host if request.client else "") or "unknown"
    retry_after = pin_unlock_limiter.check_allowed(client_ip)
    if retry_after is not None:
        raise HTTPException(
            status_code=429,
            detail=f"PIN 尝试次数过多，请 {retry_after} 秒后再试",
            headers={"Retry-After": str(retry_after)},
        )
    if not verify_pin(body.pin, settings.pin_hash):
        locked_for = pin_unlock_limiter.record_failure(client_ip)
        if locked_for is not None:
            raise HTTPException(
                status_code=429,
                detail=f"PIN 尝试次数过多，请 {locked_for} 秒后再试",
                headers={"Retry-After": str(locked_for)},
            )
        raise HTTPException(status_code=401, detail="PIN 码错误")
    pin_unlock_limiter.reset(client_ip)
    return ok({"token": issue_panel_token()})


@router.get("/settings", dependencies=_protected)
async def get_settings():
    settings = config_manager.get_settings().model_dump()
    settings.pop("pin_hash", None)
    settings.pop("pin_token_version", None)
    return ok(
        {
            "panel": settings,
            "cache": image_cache.stats(),
            "option": config_manager.get_option_dict(),
        }
    )


@router.put("/settings", dependencies=_protected)
async def update_settings(patch: Dict[str, Any] = Body(...)):
    try:
        updated = config_manager.update_settings(patch)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    image_cache.configure(
        cache_dir=updated.image_cache_dir,
        max_files=updated.image_cache_max_files,
        max_size_mb=updated.image_cache_max_size_mb,
    )
    jm_adapter.reset_clients()
    data = updated.model_dump()
    data.pop("pin_hash", None)
    data.pop("pin_token_version", None)
    return ok({"panel": data, "cache": image_cache.stats()}, "设置已保存并立即生效")


@router.get("/option", dependencies=_protected)
async def get_option():
    return ok(config_manager.get_option_dict())


@router.put("/option", dependencies=_protected)
async def update_option(option_patch: Dict[str, Any] = Body(...)):
    try:
        updated = config_manager.update_option_dict(option_patch)
        jm_adapter.reset_clients()
        return ok(updated, "option.yml 已保存")
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.post("/pin", dependencies=_protected)
async def configure_pin(body: PinSetupBody):
    settings = config_manager.get_settings()
    token = ""
    next_version = max(1, int(getattr(settings, "pin_token_version", 1) or 1)) + 1
    if body.enabled:
        if not body.pin or len(body.pin) < 4:
            raise HTTPException(status_code=400, detail="PIN 码至少 4 位")
        settings.pin_enabled = True
        settings.pin_hash = hash_pin(body.pin)
        settings.pin_token_version = next_version
        config_manager.save_settings(settings)
        token = issue_panel_token()
    else:
        settings.pin_enabled = False
        settings.pin_hash = ""
        settings.pin_token_version = next_version
        config_manager.save_settings(settings)
    pin_unlock_limiter.reset()
    return ok({"pin_enabled": settings.pin_enabled, "token": token}, "局域网 PIN 保护已更新")


@router.post("/cache/clear", dependencies=_protected)
async def clear_cache():
    await run_blocking(image_cache.clear)
    return ok(image_cache.stats(), "图片缓存已清空")


@router.get("/domains", dependencies=_protected)
async def get_domains():
    data = await run_blocking(jm_adapter.test_domains)
    return ok(data)


@router.post("/domains/probe", dependencies=_protected)
async def probe_domains():
    data = await run_blocking(jm_adapter.probe_domains)
    return ok(data)


@router.post("/domains/pin", dependencies=_protected)
async def pin_domain(body: DomainPinBody):
    try:
        data = await run_blocking(jm_adapter.pin_domain, body.kind, body.domain, body.order)
        return ok(data, "域名优先级已更新")
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))


_NET_192 = ipaddress.ip_network("192.168.0.0/16")
_NET_10 = ipaddress.ip_network("10.0.0.0/8")
_NET_172 = ipaddress.ip_network("172.16.0.0/12")
_NET_CGNAT = ipaddress.ip_network("100.64.0.0/10")
_NET_TUN = ipaddress.ip_network("198.18.0.0/15")


def _lan_ip_sort_key(ip: str, primary_ip: Optional[str] = None) -> tuple:
    addr = ipaddress.ip_address(ip)
    is_tun = addr in _NET_TUN
    is_cgnat = addr in _NET_CGNAT
    if ip == primary_ip and not is_tun and not is_cgnat:
        subnet_rank = 0
    elif addr in _NET_192:
        subnet_rank = 1
    elif addr in _NET_10:
        subnet_rank = 2
    elif addr in _NET_172:
        # WSL2 / Hyper-V / Docker 虚拟网卡通常位于 172.16.0.0/12，非默认路由时顺延
        subnet_rank = 3
    elif is_cgnat:
        subnet_rank = 4
    elif is_tun:
        subnet_rank = 5
    else:
        subnet_rank = 6
    return (not addr.is_private, is_tun, is_cgnat, subnet_rank, ip)


def _detect_lan_ipv4_list() -> List[str]:
    ips: List[str] = []
    seen: set[str] = set()
    primary_ip: Optional[str] = None

    def _add(ip: str) -> Optional[str]:
        clean = ip.strip()
        if not clean:
            return None
        try:
            addr = ipaddress.ip_address(clean)
        except ValueError:
            return None
        if addr.version != 4 or addr.is_loopback or addr.is_link_local or addr.is_unspecified:
            return None
        if clean not in seen:
            seen.add(clean)
            ips.append(clean)
        return clean

    for target in ("10.255.255.255", "223.5.5.5"):
        try:
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
                s.settimeout(0.3)
                s.connect((target, 1))
                cand = _add(s.getsockname()[0])
                if cand and not primary_ip:
                    primary_ip = cand
                    break
        except OSError:
            continue

    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            _add(info[4][0])
    except OSError:
        pass

    ips.sort(key=lambda x: _lan_ip_sort_key(x, primary_ip))
    return ips


@router.get("/network-info", dependencies=_protected)
async def get_network_info(
    x_panel_token: Optional[str] = Header(default=None, alias="X-Panel-Token"),
    authorization: Optional[str] = Header(default=None),
    token: Optional[str] = Query(default=None),
):
    settings = config_manager.get_settings()
    port = int(settings.port or 8800)
    ips = _detect_lan_ipv4_list()
    urls = [f"http://{ip}:{port}" for ip in ips] or [f"http://127.0.0.1:{port}"]
    bearer = ""
    if authorization and authorization.lower().startswith("bearer "):
        bearer = authorization[7:].strip()
    effective_pin_enabled = bool(settings.pin_enabled and settings.pin_hash)
    active_token = (x_panel_token or token or bearer or "").strip() if effective_pin_enabled else ""
    params: Dict[str, str] = {"url": urls[0]}
    if active_token:
        params["token"] = active_token
    if len(urls) > 1:
        params["alt"] = ",".join(urls[1:])
    pairing_uri = f"jmlis://connect?{urlencode(params)}"
    return ok(
        {
            "port": port,
            "urls": urls,
            "pin_enabled": effective_pin_enabled,
            "pairing_uri": pairing_uri,
        }
    )


@router.post("/proxy/test", dependencies=_protected)
async def test_proxy(body: ProxyTestBody):
    if not body.proxy_url.strip():
        raise HTTPException(status_code=400, detail="请先填写代理地址与端口后再测试")
    try:
        proxy_uri = build_proxy_uri(body.proxy_url, body.proxy_username, body.proxy_password)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    result = await run_blocking(_probe_proxy_sync, proxy_uri)
    return ok(result, result["message"])
