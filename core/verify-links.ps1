<#
.SYNOPSIS
    Verify directory links and on-disk state after WorkBuddy migration.

.DESCRIPTION
    Read-only health check (only a temporary probe file is written to Target
    and immediately removed). Checks, in order:
      1. Environment variable priority chain (WORKBUDDY_CONFIG_DIR -> CODEBUDDY_CONFIG_DIR)
      2. Target is a real directory and is writable (write + delete probe)
      3. All 11 critical items exist in Target
      4. Source link type: Junction pointing to Target in full mode,
         dangling junction or wrong target reported as ERROR,
         real old directory with recent writes reported as ERROR (needs Junction fallback);
         dormant real old directory reported as WARN (normal in EnvOnly mode)
      5. First-level reparse points still pointing elsewhere, listed one by one
      6. Top-level entry counts and key file modification timestamps

    Each check prints [OK], [WARN] or [ERROR]. Exits 1 if any [ERROR] occurred,
    otherwise exits 0. Log is appended to %TEMP%\workbuddy-migrate.log.

.PARAMETER Source
    Original logical path. Defaults to %USERPROFILE%\.workbuddy.

.PARAMETER Target
    New data directory. Defaults to WORKBUDDY_CONFIG_DIR, falling back to
    CODEBUDDY_CONFIG_DIR.

.NOTES
    Version: 1.0
#>

param(
    [string]$Source = '',
    [string]$Target = '',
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

$LogFile = Join-Path $env:TEMP 'workbuddy-migrate.log'
$StateFile = Join-Path $env:TEMP 'workbuddy-migrate-state.json'
$script:ErrorCount = 0

function Log([string]$msg) {
    $line = "[verify] $msg"
    Write-Host $line
    Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8
}

function Fail([string]$msg) {
    $line = "[verify][ERROR] $msg"
    Write-Host $line -ForegroundColor Red
    Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8
    exit 1
}

function Report([string]$level, [string]$msg) {
    $line = "[$level] $msg"
    if ($level -eq 'ERROR') {
        $script:ErrorCount++
        Write-Host $line -ForegroundColor Red
    } elseif ($level -eq 'WARN') {
        Write-Host $line -ForegroundColor Yellow
    } else {
        Write-Host $line -ForegroundColor Green
    }
    Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8
}

function Convert-NtPath([string]$p) {
    if ([string]::IsNullOrWhiteSpace($p)) { return '' }
    $p = $p.Trim().Trim('"')
    # NTFS junction targets may be stored in Win32 extended-length form
    # (\\?\C:\... or \\?\UNC\server\share). PowerShell 5.1 Test-Path and
    # GetFullPath do not understand that prefix, so strip it before comparing.
    if ($p.StartsWith('\\?\UNC\', [StringComparison]::OrdinalIgnoreCase)) {
        return '\\' + $p.Substring(8)
    }
    if ($p.StartsWith('\\?\', [StringComparison]::OrdinalIgnoreCase)) {
        return $p.Substring(4)
    }
    return $p
}

function Normalize-DirPath([string]$p) {
    if ([string]::IsNullOrWhiteSpace($p)) { return '' }
    $p = Convert-NtPath $p
    # Never degrade a drive root "X:\" (or bare "X:") to "X:"
    if ($p -match '^[A-Za-z]:$') { return ($p + '\') }
    if (-not [System.IO.Path]::IsPathRooted($p)) {
        $p = Join-Path (Get-Location).ProviderPath $p
    }
    $full = [System.IO.Path]::GetFullPath($p)
    if ($full -match '^[A-Za-z]:\\+$') { return $full.Substring(0, 3) }
    return $full.TrimEnd('\', '/')
}

if (-not ('Win32WB.VerifyLinks' -as [type])) {
    Add-Type -Namespace Win32WB -Name VerifyLinks -MemberDefinition @'
[DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
public static extern IntPtr CreateFile(string lpFileName, uint dwDesiredAccess, uint dwShareMode, IntPtr lpSecurityAttributes, uint dwCreationDisposition, uint dwFlagsAndAttributes, IntPtr hTemplateFile);
[DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
public static extern uint GetFinalPathNameByHandle(IntPtr hFile, System.Text.StringBuilder lpszFilePath, uint cchFilePath, uint dwFlags);
[DllImport("kernel32.dll", SetLastError=true)]
public static extern bool CloseHandle(IntPtr hObject);
[DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
public static extern uint GetFileAttributesW(string lpFileName);
'@
}

function Test-IsReparsePoint([string]$path) {
    if ([string]::IsNullOrWhiteSpace($path)) { return $false }
    $attrs = [Win32WB.VerifyLinks]::GetFileAttributesW($path)
    return ($attrs -ne [uint32]::MaxValue -and (($attrs -band 0x400) -ne 0))
}

function Get-FinalPath([string]$path) {
    if ([string]::IsNullOrWhiteSpace($path)) { return '' }
    # Open with FILE_READ_ATTRIBUTES + FILE_FLAG_BACKUP_SEMANTICS (directories),
    # WITHOUT OPEN_REPARSE_POINT, so the handle follows junctions/symlinks.
    # A dangling link fails here.
    $h = [Win32WB.VerifyLinks]::CreateFile($path, 0x80, 0x7, [IntPtr]::Zero, 3, 0x20000000, [IntPtr]::Zero)
    if ($h -eq [IntPtr]::Zero -or $h.ToInt64() -eq -1) { return '' }
    try {
        $sb = New-Object System.Text.StringBuilder 1024
        $len = [Win32WB.VerifyLinks]::GetFinalPathNameByHandle($h, $sb, [uint32]$sb.Capacity, 0)
        if ($len -eq 0) { return '' }
        return (Convert-NtPath $sb.ToString())
    } finally {
        [void][Win32WB.VerifyLinks]::CloseHandle($h)
    }
}

function Test-SamePath([string]$a, [string]$b) {
    if ([string]::IsNullOrWhiteSpace($a) -or [string]::IsNullOrWhiteSpace($b)) { return $false }
    $na = (Normalize-DirPath $a).TrimEnd('\')
    $nb = (Normalize-DirPath $b).TrimEnd('\')
    if ($na -match '^[A-Za-z]:$') { $na = $na + '\' }
    if ($nb -match '^[A-Za-z]:$') { $nb = $nb + '\' }
    return [string]::Equals($na, $nb, [StringComparison]::OrdinalIgnoreCase)
}

function Get-LinkInfo([string]$path) {
    $info = [pscustomobject]@{ LinkType = ''; Target = '' }
    try {
        $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        $info.LinkType = [string]$item.LinkType
        if ($item.Target) { $info.Target = (@($item.Target) -join ', ') }
    } catch {}
    return $info
}

function Get-MigrationMode() {
    if (-not (Test-Path -LiteralPath $StateFile)) { return '' }
    try {
        $state = Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        return [string]$state.mode
    } catch {
        return ''
    }
}

try {
    Add-Content -LiteralPath $LogFile -Value (T "=== WorkBuddy 链接校验已启动 $(Get-Date) ===" "=== WorkBuddy link verification started $(Get-Date) ===") -Encoding UTF8
} catch {
    Write-Host (T "[verify][ERROR] 无法写入日志文件：$LogFile" "[verify][ERROR] Cannot write log file: $LogFile") -ForegroundColor Red
    exit 1
}

$wbEnv = [Environment]::GetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', 'User')
$cbEnv = [Environment]::GetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', 'User')
if ([string]::IsNullOrWhiteSpace($wbEnv)) { $wbEnv = $env:WORKBUDDY_CONFIG_DIR }
if ([string]::IsNullOrWhiteSpace($cbEnv)) { $cbEnv = $env:CODEBUDDY_CONFIG_DIR }

$Src = if ([string]::IsNullOrWhiteSpace($Source)) {
    Normalize-DirPath (Join-Path $env:USERPROFILE '.workbuddy')
} else {
    Normalize-DirPath $Source
}

if ([string]::IsNullOrWhiteSpace($Target)) {
    if (-not [string]::IsNullOrWhiteSpace($wbEnv)) {
        $Dst = Normalize-DirPath $wbEnv
    } elseif (-not [string]::IsNullOrWhiteSpace($cbEnv)) {
        $Dst = Normalize-DirPath $cbEnv
    } else {
        $Dst = ''
    }
} else {
    $Dst = Normalize-DirPath $Target
}

Log (T "========== 1. 环境变量优先级链 ==========" "========== 1. Environment priority chain ==========")
if ([string]::IsNullOrWhiteSpace($Dst)) {
    Report 'ERROR' (T "无法确定目标：WORKBUDDY_CONFIG_DIR 与 CODEBUDDY_CONFIG_DIR 均未设置；请传入 -Target。" "Target undetermined: WORKBUDDY_CONFIG_DIR and CODEBUDDY_CONFIG_DIR are both unset; pass -Target.")
    Fail (T "校验已中止：没有目标目录。" "Verification aborted: no target directory.")
}
if ([string]::IsNullOrWhiteSpace($wbEnv)) {
    Report 'WARN' (T "WORKBUDDY_CONFIG_DIR 未设置（缺少主变量）。" "WORKBUDDY_CONFIG_DIR is not set (primary variable missing).")
} elseif (Test-SamePath $wbEnv $Dst) {
    Report 'OK' (T "WORKBUDDY_CONFIG_DIR 与目标一致：$Dst" "WORKBUDDY_CONFIG_DIR matches Target: $Dst")
} else {
    Report 'ERROR' (T "WORKBUDDY_CONFIG_DIR 为 '$wbEnv'，预期 '$Dst'（生产环境中主变量优先）。" "WORKBUDDY_CONFIG_DIR is '$wbEnv', expected '$Dst' (primary variable wins in production).")
}
if ([string]::IsNullOrWhiteSpace($cbEnv)) {
    Report 'WARN' (T "CODEBUDDY_CONFIG_DIR 未设置（旧版回退变量未设置）。" "CODEBUDDY_CONFIG_DIR is not set (legacy fallback variable unset).")
} elseif (Test-SamePath $cbEnv $Dst) {
    Report 'OK' (T "CODEBUDDY_CONFIG_DIR 与目标一致：$Dst" "CODEBUDDY_CONFIG_DIR matches Target: $Dst")
} else {
    Report 'WARN' (T "CODEBUDDY_CONFIG_DIR 为 '$cbEnv'，与目标 '$Dst' 不同（WORKBUDDY_CONFIG_DIR 优先）。" "CODEBUDDY_CONFIG_DIR is '$cbEnv', differs from Target '$Dst' (WORKBUDDY_CONFIG_DIR has priority).")
}
Log (T "源目录：$Src | 目标目录：$Dst" "Source: $Src | Target: $Dst")

Log (T "========== 2. 目标目录与写入探测 ==========" "========== 2. Target directory and write probe ==========")
if (-not (Test-Path -LiteralPath $Dst)) {
    Report 'ERROR' (T "目标目录不存在：$Dst" "Target directory does not exist: $Dst")
} elseif (Test-IsReparsePoint $Dst) {
    Report 'ERROR' (T "目标是重解析点，不是真实目录：$Dst" "Target is a reparse point, not a real directory: $Dst")
} else {
    Report 'OK' (T "目标是真实目录：$Dst" "Target is a real directory: $Dst")
    $probe = Join-Path $Dst ('.verify-probe-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff') + '.txt')
    try {
        Set-Content -LiteralPath $probe -Value 'ok' -Encoding ASCII -ErrorAction Stop
        if (-not (Test-Path -LiteralPath $probe)) { throw (T "写入后未找到探测文件" "probe file was not found after writing") }
        [System.IO.File]::Delete($probe)
        if (Test-Path -LiteralPath $probe) { throw (T "无法删除探测文件" "probe file could not be removed") }
        Report 'OK' (T "目标写入探测通过（探测文件已写入并删除）。" "Target write probe OK (probe file written and deleted).")
    } catch {
        Report 'ERROR' (T "目标写入探测失败：$($_.Exception.Message)" "Target write probe failed: $($_.Exception.Message)")
        try { if (Test-Path -LiteralPath $probe) { [System.IO.File]::Delete($probe) } } catch {}
    }
}

Log (T "========== 3. 关键项 ==========" "========== 3. Critical items ==========")
$critical = @('settings.json', 'workbuddy.db', 'auth', 'skills', 'plugins',
              'memory', 'sessions', 'projects', 'cache', 'binaries', 'user-state.json')
$missing = @()
foreach ($name in $critical) {
    $itemPath = Join-Path $Dst $name
    if (Test-Path -LiteralPath $itemPath) {
        Report 'OK' (T "关键项存在：$name" "Critical item present: $name")
    } else {
        $missing += $name
        Report 'ERROR' (T "关键项缺失：$name" "Critical item missing: $name")
    }
}
Log (T "关键项：$($critical.Count - $missing.Count)/$($critical.Count) 存在。" "Critical items: $($critical.Count - $missing.Count)/$($critical.Count) present.")

Log (T "========== 4. 源链接状态 ==========" "========== 4. Source link state ==========")
$mode = Get-MigrationMode
if (-not [string]::IsNullOrWhiteSpace($mode)) { Log (T "状态记录模式：$mode" "State record mode: $mode") }
$srcExists = Test-IsReparsePoint $Src
if (-not $srcExists) { $srcExists = Test-Path -LiteralPath $Src }
if (-not $srcExists) {
    Report 'WARN' (T "源路径不存在（已清理）：$Src" "Source path does not exist (already cleaned up): $Src")
} elseif (Test-IsReparsePoint $Src) {
    $link = Get-LinkInfo $Src
    # Junction targets are often stored with a \\?\ prefix, which PowerShell 5.1
    # Test-Path cannot resolve. Normalize before checking existence or equality.
    $normalizedTargets = @()
    foreach ($t in ($link.Target -split ',')) {
        $nt = Normalize-DirPath $t
        if (-not [string]::IsNullOrWhiteSpace($nt)) { $normalizedTargets += $nt }
    }
    $targetMissing = $false
    if ($normalizedTargets.Count -eq 0) {
        $targetMissing = $true
    } else {
        foreach ($t in $normalizedTargets) {
            if (-not (Test-Path -LiteralPath $t -PathType Container)) { $targetMissing = $true }
        }
    }
    # Get-FinalPath may return '' if the raw Win32 handle cannot be opened
    # (strict AV / sandbox), even when the junction resolves normally for
    # Explorer and PowerShell. Fall back to the normalized stored target and
    # confirm the link is genuinely readable instead of trusting the handle.
    $final = Get-FinalPath $Src
    if ([string]::IsNullOrWhiteSpace($final) -and $normalizedTargets.Count -eq 1) {
        $final = $normalizedTargets[0]
    }
    $linkReadable = $false
    try {
        $probeItems = @(Get-ChildItem -LiteralPath $Src -Force -ErrorAction Stop)
        $linkReadable = (Test-Path -LiteralPath $Src -PathType Container)
    } catch {}
    if ((-not $linkReadable) -or $targetMissing) {
        Report 'ERROR' (T "源处存在悬空 Junction：$Src（LinkType=$($link.LinkType)，Target=$($link.Target)）。" "Dangling junction at source: $Src (LinkType=$($link.LinkType), Target=$($link.Target)).")
    } elseif ($link.LinkType -ne 'Junction') {
        Report 'ERROR' (T "源是 $($link.LinkType)，预期为 Junction：$Src -> $($link.Target)" "Source is a $($link.LinkType), expected Junction: $Src -> $($link.Target)")
    } elseif ((Test-SamePath $final $Dst) -or (@($normalizedTargets | Where-Object { Test-SamePath $_ $Dst }).Count -gt 0)) {
        Report 'OK' (T "源是指向目标的 Junction：$Src -> $final" "Source is a Junction resolving to Target: $Src -> $final")
    } else {
        Report 'ERROR' (T "源 Junction 指向别处：$Src -> $final（预期 $Dst）。" "Source Junction points elsewhere: $Src -> $final (expected $Dst).")
    }
} else {
    if (Test-SamePath $Src $Dst) {
        Report 'OK' (T "源与目标为同一真实目录：$Src" "Source and Target are the same real directory: $Src")
    } elseif ($mode -eq 'Full') {
        Report 'ERROR' (T "状态记录显示为 Full 模式，但源仍是真实目录而非 Junction：$Src" "State record says Full mode, but source is still a real directory instead of a Junction: $Src")
    } else {
        $cutoff = (Get-Date).AddDays(-7)
        $topEntries = @(Get-ChildItem -LiteralPath $Src -Force -ErrorAction SilentlyContinue)
        $recentTop = @($topEntries | Where-Object { $_.LastWriteTime -ge $cutoff })
        $recent = @()
        if ($recentTop.Count -gt 0) {
            $candidates = @(
                foreach ($entry in $recentTop) {
                    if ($entry.PSIsContainer) {
                        Get-ChildItem -LiteralPath $entry.FullName -Recurse -Force -File -ErrorAction SilentlyContinue |
                            Where-Object { $_.LastWriteTime -ge $cutoff }
                    } else {
                        $entry
                    }
                }
            )
            $recent = @($candidates | Sort-Object LastWriteTime -Descending | Select-Object -First 5)
        }
        if ($recent.Count -gt 0) {
            Report 'ERROR' (T "源是真实目录，且有 $($recent.Count)+ 个文件在过去 7 天内被写入：$Src" "Source is a REAL directory with $($recent.Count)+ file(s) written within the last 7 days: $Src")
            foreach ($rf in $recent) {
                Report 'ERROR' ((T "  {0}  ({1})" "  {0}  ({1})") -f $rf.FullName, $rf.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))
            }
            Report 'ERROR' (T "部分 WorkBuddy 组件忽略配置环境变量，仍写入旧路径。请运行 scripts\RUN-ENABLE-JUNCTION.cmd 添加 Junction 回退；暂勿清理旧文件夹。" "Some WorkBuddy components ignore config env vars and still write to the legacy path. Run scripts\RUN-ENABLE-JUNCTION.cmd to add a Junction fallback; do NOT clean the old folder yet.")
        } else {
            Report 'WARN' (T "源仍是包含旧数据的真实目录：$Src（EnvOnly 模式下属正常；确认目标可用后再清理）。" "Source is still a real directory with old data: $Src (normal in EnvOnly mode; clean it up after confirming Target works).")
        }
    }
}

Log (T "========== 5. 指向别处的第一层重解析点 ==========" "========== 5. First-level reparse points pointing elsewhere ==========")
$scanRoots = New-Object 'System.Collections.Generic.List[string]'
if (Test-Path -LiteralPath $Dst) { $scanRoots.Add($Dst) }
$srcFinal = Get-FinalPath $Src
if ([string]::IsNullOrWhiteSpace($srcFinal)) {
    try {
        $srcRawTarget = @((Get-Item -LiteralPath $Src -Force -ErrorAction Stop).Target)[0]
        $srcFinal = Normalize-DirPath $srcRawTarget
    } catch {}
}
if (-not [string]::IsNullOrWhiteSpace($srcFinal) -and -not (Test-SamePath $srcFinal $Dst)) {
    $scanRoots.Add($Src)
}
$scanned = 0
$stray = New-Object 'System.Collections.Generic.List[string]'
foreach ($root in $scanRoots) {
    try {
        $children = @(Get-ChildItem -LiteralPath $root -Force -ErrorAction Stop)
    } catch {
        continue
    }
    foreach ($child in $children) {
        $scanned++
        if (-not (Test-IsReparsePoint $child.FullName)) { continue }
        $info = Get-LinkInfo $child.FullName
        $final = Get-FinalPath $child.FullName
        $isStray = $true
        if (-not [string]::IsNullOrWhiteSpace($final) -and
            ((Test-SamePath $final $Dst) -or $final.StartsWith(($Dst.TrimEnd('\') + '\'), [StringComparison]::OrdinalIgnoreCase))) {
            $isStray = $false
        }
        if ($isStray) {
            $destText = if ([string]::IsNullOrWhiteSpace($final)) { '<dangling>' } else { $final }
            $stray.Add(('{0} (LinkType={1}, Target={2}, Resolved={3})' -f $child.FullName, $info.LinkType, $info.Target, $destText))
        }
    }
}
if ($stray.Count -eq 0) {
    Report 'OK' (T "没有指向别处的第一层重解析点（已扫描 $scanned 个条目）。" "No first-level reparse points pointing elsewhere (scanned $scanned entries).")
} else {
    Report 'WARN' (T "发现 $($stray.Count) 个指向别处的第一层重解析点（已扫描 $scanned 个条目）：" "Found $($stray.Count) first-level reparse point(s) pointing elsewhere (scanned $scanned entries):")
    foreach ($entry in $stray) { Report 'WARN' (T "  $entry" "  $entry") }
}

Log (T "========== 6. 统计信息 ==========" "========== 6. Statistics ==========")
$srcTop = 0
if (Test-Path -LiteralPath $Src) {
    try { $srcTop = @(Get-ChildItem -LiteralPath $Src -Force -ErrorAction SilentlyContinue).Count } catch {}
}
$dstTop = 0
if (Test-Path -LiteralPath $Dst) {
    try { $dstTop = @(Get-ChildItem -LiteralPath $Dst -Force -ErrorAction SilentlyContinue).Count } catch {}
}
Report 'OK' (T "顶层条目数：源=$srcTop，目标=$dstTop" "Top-level entries: source=$srcTop, target=$dstTop")
foreach ($keyFile in @('settings.json', 'workbuddy.db', 'user-state.json')) {
    $p = Join-Path $Dst $keyFile
    if (Test-Path -LiteralPath $p -PathType Leaf) {
        try {
            $mtime = (Get-Item -LiteralPath $p -Force).LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
            Report 'OK' (T "关键文件修改时间：$keyFile = $mtime" "Key file mtime: $keyFile = $mtime")
        } catch {
            Report 'WARN' (T "关键文件修改时间无法读取：$keyFile" "Key file mtime unreadable: $keyFile")
        }
    } else {
        Report 'WARN' (T "关键文件缺失（无法显示修改时间）：$keyFile" "Key file absent (cannot show mtime): $keyFile")
    }
}

Log (T "========== 汇总 ==========" "========== Summary ==========")
if ($script:ErrorCount -gt 0) {
    Fail (T "校验失败，共 $($script:ErrorCount) 个 [ERROR] 项。请查看日志：$LogFile" "Verification FAILED with $($script:ErrorCount) [ERROR] item(s). See log: $LogFile")
}
Log (T "校验通过，无 [ERROR] 项。" "Verification PASSED with no [ERROR] items.")
Write-Host (T "[OK] 校验通过。" "[OK] Verification PASSED.") -ForegroundColor Green
exit 0
