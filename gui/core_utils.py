# -*- coding: utf-8 -*-
"""系统环境、磁盘、进程与目录锁探测。

全部为无副作用的只读查询（LockProbe 除外，其改名后立即还原）。
"""

import ctypes
import os
import shutil
import subprocess
import time

NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


class EnvHelper:
    """用户级环境变量读取。"""

    @staticmethod
    def get(name):
        try:
            import winreg
            with winreg.OpenKey(winreg.HKEY_CURRENT_USER, "Environment") as key:
                value, _ = winreg.QueryValueEx(key, name)
                return value
        except (OSError, FileNotFoundError):
            return ""

    @staticmethod
    def config_dir():
        return EnvHelper.get("WORKBUDDY_CONFIG_DIR")


class ProcessGuard:
    """WorkBuddy 及其辅助进程占用检查。"""

    # 浏览器扩展原生主机是独立进程，名字不含 WorkBuddy，但会锁定自身 exe
    KEYWORDS = ("workbuddy", "browser-extension-native-host")

    @staticmethod
    def list_workbuddy():
        try:
            proc = subprocess.run(
                ["tasklist", "/FO", "CSV", "/NH"],
                capture_output=True, text=True, encoding="utf-8", errors="replace",
                creationflags=NO_WINDOW, timeout=20,
            )
            names = []
            for line in proc.stdout.splitlines():
                if not line.strip():
                    continue
                first = line.split('","', 1)[0].strip('"')
                low = first.lower()
                if any(key in low for key in ProcessGuard.KEYWORDS):
                    names.append(first)
            return sorted(set(names))
        except Exception:
            return []


class WorkBuddyCloser:
    """自动结束 WorkBuddy 进程，避免数据库在复制过程中被并发写入。"""

    @staticmethod
    def close(timeout=20):
        """先尝试温和关闭，超时后强制结束进程树。返回 (是否成功, 说明)。"""
        names = ProcessGuard.list_workbuddy()
        if not names:
            return True, "WorkBuddy 未运行"
        for name in names:
            subprocess.run(["taskkill", "/IM", name], capture_output=True,
                           creationflags=NO_WINDOW)
        deadline = time.time() + min(6, timeout)
        while time.time() < deadline:
            if not ProcessGuard.list_workbuddy():
                return True, "已关闭 WorkBuddy"
            time.sleep(0.3)
        for name in names:
            subprocess.run(["taskkill", "/F", "/T", "/IM", name], capture_output=True,
                           creationflags=NO_WINDOW)
        deadline = time.time() + timeout
        while time.time() < deadline:
            if not ProcessGuard.list_workbuddy():
                return True, "已结束 WorkBuddy 进程树"
            time.sleep(0.3)
        remain = ProcessGuard.list_workbuddy()
        return False, "仍有进程未退出：" + ", ".join(remain)


class DiskHelper:
    """磁盘容量查询。"""

    @staticmethod
    def info(path):
        """返回 dict(drive, free_gb, total_gb, used_pct)，失败返回 None。"""
        drive = os.path.splitdrive(os.path.abspath(path))[0]
        root = (drive + "\\") if drive else None
        if not root or not os.path.isdir(root):
            return None
        try:
            usage = shutil.disk_usage(root)
            total = usage.total / (1024 ** 3)
            free = usage.free / (1024 ** 3)
            return {
                "drive": drive,
                "free_gb": free,
                "total_gb": total,
                "used_pct": 100.0 * (1 - free / total) if total else 0,
            }
        except OSError:
            return None


class PathHelper:
    """路径合法性与重解析点检查。"""

    @staticmethod
    def is_reparse_point(path):
        try:
            attrs = ctypes.windll.kernel32.GetFileAttributesW(path)
            return attrs != -1 and bool(attrs & 0x400)
        except Exception:
            return False

    @staticmethod
    def default_target(source):
        env = EnvHelper.config_dir()
        if env and os.path.normcase(os.path.normpath(env)) != os.path.normcase(os.path.normpath(source)):
            return env
        return "D:\\WorkBuddyData\\.workbuddy"

    @staticmethod
    def preflight(source, target):
        """返回 [(是否通过, 说明), ...] 与阻断数量。"""
        checks = []
        procs = ProcessGuard.list_workbuddy()
        checks.append((not procs, "WorkBuddy 进程已退出" if not procs else "仍有进程：" + ", ".join(procs)))

        src_ok = os.path.isdir(source) and not PathHelper.is_reparse_point(source)
        checks.append((src_ok, "源目录存在且为实体目录" if src_ok else "源目录不存在或已是链接/联接"))

        same = os.path.normcase(os.path.normpath(target)) == os.path.normcase(os.path.normpath(source))
        inside = os.path.normcase(os.path.normpath(target)).startswith(
            os.path.normcase(os.path.normpath(source)) + os.sep)
        path_ok = bool(target) and not same and not inside and bool(os.path.splitdrive(target)[0])
        checks.append((path_ok, "目标路径有效且不包含源目录" if path_ok else "目标路径为空、与源相同或位于源内部"))

        disk = DiskHelper.info(target)
        space_ok = disk is not None and disk["free_gb"] >= 2
        checks.append((space_ok, "目标盘可用 %.1f GB" % disk["free_gb"] if space_ok else "目标盘不可用或空间不足 2 GB"))

        env_now = EnvHelper.config_dir()
        checks.append((True, "当前 WORKBUDDY_CONFIG_DIR = " + (env_now or "<未设置>")))
        return sum(1 for ok, _ in checks if not ok), checks


class LockProbe:
    """通过瞬时改名再还原，检测目录是否被其他进程占用。"""

    @staticmethod
    def check(path):
        parent = os.path.dirname(path)
        base = os.path.basename(path)
        probe = base + ".lockprobe-gui"
        probe_path = os.path.join(parent, probe)
        if os.path.exists(probe_path):
            return False, "探测残留目录已存在，请手动删除 " + probe_path
        try:
            os.rename(path, probe_path)
        except OSError as exc:
            return False, "目录被占用或权限不足：" + str(exc)
        try:
            os.rename(probe_path, path)
            return True, "目录未被占用，可安全改名"
        except OSError as exc:
            try:
                os.rename(probe_path, path)
            except OSError:
                pass
            return False, "还原目录名失败：" + str(exc)
