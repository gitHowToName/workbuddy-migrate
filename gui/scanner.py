# -*- coding: utf-8 -*-
"""源目录体积扫描与迁移预测。

使用 os.scandir 迭代遍历，跳过重解析点，避免全量递归遍历导致的卡顿。
"""

import os
from dataclasses import dataclass, field


DIR_DESCRIPTIONS = {
    "workspace": "会话与工作区数据",
    "binaries": "内置工具链与运行时",
    "vendor": "内置依赖库",
    "app": "应用资源与前端",
    "logs": "运行日志",
    "plugins": "插件与扩展",
    "projects": "项目数据",
    "blobs": "二进制对象缓存",
    "cache": "通用缓存",
    "traces": "调用链追踪",
    "sessions": "会话记录",
    "memory": "记忆与身份数据",
    "auth": "登录态与凭据",
    "skills": "技能数据",
    "security": "安全配置",
    "clipboard-images": "剪贴板图片",
    "artifact-index": "产物索引",
    "changes-detail": "变更明细",
    "changes-index": "变更索引",
    "file-history": "文件编辑历史",
    "file-tree-manifests": "文件树索引",
    "native-runtimes": "原生运行时",
    "ima-file-viewer": "内置文件查看器",
    "connectors-marketplace": "连接器市场缓存",
    "audit-log": "审计日志",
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
        self.desc_map = desc_map or {}

    def scan(self):
        """返回 ScanResult；无法读取的条目会记入 errors，绝不静默漏扫。"""
        rows = []
        root_bytes = 0
        root_files = 0
        errors = []
        try:
            entries = list(os.scandir(self.root))
        except OSError as exc:
            raise OSError("无法读取源目录 %s：%s" % (self.root, exc))
        for entry in entries:
            try:
                if entry.is_dir(follow_symlinks=False):
                    size, count, sub_errors = self._walk(entry.path)
                    errors.extend(sub_errors)
                    rows.append({
                        "name": entry.name,
                        "desc": self.desc_map.get(entry.name, "其他数据"),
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
        text = "总计 %s / %s 个文件 · 预计写入 %s" % (
            size_text, "{:,}".format(result.total_files), size_text)
        if disk_info:
            remain = disk_info["free_gb"] - result.total_bytes / (1024 ** 3)
            text += " · 迁移后目标盘预计剩余 %.1f GB" % remain
            if remain < 2.064:
                text += "（空间不足，请更换目标盘）"
        if getattr(result, "errors", None):
            text += " · 警告：%d 个条目读取失败，已阻断迁移" % len(result.errors)
        return text
