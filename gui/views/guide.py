# -*- coding: utf-8 -*-
"""步骤 06：使用说明。"""

import tkinter as tk
from tkinter import ttk

from i18n import TextRegistry, t
from theme import Fonts, Palette


class GuideView(tk.Frame):
    """静态使用说明视图。"""

    def __init__(self, master):
        super().__init__(master, bg=Palette.CANVAS)
        self.registry = TextRegistry()
        self._build()

    def _build(self):
        box = tk.Frame(self, bg=Palette.CANVAS)
        box.pack(fill="x", padx=20, pady=(16, 8))
        self.registry.bind(
            tk.Label(box, bg=Palette.CANVAS, fg=Palette.INK, font=Fonts.H1),
            "guide.title",
        ).pack(anchor="w")
        self.registry.bind(
            tk.Label(box, bg=Palette.CANVAS, fg=Palette.MUTED, font=Fonts.SMALL),
            "guide.subtitle",
        ).pack(anchor="w", pady=(2, 0))

        card = tk.Frame(self, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                        highlightthickness=1)
        card.pack(fill="both", expand=True, padx=20, pady=(0, 14))
        self.text = tk.Text(card, wrap="word", bg=Palette.SURFACE, fg=Palette.INK,
                            font=Fonts.BODY, padx=16, pady=12, height=12)
        self.text._scroll_target = self.text
        self.text.insert("1.0", t("guide.text"))
        self.text.configure(state="disabled")
        sb = ttk.Scrollbar(card, orient="vertical", command=self.text.yview)
        self.text.configure(yscrollcommand=sb.set)
        self.text.pack(side="left", fill="both", expand=True, padx=(1, 0), pady=1)
        sb.pack(side="left", fill="y", pady=1)

    def refresh_language(self):
        self.registry.refresh()
        pos = self.text.yview()[0]
        self.text.configure(state="normal")
        self.text.delete("1.0", "end")
        self.text.insert("1.0", t("guide.text"))
        self.text.configure(state="disabled")
        self.text.yview_moveto(pos)
