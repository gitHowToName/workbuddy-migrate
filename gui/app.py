#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""WorkBuddy 数据目录迁移工具 - 图形界面入口。

职责：组装侧边导航与各步骤视图，调度后台扫描与核心脚本，
并通过队列把结果安全地回传至 Tk 主线程。
"""

import os
import queue
import re
import threading
import time
import tkinter as tk
from tkinter import filedialog, messagebox, simpledialog

import i18n
from about import show_about
from core_utils import DiskHelper, EnvHelper, LockProbe, PathHelper, WorkBuddyCloser
from footer import FooterView
from i18n import t
from runner import ScriptRunner
from scanner import DIR_DESCRIPTIONS, DirectoryScanner
from sidebar import SidebarView
from theme import Palette, configure_styles
from views.cleanup_dialog import CleanupChoiceDialog
from views.cleanup_progress import CleanupProgressView, PHASES
from views.console import ConsoleView
from views.guide import GuideView
from views.preview import PreviewView
from views.setup import SetupView, option_items
from views.tools import ToolsView

VERSION = "5.0"

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS = os.path.join(ROOT, "assets")
CORE = os.path.join(ROOT, "core")
DEFAULT_SOURCE = os.path.join(os.path.expanduser("~"), ".workbuddy")
CRITICAL = (
    "settings.json", "workbuddy.db", "auth", "skills", "plugins",
    "memory", "sessions", "projects", "cache", "binaries", "user-state.json",
)

# 核心脚本的阶段标记（中英日志均保留英文标记，同时兼容中文标记）
PHASE_MARKERS = (
    ("========== preflight", "========== 预检", "app.phase.preflight", 8),
    ("========== copy", "========== 复制", "app.phase.copy", 15),
    ("robocopy finished", "robocopy 完成", "app.phase.copy_done", 62),
    ("========== verify", "========== 校验", "app.phase.verify", 72),
    ("========== switch over", "========== 切换", "app.phase.switch", 84),
    ("write probe", "写入探针", "app.phase.probe", 92),
    ("setting user environment", "设置用户环境变量", "app.phase.env", 96),
    ("========== done", "========== 完成", "app.phase.done", 100),
)


class WorkBuddyMoverApp:
    """主应用类：视图组合与任务调度。"""

    def __init__(self, root):
        self.root = root
        i18n.set_lang(i18n.load_lang())
        self.queue = queue.Queue()
        self.busy = False
        self.runner = ScriptRunner(CORE, lang=i18n.get_lang())
        self.source_var = tk.StringVar(value=DEFAULT_SOURCE)
        self.target_var = tk.StringVar(value=PathHelper.default_target(DEFAULT_SOURCE))
        self.mode_var = tk.StringVar(value="env")
        self._phase_key, self._phase_kwargs = "footer.phase_idle", {}
        self._status_key, self._status_kwargs = "footer.status_ready", {}
        self._badge_key, self._badge_color, self._badge_kwargs = (
            "sidebar.status_initial", None, {})
        self._forecast_args = None
        self.icon = self._load_icon()
        self._setup_window()
        self._build_layout()
        configure_styles()
        self._refresh_disks()
        self._bind_mousewheel()
        self.root.bind("<F5>", lambda _e: self.start_preview())
        self.target_var.trace_add("write", lambda *_a: self._refresh_disks())
        self.root.after(100, self._poll_queue)

    @staticmethod
    def _title():
        return t("app.title")

    def switch_language(self, lang):
        """即时切换整个界面与后续脚本日志的语言，不改变任何运行状态。"""
        if self.busy:
            messagebox.showinfo(self._title(), t("lang.busy_hint"), parent=self.root)
            return
        if lang not in i18n.LANGUAGES or lang == i18n.get_lang():
            return
        i18n.set_lang(lang)
        i18n.save_lang(lang)
        self.runner.lang = lang
        self.root.title(self._title())
        # 重新计算预测文本（其语言随界面变化）
        if self._forecast_args is not None and self._status_key == "app.raw":
            self._status_kwargs = {"text": DirectoryScanner.forecast(*self._forecast_args)}
        self.sidebar.refresh_language()
        self.footer.refresh_language()
        for view in self.views.values():
            view.refresh_language()
        self._refresh_disks()
        self.footer.set_phase(self._phase_key, **self._resolve_kwargs(self._phase_kwargs))
        self.footer.set_status(self._status_key, **self._resolve_kwargs(self._status_kwargs))
        self.sidebar.set_status(self._badge_key, self._badge_color,
                                **self._resolve_kwargs(self._badge_kwargs))

    def _bind_mousewheel(self):
        """让可滚动内容区（含其中的子控件）支持鼠标滚轮。"""
        self.root.bind_all("<MouseWheel>", self._on_mousewheel)
        self.root.bind_all("<Button-4>", lambda e: self._on_mousewheel(e, step=-3))
        self.root.bind_all("<Button-5>", lambda e: self._on_mousewheel(e, step=3))

    @staticmethod
    def _on_mousewheel(event, step=None):
        widget = event.widget
        while widget is not None:
            target = getattr(widget, "_scroll_target", None)
            if target is not None:
                lines = step if step is not None else (-3 if event.delta > 0 else 3)
                target.yview_scroll(lines, "units")
                return "break"
            widget = getattr(widget, "master", None)
        return None

    def _load_icon(self):
        ico = os.path.join(ASSETS, "app.ico")
        png = os.path.join(ASSETS, "app.png")
        try:
            if os.path.isfile(ico):
                self.root.iconbitmap(ico)
            if os.path.isfile(png):
                return tk.PhotoImage(file=png).subsample(7, 7)
        except Exception:
            pass
        return None

    def _setup_window(self):
        self.root.title(self._title())
        self.root.geometry("1040x760")
        self.root.minsize(920, 680)
        self.root.configure(bg=Palette.CANVAS)
        self.root.update_idletasks()
        x = max(0, (self.root.winfo_screenwidth() - 1040) // 2)
        y = max(0, (self.root.winfo_screenheight() - 760) // 2)
        self.root.geometry("1040x760+%d+%d" % (x, y))

    def _build_layout(self):
        self.sidebar = SidebarView(
            self.root, on_select=self.select_view,
            on_about=lambda: show_about(self.root, VERSION),
            on_lang=self.switch_language, icon=self.icon,
        )
        self.sidebar.pack(side="left", fill="y")

        workspace = tk.Frame(self.root, bg=Palette.CANVAS)
        workspace.pack(side="left", fill="both", expand=True)

        self.footer = FooterView(workspace, callbacks={
            "preview": self.start_preview,
            "start": self.start_migration,
            "verify": self.verify_landing,
            "rollback": self.start_rollback,
            "cleanup": self.start_cleanup,
        })

        self.views = {
            "setup": SetupView(workspace, self.source_var, self.target_var, self.mode_var,
                               on_browse_source=self._browse_source,
                               on_browse_target=self._browse_target),
            "preview": PreviewView(workspace, on_scan=self.start_preview),
            "console": ConsoleView(workspace),
            "guide": GuideView(workspace),
            "cleanup_progress": CleanupProgressView(workspace),
            "tools": ToolsView(workspace, self.source_var, self.target_var, callbacks={
                "partial": self.start_partial_migration,
                "partial_rollback": self.start_partial_rollback,
                "archive": self.start_archive,
                "restore": self.start_restore_default,
                "junction": self.start_enable_junction,
                "verify": self.start_verify_links,
                "selftest": self.start_selftest,
            }),
        }
        self.footer.pack(side="bottom", fill="x")
        for view in self.views.values():
            view.pack(fill="both", expand=True)
        self.select_view("setup")

    def select_view(self, key):
        for name, view in self.views.items():
            if name == key:
                view.tkraise()
            else:
                view.pack_forget()
        self.views[key].pack(fill="both", expand=True)
        self.sidebar.set_active(key)
        if key == "tools":
            self.views["tools"].refresh_partial()

    @staticmethod
    def _normalize_input_path(text):
        """去掉尾部斜杠，但保留盘根（例如 D:\\）。"""
        raw = text.strip().strip('"')
        if re.match(r"^[A-Za-z]:[\\/]$", raw):
            return raw[0] + ":\\"
        return raw.rstrip("\\/")

    def _source(self):
        return self._normalize_input_path(self.source_var.get())

    def _target(self):
        return self._normalize_input_path(self.target_var.get())

    def _browse_source(self):
        chosen = filedialog.askdirectory(title=t("app.browse_source_title"), mustexist=True)
        if chosen:
            self.source_var.set(chosen)

    def _browse_target(self):
        chosen = filedialog.askdirectory(title=t("app.browse_target_title"), mustexist=False)
        if chosen:
            if os.path.basename(chosen.rstrip("\\/")).lower() != ".workbuddy":
                chosen = os.path.join(chosen, ".workbuddy")
            self.target_var.set(chosen)
            self._refresh_disks()

    def _refresh_disks(self):
        system = DiskHelper.info(os.path.expanduser("~"))
        target = DiskHelper.info(self._target())
        self.sidebar.update_disks(system, target)
        return target

    def _log(self, line):
        self.views["console"].append(line)

    @staticmethod
    def _resolve_kwargs(kwargs):
        """以 '@' 开头的参数值在每次刷新时按当前语言解析为 i18n 文本。"""
        return {k: (t(v[1:]) if isinstance(v, str) and v.startswith("@") else v)
                for k, v in kwargs.items()}

    def _set_badge(self, key, color, **kwargs):
        self._badge_key, self._badge_color, self._badge_kwargs = key, color, kwargs
        self.sidebar.set_status(key, color, **self._resolve_kwargs(kwargs))

    def _set_phase(self, key, pct=None, **kwargs):
        self._phase_key, self._phase_kwargs = key, kwargs
        self.footer.set_phase(key, pct, **self._resolve_kwargs(kwargs))

    def _set_status(self, key, **kwargs):
        self._status_key, self._status_kwargs = key, kwargs
        self.footer.set_status(key, **self._resolve_kwargs(kwargs))

    def _set_busy(self, busy):
        self.busy = busy
        self.footer.set_busy(busy)
        self.sidebar.set_busy(busy)
        # 同步禁用/恢复各视图内的操作按钮，避免运行中点击无反应
        for view in self.views.values():
            stack = [view]
            while stack:
                widget = stack.pop()
                stack.extend(widget.winfo_children())
                if isinstance(widget, tk.Button):
                    widget.configure(state="normal" if not busy else "disabled")

    def _preflight(self, with_lock_probe=True, required_gb=0.0, require_rename=None):
        """运行完整预检，返回阻断数量。"""
        blocking, checks = PathHelper.preflight(self._source(), self._target(), required_gb)
        for ok, text in checks:
            self._log(("[OK] " if ok else "[BLOCK] ") + text)
        if with_lock_probe and os.path.isdir(self._source()) and not PathHelper.is_reparse_point(self._source()):
            ok, detail = LockProbe.check(self._source())
            need_rename = (self.mode_var.get() == "full" if require_rename is None else require_rename)
            if need_rename:
                self._log(("[OK] " if ok else "[BLOCK] ") + t("app.lock_probe_ok", detail=detail))
                if not ok:
                    blocking += 1
            else:
                self._log("[OK] " + t("app.lock_probe_skip", detail=detail))
        return blocking

    def start_preview(self):
        if self.busy:
            return
        self.select_view("preview")
        self.views["preview"].set_scanning()
        self._set_phase("app.phase.scan", 5)
        self._set_status("app.status.scanning")

        source = self._source()
        self._preview_source = source

        def worker():
            try:
                result = DirectoryScanner(source, DIR_DESCRIPTIONS).scan()
            except Exception as exc:
                self.queue.put(("log", "[ERROR] " + t("app.scan_failed_log", err=str(exc))))
                result = None
            self.queue.put(("scan_done", result))

        threading.Thread(target=worker, daemon=True).start()

    def _render_preview(self, result):
        target = self._target()
        disk = DiskHelper.info(target)
        self.views["preview"].render(result, target, disk)
        if result is None:
            self._forecast_args = None
            self._set_phase("app.status.idle", 0)
            self._set_status("app.status.scan_failed")
            return
        forecast = DirectoryScanner.forecast(result, target, disk)
        self._forecast_args = (result, target, disk)
        self._set_phase("app.phase.preview_done", 100)
        self._set_status("app.raw", text=forecast)
        blocking = 0
        errors = getattr(result, "errors", None) or []
        if errors:
            self._set_badge("app.badge.scan_incomplete", Palette.DANGER)
            for err in errors[:20]:
                self._log("[BLOCK] " + t("app.scan_read_failed", err=err))
            blocking += len(errors)
        else:
            self._set_badge("app.badge.previewed", Palette.SUCCESS)
        blocking += self._preflight(required_gb=result.total_bytes / (1024 ** 3))
        self._log("[INFO] " + t("app.preview_done_log", count=blocking))

    def _close_workbuddy(self):
        """自动结束 WorkBuddy 进程，返回是否可继续执行。"""
        ok, msg = WorkBuddyCloser.close()
        self._log("[INFO] " + msg)
        if not ok:
            self._set_status("app.close_failed_status", msg=msg)
            self._set_badge("app.badge.preflight_blocked", Palette.DANGER)
            messagebox.showerror(self._title(), t("app.close_failed_dialog", msg=msg))
            return False
        # 给系统一点时间释放刚退出进程持有的文件句柄
        time.sleep(1.5)
        return True

    def start_migration(self):
        if self.busy:
            return
        options = self.views["setup"].options()
        env_only = (self.mode_var.get() == "env" and not options["junction"])
        mode_name = t("app.mode_env") if env_only else t("app.mode_full")
        enabled = [label for key, label, _desc, _default, _locked in option_items() if options[key]]
        hint = t("app.migrate_hint", source=self._source(), target=self._target(),
                 items="\n  · ".join(enabled))
        if not options["env"] and not options["codebuddy_env"] and not options["junction"]:
            hint += "\n\n" + t("app.migrate_no_switch")
        close_hint = ("\n\n" + t("app.migrate_close_auto")
                      if options["close_app"] else "\n\n" + t("app.migrate_close_manual"))
        if not messagebox.askyesno(
            self._title(),
            t("app.migrate_confirm", mode=mode_name, hint=hint, close=close_hint),
        ):
            return
        self.select_view("console")
        if options["close_app"] and not self._close_workbuddy():
            return
        cached = getattr(self.views["preview"], "result", None)
        required_gb = (cached.total_bytes / (1024 ** 3)
                       if cached and getattr(self, "_preview_source", None) == self._source() else 0.0)
        blocking = self._preflight(with_lock_probe=options["lock_probe"],
                                   required_gb=required_gb,
                                   require_rename=not env_only)
        if blocking:
            self._set_status("app.preflight_blocked_status", count=blocking)
            self._set_badge("app.badge.preflight_blocked", Palette.DANGER)
            messagebox.showerror(self._title(),
                                 t("app.preflight_blocked_dialog", count=blocking))
            return
        self._begin_task("app.task.migrate")
        source, target = self._source(), self._target()
        threading.Thread(
            target=lambda: self._finish(
                self.runner.migrate(source, target, env_only, self.queue, options)),
            daemon=True,
        ).start()

    def verify_landing(self):
        if self.busy:
            return
        target = self._target()
        if not os.path.isdir(target):
            messagebox.showerror(self._title(),
                                 t("app.target_missing", target=target))
            return
        self.select_view("console")
        self._log("[INFO] " + t("app.info_target", target=target))
        self.views["tools"].clear_check()
        verify_script = os.path.join(CORE, "verify-links.ps1")
        if os.path.isfile(verify_script):
            rc, out, err = self.runner.verify_links(self._source(), target)
            for line in (out + "\n" + err).splitlines():
                if line.strip():
                    self._log(line)
                    self._tool_check_line(line)
            ok = rc == 0
        else:
            missing = [n for n in CRITICAL if not os.path.exists(os.path.join(target, n))]
            env_now = EnvHelper.config_dir()
            env_ok = os.path.normcase(os.path.normpath(env_now or "")) == os.path.normcase(os.path.normpath(target))
            probe = os.path.join(target, ".gui-probe.txt")
            write_ok = False
            try:
                with open(probe, "w", encoding="ascii") as fp:
                    fp.write("ok")
                write_ok = os.path.isfile(probe)
                if write_ok:
                    os.remove(probe)
            except OSError:
                write_ok = False
            self._log(("[OK] " + t("app.verify_critical_ok", count=len(CRITICAL))) if not missing
                      else ("[ERROR] " + t("app.verify_critical_missing", names=", ".join(missing))))
            self._log("[OK] " + t("app.verify_env_ok") if env_ok
                      else "[WARN] " + t("app.verify_env_bad",
                                         name=env_now or t("app.verify_env_unset")))
            self._log("[OK] " + t("app.verify_probe_ok") if write_ok
                      else "[ERROR] " + t("app.verify_probe_bad"))
            ok = not missing and env_ok and write_ok
        if ok:
            self._set_badge("app.badge.verified", Palette.SUCCESS)
            self._set_status("app.verify_ok_status")
            messagebox.showinfo(self._title(), t("app.verify_ok_dialog"))
        else:
            self._set_badge("app.badge.verify_warning", Palette.WARNING)
            self._set_status("app.verify_warn_status")
            messagebox.showwarning(self._title(), t("app.verify_warn_dialog"))

    def start_rollback(self):
        if self.busy:
            return
        if not messagebox.askyesno(self._title(), t("app.rollback_confirm")):
            return
        if not self._close_workbuddy():
            return
        self._begin_task("app.task.rollback")
        source = self._source()
        threading.Thread(target=lambda: self._finish(self.runner.rollback(source, self.queue)),
                         daemon=True).start()

    def _tool_check_line(self, line):
        self.views["tools"].append_check(line)

    def _run_tool(self, task_key, worker_fn, confirm_text=None, close_app=True, view="console"):
        """工具任务的统一入口：确认、自动关闭 WorkBuddy、后台调度。"""
        if self.busy:
            return
        if confirm_text and not messagebox.askyesno(self._title(), confirm_text):
            return
        if close_app and not self._close_workbuddy():
            return
        self._begin_task(task_key, view=view)

        def task():
            try:
                rc = worker_fn(self.queue)
            except Exception as exc:
                self.queue.put(("log", "[ERROR] " + str(exc)))
                rc = 1
            self._finish(rc)

        threading.Thread(target=task, daemon=True).start()

    def start_partial_migration(self, selected):
        if not selected:
            messagebox.showinfo(self._title(), t("app.partial_select_one"))
            return
        hint = t("app.partial_hint", count=len(selected), names="、".join(selected))
        # 必须在主线程读取 Tk 变量，后台线程直接访问会触发 Tcl 线程错误
        source, target = self._source(), self._target()
        self._run_tool(
            "app.task.partial",
            lambda q: self.runner.partial_migrate(
                source, target, selected, "recommended", q),
            confirm_text=hint,
        )

    def start_partial_rollback(self):
        source = self._source()
        self._run_tool("app.task.partial_rollback",
                       lambda q: self.runner.partial_rollback(source, q),
                       confirm_text=t("app.partial_rollback_confirm"))

    def start_archive(self, archive, delete_backup, permanent):
        if permanent and not delete_backup:
            delete_backup = True
        if permanent:
            answer = simpledialog.askstring(
                t("app.permanent_warning_title"), t("app.permanent_warning"), parent=self.root)
            if answer != t("common.yes"):
                return
        desc = t("app.archive_desc_path",
                 path=archive or t("app.archive_auto"))
        if delete_backup:
            desc += t("app.archive_desc_delete",
                      mode=t("app.archive_mode_permanent") if permanent
                      else t("app.archive_mode_recycle"))
        else:
            desc += t("app.archive_desc_keep")
        source = self._source()
        self._run_tool("app.task.archive",
                       lambda q: self.runner.archive_backup(
                           source, archive, delete_backup, permanent, q),
                       confirm_text=t("app.archive_confirm", desc=desc))

    def start_restore_default(self):
        active = EnvHelper.config_dir()
        if not active:
            messagebox.showerror(self._title(), t("app.restore_no_env"))
            return
        self._run_tool("app.task.restore",
                       lambda q: self.runner.restore_default(active, "", q),
                       confirm_text=t("app.restore_confirm", active=active))

    def start_enable_junction(self):
        """把旧路径实体目录合并回新目录后换成 Junction，兜底不读环境变量的组件。"""
        active = EnvHelper.config_dir()
        if not active:
            messagebox.showerror(self._title(), t("app.junction_no_env"))
            return
        source = self._source()
        self._run_tool(
            "app.task.junction",
            lambda q: self.runner.enable_junction(source, active, q),
            confirm_text=t("app.junction_confirm", source=source, active=active),
        )

    def start_verify_links(self):
        """结果留在工具箱「自检与验证」面板，同时写入执行日志。"""
        source, target = self._source(), self._target()

        def worker(msg_queue):
            rc, out, err = self.runner.verify_links(source, target)
            for line in (out + "\n" + err).splitlines():
                if line.strip():
                    msg_queue.put(("log", line))
                    msg_queue.put(("check_line", line))
            return rc

        self._run_tool("app.task.verify_links", worker, close_app=False,
                       view="tools_check")

    def start_selftest(self):
        """结果留在工具箱「自检与验证」面板，同时写入执行日志。"""
        def worker(msg_queue):
            # self_test 是流式调用，逐行推送 ("log", line) 并返回退出码；
            # 这里只做镜像，把同一行同步送到自检面板，避免重复打印或错误解包。
            class CheckMirror:
                def put(self, item):
                    msg_queue.put(item)
                    if isinstance(item, tuple) and item and item[0] == "log":
                        msg_queue.put(("check_line", item[1]))

            return self.runner.self_test(CheckMirror())

        self._run_tool("app.task.selftest", worker, close_app=False,
                       view="tools_check")

    def start_cleanup(self):
        if self.busy:
            return
        if not messagebox.askyesno(self._title(), t("app.cleanup_confirm")):
            return
        if not self._close_workbuddy():
            return
        self._begin_task("app.task.cleanup_scan")
        source = self._source()

        def worker():
            try:
                rc, out, err = self.runner.scan_cleanup(source)
                lines = (out + "\n" + err).splitlines()
                for line in lines:
                    self.queue.put(("log", line))
                if any("[ACTIVE_LEGACY]" in line for line in lines):
                    self.queue.put(("active_legacy", None))
                    self.queue.put(("done", 1))
                elif rc != 0:
                    self.queue.put(("done", rc))
                else:
                    self.queue.put(("confirm_cleanup", None))
            except Exception as exc:
                self.queue.put(("log", "[ERROR] " + str(exc)))
                self.queue.put(("done", 1))

        threading.Thread(target=worker, daemon=True).start()

    def _confirm_cleanup(self):
        self._set_busy(False)
        source = self._source()
        self._set_status("app.cleanup_wait_choice")
        disk = DiskHelper.info(source)
        dialog = CleanupChoiceDialog(self.root, source,
                                     system_free_gb=disk["free_gb"] if disk else None)
        if dialog.choice == "recycle":
            if not messagebox.askyesno(
                self._title(), t("app.cleanup_recycle_confirm"), parent=self.root,
            ):
                self._set_phase("app.cleanup_cancel_phase", 0)
                return
            permanent = False
            task_key = "app.task.cleanup_recycle"
        elif dialog.choice == "permanent":
            warning = t("app.cleanup_permanent_warning", source=source)
            answer = simpledialog.askstring(t("app.cleanup_permanent_title"), warning,
                                            parent=self.root)
            if answer != t("common.yes"):
                self._log("[INFO] " + t("app.cleanup_cancel_log"))
                self._set_status("app.cleanup_cancel_status")
                self._set_phase("app.cleanup_cancel_phase", 0)
                return
            permanent = True
            task_key = "app.task.cleanup_permanent"
        else:
            self._set_status("app.cleanup_cancelled")
            self._set_phase("app.cleanup_cancel_phase", 0)
            return

        self.views["cleanup_progress"].reset("permanent" if permanent else "recycle")
        self.views["cleanup_progress"].set_phase(
            "app.cleanup_prepare_permanent" if permanent else "app.cleanup_prepare_recycle")
        self._begin_task(task_key, view="cleanup_progress")

        def worker():
            try:
                rc = self.runner.apply_cleanup_stream(source, permanent, self.queue)
                self.queue.put(("done", rc))
            except Exception as exc:
                self.queue.put(("log", "[ERROR] " + str(exc)))
                self.queue.put(("done", 1))

        threading.Thread(target=worker, daemon=True).start()

    def _begin_task(self, task_key, view="console"):
        self._set_busy(True)
        if view == "tools_check":
            self.select_view("tools")
            self.views["tools"].select_check_tab()
            self.views["tools"].clear_check()
        else:
            self.select_view(view)
        self._set_badge("app.status.running", Palette.ACCENT)
        self._set_status(task_key)
        self._set_phase(task_key, 3)

    def _finish(self, rc):
        self.queue.put(("done", rc))

    def _end_task(self, rc):
        self._set_busy(False)
        if rc == 0:
            self._set_badge("app.status.completed", Palette.SUCCESS)
            self._set_status("app.done_ok")
            if self.footer.progress["value"] < 100:
                self._set_phase("app.phase.done", 100)
            self._refresh_disks()
        else:
            self._set_badge("app.status.failed", Palette.DANGER)
            self._set_status("app.done_fail", rc=rc)
            self._log("[ERROR] " + t("app.done_fail_log"))

    @staticmethod
    def _phase_from_line(line):
        low = line.lower()
        for en_marker, zh_marker, key, pct in PHASE_MARKERS:
            if en_marker in low or zh_marker in line:
                return (key, pct)
        return None

    def _poll_queue(self):
        try:
            while True:
                kind, value = self.queue.get_nowait()
                phase = None
                if kind == "log":
                    text = str(value)
                    self._log(text)
                    if self.busy:
                        phase = self._phase_from_line(text)
                    if phase:
                        self._set_phase(phase[0], phase[1])
                elif kind == "scan_done":
                    self._render_preview(value)
                elif kind == "active_legacy":
                    self._set_badge("app.badge.need_junction", Palette.DANGER)
                    self._set_status("app.status.active_legacy")
                    messagebox.showwarning(
                        self._title(), t("app.active_legacy_dialog"), parent=self.root)
                elif kind == "confirm_cleanup":
                    self._confirm_cleanup()
                elif kind == "cleanup_progress":
                    self.views["cleanup_progress"].update(value)
                    # 底部阶段条与独立清理进度条保持一致，避免一个停在 3% 一个已到 100%
                    done = int(value.get("deleted", 0))
                    total = int(value.get("total", 0))
                    pct = 100.0 * done / total if total > 0 else 0.0
                    if total > 0:
                        self._set_phase("app.phase.cleanup_pct", pct, value=pct)
                    else:
                        self._set_phase("app.phase.cleanup", pct)
                elif kind == "tool_progress":
                    phase = value.get("phase", "")
                    done = int(value.get("deleted", 0))
                    total = int(value.get("total", 0))
                    pct = 100.0 * done / total if total > 0 else (100.0 if phase == "done" else 0.0)
                    name = value.get("name", "")
                    phase_key = PHASES.get(phase, "app.phase.tool_default")
                    self._set_phase("app.phase.tool", pct,
                                    phase="@" + phase_key,
                                    name=(" · " + name) if name else "")
                elif kind == "check_line":
                    self._tool_check_line(str(value))
                elif kind == "done":
                    self._end_task(value)
        except queue.Empty:
            pass
        except Exception as exc:
            # 单条消息处理异常不能让队列轮询永久停止，否则界面会卡在「运行中」
            try:
                self._log("[ERROR] " + str(exc))
            except Exception:
                pass
        finally:
            try:
                self.root.after(100, self._poll_queue)
            except Exception:
                pass


def main():
    root = tk.Tk()
    WorkBuddyMoverApp(root)
    root.mainloop()


if __name__ == "__main__":
    main()
