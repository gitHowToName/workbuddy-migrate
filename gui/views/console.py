# -*- coding: utf-8 -*-
"""步骤 03：执行日志视图。"""

import tkinter as tk
from tkinter import ttk

from i18n import TextRegistry, t
from theme import Fonts, Palette


class ConsoleView(tk.Frame):
    """带分级着色的只读日志面板。"""

    def __init__(self, master):
        super().__init__(master, bg=Palette.CANVAS)
        self.registry = TextRegistry()
        self._build()

    def _build(self):
        box = tk.Frame(self, bg=Palette.CANVAS)
        box.pack(fill="x", padx=20, pady=(16, 8))
        self.registry.bind(
            tk.Label(box, bg=Palette.CANVAS, fg=Palette.INK, font=Fonts.H1),
            "console.title",
        ).pack(anchor="w")
        self.registry.bind(
            tk.Label(box, bg=Palette.CANVAS, fg=Palette.MUTED, font=Fonts.SMALL),
            "console.subtitle",
        ).pack(anchor="w", pady=(2, 0))

        card = tk.Frame(self, bg=Palette.CONSOLE_BG, highlightbackground=Palette.BORDER,
                        highlightthickness=1)
        card.pack(fill="both", expand=True, padx=20, pady=(0, 14))
        self.text = tk.Text(card, wrap="word", state="disabled", bg=Palette.CONSOLE_BG,
                            fg=Palette.CONSOLE_FG, font=Fonts.MONO,
                            insertbackground=Palette.CONSOLE_FG, padx=12, pady=10, height=12)
        self.text._scroll_target = self.text
        self.text.tag_configure("ok", foreground="#4ADE80")
        self.text.tag_configure("warn", foreground="#FBBF24")
        self.text.tag_configure("err", foreground="#F87171")
        self.text.tag_configure("info", foreground="#93C5FD")
        sb = ttk.Scrollbar(card, orient="vertical", command=self.text.yview)
        self.text.configure(yscrollcommand=sb.set)
        self.text.pack(side="left", fill="both", expand=True, padx=(1, 0), pady=1)
        sb.pack(side="left", fill="y", pady=1)

    def refresh_language(self):
        self.registry.refresh()

    @staticmethod
    def _detect_tag(line):
        low = line.lower()
        if "[error]" in low or "[block]" in low or "failed" in low or "错误" in line:
            return "err"
        if "warning" in low or "[warn]" in low or "警告" in line:
            return "warn"
        if "[ok]" in low or "success" in low or "通过" in line or "完成" in line:
            return "ok"
        return "info"

    MAX_LINES = 3000
    TRIM_LINES = 500

    def append(self, line):
        tag = self._detect_tag(line)
        self.text.configure(state="normal")
        self.text.insert("end", line + "\n", tag)
        # 限制日志行上限，避免长时间清理任务造成内存无限增长
        total = int(self.text.index("end-1c").split(".")[0])
        if total > self.MAX_LINES:
            self.text.delete("1.0", "%d.0" % self.TRIM_LINES)
            self.text.insert("1.0", t("console.trimmed", count=self.TRIM_LINES), "info")
        self.text.see("end")
        self.text.configure(state="disabled")
