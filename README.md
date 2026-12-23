# WorkBuddy 数据目录迁移工具

将 WorkBuddy 的全局用户数据目录（配置、会话记录、登录态、插件、缓存等）从系统盘安全迁移至其他盘，以释放系统盘空间。工具提供图形界面与命令行两种入口，迁移过程中不删除原始数据，并支持完整回滚。

> **English summary**: A safe, rollback-able Windows utility that relocates WorkBuddy's user-data directory off the system drive by setting `WORKBUDDY_CONFIG_DIR` / `CODEBUDDY_CONFIG_DIR`, with an optional NTFS junction fallback. The GUI is built with Python's standard library (`tkinter`) in a modular, object-oriented architecture; the core migration engine is implemented in PowerShell. No source data is deleted during migration.

## 1. 背景与原理

WorkBuddy 默认将全局用户数据存放在 `%USERPROFILE%\.workbuddy`（通常位于系统盘）。随着会话记录、日志、缓存、内置运行时与插件不断累积，该目录会持续增长。

需要明确的是：应用设置界面中的「缓存目录」仅控制**项目工作区**的位置，并不改变全局用户数据目录。全局目录的位置由启动时的环境变量按以下优先级决定：

```
WORKBUDDY_CONFIG_DIR  ->  CODEBUDDY_CONFIG_DIR  ->  %USERPROFILE%\.workbuddy
```

本工具通过「完整复制 → 校验 → 设置环境变量（可选建立目录联接）」完成迁移，原始数据始终保留，可随时撤销。

## 2. 环境要求

| 入口 | 运行环境 |
|---|---|
| 图形界面 | Windows 10/11、Python 3.7+（需包含 `tkinter` 标准库模块）、目标盘建议 NTFS、无需管理员权限 |
| 命令行脚本 | Windows 10/11、Windows PowerShell 5.1+、目标盘建议 NTFS、无需管理员权限 |

目标盘需预留不小于源目录数据量的可用空间；界面预演功能会给出精确的空间预测。

## 3. 目录结构

项目根目录仅保留图形界面主启动器与本说明文件，其余启动器、实现代码、资源与辅助文档均置于子目录：

```
workbuddy-migrate/
├── RUN-GUI.cmd                  图形界面主启动器（唯一入口）
├── README.md
├── scripts/                     命令行启动器（5 个 .cmd）
├── assets/                      应用图标（app.ico、app.png）
├── core/                        PowerShell 核心引擎（4 个脚本）
├── docs/                        许可证与忽略规则
└── gui/                         图形界面包（15 个 Python 模块）
    ├── app.py                   主应用类：视图组装与任务调度
    ├── theme.py                 配色、字体与 ttk 样式
    ├── core_utils.py            环境变量、磁盘、进程、自动关闭与目录锁探测
    ├── scanner.py               目录扫描引擎与迁移预测
    ├── runner.py                PowerShell 桥接层（含 PROGRESS 行解析）
    ├── sidebar.py               侧边导航与磁盘状态面板
    ├── footer.py                底部进度条与操作栏
    ├── about.py                 关于对话框
    └── views/                   五个步骤视图与对话框
                                 (setup / preview / console / guide /
                                  cleanup_progress / cleanup_dialog)
```

图形界面采用分层与面向对象设计：视图类只负责呈现与交互，系统探测、扫描统计与脚本执行分别封装在独立模块中；主应用类通过队列接收后台线程消息并统一刷新界面。

## 4. 图形界面

双击根目录的 `RUN-GUI.cmd` 启动（启动器自动查找 Python 解释器）。界面采用「深色侧边导航 + 浅色工作区」的五步式布局：

1. **01 路径与模式**：配置源目录与目标目录（两者均可手动输入或点击「浏览…」选择，源目录默认 `%USERPROFILE%\.workbuddy`），并以卡片形式选择环境变量模式或完整模式；侧边栏同步显示系统盘与目标盘容量状态。
2. **02 预演与预测**：按 `F5` 或点击「执行预演扫描」，使用 `os.scandir` 迭代统计各顶层目录的体积、文件数与占比，并给出预计写入量、迁移后目标盘预计剩余空间；支持将清单导出为 CSV。
3. **03 执行与日志**：深色分级日志面板，实时显示预检结果、后台脚本输出与阶段进度。
4. **04 使用说明**：操作流程、模式区别与安全机制说明。
5. **05 清理进度**：旧目录清理的独立进度页，实时显示完成百分比、已处理文件数 / 总数、已释放空间、跳过占用文件数与当前处理路径。核心脚本通过 `PROGRESS|...` 结构化行上报进度，命令行运行时同样可见。

底部固定操作栏包含阶段进度条、自动关闭提示，以及 `清理旧目录`（红色，最左）、`一键回滚`、`验证落盘`、`预演扫描`、`开始迁移`（绿色，最右）五个操作按钮，五个按钮独占一行，窄窗口下亦可完整显示。执行迁移、回滚或清理前，工具会先弹出确认框，随后自动关闭 WorkBuddy 及其后台进程并等待退出，再开始执行，无需手动勾选确认。

预演扫描与所有耗时操作均在后台线程执行，不会阻塞界面。图形界面本身不实现迁移逻辑，而是调用 `core/` 下的脚本，因此与命令行模式行为严格一致。

> 目录占用探测会在预检阶段短暂将源目录改名并立即还原，用于在复制数据之前发现 Explorer、杀毒软件或索引服务造成的目录锁。完整模式遇锁直接阻断；环境变量模式因不依赖改名，仅记录警告并继续。

## 5. 两种模式的区别

两种模式**均不剪切或移动原始目录**：它们都会把数据完整复制到目标位置，并**都会设置用户级环境变量**来切换 WorkBuddy 的读取指向。共同流程为：

```
自动关闭 WorkBuddy  ->  robocopy 复制/增量同步  ->  轻量校验  ->  设置环境变量指向新目录
```

差异仅在于原路径 `%USERPROFILE%\.workbuddy` 的处理方式：

| 对比项 | 环境变量模式（`-EnvOnly`，推荐） | 完整模式（含 Junction） |
|---|---|---|
| 原路径处理 | 保持原样，仍为普通文件夹 | 改名为 `.workbuddy.bak-<时间戳>` 保留，并在原路径建立 Junction 指向新目录 |
| 环境变量 | 设置（两种模式均设置） | 设置（两种模式均设置） |
| 数据复制 | 完整复制 / 增量同步 | 完整复制 / 增量同步 |
| 不读环境变量的组件 | 可能继续访问旧路径 | 按旧路径访问时经 Junction 透明重定向到新目录 |
| 原位置空间回收 | 旧目录仍占空间，运行 `scripts\RUN-CLEANUP-C.cmd` 清理 | 备份已改名 `.bak-*`，运行 `scripts\RUN-CLEANUP.cmd` 清理 |
| 失败风险 | 不重命名文件夹，不受目录占用影响 | 重命名步骤可能被其他进程占用而失败 |

默认推荐环境变量模式：`WORKBUDDY_CONFIG_DIR` 是 WorkBuddy 定位全局数据目录的主开关，Junction 仅作为少数不读环境变量组件的兜底层。若迁移后发现确有组件仍写入旧路径，可在重启系统后登录第一时间改跑完整模式。

验证迁移是否生效的可靠依据是观察新目录中 `workbuddy.db-wal`、`cache`、`clipboard-images` 等文件的修改时间是否持续更新，同时确认旧目录的修改时间停留在迁移之前；图形界面的「验证落盘」按钮会自动检查关键项、环境变量与写入探针。

## 6. 快速开始

### 6.1 图形界面

1. 双击根目录 `RUN-GUI.cmd`。
2. 在「01 路径与模式」确认源目录、目标目录与模式（源目录可自由选择）。
3. 在「02 预演与预测」执行扫描，核对体积、预测写入量与剩余空间。
4. 点击「开始迁移」并在确认框中继续：工具会自动关闭 WorkBuddy 及其后台进程（当前对话会中断，请先保存未保存内容），随后执行预检与迁移。
5. 完成后点击「验证落盘」，**重启 Windows 或资源管理器**（已运行的 explorer 持有旧环境变量副本），再打开 WorkBuddy 确认历史记录、技能与插件正常。
6. 稳定运行数日后，点击底部操作栏最左侧的「清理旧目录」释放原位置空间。工具先执行只读扫描，随后弹出方式选择：「移动到回收站」或「彻底永久清除（立即释放空间）」。由于移动到回收站不会释放系统盘空间，以腾出空间为目的时建议选择永久清除；该选项会弹出不可逆警告，须输入 `YES` 确认后才会执行。

### 6.2 命令行

命令行启动器位于 `scripts\` 目录，执行前需先完全退出 WorkBuddy。

环境变量模式：双击 `scripts\RUN-SWITCH-ENV.cmd`，看到 `Migration finished successfully.` 后重启 Windows 或资源管理器。

完整模式：双击 `scripts\RUN-MIGRATE.cmd`，脚本依次执行占用预检、同步、轻量校验、备份原目录、建立 Junction、写入探针、设置环境变量并保存状态记录。

自定义源目录与目标路径：源目录默认为 `%USERPROFILE%\.workbuddy`，目标默认为 `D:\WorkBuddyData\.workbuddy`（若 `WORKBUDDY_CONFIG_DIR` 已指向用户目录之外则自动沿用）。也可显式指定：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\migrate.ps1" -Source "D:\CustomData\.workbuddy" -Target "E:\WorkBuddyData\.workbuddy" -EnvOnly
```

启动器已透传 `%*`，可直接附加参数。

## 7. 释放旧目录空间

迁移成功后，原位置的旧数据目录仍占用系统盘空间。确认 WorkBuddy 稳定运行数日、历史与插件均正常后：

1. 完全退出 WorkBuddy。
2. 双击 `scripts\RUN-CLEANUP-C.cmd`（默认仅扫描，列出目标路径与条目数，不做任何改动）。
3. 确认无误后执行：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\cleanup-c-folder.ps1" -Confirm
```

按提示输入 `YES`，旧目录将被**移入回收站**（可恢复）；清空回收站后空间才真正释放。需要注意：移动到回收站期间数据仍位于系统盘，不释放系统盘空间，且受回收站配额与文件占用影响；大体积目录若失败，建议改用下方的永久清除模式。

如需绕过回收站立即释放空间，可追加 `-Permanent` 参数：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\cleanup-c-folder.ps1" -Confirm -Permanent
```

该参数执行**彻底永久删除，不可恢复**，必须输入 `YES` 确认。图形界面中点击「清理旧目录」会先执行只读扫描，然后弹出方式选择对话框（「移动到回收站」/「彻底永久清除（立即释放空间）」/「取消」），并展示源盘当前可用空间；选择永久清除时会再次弹出不可逆警告，须输入 `YES` 确认后才会删除。

完整模式产生的 `.workbuddy.bak-*` 备份目录可用 `scripts\RUN-CLEANUP.cmd` 或 `core\cleanup-backup.ps1 -Confirm` 清理。

## 8. 安全机制

- **不删除原始数据**：迁移阶段仅复制、校验、改名备份，原始目录始终保留。
- **自动关闭进程**：图形界面在执行迁移、回滚或清理前，经用户确认后自动关闭 WorkBuddy 主进程并等待进程清零，避免数据库并发写入。浏览器扩展原生主机（`browser-extension-native-host.exe`）作为独立辅助进程会被尽力关闭，但可能由浏览器立即重新拉起；它不写入 WorkBuddy 数据，因此只作告警、不阻断流程，其占用的文件由容错删除跳过。
- **容错删除**：永久清除模式逐文件删除并做有限重试、自动清除只读属性；个别文件仍被占用时记录并跳过，继续释放其余空间，并提示重启后再清理，不会因单个文件失败而整体中止。
- **入口预检**：检测 WorkBuddy 进程、源目录是否为实体目录、目标路径是否包含源目录、目标盘剩余空间。
- **占用预检**：复制前通过瞬时改名再还原探测目录锁，避免复制大量数据后才发现无法改名。
- **轻量校验**：检查 11 个关键文件/目录与顶层条目数，避免海量小文件全量递归导致长时间卡顿。
- **写入探针与环境变量广播**：切换后验证目标目录可写，并发送 `WM_SETTINGCHANGE` 通知已运行程序刷新环境变量。
- **失败自动还原**：完整模式若 Junction 创建失败，会尝试将 `.bak` 目录名改回原名。
- **状态记录**：迁移完成后在 `%TEMP%\workbuddy-migrate-state.json` 记录模式、源、目标与备份路径；回滚时自动清除。
- **清理护栏**：清理前必须确认 WorkBuddy 已退出、环境变量确指新目录、新目录关键项齐全、旧目录为真实目录（非 Junction）；默认只扫描，清理方式需显式选择。永久清除模式额外弹出不可逆警告并要求输入 `YES` 确认，且因已确认旧目录非 Junction，递归删除不会跟随链接影响目标盘数据。
- **可回滚**：`scripts\RUN-ROLLBACK.cmd` 可撤销环境变量与 Junction 改动；`-EnvOnly` 模式下无 `.bak` 目录也能安全清除环境变量。
- **日志可追溯**：每步写入 `%TEMP%\workbuddy-migrate.log`。

## 9. 常见问题

**Q：设置界面里的「系统缓存目录」仍显示旧路径？**
A：环境变量生效后界面会显示新路径；若使用了 Junction 兜底，部分组件可能仍显示逻辑路径。请以新目录文件时间戳是否更新、以及 `%TEMP%\workbuddy-migrate.log` 为准。修改环境变量后务必重启 Windows 或资源管理器。

**Q：完整模式出现 `Rename-Item` 报错或预检提示目录被占用？**
A：原目录被 Explorer、杀毒软件或索引服务占用。改用环境变量模式（`scripts\RUN-SWITCH-ENV.cmd` 或图形界面选择「环境变量模式」），该模式不重命名任何文件夹；或重启电脑后登录第一时间再试完整模式。

**Q：图形界面启动失败，提示找不到 Python？**
A：请安装 Python 3.7 及以上版本并确保包含 `tkinter` 模块；命令行模式不需要 Python。

**Q：日志位于何处？**
A：`%TEMP%\workbuddy-migrate.log`。

**Q：如何回滚？**
A：双击 `scripts\RUN-ROLLBACK.cmd`，或在图形界面点击「一键回滚」（会自动关闭 WorkBuddy），然后重启 Windows 或资源管理器。目标位置的数据会被保留，不会丢失。

## 10. 设计原则与后续计划

设计原则：

1. **最小侵入**：不修改 WorkBuddy 安装文件，仅通过官方环境变量与标准 NTFS 机制完成重定向。
2. **可逆优先**：任何破坏性操作之前均保留原始数据副本，并提供一键回滚。
3. **单一事实来源**：GUI 与 CLI 共用同一套 PowerShell 核心引擎，避免两套实现产生行为分歧。
4. **可维护性**：GUI 按职责拆分为独立模块与类，单个文件不超过约 16 KB，便于阅读与修复。
5. **独立实现**：界面采用侧边导航式四步工作区，未照搬同类项目的布局或代码。

后续计划：

- 支持按顶层子目录分级勾选的部分迁移，供只需释放缓存空间的场景使用；
- 增加迁移前后校验清单的导出与比对；
- 提供英文界面与命令行自检模式；
- 评估将 GUI 打包为单文件可执行程序的可行性，以降低对本地 Python 环境的依赖。

## 致谢

写这个项目时翻了社区里两个同类的开源仓库，从人家的预检、占用探测和回滚保护里学了不少东西，真心感谢：

- [qzrsa/workbuddy-data-mover](https://github.com/qzrsa/workbuddy-data-mover)
- [simonking-ws/workbuddy-migrator](https://github.com/simonking-ws/workbuddy-migrator)

本工具由 **Hy4flash** 借助 **WorkBuddy 平台** 设计与实现。

不过最该谢的还是那位一路陪着反复实测、把脚本从「能跑」磨到「好用」的朋友（逃）—— 没有那些真实反馈，大概也就没有现在这个带图形界面的版本了。

## 许可证

MIT License，详见 [docs/LICENSE](docs/LICENSE)。
