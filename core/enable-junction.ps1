<#
.SYNOPSIS
    Redirect the legacy %USERPROFILE%\.workbuddy path to the new WorkBuddy
    data directory using an NTFS Junction, for components that hardcode the
    old path even when WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR already
    point to the new drive.

.DESCRIPTION
    Environment-variable migration leaves the legacy path unused by some
    components, so they recreate %USERPROFILE%\.workbuddy and keep writing
    there (logs, local-models, browser-runtime). This script merges anything
    new in that legacy folder back into the active data directory, then
    replaces the legacy folder with a Junction pointing to the active data
    directory. All components then transparently read/write the new drive.

    Workflow:
      1. Preflight: WorkBuddy core processes must be fully stopped (helper
         browser-extension-native-host only triggers a warning); target must
         exist with all 11 critical items; source must be an existing real
         directory (not a link); source and target must not be identical or
         nested; target drive free space >= source size + 64 MB.
      2. Merge: robocopy /E /COPY:DAT /DCOPY:DAT /XJ /XO /R:1 /W:1 from
         source to target (exit code < 8 required). /XO protects newer files
         in the target; /XJ skips reparse points.
      3. Verification: every non-reparse source file must exist in the target
         with length >= source length. Any mismatch aborts with source intact.
      4. Rename source to "<srcLeaf>.bak-junction-<timestamp>" in the same
         directory (Rename-Item can only rename within one directory).
      5. Create the Junction with "cmd /c mklink /J" (PowerShell 5.1 has no
         built-in CreateJunction), then verify LinkType and resolved Target.
      6. Auto-rollback: any failure in steps 4 or 5 restores the original
         folder name (and removes an invalid Junction non-recursively),
         leaving the environment exactly as it was.
      7. On success the .bak-junction-* folder is intentionally KEPT. Run
         scripts\RUN-CLEANUP.cmd only after confirming WorkBuddy is stable.
         Environment variables are never changed; WM_SETTINGCHANGE is
         broadcast nevertheless.

    A log is appended to %TEMP%\workbuddy-migrate.log.

.PARAMETER Source
    Legacy folder to redirect. Defaults to %USERPROFILE%\.workbuddy.

.PARAMETER Target
    Active WorkBuddy data directory. Defaults to the user-scope
    WORKBUDDY_CONFIG_DIR, falling back to CODEBUDDY_CONFIG_DIR.

.PARAMETER Confirm
    Required to actually perform the change. Without this switch the script
    is read-only and reports preflight results plus pending merge size.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File enable-junction.ps1
    powershell -ExecutionPolicy Bypass -File enable-junction.ps1 -Confirm
    powershell -ExecutionPolicy Bypass -File enable-junction.ps1 -Source (Join-Path $env:USERPROFILE '.workbuddy') -Target 'D:\WorkBuddyData\.workbuddy' -Confirm

.NOTES
    Version: 1.0
    PowerShell 5.1 compatible. Junctions are removed only with
    [System.IO.Directory]::Delete($path, $false); recursive deletion is never used.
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
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$CriticalItems = @('settings.json', 'workbuddy.db', 'auth', 'skills', 'plugins',
                   'memory', 'sessions', 'projects', 'cache', 'binaries', 'user-state.json')
$MinFreeBytes = 64MB

function Normalize-Path([string]$p) {
    if ([string]::IsNullOrWhiteSpace($p)) { return '' }
    $p = $p.Trim().Trim('"')
    # Junction targets may carry the \\?\ extended-length prefix, which
    # PowerShell 5.1 GetFullPath/Test-Path cannot compare against normal paths.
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
    $line = "[enable-junction] $msg"
    Write-Host $line
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 -ErrorAction Stop } catch {}
}

function Fail([string]$msg) {
    $line = "[enable-junction][ERROR] $msg"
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

function Assert-LocalPath([string]$p, [string]$label) {
    if ($p -notmatch '^[A-Za-z]:\\') {
        Fail (T "$label 必须是本地绝对驱动器路径（mklink /J 需要本地卷）：$p" "$label must be a local absolute drive path (mklink /J requires a local volume): $p")
    }
    if ($p.Contains('"')) {
        Fail (T "$label 包含不允许的双引号：$p" "$label contains a double quote, which is not allowed: $p")
    }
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
        Log (T "[$stage] 警告：browser-extension-native-host.exe 仍在运行；它不会阻止 Junction 创建。" "[$stage] WARNING: browser-extension-native-host.exe is still active; it does not block junction creation.")
    }
    Log (T "[$stage] 未检测到 WorkBuddy 核心进程。正常。" "[$stage] No WorkBuddy core process detected. OK.")
}

function Broadcast-EnvironmentChange {
    if (-not ('Win32WB.EnableJunctionBroadcast' -as [type])) {
        Add-Type -Namespace Win32WB -Name EnableJunctionBroadcast -MemberDefinition @'
[DllImport("user32.dll", SetLastError=true, CharSet=CharSet.Auto)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, IntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out IntPtr lpdwResult);
'@
    }
    $res = [IntPtr]::Zero
    [void][Win32WB.EnableJunctionBroadcast]::SendMessageTimeout([IntPtr]0xFFFF, 0x001A, [IntPtr]::Zero, 'Environment', 0x0002, 3000, [ref]$res)
}

# Capture native command output without letting stderr become a terminating
# error under $ErrorActionPreference = 'Stop' (PowerShell 5.1 behaviour).
function Invoke-NativeCaptured([string]$exe, [string[]]$argsList) {
    $oldEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & $exe @argsList 2>&1
        $rc = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $oldEap
    }
    foreach ($line in @($out)) {
        if ($null -ne $line) { Log ("  " + [string]$line) }
    }
    return $rc
}

try { Add-Content -LiteralPath $LogFile -Value (T "=== WorkBuddy enable-junction 已启动 $(Get-Date) ===" "=== WorkBuddy enable-junction started $(Get-Date) ===") -Encoding UTF8 } catch {}

$origWB = [Environment]::GetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', 'User')
$origCB = [Environment]::GetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', 'User')

Log (T "========== 预检 ==========" "========== Preflight ==========")
Assert-WorkBuddyStopped 'preflight'

$Src = if ([string]::IsNullOrWhiteSpace($Source)) {
    Normalize-Path (Join-Path $env:USERPROFILE '.workbuddy')
} else {
    Normalize-Path $Source
}

if ([string]::IsNullOrWhiteSpace($Target)) {
    $envTarget = if (-not [string]::IsNullOrWhiteSpace($origWB)) { $origWB } elseif (-not [string]::IsNullOrWhiteSpace($origCB)) { $origCB } else { '' }
    if ([string]::IsNullOrWhiteSpace($envTarget)) {
        Fail (T "未指定 -Target，且用户级 WORKBUDDY_CONFIG_DIR 与 CODEBUDDY_CONFIG_DIR 均未设置。请传入 -Target <active data directory>。" "No -Target given and neither WORKBUDDY_CONFIG_DIR nor CODEBUDDY_CONFIG_DIR is set at user scope. Pass -Target <active data directory>.")
    }
    $Tgt = Normalize-Path $envTarget
} else {
    $Tgt = Normalize-Path $Target
}

Log (T "源目录（旧路径）       ：$Src" "Source (legacy path)     : $Src")
Log (T "目标目录（活动数据）   ：$Tgt" "Target (active data dir) : $Tgt")
Log (T "环境变量 WORKBUDDY_CONFIG_DIR：$origWB" "Env WORKBUDDY_CONFIG_DIR : $origWB")
Log (T "环境变量 CODEBUDDY_CONFIG_DIR：$origCB" "Env CODEBUDDY_CONFIG_DIR : $origCB")
Assert-LocalPath $Src (T "源目录" "Source")
Assert-LocalPath $Tgt (T "目标目录" "Target")

if (-not [string]::IsNullOrWhiteSpace($origWB) -and
    -not [string]::Equals((Normalize-Path $origWB), $Tgt, [StringComparison]::OrdinalIgnoreCase)) {
    Log (T "警告：WORKBUDDY_CONFIG_DIR 未指向目标目录；本脚本不会修改环境变量。" "WARNING: WORKBUDDY_CONFIG_DIR does not point to Target; this script never changes environment variables.")
}
if (-not [string]::IsNullOrWhiteSpace($origCB) -and
    -not [string]::Equals((Normalize-Path $origCB), $Tgt, [StringComparison]::OrdinalIgnoreCase)) {
    Log (T "警告：CODEBUDDY_CONFIG_DIR 未指向目标目录；本脚本不会修改环境变量。" "WARNING: CODEBUDDY_CONFIG_DIR does not point to Target; this script never changes environment variables.")
}

# Target must exist, be a real directory and carry all critical items
if (-not (Test-Path -LiteralPath $Tgt -PathType Container)) {
    Fail (T "目标目录不存在：$Tgt" "Target directory does not exist: $Tgt")
}
$tgtItem = Get-Item -LiteralPath $Tgt -Force
if (Test-IsLinkItem $tgtItem) {
    Fail (T "目标目录是链接（$($tgtItem.LinkType)），不是真实数据目录：$Tgt" "Target is a link ($($tgtItem.LinkType)), not a real data directory: $Tgt")
}
$missingCritical = @()
foreach ($name in $CriticalItems) {
    if (-not (Test-Path -LiteralPath (Join-Path $Tgt $name))) { $missingCritical += $name }
}
if ($missingCritical.Count -gt 0) {
    Fail (T "目标缺少 $($missingCritical.Count) 个关键项：$($missingCritical -join ', ')。已中止。" "Target is missing $($missingCritical.Count) critical item(s): $($missingCritical -join ', '). Aborting.")
}
Log (T "目标正常：$($CriticalItems.Count) 个关键项齐全。" "Target OK: all $($CriticalItems.Count) critical items present.")

# Source must exist, be a real directory, not a reparse point
if (-not (Test-Path -LiteralPath $Src -PathType Container)) {
    Fail (T "源目录不存在：$Src" "Source directory does not exist: $Src")
}
$srcItem = Get-Item -LiteralPath $Src -Force
if (Test-IsLinkItem $srcItem) {
    Fail (T "源目录已是链接（$($srcItem.LinkType)），不是真实目录。Junction 似乎已启用。" "Source is already a link ($($srcItem.LinkType)), not a real directory. Junction appears to be enabled already.")
}

if ((Test-PathInside -child $Src -parent $Tgt) -or (Test-PathInside -child $Tgt -parent $Src)) {
    Fail (T "源目录与目标目录不能相同，也不能互相包含。" "Source and target must not be the same directory or contain each other.")
}
Log (T "源目录/目标目录分离检查通过。" "Source/target separation OK.")

# Enumerate source without following reparse points; compute pending merge size
$srcEntries = @(Get-ChildItem -LiteralPath $Src -Recurse -Force -ErrorAction Stop)
$srcFiles = @($srcEntries | Where-Object { (-not $_.PSIsContainer) -and (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) })
$srcDirs = @($srcEntries | Where-Object { $_.PSIsContainer -and (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) })
$linkCount = $srcEntries.Count - $srcFiles.Count - $srcDirs.Count
if ($linkCount -gt 0) {
    Log (T "警告：源目录内 $linkCount 个重解析点已被跳过（/XJ），不会合并或校验。" "WARNING: $linkCount reparse point(s) inside Source are skipped (/XJ) and will not be merged or verified.")
}

$srcBytes = 0L
$pendingCount = 0
$pendingBytes = 0L
foreach ($f in $srcFiles) {
    $srcBytes += $f.Length
    $rel = $f.FullName.Substring($Src.Length + 1)
    $tgtFile = Join-Path $Tgt $rel
    if (-not (Test-Path -LiteralPath $tgtFile -PathType Leaf)) {
        $pendingCount++
        $pendingBytes += $f.Length
        continue
    }
    $tf = Get-Item -LiteralPath $tgtFile -Force
    if ($tf.Length -lt $f.Length -or ($f.LastWriteTimeUtc - $tf.LastWriteTimeUtc).Ticks -gt 20000000) {
        # /XO copies when source is newer; also flag a shorter target for verification
        $pendingCount++
        $pendingBytes += $f.Length
    }
}

$targetDrive = (Split-Path -Qualifier $Tgt).TrimEnd(':')
$driveRoot = "${targetDrive}:\"
if (-not (Test-Path -LiteralPath $driveRoot)) {
    Fail (T "找不到目标驱动器 $driveRoot。" "Target drive $driveRoot was not found.")
}
$freeTarget = (Get-PSDrive -Name $targetDrive).Free
$needed = $srcBytes + $MinFreeBytes
Log ((T "源目录大小：{0:N2} MB（{1} 个文件，{2} 个目录）" "Source size : {0:N2} MB ({1} files, {2} dirs)") -f ($srcBytes / 1MB), $srcFiles.Count, $srcDirs.Count)
Log ((T "待合并（估计）：{0} 个文件，{1:N2} MB" "Pending merge (estimated): {0} files, {1:N2} MB") -f $pendingCount, ($pendingBytes / 1MB))
Log ((T "{0} 可用空间：{1:N2} MB（要求 >= {2:N2} MB）" "Free on {0} : {1:N2} MB (required >= {2:N2} MB)") -f $driveRoot, ($freeTarget / 1MB), ($needed / 1MB))
if ($freeTarget -lt $needed) {
    Fail ((T "目标驱动器 {0} 剩余 {1:N2} MB，但至少需要 {2:N2} MB（源目录大小 + 64 MB）。" "Target drive {0} has {1:N2} MB free, but at least {2:N2} MB (source size + 64 MB) is required.") -f $driveRoot, ($freeTarget / 1MB), ($needed / 1MB))
}

$srcParent = Split-Path -Parent $Src
$srcLeaf = Split-Path -Leaf $Src
$bakLeaf = '{0}.bak-junction-{1}' -f $srcLeaf, $Stamp
$bakFull = Join-Path $srcParent $bakLeaf
$suffix = 1
while (Test-Path -LiteralPath $bakFull) {
    $bakLeaf = '{0}.bak-junction-{1}-{2}' -f $srcLeaf, $Stamp, $suffix
    $bakFull = Join-Path $srcParent $bakLeaf
    $suffix++
    if ($suffix -gt 100) { Fail (T "无法在 '$srcParent' 下找到可用的备份名称。" "Could not find a free backup name under '$srcParent'.") }
}
Log (T "计划的备份路径：$bakFull" "Planned backup path : $bakFull")
Log (T "预检通过。" "Preflight OK.")

if (-not $Confirm) {
    Log (T "扫描模式：未做任何更改。请带 -Confirm 重新运行以合并并启用 Junction。" "SCANMODE: no changes made. Re-run with -Confirm to merge and enable the junction.")
    exit 0
}

Write-Host ''
Write-Host (T "警告：这将把旧文件夹合并到活动数据目录，并用 Junction 替换旧文件夹。" "WARNING: This will merge the legacy folder into the active data directory and replace the legacy folder with a Junction.") -ForegroundColor Yellow
Write-Host (T "  旧路径（源）  ：$Src" "  Legacy (Source) : $Src") -ForegroundColor Yellow
Write-Host (T "  活动（目标）  ：$Tgt" "  Active (Target) : $Tgt") -ForegroundColor Yellow
Write-Host (T "  备份保留于    ：$bakFull" "  Backup kept at  : $bakFull") -ForegroundColor Yellow
$answer = Read-Host (T "输入 YES（大写）以继续" "Type YES (uppercase) to continue")
if ($answer -ne 'YES') {
    Log (T "已取消，未做任何更改。" "Cancelled. Nothing was changed.")
    exit 0
}

Log (T "========== 合并（robocopy） ==========" "========== Merge (robocopy) ==========")
Log (T "正在将新增/更新的文件从源目录复制到目标目录。源目录仅读取，不会被修改。" "Copying new/updated files from Source to Target. Source is only read, never modified.")
$rc = Invoke-NativeCaptured 'robocopy' @($Src, $Tgt, '/E', '/COPY:DAT', '/DCOPY:DAT', '/XJ', '/XO', '/R:1', '/W:1', '/NFL', '/NDL', '/NP')
if ($rc -ge 8) {
    Fail (T "robocopy 失败，退出码 $rc。源目录未修改；未尝试重命名或创建 Junction。" "robocopy failed with exit code $rc. Source was not modified; no rename or junction was attempted.")
}
Log (T "robocopy 完成，退出码 $rc（0-7 表示成功）。" "robocopy finished with code $rc (0-7 means success).")

Log (T "========== 校验 ==========" "========== Verification ==========")
# Re-enumerate source so no file added during the copy escapes verification
$verifyFiles = @(Get-ChildItem -LiteralPath $Src -Recurse -Force -ErrorAction Stop |
                 Where-Object { (-not $_.PSIsContainer) -and (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) })
$verified = 0
foreach ($f in $verifyFiles) {
    $rel = $f.FullName.Substring($Src.Length + 1)
    $tgtFile = Join-Path $Tgt $rel
    if (-not (Test-Path -LiteralPath $tgtFile -PathType Leaf)) {
        Fail (T "校验失败：目标中缺少文件 '$rel'。源目录未修改；未尝试重命名或创建 Junction。" "Verification failed: missing file in Target: '$rel'. Source was not modified; no rename or junction was attempted.")
    }
    $tf = Get-Item -LiteralPath $tgtFile -Force
    if (Test-IsLinkItem $tf) {
        Fail (T "校验失败：目标条目 '$rel' 是链接，不是普通文件。源目录未修改。" "Verification failed: Target entry '$rel' is a link, not a regular file. Source was not modified.")
    }
    if ($tf.Length -lt $f.Length) {
        Fail ((T "校验失败：目标文件 '$rel' 长度较短（{0} < {1}）。源目录未修改；未尝试重命名或创建 Junction。" "Verification failed: Target file '$rel' is shorter ({0} < {1}). Source was not modified; no rename or junction was attempted.") -f $tf.Length, $f.Length)
    }
    $verified++
}
Log (T "校验通过：$verified 个文件存在于目标中，且长度 >= 源文件。" "Verification OK: $verified file(s) present in Target with length >= source.")

Log (T "========== 切换 ==========" "========== Switch over ==========")
Assert-WorkBuddyStopped 'switch-over'
if (Test-IsLinkItem (Get-Item -LiteralPath $Src -Force)) {
    Fail (T "合并期间源目录变成了链接。已中止；未重命名任何内容。" "Source became a link during the merge. Aborting; nothing was renamed.")
}
if (Test-Path -LiteralPath $bakFull) {
    Fail (T "意外出现备份路径：$bakFull。已中止。" "Backup path appeared unexpectedly: $bakFull. Aborting.")
}

$renamed = $false
try {
    Log (T "重命名源目录 -> $bakLeaf" "Renaming Source -> $bakLeaf")
    Rename-Item -LiteralPath $Src -NewName $bakLeaf -ErrorAction Stop
    if (-not (Test-Path -LiteralPath $bakFull -PathType Container)) {
        throw (T "重命名后未找到备份文件夹" "backup folder was not found after the rename")
    }
    $renamed = $true

    Log (T "正在创建 Junction：$Src -> $Tgt（cmd /c mklink /J）" "Creating Junction: $Src -> $Tgt (cmd /c mklink /J)")
    $mkRc = Invoke-NativeCaptured 'cmd.exe' @('/c', 'mklink', '/J', $Src, $Tgt)
    if ($mkRc -ne 0) {
        Log (T "mklink /J 返回退出码 $mkRc；尝试使用 New-Item -ItemType Junction 作为回退..." "mklink /J returned exit code $mkRc; trying New-Item -ItemType Junction as a fallback...")
        New-Item -ItemType Junction -Path $Src -Target $Tgt -ErrorAction Stop | Out-Null
    }

    $linkItem = Get-Item -LiteralPath $Src -Force -ErrorAction Stop
    if ($linkItem.LinkType -ne 'Junction') {
        throw (T "Junction 校验失败（LinkType=$($linkItem.LinkType)）" "junction verification failed (LinkType=$($linkItem.LinkType))")
    }
    $linkTargetRaw = @($linkItem.Target)[0]
    if ([string]::IsNullOrWhiteSpace($linkTargetRaw)) {
        throw (T "Junction 校验失败（Target 为空）" "junction verification failed (empty Target)")
    }
    $linkTargetFull = Normalize-Path $linkTargetRaw
    if (-not [string]::Equals($linkTargetFull, $Tgt, [StringComparison]::OrdinalIgnoreCase)) {
        throw (T "Junction 指向 '$linkTargetFull'，而非 '$Tgt'" "junction points to '$linkTargetFull' instead of '$Tgt'")
    }
    Log (T "Junction 已创建并校验：$Src -> $linkTargetFull" "Junction created and verified: $Src -> $linkTargetFull")
} catch {
    $err = $_.Exception.Message
    Log (T "切换失败：$err。正在恢复原始文件夹名称..." "Switch-over failed: $err. Restoring the original folder name...")
    if ($renamed -and (Test-Path -LiteralPath $Src)) {
        $badItem = Get-Item -LiteralPath $Src -Force -ErrorAction SilentlyContinue
        if ($null -ne $badItem -and (Test-IsLinkItem $badItem)) {
            try {
                [System.IO.Directory]::Delete($Src, $false)
                Log (T "已以非递归方式移除无效 Junction（目标数据未受影响）。" "Removed the invalid Junction non-recursively (target data untouched).")
            } catch {
                Log (T "警告：无法移除 '$Src' 处的无效 Junction：$($_.Exception.Message)" "WARNING: could not remove the invalid Junction at '$Src': $($_.Exception.Message)")
            }
        }
    }
    if ($renamed -and (Test-Path -LiteralPath $bakFull) -and -not (Test-Path -LiteralPath $Src)) {
        try {
            Rename-Item -LiteralPath $bakFull -NewName $srcLeaf -ErrorAction Stop
            Log (T "已恢复原始名称：$bakFull -> $Src" "Restored original name: $bakFull -> $Src")
        } catch {
            Log (T "警告：无法恢复 '$bakFull'。请手动将其重命名回 '$srcLeaf'。" "WARNING: could not restore '$bakFull'. Rename it back to '$srcLeaf' manually.")
        }
    }
    Fail (T "启用 Junction 失败：$err。已尽可能恢复原始状态；环境变量从未修改。" "Failed to enable the junction: $err. Original state restored as far as possible; environment variables were never changed.")
}

try {
    Broadcast-EnvironmentChange
    Log (T "已发送 WM_SETTINGCHANGE 广播。" "WM_SETTINGCHANGE broadcast sent.")
} catch {
    Log (T "已跳过 WM_SETTINGCHANGE 广播（请重启 Windows 以使环境变量生效）。" "WM_SETTINGCHANGE broadcast skipped (restart Windows to apply environment changes).")
}

Log (T "========== 完成 ==========" "========== DONE ==========")
Write-Host ''
Write-Host (T "Junction 已成功启用。" "Junction enabled successfully.") -ForegroundColor Green
Write-Host (T "旧路径       ：$Src（Junction -> $Tgt）" "Legacy path   : $Src (Junction -> $Tgt)")
Write-Host (T "活动数据     ：$Tgt" "Active data   : $Tgt")
Write-Host (T "备份保留于   ：$bakFull（不会自动删除）" "Backup kept   : $bakFull (NOT deleted automatically)")
Write-Host (T "日志         ：$LogFile" "Log           : $LogFile")
Write-Host ''
Write-Host (T "环境变量未做更改。" "Environment variables were left unchanged.")
Write-Host (T "后续步骤：" "Next steps:")
Write-Host (T "  1. 启动 WorkBuddy，确认历史记录、技能和插件完好。" "  1. Start WorkBuddy and confirm that history, skills and plugins are intact.")
Write-Host (T "  2. 确认新的 logs / local-models / browser-runtime 出现在活动数据目录下。" "  2. Verify that new logs / local-models / browser-runtime appear under the active data directory.")
Write-Host (T "  3. 稳定使用一段时间后，再运行 scripts\RUN-CLEANUP.cmd 清理 .bak-junction-* 备份。" "  3. Only after stable use, run scripts\RUN-CLEANUP.cmd to reclaim the .bak-junction-* backup.")
