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

from about import show_about
from core_utils import DiskHelper, EnvHelper, LockProbe, PathHelper, WorkBuddyCloser
from footer import FooterView
from runner import ScriptRunner
from scanner import DIR_DESCRIPTIONS, DirectoryScanner
from sidebar import SidebarView
from theme import Palette, configure_styles
from views.cleanup_dialog import CleanupChoiceDialog
from views.cleanup_progress import CleanupProgressView
from views.console import ConsoleView
from views.guide import GuideView
from views.preview import PreviewView
from views.setup import OPTION_ITEMS, SetupView
from views.tools import ToolsView

VERSION = "5.0"
APP_TITLE = "WorkBuddy 数据目录迁移工具"

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS = os.path.join(ROOT, "assets")
CORE = os.path.join(ROOT, "core")
DEFAULT_SOURCE = os.path.join(os.path.expanduser("~"), ".workbuddy")
CRITICAL = (
    "settings.json", "workbuddy.db", "auth", "skills", "plugins",
    "memory", "sessions", "projects", "cache", "binaries", "user-state.json",
)


class WorkBuddyMoverApp:
    """主应用类：视图组合与任务调度。"""

    def __init__(self, root):
        self.root = root
        self.queue = queue.Queue()
        self.busy = False
        self.runner = ScriptRunner(CORE)
        self.source_var = tk.StringVar(value=DEFAULT_SOURCE)
        self.target_var = tk.StringVar(value=PathHelper.default_target(DEFAULT_SOURCE))
        self.mode_var = tk.StringVar(value="env")
        self.icon = self._load_icon()
        self._setup_window()
        self._build_layout()
        configure_styles()
        self._refresh_disks()
        self._bind_mousewheel()
        self.root.bind("<F5>", lambda _e: self.start_preview())
        self.target_var.trace_add("write", lambda *_a: self._refresh_disks())
        self.root.after(100, self._poll_queue)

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
        self.root.title(APP_TITLE)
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
            on_about=lambda: show_about(self.root, VERSION), icon=self.icon,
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
        chosen = filedialog.askdirectory(title="选择源数据目录", mustexist=True)
        if chosen:
            self.source_var.set(chosen)

    def _browse_target(self):
        chosen = filedialog.askdirectory(title="选择数据存放目录", mustexist=False)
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

    def _set_badge(self, text, color):
        self.sidebar.set_status(text, color)

    def _set_phase(self, text, pct=None):
        self.footer.set_phase(text, pct)

    def _set_status(self, text):
        self.footer.set_status(text)

    def _set_busy(self, busy):
        self.busy = busy
        self.footer.set_busy(busy)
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
                self._log(("[OK] " if ok else "[BLOCK] ") + "目录占用探测：" + detail)
                if not ok:
                    blocking += 1
            else:
                self._log("[OK] 目录占用探测：" + detail + "（不依赖改名，仅记录）")
        return blocking

    def start_preview(self):
        if self.busy:
            return
        self.select_view("preview")
        self.views["preview"].set_scanning()
        self._set_phase("扫描源目录体积分布", 5)
        self._set_status("只读扫描中……")

        source = self._source()
        self._preview_source = source

        def worker():
            try:
                result = DirectoryScanner(source, DIR_DESCRIPTIONS).scan()
            except Exception as exc:
                self.queue.put(("log", "[ERROR] 扫描失败：" + str(exc)))
                result = None
            self.queue.put(("scan_done", result))

        threading.Thread(target=worker, daemon=True).start()

    def _render_preview(self, result):
        target = self._target()
        disk = DiskHelper.info(target)
        self.views["preview"].render(result, target, disk)
        if result is None:
            self._set_phase("待命", 0)
            self._set_status("扫描失败")
            return
        forecast = DirectoryScanner.forecast(result, target, disk)
        self._set_phase("预演完成，等待确认", 100)
        self._set_status(forecast)
        blocking = 0
        errors = getattr(result, "errors", None) or []
        if errors:
            self._set_badge("扫描不完整", Palette.DANGER)
            for err in errors[:20]:
                self._log("[BLOCK] 扫描读取失败：" + err)
            blocking += len(errors)
        else:
            self._set_badge("已预演", Palette.SUCCESS)
        blocking += self._preflight(required_gb=result.total_bytes / (1024 ** 3))
        self._log("[INFO] 预演完成，预检阻断项：%d" % blocking)

    def _close_workbuddy(self):
        """自动结束 WorkBuddy 进程，返回是否可继续执行。"""
        ok, msg = WorkBuddyCloser.close()
        self._log("[INFO] " + msg)
        if not ok:
            self._set_status("自动关闭 WorkBuddy 失败：" + msg)
            self._set_badge("预检阻断", Palette.DANGER)
            messagebox.showerror(APP_TITLE, "无法自动关闭 WorkBuddy：" + msg + "\n请手动退出后重试。")
            return False
        # 给系统一点时间释放刚退出进程持有的文件句柄
        time.sleep(1.5)
        return True

    def start_migration(self):
        if self.busy:
            return
        options = self.views["setup"].options()
        env_only = (self.mode_var.get() == "env" and not options["junction"])
        mode_name = "环境变量模式" if env_only else "完整模式（含 Junction）"
        enabled = [label for key, label, _desc, _default, _locked in OPTION_ITEMS if options[key]]
        hint = ("源目录：%s\n目标目录：%s\n\n本次将执行：\n  · %s"
                % (self._source(), self._target(), "\n  · ".join(enabled)))
        if not options["env"] and not options["codebuddy_env"] and not options["junction"]:
            hint += "\n\n注意：未选择环境变量写入，也未建立 Junction，WorkBuddy 不会切换到新目录。"
        close_hint = ("\n\n将自动关闭 WorkBuddy 主进程（当前对话会中断，未保存内容可能丢失）。"
                      if options["close_app"] else
                      "\n\n未勾选自动关闭 WorkBuddy：请先手动退出，否则脚本预检会阻断。")
        if not messagebox.askyesno(
            APP_TITLE,
            "即将执行" + mode_name + "。\n\n" + hint + close_hint + "\n确认继续？",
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
            self._set_status("预检发现 %d 项阻断，已阻止迁移。" % blocking)
            self._set_badge("预检阻断", Palette.DANGER)
            messagebox.showerror(APP_TITLE, "预检发现 %d 项阻断，请先处理。详见执行日志。" % blocking)
            return
        self._begin_task("正在迁移数据……")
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
            messagebox.showerror(APP_TITLE, "目标目录尚不存在：" + target)
            return
        self.select_view("console")
        self._log("[INFO] 目标目录：" + target)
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
            self._log(("[OK] 关键项齐全：%d 项" % len(CRITICAL)) if not missing
                      else ("[ERROR] 缺少关键项：" + ", ".join(missing)))
            self._log("[OK] 环境变量指向目标" if env_ok else "[WARN] 环境变量未指向目标：" + (env_now or "<未设置>"))
            self._log("[OK] 目标可写探针通过" if write_ok else "[ERROR] 目标可写探针失败")
            ok = not missing and env_ok and write_ok
        if ok:
            self._set_badge("验证通过", Palette.SUCCESS)
            self._set_status("验证通过：数据、环境变量、链接与写入探针均正常。")
            messagebox.showinfo(APP_TITLE, "验证通过：关键数据、环境变量、链接与写入探针均正常。")
        else:
            self._set_badge("验证异常", Palette.WARNING)
            self._set_status("验证发现异常，请查看执行日志。")
            messagebox.showwarning(APP_TITLE, "验证未完全通过，请查看执行日志明细。")

    def start_rollback(self):
        if self.busy:
            return
        if not messagebox.askyesno(
            APP_TITLE,
            "回滚将移除环境变量与 Junction、还原原目录名（备份仍保留）。\n"
            "将自动关闭 WorkBuddy 及其后台进程（当前对话会中断）。\n确认继续？",
        ):
            return
        if not self._close_workbuddy():
            return
        self._begin_task("正在回滚……")
        source = self._source()
        threading.Thread(target=lambda: self._finish(self.runner.rollback(source, self.queue)),
                         daemon=True).start()

    def _tool_check_line(self, line):
        self.views["tools"].append_check(line)

    def _run_tool(self, title, worker_fn, confirm_text=None, close_app=True, view="console"):
        """工具任务的统一入口：确认、自动关闭 WorkBuddy、后台调度。"""
        if self.busy:
            return
        if confirm_text and not messagebox.askyesno(APP_TITLE, confirm_text):
            return
        if close_app and not self._close_workbuddy():
            return
        self._begin_task(title, view=view)
        threading.Thread(target=lambda: self._finish(worker_fn(self.queue)), daemon=True).start()

    def start_partial_migration(self, selected):
        if not selected:
            messagebox.showinfo(APP_TITLE, "请至少勾选一个顶层目录。")
            return
        hint = ("即将对以下 %d 个顶层目录执行部分迁移（逐目录复制、校验、"
                "改名 .bak 并建立 Junction）：\n%s\n\n"
                "核心凭据与数据库已被脚本强制排除。\n"
                "将自动关闭 WorkBuddy（当前对话会中断）。确认继续？"
                % (len(selected), "、".join(selected)))
        self._run_tool("正在执行部分迁移……",
                       lambda q: self.runner.partial_migrate(
                           self._source(), self._target(), selected, "recommended", q),
                       confirm_text=hint)

    def start_partial_rollback(self):
        self._run_tool("正在撤销部分迁移……",
                       lambda q: self.runner.partial_rollback(self._source(), q),
                       confirm_text="撤销部分迁移将移除各子目录 Junction 并还原 .bak 目录名，"
                                    "新盘副本保留不动。\n将自动关闭 WorkBuddy（当前对话会中断）。确认继续？")

    def start_archive(self, archive, delete_backup, permanent):
        if permanent and not delete_backup:
            delete_backup = True
        if permanent:
            answer = simpledialog.askstring(
                "永久删除警告",
                "校验通过后若选择删除原备份，将永久删除而不能恢复。\n"
                "如确定允许永久删除，请输入 YES（大写）：", parent=self.root)
            if answer != "YES":
                return
        desc = "压缩包路径：%s\n" % (archive or "自动生成的 <源目录>.archive-<时间戳>.7z/.zip")
        if delete_backup:
            desc += "校验通过后删除原备份（%s）\n" % ("永久删除" if permanent else "移入回收站")
        else:
            desc += "仅创建压缩包，保留原备份\n"
        self._run_tool("正在创建归档并校验……",
                       lambda q: self.runner.archive_backup(
                           self._source(), archive, delete_backup, permanent, q),
                       confirm_text="即将把源目录归档为压缩包（7-Zip 优先，内置 Zip 回退）。\n\n"
                                    + desc + "\n将自动关闭 WorkBuddy（当前对话会中断）。确认继续？")

    def start_restore_default(self):
        active = EnvHelper.config_dir()
        if not active:
            messagebox.showerror(APP_TITLE, "尚未检测到生效的 WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR，"
                                            "请先完成迁移再使用「搬回默认位置」。")
            return
        self._run_tool("正在搬回默认位置……",
                       lambda q: self.runner.restore_default(active, "", q),
                       confirm_text="将当前生效的数据目录\n  " + active + "\n搬回 %USERPROFILE%\\.workbuddy。\n"
                                    "采用同盘中转 + 原子改名，失败自动退回原状；新盘副本保留不删。\n"
                                    "将自动关闭 WorkBuddy（当前对话会中断）。确认继续？")

    def start_enable_junction(self):
        """把旧路径实体目录合并回新目录后换成 Junction，兜底不读环境变量的组件。"""
        active = EnvHelper.config_dir()
        if not active:
            messagebox.showerror(APP_TITLE, "尚未检测到生效的 WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR，"
                                            "请先完成迁移再补齐 Junction。")
            return
        self._run_tool(
            "正在补齐 Junction 兜底……",
            lambda q: self.runner.enable_junction(self._source(), active, q),
            confirm_text="将把旧路径 %s 中新增的内容合并到当前生效目录\n  %s\n"
                         "然后把旧路径改为指向新目录的 NTFS Junction（原目录改名 .bak-junction-* 保留）。\n"
                         "这样不读环境变量的组件会自动写入新盘。\n"
                         "将自动关闭 WorkBuddy（当前对话会中断）。确认继续？"
                         % (self._source(), active),
        )

    def start_verify_links(self):
        """结果留在工具箱「自检与验证」面板，同时写入执行日志。"""
        def worker(msg_queue):
            rc, out, err = self.runner.verify_links(self._source(), self._target())
            for line in (out + "\n" + err).splitlines():
                if line.strip():
                    msg_queue.put(("log", line))
                    msg_queue.put(("check_line", line))
            return rc

        self._run_tool("正在验证链接与落盘……", worker, close_app=False,
                       view="tools_check")

    def start_selftest(self):
        """结果留在工具箱「自检与验证」面板，同时写入执行日志。"""
        def worker(msg_queue):
            rc, out, err = self.runner.self_test(msg_queue)
            for line in (out + "\n" + err).splitlines():
                if line.strip():
                    msg_queue.put(("log", line))
                    msg_queue.put(("check_line", line))
            return rc

        self._run_tool("正在运行沙箱自检……", worker, close_app=False,
                       view="tools_check")

    def start_cleanup(self):
        if self.busy:
            return
        if not messagebox.askyesno(
            APP_TITLE,
            "清理旧目录前会先做安全校验并列出扫描结果。\n"
            "将自动关闭 WorkBuddy 及其后台进程（当前对话会中断）。\n是否先执行扫描？",
        ):
            return
        if not self._close_workbuddy():
            return
        self._begin_task("正在扫描可清理的旧目录……")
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
        self._set_status("扫描完成，等待选择清理方式。")
        disk = DiskHelper.info(source)
        dialog = CleanupChoiceDialog(self.root, source,
                                     system_free_gb=disk["free_gb"] if disk else None)
        if dialog.choice == "recycle":
            if not messagebox.askyesno(
                APP_TITLE,
                "确认把旧目录移入回收站？\n\n"
                "· 可从回收站恢复，清空回收站后才会真正释放空间\n"
                "· 脚本会再次校验环境变量与新目录完整性\n\n确认继续？",
                parent=self.root,
            ):
                self._set_phase("已取消清理", 0)
                return
            permanent = False
            task_title = "正在移入回收站……"
        elif dialog.choice == "permanent":
            warning = (
                "⚠️ 此操作非常危险，可能导致不可逆的数据丢失！\n\n"
                "即将彻底永久删除以下目录（不经过回收站，无法恢复）：\n"
                + source +
                "\n\n请确认新目录已稳定可用、且不再需要回滚。\n"
                "如确定继续，请输入 YES（大写）："
            )
            answer = simpledialog.askstring("永久清除警告", warning, parent=self.root)
            if answer != "YES":
                self._log("[INFO] 已取消永久清除。")
                self._set_status("已取消永久清除。")
                self._set_phase("已取消清理", 0)
                return
            permanent = True
            task_title = "正在永久清除旧目录……"
        else:
            self._set_status("已取消清理。")
            self._set_phase("已取消清理", 0)
            return

        self.views["cleanup_progress"].reset("permanent" if permanent else "recycle")
        self.views["cleanup_progress"].set_phase(
            "准备永久清除" if permanent else "准备移入回收站")
        self._begin_task(task_title, view="cleanup_progress")

        def worker():
            try:
                rc = self.runner.apply_cleanup_stream(source, permanent, self.queue)
                self.queue.put(("done", rc))
            except Exception as exc:
                self.queue.put(("log", "[ERROR] " + str(exc)))
                self.queue.put(("done", 1))

        threading.Thread(target=worker, daemon=True).start()

    def _begin_task(self, title, view="console"):
        self._set_busy(True)
        if view == "tools_check":
            self.select_view("tools")
            self.views["tools"].select_check_tab()
            self.views["tools"].clear_check()
        else:
            self.select_view(view)
        self._set_badge("运行中", Palette.ACCENT)
        self._set_status(title)
        self._set_phase(title, 3)

    def _finish(self, rc):
        self.queue.put(("done", rc))

    def _end_task(self, rc):
        self._set_busy(False)
        if rc == 0:
            self._set_badge("已完成", Palette.SUCCESS)
            self._set_status("操作成功完成。")
            if self.footer.progress["value"] < 100:
                self._set_phase("全部完成", 100)
            self._refresh_disks()
        else:
            self._set_badge("失败", Palette.DANGER)
            self._set_status("操作未成功（退出码 %s），请查看执行日志。" % rc)
            self._log("[ERROR] 失败，详见 %%TEMP%%\\workbuddy-migrate.log")

    @staticmethod
    def _phase_from_line(line):
        low = line.lower()
        if "========== preflight" in low:
            return ("预检中 · 检查进程与路径", 8)
        if "========== copy" in low:
            return ("复制数据中 · robocopy", 15)
        if "robocopy finished" in low:
            return ("数据复制完成", 62)
        if "========== verify" in low:
            return ("严格逐文件校验中", 72)
        if "========== switch over" in low:
            return ("切换读取指向", 84)
        if "write probe" in low:
            return ("验证目标可写", 92)
        if "setting user environment" in low:
            return ("写入环境变量并广播", 96)
        if "========== done" in low:
            return ("全部完成", 100)
        return None

    def _poll_queue(self):
        try:
            while True:
                kind, value = self.queue.get_nowait()
                if kind == "log":
                    text = str(value)
                    self._log(text)
                    if self.busy:
                        phase = self._phase_from_line(text)
                        if phase:
                            self._set_phase(*phase)
                elif kind == "scan_done":
                    self._render_preview(value)
                elif kind == "active_legacy":
                    self._set_badge("需补齐 Junction", Palette.DANGER)
                    self._set_status("旧目录仍有组件写入，已阻断清理。")
                    messagebox.showwarning(
                        APP_TITLE,
                        "检测到旧目录在迁移后仍有新文件写入（日志、本地模型或浏览器运行时等）。\n"
                        "这说明部分 WorkBuddy 组件不读环境变量，硬编码使用默认路径。\n\n"
                        "此时直接清理旧目录会导致数据分裂，且很快又被重新写入。\n"
                        "请先退出 WorkBuddy，再运行 scripts\\RUN-ENABLE-JUNCTION.cmd（或点击「05 工具箱 →\n"
                        "Junction 兜底 → 补齐 Junction 兜底」）建立目录联接，确认稳定后再执行清理。",
                        parent=self.root)
                elif kind == "confirm_cleanup":
                    self._confirm_cleanup()
                elif kind == "cleanup_progress":
                    self.views["cleanup_progress"].update(value)
                    # 底部阶段条与独立清理进度条保持一致，避免一个停在 3% 一个已到 100%
                    done = int(value.get("deleted", 0))
                    total = int(value.get("total", 0))
                    pct = 100.0 * done / total if total > 0 else 0.0
                    self._set_phase("清理中 · %.1f%%" % pct if total > 0 else "清理中……", pct)
                elif kind == "tool_progress":
                    phase = value.get("phase", "")
                    done = int(value.get("deleted", 0))
                    total = int(value.get("total", 0))
                    pct = 100.0 * done / total if total > 0 else (100.0 if phase == "done" else 0.0)
                    name = value.get("name", "")
                    label = "工具执行中 · " + (phase or "处理中")
                    if name:
                        label += " · " + name
                    self._set_phase(label, pct)
                elif kind == "check_line":
                    self._tool_check_line(str(value))
                elif kind == "done":
                    self._end_task(value)
        except queue.Empty:
            pass
        self.root.after(100, self._poll_queue)


def main():
    root = tk.Tk()
    WorkBuddyMoverApp(root)
    root.mainloop()


if __name__ == "__main__":
    main()
