<#
.SYNOPSIS
    Move old ".workbuddy.bak-*" backup folders to the Recycle Bin to free C: space.

.DESCRIPTION
    SAFETY GUARDRAILS:
      - Only targets folders named exactly ".workbuddy.bak-*" in the user profile root.
      - Requires WorkBuddy to be COMPLETELY closed.
      - Defaults to SCAN only. You must pass -Confirm to actually move anything to the Recycle Bin.
      - Moves to Recycle Bin (recoverable), never permanent delete.
      - Shows each folder and its size before acting.

    Usage:
      Scan :  powershell -ExecutionPolicy Bypass -File cleanup-backup.ps1
      Apply:  powershell -ExecutionPolicy Bypass -File cleanup-backup.ps1 -Confirm

.NOTES
    Author : WorkBuddy assistant
    Version: 1.0
#>

param(
    [switch]$Confirm
)

$ErrorActionPreference = 'Stop'

function Log([string]$msg) { Write-Host "[cleanup] $msg" }
function Fail([string]$msg) {
    Write-Host "[cleanup][ERROR] $msg" -ForegroundColor Red
    exit 1
}

# Preflight: WorkBuddy core must be closed; browser extension helper is advisory only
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

# Only exact .workbuddy.bak-* folders in the profile root
$targets = @(Get-ChildItem -LiteralPath $env:USERPROFILE -Directory -Force -Filter '.workbuddy.bak-*' -ErrorAction SilentlyContinue)

if ($targets.Count -eq 0) {
    Log 'No .workbuddy.bak-* backup folders found. Nothing to clean.'
    exit 0
}

Log 'Found the following backup folders:'
$totalBytes = 0
foreach ($t in $targets) {
    $bytes = (Get-ChildItem -LiteralPath $t.FullName -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
    if (-not $bytes) { $bytes = 0 }
    $totalBytes += $bytes
    Log ("  {0}   [{1:N2} GB]" -f $t.FullName, ($bytes / 1GB))
}
Log ("Total: {0} folder(s), {1:N2} GB" -f $targets.Count, ($totalBytes / 1GB))

if (-not $Confirm) {
    Log 'SCANMODE: no changes made. Re-run with -Confirm to move these folders to the Recycle Bin.'
    exit 0
}

Write-Host ''
Write-Host 'WARNING: The folders listed above will be moved to the Recycle Bin.' -ForegroundColor Yellow
Write-Host 'They are recoverable from the Recycle Bin, but C: space is only fully freed after you empty it.' -ForegroundColor Yellow
$answer = Read-Host 'Type YES (uppercase) to continue'
if ($answer -ne 'YES') {
    Log 'Cancelled. Nothing was changed.'
    exit 0
}

Add-Type -AssemblyName Microsoft.VisualBasic

$moved = 0
foreach ($t in $targets) {
    try {
        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory(
            $t.FullName,
            [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
            [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin
        )
        Log "Moved to Recycle Bin: $($t.FullName)"
        $moved++
    } catch {
        Fail "Failed to move $($t.FullName) to the Recycle Bin: $($_.Exception.Message)"
    }
}

Log "Done. $moved folder(s) moved to the Recycle Bin."
