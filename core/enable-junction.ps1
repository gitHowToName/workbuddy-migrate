<#
.SYNOPSIS
    Redirect the legacy %USERPROFILE%\.workbuddy path to the new WorkBuddy
    data directory using an NTFS Junction, for components that hardcode the
    old path even when WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR already
    point to the new drive.

.DESCRIPTION
    Environment-variable migration leaves the legacy path unused by some
    components, so they recreate %USERPROFILE%\.workbuddy and keep writing
    there (logs, local-models, browser-runtime). This script merges anything
    new in that legacy folder back into the active data directory, then
    replaces the legacy folder with a Junction pointing to the active data
    directory. All components then transparently read/write the new drive.

    Workflow:
      1. Preflight: WorkBuddy core processes must be fully stopped (helper
         browser-extension-native-host only triggers a warning); target must
         exist with all 11 critical items; source must be an existing real
         directory (not a link); source and target must not be identical or
         nested; target drive free space >= source size + 64 MB.
      2. Merge: robocopy /E /COPY:DAT /DCOPY:DAT /XJ /XO /R:1 /W:1 from
         source to target (exit code < 8 required). /XO protects newer files
         in the target; /XJ skips reparse points.
      3. Verification: every non-reparse source file must exist in the target
         with length >= source length. Any mismatch aborts with source intact.
      4. Rename source to "<srcLeaf>.bak-junction-<timestamp>" in the same
         directory (Rename-Item can only rename within one directory).
      5. Create the Junction with "cmd /c mklink /J" (PowerShell 5.1 has no
         built-in CreateJunction), then verify LinkType and resolved Target.
      6. Auto-rollback: any failure in steps 4 or 5 restores the original
         folder name (and removes an invalid Junction non-recursively),
         leaving the environment exactly as it was.
      7. On success the .bak-junction-* folder is intentionally KEPT. Run
         scripts\RUN-CLEANUP.cmd only after confirming WorkBuddy is stable.
         Environment variables are never changed; WM_SETTINGCHANGE is
         broadcast nevertheless.

    A log is appended to %TEMP%\workbuddy-migrate.log.

.PARAMETER Source
    Legacy folder to redirect. Defaults to %USERPROFILE%\.workbuddy.

.PARAMETER Target
    Active WorkBuddy data directory. Defaults to the user-scope
    WORKBUDDY_CONFIG_DIR, falling back to CODEBUDDY_CONFIG_DIR.

.PARAMETER Confirm
    Required to actually perform the change. Without this switch the script
    is read-only and reports preflight results plus pending merge size.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File enable-junction.ps1
    powershell -ExecutionPolicy Bypass -File enable-junction.ps1 -Confirm
    powershell -ExecutionPolicy Bypass -File enable-junction.ps1 -Source (Join-Path $env:USERPROFILE '.workbuddy') -Target 'D:\WorkBuddyData\.workbuddy' -Confirm

.NOTES
    Version: 1.0
    PowerShell 5.1 compatible. Junctions are removed only with
    [System.IO.Directory]::Delete($path, $false); recursive deletion is never used.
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
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$CriticalItems = @('settings.json', 'workbuddy.db', 'auth', 'skills', 'plugins',
                   'memory', 'sessions', 'projects', 'cache', 'binaries', 'user-state.json')
$MinFreeBytes = 64MB

function Normalize-Path([string]$p) {
    if ([string]::IsNullOrWhiteSpace($p)) { return '' }
    $full = [System.IO.Path]::GetFullPath($p.Trim().Trim('"'))
    if ($full.Length -gt 3) { $full = $full.TrimEnd('\') }
    return $full
}

function Log([string]$msg) {
    $line = "[enable-junction] $msg"
    Write-Host $line
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 -ErrorAction Stop } catch {}
}

function Fail([string]$msg) {
    $line = "[enable-junction][ERROR] $msg"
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

function Assert-LocalPath([string]$p, [string]$label) {
    if ($p -notmatch '^[A-Za-z]:\\') {
        Fail "$label must be a local absolute drive path (mklink /J requires a local volume): $p"
    }
    if ($p.Contains('"')) {
        Fail "$label contains a double quote, which is not allowed: $p"
    }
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
        Log "[$stage] WARNING: browser-extension-native-host.exe is still active; it does not block junction creation."
    }
    Log "[$stage] No WorkBuddy core process detected. OK."
}

function Broadcast-EnvironmentChange {
    if (-not ('Win32WB.EnableJunctionBroadcast' -as [type])) {
        Add-Type -Namespace Win32WB -Name EnableJunctionBroadcast -MemberDefinition @'
[DllImport("user32.dll", SetLastError=true, CharSet=CharSet.Auto)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, IntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out IntPtr lpdwResult);
'@
    }
    $res = [IntPtr]::Zero
    [void][Win32WB.EnableJunctionBroadcast]::SendMessageTimeout([IntPtr]0xFFFF, 0x001A, [IntPtr]::Zero, 'Environment', 0x0002, 3000, [ref]$res)
}

# Capture native command output without letting stderr become a terminating
# error under $ErrorActionPreference = 'Stop' (PowerShell 5.1 behaviour).
function Invoke-NativeCaptured([string]$exe, [string[]]$argsList) {
    $oldEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & $exe @argsList 2>&1
        $rc = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $oldEap
    }
    foreach ($line in @($out)) {
        if ($null -ne $line) { Log ("  " + [string]$line) }
    }
    return $rc
}

try { Add-Content -LiteralPath $LogFile -Value "=== WorkBuddy enable-junction started $(Get-Date) ===" -Encoding UTF8 } catch {}

$origWB = [Environment]::GetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', 'User')
$origCB = [Environment]::GetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', 'User')

Log '========== Preflight =========='
Assert-WorkBuddyStopped 'preflight'

$Src = if ([string]::IsNullOrWhiteSpace($Source)) {
    Normalize-Path (Join-Path $env:USERPROFILE '.workbuddy')
} else {
    Normalize-Path $Source
}

if ([string]::IsNullOrWhiteSpace($Target)) {
    $envTarget = if (-not [string]::IsNullOrWhiteSpace($origWB)) { $origWB } elseif (-not [string]::IsNullOrWhiteSpace($origCB)) { $origCB } else { '' }
    if ([string]::IsNullOrWhiteSpace($envTarget)) {
        Fail 'No -Target given and neither WORKBUDDY_CONFIG_DIR nor CODEBUDDY_CONFIG_DIR is set at user scope. Pass -Target <active data directory>.'
    }
    $Tgt = Normalize-Path $envTarget
} else {
    $Tgt = Normalize-Path $Target
}

Log "Source (legacy path)     : $Src"
Log "Target (active data dir) : $Tgt"
Log "Env WORKBUDDY_CONFIG_DIR : $origWB"
Log "Env CODEBUDDY_CONFIG_DIR : $origCB"
Assert-LocalPath $Src 'Source'
Assert-LocalPath $Tgt 'Target'

if (-not [string]::IsNullOrWhiteSpace($origWB) -and
    -not [string]::Equals([System.IO.Path]::GetFullPath($origWB), $Tgt, [StringComparison]::OrdinalIgnoreCase)) {
    Log 'WARNING: WORKBUDDY_CONFIG_DIR does not point to Target; this script never changes environment variables.'
}
if (-not [string]::IsNullOrWhiteSpace($origCB) -and
    -not [string]::Equals([System.IO.Path]::GetFullPath($origCB), $Tgt, [StringComparison]::OrdinalIgnoreCase)) {
    Log 'WARNING: CODEBUDDY_CONFIG_DIR does not point to Target; this script never changes environment variables.'
}

# Target must exist, be a real directory and carry all critical items
if (-not (Test-Path -LiteralPath $Tgt -PathType Container)) {
    Fail "Target directory does not exist: $Tgt"
}
$tgtItem = Get-Item -LiteralPath $Tgt -Force
if (Test-IsLinkItem $tgtItem) {
    Fail "Target is a link ($($tgtItem.LinkType)), not a real data directory: $Tgt"
}
$missingCritical = @()
foreach ($name in $CriticalItems) {
    if (-not (Test-Path -LiteralPath (Join-Path $Tgt $name))) { $missingCritical += $name }
}
if ($missingCritical.Count -gt 0) {
    Fail "Target is missing $($missingCritical.Count) critical item(s): $($missingCritical -join ', '). Aborting."
}
Log "Target OK: all $($CriticalItems.Count) critical items present."

# Source must exist, be a real directory, not a reparse point
if (-not (Test-Path -LiteralPath $Src -PathType Container)) {
    Fail "Source directory does not exist: $Src"
}
$srcItem = Get-Item -LiteralPath $Src -Force
if (Test-IsLinkItem $srcItem) {
    Fail "Source is already a link ($($srcItem.LinkType)), not a real directory. Junction appears to be enabled already."
}

if ((Test-PathInside -child $Src -parent $Tgt) -or (Test-PathInside -child $Tgt -parent $Src)) {
    Fail 'Source and target must not be the same directory or contain each other.'
}
Log 'Source/target separation OK.'

# Enumerate source without following reparse points; compute pending merge size
$srcEntries = @(Get-ChildItem -LiteralPath $Src -Recurse -Force -ErrorAction Stop)
$srcFiles = @($srcEntries | Where-Object { (-not $_.PSIsContainer) -and (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) })
$srcDirs = @($srcEntries | Where-Object { $_.PSIsContainer -and (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) })
$linkCount = $srcEntries.Count - $srcFiles.Count - $srcDirs.Count
if ($linkCount -gt 0) {
    Log "WARNING: $linkCount reparse point(s) inside Source are skipped (/XJ) and will not be merged or verified."
}

$srcBytes = 0L
$pendingCount = 0
$pendingBytes = 0L
foreach ($f in $srcFiles) {
    $srcBytes += $f.Length
    $rel = $f.FullName.Substring($Src.Length + 1)
    $tgtFile = Join-Path $Tgt $rel
    if (-not (Test-Path -LiteralPath $tgtFile -PathType Leaf)) {
        $pendingCount++
        $pendingBytes += $f.Length
        continue
    }
    $tf = Get-Item -LiteralPath $tgtFile -Force
    if ($tf.Length -lt $f.Length -or ($f.LastWriteTimeUtc - $tf.LastWriteTimeUtc).Ticks -gt 20000000) {
        # /XO copies when source is newer; also flag a shorter target for verification
        $pendingCount++
        $pendingBytes += $f.Length
    }
}

$targetDrive = (Split-Path -Qualifier $Tgt).TrimEnd(':')
$driveRoot = "${targetDrive}:\"
if (-not (Test-Path -LiteralPath $driveRoot)) {
    Fail "Target drive $driveRoot was not found."
}
$freeTarget = (Get-PSDrive -Name $targetDrive).Free
$needed = $srcBytes + $MinFreeBytes
Log ("Source size : {0:N2} MB ({1} files, {2} dirs)" -f ($srcBytes / 1MB), $srcFiles.Count, $srcDirs.Count)
Log ("Pending merge (estimated): {0} files, {1:N2} MB" -f $pendingCount, ($pendingBytes / 1MB))
Log ("Free on {0} : {1:N2} MB (required >= {2:N2} MB)" -f $driveRoot, ($freeTarget / 1MB), ($needed / 1MB))
if ($freeTarget -lt $needed) {
    Fail ("Target drive {0} has {1:N2} MB free, but at least {2:N2} MB (source size + 64 MB) is required." -f $driveRoot, ($freeTarget / 1MB), ($needed / 1MB))
}

$srcParent = Split-Path -Parent $Src
$srcLeaf = Split-Path -Leaf $Src
$bakLeaf = '{0}.bak-junction-{1}' -f $srcLeaf, $Stamp
$bakFull = Join-Path $srcParent $bakLeaf
$suffix = 1
while (Test-Path -LiteralPath $bakFull) {
    $bakLeaf = '{0}.bak-junction-{1}-{2}' -f $srcLeaf, $Stamp, $suffix
    $bakFull = Join-Path $srcParent $bakLeaf
    $suffix++
    if ($suffix -gt 100) { Fail "Could not find a free backup name under '$srcParent'." }
}
Log "Planned backup path : $bakFull"
Log 'Preflight OK.'

if (-not $Confirm) {
    Log 'SCANMODE: no changes made. Re-run with -Confirm to merge and enable the junction.'
    exit 0
}

Write-Host ''
Write-Host 'WARNING: This will merge the legacy folder into the active data directory and replace the legacy folder with a Junction.' -ForegroundColor Yellow
Write-Host "  Legacy (Source) : $Src" -ForegroundColor Yellow
Write-Host "  Active (Target) : $Tgt" -ForegroundColor Yellow
Write-Host "  Backup kept at  : $bakFull" -ForegroundColor Yellow
$answer = Read-Host 'Type YES (uppercase) to continue'
if ($answer -ne 'YES') {
    Log 'Cancelled. Nothing was changed.'
    exit 0
}

Log '========== Merge (robocopy) =========='
Log 'Copying new/updated files from Source to Target. Source is only read, never modified.'
$rc = Invoke-NativeCaptured 'robocopy' @($Src, $Tgt, '/E', '/COPY:DAT', '/DCOPY:DAT', '/XJ', '/XO', '/R:1', '/W:1', '/NFL', '/NDL', '/NP')
if ($rc -ge 8) {
    Fail "robocopy failed with exit code $rc. Source was not modified; no rename or junction was attempted."
}
Log "robocopy finished with code $rc (0-7 means success)."

Log '========== Verification =========='
# Re-enumerate source so no file added during the copy escapes verification
$verifyFiles = @(Get-ChildItem -LiteralPath $Src -Recurse -Force -ErrorAction Stop |
                 Where-Object { (-not $_.PSIsContainer) -and (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) })
$verified = 0
foreach ($f in $verifyFiles) {
    $rel = $f.FullName.Substring($Src.Length + 1)
    $tgtFile = Join-Path $Tgt $rel
    if (-not (Test-Path -LiteralPath $tgtFile -PathType Leaf)) {
        Fail "Verification failed: missing file in Target: '$rel'. Source was not modified; no rename or junction was attempted."
    }
    $tf = Get-Item -LiteralPath $tgtFile -Force
    if (Test-IsLinkItem $tf) {
        Fail "Verification failed: Target entry '$rel' is a link, not a regular file. Source was not modified."
    }
    if ($tf.Length -lt $f.Length) {
        Fail ("Verification failed: Target file '$rel' is shorter ({0} < {1}). Source was not modified; no rename or junction was attempted." -f $tf.Length, $f.Length)
    }
    $verified++
}
Log "Verification OK: $verified file(s) present in Target with length >= source."

Log '========== Switch over =========='
Assert-WorkBuddyStopped 'switch-over'
if (Test-IsLinkItem (Get-Item -LiteralPath $Src -Force)) {
    Fail 'Source became a link during the merge. Aborting; nothing was renamed.'
}
if (Test-Path -LiteralPath $bakFull) {
    Fail "Backup path appeared unexpectedly: $bakFull. Aborting."
}

$renamed = $false
try {
    Log "Renaming Source -> $bakLeaf"
    Rename-Item -LiteralPath $Src -NewName $bakLeaf -ErrorAction Stop
    if (-not (Test-Path -LiteralPath $bakFull -PathType Container)) {
        throw 'backup folder was not found after the rename'
    }
    $renamed = $true

    Log "Creating Junction: $Src -> $Tgt (cmd /c mklink /J)"
    $mkRc = Invoke-NativeCaptured 'cmd.exe' @('/c', 'mklink', '/J', $Src, $Tgt)
    if ($mkRc -ne 0) {
        Log "mklink /J returned exit code $mkRc; trying New-Item -ItemType Junction as a fallback..."
        New-Item -ItemType Junction -Path $Src -Target $Tgt -ErrorAction Stop | Out-Null
    }

    $linkItem = Get-Item -LiteralPath $Src -Force -ErrorAction Stop
    if ($linkItem.LinkType -ne 'Junction') {
        throw "junction verification failed (LinkType=$($linkItem.LinkType))"
    }
    $linkTargetRaw = @($linkItem.Target)[0]
    if ([string]::IsNullOrWhiteSpace($linkTargetRaw)) {
        throw 'junction verification failed (empty Target)'
    }
    $linkTargetFull = [System.IO.Path]::GetFullPath($linkTargetRaw)
    if (-not [string]::Equals($linkTargetFull, $Tgt, [StringComparison]::OrdinalIgnoreCase)) {
        throw "junction points to '$linkTargetFull' instead of '$Tgt'"
    }
    Log "Junction created and verified: $Src -> $linkTargetFull"
} catch {
    $err = $_.Exception.Message
    Log "Switch-over failed: $err. Restoring the original folder name..."
    if ($renamed -and (Test-Path -LiteralPath $Src)) {
        $badItem = Get-Item -LiteralPath $Src -Force -ErrorAction SilentlyContinue
        if ($null -ne $badItem -and (Test-IsLinkItem $badItem)) {
            try {
                [System.IO.Directory]::Delete($Src, $false)
                Log 'Removed the invalid Junction non-recursively (target data untouched).'
            } catch {
                Log "WARNING: could not remove the invalid Junction at '$Src': $($_.Exception.Message)"
            }
        }
    }
    if ($renamed -and (Test-Path -LiteralPath $bakFull) -and -not (Test-Path -LiteralPath $Src)) {
        try {
            Rename-Item -LiteralPath $bakFull -NewName $srcLeaf -ErrorAction Stop
            Log "Restored original name: $bakFull -> $Src"
        } catch {
            Log "WARNING: could not restore '$bakFull'. Rename it back to '$srcLeaf' manually."
        }
    }
    Fail "Failed to enable the junction: $err. Original state restored as far as possible; environment variables were never changed."
}

try {
    Broadcast-EnvironmentChange
    Log 'WM_SETTINGCHANGE broadcast sent.'
} catch {
    Log 'WM_SETTINGCHANGE broadcast skipped (restart Windows to apply environment changes).'
}

Log '========== DONE =========='
Write-Host ''
Write-Host 'Junction enabled successfully.' -ForegroundColor Green
Write-Host "Legacy path   : $Src (Junction -> $Tgt)"
Write-Host "Active data   : $Tgt"
Write-Host "Backup kept   : $bakFull (NOT deleted automatically)"
Write-Host "Log           : $LogFile"
Write-Host ''
Write-Host 'Environment variables were left unchanged.'
Write-Host 'Next steps:'
Write-Host '  1. Start WorkBuddy and confirm that history, skills and plugins are intact.'
Write-Host '  2. Verify that new logs / local-models / browser-runtime appear under the active data directory.'
Write-Host '  3. Only after stable use, run scripts\RUN-CLEANUP.cmd to reclaim the .bak-junction-* backup.'
