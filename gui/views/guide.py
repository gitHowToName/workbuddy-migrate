# -*- coding: utf-8 -*-
"""步骤 04：使用说明。"""

import tkinter as tk
from tkinter import ttk

from theme import Fonts, Palette

GUIDE_TEXT = """操作流程

1. 完全退出 WorkBuddy（托盘退出，并在任务管理器确认没有 WorkBuddy-app 残留进程）。
2. 在「路径与模式」确认目标目录与切换方式，一般选用推荐的环境变量模式。
3. 在「预演与预测」执行只读扫描，核对各目录体积、预计写入量与迁移后剩余空间。
4. 勾选底部确认框，点「开始迁移」，在「执行与日志」观察阶段进度与输出。
5. 点「验证落盘」，重启 Windows 或资源管理器，再打开 WorkBuddy 检查历史与插件。
6. 稳定运行数日后，点「清理旧目录」释放源盘空间（默认先扫描，确认后才移入回收站）。

两种模式的区别

· 环境变量模式：复制数据 + 设置 WORKBUDDY_CONFIG_DIR；原目录保持不动，不重命名，
  因此不受 Explorer、杀毒软件或索引服务造成的目录锁影响。
· 完整模式：额外把原目录改名为 .bak 并在原路径建立 NTFS 目录联接（Junction），
  使不读环境变量的组件按旧路径访问时也能透明跳转到新位置。
· 两种模式都会复制数据、都会设置环境变量，都不会删除原始数据。

安全机制

· 入口预检：进程占用、路径合法性、目标盘空间、目录占用探测。
· 轻量校验：关键文件与顶层条目数，避免海量小文件全量递归导致长时间卡顿。
· 写入探针与环境变量广播：切换后验证目标可写，并通知已运行程序刷新环境变量。
· 失败自动还原：完整模式若建立 Junction 失败，会尝试恢复 .bak 目录名。
· 全程可回滚：一键撤销环境变量与 Junction 改动，新位置数据保留。

排障

· 若提示目录被占用，请彻底退出 WorkBuddy 或改用环境变量模式。
· 详细日志位于 %TEMP%\\workbuddy-migrate.log。
"""


class GuideView(tk.Frame):
    """静态使用说明视图。"""

    def __init__(self, master):
        super().__init__(master, bg=Palette.CANVAS)
        self._build()

    def _build(self):
        box = tk.Frame(self, bg=Palette.CANVAS)
        box.pack(fill="x", padx=20, pady=(16, 8))
        tk.Label(box, text="使用说明", bg=Palette.CANVAS, fg=Palette.INK,
                 font=Fonts.H1).pack(anchor="w")
        tk.Label(box, text="操作流程、模式区别与安全机制",
                 bg=Palette.CANVAS, fg=Palette.MUTED, font=Fonts.SMALL).pack(anchor="w", pady=(2, 0))

        card = tk.Frame(self, bg=Palette.SURFACE, highlightbackground=Palette.BORDER,
                        highlightthickness=1)
        card.pack(fill="both", expand=True, padx=20, pady=(0, 14))
        text = tk.Text(card, wrap="word", state="disabled", bg=Palette.SURFACE, fg=Palette.INK,
                       font=Fonts.BODY, padx=16, pady=12, height=12)
        text.insert("1.0", GUIDE_TEXT)
        sb = ttk.Scrollbar(card, orient="vertical", command=text.yview)
        text.configure(yscrollcommand=sb.set)
        text.pack(side="left", fill="both", expand=True, padx=(1, 0), pady=1)
        sb.pack(side="left", fill="y", pady=1)
