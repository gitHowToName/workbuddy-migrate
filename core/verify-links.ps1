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
    [string]$Target = ''
)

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

function Normalize-DirPath([string]$p) {
    if ([string]::IsNullOrWhiteSpace($p)) { return '' }
    $p = $p.Trim()
    if (-not [System.IO.Path]::IsPathRooted($p)) {
        $p = [System.IO.Path]::GetFullPath($p)
    }
    # Never degrade a drive root "X:\" to "X:"
    if ($p -match '^[A-Za-z]:\\+$') { return $p.Substring(0, 3) }
    if ($p -match '^[A-Za-z]:$') { return ($p + '\') }
    return $p.TrimEnd('\', '/')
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
    # Open with FILE_FLAG_BACKUP_SEMANTICS (directories), WITHOUT OPEN_REPARSE_POINT,
    # so the handle follows junctions/symlinks. A dangling link fails here.
    $h = [Win32WB.VerifyLinks]::CreateFile($path, 0, 0x7, [IntPtr]::Zero, 3, 0x20000000, [IntPtr]::Zero)
    if ($h -eq [IntPtr]::Zero -or $h.ToInt64() -eq -1) { return '' }
    try {
        $sb = New-Object System.Text.StringBuilder 1024
        $len = [Win32WB.VerifyLinks]::GetFinalPathNameByHandle($h, $sb, [uint32]$sb.Capacity, 0)
        if ($len -eq 0) { return '' }
        $result = $sb.ToString()
        if ($result.StartsWith('\\?\UNC\', [StringComparison]::OrdinalIgnoreCase)) {
            return '\\' + $result.Substring(8)
        }
        if ($result.StartsWith('\\?\', [StringComparison]::OrdinalIgnoreCase)) {
            return $result.Substring(4)
        }
        return $result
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
    Add-Content -LiteralPath $LogFile -Value "=== WorkBuddy link verification started $(Get-Date) ===" -Encoding UTF8
} catch {
    Write-Host "[verify][ERROR] Cannot write log file: $LogFile" -ForegroundColor Red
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

Log '========== 1. Environment priority chain =========='
if ([string]::IsNullOrWhiteSpace($Dst)) {
    Report 'ERROR' 'Target undetermined: WORKBUDDY_CONFIG_DIR and CODEBUDDY_CONFIG_DIR are both unset; pass -Target.'
    Fail 'Verification aborted: no target directory.'
}
if ([string]::IsNullOrWhiteSpace($wbEnv)) {
    Report 'WARN' 'WORKBUDDY_CONFIG_DIR is not set (primary variable missing).'
} elseif (Test-SamePath $wbEnv $Dst) {
    Report 'OK' "WORKBUDDY_CONFIG_DIR matches Target: $Dst"
} else {
    Report 'ERROR' "WORKBUDDY_CONFIG_DIR is '$wbEnv', expected '$Dst' (primary variable wins in production)."
}
if ([string]::IsNullOrWhiteSpace($cbEnv)) {
    Report 'WARN' 'CODEBUDDY_CONFIG_DIR is not set (legacy fallback variable unset).'
} elseif (Test-SamePath $cbEnv $Dst) {
    Report 'OK' "CODEBUDDY_CONFIG_DIR matches Target: $Dst"
} else {
    Report 'WARN' "CODEBUDDY_CONFIG_DIR is '$cbEnv', differs from Target '$Dst' (WORKBUDDY_CONFIG_DIR has priority)."
}
Log "Source: $Src | Target: $Dst"

Log '========== 2. Target directory and write probe =========='
if (-not (Test-Path -LiteralPath $Dst)) {
    Report 'ERROR' "Target directory does not exist: $Dst"
} elseif (Test-IsReparsePoint $Dst) {
    Report 'ERROR' "Target is a reparse point, not a real directory: $Dst"
} else {
    Report 'OK' "Target is a real directory: $Dst"
    $probe = Join-Path $Dst ('.verify-probe-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff') + '.txt')
    try {
        Set-Content -LiteralPath $probe -Value 'ok' -Encoding ASCII -ErrorAction Stop
        if (-not (Test-Path -LiteralPath $probe)) { throw 'probe file was not found after writing' }
        [System.IO.File]::Delete($probe)
        if (Test-Path -LiteralPath $probe) { throw 'probe file could not be removed' }
        Report 'OK' 'Target write probe OK (probe file written and deleted).'
    } catch {
        Report 'ERROR' "Target write probe failed: $($_.Exception.Message)"
        try { if (Test-Path -LiteralPath $probe) { [System.IO.File]::Delete($probe) } } catch {}
    }
}

Log '========== 3. Critical items =========='
$critical = @('settings.json', 'workbuddy.db', 'auth', 'skills', 'plugins',
              'memory', 'sessions', 'projects', 'cache', 'binaries', 'user-state.json')
$missing = @()
foreach ($name in $critical) {
    $itemPath = Join-Path $Dst $name
    if (Test-Path -LiteralPath $itemPath) {
        Report 'OK' "Critical item present: $name"
    } else {
        $missing += $name
        Report 'ERROR' "Critical item missing: $name"
    }
}
Log "Critical items: $($critical.Count - $missing.Count)/$($critical.Count) present."

Log '========== 4. Source link state =========='
$mode = Get-MigrationMode
if (-not [string]::IsNullOrWhiteSpace($mode)) { Log "State record mode: $mode" }
$srcExists = Test-IsReparsePoint $Src
if (-not $srcExists) { $srcExists = Test-Path -LiteralPath $Src }
if (-not $srcExists) {
    Report 'WARN' "Source path does not exist (already cleaned up): $Src"
} elseif (Test-IsReparsePoint $Src) {
    $link = Get-LinkInfo $Src
    $final = Get-FinalPath $Src
    $targetMissing = $false
    if (-not [string]::IsNullOrWhiteSpace($link.Target)) {
        foreach ($t in ($link.Target -split ',')) {
            $t = $t.Trim()
            if ([string]::IsNullOrWhiteSpace($t)) { continue }
            if (-not (Test-Path -LiteralPath $t)) { $targetMissing = $true }
        }
    }
    if ([string]::IsNullOrWhiteSpace($final) -or $targetMissing) {
        Report 'ERROR' "Dangling junction at source: $Src (LinkType=$($link.LinkType), Target=$($link.Target))."
    } elseif ($link.LinkType -ne 'Junction') {
        Report 'ERROR' "Source is a $($link.LinkType), expected Junction: $Src -> $($link.Target)"
    } elseif ((Test-SamePath $final $Dst) -or (Test-SamePath $link.Target $Dst)) {
        Report 'OK' "Source is a Junction resolving to Target: $Src -> $final"
    } else {
        Report 'ERROR' "Source Junction points elsewhere: $Src -> $final (expected $Dst)."
    }
} else {
    if (Test-SamePath $Src $Dst) {
        Report 'OK' "Source and Target are the same real directory: $Src"
    } elseif ($mode -eq 'Full') {
        Report 'ERROR' "State record says Full mode, but source is still a real directory instead of a Junction: $Src"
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
            Report 'ERROR' "Source is a REAL directory with $($recent.Count)+ file(s) written within the last 7 days: $Src"
            foreach ($rf in $recent) {
                Report 'ERROR' ("  {0}  ({1})" -f $rf.FullName, $rf.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))
            }
            Report 'ERROR' 'Some WorkBuddy components ignore config env vars and still write to the legacy path. Run scripts\RUN-ENABLE-JUNCTION.cmd to add a Junction fallback; do NOT clean the old folder yet.'
        } else {
            Report 'WARN' "Source is still a real directory with old data: $Src (normal in EnvOnly mode; clean it up after confirming Target works)."
        }
    }
}

Log '========== 5. First-level reparse points pointing elsewhere =========='
$scanRoots = New-Object 'System.Collections.Generic.List[string]'
if (Test-Path -LiteralPath $Dst) { $scanRoots.Add($Dst) }
$srcFinal = Get-FinalPath $Src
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
    Report 'OK' "No first-level reparse points pointing elsewhere (scanned $scanned entries)."
} else {
    Report 'WARN' "Found $($stray.Count) first-level reparse point(s) pointing elsewhere (scanned $scanned entries):"
    foreach ($entry in $stray) { Report 'WARN' "  $entry" }
}

Log '========== 6. Statistics =========='
$srcTop = 0
if (Test-Path -LiteralPath $Src) {
    try { $srcTop = @(Get-ChildItem -LiteralPath $Src -Force -ErrorAction SilentlyContinue).Count } catch {}
}
$dstTop = 0
if (Test-Path -LiteralPath $Dst) {
    try { $dstTop = @(Get-ChildItem -LiteralPath $Dst -Force -ErrorAction SilentlyContinue).Count } catch {}
}
Report 'OK' "Top-level entries: source=$srcTop, target=$dstTop"
foreach ($keyFile in @('settings.json', 'workbuddy.db', 'user-state.json')) {
    $p = Join-Path $Dst $keyFile
    if (Test-Path -LiteralPath $p -PathType Leaf) {
        try {
            $mtime = (Get-Item -LiteralPath $p -Force).LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
            Report 'OK' "Key file mtime: $keyFile = $mtime"
        } catch {
            Report 'WARN' "Key file mtime unreadable: $keyFile"
        }
    } else {
        Report 'WARN' "Key file absent (cannot show mtime): $keyFile"
    }
}

Log '========== Summary =========='
if ($script:ErrorCount -gt 0) {
    Fail "Verification FAILED with $($script:ErrorCount) [ERROR] item(s). See log: $LogFile"
}
Log 'Verification PASSED with no [ERROR] items.'
Write-Host '[OK] Verification PASSED.' -ForegroundColor Green
exit 0
