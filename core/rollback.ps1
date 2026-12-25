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
    [string]$Source = '',
    [ValidateSet('zh','en')][string]$Lang = ''
)

function Resolve-Language {
    if (-not [string]::IsNullOrWhiteSpace($script:Lang)) { return $script:Lang.ToLowerInvariant() }
    $envLang = $env:WORKBUDDY_MIGRATE_LANG
    if (-not [string]::IsNullOrWhiteSpace($envLang)) {
        if ($envLang.Trim().ToLowerInvariant().StartsWith('zh')) { return 'zh' }
        return 'en'
    }
    try {
        $ui = [System.Globalization.CultureInfo]::CurrentUICulture.Name.ToLowerInvariant()
        if ($ui.StartsWith('zh')) { return 'zh' }
    } catch {}
    return 'en'
}
$script:LogLang = Resolve-Language
function T([string]$zh, [string]$en) {
    if ($script:LogLang -eq 'zh') { return $zh }
    return $en
}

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

Log (T "========== 预检 ==========" "========== Preflight ==========")

$procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
    $_.ProcessName -like '*WorkBuddy*' -or $_.ProcessName -like '*workbuddy*'
})
if ($procs.Count -gt 0) {
    Fail (T "WorkBuddy 仍在运行（$($procs.Count) 个进程：$(($procs.ProcessName | Select-Object -Unique) -join ', ')）。请完全关闭后重新运行本脚本。" "WorkBuddy is still running ($($procs.Count) processes: $(($procs.ProcessName | Select-Object -Unique) -join ', ')). Close it completely and run this script again.")
}
$helpers = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
    $_.ProcessName -like '*browser-extension-native-host*'
})
if ($helpers.Count -gt 0) {
    Log (T "警告：browser-extension-native-host.exe 仍在运行；任何被锁定的文件都将被跳过并报告。" "WARNING: browser-extension-native-host.exe is still active; any locked file will be skipped and reported.")
}
Log (T "未检测到 WorkBuddy 核心进程。正常。" "No WorkBuddy core process detected. OK.")

# Prefer the exact backup recorded by migrate.ps1; fall back to newest backup folder
$Bak = $null
if (Test-Path -LiteralPath $StateFile) {
    try {
        $state = Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($state.backup -and (Test-Path -LiteralPath $state.backup -PathType Container)) {
            $candidate = Get-Item -LiteralPath $state.backup -Force
            if ($candidate.LinkType) {
                Log (T "警告：状态记录中的备份 '$($state.backup)' 是链接，已忽略。" "WARNING: recorded backup '$($state.backup)' is a link, ignoring it.")
            } elseif ($candidate.Parent.FullName -eq $srcParent) {
                $Bak = $candidate
                Log (T "状态记录中的备份：$($Bak.FullName)" "Backup from state record: $($Bak.FullName)")
            }
        }
    } catch {
        Log (T "警告：无法读取状态记录：$($_.Exception.Message)" "WARNING: could not read state record: $($_.Exception.Message)")
    }
}
if (-not $Bak) {
    $baks = @(Get-ChildItem -LiteralPath $srcParent -Directory -Force -Filter "$srcLeaf.bak-*" -ErrorAction SilentlyContinue |
              Where-Object { -not $_.LinkType } | Sort-Object Name -Descending)
    if ($baks.Count -eq 0) {
        Log (T "未找到 $srcLeaf.bak-* 备份文件夹（EnvOnly 模式或无需恢复）。" "No $srcLeaf.bak-* backup folder found (EnvOnly mode or nothing to restore).")
        Log (T "仅移除用户环境变量；源文件夹保持不变。" "Only the user environment variables will be removed; source folder is left untouched.")
    } else {
        $Bak = $baks[0]
        Log (T "待恢复的备份文件夹：$($Bak.FullName)" "Backup folder to restore: $($Bak.FullName)")
    }
}

$restored = $true
if ($Bak) {
    # 1) Handle whatever currently sits at the original path
    if (Test-Path -LiteralPath $Src) {
        $item = Get-Item -LiteralPath $Src -Force
        if ($item.LinkType -eq 'Junction') {
            Log (T "正在移除 Junction：$Src（目标驱动器上的数据不会被删除）" "Removing junction at: $Src (target data on destination drive is NOT deleted)")
            try {
                [System.IO.Directory]::Delete($Src, $false)
            } catch {
                Fail (T "无法移除 Junction '$Src'（$($_.Exception.Message)）。状态记录已保留；未恢复任何内容。" "Failed to remove junction '$Src' ($($_.Exception.Message)). State record preserved; nothing was restored.")
            }
        } else {
            Fail (T "$Src 处存在真实目录或非 Junction 链接（LinkType=$($item.LinkType)）。拒绝覆盖。状态记录已保留。" "A real directory or non-junction link exists at $Src (LinkType=$($item.LinkType)). Refusing to overwrite it. State record preserved.")
        }
    }

    # 2) Restore the backup folder name
    Log (T "正在将备份恢复到：$Src" "Restoring backup to: $Src")
    try {
        Rename-Item -LiteralPath $Bak.FullName -NewName $srcLeaf -ErrorAction Stop
    } catch {
        $restored = $false
        Log (T "错误：无法将 '$($Bak.FullName)' 恢复为 '$srcLeaf'：$($_.Exception.Message)" "ERROR: could not restore '$($Bak.FullName)' -> '$srcLeaf': $($_.Exception.Message)")
        Log (T "备份文件夹仍完整保存在 '$($Bak.FullName)'。状态记录已保留以便稍后重试。" "The backup folder is still intact at '$($Bak.FullName)'. State record preserved for a later retry.")
    }
}

# 3) Remove env vars (only after a successful folder restore, or when no backup exists)
if ($restored) {
    Log (T "正在移除用户环境变量..." "Removing user environment variables...")
    [Environment]::SetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', $null, 'User')
    [Environment]::SetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', $null, 'User')
} else {
    Log (T "警告：由于文件夹恢复失败，环境变量未做更改。" "WARNING: environment variables were NOT changed because folder restore failed.")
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
    Log (T "已发送 WM_SETTINGCHANGE 广播。" "WM_SETTINGCHANGE broadcast sent.")
} catch {
    Log (T "已跳过 WM_SETTINGCHANGE 广播（请重启 Windows 以使环境变量生效）。" "WM_SETTINGCHANGE broadcast skipped (restart Windows to apply).")
}

# 5) Clear state record only on full success
if ($restored) {
    if (Test-Path -LiteralPath $StateFile) {
        Remove-Item -LiteralPath $StateFile -Force -ErrorAction SilentlyContinue
    }
    Log (T "========== 完成 ==========" "========== DONE ==========")
    Write-Host (T "回滚完成。下次启动 WorkBuddy 时将再次从默认配置位置读取。" "Rollback finished. On next launch WorkBuddy will read from the default profile location again.")
    Write-Host (T "目标驱动器上的复制数据有意保留未动。确认无误后请自行删除。" "The copied data on the destination drive was left untouched on purpose. Delete it yourself once confirmed.")
} else {
    Fail (T "回滚未完成。状态记录与备份文件夹已保留；请解决冲突后重试。" "Rollback did NOT complete. The state record and backup folder were preserved; resolve the conflict and retry.")
}
