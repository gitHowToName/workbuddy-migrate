<#
.SYNOPSIS
    Move the OLD profile WorkBuddy data folder to the Recycle Bin, or permanently
    delete it, only after confirming the migration is active and healthy.

.DESCRIPTION
    SAFETY GUARDRAILS (all must pass before anything is touched):
      - WorkBuddy core must be COMPLETELY closed.
      - Active config env var (WORKBUDDY_CONFIG_DIR -> CODEBUDDY_CONFIG_DIR)
        must equal the new target directory.
      - All 11 critical items must exist in the new target directory.
      - The old folder must be a REAL directory (not a junction).
      - Detects post-migration active writes in the old folder; blocks cleaning
        unless -AllowActiveLegacy is passed (add a Junction fallback instead).
      - Defaults to SCAN only. -Confirm plus typing YES is required to act.
      - Both Recycle Bin and Permanent modes emit live PROGRESS| lines.

    Progress format:
      PROGRESS|phase=<phase>|deleted=<count>|total=<count>|freed=<bytes>|skipped=<count>|name=<file>

.NOTES
    Version: 1.4 (live progress for both modes, env priority chain)
#>

param(
    [string]$Source = '',
    [string]$Target = '',
    [switch]$Confirm,
    [switch]$Permanent,
    [switch]$AllowActiveLegacy
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

function Log([string]$msg) { Write-Host "[cleanup-c] $msg" }
function Fail([string]$msg) {
    Write-Host "[cleanup-c][ERROR] $msg" -ForegroundColor Red
    exit 1
}
function Emit-Progress([string]$Phase, [long]$Deleted, [long]$Total, [long]$Freed, [long]$Skipped, [string]$Name = '') {
    $safeName = ($Name -replace '[|]', '_')
    Write-Output ("PROGRESS|phase={0}|deleted={1}|total={2}|freed={3}|skipped={4}|name={5}" -f $Phase, $Deleted, $Total, $Freed, $Skipped, $safeName)
}
function Get-ActiveConfigDir {
    $v1 = [Environment]::GetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', 'User')
    if (-not [string]::IsNullOrWhiteSpace($v1)) { return $v1 }
    return [Environment]::GetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', 'User')
}
function Normalize-DirPath([string]$path) {
    $raw = $path.Trim().Trim('"')
    $full = [System.IO.Path]::GetFullPath($raw)
    if ($full -match '^[A-Za-z]:$') { $full += '\' }
    return $full.TrimEnd('\') -replace '^([A-Za-z]:)$', '$1\'
}

$OldC = Normalize-DirPath $(if ([string]::IsNullOrWhiteSpace($Source)) { Join-Path $env:USERPROFILE '.workbuddy' } else { $Source })
$envVal = Get-ActiveConfigDir
$NewF = if ([string]::IsNullOrWhiteSpace($Target)) { $envVal } else { Normalize-DirPath $Target }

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

# 2) Active user env var must point to the new target
if ([string]::IsNullOrWhiteSpace($NewF)) {
    Fail 'No target specified and neither WORKBUDDY_CONFIG_DIR nor CODEBUDDY_CONFIG_DIR is set. Pass -Target <path>.'
}
if ([string]::IsNullOrWhiteSpace($envVal)) {
    Fail "No active config environment variable found; expected '$NewF'. Set WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR before cleaning."
}
if ([System.IO.Path]::GetFullPath($envVal) -ne [System.IO.Path]::GetFullPath($NewF)) {
    Fail "Active config env var is '$envVal', expected '$NewF'. Refusing to delete the old profile folder."
}
Log "Active config env var confirmed: $envVal"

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

# 5) Show top-level entry count (avoid slow full recursive crawl in scan mode)
$topEntries = @(Get-ChildItem -LiteralPath $OldC -Force -ErrorAction SilentlyContinue)
$topCount = $topEntries.Count
Log "Old source folder top-level entries: $topCount"

# 5.5) Detect active writes after migration (components ignoring env vars)
$activeCutoff = (Get-Date).AddDays(-7)
$recentTop = @($topEntries | Where-Object { $_.LastWriteTime -ge $activeCutoff })
$recentFiles = @()
if ($recentTop.Count -gt 0) {
    $candidates = @(
        foreach ($entry in $recentTop) {
            if ($entry.PSIsContainer) {
                Get-ChildItem -LiteralPath $entry.FullName -Recurse -Force -File -ErrorAction SilentlyContinue |
                    Where-Object { $_.LastWriteTime -ge $activeCutoff }
            } else {
                $entry
            }
        }
    )
    $recentFiles = @($candidates | Sort-Object LastWriteTime -Descending | Select-Object -First 10)
}
if ($recentFiles.Count -gt 0) {
    Write-Host "[cleanup-c][ACTIVE_LEGACY] Old folder has $($recentFiles.Count)+ file(s) modified within the last 7 days:" -ForegroundColor Yellow
    foreach ($f in $recentFiles) {
        Write-Host ("[cleanup-c][ACTIVE_LEGACY]   {0}  ({1})" -f $f.FullName, $f.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))
    }
    Write-Host '[cleanup-c][ACTIVE_LEGACY] Some WorkBuddy components ignore config env vars and hardcode %USERPROFILE%\.workbuddy.' -ForegroundColor Yellow
    Write-Host '[cleanup-c][ACTIVE_LEGACY] Run scripts\RUN-ENABLE-JUNCTION.cmd to add a Junction fallback before cleaning.' -ForegroundColor Yellow
    if ($Confirm -and -not $AllowActiveLegacy) {
        Fail 'Active writes detected in the old folder. Add a Junction fallback first (scripts\RUN-ENABLE-JUNCTION.cmd), or pass -AllowActiveLegacy if you deliberately want to delete these files.'
    }
}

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
    Write-Host 'It is recoverable, but C: space is only freed after you empty the Recycle Bin.' -ForegroundColor Yellow
}
$answer = Read-Host 'Type YES (uppercase) to continue'
if ($answer -ne 'YES') {
    Log 'Cancelled. Nothing was changed.'
    exit 0
}

$deletedCount = 0
$freedBytes = [long]0
$skipped = New-Object 'System.Collections.Generic.List[string]'
$allFiles = @(Get-ChildItem -LiteralPath $OldC -Recurse -Force -File -ErrorAction SilentlyContinue)
$totalFiles = $allFiles.Count
$lastEmit = [DateTime]::UtcNow

function Emit-Throttled([string]$Phase, [string]$Name) {
    $now = [DateTime]::UtcNow
    if (($deletedCount % 100 -eq 0) -or ($skipped.Count -gt 0) -or (($now - $lastEmit).TotalMilliseconds -ge 250)) {
        Emit-Progress $Phase ($deletedCount + $skipped.Count) $totalFiles $freedBytes $skipped.Count $Name
        $script:lastEmit = $now
    }
}

if ($Permanent) {
    Emit-Progress 'delete' 0 $totalFiles 0 0 ''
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
        if (-not $done) { $skipped.Add($file.FullName) }
        Emit-Throttled 'delete' $file.Name
    }
    Emit-Progress 'dirs' $totalFiles $totalFiles $freedBytes $skipped.Count ''
    $allDirs = @(Get-ChildItem -LiteralPath $OldC -Recurse -Force -Directory -ErrorAction SilentlyContinue |
                 Sort-Object { $_.FullName.Length } -Descending)
    foreach ($dir in $allDirs) {
        try { [System.IO.Directory]::Delete($dir.FullName, $false) } catch {}
    }
    try { [System.IO.Directory]::Delete($OldC, $false) } catch {}
    Emit-Progress 'done' $totalFiles $totalFiles $freedBytes $skipped.Count ''
} else {
    # Recycle Bin mode: move top-level entries as a whole first (fast, few bin items),
    # falling back to per-file recycle on a locked directory so progress stays live.
    Add-Type -AssemblyName Microsoft.VisualBasic
    Emit-Progress 'recycle' 0 $totalFiles 0 0 ''
    $topEntries = @(Get-ChildItem -LiteralPath $OldC -Force -ErrorAction SilentlyContinue)

    foreach ($entry in $topEntries) {
        $entryFiles = @()
        if ($entry.PSIsContainer) {
            if ($entry.LinkType) {
                try { [System.IO.Directory]::Delete($entry.FullName, $false); continue } catch {}
            }
            $entryFiles = @(Get-ChildItem -LiteralPath $entry.FullName -Recurse -Force -File -ErrorAction SilentlyContinue)
        } else {
            $entryFiles = @($entry)
        }
        $entryBytes = ($entryFiles | Measure-Object -Property Length -Sum).Sum
        if (-not $entryBytes) { $entryBytes = 0 }

        $moved = $false
        try {
            if ($entry.PSIsContainer) {
                [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory(
                    $entry.FullName,
                    [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
                    [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
            } else {
                [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(
                    $entry.FullName,
                    [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
                    [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
            }
            $moved = $true
        } catch {
            $moved = $false
        }

        if ($moved) {
            $deletedCount += $entryFiles.Count
            $freedBytes += [long]$entryBytes
            Emit-Throttled 'recycle' $entry.Name
        } else {
            # Fallback: recycle files individually; a single locked file must not abort cleanup
            foreach ($file in $entryFiles) {
                $fileDone = $false
                for ($attempt = 0; $attempt -lt 3; $attempt++) {
                    try {
                        if ($file.IsReadOnly) { $file.IsReadOnly = $false }
                        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(
                            $file.FullName,
                            [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
                            [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
                        $deletedCount++
                        $freedBytes += $file.Length
                        $fileDone = $true
                        break
                    } catch {
                        Start-Sleep -Milliseconds 200
                    }
                }
                if (-not $fileDone) { $skipped.Add($file.FullName) }
                Emit-Throttled 'recycle' $file.Name
            }
            if ($entry.PSIsContainer -and -not $entry.LinkType) {
                $dirs = @(Get-ChildItem -LiteralPath $entry.FullName -Recurse -Force -Directory -ErrorAction SilentlyContinue |
                          Sort-Object { $_.FullName.Length } -Descending)
                foreach ($dir in $dirs) {
                    try { [System.IO.Directory]::Delete($dir.FullName, $false) } catch {}
                }
                try { [System.IO.Directory]::Delete($entry.FullName, $false) } catch {}
            }
        }
    }
    try { [System.IO.Directory]::Delete($OldC, $false) } catch {}
    Emit-Progress 'done' $totalFiles $totalFiles $freedBytes $skipped.Count ''
}

Log ("Processed {0} files ({1:N2} GB)." -f $deletedCount, ($freedBytes / 1GB))
if ($skipped.Count -gt 0) {
    Log "Skipped $($skipped.Count) locked file(s); reboot and run cleanup again to remove leftovers:"
    $skipped | Select-Object -First 20 | ForEach-Object { Log "  SKIPPED: $_" }
    Write-Host 'WARNING: Some files remained locked. Reboot Windows and run cleanup again.' -ForegroundColor Yellow
} else {
    if ($Permanent) {
        Log "Permanently deleted: $OldC"
        Log 'Done. Space is reclaimed immediately; this action cannot be undone.'
    } else {
        Log "Moved to Recycle Bin: $OldC"
        Log 'Done. Empty the Recycle Bin to fully reclaim C: space.'
    }
}
