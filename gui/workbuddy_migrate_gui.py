#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""WorkBuddy 数据目录迁移工具 - 图形界面。

本程序是图形前端，实际迁移、回滚与清理复用 core/ 目录下的 PowerShell 脚本，
保证图形模式与命令行模式行为一致。除 Python 标准库外无第三方依赖。
"""

import ctypes
import os
import queue
import shutil
import subprocess
import sys
import threading
import tkinter as tk
from tkinter import filedialog, messagebox, ttk

APP_TITLE = "WorkBuddy 数据目录迁移工具"
APP_SUBTITLE = "把用户数据目录安全迁出系统盘 · 全程不删除原始数据 · 可随时回滚"
VERSION = "2.0"

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CORE = os.path.join(ROOT, "core")
PS_MIGRATE = os.path.join(CORE, "migrate.ps1")
PS_ROLLBACK = os.path.join(CORE, "rollback.ps1")
PS_CLEANUP = os.path.join(CORE, "cleanup-c-folder.ps1")

SRC = os.path.join(os.path.expanduser("~"), ".workbuddy")
STATE_FILE = os.path.join(os.environ.get("TEMP", ""), "workbuddy-migrate-state.json")
CRITICAL = (
    "settings.json", "workbuddy.db", "auth", "skills", "plugins",
    "memory", "sessions", "projects", "cache", "binaries", "user-state.json",
)

NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


def run_ps(script, extra=None, stdin_text=None):
    """以隐藏窗口方式执行 PowerShell 脚本，返回 (returncode, stdout, stderr)。"""
    cmd = [
        "powershell", "-NoProfile", "-ExecutionPolicy", "Bypass",
        "-File", script,
    ]
    if extra:
        cmd.extend(extra)
    proc = subprocess.Popen(
        cmd,
        stdin=subprocess.PIPE if stdin_text is not None else subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
        creationflags=NO_WINDOW,
    )
    out, err = proc.communicate(input=stdin_text, timeout=3600)
    return proc.returncode, out or "", err or ""


def stream_ps(script, extra, msg_queue):
    """流式执行 PowerShell 脚本，把输出逐行放入队列供界面实时显示。"""
    cmd = ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script]
    if extra:
        cmd.extend(extra)
    proc = subprocess.Popen(
        cmd,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding="utf-8",
        errors="replace",
        bufsize=1,
        creationflags=NO_WINDOW,
    )
    for line in proc.stdout:
        msg_queue.put(("log", line.rstrip("\r\n")))
    proc.wait(timeout=3600)
    return proc.returncode


def get_user_env(name):
    try:
        import winreg
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, "Environment") as key:
            value, _ = winreg.QueryValueEx(key, name)
            return value
    except (OSError, FileNotFoundError):
        return ""


def is_reparse_point(path):
    try:
        attrs = ctypes.windll.kernel32.GetFileAttributesW(path)
        return attrs != -1 and bool(attrs & 0x400)
    except Exception:
        return False


def workbuddy_processes():
    """用 tasklist 列出名称含 WorkBuddy 的进程。"""
    try:
        proc = subprocess.run(
            ["tasklist", "/FO", "CSV", "/NH"],
            capture_output=True, text=True, encoding="utf-8", errors="replace",
            creationflags=NO_WINDOW, timeout=20,
        )
        names = []
        for line in proc.stdout.splitlines():
            if not line.strip():
                continue
            first = line.split('","', 1)[0].strip('"')
            if "workbuddy" in first.lower():
                names.append(first)
        return sorted(set(names))
    except Exception:
        return []


def drive_space(path):
    """返回路径所属盘的可用空间（GB），失败返回 None。"""
    drive = os.path.splitdrive(os.path.abspath(path))[0]
    root = (drive + "\\") if drive else None
    if not root or not os.path.isdir(root):
        return None
    try:
        return shutil.disk_usage(root).free / (1024 ** 3)
    except OSError:
        return None


def probe_directory_lock(path):
    """瞬时改名再还原，提前发现目录被占用的情况。"""
    parent = os.path.dirname(path)
    base = os.path.basename(path)
    probe = base + ".lockprobe-gui"
    probe_path = os.path.join(parent, probe)
    if os.path.exists(probe_path):
        return False, "探测残留目录已存在，请先手动删除 " + probe_path
    try:
        os.rename(path, probe_path)
    except OSError as exc:
        return False, "目录被占用或权限不足：" + str(exc)
    try:
        os.rename(probe_path, path)
        return True, "目录未被占用，可安全改名"
    except OSError as exc:
        try:
            os.rename(probe_path, path)
        except OSError:
            pass
        return False, "还原目录名失败：" + str(exc)


def default_target():
    env = get_user_env("WORKBUDDY_CONFIG_DIR")
    if env and os.path.normcase(os.path.normpath(env)) != os.path.normcase(os.path.normpath(SRC)):
        return env
    return "D:\\WorkBuddyData\\.workbuddy"


class MigrationApp:
    def __init__(self, root):
        self.root = root
        self.queue = queue.Queue()
        self.busy = False
        self.last_checks = []
        self.root.title(APP_TITLE)
        self.root.geometry("880x880")
        self.root.minsize(780, 760)
        self.root.resizable(True, True)
        self._center()
        self._build_ui()
        self._refresh_disk_info()
        self.root.after(120, self._poll_queue)

    def _center(self):
        self.root.update_idletasks()
        w, h = 880, 880
        x = (self.root.winfo_screenwidth() - w) // 2
        y = (self.root.winfo_screenheight() - h) // 2
        self.root.geometry("%dx%d+%d+%d" % (w, h, max(0, x), max(0, y)))

    def _section(self, parent, title):
        frame = ttk.LabelFrame(parent, text=title, padding=(12, 6))
        frame.pack(fill="x", padx=14, pady=(8, 0))
        return frame

    def _build_ui(self):
        style = ttk.Style()
        if "vista" in style.theme_names():
            style.theme_use("vista")

        header = ttk.Frame(self.root, padding=(18, 14, 18, 4))
        header.pack(fill="x")
        ttk.Label(header, text=APP_TITLE, font=("Microsoft YaHei UI", 15, "bold")).pack(anchor="w")
        ttk.Label(header, text=APP_SUBTITLE, font=("Microsoft YaHei UI", 9)).pack(anchor="w", pady=(3, 0))

        # 1. 路径设置
        path_box = self._section(self.root, "1. 路径设置")
        row = ttk.Frame(path_box)
        row.pack(fill="x", pady=3)
        ttk.Label(row, text="源目录：", width=10).pack(side="left")
        self.src_var = tk.StringVar(value=SRC)
        ttk.Entry(row, textvariable=self.src_var, state="readonly").pack(
            side="left", fill="x", expand=True
        )

        row2 = ttk.Frame(path_box)
        row2.pack(fill="x", pady=3)
        ttk.Label(row2, text="目标目录：", width=10).pack(side="left")
        self.target_var = tk.StringVar(value=default_target())
        ttk.Entry(row2, textvariable=self.target_var).pack(side="left", fill="x", expand=True)
        ttk.Button(row2, text="浏览…", command=self._browse_target, width=9).pack(side="left", padx=(8, 0))

        self.disk_var = tk.StringVar(value="")
        ttk.Label(path_box, textvariable=self.disk_var, font=("Microsoft YaHei UI", 8),
                  foreground="#666666").pack(anchor="w", pady=(4, 0))

        # 2. 迁移模式
        mode_box = self._section(self.root, "2. 迁移模式")
        self.mode_var = tk.StringVar(value="env")
        ttk.Radiobutton(
            mode_box, variable=self.mode_var, value="env",
            text="环境变量模式（推荐）：复制数据 + 改环境变量，不重命名原目录，不受目录占用影响",
        ).pack(anchor="w", pady=2)
        ttk.Radiobutton(
            mode_box, variable=self.mode_var, value="full",
            text="完整模式（含 Junction）：额外把原目录改名备份并在原路径建目录联接，兼容不读环境变量的组件",
        ).pack(anchor="w", pady=2)

        # 3. 预检
        check_box = self._section(self.root, "3. 迁移前预检")
        top = ttk.Frame(check_box)
        top.pack(fill="x")
        ttk.Label(top, text="先预检，确认无阻断项后再开始迁移").pack(side="left")
        ttk.Button(top, text="运行预检", command=self._run_preflight, width=11).pack(side="right")

        self.check_text = tk.Text(check_box, height=5, wrap="word", state="disabled",
                                  font=("Microsoft YaHei UI", 9))
        self.check_text.pack(fill="x", pady=(6, 4))

        self.ack_var = tk.BooleanVar(value=False)
        ttk.Checkbutton(
            check_box, variable=self.ack_var,
            text="我已完全退出 WorkBuddy（托盘退出并确认后台无残留进程）",
        ).pack(anchor="w")

        # 4. 操作按钮
        btn_box = ttk.Frame(self.root, padding=(14, 10))
        btn_box.pack(fill="x")
        self.start_btn = ttk.Button(btn_box, text="开始迁移", command=self._start_migration)
        self.start_btn.pack(side="left", padx=(0, 8))
        ttk.Button(btn_box, text="验证落盘", command=self._verify_landing).pack(side="left", padx=(0, 8))
        ttk.Button(btn_box, text="一键回滚", command=self._rollback).pack(side="left", padx=(0, 8))
        ttk.Button(btn_box, text="清理旧目录", command=self._cleanup).pack(side="left", padx=(0, 8))
        ttk.Button(btn_box, text="关于与致谢", command=self._about).pack(side="right")

        # 5. 日志
        log_box = self._section(self.root, "5. 执行日志")
        log_top = ttk.Frame(log_box)
        log_top.pack(fill="x")
        ttk.Label(log_top, text="").pack(side="left")
        ttk.Button(log_top, text="清空", command=lambda: self._set_log(""), width=7).pack(side="right")
        self.log_text = tk.Text(log_box, height=8, wrap="word", state="disabled",
                                font=("Consolas", 9))
        self.log_text.pack(fill="both", expand=True, pady=(4, 0))

        # 状态栏
        self.status_var = tk.StringVar(value="就绪。建议先点「运行预检」。")
        ttk.Label(self.root, textvariable=self.status_var, relief="sunken",
                  anchor="w", padding=(8, 4)).pack(fill="x", padx=14, pady=(10, 12))

    def _log(self, text):
        self.log_text.configure(state="normal")
        self.log_text.insert("end", text + "\n")
        self.log_text.see("end")
        self.log_text.configure(state="disabled")

    def _set_log(self, text):
        self.log_text.configure(state="normal")
        self.log_text.delete("1.0", "end")
        if text:
            self.log_text.insert("end", text + "\n")
        self.log_text.configure(state="disabled")

    def _set_status(self, text):
        self.status_var.set(text)

    def _append_check(self, ok, text):
        self.check_text.configure(state="normal")
        self.check_text.insert("end", ("[通过] " if ok else "[阻断] ") + text + "\n")
        self.check_text.configure(state="disabled")

    def _clear_checks(self):
        self.check_text.configure(state="normal")
        self.check_text.delete("1.0", "end")
        self.check_text.configure(state="disabled")

    def _browse_target(self):
        chosen = filedialog.askdirectory(title="选择数据存放目录", mustexist=False)
        if chosen:
            base = os.path.basename(chosen.rstrip("\\/"))
            if base.lower() != ".workbuddy":
                chosen = os.path.join(chosen, ".workbuddy")
            self.target_var.set(chosen)
            self._refresh_disk_info()

    def _refresh_disk_info(self):
        parts = []
        for letter in "CDEFGHIJKLMNOPQRSTUVWXYZ":
            root = letter + ":\\"
            if os.path.isdir(root):
                try:
                    free = shutil.disk_usage(root).free / (1024 ** 3)
                    parts.append("%s: %.1f GB 可用" % (letter, free))
                except OSError:
                    pass
        self.disk_var.set(" | ".join(parts))

    def _target(self):
        return self.target_var.get().strip().rstrip("\\/")

    def _collect_preflight(self, with_lock_probe=True):
        """返回 (阻断数, 检查项列表)。"""
        checks = []
        target = self._target()

        procs = workbuddy_processes()
        checks.append((not procs,
                       "WorkBuddy 进程已退出" if not procs else "仍有进程：" + ", ".join(procs)))

        src_ok = os.path.isdir(SRC) and not is_reparse_point(SRC)
        checks.append((src_ok,
                       "源目录存在且为实体目录：" + SRC if src_ok else "源目录不存在或已是链接/联接"))

        same = os.path.normcase(os.path.normpath(target)) == os.path.normcase(os.path.normpath(SRC))
        inside = os.path.normcase(os.path.normpath(target)).startswith(
            os.path.normcase(os.path.normpath(SRC)) + os.sep
        )
        path_ok = bool(target) and not same and not inside and os.path.splitdrive(target)[0]
        checks.append((path_ok,
                       "目标路径有效且不包含源目录" if path_ok else "目标路径为空、与源相同、位于源内部或缺少盘符"))

        free = drive_space(target)
        space_ok = free is not None and free >= 2
        checks.append((space_ok,
                       "目标盘可用空间 %.1f GB" % free if space_ok else "目标盘不存在或可用空间不足 2 GB"))

        if with_lock_probe and src_ok:
            ok, detail = probe_directory_lock(SRC)
            if self.mode_var.get() == "full":
                checks.append((ok, "目录占用探测：" + detail))
            else:
                checks.append((True, "目录占用探测：" + detail + "（环境变量模式不依赖改名）"))

        env_now = get_user_env("WORKBUDDY_CONFIG_DIR")
        checks.append((True, "当前用户级 WORKBUDDY_CONFIG_DIR = " + (env_now or "<未设置>")))
        return sum(1 for ok, _ in checks if not ok), checks

    def _run_preflight(self):
        if self.busy:
            return
        self._clear_checks()
        blocking, checks = self._collect_preflight(with_lock_probe=True)
        for ok, text in checks:
            self._append_check(ok, text)
        self.last_checks = checks
        if blocking:
            self._set_status("预检发现 %d 项阻断，请先处理后再迁移。" % blocking)
        else:
            self._set_status("预检全部通过，可勾选确认后开始迁移。")

    def _guard_start(self):
        if self.busy:
            messagebox.showinfo(APP_TITLE, "已有任务在运行，请等待完成。")
            return False
        if not self.ack_var.get():
            messagebox.showwarning(APP_TITLE, "请先勾选「我已完全退出 WorkBuddy」，避免数据库写入冲突。")
            return False
        blocking, checks = self._collect_preflight(with_lock_probe=True)
        self._clear_checks()
        for ok, text in checks:
            self._append_check(ok, text)
        self.last_checks = checks
        if blocking:
            self._set_status("预检未通过，已阻止迁移。")
            messagebox.showerror(APP_TITLE, "预检发现 %d 项阻断，请先处理。详见预检清单。" % blocking)
            return False
        env_mode = self.mode_var.get() == "env"
        mode_name = "环境变量模式" if env_mode else "完整模式（含 Junction）"
        hint = ("脚本将复制数据并设置环境变量到：\n%s\n\n原目录保持不动，确认稳定后再清理。" % self._target()
                if env_mode else
                "脚本将复制数据、备份原目录、建立 Junction 并设置环境变量到：\n%s\n\n原始目录不会删除。" % self._target())
        if not messagebox.askyesno(APP_TITLE, "即将执行" + mode_name + "。\n\n" + hint + "\n\n确认继续？"):
            return False
        return True

    def _start_migration(self):
        if not self._guard_start():
            return
        extra = ["-Target", self._target()]
        if self.mode_var.get() == "env":
            extra.append("-EnvOnly")
        self.busy = True
        self.start_btn.configure(state="disabled")
        self._set_log("开始迁移……详细日志同时写入 %%TEMP%%\\workbuddy-migrate.log")
        self._set_status("迁移执行中，请耐心等待……")

        def worker():
            try:
                rc = stream_ps(PS_MIGRATE, extra, self.queue)
                self.queue.put(("done", rc))
            except Exception as exc:
                self.queue.put(("log", "[GUI 错误] " + str(exc)))
                self.queue.put(("done", 1))

        threading.Thread(target=worker, daemon=True).start()

    def _verify_landing(self):
        if self.busy:
            return
        target = self._target()
        if not os.path.isdir(target):
            messagebox.showerror(APP_TITLE, "目标目录尚不存在：" + target)
            return
        missing = [n for n in CRITICAL if not os.path.exists(os.path.join(target, n))]
        env_now = get_user_env("WORKBUDDY_CONFIG_DIR")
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
        lines = [
            "目标目录：" + target,
            "关键项齐全：" + ("是（%d 项）" % len(CRITICAL) if not missing else "否，缺少 " + ", ".join(missing)),
            "环境变量指向目标：" + ("是" if env_ok else "否，当前为 " + (env_now or "<未设置>")),
            "目标可写探针：" + ("通过" if write_ok else "失败"),
        ]
        self._clear_checks()
        for line in lines:
            self._append_check(not line.endswith("失败") and "缺少" not in line and "否" not in line, line)
        if not missing and env_ok and write_ok:
            self._set_status("验证通过：数据已在新位置，环境变量已生效。")
            messagebox.showinfo(APP_TITLE, "验证通过：关键数据、环境变量与写入探针均正常。")
        else:
            self._set_status("验证发现异常，请查看预检清单。")
            messagebox.showwarning(APP_TITLE, "验证未完全通过，请查看预检清单中的明细。")

    def _rollback(self):
        if self.busy:
            return
        if not messagebox.askyesno(
            APP_TITLE,
            "回滚将移除环境变量与 Junction、还原原目录名（备份仍保留）。\n"
            "请先完全退出 WorkBuddy。确认继续？",
        ):
            return
        self.busy = True
        self._set_log("正在回滚……")
        self._set_status("回滚执行中……")

        def worker():
            try:
                rc = stream_ps(PS_ROLLBACK, [], self.queue)
                self.queue.put(("done", rc))
            except Exception as exc:
                self.queue.put(("log", "[GUI 错误] " + str(exc)))
                self.queue.put(("done", 1))

        threading.Thread(target=worker, daemon=True).start()

    def _cleanup(self):
        if self.busy:
            return
        if not messagebox.askyesno(
            APP_TITLE,
            "清理旧目录前会先做安全校验并列出扫描结果。\n"
            "请先完全退出 WorkBuddy。是否先执行扫描？",
        ):
            return
        self.busy = True
        self._set_log("正在扫描可清理的旧目录……")
        self._set_status("清理扫描中……")

        def worker():
            try:
                rc, out, err = run_ps(PS_CLEANUP)
                self.queue.put(("log", (out + "\n" + err).strip()))
                if rc != 0:
                    self.queue.put(("done", rc))
                    return
                self.queue.put(("confirm_cleanup", None))
            except Exception as exc:
                self.queue.put(("log", "[GUI 错误] " + str(exc)))
                self.queue.put(("done", 1))

        threading.Thread(target=worker, daemon=True).start()

    def _confirm_cleanup(self):
        self.busy = False
        self.start_btn.configure(state="normal")
        self._set_status("扫描完成，等待确认是否移入回收站。")
        if messagebox.askyesno(
            APP_TITLE,
            "确认把扫描出的旧目录移入回收站？\n\n"
            "· 可从回收站恢复，清空回收站后才会真正释放空间\n"
            "· 脚本会再次校验环境变量与新目录完整性\n\n"
            "确认继续？",
        ):
            self.busy = True
            self.start_btn.configure(state="disabled")
            self._set_log("正在移入回收站……")

            def worker():
                try:
                    rc, out, err = run_ps(PS_CLEANUP, ["-Confirm"], stdin_text="YES\n")
                    self.queue.put(("log", (out + "\n" + err).strip()))
                    self.queue.put(("done", rc))
                except Exception as exc:
                    self.queue.put(("log", "[GUI 错误] " + str(exc)))
                    self.queue.put(("done", 1))

            threading.Thread(target=worker, daemon=True).start()

    def _about(self):
        text = (
            APP_TITLE + "  v" + VERSION + "\n\n"
            "原理：把 %USERPROFILE%\\.workbuddy 完整复制到目标盘，\n"
            "再通过设置用户级环境变量 WORKBUDDY_CONFIG_DIR 切换读取指向；\n"
            "完整模式额外建立 NTFS 目录联接（Junction）作为兼容兜底。\n"
            "迁移全程不删除原始数据，回滚始终可用。\n\n"
            "致谢：\n"
            "· qzrsa/workbuddy-data-mover —— 预检与保护思路启发\n"
            "· simonking-ws/workbuddy-migrator —— 占用探测与探针思路启发\n"
            "· Hy4flash · WorkBuddy 平台 —— 本工具设计与实现\n\n"
            "也谢谢一路陪着实测与反馈的朋友（逃）\n\n"
            "许可：MIT License"
        )
        messagebox.showinfo("关于与致谢", text)

    def _poll_queue(self):
        try:
            while True:
                kind, value = self.queue.get_nowait()
                if kind == "log":
                    self._log(str(value))
                elif kind == "confirm_cleanup":
                    self._confirm_cleanup()
                elif kind == "done":
                    self.busy = False
                    self.start_btn.configure(state="normal")
                    if value == 0:
                        self._set_status("操作成功完成。")
                        self._refresh_disk_info()
                        self._log("[完成] 退出码 0")
                    else:
                        self._set_status("操作未成功（退出码 %s），请查看日志。" % value)
                        self._log("[失败] 退出码 %s，请检查日志：%%TEMP%%\\workbuddy-migrate.log" % value)
        except queue.Empty:
            pass
        self.root.after(120, self._poll_queue)


def main():
    root = tk.Tk()
    MigrationApp(root)
    root.mainloop()


if __name__ == "__main__":
    main()
