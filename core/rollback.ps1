<#
.SYNOPSIS
    Roll back the WorkBuddy directory migration.

.DESCRIPTION
    Run this ONLY after WorkBuddy is COMPLETELY closed.

    It reverses what migrate.ps1 did:
      1. Remove the junction at the original path (the target data itself is NOT deleted)
      2. Restore the ".workbuddy.bak-<timestamp>" folder back to ".workbuddy"
      3. Remove the user-level env vars WORKBUDDY_CONFIG_DIR / CODEBUDDY_CONFIG_DIR

    Note: the copied data on the destination drive is intentionally left in place,
    so nothing is lost. You may delete it yourself once you are sure the rollback is fine.

.NOTES
    Author : WorkBuddy assistant
    Version: 1.0
#>

param(
    [string]$Source = ''
)

$ErrorActionPreference = 'Stop'

$Src = if ([string]::IsNullOrWhiteSpace($Source)) { Join-Path $env:USERPROFILE '.workbuddy' } else { $Source.TrimEnd('\') }
$srcParent = Split-Path -Parent $Src
$srcLeaf = Split-Path -Leaf $Src

function Log([string]$msg) { Write-Host "[rollback] $msg" }
function Fail([string]$msg) {
    Write-Host "[rollback][ERROR] $msg" -ForegroundColor Red
    exit 1
}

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

# Find the newest backup folder (absent in EnvOnly mode)
$baks = @(Get-ChildItem -LiteralPath $srcParent -Directory -Force -Filter "$srcLeaf.bak-*" -ErrorAction SilentlyContinue | Sort-Object Name -Descending)
if ($baks.Count -eq 0) {
    Log "No $srcLeaf.bak-* backup folder found (EnvOnly mode or nothing to restore)."
    Log 'Only the user environment variables will be removed; source folder is left untouched.'
} else {
    $Bak = $baks[0]
    Log "Backup folder to restore: $($Bak.FullName)"

    # 1) Handle whatever currently sits at the original path
    if (Test-Path -LiteralPath $Src) {
        $item = Get-Item -LiteralPath $Src -Force
        if ($item.LinkType -eq 'Junction') {
            Log "Removing junction at: $Src (target data on destination drive is NOT deleted)"
            [System.IO.Directory]::Delete($Src, $false)
        } else {
            Fail "A real directory (not a junction) exists at $Src. Refusing to overwrite it. Inspect it manually first."
        }
    }

    # 2) Restore the backup folder name
    Log "Restoring backup to: $Src"
    Rename-Item -LiteralPath $Bak.FullName -NewName $srcLeaf
}

# 3) Remove env vars
Log 'Removing user environment variables...'
[Environment]::SetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', $null, 'User')
[Environment]::SetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', $null, 'User')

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

# 5) Remove state record so a stale record is not misread
$stateFile = Join-Path $env:TEMP 'workbuddy-migrate-state.json'
if (Test-Path -LiteralPath $stateFile) {
    Remove-Item -LiteralPath $stateFile -Force -ErrorAction SilentlyContinue
}

Log '========== DONE =========='
Write-Host 'Rollback finished. On next launch WorkBuddy will read from the default profile location again.'
Write-Host 'The copied data on the destination drive was left untouched on purpose. Delete it yourself once confirmed.'
