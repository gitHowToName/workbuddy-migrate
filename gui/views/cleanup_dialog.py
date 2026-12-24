# -*- coding: utf-8 -*-
"""清理方式选择对话框：回收站或永久清除。"""

import tkinter as tk

from i18n import TextRegistry, t
from theme import Fonts, Palette


class CleanupChoiceDialog(tk.Toplevel):
    """模态对话框，返回 choice = 'recycle' | 'permanent' | None。"""

    def __init__(self, parent, source, system_free_gb=None):
        super().__init__(parent)
        self.choice = None
        self.registry = TextRegistry()
        self.title(t("cleanup_dialog.title"))
        self.configure(bg=Palette.SURFACE)
        self.resizable(False, False)
        self.transient(parent)
        self._build(source, system_free_gb)
        self.grab_set()
        self.update_idletasks()
        x = parent.winfo_rootx() + (parent.winfo_width() - 500) // 2
        y = parent.winfo_rooty() + (parent.winfo_height() - 310) // 2
        self.geometry("500x310+%d+%d" % (max(0, x), max(0, y)))
        self.wait_window(self)

    def _build(self, source, system_free_gb):
        head = tk.Frame(self, bg=Palette.SURFACE)
        head.pack(fill="x", padx=20, pady=(16, 6))
        self.registry.bind(
            tk.Label(head, bg=Palette.SURFACE, fg=Palette.INK, font=Fonts.H1),
            "cleanup_dialog.title",
        ).pack(anchor="w")
        self.registry.bind(
            tk.Label(head, bg=Palette.SURFACE, fg=Palette.MUTED, font=Fonts.BODY),
            "cleanup_dialog.label",
        ).pack(anchor="w", pady=(8, 0))
        tk.Label(head, text=source, bg="#F8FAFC", fg=Palette.INK,
                 font=Fonts.MONO, padx=8, pady=5, relief="solid").pack(fill="x", pady=(3, 0))

        if system_free_gb is not None:
            self.registry.bind(
                tk.Label(head, bg=Palette.SURFACE, fg=Palette.MUTED, font=Fonts.SMALL),
                "cleanup_dialog.free", gb=system_free_gb,
            ).pack(anchor="w", pady=(6, 0))

        opts = tk.Frame(self, bg=Palette.SURFACE)
        opts.pack(fill="x", padx=20, pady=(12, 0))
        self.registry.bind(
            tk.Button(opts, command=self._pick_recycle,
                      bg=Palette.ACCENT, fg=Palette.SURFACE,
                      activebackground=Palette.ACCENT, activeforeground=Palette.SURFACE,
                      relief="flat", cursor="hand2", font=Fonts.BUTTON,
                      padx=14, pady=8),
            "cleanup_dialog.btn_recycle",
        ).pack(side="left", padx=(0, 10))
        self.registry.bind(
            tk.Button(opts, command=self._pick_permanent,
                      bg=Palette.DANGER, fg=Palette.SURFACE,
                      activebackground=Palette.DANGER, activeforeground=Palette.SURFACE,
                      relief="flat", cursor="hand2", font=Fonts.BUTTON,
                      padx=14, pady=8),
            "cleanup_dialog.btn_permanent",
        ).pack(side="left")
        self.registry.bind(
            tk.Button(opts, command=self.destroy,
                      bg="#F1F5F9", fg=Palette.INK, activebackground="#E2E8F0",
                      relief="flat", cursor="hand2", font=Fonts.BODY,
                      padx=14, pady=8),
            "cleanup_dialog.btn_cancel",
        ).pack(side="right")

        note = tk.Frame(self, bg=Palette.WARNING_SOFT)
        note.pack(fill="x", padx=20, pady=(14, 0))
        self.registry.bind(
            tk.Label(note, bg=Palette.WARNING_SOFT, fg="#9A3412", font=Fonts.SMALL,
                     justify="left", padx=10, pady=8),
            "cleanup_dialog.note",
        ).pack(anchor="w")

    def _pick_recycle(self):
        self.choice = "recycle"
        self.destroy()

    def _pick_permanent(self):
        self.choice = "permanent"
        self.destroy()
