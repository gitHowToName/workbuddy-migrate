# -*- coding: utf-8 -*-
"""关于与致谢对话框。"""

from tkinter import messagebox

APP_TITLE = "WorkBuddy 数据目录迁移工具"


def show_about(parent, version):
    content = (
        APP_TITLE + "  v" + version + "\n\n"
        "原理：将 %USERPROFILE%\\.workbuddy 完整复制到目标盘，\n"
        "再通过设置用户级环境变量 WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR 切换读取指向；\n"
        "完整模式额外建立 NTFS 目录联接（Junction）作为兼容兜底。\n"
        "迁移全程不删除原始数据，回滚始终可用。\n\n"
        "致谢：\n"
        "· qzrsa/workbuddy-data-mover —— 预检与保护思路启发\n"
        "· simonking-ws/workbuddy-migrator —— 占用探测与探针思路启发\n"
        "· Hy4flash · WorkBuddy 平台 —— 本工具设计与实现\n\n"
        "也谢谢一路陪着实测与反馈的朋友（逃）\n\n"
        "许可：MIT License"
    )
    messagebox.showinfo("关于与致谢", content, parent=parent)
