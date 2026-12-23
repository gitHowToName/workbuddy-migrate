# -*- coding: utf-8 -*-
"""清理方式选择对话框：回收站或永久清除。"""

import tkinter as tk

from theme import Fonts, Palette


class CleanupChoiceDialog(tk.Toplevel):
    """模态对话框，返回 choice = 'recycle' | 'permanent' | None。"""

    def __init__(self, parent, source, system_free_gb=None):
        super().__init__(parent)
        self.choice = None
        self.title("选择清理方式")
        self.configure(bg=Palette.SURFACE)
        self.resizable(False, False)
        self.transient(parent)
        self._build(source, system_free_gb)
        self.grab_set()
        self.update_idletasks()
        x = parent.winfo_rootx() + (parent.winfo_width() - 500) // 2
        y = parent.winfo_rooty() + (parent.winfo_height() - 280) // 2
        self.geometry("500x280+%d+%d" % (max(0, x), max(0, y)))
        self.wait_window(self)

    def _build(self, source, system_free_gb):
        head = tk.Frame(self, bg=Palette.SURFACE)
        head.pack(fill="x", padx=20, pady=(16, 6))
        tk.Label(head, text="选择清理方式", bg=Palette.SURFACE, fg=Palette.INK,
                 font=Fonts.H1).pack(anchor="w")
        tk.Label(head, text="即将清理的旧目录：", bg=Palette.SURFACE, fg=Palette.MUTED,
                 font=Fonts.BODY).pack(anchor="w", pady=(8, 0))
        tk.Label(head, text=source, bg="#F8FAFC", fg=Palette.INK,
                 font=Fonts.MONO, padx=8, pady=5, relief="solid").pack(fill="x", pady=(3, 0))

        if system_free_gb is not None:
            tk.Label(head, text="源盘当前可用 %.1f GB" % system_free_gb,
                     bg=Palette.SURFACE, fg=Palette.MUTED, font=Fonts.SMALL
                     ).pack(anchor="w", pady=(6, 0))

        opts = tk.Frame(self, bg=Palette.SURFACE)
        opts.pack(fill="x", padx=20, pady=(12, 0))
        tk.Button(opts, text="移动到回收站", command=self._pick_recycle,
                  bg=Palette.ACCENT, fg=Palette.SURFACE,
                  activebackground=Palette.ACCENT, activeforeground=Palette.SURFACE,
                  relief="flat", cursor="hand2", font=Fonts.BUTTON,
                  padx=14, pady=8).pack(side="left", padx=(0, 10))
        tk.Button(opts, text="彻底永久清除（立即释放空间）", command=self._pick_permanent,
                  bg=Palette.DANGER, fg=Palette.SURFACE,
                  activebackground=Palette.DANGER, activeforeground=Palette.SURFACE,
                  relief="flat", cursor="hand2", font=Fonts.BUTTON,
                  padx=14, pady=8).pack(side="left")
        tk.Button(opts, text="取消", command=self.destroy,
                  bg="#F1F5F9", fg=Palette.INK, activebackground="#E2E8F0",
                  relief="flat", cursor="hand2", font=Fonts.BODY,
                  padx=14, pady=8).pack(side="right")

        note = tk.Frame(self, bg=Palette.WARNING_SOFT)
        note.pack(fill="x", padx=20, pady=(14, 0))
        tk.Label(note,
                 text="移动到回收站不会释放系统盘空间，且受回收站配额与文件占用影响；\n"
                      "若目的是腾出空间，建议选择「彻底永久清除」（不可恢复，需二次确认）。",
                 bg=Palette.WARNING_SOFT, fg="#9A3412", font=Fonts.SMALL,
                 justify="left", padx=10, pady=8).pack(anchor="w")

    def _pick_recycle(self):
        self.choice = "recycle"
        self.destroy()

    def _pick_permanent(self):
        self.choice = "permanent"
        self.destroy()
