# -*- coding: utf-8 -*-
"""步骤 01：路径与迁移模式设置。"""

import tkinter as tk
from tkinter import ttk

from i18n import TextRegistry, t
from theme import Fonts, Palette

# (键名, 标题 i18n 键, 说明 i18n 键, 默认勾选, 是否锁定)
OPTION_KEYS = (
    ("copy", "setup.opt.copy_title", "setup.opt.copy_desc", True, True),
    ("env", "setup.opt.env_title", "setup.opt.env_desc", True, False),
    ("codebuddy_env", "setup.opt.codebuddy_env_title", "setup.opt.codebuddy_env_desc", True, False),
    ("junction", "setup.opt.junction_title", "setup.opt.junction_desc", False, False),
    ("strict_verify", "setup.opt.strict_verify_title", "setup.opt.strict_verify_desc", True, False),
    ("lock_probe", "setup.opt.lock_probe_title", "setup.opt.lock_probe_desc", True, False),
    ("broadcast", "setup.opt.broadcast_title", "setup.opt.broadcast_desc", True, False),
    ("close_app", "setup.opt.close_app_title", "setup.opt.close_app_desc", True, False),
)


def option_items(lang=None):
    """按当前语言返回 (键名, 显示标题, 说明, 默认勾选, 是否锁定)。"""
    return [(key, t(title_key, lang=lang), t(desc_key, lang=lang), default, locked)
            for key, title_key, desc_key, default, locked in OPTION_KEYS]


# 兼容旧引用
OPTION_ITEMS = option_items()


class SetupView(tk.Frame):
    """源目录、目标目录、切换方式与执行项目清单。"""

    def __init__(self, master, source_var, target_var, mode_var,
                 on_browse_source, on_browse_target):
        super().__init__(master, bg=Palette.CANVAS)
        self.mode_var = mode_var
        self.registry = TextRegistry()
        self.option_vars = {}
        self._build(source_var, target_var, mode_var, on_browse_source, on_browse_target)
        mode_var.trace_add("write", lambda *_a: self._sync_mode_options())

    def _build(self, source_var, target_var, mode_var, on_browse_source, on_browse_target):
        # 可滚动容器：新增执行项目清单后，小窗口也能完整操作
        self._canvas = tk.Canvas(self, bg=Palette.CANVAS, highlightthickness=0)
        sb = ttk.Scrollbar(self, orient="vertical", command=self._canvas.yview)
        self._body = tk.Frame(self._canvas, bg=Palette.CANVAS)
        self._canvas.configure(yscrollcommand=sb.set)
        self._canvas.pack(side="left", fill="both", expand=True)
        sb.pack(side="right", fill="y")
        win = self._canvas.create_window((0, 0), window=self._body, anchor="nw")
        self._canvas._scroll_target = self._canvas
        self._body.bind("<Configure>", lambda _e: self._canvas.configure(scrollregion=self._canvas.bbox("all")))
        self._canvas.bind("<Configure>", lambda e: self._canvas.itemconfigure(win, width=e.width))

        self._title("setup.title", "setup.subtitle")

        card = self._card()
        self.registry.bind(
            tk.Label(card, bg=Palette.SURFACE, fg=Palette.INK, font=Fonts.H2),
            "setup.card.dirs",
        ).pack(anchor="w", padx=16, pady=(12, 6))
        self._path_row(card, "setup.src", source_var, readonly=False, on_browse=on_browse_source)
        self._path_row(card, "setup.target", target_var, readonly=False, on_browse=on_browse_target)

        bar = tk.Frame(card, bg=Palette.SURFACE)
        bar.pack(fill="x", padx=16, pady=(0, 12))
        self.registry.bind(
            tk.Label(bar, bg=Palette.WARNING_SOFT, fg=Palette.WARNING, font=Fonts.BODY,
                     padx=10, pady=6),
            "setup.note",
        ).pack(anchor="w")

        card2 = self._card()
        self.registry.bind(
            tk.Label(card2, bg=Palette.SURFACE, fg=Palette.INK, font=Fonts.H2),
            "setup.card.mode",
        ).pack(anchor="w", padx=16, pady=(12, 6))
        self.mode_cards = {}
        modes = (
            ("env", "setup.mode.env_title", "setup.mode.env_tag", "setup.mode.env_desc"),
            ("full", "setup.mode.full_title", "setup.mode.full_tag", "setup.mode.full_desc"),
        )
        for key, title_key, tag_key, desc_key in modes:
            box = tk.Frame(card2, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                           highlightthickness=1, cursor="hand2")
            box.pack(fill="x", padx=16, pady=(0, 10))
            box.bind("<Button-1>", lambda _e, k=key: mode_var.set(k))
            head = tk.Frame(box, bg=Palette.SURFACE)
            head.pack(fill="x", padx=10, pady=(8, 0))
            self.registry.bind(
                tk.Radiobutton(head, variable=mode_var, value=key, bg=Palette.SURFACE,
                               activebackground=Palette.SURFACE, selectcolor=Palette.SURFACE,
                               font=Fonts.H2, fg=Palette.INK),
                title_key,
            ).pack(side="left")
            self.registry.bind(
                tk.Label(head, bg=Palette.ACCENT_SOFT, fg=Palette.ACCENT,
                         font=Fonts.SMALL, padx=7, pady=2),
                tag_key,
            ).pack(side="left", padx=(10, 0))
            self.registry.bind(
                tk.Label(box, bg=Palette.SURFACE, fg=Palette.MUTED,
                         font=Fonts.SMALL, wraplength=660, justify="left",
                         padx=14, pady=5),
                desc_key,
            ).pack(anchor="w")
            self.mode_cards[key] = box

        self._build_options()

    def _build_options(self):
        card = self._card()
        self.registry.bind(
            tk.Label(card, bg=Palette.SURFACE, fg=Palette.INK, font=Fonts.H2),
            "setup.card.options",
        ).pack(anchor="w", padx=16, pady=(12, 2))
        self.registry.bind(
            tk.Label(card, bg=Palette.SURFACE, fg=Palette.MUTED, font=Fonts.SMALL,
                     padx=16, pady=2),
            "setup.options_subtitle",
        ).pack(anchor="w", pady=(0, 4))
        for key, title_key, desc_key, default, locked in OPTION_KEYS:
            var = tk.BooleanVar(value=default)
            self.option_vars[key] = var
            row = tk.Frame(card, bg=Palette.SURFACE)
            row.pack(fill="x", padx=16, pady=1)
            cb = tk.Checkbutton(
                row, variable=var, state="disabled" if locked else "normal",
                bg=Palette.SURFACE, activebackground=Palette.SURFACE,
                font=Fonts.BODY, anchor="w", width=44,
                fg=Palette.INK if not locked else Palette.MUTED,
            )
            self.registry.bind(cb, title_key)
            cb.pack(side="left")
            self.registry.bind(
                tk.Label(row, bg=Palette.SURFACE, fg=Palette.MUTED,
                         font=Fonts.SMALL, wraplength=320, justify="left", anchor="w"),
                desc_key,
            ).pack(side="left", fill="x", expand=True)
            if key == "junction":
                self.junction_cb = cb
        self._sync_mode_options()

    def _sync_mode_options(self):
        """完整模式必须建立 Junction；环境变量模式下该项可自由勾选。"""
        var = self.option_vars.get("junction")
        if var is None:
            return
        if self.mode_var.get() == "full":
            var.set(True)
            self.junction_cb.configure(state="disabled")
        else:
            var.set(False)
            self.junction_cb.configure(state="normal")

    def options(self):
        """返回当前执行项目的勾选状态。"""
        return {key: var.get() for key, var in self.option_vars.items()}

    def refresh_language(self):
        self.registry.refresh()
        self._sync_mode_options()

    def _title(self, title_key, subtitle_key):
        box = tk.Frame(self._body, bg=Palette.CANVAS)
        box.pack(fill="x", padx=20, pady=(16, 8))
        self.registry.bind(
            tk.Label(box, bg=Palette.CANVAS, fg=Palette.INK, font=Fonts.H1),
            title_key,
        ).pack(anchor="w")
        self.registry.bind(
            tk.Label(box, bg=Palette.CANVAS, fg=Palette.MUTED, font=Fonts.SMALL),
            subtitle_key,
        ).pack(anchor="w", pady=(2, 0))

    def _card(self):
        card = tk.Frame(self._body, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                        highlightthickness=1)
        card.pack(fill="x", padx=20, pady=(0, 10))
        return card

    def _path_row(self, parent, label_key, value, readonly=False, on_browse=None):
        row = tk.Frame(parent, bg=Palette.SURFACE)
        row.pack(fill="x", padx=16, pady=3)
        self.registry.bind(
            tk.Label(row, width=10, anchor="w", bg=Palette.SURFACE,
                     fg=Palette.MUTED, font=Fonts.BODY),
            label_key,
        ).pack(side="left")
        tk.Entry(row, textvariable=value, state="readonly" if readonly else "normal",
                 relief="solid", bg="#F8FAFC" if readonly else Palette.SURFACE,
                 fg=Palette.INK, font=Fonts.MONO).pack(side="left", fill="x", expand=True,
                                                       ipady=3)
        if on_browse:
            self.registry.bind(
                tk.Button(row, command=on_browse, bg=Palette.ACCENT_SOFT,
                          fg=Palette.ACCENT, activebackground="#DBEAFE",
                          activeforeground=Palette.ACCENT,
                          relief="flat", cursor="hand2", font=Fonts.BODY,
                          padx=10, pady=4),
                "setup.browse",
            ).pack(side="left", padx=(8, 0))
