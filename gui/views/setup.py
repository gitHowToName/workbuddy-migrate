# -*- coding: utf-8 -*-
"""步骤 01：路径与迁移模式设置。"""

import tkinter as tk

from theme import Fonts, Palette


class SetupView(tk.Frame):
    """源目录、目标目录与两种模式的选择界面。"""

    def __init__(self, master, source_var, target_var, mode_var,
                 on_browse_source, on_browse_target):
        super().__init__(master, bg=Palette.CANVAS)
        self._build(source_var, target_var, mode_var, on_browse_source, on_browse_target)

    def _build(self, source_var, target_var, mode_var, on_browse_source, on_browse_target):
        self._title("路径与模式", "确认数据从何处迁往何处，并选择切换方式")

        card = self._card()
        tk.Label(card, text="目录设置", bg=Palette.SURFACE, fg=Palette.INK,
                 font=Fonts.H2).pack(anchor="w", padx=16, pady=(12, 6))
        self._path_row(card, "源目录", source_var, readonly=False, on_browse=on_browse_source)
        self._path_row(card, "目标目录", target_var, readonly=False, on_browse=on_browse_target)

        bar = tk.Frame(card, bg=Palette.SURFACE)
        bar.pack(fill="x", padx=16, pady=(0, 12))
        tk.Label(bar, text="迁移只复制、不删除；原目录完整保留，可随时一键回滚",
                 bg=Palette.WARNING_SOFT, fg=Palette.WARNING, font=Fonts.BODY,
                 padx=10, pady=6).pack(anchor="w")

        card2 = self._card()
        tk.Label(card2, text="切换方式", bg=Palette.SURFACE, fg=Palette.INK,
                 font=Fonts.H2).pack(anchor="w", padx=16, pady=(12, 6))
        self.mode_cards = {}
        modes = (
            ("env", "环境变量模式", "推荐 · 不重命名原目录",
             "复制数据并设置 WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR，原目录保持不动，不受目录占用影响"),
            ("full", "完整模式", "含 Junction 兜底",
             "额外把原目录改名 .bak 并在原路径建立目录联接，兼容不读环境变量的组件"),
        )
        for key, title, tag, desc in modes:
            box = tk.Frame(card2, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                           highlightthickness=1, cursor="hand2")
            box.pack(fill="x", padx=16, pady=(0, 10))
            head = tk.Frame(box, bg=Palette.SURFACE)
            head.pack(fill="x", padx=10, pady=(8, 0))
            tk.Radiobutton(head, variable=mode_var, value=key, bg=Palette.SURFACE,
                           activebackground=Palette.SURFACE, selectcolor=Palette.SURFACE,
                           text=title, font=Fonts.H2, fg=Palette.INK).pack(side="left")
            tk.Label(head, text=tag, bg=Palette.ACCENT_SOFT, fg=Palette.ACCENT,
                     font=Fonts.SMALL, padx=7, pady=2).pack(side="left", padx=(10, 0))
            tk.Label(box, text=desc, bg=Palette.SURFACE, fg=Palette.MUTED,
                     font=Fonts.SMALL, padx=14, pady=5).pack(anchor="w")
            self.mode_cards[key] = box

    def _title(self, title, subtitle):
        box = tk.Frame(self, bg=Palette.CANVAS)
        box.pack(fill="x", padx=20, pady=(16, 8))
        tk.Label(box, text=title, bg=Palette.CANVAS, fg=Palette.INK,
                 font=Fonts.H1).pack(anchor="w")
        tk.Label(box, text=subtitle, bg=Palette.CANVAS, fg=Palette.MUTED,
                 font=Fonts.SMALL).pack(anchor="w", pady=(2, 0))

    def _card(self):
        card = tk.Frame(self, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                        highlightthickness=1)
        card.pack(fill="x", padx=20, pady=(0, 10))
        return card

    def _path_row(self, parent, label, value, readonly=False, on_browse=None):
        row = tk.Frame(parent, bg=Palette.SURFACE)
        row.pack(fill="x", padx=16, pady=3)
        tk.Label(row, text=label, width=10, anchor="w", bg=Palette.SURFACE,
                 fg=Palette.MUTED, font=Fonts.BODY).pack(side="left")
        tk.Entry(row, textvariable=value, state="readonly" if readonly else "normal",
                 relief="solid", bg="#F8FAFC" if readonly else Palette.SURFACE,
                 fg=Palette.INK, font=Fonts.MONO).pack(side="left", fill="x", expand=True,
                                                       ipady=3)
        if on_browse:
            tk.Button(row, text="浏览…", command=on_browse, bg=Palette.ACCENT_SOFT,
                      fg=Palette.ACCENT, activebackground="#DBEAFE", activeforeground=Palette.ACCENT,
                      relief="flat", cursor="hand2", font=Fonts.BODY,
                      padx=10, pady=4).pack(side="left", padx=(8, 0))
