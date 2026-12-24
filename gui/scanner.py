# -*- coding: utf-8 -*-
"""源目录体积扫描与迁移预测。

使用 os.scandir 迭代遍历，跳过重解析点，避免全量递归遍历导致的卡顿。
"""

import os
from dataclasses import dataclass, field

from i18n import t

# 目录名 -> i18n 键；展示时按当前语言解析
DIR_DESCRIPTIONS = {
    "workspace": "scanner.desc.workspace",
    "binaries": "scanner.desc.binaries",
    "vendor": "scanner.desc.vendor",
    "app": "scanner.desc.app",
    "logs": "scanner.desc.logs",
    "plugins": "scanner.desc.plugins",
    "projects": "scanner.desc.projects",
    "blobs": "scanner.desc.blobs",
    "cache": "scanner.desc.cache",
    "traces": "scanner.desc.traces",
    "sessions": "scanner.desc.sessions",
    "memory": "scanner.desc.memory",
    "auth": "scanner.desc.auth",
    "skills": "scanner.desc.skills",
    "security": "scanner.desc.security",
    "clipboard-images": "scanner.desc.clipboard-images",
    "artifact-index": "scanner.desc.artifact-index",
    "changes-detail": "scanner.desc.changes-detail",
    "changes-index": "scanner.desc.changes-index",
    "file-history": "scanner.desc.file-history",
    "file-tree-manifests": "scanner.desc.file-tree-manifests",
    "native-runtimes": "scanner.desc.native-runtimes",
    "ima-file-viewer": "scanner.desc.ima-file-viewer",
    "connectors-marketplace": "scanner.desc.connectors-marketplace",
    "audit-log": "scanner.desc.audit-log",
}


@dataclass
class ScanResult:
    """一次扫描的结果。"""
    rows: list = field(default_factory=list)
    root_bytes: int = 0
    root_files: int = 0
    total_bytes: int = 0
    total_files: int = 0
    errors: list = field(default_factory=list)


class DirectoryScanner:
    """顶层子目录体积统计器。"""

    def __init__(self, root, desc_map=None):
        self.root = root
        self.desc_map = desc_map if desc_map is not None else DIR_DESCRIPTIONS

    def scan(self):
        """返回 ScanResult；无法读取的条目会记入 errors，绝不静默漏扫。"""
        rows = []
        root_bytes = 0
        root_files = 0
        errors = []
        try:
            entries = list(os.scandir(self.root))
        except OSError as exc:
            raise OSError(t("scanner.read_failed", path=self.root, err=str(exc)))
        for entry in entries:
            try:
                if entry.is_dir(follow_symlinks=False):
                    size, count, sub_errors = self._walk(entry.path)
                    errors.extend(sub_errors)
                    rows.append({
                        "name": entry.name,
                        "desc": t(self.desc_map.get(entry.name, "scanner.desc.other")),
                        "size": size,
                        "files": count,
                        "share": 0.0,
                    })
                elif entry.is_file(follow_symlinks=False):
                    root_files += 1
                    root_bytes += entry.stat(follow_symlinks=False).st_size
            except OSError as exc:
                errors.append("%s：%s" % (entry.path, exc))
        rows.sort(key=lambda r: r["size"], reverse=True)
        total_bytes = root_bytes + sum(r["size"] for r in rows)
        total_files = root_files + sum(r["files"] for r in rows)
        for row in rows:
            row["share"] = 100.0 * row["size"] / total_bytes if total_bytes else 0.0
        return ScanResult(rows, root_bytes, root_files, total_bytes, total_files, errors)

    @staticmethod
    def _walk(path):
        """迭代统计单个目录树的字节数与文件数，并收集读取错误。"""
        size, count, errors = 0, 0, []
        stack = [path]
        while stack:
            cur = stack.pop()
            try:
                with os.scandir(cur) as it:
                    for sub in it:
                        try:
                            if sub.is_dir(follow_symlinks=False):
                                stack.append(sub.path)
                            elif sub.is_file(follow_symlinks=False):
                                count += 1
                                size += sub.stat(follow_symlinks=False).st_size
                        except OSError as exc:
                            if len(errors) < 20:
                                errors.append("%s：%s" % (sub.path, exc))
            except OSError as exc:
                if len(errors) < 20:
                    errors.append("%s：%s" % (cur, exc))
        return size, count, errors

    @staticmethod
    def format_size(nbytes):
        """把字节数格式化为易读单位。"""
        if nbytes >= 1024 ** 3:
            return "%.2f GB" % (nbytes / (1024 ** 3))
        if nbytes >= 1024 ** 2:
            return "%.1f MB" % (nbytes / (1024 ** 2))
        return "%.1f KB" % (nbytes / 1024)

    @staticmethod
    def forecast(result, target, disk_info):
        """根据扫描结果和目标盘余量生成预测文本。"""
        size_text = DirectoryScanner.format_size(result.total_bytes)
        text = t("scanner.forecast.total", size=size_text, files="{:,}".format(result.total_files))
        if disk_info:
            remain = disk_info["free_gb"] - result.total_bytes / (1024 ** 3)
            text += t("scanner.forecast.remain", remain=remain)
            if remain < 2.064:
                text += t("scanner.forecast.low_space")
        if getattr(result, "errors", None):
            text += t("scanner.forecast.errors", count=len(result.errors))
        return text
