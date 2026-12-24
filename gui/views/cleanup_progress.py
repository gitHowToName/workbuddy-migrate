# -*- coding: utf-8 -*-
"""步骤 04：旧目录清理独立进度视图。"""

import tkinter as tk
from tkinter import ttk

from i18n import TextRegistry, t
from theme import Fonts, Palette

PHASES = {
    "delete": "cleanup_progress.phase.delete",
    "dirs": "cleanup_progress.phase.dirs",
    "recycle": "cleanup_progress.phase.recycle",
    "done": "cleanup_progress.phase.done",
}


class CleanupProgressView(tk.Frame):
    """独立展示清理进度、已释放空间与当前处理路径。"""

    def __init__(self, master):
        super().__init__(master, bg=Palette.CANVAS)
        self.registry = TextRegistry()
        self._phase_spec = ("cleanup_progress.phase_idle", {})
        self._ratio_spec = ("cleanup_progress.ratio_idle", {})
        self._note_spec = ("cleanup_progress.note_idle", {})
        self._build()
        self.reset()

    def _build(self):
        head = tk.Frame(self, bg=Palette.CANVAS)
        head.pack(fill="x", padx=20, pady=(16, 8))
        self.registry.bind(
            tk.Label(head, bg=Palette.CANVAS, fg=Palette.INK, font=Fonts.H1),
            "cleanup_progress.title",
        ).pack(anchor="w")
        self.registry.bind(
            tk.Label(head, bg=Palette.CANVAS, fg=Palette.MUTED, font=Fonts.SMALL),
            "cleanup_progress.subtitle",
        ).pack(anchor="w", pady=(2, 0))

        # 主进度卡片
        card = tk.Frame(self, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                        highlightthickness=1)
        card.pack(fill="x", padx=20, pady=(0, 10))
        top = tk.Frame(card, bg=Palette.SURFACE)
        top.pack(fill="x", padx=16, pady=(12, 4))
        self.phase_var = tk.StringVar()
        tk.Label(top, textvariable=self.phase_var, bg=Palette.SURFACE, fg=Palette.INK,
                 font=Fonts.H2).pack(side="left")
        self.pct_var = tk.StringVar(value="0%")
        self.pct_label = tk.Label(top, textvariable=self.pct_var, bg=Palette.SURFACE,
                                  fg=Palette.DANGER,
                                  font=("Microsoft YaHei UI", 16, "bold"))
        self.pct_label.pack(side="right")

        self.progress = ttk.Progressbar(
            card, style="Cleanup.Horizontal.TProgressbar", mode="determinate", maximum=100)
        self.progress.pack(fill="x", padx=16, pady=(2, 10))
        self.ratio_var = tk.StringVar()
        tk.Label(card, textvariable=self.ratio_var, bg=Palette.SURFACE, fg=Palette.MUTED,
                 font=Fonts.SMALL).pack(anchor="w", padx=16, pady=(0, 10))

        # 四项实时指标
        metrics = tk.Frame(self, bg=Palette.CANVAS)
        metrics.pack(fill="x", padx=20, pady=(0, 10))
        self.metric_vars = {}
        for key, title_key in (("deleted", "cleanup_progress.metric.deleted"),
                               ("freed", "cleanup_progress.metric.freed"),
                               ("skipped", "cleanup_progress.metric.skipped"),
                               ("total", "cleanup_progress.metric.total")):
            box = tk.Frame(metrics, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                           highlightthickness=1)
            box.pack(side="left", fill="both", expand=True, padx=(0, 8))
            self.registry.bind(
                tk.Label(box, bg=Palette.SURFACE, fg=Palette.MUTED, font=Fonts.SMALL),
                title_key,
            ).pack(anchor="w", padx=12, pady=(10, 2))
            var = tk.StringVar(value="—")
            tk.Label(box, textvariable=var, bg=Palette.SURFACE, fg=Palette.INK,
                     font=Fonts.H2).pack(anchor="w", padx=12, pady=(0, 10))
            self.metric_vars[key] = var

        # 当前文件与提示
        detail = tk.Frame(self, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                          highlightthickness=1)
        detail.pack(fill="both", expand=True, padx=20, pady=(0, 14))
        self.registry.bind(
            tk.Label(detail, bg=Palette.SURFACE, fg=Palette.MUTED, font=Fonts.SMALL),
            "cleanup_progress.current",
        ).pack(anchor="w", padx=14, pady=(10, 2))
        self.current_var = tk.StringVar(value="—")
        tk.Label(detail, textvariable=self.current_var, bg="#F8FAFC", fg=Palette.INK,
                 font=Fonts.MONO, anchor="w", padx=8, pady=5,
                 highlightbackground=Palette.BORDER, highlightthickness=1,
                 relief="flat").pack(fill="x", padx=14, pady=(0, 8))
        self.note_var = tk.StringVar()
        tk.Label(detail, textvariable=self.note_var, bg=Palette.SURFACE, fg=Palette.MUTED,
                 font=Fonts.SMALL, wraplength=740, justify="left").pack(anchor="w", padx=14, pady=(0, 10))

    def _apply_specs(self):
        self.phase_var.set(t(self._phase_spec[0], **self._phase_spec[1]))
        self.ratio_var.set(t(self._ratio_spec[0], **self._ratio_spec[1]))
        self.note_var.set(t(self._note_spec[0], **self._note_spec[1]))

    def refresh_language(self):
        self.registry.refresh()
        self._apply_specs()

    def reset(self, mode="recycle"):
        """重置为待命状态；mode 为 'recycle' 或 'permanent'。"""
        self.mode = mode
        permanent = mode == "permanent"
        self.pct_label.configure(fg=Palette.DANGER if permanent else Palette.ACCENT)
        self.progress.configure(
            style="Cleanup.Horizontal.TProgressbar" if permanent
            else "CleanupRecycle.Horizontal.TProgressbar")
        self._phase_spec = ("cleanup_progress.phase_idle", {})
        self._ratio_spec = ("cleanup_progress.ratio_idle", {})
        self._note_spec = ("cleanup_progress.note_reset", {})
        self.pct_var.set("0%")
        self.progress["value"] = 0
        for var in self.metric_vars.values():
            var.set("—")
        self.current_var.set("—")
        self._apply_specs()

    def set_phase(self, key, **kwargs):
        """由外部设置阶段文本（支持 i18n 键）。"""
        self._phase_spec = (key, kwargs)
        self.phase_var.set(t(key, **kwargs))

    @staticmethod
    def format_size(num_bytes):
        value = float(num_bytes or 0)
        for unit in ("B", "KB", "MB", "GB", "TB"):
            if value < 1024 or unit == "TB":
                return "%.2f %s" % (value, unit)
            value /= 1024
        return "%.2f TB" % value

    def update(self, info):
        """接收 runner.parse_progress 解析出的进度字典并刷新界面。"""
        phase = info.get("phase", "")
        deleted = int(info.get("deleted", 0))
        total = int(info.get("total", 0))
        freed = int(info.get("freed", 0))
        skipped = int(info.get("skipped", 0))
        name = info.get("name", "")

        self._phase_spec = (PHASES.get(phase, "cleanup_progress.phase_cleaning"), {})
        pct = (100.0 * deleted / total) if total > 0 else (100.0 if phase == "done" else 0.0)
        pct = max(0.0, min(100.0, pct))
        self.progress["value"] = pct
        self.pct_var.set("%.1f%%" % pct if total > 0 else ("100%" if phase == "done" else "—"))
        self._ratio_spec = (("cleanup_progress.ratio_files", {"done": "{:,}".format(deleted),
                                                              "total": "{:,}".format(total)})
                            if total > 0 else ("cleanup_progress.ratio_counting", {}))
        self.metric_vars["deleted"].set("{:,}".format(deleted))
        self.metric_vars["total"].set("{:,}".format(total) if total > 0 else "—")
        self.metric_vars["freed"].set(self.format_size(freed))
        self.metric_vars["skipped"].set(str(skipped))
        if name:
            self.current_var.set(name)
        if phase == "done":
            if skipped > 0:
                self._note_spec = ("cleanup_progress.done_skipped", {"count": skipped})
            elif getattr(self, "mode", "recycle") == "permanent":
                self._note_spec = ("cleanup_progress.done_permanent", {})
            else:
                self._note_spec = ("cleanup_progress.done_recycle", {})
        self._apply_specs()
