<#
.SYNOPSIS
    Move the OLD profile WorkBuddy data folder to the Recycle Bin,
    only after confirming the migration is active and healthy.

.DESCRIPTION
    SAFETY GUARDRAILS (all must pass before anything is touched):
      - WorkBuddy must be COMPLETELY closed.
      - HKCU\Environment\WORKBUDDY_CONFIG_DIR must equal the new target directory.
      - All 11 critical items must exist in the new target directory.
      - The old "$env:USERPROFILE\.workbuddy" must be a REAL directory (not a junction).
      - Defaults to SCAN only. -Confirm plus typing YES is required to act.
      - By default moves to Recycle Bin (recoverable); -Permanent permanently deletes.

.PARAMETER Target
    New destination directory. Defaults to WORKBUDDY_CONFIG_DIR from the user
    environment (which is set by migrate.ps1).

.PARAMETER Permanent
    Permanently delete the old folder instead of moving it to the Recycle Bin.
    Irreversible; requires an explicit YES confirmation.

    Progress lines starting with "PROGRESS|" are emitted during cleanup so a
    graphical front end can render a live progress bar. Format:
    PROGRESS|phase=<phase>|deleted=<count>|total=<count>|freed=<bytes>|skipped=<count>|name=<file>

.NOTES
    Version: 1.3 (live progress reporting)
#>

param(
    [string]$Source = '',
    [string]$Target = '',
    [switch]$Confirm,
    [switch]$Permanent
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$OldC = if ([string]::IsNullOrWhiteSpace($Source)) { Join-Path $env:USERPROFILE '.workbuddy' } else { $Source.TrimEnd('\') }
$CurrentEnv = [Environment]::GetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', 'User')
if ([string]::IsNullOrWhiteSpace($Target)) {
    $Target = $CurrentEnv
}
$NewF = $Target.TrimEnd('\')

function Log([string]$msg) { Write-Host "[cleanup-c] $msg" }
function Fail([string]$msg) {
    Write-Host "[cleanup-c][ERROR] $msg" -ForegroundColor Red
    exit 1
}
function Emit-Progress([string]$Phase, [long]$Deleted, [long]$Total, [long]$Freed, [long]$Skipped, [string]$Name = '') {
    $safeName = ($Name -replace '[|]', '_')
    Write-Output ("PROGRESS|phase={0}|deleted={1}|total={2}|freed={3}|skipped={4}|name={5}" -f $Phase, $Deleted, $Total, $Freed, $Skipped, $safeName)
}

Log '========== Safety guardrails =========='

# 1) WorkBuddy core must be closed; browser extension helper is advisory only
$procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
    $_.ProcessName -like '*WorkBuddy*' -or $_.ProcessName -like '*workbuddy*'
})
if ($procs.Count -gt 0) {
    Fail "WorkBuddy is still running ($($procs.Count) processes: $(($procs.ProcessName | Select-Object -Unique) -join ', ')). Close it completely and run again."
}
$helpers = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
    $_.ProcessName -like '*browser-extension-native-host*'
})
if ($helpers.Count -gt 0) {
    Log 'WARNING: browser-extension-native-host.exe is still active; any locked file will be skipped and reported.'
}
Log 'No WorkBuddy core process detected. OK.'

# 2) User env var must point to the new target
if ([string]::IsNullOrWhiteSpace($NewF)) {
    Fail 'No target specified and WORKBUDDY_CONFIG_DIR is not set. Pass -Target <path>.'
}
$envVal = [Environment]::GetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', 'User')
if ($envVal -ne $NewF) {
    Fail "WORKBUDDY_CONFIG_DIR is '$envVal', expected '$NewF'. Refusing to delete the old profile folder."
}
Log "WORKBUDDY_CONFIG_DIR confirmed: $envVal"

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
    Fail "Destination is missing critical items: $($missing -join ', '). Refusing to delete the old profile folder."
}
Log "Destination healthy ($($critical.Count) critical items present)."

# 4) Old profile folder must be a real directory, not a junction
if (-not (Test-Path -LiteralPath $OldC)) {
    Log 'Old profile folder no longer exists. Nothing to clean.'
    exit 0
}
$item = Get-Item -LiteralPath $OldC -Force
if ($item.LinkType) {
    Fail "'$OldC' is a link ($($item.LinkType)), not the old data folder. Refusing to touch it."
}
Log "Old profile folder: $OldC"

# 5) Show top-level entry count (avoid slow full recursive crawl)
$topCount = @(Get-ChildItem -LiteralPath $OldC -Force -ErrorAction SilentlyContinue).Count
Log "Old source folder top-level entries: $topCount"

if (-not $Confirm) {
    Log 'SCANMODE: no changes made. Re-run with -Confirm (or -Confirm -Permanent) to clean.'
    exit 0
}

Write-Host ''
if ($Permanent) {
    Write-Host 'WARNING: PERMANENT DELETE - THIS CANNOT BE UNDONE.' -ForegroundColor Red
    Write-Host "The following folder will be permanently deleted, NOT moved to Recycle Bin: $OldC" -ForegroundColor Red
} else {
    Write-Host 'WARNING: The folder listed above will be moved to the Recycle Bin.' -ForegroundColor Yellow
    Write-Host 'It is recoverable from the Recycle Bin, but C: space is only freed after you empty it.' -ForegroundColor Yellow
}
$answer = Read-Host 'Type YES (uppercase) to continue'
if ($answer -ne 'YES') {
    Log 'Cancelled. Nothing was changed.'
    exit 0
}

if ($Permanent) {
    # Guardrail above verified $OldC is a real directory, not a junction.
    # Delete file by file with short retries: a single locked file must not abort the whole cleanup.
    $deletedCount = 0
    $freedBytes = 0
    $skipped = New-Object 'System.Collections.Generic.List[string]'
    $allFiles = @(Get-ChildItem -LiteralPath $OldC -Recurse -Force -File -ErrorAction SilentlyContinue)
    $totalFiles = $allFiles.Count
    Emit-Progress 'delete' 0 $totalFiles 0 0 ''
    $lastEmit = [DateTime]::UtcNow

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
        if (-not $done) {
            $skipped.Add($file.FullName)
        }
        # Throttle progress lines: at most ~4 per second plus every 100 files
        $now = [DateTime]::UtcNow
        if (($deletedCount % 100 -eq 0) -or ($skipped.Count -gt 0) -or (($now - $lastEmit).TotalMilliseconds -ge 250)) {
            Emit-Progress 'delete' ($deletedCount + $skipped.Count) $totalFiles $freedBytes $skipped.Count $file.Name
            $lastEmit = $now
        }
    }
    Emit-Progress 'dirs' $totalFiles $totalFiles $freedBytes $skipped.Count ''
    # Remove empty directories from deepest to shallowest
    $allDirs = @(Get-ChildItem -LiteralPath $OldC -Recurse -Force -Directory -ErrorAction SilentlyContinue |
                 Sort-Object { $_.FullName.Length } -Descending)
    foreach ($dir in $allDirs) {
        try { [System.IO.Directory]::Delete($dir.FullName, $false) } catch {}
    }
    try { [System.IO.Directory]::Delete($OldC, $false) } catch {}
    Emit-Progress 'done' $totalFiles $totalFiles $freedBytes $skipped.Count ''

    Log ("Deleted {0} files ({1:N2} GB)." -f $deletedCount, ($freedBytes / 1GB))
    if ($skipped.Count -gt 0) {
        Log "Skipped $($skipped.Count) locked file(s); reboot and run cleanup again to remove leftovers:"
        $skipped | Select-Object -First 20 | ForEach-Object { Log "  SKIPPED: $_" }
        Write-Host 'WARNING: Some files remained locked. Reboot Windows and run cleanup again.' -ForegroundColor Yellow
    } else {
        Log "Permanently deleted: $OldC"
        Log 'Done. Space is reclaimed immediately; this action cannot be undone.'
    }
} else {
    Emit-Progress 'recycle' 0 0 0 0 ''
    Add-Type -AssemblyName Microsoft.VisualBasic
    try {
        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory(
            $OldC,
            [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
            [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin
        )
        Log "Moved to Recycle Bin: $OldC"
    } catch {
        $hr = '0x{0:X8}' -f $_.Exception.HResult
        Fail "Failed to move '$OldC' to the Recycle Bin (HResult $hr, $($_.Exception.GetType().Name)). Common causes: a file is still locked, or the Recycle Bin quota is insufficient. Note: moving to Recycle Bin does NOT free system-drive space; if space is tight, use -Confirm -Permanent to reclaim space immediately. Original message: $($_.Exception.Message)"
    }
    Emit-Progress 'done' 0 0 0 0 ''
    Log 'Done. Empty the Recycle Bin to fully reclaim C: space.'
}
