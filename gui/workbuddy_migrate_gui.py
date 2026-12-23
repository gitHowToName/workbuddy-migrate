#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""WorkBuddy 数据目录迁移工具 - 图形界面。

本程序是图形前端，实际迁移、回滚与清理复用 core/ 下的 PowerShell 脚本，
保证图形模式与命令行模式行为一致。除 Python 标准库外无第三方依赖。
"""

import ctypes
import csv
import os
import queue
import shutil
import subprocess
import threading
import tkinter as tk
from tkinter import filedialog, messagebox, ttk

APP_TITLE = "WorkBuddy 数据目录迁移工具"
APP_SUBTITLE = "把用户数据目录安全迁出系统盘 · 全程不删除原始数据 · 可随时回滚"
VERSION = "3.0"

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CORE = os.path.join(ROOT, "core")
ASSETS = os.path.join(ROOT, "assets")
PS_MIGRATE = os.path.join(CORE, "migrate.ps1")
PS_ROLLBACK = os.path.join(CORE, "rollback.ps1")
PS_CLEANUP = os.path.join(CORE, "cleanup-c-folder.ps1")

SRC = os.path.join(os.path.expanduser("~"), ".workbuddy")
CRITICAL = (
    "settings.json", "workbuddy.db", "auth", "skills", "plugins",
    "memory", "sessions", "projects", "cache", "binaries", "user-state.json",
)
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)

# 配色（桌面应用固定浅色主题）
C_BLUE = "#2563EB"
C_BLUE_LIGHT = "#EFF6FF"
C_GREEN = "#16A34A"
C_GREEN_LIGHT = "#F0FDF4"
C_ORANGE = "#EA580C"
C_ORANGE_LIGHT = "#FFF7ED"
C_RED = "#DC2626"
C_RED_LIGHT = "#FEF2F2"
C_TEXT = "#0F172A"
C_MUTED = "#64748B"
C_BORDER = "#E2E8F0"
C_BG = "#F8FAFC"
C_WHITE = "#FFFFFF"
C_TRACK = "#E2E8F0"

DIR_DESC = {
    "workspace": "会话与工作区数据",
    "binaries": "内置工具链与运行时",
    "vendor": "内置依赖库",
    "app": "应用资源与前端",
    "logs": "运行日志",
    "plugins": "插件与扩展",
    "projects": "项目数据",
    "blobs": "二进制对象缓存",
    "cache": "通用缓存",
    "traces": "调用链追踪",
    "sessions": "会话记录",
    "memory": "记忆与身份数据",
    "auth": "登录态与凭据",
    "skills": "技能数据",
    "security": "安全配置",
    "clipboard-images": "剪贴板图片",
    "artifact-index": "产物索引",
    "changes-detail": "变更明细",
    "changes-index": "变更索引",
    "file-history": "文件编辑历史",
    "file-tree-manifests": "文件树索引",
    "native-runtimes": "原生运行时",
    "ima-file-viewer": "内置文件查看器",
    "connectors-marketplace": "连接器市场缓存",
    "audit-log": "审计日志",
}


def run_ps(script, extra=None, stdin_text=None):
    """以隐藏窗口方式执行 PowerShell 脚本。"""
    cmd = ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script]
    if extra:
        cmd.extend(extra)
    proc = subprocess.Popen(
        cmd,
        stdin=subprocess.PIPE if stdin_text is not None else subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True, encoding="utf-8", errors="replace",
        creationflags=NO_WINDOW,
    )
    out, err = proc.communicate(input=stdin_text, timeout=3600)
    return proc.returncode, out or "", err or ""


def stream_ps(script, extra, msg_queue):
    """流式执行 PowerShell 脚本，逐行推送输出。"""
    cmd = ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script]
    if extra:
        cmd.extend(extra)
    proc = subprocess.Popen(
        cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        text=True, encoding="utf-8", errors="replace", bufsize=1,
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


def disk_info(path):
    """返回 (盘符, 可用GB, 总GB, 已用百分比)，失败返回 None。"""
    drive = os.path.splitdrive(os.path.abspath(path))[0]
    root = (drive + "\\") if drive else None
    if not root or not os.path.isdir(root):
        return None
    try:
        usage = shutil.disk_usage(root)
        total = usage.total / (1024 ** 3)
        free = usage.free / (1024 ** 3)
        used_pct = 100.0 * (1 - free / total) if total else 0
        return drive, free, total, used_pct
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


def scan_tree(path):
    """高效统计顶层子目录与根文件的体积、文件数。返回 (rows, root_bytes, root_files)。"""
    rows = []
    root_bytes = 0
    root_files = 0
    for entry in list(os.scandir(path)):
        try:
            if entry.is_dir(follow_symlinks=False):
                size, count = 0, 0
                stack = [entry.path]
                while stack:
                    cur = stack.pop()
                    try:
                        with os.scandir(cur) as it:
                            for sub in it:
                                try:
                                    if sub.is_dir(follow_symlinks=False):
                                        stack.append(sub.path)
                                    elif sub.is_file(follow_symlinks=False):
                                        count += 1
                                        size += sub.stat(follow_symlinks=False).st_size
                                except OSError:
                                    pass
                    except OSError:
                        pass
                rows.append((entry.name, size, count, "目录"))
            elif entry.is_file(follow_symlinks=False):
                root_files += 1
                root_bytes += entry.stat(follow_symlinks=False).st_size
        except OSError:
            pass
    rows.sort(key=lambda r: r[1], reverse=True)
    return rows, root_bytes, root_files


def default_target():
    env = get_user_env("WORKBUDDY_CONFIG_DIR")
    if env and os.path.normcase(os.path.normpath(env)) != os.path.normcase(os.path.normpath(SRC)):
        return env
    return "D:\\WorkBuddyData\\.workbuddy"


def fmt_size(nbytes):
    if nbytes >= 1024 ** 3:
        return "%.2f GB" % (nbytes / (1024 ** 3))
    if nbytes >= 1024 ** 2:
        return "%.1f MB" % (nbytes / (1024 ** 2))
    return "%.1f KB" % (nbytes / 1024)


class MigrationApp:
    def __init__(self, root):
        self.root = root
        self.queue = queue.Queue()
        self.busy = False
        self.scan_rows = []
        self.total_bytes = 0
        self.total_files = 0
        self.root.title(APP_TITLE)
        self.root.geometry("1000x930")
        self.root.minsize(900, 830)
        self.root.configure(bg=C_BG)
        self._set_icon()
        self._build_ui()
        self._refresh_disks()
        self._bind_keys()
        self.root.after(100, self._poll_queue)

    def _set_icon(self):
        ico = os.path.join(ASSETS, "app.ico")
        if os.path.isfile(ico):
            try:
                self.root.iconbitmap(ico)
            except Exception:
                pass
        png = os.path.join(ASSETS, "app.png")
        if os.path.isfile(png):
            try:
                self.app_icon = tk.PhotoImage(file=png).subsample(7, 7)
            except Exception:
                self.app_icon = None
        else:
            self.app_icon = None

    def _center(self):
        self.root.update_idletasks()
        w, h = 1000, 930
        x = max(0, (self.root.winfo_screenwidth() - w) // 2)
        y = max(0, (self.root.winfo_screenheight() - h) // 2)
        self.root.geometry("%dx%d+%d+%d" % (w, h, x, y))

    def _card(self, parent, padx=14, pady=8):
        frame = tk.Frame(parent, bg=C_WHITE, highlightbackground=C_BORDER,
                         highlightthickness=1)
        frame.pack(fill="x", padx=padx, pady=pady)
        return frame

    def _build_ui(self):
        style = ttk.Style()
        if "clam" in style.theme_names():
            style.theme_use("clam")
        style.configure("TNotebook", background=C_BG, borderwidth=0)
        style.configure("TNotebook.Tab", padding=(14, 7), font=("Microsoft YaHei UI", 10))
        style.configure("Treeview", font=("Microsoft YaHei UI", 9), rowheight=24,
                        background=C_WHITE, fieldbackground=C_WHITE)
        style.configure("Treeview.Heading", font=("Microsoft YaHei UI", 9, "bold"),
                        background="#F1F5F9", foreground=C_TEXT)
        style.configure("Blue.Horizontal.TProgressbar", troughcolor=C_TRACK,
                        background=C_BLUE, borderwidth=0, thickness=10)

        # 顶部标题栏
        header = tk.Frame(self.root, bg=C_WHITE, highlightbackground=C_BORDER,
                          highlightthickness=1)
        header.pack(fill="x")
        head_inner = tk.Frame(header, bg=C_WHITE)
        head_inner.pack(fill="x", padx=18, pady=7)
        if self.app_icon:
            tk.Label(head_inner, image=self.app_icon, bg=C_WHITE).pack(side="left", padx=(0, 10))
        title_box = tk.Frame(head_inner, bg=C_WHITE)
        title_box.pack(side="left")
        tk.Label(title_box, text=APP_TITLE, bg=C_WHITE, fg=C_TEXT,
                 font=("Microsoft YaHei UI", 15, "bold")).pack(anchor="w")
        tk.Label(title_box, text=APP_SUBTITLE, bg=C_WHITE, fg=C_MUTED,
                 font=("Microsoft YaHei UI", 9)).pack(anchor="w", pady=(2, 0))

        self.badge = tk.Label(head_inner, text="未预检", bg="#F1F5F9", fg=C_MUTED,
                              font=("Microsoft YaHei UI", 9, "bold"), padx=10, pady=4)
        self.badge.pack(side="right", padx=(8, 0))
        tk.Button(head_inner, text="关于与致谢", command=self._about,
                  bg=C_WHITE, fg=C_BLUE, activeforeground=C_BLUE, activebackground=C_BLUE_LIGHT,
                  relief="flat", cursor="hand2", font=("Microsoft YaHei UI", 9),
                  padx=8, pady=4).pack(side="right")

        # 路径与磁盘卡片
        path_card = self._card(self.root)
        tk.Label(path_card, text="路径设置", bg=C_WHITE, fg=C_TEXT,
                 font=("Microsoft YaHei UI", 10, "bold")).pack(anchor="w", padx=14, pady=(6, 2))
        row = tk.Frame(path_card, bg=C_WHITE)
        row.pack(fill="x", padx=14, pady=2)
        tk.Label(row, text="源目录", width=9, anchor="w", bg=C_WHITE, fg=C_MUTED,
                 font=("Microsoft YaHei UI", 9)).pack(side="left")
        self.src_var = tk.StringVar(value=SRC)
        tk.Entry(row, textvariable=self.src_var, state="readonly", relief="solid",
                 bg="#F8FAFC", fg=C_TEXT, font=("Consolas", 9)).pack(side="left", fill="x", expand=True)

        row2 = tk.Frame(path_card, bg=C_WHITE)
        row2.pack(fill="x", padx=14, pady=(2, 4))
        tk.Label(row2, text="目标目录", width=9, anchor="w", bg=C_WHITE, fg=C_MUTED,
                 font=("Microsoft YaHei UI", 9)).pack(side="left")
        self.target_var = tk.StringVar(value=default_target())
        tk.Entry(row2, textvariable=self.target_var, relief="solid", bg=C_WHITE, fg=C_TEXT,
                 font=("Consolas", 9)).pack(side="left", fill="x", expand=True)
        tk.Button(row2, text="浏览…", command=self._browse_target, width=9,
                  bg=C_BLUE_LIGHT, fg=C_BLUE, activebackground="#DBEAFE", activeforeground=C_BLUE,
                  relief="flat", cursor="hand2", font=("Microsoft YaHei UI", 9),
                  padx=6, pady=3).pack(side="left", padx=(8, 0))

        # 磁盘可视化 + 提示卡
        disk_row = tk.Frame(path_card, bg=C_WHITE)
        disk_row.pack(fill="x", padx=14, pady=(0, 6))
        self.disk_left = tk.Frame(disk_row, bg=C_WHITE)
        self.disk_left.pack(side="left", fill="both", expand=True)
        self.disk_bars = []
        for label in ("系统盘", "目标盘"):
            line = tk.Frame(self.disk_left, bg=C_WHITE)
            line.pack(fill="x", pady=2)
            tk.Label(line, text=label, width=8, anchor="w", bg=C_WHITE, fg=C_MUTED,
                     font=("Microsoft YaHei UI", 9)).pack(side="left")
            track = tk.Frame(line, bg=C_TRACK, height=12)
            track.pack(side="left", fill="x", expand=True, padx=(6, 10))
            fill = tk.Frame(track, bg=C_BLUE, height=12)
            fill.place(relx=0, rely=0, relheight=1, relwidth=0.5)
            info = tk.Label(line, text="—", width=24, anchor="w", bg=C_WHITE, fg=C_TEXT,
                            font=("Microsoft YaHei UI", 8))
            info.pack(side="left")
            self.disk_bars.append((fill, info, label))

        tip = tk.Frame(disk_row, bg=C_ORANGE_LIGHT, highlightbackground="#FED7AA",
                       highlightthickness=1, width=230)
        tip.pack(side="left", padx=(12, 0), fill="y")
        tk.Label(tip, text="迁移只复制、不删除", bg=C_ORANGE_LIGHT, fg=C_ORANGE,
                 font=("Microsoft YaHei UI", 9, "bold")).pack(anchor="w", padx=10, pady=(7, 0))
        tk.Label(tip, text="原目录完整保留，随时可一键回滚", bg=C_ORANGE_LIGHT, fg="#9A3412",
                 font=("Microsoft YaHei UI", 8)).pack(anchor="w", padx=10, pady=(2, 7))

        # 模式选择
        mode_card = self._card(self.root)
        tk.Label(mode_card, text="迁移模式", bg=C_WHITE, fg=C_TEXT,
                 font=("Microsoft YaHei UI", 10, "bold")).pack(anchor="w", padx=14, pady=(5, 2))
        self.mode_var = tk.StringVar(value="env")
        tk.Radiobutton(mode_card, variable=self.mode_var, value="env", bg=C_WHITE,
                       activebackground=C_WHITE, fg=C_TEXT, selectcolor=C_WHITE,
                       font=("Microsoft YaHei UI", 9),
                       text="环境变量模式（推荐）：复制数据 + 改环境变量，不重命名原目录，不受目录占用影响"
                       ).pack(anchor="w", padx=14, pady=1)
        tk.Radiobutton(mode_card, variable=self.mode_var, value="full", bg=C_WHITE,
                       activebackground=C_WHITE, fg=C_TEXT, selectcolor=C_WHITE,
                       font=("Microsoft YaHei UI", 9),
                       text="完整模式（含 Junction）：额外把原目录改名备份并在原路径建目录联接，兼容不读环境变量的组件"
                       ).pack(anchor="w", padx=14, pady=(0, 5))

        # 页签
        nb = ttk.Notebook(self.root)
        nb.pack(fill="both", expand=True, padx=14, pady=(8, 4))
        self.nb = nb

        # Tab 1: 概览与预演
        tab1 = tk.Frame(nb, bg=C_WHITE)
        nb.add(tab1, text="  概览与预演  ")
        bar = tk.Frame(tab1, bg=C_WHITE)
        bar.pack(fill="x", padx=10, pady=8)
        self.scan_btn = tk.Button(bar, text="扫描 / 预演 (F5)", command=self._run_dry_run,
                                  bg=C_BLUE, fg=C_WHITE, activebackground=C_BLUE,
                                  activeforeground=C_WHITE, relief="flat", cursor="hand2",
                                  font=("Microsoft YaHei UI", 9, "bold"), padx=12, pady=5)
        self.scan_btn.pack(side="left", padx=(0, 8))
        tk.Button(bar, text="导出清单", command=self._export_list,
                  bg="#F1F5F9", fg=C_TEXT, activebackground="#E2E8F0",
                  relief="flat", cursor="hand2", font=("Microsoft YaHei UI", 9),
                  padx=12, pady=5).pack(side="left", padx=(0, 8))
        self.preview_status = tk.Label(bar, text="只读扫描，不会改动任何文件", bg=C_WHITE, fg=C_MUTED,
                                       font=("Microsoft YaHei UI", 9))
        self.preview_status.pack(side="right")

        summary = tk.Frame(tab1, bg=C_BLUE_LIGHT)
        summary.pack(fill="x", padx=10, pady=(0, 6))
        self.summary_var = tk.StringVar(value="点击「扫描 / 预演」查看源目录体积分布与迁移预测")
        tk.Label(summary, textvariable=self.summary_var, bg=C_BLUE_LIGHT, fg="#1E40AF",
                 font=("Microsoft YaHei UI", 9), padx=10, pady=5).pack(anchor="w")

        cols = ("name", "desc", "size", "files", "share", "dest")
        self.tree = ttk.Treeview(tab1, columns=cols, show="headings", height=5)
        headings = {
            "name": ("源目录（相对）", 190), "desc": ("内容", 160),
            "size": ("体积", 88), "files": ("文件数", 78),
            "share": ("占比", 78), "dest": ("迁移后位置", 240),
        }
        for key, (text, width) in headings.items():
            self.tree.heading(key, text=text)
            self.tree.column(key, width=width, anchor="w")
        vsb = ttk.Scrollbar(tab1, orient="vertical", command=self.tree.yview)
        self.tree.configure(yscrollcommand=vsb.set)
        self.tree.pack(side="left", fill="both", expand=True, padx=(10, 0), pady=(0, 8))
        vsb.pack(side="left", fill="y", pady=(0, 8))

        # Tab 2: 执行日志
        tab2 = tk.Frame(nb, bg=C_WHITE)
        nb.add(tab2, text="  执行日志  ")
        self.log_text = tk.Text(tab2, wrap="word", state="disabled", bg="#0F172A", fg="#E2E8F0",
                                font=("Consolas", 9), insertbackground=C_WHITE, padx=10, pady=8,
                                height=10)
        self.log_text.tag_configure("ok", foreground="#4ADE80")
        self.log_text.tag_configure("warn", foreground="#FBBF24")
        self.log_text.tag_configure("err", foreground="#F87171")
        self.log_text.tag_configure("info", foreground="#93C5FD")
        sb = ttk.Scrollbar(tab2, orient="vertical", command=self.log_text.yview)
        self.log_text.configure(yscrollcommand=sb.set)
        self.log_text.pack(side="left", fill="both", expand=True, padx=(10, 0), pady=8)
        sb.pack(side="left", fill="y", pady=8)
        self.nb.tab(1, state="hidden")

        # Tab 3: 使用说明
        tab3 = tk.Frame(nb, bg=C_WHITE)
        nb.add(tab3, text="  使用说明  ")
        guide = (
            "使用步骤\n\n"
            "1. 完全退出 WorkBuddy（托盘退出，并在任务管理器确认没有 WorkBuddy-app 残留进程）。\n"
            "2. 选择目标目录，默认沿用已配置的位置；可点「浏览」换盘。\n"
            "3. 选择迁移模式（一般选推荐的「环境变量模式」即可）。\n"
            "4. 点「扫描 / 预演 (F5)」查看各目录体积、文件数与迁移预测，确认目标盘空间充足。\n"
            "5. 勾选底部确认框，点「开始迁移」，观察进度条与执行日志。\n"
            "6. 完成后点「验证落盘」，重启 Windows 或资源管理器，再打开 WorkBuddy 检查历史与插件。\n"
            "7. 稳定运行几天后，点「清理旧目录」释放源盘空间（默认先扫描，确认后才移入回收站）。\n\n"
            "两种模式的区别\n\n"
            "· 环境变量模式：复制数据 + 改环境变量；原目录保持不动，不重命名，不受目录锁影响。\n"
            "· 完整模式：额外把原目录改名 .bak 并在原路径建 Junction，兼容不读环境变量的组件。\n"
            "· 两种模式都会复制数据、都会改环境变量，都不会删除原始数据。\n\n"
            "排障提示\n\n"
            "· 若预检提示「目录被占用」，请彻底退出 WorkBuddy 或改用环境变量模式。\n"
            "· 详细日志位于 %TEMP%\\workbuddy-migrate.log。\n"
            "· 任何异常都可用「一键回滚」撤销环境变量与 Junction 改动。"
        )
        guide_text = tk.Text(tab3, wrap="word", state="disabled", bg=C_WHITE, fg=C_TEXT,
                             font=("Microsoft YaHei UI", 9), padx=16, pady=10, height=10)
        guide_text.insert("1.0", guide)
        guide_sb = ttk.Scrollbar(tab3, orient="vertical", command=guide_text.yview)
        guide_text.configure(yscrollcommand=guide_sb.set)
        guide_text.pack(side="left", fill="both", expand=True, padx=(10, 0), pady=8)
        guide_sb.pack(side="left", fill="y", pady=8)

        # 进度卡片
        prog_card = self._card(self.root)
        p = tk.Frame(prog_card, bg=C_WHITE)
        p.pack(fill="x", padx=14, pady=5)
        self.phase_var = tk.StringVar(value="待命")
        tk.Label(p, textvariable=self.phase_var, bg=C_WHITE, fg=C_TEXT,
                 font=("Microsoft YaHei UI", 9, "bold")).pack(anchor="w", pady=(0, 2))
        self.progress = ttk.Progressbar(p, style="Blue.Horizontal.TProgressbar",
                                        mode="determinate", maximum=100)
        self.progress.pack(fill="x")
        self.progress["value"] = 0

        # 底部操作栏
        foot = self._card(self.root)
        self.ack_var = tk.BooleanVar(value=False)
        tk.Checkbutton(foot, variable=self.ack_var, bg=C_WHITE, activebackground=C_WHITE,
                       fg=C_TEXT, selectcolor=C_WHITE, font=("Microsoft YaHei UI", 9),
                       text="我已完全退出 WorkBuddy 及后台进程（未勾选时禁止开始迁移）"
                       ).pack(anchor="w", padx=14, pady=(5, 3))
        btns = tk.Frame(foot, bg=C_WHITE)
        btns.pack(fill="x", padx=14, pady=(0, 6))
        self.start_btn = self._action_btn(btns, "开始迁移", C_GREEN, self._start_migration)
        self.start_btn.pack(side="right", padx=(8, 0))
        self._action_btn(btns, "清理旧目录", C_RED, self._cleanup).pack(side="right", padx=(8, 0))
        self._action_btn(btns, "一键回滚", C_ORANGE, self._rollback).pack(side="right", padx=(8, 0))
        self._action_btn(btns, "验证落盘", C_BLUE, self._verify_landing).pack(side="right", padx=(8, 0))
        self._action_btn(btns, "预演 (Dry-run)", C_BLUE, self._run_dry_run).pack(side="right", padx=(8, 0))
        self._action_btn(btns, "扫描 / 刷新", "#475569", self._run_dry_run).pack(side="right")

        # 状态栏
        self.status_var = tk.StringVar(value="就绪 · 建议先点「扫描 / 预演」查看预测")
        tk.Label(self.root, textvariable=self.status_var, bg="#E2E8F0", fg=C_MUTED,
                 anchor="w", padx=12, pady=4, font=("Microsoft YaHei UI", 8)).pack(fill="x")
        self._center()

    def _action_btn(self, parent, text, color, command):
        return tk.Button(parent, text=text, command=command, bg=color, fg=C_WHITE,
                         activebackground=color, activeforeground=C_WHITE,
                         relief="flat", cursor="hand2", font=("Microsoft YaHei UI", 9, "bold"),
                         padx=12, pady=6)

    def _bind_keys(self):
        self.root.bind("<F5>", lambda e: self._run_dry_run())
        self.target_var.trace_add("write", lambda *a: self._refresh_disks())

    def _set_badge(self, text, color=C_MUTED, bg="#F1F5F9"):
        self.badge.configure(text=text, fg=color, bg=bg)

    def _set_status(self, text):
        self.status_var.set(text)

    def _set_phase(self, text, pct=None):
        self.phase_var.set(text)
        if pct is not None:
            self.progress["value"] = max(0, min(100, pct))

    def _log(self, text):
        self.log_text.configure(state="normal")
        tag = "info"
        low = text.lower()
        if "[error]" in low or "[block]" in low or "failed" in low or "错误" in text:
            tag = "err"
        elif "warning" in low or "[warn]" in low or "警告" in text:
            tag = "warn"
        elif "[ok]" in low or "ok" in low or "success" in low or "通过" in text or "完成" in text:
            tag = "ok"
        self.log_text.insert("end", text + "\n", tag)
        self.log_text.see("end")
        self.log_text.configure(state="disabled")

    def _refresh_disks(self):
        target = self._target()
        vals = [disk_info(os.path.expanduser("~")), disk_info(target)]
        for (fill, info, label), data in zip(self.disk_bars, vals):
            if data:
                drive, free, total, used_pct = data
                fill.configure(bg=(C_BLUE if label == "系统盘" else C_GREEN))
                fill.place(relwidth=max(0.01, min(1.0, used_pct / 100.0)))
                info.configure(text="可用 %.1f / %.1f GB（%.0f%%）" % (free, total, used_pct))
            else:
                fill.place(relwidth=0.01)
                info.configure(text="盘符不可用")

    def _browse_target(self):
        chosen = filedialog.askdirectory(title="选择数据存放目录", mustexist=False)
        if chosen:
            if os.path.basename(chosen.rstrip("\\/")).lower() != ".workbuddy":
                chosen = os.path.join(chosen, ".workbuddy")
            self.target_var.set(chosen)
            self._refresh_disks()

    def _target(self):
        return self.target_var.get().strip().rstrip("\\/")

    def _collect_preflight(self, with_lock_probe=True):
        checks = []
        target = self._target()
        procs = workbuddy_processes()
        checks.append((not procs, "WorkBuddy 进程已退出" if not procs else "仍有进程：" + ", ".join(procs)))
        src_ok = os.path.isdir(SRC) and not is_reparse_point(SRC)
        checks.append((src_ok, "源目录存在且为实体目录" if src_ok else "源目录不存在或已是链接/联接"))
        same = os.path.normcase(os.path.normpath(target)) == os.path.normcase(os.path.normpath(SRC))
        inside = os.path.normcase(os.path.normpath(target)).startswith(
            os.path.normcase(os.path.normpath(SRC)) + os.sep)
        path_ok = bool(target) and not same and not inside and bool(os.path.splitdrive(target)[0])
        checks.append((path_ok, "目标路径有效且不包含源目录" if path_ok else "目标路径为空、与源相同或位于源内部"))
        info = disk_info(target)
        space_ok = info is not None and info[1] >= 2
        checks.append((space_ok, "目标盘可用空间 %.1f GB" % info[1] if space_ok else "目标盘不可用或空间不足 2 GB"))
        if with_lock_probe and src_ok:
            ok, detail = probe_directory_lock(SRC)
            if self.mode_var.get() == "full":
                checks.append((ok, "目录占用探测：" + detail))
            else:
                checks.append((True, "目录占用探测：" + detail + "（环境变量模式不依赖改名）"))
        env_now = get_user_env("WORKBUDDY_CONFIG_DIR")
        checks.append((True, "当前 WORKBUDDY_CONFIG_DIR = " + (env_now or "<未设置>")))
        return sum(1 for ok, _ in checks if not ok), checks

    def _run_dry_run(self):
        if self.busy:
            return
        self.nb.select(0)
        self._set_status("只读扫描中，正在统计各目录体积与文件数……")
        self._set_phase("扫描源目录体积分布", 5)
        self.preview_status.configure(text="扫描中…（只读，不改动任何文件）", fg=C_BLUE)
        self.scan_btn.configure(state="disabled")

        def worker():
            try:
                rows, root_bytes, root_files = scan_tree(SRC)
                self.queue.put(("scan_done", (rows, root_bytes, root_files)))
            except Exception as exc:
                self.queue.put(("log", "[ERROR] 扫描失败：" + str(exc)))
                self.queue.put(("scan_done", None))

        threading.Thread(target=worker, daemon=True).start()

    def _render_scan(self, data):
        self.scan_btn.configure(state="normal")
        for item in self.tree.get_children():
            self.tree.delete(item)
        if data is None:
            self._set_status("扫描失败，请检查源目录权限。")
            self._set_phase("待命", 0)
            self.preview_status.configure(text="扫描失败", fg=C_RED)
            return
        rows, root_bytes, root_files = data
        self.scan_rows = rows
        total_bytes = root_bytes + sum(r[1] for r in rows)
        total_files = root_files + sum(r[2] for r in rows)
        self.total_bytes = total_bytes
        self.total_files = total_files
        target = self._target()
        for name, size, count, kind in rows:
            share = "%.1f%%" % (100.0 * size / total_bytes) if total_bytes else "0%"
            self.tree.insert("", "end", values=(
                name, DIR_DESC.get(name, "其他数据"), fmt_size(size),
                "{:,}".format(count), share, os.path.join(target, name),
            ))
        self.tree.insert("", "end", values=(
            "（根目录文件）", "配置与数据库等顶层文件", fmt_size(root_bytes),
            "{:,}".format(root_files),
            "%.1f%%" % (100.0 * root_bytes / total_bytes) if total_bytes else "0%", target,
        ))
        info = disk_info(target)
        free_after = (info[1] - total_bytes / (1024 ** 3)) if info else None
        forecast = "总计 %s / %s 个文件 · 预计写入 %s" % (
            fmt_size(total_bytes), "{:,}".format(total_files), fmt_size(total_bytes))
        if free_after is not None:
            forecast += " · 迁移后目标盘预计剩余 %.1f GB" % free_after
            if free_after < 2:
                forecast += "（空间不足，请换盘！）"
        self.summary_var.set(forecast)
        self.preview_status.configure(text="预演完成 · 共 %d 个顶层目录" % len(rows), fg=C_GREEN)
        self._set_phase("预演完成，等待确认", 100)
        self._set_status("预演完成：" + forecast)
        self._set_badge("已预演", C_GREEN, C_GREEN_LIGHT)
        blocking, checks = self._collect_preflight(with_lock_probe=True)
        for ok, text in checks:
            self._log(("[OK] " if ok else "[BLOCK] ") + text)
        self._log("[INFO] 预演完成：%s / %s 个文件；%d 项阻断" % (
            fmt_size(total_bytes), "{:,}".format(total_files), blocking))
        self.nb.tab(1, state="normal")

    def _export_list(self):
        if not self.scan_rows:
            messagebox.showinfo(APP_TITLE, "请先执行「扫描 / 预演」。")
            return
        path = filedialog.asksaveasfilename(
            title="导出迁移清单", defaultextension=".csv",
            filetypes=[("CSV 文件", "*.csv")], initialfile="workbuddy-migrate-list.csv",
        )
        if not path:
            return
        try:
            with open(path, "w", encoding="utf-8-sig", newline="") as fp:
                writer = csv.writer(fp)
                writer.writerow(["源目录", "内容", "体积", "文件数", "占比", "迁移后位置"])
                for row in self.tree.get_children():
                    writer.writerow(self.tree.item(row, "values"))
            messagebox.showinfo(APP_TITLE, "清单已导出：" + path)
        except OSError as exc:
            messagebox.showerror(APP_TITLE, "导出失败：" + str(exc))

    def _advance_phase(self, line):
        low = line.lower()
        if "========== preflight" in low:
            self._set_phase("预检中 · 检查进程与路径", 8)
        elif "========== copy" in low:
            self._set_phase("复制数据中 · robocopy", 15)
        elif "robocopy finished" in low:
            self._set_phase("数据复制完成", 62)
        elif "========== verify" in low:
            self._set_phase("校验关键文件与目录数", 72)
        elif "========== switch over" in low:
            self._set_phase("切换读取指向", 84)
        elif "write probe" in low:
            self._set_phase("验证目标可写", 92)
        elif "setting user environment" in low:
            self._set_phase("写入环境变量并广播", 96)
        elif "========== done" in low:
            self._set_phase("全部完成", 100)

    def _guard_start(self):
        if self.busy:
            return False
        if not self.ack_var.get():
            messagebox.showwarning(APP_TITLE, "请先勾选「我已完全退出 WorkBuddy 及后台进程」。")
            return False
        blocking, checks = self._collect_preflight(with_lock_probe=True)
        for ok, text in checks:
            self._log(("[OK] " if ok else "[BLOCK] ") + text)
        if blocking:
            self._set_status("预检发现 %d 项阻断，已阻止迁移。" % blocking)
            self._set_badge("预检阻断", C_RED, C_RED_LIGHT)
            messagebox.showerror(APP_TITLE, "预检发现 %d 项阻断，请先处理。详见执行日志。" % blocking)
            return False
        env_mode = self.mode_var.get() == "env"
        mode_name = "环境变量模式" if env_mode else "完整模式（含 Junction）"
        hint = ("将复制数据并设置环境变量到：\n%s\n\n原目录保持不动。" % self._target()
                if env_mode else
                "将复制数据、备份原目录、建立 Junction 并设置环境变量到：\n%s\n\n原始目录不会删除。" % self._target())
        return messagebox.askyesno(APP_TITLE, "即将执行" + mode_name + "。\n\n" + hint + "\n\n确认继续？")

    def _begin_task(self, title):
        self.busy = True
        self.start_btn.configure(state="disabled")
        self.scan_btn.configure(state="disabled")
        self.nb.tab(1, state="normal")
        self.nb.select(1)
        self._set_badge("运行中", C_BLUE, C_BLUE_LIGHT)
        self._set_status(title)
        self._set_phase(title, 3)

    def _end_task(self, rc):
        self.busy = False
        self.start_btn.configure(state="normal")
        self.scan_btn.configure(state="normal")
        if rc == 0:
            self._set_badge("已完成", C_GREEN, C_GREEN_LIGHT)
            self._set_status("操作成功完成。")
            if self.progress["value"] < 100:
                self._set_phase("全部完成", 100)
            self._refresh_disks()
        else:
            self._set_badge("失败", C_RED, C_RED_LIGHT)
            self._set_status("操作未成功（退出码 %s），请查看执行日志。" % rc)
            self._log("[ERROR] 失败，详见 %%TEMP%%\\workbuddy-migrate.log")

    def _start_migration(self):
        if not self._guard_start():
            return
        extra = ["-Target", self._target()]
        if self.mode_var.get() == "env":
            extra.append("-EnvOnly")
        self._begin_task("正在迁移数据……")

        def worker():
            try:
                rc = stream_ps(PS_MIGRATE, extra, self.queue)
                self.queue.put(("done", rc))
            except Exception as exc:
                self.queue.put(("log", "[ERROR] " + str(exc)))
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
            "[INFO] 目标目录：" + target,
            ("[OK] 关键项齐全：%d 项" % len(CRITICAL)) if not missing else ("[ERROR] 缺少关键项：" + ", ".join(missing)),
            ("[OK] 环境变量指向目标" if env_ok else "[WARN] 环境变量未指向目标，当前为 " + (env_now or "<未设置>")),
            ("[OK] 目标可写探针通过" if write_ok else "[ERROR] 目标可写探针失败"),
        ]
        self.nb.tab(1, state="normal")
        self.nb.select(1)
        for line in lines:
            self._log(line)
        if not missing and env_ok and write_ok:
            self._set_badge("验证通过", C_GREEN, C_GREEN_LIGHT)
            self._set_status("验证通过：数据、环境变量与写入探针均正常。")
            messagebox.showinfo(APP_TITLE, "验证通过：关键数据、环境变量与写入探针均正常。")
        else:
            self._set_badge("验证异常", C_ORANGE, C_ORANGE_LIGHT)
            self._set_status("验证发现异常，请查看执行日志。")
            messagebox.showwarning(APP_TITLE, "验证未完全通过，请查看执行日志明细。")

    def _rollback(self):
        if self.busy:
            return
        if not messagebox.askyesno(
            APP_TITLE,
            "回滚将移除环境变量与 Junction、还原原目录名（备份仍保留）。\n"
            "请先完全退出 WorkBuddy。确认继续？",
        ):
            return
        self._begin_task("正在回滚……")

        def worker():
            try:
                rc = stream_ps(PS_ROLLBACK, [], self.queue)
                self.queue.put(("done", rc))
            except Exception as exc:
                self.queue.put(("log", "[ERROR] " + str(exc)))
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
        self._begin_task("正在扫描可清理的旧目录……")

        def worker():
            try:
                rc, out, err = run_ps(PS_CLEANUP)
                for line in (out + "\n" + err).splitlines():
                    self.queue.put(("log", line))
                if rc != 0:
                    self.queue.put(("done", rc))
                    return
                self.queue.put(("confirm_cleanup", None))
            except Exception as exc:
                self.queue.put(("log", "[ERROR] " + str(exc)))
                self.queue.put(("done", 1))

        threading.Thread(target=worker, daemon=True).start()

    def _confirm_cleanup(self):
        self.busy = False
        self.start_btn.configure(state="normal")
        self.scan_btn.configure(state="normal")
        self._set_status("扫描完成，等待确认是否移入回收站。")
        if messagebox.askyesno(
            APP_TITLE,
            "确认把扫描出的旧目录移入回收站？\n\n"
            "· 可从回收站恢复，清空回收站后才会真正释放空间\n"
            "· 脚本会再次校验环境变量与新目录完整性\n\n确认继续？",
        ):
            self._begin_task("正在移入回收站……")

            def worker():
                try:
                    rc, out, err = run_ps(PS_CLEANUP, ["-Confirm"], stdin_text="YES\n")
                    for line in (out + "\n" + err).splitlines():
                        self.queue.put(("log", line))
                    self.queue.put(("done", rc))
                except Exception as exc:
                    self.queue.put(("log", "[ERROR] " + str(exc)))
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
                    text = str(value)
                    self._log(text)
                    if self.busy:
                        self._advance_phase(text)
                elif kind == "scan_done":
                    self._render_scan(value)
                elif kind == "confirm_cleanup":
                    self._confirm_cleanup()
                elif kind == "done":
                    self._end_task(value)
        except queue.Empty:
            pass
        self.root.after(100, self._poll_queue)


def main():
    root = tk.Tk()
    MigrationApp(root)
    root.mainloop()


if __name__ == "__main__":
    main()
