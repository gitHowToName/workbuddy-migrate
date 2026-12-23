<#
.SYNOPSIS
    Migrate the WorkBuddy user-data directory from the user profile to another drive.

.DESCRIPTION
    IMPORTANT: Run this script ONLY after WorkBuddy is COMPLETELY closed.

    What it does, in order:
      1. Preflight checks (process stopped, paths valid, target drive available,
         optional lock probe by temporarily renaming and restoring the source)
      2. robocopy the data to the destination (source is NOT touched;
         if destination already exists, does a fast incremental sync)
      3. Lightweight verification (critical files + top-level entries)
      4. Full mode: rename original to ".workbuddy.bak-<timestamp>" (NOT deleted),
         then create a directory junction at the original path;
         -EnvOnly mode: skip rename and junction, only set environment variables
      5. Write probe, set user-level env vars, broadcast WM_SETTINGCHANGE,
         and save a small JSON state record for rollback

    Because the original is never deleted, rollback is always possible.
    A log is written to %TEMP%\workbuddy-migrate.log for troubleshooting.

.PARAMETER Source
    Source directory. Defaults to %USERPROFILE%\.workbuddy.

.PARAMETER Target
    Destination directory. Defaults to WORKBUDDY_CONFIG_DIR if it already points
    outside the user profile; otherwise falls back to D:\WorkBuddyData\.workbuddy.

.PARAMETER EnvOnly
    Skip folder rename and junction creation; only sync data and set env vars.

.NOTES
    Version: 2.3 (lock probe, write probe, env broadcast, state record)
#>

param(
    [string]$Source = '',
    [string]$Target = '',
    [switch]$EnvOnly
)

$ErrorActionPreference = 'Stop'

$HomeCfg = Join-Path $env:USERPROFILE '.workbuddy'
$Src = if ([string]::IsNullOrWhiteSpace($Source)) { $HomeCfg } else { $Source.TrimEnd('\') }
$srcParent = Split-Path -Parent $Src
$srcLeaf = Split-Path -Leaf $Src
$CurrentEnv = [Environment]::GetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', 'User')
if ([string]::IsNullOrWhiteSpace($Target)) {
    if (-not [string]::IsNullOrWhiteSpace($CurrentEnv) -and $CurrentEnv -ne $HomeCfg) {
        $Target = $CurrentEnv
    } else {
        $Target = 'D:\WorkBuddyData\.workbuddy'
    }
}
$Dst  = $Target.TrimEnd('\')
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$BakName = "$srcLeaf.bak-$Stamp"
$BakFull = Join-Path $srcParent $BakName
$LogFile = Join-Path $env:TEMP 'workbuddy-migrate.log'
$StateFile = Join-Path $env:TEMP 'workbuddy-migrate-state.json'

Set-Content -LiteralPath $LogFile -Value "=== WorkBuddy migration started $(Get-Date) ===" -Encoding UTF8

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

function Assert-WorkBuddyStopped([string]$stage) {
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
}

function Test-DirectoryLock([string]$path, [string]$tag) {
    $probeName = "$srcLeaf.lockprobe-$tag"
    $probePath = Join-Path $srcParent $probeName
    try {
        Rename-Item -LiteralPath $path -NewName $probeName -ErrorAction Stop
    } catch {
        return $false
    }
    try {
        Rename-Item -LiteralPath $probePath -NewName $srcLeaf -ErrorAction Stop
        return $true
    } catch {
        try {
            Rename-Item -LiteralPath $probePath -NewName $srcLeaf -ErrorAction SilentlyContinue
        } catch {}
        return $false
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

Log '========== Preflight =========='
Assert-WorkBuddyStopped 'preflight'
Log 'No WorkBuddy process detected. OK.'

if (-not (Test-Path -LiteralPath $Src)) {
    Fail "Source directory not found: $Src"
}
$srcItem = Get-Item -LiteralPath $Src -Force
if ($srcItem.LinkType) {
    Fail "Source is already a link ($($srcItem.LinkType)). Migration appears already done. Nothing to do."
}
Log "Source: $Src"

if ($Dst -eq $Src -or $Dst.StartsWith(($Src + '\'), [StringComparison]::OrdinalIgnoreCase)) {
    Fail "Destination must not be the source directory or inside it: $Dst"
}
$targetDrive = (Split-Path -Qualifier $Dst).TrimEnd(':')
$driveRoot = "${targetDrive}:\"
if (-not (Test-Path -LiteralPath $driveRoot)) {
    Fail "Target drive $driveRoot was not found."
}
$freeTarget = (Get-PSDrive -Name $targetDrive).Free
Log ("Target drive $driveRoot free space before copy: {0:N1} GB" -f ($freeTarget / 1GB))
if ($freeTarget -lt 2GB) {
    Fail "Target drive $driveRoot has less than 2 GB free. Free up space first."
}

# Lock probe: detect a locked source folder BEFORE copying gigabytes of data
Log 'Probing whether the source directory is locked...'
$lockOk = Test-DirectoryLock -path $Src -tag $Stamp
if ($lockOk) {
    Log 'Lock probe OK: source directory can be renamed and restored.'
} elseif ($EnvOnly) {
    Log 'WARNING: source directory is locked; continuing anyway because EnvOnly mode does not rename it.'
    Log 'WARNING: some components may still hold files open; make sure WorkBuddy is fully closed.'
} else {
    Fail 'Lock probe failed: the source directory is held by another process (Explorer, antivirus, indexer, or a background service). Full mode requires renaming this folder. Use RUN-SWITCH-ENV.cmd (-EnvOnly) instead, or restart Windows and retry immediately after login.'
}

if (Test-Path -LiteralPath $Dst) {
    Log "Destination already exists, will run a FAST INCREMENTAL sync: $Dst"
} else {
    New-Item -ItemType Directory -Path $Dst -Force | Out-Null
    Log "Created destination: $Dst"
}

Log '========== Copy (robocopy) =========='
Log 'Copying files. Source is only read, never modified.'
& robocopy $Src $Dst /E /COPY:DAT /DCOPY:DAT /XJ /R:1 /W:1 /NFL /NDL /NP
$rc = $LASTEXITCODE
# robocopy exit codes 0-7 = success, >=8 = failure
if ($rc -ge 8) {
    Fail "robocopy failed with exit code $rc. Original directory is untouched. Nothing was renamed."
}
Log "robocopy finished with code $rc (0-7 means success)."

Log '========== Verify (fast) =========='
$critical = @('settings.json', 'workbuddy.db', 'auth', 'skills', 'plugins',
              'memory', 'sessions', 'projects', 'cache', 'binaries', 'user-state.json')
$missing = @()
foreach ($name in $critical) {
    if (-not (Test-Path -LiteralPath (Join-Path $Dst $name))) {
        $missing += $name
    }
}
if ($missing.Count -gt 0) {
    Fail "Verification failed: missing critical items in destination: $($missing -join ', '). Original untouched."
}
Log "All $($critical.Count) critical items present in destination."

$srcTop = @(Get-ChildItem -LiteralPath $Src -Force -ErrorAction SilentlyContinue).Count
$dstTop = @(Get-ChildItem -LiteralPath $Dst -Force -ErrorAction SilentlyContinue).Count
Log "Top-level entries: source=$srcTop, destination=$dstTop"
if ($dstTop -lt ($srcTop - 10)) {
    Fail "Verification failed: destination has too few top-level entries. Original untouched, nothing renamed."
}
Log 'Verification OK.'

# Re-check process right before the switch-over (copy may have taken a while)
Log '========== Switch over =========='
Assert-WorkBuddyStopped 'switch-over'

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
        Fail "Rename did not produce the expected backup folder. Stopping."
    }
    Log 'Original renamed to backup (kept, not deleted).'

    Log "Creating junction: $Src -> $Dst"
    try {
        New-Item -ItemType Junction -Path $Src -Target $Dst -ErrorAction Stop | Out-Null
    } catch {
        Log 'Junction failed; attempting to restore the original folder name...'
        try {
            Rename-Item -LiteralPath $BakFull -NewName $srcLeaf -ErrorAction Stop
            Log 'Original folder name restored.'
        } catch {
            Log "WARNING: could not automatically restore '$BakFull'. Rename it back to '.workbuddy' manually."
        }
        Fail "Junction creation failed: $($_.Exception.Message)."
    }
    Log 'Junction created at the original path.'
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

Log 'Setting user environment variables...'
[Environment]::SetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', $Dst, 'User')
[Environment]::SetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', $Dst, 'User')
Log "WORKBUDDY_CONFIG_DIR = $Dst"
Log "CODEBUDDY_CONFIG_DIR = $Dst"

try {
    Broadcast-EnvironmentChange
    Log 'WM_SETTINGCHANGE broadcast sent.'
} catch {
    Log 'WM_SETTINGCHANGE broadcast skipped (restart Windows to apply env vars).'
}

# Save state record for GUI / rollback reference
try {
    $state = [ordered]@{
        version   = '1.0'
        timestamp = (Get-Date).ToString('o')
        mode      = $(if ($EnvOnly) { 'EnvOnly' } else { 'Full' })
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
Write-Host '  1. Restart Windows (or Explorer) so the new user environment variables take effect.'
Write-Host '  2. Start WorkBuddy again. Check that history, skills and plugins are intact.'
Write-Host '  3. Confirm the app writes to the new location (check recent file timestamps there).'
if (-not $EnvOnly) {
    Write-Host '  4. After a few days of stable use, run cleanup-backup.cmd to reclaim space.'
    Write-Host '     (This moves the .bak copy to Recycle Bin; make sure everything works first.)'
    Write-Host ''
    Write-Host 'If anything looks wrong, run rollback.cmd right away to restore the original state.'
} else {
    Write-Host ''
    Write-Host 'To undo the env-var change, run rollback.cmd (it is safe even without a .bak folder).'
}
