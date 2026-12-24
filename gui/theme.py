# -*- coding: utf-8 -*-
"""配色、字体与 ttk 样式定义。

采用固定的浅色桌面主题，不依赖系统主题变化，便于界面一致性验证与问题复现。
"""

from tkinter import ttk


class Palette:
    """界面色板。"""
    ACCENT = "#2563EB"
    ACCENT_SOFT = "#EFF6FF"
    SUCCESS = "#16A34A"
    SUCCESS_SOFT = "#F0FDF4"
    WARNING = "#EA580C"
    WARNING_SOFT = "#FFF7ED"
    DANGER = "#DC2626"
    DANGER_SOFT = "#FEF2F2"
    INK = "#0F172A"
    MUTED = "#64748B"
    BORDER = "#E2E8F0"
    SURFACE = "#FFFFFF"
    CANVAS = "#F6F8FB"
    SIDEBAR = "#1E293B"
    SIDEBAR_ACTIVE = "#334155"
    SIDEBAR_TEXT = "#E2E8F0"
    SIDEBAR_MUTED = "#94A3B8"
    TRACK = "#E2E8F0"
    CONSOLE_BG = "#0F172A"
    CONSOLE_FG = "#E2E8F0"


class Fonts:
    """字体规范。"""
    FAMILY = "Microsoft YaHei UI"
    MONO_FAMILY = "Consolas"
    TITLE = (FAMILY, 15, "bold")
    SUBTITLE = (FAMILY, 9)
    H1 = (FAMILY, 13, "bold")
    H2 = (FAMILY, 10, "bold")
    BODY = (FAMILY, 9)
    SMALL = (FAMILY, 8)
    BUTTON = (FAMILY, 9, "bold")
    MONO = (MONO_FAMILY, 9)


def configure_styles():
    """初始化 ttk 控件样式。"""
    style = ttk.Style()
    if "clam" in style.theme_names():
        style.theme_use("clam")
    style.configure("TNotebook", background=Palette.CANVAS, borderwidth=0)
    style.configure("TNotebook.Tab", padding=(12, 6), font=Fonts.BODY)
    style.configure("Treeview", font=Fonts.BODY, rowheight=24,
                    background=Palette.SURFACE, fieldbackground=Palette.SURFACE)
    style.configure("Treeview.Heading", font=Fonts.H2,
                    background="#F1F5F9", foreground=Palette.INK)
    style.configure("Accent.Horizontal.TProgressbar",
                    troughcolor=Palette.TRACK, background=Palette.ACCENT,
                    borderwidth=0, thickness=8)
    style.configure("Cleanup.Horizontal.TProgressbar",
                    troughcolor=Palette.TRACK, background=Palette.DANGER,
                    borderwidth=0, thickness=14)
    style.configure("CleanupRecycle.Horizontal.TProgressbar",
                    troughcolor=Palette.TRACK, background=Palette.ACCENT,
                    borderwidth=0, thickness=14)
    return style
