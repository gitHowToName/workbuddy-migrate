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
    [switch]$SkipLockProbe
)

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
        Fail "$label is empty."
    }
    $raw = $path.Trim().Trim('"')
    # Drive-relative paths such as "D:.workbuddy" are ambiguous; reject them.
    if ($raw -match '^[A-Za-z]:[^\\/]') {
        Fail "$label must be an absolute path (drive-relative path detected): $raw"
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
        Fail "[$stage] WorkBuddy is still running ($($procs.Count) processes: $(($procs.ProcessName | Select-Object -Unique) -join ', ')). Close it completely (tray icon -> Exit, then check Task Manager for WorkBuddy-app) and run this script again."
    }
    $helpers = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessName -like '*browser-extension-native-host*'
    })
    if ($helpers.Count -gt 0) {
        Log "[$stage] WARNING: browser-extension-native-host.exe is still active; it does not write WorkBuddy data and will not block migration."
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
            Fail "[$stage] workbuddy.db-wal is still locked by another process. Close WorkBuddy completely before migrating."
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

Set-Content -LiteralPath $LogFile -Value "=== WorkBuddy migration started $(Get-Date) ===" -Encoding UTF8

$Src = Normalize-DirPath $(if ([string]::IsNullOrWhiteSpace($Source)) { $HomeCfg } else { $Source }) 'Source'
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
$Dst = Normalize-DirPath $Target 'Target'
$BakName = "$srcLeaf.bak-$Stamp"
$BakFull = Join-Path $srcParent $BakName

Log '========== Preflight =========='
Assert-WorkBuddyStopped 'preflight' $Src
Log 'No WorkBuddy process detected. OK.'

if (-not (Test-Path -LiteralPath $Src)) {
    Fail "Source directory not found: $Src"
}
$srcItem = Get-Item -LiteralPath $Src -Force
if ($srcItem.LinkType) {
    Fail "Source is already a link ($($srcItem.LinkType)). Migration appears already done. Nothing to do."
}
Log "Source: $Src"
Log "Destination: $Dst"

if ($Dst.StartsWith('\\')) {
    Fail 'Network / UNC destinations are not supported (junctions require a local NTFS volume).'
}
if ($Dst -eq $Src -or $Dst.StartsWith(($Src + '\'), [StringComparison]::OrdinalIgnoreCase) -or
    $Src.StartsWith(($Dst + '\'), [StringComparison]::OrdinalIgnoreCase)) {
    Fail "Destination must not be, contain, or be inside the source directory: $Dst"
}
if (Test-Path -LiteralPath $Dst -PathType Leaf) {
    Fail "Destination is an existing file, not a directory: $Dst"
}
$targetDrive = (Split-Path -Qualifier $Dst).TrimEnd(':')
$driveRoot = "${targetDrive}:\"
if (-not (Test-Path -LiteralPath $driveRoot)) {
    Fail "Target drive $driveRoot was not found."
}
$psDrive = Get-PSDrive -Name $targetDrive -ErrorAction SilentlyContinue
if (-not $psDrive -or $psDrive.Provider.Name -ne 'FileSystem') {
    Fail "Target drive $driveRoot is not a local FileSystem drive."
}
$freeTarget = [long]$psDrive.Free
Log ("Target drive $driveRoot free space before copy: {0:N1} GB" -f ($freeTarget / 1GB))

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
            Fail "$($pair[0]) is set to a third-party location '$($pair[1])'. Clear it or point Target there before migrating."
        }
    }
}

# Lock probe: detect a locked source folder BEFORE copying gigabytes of data
if ($SkipLockProbe) {
    Log 'Lock probe skipped by -SkipLockProbe.'
} else {
    Log 'Probing whether the source directory is locked...'
    $lockOk = Test-DirectoryLock -path $Src -tag $Stamp
    if ($lockOk) {
        Log 'Lock probe OK: source directory can be renamed and restored.'
    } elseif ($EnvOnly) {
        Log 'WARNING: source directory is locked; continuing because EnvOnly mode does not rename it.'
    } else {
        Fail 'Lock probe failed: the source directory is held by another process (Explorer, antivirus, indexer, or a background service). Full mode requires renaming this folder. Use RUN-SWITCH-ENV.cmd (-EnvOnly) instead, or restart Windows and retry immediately after login.'
    }
}

# Snapshot source before writing anything: unreadable entries MUST abort migration
Log '========== Source snapshot (long-path safe) =========='
$srcSnap = Get-TreeSnapshot $Src
if ($srcSnap.ErrorCount -gt 0) {
    Log ("WARNING: {0} unreadable source entry/entries (first 10):" -f $srcSnap.ErrorCount)
    foreach ($e in $srcSnap.Errors) { Log "  $e" }
    Fail 'Source contains unreadable entries. Aborting before any data is written so no files are silently missed.'
}
Log ("Source snapshot: {0} files, {1:N2} GB, {2} directories, {3} skipped reparse points" -f `
      $srcSnap.Files.Count, ($srcSnap.Bytes / 1GB), $srcSnap.Dirs.Count, $srcSnap.SkippedLinks)
if ($srcSnap.SkippedLinks -gt 0) {
    Log 'WARNING: reparse points inside the source were skipped (not copied); check the log for details.'
}
$neededBytes = $srcSnap.Bytes + 64MB
if ($freeTarget -lt $neededBytes) {
    Fail ("Target drive {0} has {1:N2} GB free, but at least {2:N2} GB is required (data + 64 MB margin). Free up space first." -f `
          $driveRoot, ($freeTarget / 1GB), ($neededBytes / 1GB))
}
Log ("Space check OK: {0:N2} GB free >= {1:N2} GB required." -f ($freeTarget / 1GB), ($neededBytes / 1GB))

if (Test-Path -LiteralPath $Dst) {
    Log "Destination already exists, will run an INCREMENTAL /XO merge (never downgrades newer targets): $Dst"
} else {
    New-Item -ItemType Directory -Path $Dst -Force | Out-Null
    Log "Created destination: $Dst"
}

Log '========== Copy (robocopy) =========='
Log 'Copying files. Source is only read, never modified.'
& robocopy $Src $Dst /E /COPY:DAT /DCOPY:DAT /XJ /XO /R:1 /W:1 /NFL /NDL /NP
$rc = $LASTEXITCODE
# robocopy exit codes 0-7 = success, >=8 = failure
if ($rc -ge 8) {
    Fail "robocopy failed with exit code $rc. Original directory is untouched. Nothing was renamed."
}
Log "robocopy finished with code $rc (0-7 means success)."

Log '========== Verify =========='
$critical = @('settings.json', 'workbuddy.db', 'auth', 'skills', 'plugins',
              'memory', 'sessions', 'projects', 'cache', 'binaries', 'user-state.json')
$missingCritical = @()
foreach ($name in $critical) {
    if (-not (Test-Path -LiteralPath (Join-Path $Dst $name))) {
        $missingCritical += $name
    }
}
if ($missingCritical.Count -gt 0) {
    Fail "Verification failed: missing critical items in destination: $($missingCritical -join ', '). Original untouched."
}
Log "All $($critical.Count) critical items present in destination."

if ($FastVerify) {
    $srcTop = @(Get-ChildItem -LiteralPath $Src -Force -ErrorAction SilentlyContinue).Count
    $dstTop = @(Get-ChildItem -LiteralPath $Dst -Force -ErrorAction SilentlyContinue).Count
    Log "Fast verification: top-level entries source=$srcTop, destination=$dstTop"
    if ($dstTop -lt ($srcTop - 10)) {
        Fail 'Fast verification failed: destination has too few top-level entries. Original untouched.'
    }
} else {
    $dstSnap = Get-TreeSnapshot $Dst
    if ($dstSnap.ErrorCount -gt 0) {
        Log ("WARNING: {0} unreadable destination entry/entries:" -f $dstSnap.ErrorCount)
        foreach ($e in $dstSnap.Errors) { Log "  $e" }
        Fail 'Verification failed: destination could not be fully enumerated. Original untouched.'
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
                $mismatch += "$rel (size $($srcMeta.Len) -> $($dstMeta.Len))"
            }
        } elseif ([Math]::Abs($dstMeta.Mtime - $srcMeta.Mtime) -gt $toleranceTicks) {
            if (($dstMeta.Mtime - $srcMeta.Mtime) -gt $toleranceTicks) {
                $preservedNewer++
            } else {
                $mismatch += "$rel (older timestamp at destination)"
            }
        }
    }
    $missingDirs = @()
    foreach ($dir in $srcSnap.Dirs) {
        if (-not $dstSnap.Dirs.Contains($dir)) { $missingDirs += $dir }
    }
    if ($missing.Count -gt 0 -or $mismatch.Count -gt 0 -or $missingDirs.Count -gt 0) {
        Log "Verification failed: missing files=$($missing.Count), mismatched=$($mismatch.Count), missing dirs=$($missingDirs.Count)."
        ($missing + $mismatch + $missingDirs) | Select-Object -First 20 | ForEach-Object { Log "  DIFF: $_" }
        Fail 'Strict per-file verification failed. Original directory is untouched and nothing was renamed.'
    }
    Log ("Strict verification OK: {0} source files matched, {1} newer target files preserved (merge mode)." -f `
          $srcSnap.Files.Count, $preservedNewer)
}
Log 'Verification OK.'

# Re-check process right before the switch-over (copy may have taken a while)
Log '========== Switch over =========='
Assert-WorkBuddyStopped 'switch-over' $Src

if ($EnvOnly) {
    Log 'EnvOnly mode: skipping rename and junction. Only environment variables will be changed.'
} else {
    Log "Renaming original directory -> $BakName"
    try {
        Rename-Item -LiteralPath $Src -NewName $BakName -ErrorAction Stop
    } catch {
        Fail "Rename failed: $($_.Exception.Message). Original directory is untouched. Consider EnvOnly mode (RUN-SWITCH-ENV.cmd)."
    }
    if (-not (Test-Path -LiteralPath $BakFull)) {
        Fail 'Rename did not produce the expected backup folder. Stopping.'
    }
    Log 'Original renamed to backup (kept, not deleted).'

    Log "Creating junction: $Src -> $Dst"
    try {
        New-Item -ItemType Junction -Path $Src -Target $Dst -ErrorAction Stop | Out-Null
        $linkItem = Get-Item -LiteralPath $Src -Force
        if ($linkItem.LinkType -ne 'Junction') {
            throw "junction verification failed (LinkType=$($linkItem.LinkType))"
        }
        $linkTarget = [System.IO.Path]::GetFullPath(@($linkItem.Target)[0])
        if (-not [string]::Equals($linkTarget, $Dst, [StringComparison]::OrdinalIgnoreCase)) {
            throw "junction points to '$linkTarget' instead of '$Dst'"
        }
    } catch {
        Log 'Junction failed; attempting to restore the original folder name...'
        try {
            Rename-Item -LiteralPath $BakFull -NewName $srcLeaf -ErrorAction Stop
            Log 'Original folder name restored.'
        } catch {
            Log "WARNING: could not automatically restore '$BakFull'. Rename it back to '$srcLeaf' manually."
        }
        Fail "Junction creation/verification failed: $($_.Exception.Message)."
    }
    Log 'Junction created and verified at the original path.'
}

# Write probe: confirm the destination is actually writable
Log 'Running destination write probe...'
$probeFile = Join-Path $Dst ".migrate-probe-$Stamp.txt"
try {
    Set-Content -LiteralPath $probeFile -Value 'ok' -Encoding ASCII -ErrorAction Stop
    if (-not (Test-Path -LiteralPath $probeFile)) {
        throw 'probe file was not found after writing'
    }
    Remove-Item -LiteralPath $probeFile -Force -ErrorAction Stop
    Log 'Write probe OK: destination is writable.'
} catch {
    Fail "Write probe failed: $($_.Exception.Message). Destination may not be writable."
}

$envChanged = $false
if ($SkipEnv -and $SkipCodeBuddyEnv) {
    Log 'Skipping user environment variables (-SkipEnv and -SkipCodeBuddyEnv).'
} else {
    Log 'Setting user environment variables...'
    if ($SkipEnv) {
        Log 'WORKBUDDY_CONFIG_DIR unchanged (-SkipEnv).'
    } else {
        [Environment]::SetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', $Dst, 'User')
        Log "WORKBUDDY_CONFIG_DIR = $Dst"
        $envChanged = $true
    }
    if ($SkipCodeBuddyEnv) {
        Log 'CODEBUDDY_CONFIG_DIR unchanged (-SkipCodeBuddyEnv).'
    } else {
        [Environment]::SetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', $Dst, 'User')
        Log "CODEBUDDY_CONFIG_DIR = $Dst"
        $envChanged = $true
    }
}

if ($SkipBroadcast) {
    Log 'WM_SETTINGCHANGE broadcast skipped by -SkipBroadcast.'
} elseif ($envChanged) {
    try {
        Broadcast-EnvironmentChange
        Log 'WM_SETTINGCHANGE broadcast sent.'
    } catch {
        Log 'WM_SETTINGCHANGE broadcast skipped (restart Windows to apply env vars).'
    }
} else {
    Log 'WM_SETTINGCHANGE broadcast skipped (no environment variable changed).'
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
    Log "State record saved: $StateFile"
} catch {
    Log "WARNING: could not save state record: $($_.Exception.Message) (migration itself succeeded)."
}

Log '========== Done =========='
Write-Host ''
Write-Host 'Migration finished successfully.' -ForegroundColor Green
if ($EnvOnly) {
    Write-Host "Mode               : EnvOnly (source folder left in place, no junction)"
    Write-Host "Original folder    : $Src (still present; clean up after confirming the new location works)"
} else {
    Write-Host "Original data kept at : $BakFull"
}
Write-Host "New data location    : $Dst"
Write-Host "Log file             : $LogFile"
Write-Host ''
Write-Host 'Next steps:'
if ($envChanged) {
    Write-Host '  1. Restart Windows (or Explorer) so the new user environment variables take effect.'
} else {
    Write-Host '  1. No environment variable was changed; WorkBuddy will keep using its current setting.'
}
Write-Host '  2. Start WorkBuddy again. Check that history, skills and plugins are intact.'
Write-Host '  3. Confirm the app writes to the new location (check recent file timestamps there),'
Write-Host '     and run core\verify-links.ps1 to inspect the legacy path for active writes.'
if (-not $EnvOnly) {
    Write-Host '  4. After a few days of stable use, run scripts\RUN-CLEANUP.cmd to reclaim space.'
    Write-Host '     (This moves the .bak copy to Recycle Bin; make sure everything works first.)'
    Write-Host ''
    Write-Host 'If anything looks wrong, run scripts\RUN-ROLLBACK.cmd right away to restore the original state.'
} else {
    Write-Host ''
    Write-Host 'To undo the env-var change, run scripts\RUN-ROLLBACK.cmd (it is safe even without a .bak folder).'
}
