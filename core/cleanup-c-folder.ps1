<#
.SYNOPSIS
    Move the OLD profile WorkBuddy data folder to the Recycle Bin, or permanently
    delete it, only after confirming the migration is active and healthy.

.DESCRIPTION
    SAFETY GUARDRAILS (all must pass before anything is touched):
      - WorkBuddy core must be COMPLETELY closed.
      - Active config env var (WORKBUDDY_CONFIG_DIR -> CODEBUDDY_CONFIG_DIR)
        must equal the new target directory.
      - All 11 critical items must exist in the new target directory.
      - The old folder must be a REAL directory (not a junction).
      - Detects post-migration active writes in the old folder; blocks cleaning
        unless -AllowActiveLegacy is passed (add a Junction fallback instead).
      - Defaults to SCAN only. -Confirm plus typing YES is required to act.
      - Both Recycle Bin and Permanent modes emit live PROGRESS| lines.

    Progress format:
      PROGRESS|phase=<phase>|deleted=<count>|total=<count>|freed=<bytes>|skipped=<count>|name=<file>

.NOTES
    Version: 1.4 (live progress for both modes, env priority chain)
#>

param(
    [string]$Source = '',
    [string]$Target = '',
    [switch]$Confirm,
    [switch]$Permanent,
    [switch]$AllowActiveLegacy,
    [ValidateSet('zh','en')][string]$Lang = ''
)

function Resolve-Language {
    if (-not [string]::IsNullOrWhiteSpace($script:Lang)) { return $script:Lang.ToLowerInvariant() }
    $envLang = $env:WORKBUDDY_MIGRATE_LANG
    if (-not [string]::IsNullOrWhiteSpace($envLang)) {
        if ($envLang.Trim().ToLowerInvariant().StartsWith('zh')) { return 'zh' }
        return 'en'
    }
    try {
        $ui = [System.Globalization.CultureInfo]::CurrentUICulture.Name.ToLowerInvariant()
        if ($ui.StartsWith('zh')) { return 'zh' }
    } catch {}
    return 'en'
}
$script:LogLang = Resolve-Language
function T([string]$zh, [string]$en) {
    if ($script:LogLang -eq 'zh') { return $zh }
    return $en
}

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

function Log([string]$msg) { Write-Host "[cleanup-c] $msg" }
function Fail([string]$msg) {
    Write-Host "[cleanup-c][ERROR] $msg" -ForegroundColor Red
    exit 1
}
function Emit-Progress([string]$Phase, [long]$Deleted, [long]$Total, [long]$Freed, [long]$Skipped, [string]$Name = '') {
    $safeName = ($Name -replace '[|]', '_')
    Write-Output ("PROGRESS|phase={0}|deleted={1}|total={2}|freed={3}|skipped={4}|name={5}" -f $Phase, $Deleted, $Total, $Freed, $Skipped, $safeName)
}
function Get-ActiveConfigDir {
    $v1 = [Environment]::GetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', 'User')
    if (-not [string]::IsNullOrWhiteSpace($v1)) { return $v1 }
    return [Environment]::GetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', 'User')
}
function Normalize-DirPath([string]$path) {
    $raw = $path.Trim().Trim('"')
    $full = [System.IO.Path]::GetFullPath($raw)
    if ($full -match '^[A-Za-z]:$') { $full += '\' }
    return $full.TrimEnd('\') -replace '^([A-Za-z]:)$', '$1\'
}

$OldC = Normalize-DirPath $(if ([string]::IsNullOrWhiteSpace($Source)) { Join-Path $env:USERPROFILE '.workbuddy' } else { $Source })
$envVal = Get-ActiveConfigDir
$NewF = if ([string]::IsNullOrWhiteSpace($Target)) { $envVal } else { Normalize-DirPath $Target }

Log (T "========== 安全护栏 ==========" "========== Safety guardrails ==========")

# 1) WorkBuddy core must be closed; browser extension helper is advisory only
$procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
    $_.ProcessName -like '*WorkBuddy*' -or $_.ProcessName -like '*workbuddy*'
})
if ($procs.Count -gt 0) {
    Fail (T "WorkBuddy 仍在运行（$($procs.Count) 个进程：$(($procs.ProcessName | Select-Object -Unique) -join ', ')）。请完全关闭后重新运行。" "WorkBuddy is still running ($($procs.Count) processes: $(($procs.ProcessName | Select-Object -Unique) -join ', ')). Close it completely and run again.")
}
$helpers = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
    $_.ProcessName -like '*browser-extension-native-host*'
})
if ($helpers.Count -gt 0) {
    Log (T "警告：browser-extension-native-host.exe 仍在运行；任何被锁定的文件都将被跳过并报告。" "WARNING: browser-extension-native-host.exe is still active; any locked file will be skipped and reported.")
}
Log (T "未检测到 WorkBuddy 核心进程。正常。" "No WorkBuddy core process detected. OK.")

# 2) Active user env var must point to the new target
if ([string]::IsNullOrWhiteSpace($NewF)) {
    Fail (T "未指定目标，且 WORKBUDDY_CONFIG_DIR 与 CODEBUDDY_CONFIG_DIR 均未设置。请传入 -Target <path>。" "No target specified and neither WORKBUDDY_CONFIG_DIR nor CODEBUDDY_CONFIG_DIR is set. Pass -Target <path>.")
}
if ([string]::IsNullOrWhiteSpace($envVal)) {
    Fail (T "未找到活动配置环境变量；预期为 '$NewF'。清理前请设置 WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR。" "No active config environment variable found; expected '$NewF'. Set WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR before cleaning.")
}
if ([System.IO.Path]::GetFullPath($envVal) -ne [System.IO.Path]::GetFullPath($NewF)) {
    Fail (T "活动配置环境变量为 '$envVal'，预期为 '$NewF'。拒绝删除旧配置文件夹。" "Active config env var is '$envVal', expected '$NewF'. Refusing to delete the old profile folder.")
}
Log (T "已确认活动配置环境变量：$envVal" "Active config env var confirmed: $envVal")

# 3) New destination must be healthy
$critical = @('settings.json', 'workbuddy.db', 'auth', 'skills', 'plugins',
              'memory', 'sessions', 'projects', 'cache', 'binaries', 'user-state.json')
$missing = @()
foreach ($name in $critical) {
    if (-not (Test-Path -LiteralPath (Join-Path $NewF $name))) {
        $missing += $name
    }
}
if ($missing.Count -gt 0) {
    Fail (T "目标缺少关键项：$($missing -join ', ')。拒绝删除旧配置文件夹。" "Destination is missing critical items: $($missing -join ', '). Refusing to delete the old profile folder.")
}
Log (T "目标健康（$($critical.Count) 个关键项齐全）。" "Destination healthy ($($critical.Count) critical items present).")

# 4) Old profile folder must be a real directory, not a junction
if (-not (Test-Path -LiteralPath $OldC)) {
    Log (T "旧配置文件夹已不存在。无需清理。" "Old profile folder no longer exists. Nothing to clean.")
    exit 0
}
$item = Get-Item -LiteralPath $OldC -Force
if ($item.LinkType) {
    Fail (T "'$OldC' 是链接（$($item.LinkType)），不是旧数据文件夹。拒绝操作。" "'$OldC' is a link ($($item.LinkType)), not the old data folder. Refusing to touch it.")
}
Log (T "旧配置文件夹：$OldC" "Old profile folder: $OldC")

# 5) Show top-level entry count (avoid slow full recursive crawl in scan mode)
$topEntries = @(Get-ChildItem -LiteralPath $OldC -Force -ErrorAction SilentlyContinue)
$topCount = $topEntries.Count
Log (T "旧源文件夹顶层条目数：$topCount" "Old source folder top-level entries: $topCount")

# 5.5) Detect active writes after migration (components ignoring env vars)
$activeCutoff = (Get-Date).AddDays(-7)
$recentTop = @($topEntries | Where-Object { $_.LastWriteTime -ge $activeCutoff })
$recentFiles = @()
if ($recentTop.Count -gt 0) {
    $candidates = @(
        foreach ($entry in $recentTop) {
            if ($entry.PSIsContainer) {
                Get-ChildItem -LiteralPath $entry.FullName -Recurse -Force -File -ErrorAction SilentlyContinue |
                    Where-Object { $_.LastWriteTime -ge $activeCutoff }
            } else {
                $entry
            }
        }
    )
    $recentFiles = @($candidates | Sort-Object LastWriteTime -Descending | Select-Object -First 10)
}
if ($recentFiles.Count -gt 0) {
    Write-Host (T "[cleanup-c][ACTIVE_LEGACY] 旧文件夹中有 $($recentFiles.Count)+ 个文件在过去 7 天内被修改：" "[cleanup-c][ACTIVE_LEGACY] Old folder has $($recentFiles.Count)+ file(s) modified within the last 7 days:") -ForegroundColor Yellow
    foreach ($f in $recentFiles) {
        Write-Host ("[cleanup-c][ACTIVE_LEGACY]   {0}  ({1})" -f $f.FullName, $f.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))
    }
    Write-Host (T "[cleanup-c][ACTIVE_LEGACY] 部分 WorkBuddy 组件忽略配置环境变量，硬编码使用 %USERPROFILE%\.workbuddy。" "[cleanup-c][ACTIVE_LEGACY] Some WorkBuddy components ignore config env vars and hardcode %USERPROFILE%\.workbuddy.") -ForegroundColor Yellow
    Write-Host (T "[cleanup-c][ACTIVE_LEGACY] 清理前请运行 scripts\RUN-ENABLE-JUNCTION.cmd 添加 Junction 回退。" "[cleanup-c][ACTIVE_LEGACY] Run scripts\RUN-ENABLE-JUNCTION.cmd to add a Junction fallback before cleaning.") -ForegroundColor Yellow
    if ($Confirm -and -not $AllowActiveLegacy) {
        Fail (T "检测到旧文件夹中有活动写入。请先添加 Junction 回退（scripts\RUN-ENABLE-JUNCTION.cmd），或若确实要删除这些文件，请传入 -AllowActiveLegacy。" "Active writes detected in the old folder. Add a Junction fallback first (scripts\RUN-ENABLE-JUNCTION.cmd), or pass -AllowActiveLegacy if you deliberately want to delete these files.")
    }
}

if (-not $Confirm) {
    Log (T "扫描模式：未做任何更改。请带 -Confirm（或 -Confirm -Permanent）重新运行以执行清理。" "SCANMODE: no changes made. Re-run with -Confirm (or -Confirm -Permanent) to clean.")
    exit 0
}

Write-Host ''
if ($Permanent) {
    Write-Host (T "警告：永久删除——此操作无法撤销。" "WARNING: PERMANENT DELETE - THIS CANNOT BE UNDONE.") -ForegroundColor Red
    Write-Host (T "以下文件夹将被永久删除，而不是移至回收站：$OldC" "The following folder will be permanently deleted, NOT moved to Recycle Bin: $OldC") -ForegroundColor Red
} else {
    Write-Host (T "警告：上面列出的文件夹将被移至回收站。" "WARNING: The folder listed above will be moved to the Recycle Bin.") -ForegroundColor Yellow
    Write-Host (T "它可以恢复，但只有在清空回收站后 C: 空间才会释放。" "It is recoverable, but C: space is only freed after you empty the Recycle Bin.") -ForegroundColor Yellow
}
$answer = Read-Host (T "输入 YES（大写）以继续" "Type YES (uppercase) to continue")
if ($answer -ne 'YES') {
    Log (T "已取消，未做任何更改。" "Cancelled. Nothing was changed.")
    exit 0
}

$deletedCount = 0
$freedBytes = [long]0
$skipped = New-Object 'System.Collections.Generic.List[string]'
$allFiles = @(Get-ChildItem -LiteralPath $OldC -Recurse -Force -File -ErrorAction SilentlyContinue)
$totalFiles = $allFiles.Count
$lastEmit = [DateTime]::UtcNow

function Emit-Throttled([string]$Phase, [string]$Name) {
    $now = [DateTime]::UtcNow
    if (($deletedCount % 100 -eq 0) -or ($skipped.Count -gt 0) -or (($now - $lastEmit).TotalMilliseconds -ge 250)) {
        Emit-Progress $Phase ($deletedCount + $skipped.Count) $totalFiles $freedBytes $skipped.Count $Name
        $script:lastEmit = $now
    }
}

if ($Permanent) {
    Emit-Progress 'delete' 0 $totalFiles 0 0 ''
    foreach ($file in $allFiles) {
        $done = $false
        for ($attempt = 0; $attempt -lt 4; $attempt++) {
            try {
                if ($file.IsReadOnly) { $file.IsReadOnly = $false }
                $len = $file.Length
                [System.IO.File]::Delete($file.FullName)
                $deletedCount++
                $freedBytes += $len
                $done = $true
                break
            } catch {
                Start-Sleep -Milliseconds 250
            }
        }
        if (-not $done) { $skipped.Add($file.FullName) }
        Emit-Throttled 'delete' $file.Name
    }
    Emit-Progress 'dirs' $totalFiles $totalFiles $freedBytes $skipped.Count ''
    $allDirs = @(Get-ChildItem -LiteralPath $OldC -Recurse -Force -Directory -ErrorAction SilentlyContinue |
                 Sort-Object { $_.FullName.Length } -Descending)
    foreach ($dir in $allDirs) {
        try { [System.IO.Directory]::Delete($dir.FullName, $false) } catch {}
    }
    try { [System.IO.Directory]::Delete($OldC, $false) } catch {}
    Emit-Progress 'done' $totalFiles $totalFiles $freedBytes $skipped.Count ''
} else {
    # Recycle Bin mode: move top-level entries as a whole first (fast, few bin items),
    # falling back to per-file recycle on a locked directory so progress stays live.
    Add-Type -AssemblyName Microsoft.VisualBasic
    Emit-Progress 'recycle' 0 $totalFiles 0 0 ''
    $topEntries = @(Get-ChildItem -LiteralPath $OldC -Force -ErrorAction SilentlyContinue)

    foreach ($entry in $topEntries) {
        $entryFiles = @()
        if ($entry.PSIsContainer) {
            if ($entry.LinkType) {
                try { [System.IO.Directory]::Delete($entry.FullName, $false); continue } catch {}
            }
            $entryFiles = @(Get-ChildItem -LiteralPath $entry.FullName -Recurse -Force -File -ErrorAction SilentlyContinue)
        } else {
            $entryFiles = @($entry)
        }
        $entryBytes = ($entryFiles | Measure-Object -Property Length -Sum).Sum
        if (-not $entryBytes) { $entryBytes = 0 }

        $moved = $false
        try {
            if ($entry.PSIsContainer) {
                [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory(
                    $entry.FullName,
                    [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
                    [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
            } else {
                [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(
                    $entry.FullName,
                    [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
                    [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
            }
            $moved = $true
        } catch {
            $moved = $false
        }

        if ($moved) {
            $deletedCount += $entryFiles.Count
            $freedBytes += [long]$entryBytes
            Emit-Throttled 'recycle' $entry.Name
        } else {
            # Fallback: recycle files individually; a single locked file must not abort cleanup
            foreach ($file in $entryFiles) {
                $fileDone = $false
                for ($attempt = 0; $attempt -lt 3; $attempt++) {
                    try {
                        if ($file.IsReadOnly) { $file.IsReadOnly = $false }
                        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(
                            $file.FullName,
                            [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
                            [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
                        $deletedCount++
                        $freedBytes += $file.Length
                        $fileDone = $true
                        break
                    } catch {
                        Start-Sleep -Milliseconds 200
                    }
                }
                if (-not $fileDone) { $skipped.Add($file.FullName) }
                Emit-Throttled 'recycle' $file.Name
            }
            if ($entry.PSIsContainer -and -not $entry.LinkType) {
                $dirs = @(Get-ChildItem -LiteralPath $entry.FullName -Recurse -Force -Directory -ErrorAction SilentlyContinue |
                          Sort-Object { $_.FullName.Length } -Descending)
                foreach ($dir in $dirs) {
                    try { [System.IO.Directory]::Delete($dir.FullName, $false) } catch {}
                }
                try { [System.IO.Directory]::Delete($entry.FullName, $false) } catch {}
            }
        }
    }
    try { [System.IO.Directory]::Delete($OldC, $false) } catch {}
    Emit-Progress 'done' $totalFiles $totalFiles $freedBytes $skipped.Count ''
}

Log ((T "已处理 {0} 个文件（{1:N2} GB）。" "Processed {0} files ({1:N2} GB).") -f $deletedCount, ($freedBytes / 1GB))
if ($skipped.Count -gt 0) {
    Log (T "已跳过 $($skipped.Count) 个被锁定的文件；请重启后重新运行清理以清除残余：" "Skipped $($skipped.Count) locked file(s); reboot and run cleanup again to remove leftovers:")
    $skipped | Select-Object -First 20 | ForEach-Object { Log (T "  已跳过：$_" "  SKIPPED: $_") }
    Write-Host (T "警告：部分文件仍被锁定。请重启 Windows 后再次运行清理。" "WARNING: Some files remained locked. Reboot Windows and run cleanup again.") -ForegroundColor Yellow
} else {
    if ($Permanent) {
        Log (T "已永久删除：$OldC" "Permanently deleted: $OldC")
        Log (T "完成。空间已立即释放；此操作无法撤销。" "Done. Space is reclaimed immediately; this action cannot be undone.")
    } else {
        Log (T "已移至回收站：$OldC" "Moved to Recycle Bin: $OldC")
        Log (T "完成。请清空回收站以完全释放 C: 空间。" "Done. Empty the Recycle Bin to fully reclaim C: space.")
    }
}
