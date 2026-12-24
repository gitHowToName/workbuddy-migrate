# -*- coding: utf-8 -*-
"""PowerShell 核心脚本桥接层。

GUI 不直接实现迁移逻辑，只负责调用 core/ 下经过验证的脚本，
保证图形界面与命令行模式行为一致。
"""

import os
import subprocess

from i18n import get_lang

NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


class ScriptRunner:
    """封装核心脚本的同步与流式调用。"""

    def __init__(self, core_dir, lang=None):
        self.core_dir = core_dir
        self.lang = lang or get_lang()

    def path(self, filename):
        return os.path.join(self.core_dir, filename)

    def _base_cmd(self, script):
        """统一构造 PowerShell 命令，并附带与界面一致的语言参数。"""
        return [
            "powershell", "-NoProfile", "-ExecutionPolicy", "Bypass",
            "-File", script, "-Lang", self.lang,
        ]

    def run(self, filename, extra=None, stdin_text=None):
        """同步执行，返回 (returncode, stdout, stderr)。"""
        cmd = self._base_cmd(self.path(filename)) + (extra or [])
        proc = subprocess.Popen(
            cmd,
            stdin=subprocess.PIPE if stdin_text is not None else subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, encoding="utf-8", errors="replace",
            creationflags=NO_WINDOW,
        )
        out, err = proc.communicate(input=stdin_text, timeout=3600)
        return proc.returncode, out or "", err or ""

    def stream(self, filename, extra, msg_queue):
        """流式执行，逐行推送 ("log", line) 到队列，返回退出码。"""
        cmd = self._base_cmd(self.path(filename)) + (extra or [])
        proc = subprocess.Popen(
            cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, encoding="utf-8", errors="replace", bufsize=1,
            creationflags=NO_WINDOW,
        )
        for line in proc.stdout:
            msg_queue.put(("log", line.rstrip("\r\n")))
        proc.wait(timeout=3600)
        return proc.returncode

    def migrate(self, source, target, env_only, msg_queue, options=None):
        extra = ["-Source", source, "-Target", target]
        if env_only:
            extra.append("-EnvOnly")
        opts = options or {}
        flag_map = (
            ("skip_env", "-SkipEnv"),
            ("skip_codebuddy_env", "-SkipCodeBuddyEnv"),
            ("skip_broadcast", "-SkipBroadcast"),
            ("skip_lock_probe", "-SkipLockProbe"),
            ("fast_verify", "-FastVerify"),
        )
        for key, flag in flag_map:
            if opts.get(key):
                extra.append(flag)
        return self.stream("migrate.ps1", extra, msg_queue)

    def rollback(self, source, msg_queue):
        return self.stream("rollback.ps1", ["-Source", source], msg_queue)

    def scan_cleanup(self, source):
        return self.run("cleanup-c-folder.ps1", ["-Source", source])

    def apply_cleanup(self, source, permanent=False):
        extra = ["-Source", source, "-Confirm"]
        if permanent:
            extra.append("-Permanent")
        return self.run("cleanup-c-folder.ps1", extra, stdin_text="YES\n")

    @staticmethod
    def parse_progress(line):
        """解析 core/cleanup-c-folder.ps1 的 PROGRESS| 行，返回 dict 或 None。"""
        if not line.startswith("PROGRESS|"):
            return None
        info = {}
        for part in line.split("|")[1:]:
            if "=" not in part:
                continue
            key, value = part.split("=", 1)
            if key in ("deleted", "total", "freed", "skipped"):
                try:
                    info[key] = int(value)
                except ValueError:
                    info[key] = 0
            else:
                info[key] = value
        return info if "phase" in info else None

    def apply_cleanup_stream(self, source, permanent, msg_queue):
        """流式清理：逐行推送日志，并把 PROGRESS| 行解析为 ("cleanup_progress", info)。"""
        cmd = self._base_cmd(self.path("cleanup-c-folder.ps1")) + ["-Source", source, "-Confirm"]
        if permanent:
            cmd.append("-Permanent")
        proc = subprocess.Popen(
            cmd,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, encoding="utf-8", errors="replace", bufsize=1,
            creationflags=NO_WINDOW,
        )
        try:
            proc.stdin.write("YES\n")
            proc.stdin.flush()
        except OSError:
            pass
        finally:
            try:
                proc.stdin.close()
            except OSError:
                pass
        for line in proc.stdout:
            text = line.rstrip("\r\n")
            info = self.parse_progress(text)
            if info is not None:
                msg_queue.put(("cleanup_progress", info))
            elif text.strip():
                msg_queue.put(("log", text))
        proc.wait(timeout=3600)
        return proc.returncode

    def run_tool(self, script, extra=None, msg_queue=None, stdin_text=None, progress_kind="tool_progress"):
        """通用工具脚本流式调用：解析 PROGRESS| 行并推送到队列。"""
        cmd = self._base_cmd(self.path(script)) + (extra or [])
        proc = subprocess.Popen(
            cmd,
            stdin=subprocess.PIPE if stdin_text is not None else subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, encoding="utf-8", errors="replace", bufsize=1,
            creationflags=NO_WINDOW,
        )
        if stdin_text is not None:
            try:
                proc.stdin.write(stdin_text)
                proc.stdin.flush()
            except OSError:
                pass
            finally:
                try:
                    proc.stdin.close()
                except OSError:
                    pass
        for line in proc.stdout:
            text = line.rstrip("\r\n")
            info = self.parse_progress(text)
            if info is not None and msg_queue is not None:
                msg_queue.put((progress_kind, info))
            elif text.strip() and msg_queue is not None:
                msg_queue.put(("log", text))
        proc.wait(timeout=7200)
        return proc.returncode

    def partial_list(self, source, preset="recommended"):
        return self.run("partial-migrate.ps1", ["-Source", source, "-Preset", preset, "-List"])

    def partial_migrate(self, source, target, selected, preset, msg_queue):
        extra = ["-Source", source, "-Target", target, "-Confirm", "-Preset", preset]
        if selected:
            extra += ["-Selected", ",".join(selected)]
        return self.run_tool("partial-migrate.ps1", extra, msg_queue)

    def partial_rollback(self, source, msg_queue):
        return self.run_tool("partial-migrate.ps1", ["-Source", source, "-Rollback"], msg_queue)

    def archive_backup(self, source, archive, delete_backup, permanent, msg_queue):
        extra = ["-Source", source, "-Confirm", "-Stream"]
        if archive:
            extra += ["-Archive", archive]
        if delete_backup:
            extra.append("-DeleteBackup")
        if permanent:
            extra.append("-Permanent")
        return self.run_tool("archive-backup.ps1", extra, msg_queue, stdin_text="YES\n")

    def restore_default(self, source, target, msg_queue):
        extra = ["-Confirm"]
        if source:
            extra += ["-Source", source]
        if target:
            extra += ["-Target", target]
        return self.run_tool("restore-default.ps1", extra, msg_queue, stdin_text="YES\n")

    def enable_junction(self, source, target, msg_queue):
        extra = ["-Confirm"]
        if source:
            extra += ["-Source", source]
        if target:
            extra += ["-Target", target]
        return self.run_tool("enable-junction.ps1", extra, msg_queue, stdin_text="YES\n")

    def verify_links(self, source, target):
        extra = []
        if source:
            extra += ["-Source", source]
        if target:
            extra += ["-Target", target]
        return self.run("verify-links.ps1", extra)

    def self_test(self, msg_queue):
        return self.run_tool("self-test.ps1", [], msg_queue)
