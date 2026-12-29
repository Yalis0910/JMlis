import asyncio
from datetime import datetime, timedelta, timezone
from io import BytesIO
from pathlib import Path
import threading
import time
from types import SimpleNamespace

from fastapi.testclient import TestClient
from PIL import Image

import app.main as main_mod
from app.core.config import config_manager
from app.core.security import pin_unlock_limiter
from app.db.database import db
from app.services import image_proxy as proxy_mod
from app.services.download_service import DownloadManager
from app.services.jm_adapter import JMProtocolAdapter, jm_adapter


def _make_png_bytes() -> bytes:
    buf = BytesIO()
    Image.new("RGB", (16, 16), color=(20, 120, 200)).save(buf, format="PNG")
    return buf.getvalue()


def test_media_image_ssrf_cookie_isolation_and_cors(tmp_path: Path, monkeypatch):
    config_manager.configure_data_dir(tmp_path / "data")
    jm_adapter.reset_clients()
    proxy_mod.image_cache.clear()

    seen_calls = []

    class FakePostman:
        def get(self, url, **kwargs):
            seen_calls.append((url, kwargs))
            if "redirect-local" in url:
                return SimpleNamespace(
                    status_code=302,
                    headers={"location": "http://127.0.0.1:8800/secret"},
                    content=b"",
                )
            if "html-payload" in url:
                return SimpleNamespace(status_code=200, headers={}, content=b"<html>leak</html>")
            return SimpleNamespace(status_code=200, headers={}, content=_make_png_bytes())

    def fake_get_client(*args, **kwargs):
        # 媒体图片代理必须显式使用 prefer_auth=False，避免携带登录 Cookie
        assert kwargs.get("prefer_auth") is False
        return SimpleNamespace(postman=FakePostman(), is_api=lambda: True)

    monkeypatch.setattr(
        proxy_mod.socket,
        "getaddrinfo",
        lambda host, port: [(2, 1, 6, "", ("127.0.0.1" if "rebind" in host else "93.184.216.34", 0))],
    )
    monkeypatch.setattr(jm_adapter, "get_client", fake_get_client)

    with TestClient(main_mod.app) as client:
        # 查询参数注入 /media/photos/1/ 必须被拒绝
        r_query_bypass = client.get(
            "/api/v2/media/image",
            params={"url": "http://169.254.169.254/latest/meta-data/?x=/media/photos/1/", "scramble_id": "220980"},
        )
        assert r_query_bypass.status_code == 400

        # 私网/回环/CGNAT/解析到内网 IP 必须被拒绝
        for bad_url in (
            "http://127.0.0.1:8800/media/photos/1/00001.jpg",
            "http://100.64.0.1/media/photos/1/00001.jpg",
            "http://localhost./media/photos/1/00001.jpg",
            "https://rebind.example.com/media/photos/1/00001.jpg",
        ):
            r = client.get("/api/v2/media/image", params={"url": bad_url, "scramble_id": "220980"})
            assert r.status_code == 400, bad_url

        # 302 跳转内网拒绝
        r_redir = client.get(
            "/api/v2/media/image",
            params={"url": "https://cdn.example.com/media/photos/1/redirect-local.jpg", "scramble_id": "220980"},
        )
        assert r_redir.status_code == 400

        # 非图片响应拒绝
        r_html = client.get(
            "/api/v2/media/image",
            params={"url": "https://cdn.example.com/media/photos/1/html-payload.jpg", "scramble_id": "220980"},
        )
        assert r_html.status_code == 400

        # 正常图片请求必须 strip cookies、禁用自动重定向，且 CORS 不允许携带凭据
        r_ok = client.get(
            "/api/v2/media/image",
            params={"url": "https://cdn.example.com/media/photos/1/00001.png", "scramble_id": "220980"},
            headers={"Origin": "https://evil.example.com"},
        )
        assert r_ok.status_code == 200
        assert r_ok.headers.get("access-control-allow-credentials") != "true"
        assert seen_calls[-1][1].get("allow_redirects") is False
        assert seen_calls[-1][1].get("cookies") == {}


def test_download_manager_retry_and_delete_stop_event_lifecycle(tmp_path: Path, monkeypatch):
    config_manager.configure_data_dir(tmp_path / "data")

    async def _run():
        await db.init()
        mgr = DownloadManager()
        await mgr.startup()

        # 1. 并发 start_download 仅创建一个任务（先 mock _execute_download_once 避免触发真实网络）
        gate_dedup = threading.Event()
        monkeypatch.setattr(
            mgr,
            "_execute_download_once",
            lambda *args, **kwargs: gate_dedup.wait(timeout=0.5),
        )
        t_list = await asyncio.gather(*[mgr.start_download("200001") for _ in range(5)])
        unique_ids = {t["task_id"] for t in t_list}
        assert len(unique_ids) == 1

        # 清理第一个任务以便测 retry/delete 时序
        await mgr.delete_task(next(iter(unique_ids)))
        gate_dedup.set()
        await asyncio.sleep(0.05)

        # 2. retry_task 时旧 worker 尚未退出，旧 worker 退出时不得删掉新任务的 stop_event
        old_started = threading.Event()
        release_old = threading.Event()
        new_started = threading.Event()
        run_count = {"n": 0}
        observed_stops = []

        def fake_execute(task_id, album_id, download_type, photo_id, package_mode="album", stop_ev=None):
            run_count["n"] += 1
            idx = run_count["n"]
            if idx == 1:
                old_started.set()
                release_old.wait(timeout=2.0)
                observed_stops.append(("old", stop_ev, stop_ev.is_set() if stop_ev else None))
                raise RuntimeError("cancelled")
            new_started.set()
            observed_stops.append(("new", stop_ev, stop_ev.is_set() if stop_ev else None))
            with mgr._lock:
                mgr._tasks[task_id]["status"] = "completed"

        monkeypatch.setattr(mgr, "_execute_download_once", fake_execute)

        t_retry = await mgr.start_download("200002")
        tid = t_retry["task_id"]
        assert old_started.wait(timeout=2.0)

        await mgr.cancel_task(tid)
        await mgr.retry_task(tid)
        # 在旧 worker 仍在跑时，新任务不应提前启动
        assert not new_started.is_set()

        # 放行旧 worker
        release_old.set()
        assert new_started.wait(timeout=2.0)
        await asyncio.sleep(0.1)

        assert observed_stops[0][0] == "old" and observed_stops[0][2] is True
        assert observed_stops[1][0] == "new" and observed_stops[1][1] is not observed_stops[0][1]
        assert observed_stops[1][2] is False
        assert (await mgr.get_task(tid))["status"] == "completed"

        # 3. delete_task 删除正在运行的任务时，worker 持有的 stop_ev 依然保持 is_set() == True
        del_started = threading.Event()
        del_checked = threading.Event()
        del_stop_flag = {"set": False}

        def fake_execute_del(task_id, album_id, download_type, photo_id, package_mode="album", stop_ev=None):
            del_started.set()
            for _ in range(50):
                if stop_ev and stop_ev.is_set():
                    del_stop_flag["set"] = True
                    del_checked.set()
                    return
                time.sleep(0.02)

        monkeypatch.setattr(mgr, "_execute_download_once", fake_execute_del)
        t_del = await mgr.start_download("200003")
        assert del_started.wait(timeout=2.0)
        await mgr.delete_task(t_del["task_id"])
        assert del_checked.wait(timeout=2.0)
        assert del_stop_flag["set"] is True

    asyncio.run(_run())


def test_pin_token_revocation_and_unlock_rate_limit(tmp_path: Path):
    config_manager.configure_data_dir(tmp_path / "data")
    pin_unlock_limiter.reset()

    with TestClient(main_mod.app) as client:
        r_set1 = client.post("/api/v2/system/pin", json={"enabled": True, "pin": "1234"})
        assert r_set1.status_code == 200
        old_token = r_set1.json()["data"]["token"]
        assert old_token

        r_ok = client.get("/api/v2/system/settings", headers={"X-Panel-Token": old_token})
        assert r_ok.status_code == 200
        panel = r_ok.json()["data"]["panel"]
        assert "pin_hash" not in panel
        assert "pin_token_version" not in panel

        # 修改 PIN 后，旧 token 立即失效，新 token 生效
        r_set2 = client.post(
            "/api/v2/system/pin",
            json={"enabled": True, "pin": "5678"},
            headers={"X-Panel-Token": old_token},
        )
        assert r_set2.status_code == 200
        new_token = r_set2.json()["data"]["token"]
        assert new_token and new_token != old_token
        assert client.get("/api/v2/system/settings", headers={"X-Panel-Token": old_token}).status_code == 401
        assert client.get("/api/v2/system/settings", headers={"X-Panel-Token": new_token}).status_code == 200

        # 连续 5 次错误 PIN 触发 429 锁定
        for i in range(4):
            r_bad = client.post("/api/v2/system/unlock", json={"pin": "0000"})
            assert r_bad.status_code == 401, i
        r_locked = client.post("/api/v2/system/unlock", json={"pin": "0000"})
        assert r_locked.status_code == 429
        assert int(r_locked.headers.get("retry-after", "0")) >= 1

        # 即使传正确 PIN 在锁定期内也应返回 429
        assert client.post("/api/v2/system/unlock", json={"pin": "5678"}).status_code == 429
        pin_unlock_limiter.reset()


def test_api_daily_info_checked_in_today():
    today_num = datetime.now(timezone(timedelta(hours=8))).day
    today_str = f"{today_num:02d}"

    adapter = JMProtocolAdapter.__new__(JMProtocolAdapter)
    adapter._lock = threading.RLock()
    adapter._anon_clients = {}
    adapter._user_impl = "api"
    adapter._username = "demo"
    adapter._password_enc = "enc"
    adapter._html_user_client = None

    class FakeClient:
        def __init__(self, signed_today: bool):
            self._signed_today = signed_today

        def get_daily(self):
            return SimpleNamespace(
                res_data={
                    "daily_id": 72,
                    "event_name": "本月签到",
                    "currentProgress": "20%",
                    "record": [[{"date": today_str, "signed": self._signed_today, "bonus": False}]],
                }
            )

    adapter._user_client = FakeClient(signed_today=True)
    adapter._run_with_auth_retry = lambda fn: fn(adapter._user_client)
    info_signed = adapter.get_daily_info()
    assert info_signed["checked_in_today"] is True

    adapter._user_client = FakeClient(signed_today=False)
    info_unsigned = adapter.get_daily_info()
    assert info_unsigned["checked_in_today"] is False


def test_sync_repositories_strip_token_and_host_from_cover_urls(tmp_path: Path):
    config_manager.configure_data_dir(tmp_path / "data")

    with TestClient(main_mod.app) as client:
        dirty_cover = "http://192.168.1.9:8800/api/v2/media/cover/555666?token=leak_tok"
        cdn_cover = "https://cdn-msp2.18comic.vip/media/albums/555666.jpg"

        r_tracked = client.post(
            "/api/v2/sync/tracked",
            json={"album_id": "555666", "title": "Tracked", "cover_url": dirty_cover},
        )
        assert r_tracked.status_code == 200
        assert r_tracked.json()["data"]["cover_url"] == "/api/v2/media/cover/555666"

        r_shelf = client.post("/api/v2/sync/shelves", json={"name": "测试书单"})
        shelf_id = r_shelf.json()["data"]["shelf_id"]
        r_item = client.post(
            f"/api/v2/sync/shelves/{shelf_id}/items",
            json={"album_id": "555666", "title": "ShelfItem", "cover_url": dirty_cover},
        )
        assert r_item.status_code == 200
        assert r_item.json()["data"]["cover_url"] == "/api/v2/media/cover/555666"

        r_hist = client.put(
            "/api/v2/sync/history",
            json={"album_id": "555667", "photo_id": "555667", "title": "Hist", "cover_url": cdn_cover},
        )
        assert r_hist.status_code == 200
        assert r_hist.json()["data"]["cover_url"] == cdn_cover
