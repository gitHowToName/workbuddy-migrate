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
    [switch]$Permanent
)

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

Log '========== Safety guardrails =========='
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

$targets = @(Get-ChildItem -LiteralPath $srcParent -Directory -Force -Filter "$srcLeaf.bak-*" -ErrorAction SilentlyContinue |
             Where-Object { -not $_.LinkType })
if ($targets.Count -eq 0) {
    Log "No $srcLeaf.bak-* backup folders found. Nothing to clean."
    exit 0
}

$active = Get-ActiveConfigDir
if ([string]::IsNullOrWhiteSpace($active)) {
    Fail 'No active config environment variable found. Refusing to delete backups while migration is not active.'
}
$activeFull = [System.IO.Path]::GetFullPath($active)
$srcFull = [System.IO.Path]::GetFullPath($Src)
if ($activeFull -eq $srcFull) {
    Fail "Active config env var points to '$Src' itself; migration does not appear active. Refusing to delete backups."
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
    Fail "Active data directory '$activeFull' is missing critical items: $($missing -join ', '). Refusing to delete backups."
}
foreach ($bak in $targets) {
    $bakFull = [System.IO.Path]::GetFullPath($bak.FullName)
    if ($activeFull -eq $bakFull -or $activeFull.StartsWith(($bakFull + '\'), [StringComparison]::OrdinalIgnoreCase)) {
        Fail "Active config env var points inside a backup folder '$bakFull'. Refusing to delete backups."
    }
}
if (Test-Path -LiteralPath $Src) {
    $srcItem = Get-Item -LiteralPath $Src -Force
    if (-not $srcItem.LinkType) {
        Fail "A real directory still exists at '$Src'. Refusing to delete backups until the junction switch-over is confirmed."
    }
    if ($srcItem.LinkType -ne 'Junction') {
        Fail "'$Src' is a $($srcItem.LinkType), not a Junction. Refusing to delete backups."
    }
    $linkTarget = @($srcItem.Target)[0]
    if ([string]::IsNullOrWhiteSpace($linkTarget) -or
        [System.IO.Path]::GetFullPath($linkTarget) -ne $activeFull) {
        Fail "Junction at '$Src' points to '$linkTarget', not to the active data directory '$activeFull'. Refusing to delete backups."
    }
}
Log "Active data directory healthy: $activeFull"

Log 'Found the following backup folders:'
$totalBytes = [long]0
foreach ($t in $targets) {
    $bytes = (Get-ChildItem -LiteralPath $t.FullName -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
    if (-not $bytes) { $bytes = 0 }
    $totalBytes += [long]$bytes
    Log ("  {0}   [{1:N2} GB]" -f $t.FullName, ($bytes / 1GB))
}
Log ("Total: {0} folder(s), {1:N2} GB" -f $targets.Count, ($totalBytes / 1GB))

if (-not $Confirm) {
    Log 'SCANMODE: no changes made. Re-run with -Confirm (or -Confirm -Permanent) to clean.'
    exit 0
}

Write-Host ''
if ($Permanent) {
    Write-Host 'WARNING: PERMANENT DELETE - THIS CANNOT BE UNDONE.' -ForegroundColor Red
} else {
    Write-Host 'WARNING: The folders listed above will be moved to the Recycle Bin.' -ForegroundColor Yellow
    Write-Host 'They are recoverable, but C: space is only fully freed after you empty it.' -ForegroundColor Yellow
}
$answer = Read-Host 'Type YES (uppercase) to continue'
if ($answer -ne 'YES') {
    Log 'Cancelled. Nothing was changed.'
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

Log ("Processed {0} files ({1:N2} GB)." -f $deletedCount, ($freedBytes / 1GB))
if ($skipped.Count -gt 0) {
    Log "Skipped $($skipped.Count) locked file(s); reboot and run cleanup again."
    $skipped | Select-Object -First 20 | ForEach-Object { Log "  SKIPPED: $_" }
} elseif ($Permanent) {
    Log "Done. $($targets.Count) backup folder(s) permanently deleted."
} else {
    Log "Done. $($targets.Count) backup folder(s) moved to Recycle Bin; empty it to reclaim space."
}
