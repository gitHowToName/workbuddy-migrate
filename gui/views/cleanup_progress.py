# -*- coding: utf-8 -*-
"""步骤 04：旧目录清理独立进度视图。"""

import tkinter as tk
from tkinter import ttk

from theme import Fonts, Palette

PHASES = {
    "delete": "正在逐文件清除",
    "dirs": "正在清理空目录",
    "recycle": "正在移入回收站",
    "done": "清理结束",
}


class CleanupProgressView(tk.Frame):
    """独立展示清理进度、已释放空间与当前处理路径。"""

    def __init__(self, master):
        super().__init__(master, bg=Palette.CANVAS)
        self._build()
        self.reset()

    def _build(self):
        head = tk.Frame(self, bg=Palette.CANVAS)
        head.pack(fill="x", padx=20, pady=(16, 8))
        tk.Label(head, text="清理进度", bg=Palette.CANVAS, fg=Palette.INK,
                 font=Fonts.H1).pack(anchor="w")
        tk.Label(head, text="旧目录清理期间实时显示文件进度、释放空间与锁定文件情况",
                 bg=Palette.CANVAS, fg=Palette.MUTED, font=Fonts.SMALL).pack(anchor="w", pady=(2, 0))

        # 主进度卡片
        card = tk.Frame(self, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                        highlightthickness=1)
        card.pack(fill="x", padx=20, pady=(0, 10))
        top = tk.Frame(card, bg=Palette.SURFACE)
        top.pack(fill="x", padx=16, pady=(12, 4))
        self.phase_var = tk.StringVar(value="待命")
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
        self.ratio_var = tk.StringVar(value="尚未开始清理")
        tk.Label(card, textvariable=self.ratio_var, bg=Palette.SURFACE, fg=Palette.MUTED,
                 font=Fonts.SMALL).pack(anchor="w", padx=16, pady=(0, 10))

        # 四项实时指标
        metrics = tk.Frame(self, bg=Palette.CANVAS)
        metrics.pack(fill="x", padx=20, pady=(0, 10))
        self.metric_vars = {}
        for key, title in (("deleted", "已处理文件"), ("freed", "已释放空间"),
                           ("skipped", "跳过占用文件"), ("total", "待处理总数")):
            box = tk.Frame(metrics, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                           highlightthickness=1)
            box.pack(side="left", fill="both", expand=True, padx=(0, 8))
            tk.Label(box, text=title, bg=Palette.SURFACE, fg=Palette.MUTED,
                     font=Fonts.SMALL).pack(anchor="w", padx=12, pady=(10, 2))
            var = tk.StringVar(value="—")
            tk.Label(box, textvariable=var, bg=Palette.SURFACE, fg=Palette.INK,
                     font=Fonts.H2).pack(anchor="w", padx=12, pady=(0, 10))
            self.metric_vars[key] = var

        # 当前文件与提示
        detail = tk.Frame(self, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                          highlightthickness=1)
        detail.pack(fill="both", expand=True, padx=20, pady=(0, 14))
        tk.Label(detail, text="当前处理", bg=Palette.SURFACE, fg=Palette.MUTED,
                 font=Fonts.SMALL).pack(anchor="w", padx=14, pady=(10, 2))
        self.current_var = tk.StringVar(value="—")
        tk.Label(detail, textvariable=self.current_var, bg="#F8FAFC", fg=Palette.INK,
                 font=Fonts.MONO, anchor="w", padx=8, pady=5,
                 highlightbackground=Palette.BORDER, highlightthickness=1,
                 relief="flat").pack(fill="x", padx=14, pady=(0, 8))
        self.note_var = tk.StringVar(
            value="点击底部「清理旧目录」后会自动切换到此页；永久清除可立即释放系统盘空间。")
        tk.Label(detail, textvariable=self.note_var, bg=Palette.SURFACE, fg=Palette.MUTED,
                 font=Fonts.SMALL, wraplength=740, justify="left").pack(anchor="w", padx=14, pady=(0, 10))

    def reset(self, mode="recycle"):
        """重置为待命状态；mode 为 'recycle' 或 'permanent'。"""
        self.mode = mode
        permanent = mode == "permanent"
        self.pct_label.configure(fg=Palette.DANGER if permanent else Palette.ACCENT)
        self.progress.configure(
            style="Cleanup.Horizontal.TProgressbar" if permanent
            else "CleanupRecycle.Horizontal.TProgressbar")
        self.phase_var.set("待命 · 尚未开始清理")
        self.pct_var.set("0%")
        self.progress["value"] = 0
        self.ratio_var.set("尚未开始清理")
        for var in self.metric_vars.values():
            var.set("—")
        self.current_var.set("—")
        self.note_var.set(
            "点击底部「清理旧目录」后会自动切换到此页；无论移入回收站还是永久清除，"
            "此处都会实时显示文件进度、释放空间与锁定文件情况。")

    def set_phase(self, text):
        self.phase_var.set(text)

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

        self.phase_var.set(PHASES.get(phase, phase or "清理中"))
        pct = (100.0 * deleted / total) if total > 0 else (100.0 if phase == "done" else 0.0)
        pct = max(0.0, min(100.0, pct))
        self.progress["value"] = pct
        self.pct_var.set("%.1f%%" % pct if total > 0 else ("100%" if phase == "done" else "—"))
        self.ratio_var.set("%s / %s 个文件" % ("{:,}".format(deleted), "{:,}".format(total))
                           if total > 0 else "正在统计待处理文件……")
        self.metric_vars["deleted"].set("{:,}".format(deleted))
        self.metric_vars["total"].set("{:,}".format(total) if total > 0 else "—")
        self.metric_vars["freed"].set(self.format_size(freed))
        self.metric_vars["skipped"].set(str(skipped))
        if name:
            self.current_var.set(name)
        if phase == "done":
            if skipped > 0:
                self.note_var.set("清理已完成，有 %d 个被锁定的文件残留；重启 Windows 后再运行一次清理即可。" % skipped)
            elif getattr(self, "mode", "recycle") == "permanent":
                self.note_var.set("清理已完成，旧目录已永久删除，系统盘空间已立即释放。")
            else:
                self.note_var.set("清理已完成，旧目录已移入回收站；需清空回收站后系统盘空间才会真正释放。")
