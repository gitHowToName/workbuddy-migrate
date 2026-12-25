<#
.SYNOPSIS
    Clean up "<leaf>.bak-*" backup folders created by full-mode migration.

.DESCRIPTION
    SAFETY GUARDRAILS (all must pass before anything is touched):
      - WorkBuddy core must be COMPLETELY closed.
      - Active config env var must point to a healthy new data directory
        (11 critical items present), so the backup is no longer needed.
      - Only targets folders named "<leaf>.bak-*" in the source parent folder,
        and refuses to touch reparse points.
      - Defaults to SCAN only. -Confirm plus typing YES is required to act.
      - Default action moves to Recycle Bin; -Permanent immediately deletes
        (irreversible, requires YES) and emits live PROGRESS| lines.

    Progress format:
      PROGRESS|phase=<phase>|deleted=<count>|total=<count>|freed=<bytes>|skipped=<count>|name=<file>

.NOTES
    Version: 2.0 (health guardrails, live progress, optional permanent delete)
#>

param(
    [string]$Source = '',
    [switch]$Confirm,
    [switch]$Permanent,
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

function Log([string]$msg) { Write-Host "[cleanup] $msg" }
function Fail([string]$msg) {
    Write-Host "[cleanup][ERROR] $msg" -ForegroundColor Red
    exit 1
}
function Get-ActiveConfigDir {
    $v1 = [Environment]::GetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', 'User')
    if (-not [string]::IsNullOrWhiteSpace($v1)) { return $v1 }
    return [Environment]::GetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', 'User')
}
function Emit-Progress([string]$Phase, [long]$Deleted, [long]$Total, [long]$Freed, [long]$Skipped, [string]$Name = '') {
    $safeName = ($Name -replace '[|]', '_')
    Write-Output ("PROGRESS|phase={0}|deleted={1}|total={2}|freed={3}|skipped={4}|name={5}" -f $Phase, $Deleted, $Total, $Freed, $Skipped, $safeName)
}

$Src = $(if ([string]::IsNullOrWhiteSpace($Source)) { Join-Path $env:USERPROFILE '.workbuddy' } else { $Source.Trim().Trim('"') })
$srcParent = Split-Path -Parent $Src
$srcLeaf = Split-Path -Leaf $Src

Log (T "========== 安全护栏 ==========" "========== Safety guardrails ==========")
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

$targets = @(Get-ChildItem -LiteralPath $srcParent -Directory -Force -Filter "$srcLeaf.bak-*" -ErrorAction SilentlyContinue |
             Where-Object { -not $_.LinkType })
if ($targets.Count -eq 0) {
    Log (T "未找到 $srcLeaf.bak-* 备份文件夹。无需清理。" "No $srcLeaf.bak-* backup folders found. Nothing to clean.")
    exit 0
}

$active = Get-ActiveConfigDir
if ([string]::IsNullOrWhiteSpace($active)) {
    Fail (T "未找到活动配置环境变量。迁移未生效时拒绝删除备份。" "No active config environment variable found. Refusing to delete backups while migration is not active.")
}
$activeFull = [System.IO.Path]::GetFullPath($active)
$srcFull = [System.IO.Path]::GetFullPath($Src)
if ($activeFull -eq $srcFull) {
    Fail (T "活动配置环境变量指向 '$Src' 本身；迁移似乎未生效。拒绝删除备份。" "Active config env var points to '$Src' itself; migration does not appear active. Refusing to delete backups.")
}
$critical = @('settings.json', 'workbuddy.db', 'auth', 'skills', 'plugins',
              'memory', 'sessions', 'projects', 'cache', 'binaries', 'user-state.json')
$missing = @()
foreach ($name in $critical) {
    if (-not (Test-Path -LiteralPath (Join-Path $activeFull $name))) {
        $missing += $name
    }
}
if ($missing.Count -gt 0) {
    Fail (T "活动数据目录 '$activeFull' 缺少关键项：$($missing -join ', ')。拒绝删除备份。" "Active data directory '$activeFull' is missing critical items: $($missing -join ', '). Refusing to delete backups.")
}
foreach ($bak in $targets) {
    $bakFull = [System.IO.Path]::GetFullPath($bak.FullName)
    if ($activeFull -eq $bakFull -or $activeFull.StartsWith(($bakFull + '\'), [StringComparison]::OrdinalIgnoreCase)) {
        Fail (T "活动配置环境变量指向备份文件夹 '$bakFull' 内。拒绝删除备份。" "Active config env var points inside a backup folder '$bakFull'. Refusing to delete backups.")
    }
}
if (Test-Path -LiteralPath $Src) {
    $srcItem = Get-Item -LiteralPath $Src -Force
    if (-not $srcItem.LinkType) {
        Fail (T "'$Src' 处仍存在真实目录。在确认 Junction 切换完成前拒绝删除备份。" "A real directory still exists at '$Src'. Refusing to delete backups until the junction switch-over is confirmed.")
    }
    if ($srcItem.LinkType -ne 'Junction') {
        Fail (T "'$Src' 是 $($srcItem.LinkType)，不是 Junction。拒绝删除备份。" "'$Src' is a $($srcItem.LinkType), not a Junction. Refusing to delete backups.")
    }
    $linkTarget = @($srcItem.Target)[0]
    $linkTargetNorm = $linkTarget
    if (-not [string]::IsNullOrWhiteSpace($linkTargetNorm)) {
        if ($linkTargetNorm.StartsWith('\\?\UNC\', [StringComparison]::OrdinalIgnoreCase)) {
            $linkTargetNorm = '\\' + $linkTargetNorm.Substring(8)
        } elseif ($linkTargetNorm.StartsWith('\\?\', [StringComparison]::OrdinalIgnoreCase)) {
            $linkTargetNorm = $linkTargetNorm.Substring(4)
        }
        $linkTargetNorm = [System.IO.Path]::GetFullPath($linkTargetNorm)
    }
    if ([string]::IsNullOrWhiteSpace($linkTargetNorm) -or
        -not [string]::Equals($linkTargetNorm, $activeFull, [StringComparison]::OrdinalIgnoreCase)) {
        Fail (T "'$Src' 处的 Junction 指向 '$linkTarget'，而非活动数据目录 '$activeFull'。拒绝删除备份。" "Junction at '$Src' points to '$linkTarget', not to the active data directory '$activeFull'. Refusing to delete backups.")
    }
}
Log (T "活动数据目录健康：$activeFull" "Active data directory healthy: $activeFull")

Log (T "找到以下备份文件夹：" "Found the following backup folders:")
$totalBytes = [long]0
foreach ($t in $targets) {
    $bytes = (Get-ChildItem -LiteralPath $t.FullName -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
    if (-not $bytes) { $bytes = 0 }
    $totalBytes += [long]$bytes
    Log ((T "  {0}   [{1:N2} GB]" "  {0}   [{1:N2} GB]") -f $t.FullName, ($bytes / 1GB))
}
Log ((T "合计：{0} 个文件夹，{1:N2} GB" "Total: {0} folder(s), {1:N2} GB") -f $targets.Count, ($totalBytes / 1GB))

if (-not $Confirm) {
    Log (T "扫描模式：未做任何更改。请带 -Confirm（或 -Confirm -Permanent）重新运行以执行清理。" "SCANMODE: no changes made. Re-run with -Confirm (or -Confirm -Permanent) to clean.")
    exit 0
}

Write-Host ''
if ($Permanent) {
    Write-Host (T "警告：永久删除——此操作无法撤销。" "WARNING: PERMANENT DELETE - THIS CANNOT BE UNDONE.") -ForegroundColor Red
} else {
    Write-Host (T "警告：上面列出的文件夹将被移至回收站。" "WARNING: The folders listed above will be moved to the Recycle Bin.") -ForegroundColor Yellow
    Write-Host (T "它们可以恢复，但只有在清空回收站后 C: 空间才会完全释放。" "They are recoverable, but C: space is only fully freed after you empty it.") -ForegroundColor Yellow
}
$answer = Read-Host (T "输入 YES（大写）以继续" "Type YES (uppercase) to continue")
if ($answer -ne 'YES') {
    Log (T "已取消，未做任何更改。" "Cancelled. Nothing was changed.")
    exit 0
}

$allFiles = @()
foreach ($t in $targets) {
    $allFiles += @(Get-ChildItem -LiteralPath $t.FullName -Recurse -Force -File -ErrorAction SilentlyContinue)
}
$totalFiles = $allFiles.Count
$deletedCount = 0
$freedBytes = [long]0
$skipped = New-Object 'System.Collections.Generic.List[string]'
$progressPhase = if ($Permanent) { 'delete' } else { 'recycle' }
Emit-Progress $progressPhase 0 $totalFiles 0 0 ''
$lastEmit = [DateTime]::UtcNow

foreach ($file in $allFiles) {
    $done = $false
    for ($attempt = 0; $attempt -lt 4; $attempt++) {
        try {
            if ($file.IsReadOnly) { $file.IsReadOnly = $false }
            $len = $file.Length
            if ($Permanent) {
                [System.IO.File]::Delete($file.FullName)
            } else {
                Add-Type -AssemblyName Microsoft.VisualBasic
                [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(
                    $file.FullName,
                    [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
                    [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
            }
            $deletedCount++
            $freedBytes += $len
            $done = $true
            break
        } catch {
            Start-Sleep -Milliseconds 200
        }
    }
    if (-not $done) { $skipped.Add($file.FullName) }
    $now = [DateTime]::UtcNow
    if (($deletedCount % 100 -eq 0) -or ($skipped.Count -gt 0) -or (($now - $lastEmit).TotalMilliseconds -ge 250)) {
        Emit-Progress $progressPhase ($deletedCount + $skipped.Count) $totalFiles $freedBytes $skipped.Count $file.Name
        $lastEmit = $now
    }
}

foreach ($t in $targets) {
    $dirs = @(Get-ChildItem -LiteralPath $t.FullName -Recurse -Force -Directory -ErrorAction SilentlyContinue |
              Sort-Object { $_.FullName.Length } -Descending)
    foreach ($dir in $dirs) {
        try { [System.IO.Directory]::Delete($dir.FullName, $false) } catch {}
    }
    try { [System.IO.Directory]::Delete($t.FullName, $false) } catch {}
}
Emit-Progress 'done' $totalFiles $totalFiles $freedBytes $skipped.Count ''

Log ((T "已处理 {0} 个文件（{1:N2} GB）。" "Processed {0} files ({1:N2} GB).") -f $deletedCount, ($freedBytes / 1GB))
if ($skipped.Count -gt 0) {
    Log (T "已跳过 $($skipped.Count) 个被锁定的文件；请重启后重新运行清理。" "Skipped $($skipped.Count) locked file(s); reboot and run cleanup again.")
    $skipped | Select-Object -First 20 | ForEach-Object { Log (T "  已跳过：$_" "  SKIPPED: $_") }
} elseif ($Permanent) {
    Log (T "完成。已永久删除 $($targets.Count) 个备份文件夹。" "Done. $($targets.Count) backup folder(s) permanently deleted.")
} else {
    Log (T "完成。已将 $($targets.Count) 个备份文件夹移至回收站；清空回收站以释放空间。" "Done. $($targets.Count) backup folder(s) moved to Recycle Bin; empty it to reclaim space.")
}
