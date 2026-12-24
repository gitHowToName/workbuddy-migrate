# -*- coding: utf-8 -*-
"""左侧导航与磁盘状态栏。"""

import tkinter as tk

from theme import Fonts, Palette

# 按实际操作顺序排列：配置 -> 预演 -> 执行 -> 清理 -> 扩展工具 -> 帮助
STEPS = (
    ("setup", "01  路径与模式"),
    ("preview", "02  预演与预测"),
    ("console", "03  执行与日志"),
    ("cleanup_progress", "04  清理进度"),
    ("tools", "05  工具箱"),
    ("guide", "06  使用说明"),
)

GROUP_HEADERS = {
    0: "迁移流程",
    4: "扩展与帮助",
}


class SidebarView(tk.Frame):
    """深色侧边导航，负责步骤切换与状态展示。"""

    def __init__(self, master, on_select, on_about, icon=None):
        super().__init__(master, bg=Palette.SIDEBAR, width=220)
        self.pack_propagate(False)
        self.on_select = on_select
        self.nav_buttons = {}
        self._build(icon, on_about)

    def _build(self, icon, on_about):
        head = tk.Frame(self, bg=Palette.SIDEBAR)
        head.pack(fill="x", padx=16, pady=(12, 8))
        if icon:
            tk.Label(head, image=icon, bg=Palette.SIDEBAR).pack(anchor="w", pady=(0, 6))
        tk.Label(head, text="WorkBuddy", bg=Palette.SIDEBAR, fg=Palette.SIDEBAR_TEXT,
                 font=Fonts.H1).pack(anchor="w")
        tk.Label(head, text="数据目录迁移", bg=Palette.SIDEBAR, fg=Palette.SIDEBAR_MUTED,
                 font=Fonts.SMALL).pack(anchor="w", pady=(2, 0))

        tk.Frame(self, bg="#334155", height=1).pack(fill="x", padx=16, pady=(0, 6))

        for idx, (key, label) in enumerate(STEPS):
            if idx in GROUP_HEADERS:
                tk.Label(self, text=GROUP_HEADERS[idx], bg=Palette.SIDEBAR,
                         fg="#64748B", font=Fonts.SMALL, anchor="w",
                         padx=18, pady=2).pack(fill="x", pady=(2, 0))
            btn = tk.Button(
                self, text=label, command=lambda k=key: self.on_select(k),
                bg=Palette.SIDEBAR, fg=Palette.SIDEBAR_MUTED, activebackground=Palette.SIDEBAR_ACTIVE,
                activeforeground=Palette.SIDEBAR_TEXT, relief="flat", anchor="w",
                font=Fonts.BODY, padx=16, pady=5, cursor="hand2",
            )
            btn.pack(fill="x", padx=8, pady=1)
            self.nav_buttons[key] = btn

        # 磁盘状态小卡
        disk_box = tk.Frame(self, bg="#0F172A", highlightbackground="#334155", highlightthickness=1)
        disk_box.pack(fill="x", padx=14, pady=(12, 0))
        tk.Label(disk_box, text="磁盘状态", bg="#0F172A", fg=Palette.SIDEBAR_MUTED,
                 font=Fonts.SMALL).pack(anchor="w", padx=10, pady=(8, 4))
        self.disk_rows = []
        for label, color in (("系统盘", Palette.ACCENT), ("目标盘", Palette.SUCCESS)):
            row = tk.Frame(disk_box, bg="#0F172A")
            row.pack(fill="x", padx=10, pady=(0, 8))
            tk.Label(row, text=label, bg="#0F172A", fg=Palette.SIDEBAR_TEXT,
                     font=Fonts.SMALL).pack(anchor="w")
            track = tk.Frame(row, bg="#334155", height=6)
            track.pack(fill="x", pady=(3, 3))
            fill = tk.Frame(track, bg=color, height=6)
            fill.place(relwidth=0.1, relheight=1)
            caption = tk.Label(row, text="—", bg="#0F172A", fg=Palette.SIDEBAR_MUTED,
                               font=Fonts.SMALL)
            caption.pack(anchor="w")
            self.disk_rows.append((fill, caption))

        # 状态徽章与关于
        self.status_label = tk.Label(self, text="状态：未预检", bg=Palette.SIDEBAR,
                                     fg=Palette.SIDEBAR_MUTED, font=Fonts.SMALL, anchor="w")
        self.status_label.pack(fill="x", padx=18, pady=(10, 0))
        tk.Button(self, text="关于与致谢", command=on_about, bg=Palette.SIDEBAR,
                  fg=Palette.SIDEBAR_MUTED, activebackground=Palette.SIDEBAR_ACTIVE,
                  activeforeground=Palette.SIDEBAR_TEXT, relief="flat", anchor="w",
                  font=Fonts.SMALL, padx=16, pady=4, cursor="hand2").pack(fill="x", padx=8, pady=(4, 8))

    def set_active(self, key):
        for name, btn in self.nav_buttons.items():
            active = name == key
            btn.configure(bg=Palette.SIDEBAR_ACTIVE if active else Palette.SIDEBAR,
                          fg="#FFFFFF" if active else Palette.SIDEBAR_MUTED)

    def set_status(self, text, color=None):
        self.status_label.configure(text="状态：" + text,
                                    fg=color or Palette.SIDEBAR_MUTED)

    def update_disks(self, system_info, target_info):
        for (fill, caption), info in zip(self.disk_rows, (system_info, target_info)):
            if info:
                fill.place(relwidth=max(0.01, min(1.0, info["used_pct"] / 100.0)))
                caption.configure(text="%s 可用 %.1f / %.1f GB" % (
                    info["drive"], info["free_gb"], info["total_gb"]))
            else:
                fill.place(relwidth=0.01)
                caption.configure(text="盘符不可用")
