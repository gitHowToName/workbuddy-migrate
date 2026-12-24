# -*- coding: utf-8 -*-
"""系统环境、磁盘、进程与目录锁探测。

全部为无副作用的只读查询（LockProbe 除外，其改名后立即还原）。
"""

import ctypes
import os
import shutil
import subprocess
import time

from i18n import t

NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


class EnvHelper:
    """用户级环境变量读取，遵循应用启动时的优先级链。"""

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
        """按 WORKBUDDY_CONFIG_DIR -> CODEBUDDY_CONFIG_DIR 的优先级返回有效目录。"""
        return EnvHelper.get("WORKBUDDY_CONFIG_DIR") or EnvHelper.get("CODEBUDDY_CONFIG_DIR")

    @staticmethod
    def config_vars():
        """返回两个配置变量的原始值，用于冲突检查。"""
        return {
            "WORKBUDDY_CONFIG_DIR": EnvHelper.get("WORKBUDDY_CONFIG_DIR"),
            "CODEBUDDY_CONFIG_DIR": EnvHelper.get("CODEBUDDY_CONFIG_DIR"),
        }


class ProcessGuard:
    """区分 WorkBuddy 主进程与浏览器扩展辅助进程。

    主进程会并发写入数据库，必须关闭；辅助进程由浏览器按需重新拉起，
    只可能锁定自身 exe，不会写数据库，因此只告警、不阻断。
    """

    CORE_KEYWORDS = ("workbuddy",)
    HELPER_KEYWORDS = ("browser-extension-native-host",)

    @staticmethod
    def _scan(keywords):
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
                if any(key in low for key in keywords):
                    names.append(first)
            return sorted(set(names))
        except Exception:
            return []

    @staticmethod
    def list_workbuddy():
        """返回必须关闭的 WorkBuddy 主进程名。"""
        return ProcessGuard._scan(ProcessGuard.CORE_KEYWORDS)

    @staticmethod
    def list_helpers():
        """返回可能锁定自身文件的辅助进程名（仅告警）。"""
        return ProcessGuard._scan(ProcessGuard.HELPER_KEYWORDS)


class WorkBuddyCloser:
    """自动结束 WorkBuddy 主进程，并尽力清理辅助进程。"""

    @staticmethod
    def close(timeout=20):
        """先温和关闭，超时后强制结束进程树。仅主进程未清零才算失败。"""
        core = ProcessGuard.list_workbuddy()
        helpers = ProcessGuard.list_helpers()
        if not core and not helpers:
            return True, t("core.not_running")

        def _stop(names, force):
            for name in names:
                cmd = ["taskkill", "/F", "/T", "/IM", name] if force else ["taskkill", "/IM", name]
                subprocess.run(cmd, capture_output=True, creationflags=NO_WINDOW)

        if core:
            _stop(core, False)
            deadline = time.time() + min(6, timeout)
            while time.time() < deadline:
                if not ProcessGuard.list_workbuddy():
                    break
                time.sleep(0.3)
            else:
                _stop(core, True)
                deadline = time.time() + timeout
                while time.time() < deadline:
                    if not ProcessGuard.list_workbuddy():
                        break
                    time.sleep(0.3)
            remain = ProcessGuard.list_workbuddy()
            if remain:
                return False, t("core.core_remain", names=", ".join(remain))

        # 辅助进程尽力关闭一次；若被浏览器立即重新拉起，不阻断流程
        if helpers:
            _stop(helpers, True)
            time.sleep(0.3)
        still_helpers = ProcessGuard.list_helpers()
        if still_helpers:
            return True, t("core.helper_still", names=", ".join(still_helpers))
        return True, t("core.closed_all")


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
    def preflight(source, target, required_gb=0.0):
        """返回 (阻断数量, [(是否通过, 说明), ...])。"""
        checks = []
        procs = ProcessGuard.list_workbuddy()
        checks.append((not procs,
                       t("core.preflight.proc_ok") if not procs
                       else t("core.preflight.proc_bad", names=", ".join(procs))))

        src_ok = os.path.isdir(source) and not PathHelper.is_reparse_point(source)
        checks.append((src_ok, t("core.preflight.src_ok") if src_ok
                       else t("core.preflight.src_bad")))

        src_norm = os.path.normcase(os.path.normpath(source or ""))
        tgt_norm = os.path.normcase(os.path.normpath(target or ""))
        same = tgt_norm == src_norm
        inside = tgt_norm.startswith(src_norm + os.sep) or src_norm.startswith(tgt_norm + os.sep)
        is_unc = (target or "").startswith("\\\\")
        path_ok = bool(target) and not same and not inside and bool(os.path.splitdrive(target)[0]) and not is_unc
        checks.append((path_ok, t("core.preflight.path_ok") if path_ok
                       else t("core.preflight.path_bad")))

        not_file = not os.path.isfile(target)
        checks.append((not_file, t("core.preflight.file_ok") if not_file
                       else t("core.preflight.file_bad")))

        disk = DiskHelper.info(target)
        need_gb = max(2.0, required_gb + 0.064)
        space_ok = disk is not None and disk["free_gb"] >= need_gb
        checks.append((space_ok,
                       t("core.preflight.space_ok", free=disk["free_gb"], need=need_gb)
                       if space_ok else t("core.preflight.space_bad", need=need_gb)))

        env_vars = EnvHelper.config_vars()
        conflicts = []
        for name, value in env_vars.items():
            if value and os.path.normcase(os.path.normpath(value)) not in (src_norm, tgt_norm):
                conflicts.append("%s=%s" % (name, value))
        checks.append((not conflicts,
                       t("core.preflight.env_ok")
                       if not conflicts else t("core.preflight.env_bad",
                                               conflicts=", ".join(conflicts))))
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
            return False, t("core.lock.residue", path=probe_path)
        try:
            os.rename(path, probe_path)
        except OSError as exc:
            return False, t("core.lock.locked", err=str(exc))
        try:
            os.rename(probe_path, path)
            return True, t("core.lock.free")
        except OSError as exc:
            try:
                os.rename(probe_path, path)
            except OSError:
                pass
            return False, t("core.lock.restore_failed", err=str(exc))
