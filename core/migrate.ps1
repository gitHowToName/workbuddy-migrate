<#
.SYNOPSIS
    Migrate the WorkBuddy user-data directory from the user profile to another drive.

.DESCRIPTION
    IMPORTANT: Run this script ONLY after WorkBuddy is COMPLETELY closed.

    Order of operations:
      1. Preflight (process check, path validation, drive space vs. real data size,
         reparse-point / SQLite lock / network drive / env conflict checks)
      2. Snapshot the source tree (long-path safe, reparse points skipped;
         scan errors are fatal and abort BEFORE anything is written)
      3. robocopy /E /COPY:DAT /DCOPY:DAT /XJ /XO (never downgrades newer targets)
      4. Strict per-file verification against the source snapshot (existence,
         length, modification time, directory set)
      5. Full mode: rename original to "<leaf>.bak-<timestamp>" (NOT deleted),
         then create a directory junction at the original path and verify it;
         -EnvOnly mode: leave the original folder in place
      6. Write probe, set user env vars, broadcast WM_SETTINGCHANGE,
         save a JSON state record for rollback

    The original is never deleted during migration. A log is written to
    %TEMP%\workbuddy-migrate.log for troubleshooting.

.PARAMETER Source
    Source directory. Defaults to %USERPROFILE%\.workbuddy.

.PARAMETER Target
    Destination directory. Defaults to the active WORKBUDDY_CONFIG_DIR /
    CODEBUDDY_CONFIG_DIR when it points outside the user profile; otherwise
    falls back to D:\WorkBuddyData\.workbuddy.

.PARAMETER EnvOnly
    Skip folder rename and junction creation; only sync data and set env vars.

.PARAMETER FastVerify
    Skip strict per-file verification (critical items + top-level count only).
    Not recommended; strict verification is enabled by default.

.PARAMETER SkipEnv
    Do not write WORKBUDDY_CONFIG_DIR (user registry environment).

.PARAMETER SkipCodeBuddyEnv
    Do not write CODEBUDDY_CONFIG_DIR (user registry environment).

.PARAMETER SkipBroadcast
    Do not broadcast WM_SETTINGCHANGE after changing environment variables.

.PARAMETER SkipLockProbe
    Skip the pre-copy directory rename lock probe.

.NOTES
    Version: 3.1 (selectable migration steps, strict verification, long-path snapshot)
#>

param(
    [string]$Source = '',
    [string]$Target = '',
    [switch]$EnvOnly,
    [switch]$FastVerify,
    [switch]$SkipEnv,
    [switch]$SkipCodeBuddyEnv,
    [switch]$SkipBroadcast,
    [switch]$SkipLockProbe,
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

$HomeCfg = Join-Path $env:USERPROFILE '.workbuddy'
$LogFile = Join-Path $env:TEMP 'workbuddy-migrate.log'
$StateFile = Join-Path $env:TEMP 'workbuddy-migrate-state.json'
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

function Log([string]$msg) {
    $line = "[migrate] $msg"
    Write-Host $line
    Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8
}

function Fail([string]$msg) {
    $line = "[migrate][ERROR] $msg"
    Write-Host $line -ForegroundColor Red
    Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8
    exit 1
}

function Normalize-DirPath([string]$path, [string]$label) {
    if ([string]::IsNullOrWhiteSpace($path)) {
        Fail (T "$label 为空。" "$label is empty.")
    }
    $raw = $path.Trim().Trim('"')
    # Strip the \\?\ extended-length prefix that junction targets may carry.
    if ($raw.StartsWith('\\?\UNC\', [StringComparison]::OrdinalIgnoreCase)) {
        $raw = '\\' + $raw.Substring(8)
    } elseif ($raw.StartsWith('\\?\', [StringComparison]::OrdinalIgnoreCase)) {
        $raw = $raw.Substring(4)
    }
    # Drive-relative paths such as "D:.workbuddy" are ambiguous; reject them.
    if ($raw -match '^[A-Za-z]:[^\\/]') {
        Fail (T "$label 必须是绝对路径（检测到驱动器相对路径）：$raw" "$label must be an absolute path (drive-relative path detected): $raw")
    }
    $full = [System.IO.Path]::GetFullPath($raw)
    if ($full -match '^[A-Za-z]:$') {
        $full += '\'
    }
    return $full.TrimEnd('\') -replace '^([A-Za-z]:)$', '$1\'
}

function To-LongPath([string]$path) {
    $full = [System.IO.Path]::GetFullPath($path)
    if ($full.StartsWith('\\')) {
        return '\\?\UNC\' + $full.Substring(2)
    }
    return '\\?\' + $full
}

function Get-ActiveConfigDir {
    $v1 = [Environment]::GetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', 'User')
    if (-not [string]::IsNullOrWhiteSpace($v1)) { return $v1 }
    return [Environment]::GetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', 'User')
}

function Assert-WorkBuddyStopped([string]$stage, [string]$walRoot = '') {
    $procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessName -like '*WorkBuddy*' -or $_.ProcessName -like '*workbuddy*'
    })
    if ($procs.Count -gt 0) {
        Fail (T "[$stage] WorkBuddy 仍在运行（$($procs.Count) 个进程：$(($procs.ProcessName | Select-Object -Unique) -join ', ')）。请完全关闭（托盘图标 -> 退出，并在任务管理器中确认 WorkBuddy-app 已结束）后重新运行本脚本。" "[$stage] WorkBuddy is still running ($($procs.Count) processes: $(($procs.ProcessName | Select-Object -Unique) -join ', ')). Close it completely (tray icon -> Exit, then check Task Manager for WorkBuddy-app) and run this script again.")
    }
    $helpers = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessName -like '*browser-extension-native-host*'
    })
    if ($helpers.Count -gt 0) {
        Log (T "[$stage] 警告：browser-extension-native-host.exe 仍在运行；它不会写入 WorkBuddy 数据，也不会阻止迁移。" "[$stage] WARNING: browser-extension-native-host.exe is still active; it does not write WorkBuddy data and will not block migration.")
    }
    # SQLite WAL/SHM must not be held open by any lingering process
    $wal = if ([string]::IsNullOrWhiteSpace($walRoot)) { '' } else { Join-Path $walRoot 'workbuddy.db-wal' }
    if ($wal -and (Test-Path -LiteralPath $wal)) {
        try {
            $stream = [System.IO.File]::Open($wal, [System.IO.FileMode]::Open,
                                             [System.IO.FileAccess]::ReadWrite,
                                             [System.IO.FileShare]::None)
            $stream.Dispose()
        } catch {
            Fail (T "[$stage] workbuddy.db-wal 仍被其他进程锁定。迁移前请完全关闭 WorkBuddy。" "[$stage] workbuddy.db-wal is still locked by another process. Close WorkBuddy completely before migrating.")
        }
    }
}

function Test-DirectoryLock([string]$path, [string]$tag) {
    $parent = Split-Path -Parent $path
    $leaf = Split-Path -Leaf $path
    $probeName = "$leaf.lockprobe-$tag"
    $probePath = Join-Path $parent $probeName
    try {
        Rename-Item -LiteralPath $path -NewName $probeName -ErrorAction Stop
    } catch {
        return $false
    }
    try {
        Rename-Item -LiteralPath $probePath -NewName $leaf -ErrorAction Stop
        return $true
    } catch {
        try {
            Rename-Item -LiteralPath $probePath -NewName $leaf -ErrorAction SilentlyContinue
        } catch {}
        return $false
    }
}

function Get-TreeSnapshot([string]$root) {
    <# Enumerate a directory tree without following reparse points.

       Any unreadable directory or file is recorded as an error instead of being
       silently skipped; a failed source scan must abort the whole migration.
    #>
    $longRoot = To-LongPath $root
    $prefix = $longRoot.TrimEnd('\') + '\'
    $files = @{}
    $dirs = New-Object 'System.Collections.Generic.HashSet[string]'
    $errors = New-Object 'System.Collections.Generic.List[string]'
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $bytes = [long]0
    $errorCount = 0
    $skippedLinks = 0
    $stack.Push($longRoot)

    while ($stack.Count -gt 0) {
        $cur = $stack.Pop()
        try {
            foreach ($child in [System.IO.Directory]::EnumerateFileSystemEntries($cur)) {
                try {
                    $attrs = [System.IO.File]::GetAttributes($child)
                    if ($attrs -band 0x400) {
                        $skippedLinks++
                        continue
                    }
                    $rel = $child.Substring($prefix.Length)
                    if ($attrs -band 0x10) {
                        [void]$dirs.Add($rel)
                        $stack.Push($child)
                    } else {
                        $fi = New-Object System.IO.FileInfo($child)
                        $files[$rel] = @{ Len = [long]$fi.Length; Mtime = [long]$fi.LastWriteTimeUtc.Ticks }
                        $bytes += [long]$fi.Length
                    }
                } catch {
                    $errorCount++
                    if ($errors.Count -lt 10) {
                        $errors.Add("$child : $($_.Exception.Message)")
                    }
                }
            }
        } catch {
            $errorCount++
            if ($errors.Count -lt 10) {
                $errors.Add("$cur : $($_.Exception.Message)")
            }
        }
    }
    return [pscustomobject]@{
        Files        = $files
        Dirs         = $dirs
        Bytes        = $bytes
        ErrorCount   = $errorCount
        Errors       = $errors
        SkippedLinks = $skippedLinks
    }
}

function Broadcast-EnvironmentChange {
    if (-not ('Win32WB.EnvBroadcast' -as [type])) {
        Add-Type -Namespace Win32WB -Name EnvBroadcast -MemberDefinition @'
[DllImport("user32.dll", SetLastError=true, CharSet=CharSet.Auto)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, IntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out IntPtr lpdwResult);
'@
    }
    $res = [IntPtr]::Zero
    [void][Win32WB.EnvBroadcast]::SendMessageTimeout([IntPtr]0xFFFF, 0x001A, [IntPtr]::Zero, 'Environment', 0x0002, 3000, [ref]$res)
}

Set-Content -LiteralPath $LogFile -Value (T "=== WorkBuddy 迁移已启动 $(Get-Date) ===" "=== WorkBuddy migration started $(Get-Date) ===") -Encoding UTF8

$Src = Normalize-DirPath $(if ([string]::IsNullOrWhiteSpace($Source)) { $HomeCfg } else { $Source }) (T "源目录" "Source")
$srcParent = Split-Path -Parent $Src
$srcLeaf = Split-Path -Leaf $Src
$CurrentEnv = Get-ActiveConfigDir
if ([string]::IsNullOrWhiteSpace($Target)) {
    if (-not [string]::IsNullOrWhiteSpace($CurrentEnv) -and
        -not [string]::Equals([System.IO.Path]::GetFullPath($CurrentEnv),
                              [System.IO.Path]::GetFullPath($HomeCfg),
                              [StringComparison]::OrdinalIgnoreCase)) {
        $Target = $CurrentEnv
    } else {
        $Target = 'D:\WorkBuddyData\.workbuddy'
    }
}
$Dst = Normalize-DirPath $Target (T "目标目录" "Target")
$BakName = "$srcLeaf.bak-$Stamp"
$BakFull = Join-Path $srcParent $BakName

Log (T "========== 预检 ==========" "========== Preflight ==========")
Assert-WorkBuddyStopped 'preflight' $Src
Log (T "未检测到 WorkBuddy 进程。正常。" "No WorkBuddy process detected. OK.")

if (-not (Test-Path -LiteralPath $Src)) {
    Fail (T "找不到源目录：$Src" "Source directory not found: $Src")
}
$srcItem = Get-Item -LiteralPath $Src -Force
if ($srcItem.LinkType) {
    Fail (T "源目录已是链接（$($srcItem.LinkType)）。迁移似乎已完成，无需操作。" "Source is already a link ($($srcItem.LinkType)). Migration appears already done. Nothing to do.")
}
Log (T "源目录：$Src" "Source: $Src")
Log (T "目标目录：$Dst" "Destination: $Dst")

if ($Dst.StartsWith('\\')) {
    Fail (T "不支持网络/UNC 目标（Junction 需要本地 NTFS 卷）。" "Network / UNC destinations are not supported (junctions require a local NTFS volume).")
}
if ($Dst -eq $Src -or $Dst.StartsWith(($Src + '\'), [StringComparison]::OrdinalIgnoreCase) -or
    $Src.StartsWith(($Dst + '\'), [StringComparison]::OrdinalIgnoreCase)) {
    Fail (T "目标目录不能是源目录、包含源目录或位于源目录内：$Dst" "Destination must not be, contain, or be inside the source directory: $Dst")
}
if (Test-Path -LiteralPath $Dst -PathType Leaf) {
    Fail (T "目标路径是已有文件，不是目录：$Dst" "Destination is an existing file, not a directory: $Dst")
}
$targetDrive = (Split-Path -Qualifier $Dst).TrimEnd(':')
$driveRoot = "${targetDrive}:\"
if (-not (Test-Path -LiteralPath $driveRoot)) {
    Fail (T "找不到目标驱动器 $driveRoot。" "Target drive $driveRoot was not found.")
}
$psDrive = Get-PSDrive -Name $targetDrive -ErrorAction SilentlyContinue
if (-not $psDrive -or $psDrive.Provider.Name -ne 'FileSystem') {
    Fail (T "目标驱动器 $driveRoot 不是本地 FileSystem 驱动器。" "Target drive $driveRoot is not a local FileSystem drive.")
}
$freeTarget = [long]$psDrive.Free
Log ((T "复制前目标驱动器 $driveRoot 可用空间：{0:N1} GB" "Target drive $driveRoot free space before copy: {0:N1} GB") -f ($freeTarget / 1GB))

# Env conflict: only check the variables this run is about to write
$env1 = [Environment]::GetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', 'User')
$env2 = [Environment]::GetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', 'User')
$srcNorm = [System.IO.Path]::GetFullPath($Src)
$dstNorm = [System.IO.Path]::GetFullPath($Dst)
$envChecks = New-Object 'System.Collections.Generic.List[object]'
if (-not $SkipEnv) { $envChecks.Add(@('WORKBUDDY_CONFIG_DIR', $env1)) }
if (-not $SkipCodeBuddyEnv) { $envChecks.Add(@('CODEBUDDY_CONFIG_DIR', $env2)) }
foreach ($pair in $envChecks) {
    if (-not [string]::IsNullOrWhiteSpace($pair[1])) {
        $envNorm = [System.IO.Path]::GetFullPath($pair[1].Trim().Trim('"'))
        if (-not [string]::Equals($envNorm, $srcNorm, [StringComparison]::OrdinalIgnoreCase) -and
            -not [string]::Equals($envNorm, $dstNorm, [StringComparison]::OrdinalIgnoreCase)) {
            Fail (T "$($pair[0]) 指向第三方位置 '$($pair[1])'。迁移前请清除该变量或将 Target 指向该位置。" "$($pair[0]) is set to a third-party location '$($pair[1])'. Clear it or point Target there before migrating.")
        }
    }
}

# Lock probe: detect a locked source folder BEFORE copying gigabytes of data
if ($SkipLockProbe) {
    Log (T "已按 -SkipLockProbe 跳过锁定探测。" "Lock probe skipped by -SkipLockProbe.")
} else {
    Log (T "正在探测源目录是否被锁定..." "Probing whether the source directory is locked...")
    $lockOk = Test-DirectoryLock -path $Src -tag $Stamp
    if ($lockOk) {
        Log (T "锁定探测通过：源目录可重命名并恢复。" "Lock probe OK: source directory can be renamed and restored.")
    } elseif ($EnvOnly) {
        Log (T "警告：源目录被锁定；由于 EnvOnly 模式不会重命名它，继续执行。" "WARNING: source directory is locked; continuing because EnvOnly mode does not rename it.")
    } else {
        Fail (T "锁定探测失败：源目录被其他进程占用（资源管理器、杀毒软件、索引服务或后台服务）。完整模式需要重命名该文件夹。请改用 RUN-SWITCH-ENV.cmd（-EnvOnly），或重启 Windows 并在登录后立即重试。" "Lock probe failed: the source directory is held by another process (Explorer, antivirus, indexer, or a background service). Full mode requires renaming this folder. Use RUN-SWITCH-ENV.cmd (-EnvOnly) instead, or restart Windows and retry immediately after login.")
    }
}

# Snapshot source before writing anything: unreadable entries MUST abort migration
Log (T "========== 源目录快照（长路径安全） ==========" "========== Source snapshot (long-path safe) ==========")
$srcSnap = Get-TreeSnapshot $Src
if ($srcSnap.ErrorCount -gt 0) {
    Log ((T "警告：{0} 个源条目无法读取（前 10 个）：" "WARNING: {0} unreadable source entry/entries (first 10):") -f $srcSnap.ErrorCount)
    foreach ($e in $srcSnap.Errors) { Log (T "  $e" "  $e") }
    Fail (T "源目录包含无法读取的条目。在写入任何数据前中止，以免静默遗漏文件。" "Source contains unreadable entries. Aborting before any data is written so no files are silently missed.")
}
Log ((T "源目录快照：{0} 个文件、{1:N2} GB、{2} 个目录、跳过 {3} 个重解析点" "Source snapshot: {0} files, {1:N2} GB, {2} directories, {3} skipped reparse points") -f `
      $srcSnap.Files.Count, ($srcSnap.Bytes / 1GB), $srcSnap.Dirs.Count, $srcSnap.SkippedLinks)
if ($srcSnap.SkippedLinks -gt 0) {
    Log (T "警告：源目录内的重解析点已跳过（未复制）；详情请查看日志。" "WARNING: reparse points inside the source were skipped (not copied); check the log for details.")
}
$neededBytes = $srcSnap.Bytes + 64MB
if ($freeTarget -lt $neededBytes) {
    Fail ((T "目标驱动器 {0} 剩余 {1:N2} GB，但至少需要 {2:N2} GB（数据 + 64 MB 余量）。请先释放空间。" "Target drive {0} has {1:N2} GB free, but at least {2:N2} GB is required (data + 64 MB margin). Free up space first.") -f `
          $driveRoot, ($freeTarget / 1GB), ($neededBytes / 1GB))
}
Log ((T "空间检查通过：剩余 {0:N2} GB >= 所需 {1:N2} GB。" "Space check OK: {0:N2} GB free >= {1:N2} GB required.") -f ($freeTarget / 1GB), ($neededBytes / 1GB))

if (Test-Path -LiteralPath $Dst) {
    Log (T "目标已存在，将执行增量 /XO 合并（不会覆盖较新的目标文件）：$Dst" "Destination already exists, will run an INCREMENTAL /XO merge (never downgrades newer targets): $Dst")
} else {
    New-Item -ItemType Directory -Path $Dst -Force | Out-Null
    Log (T "已创建目标目录：$Dst" "Created destination: $Dst")
}

Log (T "========== 复制（robocopy） ==========" "========== Copy (robocopy) ==========")
Log (T "正在复制文件。源目录仅读取，不会被修改。" "Copying files. Source is only read, never modified.")
& robocopy $Src $Dst /E /COPY:DAT /DCOPY:DAT /XJ /XO /R:1 /W:1 /NFL /NDL /NP
$rc = $LASTEXITCODE
# robocopy exit codes 0-7 = success, >=8 = failure
if ($rc -ge 8) {
    Fail (T "robocopy 失败，退出码 $rc。原始目录未受影响，未重命名任何内容。" "robocopy failed with exit code $rc. Original directory is untouched. Nothing was renamed.")
}
Log (T "robocopy 完成，退出码 $rc（0-7 表示成功）。" "robocopy finished with code $rc (0-7 means success).")

Log (T "========== 校验 ==========" "========== Verify ==========")
$critical = @('settings.json', 'workbuddy.db', 'auth', 'skills', 'plugins',
              'memory', 'sessions', 'projects', 'cache', 'binaries', 'user-state.json')
$missingCritical = @()
foreach ($name in $critical) {
    if (-not (Test-Path -LiteralPath (Join-Path $Dst $name))) {
        $missingCritical += $name
    }
}
if ($missingCritical.Count -gt 0) {
    Fail (T "校验失败：目标缺少关键项：$($missingCritical -join ', ')。原始目录未受影响。" "Verification failed: missing critical items in destination: $($missingCritical -join ', '). Original untouched.")
}
Log (T "目标中 $($critical.Count) 个关键项全部存在。" "All $($critical.Count) critical items present in destination.")

if ($FastVerify) {
    $srcTop = @(Get-ChildItem -LiteralPath $Src -Force -ErrorAction SilentlyContinue).Count
    $dstTop = @(Get-ChildItem -LiteralPath $Dst -Force -ErrorAction SilentlyContinue).Count
    Log (T "快速校验：顶层条目数 源=$srcTop，目标=$dstTop" "Fast verification: top-level entries source=$srcTop, destination=$dstTop")
    if ($dstTop -lt ($srcTop - 10)) {
        Fail (T "快速校验失败：目标顶层条目过少。原始目录未受影响。" "Fast verification failed: destination has too few top-level entries. Original untouched.")
    }
} else {
    $dstSnap = Get-TreeSnapshot $Dst
    if ($dstSnap.ErrorCount -gt 0) {
        Log ((T "警告：{0} 个目标条目无法读取：" "WARNING: {0} unreadable destination entry/entries:") -f $dstSnap.ErrorCount)
        foreach ($e in $dstSnap.Errors) { Log (T "  $e" "  $e") }
        Fail (T "校验失败：无法完整枚举目标目录。原始目录未受影响。" "Verification failed: destination could not be fully enumerated. Original untouched.")
    }
    $missing = @()
    $mismatch = @()
    $preservedNewer = 0
    $toleranceTicks = [long]20000000  # 2 seconds
    foreach ($entry in $srcSnap.Files.GetEnumerator()) {
        $rel = $entry.Key
        $srcMeta = $entry.Value
        if (-not $dstSnap.Files.ContainsKey($rel)) {
            $missing += $rel
            continue
        }
        $dstMeta = $dstSnap.Files[$rel]
        if ($dstMeta.Len -ne $srcMeta.Len) {
            if (($dstMeta.Mtime - $srcMeta.Mtime) -gt $toleranceTicks) {
                $preservedNewer++
            } else {
                $mismatch += (T "$rel（大小 $($srcMeta.Len) -> $($dstMeta.Len)）" "$rel (size $($srcMeta.Len) -> $($dstMeta.Len))")
            }
        } elseif ([Math]::Abs($dstMeta.Mtime - $srcMeta.Mtime) -gt $toleranceTicks) {
            if (($dstMeta.Mtime - $srcMeta.Mtime) -gt $toleranceTicks) {
                $preservedNewer++
            } else {
                $mismatch += (T "$rel（目标时间戳较旧）" "$rel (older timestamp at destination)")
            }
        }
    }
    $missingDirs = @()
    foreach ($dir in $srcSnap.Dirs) {
        if (-not $dstSnap.Dirs.Contains($dir)) { $missingDirs += $dir }
    }
    if ($missing.Count -gt 0 -or $mismatch.Count -gt 0 -or $missingDirs.Count -gt 0) {
        Log (T "校验失败：缺失文件=$($missing.Count)，不匹配=$($mismatch.Count)，缺失目录=$($missingDirs.Count)。" "Verification failed: missing files=$($missing.Count), mismatched=$($mismatch.Count), missing dirs=$($missingDirs.Count).")
        ($missing + $mismatch + $missingDirs) | Select-Object -First 20 | ForEach-Object { Log (T "  差异：$_" "  DIFF: $_") }
        Fail (T "严格逐文件校验失败。原始目录未受影响，未重命名任何内容。" "Strict per-file verification failed. Original directory is untouched and nothing was renamed.")
    }
    Log ((T "严格校验通过：{0} 个源文件匹配，保留 {1} 个较新的目标文件（合并模式）。" "Strict verification OK: {0} source files matched, {1} newer target files preserved (merge mode).") -f `
          $srcSnap.Files.Count, $preservedNewer)
}
Log (T "校验通过。" "Verification OK.")

# Re-check process right before the switch-over (copy may have taken a while)
Log (T "========== 切换 ==========" "========== Switch over ==========")
Assert-WorkBuddyStopped 'switch-over' $Src

if ($EnvOnly) {
    Log (T "EnvOnly 模式：跳过重命名和 Junction，仅修改环境变量。" "EnvOnly mode: skipping rename and junction. Only environment variables will be changed.")
} else {
    Log (T "正在重命名原始目录 -> $BakName" "Renaming original directory -> $BakName")
    try {
        Rename-Item -LiteralPath $Src -NewName $BakName -ErrorAction Stop
    } catch {
        Fail (T "重命名失败：$($_.Exception.Message)。原始目录未受影响。可考虑 EnvOnly 模式（RUN-SWITCH-ENV.cmd）。" "Rename failed: $($_.Exception.Message). Original directory is untouched. Consider EnvOnly mode (RUN-SWITCH-ENV.cmd).")
    }
    if (-not (Test-Path -LiteralPath $BakFull)) {
        Fail (T "重命名未生成预期的备份文件夹。已停止。" "Rename did not produce the expected backup folder. Stopping.")
    }
    Log (T "原始目录已重命名为备份（保留，未删除）。" "Original renamed to backup (kept, not deleted).")

    Log (T "正在创建 Junction：$Src -> $Dst" "Creating junction: $Src -> $Dst")
    try {
        New-Item -ItemType Junction -Path $Src -Target $Dst -ErrorAction Stop | Out-Null
        $linkItem = Get-Item -LiteralPath $Src -Force
        if ($linkItem.LinkType -ne 'Junction') {
            throw (T "Junction 校验失败（LinkType=$($linkItem.LinkType)）" "junction verification failed (LinkType=$($linkItem.LinkType))")
        }
        $linkTarget = Normalize-DirPath @($linkItem.Target)[0] 'junction target'
        if (-not [string]::Equals($linkTarget, $Dst, [StringComparison]::OrdinalIgnoreCase)) {
            throw (T "Junction 指向 '$linkTarget'，而非 '$Dst'" "junction points to '$linkTarget' instead of '$Dst'")
        }
    } catch {
        Log (T "Junction 失败；正在尝试恢复原始文件夹名称..." "Junction failed; attempting to restore the original folder name...")
        try {
            Rename-Item -LiteralPath $BakFull -NewName $srcLeaf -ErrorAction Stop
            Log (T "已恢复原始文件夹名称。" "Original folder name restored.")
        } catch {
            Log (T "警告：无法自动恢复 '$BakFull'。请手动将其重命名回 '$srcLeaf'。" "WARNING: could not automatically restore '$BakFull'. Rename it back to '$srcLeaf' manually.")
        }
        Fail (T "Junction 创建/校验失败：$($_.Exception.Message)。" "Junction creation/verification failed: $($_.Exception.Message).")
    }
    Log (T "已在原始路径创建并校验 Junction。" "Junction created and verified at the original path.")
}

# Write probe: confirm the destination is actually writable
Log (T "正在执行目标写入探测..." "Running destination write probe...")
$probeFile = Join-Path $Dst ".migrate-probe-$Stamp.txt"
try {
    Set-Content -LiteralPath $probeFile -Value 'ok' -Encoding ASCII -ErrorAction Stop
    if (-not (Test-Path -LiteralPath $probeFile)) {
        throw (T "写入后未找到探测文件" "probe file was not found after writing")
    }
    Remove-Item -LiteralPath $probeFile -Force -ErrorAction Stop
    Log (T "写入探测通过：目标可写。" "Write probe OK: destination is writable.")
} catch {
    Fail (T "写入探测失败：$($_.Exception.Message)。目标可能不可写。" "Write probe failed: $($_.Exception.Message). Destination may not be writable.")
}

$envChanged = $false
if ($SkipEnv -and $SkipCodeBuddyEnv) {
    Log (T "跳过用户环境变量（-SkipEnv 与 -SkipCodeBuddyEnv）。" "Skipping user environment variables (-SkipEnv and -SkipCodeBuddyEnv).")
} else {
    Log (T "正在设置用户环境变量..." "Setting user environment variables...")
    if ($SkipEnv) {
        Log (T "WORKBUDDY_CONFIG_DIR 未更改（-SkipEnv）。" "WORKBUDDY_CONFIG_DIR unchanged (-SkipEnv).")
    } else {
        [Environment]::SetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', $Dst, 'User')
        Log (T "WORKBUDDY_CONFIG_DIR = $Dst" "WORKBUDDY_CONFIG_DIR = $Dst")
        $envChanged = $true
    }
    if ($SkipCodeBuddyEnv) {
        Log (T "CODEBUDDY_CONFIG_DIR 未更改（-SkipCodeBuddyEnv）。" "CODEBUDDY_CONFIG_DIR unchanged (-SkipCodeBuddyEnv).")
    } else {
        [Environment]::SetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', $Dst, 'User')
        Log (T "CODEBUDDY_CONFIG_DIR = $Dst" "CODEBUDDY_CONFIG_DIR = $Dst")
        $envChanged = $true
    }
}

if ($SkipBroadcast) {
    Log (T "已按 -SkipBroadcast 跳过 WM_SETTINGCHANGE 广播。" "WM_SETTINGCHANGE broadcast skipped by -SkipBroadcast.")
} elseif ($envChanged) {
    try {
        Broadcast-EnvironmentChange
        Log (T "已发送 WM_SETTINGCHANGE 广播。" "WM_SETTINGCHANGE broadcast sent.")
    } catch {
        Log (T "已跳过 WM_SETTINGCHANGE 广播（请重启 Windows 以使环境变量生效）。" "WM_SETTINGCHANGE broadcast skipped (restart Windows to apply env vars).")
    }
} else {
    Log (T "已跳过 WM_SETTINGCHANGE 广播（未更改任何环境变量）。" "WM_SETTINGCHANGE broadcast skipped (no environment variable changed).")
}

# Save state record for GUI / rollback reference
try {
    $optionList = New-Object 'System.Collections.Generic.List[string]'
    if ($EnvOnly) { $optionList.Add('EnvOnly') } else { $optionList.Add('Full') }
    if ($FastVerify) { $optionList.Add('FastVerify') }
    if ($SkipEnv) { $optionList.Add('SkipEnv') }
    if ($SkipCodeBuddyEnv) { $optionList.Add('SkipCodeBuddyEnv') }
    if ($SkipBroadcast) { $optionList.Add('SkipBroadcast') }
    if ($SkipLockProbe) { $optionList.Add('SkipLockProbe') }
    $state = [ordered]@{
        version   = '1.0'
        timestamp = (Get-Date).ToString('o')
        mode      = $(if ($EnvOnly) { 'EnvOnly' } else { 'Full' })
        options   = ($optionList -join ',')
        source    = $Src
        target    = $Dst
        backup    = $(if ($EnvOnly) { $null } else { $BakFull })
        log       = $LogFile
    }
    $state | ConvertTo-Json | Set-Content -LiteralPath $StateFile -Encoding UTF8
    Log (T "状态记录已保存：$StateFile" "State record saved: $StateFile")
} catch {
    Log (T "警告：无法保存状态记录：$($_.Exception.Message)（迁移本身已成功）。" "WARNING: could not save state record: $($_.Exception.Message) (migration itself succeeded).")
}

Log (T "========== 完成 ==========" "========== Done ==========")
Write-Host ''
Write-Host (T "迁移成功完成。" "Migration finished successfully.") -ForegroundColor Green
if ($EnvOnly) {
    Write-Host (T "模式               ：EnvOnly（源文件夹保留原位，无 Junction）" "Mode               : EnvOnly (source folder left in place, no junction)")
    Write-Host (T "原始文件夹        ：$Src（仍存在；确认新位置可用后再清理）" "Original folder    : $Src (still present; clean up after confirming the new location works)")
} else {
    Write-Host (T "原始数据保留于   ：$BakFull" "Original data kept at : $BakFull")
}
Write-Host (T "新数据位置       ：$Dst" "New data location    : $Dst")
Write-Host (T "日志文件         ：$LogFile" "Log file             : $LogFile")
Write-Host ''
Write-Host (T "后续步骤：" "Next steps:")
if ($envChanged) {
    Write-Host (T "  1. 重启 Windows（或资源管理器）以使新的用户环境变量生效。" "  1. Restart Windows (or Explorer) so the new user environment variables take effect.")
} else {
    Write-Host (T "  1. 未更改任何环境变量；WorkBuddy 将继续使用当前设置。" "  1. No environment variable was changed; WorkBuddy will keep using its current setting.")
}
Write-Host (T "  2. 重新启动 WorkBuddy，确认历史记录、技能和插件完好。" "  2. Start WorkBuddy again. Check that history, skills and plugins are intact.")
Write-Host (T "  3. 确认应用写入新位置（检查该处最近的文件时间戳），" "  3. Confirm the app writes to the new location (check recent file timestamps there),")
Write-Host (T "     并运行 core\verify-links.ps1 检查旧路径是否有活动写入。" "     and run core\verify-links.ps1 to inspect the legacy path for active writes.")
if (-not $EnvOnly) {
    Write-Host (T "  4. 稳定使用几天后，运行 scripts\RUN-CLEANUP.cmd 释放空间。" "  4. After a few days of stable use, run scripts\RUN-CLEANUP.cmd to reclaim space.")
    Write-Host (T "     （这会将 .bak 副本移至回收站；请先确认一切正常。）" "     (This moves the .bak copy to Recycle Bin; make sure everything works first.)")
    Write-Host ''
    Write-Host (T "如发现异常，请立即运行 scripts\RUN-ROLLBACK.cmd 恢复原始状态。" "If anything looks wrong, run scripts\RUN-ROLLBACK.cmd right away to restore the original state.")
} else {
    Write-Host ''
    Write-Host (T "要撤销环境变量更改，请运行 scripts\RUN-ROLLBACK.cmd（即使没有 .bak 文件夹也是安全的）。" "To undo the env-var change, run scripts\RUN-ROLLBACK.cmd (it is safe even without a .bak folder).")
}
