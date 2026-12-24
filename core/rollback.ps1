<#
.SYNOPSIS
    Roll back the WorkBuddy directory migration.

.DESCRIPTION
    Run this ONLY after WorkBuddy is COMPLETELY closed.

    It reverses what migrate.ps1 did:
      1. Prefer the backup path recorded in %TEMP%\workbuddy-migrate-state.json
      2. Remove the junction at the original path (target data is NOT deleted)
      3. Restore the "<leaf>.bak-<timestamp>" folder back to "<leaf>"
      4. Remove user-level env vars WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR
      5. Broadcast WM_SETTINGCHANGE and clear the state record ONLY on success

    If any restore step fails, the state record is deliberately preserved and the
    script reports an error rather than falsely claiming the rollback succeeded.

.PARAMETER Source
    Original logical directory. Defaults to %USERPROFILE%\.workbuddy.

.NOTES
    Version: 2.0 (state-driven rollback, honest failure reporting)
#>

param(
    [string]$Source = ''
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$StateFile = Join-Path $env:TEMP 'workbuddy-migrate-state.json'
$LogFile = Join-Path $env:TEMP 'workbuddy-migrate.log'

function Log([string]$msg) {
    $line = "[rollback] $msg"
    Write-Host $line
    Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8
}
function Fail([string]$msg) {
    $line = "[rollback][ERROR] $msg"
    Write-Host $line -ForegroundColor Red
    Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8
    exit 1
}
function Normalize-DirPath([string]$path) {
    $raw = $path.Trim().Trim('"')
    $full = [System.IO.Path]::GetFullPath($raw)
    if ($full -match '^[A-Za-z]:$') { $full += '\' }
    return $full.TrimEnd('\') -replace '^([A-Za-z]:)$', '$1\'
}

$Src = Normalize-DirPath $(if ([string]::IsNullOrWhiteSpace($Source)) { Join-Path $env:USERPROFILE '.workbuddy' } else { $Source })
$srcParent = Split-Path -Parent $Src
$srcLeaf = Split-Path -Leaf $Src

Log '========== Preflight =========='

$procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
    $_.ProcessName -like '*WorkBuddy*' -or $_.ProcessName -like '*workbuddy*'
})
if ($procs.Count -gt 0) {
    Fail "WorkBuddy is still running ($($procs.Count) processes: $(($procs.ProcessName | Select-Object -Unique) -join ', ')). Close it completely and run this script again."
}
$helpers = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
    $_.ProcessName -like '*browser-extension-native-host*'
})
if ($helpers.Count -gt 0) {
    Log 'WARNING: browser-extension-native-host.exe is still active; any locked file will be skipped and reported.'
}
Log 'No WorkBuddy core process detected. OK.'

# Prefer the exact backup recorded by migrate.ps1; fall back to newest backup folder
$Bak = $null
if (Test-Path -LiteralPath $StateFile) {
    try {
        $state = Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($state.backup -and (Test-Path -LiteralPath $state.backup -PathType Container)) {
            $candidate = Get-Item -LiteralPath $state.backup -Force
            if ($candidate.LinkType) {
                Log "WARNING: recorded backup '$($state.backup)' is a link, ignoring it."
            } elseif ($candidate.Parent.FullName -eq $srcParent) {
                $Bak = $candidate
                Log "Backup from state record: $($Bak.FullName)"
            }
        }
    } catch {
        Log "WARNING: could not read state record: $($_.Exception.Message)"
    }
}
if (-not $Bak) {
    $baks = @(Get-ChildItem -LiteralPath $srcParent -Directory -Force -Filter "$srcLeaf.bak-*" -ErrorAction SilentlyContinue |
              Where-Object { -not $_.LinkType } | Sort-Object Name -Descending)
    if ($baks.Count -eq 0) {
        Log "No $srcLeaf.bak-* backup folder found (EnvOnly mode or nothing to restore)."
        Log 'Only the user environment variables will be removed; source folder is left untouched.'
    } else {
        $Bak = $baks[0]
        Log "Backup folder to restore: $($Bak.FullName)"
    }
}

$restored = $true
if ($Bak) {
    # 1) Handle whatever currently sits at the original path
    if (Test-Path -LiteralPath $Src) {
        $item = Get-Item -LiteralPath $Src -Force
        if ($item.LinkType -eq 'Junction') {
            Log "Removing junction at: $Src (target data on destination drive is NOT deleted)"
            try {
                [System.IO.Directory]::Delete($Src, $false)
            } catch {
                Fail "Failed to remove junction '$Src' ($($_.Exception.Message)). State record preserved; nothing was restored."
            }
        } else {
            Fail "A real directory or non-junction link exists at $Src (LinkType=$($item.LinkType)). Refusing to overwrite it. State record preserved."
        }
    }

    # 2) Restore the backup folder name
    Log "Restoring backup to: $Src"
    try {
        Rename-Item -LiteralPath $Bak.FullName -NewName $srcLeaf -ErrorAction Stop
    } catch {
        $restored = $false
        Log "ERROR: could not restore '$($Bak.FullName)' -> '$srcLeaf': $($_.Exception.Message)"
        Log "The backup folder is still intact at '$($Bak.FullName)'. State record preserved for a later retry."
    }
}

# 3) Remove env vars (only after a successful folder restore, or when no backup exists)
if ($restored) {
    Log 'Removing user environment variables...'
    [Environment]::SetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', $null, 'User')
    [Environment]::SetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', $null, 'User')
} else {
    Log 'WARNING: environment variables were NOT changed because folder restore failed.'
}

# 4) Broadcast environment change
try {
    if (-not ('Win32WB.RollbackBroadcast' -as [type])) {
        Add-Type -Namespace Win32WB -Name RollbackBroadcast -MemberDefinition @'
[DllImport("user32.dll", SetLastError=true, CharSet=CharSet.Auto)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, IntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out IntPtr lpdwResult);
'@
    }
    $res = [IntPtr]::Zero
    [void][Win32WB.RollbackBroadcast]::SendMessageTimeout([IntPtr]0xFFFF, 0x001A, [IntPtr]::Zero, 'Environment', 0x0002, 3000, [ref]$res)
    Log 'WM_SETTINGCHANGE broadcast sent.'
} catch {
    Log 'WM_SETTINGCHANGE broadcast skipped (restart Windows to apply).'
}

# 5) Clear state record only on full success
if ($restored) {
    if (Test-Path -LiteralPath $StateFile) {
        Remove-Item -LiteralPath $StateFile -Force -ErrorAction SilentlyContinue
    }
    Log '========== DONE =========='
    Write-Host 'Rollback finished. On next launch WorkBuddy will read from the default profile location again.'
    Write-Host 'The copied data on the destination drive was left untouched on purpose. Delete it yourself once confirmed.'
} else {
    Fail 'Rollback did NOT complete. The state record and backup folder were preserved; resolve the conflict and retry.'
}
