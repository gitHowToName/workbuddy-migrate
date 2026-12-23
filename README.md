# WorkBuddy 数据目录迁移工具

把 WorkBuddy 的用户数据目录（配置、对话记录、登录态、插件、缓存等）从系统盘安全迁移到其他盘，从而释放 C 盘空间。

> **English summary**: A safe, rollback-able Windows utility that moves WorkBuddy's user-data directory off the system drive by setting `WORKBUDDY_CONFIG_DIR` / `CODEBUDDY_CONFIG_DIR`, with an optional junction fallback. No data is deleted during migration.

## 为什么需要这个工具

WorkBuddy 默认把用户数据放在 `%USERPROFILE%\.workbuddy`（通常在 C 盘）。使用久了，会话记录、日志、缓存、运行时和插件会不断膨胀，挤占系统盘空间。

一个常见误区：设置界面里的「缓存目录」只控制**项目工作区**的位置，并不改变全局用户数据目录。真正决定全局目录位置的是启动时的环境变量：

```
WORKBUDDY_CONFIG_DIR  ->  CODEBUDDY_CONFIG_DIR  ->  %USERPROFILE%\.workbuddy
```

本工具通过**完整复制 + 校验 + 改环境变量**完成迁移，全程不删除原始数据，可随时回滚。

## 环境要求

- Windows 10 / 11（64 位）
- 目标盘建议为 NTFS（完整模式需要创建目录联接 Junction）
- Windows PowerShell 5.1 或更高版本
- 目标盘至少有数 GB 可用空间（视原始数据大小而定）

## 文件清单

| 文件 | 用途 |
|---|---|
| `RUN-SWITCH-ENV.cmd` | **推荐**：环境变量模式（复制数据 + 改环境变量；不重命名、不建联接） |
| `RUN-MIGRATE.cmd` | 完整模式：同步数据 → 轻量校验 → 备份原目录 → 建 Junction → 改环境变量 |
| `RUN-ROLLBACK.cmd` | 回滚：移除 Junction、还原原目录名、清除环境变量 |
| `RUN-CLEANUP-C.cmd` | 清理旧的系统盘数据目录（默认只扫描，需 `-Confirm` 才移入回收站） |
| `RUN-CLEANUP.cmd` | 清理 `.bak-*` 备份目录（默认只扫描，需 `-Confirm` 才移入回收站） |
| `migrate.ps1` | 迁移主逻辑（支持 `-Target`、`-EnvOnly`） |
| `rollback.ps1` | 回滚逻辑 |
| `cleanup-c-folder.ps1` | 旧目录清理逻辑（带多重安全护栏） |
| `cleanup-backup.ps1` | 备份目录清理逻辑 |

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

**如何验证是否真的切过去了**：重启并打开 WorkBuddy 后，观察新目录中 `workbuddy.db-wal`、`cache`、`clipboard-images` 等文件的修改时间是否持续更新；同时可查看旧目录的文件修改时间是否停留在迁移之前。

## 快速开始

### 1. 推荐方式：环境变量模式（`-EnvOnly`）

复制数据并设置环境变量，适合绝大多数情况；不重命名原目录，因此不会因 Explorer / 杀毒软件占用而卡在重命名步骤。

1. **完全退出 WorkBuddy**（托盘退出后，在任务管理器确认没有 `WorkBuddy-app` 进程残留）。
2. 双击 `RUN-SWITCH-ENV.cmd`。
3. 看到 `Migration finished successfully.` 后，**重启 Windows 或重启资源管理器**（已运行的 explorer 持有旧环境变量副本）。
4. 重新打开 WorkBuddy，确认历史对话、技能、插件正常。
5. 检查新目录里文件时间戳是否持续更新，确认程序确实在写新位置。

### 2. 完整模式（含 Junction 兜底）

1. 完全退出 WorkBuddy。
2. 双击 `RUN-MIGRATE.cmd`。
3. 脚本会：
   - 用 `robocopy` 同步数据（目标已存在时做快速增量同步，不删除目标多余文件）；
   - 轻量校验关键文件与顶层条目数（刻意不做全量递归遍历，避免海量小文件导致长时间卡顿）；
   - 把原目录改名为 `.workbuddy.bak-<时间戳>`，**保留而不删除**；
   - 在原路径创建指向新目录的 Junction，作为不读环境变量组件的兜底；
   - 设置用户级环境变量 `WORKBUDDY_CONFIG_DIR` 和 `CODEBUDDY_CONFIG_DIR`。
4. 重启 Windows / 资源管理器，再启动 WorkBuddy 验证。

### 3. 自定义目标路径

默认目标为 `D:\WorkBuddyData\.workbuddy`；如果 `WORKBUDDY_CONFIG_DIR` 已经指向用户目录之外，脚本会自动沿用该值。也可显式指定：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\migrate.ps1" -EnvOnly -Target "E:\WorkBuddyData\.workbuddy"
```

或在双击的 `.cmd` 后附带参数（启动器已透传 `%*`）。

## 释放旧目录占用的空间

迁移成功后，原位置的旧数据目录仍占着系统盘空间。确认 WorkBuddy 稳定运行几天、历史与插件都正常后：

1. 完全退出 WorkBuddy。
2. 双击 `RUN-CLEANUP-C.cmd`（**默认仅扫描**，列出目标路径与条目数，不做任何改动）。
3. 确认无误后，在 PowerShell 中执行：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\cleanup-c-folder.ps1" -Confirm
```

按提示输入 `YES`，旧目录会被**移入回收站**（可恢复）；清空回收站后空间才真正释放。

若使用的是完整模式，也可用 `RUN-CLEANUP.cmd` / `cleanup-backup.ps1 -Confirm` 清理 `.workbuddy.bak-*` 备份目录。

## 安全设计

- **迁移阶段绝不删除任何数据**：只复制、校验、改名备份，原始目录始终保留。
- **入口护栏**：检测 WorkBuddy 进程未退出则拒绝执行；目标不能是源目录或其子目录；检查目标盘剩余空间。
- **轻量可靠校验**：检查 11 个关键文件/目录与顶层条目数，避免全量递归在海量小文件目录上卡死。
- **清理阶段多重护栏**：必须 WorkBuddy 已退出、环境变量确指新目录、新目录关键项齐全、旧目录为真实目录（非 Junction），默认只扫描，且仅移入回收站。
- **可回滚**：`RUN-ROLLBACK.cmd` 可撤销环境变量与 Junction 改动；`-EnvOnly` 模式下无 `.bak` 目录也能安全清除环境变量。
- **日志可追溯**：每步写入 `%TEMP%\workbuddy-migrate.log`，出错时可直接定位。

## 常见问题

**Q：设置界面里的「系统缓存目录」还是显示旧路径？**
A：环境变量生效后界面会显示新路径；若使用了 Junction 兜底，部分组件可能仍显示逻辑路径。请以新目录里文件时间戳是否更新、以及 `%TEMP%\workbuddy-migrate.log` 为准。修改环境变量后务必重启 Windows 或资源管理器。

**Q：运行 `RUN-MIGRATE.cmd` 时出现红色的 `Rename-Item` 报错？**
A：原目录被 Explorer、杀毒软件或索引服务占用。改用 `RUN-SWITCH-ENV.cmd`（`-EnvOnly` 模式），它不重命名任何文件夹；或重启电脑后登录第一时间再试完整模式。

**Q：日志在哪里？**
A：`%TEMP%\workbuddy-migrate.log`。

**Q：如何回滚？**
A：完全退出 WorkBuddy 后双击 `RUN-ROLLBACK.cmd`，然后重启 Windows / 资源管理器。新位置的数据会被保留，不会丢失。

## 许可证

MIT License，详见 [LICENSE](LICENSE)。
