# -*- coding: utf-8 -*-
"""底部进度条与操作栏。"""

import tkinter as tk
from tkinter import ttk

from theme import Fonts, Palette


class FooterView(tk.Frame):
    """固定底部区域：阶段进度、退出确认、操作按钮、状态栏。"""

    def __init__(self, master, callbacks):
        super().__init__(master, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                         highlightthickness=1)
        self.callbacks = callbacks
        self._build()

    def _build(self):
        inner = tk.Frame(self, bg=Palette.SURFACE)
        inner.pack(fill="x", padx=18, pady=8)

        top = tk.Frame(inner, bg=Palette.SURFACE)
        top.pack(fill="x", pady=(0, 4))
        self.phase_var = tk.StringVar(value="待命 · 可先执行预演扫描")
        tk.Label(top, textvariable=self.phase_var, bg=Palette.SURFACE, fg=Palette.INK,
                 font=Fonts.BODY).pack(side="left")
        tk.Label(top, text="执行时将自动关闭 WorkBuddy 主进程（辅助进程不阻断）",
                 bg=Palette.SURFACE, fg=Palette.MUTED, font=Fonts.SMALL).pack(side="right")
        self.progress = ttk.Progressbar(inner, style="Accent.Horizontal.TProgressbar",
                                        mode="determinate", maximum=100)
        self.progress.pack(fill="x", pady=(0, 8))

        # 按钮独占一行，避免窄窗口下左侧按钮被裁切
        row = tk.Frame(inner, bg=Palette.SURFACE)
        row.pack(fill="x")

        actions = (
            ("开始迁移", Palette.SUCCESS, "start"),
            ("预演扫描", Palette.ACCENT, "preview"),
            ("验证落盘", Palette.ACCENT, "verify"),
            ("一键回滚", Palette.WARNING, "rollback"),
            ("清理旧目录", Palette.DANGER, "cleanup"),
        )
        self.buttons = {}
        for label, color, key in actions:
            btn = tk.Button(row, text=label, command=self.callbacks[key], bg=color,
                            fg=Palette.SURFACE, activebackground=color,
                            activeforeground=Palette.SURFACE, relief="flat", cursor="hand2",
                            font=Fonts.BUTTON, padx=10, pady=5)
            btn.pack(side="right", padx=(5, 0))
            self.buttons[key] = (btn, color)

        self.status_var = tk.StringVar(value="就绪")
        tk.Label(self, textvariable=self.status_var, bg="#E2E8F0", fg=Palette.MUTED,
                 anchor="w", padx=12, pady=3, font=Fonts.SMALL).pack(fill="x")

    def set_phase(self, text, pct=None):
        self.phase_var.set(text)
        if pct is not None:
            self.progress["value"] = max(0, min(100, pct))

    def set_status(self, text):
        self.status_var.set(text)

    def set_busy(self, busy):
        """运行中禁用全部操作按钮并转为灰态，避免点击无响应造成困惑。"""
        for btn, color in self.buttons.values():
            btn.configure(
                state="disabled" if busy else "normal",
                bg="#CBD5E1" if busy else color,
                fg="#64748B" if busy else Palette.SURFACE,
                cursor="arrow" if busy else "hand2",
            )
