<#
.SYNOPSIS
    Migrate the WorkBuddy user-data directory from the user profile to another drive.

.DESCRIPTION
    IMPORTANT: Run this script ONLY after WorkBuddy is COMPLETELY closed.
    Running it from inside WorkBuddy is unsafe and will be refused.

    What it does, in order:
      1. Preflight checks (process stopped, paths valid, target drive available)
      2. robocopy the data to the destination (source is NOT touched;
         if destination already exists, does a fast incremental sync)
      3. Lightweight verification (critical files + top-level entries;
         avoids a full recursive crawl which is extremely slow here)
      4. Full mode: rename the original directory to ".workbuddy.bak-<timestamp>"
         (NOT deleted), then create a directory junction at the original path
         -EnvOnly mode: skip rename and junction, only set environment variables
      5. Set user-level env vars WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR -> destination

    Because the original is never deleted, rollback is always possible.
    Use rollback.cmd to undo, and cleanup-backup.cmd / cleanup-c-folder.cmd to
    reclaim space after verifying.

    A log is written to %TEMP%\workbuddy-migrate.log for troubleshooting.

.PARAMETER Target
    Destination directory. Defaults to WORKBUDDY_CONFIG_DIR if it already points
    outside the user profile; otherwise falls back to D:\WorkBuddyData\.workbuddy.

.PARAMETER EnvOnly
    Skip folder rename and junction creation; only sync data and set env vars.
    Useful when the source folder is locked by another process.

.NOTES
    Version: 2.2 (portable target path)
#>

param(
    [string]$Target = '',
    [switch]$EnvOnly
)

$ErrorActionPreference = 'Stop'

$Src  = Join-Path $env:USERPROFILE '.workbuddy'
$HomeCfg = Join-Path $env:USERPROFILE '.workbuddy'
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
$BakName = ".workbuddy.bak-$Stamp"
$LogFile = Join-Path $env:TEMP 'workbuddy-migrate.log'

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
        Fail "[$stage] WorkBuddy is still running ($($procs.Count) processes). Close it completely (tray icon -> Exit, then check Task Manager for WorkBuddy-app) and run this script again."
    }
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
# Allow a small difference for runtime-created temp files on the source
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
        Fail "Rename failed: $($_.Exception.Message). The folder is likely locked by another process (Explorer, antivirus, indexer, or a background service). Options: (1) restart Windows and run RUN-MIGRATE.cmd immediately after login; (2) use RUN-SWITCH-ENV.cmd (-EnvOnly mode) which needs no rename. Original directory is untouched and data on F: is intact."
    }
    if (-not (Test-Path -LiteralPath (Join-Path $env:USERPROFILE $BakName))) {
        Fail "Rename did not produce the expected backup folder. Stopping."
    }
    Log 'Original renamed to backup (kept, not deleted).'

    Log "Creating junction: $Src -> $Dst"
    try {
        New-Item -ItemType Junction -Path $Src -Target $Dst -ErrorAction Stop | Out-Null
    } catch {
        Fail "Junction creation failed: $($_.Exception.Message). Restore the backup folder name manually or run rollback.cmd."
    }
    Log 'Junction created at the original path.'
}

Log 'Setting user environment variables...'
[Environment]::SetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', $Dst, 'User')
[Environment]::SetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', $Dst, 'User')
Log "WORKBUDDY_CONFIG_DIR = $Dst"
Log "CODEBUDDY_CONFIG_DIR = $Dst"

Log '========== Done =========='
Write-Host ''
Write-Host 'Migration finished successfully.' -ForegroundColor Green
if ($EnvOnly) {
    Write-Host "Mode               : EnvOnly (C: folder left in place, no junction)"
    Write-Host "Original C: folder : $Src (still present; delete manually after confirming F: works)"
} else {
    Write-Host "Original data kept at : $(Join-Path $env:USERPROFILE $BakName)"
}
Write-Host "New data location    : $Dst"
Write-Host "Log file             : $LogFile"
Write-Host ''
Write-Host 'Next steps:'
Write-Host '  1. Restart Windows (or Explorer) so the new user environment variables take effect.'
Write-Host '  2. Start WorkBuddy again. Check that history, skills and plugins are intact.'
Write-Host '  3. Confirm the app writes to F: (check recent file timestamps under the new path).'
if (-not $EnvOnly) {
    Write-Host '  4. After a few days of stable use, run cleanup-backup.cmd to free C: space.'
    Write-Host '     (This moves the .bak copy to Recycle Bin; make sure everything works first.)'
    Write-Host ''
    Write-Host 'If anything looks wrong, run rollback.cmd right away to restore the original state.'
} else {
    Write-Host ''
    Write-Host 'To undo the env-var change, run rollback.cmd (it is safe even without a .bak folder).'
}
