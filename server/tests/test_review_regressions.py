import asyncio
import json
import sqlite3
import threading
import time
from pathlib import Path
from types import SimpleNamespace

import pytest
from fastapi.testclient import TestClient

import app.main as main_mod
from app.core.config import ConfigManager, config_manager
from app.db.database import db
from app.db.repositories import (
    AlbumMetaCacheRepository,
    DownloadRepository,
    HistoryRepository,
    LibraryRepository,
    ShelfRepository,
    TrackedRepository,
)
from app.services import image_proxy as proxy_mod
from app.services.jm_adapter import JMProtocolAdapter, jm_adapter
from app.services.library_service import _scan_dir_sync


def test_ssrf_blocks_nonstandard_ipv4_literals(tmp_path: Path):
    config_manager.configure_data_dir(tmp_path / "data")
    for bad_host in ("127.1", "0177.0.0.1", "0x7f.1", "2130706433", "0x7f000001", "169.254.169.254"):
        url = f"http://{bad_host}/media/photos/1/00001.jpg"
        with pytest.raises(ValueError):
            proxy_mod._validate_remote_http_url(url, allow_unresolved_dns=True)
        with pytest.raises(ValueError):
            proxy_mod._validate_remote_http_url(url, allow_unresolved_dns=False)


def test_settings_cannot_set_pin_enabled_fail_open(tmp_path: Path):
    mgr = ConfigManager(data_dir=tmp_path / "data")
    updated = mgr.update_settings({"pin_enabled": True, "image_cache_max_files": 600})
    assert updated.pin_enabled is False
    assert updated.pin_hash == ""
    assert updated.image_cache_max_files == 600


def test_pin_domain_validates_hostnames():
    for bad in (
        "",
        "https://cdn.example.com",
        "evil.com/path",
        "evil.com:8443",
        "user@evil.com",
        "localhost",
        "127.0.0.1",
        "127.1",
        "0x7f.1",
        "nas.local",
        "192.168.1.10",
    ):
        with pytest.raises(ValueError):
            JMProtocolAdapter._validate_domain_host(bad)

    assert JMProtocolAdapter._validate_domain_host("cdn-msp2.jmapiproxy3.cc") == "cdn-msp2.jmapiproxy3.cc"
    assert JMProtocolAdapter._validate_domain_host("18comic.vip") == "18comic.vip"


def test_refresh_session_releases_lock_during_network_login_and_singleflights(monkeypatch):
    adapter = JMProtocolAdapter.__new__(JMProtocolAdapter)
    adapter._lock = threading.RLock()
    adapter._anon_clients = {}
    adapter._user_client = None
    adapter._api_user_client = None
    adapter._html_user_client = None
    adapter._user_impl = "api"
    adapter._username = "alice"
    adapter._password_enc = "enc"
    adapter._login_time = 0.0
    adapter._profile = {}
    adapter._auth_generation = 0
    adapter._auth_refresh_event = None

    login_started = threading.Event()
    release_login = threading.Event()
    lock_acquired_during_login = threading.Event()
    login_calls = []

    class FakeClient:
        def login(self, username, password):
            login_calls.append(username)
            login_started.set()
            release_login.wait(timeout=2.0)

    monkeypatch.setattr("app.services.jm_adapter.decrypt_secret", lambda _: "pw")
    monkeypatch.setattr(
        adapter,
        "_build_option",
        lambda impl=None, cookies=None: SimpleNamespace(new_jm_client=lambda: FakeClient()),
    )
    monkeypatch.setattr(adapter, "_save_session", lambda: None)

    results = []

    def worker():
        results.append(adapter.refresh_session())

    t1 = threading.Thread(target=worker)
    t2 = threading.Thread(target=worker)
    t1.start()
    assert login_started.wait(timeout=2.0)

    # 登录阻塞期间，其他线程仍可立即获取 _lock（未冻结全实例）
    acquired = adapter._lock.acquire(timeout=0.5)
    if acquired:
        lock_acquired_during_login.set()
        adapter._lock.release()
    assert lock_acquired_during_login.is_set()

    # 第二个并发刷新等待单飞结果，不发起重复登录
    t2.start()
    time.sleep(0.05)
    release_login.set()
    t1.join(timeout=2.0)
    t2.join(timeout=2.0)

    assert len(login_calls) == 1
    assert results == [True, True]


def test_lww_future_ts_clamp_and_optional_scroll_ratio(tmp_path: Path):
    config_manager.configure_data_dir(tmp_path / "data")

    async def _run():
        await db.init()
        repo = HistoryRepository()
        now_ms = int(time.time() * 1000)

        # 未来时间戳被钳制到服务端当前时间附近，不能永久锁死记录
        saved = await repo.upsert(
            {
                "album_id": "9001",
                "photo_id": "10",
                "page_index": 5,
                "scroll_ratio": 0.75,
                "updated_at": now_ms + 365 * 86400 * 1000,
            }
        )
        assert saved["updated_at"] <= now_ms + 6 * 60 * 1000
        assert abs(saved["scroll_ratio"] - 0.75) < 1e-6

        # 较旧时间戳不能回滚进度
        stale = await repo.upsert(
            {
                "album_id": "9001",
                "photo_id": "1",
                "page_index": 0,
                "scroll_ratio": 0.0,
                "updated_at": now_ms - 60_000,
            }
        )
        assert stale["photo_id"] == "10"
        assert stale["page_index"] == 5

        # 未传 scroll_ratio 时保留已有值
        updated = await repo.upsert(
            {
                "album_id": "9001",
                "photo_id": "10",
                "page_index": 6,
                "scroll_ratio": None,
                "updated_at": now_ms + 2_000,
            }
        )
        assert updated["page_index"] == 6
        assert abs(updated["scroll_ratio"] - 0.75) < 1e-6

    asyncio.run(_run())


def test_backup_restore_validation_lww_and_tracked_tombstone(tmp_path: Path):
    config_manager.configure_data_dir(tmp_path / "data")
    now_ms = int(time.time() * 1000)

    with TestClient(main_mod.app) as client:
        # 1. 非法字段类型直接返回 422 且不留半恢复数据
        r_bad = client.post(
            "/api/v2/sync/restore",
            json={
                "history": [
                    {"album_id": "111", "photo_id": "111", "page_index": 2, "updated_at": now_ms},
                    {"album_id": "222", "photo_id": "222", "page_index": "not-an-int", "updated_at": now_ms},
                ]
            },
        )
        assert r_bad.status_code == 422
        assert client.get("/api/v2/sync/history").json()["data"] == []

        # 2. 追漫与书单恢复遵守 LWW，且墓碑不覆盖元数据
        r_tr = client.post(
            "/api/v2/sync/tracked",
            json={
                "album_id": "5001",
                "title": "Comic 5001",
                "cover_url": "/api/v2/media/cover/5001",
                "known_chapter_count": 25,
                "latest_photo_id": "5025",
                "has_update": True,
                "updated_at": now_ms,
            },
        )
        assert r_tr.status_code == 200

        r_sh = client.post(
            "/api/v2/sync/shelves",
            json={"shelf_id": "sh_1", "name": "新书单名", "description": "desc"},
        )
        assert r_sh.status_code == 200

        # 旧备份不得回退追漫与书单
        r_old_restore = client.post(
            "/api/v2/sync/restore",
            json={
                "tracked": [
                    {
                        "album_id": "5001",
                        "title": "Old",
                        "known_chapter_count": 3,
                        "has_update": False,
                        "updated_at": now_ms - 10_000,
                    }
                ],
                "shelves": [
                    {
                        "shelf_id": "sh_1",
                        "name": "旧书单名",
                        "updated_at": now_ms - 10_000,
                        "items": [],
                    }
                ],
            },
        )
        assert r_old_restore.status_code == 200
        tracked_now = client.get("/api/v2/sync/tracked").json()["data"]
        assert tracked_now[0]["known_chapter_count"] == 25
        assert tracked_now[0]["has_update"] == 1
        shelves_now = client.get("/api/v2/sync/shelves").json()["data"]
        assert shelves_now[0]["name"] == "新书单名"

        # 导出包含偏好时间戳
        backup = client.get("/api/v2/sync/backup").json()["data"]
        assert "blocked_tags_updated_at" in backup
        assert "local_favorite_tags_updated_at" in backup

    # 直接测 TrackedRepository 墓碑保留元数据
    async def _run_tomb():
        repo = TrackedRepository()
        await repo.upsert_tracked(
            {
                "album_id": "5001",
                "deleted": True,
                "updated_at": now_ms + 5_000,
            },
            lww=True,
        )
        all_rows = await repo.list_tracked(include_deleted=True)
        row = next(r for r in all_rows if r["album_id"] == "5001")
        assert row["deleted"] == 1
        assert row["known_chapter_count"] == 25
        assert row["has_update"] == 1
        assert row["latest_photo_id"] == "5025"

    asyncio.run(_run_tomb())


def test_corrupt_tags_json_and_download_terminal_guard(tmp_path: Path):
    config_manager.configure_data_dir(tmp_path / "data")

    async def _run():
        await db.init()
        async with db.connect() as conn:
            await conn.execute(
                """
                INSERT INTO local_library (album_id, title, path, tags_json, scanned_at)
                VALUES ('lib_bad', 'Broken Tags', '/tmp/x', '{not-json', 1)
                """
            )
            await conn.execute(
                """
                INSERT INTO local_shelves (shelf_id, name, created_at, updated_at, deleted)
                VALUES ('s1', 'Shelf', 1, 1, 0)
                """
            )
            await conn.execute(
                """
                INSERT INTO local_shelf_items (shelf_id, album_id, tags_json, added_at, updated_at, deleted)
                VALUES ('s1', 'a1', 'corrupt', 1, 1, 0)
                """
            )
            await conn.commit()

        lib_items = await LibraryRepository().list_items()
        assert lib_items[0]["tags"] == []
        shelf_items = await ShelfRepository().list_shelf_items("s1")
        assert shelf_items[0]["tags"] == []

        dl_repo = DownloadRepository()
        await dl_repo.upsert_task(
            {
                "task_id": "t1",
                "album_id": "100",
                "status": "cancelled",
                "progress": 20,
                "created_at": 100.0,
                "updated_at": 200.0,
            }
        )
        # 迟到的旧 running 快照不得覆盖 cancelled
        await dl_repo.upsert_task(
            {
                "task_id": "t1",
                "album_id": "100",
                "status": "running",
                "progress": 50,
                "created_at": 100.0,
                "updated_at": 150.0,
            }
        )
        task = await dl_repo.get_task("t1")
        assert task["status"] == "cancelled"
        assert task["progress"] == 20

    asyncio.run(_run())


def test_album_meta_cache_empty_ttl_and_no_bump(tmp_path: Path):
    config_manager.configure_data_dir(tmp_path / "data")
    repo = AlbumMetaCacheRepository()
    repo.upsert_many_sync([{"album_id": "3001", "tags": [], "authors": [], "category": ""}])
    repo.upsert_many_sync([{"album_id": "3002", "tags": ["純愛"], "authors": ["A"], "category": "同人"}])

    old_ms = int((time.time() - 7200) * 1000)
    with sqlite3.connect(str(config_manager.db_path)) as conn:
        conn.execute("UPDATE album_meta_cache SET updated_at = ?", (old_ms,))
        conn.commit()

    # 空标签行超过 1 小时应过期，有效标签行仍命中
    hits = repo.get_many_sync(["3001", "3002"])
    assert "3001" not in hits
    assert "3002" in hits

    # 用空字段覆盖 3002 时不应刷新其 updated_at
    repo.upsert_many_sync([{"album_id": "3002", "tags": [], "authors": [], "category": ""}])
    hits_after = repo.get_many_sync(["3002"])
    assert hits_after["3002"]["updated_at"] == old_ms
    assert hits_after["3002"]["tags"] == ["純愛"]


def test_async_singleflight_waiter_retries_on_leader_cancel():
    sf = proxy_mod._AsyncSingleflight()
    calls = {"n": 0}
    started = asyncio.Event()

    async def work():
        calls["n"] += 1
        attempt = calls["n"]
        if attempt == 1:
            started.set()
            await asyncio.sleep(5)
        return f"ok-{attempt}"

    async def _run():
        t1 = asyncio.create_task(sf.run("k1", work))
        await started.wait()
        t2 = asyncio.create_task(sf.run("k1", work))
        await asyncio.sleep(0.02)
        t1.cancel()
        with pytest.raises(asyncio.CancelledError):
            await t1
        res2 = await t2
        assert res2 == "ok-2"

    asyncio.run(_run())


def test_scan_dir_sync_tolerates_oserror(tmp_path: Path):
    base = tmp_path / "downloads"
    comic_dir = base / "123456_ok"
    comic_dir.mkdir(parents=True)
    (comic_dir / "00001.jpg").write_bytes(b"img")
    items = _scan_dir_sync(base)
    assert len(items) == 1
    assert items[0]["album_id"] == "123456"


def test_pin_401_header_distinguishes_jm_auth_and_normalizes_orphan_pin(tmp_path: Path):
    import json

    config_manager.configure_data_dir(tmp_path / "data")
    jm_adapter.logout()

    # 1. 历史遗留的 pin_enabled=True + 空 pin_hash 在加载时自动归一化为 False
    cfg_path = config_manager.server_config_path
    raw = json.loads(cfg_path.read_text(encoding="utf-8")) if cfg_path.exists() else {}
    raw["pin_enabled"] = True
    raw["pin_hash"] = ""
    cfg_path.write_text(json.dumps(raw), encoding="utf-8")
    config_manager._settings = None
    normalized = config_manager.get_settings()
    assert normalized.pin_enabled is False

    with TestClient(main_mod.app) as client:
        net_info = client.get("/api/v2/system/network-info").json()["data"]
        assert net_info["pin_enabled"] is False

        # 2. 开启真实 PIN 后，未带 PIN token 的 401 必带 X-Pin-Required: 1
        r_set = client.post("/api/v2/system/pin", json={"enabled": True, "pin": "1234"})
        assert r_set.status_code == 200
        pin_token = r_set.json()["data"]["token"]

        r_no_pin = client.get("/api/v2/system/settings")
        assert r_no_pin.status_code == 401
        assert r_no_pin.headers.get("X-Pin-Required") == "1"

        # 3. 带有效 PIN token 但未登录 JM 账号返回 401 时，绝不带 X-Pin-Required 头
        r_jm_401 = client.get(
            "/api/v2/user/favorites",
            headers={"X-Panel-Token": pin_token},
        )
        assert r_jm_401.status_code == 401
        assert r_jm_401.headers.get("X-Pin-Required") is None


def test_ssrf_unresolved_domain_blocked_without_proxy_and_allowed_for_known_cdn(tmp_path: Path, monkeypatch):
    import socket
    from jmcomic.jm_option import JmModuleConfig

    config_manager.configure_data_dir(tmp_path / "data")
    monkeypatch.setattr(
        proxy_mod.socket,
        "getaddrinfo",
        lambda host, port: (_ for _ in ()).throw(socket.gaierror("NXDOMAIN")),
    )
    monkeypatch.setattr(JmModuleConfig, "DOMAIN_IMAGE_LIST", ["cdn-msp.jmapiproxy.cc"])

    # 未开代理时，任意未知未解析域名必须被拒绝
    with pytest.raises(ValueError, match="无法解析"):
        proxy_mod._normalize_and_validate_image_url("https://attacker.example.com/media/photos/1/00001.jpg")

    # 已知 JM 白名单图床域名容忍本地解析失败
    assert (
        proxy_mod._normalize_and_validate_image_url("https://cdn-msp.jmapiproxy.cc/media/photos/1/00001.jpg")
        == "https://cdn-msp.jmapiproxy.cc/media/photos/1/00001.jpg"
    )


def test_async_singleflight_waiter_self_cancel_is_not_swallowed():
    sf = proxy_mod._AsyncSingleflight()
    calls = {"n": 0}
    started = asyncio.Event()

    async def work():
        calls["n"] += 1
        started.set()
        await asyncio.sleep(5)
        return "done"

    async def _run():
        t1 = asyncio.create_task(sf.run("k_cancel_both", work))
        await started.wait()
        t2 = asyncio.create_task(sf.run("k_cancel_both", work))
        await asyncio.sleep(0.02)
        t1.cancel()
        t2.cancel()
        with pytest.raises(asyncio.CancelledError):
            await t1
        with pytest.raises(asyncio.CancelledError):
            await t2
        # 绝不能因吞掉取消信号而重新发起第 2 次请求
        assert calls["n"] == 1

    asyncio.run(_run())


def test_login_generation_guard_and_refresh_waiter_failure_result(tmp_path: Path, monkeypatch):
    from app.core.security import encrypt_secret

    config_manager.configure_data_dir(tmp_path / "data")
    adapter = JMProtocolAdapter()

    # 1. login 在途期间触发 logout，迟到的 login 不得覆盖为已登录
    login_started = threading.Event()
    release_login = threading.Event()

    class SlowLoginClient:
        def login(self, username, password):
            login_started.set()
            release_login.wait(timeout=2.0)
            return SimpleNamespace(res_data={"username": username, "uid": "1"})

    monkeypatch.setattr(adapter, "_build_option", lambda impl="api", cookies=None: SimpleNamespace(new_jm_client=lambda: SlowLoginClient()))

    err_box = []

    def do_login():
        try:
            adapter.login("alice", "secret", impl="api")
        except Exception as exc:
            err_box.append(exc)

    th = threading.Thread(target=do_login)
    th.start()
    assert login_started.wait(timeout=2.0)
    adapter.logout()
    release_login.set()
    th.join(timeout=2.0)
    assert err_box and "变更" in str(err_box[0])
    assert adapter._user_client is None

    # 2. refresh_session leader 失败时，等待者即便旧 _user_client 非 None 也必须返回 False
    adapter._user_client = object()
    adapter._username = "alice"
    adapter._password_enc = encrypt_secret("secret")
    adapter._user_impl = "api"
    fail_started = threading.Event()
    release_fail = threading.Event()

    class FailingRefreshClient:
        def login(self, username, password):
            fail_started.set()
            release_fail.wait(timeout=2.0)
            raise RuntimeError("upstream 403")

    monkeypatch.setattr(adapter, "_build_option", lambda impl="api", cookies=None: SimpleNamespace(new_jm_client=lambda: FailingRefreshClient()))

    results = []
    t_leader = threading.Thread(target=lambda: results.append(("leader", adapter.refresh_session())))
    t_leader.start()
    assert fail_started.wait(timeout=2.0)
    t_waiter = threading.Thread(target=lambda: results.append(("waiter", adapter.refresh_session())))
    t_waiter.start()
    time.sleep(0.05)
    release_fail.set()
    t_leader.join(timeout=2.0)
    t_waiter.join(timeout=2.0)
    assert dict(results) == {"leader": False, "waiter": False}


def test_folder_result_validation_domain_host_and_shelf_tombstone_protection(tmp_path: Path):
    config_manager.configure_data_dir(tmp_path / "data")

    # 1. _extract_and_check_folder_result 严格拦截非 dict、status=0、空 dict
    with pytest.raises(RuntimeError):
        JMProtocolAdapter._extract_and_check_folder_result(SimpleNamespace(res_data=None), "fail")
    with pytest.raises(RuntimeError):
        JMProtocolAdapter._extract_and_check_folder_result(SimpleNamespace(res_data={"status": 0, "msg": "bad"}), "fail")
    with pytest.raises(RuntimeError):
        JMProtocolAdapter._extract_and_check_folder_result(SimpleNamespace(res_data={}), "fail")
    assert JMProtocolAdapter._extract_and_check_folder_result(SimpleNamespace(res_data={"type": "add"}), "fail") == {"type": "add"}

    # 2. _validate_domain_host 拒绝连续点号、首尾横线与 IPv6
    for bad in ("cdn..example.com", "a-.example.com", "-a.example.com", "2001:4860:4860::8888"):
        with pytest.raises(ValueError):
            JMProtocolAdapter._validate_domain_host(bad)

    # 3. merge_shelves 墓碑保留原有书单与条目元数据
    now_ms = int(time.time() * 1000)

    async def _run():
        await db.init()
        repo = ShelfRepository()
        await repo.merge_shelves(
            [{"shelf_id": "s_tomb", "name": "原书单名", "description": "原描述", "updated_at": now_ms - 1000, "deleted": False}],
            [
                {
                    "shelf_id": "s_tomb",
                    "album_id": "999",
                    "title": "原标题",
                    "author": "原作者",
                    "cover_url": "/api/v2/media/cover/999",
                    "tags": ["纯爱"],
                    "updated_at": now_ms - 1000,
                    "deleted": False,
                }
            ],
        )
        await repo.merge_shelves(
            [{"shelf_id": "s_tomb", "name": "", "description": "", "updated_at": now_ms, "deleted": True}],
            [{"shelf_id": "s_tomb", "album_id": "999", "title": "", "author": "", "tags": [], "updated_at": now_ms, "deleted": True}],
        )
        backup = await repo.list_all_shelves_for_backup()
        sh = next(s for s in backup if s["shelf_id"] == "s_tomb")
        assert sh["deleted"] == 1
        assert sh["name"] == "原书单名"
        assert sh["description"] == "原描述"
        it = next(i for i in sh["items"] if i["album_id"] == "999")
        assert it["deleted"] == 1
        assert it["title"] == "原标题"
        assert it["author"] == "原作者"
        assert it["tags"] == ["纯爱"]

    asyncio.run(_run())


def test_restore_huge_int_returns_422_and_library_inspect_tolerates_missing_dir(tmp_path: Path):
    from app.services.library_service import _inspect_archive_dir_chapters, _inspect_pdf_dir_files

    config_manager.configure_data_dir(tmp_path / "data")
    missing = tmp_path / "does_not_exist"
    assert _inspect_archive_dir_chapters(missing) == []
    assert _inspect_pdf_dir_files(missing) == []

    with TestClient(main_mod.app) as client:
        r = client.post(
            "/api/v2/sync/restore",
            json={
                "bookmarks": [
                    {"album_id": "1", "photo_id": "1", "page_index": 10**30},
                ]
            },
        )
        assert r.status_code == 422

        r_pref = client.put(
            "/api/v2/sync/preferences",
            json={"blocked_tags": ["a"], "blocked_tags_updated_at": 10**30},
        )
        assert r_pref.status_code == 422

        for endpoint in (
            "/api/v2/sync/history/merge",
            "/api/v2/sync/bookmarks/merge",
            "/api/v2/sync/tracked/merge",
        ):
            r_merge = client.post(endpoint, json={"items": [], "since_ms": 10**30})
            assert r_merge.status_code == 422, endpoint


def test_fetch_raw_page_sync_blocks_unresolved_unknown_domain_without_request(tmp_path: Path, monkeypatch):
    import socket
    from jmcomic.jm_option import JmModuleConfig

    config_manager.configure_data_dir(tmp_path / "data")
    called = []

    class RecordingClient:
        def get_jm_image(self, url: str):
            called.append(url)
            raise AssertionError("不得对未解析的未知域名发起网络请求")

    monkeypatch.setattr(
        proxy_mod.socket,
        "getaddrinfo",
        lambda host, port: (_ for _ in ()).throw(socket.gaierror("NXDOMAIN")),
    )
    monkeypatch.setattr(JmModuleConfig, "DOMAIN_IMAGE_LIST", [])
    monkeypatch.setattr(jm_adapter, "get_client", lambda *args, **kwargs: RecordingClient())

    with pytest.raises(ValueError, match="无法解析"):
        proxy_mod._fetch_raw_page_sync(
            "https://attacker.example.com/media/photos/12345/00001.jpg",
            "220980",
        )
    assert called == []


def test_api_login_skips_auth_broken_domain_and_pins_verified_session_domain(tmp_path: Path, monkeypatch):
    import json

    config_manager.configure_data_dir(tmp_path / "data")
    adapter = JMProtocolAdapter()

    login_attempts = []
    fav_attempts = []

    class FakeApiClient:
        def __init__(self, initial_domains=None, cookies=None):
            self.domain_list = list(initial_domains or ["broken.example", "healthy.example", "backup.example"])
            self.retry_times = 5
            self._meta = {"cookies": dict(cookies or {})}
            self._domain_fail_count = {"healthy.example": 2}

        def __getitem__(self, key):
            return self._meta[key]

        def __setitem__(self, key, value):
            self._meta[key] = value

        def login(self, username, password):
            dom = self.domain_list[0]
            login_attempts.append(dom)
            if password == "wrong":
                raise RuntimeError("帳號或密碼錯誤")
            self._meta["cookies"] = {"AVS": f"avs-{dom}", "__cflb": f"lb-{dom}"}
            return SimpleNamespace(res_data={"username": username, "uid": "42"})

        def req_api(self, path, params=None, require_success=True, **kwargs):
            dom = self.domain_list[0]
            fav_attempts.append((dom, path, dict(self._meta["cookies"])))
            if dom == "broken.example":
                return SimpleNamespace(http_code=403, text="", model_data=None)
            return SimpleNamespace(
                http_code=200,
                text='{"code":200,"data":"ok"}',
                model_data={"code": 200},
            )

    monkeypatch.setattr(
        adapter,
        "_build_option",
        lambda impl="api", cookies=None: SimpleNamespace(
            new_jm_client=lambda: FakeApiClient(cookies=cookies)
        ),
    )

    status = adapter.login("alice", "secret", impl="api")
    assert status["is_logged_in"] is True
    assert login_attempts == ["broken.example", "healthy.example"]
    assert [a[0] for a in fav_attempts] == ["broken.example", "healthy.example"]
    assert adapter._session_domain == "healthy.example"
    assert adapter._user_client.domain_list[0] == "healthy.example"
    assert adapter._user_client.retry_times == 5
    assert "healthy.example" not in adapter._user_client._domain_fail_count
    assert adapter._user_client["cookies"]["AVS"] == "avs-healthy.example"

    saved = json.loads(config_manager.session_path.read_text(encoding="utf-8"))
    assert saved["session_domain"] == "healthy.example"

    # 重建适配器后应从 session.json 恢复并置顶 session_domain
    restored = JMProtocolAdapter()
    monkeypatch.setattr(
        restored,
        "_build_option",
        lambda impl="api", cookies=None: SimpleNamespace(
            new_jm_client=lambda: FakeApiClient(cookies=cookies)
        ),
    )
    restored._restore_session()
    assert restored._session_domain == "healthy.example"
    assert restored._user_client.domain_list[0] == "healthy.example"

    # 密码错误必须在首个节点立即失败，不得遍历剩余节点
    login_attempts.clear()
    fav_attempts.clear()
    with pytest.raises(RuntimeError, match="帳號或密碼錯誤"):
        adapter.login("alice", "wrong", impl="api")
    assert login_attempts == ["broken.example"]
    assert fav_attempts == []
