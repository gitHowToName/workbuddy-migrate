# -*- coding: utf-8 -*-
"""关于与致谢对话框。"""

from tkinter import messagebox

from i18n import t


def show_about(parent, version):
    title = t("app.title")
    content = t("about.content", version=version)
    messagebox.showinfo(t("about.title"), content, parent=parent)
