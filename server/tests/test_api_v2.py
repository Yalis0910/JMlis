import importlib
import os
import zipfile
from io import BytesIO
from pathlib import Path

from fastapi.testclient import TestClient
from PIL import Image


def _make_png_bytes(color=(10, 120, 220)) -> bytes:
    img = Image.new("RGB", (32, 32), color=color)
    buf = BytesIO()
    img.save(buf, format="PNG")
    return buf.getvalue()


def test_api_v2_end_to_end(tmp_path: Path, monkeypatch):
    from app.core.config import config_manager
    from app.services.jm_adapter import jm_adapter
    import app.main as main_mod

    config_manager.configure_data_dir(tmp_path / "data")

    # 在下载目录造一本文件夹漫画与一本 ZIP 漫画
    dl_dir = Path(config_manager.get_settings().download_dir)
    folder_comic = dl_dir / "[Test] Demo Comic 123456"
    (folder_comic / "01_第一话").mkdir(parents=True, exist_ok=True)
    (folder_comic / "01_第一话" / "001.png").write_bytes(_make_png_bytes((255, 0, 0)))
    (folder_comic / "01_第一话" / "002.png").write_bytes(_make_png_bytes((0, 255, 0)))

    zip_path = dl_dir / "Archive_654321.zip"
    with zipfile.ZipFile(zip_path, "w") as zf:
        zf.writestr("001.png", _make_png_bytes((0, 0, 255)))

    monkeypatch.setattr(
        jm_adapter,
        "get_promote",
        lambda page=1: {
            "sections": [
                {
                    "id": "1",
                    "title": "本周精选",
                    "slug": "weekly",
                    "type": "album",
                    "albums": [
                        {
                            "album_id": "123456",
                            "title": "Demo Title",
                            "author": "Tester",
                            "tags": ["全彩"],
                            "category": "同人",
                            "cover_url": "/api/v2/media/cover/123456",
                        }
                    ],
                }
            ]
        },
    )
    monkeypatch.setattr(
        jm_adapter,
        "get_comments",
        lambda album_id, page=1: {
            "comments": [
                {
                    "cid": "99",
                    "username": "reader",
                    "level": 3,
                    "level_name": "绅士",
                    "content": "画风很棒",
                    "likes": "12",
                    "addtime": "2026-01-01",
                    "spoiler": False,
                    "replies": [],
                }
            ],
            "total": 1,
            "page": page,
        },
    )

    with TestClient(main_mod.app) as client:
        # 1. 健康检查
        r = client.get("/api/v2/system/health")
        assert r.status_code == 200
        assert r.json()["data"]["status"] == "ok"

        # 2. 发现页与评论接口
        r_promote = client.get("/api/v2/discovery/promote")
        assert r_promote.status_code == 200
        assert r_promote.json()["data"]["sections"][0]["albums"][0]["album_id"] == "123456"

        r_comments = client.get("/api/v2/album/123456/comments")
        assert r_comments.status_code == 200
        assert r_comments.json()["data"]["comments"][0]["content"] == "画风很棒"

        # 3. 本地书库扫描与阅读
        r_lib = client.get("/api/v2/library")
        assert r_lib.status_code == 200
        ids = {item["album_id"] for item in r_lib.json()["data"]}
        assert "123456" in ids and "654321" in ids

        r_detail = client.get("/api/v2/library/123456")
        assert r_detail.status_code == 200
        assert r_detail.json()["data"]["chapters"][0]["page_count"] == 2

        r_page = client.get("/api/v2/library/123456/page/1/0")
        assert r_page.status_code == 200
        assert r_page.headers["content-type"].startswith("image/png")

        r_zip_page = client.get("/api/v2/library/654321/page/1/0")
        assert r_zip_page.status_code == 200

        # 4. 跨端阅读进度同步 (LWW)
        r_sync = client.post(
            "/api/v2/sync/history/merge",
            json={
                "since_ms": 0,
                "items": [
                    {
                        "album_id": "123456",
                        "photo_id": "123456",
                        "title": "Demo",
                        "page_index": 5,
                        "total_pages": 20,
                        "updated_at": 2000,
                    }
                ],
            },
        )
        assert r_sync.status_code == 200
        assert r_sync.json()["data"]["items"][0]["page_index"] == 5

        # 用旧时间戳覆盖应该被忽略，保留较新的 page_index=5
        r_sync_old = client.post(
            "/api/v2/sync/history/merge",
            json={
                "since_ms": 0,
                "items": [
                    {
                        "album_id": "123456",
                        "photo_id": "123456",
                        "title": "Demo",
                        "page_index": 1,
                        "total_pages": 20,
                        "updated_at": 1000,
                    }
                ],
            },
        )
        assert r_sync_old.status_code == 200
        assert r_sync_old.json()["data"]["items"][0]["page_index"] == 5

        # 5. 开启 PIN 锁保护验证（含媒体接口与系统配置接口）
        r_pin = client.post("/api/v2/system/pin", json={"enabled": True, "pin": "1234"})
        assert r_pin.status_code == 200
        assert client.get("/api/v2/library").status_code == 401
        assert client.get("/api/v2/media/cover/123456").status_code == 401
        assert client.get("/api/v2/system/settings").status_code == 401

        r_unlock = client.post("/api/v2/system/unlock", json={"pin": "1234"})
        assert r_unlock.status_code == 200
        token = r_unlock.json()["data"]["token"]
        assert client.get("/api/v2/library", headers={"X-Panel-Token": token}).status_code == 200
        assert client.get("/api/v2/system/settings", headers={"X-Panel-Token": token}).status_code == 200
        assert client.get(f"/api/v2/library/123456/cover?token={token}").status_code == 200

        # 6. 书签 LWW 同步与本地书单 CRUD
        r_bm = client.post(
            "/api/v2/sync/bookmarks/merge",
            headers={"X-Panel-Token": token},
            json={
                "since_ms": 0,
                "items": [
                    {
                        "album_id": "123456",
                        "photo_id": "1",
                        "source": "local",
                        "title": "Demo Comic",
                        "page_index": 3,
                        "updated_at": 5000,
                    }
                ],
            },
        )
        assert r_bm.status_code == 200
        bm_items = r_bm.json()["data"]["items"]
        assert len(bm_items) == 1 and bm_items[0]["page_index"] == 3 and bm_items[0]["source"] == "local"

        r_shelf = client.post(
            "/api/v2/sync/shelves",
            headers={"X-Panel-Token": token},
            json={"name": "精选待看"},
        )
        assert r_shelf.status_code == 200
        shelf_id = r_shelf.json()["data"]["shelf_id"]

        r_add_item = client.post(
            f"/api/v2/sync/shelves/{shelf_id}/items",
            headers={"X-Panel-Token": token},
            json={"album_id": "123456", "title": "Demo Comic", "author": "Tester"},
        )
        assert r_add_item.status_code == 200

        r_by_album = client.get("/api/v2/sync/shelves/by-album/123456", headers={"X-Panel-Token": token})
        assert shelf_id in r_by_album.json()["data"]

        # 7. 本地书库打包导出
        r_export = client.get("/api/v2/library/123456/export", headers={"X-Panel-Token": token})
        assert r_export.status_code == 200
        assert r_export.headers["content-type"] == "application/zip"


def test_clean_html_text_strips_tags_and_entities():
    from app.services.jm_adapter import clean_html_text

    raw = "<div style='flex-direction:row;flex-wrap:wrap;'>畫風很棒<br/>第二行&nbsp;&amp;&nbsp;&#39;測試&#39;</div>"
    assert clean_html_text(raw) == "畫風很棒\n第二行 & '測試'"
    assert clean_html_text("<p>第一段</p><p>第二段</p>") == "第一段\n第二段"
    assert clean_html_text(None) == ""


def test_week_categories_fallback_labels(monkeypatch):
    from types import SimpleNamespace
    from app.services.jm_adapter import jm_adapter

    fake_resp = SimpleNamespace(
        res_data={
            "categories": [
                {"id": "267", "title": "", "time": "2026第266期11.20 - 11.13"},
                {"id": "56", "title": "精选专题", "time": "2022第55期"},
            ],
            "type": [
                {"id": "manga", "title": "日漫"},
                {"id": "hanman", "title": ""},
            ],
        }
    )
    fake_client = SimpleNamespace(req_api=lambda *a, **kw: fake_resp)
    monkeypatch.setattr(jm_adapter, "get_api_client", lambda prefer_auth=True: fake_client)

    res = jm_adapter.get_week_categories()
    assert res["categories"][0]["title"] == "2026第266期11.20 - 11.13"
    assert res["categories"][1]["title"] == "2022第55期 · 精选专题"
    assert res["types"][1]["title"] == "韩漫"


def test_extended_discovery_and_daily_apis(tmp_path: Path, monkeypatch):
    from types import SimpleNamespace
    from fastapi.testclient import TestClient
    from app.core.config import config_manager
    from app.services.jm_adapter import jm_adapter
    import app.main as main_mod

    config_manager.configure_data_dir(tmp_path / "data")

    calls = []

    class FakePage:
        content = [("555", {"name": "Rank Item", "author": ["A"], "tags": ["全彩"]})]
        total = 1
        page_count = 1
        page_size = 20

    class FakeClient:
        def categories_filter(self, page, time, category, order_by, sub_category=None):
            calls.append(("filter", page, time, category, order_by, sub_category))
            return FakePage()

        def forum_pagination(self, page=1):
            comment = SimpleNamespace(
                comment_id="88",
                album_id="555",
                username="tester",
                nickname="tester",
                content="<div>好看<br/>推荐</div>",
                likes=5,
                created_at="2026-11-20",
                is_spoiler=False,
                replies=[],
                raw_data={"AID": "555", "expinfo": {"level": 2, "level_name": "骑士"}},
            )
            return SimpleNamespace(content=[comment], total=1, page_count=1)

        def get_daily(self):
            return SimpleNamespace(
                res_data={
                    "daily_id": 72,
                    "event_name": "11月签到",
                    "currentProgress": "25%",
                    "three_days_coin": "150",
                    "three_days_exp": "150",
                    "seven_days_coin": "350",
                    "seven_days_exp": "350",
                    "record": [
                        [{"date": "01", "signed": True, "bonus": False}, {"date": "02", "signed": None, "bonus": True}]
                    ],
                }
            )

    fake_api = SimpleNamespace(
        req_api=lambda path, **kw: SimpleNamespace(
            res_data={
                "categories": [
                    {"id": "0", "name": "全部", "slug": ""},
                    {"id": "7", "name": "Cosplay", "slug": "another_cosplay", "type": "search"},
                    {"id": "8", "name": "3D", "slug": "3D", "type": "search"},
                ],
                "blocks": [{"title": "热门", "content": ["全彩", "无修正"]}],
            }
        )
    )
    fake_client = FakeClient()
    html_calls = []

    class FakeHtmlClient(FakeClient):
        def categories_filter(self, page, time, category, order_by, sub_category=None):
            html_calls.append((page, time, category, order_by, sub_category))
            return FakePage()

    monkeypatch.setattr(jm_adapter, "get_client", lambda impl=None, prefer_auth=True: fake_client)
    monkeypatch.setattr(jm_adapter, "get_html_client", lambda prefer_auth=True: FakeHtmlClient())
    monkeypatch.setattr(jm_adapter, "get_api_client", lambda prefer_auth=True: fake_api)
    monkeypatch.setattr(jm_adapter, "_require_auth_client", lambda: fake_client)

    with TestClient(main_mod.app) as client:
        r_all = client.get("/api/v2/discovery/ranking/all?category=english_site")
        assert r_all.status_code == 200
        assert calls[-1] == ("filter", 1, "a", "english_site", "mv", None)

        r_likes = client.get("/api/v2/discovery/ranking/likes")
        assert r_likes.status_code == 200
        assert calls[-1] == ("filter", 1, "a", "0", "tf", None)

        r_tr = client.get("/api/v2/discovery/filter?order_by=tr&category=doujin&sub_category=CG")
        assert r_tr.status_code == 200
        assert html_calls[-1] == (1, "a", "doujin", "tr", "CG")

        r_cats = client.get("/api/v2/discovery/categories")
        assert r_cats.status_code == 200
        cats_data = r_cats.json()["data"]
        assert "doujin" in cats_data["sub_categories"]
        assert all(c.get("type") != "search" for c in cats_data["categories"])

        r_3d = client.get("/api/v2/discovery/ranking/all?category=3D")
        assert r_3d.status_code == 200
        assert html_calls[-1] == (1, "a", "another", "mv", "3d")

        r_forum = client.get("/api/v2/discovery/forum?page=1")
        assert r_forum.status_code == 200
        assert r_forum.json()["data"]["comments"][0]["album_id"] == "555"
        assert r_forum.json()["data"]["comments"][0]["content"] == "好看\n推荐"

        r_daily = client.get("/api/v2/user/daily")
        assert r_daily.status_code == 200
        daily_data = r_daily.json()["data"]
        assert daily_data["event_name"] == "11月签到"
        assert len(daily_data["days"]) == 2
        assert daily_data["days"][0]["signed"] is True
        assert daily_data["days"][1]["bonus"] is True


def test_virtual_pagination_splits_80_into_40_and_caches(monkeypatch):
    from app.core.config import config_manager
    from app.services.jm_adapter import jm_adapter

    settings = config_manager.get_settings()
    monkeypatch.setattr(settings, "client_impl", "api")
    jm_adapter._paged_cache.clear()

    upstream_calls = []

    class Fake80Page:
        def __init__(self, up_page: int):
            start = (up_page - 1) * 80 + 1
            self.content = [
                (str(i), {"name": f"Comic {i}", "author": ["Auth"], "tags": []})
                for i in range(start, start + 80)
            ]
            self.total = 160
            self.page_count = 2
            self.page_size = 80

    class FakeApiClient:
        def search_site(self, search_query, page=1, order_by="mr", time="a", category="0", sub_category=None):
            upstream_calls.append(page)
            return Fake80Page(page)

    monkeypatch.setattr(jm_adapter, "get_client", lambda impl=None, prefer_auth=True: FakeApiClient())

    p1 = jm_adapter.search("demo_query", page=1, page_size=40)
    p2 = jm_adapter.search("demo_query", page=2, page_size=40)
    p3 = jm_adapter.search("demo_query", page=3, page_size=40)

    assert len(p1["albums"]) == 40
    assert p1["albums"][0]["album_id"] == "1"
    assert p1["page_size"] == 40
    assert p1["page_count"] == 4

    assert len(p2["albums"]) == 40
    assert p2["albums"][0]["album_id"] == "41"

    assert len(p3["albums"]) == 40
    assert p3["albums"][0]["album_id"] == "81"
    assert upstream_calls == [1, 2]


def test_library_deep_scan_multi_zip_and_pdf(tmp_path: Path):
    import json
    from app.services.library_service import _scan_dir_sync, _inspect_zip_chapters

    # 作者归档父目录 -> 漫画目录 -> 章节目录 + .jmlis-meta.json
    nested_album = tmp_path / "AuthorA" / "My Manga 778899"
    (nested_album / "第1话").mkdir(parents=True)
    (nested_album / "第1话" / "001.png").write_bytes(_make_png_bytes())
    (nested_album / ".jmlis-meta.json").write_text(
        json.dumps({"album_id": "778899", "title": "My Manga", "author": "AuthorA", "tags": ["汉化"]}),
        encoding="utf-8",
    )

    # 多章节 ZIP
    multi_zip = tmp_path / "Multi_889900.zip"
    with zipfile.ZipFile(multi_zip, "w") as zf:
        zf.writestr("01_序章/001.png", _make_png_bytes())
        zf.writestr("02_终章/001.png", _make_png_bytes())

    # PDF 文件
    (tmp_path / "Book_112233.pdf").write_bytes(b"%PDF-1.4\n")

    items = _scan_dir_sync(tmp_path)
    by_id = {it["album_id"]: it for it in items}
    assert "778899" in by_id
    assert by_id["778899"]["author"] == "AuthorA"
    assert by_id["778899"]["tags"] == ["汉化"]

    assert "889900" in by_id
    assert by_id["889900"]["chapter_count"] == 2
    assert len(_inspect_zip_chapters(multi_zip)) == 2

    assert "112233" in by_id
    assert by_id["112233"]["format"] == "pdf"


def test_download_queue_pending_cancel_and_retry(tmp_path: Path, monkeypatch):
    import asyncio
    from app.core.config import config_manager
    from app.db.database import db
    from app.services.download_service import DownloadManager

    config_manager.configure_data_dir(tmp_path / "data")
    config_manager.update_settings({"max_concurrent_downloads": 1})

    async def _run():
        await db.init()
        mgr = DownloadManager()
        mgr._loop = asyncio.get_running_loop()

        gate = __import__("threading").Event()

        def fake_worker(task_id, album_id, download_type, photo_id):
            gate.wait(timeout=2.0)
            with mgr._lock:
                t = mgr._tasks.get(task_id)
                if t and t["status"] != "cancelled":
                    t["status"] = "completed"
                    t["progress"] = 100

        monkeypatch.setattr(mgr, "_worker_run", fake_worker)

        t1 = await mgr.start_download("100001")
        t2 = await mgr.start_download("100002")

        await asyncio.sleep(0.05)
        listed = {t["task_id"]: t for t in await mgr.list_tasks()}
        assert listed[t1["task_id"]]["status"] == "running"
        assert listed[t2["task_id"]]["status"] == "pending"

        await mgr.cancel_task(t2["task_id"])
        assert (await mgr.get_task(t2["task_id"]))["status"] == "cancelled"

        gate.set()
        await asyncio.sleep(0.1)
        assert (await mgr.get_task(t1["task_id"]))["status"] == "completed"

        retried = await mgr.retry_task(t2["task_id"])
        assert retried["status"] in ("pending", "running", "completed")
        await asyncio.sleep(0.1)
        assert (await mgr.get_task(t2["task_id"]))["status"] == "completed"

    asyncio.run(_run())


def test_jm_adapter_favorite_401_retry(monkeypatch):
    from app.services.jm_adapter import JMProtocolAdapter

    adapter = JMProtocolAdapter.__new__(JMProtocolAdapter)
    adapter._lock = __import__("threading").RLock()
    adapter._anon_clients = {}
    adapter._user_impl = "api"
    adapter._username = "demo"
    adapter._password_enc = "enc"
    adapter._html_user_client = None

    calls = {"count": 0, "refreshed": 0}

    class FakeClient:
        def add_favorite_album(self, album_id, folder_id="0"):
            calls["count"] += 1
            if calls["count"] == 1:
                raise RuntimeError("HTTP 401 Unauthorized")

        def delete_favorite_album(self, album_id):
            calls["count"] += 1

    adapter._user_client = FakeClient()

    def fake_refresh():
        calls["refreshed"] += 1
        adapter._user_client = FakeClient()
        return True

    monkeypatch.setattr(adapter, "refresh_session", fake_refresh)

    adapter.add_favorite("1493425", "0")
    assert calls["refreshed"] == 1
    assert calls["count"] == 2

    adapter.remove_favorite("1493425")
    assert calls["count"] == 3


def test_jm_adapter_html_301_redirect_and_move_folder(monkeypatch):
    from types import SimpleNamespace
    from app.services.jm_adapter import JMProtocolAdapter
    from app.core.security import encrypt_secret

    adapter = JMProtocolAdapter.__new__(JMProtocolAdapter)
    adapter._lock = __import__("threading").RLock()
    adapter._anon_clients = {}
    adapter._user_impl = "html"
    adapter._username = "demo"
    adapter._password_enc = encrypt_secret("secret")
    adapter._html_user_client = None

    events = {"deleted": [], "added": [], "logged_in_domains": []}

    class FakeHtmlClient:
        def __init__(self):
            self.domain_list = ["old-redirect.example"]

        def get(self, path):
            assert path == "/"
            return SimpleNamespace(url="https://jmcomic-zzz.one/")

        def login(self, username, password):
            events["logged_in_domains"].append(self.domain_list[0])
            if self.domain_list[0] != "jmcomic-zzz.one":
                raise RuntimeError("登录失败，状态码为301")

        def add_favorite_album(self, album_id, folder_id="0"):
            if not events["deleted"]:
                raise RuntimeError("此圖片已經在您最喜愛的清單！")
            events["added"].append((album_id, folder_id, self.domain_list[0]))

        def delete_favorite_album(self, album_id):
            events["deleted"].append(album_id)

    client = FakeHtmlClient()
    adapter._user_client = client
    adapter._html_login_with_redirect(client, "demo", "secret")

    adapter.add_favorite("1493425", "1646553")

    assert events["logged_in_domains"] == ["jmcomic-zzz.one"]
    assert events["deleted"] == ["1493425"]
    assert events["added"] == [("1493425", "1646553", "jmcomic-zzz.one")]


def test_jm_adapter_api_favorite_with_fid_and_move():
    from types import SimpleNamespace
    from app.services.jm_adapter import JMProtocolAdapter

    adapter = JMProtocolAdapter.__new__(JMProtocolAdapter)
    adapter._lock = __import__("threading").RLock()
    adapter._anon_clients = {}
    adapter._user_impl = "api"
    adapter._username = "demo"
    adapter._password_enc = ""
    adapter._html_user_client = None

    sent_payloads = []
    responses = [
        {"status": "ok", "type": "remove", "msg": "已移除收藏"},
        {"status": "ok", "type": "add", "msg": "漫畫添加到您最喜愛的清單！"},
    ]

    class FakeApiClient:
        def req_api(self, path, get=True, data=None):
            assert path == "/favorite"
            assert get is False
            sent_payloads.append(dict(data or {}))
            res = responses.pop(0)
            return SimpleNamespace(res_data=res)

    adapter._user_client = FakeApiClient()
    adapter.add_favorite("1493425", "3865348")

    assert sent_payloads == [
        {"aid": "1493425", "fid": "3865348"},
        {"aid": "1493425", "fid": "3865348"},
    ]
