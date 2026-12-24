# -*- coding: utf-8 -*-
"""工具箱：部分迁移、归档备份、搬回默认位置、自检与验证。"""

import os
import re
import tkinter as tk
from tkinter import filedialog, ttk

from core_utils import EnvHelper
from i18n import TextRegistry, t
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

TIER_KEYS = {
    "cache": ("tools.tier.cache", Palette.SUCCESS),
    "redownload": ("tools.tier.redownload", Palette.ACCENT),
    "stateful": ("tools.tier.stateful", Palette.WARNING),
    "core": ("tools.tier.core", Palette.DANGER),
    "unknown": ("tools.tier.unknown", Palette.MUTED),
}


def tier_labels(lang=None):
    """按当前语言返回 (分级说明, 颜色)。"""
    return {key: (t(text_key, lang=lang), color)
            for key, (text_key, color) in TIER_KEYS.items()}


TIER_LABELS = tier_labels()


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
        self.registry = TextRegistry()
        self.check_vars = {}
        self._tab_specs = []
        self._build()

    def _head(self, parent, title_key, subtitle_key, major=False):
        box = tk.Frame(parent, bg=Palette.CANVAS)
        box.pack(fill="x", padx=20, pady=(14 if major else 10, 8))
        self.registry.bind(
            tk.Label(box, bg=Palette.CANVAS, fg=Palette.INK,
                     font=Fonts.H1 if major else Fonts.H2),
            title_key,
        ).pack(anchor="w")
        self.registry.bind(
            tk.Label(box, bg=Palette.CANVAS, fg=Palette.MUTED, font=Fonts.SMALL),
            subtitle_key,
        ).pack(anchor="w", pady=(2, 0))

    def _card(self, parent):
        card = tk.Frame(parent, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                        highlightthickness=1)
        card.pack(fill="both", expand=True, padx=20, pady=(0, 14))
        return card

    def _build(self):
        self._head(self, "tools.title", "tools.subtitle", major=True)
        self.notebook = ttk.Notebook(self)
        self.notebook.pack(fill="both", expand=True, padx=20, pady=(0, 14))
        self.tab_partial = tk.Frame(self.notebook, bg=Palette.CANVAS)
        self.tab_archive = tk.Frame(self.notebook, bg=Palette.CANVAS)
        self.tab_restore = tk.Frame(self.notebook, bg=Palette.CANVAS)
        self.tab_junction = tk.Frame(self.notebook, bg=Palette.CANVAS)
        self.tab_check = tk.Frame(self.notebook, bg=Palette.CANVAS)
        self._tab_specs = (
            (self.tab_partial, "tools.tab.partial"),
            (self.tab_archive, "tools.tab.archive"),
            (self.tab_restore, "tools.tab.restore"),
            (self.tab_junction, "tools.tab.junction"),
            (self.tab_check, "tools.tab.check"),
        )
        for tab, title_key in self._tab_specs:
            self.notebook.add(tab, text=t(title_key))
        self._build_partial()
        self._build_archive()
        self._build_restore()
        self._build_junction()
        self._build_check()

    def refresh_language(self):
        self.registry.refresh()
        for tab, title_key in self._tab_specs:
            self.notebook.tab(tab, text=t(title_key))
        self.refresh_partial()

    def _build_partial(self):
        self._head(self.tab_partial, "tools.partial.title", "tools.partial.subtitle")
        card = self._card(self.tab_partial)
        bar = tk.Frame(card, bg=Palette.SURFACE)
        bar.pack(fill="x", padx=14, pady=(12, 6))
        for label_key, preset in (("tools.partial.btn_refresh", "_refresh"),
                                  ("tools.partial.btn_active", "_env"),
                                  ("tools.partial.btn_cache", "cache"),
                                  ("tools.partial.btn_recommended", "recommended"),
                                  ("tools.partial.btn_none", "none")):
            if preset == "_env":
                cmd = self._use_active_dir
            elif preset == "_refresh":
                cmd = self.refresh_partial
            else:
                cmd = lambda p=preset: self.apply_preset(p)
            self.registry.bind(
                tk.Button(bar, command=cmd,
                          bg=Palette.ACCENT_SOFT, fg=Palette.ACCENT,
                          activebackground="#DBEAFE", activeforeground=Palette.ACCENT,
                          relief="flat", cursor="hand2", font=Fonts.SMALL,
                          padx=8, pady=4),
                label_key,
            ).pack(side="left", padx=(0, 6))

        # 先放操作按钮，再放可伸缩清单，保证窄窗口下按钮不会被挤出可视区域
        actions = tk.Frame(card, bg=Palette.SURFACE)
        actions.pack(fill="x", padx=14, pady=(0, 8))
        self.registry.bind(
            tk.Button(actions, command=self._on_partial,
                      bg=Palette.SUCCESS, fg=Palette.SURFACE, relief="flat", cursor="hand2",
                      font=Fonts.BUTTON, padx=12, pady=6),
            "tools.partial.btn_run",
        ).pack(side="left", padx=(0, 8))
        self.registry.bind(
            tk.Button(actions, command=self.callbacks["partial_rollback"],
                      bg=Palette.WARNING, fg=Palette.SURFACE, relief="flat", cursor="hand2",
                      font=Fonts.BUTTON, padx=12, pady=6),
            "tools.partial.btn_undo",
        ).pack(side="left")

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
        old_vars = self.check_vars
        self.check_vars = {}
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
            self.registry.bind(
                tk.Label(self.partial_rows, bg=Palette.SURFACE, fg=Palette.MUTED,
                         font=Fonts.BODY, padx=10, pady=12),
                "tools.partial.no_source",
            ).pack(anchor="w")
            return
        for name in names:
            tier = classify(name)
            label_text, color = TIER_KEYS[tier]
            row = tk.Frame(self.partial_rows, bg=Palette.SURFACE)
            row.pack(fill="x", padx=6, pady=2)
            default = (old_vars[name].get() if name in old_vars
                       else (tier in ("cache", "redownload")))
            var = tk.BooleanVar(value=default)
            cb = tk.Checkbutton(row, variable=var, state="disabled" if tier == "core" else "normal",
                                bg=Palette.SURFACE, activebackground=Palette.SURFACE,
                                text=name, font=Fonts.MONO, anchor="w", width=36)
            cb.pack(side="left")
            tier_lbl = tk.Label(row, bg=Palette.SURFACE, fg=color,
                                font=Fonts.SMALL, width=20, anchor="w")
            tier_lbl.configure(text=t(label_text))
            tier_lbl.pack(side="left")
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
        self._head(self.tab_archive, "tools.archive.title", "tools.archive.subtitle")
        card = self._card(self.tab_archive)
        box = tk.Frame(card, bg=Palette.SURFACE)
        box.pack(fill="x", padx=16, pady=(14, 8))
        self.registry.bind(
            tk.Label(box, bg=Palette.SURFACE, fg=Palette.MUTED, font=Fonts.BODY),
            "tools.archive.path_label",
        ).pack(anchor="w")
        row = tk.Frame(box, bg=Palette.SURFACE)
        row.pack(fill="x", pady=(4, 0))
        self.archive_var = tk.StringVar()
        tk.Entry(row, textvariable=self.archive_var, relief="solid",
                 bg=Palette.SURFACE, fg=Palette.INK, font=Fonts.MONO).pack(
                     side="left", fill="x", expand=True, ipady=3)
        self.registry.bind(
            tk.Button(row, command=self._browse_archive,
                      bg=Palette.ACCENT_SOFT, fg=Palette.ACCENT, relief="flat",
                      cursor="hand2", font=Fonts.BODY, padx=10, pady=4),
            "tools.archive.browse",
        ).pack(side="left", padx=(8, 0))

        opts = tk.Frame(card, bg=Palette.SURFACE)
        opts.pack(fill="x", padx=16, pady=(10, 0))
        self.delete_backup_var = tk.BooleanVar(value=False)
        self.permanent_var = tk.BooleanVar(value=False)
        self.delete_backup_var.trace_add("write", lambda *_a: self._sync_delete_options())
        self.permanent_var.trace_add("write", lambda *_a: self._sync_delete_options())
        self.delete_cb = tk.Checkbutton(
            opts, variable=self.delete_backup_var, bg=Palette.SURFACE,
            activebackground=Palette.SURFACE, font=Fonts.BODY, anchor="w")
        self.registry.bind(self.delete_cb, "tools.archive.delete_cb")
        self.delete_cb.pack(anchor="w", pady=2)
        self.permanent_cb = tk.Checkbutton(
            opts, variable=self.permanent_var, bg=Palette.SURFACE,
            activebackground=Palette.SURFACE, font=Fonts.BODY,
            fg=Palette.DANGER, anchor="w")
        self.registry.bind(self.permanent_cb, "tools.archive.permanent_cb")
        self.permanent_cb.pack(anchor="w", pady=2)
        self._sync_delete_options()
        self.registry.bind(
            tk.Button(card, command=self._on_archive,
                      bg=Palette.ACCENT, fg=Palette.SURFACE, relief="flat",
                      cursor="hand2", font=Fonts.BUTTON, padx=14, pady=7),
            "tools.archive.btn_create",
        ).pack(anchor="w", padx=16, pady=14)
        self.registry.bind(
            tk.Label(card, bg=Palette.WARNING_SOFT, fg="#9A3412", font=Fonts.SMALL,
                     wraplength=720, justify="left", padx=10, pady=8),
            "tools.archive.note",
        ).pack(fill="x", padx=16, pady=(0, 14))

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
            title=t("tools.archive.dialog_title"), defaultextension=".7z",
            filetypes=[(t("tools.archive.ft_7z"), "*.7z"),
                       (t("tools.archive.ft_zip"), "*.zip")],
        )
        if path:
            self.archive_var.set(path)

    def _on_archive(self):
        self.callbacks["archive"](self.archive_var.get().strip(),
                                  self.delete_backup_var.get(),
                                  self.permanent_var.get())

    def _build_restore(self):
        self._head(self.tab_restore, "tools.restore.title", "tools.restore.subtitle")
        card = self._card(self.tab_restore)
        self.registry.bind(
            tk.Label(card, bg=Palette.SURFACE, fg=Palette.INK, font=Fonts.BODY,
                     wraplength=720, justify="left", padx=16, pady=14),
            "tools.restore.desc",
        ).pack(anchor="w")
        self.registry.bind(
            tk.Button(card, command=self.callbacks["restore"],
                      bg=Palette.WARNING, fg=Palette.SURFACE, relief="flat",
                      cursor="hand2", font=Fonts.BUTTON, padx=14, pady=7),
            "tools.restore.btn",
        ).pack(anchor="w", padx=16, pady=(4, 14))

    def _build_junction(self):
        self._head(self.tab_junction, "tools.junction.title", "tools.junction.subtitle")
        card = self._card(self.tab_junction)
        self.registry.bind(
            tk.Label(card, bg=Palette.SURFACE, fg=Palette.INK, font=Fonts.BODY,
                     wraplength=720, justify="left", padx=16, pady=14),
            "tools.junction.desc",
        ).pack(anchor="w")
        self.registry.bind(
            tk.Button(card, command=self.callbacks["junction"],
                      bg=Palette.ACCENT, fg=Palette.SURFACE, relief="flat",
                      cursor="hand2", font=Fonts.BUTTON, padx=14, pady=7),
            "tools.junction.btn",
        ).pack(anchor="w", padx=16, pady=(0, 14))

    def _build_check(self):
        self._head(self.tab_check, "tools.check.title", "tools.check.subtitle")
        card = self._card(self.tab_check)
        bar = tk.Frame(card, bg=Palette.SURFACE)
        bar.pack(fill="x", padx=16, pady=(14, 8))
        self.registry.bind(
            tk.Button(bar, command=self.callbacks["verify"],
                      bg=Palette.ACCENT, fg=Palette.SURFACE, relief="flat",
                      cursor="hand2", font=Fonts.BUTTON, padx=12, pady=6),
            "tools.check.btn_verify",
        ).pack(side="left", padx=(0, 8))
        self.registry.bind(
            tk.Button(bar, command=self.callbacks["selftest"],
                      bg=Palette.SURFACE, fg=Palette.INK, relief="solid",
                      cursor="hand2", font=Fonts.BUTTON, padx=12, pady=6),
            "tools.check.btn_selftest",
        ).pack(side="left")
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
            self.check_text.insert("1.0", t("tools.check.trimmed", count=500))
        self.check_text.see("end")
        self.check_text.configure(state="disabled")
