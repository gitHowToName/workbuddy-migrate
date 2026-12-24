# -*- coding: utf-8 -*-
"""步骤 02：预演扫描与迁移预测。"""

import csv
import os
import tkinter as tk
from tkinter import filedialog, messagebox, ttk

from i18n import TextRegistry, t
from scanner import DIR_DESCRIPTIONS, DirectoryScanner
from theme import Fonts, Palette

HEADINGS = (
    ("name", "preview.head.name", 180),
    ("desc", "preview.head.desc", 150),
    ("size", "preview.head.size", 84),
    ("files", "preview.head.files", 76),
    ("share", "preview.head.share", 72),
    ("dest", "preview.head.dest", 230),
)


class PreviewView(tk.Frame):
    """展示目录体积分布、文件数、占比与迁移后空间预测。"""

    COLUMNS = tuple(col for col, _key, _w in HEADINGS)

    def __init__(self, master, on_scan):
        super().__init__(master, bg=Palette.CANVAS)
        self.on_scan = on_scan
        self.registry = TextRegistry()
        self.result = None
        self.target = ""
        self._disk_info = None
        self._state = "idle"
        self._build()

    def _build(self):
        box = tk.Frame(self, bg=Palette.CANVAS)
        box.pack(fill="x", padx=20, pady=(16, 8))
        self.registry.bind(
            tk.Label(box, bg=Palette.CANVAS, fg=Palette.INK, font=Fonts.H1),
            "preview.title",
        ).pack(anchor="w")
        self.registry.bind(
            tk.Label(box, bg=Palette.CANVAS, fg=Palette.MUTED, font=Fonts.SMALL),
            "preview.subtitle",
        ).pack(anchor="w", pady=(2, 0))

        bar = tk.Frame(self, bg=Palette.CANVAS)
        bar.pack(fill="x", padx=20, pady=(0, 8))
        self.scan_btn = tk.Button(bar, command=self.on_scan,
                                  bg=Palette.ACCENT, fg=Palette.SURFACE,
                                  activebackground=Palette.ACCENT, activeforeground=Palette.SURFACE,
                                  relief="flat", cursor="hand2", font=Fonts.BUTTON,
                                  padx=12, pady=5)
        self.registry.bind(self.scan_btn, "preview.btn.scan")
        self.scan_btn.pack(side="left", padx=(0, 8))
        self.registry.bind(
            tk.Button(bar, command=self.export_csv,
                      bg=Palette.SURFACE, fg=Palette.INK, activebackground="#F1F5F9",
                      relief="flat", cursor="hand2", font=Fonts.BODY,
                      padx=10, pady=5),
            "preview.btn.export",
        ).pack(side="left")
        self.hint = tk.Label(bar, bg=Palette.CANVAS, fg=Palette.MUTED, font=Fonts.BODY)
        self.registry.bind(self.hint, "preview.hint_idle")
        self.hint.pack(side="right")

        card = tk.Frame(self, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                        highlightthickness=1)
        card.pack(fill="both", expand=True, padx=20, pady=(0, 14))
        self.summary = tk.Label(card, bg=Palette.ACCENT_SOFT, fg="#1E40AF",
                                font=Fonts.BODY, anchor="w", padx=12, pady=7)
        self.registry.bind(self.summary, "preview.summary_idle")
        self.summary.pack(fill="x", padx=10, pady=(10, 6))

        self.tree = ttk.Treeview(card, columns=self.COLUMNS, show="headings", height=8)
        self.tree._scroll_target = self.tree
        for key, text_key, width in HEADINGS:
            self.tree.heading(key, text=t(text_key))
            self.tree.column(key, width=width, anchor="w")
        scroll = ttk.Scrollbar(card, orient="vertical", command=self.tree.yview)
        self.tree.configure(yscrollcommand=scroll.set)
        self.tree.pack(side="left", fill="both", expand=True, padx=(10, 0), pady=(0, 10))
        scroll.pack(side="left", fill="y", pady=(0, 10))

    def refresh_language(self):
        self.registry.refresh()
        for key, text_key, _width in HEADINGS:
            self.tree.heading(key, text=t(text_key))
        btn_state = self.scan_btn["state"]
        if self._state == "scanning":
            self.set_scanning()
        elif self._state == "failed":
            self.render(None, self.target, self._disk_info)
        elif self._state == "done" and self.result is not None:
            self.render(self.result, self.target, self._disk_info)
        self.scan_btn.configure(state=btn_state)

    def set_scanning(self):
        self._state = "scanning"
        self.scan_btn.configure(state="disabled")
        self.hint.configure(text=t("preview.hint_scanning"), fg=Palette.ACCENT)
        self.summary.configure(text=t("preview.summary_scanning"))

    def render(self, result, target, disk_info):
        """渲染扫描结果与预测汇总。"""
        self.scan_btn.configure(state="normal")
        for item in self.tree.get_children():
            self.tree.delete(item)
        if result is None:
            self._state = "failed"
            self._disk_info = disk_info
            self.hint.configure(text=t("preview.hint_failed"), fg=Palette.DANGER)
            self.summary.configure(text=t("preview.summary_failed"))
            return
        self._state = "done"
        self.result = result
        self.target = target
        self._disk_info = disk_info
        dest_base = os.path.basename(target)
        for row in result.rows:
            desc_key = DIR_DESCRIPTIONS.get(row["name"], "scanner.desc.other")
            self.tree.insert("", "end", values=(
                row["name"], t(desc_key), DirectoryScanner.format_size(row["size"]),
                "{:,}".format(row["files"]), "%.1f%%" % row["share"],
                dest_base + "\\" + row["name"],
            ))
        root_share = 100.0 * result.root_bytes / result.total_bytes if result.total_bytes else 0.0
        self.tree.insert("", "end", values=(
            t("preview.root_row_name"), t("preview.root_row_desc"),
            DirectoryScanner.format_size(result.root_bytes),
            "{:,}".format(result.root_files), "%.1f%%" % root_share, dest_base,
        ))
        self.summary.configure(text=DirectoryScanner.forecast(result, target, disk_info))
        self.hint.configure(text=t("preview.hint_done", count=len(result.rows)),
                            fg=Palette.SUCCESS)

    def export_csv(self):
        if not self.tree.get_children():
            messagebox.showinfo(t("preview.export_title"), t("preview.export_first"))
            return
        path = filedialog.asksaveasfilename(
            title=t("preview.export_dialog_title"), defaultextension=".csv",
            filetypes=[(t("preview.export_filetype"), "*.csv")],
            initialfile="workbuddy-migrate-list.csv",
        )
        if not path:
            return
        try:
            with open(path, "w", encoding="utf-8-sig", newline="") as fp:
                writer = csv.writer(fp)
                writer.writerow([t(key) for _col, key, _w in HEADINGS])
                for item in self.tree.get_children():
                    writer.writerow(self.tree.item(item, "values"))
            messagebox.showinfo(t("preview.export_title"), t("preview.export_ok", path=path))
        except OSError as exc:
            messagebox.showerror(t("preview.export_title"),
                                 t("preview.export_fail", err=str(exc)))
