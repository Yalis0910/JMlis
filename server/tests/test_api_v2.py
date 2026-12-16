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
            return SimpleNamespace(status_code=503, text="err", content=b"")
        return SimpleNamespace(status_code=200, text="", content=b"img-bytes")

    monkeypatch.setattr(curl_requests, "get", fake_get)

    with TestClient(app) as client:
        r_probe = client.post("/api/v2/system/domains/probe")
        assert r_probe.status_code == 200
        probe = r_probe.json()["data"]
        assert probe["api"][0]["domain"] == "fast-api.example"
        assert probe["api"][0]["reachable"] is True
        assert probe["api"][1]["reachable"] is False
        assert probe["image"][0]["domain"] == "fast-cdn.example"

    # 还原真实 test_domains 并验证 pin_domain 持久化
    monkeypatch.undo()
    monkeypatch.setattr(JmModuleConfig, "DOMAIN_IMAGE_LIST", ["slow-cdn.example", "fast-cdn.example"])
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


