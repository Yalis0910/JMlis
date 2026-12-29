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
        pin_token = r_pin.json()["data"]["token"]
        assert pin_token
        assert client.get("/api/v2/library").status_code == 401
        assert client.get("/api/v2/media/cover/123456").status_code == 401
        assert client.get("/api/v2/system/settings").status_code == 401
        assert client.get("/api/v2/system/network-info", headers={"X-Panel-Token": pin_token}).status_code == 200
        assert (
            f"token={pin_token}"
            in client.get("/api/v2/system/network-info", headers={"X-Panel-Token": pin_token}).json()["data"]["pairing_uri"]
        )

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

        def search_site(self, search_query, page=1, order_by="mr", time="a", category="0", sub_category=None):
            calls.append(("search_site", search_query, page, time, category, order_by, sub_category))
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
                    {"id": "9", "name": "禁漫漢化組", "slug": "禁漫漢化組", "type": "search"},
                    {"id": "10", "name": "未知捷徑", "slug": "unknown_shortcut", "type": "search"},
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

        def search_site(self, search_query, page=1, order_by="mr", time="a", category="0", sub_category=None):
            html_calls.append(("search_site", search_query, page, time, category, order_by, sub_category))
            return FakePage()

    monkeypatch.setattr(jm_adapter, "get_client", lambda impl=None, prefer_auth=True: fake_client)
    monkeypatch.setattr(jm_adapter, "get_html_client", lambda prefer_auth=True: FakeHtmlClient())
    monkeypatch.setattr(jm_adapter, "get_api_client", lambda prefer_auth=True: fake_api)
    monkeypatch.setattr(jm_adapter, "_require_auth_client", lambda: fake_client)

    with TestClient(main_mod.app) as client:
        r_all = client.get("/api/v2/discovery/ranking/all?category=english_site")
        assert r_all.status_code == 200
        assert calls[-1] == ("filter", 1, "a", "meiman", "mv", None)

        r_cosplay = client.get("/api/v2/discovery/ranking/all?category=another_cosplay")
        assert r_cosplay.status_code == 200
        assert calls[-1] == ("filter", 1, "a", "another_cosplay", "mv", None)

        r_legacy_cosplay = client.get("/api/v2/discovery/ranking/likes?category=doujin_cosplay")
        assert r_legacy_cosplay.status_code == 200
        assert calls[-1] == ("filter", 1, "a", "another_cosplay", "tf", None)

        r_likes = client.get("/api/v2/discovery/ranking/likes")
        assert r_likes.status_code == 200
        assert calls[-1] == ("filter", 1, "a", "0", "tf", None)

        r_tr = client.get("/api/v2/discovery/filter?order_by=tr&category=doujin&sub_category=CG")
        assert r_tr.status_code == 200
        assert html_calls[-1] == (1, "a", "doujin", "tr", "CG")

        r_cosplay_html = client.get("/api/v2/discovery/filter?order_by=tr&category=another_cosplay")
        assert r_cosplay_html.status_code == 200
        assert html_calls[-1] == (1, "a", "another", "tr", "cosplay")

        r_cats = client.get("/api/v2/discovery/categories")
        assert r_cats.status_code == 200
        cats_data = r_cats.json()["data"]
        assert "doujin" in cats_data["sub_categories"]
        assert "meiman" in cats_data["sub_categories"]
        assert [c["slug"] for c in cats_data["categories"]] == ["", "another_cosplay", "3D", "禁漫漢化組"]

        r_3d = client.get("/api/v2/discovery/ranking/all?category=3D")
        assert r_3d.status_code == 200
        assert html_calls[-1] == (1, "a", "another", "mv", "3d")

        r_jm_team_rank = client.get("/api/v2/discovery/ranking/day?category=禁漫漢化組")
        assert r_jm_team_rank.status_code == 200
        assert calls[-1] == ("search_site", "禁漫漢化組", 1, "t", "0", "mv", None)

        r_jm_team_filter = client.get("/api/v2/discovery/filter?category=禁漫汉化组&order_by=tr&time=w")
        assert r_jm_team_filter.status_code == 200
        assert html_calls[-1] == ("search_site", "禁漫漢化組", 1, "w", "0", "tr", None)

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


def test_discovery_promote_list_and_latest_pagination(tmp_path: Path, monkeypatch):
    from types import SimpleNamespace
    from app.core.config import config_manager
    from app.services.jm_adapter import jm_adapter
    import app.main as main_mod

    config_manager.configure_data_dir(tmp_path / "data")

    sample_list = [
        {"id": str(100000 + i), "name": f"Series {i}", "author": "Auth", "category": {"title": "韩漫"}}
        for i in range(27)
    ]

    class FakePromoteClient:
        def req_api(self, path, params=None):
            if path == "/promote_list":
                assert params["id"] == "26"
                if params["page"] == 1:
                    return SimpleNamespace(res_data={"total": "130", "list": sample_list})
                if params["page"] == 4:
                    return SimpleNamespace(res_data={"total": "130", "list": sample_list[:22]})
                return SimpleNamespace(res_data={"total": "130", "list": []})
            if path == "/latest":
                return SimpleNamespace(res_data=sample_list + sample_list[:20])
            raise AssertionError(f"unexpected path: {path}")

    monkeypatch.setattr(jm_adapter, "get_api_client", lambda: FakePromoteClient())

    with TestClient(main_mod.app) as client:
        r1 = client.get("/api/v2/discovery/promote/26?page=1")
        assert r1.status_code == 200
        d1 = r1.json()["data"]
        assert len(d1["albums"]) == 27
        assert d1["total"] == 130
        assert d1["page_count"] == 4
        assert d1["page_size"] == 27

        r4 = client.get("/api/v2/discovery/promote/26?page=4")
        assert r4.status_code == 200
        d4 = r4.json()["data"]
        assert len(d4["albums"]) == 22
        assert d4["page_count"] == 4

        rl = client.get("/api/v2/discovery/latest?page=2")
        assert rl.status_code == 200
        dl = rl.json()["data"]
        assert dl["page"] == 2
        assert len(dl["albums"]) == 47
        assert dl["has_next"] is True


def test_album_category_normalization():
    from types import SimpleNamespace
    from app.services.jm_adapter import _format_page_albums, _normalize_raw_album_list

    normalized = _normalize_raw_album_list(
        [
            {"id": "1", "name": "A", "category": {"id": "1", "title": "同人"}},
            {"id": "2", "name": "B", "category": {"id": None, "title": None}},
            {"id": "3", "name": "C", "category": " 韓漫 "},
        ]
    )
    assert [x["category"] for x in normalized] == ["同人", "", "韓漫"]

    fake_page = SimpleNamespace(
        content=[
            ("10", {"name": "X", "category": {"id": "2", "title": "單本"}}),
            ("11", {"name": "Y", "category": {"id": None, "title": None}}),
        ],
        total=2,
        page_count=1,
        page_size=20,
    )
    formatted = _format_page_albums(fake_page)
    assert formatted["albums"][0]["category"] == "單本"
    assert formatted["albums"][1].get("category", "") == ""


def test_tracked_scrape_cbz_backup_and_network_info(tmp_path: Path, monkeypatch):
    import json
    from app.core.config import config_manager
    from app.services.jm_adapter import jm_adapter
    import app.main as main_mod

    config_manager.configure_data_dir(tmp_path / "data")
    dl_dir = Path(config_manager.get_settings().download_dir)
    folder_comic = dl_dir / "Raw Local 888999"
    folder_comic.mkdir(parents=True, exist_ok=True)
    (folder_comic / "001.png").write_bytes(_make_png_bytes((20, 200, 120)))

    chapter_count_box = {"count": 1}

    def fake_album_detail(album_id: str):
        eps = [
            {"photo_id": str(1000 + i), "index": i + 1, "name": f"Ep {i + 1}"}
            for i in range(chapter_count_box["count"])
        ]
        return {
            "album_id": str(album_id),
            "title": "Scraped Comic Title",
            "authors": ["AuthorX"],
            "tags": ["全彩", "汉化"],
            "actors": [],
            "works": [],
            "description": "desc",
            "page_count": 20,
            "views": "100",
            "likes": "10",
            "comment_count": 0,
            "pub_date": "",
            "update_date": "",
            "episodes": eps,
            "related": [],
            "cover_url": f"/api/v2/media/cover/{album_id}",
            "is_favorite": False,
        }

    monkeypatch.setattr(jm_adapter, "get_album_detail", fake_album_detail)

    with TestClient(main_mod.app) as client:
        # 1. 本地刮削 + 手动编辑 + CBZ 导出
        r_scrape = client.post("/api/v2/library/888999/scrape", json={})
        assert r_scrape.status_code == 200
        assert r_scrape.json()["data"]["title"] == "Scraped Comic Title"
        assert (folder_comic / ".jmlis-meta.json").is_file()

        r_meta = client.patch(
            "/api/v2/library/888999/meta",
            json={"title": "Edited Title", "author": "AuthorY", "tags": ["自定义"]},
        )
        assert r_meta.status_code == 200
        assert r_meta.json()["data"]["title"] == "Edited Title"

        r_cbz = client.get("/api/v2/library/888999/export?format=cbz")
        assert r_cbz.status_code == 200
        assert ".cbz" in r_cbz.headers.get("content-disposition", "")

        # 2. 追漫更新检测与 ack
        r_track = client.post(
            "/api/v2/sync/tracked",
            json={"album_id": "888999", "title": "Tracked", "known_chapter_count": 1, "latest_photo_id": "1000"},
        )
        assert r_track.status_code == 200
        chapter_count_box["count"] = 2
        r_chk = client.post("/api/v2/sync/tracked/check")
        assert r_chk.status_code == 200
        assert r_chk.json()["data"]["updates"] == 1
        r_ack = client.post("/api/v2/sync/tracked/888999/ack?known_chapter_count=2&latest_photo_id=1001")
        assert r_ack.status_code == 200
        assert r_ack.json()["data"]["has_update"] == 0

        # 3. 网络配对信息 & 备份恢复往返
        from app.api.v2.system import _lan_ip_sort_key

        ordered_ips = sorted(["172.27.240.1", "198.18.0.1", "192.168.14.248"], key=lambda ip: _lan_ip_sort_key(ip, "192.168.14.248"))
        assert ordered_ips[0] == "192.168.14.248"
        assert ordered_ips.index("172.27.240.1") < ordered_ips.index("198.18.0.1")

        r_net = client.get("/api/v2/system/network-info")
        assert r_net.status_code == 200
        assert r_net.json()["data"]["pairing_uri"].startswith("jmlis://connect?")

        client.put(
            "/api/v2/sync/bookmarks",
            json={
                "album_id": "888999",
                "photo_id": "1000",
                "page_index": 3,
                "note": "名场面",
            },
        )
        r_bak = client.get("/api/v2/sync/backup")
        assert r_bak.status_code == 200
        bak = r_bak.json()["data"]
        assert len(bak["bookmarks"]) >= 1
        assert bak["bookmarks"][0]["note"] == "名场面"

        r_res = client.post("/api/v2/sync/restore", json=bak)
        assert r_res.status_code == 200
        assert r_res.json()["data"]["imported_bookmarks"] >= 1


def test_download_dedup_and_batch(tmp_path: Path, monkeypatch):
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

        monkeypatch.setattr(mgr, "_worker_run", fake_worker)

        t1 = await mgr.start_download("200001", "folder")
        t1_dup = await mgr.start_download("200001", "folder")
        assert t1["task_id"] == t1_dup["task_id"]
        assert t1_dup.get("_deduplicated") is True

        batch = await mgr.start_batch_download(
            [
                {"album_id": "200002", "photo_id": "2000021"},
                {"album_id": "200002", "photo_id": "2000022"},
            ],
            default_download_type="zip",
        )
        assert len(batch) == 2
        assert batch[0]["download_type"] == "zip"
        gate.set()
        await asyncio.sleep(0.15)

    asyncio.run(_run())


def test_execute_download_once_does_not_pass_callback(tmp_path: Path, monkeypatch):
    import asyncio
    from types import SimpleNamespace
    from app.core.config import config_manager
    from app.db.database import db
    from app.services import download_service as dl_mod

    config_manager.configure_data_dir(tmp_path / "data")

    calls = []

    class FakeAlbum:
        name = "Mock Album"
        page_count = 2
        authors = ["AuthorA"]
        tags = ["Tag1"]
        episode_list = [("101", 1, "Ep1")]

        def __len__(self):
            return 1

    class FakeClient:
        def get_album_detail(self, album_id):
            return FakeAlbum()

    class FakeOption:
        def __init__(self):
            self.dir_rule = SimpleNamespace(
                base_dir=str(tmp_path / "dl"),
                decide_album_root_dir=lambda album: str(tmp_path / "dl" / "Mock Album"),
            )
            self.plugins = SimpleNamespace(src_dict={})

        def new_jm_client(self):
            return FakeClient()

    def fake_download_album(album_id, option=None, downloader=None, *, check_exception=True, **kwargs):
        assert "callback" not in kwargs
        calls.append(("album", album_id, check_exception))

    def fake_download_photo(photo_id, option=None, downloader=None, *, check_exception=True, **kwargs):
        assert "callback" not in kwargs
        calls.append(("photo", photo_id, check_exception))

    monkeypatch.setattr(dl_mod, "download_album", fake_download_album)
    monkeypatch.setattr(dl_mod, "download_photo", fake_download_photo)

    async def _run():
        await db.init()
        mgr = dl_mod.DownloadManager()
        mgr._loop = asyncio.get_running_loop()
        monkeypatch.setattr(mgr, "_build_option", lambda download_type, is_single_photo: FakeOption())

        t = {
            "task_id": "t_album_1",
            "album_id": "1489509",
            "photo_id": None,
            "title": "",
            "status": "running",
            "download_type": "zip",
            "progress": 0,
            "completed_count": 0,
            "total_count": 0,
            "current_chapter_index": 0,
            "total_chapters": 0,
            "output_path": "",
            "error": None,
            "created_at": 1.0,
            "updated_at": 1.0,
        }
        mgr._tasks["t_album_1"] = t
        mgr._execute_download_once("t_album_1", "1489509", "zip", None)
        assert mgr._tasks["t_album_1"]["status"] == "completed"
        assert mgr._tasks["t_album_1"]["progress"] == 100
        assert calls == [("album", "1489509", True)]

    asyncio.run(_run())


def test_execute_download_once_retries_html_and_writes_zip_sidecar_meta(tmp_path: Path, monkeypatch):
    import asyncio
    import zipfile
    from types import SimpleNamespace
    from app.core.config import config_manager
    from app.db.database import db
    from app.services import download_service as dl_mod
    from app.services.library_service import _scan_dir_sync

    config_manager.configure_data_dir(tmp_path / "data")
    dl_dir = tmp_path / "dl"
    dl_dir.mkdir(parents=True, exist_ok=True)
    zip_path = dl_dir / "No Numeric Id Comic.zip"
    empty_dir = dl_dir / "No Numeric Id Comic"

    class FakeAlbum:
        name = "No Numeric Id Comic"
        page_count = 1
        authors = ["AuthorX"]
        tags = ["TagA"]
        episode_list = [("101", 1, "Ep1")]

        def __len__(self):
            return 1

    class FakeClient:
        def get_album_detail(self, album_id):
            return FakeAlbum()

    class FakeOption:
        def __init__(self):
            self.client = SimpleNamespace(impl="api")
            self.dir_rule = SimpleNamespace(
                base_dir=str(dl_dir),
                decide_album_root_dir=lambda album: str(empty_dir),
            )
            self.plugins = SimpleNamespace(src_dict={})

        def new_jm_client(self):
            return FakeClient()

    attempts = []

    def fake_download_album(album_id, option=None, downloader=None, *, check_exception=True):
        impl = option.client.impl
        attempts.append(impl)
        if impl != "html":
            empty_dir.mkdir(exist_ok=True)
            with zipfile.ZipFile(zip_path, "w") as zf:
                pass
            fake_dler = SimpleNamespace(
                download_success_dict={},
                manifest_dict={FakeAlbum(): SimpleNamespace(export_filepath_dict={"zip": [str(zip_path)]})},
            )
            return SimpleNamespace(downloader=fake_dler)

        with zipfile.ZipFile(zip_path, "w") as zf:
            zf.writestr("00001.jpg", b"fake-jpeg-bytes")
        fake_img = SimpleNamespace(save_path=str(empty_dir / "00001.jpg"))
        fake_dler = SimpleNamespace(
            download_success_dict={FakeAlbum(): {"p1": [("00001.jpg", fake_img)]}},
            manifest_dict={FakeAlbum(): SimpleNamespace(export_filepath_dict={"zip": [str(zip_path)]})},
        )
        return SimpleNamespace(downloader=fake_dler)

    monkeypatch.setattr(dl_mod, "download_album", fake_download_album)

    async def _run():
        await db.init()
        mgr = dl_mod.DownloadManager()
        mgr._loop = asyncio.get_running_loop()
        monkeypatch.setattr(mgr, "_build_option", lambda download_type, is_single_photo: FakeOption())
        mgr._tasks["t_retry"] = {
            "task_id": "t_retry",
            "album_id": "1489509",
            "photo_id": None,
            "title": "",
            "status": "running",
            "download_type": "zip",
            "progress": 0,
            "completed_count": 0,
            "total_count": 0,
            "current_chapter_index": 0,
            "total_chapters": 0,
            "output_path": "",
            "error": None,
            "created_at": 1.0,
            "updated_at": 1.0,
        }
        mgr._execute_download_once("t_retry", "1489509", "zip", None)
        assert attempts == ["api", "html"]
        assert mgr._tasks["t_retry"]["status"] == "completed"
        assert mgr._tasks["t_retry"]["completed_count"] == 1
        assert not empty_dir.exists()
        scanned = _scan_dir_sync(dl_dir)
        assert len(scanned) == 1
        assert scanned[0]["album_id"] == "1489509"
        assert scanned[0]["format"] == "zip"

    asyncio.run(_run())


def test_execute_download_once_fails_when_still_zero_images(tmp_path: Path, monkeypatch):
    import asyncio
    import zipfile
    import pytest
    from types import SimpleNamespace
    from app.core.config import config_manager
    from app.db.database import db
    from app.services import download_service as dl_mod

    config_manager.configure_data_dir(tmp_path / "data")
    dl_dir = tmp_path / "dl"
    dl_dir.mkdir(parents=True, exist_ok=True)
    zip_path = dl_dir / "Empty.zip"

    class FakeAlbum:
        name = "Empty"
        page_count = 5
        authors = []
        tags = []
        episode_list = [("101", 1, "Ep1")]

    class FakeClient:
        def get_album_detail(self, album_id):
            return FakeAlbum()

    class FakeOption:
        def __init__(self):
            self.client = SimpleNamespace(impl="html")
            self.dir_rule = SimpleNamespace(
                base_dir=str(dl_dir),
                decide_album_root_dir=lambda album: str(dl_dir / "Empty"),
            )
            self.plugins = SimpleNamespace(src_dict={})

        def new_jm_client(self):
            return FakeClient()

    def fake_download_album(album_id, option=None, downloader=None, *, check_exception=True):
        (dl_dir / "Empty").mkdir(exist_ok=True)
        with zipfile.ZipFile(zip_path, "w"):
            pass
        fake_dler = SimpleNamespace(
            download_success_dict={},
            manifest_dict={FakeAlbum(): SimpleNamespace(export_filepath_dict={"zip": [str(zip_path)]})},
        )
        return SimpleNamespace(downloader=fake_dler)

    monkeypatch.setattr(dl_mod, "download_album", fake_download_album)

    async def _run():
        await db.init()
        mgr = dl_mod.DownloadManager()
        mgr._loop = asyncio.get_running_loop()
        monkeypatch.setattr(mgr, "_build_option", lambda download_type, is_single_photo: FakeOption())
        mgr._tasks["t_zero"] = {
            "task_id": "t_zero",
            "album_id": "1489509",
            "photo_id": None,
            "title": "",
            "status": "running",
            "download_type": "zip",
            "progress": 0,
            "completed_count": 0,
            "total_count": 0,
            "current_chapter_index": 0,
            "total_chapters": 0,
            "output_path": "",
            "error": None,
            "created_at": 1.0,
            "updated_at": 1.0,
        }
        with pytest.raises(RuntimeError):
            mgr._execute_download_once("t_zero", "1489509", "zip", None)
        assert not zip_path.exists()
        assert not (dl_dir / "Empty").exists()

    asyncio.run(_run())


def test_fetch_nonempty_photo_detail_falls_back_to_alt_domain_and_html(tmp_path: Path, monkeypatch):
    from types import SimpleNamespace
    from app.core.config import config_manager
    from app.services.jm_adapter import JMProtocolAdapter

    config_manager.configure_data_dir(tmp_path / "data")
    adapter = JMProtocolAdapter()

    class FakePhoto(list):
        def __init__(self, items, from_album=None):
            super().__init__(items)
            self.from_album = from_album
            self.scramble_id = "220980"
            self.page_arr = items

    fake_album = SimpleNamespace(name="TestAlbum")

    class PrimaryApiClient:
        client_key = "api"
        domain_list = ["bad.example", "good.example"]

        def get_photo_detail(self, photo_id, fetch_album=False, fetch_scramble_id=True):
            return FakePhoto([], from_album=fake_album if fetch_album else None)

    class AltApiClient:
        def get_photo_detail(self, photo_id, fetch_album=False, fetch_scramble_id=True):
            return FakePhoto(["00001.jpg", "00002.jpg"])

    class FakeOpt:
        def __init__(self):
            self.client = SimpleNamespace(domain=[])

        def new_jm_client(self):
            return AltApiClient()

    monkeypatch.setattr(adapter, "_build_option", lambda impl=None, cookies=None: FakeOpt())
    resolved = adapter.fetch_nonempty_photo_detail("1489509", client=PrimaryApiClient(), fetch_album=True)
    assert len(resolved) == 2
    assert resolved.from_album is fake_album


def test_album_404_preferences_shelves_snapshot_tracked_merge_and_batch_library(tmp_path: Path, monkeypatch):
    from jmcomic import MissingAlbumPhotoException
    from app.core.config import config_manager
    from app.services.jm_adapter import jm_adapter
    import app.main as main_mod

    config_manager.configure_data_dir(tmp_path / "data")
    dl_dir = Path(config_manager.get_settings().download_dir)
    c1 = dl_dir / "Comic_777001"
    c1.mkdir(parents=True, exist_ok=True)
    (c1 / "001.png").write_bytes(_make_png_bytes((20, 40, 60)))

    def fake_get_album(album_id: str):
        if str(album_id) == "9999999":
            raise MissingAlbumPhotoException("not found", {"error_jmid": "9999999"})
        return {
            "album_id": str(album_id),
            "title": f"Scraped {album_id}",
            "authors": ["AuthorA"],
            "tags": ["全彩"],
            "actors": [],
            "works": [],
            "description": "",
            "page_count": 1,
            "views": "1",
            "likes": "1",
            "comment_count": 0,
            "pub_date": "",
            "update_date": "",
            "episodes": [{"photo_id": str(album_id), "index": 1, "name": "Ep1"}],
            "related": [],
            "cover_url": f"/api/v2/media/cover/{album_id}",
            "is_favorite": False,
            "liked": False,
        }

    monkeypatch.setattr(jm_adapter, "get_album_detail", fake_get_album)

    with TestClient(main_mod.app) as client:
        # 1. 不存在车牌号应返回 404
        r_404 = client.get("/api/v2/album/9999999")
        assert r_404.status_code == 404

        # 2. 偏好设置同步与合并
        r_pref_put = client.put("/api/v2/sync/preferences", json={"blocked_tags": ["猎奇", "NTR"]})
        assert r_pref_put.status_code == 200
        assert r_pref_put.json()["data"]["blocked_tags"] == ["猎奇", "NTR"]

        r_pref_merge = client.put(
            "/api/v2/sync/preferences",
            json={"blocked_tags": ["ntr", "重口"], "merge": True},
        )
        assert r_pref_merge.status_code == 200
        assert r_pref_merge.json()["data"]["blocked_tags"] == ["猎奇", "NTR", "重口"]

        # 3. 书单快照与追漫合并
        shelf = client.post("/api/v2/sync/shelves", json={"name": "周末看"}).json()["data"]
        client.post(
            f"/api/v2/sync/shelves/{shelf['shelf_id']}/items",
            json={"album_id": "777001", "title": "Comic 777001"},
        )
        r_snap = client.get("/api/v2/sync/shelves/snapshot")
        assert r_snap.status_code == 200
        assert len(r_snap.json()["data"]) == 1
        assert r_snap.json()["data"][0]["items"][0]["album_id"] == "777001"

        r_tracked_merge = client.post(
            "/api/v2/sync/tracked/merge",
            json={"items": [{"album_id": "777001", "title": "TrackedDemo", "known_chapter_count": 2}]},
        )
        assert r_tracked_merge.status_code == 200
        assert r_tracked_merge.json()["data"]["items"][0]["album_id"] == "777001"

        # 4. 备份导出/恢复包含 blocked_tags
        backup = client.get("/api/v2/sync/backup").json()["data"]
        assert "重口" in backup["blocked_tags"]

        # 5. 本地书库批量刮削与批量删除
        r_scrape = client.post("/api/v2/library/batch-scrape", json={"album_ids": ["777001"]})
        assert r_scrape.status_code == 200
        assert r_scrape.json()["data"]["scraped"] == 1
        assert r_scrape.json()["data"]["items"][0]["author"] == "AuthorA"

        r_del = client.post("/api/v2/library/batch-delete", json={"album_ids": ["777001"], "remove_files": True})
        assert r_del.status_code == 200
        assert r_del.json()["data"]["deleted"] == 1
        assert not c1.exists()


def test_shelves_merge_tracked_tombstone_and_pending_boot(tmp_path: Path):
    import asyncio
    import time
    from fastapi.testclient import TestClient
    import app.main as main_mod
    from app.core.config import config_manager
    from app.db.repositories import DownloadRepository

    config_manager.configure_data_dir(tmp_path / "data")
    now_ms = int(time.time() * 1000)

    with TestClient(main_mod.app) as client:
        # 1. 双向书单合并：客户端新增书单与条目，并能用更新时间戳软删除条目
        r_merge1 = client.post(
            "/api/v2/sync/shelves/merge",
            json={
                "shelves": [
                    {
                        "shelf_id": "sh_mob_1",
                        "name": "移动端新建书单",
                        "created_at": now_ms,
                        "updated_at": now_ms,
                        "deleted": False,
                    }
                ],
                "items": [
                    {
                        "shelf_id": "sh_mob_1",
                        "album_id": "100200",
                        "title": "Comic A",
                        "added_at": now_ms,
                        "updated_at": now_ms,
                        "deleted": False,
                    },
                    {
                        "shelf_id": "sh_mob_1",
                        "album_id": "100201",
                        "title": "Comic B",
                        "added_at": now_ms,
                        "updated_at": now_ms,
                        "deleted": False,
                    },
                ],
            },
        )
        assert r_merge1.status_code == 200
        snap1 = r_merge1.json()["data"]["snapshot"]
        assert len(snap1) == 1
        assert {it["album_id"] for it in snap1[0]["items"]} == {"100200", "100201"}
        assert "server_time_ms" in r_merge1.json()["data"]

        # 删除条目 100201 后合并不会复活
        r_merge2 = client.post(
            "/api/v2/sync/shelves/merge",
            json={
                "shelves": [],
                "items": [
                    {
                        "shelf_id": "sh_mob_1",
                        "album_id": "100201",
                        "updated_at": now_ms + 500,
                        "deleted": True,
                    }
                ],
            },
        )
        assert r_merge2.status_code == 200
        snap2 = r_merge2.json()["data"]["snapshot"]
        assert [it["album_id"] for it in snap2[0]["items"]] == ["100200"]

        # 2. 追漫 tombstone LWW：删除后旧时间戳合并不会复活，更新时间戳可恢复
        client.post(
            "/api/v2/sync/tracked",
            json={"album_id": "555111", "title": "TrackX", "known_chapter_count": 3},
        )
        client.delete("/api/v2/sync/tracked/555111")
        r_tm = client.post(
            "/api/v2/sync/tracked/merge",
            json={
                "items": [
                    {
                        "album_id": "555111",
                        "title": "TrackX",
                        "known_chapter_count": 3,
                        "updated_at": 1000,
                        "deleted": False,
                    }
                ]
            },
        )
        assert r_tm.status_code == 200
        assert all(it["album_id"] != "555111" for it in r_tm.json()["data"]["items"])

    # 3. 重启仅将 running 任务标记为中断，pending 任务保留待执行
    async def _check_boot_pending():
        repo = DownloadRepository()
        await repo.upsert_task(
            {"task_id": "t_run", "album_id": "1", "status": "running", "download_type": "zip", "created_at": 1.0}
        )
        await repo.upsert_task(
            {"task_id": "t_pend", "album_id": "2", "status": "pending", "download_type": "zip", "created_at": 2.0}
        )
        await repo.mark_interrupted_on_boot()
        run_row = await repo.get_task("t_run")
        pend_row = await repo.get_task("t_pend")
        assert run_row["status"] == "failed"
        assert pend_row["status"] == "pending"

    asyncio.run(_check_boot_pending())


def test_per_chapter_packaging_and_multi_archive_library(tmp_path: Path, monkeypatch):
    import asyncio
    import json
    from types import SimpleNamespace
    from fastapi.testclient import TestClient

    from app.core.config import config_manager
    from app.db.database import db
    from app.main import app
    from app.services import download_service as dl_mod
    from app.services.library_service import _scan_dir_sync, library_service

    config_manager.configure_data_dir(tmp_path / "data")
    dl_dir = tmp_path / "dl"
    dl_dir.mkdir(parents=True, exist_ok=True)
    config_manager.update_settings({"download_dir": str(dl_dir)})

    # 1. 验证 _configure_chapter_packaging 与任务去重区分 package_mode
    opt = dl_mod.DownloadManager()._build_option("cbz", is_single_photo=False)
    assert "after_album" in opt.plugins.src_dict
    assert opt.plugins.src_dict["after_album"][0]["kwargs"]["suffix"] == "cbz"

    chap_dir = dl_dir / "AuthorP" / "MultiBook"
    dl_mod.DownloadManager._configure_chapter_packaging(opt, "cbz", chap_dir)
    assert "after_album" not in opt.plugins.src_dict
    assert "after_photo" in opt.plugins.src_dict
    assert opt.plugins.src_dict["after_photo"][0]["kwargs"]["zip_dir"] == str(chap_dir)
    assert opt.plugins.src_dict["after_photo"][0]["kwargs"]["suffix"] == "cbz"
    assert opt.plugins.src_dict["after_photo"][0]["kwargs"]["filename_rule"] == "Pchap_label"

    async def _check_dedup_and_execute():
        await db.init()
        mgr = dl_mod.DownloadManager()
        mgr._loop = asyncio.get_running_loop()
        monkeypatch.setattr(mgr, "_ensure_dispatcher", lambda: None)
        t_album = await mgr.start_download("991122", download_type="cbz", package_mode="album")
        t_chap = await mgr.start_download("991122", download_type="cbz", package_mode="chapter")
        t_chap_dup = await mgr.start_download("991122", download_type="cbz", package_mode="chapter")
        assert t_album["task_id"] != t_chap["task_id"]
        assert t_chap["package_mode"] == "chapter"
        assert t_chap_dup["_deduplicated"] is True
        await mgr.delete_task(t_album["task_id"])
        await mgr.delete_task(t_chap["task_id"])

    asyncio.run(_check_dedup_and_execute())

    # 2. 验证多章 CBZ 目录聚合识别（带 .jmlis-meta.json）vs 普通父目录下散落多本 ZIP（不聚合）
    with zipfile.ZipFile(chap_dir / "001_序章.cbz", "w") as zf:
        zf.writestr("00001.png", _make_png_bytes())
    with zipfile.ZipFile(chap_dir / "002_正文.cbz", "w") as zf:
        zf.writestr("00001.png", _make_png_bytes())
        zf.writestr("00002.png", _make_png_bytes())
    (chap_dir / ".jmlis-meta.json").write_text(
        json.dumps(
            {
                "album_id": "991122",
                "title": "MultiBook",
                "author": "AuthorP",
                "tags": ["长篇", "汉化"],
                "package_mode": "chapter",
                "archive_format": "cbz",
            },
            ensure_ascii=False,
        ),
        encoding="utf-8",
    )

    # 无 .jmlis-meta.json 的作者目录里多本独立 ZIP 应保持各自独立
    other_author = dl_dir / "AuthorSeparate"
    other_author.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(other_author / "Book1_334455.zip", "w") as zf:
        zf.writestr("001.png", _make_png_bytes())
    with zipfile.ZipFile(other_author / "Book2_334456.zip", "w") as zf:
        zf.writestr("001.png", _make_png_bytes())

    # 多章 PDF 目录聚合识别
    pdf_dir = dl_dir / "AuthorP" / "MultiPdfBook"
    pdf_dir.mkdir(parents=True, exist_ok=True)
    (pdf_dir / "001_Ch1.pdf").write_bytes(b"%PDF-1.4\n1")
    (pdf_dir / "002_Ch2.pdf").write_bytes(b"%PDF-1.4\n2")
    (pdf_dir / ".jmlis-meta.json").write_text(
        json.dumps({"album_id": "991133", "title": "MultiPdfBook", "author": "AuthorP", "package_mode": "chapter"}),
        encoding="utf-8",
    )

    scanned = _scan_dir_sync(dl_dir)
    by_id = {it["album_id"]: it for it in scanned}
    assert "991122" in by_id
    assert by_id["991122"]["format"] == "zip"
    assert by_id["991122"]["chapter_count"] == 2
    assert by_id["991122"]["page_count"] == 3

    assert "334455" in by_id
    assert "334456" in by_id

    assert "991133" in by_id
    assert by_id["991133"]["format"] == "pdf"
    assert by_id["991133"]["chapter_count"] == 2

    with TestClient(app) as client:
        r_scan = client.post("/api/v2/library/scan")
        assert r_scan.status_code == 200

        r_detail = client.get("/api/v2/library/991122")
        assert r_detail.status_code == 200
        chapters = r_detail.json()["data"]["chapters"]
        assert [c["name"] for c in chapters] == ["001_序章", "002_正文"]
        assert [c["page_count"] for c in chapters] == [1, 2]

        r_pages = client.get("/api/v2/library/991122/chapters/2")
        assert r_pages.status_code == 200
        assert len(r_pages.json()["data"]["pages"]) == 2

        r_img = client.get("/api/v2/library/991122/page/2/1")
        assert r_img.status_code == 200
        assert r_img.content.startswith(b"\x89PNG")

        r_cov = client.get("/api/v2/library/991122/cover")
        assert r_cov.status_code == 200
        assert r_cov.content.startswith(b"\x89PNG")

        # 导出整本聚合归档 & 导出单章 PDF
        r_exp_all = client.get("/api/v2/library/991122/export?format=cbz")
        assert r_exp_all.status_code == 200
        r_exp_pdf_ch = client.get("/api/v2/library/991133/export?inline=true&chapter_id=2")
        assert r_exp_pdf_ch.status_code == 200
        assert r_exp_pdf_ch.content == b"%PDF-1.4\n2"
        r_exp_pdf_all = client.get("/api/v2/library/991133/export")
        assert r_exp_pdf_all.status_code == 200
        assert r_exp_pdf_all.headers["content-type"] == "application/zip"


def test_domain_probe_and_pin(tmp_path: Path, monkeypatch):
    from types import SimpleNamespace
    from fastapi.testclient import TestClient
    from jmcomic.jm_option import JmModuleConfig

    from app.core.config import config_manager
    from app.main import app
    from app.services.jm_adapter import jm_adapter

    config_manager.configure_data_dir(tmp_path / "data")
    jm_adapter.reset_clients()

    monkeypatch.setattr(JmModuleConfig, "DOMAIN_IMAGE_LIST", ["slow-cdn.example", "fast-cdn.example"])
    monkeypatch.setattr(
        jm_adapter,
        "test_domains",
        lambda: {
            "api_domains": ["slow-api.example", "fast-api.example"],
            "html_domains": ["html-one.example"],
            "image_domains": list(JmModuleConfig.DOMAIN_IMAGE_LIST),
        },
    )

    from curl_cffi import requests as curl_requests

    def fake_get(url, **kwargs):
        if "slow-api" in url:
            raise TimeoutError("slow timeout")
        if "fast-api" in url:
            return SimpleNamespace(status_code=200, text='{"code":200}', content=b'{"code":200}')
        if "html-one" in url:
            return SimpleNamespace(status_code=200, text="<html>ok</html>", content=b"<html>ok</html>")
        if "slow-cdn" in url:
            return SimpleNamespace(status_code=503, text="err", content=b"", headers={"content-type": "text/plain"})
        return SimpleNamespace(status_code=200, text="", content=b"img-bytes", headers={"content-type": "image/jpeg"})

    monkeypatch.setattr(curl_requests, "get", fake_get)
    monkeypatch.setattr(curl_requests, "head", fake_get)

    with TestClient(app) as client:
        r_probe = client.post("/api/v2/system/domains/probe")
        assert r_probe.status_code == 200
        probe = r_probe.json()["data"]
        assert probe["api"][0]["domain"] == "fast-api.example"
        assert probe["api"][0]["reachable"] is True
        assert probe["api"][1]["reachable"] is False
        assert probe["image"][0]["domain"] == "fast-cdn.example"

    # 还原网络桩并验证 pin_domain 持久化；
    # test_domains 仍需打桩，否则构造 HTML 客户端会访问禁漫永久网域（CI 上常返回 403）。
    monkeypatch.undo()
    monkeypatch.setattr(JmModuleConfig, "DOMAIN_IMAGE_LIST", ["slow-cdn.example", "fast-cdn.example"])
    monkeypatch.setattr(
        jm_adapter,
        "test_domains",
        lambda: {
            "api_domains": ["slow-api.example", "fast-api.example"],
            "html_domains": ["html-one.example"],
            "image_domains": list(JmModuleConfig.DOMAIN_IMAGE_LIST),
        },
    )
    res_img = jm_adapter.pin_domain("image", domain="fast-cdn.example")
    assert res_img["image_domains"][0] == "fast-cdn.example"
    assert config_manager.get_settings().pinned_image_domains[0] == "fast-cdn.example"


def test_library_from_jmlis_and_history_enrichment(tmp_path: Path):
    import json
    from fastapi.testclient import TestClient
    from app.core.config import config_manager
    from app.main import app

    config_manager.configure_data_dir(tmp_path / "data")
    dl_dir = Path(config_manager.get_settings().download_dir)

    # 1. 外部导入漫画（带 8 位日期数字但无 .jmlis-meta.json）
    ext_num_dir = dl_dir / "[20260101] External Art"
    ext_num_dir.mkdir(parents=True, exist_ok=True)
    (ext_num_dir / "001.png").write_bytes(_make_png_bytes((200, 10, 10)))

    # 2. 外部导入漫画（无数字 -> local_xxxx）
    ext_txt_dir = dl_dir / "My Pure Local Doujin"
    ext_txt_dir.mkdir(parents=True, exist_ok=True)
    (ext_txt_dir / "001.png").write_bytes(_make_png_bytes((10, 200, 10)))

    # 3. 外部导入 PDF（带 6 位数字）
    ext_pdf = dl_dir / "Sample_556677.pdf"
    ext_pdf.write_bytes(b"%PDF-1.4\ntest")

    # 4. 新版 JMLis 下载漫画（带 from_jmlis: True）
    jm_new_dir = dl_dir / "JMLis Downloaded 422866"
    jm_new_dir.mkdir(parents=True, exist_ok=True)
    (jm_new_dir / "001.png").write_bytes(_make_png_bytes((10, 10, 200)))
    (jm_new_dir / ".jmlis-meta.json").write_text(
        json.dumps(
            {
                "album_id": "422866",
                "title": "JM Demo",
                "author": "AuthorA",
                "tags": ["全彩"],
                "from_jmlis": True,
            },
            ensure_ascii=False,
        ),
        encoding="utf-8",
    )

    # 5. 旧版 JMLis 下载漫画（无 from_jmlis 字段，但有完整 JM 元数据）
    jm_legacy_dir = dl_dir / "Legacy JMLis 334455"
    jm_legacy_dir.mkdir(parents=True, exist_ok=True)
    (jm_legacy_dir / "001.png").write_bytes(_make_png_bytes((120, 120, 10)))
    (jm_legacy_dir / ".jmlis-meta.json").write_text(
        json.dumps(
            {
                "album_id": "334455",
                "title": "Legacy JM",
                "author": "LegacyAuth",
                "tags": [],
            },
            ensure_ascii=False,
        ),
        encoding="utf-8",
    )

    with TestClient(app) as client:
        r_lib = client.get("/api/v2/library")
        assert r_lib.status_code == 200
        by_id = {item["album_id"]: item for item in r_lib.json()["data"]}

        assert by_id["20260101"]["from_jmlis"] is False
        assert by_id["556677"]["from_jmlis"] is False
        assert by_id["556677"]["format"] == "pdf"
        pure_local_id = next(aid for aid, it in by_id.items() if it["title"] == "My Pure Local Doujin")
        assert pure_local_id.startswith("local_")
        assert by_id[pure_local_id]["from_jmlis"] is False
        assert by_id["422866"]["from_jmlis"] is True
        assert by_id["334455"]["from_jmlis"] is True

        # 手动编辑外部导入漫画元信息后，仍应保持 from_jmlis == False
        r_patch = client.patch(
            "/api/v2/library/20260101/meta",
            json={"title": "Edited External", "author": "Custom", "tags": ["自定义"]},
        )
        assert r_patch.status_code == 200
        assert r_patch.json()["data"]["from_jmlis"] is False

        # 写入各类阅读历史并验证富化字段与 source='offline' 保留
        for rec in [
            {"album_id": "20260101", "photo_id": "1", "source": "local", "title": "Edited External", "page_index": 0, "total_pages": 1},
            {"album_id": "556677", "photo_id": "1", "source": "local", "title": "Sample PDF", "page_index": 0, "total_pages": 1},
            {"album_id": "422866", "photo_id": "1", "source": "local", "title": "JM Demo", "page_index": 0, "total_pages": 1},
            {"album_id": "imp_deadbeef01", "photo_id": "imp_deadbeef01_c1", "source": "offline", "title": "Phone Zip", "page_index": 2, "total_pages": 10},
        ]:
            assert client.put("/api/v2/sync/history", json=rec).status_code == 200

        r_hist = client.get("/api/v2/sync/history")
        assert r_hist.status_code == 200
        h_map = {h["album_id"]: h for h in r_hist.json()["data"]}
        assert h_map["20260101"]["from_jmlis"] is False
        assert h_map["20260101"]["local_format"] == "folder"
        assert h_map["556677"]["from_jmlis"] is False
        assert h_map["556677"]["local_format"] == "pdf"
        assert h_map["422866"]["from_jmlis"] is True
        assert h_map["imp_deadbeef01"]["source"] == "offline"
        assert h_map["imp_deadbeef01"]["from_jmlis"] is None


def test_jm_adapter_favorite_tags_and_html_fallback(monkeypatch):
    from collections import OrderedDict
    from types import SimpleNamespace
    import threading
    from app.core.security import encrypt_secret
    from app.services.jm_adapter import JMProtocolAdapter

    adapter = JMProtocolAdapter.__new__(JMProtocolAdapter)
    adapter._lock = threading.RLock()
    adapter._anon_clients = {}
    adapter._user_impl = "api"
    adapter._username = "tag_user"
    adapter._password_enc = encrypt_secret("secret123")
    adapter._api_user_client = None
    adapter._html_user_client = None
    adapter._meta_cache = OrderedDict()
    adapter._meta_cache_max = 64

    calls = {"get": 0, "post": [], "refreshed": 0}
    server_tags = [
        {"tag": "全彩", "updated_at": "1003 天 前"},
        {"tag": "無修正", "updated_at": "1001 天 前"},
    ]

    class FakeApiClient:
        def req_api(self, path, get=True, data=None):
            if path == "/tags_favorite":
                calls["get"] += 1
                if calls["get"] == 1:
                    raise RuntimeError("HTTP 401 Unauthorized")
                return SimpleNamespace(res_data={"list": list(server_tags)})
            if path == "/tags_favorite_update":
                calls["post"].append(dict(data or {}))
                if data["type"] == "add":
                    for t in str(data["tags"]).split(","):
                        if not any(x["tag"] == t for x in server_tags):
                            server_tags.append({"tag": t, "updated_at": "刚刚"})
                elif data["type"] == "remove":
                    rem = set(str(data["tags"]).split(","))
                    server_tags[:] = [x for x in server_tags if x["tag"] not in rem]
                return SimpleNamespace(res_data={"status": "ok", "msg": "success"})
            raise AssertionError(f"unexpected path: {path}")

    adapter._user_client = FakeApiClient()

    def fake_refresh():
        calls["refreshed"] += 1
        adapter._user_client = FakeApiClient()
        return True

    monkeypatch.setattr(adapter, "refresh_session", fake_refresh)

    tags = adapter.get_favorite_tags()
    assert calls["refreshed"] == 1
    assert [t["tag"] for t in tags] == ["全彩", "無修正"]

    # 命中缓存，不应重复请求上游
    tags_cached = adapter.get_favorite_tags()
    assert calls["get"] == 2
    assert len(tags_cached) == 2

    # 新增与移除应刷新缓存并发送正确参数
    after_add = adapter.add_favorite_tags(["同人", "全彩"])
    assert calls["post"][-1] == {"type": "add", "tags": "同人,全彩"}
    assert any(t["tag"] == "同人" for t in after_add)

    after_rem = adapter.remove_favorite_tags(["無修正"])
    assert calls["post"][-1] == {"type": "remove", "tags": "無修正"}
    assert all(t["tag"] != "無修正" for t in after_rem)

    # HTML 主通道应自动通过 _build_option(impl="api") 拉起 API 客户端
    adapter._user_impl = "html"
    adapter._user_client = SimpleNamespace()  # 非 API 客户端
    adapter._api_user_client = None
    adapter._meta_cache.clear()
    html_fallback_logins = []

    class FakeOpt:
        def new_jm_client(self):
            class _Cli(FakeApiClient):
                def login(self, u, p):
                    html_fallback_logins.append((u, p))

            return _Cli()

    monkeypatch.setattr(adapter, "_build_option", lambda impl="api", cookies=None: FakeOpt())
    tags_via_html = adapter.get_favorite_tags()
    assert html_fallback_logins == [("tag_user", "secret123")]
    assert len(tags_via_html) >= 1


def test_user_favorite_tags_routes_and_local_tags_sync(tmp_path: Path, monkeypatch):
    from app.core.config import config_manager
    from app.services.jm_adapter import jm_adapter
    import app.main as main_mod

    config_manager.configure_data_dir(tmp_path / "data")
    jm_adapter.reset_clients()

    cloud_store = [{"tag": "Arty亞緹", "updated_at": "915 天 前"}]

    def fake_get_fav_tags():
        return list(cloud_store)

    def fake_add_fav_tags(tags):
        for t in tags:
            if not any(x["tag"] == t for x in cloud_store):
                cloud_store.append({"tag": t, "updated_at": "刚刚"})
        return list(cloud_store)

    def fake_remove_fav_tags(tags):
        rem = set(tags)
        cloud_store[:] = [x for x in cloud_store if x["tag"] not in rem]
        return list(cloud_store)

    monkeypatch.setattr(jm_adapter, "get_favorite_tags", fake_get_fav_tags)
    monkeypatch.setattr(jm_adapter, "add_favorite_tags", fake_add_fav_tags)
    monkeypatch.setattr(jm_adapter, "remove_favorite_tags", fake_remove_fav_tags)

    with TestClient(main_mod.app) as client:
        r_get = client.get("/api/v2/user/favorite-tags")
        assert r_get.status_code == 200
        assert r_get.json()["data"]["total"] == 1
        assert r_get.json()["data"]["tags"][0]["tag"] == "Arty亞緹"

        r_post = client.post("/api/v2/user/favorite-tags", json={"tags": ["全彩"]})
        assert r_post.status_code == 200
        assert [x["tag"] for x in r_post.json()["data"]["tags"]] == ["Arty亞緹", "全彩"]

        r_del_q = client.delete("/api/v2/user/favorite-tags", params={"tag": "Arty亞緹"})
        assert r_del_q.status_code == 200
        assert [x["tag"] for x in r_del_q.json()["data"]["tags"]] == ["全彩"]

        # 本地收藏标签同步（不覆盖 blocked_tags，且支持备份与恢复）
        r_pref1 = client.put("/api/v2/sync/preferences", json={"blocked_tags": ["猎奇"]})
        assert r_pref1.status_code == 200
        assert r_pref1.json()["data"]["blocked_tags"] == ["猎奇"]

        r_pref2 = client.put(
            "/api/v2/sync/preferences",
            json={"local_favorite_tags": ["同人", "全彩"], "local_favorite_tags_updated_at": 1000},
        )
        assert r_pref2.status_code == 200
        assert r_pref2.json()["data"]["blocked_tags"] == ["猎奇"]
        assert r_pref2.json()["data"]["local_favorite_tags"] == ["同人", "全彩"]

        r_pref_merge = client.put(
            "/api/v2/sync/preferences",
            json={"local_favorite_tags": ["全彩", "短篇"], "merge": True},
        )
        assert r_pref_merge.status_code == 200
        assert r_pref_merge.json()["data"]["local_favorite_tags"] == ["同人", "全彩", "短篇"]

        backup = client.get("/api/v2/sync/backup").json()["data"]
        assert backup["local_favorite_tags"] == ["同人", "全彩", "短篇"]

        r_restore = client.post(
            "/api/v2/sync/restore",
            json={"local_favorite_tags": ["韩漫"]},
        )
        assert r_restore.status_code == 200
        assert r_restore.json()["data"]["imported_local_favorite_tags"] == 1
        r_after = client.get("/api/v2/sync/preferences").json()["data"]
        assert r_after["local_favorite_tags"] == ["同人", "全彩", "短篇", "韩漫"]


def test_hot_tags_and_dynamic_category_tree(tmp_path: Path, monkeypatch):
    from types import SimpleNamespace
    from app.core.config import config_manager
    from app.services.jm_adapter import jm_adapter
    import app.main as main_mod

    config_manager.configure_data_dir(tmp_path / "data")
    jm_adapter.reset_clients()

    fake_api = SimpleNamespace(
        req_api=lambda path, **kw: (
            SimpleNamespace(res_data={"list": ["純愛", "全彩", "純愛", "NTR"]})
            if path == "/hot_tags"
            else SimpleNamespace(
                res_data={
                    "categories": [
                        {
                            "id": "1",
                            "name": "同人",
                            "slug": "doujin",
                            "total_albums": "12345",
                            "sub_categories": [
                                {"CID": "10", "name": "漢化", "slug": "chinese"},
                                {"CID": "11", "name": "原創", "slug": "original"},
                            ],
                        }
                    ],
                    "blocks": [
                        {"title": "熱門主題", "content": ["巨乳", {"name": "絲襪"}]},
                    ],
                }
            )
        )
    )
    monkeypatch.setattr(jm_adapter, "get_api_client", lambda prefer_auth=True: fake_api)

    with TestClient(main_mod.app) as client:
        r_hot = client.get("/api/v2/discovery/hot-tags")
        assert r_hot.status_code == 200
        assert r_hot.json()["data"]["tags"] == ["純愛", "全彩", "NTR"]

        r_cat = client.get("/api/v2/discovery/categories")
        assert r_cat.status_code == 200
        cat_data = r_cat.json()["data"]
        assert cat_data["categories"][0]["total_albums"] == "12345"
        assert any(s["slug"] == "original" and s["cid"] == "11" for s in cat_data["sub_categories"]["doujin"])
        assert cat_data["blocks"][0]["tags"] == ["巨乳", "絲襪"]

    # 验证 /hot_tags 返回空时回退到分类 blocks
    jm_adapter.reset_clients()
    fake_api_empty = SimpleNamespace(
        req_api=lambda path, **kw: (
            SimpleNamespace(res_data=[])
            if path == "/hot_tags"
            else SimpleNamespace(res_data={"categories": [], "blocks": [{"title": "推薦", "content": ["黑絲", "長篇"]}]})
        )
    )
    monkeypatch.setattr(jm_adapter, "get_api_client", lambda prefer_auth=True: fake_api_empty)
    with TestClient(main_mod.app) as client:
        r_fallback = client.get("/api/v2/discovery/hot-tags")
        assert r_fallback.status_code == 200
        assert r_fallback.json()["data"]["tags"] == ["黑絲", "長篇"]


def test_cloud_tracking_endpoints(tmp_path: Path, monkeypatch):
    from types import SimpleNamespace
    from app.core.config import config_manager
    from app.services.jm_adapter import jm_adapter
    import app.main as main_mod

    config_manager.configure_data_dir(tmp_path / "data")
    jm_adapter.reset_clients()

    state = {
        "tracking": {"1064000": True},
    }

    def fake_req_api(path, get=True, **kw):
        if path == "/album_sertracking" and get:
            aid = str(kw["params"]["id"])
            return SimpleNamespace(res_data=state["tracking"].get(aid, False), decoded_data=str(state["tracking"].get(aid, False)).lower())
        if path == "/album_sertracking" and not get:
            aid = str(kw["data"]["id"])
            state["tracking"][aid] = not state["tracking"].get(aid, False)
            return SimpleNamespace(res_data={"status": "ok"})
        if path == "/album_tracking":
            items = [{"id": aid, "name": f"Book {aid}", "update_at": "1700000000"} for aid, on in state["tracking"].items() if on]
            return SimpleNamespace(res_data={"totalCnt": str(len(items)), "item": items})
        raise AssertionError(f"Unexpected path: {path}")

    fake_client = SimpleNamespace(req_api=fake_req_api)
    monkeypatch.setattr(jm_adapter, "_user_client", fake_client)
    monkeypatch.setattr(jm_adapter, "_api_user_client", fake_client)
    monkeypatch.setattr(jm_adapter, "_username", "tester")
    monkeypatch.setattr(jm_adapter, "_user_impl", "api")

    with TestClient(main_mod.app) as client:
        r_status = client.get("/api/v2/user/tracking/1064000")
        assert r_status.status_code == 200
        assert r_status.json()["data"]["is_tracking"] is True

        r_toggle = client.post("/api/v2/user/tracking/222333")
        assert r_toggle.status_code == 200
        assert r_toggle.json()["data"]["is_tracking"] is True

        r_list = client.get("/api/v2/user/tracking")
        assert r_list.status_code == 200
        assert {it["album_id"] for it in r_list.json()["data"]["items"]} == {"1064000", "222333"}

        r_import = client.post("/api/v2/sync/tracked/import-cloud")
        assert r_import.status_code == 200
        assert r_import.json()["data"]["imported"] == 2
        assert len(client.get("/api/v2/sync/tracked").json()["data"]) == 2


def test_novel_subsystem_and_asset_proxy_ssrf(tmp_path: Path, monkeypatch):
    from types import SimpleNamespace
    from app.core.config import config_manager
    from app.services.jm_adapter import jm_adapter
    import app.main as main_mod

    config_manager.configure_data_dir(tmp_path / "data")
    jm_adapter.reset_clients()

    fav_calls = []

    def fake_req_api(path, get=True, **kw):
        if path == "/novels":
            return SimpleNamespace(
                res_data={
                    "total": 1,
                    "list": [
                        {
                            "id": "8801",
                            "name": "輕小說測試",
                            "author": "作者甲",
                            "image": "https://cdn-msp2.jmapiproxy3.cc/media/novels/8801.jpg",
                            "likes": "12",
                            "last_chapter_title": "第一章",
                        }
                    ],
                }
            )
        if path == "/search_novels":
            return SimpleNamespace(
                res_data={"total": 1, "list": [{"id": "8801", "name": "輕小說測試", "author": "作者甲", "image": "/media/novels/8801.jpg"}]}
            )
        if path == "/novel":
            return SimpleNamespace(
                res_data={
                    "id": "8801",
                    "name": "輕小說測試",
                    "author": "作者甲",
                    "images": "https://cdn-msp2.jmapiproxy3.cc/media/novels/8801.jpg",
                    "description": "<p>簡介&nbsp;測試</p>",
                    "tags": ["純愛"],
                    "likes": "12",
                    "total_views": "100",
                    "is_end": "0",
                    "is_favorite": False,
                    "series": [{"NCID": "9901", "title": "第1章 啟程", "sort": "1"}],
                    "related_list": [],
                    "comment_total": [{"CID": "c1", "username": "u1", "content": "好看", "addtime": "2026"}],
                }
            )
        if path == "/novelchapters":
            return SimpleNamespace(
                res_data={
                    "ncid": "9901",
                    "nid": "8801",
                    "name": "輕小說測試",
                    "title": "第1章 啟程",
                    "content": "<p>第一段。</p><p>第二段。</p>",
                    "related_list": [],
                }
            )
        if path == "/forum":
            assert kw.get("params", {}).get("mode") == "novel"
            return SimpleNamespace(res_data={"total": 46, "list": [{"CID": "c1", "username": "u1", "content": "好評", "addtime": "2026"}]})
        if path in ("/like", "/novel_favorites", "/novel_favorites_folder", "/comment"):
            if get and path == "/novel_favorites":
                return SimpleNamespace(
                    res_data={"count": 1, "total": 1, "list": [{"id": "8801", "name": "輕小說測試"}], "folder_list": [{"FID": "10", "name": "書架A"}]}
                )
            if not get and path in ("/novel_favorites", "/novel_favorites_folder"):
                fav_calls.append((path, kw.get("data")))
            return SimpleNamespace(res_data={"status": "ok", "type": "add"})
        raise AssertionError(f"Unexpected path: {path}")

    fake_client = SimpleNamespace(req_api=fake_req_api)
    monkeypatch.setattr(jm_adapter, "get_api_client", lambda prefer_auth=True: fake_client)
    monkeypatch.setattr(jm_adapter, "_user_client", fake_client)
    monkeypatch.setattr(jm_adapter, "_api_user_client", fake_client)
    monkeypatch.setattr(jm_adapter, "_username", "tester")
    monkeypatch.setattr(jm_adapter, "_user_impl", "api")

    with TestClient(main_mod.app) as client:
        r_list = client.get("/api/v2/novel/list")
        assert r_list.status_code == 200
        assert r_list.json()["data"]["novels"][0]["cover_url"].startswith("/api/v2/media/asset?url=")

        r_search = client.get("/api/v2/novel/search", params={"q": "測試"})
        assert r_search.status_code == 200
        assert len(r_search.json()["data"]["novels"]) == 1

        r_detail = client.get("/api/v2/novel/8801")
        assert r_detail.status_code == 200
        assert r_detail.json()["data"]["description"] == "簡介 測試"
        assert r_detail.json()["data"]["chapters"][0]["ncid"] == "9901"

        r_chap = client.get("/api/v2/novel/chapter/9901", params={"lang": "1"})
        assert r_chap.status_code == 200
        assert r_chap.json()["data"]["paragraphs"] == ["第一段。", "第二段。"]

        assert client.post("/api/v2/novel/8801/like").status_code == 200
        assert client.post("/api/v2/novel/8801/favorite").status_code == 200
        fav_calls.clear()
        assert client.post("/api/v2/novel/8801/favorite", json={"folder_id": "10"}).status_code == 200
        assert fav_calls == [
            ("/novel_favorites", {"nid": "8801"}),
            ("/novel_favorites_folder", {"type": "move", "folder_id": "10", "nid": "8801"}),
        ]
        fav_calls.clear()
        assert client.post(
            "/api/v2/novel/favorites/folder",
            json={"type": "move", "folder_id": "10", "novel_id": "8801"},
        ).status_code == 200
        assert fav_calls == [
            ("/novel_favorites", {"nid": "8801"}),
            ("/novel_favorites_folder", {"type": "move", "folder_id": "10", "nid": "8801"}),
        ]
        r_favs = client.get("/api/v2/novel/favorites")
        assert r_favs.status_code == 200
        assert r_favs.json()["data"]["folders"][0]["folder_id"] == "10"
        fav_calls.clear()
        assert client.post("/api/v2/novel/favorites/folder", json={"type": "add", "folder_name": "新夾"}).status_code == 200
        assert client.post(
            "/api/v2/novel/favorites/folder",
            json={"type": "rename", "folder_id": "10", "folder_name": "改名夾"},
        ).status_code == 200
        assert client.post(
            "/api/v2/novel/favorites/folder",
            json={"type": "del", "folder_id": "10"},
        ).status_code == 200
        assert fav_calls == [
            ("/novel_favorites_folder", {"type": "add", "folder_name": "新夾"}),
            ("/novel_favorites_folder", {"type": "edit", "folder_id": "10", "folder_name": "改名夾"}),
            ("/novel_favorites_folder", {"type": "del", "folder_id": "10"}),
        ]
        assert client.post(
            "/api/v2/novel/favorites/folder",
            json={"type": "invalid", "folder_id": "10"},
        ).status_code == 400
        r_comments = client.get("/api/v2/novel/8801/comments")
        assert r_comments.status_code == 200
        assert r_comments.json()["data"]["total"] == 46
        assert client.post("/api/v2/novel/8801/comments", json={"comment": "讚"}).status_code == 200

        # SSRF 防护测试：拒绝本地回环与私网 IP
        r_ssrf1 = client.get("/api/v2/media/asset", params={"url": "http://127.0.0.1:8800/secret"})
        assert r_ssrf1.status_code == 400
        r_ssrf2 = client.get("/api/v2/media/asset", params={"url": "http://169.254.169.254/latest/meta-data"})
        assert r_ssrf2.status_code == 400

        # 本地书单支持 novel:<id>，且无封面时不伪造漫画 cover URL
        r_shelf = client.post("/api/v2/sync/shelves", json={"shelf_id": "default_local_fav", "name": "本地收藏"})
        assert r_shelf.status_code == 200
        r_add = client.post(
            "/api/v2/sync/shelves/default_local_fav/items",
            json={"album_id": "novel:8801", "title": "測試小說", "author": "作者A", "cover_url": "", "tags": ["輕小說"]},
        )
        assert r_add.status_code == 200
        assert r_add.json()["data"]["cover_url"] == ""
        assert client.get("/api/v2/sync/shelves/by-album/novel:8801").json()["data"] == ["default_local_fav"]


def test_creator_subsystem_endpoints(tmp_path: Path, monkeypatch):
    from types import SimpleNamespace
    from app.core.config import config_manager
    from app.services.jm_adapter import jm_adapter
    import app.main as main_mod

    config_manager.configure_data_dir(tmp_path / "data")
    jm_adapter.reset_clients()

    def fake_req_api(path, get=True, **kw):
        if path == "/creator_author":
            return SimpleNamespace(
                res_data={
                    "status": 200,
                    "data": {
                        "total": 1,
                        "content": [
                            {
                                "id": "501",
                                "author_name": "繪師A",
                                "author_avatar": "https://cdn-msp2.jmapiproxy3.cc/media/avatar/501.jpg",
                                "background_image": "/media/bg/501.jpg",
                                "update_date": "2026-12-01",
                            }
                        ],
                    },
                }
            )
        if path == "/creator_work":
            return SimpleNamespace(
                res_data={
                    "status": 200,
                    "data": {
                        "total": "1",
                        "content": [
                            {
                                "id": "701",
                                "name": "原創圖集",
                                "work_image": "/media/works/701.jpg",
                                "platform_name": "Fanbox",
                                "work_date": "2026-12-10",
                                "author_name": "繪師A",
                                "author_id": "501",
                            }
                        ],
                        "filters": {"lang": ["jp", "zh"], "source": ["Fanbox"]},
                    },
                }
            )
        if path == "/creator_author_work":
            return SimpleNamespace(
                res_data={
                    "data": {
                        "work_title": "繪師A作品",
                        "author_name": "繪師A",
                        "work_date": "2026-12-10",
                        "author_avatar": "/media/avatar/501.jpg",
                        "background_image": "/media/bg/501.jpg",
                        "sponsor": [{"platform_url": "https://example.fanbox.cc", "platform_name": "Fanbox"}],
                        "related_works": [{"id": "701", "work_title": "原創圖集", "work_image": "/media/works/701.jpg"}],
                        "filters": {"lang": ["jp"]},
                    }
                }
            )
        if path == "/creator_work_info":
            return SimpleNamespace(
                res_data={
                    "data": {
                        "work_date": "2026-12-10",
                        "author_name": "繪師A",
                        "work_title": "原創圖集",
                        "related_works": [{"id": "702", "work_title": "關聯圖集", "work_image": "/media/works/702.jpg"}],
                    }
                }
            )
        if path == "/creator_work_info_detail":
            return SimpleNamespace(
                res_data={
                    "id": "701",
                    "name": "原創圖集",
                    "total_page": 2,
                    "content": "<p>感謝支持</p>",
                    "adddt": "2026-12-10",
                    "images": [
                        {"page": 1, "image": "https://cdn-msp2.jmapiproxy3.cc/media/works/701_1.jpg"},
                        {"page": 2, "image": "https://cdn-msp2.jmapiproxy3.cc/media/works/701_2.jpg"},
                    ],
                }
            )
        raise AssertionError(f"Unexpected path: {path}")

    fake_client = SimpleNamespace(req_api=fake_req_api)
    monkeypatch.setattr(jm_adapter, "get_api_client", lambda prefer_auth=True: fake_client)

    with TestClient(main_mod.app) as client:
        r_authors = client.get("/api/v2/creator/authors", params={"page": 1, "q": "繪師"})
        assert r_authors.status_code == 200
        assert r_authors.json()["data"]["authors"][0]["avatar_url"].startswith("/api/v2/media/asset?url=")

        r_works = client.get("/api/v2/creator/works", params={"lang": "jp", "source": "Fanbox"})
        assert r_works.status_code == 200
        assert r_works.json()["data"]["filters"]["lang"] == ["jp", "zh"]

        r_author = client.get("/api/v2/creator/author/501")
        assert r_author.status_code == 200
        assert r_author.json()["data"]["sponsors"][0]["platform_name"] == "Fanbox"

        r_info = client.get("/api/v2/creator/work/701/info")
        assert r_info.status_code == 200
        assert r_info.json()["data"]["related_works"][0]["id"] == "702"

        r_detail = client.get("/api/v2/creator/work/701")
        assert r_detail.status_code == 200
        detail_data = r_detail.json()["data"]
        assert detail_data["content"] == "感謝支持"
        assert detail_data["total_page"] == 2
        assert detail_data["images"][0]["proxy_url"].startswith("/api/v2/media/asset?url=")


def test_comic_favorite_folder_crud_and_validation(tmp_path: Path, monkeypatch):
    from types import SimpleNamespace
    from app.core.config import config_manager
    from app.services.jm_adapter import jm_adapter
    import app.main as main_mod

    config_manager.configure_data_dir(tmp_path / "data")
    jm_adapter.reset_clients()

    folder_calls = []

    def fake_req_api(path, get=True, params=None, data=None, **kw):
        if path == "/album":
            return SimpleNamespace(res_data={"id": (params or {}).get("id"), "is_favorite": False})
        if path == "/favorite":
            folder_calls.append((path, dict(data or {})))
            return SimpleNamespace(res_data={"status": "ok", "type": "add"})
        if path == "/favorite_folder":
            payload = dict(data or {})
            folder_calls.append((path, payload))
            if payload.get("folder_name") == "FAIL":
                return SimpleNamespace(res_data={"status": "fail", "msg": "名稱重複"})
            return SimpleNamespace(res_data={"status": "ok", "msg": "操作完成"})
        raise AssertionError(f"Unexpected path: {path}")

    fake_client = SimpleNamespace(req_api=fake_req_api)
    monkeypatch.setattr(jm_adapter, "_user_client", fake_client)
    monkeypatch.setattr(jm_adapter, "_api_user_client", fake_client)
    monkeypatch.setattr(jm_adapter, "_username", "tester")
    monkeypatch.setattr(jm_adapter, "_user_impl", "api")

    with TestClient(main_mod.app) as client:
        assert client.post(
            "/api/v2/user/favorites/folder",
            json={"type": "add", "folder_name": "收藏夾一"},
        ).status_code == 200
        assert client.post(
            "/api/v2/user/favorites/folder",
            json={"type": "edit", "folder_id": "22", "folder_name": "改名夾"},
        ).status_code == 200
        assert client.post(
            "/api/v2/user/favorites/folder",
            json={"type": "move", "folder_id": "22", "album_id": "1064000"},
        ).status_code == 200
        assert client.post(
            "/api/v2/user/favorites/folder",
            json={"type": "del", "folder_id": "22"},
        ).status_code == 200

        assert folder_calls == [
            ("/favorite_folder", {"type": "add", "folder_name": "收藏夾一"}),
            ("/favorite_folder", {"type": "edit", "folder_id": "22", "folder_name": "改名夾"}),
            ("/favorite", {"aid": "1064000"}),
            ("/favorite_folder", {"type": "move", "folder_id": "22", "aid": "1064000"}),
            ("/favorite_folder", {"type": "del", "folder_id": "22"}),
        ]

        # 校验默认收藏夹禁止删除/改名，以及上游 fail 透传
        assert client.post(
            "/api/v2/user/favorites/folder",
            json={"type": "del", "folder_id": "0"},
        ).status_code == 400
        r_fail = client.post(
            "/api/v2/user/favorites/folder",
            json={"type": "add", "folder_name": "FAIL"},
        )
        assert r_fail.status_code == 500
        assert "名稱重複" in r_fail.json()["detail"]


def test_album_meta_cache_batch_tags_and_lww_sync(tmp_path: Path, monkeypatch):
    from types import SimpleNamespace
    from app.core.config import config_manager
    from app.db.repositories import album_meta_cache_repo
    from app.services.jm_adapter import jm_adapter
    import app.main as main_mod

    config_manager.configure_data_dir(tmp_path / "data")
    jm_adapter._album_tags_mem.clear()
    jm_adapter._tag_enrich_blocked_until = 0.0
    jm_adapter._html_enrich_blocked_until = 0.0

    # 1. 预先写入缓存的一本漫画：列表接口自动回填 tags，批量接口 0 上游请求命中
    album_meta_cache_repo.upsert_many_sync(
        [{"album_id": "1001", "tags": ["純愛", "全彩"], "authors": ["AuthorCached"], "category": "同人"}]
    )

    detail_calls = []

    def fake_get_album_detail(aid: str):
        detail_calls.append(aid)
        if aid == "1003":
            raise RuntimeError("HTTP 429 too many requests")
        return {
            "album_id": aid,
            "title": f"Title {aid}",
            "authors": ["AuthorB"],
            "tags": ["NTR", "重口"] if aid == "1002" else [],
            "category": "",
        }

    monkeypatch.setattr(jm_adapter, "get_album_detail", fake_get_album_detail)

    html_calls = []

    class FakeHtmlClient:
        def categories_filter(self, page, time, category, order_by, sub_category=None):
            html_calls.append((page, category, order_by))
            return SimpleNamespace(
                content=[
                    ("2001", {"name": "HTML Comic 1", "tags": ["偽娘", "短篇"]}),
                    ("2002", {"name": "HTML Comic 2", "tags": []}),
                ],
                total=2,
                page_count=1,
                page_size=20,
            )

    monkeypatch.setattr(jm_adapter, "get_html_client", lambda prefer_auth=False: FakeHtmlClient())

    # 模拟 _hydrate_album_list_tags 回填缓存
    hydrated = jm_adapter._hydrate_album_list_tags(
        [{"album_id": "1001", "title": "A", "author": "", "tags": []}]
    )
    assert hydrated[0]["tags"] == ["純愛", "全彩"]
    assert hydrated[0]["author"] == "AuthorCached"

    with TestClient(main_mod.app) as client:
        # 2. HTML 列表快路径：1 次 HTML 请求拿到整页 tags，不触发单本详情请求
        r_html_batch = client.post(
            "/api/v2/albums/tags",
            json={
                "album_ids": ["1001", "2001", "2002"],
                "fetch_missing": True,
                "html_hint": {"kind": "latest", "page": 1, "page_size": 40},
            },
        )
        assert r_html_batch.status_code == 200
        d_html = r_html_batch.json()["data"]
        assert d_html["tags_map"]["1001"] == ["純愛", "全彩"]
        assert d_html["tags_map"]["2001"] == ["偽娘", "短篇"]
        assert d_html["tags_map"]["2002"] == []
        assert len(html_calls) == 1
        assert detail_calls == []

        # 3. 首页无 html_hint 时走受控并发单本补全，且 1002 补全后落库，再次查询 0 请求
        r_detail_batch = client.post(
            "/api/v2/albums/tags",
            json={"album_ids": ["1001", "1002"], "fetch_missing": True},
        )
        assert r_detail_batch.status_code == 200
        assert r_detail_batch.json()["data"]["tags_map"]["1002"] == ["NTR", "重口"]
        assert detail_calls == ["1002"]

        r_cached_again = client.post(
            "/api/v2/albums/tags",
            json={"album_ids": ["1001", "1002"], "fetch_missing": True},
        )
        assert r_cached_again.status_code == 200
        assert detail_calls == ["1002"]  # 未产生新请求

        # 4. 触发 429 限流熔断（60s），不崩溃且返回 circuit_open=True
        r_429 = client.post(
            "/api/v2/albums/tags",
            json={"album_ids": ["1003"], "fetch_missing": True},
        )
        assert r_429.status_code == 200
        assert r_429.json()["data"]["circuit_open"] is True

        # 5. blocked_tags_updated_at LWW 同步仲裁（防止旧时间戳覆盖新删除）
        r_set_new = client.put(
            "/api/v2/sync/preferences",
            json={"blocked_tags": ["tag:重口"], "blocked_tags_updated_at": 2000},
        )
        assert r_set_new.status_code == 200
        assert r_set_new.json()["data"]["blocked_tags"] == ["tag:重口"]

        r_stale_overwrite = client.put(
            "/api/v2/sync/preferences",
            json={"blocked_tags": ["tag:重口", "NTR"], "blocked_tags_updated_at": 1000},
        )
        assert r_stale_overwrite.status_code == 200
        assert r_stale_overwrite.json()["data"]["blocked_tags"] == ["tag:重口"]

        # updated_at == 0（新设备初始化）不得覆盖服务端已有规则
        r_zero_overwrite = client.put(
            "/api/v2/sync/preferences",
            json={"blocked_tags": [], "blocked_tags_updated_at": 0},
        )
        assert r_zero_overwrite.status_code == 200
        assert r_zero_overwrite.json()["data"]["blocked_tags"] == ["tag:重口"]


def test_asset_proxy_redirect_cookie_and_album_tags_truncation(tmp_path: Path, monkeypatch):
    from types import SimpleNamespace
    from app.core.config import config_manager
    from app.services import image_proxy as proxy_mod
    from app.services.jm_adapter import jm_adapter
    import app.main as main_mod

    config_manager.configure_data_dir(tmp_path / "data")
    jm_adapter.reset_clients()
    jm_adapter._album_tags_mem.clear()
    jm_adapter._tag_enrich_blocked_until = 0.0
    jm_adapter._html_enrich_blocked_until = 0.0
    proxy_mod.image_cache.clear()

    seen_calls = []

    class FakePostman:
        def get(self, url, **kwargs):
            seen_calls.append((url, kwargs))
            if "redirect-local" in url:
                return SimpleNamespace(status_code=302, headers={"location": "http://127.0.0.1:8800/secret"}, content=b"")
            if "html-payload" in url:
                return SimpleNamespace(status_code=200, headers={}, content=b"<html>not-an-image</html>")
            return SimpleNamespace(status_code=200, headers={}, content=_make_png_bytes((10, 20, 30)))

    monkeypatch.setattr(proxy_mod.socket, "getaddrinfo", lambda host, port: [(2, 1, 6, "", ("93.184.216.34", 0))])
    monkeypatch.setattr(jm_adapter, "get_client", lambda prefer_auth=True: SimpleNamespace(postman=FakePostman()))

    with TestClient(main_mod.app) as client:
        # CGNAT 与末尾点域名均拒绝
        assert client.get("/api/v2/media/asset", params={"url": "http://100.64.0.1/a.jpg"}).status_code == 400
        assert client.get("/api/v2/media/asset", params={"url": "http://localhost./a.jpg"}).status_code == 400
        # 302 跳转内网拒绝
        assert client.get("/api/v2/media/asset", params={"url": "https://cdn.example.com/redirect-local.jpg"}).status_code == 400
        # 非图片响应拒绝
        assert client.get("/api/v2/media/asset", params={"url": "https://cdn.example.com/html-payload.jpg"}).status_code == 400
        # 正常图片请求必须 strip cookies 且禁用自动重定向
        r_ok = client.get("/api/v2/media/asset", params={"url": "https://cdn.example.com/ok.png"})
        assert r_ok.status_code == 200
        assert seen_calls[-1][1].get("allow_redirects") is False
        assert seen_calls[-1][1].get("cookies") == {}

        # /albums/tags 跳过 novel: ID，且超过 16 个缺失 ID 时返回 attempted_ids 与 truncated=True
        monkeypatch.setattr(
            jm_adapter,
            "get_album_detail",
            lambda aid: {"album_id": aid, "tags": ["全彩"], "authors": [], "category": ""},
        )
        many_ids = ["novel:8801"] + [str(500000 + i) for i in range(20)]
        r_batch = client.post("/api/v2/albums/tags", json={"album_ids": many_ids, "fetch_missing": True})
        assert r_batch.status_code == 200
        bd = r_batch.json()["data"]
        assert bd["truncated"] is True
        assert len(bd["attempted_ids"]) == 16
        assert "novel:8801" not in bd["tags_map"]
        assert bd["circuit_open"] is False

        # _parse_bool_flag 不得将 {"status": "ok"} 误判为 True
        assert jm_adapter._parse_bool_flag({"status": "ok"}) is False
        assert jm_adapter._parse_bool_flag({"is_tracking": True}) is True

        # import-cloud 在上游未返回 totalCnt 时仍应拉取多页直到空页或重复页
        def fake_cloud_pages(page: int = 1):
            if page == 1:
                return {"items": [{"album_id": "310001", "title": "P1", "cover_url": "", "update_at": ""}], "total": 1, "has_total": False, "page": 1}
            if page == 2:
                return {"items": [{"album_id": "310002", "title": "P2", "cover_url": "", "update_at": ""}], "total": 1, "has_total": False, "page": 2}
            return {"items": [], "total": 0, "has_total": False, "page": page}

        monkeypatch.setattr(jm_adapter, "get_cloud_tracking_list", fake_cloud_pages)
        r_imp = client.post("/api/v2/sync/tracked/import-cloud")
        assert r_imp.status_code == 200
        assert r_imp.json()["data"]["imported"] == 2











