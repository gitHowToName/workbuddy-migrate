<#
.SYNOPSIS
    Move the migrated WorkBuddy data directory back to its default location,
    undoing the migration performed by migrate.ps1.

.DESCRIPTION
    Unlike rollback.ps1 (which restores a ".bak-<timestamp>" folder), this
    script moves the CURRENT, ACTIVE data directory (pointed to by
    WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR) back to the default location
    using "same-volume staging + atomic rename":

      1. Preflight: WorkBuddy stopped; source is a real directory; target is
         either absent or a Junction pointing to the source (never a real
         directory); source and target do not contain each other; free space
         on the target drive >= source size + 64 MB.
      2. robocopy source -> "<target parent>\<target name>.restoring-<timestamp>"
         (for the default location this is %USERPROFILE%\.workbuddy.restoring-<timestamp>),
         on the same volume as the official location. Flags:
         /E /COPY:DAT /DCOPY:DAT /XJ /XO /R:1 /W:1 (exit code < 8 required).
      3. Full staged verification: relative paths, file lengths, existence,
         directory set equality, and a full read of every staged file. Any
         failure aborts with the live configuration completely untouched.
      4. Only after verification: remove WORKBUDDY_CONFIG_DIR /
         CODEBUDDY_CONFIG_DIR and remove the Junction at the target using
         non-recursive [System.IO.Directory]::Delete($path, $false) so the
         data on the target drive is NEVER deleted.
      5. Atomic same-volume rename of the staging directory to the official
         location.
      6. If steps 4 or 5 fail: rebuild the original Junction and restore the
         environment variables, returning to the pre-move state. Always
         broadcasts WM_SETTINGCHANGE.
      7. The original copy on the other drive is intentionally kept; delete
         it yourself once the restored installation is confirmed healthy.

    A log is appended to %TEMP%\workbuddy-migrate.log.

.PARAMETER Source
    Current active data directory. Defaults to WORKBUDDY_CONFIG_DIR, falling
    back to CODEBUDDY_CONFIG_DIR (user scope).

.PARAMETER Target
    Location to move the data back to. Defaults to %USERPROFILE%\.workbuddy.

.PARAMETER Confirm
    Perform the move. Without this switch the script only scans and reports.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File restore-default.ps1
    powershell -ExecutionPolicy Bypass -File restore-default.ps1 -Confirm
    powershell -ExecutionPolicy Bypass -File restore-default.ps1 -Source 'D:\WorkBuddyData\.workbuddy' -Confirm

.NOTES
    Version: 1.0
#>

param(
    [string]$Source = '',
    [string]$Target = '',
    [switch]$Confirm
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$LogFile = Join-Path $env:TEMP 'workbuddy-migrate.log'
$StateFile = Join-Path $env:TEMP 'workbuddy-migrate-state.json'
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

function Normalize-Path([string]$p) {
    if ([string]::IsNullOrWhiteSpace($p)) { return '' }
    $full = [System.IO.Path]::GetFullPath($p)
    if ($full.Length -gt 3) { $full = $full.TrimEnd('\') }
    return $full
}

function Log([string]$msg) {
    $line = "[restore-default] $msg"
    Write-Host $line
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 -ErrorAction Stop } catch {}
}

function Fail([string]$msg) {
    $line = "[restore-default][ERROR] $msg"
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

function Broadcast-EnvironmentChange {
    if (-not ('Win32WB.RestoreBroadcast' -as [type])) {
        Add-Type -Namespace Win32WB -Name RestoreBroadcast -MemberDefinition @'
[DllImport("user32.dll", SetLastError=true, CharSet=CharSet.Auto)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, IntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out IntPtr lpdwResult);
'@
    }
    $res = [IntPtr]::Zero
    [void][Win32WB.RestoreBroadcast]::SendMessageTimeout([IntPtr]0xFFFF, 0x001A, [IntPtr]::Zero, 'Environment', 0x0002, 3000, [ref]$res)
}

# Remove only our own staging directory; never follow links.
function Remove-StagingDirectory([string]$path) {
    if ([string]::IsNullOrWhiteSpace($path) -or -not (Test-Path -LiteralPath $path)) { return }
    try {
        $root = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if (Test-IsLinkItem $root) {
            [System.IO.Directory]::Delete($path, $false)
            return
        }
        $entries = @(Get-ChildItem -LiteralPath $path -Recurse -Force -ErrorAction Stop)
        $files = @($entries | Where-Object { -not $_.PSIsContainer })
        $dirs = @($entries | Where-Object { $_.PSIsContainer } | Sort-Object { $_.FullName.Length } -Descending)
        foreach ($f in $files) {
            if (Test-IsLinkItem $f) { continue }
            try {
                if ($f.IsReadOnly) { $f.IsReadOnly = $false }
                [System.IO.File]::Delete($f.FullName)
            } catch {}
        }
        foreach ($d in $dirs) {
            if (Test-IsLinkItem $d) { continue }
            try { [System.IO.Directory]::Delete($d.FullName, $false) } catch {}
        }
        [System.IO.Directory]::Delete($path, $false)
        Log "Removed staging directory: $path"
    } catch {
        Log "WARNING: could not fully remove staging directory '$path': $($_.Exception.Message)"
    }
}

try { Add-Content -LiteralPath $LogFile -Value "=== WorkBuddy restore-default started $(Get-Date) ===" -Encoding UTF8 } catch {}

$origWB = [Environment]::GetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', 'User')
$origCB = [Environment]::GetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', 'User')

Log '========== Preflight =========='
Assert-WorkBuddyStopped 'preflight'

if (-not [string]::IsNullOrWhiteSpace($origWB) -and -not [string]::IsNullOrWhiteSpace($origCB) -and
    -not [string]::Equals([System.IO.Path]::GetFullPath($origWB),
                          [System.IO.Path]::GetFullPath($origCB),
                          [StringComparison]::OrdinalIgnoreCase)) {
    Fail 'WORKBUDDY_CONFIG_DIR and CODEBUDDY_CONFIG_DIR point to different directories. Resolve the conflict before restoring.'
}
if ([string]::IsNullOrWhiteSpace($Source)) {
    $srcFromEnv = if (-not [string]::IsNullOrWhiteSpace($origWB)) { $origWB } else { $origCB }
    if ([string]::IsNullOrWhiteSpace($srcFromEnv)) {
        Fail 'No -Source given and neither WORKBUDDY_CONFIG_DIR nor CODEBUDDY_CONFIG_DIR is set. Pass -Source <current data directory>.'
    }
    $Src = Normalize-Path $srcFromEnv
} else {
    $Src = Normalize-Path $Source
}

$Tgt = if ([string]::IsNullOrWhiteSpace($Target)) { Normalize-Path (Join-Path $env:USERPROFILE '.workbuddy') } else { Normalize-Path $Target }
Log "Source (current active data): $Src"
Log "Target (default location)   : $Tgt"

if (-not (Test-Path -LiteralPath $Src)) {
    Fail "Source directory does not exist: $Src"
}
$srcItem = Get-Item -LiteralPath $Src -Force
if (-not $srcItem.PSIsContainer) { Fail "Source is not a directory: $Src" }
if (Test-IsLinkItem $srcItem) {
    Fail "Source is a link ($($srcItem.LinkType)), not a real data directory. Aborting."
}

if ((Test-PathInside -child $Src -parent $Tgt) -or (Test-PathInside -child $Tgt -parent $Src)) {
    Fail 'Source and target must not be the same directory or contain each other.'
}

$targetIsJunction = $false
if (Test-Path -LiteralPath $Tgt) {
    $tgtItem = Get-Item -LiteralPath $Tgt -Force
    if (-not (Test-IsLinkItem $tgtItem)) {
        Fail "A real directory exists at '$Tgt'. Refusing to overwrite it; inspect it manually first."
    }
    if ($tgtItem.LinkType -ne 'Junction') {
        Fail "'$Tgt' is a $($tgtItem.LinkType), not a Junction. Refusing to remove it automatically."
    }
    $targetIsJunction = $true
    $linkTarget = $tgtItem.Target
    $linkTargetStr = if ($linkTarget -is [array]) { [string]$linkTarget[0] } else { [string]$linkTarget }
    if (-not [string]::IsNullOrWhiteSpace($linkTargetStr)) {
        $linkTargetFull = Normalize-Path $linkTargetStr
        if ($linkTargetFull -ne $Src) {
            Fail "Junction at '$Tgt' points to '$linkTargetFull', not to '$Src'. Refusing to remove it."
        }
    }
    Log "Target is an existing Junction (will be removed non-recursively): $Tgt -> $linkTargetStr"
} else {
    Log 'Target location does not exist yet (no Junction to remove).'
}

# Enumerate source (never follow reparse points) and check free space
$srcEntries = @(Get-ChildItem -LiteralPath $Src -Recurse -Force -ErrorAction Stop)
$srcFiles = @($srcEntries | Where-Object { (-not $_.PSIsContainer) -and (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) })
$srcDirs = @($srcEntries | Where-Object { $_.PSIsContainer -and (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) })
$linkCount = $srcEntries.Count - $srcFiles.Count - $srcDirs.Count
$srcBytes = 0L
foreach ($f in $srcFiles) { $srcBytes += $f.Length }
if ($linkCount -gt 0) {
    Log "WARNING: $linkCount reparse point(s) inside the source are skipped by /XJ and will not be copied."
}

$targetDrive = (Split-Path -Qualifier $Tgt).TrimEnd(':')
$driveRoot = "${targetDrive}:\"
if (-not (Test-Path -LiteralPath $driveRoot)) {
    Fail "Target drive $driveRoot was not found."
}
$freeTarget = (Get-PSDrive -Name $targetDrive).Free
$needed = $srcBytes + 64MB
Log ("Source size: {0:N2} GB ({1} files, {2} dirs); free on {3}: {4:N2} GB" -f ($srcBytes / 1GB), $srcFiles.Count, $srcDirs.Count, $driveRoot, ($freeTarget / 1GB))
if ($freeTarget -lt $needed) {
    Fail ("Target drive {0} has {1:N2} GB free, but at least {2:N2} GB (source size + 64 MB) is required." -f $driveRoot, ($freeTarget / 1GB), ($needed / 1GB))
}

$tgtParent = Split-Path -Parent $Tgt
$tgtLeaf = Split-Path -Leaf $Tgt
$Stage = Join-Path $tgtParent ("{0}.restoring-{1}" -f $tgtLeaf, $Stamp)
if (Test-Path -LiteralPath $Stage) {
    Fail "Staging directory already exists; refusing to overwrite: $Stage"
}
Log "Staging directory (same volume as target): $Stage"

if (-not $Confirm) {
    Log 'SCANMODE: no changes made. Re-run with -Confirm to move the data back to the default location.'
    exit 0
}

Write-Host ''
Write-Host 'WARNING: This will move the active WorkBuddy data back to the default location.' -ForegroundColor Yellow
Write-Host "  From : $Src" -ForegroundColor Yellow
Write-Host "  To   : $Tgt" -ForegroundColor Yellow
$answer = Read-Host 'Type YES (uppercase) to continue'
if ($answer -ne 'YES') {
    Log 'Cancelled. Nothing was changed.'
    exit 0
}

Log '========== Stage copy (robocopy) =========='
& robocopy $Src $Stage /E /COPY:DAT /DCOPY:DAT /XJ /XO /R:1 /W:1 /NFL /NDL /NP
$rc = $LASTEXITCODE
if ($rc -ge 8) {
    Remove-StagingDirectory $Stage
    Fail "robocopy failed with exit code $rc. Live configuration was not touched; staging copy removed."
}
Log "robocopy finished with code $rc (0-7 means success)."

Log '========== Staged verification =========='
$stageEntries = @(Get-ChildItem -LiteralPath $Stage -Recurse -Force -ErrorAction Stop)
$stageFiles = @($stageEntries | Where-Object { (-not $_.PSIsContainer) -and (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) })
$stageDirs = @($stageEntries | Where-Object { $_.PSIsContainer -and (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) })

$srcFileMap = @{}
$srcDirSet = @{}
foreach ($f in $srcFiles) {
    $rel = $f.FullName.Substring($Src.Length + 1)
    $srcFileMap[$rel] = $f.Length
}
foreach ($d in $srcDirs) {
    $rel = $d.FullName.Substring($Src.Length + 1)
    $srcDirSet[$rel] = $true
}

if ($stageFiles.Count -ne $srcFileMap.Count -or $stageDirs.Count -ne $srcDirSet.Count) {
    Remove-StagingDirectory $Stage
    Fail "Verification failed: staged file/dir counts ($($stageFiles.Count)/$($stageDirs.Count)) differ from source ($($srcFileMap.Count)/$($srcDirSet.Count)). Live configuration was not touched."
}

$verified = 0
foreach ($f in $stageFiles) {
    $rel = $f.FullName.Substring($Stage.Length + 1)
    if (-not $srcFileMap.ContainsKey($rel)) {
        Remove-StagingDirectory $Stage
        Fail "Verification failed: unexpected file in staged copy: $rel. Live configuration was not touched."
    }
    if ($f.Length -ne $srcFileMap[$rel]) {
        Remove-StagingDirectory $Stage
        Fail "Verification failed: length mismatch for '$rel' ($($f.Length) vs $($srcFileMap[$rel])). Live configuration was not touched."
    }
    try {
        $stream = [System.IO.File]::OpenRead($f.FullName)
        try { $stream.CopyTo([System.IO.Stream]::Null) } finally { $stream.Dispose() }
    } catch {
        Remove-StagingDirectory $Stage
        Fail "Verification failed: could not read staged file '$rel': $($_.Exception.Message). Live configuration was not touched."
    }
    $verified++
}
foreach ($d in $stageDirs) {
    $rel = $d.FullName.Substring($Stage.Length + 1)
    if (-not $srcDirSet.ContainsKey($rel)) {
        Remove-StagingDirectory $Stage
        Fail "Verification failed: unexpected directory in staged copy: $rel. Live configuration was not touched."
    }
}
Log "Staged verification OK ($verified files, $($stageDirs.Count) directories matched and readable)."

Log '========== Switch over =========='
Assert-WorkBuddyStopped 'switch-over'

# Final re-check of both ends immediately before touching the live configuration
if (Test-IsLinkItem (Get-Item -LiteralPath $Src -Force)) {
    Fail 'Source became a link during the copy. Aborting; live configuration was not touched.'
}
if (Test-Path -LiteralPath $Tgt) {
    $tgtNow = Get-Item -LiteralPath $Tgt -Force
    if (-not (Test-IsLinkItem $tgtNow)) {
        Fail "A real directory appeared at '$Tgt'. Aborting; live configuration was not touched."
    }
}

$envChanged = $false
$junctionRemoved = $false
try {
    Log 'Removing user environment variables WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR...'
    [Environment]::SetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', $null, 'User')
    [Environment]::SetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', $null, 'User')
    $envChanged = $true

    if ($targetIsJunction) {
        # Non-recursive delete of the Junction only; NEVER delete the target drive data.
        Log "Removing Junction at '$Tgt' (non-recursive; target data untouched)..."
        [System.IO.Directory]::Delete($Tgt, $false)
        $junctionRemoved = $true
    }

    # Same-volume atomic rename of the verified staging directory
    Log "Atomic rename: $Stage -> $Tgt"
    [System.IO.Directory]::Move($Stage, $Tgt)
    if (-not (Test-Path -LiteralPath $Tgt -PathType Container)) {
        throw 'official location was not found after the rename'
    }
} catch {
    $err = $_.Exception.Message
    Log "Switch-over failed: $err. Restoring the previous state..."
    if ($junctionRemoved -and -not (Test-Path -LiteralPath $Tgt)) {
        try {
            New-Item -ItemType Junction -Path $Tgt -Target $Src -ErrorAction Stop | Out-Null
            Log "Junction rebuilt: $Tgt -> $Src"
        } catch {
            Log "WARNING: could not rebuild Junction at '$Tgt'. Recreate it manually (mklink /J)."
        }
    }
    if ($envChanged) {
        try {
            [Environment]::SetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', $origWB, 'User')
            [Environment]::SetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', $origCB, 'User')
            Log 'Environment variables restored.'
        } catch {
            Log 'WARNING: could not restore environment variables.'
        }
    }
    try {
        Broadcast-EnvironmentChange
        Log 'WM_SETTINGCHANGE broadcast sent.'
    } catch {
        Log 'WM_SETTINGCHANGE broadcast skipped (restart Windows to apply environment changes).'
    }
    Remove-StagingDirectory $Stage
    Fail "Failed to move data back to '$Tgt': $err. Previous state restored as far as possible; active data on '$Src' was never modified."
}

try {
    Broadcast-EnvironmentChange
    Log 'WM_SETTINGCHANGE broadcast sent.'
} catch {
    Log 'WM_SETTINGCHANGE broadcast skipped (restart Windows to apply environment changes).'
}

# Remove stale migration state record so it is not misread later
if (Test-Path -LiteralPath $StateFile) {
    try { Remove-Item -LiteralPath $StateFile -Force -ErrorAction Stop; Log "Removed stale state record: $StateFile" } catch {}
}

Log '========== DONE =========='
Write-Host 'Restore to the default location finished successfully.' -ForegroundColor Green
Write-Host "Default location : $Tgt"
Write-Host "Original copy    : $Src (kept intentionally; delete it yourself once the restored installation is confirmed)"
Write-Host "Log              : $LogFile"
