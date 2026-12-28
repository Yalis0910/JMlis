import time
from typing import Any, Dict, List, Optional
from urllib.parse import quote


def asset_proxy_url(raw_url: Any) -> str:
    text = str(raw_url or "").strip()
    if not text:
        return ""
    if text.startswith("/api/v2/media/"):
        return text
    return f"/api/v2/media/asset?url={quote(text, safe='')}"


class JMNovelCreatorMixin:
    """封装 JMComic 移动端 API 的小说与创作者子系统能力。"""

    # ---------- 小说子系统 ----------

    def _normalize_novel_meta(self, node: Dict[str, Any]) -> Dict[str, Any]:
        nid = str(node.get("id") or node.get("nid") or "").strip()
        raw_img = node.get("image") or node.get("pic_s") or node.get("images") or ""
        return {
            "id": nid,
            "name": self._clean_html(node.get("name") or node.get("title") or ""),
            "author": self._clean_html(node.get("author") or ""),
            "cover_url": asset_proxy_url(raw_img),
            "raw_image": str(raw_img or "").strip(),
            "liked": bool(node.get("liked", False)),
            "is_favorite": node.get("is_favorite") if isinstance(node.get("is_favorite"), bool) else None,
            "update_at": str(node.get("update_at") or node.get("chapter_update_at") or "").strip(),
            "likes": str(node.get("likes") or "0"),
            "last_chapter_index": str(node.get("last_chapter_index") or ""),
            "last_chapter_title": self._clean_html(node.get("last_chapter_title") or ""),
        }

    def _normalize_novel_comment_list(self, raw_list: Any) -> List[Dict[str, Any]]:
        comments: List[Dict[str, Any]] = []
        if not isinstance(raw_list, list):
            return comments
        for node in raw_list:
            if not isinstance(node, dict):
                continue
            replies = []
            for rep in node.get("replys") or node.get("replies") or []:
                if not isinstance(rep, dict):
                    continue
                replies.append(
                    {
                        "cid": str(rep.get("CID") or rep.get("cid") or ""),
                        "username": str(rep.get("username") or rep.get("nickname") or ""),
                        "content": self._clean_html(rep.get("content") or rep.get("comment") or ""),
                        "addtime": str(rep.get("addtime") or ""),
                        "photo": str(rep.get("photo") or ""),
                    }
                )
            expinfo = node.get("expinfo") if isinstance(node.get("expinfo"), dict) else {}
            comments.append(
                {
                    "cid": str(node.get("CID") or node.get("cid") or ""),
                    "nid": str(node.get("NID") or node.get("nid") or ""),
                    "ncid": str(node.get("NCID") or node.get("ncid") or ""),
                    "username": str(node.get("username") or node.get("nickname") or ""),
                    "level": expinfo.get("level"),
                    "level_name": str(expinfo.get("level_name") or ""),
                    "content": self._clean_html(node.get("content") or node.get("comment") or ""),
                    "likes": str(node.get("likes") or "0"),
                    "addtime": str(node.get("addtime") or ""),
                    "spoiler": str(node.get("spoiler") or "0") == "1",
                    "replies": replies,
                }
            )
        return comments

    def _get_novel_api_client(self, prefer_auth: bool = True):
        if prefer_auth and getattr(self, "_user_client", None) is not None and hasattr(self, "_get_api_auth_client"):
            try:
                return self._get_api_auth_client()
            except Exception:
                pass
        return self.get_api_client(prefer_auth=prefer_auth)

    def get_novel_list(self, order: str = "mr", page: int = 1) -> Dict[str, Any]:
        o = (order or "mr").strip()
        p = max(1, int(page))
        cache_key = ("novel_list", o, p)
        cached = self._meta_get(cache_key)
        if cached is not None:
            return cached

        client = self.get_api_client()
        resp = client.req_api("/novels", params={"o": o, "t": str(int(time.time())), "page": p})
        data = resp.res_data if isinstance(getattr(resp, "res_data", None), dict) else {}
        raw_list = data.get("list") if isinstance(data.get("list"), list) else []
        novels = [
            meta
            for it in raw_list
            if isinstance(it, dict)
            for meta in (self._normalize_novel_meta(it),)
            if meta["id"]
        ]
        total = self._to_int(data.get("total"), len(novels))
        payload = {
            "novels": novels,
            "total": max(total, len(novels)),
            "page": p,
            "order": o,
        }
        return self._meta_set(cache_key, payload, ttl=120.0)

    def search_novels(self, query: str, page: int = 1) -> Dict[str, Any]:
        q = str(query or "").strip()
        if not q:
            return {"novels": [], "total": 0, "page": 1}
        p = max(1, int(page))
        cache_key = ("novel_search", q, p)
        cached = self._meta_get(cache_key)
        if cached is not None:
            return cached

        client = self.get_api_client()
        resp = client.req_api("/search_novels", params={"search_query": q, "page": p})
        data = resp.res_data if isinstance(getattr(resp, "res_data", None), dict) else {}
        raw_list = data.get("list") if isinstance(data.get("list"), list) else []
        novels = [
            meta
            for it in raw_list
            if isinstance(it, dict)
            for meta in (self._normalize_novel_meta(it),)
            if meta["id"]
        ]
        total = self._to_int(data.get("total"), len(novels))
        payload = {
            "novels": novels,
            "total": max(total, len(novels)),
            "page": p,
        }
        return self._meta_set(cache_key, payload, ttl=120.0)

    def get_novel_detail(self, novel_id: str) -> Dict[str, Any]:
        nid = str(novel_id).strip()
        uname = getattr(self, "_username", "") or ""
        cache_key = ("novel_detail", nid, uname)
        cached = self._meta_get(cache_key)
        if cached is not None:
            return cached

        client = self._get_novel_api_client()
        resp = client.req_api("/novel", params={"nid": nid})
        data = resp.res_data if isinstance(getattr(resp, "res_data", None), dict) else {}

        chapters: List[Dict[str, Any]] = []
        for idx, ch in enumerate(data.get("series") or [], start=1):
            if not isinstance(ch, dict):
                continue
            chapters.append(
                {
                    "ncid": str(ch.get("NCID") or ch.get("ncid") or ch.get("id") or ""),
                    "title": self._clean_html(ch.get("title") or ch.get("name") or f"第 {idx} 章"),
                    "sort": str(ch.get("sort") or idx),
                    "created_at": str(ch.get("created_at") or ""),
                    "status": str(ch.get("status") or ""),
                    "on_at": str(ch.get("on_at") or ""),
                    "buy_nc": str(ch.get("buy_nc") or "0"),
                    "is_need_buy_nc": str(ch.get("is_need_buy_nc") or "0") == "1",
                    "is_need_login": str(ch.get("is_need_login") or "0") == "1",
                    "is_new": bool(ch.get("new", False)),
                    "purchased": bool(ch.get("purchased", False)),
                }
            )

        related = [
            self._normalize_novel_meta(it)
            for it in (data.get("related_list") or [])
            if isinstance(it, dict)
        ]
        tags = [
            self._clean_html(t)
            for t in (data.get("tags") or [])
            if self._clean_html(t)
        ]

        payload = {
            "id": str(data.get("id") or nid),
            "series_id": str(data.get("series_id") or ""),
            "name": self._clean_html(data.get("name") or ""),
            "cover_url": asset_proxy_url(data.get("images") or data.get("image") or ""),
            "addtime": str(data.get("addtime") or ""),
            "description": self._clean_html(data.get("description") or ""),
            "total_views": str(data.get("total_views") or "0"),
            "likes": str(data.get("likes") or "0"),
            "is_end": str(data.get("is_end") or "0") == "1",
            "serial_status": self._clean_html(data.get("serial_status") or ""),
            "author": self._clean_html(data.get("author") or ""),
            "tags": tags,
            "liked": bool(data.get("liked", False)),
            "is_favorite": data.get("is_favorite") if isinstance(data.get("is_favorite"), bool) else None,
            "chapters": chapters,
            "related": related,
            "comments": self._normalize_novel_comment_list(data.get("comment_total")),
        }
        return self._meta_set(cache_key, payload, ttl=180.0)

    def get_novel_chapter(self, chapter_id: str, lang: str = "0") -> Dict[str, Any]:
        ncid = str(chapter_id).strip()
        lang_val = str(lang or "0").strip()
        uname = getattr(self, "_username", "") or ""
        cache_key = ("novel_chapter", ncid, lang_val, uname)
        cached = self._meta_get(cache_key)
        if cached is not None:
            return cached

        client = self._get_novel_api_client()
        resp = client.req_api("/novelchapters", params={"ncid": ncid, "lang": lang_val})
        data = resp.res_data if isinstance(getattr(resp, "res_data", None), dict) else {}

        raw_html = str(data.get("content") or "")
        content_text = self._clean_html(raw_html)
        paragraphs = [p.strip() for p in content_text.split("\n") if p.strip()]
        related = [
            self._normalize_novel_meta(it)
            for it in (data.get("related_list") or [])
            if isinstance(it, dict)
        ]

        payload = {
            "ncid": str(data.get("ncid") or ncid),
            "nid": str(data.get("nid") or ""),
            "name": self._clean_html(data.get("name") or ""),
            "title": self._clean_html(data.get("title") or ""),
            "content_text": content_text,
            "paragraphs": paragraphs,
            "last_chapter_title": self._clean_html(data.get("last_chapter_title") or ""),
            "total_favorites": str(data.get("total_favorites") or "0"),
            "total_views": str(data.get("total_views") or "0"),
            "total_likes": str(data.get("total_likes") or "0"),
            "addtime": str(data.get("addtime") or ""),
            "adddt": str(data.get("adddt") or ""),
            "liked": bool(data.get("liked", False)),
            "is_favorite": data.get("is_favorite") if isinstance(data.get("is_favorite"), bool) else None,
            "related": related,
        }
        if not content_text:
            return payload
        return self._meta_set(cache_key, payload, ttl=300.0)

    def _invalidate_novel_detail_cache(self, novel_id: str) -> None:
        nid = str(novel_id).strip()
        with self._lock:
            cache = getattr(self, "_meta_cache", None)
            if not cache:
                return
            keys = [
                k
                for k, v in cache.items()
                if (len(k) >= 2 and k[0] == "novel_detail" and k[1] == nid)
                or (len(k) >= 1 and k[0] == "novel_chapter" and isinstance(v[1], dict) and str(v[1].get("nid") or "") == nid)
            ]
            for k in keys:
                cache.pop(k, None)

    def toggle_novel_like(self, novel_id: str) -> Dict[str, Any]:
        self._require_auth_client()
        nid = str(novel_id).strip()

        def _do(c):
            resp = c.req_api("/like", get=False, data={"id": nid, "like_type": "novel"})
            return self._extract_and_check_folder_result(resp, "小说点赞操作失败")

        data = self._run_api_with_auth_retry(_do)
        self._invalidate_novel_detail_cache(nid)
        return data if isinstance(data, dict) else {"status": "ok"}

    def _ensure_novel_favorited(self, client, nid: str) -> bool:
        """确保小说处于已云端收藏状态；返回调用前是否已收藏。"""
        was_fav: Optional[bool] = None
        try:
            detail_resp = client.req_api("/novel", params={"nid": nid})
            detail_data = getattr(detail_resp, "res_data", None)
            if isinstance(detail_data, dict) and isinstance(detail_data.get("is_favorite"), bool):
                was_fav = detail_data["is_favorite"]
        except Exception as exc:
            if self._is_auth_exc(exc):
                raise
            was_fav = None

        if was_fav is True:
            return True

        resp = client.req_api("/novel_favorites", get=False, data={"nid": nid})
        data = self._extract_and_check_folder_result(resp, "小说收藏操作失败")
        if str(data.get("type") or "").strip().lower() == "remove":
            # /novel_favorites 为 Toggle 接口；若误触取消收藏则立即补回
            resp2 = client.req_api("/novel_favorites", get=False, data={"nid": nid})
            self._extract_and_check_folder_result(resp2, "小说收藏操作失败")
            return True
        return False

    def toggle_novel_favorite(self, novel_id: str, folder_id: Optional[str] = None) -> Dict[str, Any]:
        self._require_auth_client()
        nid = str(novel_id).strip()
        fid = str(folder_id).strip() if folder_id is not None else ""

        def _do(c):
            if folder_id is None:
                resp = c.req_api("/novel_favorites", get=False, data={"nid": nid})
                return self._extract_and_check_folder_result(resp, "小说收藏操作失败")

            was_fav = self._ensure_novel_favorited(c, nid)
            if (fid and fid != "0") or was_fav:
                target_fid = fid or "0"
                resp_move = c.req_api(
                    "/novel_favorites_folder",
                    get=False,
                    data={"type": "move", "folder_id": target_fid, "nid": nid},
                )
                return self._extract_and_check_folder_result(resp_move, "小说收藏夹移动失败")
            return {"status": "ok"}

        data = self._run_api_with_auth_retry(_do)
        self._invalidate_novel_detail_cache(nid)
        return data if isinstance(data, dict) else {"status": "ok"}

    def get_novel_favorites(self, page: int = 1, folder_id: str = "", order: str = "mr") -> Dict[str, Any]:
        self._require_auth_client()
        p = max(1, int(page))
        params: Dict[str, Any] = {"page": p, "o": order or "mr"}
        if folder_id and folder_id != "0":
            params["folder_id"] = str(folder_id)

        resp = self._run_api_with_auth_retry(lambda c: c.req_api("/novel_favorites", params=params))
        data = resp.res_data if isinstance(getattr(resp, "res_data", None), dict) else {}
        raw_list = data.get("list") if isinstance(data.get("list"), list) else []
        novels = [
            meta
            for it in raw_list
            if isinstance(it, dict)
            for meta in (self._normalize_novel_meta(it),)
            if meta["id"]
        ]
        folders: List[Dict[str, str]] = []
        for f in data.get("folder_list") or []:
            if not isinstance(f, dict):
                continue
            fid = str(f.get("FID") or f.get("fid") or f.get("folder_id") or f.get("id") or "").strip()
            fname = self._clean_html(f.get("name") or f.get("folder_name") or "")
            if fid:
                folders.append({"folder_id": fid, "name": fname or fid})
        total = self._to_int(data.get("total"), len(novels))
        count = self._to_int(data.get("count"), len(novels))
        return {
            "novels": novels,
            "folders": folders,
            "count": count,
            "total": max(total, len(novels)),
            "page": p,
        }

    def manage_novel_favorite_folder(
        self,
        op_type: str,
        folder_id: Optional[str] = None,
        folder_name: Optional[str] = None,
        novel_id: Optional[str] = None,
    ) -> Dict[str, Any]:
        self._require_auth_client()
        op, payload = self._prepare_folder_op_payload(
            op_type,
            item_field="nid",
            folder_id=folder_id,
            folder_name=folder_name,
            item_id=novel_id,
        )
        nid = payload.get("nid", "")

        def _do(c):
            if op == "move" and nid:
                self._ensure_novel_favorited(c, nid)
            resp = c.req_api("/novel_favorites_folder", get=False, data=payload)
            return self._extract_and_check_folder_result(resp, "小说收藏夹操作失败")

        res = self._run_api_with_auth_retry(_do)
        if nid:
            self._invalidate_novel_detail_cache(nid)
        return res

    def get_novel_comments(self, novel_id: str, chapter_id: Optional[str] = None, page: int = 1) -> Dict[str, Any]:
        client = self.get_api_client()
        params: Dict[str, Any] = {"nid": str(novel_id), "mode": "novel", "page": max(1, int(page))}
        if chapter_id:
            params["ncid"] = str(chapter_id)
        resp = client.req_api("/forum", params=params)
        data = resp.res_data if isinstance(getattr(resp, "res_data", None), dict) else {}
        comments = self._normalize_novel_comment_list(data.get("list"))
        return {
            "comments": comments,
            "total": max(self._to_int(data.get("total"), len(comments)), len(comments)),
            "page": max(1, int(page)),
        }

    def post_novel_comment(
        self,
        novel_id: str,
        comment: str,
        parent_comment_id: Optional[str] = None,
        chapter_id: Optional[str] = None,
    ) -> Dict[str, Any]:
        self._require_auth_client()
        nid = str(novel_id).strip()
        text = str(comment or "").strip()
        if not text:
            raise ValueError("评论内容不能为空")
        payload: Dict[str, Any] = {"nid": nid, "comment": text}
        if parent_comment_id:
            payload["comment_id"] = str(parent_comment_id).strip()
        if chapter_id:
            payload["ncid"] = str(chapter_id).strip()

        def _do(c):
            resp = c.req_api("/comment", get=False, data=payload)
            return self._extract_and_check_folder_result(resp, "评论提交失败")

        res = self._run_api_with_auth_retry(_do)
        self._invalidate_novel_detail_cache(nid)
        return res if isinstance(res, dict) else {"status": "ok"}

    # ---------- 创作者子系统 ----------

    def _normalize_creator_work_meta(self, node: Dict[str, Any]) -> Dict[str, Any]:
        raw_img = node.get("work_image") or node.get("image") or ""
        return {
            "id": str(node.get("id") or ""),
            "name": self._clean_html(node.get("name") or node.get("work_title") or ""),
            "cover_url": asset_proxy_url(raw_img),
            "platform_name": str(node.get("platform_name") or ""),
            "work_date": str(node.get("work_date") or ""),
            "author_name": self._clean_html(node.get("author_name") or ""),
            "author_id": str(node.get("author_id") or ""),
        }

    def get_creator_authors(self, page: int = 1, query: str = "") -> Dict[str, Any]:
        p = max(1, int(page))
        q = str(query or "").strip()
        cache_key = ("creator_authors", p, q)
        cached = self._meta_get(cache_key)
        if cached is not None:
            return cached

        client = self.get_api_client()
        params: Dict[str, Any] = {"page": p}
        if q:
            params["search_query"] = q
        resp = client.req_api("/creator_author", params=params)
        root = resp.res_data if isinstance(getattr(resp, "res_data", None), dict) else {}
        data = root.get("data") if isinstance(root.get("data"), dict) else root
        authors: List[Dict[str, Any]] = []
        for node in data.get("content") or []:
            if not isinstance(node, dict):
                continue
            aid = str(node.get("id") or "").strip()
            if not aid:
                continue
            authors.append(
                {
                    "id": aid,
                    "name": self._clean_html(node.get("author_name") or node.get("name") or ""),
                    "avatar_url": asset_proxy_url(node.get("author_avatar") or ""),
                    "background_url": asset_proxy_url(node.get("background_image") or ""),
                    "update_date": str(node.get("update_date") or ""),
                }
            )
        total = self._to_int(data.get("total"), len(authors))
        payload = {"authors": authors, "total": max(total, len(authors)), "page": p}
        return self._meta_set(cache_key, payload, ttl=180.0)

    def get_creator_works(
        self,
        page: int = 1,
        query: str = "",
        lang: str = "",
        source: str = "",
    ) -> Dict[str, Any]:
        p = max(1, int(page))
        q = str(query or "").strip()
        l = str(lang or "").strip()
        s = str(source or "").strip()
        cache_key = ("creator_works", p, q, l, s)
        cached = self._meta_get(cache_key)
        if cached is not None:
            return cached

        client = self.get_api_client()
        params: Dict[str, Any] = {"page": p}
        if q:
            params["search_value"] = q
        if l:
            params["lang"] = l
        if s:
            params["source"] = s
        resp = client.req_api("/creator_work", params=params)
        root = resp.res_data if isinstance(getattr(resp, "res_data", None), dict) else {}
        data = root.get("data") if isinstance(root.get("data"), dict) else root
        works = [
            meta
            for node in (data.get("content") or [])
            if isinstance(node, dict)
            for meta in (self._normalize_creator_work_meta(node),)
            if meta["id"]
        ]
        total = self._to_int(data.get("total"), len(works))
        filters = data.get("filters") if isinstance(data.get("filters"), dict) else {}
        payload = {
            "works": works,
            "total": max(total, len(works)),
            "page": p,
            "filters": filters,
        }
        return self._meta_set(cache_key, payload, ttl=180.0)

    def get_creator_author_works(
        self,
        creator_id: str,
        page: int = 1,
        lang: str = "",
        source: str = "",
    ) -> Dict[str, Any]:
        cid = str(creator_id).strip()
        p = max(1, int(page))
        l = str(lang or "").strip()
        s = str(source or "").strip()
        cache_key = ("creator_author_works", cid, p, l, s)
        cached = self._meta_get(cache_key)
        if cached is not None:
            return cached

        client = self.get_api_client()
        params: Dict[str, Any] = {"id": cid, "page": p}
        if l:
            params["lang"] = l
        if s:
            params["source"] = s
        resp = client.req_api("/creator_author_work", params=params)
        root = resp.res_data if isinstance(getattr(resp, "res_data", None), dict) else {}
        if "error" in root and root.get("error"):
            return {
                "creator_id": cid,
                "author_name": "",
                "work_title": "",
                "work_date": "",
                "avatar_url": "",
                "background_url": "",
                "sponsors": [],
                "works": [],
                "filters": {},
                "error": str(root.get("error")),
            }
        data = root.get("data") if isinstance(root.get("data"), dict) else root
        sponsors = []
        for sp in (data.get("sponsor") or []):
            if not isinstance(sp, dict):
                continue
            raw_sp_url = str(sp.get("platform_url") or "").strip()
            if not (raw_sp_url.startswith("http://") or raw_sp_url.startswith("https://")):
                continue
            sponsors.append(
                {
                    "platform_url": raw_sp_url,
                    "platform_name": str(sp.get("platform_name") or ""),
                }
            )
        related_works = [
            self._normalize_creator_work_meta({**rw, "author_id": cid})
            for rw in (data.get("related_works") or [])
            if isinstance(rw, dict)
        ]
        payload = {
            "creator_id": cid,
            "work_title": self._clean_html(data.get("work_title") or ""),
            "author_name": self._clean_html(data.get("author_name") or ""),
            "work_date": str(data.get("work_date") or ""),
            "avatar_url": asset_proxy_url(data.get("author_avatar") or ""),
            "background_url": asset_proxy_url(data.get("background_image") or ""),
            "sponsors": sponsors,
            "works": related_works,
            "filters": data.get("filters") if isinstance(data.get("filters"), dict) else {},
        }
        return self._meta_set(cache_key, payload, ttl=180.0)

    def get_creator_work_info(self, work_id: str) -> Dict[str, Any]:
        wid = str(work_id).strip()
        client = self.get_api_client()
        resp = client.req_api("/creator_work_info", params={"id": wid})
        root = resp.res_data if isinstance(getattr(resp, "res_data", None), dict) else {}
        data = root.get("data") if isinstance(root.get("data"), dict) else root
        related_works = [
            self._normalize_creator_work_meta(rw)
            for rw in (data.get("related_works") or [])
            if isinstance(rw, dict)
        ]
        return {
            "work_id": wid,
            "work_date": str(data.get("work_date") or ""),
            "author_name": self._clean_html(data.get("author_name") or ""),
            "work_title": self._clean_html(data.get("work_title") or ""),
            "related_works": related_works,
        }

    def get_creator_work_detail(self, work_id: str) -> Dict[str, Any]:
        wid = str(work_id).strip()
        cache_key = ("creator_work_detail", wid)
        cached = self._meta_get(cache_key)
        if cached is not None:
            return cached

        client = self.get_api_client()
        resp = client.req_api("/creator_work_info_detail", params={"id": wid})
        obj = resp.res_data if isinstance(getattr(resp, "res_data", None), dict) else {}
        images: List[Dict[str, Any]] = []
        for idx, img in enumerate(obj.get("images") or [], start=1):
            if not isinstance(img, dict):
                continue
            raw_url = str(img.get("image") or "").strip()
            if not raw_url:
                continue
            images.append(
                {
                    "page": self._to_int(img.get("page"), idx),
                    "raw_url": raw_url,
                    "proxy_url": asset_proxy_url(raw_url),
                }
            )
        payload = {
            "id": str(obj.get("id") or wid),
            "name": self._clean_html(obj.get("name") or ""),
            "total_page": self._to_int(obj.get("total_page"), len(images)),
            "images": images,
            "content": self._clean_html(obj.get("content") or ""),
            "addtime": str(obj.get("addtime") or ""),
            "adddt": str(obj.get("adddt") or ""),
        }
        return self._meta_set(cache_key, payload, ttl=300.0)
