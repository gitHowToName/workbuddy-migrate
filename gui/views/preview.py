# -*- coding: utf-8 -*-
"""步骤 02：预演扫描与迁移预测。"""

import csv
import os
import tkinter as tk
from tkinter import filedialog, messagebox, ttk

from scanner import DirectoryScanner
from theme import Fonts, Palette


class PreviewView(tk.Frame):
    """展示目录体积分布、文件数、占比与迁移后空间预测。"""

    COLUMNS = ("name", "desc", "size", "files", "share", "dest")

    def __init__(self, master, on_scan):
        super().__init__(master, bg=Palette.CANVAS)
        self.on_scan = on_scan
        self.result = None
        self.target = ""
        self._build()

    def _build(self):
        box = tk.Frame(self, bg=Palette.CANVAS)
        box.pack(fill="x", padx=20, pady=(16, 8))
        tk.Label(box, text="预演与预测", bg=Palette.CANVAS, fg=Palette.INK,
                 font=Fonts.H1).pack(anchor="w")
        tk.Label(box, text="只读扫描源目录，估算写入量与迁移后剩余空间，不会修改任何文件",
                 bg=Palette.CANVAS, fg=Palette.MUTED, font=Fonts.SMALL).pack(anchor="w", pady=(2, 0))

        bar = tk.Frame(self, bg=Palette.CANVAS)
        bar.pack(fill="x", padx=20, pady=(0, 8))
        self.scan_btn = tk.Button(bar, text="执行预演扫描 (F5)", command=self.on_scan,
                                  bg=Palette.ACCENT, fg=Palette.SURFACE,
                                  activebackground=Palette.ACCENT, activeforeground=Palette.SURFACE,
                                  relief="flat", cursor="hand2", font=Fonts.BUTTON,
                                  padx=12, pady=5)
        self.scan_btn.pack(side="left", padx=(0, 8))
        tk.Button(bar, text="导出清单 (CSV)", command=self.export_csv,
                  bg=Palette.SURFACE, fg=Palette.INK, activebackground="#F1F5F9",
                  relief="flat", cursor="hand2", font=Fonts.BODY,
                  padx=10, pady=5).pack(side="left")
        self.hint = tk.Label(bar, text="尚未扫描", bg=Palette.CANVAS, fg=Palette.MUTED,
                             font=Fonts.BODY)
        self.hint.pack(side="right")

        card = tk.Frame(self, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                        highlightthickness=1)
        card.pack(fill="both", expand=True, padx=20, pady=(0, 14))
        self.summary = tk.Label(card, text="点击「执行预演扫描」查看体积分布与迁移预测",
                                bg=Palette.ACCENT_SOFT, fg="#1E40AF",
                                font=Fonts.BODY, anchor="w", padx=12, pady=7)
        self.summary.pack(fill="x", padx=10, pady=(10, 6))

        self.tree = ttk.Treeview(card, columns=self.COLUMNS, show="headings", height=8)
        self.tree._scroll_target = self.tree
        headings = (
            ("name", "源目录（相对）", 180), ("desc", "内容", 150),
            ("size", "体积", 84), ("files", "文件数", 76),
            ("share", "占比", 72), ("dest", "目标相对路径", 230),
        )
        for key, text, width in headings:
            self.tree.heading(key, text=text)
            self.tree.column(key, width=width, anchor="w")
        scroll = ttk.Scrollbar(card, orient="vertical", command=self.tree.yview)
        self.tree.configure(yscrollcommand=scroll.set)
        self.tree.pack(side="left", fill="both", expand=True, padx=(10, 0), pady=(0, 10))
        scroll.pack(side="left", fill="y", pady=(0, 10))

    def set_scanning(self):
        self.scan_btn.configure(state="disabled")
        self.hint.configure(text="扫描中…", fg=Palette.ACCENT)
        self.summary.configure(text="只读扫描进行中，正在统计各目录体积与文件数……")

    def render(self, result, target, disk_info):
        """渲染扫描结果与预测汇总。"""
        self.scan_btn.configure(state="normal")
        for item in self.tree.get_children():
            self.tree.delete(item)
        if result is None:
            self.hint.configure(text="扫描失败", fg=Palette.DANGER)
            self.summary.configure(text="扫描失败，请检查源目录读取权限。")
            return
        self.result = result
        self.target = target
        dest_base = os.path.basename(target)
        for row in result.rows:
            self.tree.insert("", "end", values=(
                row["name"], row["desc"], DirectoryScanner.format_size(row["size"]),
                "{:,}".format(row["files"]), "%.1f%%" % row["share"],
                dest_base + "\\" + row["name"],
            ))
        root_share = 100.0 * result.root_bytes / result.total_bytes if result.total_bytes else 0.0
        self.tree.insert("", "end", values=(
            "（根目录文件）", "配置与数据库等顶层文件",
            DirectoryScanner.format_size(result.root_bytes),
            "{:,}".format(result.root_files), "%.1f%%" % root_share, dest_base,
        ))
        self.summary.configure(text=DirectoryScanner.forecast(result, target, disk_info))
        self.hint.configure(text="预演完成 · 共 %d 个顶层目录" % len(result.rows),
                            fg=Palette.SUCCESS)

    def export_csv(self):
        if not self.tree.get_children():
            messagebox.showinfo("导出清单", "请先执行预演扫描。")
            return
        path = filedialog.asksaveasfilename(
            title="导出迁移清单", defaultextension=".csv",
            filetypes=[("CSV 文件", "*.csv")], initialfile="workbuddy-migrate-list.csv",
        )
        if not path:
            return
        try:
            with open(path, "w", encoding="utf-8-sig", newline="") as fp:
                writer = csv.writer(fp)
                writer.writerow(["源目录", "内容", "体积", "文件数", "占比", "迁移后位置"])
                for item in self.tree.get_children():
                    writer.writerow(self.tree.item(item, "values"))
            messagebox.showinfo("导出清单", "清单已导出：" + path)
        except OSError as exc:
            messagebox.showerror("导出清单", "导出失败：" + str(exc))
