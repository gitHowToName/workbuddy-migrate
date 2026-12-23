# -*- coding: utf-8 -*-
"""步骤 04：使用说明。"""

import tkinter as tk
from tkinter import ttk

from theme import Fonts, Palette

GUIDE_TEXT = """操作流程

1. 在「路径与模式」确认源目录与目标目录（均可手动输入或浏览选择），
   并选择切换方式，一般选用推荐的环境变量模式。
2. 在「预演与预测」执行只读扫描，核对各目录体积、预计写入量与迁移后剩余空间。
3. 点「开始迁移」并在确认框中继续：工具会自动关闭 WorkBuddy 主进程并等待进程
   清零后再执行预检与迁移；当前对话会中断，请先保存未保存的内容。浏览器扩展
   辅助进程可能由浏览器重新拉起，不会阻断流程，仅跳过其锁定的个别文件。
4. 在「执行与日志」观察阶段进度与输出，完成后点「验证落盘」。
5. 重启 Windows 或资源管理器，再打开 WorkBuddy 检查历史、技能与插件。
6. 稳定运行数日后，点底部「清理旧目录」释放源盘空间。工具会先扫描，
   完成后可选择「移动到回收站」或「彻底永久清除」；选择永久清除时会弹出
   不可逆警告，需输入 YES 确认后才会执行。执行期间会自动切到「05 清理进度」，
   实时显示已处理文件数、释放空间与当前路径。
   注意：移动到回收站不会释放系统盘空间，且受回收站配额与文件占用影响；
   若目的是腾出系统盘空间，建议选择「彻底永久清除」。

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
        text = tk.Text(card, wrap="word", bg=Palette.SURFACE, fg=Palette.INK,
                       font=Fonts.BODY, padx=16, pady=12, height=12)
        text.insert("1.0", GUIDE_TEXT)
        text.configure(state="disabled")
        sb = ttk.Scrollbar(card, orient="vertical", command=text.yview)
        text.configure(yscrollcommand=sb.set)
        text.pack(side="left", fill="both", expand=True, padx=(1, 0), pady=1)
        sb.pack(side="left", fill="y", pady=1)
