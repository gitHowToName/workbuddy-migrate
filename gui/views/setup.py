# -*- coding: utf-8 -*-
"""步骤 01：路径与迁移模式设置。"""

import tkinter as tk
from tkinter import ttk

from theme import Fonts, Palette

# (键名, 显示标题, 说明, 默认勾选, 是否锁定)
OPTION_ITEMS = (
    ("copy", "复制数据到目标目录", "迁移主体，必须执行", True, True),
    ("env", "写入 WORKBUDDY_CONFIG_DIR（注册表）", "主环境变量，WorkBuddy 据此定位全局数据", True, False),
    ("codebuddy_env", "写入 CODEBUDDY_CONFIG_DIR（注册表）", "兼容环境变量，与主变量保持一致", True, False),
    ("junction", "建立 Junction 兜底", "兼容硬编码旧路径组件；受占用影响可事后补齐", False, False),
    ("strict_verify", "严格逐文件校验", "比对路径、长度与时间，防止静默漏拷", True, False),
    ("lock_probe", "复制前目录占用探测", "提前发现 Explorer / 杀毒软件造成的目录锁", True, False),
    ("broadcast", "广播环境变量变更通知", "通知已运行程序刷新环境变量", True, False),
    ("close_app", "自动关闭 WorkBuddy 主进程", "避免 SQLite WAL 并发写入，当前对话会中断", True, False),
)


class SetupView(tk.Frame):
    """源目录、目标目录、切换方式与执行项目清单。"""

    def __init__(self, master, source_var, target_var, mode_var,
                 on_browse_source, on_browse_target):
        super().__init__(master, bg=Palette.CANVAS)
        self.mode_var = mode_var
        self.option_vars = {}
        self._build(source_var, target_var, mode_var, on_browse_source, on_browse_target)
        mode_var.trace_add("write", lambda *_a: self._sync_mode_options())

    def _build(self, source_var, target_var, mode_var, on_browse_source, on_browse_target):
        # 可滚动容器：新增执行项目清单后，小窗口也能完整操作
        self._canvas = tk.Canvas(self, bg=Palette.CANVAS, highlightthickness=0)
        sb = ttk.Scrollbar(self, orient="vertical", command=self._canvas.yview)
        self._body = tk.Frame(self._canvas, bg=Palette.CANVAS)
        self._canvas.configure(yscrollcommand=sb.set)
        self._canvas.pack(side="left", fill="both", expand=True)
        sb.pack(side="right", fill="y")
        win = self._canvas.create_window((0, 0), window=self._body, anchor="nw")
        self._canvas._scroll_target = self._canvas
        self._body.bind("<Configure>", lambda _e: self._canvas.configure(scrollregion=self._canvas.bbox("all")))
        self._canvas.bind("<Configure>", lambda e: self._canvas.itemconfigure(win, width=e.width))

        self._title("路径与模式", "确认数据从何处迁往何处，选择切换方式并勾选执行项目")

        card = self._card()
        tk.Label(card, text="目录设置", bg=Palette.SURFACE, fg=Palette.INK,
                 font=Fonts.H2).pack(anchor="w", padx=16, pady=(12, 6))
        self._path_row(card, "源目录", source_var, readonly=False, on_browse=on_browse_source)
        self._path_row(card, "目标目录", target_var, readonly=False, on_browse=on_browse_target)

        bar = tk.Frame(card, bg=Palette.SURFACE)
        bar.pack(fill="x", padx=16, pady=(0, 12))
        tk.Label(bar, text="迁移只复制、不删除；原目录完整保留，可随时一键回滚",
                 bg=Palette.WARNING_SOFT, fg=Palette.WARNING, font=Fonts.BODY,
                 padx=10, pady=6).pack(anchor="w")

        card2 = self._card()
        tk.Label(card2, text="切换方式", bg=Palette.SURFACE, fg=Palette.INK,
                 font=Fonts.H2).pack(anchor="w", padx=16, pady=(12, 6))
        self.mode_cards = {}
        modes = (
            ("env", "环境变量模式", "常用 · 不重命名原目录",
             "复制数据并设置 WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR，原目录保持不动；"
             "若旧路径被组件重建，需事后补齐 Junction"),
            ("full", "完整模式", "彻底 · 含 Junction 兜底",
             "额外把原目录改名 .bak 并在原路径建立目录联接，兼容不读环境变量的组件"),
        )
        for key, title, tag, desc in modes:
            box = tk.Frame(card2, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                           highlightthickness=1, cursor="hand2")
            box.pack(fill="x", padx=16, pady=(0, 10))
            box.bind("<Button-1>", lambda _e, k=key: mode_var.set(k))
            head = tk.Frame(box, bg=Palette.SURFACE)
            head.pack(fill="x", padx=10, pady=(8, 0))
            tk.Radiobutton(head, variable=mode_var, value=key, bg=Palette.SURFACE,
                           activebackground=Palette.SURFACE, selectcolor=Palette.SURFACE,
                           text=title, font=Fonts.H2, fg=Palette.INK).pack(side="left")
            tk.Label(head, text=tag, bg=Palette.ACCENT_SOFT, fg=Palette.ACCENT,
                     font=Fonts.SMALL, padx=7, pady=2).pack(side="left", padx=(10, 0))
            tk.Label(box, text=desc, bg=Palette.SURFACE, fg=Palette.MUTED,
                     font=Fonts.SMALL, wraplength=660, justify="left",
                     padx=14, pady=5).pack(anchor="w")
            self.mode_cards[key] = box

        self._build_options()

    def _build_options(self):
        card = self._card()
        tk.Label(card, text="执行项目", bg=Palette.SURFACE, fg=Palette.INK,
                 font=Fonts.H2).pack(anchor="w", padx=16, pady=(12, 2))
        tk.Label(card, text="按需勾选本次迁移要执行的改动；「复制数据」为必选项，「建立 Junction 兜底」默认不选",
                 bg=Palette.SURFACE, fg=Palette.MUTED, font=Fonts.SMALL,
                 padx=16, pady=2).pack(anchor="w", pady=(0, 4))
        for key, label, desc, default, locked in OPTION_ITEMS:
            var = tk.BooleanVar(value=default)
            self.option_vars[key] = var
            row = tk.Frame(card, bg=Palette.SURFACE)
            row.pack(fill="x", padx=16, pady=1)
            cb = tk.Checkbutton(
                row, variable=var, state="disabled" if locked else "normal",
                bg=Palette.SURFACE, activebackground=Palette.SURFACE,
                text=label, font=Fonts.BODY, anchor="w", width=40,
                fg=Palette.INK if not locked else Palette.MUTED,
            )
            cb.pack(side="left")
            tk.Label(row, text=desc, bg=Palette.SURFACE, fg=Palette.MUTED,
                     font=Fonts.SMALL, wraplength=320, justify="left",
                     anchor="w").pack(side="left", fill="x", expand=True)
            if key == "junction":
                self.junction_cb = cb
        self._sync_mode_options()

    def _sync_mode_options(self):
        """完整模式必须建立 Junction；环境变量模式下该项可自由勾选。"""
        var = self.option_vars.get("junction")
        if var is None:
            return
        if self.mode_var.get() == "full":
            var.set(True)
            self.junction_cb.configure(state="disabled")
        else:
            var.set(False)
            self.junction_cb.configure(state="normal")

    def options(self):
        """返回当前执行项目的勾选状态。"""
        return {key: var.get() for key, var in self.option_vars.items()}

    def _title(self, title, subtitle):
        box = tk.Frame(self._body, bg=Palette.CANVAS)
        box.pack(fill="x", padx=20, pady=(16, 8))
        tk.Label(box, text=title, bg=Palette.CANVAS, fg=Palette.INK,
                 font=Fonts.H1).pack(anchor="w")
        tk.Label(box, text=subtitle, bg=Palette.CANVAS, fg=Palette.MUTED,
                 font=Fonts.SMALL).pack(anchor="w", pady=(2, 0))

    def _card(self):
        card = tk.Frame(self._body, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                        highlightthickness=1)
        card.pack(fill="x", padx=20, pady=(0, 10))
        return card

    def _path_row(self, parent, label, value, readonly=False, on_browse=None):
        row = tk.Frame(parent, bg=Palette.SURFACE)
        row.pack(fill="x", padx=16, pady=3)
        tk.Label(row, text=label, width=10, anchor="w", bg=Palette.SURFACE,
                 fg=Palette.MUTED, font=Fonts.BODY).pack(side="left")
        tk.Entry(row, textvariable=value, state="readonly" if readonly else "normal",
                 relief="solid", bg="#F8FAFC" if readonly else Palette.SURFACE,
                 fg=Palette.INK, font=Fonts.MONO).pack(side="left", fill="x", expand=True,
                                                       ipady=3)
        if on_browse:
            tk.Button(row, text="浏览…", command=on_browse, bg=Palette.ACCENT_SOFT,
                      fg=Palette.ACCENT, activebackground="#DBEAFE", activeforeground=Palette.ACCENT,
                      relief="flat", cursor="hand2", font=Fonts.BODY,
                      padx=10, pady=4).pack(side="left", padx=(8, 0))
