import asyncio
from collections import OrderedDict
import hashlib
import json
import mimetypes
import os
import re
import shutil
import tempfile
import threading
import time
import zipfile
from pathlib import Path, PurePosixPath
from typing import Any, Dict, List, Optional, Set, Tuple

from app.core.config import config_manager
from app.core.executor import run_blocking
from app.db.repositories import DownloadRepository, LibraryRepository

IMAGE_EXTS = {".jpg", ".jpeg", ".png", ".webp", ".gif", ".avif"}
ARCHIVE_EXTS = {".zip", ".cbz"}
_JM_ID_RE = re.compile(r"(?:^|\D)(\d{5,8})(?:\D|$)")
_PLACEHOLDER_TAGS = {"本地目录", "本地ZIP", "本地CBZ", "本地PDF"}


class _ChapterIndexCache:
    """线程安全的本地书库章节清单缓存，避免翻页时反复遍历文件夹或解析 ZIP 目录。"""

    def __init__(self, max_entries: int = 128) -> None:
        self._max_entries = max_entries
        self._lock = threading.Lock()
        self._entries: "OrderedDict[str, Tuple[Any, List[Dict[str, Any]]]]" = OrderedDict()

    def get(self, key: str, signature: Any) -> Optional[List[Dict[str, Any]]]:
        with self._lock:
            hit = self._entries.get(key)
            if hit and hit[0] == signature:
                self._entries.move_to_end(key)
                return hit[1]
            return None

    def put(self, key: str, signature: Any, chapters: List[Dict[str, Any]]) -> None:
        with self._lock:
            self._entries[key] = (signature, chapters)
            self._entries.move_to_end(key)
            while len(self._entries) > self._max_entries:
                self._entries.popitem(last=False)

    def clear(self) -> None:
        with self._lock:
            self._entries.clear()


_chapter_cache = _ChapterIndexCache(max_entries=128)


def _safe_stat_size(path: Path) -> int:
    try:
        return path.stat().st_size
    except OSError:
        return 0


def _zip_signature(zip_path: Path) -> Tuple[int, int]:
    try:
        st = zip_path.stat()
        return (st.st_mtime_ns, st.st_size)
    except OSError:
        return (0, 0)


def _folder_signature(album_dir: Path) -> Tuple[int, int]:
    """轻量检测目录自身、一层子目录与直接子文件（归档/PDF/元信息）的最新修改时间。"""
    try:
        max_mtime = album_dir.stat().st_mtime_ns
        entries = list(album_dir.iterdir())
    except OSError:
        return (0, 0)
    sub_count = 0
    for entry in entries:
        sub_count += 1
        try:
            is_dir = entry.is_dir()
            is_file = entry.is_file()
        except OSError:
            continue
        if is_dir and not entry.name.startswith("."):
            try:
                mt = entry.stat().st_mtime_ns
                if mt > max_mtime:
                    max_mtime = mt
            except OSError:
                pass
        elif is_file and (
            entry.suffix.lower() in ARCHIVE_EXTS
            or entry.suffix.lower() == ".pdf"
            or entry.name == ".jmlis-meta.json"
        ):
            try:
                mt = entry.stat().st_mtime_ns
                if mt > max_mtime:
                    max_mtime = mt
            except OSError:
                pass
    return (max_mtime, sub_count)


def _inspect_folder_chapters_cached(album_dir: Path, split_direct_images: bool = False) -> List[Dict[str, Any]]:
    key = f"dir:{album_dir}:split={int(split_direct_images)}"
    sig = _folder_signature(album_dir)
    cached = _chapter_cache.get(key, sig)
    if cached is not None:
        return cached
    chapters = _inspect_folder_chapters(album_dir, split_direct_images=split_direct_images)
    _chapter_cache.put(key, sig, chapters)
    return chapters


def _inspect_zip_chapters_cached(zip_path: Path) -> List[Dict[str, Any]]:
    key = f"zip:{zip_path}"
    sig = _zip_signature(zip_path)
    cached = _chapter_cache.get(key, sig)
    if cached is not None:
        return cached
    chapters = _inspect_zip_chapters(zip_path)
    _chapter_cache.put(key, sig, chapters)
    return chapters


def _natural_key(s: str):
    return [int(part) if part.isdigit() else part.lower() for part in re.split(r"(\d+)", s)]


def _extract_album_id(name: str, full_path: Path) -> str:
    m = _JM_ID_RE.search(name)
    if m:
        return m.group(1)
    digest = hashlib.sha1(str(full_path).encode("utf-8")).hexdigest()[:10]
    return f"local_{digest}"


def _is_from_jmlis(
    aid: str,
    meta: Dict[str, Any],
    tags: List[str],
    completed_ids: Optional[Set[str]] = None,
) -> bool:
    """判断本地漫画是否来自 JMLis 下载（或已验证绑定同名 JM 车号），非纯外部导入。"""
    if not str(aid).isdigit():
        return False
    if "from_jmlis" in meta:
        return bool(meta.get("from_jmlis"))
    if completed_ids and str(aid) in completed_ids:
        return True
    if meta and str(meta.get("album_id") or "") == str(aid):
        raw_tags = [str(t) for t in (meta.get("tags") or [])] if isinstance(meta.get("tags"), list) else []
        has_placeholder = bool(raw_tags) and set(raw_tags).issubset(_PLACEHOLDER_TAGS)
        if not has_placeholder:
            return True
    return False


def _meta_file_for_entry(entry: Path) -> Path:
    if entry.is_dir():
        return entry / ".jmlis-meta.json"
    return entry.parent / f".{entry.name}.jmlis-meta.json"


def _read_folder_meta(entry: Path) -> Dict[str, Any]:
    meta_path = _meta_file_for_entry(entry)
    if not meta_path.is_file():
        return {}
    try:
        raw = json.loads(meta_path.read_text(encoding="utf-8"))
        return raw if isinstance(raw, dict) else {}
    except Exception:
        return {}


def _write_entry_meta(entry: Path, meta: Dict[str, Any]) -> None:
    meta_path = _meta_file_for_entry(entry)
    meta_path.write_text(
        json.dumps(meta, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )


def _inspect_archive_dir_chapters(album_dir: Path) -> List[Dict[str, Any]]:
    try:
        raw_entries = list(album_dir.iterdir())
    except OSError:
        return []
    archive_files = sorted(
        [
            p
            for p in raw_entries
            if p.is_file() and not p.name.startswith(".") and p.suffix.lower() in ARCHIVE_EXTS
        ],
        key=lambda p: _natural_key(p.name),
    )
    chapters: List[Dict[str, Any]] = []
    chap_idx = 1
    for zf_path in archive_files:
        try:
            inner = _inspect_zip_chapters_cached(zf_path)
        except (zipfile.BadZipFile, OSError):
            continue
        if not inner:
            continue
        if len(inner) == 1:
            chapters.append(
                {
                    "chapter_id": str(chap_idx),
                    "name": zf_path.stem,
                    "archive": zf_path,
                    "files": inner[0]["files"],
                }
            )
            chap_idx += 1
        else:
            for ic in inner:
                chapters.append(
                    {
                        "chapter_id": str(chap_idx),
                        "name": f"{zf_path.stem} · {ic['name']}",
                        "archive": zf_path,
                        "files": ic["files"],
                    }
                )
                chap_idx += 1
    return chapters


def _inspect_archive_dir_chapters_cached(album_dir: Path) -> List[Dict[str, Any]]:
    key = f"arcdir:{album_dir}"
    sig = _folder_signature(album_dir)
    cached = _chapter_cache.get(key, sig)
    if cached is not None:
        return cached
    chapters = _inspect_archive_dir_chapters(album_dir)
    _chapter_cache.put(key, sig, chapters)
    return chapters


def _inspect_pdf_dir_files(album_dir: Path) -> List[Path]:
    try:
        raw_entries = list(album_dir.iterdir())
    except OSError:
        return []
    return sorted(
        [
            p
            for p in raw_entries
            if p.is_file() and not p.name.startswith(".") and p.suffix.lower() == ".pdf"
        ],
        key=lambda p: _natural_key(p.name),
    )


def _inspect_folder_chapters(album_dir: Path, split_direct_images: bool = False) -> List[Dict[str, Any]]:
    try:
        entries = list(album_dir.iterdir())
    except OSError:
        return []
    direct_imgs = sorted(
        [p for p in entries if p.is_file() and p.suffix.lower() in IMAGE_EXTS],
        key=lambda p: _natural_key(p.name),
    )
    sub_dirs = sorted(
        [d for d in entries if d.is_dir() and not d.name.startswith(".")],
        key=lambda d: _natural_key(d.name),
    )

    chapters: List[Dict[str, Any]] = []
    if direct_imgs and not sub_dirs:
        if split_direct_images and len(direct_imgs) > 1:
            for idx, img in enumerate(direct_imgs, start=1):
                chapters.append({"chapter_id": str(idx), "name": img.stem, "files": [img]})
        else:
            chapters.append({"chapter_id": "1", "name": album_dir.name, "files": direct_imgs})
        return chapters

    for idx, sub in enumerate(sub_dirs, start=1):
        try:
            imgs = sorted(
                [p for p in sub.rglob("*") if p.is_file() and p.suffix.lower() in IMAGE_EXTS],
                key=lambda p: _natural_key(str(p.relative_to(sub))),
            )
        except OSError:
            continue
        if imgs:
            chapters.append({"chapter_id": str(idx), "name": sub.name, "files": imgs})

    if not chapters and direct_imgs:
        chapters.append({"chapter_id": "1", "name": album_dir.name, "files": direct_imgs})

    return chapters


def _inspect_zip_chapters(zip_path: Path) -> List[Dict[str, Any]]:
    with zipfile.ZipFile(zip_path, "r") as zf:
        img_names = sorted(
            [
                n for n in zf.namelist()
                if not n.endswith("/")
                and Path(n).suffix.lower() in IMAGE_EXTS
                and not n.startswith("__MACOSX")
                and not Path(n).name.startswith(".")
            ],
            key=_natural_key,
        )
    if not img_names:
        return []

    # 若图片按一级子目录分组（且存在 >=1 个带子目录的路径），拆分为多章节
    groups: Dict[str, List[str]] = {}
    has_subdirs = any(len(PurePosixPath(n).parts) >= 2 for n in img_names)
    if has_subdirs:
        for n in img_names:
            parts = PurePosixPath(n).parts
            key = parts[0] if len(parts) >= 2 else zip_path.stem
            groups.setdefault(key, []).append(n)
    else:
        groups[zip_path.stem] = img_names

    chapters: List[Dict[str, Any]] = []
    for idx, (chap_name, files) in enumerate(sorted(groups.items(), key=lambda kv: _natural_key(kv[0])), start=1):
        chapters.append({"chapter_id": str(idx), "name": chap_name, "files": files})
    return chapters


def _is_comic_folder(entry: Path) -> bool:
    """判断目录是否为单本漫画（直接含图片，或其子目录为仅含图片/单层图片的章节目录）。"""
    try:
        entries = list(entry.iterdir())
    except OSError:
        return False
    direct_imgs = any(p.is_file() and p.suffix.lower() in IMAGE_EXTS for p in entries)
    if direct_imgs:
        return True
    if (entry / ".jmlis-meta.json").is_file():
        return True
    sub_dirs = [d for d in entries if d.is_dir() and not d.name.startswith(".")]
    if not sub_dirs:
        return False
    # 若任一子目录还包含更深层的“漫画目录”或“归档文件”，则当前目录大概率是作者/分类归档父目录
    sub_entries_list: List[List[Path]] = []
    for sub in sub_dirs:
        try:
            sub_entries = list(sub.iterdir())
        except OSError:
            continue
        sub_entries_list.append(sub_entries)
        sub_has_direct_imgs = any(p.is_file() and p.suffix.lower() in IMAGE_EXTS for p in sub_entries)
        if sub_has_direct_imgs:
            continue
        sub_has_nested = any(
            (c.is_dir() and not c.name.startswith("."))
            or (c.is_file() and (c.suffix.lower() in ARCHIVE_EXTS or c.suffix.lower() == ".pdf"))
            for c in sub_entries
        )
        if sub_has_nested:
            return False
    return any(
        any(p.is_file() and p.suffix.lower() in IMAGE_EXTS for p in sub_entries)
        for sub_entries in sub_entries_list
    )


def _scan_dir_sync(
    base_dir: Path,
    max_depth: int = 3,
    completed_ids: Optional[Set[str]] = None,
) -> List[Dict[str, Any]]:
    if not base_dir.exists():
        return []

    now = int(time.time())
    items: List[Dict[str, Any]] = []
    seen_ids: set[str] = set()

    def _unique_album_id(candidate: str, full_path: Path) -> str:
        if candidate not in seen_ids:
            seen_ids.add(candidate)
            return candidate
        digest = hashlib.sha1(str(full_path).encode("utf-8")).hexdigest()[:8]
        alt = f"{candidate}_{digest}"
        seen_ids.add(alt)
        return alt

    def _walk(cur_dir: Path, depth: int, parent_author: str = "") -> None:
        try:
            entries = sorted(cur_dir.iterdir(), key=lambda p: p.name.lower())
        except OSError:
            return
        for entry in entries:
            if entry.name.startswith("."):
                continue
            try:
                is_dir = entry.is_dir()
                is_file = entry.is_file()
            except OSError:
                continue

            if is_dir:
                if _is_comic_folder(entry) or depth >= max_depth:
                    meta = _read_folder_meta(entry)
                    split_direct = meta.get("package_mode") == "chapter" and meta.get("archive_format") == "long_img"
                    chapters = _inspect_folder_chapters_cached(entry, split_direct_images=split_direct)
                    if chapters:
                        total_pages = sum(len(c["files"]) for c in chapters)
                        first_img = chapters[0]["files"][0]
                        total_size = sum(_safe_stat_size(f) for c in chapters for f in c["files"])
                        aid = _unique_album_id(str(meta.get("album_id") or _extract_album_id(entry.name, entry)), entry)
                        author = str(meta.get("author") or parent_author or "")
                        tags = meta.get("tags") if isinstance(meta.get("tags"), list) and meta.get("tags") else ["本地目录"]
                        tag_list = [str(t) for t in tags]
                        items.append(
                            {
                                "album_id": aid,
                                "title": str(meta.get("title") or entry.name),
                                "author": author,
                                "tags": tag_list,
                                "path": str(entry),
                                "format": "folder",
                                "chapter_count": len(chapters),
                                "page_count": total_pages,
                                "cover_path": str(first_img),
                                "size_bytes": total_size,
                                "from_jmlis": _is_from_jmlis(aid, meta, tag_list, completed_ids),
                                "scanned_at": now,
                            }
                        )
                        continue

                    if meta:
                        arc_chapters = _inspect_archive_dir_chapters_cached(entry)
                        if arc_chapters:
                            total_pages = sum(len(c["files"]) for c in arc_chapters)
                            seen_arcs = {c["archive"] for c in arc_chapters}
                            total_size = sum(_safe_stat_size(p) for p in seen_arcs)
                            aid = _unique_album_id(str(meta.get("album_id") or _extract_album_id(entry.name, entry)), entry)
                            author = str(meta.get("author") or parent_author or "")
                            has_cbz = any(p.suffix.lower() == ".cbz" for p in seen_arcs)
                            default_tag = "本地CBZ" if has_cbz else "本地ZIP"
                            tags = meta.get("tags") if isinstance(meta.get("tags"), list) and meta.get("tags") else [default_tag]
                            tag_list = [str(t) for t in tags]
                            items.append(
                                {
                                    "album_id": aid,
                                    "title": str(meta.get("title") or entry.name),
                                    "author": author,
                                    "tags": tag_list,
                                    "path": str(entry),
                                    "format": "zip",
                                    "chapter_count": len(arc_chapters),
                                    "page_count": total_pages,
                                    "cover_path": "",
                                    "size_bytes": total_size,
                                    "from_jmlis": _is_from_jmlis(aid, meta, tag_list, completed_ids),
                                    "scanned_at": now,
                                }
                            )
                            continue

                        pdf_files = _inspect_pdf_dir_files(entry)
                        if pdf_files:
                            total_size = sum(_safe_stat_size(p) for p in pdf_files)
                            aid = _unique_album_id(str(meta.get("album_id") or _extract_album_id(entry.name, entry)), entry)
                            author = str(meta.get("author") or parent_author or "")
                            tags = meta.get("tags") if isinstance(meta.get("tags"), list) and meta.get("tags") else ["本地PDF"]
                            tag_list = [str(t) for t in tags]
                            items.append(
                                {
                                    "album_id": aid,
                                    "title": str(meta.get("title") or entry.name),
                                    "author": author,
                                    "tags": tag_list,
                                    "path": str(entry),
                                    "format": "pdf",
                                    "chapter_count": len(pdf_files),
                                    "page_count": 0,
                                    "cover_path": "",
                                    "size_bytes": total_size,
                                    "from_jmlis": _is_from_jmlis(aid, meta, tag_list, completed_ids),
                                    "scanned_at": now,
                                }
                            )
                            continue
                else:
                    next_author = parent_author or (entry.name if depth == 1 else "")
                    _walk(entry, depth + 1, parent_author=next_author)

            elif is_file and entry.suffix.lower() in ARCHIVE_EXTS:
                try:
                    chapters = _inspect_zip_chapters_cached(entry)
                    if not chapters:
                        continue
                    meta = _read_folder_meta(entry)
                    total_pages = sum(len(c["files"]) for c in chapters)
                    ext_label = "本地CBZ" if entry.suffix.lower() == ".cbz" else "本地ZIP"
                    tags = meta.get("tags") if isinstance(meta.get("tags"), list) and meta.get("tags") else [ext_label]
                    tag_list = [str(t) for t in tags]
                    aid = _unique_album_id(str(meta.get("album_id") or _extract_album_id(entry.stem, entry)), entry)
                    items.append(
                        {
                            "album_id": aid,
                            "title": str(meta.get("title") or entry.stem),
                            "author": str(meta.get("author") or parent_author),
                            "tags": tag_list,
                            "path": str(entry),
                            "format": "zip",
                            "chapter_count": len(chapters),
                            "page_count": total_pages,
                            "cover_path": chapters[0]["files"][0],
                            "size_bytes": _safe_stat_size(entry),
                            "from_jmlis": _is_from_jmlis(aid, meta, tag_list, completed_ids),
                            "scanned_at": now,
                        }
                    )
                except (zipfile.BadZipFile, OSError):
                    continue

            elif is_file and entry.suffix.lower() == ".pdf":
                meta = _read_folder_meta(entry)
                tags = meta.get("tags") if isinstance(meta.get("tags"), list) and meta.get("tags") else ["本地PDF"]
                tag_list = [str(t) for t in tags]
                aid = _unique_album_id(str(meta.get("album_id") or _extract_album_id(entry.stem, entry)), entry)
                items.append(
                    {
                        "album_id": aid,
                        "title": str(meta.get("title") or entry.stem),
                        "author": str(meta.get("author") or parent_author),
                        "tags": tag_list,
                        "path": str(entry),
                        "format": "pdf",
                        "chapter_count": 1,
                        "page_count": 0,
                        "cover_path": "",
                        "size_bytes": _safe_stat_size(entry),
                        "from_jmlis": _is_from_jmlis(aid, meta, tag_list, completed_ids),
                        "scanned_at": now,
                    }
                )

    _walk(base_dir, 1)
    return items


def cleanup_stale_export_files(max_age_sec: float = 3600.0) -> None:
    """清理临时目录中遗留的 jmlis_* 导出归档。"""
    tmp_dir = Path(tempfile.gettempdir())
    cutoff = time.time() - max_age_sec
    for pat in ("jmlis_*.zip", "jmlis_*.cbz"):
        try:
            for p in tmp_dir.glob(pat):
                try:
                    if p.is_file() and p.stat().st_mtime < cutoff:
                        p.unlink(missing_ok=True)
                except OSError:
                    pass
        except OSError:
            pass


class LocalLibraryService:
    def __init__(self) -> None:
        self.repo = LibraryRepository()
        self._scan_lock_loop: Optional[asyncio.AbstractEventLoop] = None
        self._scan_lock: Optional[asyncio.Lock] = None

    def _get_scan_lock(self) -> asyncio.Lock:
        loop = asyncio.get_running_loop()
        if self._scan_lock is None or self._scan_lock_loop is not loop:
            self._scan_lock = asyncio.Lock()
            self._scan_lock_loop = loop
        return self._scan_lock

    async def scan(self) -> List[Dict[str, Any]]:
        async with self._get_scan_lock():
            await run_blocking(cleanup_stale_export_files)
            _chapter_cache.clear()
            base_dir = Path(config_manager.get_settings().download_dir)
            completed_ids = await DownloadRepository().list_completed_album_ids()
            items = await run_blocking(_scan_dir_sync, base_dir, 3, completed_ids)
            await self.repo.replace_all(items)
            return items

    async def list_items(self) -> List[Dict[str, Any]]:
        return await self.repo.list_items()

    async def get_detail(self, album_id: str) -> Optional[Dict[str, Any]]:
        item = await self.repo.get_item(album_id)
        if not item:
            return None
        path = Path(item["path"])
        if item["format"] == "zip":
            if path.is_dir():
                raw_chapters = await run_blocking(_inspect_archive_dir_chapters_cached, path)
            else:
                raw_chapters = await run_blocking(_inspect_zip_chapters_cached, path)
            chapters = [
                {
                    "chapter_id": c["chapter_id"],
                    "index": idx,
                    "name": c["name"],
                    "page_count": len(c["files"]),
                }
                for idx, c in enumerate(raw_chapters, start=1)
            ]
        elif item["format"] == "pdf":
            if path.is_dir():
                pdf_files = await run_blocking(_inspect_pdf_dir_files, path)
                chapters = [
                    {"chapter_id": str(idx), "index": idx, "name": p.stem, "page_count": 0}
                    for idx, p in enumerate(pdf_files, start=1)
                ]
            else:
                chapters = [{"chapter_id": "1", "index": 1, "name": item["title"], "page_count": 0}]
        else:
            meta = await run_blocking(_read_folder_meta, path)
            split_direct = meta.get("package_mode") == "chapter" and meta.get("archive_format") == "long_img"
            raw_chapters = await run_blocking(_inspect_folder_chapters_cached, path, split_direct)
            chapters = [
                {
                    "chapter_id": c["chapter_id"],
                    "index": idx,
                    "name": c["name"],
                    "page_count": len(c["files"]),
                }
                for idx, c in enumerate(raw_chapters, start=1)
            ]
        return {**item, "chapters": chapters}

    async def get_chapter_pages(self, album_id: str, chapter_id: str = "1") -> List[Dict[str, Any]]:
        item = await self.repo.get_item(album_id)
        if not item:
            raise FileNotFoundError("本地漫画不存在")
        path = Path(item["path"])
        if item["format"] == "pdf":
            return []
        if item["format"] == "zip":
            if path.is_dir():
                chapters = await run_blocking(_inspect_archive_dir_chapters_cached, path)
            else:
                chapters = await run_blocking(_inspect_zip_chapters_cached, path)
            target = next((c for c in chapters if c["chapter_id"] == str(chapter_id)), None)
            if not target:
                raise FileNotFoundError("本地章节不存在")
            return [
                {
                    "index": idx + 1,
                    "filename": Path(name).name,
                    "url": f"/api/v2/library/{album_id}/page/{chapter_id}/{idx}",
                }
                for idx, name in enumerate(target["files"])
            ]

        meta = await run_blocking(_read_folder_meta, path)
        split_direct = meta.get("package_mode") == "chapter" and meta.get("archive_format") == "long_img"
        chapters = await run_blocking(_inspect_folder_chapters_cached, path, split_direct)
        target = next((c for c in chapters if c["chapter_id"] == str(chapter_id)), None)
        if not target:
            raise FileNotFoundError("本地章节不存在")
        return [
            {
                "index": idx + 1,
                "filename": f.name,
                "url": f"/api/v2/library/{album_id}/page/{chapter_id}/{idx}",
            }
            for idx, f in enumerate(target["files"])
        ]

    async def read_page_bytes(self, album_id: str, chapter_id: str, page_index: int) -> Tuple[bytes, str]:
        item = await self.repo.get_item(album_id)
        if not item:
            raise FileNotFoundError("本地漫画不存在")
        path = Path(item["path"])

        if item["format"] == "zip":
            if path.is_dir():
                chapters = await run_blocking(_inspect_archive_dir_chapters_cached, path)
            else:
                chapters = await run_blocking(_inspect_zip_chapters_cached, path)
            target = next((c for c in chapters if c["chapter_id"] == str(chapter_id)), None)
            if not target or page_index < 0 or page_index >= len(target["files"]):
                raise IndexError("页码越界")
            name = target["files"][page_index]
            archive_path = target.get("archive", path)

            def _read_zip():
                with zipfile.ZipFile(archive_path, "r") as zf:
                    mime = mimetypes.guess_type(name)[0] or "image/webp"
                    return zf.read(name), mime

            return await run_blocking(_read_zip)

        meta = await run_blocking(_read_folder_meta, path)
        split_direct = meta.get("package_mode") == "chapter" and meta.get("archive_format") == "long_img"
        chapters = await run_blocking(_inspect_folder_chapters_cached, path, split_direct)
        target = next((c for c in chapters if c["chapter_id"] == str(chapter_id)), None)
        if not target or page_index < 0 or page_index >= len(target["files"]):
            raise FileNotFoundError("本地页面不存在")
        img_path = target["files"][page_index]
        mime = mimetypes.guess_type(img_path.name)[0] or "image/webp"
        return await run_blocking(img_path.read_bytes), mime

    async def read_cover_bytes(self, album_id: str) -> Tuple[bytes, str]:
        item = await self.repo.get_item(album_id)
        if not item:
            raise FileNotFoundError("本地漫画不存在")
        if item["format"] == "pdf":
            raise FileNotFoundError("PDF 暂无封面缩略图")
        if item["format"] == "zip":
            return await self.read_page_bytes(album_id, "1", 0)
        cover_path = Path(item["cover_path"])
        if not cover_path.exists():
            raise FileNotFoundError("本地封面不存在")
        mime = mimetypes.guess_type(cover_path.name)[0] or "image/webp"
        return await run_blocking(cover_path.read_bytes), mime

    async def prepare_export(
        self,
        album_id: str,
        export_format: str = "zip",
        chapter_id: Optional[str] = None,
    ) -> Tuple[Path, str, str, bool]:
        """准备导出文件，返回 (file_path, filename, media_type, is_temp)。"""
        fmt = "cbz" if str(export_format).lower() == "cbz" else "zip"
        item = await self.repo.get_item(album_id)
        if not item:
            raise FileNotFoundError("本地漫画不存在")
        path = Path(item["path"])
        if not path.exists():
            raise FileNotFoundError("源文件已不存在")

        safe_title = re.sub(r'[\\/:*?"<>|]+', "_", item["title"] or f"JM{album_id}").strip() or f"JM{album_id}"

        if item["format"] == "pdf":
            if path.is_file():
                return path, path.name, "application/pdf", False
            pdf_files = await run_blocking(_inspect_pdf_dir_files, path)
            if not pdf_files:
                raise FileNotFoundError("本地 PDF 文件不存在")
            if chapter_id is not None:
                try:
                    idx = int(str(chapter_id)) - 1
                except ValueError as exc:
                    raise FileNotFoundError("章节不存在") from exc
                if idx < 0 or idx >= len(pdf_files):
                    raise FileNotFoundError("章节不存在")
                target_pdf = pdf_files[idx]
                return target_pdf, target_pdf.name, "application/pdf", False
            if len(pdf_files) == 1:
                return pdf_files[0], pdf_files[0].name, "application/pdf", False

            def _make_pdf_bundle() -> Path:
                fd, tmp_name = tempfile.mkstemp(prefix=f"jmlis_{album_id}_", suffix=".zip")
                os.close(fd)
                tmp_path = Path(tmp_name)
                try:
                    with zipfile.ZipFile(tmp_path, "w", compression=zipfile.ZIP_STORED) as zf:
                        for p in pdf_files:
                            zf.write(p, arcname=p.name)
                    return tmp_path
                except Exception:
                    try:
                        tmp_path.unlink(missing_ok=True)
                    except OSError:
                        pass
                    raise

            tmp_pdf_zip = await run_blocking(_make_pdf_bundle)
            return tmp_pdf_zip, f"{safe_title}.zip", "application/zip", True

        if item["format"] == "zip":
            if path.is_file():
                if fmt == "cbz" and path.suffix.lower() != ".cbz":
                    return path, f"{path.stem}.cbz", "application/vnd.comicbook+zip", False
                if fmt == "zip" and path.suffix.lower() == ".cbz":
                    return path, f"{path.stem}.zip", "application/zip", False
                media_type = "application/vnd.comicbook+zip" if fmt == "cbz" else "application/zip"
                return path, path.name, media_type, False

            chapters = await run_blocking(_inspect_archive_dir_chapters_cached, path)
            if not chapters:
                raise FileNotFoundError("本地归档章节不存在")
            if chapter_id is not None:
                target = next((c for c in chapters if c["chapter_id"] == str(chapter_id)), None)
                if not target:
                    raise FileNotFoundError("章节不存在")
                arc_path = target["archive"]
                media_type = "application/vnd.comicbook+zip" if arc_path.suffix.lower() == ".cbz" else "application/zip"
                return arc_path, arc_path.name, media_type, False

            def _make_merged_archive() -> Path:
                suffix = f".{fmt}"
                fd, tmp_name = tempfile.mkstemp(prefix=f"jmlis_{album_id}_", suffix=suffix)
                os.close(fd)
                tmp_path = Path(tmp_name)
                try:
                    with zipfile.ZipFile(tmp_path, "w", compression=zipfile.ZIP_STORED) as out_zf:
                        for chap in chapters:
                            arc_path = chap["archive"]
                            chap_dir = re.sub(r'[\\/:*?"<>|]+', "_", chap["name"]).strip() or chap["chapter_id"]
                            with zipfile.ZipFile(arc_path, "r") as in_zf:
                                for member in chap["files"]:
                                    out_zf.writestr(f"{chap_dir}/{Path(member).name}", in_zf.read(member))
                    return tmp_path
                except Exception:
                    try:
                        tmp_path.unlink(missing_ok=True)
                    except OSError:
                        pass
                    raise

            tmp_merged = await run_blocking(_make_merged_archive)
            media_type = "application/vnd.comicbook+zip" if fmt == "cbz" else "application/zip"
            return tmp_merged, f"{safe_title}.{fmt}", media_type, True

        def _make_temp_zip() -> Path:
            suffix = f".{fmt}"
            fd, tmp_name = tempfile.mkstemp(prefix=f"jmlis_{album_id}_", suffix=suffix)
            os.close(fd)
            tmp_path = Path(tmp_name)
            try:
                with zipfile.ZipFile(tmp_path, "w", compression=zipfile.ZIP_STORED) as zf:
                    for p in sorted(path.rglob("*"), key=lambda x: _natural_key(str(x))):
                        if p.is_file() and not p.name.startswith(".") and p.suffix.lower() in IMAGE_EXTS:
                            zf.write(p, arcname=str(p.relative_to(path)))
                return tmp_path
            except Exception:
                try:
                    tmp_path.unlink(missing_ok=True)
                except OSError:
                    pass
                raise

        tmp_zip = await run_blocking(_make_temp_zip)
        media_type = "application/vnd.comicbook+zip" if fmt == "cbz" else "application/zip"
        return tmp_zip, f"{safe_title}.{fmt}", media_type, True

    async def update_metadata(
        self,
        album_id: str,
        title: Optional[str] = None,
        author: Optional[str] = None,
        tags: Optional[List[str]] = None,
        from_jmlis: Optional[bool] = None,
    ) -> Dict[str, Any]:
        item = await self.repo.get_item(album_id)
        if not item:
            raise FileNotFoundError("本地漫画不存在")
        entry = Path(item["path"])
        existing_meta = await run_blocking(_read_folder_meta, entry) if entry.exists() else {}
        next_title = (title if title is not None else item.get("title") or "").strip() or item.get("title") or album_id
        next_author = (author if author is not None else item.get("author") or "").strip()
        next_tags = [str(t).strip() for t in (tags if tags is not None else item.get("tags") or []) if str(t).strip()]
        if from_jmlis is not None:
            next_from_jmlis = bool(from_jmlis) and str(album_id).isdigit()
        elif "from_jmlis" in existing_meta:
            next_from_jmlis = bool(existing_meta.get("from_jmlis")) and str(album_id).isdigit()
        elif item.get("from_jmlis") is not None:
            next_from_jmlis = bool(item.get("from_jmlis")) and str(album_id).isdigit()
        else:
            next_from_jmlis = _is_from_jmlis(str(album_id), existing_meta, next_tags)

        if entry.exists():
            payload = {
                **existing_meta,
                "album_id": str(existing_meta.get("album_id") or album_id),
                "title": next_title,
                "author": next_author,
                "tags": next_tags,
                "from_jmlis": next_from_jmlis,
            }
            await run_blocking(_write_entry_meta, entry, payload)
        updated = await self.repo.update_item_meta(
            album_id,
            next_title,
            next_author,
            next_tags,
            from_jmlis=next_from_jmlis,
        )
        return updated or {
            **item,
            "title": next_title,
            "author": next_author,
            "tags": next_tags,
            "from_jmlis": next_from_jmlis,
        }

    async def scrape_metadata(self, album_id: str, jm_album_id: Optional[str] = None) -> Dict[str, Any]:
        from app.services.jm_adapter import jm_adapter

        item = await self.repo.get_item(album_id)
        if not item:
            raise FileNotFoundError("本地漫画不存在")
        candidate = (jm_album_id or "").strip()
        if not candidate:
            if str(album_id).isdigit():
                candidate = str(album_id)
            else:
                m = _JM_ID_RE.search(item.get("title") or "")
                if m:
                    candidate = m.group(1)
        if not candidate or not candidate.isdigit():
            raise ValueError("无法识别 JM 车号，请手动输入有效的纯数字 JM ID")

        detail = await run_blocking(jm_adapter.get_album_detail, candidate)
        title = str(detail.get("title") or item.get("title") or f"JM{candidate}").strip()
        authors = detail.get("authors") or []
        author_str = ", ".join(str(a) for a in authors if a) if isinstance(authors, list) else str(authors or "")
        tags = [str(t) for t in (detail.get("tags") or []) if t]
        matched_jm_id = str(candidate) == str(album_id) and str(album_id).isdigit()
        return await self.update_metadata(
            album_id,
            title=title,
            author=author_str,
            tags=tags,
            from_jmlis=True if matched_jm_id else None,
        )

    async def delete_item(self, album_id: str, remove_files: bool = False) -> None:
        item = await self.repo.get_item(album_id)
        if item and remove_files:
            path = Path(item["path"])
            if path.is_dir():
                await run_blocking(shutil.rmtree, path, True)
            elif path.is_file():
                sidecar = _meta_file_for_entry(path)
                sidecar.unlink(missing_ok=True)
                path.unlink(missing_ok=True)
        await self.repo.delete_item(album_id)
        _chapter_cache.clear()


library_service = LocalLibraryService()
