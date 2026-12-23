# WorkBuddy 数据目录迁移工具

把 WorkBuddy 的用户数据目录（配置、对话记录、登录态、插件、缓存等）从系统盘安全迁移到其他盘，从而释放 C 盘空间。提供**图形界面**与**命令行脚本**两种入口，全程不删除原始数据，随时可回滚。

> **English summary**: A safe, rollback-able Windows utility that moves WorkBuddy's user-data directory off the system drive by setting `WORKBUDDY_CONFIG_DIR` / `CODEBUDDY_CONFIG_DIR`, with an optional NTFS junction fallback. Includes a Python/Tkinter GUI (standard library only) and PowerShell CLI scripts. No data is deleted during migration.

## 为什么需要这个工具

WorkBuddy 默认把用户数据放在 `%USERPROFILE%\.workbuddy`（通常在 C 盘）。使用久了，会话记录、日志、缓存、运行时和插件会不断膨胀，挤占系统盘空间。

一个常见误区：设置界面里的「缓存目录」只控制**项目工作区**的位置，并不改变全局用户数据目录。真正决定全局目录位置的是启动时的环境变量：

```
WORKBUDDY_CONFIG_DIR  ->  CODEBUDDY_CONFIG_DIR  ->  %USERPROFILE%\.workbuddy
```

本工具通过**完整复制 + 校验 + 改环境变量**（可选建立目录联接）完成迁移，全程保留原始数据，可随时回滚。

## 环境要求

| 入口 | 要求 |
|---|---|
| 图形界面 | Windows 10/11、Python 3.7+（含 `tkinter`）、目标盘建议 NTFS、无需管理员权限 |
| 命令行脚本 | Windows 10/11、Windows PowerShell 5.1+、目标盘建议 NTFS、无需管理员权限 |

目标盘需预留足量空间（视原始数据大小而定）。

## 文件清单

所有启动器都放在**项目根目录**，双击即用；实现代码放在子目录：

```
workbuddy-migrate/
├── RUN-GUI.cmd / RUN-MIGRATE.cmd / RUN-SWITCH-ENV.cmd
├── RUN-ROLLBACK.cmd / RUN-CLEANUP-C.cmd / RUN-CLEANUP.cmd
├── README.md / LICENSE / .gitignore
├── assets/    app.ico、app.png（应用图标）
├── gui/       workbuddy_migrate_gui.py（图形界面源码）
└── core/      PowerShell 核心引擎
```

| 文件 | 用途 |
|---|---|
| `RUN-GUI.cmd` | **推荐入口**：自动查找 Python 并打开图形界面 |
| `RUN-SWITCH-ENV.cmd` | 命令行·环境变量模式（复制数据 + 改环境变量；不重命名、不建联接） |
| `RUN-MIGRATE.cmd` | 命令行·完整模式（同步 → 校验 → 备份原目录 → 建 Junction → 改环境变量） |
| `RUN-ROLLBACK.cmd` | 回滚：移除 Junction、还原原目录名、清除环境变量 |
| `RUN-CLEANUP-C.cmd` | 清理旧的系统盘数据目录（默认只扫描，需 `-Confirm` 才移入回收站） |
| `RUN-CLEANUP.cmd` | 清理 `.bak-*` 备份目录（默认只扫描，需 `-Confirm` 才移入回收站） |
| `assets/app.ico`、`assets/app.png` | 应用图标（窗口标题与任务栏图标） |
| `gui/workbuddy_migrate_gui.py` | 图形界面程序（仅用 Python 标准库，复用 `core/` 下的 PowerShell 引擎） |
| `core/migrate.ps1` | 迁移主逻辑（支持 `-Target`、`-EnvOnly`） |
| `core/rollback.ps1` | 回滚逻辑 |
| `core/cleanup-c-folder.ps1` | 旧目录清理逻辑（带多重安全护栏） |
| `core/cleanup-backup.ps1` | 备份目录清理逻辑 |

## 图形界面

双击根目录的 `RUN-GUI.cmd` 即可打开（带专属图标）。界面把信息组织成几块直观的区域：

1. **标题与状态徽章**：应用图标、状态徽章（未预检 / 已预演 / 运行中 / 已完成 / 失败）与「关于与致谢」。
2. **路径设置**：源目录、可编辑/浏览选择的目标目录；下方用**双色进度条**直观显示系统盘与目标盘的已用比例、可用空间与总容量，右侧配「迁移只复制、不删除」提示卡。
3. **迁移模式**：单选「环境变量模式（推荐）」或「完整模式（含 Junction）」。
4. **页签区**：
   - **概览与预演**：点「扫描 / 预演 (F5)」后，高效扫描并列出每个顶层子目录的内容说明、体积、文件数、占比与迁移后位置；顶部汇总条给出**总计体积 / 文件数 / 预计写入量 / 迁移后目标盘预计剩余空间**（空间不足会告警）；支持「导出清单」为 CSV。扫描时同时执行进程、路径、空间与**目录占用探测**，结果写入执行日志。
   - **执行日志**：深色终端风格、按信息/成功/警告/错误分色，实时滚动显示后台输出。
   - **使用说明**：操作步骤、模式区别与排障提示。
5. **进度条与阶段标签**：执行迁移、回滚、清理时，按「预检 → 复制 → 校验 → 切换读取指向 → 写入探针 → 完成」实时推进百分比与中文阶段说明。
6. **底部操作栏**：勾选已退出 WorkBuddy 后，可用彩色按钮执行 `扫描/刷新`、`预演 (Dry-run)`、`验证落盘`、`一键回滚`、`清理旧目录`、`开始迁移`。

图形界面只是前端，实际迁移、回滚、清理均调用 `core/` 目录下的 PowerShell 脚本，因此与命令行模式行为完全一致。扫描、预演与执行均放在后台线程，不会卡住窗口。

> 提示：`目录占用探测`会在预检时短暂把源目录改名再立即还原，用来在复制几 GB 数据之前就发现 Explorer / 杀毒软件 / 索引服务造成的目录锁。若探测失败，环境变量模式会给出警告并继续（它不依赖改名），完整模式则会直接阻断。

## 两种模式的区别

两种模式**都不是「剪切/移动」目录**：它们都会把数据完整复制到新位置，并**都会设置用户级环境变量**来切换 WorkBuddy 的读取指向。迁移过程中原始目录的内容始终不会被删除。

共同的执行流程：

```
完全退出 WorkBuddy  →  robocopy 复制/增量同步  →  轻量校验  →  设置环境变量指向新目录
```

**唯一的差别在于原路径（`%USERPROFILE%\.workbuddy`）如何处理：**

| 对比项 | 环境变量模式（`-EnvOnly`，推荐） | 完整模式（含 Junction） |
|---|---|---|
| 原路径处理 | 保持原样，仍是普通文件夹 | 改名为 `.workbuddy.bak-<时间戳>` 保留，并在原路径建 Junction 指向新目录 |
| 环境变量 | 设置（两种模式都设置） | 设置（两种模式都设置） |
| 数据复制 | 完整复制 / 增量同步 | 完整复制 / 增量同步 |
| 不读环境变量的组件 | 可能继续访问旧路径 | 按旧路径访问时会被 Junction 透明重定向到新目录 |
| 原位置空间回收 | 旧目录仍占空间，需运行 `RUN-CLEANUP-C.cmd` 清理 | 旧目录已改名 `.bak-*`，用 `RUN-CLEANUP.cmd` 清理 |
| 失败风险 | 不重命名文件夹，不受目录占用影响 | 重命名步骤可能被 Explorer / 杀毒软件 / 索引服务占用而失败 |

**为什么默认推荐环境变量模式**：`WORKBUDDY_CONFIG_DIR` 是 WorkBuddy 定位全局数据目录的主开关，Junction 只是为少数不读环境变量的组件提供的兜底层。为避免重命名被占用带来的失败风险，通常先用环境变量模式即可。若迁移后发现确有组件仍往旧路径写入，可重启系统后在登录第一时间改跑完整模式，或手动创建 Junction。

**如何验证是否真的切过去了**：重启并打开 WorkBuddy 后，观察新目录中 `workbuddy.db-wal`、`cache`、`clipboard-images` 等文件的修改时间是否持续更新；同时可查看旧目录的文件修改时间是否停留在迁移之前。图形界面的「验证落盘」按钮会自动检查关键项、环境变量与写入探针。

## 快速开始

### 图形界面（推荐）

1. **完全退出 WorkBuddy**（托盘退出后，在任务管理器确认没有 `WorkBuddy-app` 进程残留）。
2. 双击 `RUN-GUI.cmd`。
3. 确认目标目录与模式，点「运行预检」，核对逐项结果。
4. 勾选「我已完全退出 WorkBuddy……」，点「开始迁移」。
5. 看到成功后，点「验证落盘」；**重启 Windows 或资源管理器**（已运行的 explorer 持有旧环境变量副本），再打开 WorkBuddy 确认历史对话、技能、插件正常。
6. 稳定运行几天后，用「清理旧目录」释放原位置空间（默认先扫描，需二次确认，仅移入回收站）。

### 命令行方式

#### 1. 环境变量模式（`-EnvOnly`）

1. 完全退出 WorkBuddy。
2. 双击 `RUN-SWITCH-ENV.cmd`。
3. 看到 `Migration finished successfully.` 后，**重启 Windows 或重启资源管理器**。
4. 重新打开 WorkBuddy，确认历史对话、技能、插件正常，并检查新目录里文件时间戳是否持续更新。

#### 2. 完整模式（含 Junction 兜底）

1. 完全退出 WorkBuddy。
2. 双击 `RUN-MIGRATE.cmd`。
3. 脚本会执行占用预检、同步数据、轻量校验、备份原目录、建立 Junction、写入探针、设置环境变量并保存状态记录。
4. 重启 Windows / 资源管理器，再启动 WorkBuddy 验证。

#### 3. 自定义目标路径

默认目标为 `D:\WorkBuddyData\.workbuddy`；如果 `WORKBUDDY_CONFIG_DIR` 已经指向用户目录之外，脚本会自动沿用该值。也可显式指定：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\migrate.ps1" -EnvOnly -Target "E:\WorkBuddyData\.workbuddy"
```

或在双击的 `.cmd` 后附带参数（启动器已透传 `%*`）。

## 释放旧目录占用的空间

迁移成功后，原位置的旧数据目录仍占着系统盘空间。确认 WorkBuddy 稳定运行几天、历史与插件都正常后：

1. 完全退出 WorkBuddy。
2. 双击 `RUN-CLEANUP-C.cmd`（**默认仅扫描**，列出目标路径与条目数，不做任何改动）。
3. 确认无误后，在 PowerShell 中执行：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\cleanup-c-folder.ps1" -Confirm
```

按提示输入 `YES`，旧目录会被**移入回收站**（可恢复）；清空回收站后空间才真正释放。

若使用的是完整模式，也可用 `RUN-CLEANUP.cmd` / `powershell -NoProfile -ExecutionPolicy Bypass -File ".\core\cleanup-backup.ps1" -Confirm` 清理 `.workbuddy.bak-*` 备份目录。

## 安全设计

- **迁移阶段绝不删除任何数据**：只复制、校验、改名备份，原始目录始终保留。
- **入口护栏**：检测 WorkBuddy 进程未退出则拒绝执行；目标不能是源目录或其子目录；检查目标盘剩余空间。
- **占用预检**：复制前通过「瞬时改名再还原」探测目录锁，避免在复制大量数据后才发现无法改名；完整模式遇锁直接阻断，环境变量模式给出警告。
- **轻量可靠校验**：检查 11 个关键文件/目录与顶层条目数，避免全量递归在海量小文件目录上卡死。
- **写入探针与环境变量广播**：切换后验证目标目录确实可写，并发送 `WM_SETTINGCHANGE` 通知已运行的程序刷新环境变量。
- **失败自动还原**：完整模式若 Junction 创建失败，会尝试把 `.bak` 目录名改回原名，不留半成品。
- **状态记录**：迁移完成后在 `%TEMP%\workbuddy-migrate-state.json` 写入模式、源、目标与备份路径，便于排查与回滚；回滚时自动清除。
- **清理阶段多重护栏**：必须 WorkBuddy 已退出、环境变量确指新目录、新目录关键项齐全、旧目录为真实目录（非 Junction），默认只扫描，且仅移入回收站。
- **可回滚**：`RUN-ROLLBACK.cmd` 可撤销环境变量与 Junction 改动；`-EnvOnly` 模式下无 `.bak` 目录也能安全清除环境变量。
- **日志可追溯**：每步写入 `%TEMP%\workbuddy-migrate.log`，出错时可直接定位。

## 常见问题

**Q：设置界面里的「系统缓存目录」还是显示旧路径？**
A：环境变量生效后界面会显示新路径；若使用了 Junction 兜底，部分组件可能仍显示逻辑路径。请以新目录里文件时间戳是否更新、以及 `%TEMP%\workbuddy-migrate.log` 为准。修改环境变量后务必重启 Windows 或资源管理器。

**Q：运行完整模式时出现红色的 `Rename-Item` 报错或预检提示目录被占用？**
A：原目录被 Explorer、杀毒软件或索引服务占用。改用环境变量模式（`RUN-SWITCH-ENV.cmd` 或图形界面选择「环境变量模式」），它不重命名任何文件夹；或重启电脑后登录第一时间再试完整模式。

**Q：图形界面启动失败，提示找不到 Python？**
A：请安装 Python 3.7 及以上版本并确保勾选 `tkinter` / `Tkinter` 组件；也可直接使用命令行脚本，命令行模式不需要 Python。

**Q：日志在哪里？**
A：`%TEMP%\workbuddy-migrate.log`。

**Q：如何回滚？**
A：完全退出 WorkBuddy 后双击 `RUN-ROLLBACK.cmd`，或在图形界面点「一键回滚」，然后重启 Windows / 资源管理器。新位置的数据会被保留，不会丢失。

## 致谢

做这个工具时参考了社区里两个很扎实的开源项目，从它们身上学到不少安全预检、目录占用探测与回滚保护的做法，真心感谢：

- [qzrsa/workbuddy-data-mover](https://github.com/qzrsa/workbuddy-data-mover)
- [simonking-ws/workbuddy-migrator](https://github.com/simonking-ws/workbuddy-migrator)

本工具由 **Hy4flash** 借助 **WorkBuddy 平台** 设计与实现。

也谢谢那位一路陪着反复实测、把脚本从「能跑」磨到「好用」的朋友（逃）—— 没有这些真实反馈，就不会有现在这个带图形界面的版本。

## 许可证

MIT License，详见 [LICENSE](LICENSE)。
