# -*- coding: utf-8 -*-
"""底部进度条与操作栏。"""

import tkinter as tk
from tkinter import ttk

from i18n import TextRegistry, t
from theme import Fonts, Palette


class FooterView(tk.Frame):
    """固定底部区域：阶段进度、退出确认、操作按钮、状态栏。"""

    def __init__(self, master, callbacks):
        super().__init__(master, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                         highlightthickness=1)
        self.callbacks = callbacks
        self.registry = TextRegistry()
        self.buttons = {}
        self._phase_key = "footer.phase_idle"
        self._phase_kwargs = {}
        self._status_key = "footer.status_ready"
        self._status_kwargs = {}
        self._build()

    def _build(self):
        inner = tk.Frame(self, bg=Palette.SURFACE)
        inner.pack(fill="x", padx=18, pady=8)

        top = tk.Frame(inner, bg=Palette.SURFACE)
        top.pack(fill="x", pady=(0, 4))
        self.phase_var = tk.StringVar()
        tk.Label(top, textvariable=self.phase_var, bg=Palette.SURFACE, fg=Palette.INK,
                 font=Fonts.BODY).pack(side="left")
        self.registry.bind(
            tk.Label(top, bg=Palette.SURFACE, fg=Palette.MUTED, font=Fonts.SMALL),
            "footer.options_hint",
        ).pack(side="right")
        self.progress = ttk.Progressbar(inner, style="Accent.Horizontal.TProgressbar",
                                        mode="determinate", maximum=100)
        self.progress.pack(fill="x", pady=(0, 8))

        # 按钮独占一行，避免窄窗口下左侧按钮被裁切
        row = tk.Frame(inner, bg=Palette.SURFACE)
        row.pack(fill="x")

        actions = (
            ("footer.btn.start", Palette.SUCCESS, "start"),
            ("footer.btn.preview", Palette.ACCENT, "preview"),
            ("footer.btn.verify", Palette.ACCENT, "verify"),
            ("footer.btn.rollback", Palette.WARNING, "rollback"),
            ("footer.btn.cleanup", Palette.DANGER, "cleanup"),
        )
        for label_key, color, key in actions:
            btn = tk.Button(row, command=self.callbacks[key], bg=color,
                            fg=Palette.SURFACE, activebackground=color,
                            activeforeground=Palette.SURFACE, relief="flat", cursor="hand2",
                            font=Fonts.BUTTON, padx=10, pady=5)
            self.registry.bind(btn, label_key)
            btn.pack(side="right", padx=(5, 0))
            self.buttons[key] = (btn, color)

        self.status_var = tk.StringVar()
        tk.Label(self, textvariable=self.status_var, bg="#E2E8F0", fg=Palette.MUTED,
                 anchor="w", padx=12, pady=3, font=Fonts.SMALL).pack(fill="x")
        self.set_phase(self._phase_key)
        self.set_status(self._status_key)

    def refresh_language(self):
        self.registry.refresh()
        self.set_phase(self._phase_key, **self._phase_kwargs)
        self.set_status(self._status_key, **self._status_kwargs)

    def set_phase(self, key, pct=None, **kwargs):
        self._phase_key = key
        self._phase_kwargs = kwargs
        self.phase_var.set(t(key, **kwargs))
        if pct is not None:
            self.progress["value"] = max(0, min(100, pct))

    def set_status(self, key, **kwargs):
        self._status_key = key
        self._status_kwargs = kwargs
        self.status_var.set(t(key, **kwargs))

    def set_busy(self, busy):
        """运行中禁用全部操作按钮并转为灰态，避免点击无响应造成困惑。"""
        for btn, color in self.buttons.values():
            btn.configure(
                state="disabled" if busy else "normal",
                bg="#CBD5E1" if busy else color,
                fg="#64748B" if busy else Palette.SURFACE,
                cursor="arrow" if busy else "hand2",
            )
