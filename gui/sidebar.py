# -*- coding: utf-8 -*-
"""左侧导航、磁盘状态栏与语言选择器。"""

import tkinter as tk

from i18n import TextRegistry, get_lang, t
from theme import Fonts, Palette

# 按实际操作顺序排列：配置 -> 预演 -> 执行 -> 清理 -> 扩展工具 -> 帮助
STEPS = (
    ("setup", "sidebar.nav.setup"),
    ("preview", "sidebar.nav.preview"),
    ("console", "sidebar.nav.console"),
    ("cleanup_progress", "sidebar.nav.cleanup_progress"),
    ("tools", "sidebar.nav.tools"),
    ("guide", "sidebar.nav.guide"),
)

GROUP_HEADERS = {
    0: "sidebar.group.flow",
    4: "sidebar.group.extra",
}


class SidebarView(tk.Frame):
    """深色侧边导航，负责步骤切换、状态展示与语言切换。"""

    def __init__(self, master, on_select, on_about, on_lang, icon=None):
        super().__init__(master, bg=Palette.SIDEBAR, width=220)
        self.pack_propagate(False)
        self.on_select = on_select
        self.on_lang = on_lang
        self.registry = TextRegistry()
        self.nav_buttons = {}
        self.lang_buttons = {}
        self._active_key = "setup"
        self._status_key = "sidebar.status_initial"
        self._status_kwargs = {}
        self._status_color = None
        self._system_info = None
        self._target_info = None
        self._busy = False
        self._build(icon, on_about)

    def _build(self, icon, on_about):
        head = tk.Frame(self, bg=Palette.SIDEBAR)
        head.pack(fill="x", padx=16, pady=(12, 8))
        if icon:
            tk.Label(head, image=icon, bg=Palette.SIDEBAR).pack(anchor="w", pady=(0, 6))
        tk.Label(head, text="WorkBuddy", bg=Palette.SIDEBAR, fg=Palette.SIDEBAR_TEXT,
                 font=Fonts.H1).pack(anchor="w")
        self.registry.bind(
            tk.Label(head, bg=Palette.SIDEBAR, fg=Palette.SIDEBAR_MUTED,
                     font=Fonts.SMALL),
            "sidebar.subtitle",
        ).pack(anchor="w", pady=(2, 0))

        tk.Frame(self, bg="#334155", height=1).pack(fill="x", padx=16, pady=(0, 6))

        for idx, (key, label_key) in enumerate(STEPS):
            if idx in GROUP_HEADERS:
                self.registry.bind(
                    tk.Label(self, bg=Palette.SIDEBAR, fg="#64748B", font=Fonts.SMALL,
                             anchor="w", padx=18, pady=2),
                    GROUP_HEADERS[idx],
                ).pack(fill="x", pady=(2, 0))
            btn = tk.Button(
                self, command=lambda k=key: self.on_select(k),
                bg=Palette.SIDEBAR, fg=Palette.SIDEBAR_MUTED, activebackground=Palette.SIDEBAR_ACTIVE,
                activeforeground=Palette.SIDEBAR_TEXT, relief="flat", anchor="w",
                font=Fonts.BODY, padx=16, pady=5, cursor="hand2",
            )
            self.registry.bind(btn, label_key)
            btn.pack(fill="x", padx=8, pady=1)
            self.nav_buttons[key] = btn

        # 磁盘状态小卡
        disk_box = tk.Frame(self, bg="#0F172A", highlightbackground="#334155", highlightthickness=1)
        disk_box.pack(fill="x", padx=14, pady=(12, 0))
        self.registry.bind(
            tk.Label(disk_box, bg="#0F172A", fg=Palette.SIDEBAR_MUTED, font=Fonts.SMALL),
            "sidebar.disk_title",
        ).pack(anchor="w", padx=10, pady=(8, 4))
        self.disk_rows = []
        self.disk_labels = []
        for label_key, color in (("sidebar.disk_system", Palette.ACCENT),
                                 ("sidebar.disk_target", Palette.SUCCESS)):
            row = tk.Frame(disk_box, bg="#0F172A")
            row.pack(fill="x", padx=10, pady=(0, 8))
            self.disk_labels.append(self.registry.bind(
                tk.Label(row, bg="#0F172A", fg=Palette.SIDEBAR_TEXT, font=Fonts.SMALL),
                label_key,
            ))
            self.disk_labels[-1].pack(anchor="w")
            track = tk.Frame(row, bg="#334155", height=6)
            track.pack(fill="x", pady=(3, 3))
            fill = tk.Frame(track, bg=color, height=6)
            fill.place(relwidth=0.1, relheight=1)
            caption = tk.Label(row, text="—", bg="#0F172A", fg=Palette.SIDEBAR_MUTED,
                               font=Fonts.SMALL)
            caption.pack(anchor="w")
            self.disk_rows.append((fill, caption))

        # 状态徽章与关于
        self.status_label = tk.Label(self, bg=Palette.SIDEBAR, fg=Palette.SIDEBAR_MUTED,
                                     font=Fonts.SMALL, anchor="w")
        self.status_label.pack(fill="x", padx=18, pady=(10, 0))
        self.registry.bind(
            tk.Button(self, command=on_about, bg=Palette.SIDEBAR,
                      fg=Palette.SIDEBAR_MUTED, activebackground=Palette.SIDEBAR_ACTIVE,
                      activeforeground=Palette.SIDEBAR_TEXT, relief="flat", anchor="w",
                      font=Fonts.SMALL, padx=16, pady=4, cursor="hand2"),
            "sidebar.about",
        ).pack(fill="x", padx=8, pady=(4, 0))

        # 左下角语言选择器：紧凑双按钮，适配 220px 侧栏并保证 760 高度内完整可见
        lang_row = tk.Frame(self, bg=Palette.SIDEBAR)
        lang_row.pack(fill="x", padx=8, pady=(2, 8))
        self.registry.bind(
            tk.Label(lang_row, bg=Palette.SIDEBAR, fg=Palette.SIDEBAR_MUTED,
                     font=Fonts.SMALL, anchor="w"),
            "sidebar.language",
        ).pack(side="left", padx=(8, 6))
        for code, label_key in (("zh", "lang.zh_short"), ("en", "lang.en_short")):
            btn = tk.Button(
                lang_row, command=lambda c=code: self.on_lang(c),
                bg=Palette.SIDEBAR, fg=Palette.SIDEBAR_MUTED,
                activebackground=Palette.SIDEBAR_ACTIVE, activeforeground=Palette.SIDEBAR_TEXT,
                relief="flat", font=Fonts.SMALL, width=4, padx=6, pady=2, cursor="hand2",
            )
            self.registry.bind(btn, label_key)
            btn.pack(side="left", padx=(0, 4))
            self.lang_buttons[code] = btn

        self.set_active(self._active_key)
        self.set_status(self._status_key, self._status_color, **self._status_kwargs)
        self._sync_lang_buttons()

    def _sync_lang_buttons(self):
        current = get_lang()
        for code, btn in self.lang_buttons.items():
            active = code == current
            btn.configure(
                bg=Palette.ACCENT if active else Palette.SIDEBAR,
                fg="#FFFFFF" if active else Palette.SIDEBAR_MUTED,
                state="disabled" if self._busy else "normal",
                cursor="arrow" if self._busy else "hand2",
            )

    def set_busy(self, busy):
        """运行中禁止切换语言，避免界面与脚本语言不一致。"""
        self._busy = busy
        self._sync_lang_buttons()

    def refresh_language(self):
        self.registry.refresh()
        self.set_active(self._active_key)
        self.set_status(self._status_key, self._status_color, **self._status_kwargs)
        self.update_disks(self._system_info, self._target_info)
        self._sync_lang_buttons()

    def set_active(self, key):
        self._active_key = key
        for name, btn in self.nav_buttons.items():
            active = name == key
            btn.configure(bg=Palette.SIDEBAR_ACTIVE if active else Palette.SIDEBAR,
                          fg="#FFFFFF" if active else Palette.SIDEBAR_MUTED)

    def set_status(self, key, color=None, **kwargs):
        self._status_key = key
        self._status_kwargs = kwargs
        self._status_color = color
        self.status_label.configure(
            text=t("sidebar.status_prefix", text=t(key, **kwargs)),
            fg=color or Palette.SIDEBAR_MUTED,
        )

    def update_disks(self, system_info, target_info):
        self._system_info = system_info
        self._target_info = target_info
        for (fill, caption), info in zip(self.disk_rows, (system_info, target_info)):
            if info:
                fill.place(relwidth=max(0.01, min(1.0, info["used_pct"] / 100.0)))
                caption.configure(text=t("sidebar.disk_caption",
                                         drive=info["drive"], free=info["free_gb"],
                                         total=info["total_gb"]))
            else:
                fill.place(relwidth=0.01)
                caption.configure(text=t("sidebar.disk_unavailable"))
