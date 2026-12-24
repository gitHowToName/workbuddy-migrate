<#
.SYNOPSIS
    Archive the old WorkBuddy data folder into a compressed package, optionally
    deleting the original backup ONLY after the archive passes integrity checks.

.DESCRIPTION
    Purpose: free up disk space while keeping a recoverable archive of the old
    data directory. The top-level folder name is preserved inside the archive,
    so extracting it into the original parent directory restores the folder.

    Compression backend:
      - 7-Zip (7z.exe, -mx3) when a .7z archive is requested and 7z.exe is found
        in common install locations or on PATH.
      - .NET System.IO.Compression.ZipFile when a .zip archive is requested
        (or 7-Zip is not installed) -> zero external dependencies.

    Strict refusals:
      - Archive located inside the source folder (self-compression).
      - Archive already exists (never overwrite).
      - Source is a reparse point / junction / symlink.
      - WorkBuddy core process is still running.

    Integrity verification (mandatory before any deletion):
      - 7z: "7z t" tests every entry.
      - Zip: ZipFile.OpenRead checks entry count, relative names, uncompressed
        lengths, total size and reads every entry stream (CRC check).

    Deletion guardrails (-Confirm -DeleteBackup only; default never deletes):
      - WorkBuddy core stopped.
      - WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR points to a healthy current
        target directory containing all 11 critical items, and that target is
        NOT inside the source being deleted.
      - Source is still a real directory (not a link).
      - Default deletion moves to the Recycle Bin; -Permanent requires typing
        YES and deletes permanently. If verification fails, nothing is deleted.

    A log is appended to %TEMP%\workbuddy-migrate.log.

.PARAMETER Source
    Directory to archive. Defaults to %USERPROFILE%\.workbuddy.

.PARAMETER Archive
    Output archive path. Defaults to "<source parent>\<source name>.archive-<timestamp>.7z"
    (or .zip when 7-Zip is unavailable). The extension selects the backend.

.PARAMETER Confirm
    Perform the archive. Without this switch the script only scans and reports.

.PARAMETER DeleteBackup
    After a successful integrity check, ask whether to delete the original
    source directory. Requires -Confirm.

.PARAMETER Permanent
    With -DeleteBackup, permanently delete the original instead of sending it
    to the Recycle Bin. Requires an explicit YES answer.

.PARAMETER Stream
    Emit PROGRESS|phase=...|deleted=...|total=...|freed=...|skipped=...|name=...
    lines (same format as cleanup-c-folder.ps1) for graphical front ends.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File archive-backup.ps1
    powershell -ExecutionPolicy Bypass -File archive-backup.ps1 -Confirm -Stream
    powershell -ExecutionPolicy Bypass -File archive-backup.ps1 -Source 'D:\WorkBuddyData\.workbuddy' -Archive 'D:\WorkBuddyData\.workbuddy.archive-20261224-120000.7z' -Confirm -DeleteBackup

.NOTES
    Version: 1.0
#>

param(
    [string]$Source = '',
    [string]$Archive = '',
    [switch]$Confirm,
    [switch]$DeleteBackup,
    [switch]$Permanent,
    [switch]$Stream
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$LogFile = Join-Path $env:TEMP 'workbuddy-migrate.log'

function Normalize-Path([string]$p) {
    if ([string]::IsNullOrWhiteSpace($p)) { return '' }
    $full = [System.IO.Path]::GetFullPath($p)
    if ($full.Length -gt 3) { $full = $full.TrimEnd('\') }
    return $full
}

function Log([string]$msg) {
    $line = "[archive-backup] $msg"
    Write-Host $line
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 -ErrorAction Stop } catch {}
}

function Fail([string]$msg) {
    $line = "[archive-backup][ERROR] $msg"
    Write-Host $line -ForegroundColor Red
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 -ErrorAction Stop } catch {}
    exit 1
}

function Emit-Progress([string]$Phase, [long]$Deleted, [long]$Total, [long]$Freed, [long]$Skipped, [string]$Name = '') {
    if (-not $Stream) { return }
    $safeName = ($Name -replace '[|]', '_')
    Write-Output ("PROGRESS|phase={0}|deleted={1}|total={2}|freed={3}|skipped={4}|name={5}" -f $Phase, $Deleted, $Total, $Freed, $Skipped, $safeName)
}

function Assert-ReparseFree([object]$item, [string]$label) {
    if ($item.LinkType -or (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)) {
        Fail "$label is a reparse point / link ($($item.LinkType)); refusing to touch it."
    }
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
        Fail "[$stage] WorkBuddy is still running ($($procs.Count) processes: $(($procs.ProcessName | Select-Object -Unique) -join ', ')). Close it completely and run again."
    }
    $helpers = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessName -like '*browser-extension-native-host*'
    })
    if ($helpers.Count -gt 0) {
        Log "[$stage] WARNING: browser-extension-native-host.exe is still active; it does not write WorkBuddy data."
    }
    Log "[$stage] No WorkBuddy core process detected. OK."
}

function Find-7Zip {
    $candidates = @()
    if ($env:ProgramFiles) { $candidates += (Join-Path $env:ProgramFiles '7-Zip\7z.exe') }
    if (${env:ProgramFiles(x86)}) { $candidates += (Join-Path ${env:ProgramFiles(x86)} '7-Zip\7z.exe') }
    if ($env:LOCALAPPDATA) { $candidates += (Join-Path $env:LOCALAPPDATA 'Programs\7-Zip\7z.exe') }
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c -PathType Leaf) { return $c }
    }
    foreach ($cmdName in @('7z.exe', '7z')) {
        $cmd = Get-Command $cmdName -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cmd) { return $cmd.Source }
    }
    return ''
}

function Invoke-7Zip([string]$exe, [string[]]$argList) {
    $oldEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = (& $exe @argList 2>&1 | Out-String)
        $rc = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $oldEap
    }
    return [pscustomobject]@{ ExitCode = $rc; Output = $output }
}

try { Add-Content -LiteralPath $LogFile -Value "=== WorkBuddy archive-backup started $(Get-Date) ===" -Encoding UTF8 } catch {}

Log '========== Preflight =========='
Assert-WorkBuddyStopped 'preflight'

$Src = if ([string]::IsNullOrWhiteSpace($Source)) { Normalize-Path (Join-Path $env:USERPROFILE '.workbuddy') } else { Normalize-Path $Source }
$srcParent = Split-Path -Parent $Src
$srcLeaf = Split-Path -Leaf $Src

if (-not (Test-Path -LiteralPath $Src)) {
    Fail "Source directory not found: $Src"
}
$srcItem = Get-Item -LiteralPath $Src -Force
if (-not $srcItem.PSIsContainer) {
    Fail "Source is not a directory: $Src"
}
Assert-ReparseFree $srcItem 'Source'
Log "Source: $Src"

$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$sevenZip = Find-7Zip

if ([string]::IsNullOrWhiteSpace($Archive)) {
    $defaultExt = if (-not [string]::IsNullOrWhiteSpace($sevenZip)) { '.7z' } else { '.zip' }
    $Archive = Join-Path $srcParent ("{0}.archive-{1}{2}" -f $srcLeaf, $Stamp, $defaultExt)
}
$ArchiveFull = Normalize-Path $Archive
$archiveExt = [System.IO.Path]::GetExtension($ArchiveFull).ToLowerInvariant()
if ($archiveExt -eq '.7z') {
    if ([string]::IsNullOrWhiteSpace($sevenZip)) {
        Fail '7-Zip (7z.exe) was not found; install 7-Zip or specify a .zip archive path for the .NET fallback.'
    }
    $use7z = $true
} elseif ($archiveExt -eq '.zip') {
    $use7z = $false
} else {
    Fail "Unsupported archive extension '$archiveExt'. Use .7z (7-Zip) or .zip (.NET ZipFile)."
}

$archiveParent = Split-Path -Parent $ArchiveFull
$archiveLeaf = Split-Path -Leaf $ArchiveFull

# Strict refusal: archive inside source (self-compression)
if (Test-PathInside -child $ArchiveFull -parent $Src) {
    Fail "Archive path must not be the source directory or inside it: $ArchiveFull"
}
# Strict refusal: writing through a link ancestor
$probe = $archiveParent
while (-not [string]::IsNullOrEmpty($probe)) {
    if (Test-Path -LiteralPath $probe) {
        $probeItem = Get-Item -LiteralPath $probe -Force
        if ($probeItem.LinkType -or (($probeItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)) {
            Fail "Archive parent '$probe' is a link; refusing to write through it."
        }
    }
    if ($probe -eq $srcParent) { break }
    $next = Split-Path -Parent $probe
    if ([string]::IsNullOrEmpty($next) -or $next -eq $probe) { break }
    $probe = Normalize-Path $next
}
# Strict refusal: never overwrite an existing archive
if (Test-Path -LiteralPath $ArchiveFull) {
    Fail "Archive already exists; refusing to overwrite: $ArchiveFull"
}
if (-not (Test-Path -LiteralPath $archiveParent -PathType Container)) {
    New-Item -ItemType Directory -Path $archiveParent -Force | Out-Null
    Log "Created archive parent: $archiveParent"
}
$archiveDrive = (Split-Path -Qualifier $ArchiveFull).TrimEnd(':')
$freeArchive = (Get-PSDrive -Name $archiveDrive).Free
Log ("Archive target: {0} (backend: {1}, free on {2}: {3:N1} GB)" -f $ArchiveFull, $(if ($use7z) { '7-Zip -mx3' } else { '.NET ZipFile' }), "${archiveDrive}:", ($freeArchive / 1GB))

# Enumerate source (skip reparse points so junctions are never followed)
$allEntries = @(Get-ChildItem -LiteralPath $Src -Recurse -Force -ErrorAction Stop)
$allFiles = @($allEntries | Where-Object { (-not $_.PSIsContainer) -and (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) })
$allDirs = @($allEntries | Where-Object { $_.PSIsContainer -and (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) })
$linkCount = $allEntries.Count - $allFiles.Count - $allDirs.Count
$srcBytes = 0L
foreach ($f in $allFiles) { $srcBytes += $f.Length }
$totalFiles = $allFiles.Count
Log ("Source entries: {0} files, {1} directories, {2} reparse point(s) skipped; {3:N2} GB" -f $totalFiles, $allDirs.Count, $linkCount, ($srcBytes / 1GB))
if ($linkCount -gt 0) {
    Log 'WARNING: reparse points inside the source are not archived and are not traversed.'
}

if (-not $Confirm) {
    Log 'SCANMODE: no changes made. Re-run with -Confirm to create the archive; add -DeleteBackup to delete the original after verification.'
    Emit-Progress 'done' 0 $totalFiles 0 0 ''
    exit 0
}

Log '========== Compress =========='
if (-not $use7z) {
    $large = @($allFiles | Where-Object { $_.Length -gt 2GB })
    if ($large.Count -gt 0) {
        Log "WARNING: $($large.Count) file(s) exceed 2 GB; the .NET ZipFile backend may fail on very large entries. Prefer a .7z archive with 7-Zip."
    }
}
Emit-Progress 'preflight' 0 $totalFiles 0 0 ''
Emit-Progress 'compress' 0 $totalFiles 0 0 $srcLeaf

if ($use7z) {
    Log "Running 7-Zip: $sevenZip a -t7z -mx3 -y <archive> <source>"
    $res = Invoke-7Zip -exe $sevenZip -argList @('a', '-t7z', '-mx3', '-y', '-bso0', $ArchiveFull, $Src)
    if ($res.ExitCode -ne 0) {
        Log "7-Zip output: $($res.Output.Trim())"
        Fail "7-Zip compression failed (exit code $($res.ExitCode)). Source directory is untouched."
    }
    Emit-Progress 'compress' $totalFiles $totalFiles 0 0 $archiveLeaf
} else {
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::Open($ArchiveFull, [System.IO.Compression.ZipArchiveMode]::Create)
    $processed = 0
    $lastEmit = [DateTime]::UtcNow
    try {
        foreach ($d in $allDirs) {
            $rel = $d.FullName.Substring($Src.Length + 1).Replace('\', '/')
            [void]$zip.CreateEntry(("$srcLeaf/$rel/"))
        }
        foreach ($f in $allFiles) {
            $rel = $f.FullName.Substring($Src.Length + 1).Replace('\', '/')
            [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $f.FullName, ("$srcLeaf/$rel"), [System.IO.Compression.CompressionLevel]::Optimal)
            $processed++
            $now = [DateTime]::UtcNow
            if ($Stream -and (($processed % 100 -eq 0) -or (($now - $lastEmit).TotalMilliseconds -ge 250))) {
                Emit-Progress 'compress' $processed $totalFiles 0 0 $f.Name
                $lastEmit = $now
            }
        }
    } finally {
        $zip.Dispose()
    }
    Emit-Progress 'compress' $totalFiles $totalFiles 0 0 $archiveLeaf
}

if (-not (Test-Path -LiteralPath $ArchiveFull -PathType Leaf)) {
    Fail "Archive file was not created: $ArchiveFull"
}
$archiveSize = (Get-Item -LiteralPath $ArchiveFull).Length
Log ("Archive created: {0} ({1:N2} GB)" -f $ArchiveFull, ($archiveSize / 1GB))

Log '========== Integrity verification =========='
Emit-Progress 'verify' $totalFiles $totalFiles 0 0 $archiveLeaf

if ($use7z) {
    $res = Invoke-7Zip -exe $sevenZip -argList @('t', '-y', $ArchiveFull)
    if ($res.ExitCode -ne 0) {
        Fail "Integrity check '7z t' failed (exit code $($res.ExitCode)). Original backup is NOT deleted. Output: $($res.Output.Trim())"
    }
    Log 'Integrity check OK (7z t passed).'
} else {
    $expectedFiles = @{}
    $expectedDirs = @{}
    foreach ($f in $allFiles) {
        $rel = $f.FullName.Substring($Src.Length + 1).Replace('\', '/')
        $expectedFiles["$srcLeaf/$rel"] = $f.Length
    }
    foreach ($d in $allDirs) {
        $rel = $d.FullName.Substring($Src.Length + 1).Replace('\', '/')
        $expectedDirs["$srcLeaf/$rel/"] = $true
    }
    $expectedCount = $expectedFiles.Count + $expectedDirs.Count
    $zip = [System.IO.Compression.ZipFile]::OpenRead($ArchiveFull)
    try {
        if ($zip.Entries.Count -ne $expectedCount) {
            Fail "Integrity check failed: archive has $($zip.Entries.Count) entries, expected $expectedCount. Original backup is NOT deleted."
        }
        $seen = 0
        $checkedBytes = 0L
        foreach ($entry in $zip.Entries) {
            if ($entry.FullName.EndsWith('/')) {
                if (-not $expectedDirs.ContainsKey($entry.FullName)) {
                    Fail "Integrity check failed: unexpected directory entry '$($entry.FullName)'. Original backup is NOT deleted."
                }
            } else {
                if (-not $expectedFiles.ContainsKey($entry.FullName)) {
                    Fail "Integrity check failed: unexpected file entry '$($entry.FullName)'. Original backup is NOT deleted."
                }
                if ($entry.Length -ne $expectedFiles[$entry.FullName]) {
                    Fail "Integrity check failed: length mismatch for '$($entry.FullName)' ($($entry.Length) vs $($expectedFiles[$entry.FullName])). Original backup is NOT deleted."
                }
                $stream = $entry.Open()
                try { $stream.CopyTo([System.IO.Stream]::Null) } finally { $stream.Dispose() }
                $checkedBytes += $entry.Length
            }
            $seen++
        }
        if ($seen -ne $expectedCount -or $checkedBytes -ne $srcBytes) {
            Fail "Integrity check failed: verified $seen/$expectedCount entries and $checkedBytes/$srcBytes bytes. Original backup is NOT deleted."
        }
    } finally {
        $zip.Dispose()
    }
    Log "Integrity check OK ($expectedCount entries, $srcBytes bytes read and matched)."
}

if (-not $DeleteBackup) {
    Log 'Original backup left untouched (-DeleteBackup not specified).'
    Log '========== DONE =========='
    Emit-Progress 'done' $totalFiles $totalFiles 0 0 ''
    exit 0
}

Log '========== Deletion guardrails =========='
Assert-WorkBuddyStopped 'delete'

$srcCheck = Get-Item -LiteralPath $Src -Force -ErrorAction Stop
Assert-ReparseFree $srcCheck 'Source'

$envWB = [Environment]::GetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', 'User')
$envCB = [Environment]::GetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', 'User')
if (-not [string]::IsNullOrWhiteSpace($envWB) -and -not [string]::IsNullOrWhiteSpace($envCB) -and $envWB -ne $envCB) {
    Fail 'WORKBUDDY_CONFIG_DIR and CODEBUDDY_CONFIG_DIR point to different directories. Refusing to delete the original backup.'
}
$activeEnv = if (-not [string]::IsNullOrWhiteSpace($envWB)) { $envWB } else { $envCB }
if ([string]::IsNullOrWhiteSpace($activeEnv)) {
    Fail 'Neither WORKBUDDY_CONFIG_DIR nor CODEBUDDY_CONFIG_DIR is set; cannot confirm an active migration target. Refusing to delete the original backup.'
}
$activeFull = Normalize-Path $activeEnv
if (-not (Test-Path -LiteralPath $activeFull -PathType Container)) {
    Fail "Active target does not exist: $activeFull. Refusing to delete the original backup."
}
$activeItem = Get-Item -LiteralPath $activeFull -Force
Assert-ReparseFree $activeItem 'Active target'
if (Test-PathInside -child $activeFull -parent $Src) {
    Fail "Active target '$activeFull' is inside the source '$Src'. Refusing to delete the original backup."
}
$critical = @('settings.json', 'workbuddy.db', 'auth', 'skills', 'plugins',
              'memory', 'sessions', 'projects', 'cache', 'binaries', 'user-state.json')
$missing = @()
foreach ($name in $critical) {
    if (-not (Test-Path -LiteralPath (Join-Path $activeFull $name))) { $missing += $name }
}
if ($missing.Count -gt 0) {
    Fail "Active target is missing critical items: $($missing -join ', '). Refusing to delete the original backup."
}
Log "Active target healthy ($($critical.Count) critical items present): $activeFull"

Write-Host ''
Write-Host "Verified archive: $ArchiveFull" -ForegroundColor Green
if ($Permanent) {
    Write-Host 'WARNING: PERMANENT DELETE - THIS CANNOT BE UNDONE.' -ForegroundColor Red
    Write-Host "Original backup will be permanently deleted: $Src" -ForegroundColor Red
} else {
    Write-Host 'WARNING: Original backup will be moved to the Recycle Bin (recoverable).' -ForegroundColor Yellow
    Write-Host "Original backup: $Src" -ForegroundColor Yellow
}
$answer = Read-Host 'Type YES (uppercase) to delete the original backup'
if ($answer -ne 'YES') {
    Log 'Cancelled. Original backup was not deleted.'
    Emit-Progress 'done' $totalFiles $totalFiles 0 0 ''
    exit 0
}

Log '========== Delete original backup =========='
if ($Permanent) {
    Emit-Progress 'delete' 0 $totalFiles 0 0 ''
    $deleted = 0
    $freed = 0L
    $skipped = 0
    $lastEmit = [DateTime]::UtcNow
    foreach ($f in $allFiles) {
        try {
            $cur = Get-Item -LiteralPath $f.FullName -Force -ErrorAction Stop
            if (($cur.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { $skipped++; continue }
            if ($cur.IsReadOnly) { $cur.IsReadOnly = $false }
            $len = $cur.Length
            [System.IO.File]::Delete($cur.FullName)
            $deleted++
            $freed += $len
        } catch {
            $skipped++
        }
        $now = [DateTime]::UtcNow
        if ($Stream -and (($deleted % 100 -eq 0) -or ($skipped -gt 0) -or (($now - $lastEmit).TotalMilliseconds -ge 250))) {
            Emit-Progress 'delete' ($deleted + $skipped) $totalFiles $freed $skipped $f.Name
            $lastEmit = $now
        }
    }
    foreach ($d in ($allDirs | Sort-Object { $_.FullName.Length } -Descending)) {
        try { [System.IO.Directory]::Delete($d.FullName, $false) } catch {}
    }
    try { [System.IO.Directory]::Delete($Src, $false) } catch {}
    Emit-Progress 'done' ($deleted + $skipped) $totalFiles $freed $skipped ''
    if ($skipped -gt 0) {
        Log "WARNING: $skipped file(s) could not be deleted (locked). Reboot and re-run to remove leftovers."
        Write-Host 'WARNING: Some files remained locked. Reboot Windows and run cleanup again.' -ForegroundColor Yellow
    } else {
        Log ("Permanently deleted: {0} ({1:N2} GB reclaimed)." -f $Src, ($freed / 1GB))
    }
} else {
    Emit-Progress 'delete' 0 $totalFiles 0 0 ''
    Add-Type -AssemblyName Microsoft.VisualBasic
    try {
        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory(
            $Src,
            [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
            [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin
        )
        Log "Moved to Recycle Bin: $Src (empty the Recycle Bin to fully reclaim space)."
    } catch {
        $hr = '0x{0:X8}' -f $_.Exception.HResult
        Fail "Failed to move '$Src' to the Recycle Bin (HResult $hr, $($_.Exception.GetType().Name)). Common causes: a file is still locked or the Recycle Bin quota is insufficient. The verified archive remains intact at $ArchiveFull. Original message: $($_.Exception.Message)"
    }
    Emit-Progress 'done' $totalFiles $totalFiles 0 0 ''
}

Log '========== DONE =========='
Write-Host 'Archive finished successfully.' -ForegroundColor Green
Write-Host "Archive : $ArchiveFull"
Write-Host "Log     : $LogFile"
