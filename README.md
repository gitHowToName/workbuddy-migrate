# WorkBuddy 数据目录迁移工具
> **通用版工具**：需要迁移任意磁盘内容（WorkBuddy 缓存、Python 环境、应用数据、资料文件夹等）？欢迎查看 **[any-drive-migrate](https://github.com/gitHowToName/any-drive-migrate)** —— 支持目录体积懒加载浏览、多选保持相对路径、依赖自动检测，以及「统一更改引用 / 保留 Junction 快捷方式」双策略。


将 WorkBuddy 的全局用户数据目录（配置、会话记录、登录态、插件、缓存等）从系统盘安全迁移至其他盘，以释放系统盘空间。工具提供图形界面与命令行两种入口，迁移过程中不删除原始数据，并支持完整回滚、部分迁移、归档备份与搬回默认位置。

> **English summary**: A safe, rollback-able Windows utility that relocates WorkBuddy's user-data directory off the system drive by setting `WORKBUDDY_CONFIG_DIR` / `CODEBUDDY_CONFIG_DIR`, with an optional NTFS junction fallback. The GUI is built with Python's standard library (`tkinter`) in a modular, object-oriented architecture; the core migration engine is implemented in PowerShell. No source data is deleted during migration.

## 1. 背景与原理

WorkBuddy 默认将全局用户数据存放在 `%USERPROFILE%\.workbuddy`（通常位于系统盘）。随着会话记录、日志、缓存、内置运行时与插件不断累积，该目录会持续增长。

需要明确的是：应用设置界面中的「缓存目录」仅控制**项目工作区**的位置，并不改变全局用户数据目录。全局目录的位置由启动时的环境变量按以下优先级决定：

```
WORKBUDDY_CONFIG_DIR  ->  CODEBUDDY_CONFIG_DIR  ->  %USERPROFILE%\.workbuddy
```

本工具通过「预检与源快照 → 完整复制 → 严格逐文件校验 → 设置环境变量（可选建立目录联接）」完成迁移，原始数据始终保留，可随时撤销。

## 2. 环境要求

| 入口 | 运行环境 |
|---|---|
| 图形界面 | Windows 10/11、Python 3.7+（需包含 `tkinter` 标准库模块）、目标盘建议 NTFS、无需管理员权限 |
| 命令行脚本 | Windows 10/11、Windows PowerShell 5.1+、目标盘建议 NTFS、无需管理员权限 |
| 归档压缩包 | 优先调用 7-Zip（`-mx3`）；未安装时回退到 .NET 内置 Zip，零外部依赖 |

目标盘需预留不小于源目录数据量的可用空间；界面预演功能会给出精确的空间预测，核心脚本在写入前还会按「实际数据量 + 64 MB」再次核算。

## 3. 目录结构

项目根目录仅保留图形界面主启动器与本说明文件，其余启动器、实现代码、资源与辅助文档均置于子目录：

```
workbuddy-migrate/
├── RUN-GUI.cmd                  图形界面主启动器（唯一入口）
├── README.md
├── scripts/                     命令行启动器（6 个 .cmd）
├── assets/                      应用图标（app.ico、app.png）
├── core/                        PowerShell 核心引擎（10 个脚本）
│   ├── migrate.ps1              整目录迁移：预检、源快照、/XO 复制、严格校验、切换
│   ├── rollback.ps1             状态驱动回滚，受阻时如实报错并保留状态记录
│   ├── enable-junction.ps1      合并旧路径新增内容并补齐 Junction 兜底
│   ├── cleanup-c-folder.ps1     旧目录清理（活跃写入护栏、回收站 / 永久清除、实时进度）
│   ├── cleanup-backup.ps1       .bak 备份清理（带迁移健康护栏与进度）
│   ├── partial-migrate.ps1      按顶层目录分级勾选的部分迁移与撤销
│   ├── archive-backup.ps1       归档备份为压缩包并校验完整性
│   ├── restore-default.ps1      同盘中转 + 原子改名，搬回默认位置
│   ├── verify-links.ps1         验证环境变量、Junction 指向、关键项与写入探针
│   └── self-test.ps1            沙箱自检（10 组 / 93 项断言，不触碰真实数据）
├── docs/                        许可证与忽略规则
└── gui/                         图形界面包（17 个 Python 模块）
    ├── app.py                   主应用类：视图组装与任务调度
    ├── i18n.py                  中英双语词典、系统语言检测与偏好持久化
    ├── theme.py                 配色、字体与 ttk 样式
    ├── core_utils.py            环境变量优先级链、磁盘、进程、自动关闭与目录锁探测
    ├── scanner.py               目录扫描引擎、读取错误收集与迁移预测
    ├── runner.py                PowerShell 桥接层（含 PROGRESS 行解析）
    ├── sidebar.py               侧边导航与磁盘状态面板
    ├── footer.py                底部进度条与操作栏
    ├── about.py                 关于对话框
    └── views/                   七个视图与对话框模块
                                 (setup / preview / console / guide /
                                  cleanup_progress / cleanup_dialog / tools)
```

图形界面采用分层与面向对象设计：视图类只负责呈现与交互，系统探测、扫描统计与脚本执行分别封装在独立模块中；主应用类通过队列接收后台线程消息并统一刷新界面。

## 4. 图形界面

双击根目录的 `RUN-GUI.cmd` 启动（启动器自动查找 Python 解释器）。界面采用「深色侧边导航 + 浅色工作区」的六个功能视图布局，侧边栏按「迁移流程 / 扩展与帮助」分组，并按实际操作顺序排列：

1. **01 路径与模式**：配置源目录与目标目录（两者均可手动输入或点击「浏览…」选择，源目录默认 `%USERPROFILE%\.workbuddy`），以卡片形式选择环境变量模式或完整模式，并在「执行项目」清单中按需勾选本次要执行的改动；侧边栏同步显示系统盘与目标盘容量状态。

   「执行项目」默认勾选：复制数据（必选且锁定）、写入 `WORKBUDDY_CONFIG_DIR`（注册表）、写入 `CODEBUDDY_CONFIG_DIR`（注册表兼容项）、严格逐文件校验、复制前目录占用探测、广播环境变量变更通知、自动关闭 WorkBuddy 主进程；默认不勾选：建立 Junction 兜底（选择完整模式时自动勾选并锁定，也可事后通过「05 工具箱 → Junction 兜底」补齐）。所有勾选均真实映射到 `migrate.ps1` 的对应开关或界面行为，确认框会逐项列出本次将执行的操作。
2. **02 预演与预测**：按 `F5` 或点击「执行预演扫描」，使用 `os.scandir` 迭代统计各顶层目录的体积、文件数与占比，并给出预计写入量、迁移后目标盘预计剩余空间；支持将清单导出为 CSV。读取失败的条目会被逐条记录并阻断迁移，不会静默漏扫。
3. **03 执行与日志**：深色分级日志面板，实时显示预检结果、后台脚本输出与阶段进度；日志有行数上限，避免长时间任务导致内存无限增长。
4. **04 清理进度**：旧目录清理的独立进度页，实时显示完成百分比、已处理文件数 / 总数、已释放空间、跳过占用文件数与当前处理路径，并与底部阶段进度条同步；进度条与百分比配色按「移入回收站 / 永久清除」区分。核心脚本通过 `PROGRESS|...` 结构化行上报进度，回收站与永久清除两种模式均支持实时进度，命令行运行时同样可见。
5. **05 工具箱**：以标签页组织扩展能力：
   - **部分迁移**：按顶层目录分级勾选（缓存 / 可重下 / 有状态 / 核心禁止 / 未识别保守），提供「全选缓存」「缓存+可重下（推荐）」「清空」「使用当前生效目录」快捷按钮；每个选中目录独立复制、校验、改名 `.bak` 并建立 Junction，单项失败隔离，支持一键撤销。
   - **归档备份**：自选压缩包路径（`.7z` 或 `.zip`，留空则自动生成），7-Zip 优先、内置 Zip 回退；校验通过后才允许删除原备份，默认进回收站，可选永久清除（需二次确认）。
   - **搬回默认 / 补齐 Junction 兜底**：前者把当前生效的数据目录搬回 `%USERPROFILE%\.workbuddy`，采用同盘中转 + 逐文件校验 + 原子改名，失败自动重建原 Junction 与环境变量；后者用于环境变量模式下旧路径被组件重建的情形，先把旧路径新增内容合并回生效目录，再把旧路径替换为指向新目录的 Junction，原目录改名 `.bak-junction-*` 保留。
   - **自检与验证**：「验证链接与落盘」检查环境变量、Junction 指向、关键项与写入探针；「运行沙箱自检」在 `%TEMP%` 独立沙箱执行 10 组 / 93 项断言，不触碰真实数据目录。两项结果直接显示在本页的深色结果面板，并同步写入「03 执行与日志」；底部「验证落盘」与之共用同一验证脚本。
6. **06 使用说明**：操作流程、执行项目说明、模式区别、工具箱与安全机制、常见排障。

底部固定操作栏包含阶段进度条、自动关闭提示，以及 `清理旧目录`（红色，最左）、`一键回滚`、`验证落盘`、`预演扫描`、`开始迁移`（绿色，最右）五个操作按钮，五个按钮独占一行，窄窗口下亦可完整显示。执行迁移、回滚或清理前，工具会先弹出确认框，随后自动关闭 WorkBuddy 主进程并等待其清零，尽力关闭辅助进程（不阻断流程），再开始执行，无需手动勾选确认；迁移时可取消「自动关闭 WorkBuddy 主进程」选项自行手动退出。任务运行期间底部与各视图中的操作按钮统一禁用并转为灰态，避免点击无响应；侧边导航仍可切换，便于随时查看日志与进度。

预演扫描与所有耗时操作均在后台线程执行，不会阻塞界面。图形界面本身不实现迁移逻辑，而是调用 `core/` 下的脚本，因此与命令行模式行为严格一致。

> 目录占用探测会在预检阶段短暂将源目录改名并立即还原，用于在复制数据之前发现 Explorer、杀毒软件或索引服务造成的目录锁。完整模式遇锁直接阻断；环境变量模式因不依赖改名，仅记录警告并继续。

**语言**：界面与核心脚本日志均支持简体中文与英文，当前仅提供这两种语言。默认语言与 Windows 系统显示语言保持一致；左下角可随时切换，切换后界面文本与后台脚本输出同步变更，选择会保存在用户本地配置目录（不写入项目目录）。

> 兼容性说明：`core/` 下全部 `.ps1` 均保存为带 UTF-8 BOM 的编码，以确保 Windows PowerShell 5.1 正确解码中文消息；修改这些脚本时请保留 BOM，否则会出现乱码或解析错误。

## 5. 两种模式的区别

两种模式**均不剪切或移动原始目录**：它们都会把数据完整复制到目标位置，并**都会设置用户级环境变量**来切换 WorkBuddy 的读取指向。共同流程为：

```
自动关闭 WorkBuddy  ->  源快照与预检  ->  robocopy /XO 复制/增量同步  ->  严格逐文件校验  ->  设置环境变量指向新目录
```

差异仅在于原路径 `%USERPROFILE%\.workbuddy` 的处理方式。此外，无论选择哪种模式，都可在「01 路径与模式 → 执行项目」中细粒度开关环境变量写入、严格校验、占用探测、变更广播与自动关闭进程等步骤：

| 对比项 | 环境变量模式（`-EnvOnly`，推荐） | 完整模式（含 Junction） |
|---|---|---|
| 原路径处理 | 保持原样，仍为普通文件夹 | 改名为 `.workbuddy.bak-<时间戳>` 保留，并在原路径建立 Junction 指向新目录 |
| 环境变量 | 设置（两种模式均设置） | 设置（两种模式均设置） |
| 数据复制 | 完整复制 / 增量同步（`/XO` 不回退较新目标） | 完整复制 / 增量同步（`/XO` 不回退较新目标） |
| 不读环境变量的组件 | 可能继续访问并重建旧路径（需事后补齐 Junction） | 按旧路径访问时经 Junction 透明重定向到新目录 |
| 原位置空间回收 | 旧目录仍占空间，运行 `scripts\RUN-CLEANUP-C.cmd` 清理 | 备份已改名 `.bak-*`，运行 `scripts\RUN-CLEANUP.cmd` 清理 |
| 失败风险 | 不重命名文件夹，不受目录占用影响 | 重命名步骤可能被其他进程占用而失败 |

建议先使用环境变量模式完成迁移，再观察 `%USERPROFILE%\.workbuddy` 是否被重新创建并持续写入：`WORKBUDDY_CONFIG_DIR` 是主开关，但应用的部分组件（如守护进程诊断日志、本地模型硬件信息、浏览器运行时）可能硬编码使用默认路径，完全不读环境变量。一旦发现旧路径重新出现近期的 `logs`、`local-models`、`browser-runtime` 等目录，说明需要 Junction 兜底：请退出 WorkBuddy 后运行 `scripts\RUN-ENABLE-JUNCTION.cmd`（或图形界面「05 工具箱 → Junction 兜底」），先将旧路径新增内容合并回新目录，再把旧路径替换为指向新目录的 Junction。此时**不要直接清理旧目录**，否则会丢失这些组件写入的数据，且旧目录很快又会被重建。

验证迁移是否生效的可靠依据是观察新目录中 `workbuddy.db-wal`、`cache`、`clipboard-images` 等文件的修改时间是否持续更新，同时确认旧目录的修改时间停留在迁移之前；图形界面的「验证落盘」与「工具箱 → 自检与验证 → 验证链接与落盘」均调用 `core/verify-links.ps1`，自动检查关键项、环境变量、Junction 指向与写入探针。

## 6. 快速开始

### 6.1 图形界面

1. 双击根目录 `RUN-GUI.cmd`。
2. 在「01 路径与模式」确认源目录、目标目录与模式（源目录可自由选择）。
3. 在「02 预演与预测」执行扫描，核对体积、预测写入量与剩余空间。
4. 点击「开始迁移」并在确认框中继续：工具会自动关闭 WorkBuddy 及其后台进程（当前对话会中断，请先保存未保存内容），随后执行预检、源快照、复制与严格校验。
5. 完成后点击「验证落盘」，**重启 Windows 或资源管理器**（已运行的 explorer 持有旧环境变量副本），再打开 WorkBuddy 确认历史记录、技能与插件正常。
6. 稳定运行数日后，点击底部操作栏最左侧的「清理旧目录」释放原位置空间。工具先执行只读扫描，随后弹出方式选择：「移动到回收站」或「彻底永久清除（立即释放空间）」。由于移动到回收站不会释放系统盘空间，以腾出空间为目的时建议选择永久清除；该选项会弹出不可逆警告，须输入 `YES` 确认后才会执行。执行期间自动切到「04 清理进度」显示实时进度。

### 6.2 命令行

命令行启动器位于 `scripts\` 目录，执行前需先完全退出 WorkBuddy。

环境变量模式：双击 `scripts\RUN-SWITCH-ENV.cmd`，看到 `Migration finished successfully.` 后重启 Windows 或资源管理器。

完整模式：双击 `scripts\RUN-MIGRATE.cmd`，脚本依次执行进程与 WAL 锁预检、目录占用探测、源快照、空间核算、`/XO` 复制、严格逐文件校验、备份原目录、建立 Junction 并复核指向、写入探针、设置环境变量并保存状态记录。

自定义源目录与目标路径：源目录默认为 `%USERPROFILE%\.workbuddy`，目标默认为 `D:\WorkBuddyData\.workbuddy`（若已生效的环境变量指向用户目录之外则自动沿用）。也可显式指定：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\migrate.ps1" -Source "D:\CustomData\.workbuddy" -Target "E:\WorkBuddyData\.workbuddy" -EnvOnly
```

细粒度开关（与图形界面「执行项目」一一对应）：

```powershell
# 只复制数据，不改动注册表环境变量，也不广播变更
powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\migrate.ps1" -SkipEnv -SkipCodeBuddyEnv -SkipBroadcast

# 跳过占用探测与严格逐文件校验（不推荐关闭严格校验）
powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\migrate.ps1" -SkipLockProbe -FastVerify
```

可选参数包括 `-SkipEnv`、`-SkipCodeBuddyEnv`、`-SkipBroadcast`、`-SkipLockProbe`、`-FastVerify` 与 `-EnvOnly`；启动器已透传 `%*`，可直接附加参数。全部核心脚本另支持 `-Lang zh` / `-Lang en` 指定日志语言（未指定时依次读取 `WORKBUDDY_MIGRATE_LANG` 与系统 UI 语言，两种语言只输出其一）；图形界面会把左下角所选语言自动透传给所有脚本。其他命令行脚本示例：

```powershell
# 列出顶层目录分级，不改动任何数据
powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\partial-migrate.ps1" -List

# 仅迁移缓存与可重下目录（缓存+可重下预设）
powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\partial-migrate.ps1" -Selected "cache,logs,binaries" -Confirm

# 撤销部分迁移
powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\partial-migrate.ps1" -Rollback

# 归档备份为压缩包（7z 优先，内置 Zip 回退；默认归档尚未清理的 %USERPROFILE%\.workbuddy）
powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\archive-backup.ps1" -Confirm

# 把当前生效的数据目录搬回默认位置
powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\restore-default.ps1" -Confirm

# 旧路径被组件重建时：合并新增内容并补齐 Junction 兜底
powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\enable-junction.ps1" -Confirm

# 验证链接与落盘状态
powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\verify-links.ps1"

# 在临时目录沙箱中运行 10 组 / 93 项自检
powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\self-test.ps1"
```

## 7. 释放旧目录空间

迁移成功后，原位置的旧数据目录仍占用系统盘空间。确认 WorkBuddy 稳定运行数日、历史与插件均正常，且旧目录没有持续新增文件后：

> 若旧目录在迁移后重新出现并持续写入（常见于 `logs`、`local-models`、`browser-runtime`），请先按第 5 节补齐 Junction，不要直接执行清理。清理脚本会检测近 7 天内的新增写入并默认阻断，确需强制删除时可显式追加 `-AllowActiveLegacy`（不推荐）。

1. 完全退出 WorkBuddy。
2. 双击 `scripts\RUN-CLEANUP-C.cmd`（默认仅扫描，列出目标路径与条目数，不做任何改动）。
3. 确认无误后执行：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\cleanup-c-folder.ps1" -Confirm
```

按提示输入 `YES`，旧目录将被**移入回收站**（可恢复）；清空回收站后空间才真正释放。需要注意：移动到回收站期间数据仍位于系统盘，不释放系统盘空间，且受回收站配额与文件占用影响；大体积目录若失败，建议改用下方的永久清除模式。回收站模式现在也按顶层目录（必要时回退逐文件）上报实时进度。

如需绕过回收站立即释放空间，可追加 `-Permanent` 参数：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\cleanup-c-folder.ps1" -Confirm -Permanent
```

该参数执行**彻底永久删除，不可恢复**，必须输入 `YES` 确认。图形界面中点击「清理旧目录」会先执行只读扫描，然后弹出方式选择对话框（「移动到回收站」/「彻底永久清除（立即释放空间）」/「取消」），并展示源盘当前可用空间；选择永久清除时会再次弹出不可逆警告，须输入 `YES` 确认后才会删除。

完整模式产生的 `.workbuddy.bak-*` 备份目录可用 `scripts\RUN-CLEANUP.cmd` 或 `core\cleanup-backup.ps1 -Confirm` 清理。该脚本现在会先校验环境变量与当前数据目录健康，再执行清理，并支持 `-Permanent` 与实时进度。

## 8. 安全机制

- **不删除原始数据**：迁移阶段仅复制、校验、改名备份，原始目录始终保留。
- **自动关闭进程**：图形界面在执行迁移、回滚或清理前，经用户确认后自动关闭 WorkBuddy 主进程并等待进程清零，避免数据库并发写入。浏览器扩展原生主机（`browser-extension-native-host.exe`）作为独立辅助进程会被尽力关闭，但可能由浏览器立即重新拉起；它不写入 WorkBuddy 数据，因此只作告警、不阻断流程，其占用的文件由容错删除跳过。
- **入口预检**：检测 WorkBuddy 进程与 SQLite WAL 锁、源目录是否为实体目录、目标与源是否互相包含、目标是否为同名文件、UNC / 网络驱动器、目标盘可用空间（按实际数据量 + 64 MB 核算）、环境变量第三方冲突。
- **占用预检**：复制前通过瞬时改名再还原探测目录锁，避免复制大量数据后才发现无法改名。
- **源快照先于写入**：使用 `\\?\` 长路径安全枚举并跳过重解析点；任何目录或文件读取失败立即阻断，避免静默漏拷却报校验通过。
- **严格逐文件校验**：逐个比对源与目标文件的相对路径、长度与修改时间，并核对目录集合；`/XO` 合并语义保证目标更新文件绝不被回退，重复执行幂等。需要快速跳过时可用 `-FastVerify`。
- **容错删除**：永久清除与备份清理逐文件删除并做有限重试、自动清除只读属性；个别文件仍被占用时记录并跳过，继续释放其余空间，并提示重启后再清理。
- **写入探针与环境变量广播**：切换后验证目标目录可写，并发送 `WM_SETTINGCHANGE` 通知已运行程序刷新环境变量。
- **失败自动还原**：完整模式若 Junction 创建或指向复核失败，会尝试将 `.bak` 目录名改回原名；部分迁移单项失败会跳过该项并隔离，建 Junction 失败自动还原目录名；搬回默认位置第 4、5 步失败会自动重建原 Junction 与环境变量。
- **状态记录与如实报错**：迁移完成后在 `%TEMP%\workbuddy-migrate-state.json` 记录模式、源、目标与备份路径；回滚优先依据该记录，还原受阻时保留记录并明确报错，不会误标「已回滚」。记账失败本身不会回滚已完成的迁移。
- **清理护栏**：清理前必须确认 WorkBuddy 已退出、生效环境变量确指新目录（按 `WORKBUDDY_CONFIG_DIR` → `CODEBUDDY_CONFIG_DIR` 优先级）、新目录关键项齐全、旧目录为真实目录（非 Junction）；同时检测旧目录近 7 天是否有新增写入，发现活跃写入即阻断并引导先补齐 Junction，避免误删仍在产生的数据。默认只扫描，清理方式需显式选择，永久清除需二次确认并输入 `YES`。
- **活跃旧目录验证**：「验证链接与落盘」与 `verify-links.ps1` 在发现旧路径为实体目录且近期仍有文件写入时直接报 ERROR，提示补齐 Junction，而不再仅当作普通旧数据告警。
- **可回滚**：`scripts\RUN-ROLLBACK.cmd` 可撤销环境变量与 Junction 改动；`-EnvOnly` 模式下无 `.bak` 目录也能安全清除环境变量。
- **日志可追溯**：每步写入 `%TEMP%\workbuddy-migrate.log`；沙箱自检日志写入 `%TEMP%\workbuddy-migrate-selftest.log`。

## 9. 常见问题

**Q：设置界面里的「系统缓存目录」仍显示旧路径？**
A：环境变量生效后界面会显示新路径；若使用了 Junction 兜底，部分组件可能仍显示逻辑路径。请以新目录文件时间戳是否更新、以及「验证链接与落盘」输出为准。修改环境变量后务必重启 Windows 或资源管理器。

**Q：完整模式出现 `Rename-Item` 报错或预检提示目录被占用？**
A：原目录被 Explorer、杀毒软件或索引服务占用。改用环境变量模式（`scripts\RUN-SWITCH-ENV.cmd` 或图形界面选择「环境变量模式」），该模式不重命名任何文件夹；或重启电脑后登录第一时间再试完整模式。

**Q：目标路径填盘根（如 `D:\`）可以吗？**
A：技术上允许，脚本会规范化盘根路径而不会拼出 `D:.workbuddy` 这类盘符相对路径；但数据文件会直接散落在盘根，既不整洁也难以整体搬走，强烈建议填写 `D:\WorkBuddyData\.workbuddy` 这类专用子目录。

**Q：为什么移动到回收站后系统盘空间没有变？**
A：回收站仍位于系统盘，需要清空回收站后才真正释放空间，且大目录可能受配额或文件占用影响。以腾出空间为目的建议使用「彻底永久清除」。

**Q：清理后 C 盘又出现了 `.workbuddy` 目录，而且还在不断写入？**
A：说明部分 WorkBuddy 组件不读环境变量、硬编码使用 `%USERPROFILE%\.workbuddy`（常见为 `logs`、`local-models`、`browser-runtime`）。此时不要反复清理，应先退出 WorkBuddy 并运行 `scripts\RUN-ENABLE-JUNCTION.cmd` 补齐 Junction 兜底；脚本会先把旧路径新增内容合并回新目录，再建立目录联接，此后旧路径的写入会自动落到新盘。

**Q：迁移时严格校验报「源包含无法读取的条目」怎么办？**
A：这是因为某些目录读取失败，若继续会造成静默漏拷。请先确认 WorkBuddy 与杀毒软件已退出，检查该路径权限；确认无误后重试。仅在明确知晓风险时才使用 `-FastVerify`，且不推荐。

**Q：图形界面启动失败，提示找不到 Python？**
A：请安装 Python 3.7 及以上版本并确保包含 `tkinter` 模块；命令行模式不需要 Python。

**Q：日志位于何处？**
A：`%TEMP%\workbuddy-migrate.log`。

**Q：如何回滚？**
A：双击 `scripts\RUN-ROLLBACK.cmd`，或在图形界面点击「一键回滚」（会自动关闭 WorkBuddy），然后重启 Windows 或资源管理器。目标位置的数据会被保留，不会丢失。

## 10. 设计原则、能力对照与已知限制

设计原则：

1. **最小侵入**：不修改 WorkBuddy 安装文件，仅通过官方环境变量与标准 NTFS 机制完成重定向。
2. **可逆优先**：任何破坏性操作之前均保留原始数据副本，并提供一键回滚。
3. **单一事实来源**：GUI 与 CLI 共用同一套 PowerShell 核心引擎，避免两套实现产生行为分歧。
4. **可维护性**：GUI 按职责拆分为独立模块与类，避免将全部逻辑堆砌在单个文件中，便于阅读与修复。
5. **独立实现**：界面采用侧边导航式六步工作区与工具箱，未照搬同类项目的布局或代码。

与同类开源项目的能力对照：

| 能力 | 本工具 |
|---|---|
| 环境变量模式 / Junction 兜底 | 支持，两种模式均设置环境变量 |
| 按顶层目录分级勾选的部分迁移 | 支持，分级表 + 模式匹配 + 预设按钮 + 一键撤销 |
| 逐文件严格校验与源读取失败阻断 | 支持（`\\?\` 长路径安全枚举，拷贝前快照，拷贝后逐项比对） |
| "只补不覆盖"合并模式 | 支持（robocopy `/XO`，目标较新时绝不回退，重复执行幂等） |
| 归档备份为压缩包并校验 | 支持（7-Zip `-mx3` 优先，内置 Zip 回退，拒绝自包含与覆盖） |
| 搬回默认位置 | 支持（同盘中转 + 逐文件校验 + 原子改名，失败自动退回） |
| 回滚受阻如实报错、保留状态记录 | 支持 |
| 内置沙箱自检与链接验证 | 支持（10 组 / 93 项断言，不触碰真实数据） |
| 旧目录清理双模式与独立实时进度 | 支持（回收站 / 永久清除均有 `PROGRESS|` 进度与二次确认） |
| 活跃旧目录检测与 Junction 兜底补齐 | 支持（近 7 天写入护栏、一键合并新增内容并建立 Junction） |
| 可选执行项 | 支持（注册表环境变量、Junction、严格校验、占用探测、变更广播均可独立开关） |

已知限制：

1. **迁移必须在 WorkBuddy 完全退出后进行。** 运行中数据目录存在 SQLite WAL/SHM 活动，并发写会导致库损坏或复制到不一致快照。工具会检测并阻止；图形界面会先自动关闭主进程，但不会替你保存未保存的对话内容。
2. **目标盘符必须固定。** 目录联接与环境变量记录的都是绝对路径，移动硬盘盘符漂移会导致重定向失效。
3. **不支持多台电脑共用同一数据目录。** 凭据由 OS 加密绑机、`device-id` 每机不同，数据库会并发写冲突；合并模式防的是同机重复搬运导致的回退，防不了跨机冲突。
4. **部分迁移的分级表以常见目录名与模式匹配为基础**（GUID、`user-<guid>-personal`、`*-tmp`），未识别目录按保守策略默认不勾选；新增目录名可按实际版本补充映射。
5. **源目录内部已有的联接不会被复制。** 它们指向的数据仍留在原处，新位置不会重建这些联接；日志会列出跳过的重解析点数量。
6. **不保留 NTFS ACL 与备用数据流（ADS）。** 复制走 `robocopy /COPY:DAT`，目标继承目标目录权限；文件的「来自 Internet」标记（`Zone.Identifier`）不会带过去；文件内容、长度与修改时间均保留。
7. **内置 Zip 回退不支持单文件超过 2 GB。** 遇到超大单文件请安装 7-Zip 以使用 `.7z` 后端。
8. **写在盘根也能跑，但不推荐。** 建议放在专用子目录中，便于以后整体搬走。
9. **环境变量模式无法覆盖硬编码默认路径的组件。** 若发现旧路径被重建并持续写入，必须补齐 Junction 兜底（见第 5 节与 `enable-junction.ps1`）；仅设置环境变量不足以让所有组件改道。

## 致谢

写这个项目时翻了社区里两个同类的开源仓库，从人家的预检、逐文件校验、分级迁移、归档校验和回滚保护里学了不少东西，真心感谢：

- [qzrsa/workbuddy-data-mover](https://github.com/qzrsa/workbuddy-data-mover)
- [simonking-ws/workbuddy-migrator](https://github.com/simonking-ws/workbuddy-migrator)

本工具由 **Hy4flash** 借助 **WorkBuddy 平台** 设计与实现。

不过最该谢的还是那位一路陪着反复实测、把脚本从「能跑」磨到「好用」的朋友（逃）—— 没有那些真实反馈，大概也就没有现在这个带图形界面的版本了。

## 许可证

MIT License，详见 [docs/LICENSE](docs/LICENSE)。
