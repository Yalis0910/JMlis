import asyncio
from collections import deque
import json
import logging
from pathlib import Path
import threading
import time
import uuid
from typing import Any, Deque, Dict, List, Optional, Set

from jmcomic import download_album, download_photo
from jmcomic.jm_option import JmModuleConfig
from jmcomic.jm_plugin import JmOptionPlugin

from app.core.config import config_manager
from app.db.repositories import DownloadRepository
from app.services.library_service import _write_entry_meta, library_service

logger = logging.getLogger("jm_panel.download")


def _cleanup_empty_download_artifacts(base_dir: Path, album_dir: Optional[Path] = None, exported_files: Optional[List[Path]] = None) -> None:
    """清理失败或空下载遗留的空目录与空归档文件。"""
    import zipfile

    for fp in exported_files or []:
        try:
            if not fp.is_file():
                continue
            is_empty = fp.stat().st_size == 0
            if not is_empty and fp.suffix.lower() in (".zip", ".cbz"):
                try:
                    with zipfile.ZipFile(fp, "r") as zf:
                        is_empty = len(zf.namelist()) == 0
                except zipfile.BadZipFile:
                    is_empty = True
            if is_empty:
                fp.unlink(missing_ok=True)
        except OSError:
            pass

    if album_dir is not None:
        try:
            if album_dir.is_dir():
                for sub in list(album_dir.iterdir()):
                    if sub.is_dir() and not sub.name.startswith(".") and not any(sub.iterdir()):
                        sub.rmdir()
            if album_dir.resolve() != base_dir.resolve() and album_dir.is_dir():
                if not any(album_dir.iterdir()):
                    album_dir.rmdir()
        except OSError:
            pass

    try:
        if base_dir.is_dir():
            for child in list(base_dir.iterdir()):
                if child.is_dir() and not child.name.startswith(".") and not any(child.iterdir()):
                    child.rmdir()
    except OSError:
        pass


def _copy_photo_sources(target_photo: Any, source_photo: Any) -> None:
    target_photo.page_arr = list(getattr(source_photo, "page_arr", None) or [])
    target_photo.data_original_domain = getattr(source_photo, "data_original_domain", None)
    if hasattr(source_photo, "data_original_0"):
        target_photo.data_original_0 = getattr(source_photo, "data_original_0", None)
    if hasattr(source_photo, "data_original_query_params"):
        target_photo.data_original_query_params = getattr(source_photo, "data_original_query_params", None)
    if not getattr(target_photo, "scramble_id", None) and getattr(source_photo, "scramble_id", None):
        target_photo.scramble_id = source_photo.scramble_id


def _resolve_plugin_stop_event(option: Any, mgr: Optional["DownloadManager"], task_id: str) -> Optional[threading.Event]:
    ev = getattr(option, "_panel_stop_event", None)
    if ev is not None:
        return ev
    if mgr and task_id:
        return mgr.get_stop_event(task_id)
    return None


class _CancelCheckPlugin(JmOptionPlugin):
    plugin_key = "_panel_cancel_check"

    def invoke(self, image=None, downloader=None, **kwargs):
        mgr: Optional[DownloadManager] = getattr(self.option, "_panel_mgr", None)
        task_id: str = getattr(self.option, "_panel_task_id", "")
        stop_event = _resolve_plugin_stop_event(self.option, mgr, task_id)
        if stop_event and stop_event.is_set():
            raise RuntimeError("cancelled")


class _PhotoFallbackPlugin(JmOptionPlugin):
    plugin_key = "_panel_photo_fallback"

    def invoke(self, photo=None, downloader=None, **kwargs):
        mgr: Optional[DownloadManager] = getattr(self.option, "_panel_mgr", None)
        task_id: str = getattr(self.option, "_panel_task_id", "")
        stop_event = _resolve_plugin_stop_event(self.option, mgr, task_id)
        if stop_event and stop_event.is_set():
            raise RuntimeError("cancelled")
        if photo is None or len(photo) > 0:
            return

        from app.services.jm_adapter import jm_adapter

        fallback = jm_adapter.fetch_nonempty_photo_detail(
            str(photo.photo_id),
            client=getattr(downloader, "client", None),
            fetch_album=False,
            fetch_scramble_id=True,
        )
        if len(fallback) > 0:
            _copy_photo_sources(photo, fallback)
            if hasattr(self.option, "_panel_lock"):
                with self.option._panel_lock:
                    self.option._panel_total = max(int(getattr(self.option, "_panel_total", 1) or 1), len(photo))


class _ProgressPlugin(JmOptionPlugin):
    plugin_key = "_panel_progress"

    def invoke(self, image=None, downloader=None, **kwargs):
        if image is None:
            return
        mgr: DownloadManager = getattr(self.option, "_panel_mgr", None)
        task_id: str = getattr(self.option, "_panel_task_id", "")
        if not mgr or not task_id:
            return

        stop_event = _resolve_plugin_stop_event(self.option, mgr, task_id)
        if stop_event and stop_event.is_set():
            raise RuntimeError("cancelled")

        photo = image.from_photo
        album = photo.from_album
        with self.option._panel_lock:
            self.option._panel_completed += 1
            mgr._on_worker_progress(
                task_id=task_id,
                completed=self.option._panel_completed,
                total=self.option._panel_total,
                chapter_index=getattr(photo, "index", 1),
                total_chapters=len(album) if album else 1,
            )


class DownloadManager:
    def __init__(self) -> None:
        self.repo = DownloadRepository()
        self._lock = threading.RLock()
        self._cond = threading.Condition(self._lock)
        self._tasks: Dict[str, Dict[str, Any]] = {}
        self._queue: Deque[str] = deque()
        self._active_workers: int = 0
        self._active_task_ids: Set[str] = set()
        self._dispatcher_started: bool = False
        self._stop_events: Dict[str, threading.Event] = {}
        self._thread_local = threading.local()
        self._loop: Optional[asyncio.AbstractEventLoop] = None
        self._subscribers: Set[asyncio.Queue] = set()
        self._last_persist_at: Dict[str, float] = {}

    def _ensure_dispatcher(self) -> None:
        with self._lock:
            if self._dispatcher_started:
                return
            self._dispatcher_started = True
            t = threading.Thread(
                target=self._dispatcher_loop,
                daemon=True,
                name="dl-dispatcher",
            )
            t.start()

    def _dispatcher_loop(self) -> None:
        try:
            while True:
                task_tuple = None
                try:
                    with self._cond:
                        while True:
                            max_conc = max(1, int(config_manager.get_settings().max_concurrent_downloads))
                            if self._queue and self._active_workers < max_conc:
                                deferred: List[str] = []
                                while self._queue:
                                    tid = self._queue.popleft()
                                    t = self._tasks.get(tid)
                                    if not t or t.get("status") != "pending":
                                        continue
                                    if tid in self._active_task_ids:
                                        deferred.append(tid)
                                        continue
                                    t["status"] = "running"
                                    t["updated_at"] = time.time()
                                    snap = dict(t)
                                    self._active_workers += 1
                                    self._active_task_ids.add(tid)
                                    stop_ev = self._stop_events.get(tid)
                                    if stop_ev is None:
                                        stop_ev = threading.Event()
                                        self._stop_events[tid] = stop_ev
                                    task_tuple = (
                                        tid,
                                        str(t["album_id"]),
                                        str(t["download_type"]),
                                        str(t["photo_id"]) if t.get("photo_id") else None,
                                        snap,
                                        stop_ev,
                                    )
                                    break
                                if deferred:
                                    for d_tid in reversed(deferred):
                                        self._queue.appendleft(d_tid)
                            if task_tuple is not None:
                                break
                            self._cond.wait(timeout=1.0)
                except Exception as exc:
                    logger.exception("下载分发器等待/取任务异常: %s", exc)
                    time.sleep(1.0)
                    continue

                tid, album_id, dl_type, photo_id, snap, stop_ev = task_tuple
                try:
                    self._persist_async(snap)
                except Exception as exc:
                    logger.warning("下载任务状态异步持久化失败 (%s): %s", tid, exc)
                try:
                    self._broadcast("task_update", snap)
                except Exception as exc:
                    logger.warning("下载任务广播失败 (%s): %s", tid, exc)
                try:
                    worker = threading.Thread(
                        target=self._worker_wrapper,
                        args=(tid, album_id, dl_type, photo_id, stop_ev),
                        daemon=True,
                        name=f"dl-{tid}",
                    )
                    worker.start()
                except Exception as exc:
                    logger.exception("启动下载工作线程失败 (%s): %s", tid, exc)
                    with self._cond:
                        self._active_task_ids.discard(tid)
                        self._active_workers = max(0, self._active_workers - 1)
                        t = self._tasks.get(tid)
                        if t:
                            t["status"] = "failed"
                            t["error"] = f"启动下载线程失败: {exc}"
                            t["updated_at"] = time.time()
                            fail_snap = dict(t)
                        else:
                            fail_snap = None
                        self._cond.notify_all()
                    if fail_snap:
                        try:
                            self._persist_async(fail_snap)
                            self._broadcast("task_update", fail_snap)
                        except Exception:
                            pass
        finally:
            with self._lock:
                self._dispatcher_started = False

    def _worker_wrapper(
        self,
        task_id: str,
        album_id: str,
        download_type: str,
        photo_id: Optional[str],
        stop_ev: Optional[threading.Event] = None,
    ) -> None:
        self._thread_local.stop_event = stop_ev
        try:
            self._worker_run(task_id, album_id, download_type, photo_id)
        finally:
            self._thread_local.stop_event = None
            with self._cond:
                self._active_task_ids.discard(task_id)
                self._active_workers = max(0, self._active_workers - 1)
                self._cond.notify_all()

    async def startup(self, start_dispatcher: bool = True) -> None:
        self._loop = asyncio.get_running_loop()
        await self.repo.mark_interrupted_on_boot()
        rows = await self.repo.list_tasks()
        pending_rows = [r for r in rows if r.get("status") == "pending"]
        pending_rows.sort(key=lambda r: float(r.get("created_at") or 0))
        with self._lock:
            for r in rows:
                self._tasks[r["task_id"]] = r
            for r in pending_rows:
                tid = r["task_id"]
                if tid not in self._queue:
                    self._queue.append(tid)
                    self._stop_events[tid] = threading.Event()
        if start_dispatcher:
            self.start_dispatcher()

    def start_dispatcher(self) -> None:
        self._ensure_dispatcher()

    def subscribe(self) -> asyncio.Queue:
        q: asyncio.Queue = asyncio.Queue(maxsize=64)
        self._subscribers.add(q)
        return q

    def unsubscribe(self, q: asyncio.Queue) -> None:
        self._subscribers.discard(q)

    def _broadcast(self, event_type: str, payload: Any) -> None:
        if not self._loop or not self._subscribers:
            return
        msg = {"event": event_type, "data": payload}

        def _push():
            for q in list(self._subscribers):
                if q.full():
                    try:
                        q.get_nowait()
                    except asyncio.QueueEmpty:
                        pass
                try:
                    q.put_nowait(msg)
                except asyncio.QueueFull:
                    pass

        self._loop.call_soon_threadsafe(_push)

    def get_stop_event(self, task_id: str) -> Optional[threading.Event]:
        with self._lock:
            return self._stop_events.get(task_id)

    async def list_tasks(self) -> List[Dict[str, Any]]:
        with self._lock:
            tasks = list(self._tasks.values())
        tasks.sort(key=lambda t: t.get("created_at", 0), reverse=True)
        return tasks

    async def get_task(self, task_id: str) -> Optional[Dict[str, Any]]:
        with self._lock:
            return self._tasks.get(task_id)

    async def start_download(
        self,
        album_id: str,
        download_type: str = "folder",
        photo_id: Optional[str] = None,
        package_mode: str = "album",
    ) -> Dict[str, Any]:
        if download_type not in ("folder", "zip", "cbz", "pdf", "long_img"):
            raise ValueError("download_type 必须是 folder/zip/cbz/pdf/long_img")
        norm_pkg_mode = str(package_mode or "album").strip().lower()
        if norm_pkg_mode not in ("album", "chapter"):
            raise ValueError("package_mode 必须是 album 或 chapter")

        if self._loop is None:
            self._loop = asyncio.get_running_loop()
        self._ensure_dispatcher()

        norm_album = str(album_id).strip()
        norm_photo = str(photo_id).strip() if photo_id else None
        if not norm_album:
            raise ValueError("album_id 不能为空")
        if download_type == "folder" or norm_photo is not None:
            norm_pkg_mode = "album"

        with self._cond:
            for existing in self._tasks.values():
                if (
                    existing.get("status") in ("pending", "running")
                    and str(existing.get("album_id")) == norm_album
                    and (existing.get("photo_id") or None) == norm_photo
                    and existing.get("download_type") == download_type
                    and (existing.get("package_mode") or "album") == norm_pkg_mode
                ):
                    dup = dict(existing)
                    dup["_deduplicated"] = True
                    return dup

            now = time.time()
            task_id = uuid.uuid4().hex[:12]
            task = {
                "task_id": task_id,
                "album_id": norm_album,
                "photo_id": norm_photo,
                "title": "",
                "status": "pending",
                "download_type": download_type,
                "package_mode": norm_pkg_mode,
                "progress": 0,
                "completed_count": 0,
                "total_count": 0,
                "current_chapter_index": 0,
                "total_chapters": 0,
                "output_path": "",
                "error": None,
                "created_at": now,
                "updated_at": now,
            }
            self._tasks[task_id] = task
            self._stop_events[task_id] = threading.Event()
            snap = dict(task)
        await self.repo.upsert_task(snap)
        with self._cond:
            cur = self._tasks.get(task_id)
            if cur and cur.get("status") == "pending" and task_id not in self._queue:
                self._queue.append(task_id)
                self._cond.notify_all()
        self._broadcast("task_update", snap)
        return snap

    async def start_batch_download(
        self,
        items: List[Dict[str, Optional[str]]],
        default_download_type: str = "folder",
        default_package_mode: str = "album",
    ) -> List[Dict[str, Any]]:
        results: List[Dict[str, Any]] = []
        for item in items:
            aid = str(item.get("album_id") or "").strip()
            if not aid:
                continue
            dl_type = str(item.get("download_type") or default_download_type or "folder")
            pkg_mode = str(item.get("package_mode") or default_package_mode or "album")
            pid = item.get("photo_id")
            t = await self.start_download(
                album_id=aid,
                download_type=dl_type,
                photo_id=pid,
                package_mode=pkg_mode,
            )
            t.pop("_deduplicated", None)
            results.append(t)
        return results

    async def retry_task(self, task_id: str) -> Dict[str, Any]:
        self._ensure_dispatcher()
        with self._cond:
            task = self._tasks.get(task_id)
            if not task:
                raise KeyError("任务不存在")
            if task["status"] in ("running", "pending"):
                return dict(task)
            task["status"] = "pending"
            task["progress"] = 0
            task["completed_count"] = 0
            task["error"] = None
            task["updated_at"] = time.time()
            self._stop_events[task_id] = threading.Event()
            snap = dict(task)
        await self.repo.upsert_task(snap)
        with self._cond:
            cur = self._tasks.get(task_id)
            if cur and cur.get("status") == "pending" and task_id not in self._queue:
                self._queue.append(task_id)
                self._cond.notify_all()
        self._broadcast("task_update", snap)
        return snap

    async def cancel_task(self, task_id: str) -> None:
        with self._cond:
            ev = self._stop_events.get(task_id)
            if ev:
                ev.set()
            task = self._tasks.get(task_id)
            if task and task["status"] in ("running", "pending"):
                was_pending = task["status"] == "pending"
                task["status"] = "cancelled"
                task["updated_at"] = time.time()
                snap = dict(task)
                if was_pending and task_id not in self._active_task_ids:
                    self._stop_events.pop(task_id, None)
                    self._last_persist_at.pop(task_id, None)
            else:
                snap = None
            self._cond.notify_all()
        if snap:
            await self.repo.upsert_task(snap)
            self._broadcast("task_update", snap)

    async def delete_task(self, task_id: str) -> None:
        await self.cancel_task(task_id)
        with self._lock:
            self._tasks.pop(task_id, None)
            self._stop_events.pop(task_id, None)
            self._last_persist_at.pop(task_id, None)
        await self.repo.delete_task(task_id)
        self._broadcast("task_deleted", {"task_id": task_id})

    async def clear_finished(self) -> None:
        with self._lock:
            to_del = [
                tid for tid, t in self._tasks.items()
                if t["status"] not in ("running", "pending")
            ]
            for tid in to_del:
                self._tasks.pop(tid, None)
                if tid not in self._active_task_ids:
                    self._stop_events.pop(tid, None)
                    self._last_persist_at.pop(tid, None)
        await self.repo.clear_finished()
        self._broadcast("tasks_cleared", {})

    def _build_option(self, download_type: str, is_single_photo: bool):
        option = config_manager.load_jm_option()
        base_dir = option.dir_rule.base_dir
        plugin_hook = "after_photo" if is_single_photo else "after_album"
        name_rule = "Ptitle" if is_single_photo else "Atitle"

        if download_type in ("zip", "cbz"):
            suffix = "cbz" if download_type == "cbz" else "zip"
            option.plugins.src_dict[plugin_hook] = [
                {
                    "plugin": "zip",
                    "kwargs": {
                        "filename_rule": name_rule,
                        "suffix": suffix,
                        "zip_dir": base_dir,
                        "delete_original_file": True,
                    },
                }
            ]
        elif download_type == "pdf":
            option.plugins.src_dict[plugin_hook] = [
                {
                    "plugin": "img2pdf",
                    "kwargs": {
                        "pdf_dir": base_dir,
                        "filename_rule": name_rule,
                        "delete_original_file": True,
                    },
                }
            ]
        elif download_type == "long_img":
            option.plugins.src_dict[plugin_hook] = [
                {
                    "plugin": "long_img",
                    "kwargs": {
                        "img_dir": base_dir,
                        "filename_rule": name_rule,
                        "delete_original_file": True,
                    },
                }
            ]
        return option

    @staticmethod
    def _ensure_chap_label_advice() -> None:
        def _chap_label(photo: Any) -> str:
            idx = int(getattr(photo, "index", 1) or 1)
            raw_name = str(getattr(photo, "name", "") or "").strip()
            if not raw_name:
                return f"{idx:03d}"
            return f"{idx:03d}_{raw_name}"

        JmModuleConfig.PFIELD_ADVICE.setdefault("chap_label", _chap_label)

    @classmethod
    def _configure_chapter_packaging(
        cls,
        option: Any,
        download_type: str,
        target_dir: Path,
    ) -> None:
        cls._ensure_chap_label_advice()
        target_dir.mkdir(parents=True, exist_ok=True)
        src_dict = getattr(getattr(option, "plugins", None), "src_dict", None)
        if not isinstance(src_dict, dict):
            return
        src_dict.pop("after_album", None)
        if download_type in ("zip", "cbz"):
            suffix = "cbz" if download_type == "cbz" else "zip"
            src_dict["after_photo"] = [
                {
                    "plugin": "zip",
                    "kwargs": {
                        "filename_rule": "Pchap_label",
                        "suffix": suffix,
                        "zip_dir": str(target_dir),
                        "delete_original_file": True,
                    },
                }
            ]
        elif download_type == "pdf":
            src_dict["after_photo"] = [
                {
                    "plugin": "img2pdf",
                    "kwargs": {
                        "pdf_dir": str(target_dir),
                        "filename_rule": "Pchap_label",
                        "delete_original_file": True,
                    },
                }
            ]
        elif download_type == "long_img":
            src_dict["after_photo"] = [
                {
                    "plugin": "long_img",
                    "kwargs": {
                        "img_dir": str(target_dir),
                        "filename_rule": "Pchap_label",
                        "delete_original_file": True,
                    },
                }
            ]

    def _persist_async(self, task_snapshot: Dict[str, Any]) -> None:
        if self._loop:
            asyncio.run_coroutine_threadsafe(self.repo.upsert_task(task_snapshot), self._loop)

    def _on_worker_progress(
        self,
        task_id: str,
        completed: int,
        total: int,
        chapter_index: int = 0,
        total_chapters: int = 0,
    ) -> None:
        now = time.time()
        with self._lock:
            task = self._tasks.get(task_id)
            if not task:
                return
            task["completed_count"] = completed
            task["total_count"] = total
            task["progress"] = min(99, int(completed / total * 100)) if total > 0 else 0
            task["current_chapter_index"] = chapter_index
            task["total_chapters"] = total_chapters
            task["updated_at"] = now
            snapshot = dict(task)

        self._broadcast("task_update", snapshot)
        last = self._last_persist_at.get(task_id, 0.0)
        if now - last >= 1.5:
            self._last_persist_at[task_id] = now
            self._persist_async(snapshot)

    def _write_album_metadata(self, target_dir: Path, meta: Dict[str, Any]) -> None:
        try:
            if target_dir.exists() and target_dir.is_dir():
                (target_dir / ".jmlis-meta.json").write_text(
                    json.dumps(meta, ensure_ascii=False, indent=2),
                    encoding="utf-8",
                )
        except OSError as exc:
            logger.debug("写入 .jmlis-meta.json 失败: %s", exc)

    def _worker_run(
        self,
        task_id: str,
        album_id: str,
        download_type: str,
        photo_id: Optional[str],
    ) -> None:
        max_retries = max(0, min(3, int(config_manager.get_settings().download_auto_retry)))
        with self._lock:
            task_ref = self._tasks.get(task_id)
            package_mode = str((task_ref or {}).get("package_mode") or "album")
            stop_ev = getattr(self._thread_local, "stop_event", None) or self._stop_events.get(task_id)
        try:
            for attempt in range(max_retries + 1):
                if stop_ev and stop_ev.is_set():
                    return
                try:
                    self._execute_download_once(
                        task_id,
                        album_id,
                        download_type,
                        photo_id,
                        package_mode,
                        stop_ev=stop_ev,
                    )
                    return
                except Exception as exc:
                    if stop_ev and stop_ev.is_set():
                        return
                    if attempt < max_retries:
                        delay = 2 * (attempt + 1)
                        with self._lock:
                            t = self._tasks.get(task_id)
                            if t and t["status"] != "cancelled":
                                t["error"] = f"下载波动，{delay}s 后自动重试 ({attempt + 1}/{max_retries}): {exc}"
                                t["updated_at"] = time.time()
                                snap = dict(t)
                                self._broadcast("task_update", snap)
                        if stop_ev:
                            if stop_ev.wait(timeout=delay):
                                return
                        else:
                            time.sleep(delay)
                        with self._lock:
                            t = self._tasks.get(task_id)
                            if t and t["status"] != "cancelled":
                                t["error"] = None
                        continue
                    with self._lock:
                        t = self._tasks.get(task_id)
                        if t and t["status"] != "cancelled":
                            t["status"] = "failed"
                            t["error"] = str(exc)
                            t["updated_at"] = time.time()
                            snap3 = dict(t)
                            self._broadcast("task_update", snap3)
                            self._persist_async(snap3)
                    return
        finally:
            with self._lock:
                if stop_ev is not None and self._stop_events.get(task_id) is stop_ev:
                    self._stop_events.pop(task_id, None)
                self._last_persist_at.pop(task_id, None)

    def _attach_panel_plugins(
        self,
        option: Any,
        task_id: str,
        total_pages: int,
        stop_ev: Optional[threading.Event] = None,
    ) -> None:
        option._panel_mgr = self
        option._panel_task_id = task_id
        option._panel_stop_event = stop_ev
        option._panel_total = max(1, total_pages)
        option._panel_completed = 0
        option._panel_lock = threading.Lock()

        JmModuleConfig.REGISTRY_PLUGIN[CancelPluginKey] = _CancelCheckPlugin
        JmModuleConfig.REGISTRY_PLUGIN[PhotoFallbackPluginKey] = _PhotoFallbackPlugin
        JmModuleConfig.REGISTRY_PLUGIN[ProgressPluginKey] = _ProgressPlugin

        src_dict = option.plugins.src_dict
        src_dict.setdefault("before_image", []).insert(0, {"plugin": CancelPluginKey, "kwargs": {}})
        src_dict.setdefault("before_photo", []).insert(0, {"plugin": PhotoFallbackPluginKey, "kwargs": {}})
        src_dict.setdefault("after_image", []).insert(0, {"plugin": ProgressPluginKey, "kwargs": {}})

    @staticmethod
    def _inspect_download_result(result: Any) -> tuple[bool, int, List[Path], List[Path]]:
        dler = getattr(result, "downloader", None)
        if dler is None:
            return False, 0, [], []

        success_dict = getattr(dler, "download_success_dict", None) or {}
        actual_downloaded = 0
        saved_dirs: List[Path] = []
        seen_dirs: Set[str] = set()
        for photo_map in success_dict.values():
            if not isinstance(photo_map, dict):
                continue
            for img_list in photo_map.values():
                actual_downloaded += len(img_list)
                for item in img_list:
                    img = item[1] if isinstance(item, tuple) and len(item) >= 2 else item
                    save_path = getattr(img, "save_path", None)
                    if save_path:
                        parent = Path(save_path).parent
                        key = str(parent)
                        if key not in seen_dirs:
                            seen_dirs.add(key)
                            saved_dirs.append(parent)

        exported_files: List[Path] = []
        seen_exports: Set[str] = set()
        manifest_dict = getattr(dler, "manifest_dict", None) or {}
        for manifest in manifest_dict.values():
            export_map = getattr(manifest, "export_filepath_dict", None) or {}
            for paths in export_map.values():
                for fp in paths or []:
                    if fp and fp not in seen_exports:
                        seen_exports.add(fp)
                        exported_files.append(Path(fp))

        return True, actual_downloaded, saved_dirs, exported_files

    def _execute_download_once(
        self,
        task_id: str,
        album_id: str,
        download_type: str,
        photo_id: Optional[str],
        package_mode: str = "album",
        stop_ev: Optional[threading.Event] = None,
    ) -> None:
        stop_ev = stop_ev or self.get_stop_event(task_id)
        if stop_ev and stop_ev.is_set():
            return

        option = self._build_option(download_type, is_single_photo=bool(photo_id))
        client = option.new_jm_client()
        meta_payload: Dict[str, Any] = {"album_id": str(album_id), "from_jmlis": True}
        album_obj = None
        is_chapter_pkg = (package_mode == "chapter") and (not photo_id) and (download_type != "folder")

        if photo_id:
            from app.services.jm_adapter import jm_adapter

            photo = jm_adapter.fetch_nonempty_photo_detail(
                photo_id,
                client=client,
                fetch_album=True,
                fetch_scramble_id=True,
            )
            total_pages = len(photo)
            album_obj = getattr(photo, "from_album", None)
            title = album_obj.name if album_obj else photo.name
            meta_payload.update(
                {
                    "title": title,
                    "author": ", ".join(getattr(album_obj, "authors", []) or []) if album_obj else "",
                    "tags": list(getattr(album_obj, "tags", []) or []) if album_obj else [],
                }
            )
        else:
            album_obj = client.get_album_detail(album_id)
            total_pages = int(album_obj.page_count or 0)
            if total_pages <= 0:
                from app.services.jm_adapter import jm_adapter

                total_pages = sum(
                    len(jm_adapter.fetch_nonempty_photo_detail(ep[0], client=client, fetch_album=False))
                    for ep in album_obj.episode_list
                )
            title = album_obj.name
            meta_payload.update(
                {
                    "title": title,
                    "author": ", ".join(getattr(album_obj, "authors", []) or []),
                    "tags": list(getattr(album_obj, "tags", []) or []),
                }
            )

        chapter_export_dir: Optional[Path] = None
        if is_chapter_pkg and album_obj is not None:
            import re

            base_dir_path = Path(option.dir_rule.base_dir)
            try:
                candidate_dir = Path(option.dir_rule.decide_album_root_dir(album_obj))
            except Exception:
                candidate_dir = base_dir_path
            if candidate_dir.resolve() == base_dir_path.resolve():
                safe_name = re.sub(r'[\\/:*?"<>|]+', "_", title or f"JM{album_id}").strip() or f"JM{album_id}"
                candidate_dir = base_dir_path / safe_name
            chapter_export_dir = candidate_dir
            meta_payload["package_mode"] = "chapter"
            meta_payload["archive_format"] = download_type
            self._configure_chapter_packaging(option, download_type, chapter_export_dir)

        with self._lock:
            task = self._tasks.get(task_id)
            if task:
                task["title"] = title
                task["total_count"] = total_pages
                task["error"] = None
                task["updated_at"] = time.time()
                snap = dict(task)
                self._broadcast("task_update", snap)
                self._persist_async(snap)

        def _invoke(opt: Any):
            self._attach_panel_plugins(opt, task_id, total_pages, stop_ev=stop_ev)
            if photo_id:
                return download_photo(photo_id, opt, check_exception=True)
            return download_album(album_id, opt, check_exception=True)

        active_option = option
        result = _invoke(active_option)
        has_dler, actual_downloaded, saved_dirs, exported_files = self._inspect_download_result(result)

        if has_dler and actual_downloaded == 0:
            base_dir = Path(active_option.dir_rule.base_dir)
            album_dir = Path(active_option.dir_rule.decide_album_root_dir(album_obj)) if album_obj is not None else None
            _cleanup_empty_download_artifacts(base_dir, album_dir, exported_files)

            cur_impl = str(getattr(getattr(active_option, "client", None), "impl", "") or "").lower()
            if cur_impl != "html":
                logger.warning("任务 %s (%s) 主客户端下载 0 张图片，自动切换 HTML 客户端重试", task_id, album_id)
                fallback_opt = self._build_option(download_type, is_single_photo=bool(photo_id))
                if is_chapter_pkg and chapter_export_dir is not None:
                    self._configure_chapter_packaging(fallback_opt, download_type, chapter_export_dir)
                if hasattr(fallback_opt, "client"):
                    fallback_opt.client.impl = "html"
                active_option = fallback_opt
                result = _invoke(active_option)
                has_dler, actual_downloaded, saved_dirs, exported_files = self._inspect_download_result(result)

            if has_dler and actual_downloaded == 0:
                base_dir2 = Path(active_option.dir_rule.base_dir)
                album_dir2 = Path(active_option.dir_rule.decide_album_root_dir(album_obj)) if album_obj is not None else None
                _cleanup_empty_download_artifacts(base_dir2, album_dir2, exported_files)
                raise RuntimeError("未获取到任何章节图片（共 0 页），请检查网络或切换 HTML 客户端重试")

        base_dir = Path(active_option.dir_rule.base_dir)
        valid_exports = [fp for fp in exported_files if fp.is_file() and fp.stat().st_size > 0]
        primary_output_path = active_option.dir_rule.base_dir

        if valid_exports:
            if is_chapter_pkg and chapter_export_dir is not None:
                self._write_album_metadata(chapter_export_dir, meta_payload)
                primary_output_path = str(chapter_export_dir)
                _cleanup_empty_download_artifacts(base_dir, chapter_export_dir, None)
            else:
                primary_output_path = str(valid_exports[0])
                for fp in valid_exports:
                    try:
                        _write_entry_meta(fp, meta_payload)
                    except OSError as exc:
                        logger.debug("写入导出元信息失败: %s", exc)
                album_dir = Path(active_option.dir_rule.decide_album_root_dir(album_obj)) if album_obj is not None else None
                _cleanup_empty_download_artifacts(base_dir, album_dir, None)
        else:
            meta_written = False
            if album_obj is not None:
                try:
                    root_dir = Path(active_option.dir_rule.decide_album_root_dir(album_obj))
                    if root_dir.exists() and root_dir.resolve() != base_dir.resolve():
                        self._write_album_metadata(root_dir, meta_payload)
                        primary_output_path = str(root_dir)
                        meta_written = True
                except Exception:
                    pass
            if not meta_written and saved_dirs:
                for sdir in saved_dirs:
                    try:
                        if sdir.exists() and sdir.resolve() != base_dir.resolve():
                            self._write_album_metadata(sdir, meta_payload)
                            if primary_output_path == active_option.dir_rule.base_dir:
                                primary_output_path = str(sdir)
                    except Exception:
                        pass

        if self._loop:
            try:
                running = asyncio.get_running_loop()
            except RuntimeError:
                running = None
            fut = asyncio.run_coroutine_threadsafe(library_service.scan(), self._loop)
            if running is not self._loop:
                try:
                    fut.result(timeout=10)
                except Exception as exc:
                    logger.debug("下载完成后刷新本地书库失败: %s", exc)

        with self._lock:
            t = self._tasks.get(task_id)
            if t and t["status"] != "cancelled":
                t["status"] = "completed"
                t["progress"] = 100
                if has_dler:
                    t["completed_count"] = actual_downloaded
                    t["total_count"] = max(int(t.get("total_count") or 0), actual_downloaded)
                else:
                    t["completed_count"] = max(int(t.get("completed_count") or 0), int(t.get("total_count") or 0))
                t["output_path"] = primary_output_path
                t["error"] = None
                t["updated_at"] = time.time()
                snap2 = dict(t)
                self._broadcast("task_update", snap2)
                self._persist_async(snap2)


CancelPluginKey = _CancelCheckPlugin.plugin_key
PhotoFallbackPluginKey = _PhotoFallbackPlugin.plugin_key
ProgressPluginKey = _ProgressPlugin.plugin_key
download_manager = DownloadManager()
