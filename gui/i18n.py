# -*- coding: utf-8 -*-
"""中英双语支持：系统语言探测、用户语言持久化与界面文本字典。

语言配置文件仅保存在用户目录（%LOCALAPPDATA%\\workbuddy-migrate\\lang.txt），
绝不写入项目目录，避免把用户路径带入开源仓库。
"""

import ctypes
import locale
import os
import sys

LANGUAGES = ("zh", "en")
APP_DIR_NAME = "workbuddy-migrate"
LANG_FILENAME = "lang.txt"

# Windows 主语言 ID 为 zh 的取值（0x0004），以及常见中文 LCID
ZH_LANG_IDS = {0x0804, 0x0404, 0x0C04, 0x1004, 0x1404, 0x0004}

_current_lang = None


def detect_system_lang():
    """检测 Windows UI 语言，中文返回 'zh'，其余返回 'en'。"""
    try:
        if sys.platform == "win32":
            lid = ctypes.windll.kernel32.GetUserDefaultUILanguage() & 0xFFFF
            if (lid & 0x03FF) == 0x0004 or lid in ZH_LANG_IDS:
                return "zh"
            return "en"
    except Exception:
        pass
    try:
        detected = locale.getdefaultlocale()
        name = (detected[0] or "") if detected else ""
        if name.lower().replace("_", "-").startswith("zh"):
            return "zh"
    except Exception:
        pass
    return "en"


def _user_config_dirs():
    """按优先级返回用户级配置目录（LOCALAPPDATA 优先，APPDATA 回退）。"""
    dirs = []
    for var in ("LOCALAPPDATA", "APPDATA"):
        base = os.environ.get(var)
        if base:
            dirs.append(os.path.join(base, APP_DIR_NAME))
    return dirs


def load_lang():
    """读取用户保存的语言；未保存时跟随系统语言。"""
    for base in _user_config_dirs():
        path = os.path.join(base, LANG_FILENAME)
        try:
            with open(path, "r", encoding="utf-8") as fp:
                value = fp.read().strip().lower()
            if value in LANGUAGES:
                return value
        except OSError:
            continue
    return detect_system_lang()


def save_lang(lang):
    """把语言选择保存到用户目录；成功返回 True。"""
    if lang not in LANGUAGES:
        return False
    for base in _user_config_dirs():
        try:
            os.makedirs(base, exist_ok=True)
            with open(os.path.join(base, LANG_FILENAME), "w", encoding="utf-8") as fp:
                fp.write(lang)
            return True
        except OSError:
            continue
    return False


def get_lang():
    """返回当前界面语言（首次调用时按用户配置/系统语言初始化）。"""
    global _current_lang
    if _current_lang is None:
        _current_lang = load_lang()
    return _current_lang


def set_lang(lang):
    """设置当前界面语言。"""
    global _current_lang
    if lang in LANGUAGES:
        _current_lang = lang
    return _current_lang


def t(key, lang=None, **kwargs):
    """取指定语言的文本，支持 {name} 格式化；缺键回退英文。"""
    lang = lang or get_lang()
    text = MESSAGES.get(lang, {}).get(key)
    if text is None:
        text = MESSAGES["en"].get(key, key)
    if kwargs and isinstance(text, str):
        try:
            return text.format(**kwargs)
        except (KeyError, ValueError, IndexError):
            return text
    return text


class TextRegistry:
    """登记 (控件, i18n 键, 格式化参数)，切换语言时批量刷新 text 属性。"""

    def __init__(self):
        self._items = []

    def bind(self, widget, key, **kwargs):
        self._items.append((widget, key, kwargs))
        widget.configure(text=t(key, **kwargs))
        return widget

    def refresh(self):
        for widget, key, kwargs in self._items:
            try:
                widget.configure(text=t(key, **kwargs))
            except Exception:
                pass


MESSAGES = {
    "zh": {
        # 通用
        "app.title": "WorkBuddy 数据目录迁移工具",
        "app.raw": "{text}",
        "lang.zh_short": "中文",
        "lang.en_short": "EN",
        "lang.busy_hint": "任务运行中，请等待完成后再切换语言。",
        "common.yes": "YES",

        # 关于与致谢
        "about.title": "关于与致谢",
        "about.content": (
            "WorkBuddy 数据目录迁移工具  v{version}\n\n"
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
        ),

        # 侧边栏
        "sidebar.subtitle": "数据目录迁移",
        "sidebar.nav.setup": "01  路径与模式",
        "sidebar.nav.preview": "02  预演与预测",
        "sidebar.nav.console": "03  执行与日志",
        "sidebar.nav.cleanup_progress": "04  清理进度",
        "sidebar.nav.tools": "05  工具箱",
        "sidebar.nav.guide": "06  使用说明",
        "sidebar.group.flow": "迁移流程",
        "sidebar.group.extra": "扩展与帮助",
        "sidebar.disk_title": "磁盘状态",
        "sidebar.disk_system": "系统盘",
        "sidebar.disk_target": "目标盘",
        "sidebar.disk_unavailable": "盘符不可用",
        "sidebar.disk_caption": "{drive} 可用 {free:.1f} / {total:.1f} GB",
        "sidebar.status_prefix": "状态：{text}",
        "sidebar.status_initial": "未预检",
        "sidebar.about": "关于与致谢",
        "sidebar.language": "语言",

        # 底部操作栏
        "footer.phase_idle": "待命 · 可先执行预演扫描",
        "footer.options_hint": "执行项目可在「01 路径与模式」按需勾选",
        "footer.btn.start": "开始迁移",
        "footer.btn.preview": "预演扫描",
        "footer.btn.verify": "验证落盘",
        "footer.btn.rollback": "一键回滚",
        "footer.btn.cleanup": "清理旧目录",
        "footer.status_ready": "就绪",

        # 系统环境、进程、磁盘与预检
        "core.not_running": "WorkBuddy 未运行",
        "core.core_remain": "仍有主进程未退出：{names}",
        "core.helper_still": "已结束 WorkBuddy 主进程；辅助进程 {names} 仍由浏览器占用，清理时会自动跳过其锁定的文件",
        "core.closed_all": "已结束 WorkBuddy 及辅助进程",
        "core.preflight.proc_ok": "WorkBuddy 进程已退出",
        "core.preflight.proc_bad": "仍有进程：{names}",
        "core.preflight.src_ok": "源目录存在且为实体目录",
        "core.preflight.src_bad": "源目录不存在或已是链接/联接",
        "core.preflight.path_ok": "目标路径有效且不包含源目录",
        "core.preflight.path_bad": "目标路径为空、与源互含或为不支持的 UNC 路径",
        "core.preflight.file_ok": "目标不是同名文件",
        "core.preflight.file_bad": "目标路径已存在同名文件，请更换目标",
        "core.preflight.space_ok": "目标盘可用 {free:.1f} GB（需 ≥ {need:.1f} GB）",
        "core.preflight.space_bad": "目标盘不可用或空间不足 {need:.1f} GB",
        "core.preflight.env_ok": "环境变量无第三方冲突",
        "core.preflight.env_bad": "环境变量指向第三方目录：{conflicts}",
        "core.lock.residue": "探测残留目录已存在，请手动删除 {path}",
        "core.lock.locked": "目录被占用或权限不足：{err}",
        "core.lock.free": "目录未被占用，可安全改名",
        "core.lock.restore_failed": "还原目录名失败：{err}",

        # 扫描结果描述
        "scanner.desc.workspace": "会话与工作区数据",
        "scanner.desc.binaries": "内置工具链与运行时",
        "scanner.desc.vendor": "内置依赖库",
        "scanner.desc.app": "应用资源与前端",
        "scanner.desc.logs": "运行日志",
        "scanner.desc.plugins": "插件与扩展",
        "scanner.desc.projects": "项目数据",
        "scanner.desc.blobs": "二进制对象缓存",
        "scanner.desc.cache": "通用缓存",
        "scanner.desc.traces": "调用链追踪",
        "scanner.desc.sessions": "会话记录",
        "scanner.desc.memory": "记忆与身份数据",
        "scanner.desc.auth": "登录态与凭据",
        "scanner.desc.skills": "技能数据",
        "scanner.desc.security": "安全配置",
        "scanner.desc.clipboard-images": "剪贴板图片",
        "scanner.desc.artifact-index": "产物索引",
        "scanner.desc.changes-detail": "变更明细",
        "scanner.desc.changes-index": "变更索引",
        "scanner.desc.file-history": "文件编辑历史",
        "scanner.desc.file-tree-manifests": "文件树索引",
        "scanner.desc.native-runtimes": "原生运行时",
        "scanner.desc.ima-file-viewer": "内置文件查看器",
        "scanner.desc.connectors-marketplace": "连接器市场缓存",
        "scanner.desc.audit-log": "审计日志",
        "scanner.desc.other": "其他数据",
        "scanner.read_failed": "无法读取源目录 {path}：{err}",
        "scanner.forecast.total": "总计 {size} / {files} 个文件 · 预计写入 {size}",
        "scanner.forecast.remain": " · 迁移后目标盘预计剩余 {remain:.1f} GB",
        "scanner.forecast.low_space": "（空间不足，请更换目标盘）",
        "scanner.forecast.errors": " · 警告：{count} 个条目读取失败，已阻断迁移",

        # 步骤 01：路径与模式
        "setup.title": "路径与模式",
        "setup.subtitle": "确认数据从何处迁往何处，选择切换方式并勾选执行项目",
        "setup.card.dirs": "目录设置",
        "setup.src": "源目录",
        "setup.target": "目标目录",
        "setup.browse": "浏览…",
        "setup.note": "迁移只复制、不删除；原目录完整保留，可随时一键回滚",
        "setup.card.mode": "切换方式",
        "setup.mode.env_title": "环境变量模式",
        "setup.mode.env_tag": "常用 · 不重命名原目录",
        "setup.mode.env_desc": "复制数据并设置 WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR，原目录保持不动；若旧路径被组件重建，需事后补齐 Junction",
        "setup.mode.full_title": "完整模式",
        "setup.mode.full_tag": "彻底 · 含 Junction 兜底",
        "setup.mode.full_desc": "额外把原目录改名 .bak 并在原路径建立目录联接，兼容不读环境变量的组件",
        "setup.card.options": "执行项目",
        "setup.options_subtitle": "按需勾选本次迁移要执行的改动；「复制数据」为必选项，「建立 Junction 兜底」默认不选",
        "setup.opt.copy_title": "复制数据到目标目录",
        "setup.opt.copy_desc": "迁移主体，必须执行",
        "setup.opt.env_title": "写入 WORKBUDDY_CONFIG_DIR（注册表）",
        "setup.opt.env_desc": "主环境变量，WorkBuddy 据此定位全局数据",
        "setup.opt.codebuddy_env_title": "写入 CODEBUDDY_CONFIG_DIR（注册表）",
        "setup.opt.codebuddy_env_desc": "兼容环境变量，与主变量保持一致",
        "setup.opt.junction_title": "建立 Junction 兜底",
        "setup.opt.junction_desc": "兼容硬编码旧路径组件；受占用影响可事后补齐",
        "setup.opt.strict_verify_title": "严格逐文件校验",
        "setup.opt.strict_verify_desc": "比对路径、长度与时间，防止静默漏拷",
        "setup.opt.lock_probe_title": "复制前目录占用探测",
        "setup.opt.lock_probe_desc": "提前发现 Explorer / 杀毒软件造成的目录锁",
        "setup.opt.broadcast_title": "广播环境变量变更通知",
        "setup.opt.broadcast_desc": "通知已运行程序刷新环境变量",
        "setup.opt.close_app_title": "自动关闭 WorkBuddy 主进程",
        "setup.opt.close_app_desc": "避免 SQLite WAL 并发写入，当前对话会中断",

        # 步骤 02：预演与预测
        "preview.title": "预演与预测",
        "preview.subtitle": "只读扫描源目录，估算写入量与迁移后剩余空间，不会修改任何文件",
        "preview.btn.scan": "执行预演扫描 (F5)",
        "preview.btn.export": "导出清单 (CSV)",
        "preview.hint_idle": "尚未扫描",
        "preview.hint_scanning": "扫描中…",
        "preview.hint_failed": "扫描失败",
        "preview.hint_done": "预演完成 · 共 {count} 个顶层目录",
        "preview.summary_idle": "点击「执行预演扫描」查看体积分布与迁移预测",
        "preview.summary_scanning": "只读扫描进行中，正在统计各目录体积与文件数……",
        "preview.summary_failed": "扫描失败，请检查源目录读取权限。",
        "preview.head.name": "源目录（相对）",
        "preview.head.desc": "内容",
        "preview.head.size": "体积",
        "preview.head.files": "文件数",
        "preview.head.share": "占比",
        "preview.head.dest": "目标相对路径",
        "preview.root_row_name": "（根目录文件）",
        "preview.root_row_desc": "配置与数据库等顶层文件",
        "preview.export_title": "导出清单",
        "preview.export_dialog_title": "导出迁移清单",
        "preview.export_filetype": "CSV 文件",
        "preview.export_first": "请先执行预演扫描。",
        "preview.export_ok": "清单已导出：{path}",
        "preview.export_fail": "导出失败：{err}",

        # 步骤 03：执行与日志
        "console.title": "执行与日志",
        "console.subtitle": "预检结果、后台脚本输出与阶段进度均实时显示于此",
        "console.trimmed": "... [已折叠前 {count} 行日志]\n",

        # 清理方式选择对话框
        "cleanup_dialog.title": "选择清理方式",
        "cleanup_dialog.label": "即将清理的旧目录：",
        "cleanup_dialog.free": "源盘当前可用 {gb:.1f} GB",
        "cleanup_dialog.btn_recycle": "移动到回收站",
        "cleanup_dialog.btn_permanent": "彻底永久清除（立即释放空间）",
        "cleanup_dialog.btn_cancel": "取消",
        "cleanup_dialog.note": (
            "移动到回收站不会释放系统盘空间，且受回收站配额与文件占用影响；\n"
            "若目的是腾出空间，建议选择「彻底永久清除」（不可恢复，需二次确认）。"
        ),

        # 步骤 04：清理进度
        "cleanup_progress.title": "清理进度",
        "cleanup_progress.subtitle": "旧目录清理期间实时显示文件进度、释放空间与锁定文件情况",
        "cleanup_progress.phase_idle": "待命 · 尚未开始清理",
        "cleanup_progress.phase_cleaning": "清理中",
        "cleanup_progress.ratio_idle": "尚未开始清理",
        "cleanup_progress.ratio_counting": "正在统计待处理文件……",
        "cleanup_progress.ratio_files": "{done} / {total} 个文件",
        "cleanup_progress.metric.deleted": "已处理文件",
        "cleanup_progress.metric.freed": "已释放空间",
        "cleanup_progress.metric.skipped": "跳过占用文件",
        "cleanup_progress.metric.total": "待处理总数",
        "cleanup_progress.current": "当前处理",
        "cleanup_progress.note_idle": "点击底部「清理旧目录」后会自动切换到此页；永久清除可立即释放系统盘空间。",
        "cleanup_progress.note_reset": (
            "点击底部「清理旧目录」后会自动切换到此页；无论移入回收站还是永久清除，"
            "此处都会实时显示文件进度、释放空间与锁定文件情况。"
        ),
        "cleanup_progress.phase.delete": "正在逐文件清除",
        "cleanup_progress.phase.dirs": "正在清理空目录",
        "cleanup_progress.phase.recycle": "正在移入回收站",
        "cleanup_progress.phase.done": "清理结束",
        "cleanup_progress.done_skipped": "清理已完成，有 {count} 个被锁定的文件残留；重启 Windows 后再运行一次清理即可。",
        "cleanup_progress.done_permanent": "清理已完成，旧目录已永久删除，系统盘空间已立即释放。",
        "cleanup_progress.done_recycle": "清理已完成，旧目录已移入回收站；需清空回收站后系统盘空间才会真正释放。",

        # 步骤 05：工具箱
        "tools.title": "工具箱",
        "tools.subtitle": "部分迁移、归档备份、搬回默认位置与环境自检",
        "tools.tab.partial": "部分迁移",
        "tools.tab.archive": "归档备份",
        "tools.tab.restore": "搬回默认",
        "tools.tab.junction": "Junction 兜底",
        "tools.tab.check": "自检与验证",
        "tools.tier.cache": "缓存 · 可重建",
        "tools.tier.redownload": "可重下",
        "tools.tier.stateful": "有状态",
        "tools.tier.core": "核心 · 禁止",
        "tools.tier.unknown": "未识别 · 保守",
        "tools.partial.title": "按顶层目录分级勾选",
        "tools.partial.subtitle": "仅迁移可重建或可重下的数据，核心凭据与数据库禁止勾选；每个目录使用独立 Junction",
        "tools.partial.btn_refresh": "刷新列表",
        "tools.partial.btn_active": "使用当前生效目录",
        "tools.partial.btn_cache": "全选缓存",
        "tools.partial.btn_recommended": "缓存+可重下（推荐）",
        "tools.partial.btn_none": "清空",
        "tools.partial.btn_run": "执行部分迁移",
        "tools.partial.btn_undo": "撤销部分迁移",
        "tools.partial.no_source": "源目录不可用，请先在「01 路径与模式」确认源目录。",
        "tools.archive.title": "归档备份为压缩包",
        "tools.archive.subtitle": "优先调用 7-Zip（LZMA2），未安装时回退到内置 Zip；校验完整性通过后才允许删除原备份",
        "tools.archive.path_label": "压缩包路径（留空则自动生成）",
        "tools.archive.browse": "浏览…",
        "tools.archive.delete_cb": "校验通过后删除原备份（默认移入回收站）",
        "tools.archive.permanent_cb": "永久删除原备份（不可恢复，需二次确认）",
        "tools.archive.btn_create": "创建归档",
        "tools.archive.note": (
            "安全限制：拒绝把压缩包放进被压缩目录内部，拒绝覆盖已有压缩包；"
            "删除原备份前会再次校验新目录关键项与环境变量。"
        ),
        "tools.archive.dialog_title": "选择压缩包保存位置",
        "tools.archive.ft_7z": "7-Zip 压缩包",
        "tools.archive.ft_zip": "Zip 压缩包",
        "tools.restore.title": "搬回默认位置（撤销迁移）",
        "tools.restore.subtitle": "把新盘数据搬回 %USERPROFILE%\\.workbuddy，采用同盘中转 + 原子改名，失败自动退回原状",
        "tools.restore.desc": (
            "该操作与「一键回滚」不同：\n\n"
            "· 一键回滚：还原迁移前的 .bak 备份目录；\n"
            "· 搬回默认位置：把当前生效的新目录数据完整搬回系统盘默认路径，\n"
            "  适用于环境变量模式已清理旧目录、或希望重新使用默认路径的场景。\n\n"
            "流程：复制到同卷中转目录 → 逐文件校验 → 撤环境变量与 Junction →\n"
            "原子改名到正式位置。任一步骤失败都会自动恢复原有配置，新盘副本保留不删。"
        ),
        "tools.restore.btn": "搬回默认位置",
        "tools.junction.title": "补齐 Junction 兜底",
        "tools.junction.subtitle": "让不读环境变量的组件通过旧路径透明写入新盘",
        "tools.junction.desc": (
            "适用情形\n\n"
            "环境变量模式迁移后，若旧路径 %USERPROFILE%\\.workbuddy 又出现\n"
            "logs、local-models、browser-runtime 等目录并持续写入，说明部分组件\n"
            "硬编码使用默认路径，完全不读 WORKBUDDY_CONFIG_DIR。此时不要直接清理\n"
            "旧目录，否则会丢失这些新数据且旧目录很快又被重建。\n\n"
            "执行流程\n\n"
            "1. 检查 WorkBuddy 已退出、当前生效目录关键项齐全；\n"
            "2. 把旧路径中新增内容合并回当前生效目录（不回退较新目标文件）；\n"
            "3. 逐文件校验合并结果；\n"
            "4. 旧路径改名 .bak-junction-* 保留，并建立指向新目录的 Junction；\n"
            "5. 任一步骤失败自动还原目录名，环境变量保持不变。"
        ),
        "tools.junction.btn": "补齐 Junction 兜底",
        "tools.check.title": "自检与验证",
        "tools.check.subtitle": "沙箱自检不触碰真实数据目录；链接验证检查环境变量、Junction 指向与写入探针",
        "tools.check.btn_verify": "验证链接与落盘",
        "tools.check.btn_selftest": "运行沙箱自检",
        "tools.check.trimmed": "... [已折叠前 {count} 行]\n",

        # 步骤 06：使用说明
        "guide.title": "使用说明",
        "guide.subtitle": "操作流程、模式区别与安全机制",
        "guide.text": """操作流程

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
""",

        # 主应用：状态、阶段、徽章与模式
        "app.browse_source_title": "选择源数据目录",
        "app.browse_target_title": "选择数据存放目录",
        "app.lock_probe_ok": "目录占用探测：{detail}",
        "app.lock_probe_skip": "目录占用探测：{detail}（不依赖改名，仅记录）",
        "app.scan_failed_log": "扫描失败：{err}",
        "app.scan_read_failed": "扫描读取失败：{err}",
        "app.preview_done_log": "预演完成，预检阻断项：{count}",
        "app.close_failed_status": "自动关闭 WorkBuddy 失败：{msg}",
        "app.close_failed_dialog": "无法自动关闭 WorkBuddy：{msg}\n请手动退出后重试。",
        "app.mode_env": "环境变量模式",
        "app.mode_full": "完整模式（含 Junction）",
        "app.migrate_hint": "源目录：{source}\n目标目录：{target}\n\n本次将执行：\n  · {items}",
        "app.migrate_no_switch": "注意：未选择环境变量写入，也未建立 Junction，WorkBuddy 不会切换到新目录。",
        "app.migrate_close_auto": "将自动关闭 WorkBuddy 主进程（当前对话会中断，未保存内容可能丢失）。",
        "app.migrate_close_manual": "未勾选自动关闭 WorkBuddy：请先手动退出，否则脚本预检会阻断。",
        "app.migrate_confirm": "即将执行{mode}。\n\n{hint}{close}\n确认继续？",
        "app.preflight_blocked_status": "预检发现 {count} 项阻断，已阻止迁移。",
        "app.preflight_blocked_dialog": "预检发现 {count} 项阻断，请先处理。详见执行日志。",
        "app.target_missing": "目标目录尚不存在：{target}",
        "app.info_target": "目标目录：{target}",
        "app.verify_critical_ok": "关键项齐全：{count} 项",
        "app.verify_critical_missing": "缺少关键项：{names}",
        "app.verify_env_ok": "环境变量指向目标",
        "app.verify_env_bad": "环境变量未指向目标：{name}",
        "app.verify_env_unset": "<未设置>",
        "app.verify_probe_ok": "目标可写探针通过",
        "app.verify_probe_bad": "目标可写探针失败",
        "app.verify_ok_status": "验证通过：数据、环境变量、链接与写入探针均正常。",
        "app.verify_ok_dialog": "验证通过：关键数据、环境变量、链接与写入探针均正常。",
        "app.verify_warn_status": "验证发现异常，请查看执行日志。",
        "app.verify_warn_dialog": "验证未完全通过，请查看执行日志明细。",
        "app.rollback_confirm": (
            "回滚将移除环境变量与 Junction、还原原目录名（备份仍保留）。\n"
            "将自动关闭 WorkBuddy 及其后台进程（当前对话会中断）。\n确认继续？"
        ),
        "app.partial_select_one": "请至少勾选一个顶层目录。",
        "app.partial_hint": (
            "即将对以下 {count} 个顶层目录执行部分迁移（逐目录复制、校验、"
            "改名 .bak 并建立 Junction）：\n{names}\n\n"
            "核心凭据与数据库已被脚本强制排除。\n"
            "将自动关闭 WorkBuddy（当前对话会中断）。确认继续？"
        ),
        "app.partial_rollback_confirm": (
            "撤销部分迁移将移除各子目录 Junction 并还原 .bak 目录名，"
            "新盘副本保留不动。\n将自动关闭 WorkBuddy（当前对话会中断）。确认继续？"
        ),
        "app.permanent_warning_title": "永久删除警告",
        "app.permanent_warning": (
            "校验通过后若选择删除原备份，将永久删除而不能恢复。\n"
            "如确定允许永久删除，请输入 YES（大写）："
        ),
        "app.archive_auto": "自动生成的 <源目录>.archive-<时间戳>.7z/.zip",
        "app.archive_desc_path": "压缩包路径：{path}\n",
        "app.archive_desc_delete": "校验通过后删除原备份（{mode}）\n",
        "app.archive_desc_keep": "仅创建压缩包，保留原备份\n",
        "app.archive_mode_permanent": "永久删除",
        "app.archive_mode_recycle": "移入回收站",
        "app.archive_confirm": (
            "即将把源目录归档为压缩包（7-Zip 优先，内置 Zip 回退）。\n\n"
            "{desc}将自动关闭 WorkBuddy（当前对话会中断）。确认继续？"
        ),
        "app.restore_no_env": "尚未检测到生效的 WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR，请先完成迁移再使用「搬回默认位置」。",
        "app.restore_confirm": (
            "将当前生效的数据目录\n  {active}\n搬回 %USERPROFILE%\\.workbuddy。\n"
            "采用同盘中转 + 原子改名，失败自动退回原状；新盘副本保留不删。\n"
            "将自动关闭 WorkBuddy（当前对话会中断）。确认继续？"
        ),
        "app.junction_no_env": "尚未检测到生效的 WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR，请先完成迁移再补齐 Junction。",
        "app.junction_confirm": (
            "将把旧路径 {source} 中新增的内容合并到当前生效目录\n  {active}\n"
            "然后把旧路径改为指向新目录的 NTFS Junction（原目录改名 .bak-junction-* 保留）。\n"
            "这样不读环境变量的组件会自动写入新盘。\n"
            "将自动关闭 WorkBuddy（当前对话会中断）。确认继续？"
        ),
        "app.cleanup_confirm": (
            "清理旧目录前会先做安全校验并列出扫描结果。\n"
            "将自动关闭 WorkBuddy 及其后台进程（当前对话会中断）。\n是否先执行扫描？"
        ),
        "app.cleanup_recycle_confirm": (
            "确认把旧目录移入回收站？\n\n"
            "· 可从回收站恢复，清空回收站后才会真正释放空间\n"
            "· 脚本会再次校验环境变量与新目录完整性\n\n确认继续？"
        ),
        "app.cleanup_permanent_title": "永久清除警告",
        "app.cleanup_permanent_warning": (
            "⚠️ 此操作非常危险，可能导致不可逆的数据丢失！\n\n"
            "即将彻底永久删除以下目录（不经过回收站，无法恢复）：\n"
            "{source}\n\n"
            "请确认新目录已稳定可用、且不再需要回滚。\n"
            "如确定继续，请输入 YES（大写）："
        ),
        "app.cleanup_cancel_log": "已取消永久清除。",
        "app.cleanup_cancel_status": "已取消永久清除。",
        "app.cleanup_cancel_phase": "已取消清理",
        "app.cleanup_cancelled": "已取消清理。",
        "app.cleanup_prepare_permanent": "准备永久清除",
        "app.cleanup_prepare_recycle": "准备移入回收站",
        "app.cleanup_wait_choice": "扫描完成，等待选择清理方式。",
        "app.done_ok": "操作成功完成。",
        "app.done_fail": "操作未成功（退出码 {rc}），请查看执行日志。",
        "app.done_fail_log": "失败，详见 %TEMP%\\workbuddy-migrate.log",
        "app.active_legacy_dialog": (
            "检测到旧目录在迁移后仍有新文件写入（日志、本地模型或浏览器运行时等）。\n"
            "这说明部分 WorkBuddy 组件不读环境变量，硬编码使用默认路径。\n\n"
            "此时直接清理旧目录会导致数据分裂，且很快又被重新写入。\n"
            "请先退出 WorkBuddy，再运行 scripts\\RUN-ENABLE-JUNCTION.cmd（或点击「05 工具箱 →\n"
            "Junction 兜底 → 补齐 Junction 兜底」）建立目录联接，确认稳定后再执行清理。"
        ),
        "app.task.migrate": "正在迁移数据……",
        "app.task.rollback": "正在回滚……",
        "app.task.partial": "正在执行部分迁移……",
        "app.task.partial_rollback": "正在撤销部分迁移……",
        "app.task.archive": "正在创建归档并校验……",
        "app.task.restore": "正在搬回默认位置……",
        "app.task.junction": "正在补齐 Junction 兜底……",
        "app.task.verify_links": "正在验证链接与落盘……",
        "app.task.selftest": "正在运行沙箱自检……",
        "app.task.cleanup_scan": "正在扫描可清理的旧目录……",
        "app.task.cleanup_recycle": "正在移入回收站……",
        "app.task.cleanup_permanent": "正在永久清除旧目录……",
        "app.phase.scan": "扫描源目录体积分布",
        "app.phase.preview_done": "预演完成，等待确认",
        "app.phase.preflight": "预检中 · 检查进程与路径",
        "app.phase.copy": "复制数据中 · robocopy",
        "app.phase.copy_done": "数据复制完成",
        "app.phase.verify": "严格逐文件校验中",
        "app.phase.switch": "切换读取指向",
        "app.phase.probe": "验证目标可写",
        "app.phase.env": "写入环境变量并广播",
        "app.phase.done": "全部完成",
        "app.phase.cleanup_pct": "清理中 · {value:.1f}%",
        "app.phase.cleanup": "清理中……",
        "app.phase.tool": "工具执行中 · {phase}{name}",
        "app.phase.tool_default": "处理中",
        "app.status.scanning": "只读扫描中……",
        "app.status.scan_failed": "扫描失败",
        "app.status.idle": "待命",
        "app.status.active_legacy": "旧目录仍有组件写入，已阻断清理。",
        "app.status.running": "运行中",
        "app.status.completed": "已完成",
        "app.status.failed": "失败",
        "app.badge.previewed": "已预演",
        "app.badge.scan_incomplete": "扫描不完整",
        "app.badge.preflight_blocked": "预检阻断",
        "app.badge.verified": "验证通过",
        "app.badge.verify_warning": "验证异常",
        "app.badge.need_junction": "需补齐 Junction",
    },
    "en": {
        # General
        "app.title": "WorkBuddy Data Directory Migrator",
        "app.raw": "{text}",
        "lang.zh_short": "中文",
        "lang.en_short": "EN",
        "lang.busy_hint": "A task is running. Please wait until it finishes before switching languages.",
        "common.yes": "YES",

        # About & Credits
        "about.title": "About & Credits",
        "about.content": (
            "WorkBuddy Data Directory Migrator  v{version}\n\n"
            "How it works: Copies %USERPROFILE%\\.workbuddy in full to the target drive,\n"
            "then switches the read location via user-level environment variables\n"
            "WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR;\n"
            "Full mode additionally creates an NTFS directory junction as a compatibility fallback.\n"
            "Original data is never deleted during migration, and rollback is always available.\n\n"
            "Credits:\n"
            "· qzrsa/workbuddy-data-mover — inspiration for preflight checks and safeguards\n"
            "· simonking-ws/workbuddy-migrator — inspiration for lock probing and probe design\n"
            "· Hy4flash · WorkBuddy Platform — design and implementation of this tool\n\n"
            "Thanks also to everyone who tested and gave feedback along the way\n\n"
            "License: MIT License"
        ),

        # Sidebar
        "sidebar.subtitle": "Data Directory Migration",
        "sidebar.nav.setup": "01  Paths & Mode",
        "sidebar.nav.preview": "02  Preview & Forecast",
        "sidebar.nav.console": "03  Execution & Logs",
        "sidebar.nav.cleanup_progress": "04  Cleanup Progress",
        "sidebar.nav.tools": "05  Toolbox",
        "sidebar.nav.guide": "06  User Guide",
        "sidebar.group.flow": "Migration Workflow",
        "sidebar.group.extra": "Extras & Help",
        "sidebar.disk_title": "Disk Status",
        "sidebar.disk_system": "System Drive",
        "sidebar.disk_target": "Target Drive",
        "sidebar.disk_unavailable": "Drive unavailable",
        "sidebar.disk_caption": "{drive} {free:.1f} / {total:.1f} GB free",
        "sidebar.status_prefix": "Status: {text}",
        "sidebar.status_initial": "Not checked",
        "sidebar.about": "About & Credits",
        "sidebar.language": "Language",

        # Footer
        "footer.phase_idle": "Ready · You can run a preview scan first",
        "footer.options_hint": "Select migration tasks in '01 Paths & Mode'",
        "footer.btn.start": "Start Migration",
        "footer.btn.preview": "Preview Scan",
        "footer.btn.verify": "Verify Landing",
        "footer.btn.rollback": "Rollback",
        "footer.btn.cleanup": "Clean Up Old Folder",
        "footer.status_ready": "Ready",

        # Environment, processes, disks & preflight
        "core.not_running": "WorkBuddy is not running",
        "core.core_remain": "Main process(es) still running: {names}",
        "core.helper_still": "Closed WorkBuddy main process; helper process(es) {names} are still held by the browser, and files locked by them will be skipped during cleanup",
        "core.closed_all": "Closed WorkBuddy and helper processes",
        "core.preflight.proc_ok": "WorkBuddy processes have exited",
        "core.preflight.proc_bad": "Processes still running: {names}",
        "core.preflight.src_ok": "Source exists and is a real directory",
        "core.preflight.src_bad": "Source is missing or already a link/junction",
        "core.preflight.path_ok": "Target path is valid and does not contain the source",
        "core.preflight.path_bad": "Target is empty, overlaps the source, or is an unsupported UNC path",
        "core.preflight.file_ok": "Target is not a conflicting file",
        "core.preflight.file_bad": "A file already exists at the target path; choose another target",
        "core.preflight.space_ok": "Target drive has {free:.1f} GB free (≥ {need:.1f} GB required)",
        "core.preflight.space_bad": "Target drive unavailable or less than {need:.1f} GB free",
        "core.preflight.env_ok": "No conflicting environment variables",
        "core.preflight.env_bad": "Environment variables point to third-party folders: {conflicts}",
        "core.lock.residue": "Leftover probe directory already exists; please delete it manually: {path}",
        "core.lock.locked": "Directory is locked or permission denied: {err}",
        "core.lock.free": "Directory is not locked and can be safely renamed",
        "core.lock.restore_failed": "Failed to restore the directory name: {err}",

        # Scan result descriptions
        "scanner.desc.workspace": "Sessions and workspace data",
        "scanner.desc.binaries": "Bundled toolchain and runtimes",
        "scanner.desc.vendor": "Bundled dependency libraries",
        "scanner.desc.app": "App resources and frontend",
        "scanner.desc.logs": "Runtime logs",
        "scanner.desc.plugins": "Plugins and extensions",
        "scanner.desc.projects": "Project data",
        "scanner.desc.blobs": "Binary object cache",
        "scanner.desc.cache": "General cache",
        "scanner.desc.traces": "Call traces",
        "scanner.desc.sessions": "Session records",
        "scanner.desc.memory": "Memory and identity data",
        "scanner.desc.auth": "Login state and credentials",
        "scanner.desc.skills": "Skills data",
        "scanner.desc.security": "Security configuration",
        "scanner.desc.clipboard-images": "Clipboard images",
        "scanner.desc.artifact-index": "Artifact index",
        "scanner.desc.changes-detail": "Change details",
        "scanner.desc.changes-index": "Change index",
        "scanner.desc.file-history": "File edit history",
        "scanner.desc.file-tree-manifests": "File tree index",
        "scanner.desc.native-runtimes": "Native runtimes",
        "scanner.desc.ima-file-viewer": "Built-in file viewer",
        "scanner.desc.connectors-marketplace": "Connector marketplace cache",
        "scanner.desc.audit-log": "Audit log",
        "scanner.desc.other": "Other data",
        "scanner.read_failed": "Cannot read source directory {path}: {err}",
        "scanner.forecast.total": "Total {size} / {files} files · Estimated write {size}",
        "scanner.forecast.remain": " · Estimated {remain:.1f} GB free on target after migration",
        "scanner.forecast.low_space": "(Not enough space; choose another target drive)",
        "scanner.forecast.errors": " · Warning: {count} entries could not be read; migration blocked",

        # Step 01: Paths & Mode
        "setup.title": "Paths & Mode",
        "setup.subtitle": "Confirm where data moves from and to, choose a switch mode, and select the tasks to run",
        "setup.card.dirs": "Directory Settings",
        "setup.src": "Source",
        "setup.target": "Target",
        "setup.browse": "Browse…",
        "setup.note": "Migration only copies, never deletes; the original folder stays intact and can be rolled back anytime",
        "setup.card.mode": "Switch Mode",
        "setup.mode.env_title": "Environment Variable Mode",
        "setup.mode.env_tag": "Recommended · Keeps original folder name",
        "setup.mode.env_desc": "Copies data and sets WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR without renaming the original folder; if components recreate the old path, add a Junction afterwards",
        "setup.mode.full_title": "Full Mode",
        "setup.mode.full_tag": "Thorough · Includes Junction fallback",
        "setup.mode.full_desc": "Also renames the original folder to .bak and creates a directory junction at the old path for components that ignore environment variables",
        "setup.card.options": "Migration Tasks",
        "setup.options_subtitle": "Choose which changes to apply; 'Copy data' is required and 'Create Junction fallback' is off by default",
        "setup.opt.copy_title": "Copy data to target directory",
        "setup.opt.copy_desc": "Core migration step, always required",
        "setup.opt.env_title": "Write WORKBUDDY_CONFIG_DIR (registry)",
        "setup.opt.env_desc": "Primary environment variable used by WorkBuddy to locate global data",
        "setup.opt.codebuddy_env_title": "Write CODEBUDDY_CONFIG_DIR (registry)",
        "setup.opt.codebuddy_env_desc": "Compatibility variable, kept in sync with the primary one",
        "setup.opt.junction_title": "Create Junction fallback",
        "setup.opt.junction_desc": "Supports components hardcoded to the old path; can be added later if locked",
        "setup.opt.strict_verify_title": "Strict file-by-file verification",
        "setup.opt.strict_verify_desc": "Compares paths, sizes and timestamps to prevent silent omissions",
        "setup.opt.lock_probe_title": "Directory lock probe before copy",
        "setup.opt.lock_probe_desc": "Detects directory locks caused by Explorer or antivirus in advance",
        "setup.opt.broadcast_title": "Broadcast environment variable change",
        "setup.opt.broadcast_desc": "Notifies running programs to refresh environment variables",
        "setup.opt.close_app_title": "Automatically close WorkBuddy main process",
        "setup.opt.close_app_desc": "Prevents concurrent SQLite WAL writes; the current conversation will be interrupted",

        # Step 02: Preview & Forecast
        "preview.title": "Preview & Forecast",
        "preview.subtitle": "Read-only scan of the source to estimate write size and remaining space; no files are modified",
        "preview.btn.scan": "Run Preview Scan (F5)",
        "preview.btn.export": "Export List (CSV)",
        "preview.hint_idle": "Not scanned yet",
        "preview.hint_scanning": "Scanning…",
        "preview.hint_failed": "Scan failed",
        "preview.hint_done": "Preview complete · {count} top-level folders",
        "preview.summary_idle": "Click 'Run Preview Scan' to see size distribution and migration forecast",
        "preview.summary_scanning": "Read-only scan in progress, measuring folder sizes and file counts…",
        "preview.summary_failed": "Scan failed. Please check read permissions on the source directory.",
        "preview.head.name": "Source Folder (relative)",
        "preview.head.desc": "Contents",
        "preview.head.size": "Size",
        "preview.head.files": "Files",
        "preview.head.share": "Share",
        "preview.head.dest": "Target Relative Path",
        "preview.root_row_name": "(Root-level files)",
        "preview.root_row_desc": "Top-level files such as settings and databases",
        "preview.export_title": "Export List",
        "preview.export_dialog_title": "Export Migration List",
        "preview.export_filetype": "CSV files",
        "preview.export_first": "Please run a preview scan first.",
        "preview.export_ok": "List exported: {path}",
        "preview.export_fail": "Export failed: {err}",

        # Step 03: Execution & Logs
        "console.title": "Execution & Logs",
        "console.subtitle": "Preflight results, script output and stage progress appear here in real time",
        "console.trimmed": "... [{count} earlier log lines collapsed]\n",

        # Cleanup method dialog
        "cleanup_dialog.title": "Choose Cleanup Method",
        "cleanup_dialog.label": "Old folder to be cleaned up:",
        "cleanup_dialog.free": "Source drive currently has {gb:.1f} GB free",
        "cleanup_dialog.btn_recycle": "Move to Recycle Bin",
        "cleanup_dialog.btn_permanent": "Permanently Delete (Free Space Immediately)",
        "cleanup_dialog.btn_cancel": "Cancel",
        "cleanup_dialog.note": (
            "Moving to the Recycle Bin does not free space on the system drive and is subject to "
            "recycle bin quota and file locks;\n"
            "if your goal is to free up space, choose 'Permanently Delete' (irreversible, "
            "requires a second confirmation)."
        ),

        # Step 04: Cleanup Progress
        "cleanup_progress.title": "Cleanup Progress",
        "cleanup_progress.subtitle": "Shows live file progress, freed space and locked files during cleanup",
        "cleanup_progress.phase_idle": "Ready · Cleanup has not started",
        "cleanup_progress.phase_cleaning": "Cleaning up",
        "cleanup_progress.ratio_idle": "Cleanup has not started",
        "cleanup_progress.ratio_counting": "Counting files to process…",
        "cleanup_progress.ratio_files": "{done} / {total} files",
        "cleanup_progress.metric.deleted": "Files Processed",
        "cleanup_progress.metric.freed": "Space Freed",
        "cleanup_progress.metric.skipped": "Locked Files Skipped",
        "cleanup_progress.metric.total": "Total Files",
        "cleanup_progress.current": "Current Item",
        "cleanup_progress.note_idle": "Click 'Clean Up Old Folder' at the bottom to switch here automatically; permanent deletion frees system drive space immediately.",
        "cleanup_progress.note_reset": (
            "Click 'Clean Up Old Folder' at the bottom to switch here automatically; whether moving "
            "to the Recycle Bin or deleting permanently, file progress, freed space and locked files "
            "are shown live here."
        ),
        "cleanup_progress.phase.delete": "Deleting files one by one",
        "cleanup_progress.phase.dirs": "Removing empty directories",
        "cleanup_progress.phase.recycle": "Moving to the Recycle Bin",
        "cleanup_progress.phase.done": "Cleanup finished",
        "cleanup_progress.done_skipped": "Cleanup complete; {count} locked files remain. Restart Windows and run cleanup again to remove them.",
        "cleanup_progress.done_permanent": "Cleanup complete; the old folder was permanently deleted and system drive space has been freed.",
        "cleanup_progress.done_recycle": "Cleanup complete; the old folder was moved to the Recycle Bin. Empty the Recycle Bin to actually free system drive space.",

        # Step 05: Toolbox
        "tools.title": "Toolbox",
        "tools.subtitle": "Partial migration, archive backup, restore default location and self-checks",
        "tools.tab.partial": "Partial Migration",
        "tools.tab.archive": "Archive Backup",
        "tools.tab.restore": "Restore Default",
        "tools.tab.junction": "Junction Fallback",
        "tools.tab.check": "Self-Check & Verify",
        "tools.tier.cache": "Cache · Rebuildable",
        "tools.tier.redownload": "Redownloadable",
        "tools.tier.stateful": "Stateful",
        "tools.tier.core": "Core · Blocked",
        "tools.tier.unknown": "Unknown · Conservative",
        "tools.partial.title": "Select Top-Level Folders by Tier",
        "tools.partial.subtitle": "Migrate only rebuildable or redownloadable data; core credentials and databases are blocked; each folder gets its own junction",
        "tools.partial.btn_refresh": "Refresh List",
        "tools.partial.btn_active": "Use Active Folder",
        "tools.partial.btn_cache": "Select All Cache",
        "tools.partial.btn_recommended": "Cache + Redownloadable (Recommended)",
        "tools.partial.btn_none": "Clear",
        "tools.partial.btn_run": "Run Partial Migration",
        "tools.partial.btn_undo": "Undo Partial Migration",
        "tools.partial.no_source": "Source folder is unavailable; please confirm it in '01 Paths & Mode' first.",
        "tools.archive.title": "Archive Backup as Compressed File",
        "tools.archive.subtitle": "Uses 7-Zip (LZMA2) when available, falling back to built-in Zip; original backup can only be deleted after integrity verification",
        "tools.archive.path_label": "Archive path (leave blank to generate automatically)",
        "tools.archive.browse": "Browse…",
        "tools.archive.delete_cb": "Delete original backup after verification (moves to Recycle Bin by default)",
        "tools.archive.permanent_cb": "Permanently delete original backup (irreversible, requires a second confirmation)",
        "tools.archive.btn_create": "Create Archive",
        "tools.archive.note": (
            "Safety limits: refuses to place the archive inside the folder being archived or "
            "overwrite an existing archive; re-verifies key items and environment variables in the "
            "new folder before deleting the original backup."
        ),
        "tools.archive.dialog_title": "Choose Archive Location",
        "tools.archive.ft_7z": "7-Zip archive",
        "tools.archive.ft_zip": "Zip archive",
        "tools.restore.title": "Move Back to Default Location (Undo Migration)",
        "tools.restore.subtitle": "Moves data from the new drive back to %USERPROFILE%\\.workbuddy using a same-drive staging folder and atomic rename, automatically reverting on failure",
        "tools.restore.desc": (
            "This is different from 'Rollback':\n\n"
            "· Rollback: restores the pre-migration .bak backup folder;\n"
            "· Move back to default: moves all data from the currently active new folder back to "
            "the default path on the system drive,\n"
            "  useful if the old folder was already cleaned up in Environment Variable Mode or "
            "you want to use the default path again.\n\n"
            "Flow: copy to a staging folder on the same volume → file-by-file verification → "
            "remove environment variables and Junction →\n"
            "atomic rename into place. Any failure automatically restores the previous "
            "configuration; the copy on the new drive is kept."
        ),
        "tools.restore.btn": "Move Back to Default",
        "tools.junction.title": "Add Junction Fallback",
        "tools.junction.subtitle": "Lets components that ignore environment variables write transparently to the new drive via the old path",
        "tools.junction.desc": (
            "When to use\n\n"
            "After migrating in Environment Variable Mode, if folders such as logs, local-models or "
            "browser-runtime reappear at %USERPROFILE%\\.workbuddy\n"
            "and keep receiving writes, some components hardcode the default path and completely "
            "ignore WORKBUDDY_CONFIG_DIR. Do not clean up the old\n"
            "folder directly, or you will lose that new data and the folder will soon be recreated.\n\n"
            "Steps\n\n"
            "1. Check that WorkBuddy has exited and all key items exist in the active folder;\n"
            "2. Merge new content from the old path into the active folder (never overwriting newer "
            "target files);\n"
            "3. Verify the merged result file by file;\n"
            "4. Rename the old path to .bak-junction-* as a backup and create a Junction pointing "
            "to the new folder;\n"
            "5. Any failure automatically restores the folder name and leaves environment "
            "variables unchanged."
        ),
        "tools.junction.btn": "Add Junction Fallback",
        "tools.check.title": "Self-Check & Verify",
        "tools.check.subtitle": "Sandbox self-check does not touch real data; link verification checks environment variables, junction targets and a write probe",
        "tools.check.btn_verify": "Verify Links & Landing",
        "tools.check.btn_selftest": "Run Sandbox Self-Check",
        "tools.check.trimmed": "... [{count} earlier lines collapsed]\n",

        # Step 06: User Guide
        "guide.title": "User Guide",
        "guide.subtitle": "Workflow, mode differences and safety mechanisms",
        "guide.text": """Workflow

1. In 'Paths & Mode', confirm the source and target folders (both can be typed or picked by browsing),
   then choose a switch mode. The recommended Environment Variable Mode suits most users.
2. In 'Preview & Forecast', run a read-only scan to check folder sizes, estimated write size and
   remaining space after migration.
3. Click 'Start Migration' and confirm: the tool automatically closes the WorkBuddy main process,
   waits for it to exit, then runs preflight and migration. The current conversation will be
   interrupted, so save unsaved work first. Browser extension helper processes may be relaunched
   by the browser; they do not block the flow, and only files they lock are skipped.
4. Watch stage progress and output in 'Execution & Logs', then click 'Verify Landing' when done.
5. Restart Windows or Explorer, then open WorkBuddy to check history, skills and plugins.
6. After a few days of stable use, click 'Clean Up Old Folder' at the bottom to free space on the
   source drive. The tool scans first, then lets you choose 'Move to Recycle Bin' or
   'Permanently Delete'; permanent deletion shows an irreversible warning and requires typing
   YES to confirm. During cleanup the view switches automatically to '04 Cleanup Progress',
   showing processed files, freed space and the current path in real time.
   Note: Moving to the Recycle Bin does not free space on the system drive and is subject to
   recycle bin quota and file locks; to free system drive space, choose 'Permanently Delete'.

Differences between the two modes

· Environment Variable Mode: copies data + sets WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR;
  the original folder stays untouched and is not renamed, so it is unaffected by directory locks
  from Explorer, antivirus or indexing services.
· Full Mode: additionally renames the original folder to .bak and creates an NTFS directory
  junction (Junction) at the old path, so components that ignore environment variables are
  transparently redirected to the new location when accessing the old path.
· Both modes copy data and set environment variables; neither deletes the original data.
· Important: Environment Variable Mode cannot cover components that hardcode
  %USERPROFILE%\\.workbuddy. If the old path reappears and keeps receiving writes after migration
  (commonly logs, local-models, browser-runtime), a Junction fallback is needed; go to
  '05 Toolbox → Junction Fallback' and click 'Add Junction Fallback' instead of cleaning up the
  old folder directly.

Migration Tasks (01 Paths & Mode)

· Use the 'Migration Tasks' checklist to choose the changes to apply: write user-level registry
  environment variables (WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR), create a Junction
  fallback, strict file-by-file verification, directory lock probe before copy, broadcast
  environment variable changes, and automatically close the WorkBuddy main process.
· Registry environment variables, strict verification, lock probe, broadcast and auto-close are
  selected by default; 'Create Junction fallback' is off by default and is automatically checked
  and locked in Full Mode. The confirmation dialog lists every action to be performed.
· If both environment variable writes are unchecked and no Junction is created, WorkBuddy will
  not switch to the new folder; the confirmation dialog clearly warns about this.

Toolbox (05 Toolbox)

· Partial Migration: select top-level folders by tier (cache / redownloadable / stateful / core
  blocked), copying, verifying, renaming to .bak and creating an individual Junction per folder;
  supports one-click undo. If the current source is still the old path, click 'Use Active Folder'
  to switch quickly.
· Archive Backup: compresses the folder to 7z (preferred) or Zip (built-in fallback), then
  verifies integrity; deleting the original backup is allowed only after verification. Archives
  inside the source folder or overwriting existing files are refused.
· Move Back to Default: same-drive staging + file-by-file verification + atomic rename,
  reverting automatically on failure; useful when the old folder was already cleaned up in
  Environment Variable Mode and you want the data back at the default path.
· Self-Check & Verify: 'Verify Links & Landing' checks environment variables, junction targets,
  key items and a write probe; 'Run Sandbox Self-Check' runs 93 assertions in 10 groups in the
  system temp directory without touching real data.

Safety mechanisms

· Entry preflight: process usage, SQLite WAL locks, overlapping paths, network drives,
  conflicting file at target, environment variable conflicts, target free space calculated from
  actual data size (data size + 64 MB), and directory lock probe.
· Source snapshot before writes: uses safe long-path enumeration and skips reparse points; any
  read failure blocks the migration immediately to prevent silent omissions.
· Strict file-by-file verification: compares relative paths, file sizes and modification times,
  and checks directory sets; uses /XO merge semantics so newer target files are never rolled back
  (can be skipped with -FastVerify).
· Write probe and environment variable broadcast: verifies the target is writable after switching
  and notifies running programs to refresh environment variables.
· Automatic rollback on failure: if creating a Junction fails in Full Mode, the tool tries to
  restore the .bak folder name; if rollback is blocked it reports the error honestly and keeps a
  state record instead of falsely claiming 'Rolled back'.
· Always reversible: one-click undo of environment variables and Junctions while keeping the data
  at the new location.

Troubleshooting

· If a directory is reported as locked, fully exit WorkBuddy or switch to Environment Variable Mode.
· If 'Clean Up Old Folder' reports active writes to the old folder, add the Junction fallback
  first and clean up the backup only after confirming stability.
· Detailed logs are at %TEMP%\\workbuddy-migrate.log.
""",

        # Main app: statuses, phases, badges, dialogs
        "app.browse_source_title": "Select Source Data Folder",
        "app.browse_target_title": "Select Target Data Folder",
        "app.lock_probe_ok": "Directory lock probe: {detail}",
        "app.lock_probe_skip": "Directory lock probe: {detail} (rename not required, recorded only)",
        "app.scan_failed_log": "Scan failed: {err}",
        "app.scan_read_failed": "Failed to read during scan: {err}",
        "app.preview_done_log": "Preview complete; preflight blockers: {count}",
        "app.close_failed_status": "Failed to close WorkBuddy automatically: {msg}",
        "app.close_failed_dialog": "Could not close WorkBuddy automatically: {msg}\nPlease exit manually and try again.",
        "app.mode_env": "Environment Variable Mode",
        "app.mode_full": "Full Mode (with Junction)",
        "app.migrate_hint": "Source: {source}\nTarget: {target}\n\nTasks to run:\n  · {items}",
        "app.migrate_no_switch": "Note: No environment variable write and no Junction selected, so WorkBuddy will not switch to the new folder.",
        "app.migrate_close_auto": "The WorkBuddy main process will be closed automatically (the current conversation will be interrupted; unsaved content may be lost).",
        "app.migrate_close_manual": "Automatic closing of WorkBuddy is off: please exit manually first, otherwise script preflight will block.",
        "app.migrate_confirm": "About to run {mode}.\n\n{hint}{close}\nContinue?",
        "app.preflight_blocked_status": "Preflight found {count} blocker(s); migration has been stopped.",
        "app.preflight_blocked_dialog": "Preflight found {count} blocker(s). Please resolve them first; see the execution log for details.",
        "app.target_missing": "Target directory does not exist yet: {target}",
        "app.info_target": "Target directory: {target}",
        "app.verify_critical_ok": "All key items present: {count}",
        "app.verify_critical_missing": "Missing key items: {names}",
        "app.verify_env_ok": "Environment variable points to the target",
        "app.verify_env_bad": "Environment variable does not point to the target: {name}",
        "app.verify_env_unset": "<not set>",
        "app.verify_probe_ok": "Target write probe passed",
        "app.verify_probe_bad": "Target write probe failed",
        "app.verify_ok_status": "Verification passed: data, environment variables, links and write probe are all healthy.",
        "app.verify_ok_dialog": "Verification passed: key data, environment variables, links and write probe are all healthy.",
        "app.verify_warn_status": "Verification found issues; see the execution log.",
        "app.verify_warn_dialog": "Verification did not fully pass; see the execution log for details.",
        "app.rollback_confirm": (
            "Rollback removes the environment variables and Junction and restores the original "
            "folder name (the backup is kept).\n"
            "WorkBuddy and its background processes will be closed automatically (the current "
            "conversation will be interrupted).\nContinue?"
        ),
        "app.partial_select_one": "Please select at least one top-level folder.",
        "app.partial_hint": (
            "About to run partial migration on {count} top-level folder(s) (copy, verify, "
            "rename to .bak and create a Junction per folder):\n{names}\n\n"
            "Core credentials and databases are forcibly excluded by the script.\n"
            "WorkBuddy will be closed automatically (the current conversation will be interrupted). "
            "Continue?"
        ),
        "app.partial_rollback_confirm": (
            "Undoing partial migration removes the per-folder Junctions and restores the .bak "
            "folder names; copies on the new drive are kept.\n"
            "WorkBuddy will be closed automatically (the current conversation will be interrupted). "
            "Continue?"
        ),
        "app.permanent_warning_title": "Permanent Deletion Warning",
        "app.permanent_warning": (
            "If you choose to delete the original backup after verification, it will be "
            "permanently deleted and cannot be recovered.\n"
            "To allow permanent deletion, type YES (uppercase):"
        ),
        "app.archive_auto": "Auto-generated <source>.archive-<timestamp>.7z/.zip",
        "app.archive_desc_path": "Archive path: {path}\n",
        "app.archive_desc_delete": "Delete original backup after verification ({mode})\n",
        "app.archive_desc_keep": "Only create the archive; keep the original backup\n",
        "app.archive_mode_permanent": "permanent deletion",
        "app.archive_mode_recycle": "move to Recycle Bin",
        "app.archive_confirm": (
            "About to archive the source folder (7-Zip preferred, built-in Zip fallback).\n\n"
            "{desc}WorkBuddy will be closed automatically (the current conversation will be "
            "interrupted). Continue?"
        ),
        "app.restore_no_env": "No active WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR detected. Complete migration first before using 'Move Back to Default'.",
        "app.restore_confirm": (
            "Move the currently active data folder\n  {active}\nback to "
            "%USERPROFILE%\\.workbuddy.\n"
            "Uses same-drive staging + atomic rename, reverting automatically on failure; the "
            "copy on the new drive is kept.\n"
            "WorkBuddy will be closed automatically (the current conversation will be interrupted). "
            "Continue?"
        ),
        "app.junction_no_env": "No active WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR detected. Complete migration first before adding the Junction.",
        "app.junction_confirm": (
            "Merge new content from the old path {source} into the currently active folder\n  "
            "{active}\nthen turn the old path into an NTFS Junction pointing to the new folder "
            "(the old folder is renamed .bak-junction-* and kept).\n"
            "Components that ignore environment variables will then write to the new drive "
            "automatically.\n"
            "WorkBuddy will be closed automatically (the current conversation will be interrupted). "
            "Continue?"
        ),
        "app.cleanup_confirm": (
            "A safety check and scan will be performed before cleanup.\n"
            "WorkBuddy and its background processes will be closed automatically (the current "
            "conversation will be interrupted).\nRun the scan first?"
        ),
        "app.cleanup_recycle_confirm": (
            "Move the old folder to the Recycle Bin?\n\n"
            "· It can be restored from the Recycle Bin; space is freed only after emptying it\n"
            "· The script will re-verify environment variables and the integrity of the new folder\n\n"
            "Continue?"
        ),
        "app.cleanup_permanent_title": "Permanent Wipe Warning",
        "app.cleanup_permanent_warning": (
            "⚠️ This operation is extremely dangerous and may cause irreversible data loss!\n\n"
            "The following folder will be permanently deleted (bypassing the Recycle Bin, "
            "unrecoverable):\n{source}\n\n"
            "Make sure the new folder is stable and working, and that rollback is no longer needed.\n"
            "To confirm, type YES (uppercase):"
        ),
        "app.cleanup_cancel_log": "Permanent wipe cancelled.",
        "app.cleanup_cancel_status": "Permanent wipe cancelled.",
        "app.cleanup_cancel_phase": "Cleanup cancelled",
        "app.cleanup_cancelled": "Cleanup cancelled.",
        "app.cleanup_prepare_permanent": "Preparing permanent deletion",
        "app.cleanup_prepare_recycle": "Preparing to move to Recycle Bin",
        "app.cleanup_wait_choice": "Scan complete; waiting for cleanup method selection.",
        "app.done_ok": "Operation completed successfully.",
        "app.done_fail": "Operation failed (exit code {rc}); see the execution log for details.",
        "app.done_fail_log": "Failed; see %TEMP%\\workbuddy-migrate.log for details",
        "app.active_legacy_dialog": (
            "New files are still being written to the old folder after migration (logs, local "
            "models, browser runtime, etc.).\n"
            "This means some WorkBuddy components ignore environment variables and hardcode the "
            "default path.\n\n"
            "Cleaning up the old folder now would split your data and the folder would soon be "
            "recreated.\n"
            "Please exit WorkBuddy, then run scripts\\RUN-ENABLE-JUNCTION.cmd (or click "
            "'05 Toolbox →\nJunction Fallback → Add Junction Fallback') to create a directory "
            "junction, confirm stability, and then run cleanup again."
        ),
        "app.task.migrate": "Migrating data…",
        "app.task.rollback": "Rolling back…",
        "app.task.partial": "Running partial migration…",
        "app.task.partial_rollback": "Undoing partial migration…",
        "app.task.archive": "Creating archive and verifying…",
        "app.task.restore": "Moving back to default location…",
        "app.task.junction": "Adding Junction fallback…",
        "app.task.verify_links": "Verifying links and landing…",
        "app.task.selftest": "Running sandbox self-check…",
        "app.task.cleanup_scan": "Scanning for old folders to clean up…",
        "app.task.cleanup_recycle": "Moving to the Recycle Bin…",
        "app.task.cleanup_permanent": "Permanently deleting the old folder…",
        "app.phase.scan": "Scanning source folder size distribution",
        "app.phase.preview_done": "Preview complete, awaiting confirmation",
        "app.phase.preflight": "Preflight · Checking processes and paths",
        "app.phase.copy": "Copying data · robocopy",
        "app.phase.copy_done": "Data copy complete",
        "app.phase.verify": "Strict file-by-file verification",
        "app.phase.switch": "Switching read location",
        "app.phase.probe": "Verifying target writability",
        "app.phase.env": "Writing environment variables and broadcasting",
        "app.phase.done": "All done",
        "app.phase.cleanup_pct": "Cleaning up · {value:.1f}%",
        "app.phase.cleanup": "Cleaning up…",
        "app.phase.tool": "Tool running · {phase}{name}",
        "app.phase.tool_default": "Processing",
        "app.status.scanning": "Read-only scanning…",
        "app.status.scan_failed": "Scan failed",
        "app.status.idle": "Ready",
        "app.status.active_legacy": "Components are still writing to the old folder; cleanup has been blocked.",
        "app.status.running": "Running",
        "app.status.completed": "Completed",
        "app.status.failed": "Failed",
        "app.badge.previewed": "Previewed",
        "app.badge.scan_incomplete": "Incomplete scan",
        "app.badge.preflight_blocked": "Preflight blocked",
        "app.badge.verified": "Verified",
        "app.badge.verify_warning": "Verify warning",
        "app.badge.need_junction": "Junction required",
    },
}
