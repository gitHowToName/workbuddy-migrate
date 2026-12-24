<#
.SYNOPSIS
    Move the migrated WorkBuddy data directory back to its default location,
    undoing the migration performed by migrate.ps1.

.DESCRIPTION
    Unlike rollback.ps1 (which restores a ".bak-<timestamp>" folder), this
    script moves the CURRENT, ACTIVE data directory (pointed to by
    WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR) back to the default location
    using "same-volume staging + atomic rename":

      1. Preflight: WorkBuddy stopped; source is a real directory; target is
         either absent or a Junction pointing to the source (never a real
         directory); source and target do not contain each other; free space
         on the target drive >= source size + 64 MB.
      2. robocopy source -> "<target parent>\<target name>.restoring-<timestamp>"
         (for the default location this is %USERPROFILE%\.workbuddy.restoring-<timestamp>),
         on the same volume as the official location. Flags:
         /E /COPY:DAT /DCOPY:DAT /XJ /XO /R:1 /W:1 (exit code < 8 required).
      3. Full staged verification: relative paths, file lengths, existence,
         directory set equality, and a full read of every staged file. Any
         failure aborts with the live configuration completely untouched.
      4. Only after verification: remove WORKBUDDY_CONFIG_DIR /
         CODEBUDDY_CONFIG_DIR and remove the Junction at the target using
         non-recursive [System.IO.Directory]::Delete($path, $false) so the
         data on the target drive is NEVER deleted.
      5. Atomic same-volume rename of the staging directory to the official
         location.
      6. If steps 4 or 5 fail: rebuild the original Junction and restore the
         environment variables, returning to the pre-move state. Always
         broadcasts WM_SETTINGCHANGE.
      7. The original copy on the other drive is intentionally kept; delete
         it yourself once the restored installation is confirmed healthy.

    A log is appended to %TEMP%\workbuddy-migrate.log.

.PARAMETER Source
    Current active data directory. Defaults to WORKBUDDY_CONFIG_DIR, falling
    back to CODEBUDDY_CONFIG_DIR (user scope).

.PARAMETER Target
    Location to move the data back to. Defaults to %USERPROFILE%\.workbuddy.

.PARAMETER Confirm
    Perform the move. Without this switch the script only scans and reports.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File restore-default.ps1
    powershell -ExecutionPolicy Bypass -File restore-default.ps1 -Confirm
    powershell -ExecutionPolicy Bypass -File restore-default.ps1 -Source 'D:\WorkBuddyData\.workbuddy' -Confirm

.NOTES
    Version: 1.0
#>

param(
    [string]$Source = '',
    [string]$Target = '',
    [switch]$Confirm,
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

$LogFile = Join-Path $env:TEMP 'workbuddy-migrate.log'
$StateFile = Join-Path $env:TEMP 'workbuddy-migrate-state.json'
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

function Normalize-Path([string]$p) {
    if ([string]::IsNullOrWhiteSpace($p)) { return '' }
    $p = $p.Trim().Trim('"')
    if ($p.StartsWith('\\?\UNC\', [StringComparison]::OrdinalIgnoreCase)) {
        $p = '\\' + $p.Substring(8)
    } elseif ($p.StartsWith('\\?\', [StringComparison]::OrdinalIgnoreCase)) {
        $p = $p.Substring(4)
    }
    $full = [System.IO.Path]::GetFullPath($p)
    if ($full.Length -gt 3) { $full = $full.TrimEnd('\') }
    return $full
}

function Log([string]$msg) {
    $line = "[restore-default] $msg"
    Write-Host $line
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 -ErrorAction Stop } catch {}
}

function Fail([string]$msg) {
    $line = "[restore-default][ERROR] $msg"
    Write-Host $line -ForegroundColor Red
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 -ErrorAction Stop } catch {}
    exit 1
}

function Test-IsLinkItem([object]$item) {
    if ($null -eq $item) { return $false }
    return [bool]($item.LinkType -or (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0))
}

function Test-PathInside([string]$child, [string]$parent) {
    if ($child -eq $parent) { return $true }
    return $child.StartsWith(($parent.TrimEnd('\') + '\'), [StringComparison]::OrdinalIgnoreCase)
}

function Assert-WorkBuddyStopped([string]$stage) {
    $procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessName -like '*WorkBuddy*' -or $_.ProcessName -like '*workbuddy*'
    })
    if ($procs.Count -gt 0) {
        Fail (T "[$stage] WorkBuddy 仍在运行（$($procs.Count) 个进程：$(($procs.ProcessName | Select-Object -Unique) -join ', ')）。请完全关闭后重新运行。" "[$stage] WorkBuddy is still running ($($procs.Count) processes: $(($procs.ProcessName | Select-Object -Unique) -join ', ')). Close it completely and run again.")
    }
    $helpers = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessName -like '*browser-extension-native-host*'
    })
    if ($helpers.Count -gt 0) {
        Log (T "[$stage] 警告：browser-extension-native-host.exe 仍在运行；它不会写入 WorkBuddy 数据。" "[$stage] WARNING: browser-extension-native-host.exe is still active; it does not write WorkBuddy data.")
    }
    Log (T "[$stage] 未检测到 WorkBuddy 核心进程。正常。" "[$stage] No WorkBuddy core process detected. OK.")
}

function Broadcast-EnvironmentChange {
    if (-not ('Win32WB.RestoreBroadcast' -as [type])) {
        Add-Type -Namespace Win32WB -Name RestoreBroadcast -MemberDefinition @'
[DllImport("user32.dll", SetLastError=true, CharSet=CharSet.Auto)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, IntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out IntPtr lpdwResult);
'@
    }
    $res = [IntPtr]::Zero
    [void][Win32WB.RestoreBroadcast]::SendMessageTimeout([IntPtr]0xFFFF, 0x001A, [IntPtr]::Zero, 'Environment', 0x0002, 3000, [ref]$res)
}

# Remove only our own staging directory; never follow links.
function Remove-StagingDirectory([string]$path) {
    if ([string]::IsNullOrWhiteSpace($path) -or -not (Test-Path -LiteralPath $path)) { return }
    try {
        $root = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if (Test-IsLinkItem $root) {
            [System.IO.Directory]::Delete($path, $false)
            return
        }
        $entries = @(Get-ChildItem -LiteralPath $path -Recurse -Force -ErrorAction Stop)
        $files = @($entries | Where-Object { -not $_.PSIsContainer })
        $dirs = @($entries | Where-Object { $_.PSIsContainer } | Sort-Object { $_.FullName.Length } -Descending)
        foreach ($f in $files) {
            if (Test-IsLinkItem $f) { continue }
            try {
                if ($f.IsReadOnly) { $f.IsReadOnly = $false }
                [System.IO.File]::Delete($f.FullName)
            } catch {}
        }
        foreach ($d in $dirs) {
            if (Test-IsLinkItem $d) { continue }
            try { [System.IO.Directory]::Delete($d.FullName, $false) } catch {}
        }
        [System.IO.Directory]::Delete($path, $false)
        Log (T "已移除暂存目录：$path" "Removed staging directory: $path")
    } catch {
        Log (T "警告：无法完全移除暂存目录 '$path'：$($_.Exception.Message)" "WARNING: could not fully remove staging directory '$path': $($_.Exception.Message)")
    }
}

try { Add-Content -LiteralPath $LogFile -Value (T "=== WorkBuddy restore-default 已启动 $(Get-Date) ===" "=== WorkBuddy restore-default started $(Get-Date) ===") -Encoding UTF8 } catch {}

$origWB = [Environment]::GetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', 'User')
$origCB = [Environment]::GetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', 'User')

Log (T "========== 预检 ==========" "========== Preflight ==========")
Assert-WorkBuddyStopped 'preflight'

if (-not [string]::IsNullOrWhiteSpace($origWB) -and -not [string]::IsNullOrWhiteSpace($origCB) -and
    -not [string]::Equals([System.IO.Path]::GetFullPath($origWB),
                          [System.IO.Path]::GetFullPath($origCB),
                          [StringComparison]::OrdinalIgnoreCase)) {
    Fail (T "WORKBUDDY_CONFIG_DIR 与 CODEBUDDY_CONFIG_DIR 指向不同目录。恢复前请先解决冲突。" "WORKBUDDY_CONFIG_DIR and CODEBUDDY_CONFIG_DIR point to different directories. Resolve the conflict before restoring.")
}
if ([string]::IsNullOrWhiteSpace($Source)) {
    $srcFromEnv = if (-not [string]::IsNullOrWhiteSpace($origWB)) { $origWB } else { $origCB }
    if ([string]::IsNullOrWhiteSpace($srcFromEnv)) {
        Fail (T "未指定 -Source，且 WORKBUDDY_CONFIG_DIR 与 CODEBUDDY_CONFIG_DIR 均未设置。请传入 -Source <current data directory>。" "No -Source given and neither WORKBUDDY_CONFIG_DIR nor CODEBUDDY_CONFIG_DIR is set. Pass -Source <current data directory>.")
    }
    $Src = Normalize-Path $srcFromEnv
} else {
    $Src = Normalize-Path $Source
}

$Tgt = if ([string]::IsNullOrWhiteSpace($Target)) { Normalize-Path (Join-Path $env:USERPROFILE '.workbuddy') } else { Normalize-Path $Target }
Log (T "源目录（当前活动数据）：$Src" "Source (current active data): $Src")
Log (T "目标目录（默认位置）   ：$Tgt" "Target (default location)   : $Tgt")

if (-not (Test-Path -LiteralPath $Src)) {
    Fail (T "源目录不存在：$Src" "Source directory does not exist: $Src")
}
$srcItem = Get-Item -LiteralPath $Src -Force
if (-not $srcItem.PSIsContainer) { Fail (T "源路径不是目录：$Src" "Source is not a directory: $Src") }
if (Test-IsLinkItem $srcItem) {
    Fail (T "源目录是链接（$($srcItem.LinkType)），不是真实数据目录。已中止。" "Source is a link ($($srcItem.LinkType)), not a real data directory. Aborting.")
}

if ((Test-PathInside -child $Src -parent $Tgt) -or (Test-PathInside -child $Tgt -parent $Src)) {
    Fail (T "源目录与目标目录不能相同，也不能互相包含。" "Source and target must not be the same directory or contain each other.")
}

$targetIsJunction = $false
if (Test-Path -LiteralPath $Tgt) {
    $tgtItem = Get-Item -LiteralPath $Tgt -Force
    if (-not (Test-IsLinkItem $tgtItem)) {
        Fail (T "'$Tgt' 处存在真实目录。拒绝覆盖；请先手动检查。" "A real directory exists at '$Tgt'. Refusing to overwrite it; inspect it manually first.")
    }
    if ($tgtItem.LinkType -ne 'Junction') {
        Fail (T "'$Tgt' 是 $($tgtItem.LinkType)，不是 Junction。拒绝自动移除。" "'$Tgt' is a $($tgtItem.LinkType), not a Junction. Refusing to remove it automatically.")
    }
    $targetIsJunction = $true
    $linkTarget = $tgtItem.Target
    $linkTargetStr = if ($linkTarget -is [array]) { [string]$linkTarget[0] } else { [string]$linkTarget }
    if (-not [string]::IsNullOrWhiteSpace($linkTargetStr)) {
        $linkTargetFull = Normalize-Path $linkTargetStr
        if ($linkTargetFull -ne $Src) {
            Fail (T "'$Tgt' 处的 Junction 指向 '$linkTargetFull'，而非 '$Src'。拒绝移除。" "Junction at '$Tgt' points to '$linkTargetFull', not to '$Src'. Refusing to remove it.")
        }
    }
    Log (T "目标是已有 Junction（将以非递归方式移除）：$Tgt -> $linkTargetStr" "Target is an existing Junction (will be removed non-recursively): $Tgt -> $linkTargetStr")
} else {
    Log (T "目标位置尚不存在（无需移除 Junction）。" "Target location does not exist yet (no Junction to remove).")
}

# Enumerate source (never follow reparse points) and check free space
$srcEntries = @(Get-ChildItem -LiteralPath $Src -Recurse -Force -ErrorAction Stop)
$srcFiles = @($srcEntries | Where-Object { (-not $_.PSIsContainer) -and (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) })
$srcDirs = @($srcEntries | Where-Object { $_.PSIsContainer -and (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) })
$linkCount = $srcEntries.Count - $srcFiles.Count - $srcDirs.Count
$srcBytes = 0L
foreach ($f in $srcFiles) { $srcBytes += $f.Length }
if ($linkCount -gt 0) {
    Log (T "警告：源目录内 $linkCount 个重解析点已被 /XJ 跳过，不会复制。" "WARNING: $linkCount reparse point(s) inside the source are skipped by /XJ and will not be copied.")
}

$targetDrive = (Split-Path -Qualifier $Tgt).TrimEnd(':')
$driveRoot = "${targetDrive}:\"
if (-not (Test-Path -LiteralPath $driveRoot)) {
    Fail (T "找不到目标驱动器 $driveRoot。" "Target drive $driveRoot was not found.")
}
$freeTarget = (Get-PSDrive -Name $targetDrive).Free
$needed = $srcBytes + 64MB
Log ((T "源目录大小：{0:N2} GB（{1} 个文件，{2} 个目录）；{3} 可用空间：{4:N2} GB" "Source size: {0:N2} GB ({1} files, {2} dirs); free on {3}: {4:N2} GB") -f ($srcBytes / 1GB), $srcFiles.Count, $srcDirs.Count, $driveRoot, ($freeTarget / 1GB))
if ($freeTarget -lt $needed) {
    Fail ((T "目标驱动器 {0} 剩余 {1:N2} GB，但至少需要 {2:N2} GB（源目录大小 + 64 MB）。" "Target drive {0} has {1:N2} GB free, but at least {2:N2} GB (source size + 64 MB) is required.") -f $driveRoot, ($freeTarget / 1GB), ($needed / 1GB))
}

$tgtParent = Split-Path -Parent $Tgt
$tgtLeaf = Split-Path -Leaf $Tgt
$Stage = Join-Path $tgtParent ("{0}.restoring-{1}" -f $tgtLeaf, $Stamp)
if (Test-Path -LiteralPath $Stage) {
    Fail (T "暂存目录已存在；拒绝覆盖：$Stage" "Staging directory already exists; refusing to overwrite: $Stage")
}
Log (T "暂存目录（与目标同卷）：$Stage" "Staging directory (same volume as target): $Stage")

if (-not $Confirm) {
    Log (T "扫描模式：未做任何更改。请带 -Confirm 重新运行以将数据移回默认位置。" "SCANMODE: no changes made. Re-run with -Confirm to move the data back to the default location.")
    exit 0
}

Write-Host ''
Write-Host (T "警告：这将把当前活动的 WorkBuddy 数据移回默认位置。" "WARNING: This will move the active WorkBuddy data back to the default location.") -ForegroundColor Yellow
Write-Host (T "  从 ：$Src" "  From : $Src") -ForegroundColor Yellow
Write-Host (T "  到 ：$Tgt" "  To   : $Tgt") -ForegroundColor Yellow
$answer = Read-Host (T "输入 YES（大写）以继续" "Type YES (uppercase) to continue")
if ($answer -ne 'YES') {
    Log (T "已取消，未做任何更改。" "Cancelled. Nothing was changed.")
    exit 0
}

Log (T "========== 暂存复制（robocopy） ==========" "========== Stage copy (robocopy) ==========")
& robocopy $Src $Stage /E /COPY:DAT /DCOPY:DAT /XJ /XO /R:1 /W:1 /NFL /NDL /NP
$rc = $LASTEXITCODE
if ($rc -ge 8) {
    Remove-StagingDirectory $Stage
    Fail (T "robocopy 失败，退出码 $rc。当前有效配置未被改动；暂存副本已移除。" "robocopy failed with exit code $rc. Live configuration was not touched; staging copy removed.")
}
Log (T "robocopy 完成，退出码 $rc（0-7 表示成功）。" "robocopy finished with code $rc (0-7 means success).")

Log (T "========== 暂存校验 ==========" "========== Staged verification ==========")
$stageEntries = @(Get-ChildItem -LiteralPath $Stage -Recurse -Force -ErrorAction Stop)
$stageFiles = @($stageEntries | Where-Object { (-not $_.PSIsContainer) -and (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) })
$stageDirs = @($stageEntries | Where-Object { $_.PSIsContainer -and (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) })

$srcFileMap = @{}
$srcDirSet = @{}
foreach ($f in $srcFiles) {
    $rel = $f.FullName.Substring($Src.Length + 1)
    $srcFileMap[$rel] = $f.Length
}
foreach ($d in $srcDirs) {
    $rel = $d.FullName.Substring($Src.Length + 1)
    $srcDirSet[$rel] = $true
}

if ($stageFiles.Count -ne $srcFileMap.Count -or $stageDirs.Count -ne $srcDirSet.Count) {
    Remove-StagingDirectory $Stage
    Fail (T "校验失败：暂存文件/目录数（$($stageFiles.Count)/$($stageDirs.Count)）与源目录（$($srcFileMap.Count)/$($srcDirSet.Count)）不一致。当前有效配置未被改动。" "Verification failed: staged file/dir counts ($($stageFiles.Count)/$($stageDirs.Count)) differ from source ($($srcFileMap.Count)/$($srcDirSet.Count)). Live configuration was not touched.")
}

$verified = 0
foreach ($f in $stageFiles) {
    $rel = $f.FullName.Substring($Stage.Length + 1)
    if (-not $srcFileMap.ContainsKey($rel)) {
        Remove-StagingDirectory $Stage
        Fail (T "校验失败：暂存副本中出现意外文件：$rel。当前有效配置未被改动。" "Verification failed: unexpected file in staged copy: $rel. Live configuration was not touched.")
    }
    if ($f.Length -ne $srcFileMap[$rel]) {
        Remove-StagingDirectory $Stage
        Fail (T "校验失败：'$rel' 长度不匹配（$($f.Length) 与 $($srcFileMap[$rel])）。当前有效配置未被改动。" "Verification failed: length mismatch for '$rel' ($($f.Length) vs $($srcFileMap[$rel])). Live configuration was not touched.")
    }
    try {
        $stream = [System.IO.File]::OpenRead($f.FullName)
        try { $stream.CopyTo([System.IO.Stream]::Null) } finally { $stream.Dispose() }
    } catch {
        Remove-StagingDirectory $Stage
        Fail (T "校验失败：无法读取暂存文件 '$rel'：$($_.Exception.Message)。当前有效配置未被改动。" "Verification failed: could not read staged file '$rel': $($_.Exception.Message). Live configuration was not touched.")
    }
    $verified++
}
foreach ($d in $stageDirs) {
    $rel = $d.FullName.Substring($Stage.Length + 1)
    if (-not $srcDirSet.ContainsKey($rel)) {
        Remove-StagingDirectory $Stage
        Fail (T "校验失败：暂存副本中出现意外目录：$rel。当前有效配置未被改动。" "Verification failed: unexpected directory in staged copy: $rel. Live configuration was not touched.")
    }
}
Log (T "暂存校验通过（$verified 个文件、$($stageDirs.Count) 个目录匹配且可读）。" "Staged verification OK ($verified files, $($stageDirs.Count) directories matched and readable).")

Log (T "========== 切换 ==========" "========== Switch over ==========")
Assert-WorkBuddyStopped 'switch-over'

# Final re-check of both ends immediately before touching the live configuration
if (Test-IsLinkItem (Get-Item -LiteralPath $Src -Force)) {
    Fail (T "复制期间源目录变成了链接。已中止；当前有效配置未被改动。" "Source became a link during the copy. Aborting; live configuration was not touched.")
}
if (Test-Path -LiteralPath $Tgt) {
    $tgtNow = Get-Item -LiteralPath $Tgt -Force
    if (-not (Test-IsLinkItem $tgtNow)) {
        Fail (T "'$Tgt' 处出现了真实目录。已中止；当前有效配置未被改动。" "A real directory appeared at '$Tgt'. Aborting; live configuration was not touched.")
    }
}

$envChanged = $false
$junctionRemoved = $false
try {
    Log (T "正在移除用户环境变量 WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR..." "Removing user environment variables WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR...")
    [Environment]::SetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', $null, 'User')
    [Environment]::SetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', $null, 'User')
    $envChanged = $true

    if ($targetIsJunction) {
        # Non-recursive delete of the Junction only; NEVER delete the target drive data.
        Log (T "正在移除 '$Tgt' 处的 Junction（非递归；目标数据未受影响）..." "Removing Junction at '$Tgt' (non-recursive; target data untouched)...")
        [System.IO.Directory]::Delete($Tgt, $false)
        $junctionRemoved = $true
    }

    # Same-volume atomic rename of the verified staging directory
    Log (T "原子重命名：$Stage -> $Tgt" "Atomic rename: $Stage -> $Tgt")
    [System.IO.Directory]::Move($Stage, $Tgt)
    if (-not (Test-Path -LiteralPath $Tgt -PathType Container)) {
        throw (T "重命名后未找到正式位置" "official location was not found after the rename")
    }
} catch {
    $err = $_.Exception.Message
    Log (T "切换失败：$err。正在恢复之前的状态..." "Switch-over failed: $err. Restoring the previous state...")
    if ($junctionRemoved -and -not (Test-Path -LiteralPath $Tgt)) {
        try {
            New-Item -ItemType Junction -Path $Tgt -Target $Src -ErrorAction Stop | Out-Null
            Log (T "已重建 Junction：$Tgt -> $Src" "Junction rebuilt: $Tgt -> $Src")
        } catch {
            Log (T "警告：无法在 '$Tgt' 重建 Junction。请手动重建（mklink /J）。" "WARNING: could not rebuild Junction at '$Tgt'. Recreate it manually (mklink /J).")
        }
    }
    if ($envChanged) {
        try {
            [Environment]::SetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', $origWB, 'User')
            [Environment]::SetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', $origCB, 'User')
            Log (T "环境变量已恢复。" "Environment variables restored.")
        } catch {
            Log (T "警告：无法恢复环境变量。" "WARNING: could not restore environment variables.")
        }
    }
    try {
        Broadcast-EnvironmentChange
        Log (T "已发送 WM_SETTINGCHANGE 广播。" "WM_SETTINGCHANGE broadcast sent.")
    } catch {
        Log (T "已跳过 WM_SETTINGCHANGE 广播（请重启 Windows 以使环境变量生效）。" "WM_SETTINGCHANGE broadcast skipped (restart Windows to apply environment changes).")
    }
    Remove-StagingDirectory $Stage
    Fail (T "无法将数据移回 '$Tgt'：$err。已尽可能恢复之前的状态；'$Src' 上的活动数据从未被修改。" "Failed to move data back to '$Tgt': $err. Previous state restored as far as possible; active data on '$Src' was never modified.")
}

try {
    Broadcast-EnvironmentChange
    Log (T "已发送 WM_SETTINGCHANGE 广播。" "WM_SETTINGCHANGE broadcast sent.")
} catch {
    Log (T "已跳过 WM_SETTINGCHANGE 广播（请重启 Windows 以使环境变量生效）。" "WM_SETTINGCHANGE broadcast skipped (restart Windows to apply environment changes).")
}

# Remove stale migration state record so it is not misread later
if (Test-Path -LiteralPath $StateFile) {
    try { Remove-Item -LiteralPath $StateFile -Force -ErrorAction Stop; Log (T "已移除过期的状态记录：$StateFile" "Removed stale state record: $StateFile") } catch {}
}

Log (T "========== 完成 ==========" "========== DONE ==========")
Write-Host (T "已成功恢复到默认位置。" "Restore to the default location finished successfully.") -ForegroundColor Green
Write-Host (T "默认位置     ：$Tgt" "Default location : $Tgt")
Write-Host (T "原始副本     ：$Src（有意保留；确认恢复后的安装正常后请自行删除）" "Original copy    : $Src (kept intentionally; delete it yourself once the restored installation is confirmed)")
Write-Host (T "日志             ：$LogFile" "Log              : $LogFile")
