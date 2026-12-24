<#
.SYNOPSIS
    Migrate selected top-level subdirectories of the WorkBuddy data folder.

.DESCRIPTION
    Absorbs the "partial migration" capability of the two reference projects:
      - A tier table classifies top-level directories by the cost of losing them
        (cache / re-downloadable / stateful / core / unknown).
      - Core directories (credentials, sessions DB, memory, settings) are NEVER
        eligible; unknown directories are excluded by default.
      - Every selected subdirectory is copied with robocopy /XJ /XO, verified
        per file, renamed to "<name>.bak-<timestamp>" (NOT deleted), and replaced
        by an NTFS junction pointing to the destination copy.
      - Per-item failure isolation: a failed item is skipped and reported;
        a failed junction creation restores the .bak folder name automatically.

    Unlike whole-directory migration, partial migration uses junctions per
    subdirectory so the application sees the exact same paths.

.PARAMETER Source
    Logical data directory. Defaults to %USERPROFILE%\.workbuddy.

.PARAMETER Target
    Root directory on the destination drive. Defaults to D:\WorkBuddyData\.workbuddy
    (or the active config env var when it points outside the user profile).

.PARAMETER Selected
    Comma-separated list of top-level directory names to migrate. When omitted,
    the default tier selection (cache + re-downloadable) is used.

.PARAMETER Preset
    One of: cache | recommended | large | none. Overrides default selection
    when -Selected is not supplied.

.PARAMETER List
    Only print the classification of the current source directory; no changes.

.PARAMETER Confirm
    Required to actually perform migration (default is scan only).

.PARAMETER Rollback
    Restore junctions and .bak folders recorded in the partial state file.

.NOTES
    Version: 1.0
#>

param(
    [string]$Source = '',
    [string]$Target = '',
    [string]$Selected = '',
    [ValidateSet('cache', 'recommended', 'large', 'none')]
    [string]$Preset = 'recommended',
    [switch]$List,
    [switch]$Confirm,
    [switch]$Rollback,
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

$StateFile = Join-Path $env:TEMP 'workbuddy-partial-state.json'
$LogFile = Join-Path $env:TEMP 'workbuddy-migrate.log'
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

# Tier classification by directory name
$CacheNames = @('cache', 'blobs', 'file-tree-manifests', 'clipboard-images',
                'artifact-index', 'changes-detail', 'changes-index', 'file-history',
                'tmp', 'temp', 'thumbnails', 'crash-dumps')
$RedownloadNames = @('binaries', 'vendor', 'app', 'native-runtimes', 'ima-file-viewer',
                     'connectors-marketplace', 'logs', 'traces', 'audit-log', 'telemetry')
$StatefulNames = @('workspace', 'sessions', 'projects', 'plugins', 'skills', 'mcp-cache')
$CoreNames = @('auth', 'security', 'memory', 'settings', 'config', 'device-id', 'keyblob')

function Log([string]$msg) {
    $line = "[partial] $msg"
    Write-Host $line
    Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8
}
function Fail([string]$msg) {
    $line = "[partial][ERROR] $msg"
    Write-Host $line -ForegroundColor Red
    Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8
    exit 1
}
function Emit-Progress([string]$Phase, [long]$Done, [long]$Total, [string]$Name = '') {
    $safeName = ($Name -replace '[|]', '_')
    Write-Output ("PROGRESS|phase={0}|deleted={1}|total={2}|freed=0|skipped=0|name={3}" -f $Phase, $Done, $Total, $safeName)
}
function Normalize-DirPath([string]$path) {
    $raw = $path.Trim().Trim('"')
    if ($raw.StartsWith('\\?\UNC\', [StringComparison]::OrdinalIgnoreCase)) {
        $raw = '\\' + $raw.Substring(8)
    } elseif ($raw.StartsWith('\\?\', [StringComparison]::OrdinalIgnoreCase)) {
        $raw = $raw.Substring(4)
    }
    $full = [System.IO.Path]::GetFullPath($raw)
    if ($full -match '^[A-Za-z]:$') { $full += '\' }
    return $full.TrimEnd('\') -replace '^([A-Za-z]:)$', '$1\'
}
function Get-Tier([string]$name) {
    if ($CoreNames -contains $name) { return 'core' }
    if ($CacheNames -contains $name) { return 'cache' }
    if ($RedownloadNames -contains $name) { return 'redownload' }
    if ($StatefulNames -contains $name) { return 'stateful' }
    if ($name -match '^[0-9a-fA-F-]{36}$' -or $name -match '^user-[0-9a-fA-F-]{36}-personal$' -or $name -like '*-tmp') {
        return 'cache'
    }
    return 'unknown'
}
function Assert-WorkBuddyStopped {
    $procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessName -like '*WorkBuddy*' -or $_.ProcessName -like '*workbuddy*'
    })
    if ($procs.Count -gt 0) {
        Fail (T "WorkBuddy 仍在运行（$($procs.ProcessName -join ', ')）。请完全关闭后重新运行。" "WorkBuddy is still running ($($procs.ProcessName -join ', ')). Close it completely and run again.")
    }
}
function Test-DirectoryLock([string]$path, [string]$tag) {
    $parent = Split-Path -Parent $path
    $leaf = Split-Path -Leaf $path
    $probeName = "$leaf.lockprobe-$tag"
    $probePath = Join-Path $parent $probeName
    try { Rename-Item -LiteralPath $path -NewName $probeName -ErrorAction Stop } catch { return $false }
    try {
        Rename-Item -LiteralPath $probePath -NewName $leaf -ErrorAction Stop
        return $true
    } catch {
        try { Rename-Item -LiteralPath $probePath -NewName $leaf -ErrorAction SilentlyContinue } catch {}
        return $false
    }
}
function Test-TreeMatch([string]$src, [string]$dst) {
    <# Compare relative file paths and lengths, skipping reparse points. #>
    $srcFiles = @{}
    $dstFiles = @{}
    foreach ($pair in @(@($src, $srcFiles), @($dst, $dstFiles))) {
        $root = (To-LongPath $pair[0]).TrimEnd('\') + '\'
        $stack = New-Object 'System.Collections.Generic.Stack[string]'
        $stack.Push($root)
        while ($stack.Count -gt 0) {
            $cur = $stack.Pop()
            try {
                foreach ($child in [System.IO.Directory]::EnumerateFileSystemEntries($cur)) {
                    try {
                        $attrs = [System.IO.File]::GetAttributes($child)
                        if ($attrs -band 0x400) { continue }
                        if ($attrs -band 0x10) {
                            $stack.Push($child)
                        } else {
                            $fi = New-Object System.IO.FileInfo($child)
                            $pair[1][$child.Substring($root.Length)] = @{
                                Len   = [long]$fi.Length
                                Mtime = [long]$fi.LastWriteTimeUtc.Ticks
                            }
                        }
                    } catch { return $false }
                }
            } catch { return $false }
        }
    }
    $tolerance = [long]20000000
    foreach ($entry in $srcFiles.GetEnumerator()) {
        if (-not $dstFiles.ContainsKey($entry.Key)) { return $false }
        $s = $entry.Value
        $d = $dstFiles[$entry.Key]
        if ($d.Len -ne $s.Len -and ($d.Mtime - $s.Mtime) -le $tolerance) { return $false }
        if ($d.Len -eq $s.Len -and [Math]::Abs($d.Mtime - $s.Mtime) -gt $tolerance -and
            ($d.Mtime - $s.Mtime) -le $tolerance) { return $false }
    }
    return $true
}
function To-LongPath([string]$path) {
    $full = [System.IO.Path]::GetFullPath($path)
    if ($full.StartsWith('\\')) { return '\\?\UNC\' + $full.Substring(2) }
    return '\\?\' + $full
}
function Get-ActiveConfigDir {
    $v1 = [Environment]::GetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', 'User')
    if (-not [string]::IsNullOrWhiteSpace($v1)) { return $v1 }
    return [Environment]::GetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', 'User')
}

$Src = Normalize-DirPath $(if ([string]::IsNullOrWhiteSpace($Source)) { Join-Path $env:USERPROFILE '.workbuddy' } else { $Source })
$srcParent = Split-Path -Parent $Src
$srcLeaf = Split-Path -Leaf $Src

if ($Rollback) {
    Assert-WorkBuddyStopped
    if (-not (Test-Path -LiteralPath $StateFile)) {
        Fail (T "未找到部分迁移状态文件：$StateFile" "No partial migration state file found: $StateFile")
    }
    $state = Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
    $okCount = 0
    foreach ($entry in $state.items) {
        try {
            if (Test-Path -LiteralPath $entry.path) {
                $item = Get-Item -LiteralPath $entry.path -Force
                if ($item.LinkType -eq 'Junction') {
                    [System.IO.Directory]::Delete($entry.path, $false)
                } else {
                    Log (T "警告：'$($entry.path)' 不是 Junction；已跳过。" "WARNING: '$($entry.path)' is not a junction; skipping.")
                    continue
                }
            }
            if ($entry.backup -and (Test-Path -LiteralPath $entry.backup)) {
                Rename-Item -LiteralPath $entry.backup -NewName $entry.name -ErrorAction Stop
            }
            $okCount++
            Log (T "已恢复：$($entry.name)" "Restored: $($entry.name)")
        } catch {
            Log (T "错误：无法恢复 '$($entry.name)'：$($_.Exception.Message)" "ERROR: failed to restore '$($entry.name)': $($_.Exception.Message)")
        }
    }
    $expectedCount = @($state.items).Count
    if ($okCount -eq $expectedCount) {
        Remove-Item -LiteralPath $StateFile -Force -ErrorAction SilentlyContinue
        Log (T "部分迁移回滚完成：已恢复 $okCount 项。目标副本已保留。" "Partial rollback finished: $okCount item(s) restored. Destination copies are kept.")
    } else {
        Log (T "警告：部分回滚已恢复 $okCount/$expectedCount 项；状态记录已保留以便稍后重试。" "WARNING: partial rollback restored $okCount/$expectedCount item(s); state record preserved for a later retry.")
        Fail (T "部分回滚未完成。请解决报告的冲突后重试。" "Partial rollback did not complete. Resolve the reported conflicts and retry.")
    }
    exit 0
}

if (-not (Test-Path -LiteralPath $Src -PathType Container)) {
    Fail (T "找不到源目录：$Src" "Source directory not found: $Src")
}
$srcItem = Get-Item -LiteralPath $Src -Force
if ($srcItem.LinkType) {
    Fail (T "源目录已是链接（$($srcItem.LinkType)）；部分迁移仅针对真实源目录操作。" "Source is already a link ($($srcItem.LinkType)); partial migration operates on the real source directory.")
}

$topDirs = @(Get-ChildItem -LiteralPath $Src -Directory -Force -ErrorAction SilentlyContinue |
             Where-Object { -not $_.LinkType } | Sort-Object Name)
Log (T "顶层目录数：$($topDirs.Count)" "Top-level directories: $($topDirs.Count)")

if ($List) {
    Write-Host ''
    Write-Host ("{0,-34} {1,-12} {2}" -f (T "名称" "Name"), (T "层级" "Tier"), (T "默认" "Default"))
    foreach ($dir in $topDirs) {
        $tier = Get-Tier $dir.Name
        $default = if ($tier -in @('cache', 'redownload')) { 'SELECTED' } elseif ($tier -eq 'core') { 'FORBIDDEN' } else { 'no' }
        Write-Host ("{0,-34} {1,-12} {2}" -f $dir.Name, $tier, $default)
    }
    exit 0
}

Assert-WorkBuddyStopped

$envNow = Get-ActiveConfigDir
if ([string]::IsNullOrWhiteSpace($Target)) {
    if (-not [string]::IsNullOrWhiteSpace($envNow) -and
        [System.IO.Path]::GetFullPath($envNow) -ne [System.IO.Path]::GetFullPath((Join-Path $env:USERPROFILE '.workbuddy'))) {
        $Target = $envNow
    } else {
        $Target = 'D:\WorkBuddyData\.workbuddy'
    }
}
$Dst = Normalize-DirPath $Target
if ($Dst -eq $Src -or $Dst.StartsWith(($Src + '\'), [StringComparison]::OrdinalIgnoreCase) -or
    $Src.StartsWith(($Dst + '\'), [StringComparison]::OrdinalIgnoreCase)) {
    Fail (T "目标目录不能是源目录、包含源目录或位于源目录内：$Dst" "Destination must not be, contain, or be inside the source directory: $Dst")
}
if ($Dst.StartsWith('\\')) { Fail (T "不支持 UNC 目标。" "UNC destinations are not supported.") }

# Determine selection
$requested = @()
if (-not [string]::IsNullOrWhiteSpace($Selected)) {
    $requested = @($Selected.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
} else {
    foreach ($dir in $topDirs) {
        $tier = Get-Tier $dir.Name
        $pick = switch ($Preset) {
            'cache'       { $tier -eq 'cache' }
            'recommended' { $tier -in @('cache', 'redownload') }
            'large'       { ($tier -in @('cache', 'redownload', 'stateful')) -and $dir.Name -ne 'workspace' }
            'none'        { $false }
        }
        if ($pick) { $requested += $dir.Name }
    }
}
$chosen = @()
foreach ($name in $requested) {
    $tier = Get-Tier $name
    if ($tier -eq 'core') {
        Log (T "跳过 '$name'：核心数据绝不允许部分迁移。" "SKIP '$name': core data is never eligible for partial migration.")
        continue
    }
    if (-not (Test-Path -LiteralPath (Join-Path $Src $name) -PathType Container)) {
        Log (T "跳过 '$name'：找不到目录。" "SKIP '$name': directory not found.")
        continue
    }
    $chosen += $name
}
$chosen = @($chosen | Select-Object -Unique)

Log (T "已选择 $($chosen.Count) 个目录：$($chosen -join ', ')" "Selected $($chosen.Count) directory(ies): $($chosen -join ', ')")
if (-not $Confirm) {
    Log (T "扫描模式：未做任何更改。请带 -Confirm 重新运行以迁移所选目录。" "SCANMODE: no changes made. Re-run with -Confirm to migrate selected directories.")
    exit 0
}

$drive = (Split-Path -Qualifier $Dst).TrimEnd(':')
$psDrive = Get-PSDrive -Name $drive -ErrorAction SilentlyContinue
if (-not $psDrive -or $psDrive.Provider.Name -ne 'FileSystem') {
    Fail (T "目标驱动器 ${drive}: 不是可用的本地 FileSystem 驱动器。" "Target drive ${drive}: is not an available local FileSystem drive.")
}
$freeBytes = [long]$psDrive.Free
$estimated = [long]0
foreach ($name in $chosen) {
    $bytes = (Get-ChildItem -LiteralPath (Join-Path $Src $name) -Recurse -Force -File -ErrorAction SilentlyContinue |
              Measure-Object -Property Length -Sum).Sum
    if ($bytes) { $estimated += [long]$bytes }
}
if ($freeBytes -lt ($estimated + 64MB)) {
    Fail ((T "目标驱动器剩余 {0:N2} GB，至少需要 {1:N2} GB。" "Target drive has {0:N2} GB free, need at least {1:N2} GB.") -f ($freeBytes / 1GB), (($estimated + 64MB) / 1GB))
}
New-Item -ItemType Directory -Path $Dst -Force | Out-Null

$stateItems = New-Object 'System.Collections.Generic.List[object]'
$failed = 0
$total = $chosen.Count
for ($i = 0; $i -lt $total; $i++) {
    $name = $chosen[$i]
    $srcDir = Join-Path $Src $name
    $dstDir = Join-Path $Dst $name
    # Keep the renamed backup in the same parent as $srcDir so Rename-Item and
    # partial rollback both stay inside one directory (no cross-folder rename).
    $bakDir = Join-Path (Split-Path -Parent $srcDir) "$name.bak-$Stamp"
    Emit-Progress 'migrate' $i $total $name
    try {
        $cur = Get-Item -LiteralPath $srcDir -Force
        if ($cur.LinkType -eq 'Junction') {
            Log (T "跳过 '$name'：已是 Junction（已迁移或由其他方式管理）。" "SKIP '$name': already a junction (already migrated or managed elsewhere).")
            continue
        }
        if (-not (Test-DirectoryLock $srcDir $Stamp)) {
            throw (T "目录被其他进程锁定" "directory is locked by another process")
        }
        New-Item -ItemType Directory -Path $dstDir -Force | Out-Null
        & robocopy $srcDir $dstDir /E /COPY:DAT /DCOPY:DAT /XJ /XO /R:1 /W:1 /NFL /NDL /NP | Out-Null
        if ($LASTEXITCODE -ge 8) { throw (T "robocopy 失败，退出码 $LASTEXITCODE" "robocopy failed with code $LASTEXITCODE") }
        if (-not (Test-TreeMatch $srcDir $dstDir)) { throw (T "逐文件校验失败" "per-file verification failed") }

        Rename-Item -LiteralPath $srcDir -NewName (Split-Path -Leaf $bakDir) -ErrorAction Stop
        try {
            New-Item -ItemType Junction -Path $srcDir -Target $dstDir -ErrorAction Stop | Out-Null
            $link = Get-Item -LiteralPath $srcDir -Force
            $linkTarget = Normalize-DirPath @($link.Target)[0]
            if ($link.LinkType -ne 'Junction' -or
                -not [string]::Equals($linkTarget, $dstDir, [StringComparison]::OrdinalIgnoreCase)) {
                throw (T "Junction 校验失败" "junction verification failed")
            }
        } catch {
            Rename-Item -LiteralPath $bakDir -NewName $name -ErrorAction SilentlyContinue
            throw (T "Junction 创建失败（$($_.Exception.Message)）；已恢复原始目录" "junction creation failed ($($_.Exception.Message)); original directory restored")
        }

        $probe = Join-Path $dstDir ".partial-probe-$Stamp.txt"
        Set-Content -LiteralPath $probe -Value 'ok' -Encoding ASCII
        Remove-Item -LiteralPath $probe -Force
        $stateItems.Add([pscustomobject]@{ name = $name; path = $srcDir; backup = $bakDir; target = $dstDir })
        Log (T "完成 '$name' -> $dstDir（备份：$bakDir）" "OK '$name' -> $dstDir (backup: $bakDir)")
    } catch {
        $failed++
        Log (T "错误 '$name'：$($_.Exception.Message)（已跳过，其他项继续）" "ERROR '$name': $($_.Exception.Message) (skipped, other items continue)")
    }
    Emit-Progress 'migrate' ($i + 1) $total $name
}

if ($stateItems.Count -gt 0) {
    $state = [ordered]@{
        version   = '1.0'
        timestamp = (Get-Date).ToString('o')
        source    = $Src
        target    = $Dst
        items     = @($stateItems)
    }
    $state | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $StateFile -Encoding UTF8
    Log (T "状态记录已保存：$StateFile" "State record saved: $StateFile")
}
Emit-Progress 'done' $total $total ''
Log ((T "部分迁移完成：{0} 项成功，{1} 项失败。" "Partial migration finished: {0} succeeded, {1} failed.") -f $stateItems.Count, $failed)
if ($failed -gt 0) { exit 1 }
