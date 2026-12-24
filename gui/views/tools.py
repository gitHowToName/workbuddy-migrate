# -*- coding: utf-8 -*-
"""工具箱：部分迁移、归档备份、搬回默认位置、自检与验证。"""

import os
import re
import tkinter as tk
from tkinter import filedialog, ttk

from core_utils import EnvHelper
from theme import Fonts, Palette

CACHE_NAMES = {
    "cache", "blobs", "file-tree-manifests", "clipboard-images",
    "artifact-index", "changes-detail", "changes-index", "file-history",
    "tmp", "temp", "thumbnails", "crash-dumps",
}
REDOWNLOAD_NAMES = {
    "binaries", "vendor", "app", "native-runtimes", "ima-file-viewer",
    "connectors-marketplace", "logs", "traces", "audit-log", "telemetry",
}
STATEFUL_NAMES = {
    "workspace", "sessions", "projects", "plugins", "skills", "mcp-cache",
}
CORE_NAMES = {
    "auth", "security", "memory", "settings", "config", "device-id", "keyblob",
}
GUID_RE = re.compile(r"^[0-9a-fA-F-]{36}$")
PERSONAL_RE = re.compile(r"^user-[0-9a-fA-F-]{36}-personal$")

TIER_LABELS = {
    "cache": ("缓存 · 可重建", Palette.SUCCESS),
    "redownload": ("可重下", Palette.ACCENT),
    "stateful": ("有状态", Palette.WARNING),
    "core": ("核心 · 禁止", Palette.DANGER),
    "unknown": ("未识别 · 保守", Palette.MUTED),
}


def classify(name):
    """与 core/partial-migrate.ps1 保持一致的分级规则。"""
    if name in CORE_NAMES:
        return "core"
    if name in CACHE_NAMES:
        return "cache"
    if name in REDOWNLOAD_NAMES:
        return "redownload"
    if name in STATEFUL_NAMES:
        return "stateful"
    if GUID_RE.match(name) or PERSONAL_RE.match(name) or name.endswith("-tmp"):
        return "cache"
    return "unknown"


class ToolsView(tk.Frame):
    """以标签页组织的扩展工具集合。"""

    def __init__(self, master, source_var, target_var, callbacks):
        super().__init__(master, bg=Palette.CANVAS)
        self.source_var = source_var
        self.target_var = target_var
        self.callbacks = callbacks
        self.check_vars = {}
        self._build()

    def _head(self, parent, title, subtitle, major=False):
        box = tk.Frame(parent, bg=Palette.CANVAS)
        box.pack(fill="x", padx=20, pady=(14 if major else 10, 8))
        tk.Label(box, text=title, bg=Palette.CANVAS, fg=Palette.INK,
                 font=Fonts.H1 if major else Fonts.H2).pack(anchor="w")
        tk.Label(box, text=subtitle, bg=Palette.CANVAS, fg=Palette.MUTED,
                 font=Fonts.SMALL).pack(anchor="w", pady=(2, 0))

    def _card(self, parent):
        card = tk.Frame(parent, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                        highlightthickness=1)
        card.pack(fill="both", expand=True, padx=20, pady=(0, 14))
        return card

    def _build(self):
        self._head(self, "工具箱", "部分迁移、归档备份、搬回默认位置与环境自检", major=True)
        self.notebook = ttk.Notebook(self)
        self.notebook.pack(fill="both", expand=True, padx=20, pady=(0, 14))
        self.tab_partial = tk.Frame(self.notebook, bg=Palette.CANVAS)
        self.tab_archive = tk.Frame(self.notebook, bg=Palette.CANVAS)
        self.tab_restore = tk.Frame(self.notebook, bg=Palette.CANVAS)
        self.tab_junction = tk.Frame(self.notebook, bg=Palette.CANVAS)
        self.tab_check = tk.Frame(self.notebook, bg=Palette.CANVAS)
        for tab, title in ((self.tab_partial, "部分迁移"), (self.tab_archive, "归档备份"),
                           (self.tab_restore, "搬回默认"), (self.tab_junction, "Junction 兜底"),
                           (self.tab_check, "自检与验证")):
            self.notebook.add(tab, text=title)
        self._build_partial()
        self._build_archive()
        self._build_restore()
        self._build_junction()
        self._build_check()

    def _build_partial(self):
        self._head(self.tab_partial, "按顶层目录分级勾选",
                   "仅迁移可重建或可重下的数据，核心凭据与数据库禁止勾选；每个目录使用独立 Junction")
        card = self._card(self.tab_partial)
        bar = tk.Frame(card, bg=Palette.SURFACE)
        bar.pack(fill="x", padx=14, pady=(12, 6))
        for label, preset in (("刷新列表", "_refresh"), ("使用当前生效目录", "_env"),
                              ("全选缓存", "cache"),
                              ("缓存+可重下（推荐）", "recommended"), ("清空", "none")):
            if preset == "_env":
                cmd = self._use_active_dir
            elif preset == "_refresh":
                cmd = self.refresh_partial
            else:
                cmd = lambda p=preset: self.apply_preset(p)
            tk.Button(bar, text=label, command=cmd,
                      bg=Palette.ACCENT_SOFT, fg=Palette.ACCENT,
                      activebackground="#DBEAFE", activeforeground=Palette.ACCENT,
                      relief="flat", cursor="hand2", font=Fonts.SMALL,
                      padx=8, pady=4).pack(side="left", padx=(0, 6))

        # 先放操作按钮，再放可伸缩清单，保证窄窗口下按钮不会被挤出可视区域
        actions = tk.Frame(card, bg=Palette.SURFACE)
        actions.pack(fill="x", padx=14, pady=(0, 8))
        tk.Button(actions, text="执行部分迁移", command=self._on_partial,
                  bg=Palette.SUCCESS, fg=Palette.SURFACE, relief="flat", cursor="hand2",
                  font=Fonts.BUTTON, padx=12, pady=6).pack(side="left", padx=(0, 8))
        tk.Button(actions, text="撤销部分迁移", command=self.callbacks["partial_rollback"],
                  bg=Palette.WARNING, fg=Palette.SURFACE, relief="flat", cursor="hand2",
                  font=Fonts.BUTTON, padx=12, pady=6).pack(side="left")

        list_frame = tk.Frame(card, bg=Palette.SURFACE)
        list_frame.pack(fill="both", expand=True, padx=14, pady=(0, 10))
        canvas = tk.Canvas(list_frame, bg=Palette.SURFACE, highlightthickness=0, height=160)
        sb = ttk.Scrollbar(list_frame, orient="vertical", command=canvas.yview)
        self.partial_rows = tk.Frame(canvas, bg=Palette.SURFACE)
        canvas.configure(yscrollcommand=sb.set)
        canvas.pack(side="left", fill="both", expand=True)
        sb.pack(side="left", fill="y")
        canvas.create_window((0, 0), window=self.partial_rows, anchor="nw")
        self.partial_rows.bind("<Configure>", lambda _e: canvas.configure(scrollregion=canvas.bbox("all")))
        self._partial_canvas = canvas
        canvas._scroll_target = canvas

        self.refresh_partial()

    def _use_active_dir(self):
        active = EnvHelper.config_dir()
        if active:
            self.source_var.set(active)
            self.refresh_partial()

    def refresh_partial(self):
        for child in self.partial_rows.winfo_children():
            child.destroy()
        self.check_vars.clear()
        source = self.source_var.get().strip().strip('"')
        if re.match(r"^[A-Za-z]:[\\/]$", source):
            source = source[0] + ":\\"
        else:
            source = source.rstrip("\\/")
        try:
            names = sorted(e.name for e in os.scandir(source)
                           if e.is_dir(follow_symlinks=False))
        except OSError:
            names = []
        if not names:
            tk.Label(self.partial_rows, text="源目录不可用，请先在「01 路径与模式」确认源目录。",
                     bg=Palette.SURFACE, fg=Palette.MUTED, font=Fonts.BODY,
                     padx=10, pady=12).pack(anchor="w")
            return
        for name in names:
            tier = classify(name)
            label, color = TIER_LABELS[tier]
            row = tk.Frame(self.partial_rows, bg=Palette.SURFACE)
            row.pack(fill="x", padx=6, pady=2)
            var = tk.BooleanVar(value=(tier in ("cache", "redownload")))
            cb = tk.Checkbutton(row, variable=var, state="disabled" if tier == "core" else "normal",
                                bg=Palette.SURFACE, activebackground=Palette.SURFACE,
                                text=name, font=Fonts.MONO, anchor="w", width=36)
            cb.pack(side="left")
            tk.Label(row, text=label, bg=Palette.SURFACE, fg=color,
                     font=Fonts.SMALL, width=18, anchor="w").pack(side="left")
            self.check_vars[name] = var
        self._partial_canvas.configure(scrollregion=self.partial_rows.bbox("all"))

    def apply_preset(self, preset):
        for name, var in self.check_vars.items():
            tier = classify(name)
            if tier == "core":
                var.set(False)
            elif preset == "cache":
                var.set(tier == "cache")
            elif preset == "recommended":
                var.set(tier in ("cache", "redownload"))
            else:
                var.set(False)

    def _on_partial(self):
        selected = [name for name, var in self.check_vars.items() if var.get()]
        self.callbacks["partial"](selected)

    def _build_archive(self):
        self._head(self.tab_archive, "归档备份为压缩包",
                   "优先调用 7-Zip（LZMA2），未安装时回退到内置 Zip；校验完整性通过后才允许删除原备份")
        card = self._card(self.tab_archive)
        box = tk.Frame(card, bg=Palette.SURFACE)
        box.pack(fill="x", padx=16, pady=(14, 8))
        tk.Label(box, text="压缩包路径（留空则自动生成）", bg=Palette.SURFACE,
                 fg=Palette.MUTED, font=Fonts.BODY).pack(anchor="w")
        row = tk.Frame(box, bg=Palette.SURFACE)
        row.pack(fill="x", pady=(4, 0))
        self.archive_var = tk.StringVar()
        tk.Entry(row, textvariable=self.archive_var, relief="solid",
                 bg=Palette.SURFACE, fg=Palette.INK, font=Fonts.MONO).pack(
                     side="left", fill="x", expand=True, ipady=3)
        tk.Button(row, text="浏览…", command=self._browse_archive,
                  bg=Palette.ACCENT_SOFT, fg=Palette.ACCENT, relief="flat",
                  cursor="hand2", font=Fonts.BODY, padx=10, pady=4).pack(side="left", padx=(8, 0))

        opts = tk.Frame(card, bg=Palette.SURFACE)
        opts.pack(fill="x", padx=16, pady=(10, 0))
        self.delete_backup_var = tk.BooleanVar(value=False)
        self.permanent_var = tk.BooleanVar(value=False)
        self.delete_backup_var.trace_add("write", lambda *_a: self._sync_delete_options())
        self.permanent_var.trace_add("write", lambda *_a: self._sync_delete_options())
        self.delete_cb = tk.Checkbutton(
            opts, text="校验通过后删除原备份（默认移入回收站）",
            variable=self.delete_backup_var, bg=Palette.SURFACE,
            activebackground=Palette.SURFACE, font=Fonts.BODY,
            anchor="w")
        self.delete_cb.pack(anchor="w", pady=2)
        self.permanent_cb = tk.Checkbutton(
            opts, text="永久删除原备份（不可恢复，需二次确认）",
            variable=self.permanent_var, bg=Palette.SURFACE,
            activebackground=Palette.SURFACE, font=Fonts.BODY,
            fg=Palette.DANGER, anchor="w")
        self.permanent_cb.pack(anchor="w", pady=2)
        self._sync_delete_options()
        tk.Button(card, text="创建归档", command=self._on_archive,
                  bg=Palette.ACCENT, fg=Palette.SURFACE, relief="flat",
                  cursor="hand2", font=Fonts.BUTTON, padx=14, pady=7).pack(anchor="w", padx=16, pady=14)
        tk.Label(card,
                 text="安全限制：拒绝把压缩包放进被压缩目录内部，拒绝覆盖已有压缩包；"
                      "删除原备份前会再次校验新目录关键项与环境变量。",
                 bg=Palette.WARNING_SOFT, fg="#9A3412", font=Fonts.SMALL,
                 wraplength=720, justify="left", padx=10, pady=8).pack(fill="x", padx=16, pady=(0, 14))

    def _sync_delete_options(self):
        """让「永久删除」与「删除原备份」联动，保证界面与实际执行一致。"""
        permanent = self.permanent_var.get()
        delete = self.delete_backup_var.get()
        if permanent and not delete:
            self.delete_backup_var.set(True)
            return
        if not delete and permanent:
            self.permanent_var.set(False)
            return
        self.delete_cb.configure(state="disabled" if permanent else "normal")
        self.permanent_cb.configure(state="normal" if delete else "disabled")

    def _browse_archive(self):
        path = filedialog.asksaveasfilename(
            title="选择压缩包保存位置", defaultextension=".7z",
            filetypes=[("7-Zip 压缩包", "*.7z"), ("Zip 压缩包", "*.zip")],
        )
        if path:
            self.archive_var.set(path)

    def _on_archive(self):
        self.callbacks["archive"](self.archive_var.get().strip(),
                                  self.delete_backup_var.get(),
                                  self.permanent_var.get())

    def _build_restore(self):
        self._head(self.tab_restore, "搬回默认位置（撤销迁移）",
                   "把新盘数据搬回 %USERPROFILE%\\.workbuddy，采用同盘中转 + 原子改名，失败自动退回原状")
        card = self._card(self.tab_restore)
        tk.Label(card,
                 text="该操作与「一键回滚」不同：\n\n"
                      "· 一键回滚：还原迁移前的 .bak 备份目录；\n"
                      "· 搬回默认位置：把当前生效的新目录数据完整搬回系统盘默认路径，\n"
                      "  适用于环境变量模式已清理旧目录、或希望重新使用默认路径的场景。\n\n"
                      "流程：复制到同卷中转目录 → 逐文件校验 → 撤环境变量与 Junction →\n"
                      "原子改名到正式位置。任一步骤失败都会自动恢复原有配置，新盘副本保留不删。",
                 bg=Palette.SURFACE, fg=Palette.INK, font=Fonts.BODY,
                 wraplength=720, justify="left", padx=16, pady=14).pack(anchor="w")
        tk.Button(card, text="搬回默认位置", command=self.callbacks["restore"],
                  bg=Palette.WARNING, fg=Palette.SURFACE, relief="flat",
                  cursor="hand2", font=Fonts.BUTTON, padx=14, pady=7).pack(anchor="w", padx=16, pady=(4, 14))

    def _build_junction(self):
        self._head(self.tab_junction, "补齐 Junction 兜底",
                   "让不读环境变量的组件通过旧路径透明写入新盘")
        card = self._card(self.tab_junction)
        tk.Label(card,
                 text="适用情形\n\n"
                      "环境变量模式迁移后，若旧路径 %USERPROFILE%\\.workbuddy 又出现\n"
                      "logs、local-models、browser-runtime 等目录并持续写入，说明部分组件\n"
                      "硬编码使用默认路径，完全不读 WORKBUDDY_CONFIG_DIR。此时不要直接清理\n"
                      "旧目录，否则会丢失这些新数据且旧目录很快又被重建。\n\n"
                      "执行流程\n\n"
                      "1. 检查 WorkBuddy 已退出、当前生效目录关键项齐全；\n"
                      "2. 把旧路径中新增内容合并回当前生效目录（不回退较新目标文件）；\n"
                      "3. 逐文件校验合并结果；\n"
                      "4. 旧路径改名 .bak-junction-* 保留，并建立指向新目录的 Junction；\n"
                      "5. 任一步骤失败自动还原目录名，环境变量保持不变。",
                 bg=Palette.SURFACE, fg=Palette.INK, font=Fonts.BODY,
                 wraplength=720, justify="left", padx=16, pady=14).pack(anchor="w")
        tk.Button(card, text="补齐 Junction 兜底", command=self.callbacks["junction"],
                  bg=Palette.ACCENT, fg=Palette.SURFACE, relief="flat",
                  cursor="hand2", font=Fonts.BUTTON, padx=14, pady=7).pack(anchor="w", padx=16, pady=(0, 14))

    def _build_check(self):
        self._head(self.tab_check, "自检与验证",
                   "沙箱自检不触碰真实数据目录；链接验证检查环境变量、Junction 指向与写入探针")
        card = self._card(self.tab_check)
        bar = tk.Frame(card, bg=Palette.SURFACE)
        bar.pack(fill="x", padx=16, pady=(14, 8))
        tk.Button(bar, text="验证链接与落盘", command=self.callbacks["verify"],
                  bg=Palette.ACCENT, fg=Palette.SURFACE, relief="flat",
                  cursor="hand2", font=Fonts.BUTTON, padx=12, pady=6).pack(side="left", padx=(0, 8))
        tk.Button(bar, text="运行沙箱自检", command=self.callbacks["selftest"],
                  bg=Palette.SURFACE, fg=Palette.INK, relief="solid",
                  cursor="hand2", font=Fonts.BUTTON, padx=12, pady=6).pack(side="left")
        text = tk.Text(card, wrap="word", bg="#0F172A", fg="#E2E8F0",
                       font=Fonts.MONO, padx=12, pady=10, height=12, state="disabled")
        sb = ttk.Scrollbar(card, orient="vertical", command=text.yview)
        text.configure(yscrollcommand=sb.set)
        text.pack(side="left", fill="both", expand=True, padx=(16, 0), pady=(0, 14))
        sb.pack(side="left", fill="y", pady=(0, 14))
        self.check_text = text
        text._scroll_target = text

    def select_check_tab(self):
        """切到「自检与验证」标签页。"""
        self.notebook.select(self.tab_check)

    def clear_check(self):
        """开始新一轮验证或自检前清空旧结果。"""
        self.check_text.configure(state="normal")
        self.check_text.delete("1.0", "end")
        self.check_text.configure(state="disabled")

    def append_check(self, line):
        self.check_text.configure(state="normal")
        self.check_text.insert("end", line + "\n")
        total = int(self.check_text.index("end-1c").split(".")[0])
        if total > 3000:
            self.check_text.delete("1.0", "501.0")
            self.check_text.insert("1.0", "... [已折叠前 500 行]\n")
        self.check_text.see("end")
        self.check_text.configure(state="disabled")
