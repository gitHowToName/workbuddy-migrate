# -*- coding: utf-8 -*-
"""步骤 06：使用说明。"""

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
   不可逆警告，需输入 YES 确认后才会执行。执行期间会自动切到「04 清理进度」，
   实时显示已处理文件数、释放空间与当前路径。
   注意：移动到回收站不会释放系统盘空间，且受回收站配额与文件占用影响；
   若目的是腾出系统盘空间，建议选择「彻底永久清除」。

两种模式的区别

· 环境变量模式：复制数据 + 设置 WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR；原目录保持不动，不重命名，
  因此不受 Explorer、杀毒软件或索引服务造成的目录锁影响。
· 完整模式：额外把原目录改名为 .bak 并在原路径建立 NTFS 目录联接（Junction），
  使不读环境变量的组件按旧路径访问时也能透明跳转到新位置。
· 两种模式都会复制数据、都会设置环境变量，都不会删除原始数据。
· 重要：环境变量模式无法覆盖硬编码 %USERPROFILE%\\.workbuddy 的组件。若迁移后旧路径
  重新出现并持续写入（常见于 logs、local-models、browser-runtime），说明需要 Junction
  兜底；请到「05 工具箱 → Junction 兜底」点「补齐 Junction 兜底」，不要直接清理旧目录。

执行项目（01 路径与模式）

· 可在「执行项目」清单中逐项勾选本次要执行的改动：写入注册表用户级环境变量
  （WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR）、建立 Junction 兜底、严格逐文件校验、
  复制前目录占用探测、广播环境变量变更通知、自动关闭 WorkBuddy 主进程。
· 默认勾选注册表环境变量、严格校验、占用探测、广播与自动关闭；「建立 Junction 兜底」
  默认不选，选完整模式时自动勾选并锁定。确认框会逐项列出本次将执行的操作。
· 若同时取消两个环境变量写入且未建立 Junction，WorkBuddy 不会切换到新目录，
  工具会在确认框中明确提示。

工具箱（05 工具箱）

· 部分迁移：按顶层目录分级勾选（缓存 / 可重下 / 有状态 / 核心禁止），
  逐目录复制、校验、改名 .bak 并建立独立 Junction；支持一键撤销。
  若当前源目录仍是旧路径，可点「使用当前生效目录」快速切换。
· 归档备份：将目录压成 7z（优先）或 Zip（内置回退），完成后做完整性校验，
  校验通过才允许删除原备份；拒绝压缩包位于源目录内部或覆盖已有文件。
· 搬回默认位置：同盘中转 + 逐文件校验 + 原子改名，失败自动退回原状，
  适用于环境变量模式已清理旧目录、想把数据搬回默认路径的场景。
· 自检与验证：「验证链接与落盘」检查环境变量、Junction 指向、关键项与写入探针；
  「运行沙箱自检」在系统临时目录执行 10 组 93 项断言，不触碰真实数据。

安全机制

· 入口预检：进程占用、SQLite WAL 锁、路径互含、网络驱动器、目标同名文件、
  环境变量冲突、按实际数据量核算目标盘可用空间（数据量 + 64 MB）、目录占用探测。
· 源快照先于写入：使用长路径安全枚举，跳过重解析点；任何读取失败立即阻断，
  避免静默漏拷。
· 严格逐文件校验：比对相对路径、文件大小与修改时间，并核对目录集合；
  采用 /XO 合并语义，目标文件更新时绝不回退（可用 -FastVerify 跳过）。
· 写入探针与环境变量广播：切换后验证目标可写，并通知已运行程序刷新环境变量。
· 失败自动还原：完整模式若建立 Junction 失败，会尝试恢复 .bak 目录名；
  回滚受阻时如实报错并保留状态记录，不会误标「已回滚」。
· 全程可回滚：一键撤销环境变量与 Junction 改动，新位置数据保留。

排障

· 若提示目录被占用，请彻底退出 WorkBuddy 或改用环境变量模式。
· 若「清理旧目录」提示旧目录仍有活跃写入，请先补齐 Junction 兜底，确认稳定后再清理备份。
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
        text._scroll_target = text
        text.insert("1.0", GUIDE_TEXT)
        text.configure(state="disabled")
        sb = ttk.Scrollbar(card, orient="vertical", command=text.yview)
        text.configure(yscrollcommand=sb.set)
        text.pack(side="left", fill="both", expand=True, padx=(1, 0), pady=1)
        sb.pack(side="left", fill="y", pady=1)
