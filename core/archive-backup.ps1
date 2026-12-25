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
    [switch]$Stream,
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
        Fail (T "$label 是重解析点/链接（$($item.LinkType)）；拒绝操作。" "$label is a reparse point / link ($($item.LinkType)); refusing to touch it.")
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
        Fail (T "[$stage] WorkBuddy 仍在运行（$($procs.Count) 个进程：$(($procs.ProcessName | Select-Object -Unique) -join ', ')）。请完全关闭后重新运行。" "[$stage] WorkBuddy is still running ($($procs.Count) processes: $(($procs.ProcessName | Select-Object -Unique) -join ', ')). Close it completely and run again.")
    }
    $helpers = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessName -like '*browser-extension-native-host*'
    })
    if ($helpers.Count -gt 0) {
        Log (T "[$stage] 警告：browser-extension-native-host.exe 仍在运行；它不会写入 WorkBuddy 数据。" "[$stage] WARNING: browser-extension-native-host.exe is still active; it does not write WorkBuddy data.")
    }
    Log (T "[$stage] 未检测到 WorkBuddy 核心进程。正常。" "[$stage] No WorkBuddy core process detected. OK.")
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

try { Add-Content -LiteralPath $LogFile -Value (T "=== WorkBuddy archive-backup 已启动 $(Get-Date) ===" "=== WorkBuddy archive-backup started $(Get-Date) ===") -Encoding UTF8 } catch {}

Log (T "========== 预检 ==========" "========== Preflight ==========")
Assert-WorkBuddyStopped 'preflight'

$Src = if ([string]::IsNullOrWhiteSpace($Source)) { Normalize-Path (Join-Path $env:USERPROFILE '.workbuddy') } else { Normalize-Path $Source }
$srcParent = Split-Path -Parent $Src
$srcLeaf = Split-Path -Leaf $Src

if (-not (Test-Path -LiteralPath $Src)) {
    Fail (T "找不到源目录：$Src" "Source directory not found: $Src")
}
$srcItem = Get-Item -LiteralPath $Src -Force
if (-not $srcItem.PSIsContainer) {
    Fail (T "源路径不是目录：$Src" "Source is not a directory: $Src")
}
Assert-ReparseFree $srcItem (T "源目录" "Source")
Log (T "源目录：$Src" "Source: $Src")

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
        Fail (T "未找到 7-Zip（7z.exe）；请安装 7-Zip，或指定 .zip 归档路径以使用 .NET 回退方案。" "7-Zip (7z.exe) was not found; install 7-Zip or specify a .zip archive path for the .NET fallback.")
    }
    $use7z = $true
} elseif ($archiveExt -eq '.zip') {
    $use7z = $false
} else {
    Fail (T "不支持的归档扩展名 '$archiveExt'。请使用 .7z（7-Zip）或 .zip（.NET ZipFile）。" "Unsupported archive extension '$archiveExt'. Use .7z (7-Zip) or .zip (.NET ZipFile).")
}

$archiveParent = Split-Path -Parent $ArchiveFull
$archiveLeaf = Split-Path -Leaf $ArchiveFull

# Strict refusal: archive inside source (self-compression)
if (Test-PathInside -child $ArchiveFull -parent $Src) {
    Fail (T "归档路径不能是源目录或位于源目录内：$ArchiveFull" "Archive path must not be the source directory or inside it: $ArchiveFull")
}
# Strict refusal: writing through a link ancestor
$probe = $archiveParent
while (-not [string]::IsNullOrEmpty($probe)) {
    if (Test-Path -LiteralPath $probe) {
        $probeItem = Get-Item -LiteralPath $probe -Force
        if ($probeItem.LinkType -or (($probeItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)) {
            Fail (T "归档父目录 '$probe' 是链接；拒绝通过它写入。" "Archive parent '$probe' is a link; refusing to write through it.")
        }
    }
    if ($probe -eq $srcParent) { break }
    $next = Split-Path -Parent $probe
    if ([string]::IsNullOrEmpty($next) -or $next -eq $probe) { break }
    $probe = Normalize-Path $next
}
# Strict refusal: never overwrite an existing archive
if (Test-Path -LiteralPath $ArchiveFull) {
    Fail (T "归档已存在；拒绝覆盖：$ArchiveFull" "Archive already exists; refusing to overwrite: $ArchiveFull")
}
if (-not (Test-Path -LiteralPath $archiveParent -PathType Container)) {
    New-Item -ItemType Directory -Path $archiveParent -Force | Out-Null
    Log (T "已创建归档父目录：$archiveParent" "Created archive parent: $archiveParent")
}
$archiveDrive = (Split-Path -Qualifier $ArchiveFull).TrimEnd(':')
$freeArchive = (Get-PSDrive -Name $archiveDrive).Free
Log ((T "归档目标：{0}（后端：{1}，{2} 可用空间：{3:N1} GB）" "Archive target: {0} (backend: {1}, free on {2}: {3:N1} GB)") -f $ArchiveFull, $(if ($use7z) { (T "7-Zip -mx3" "7-Zip -mx3") } else { (T ".NET ZipFile" ".NET ZipFile") }), (T "${archiveDrive}:" "${archiveDrive}:"), ($freeArchive / 1GB))

# Enumerate source (skip reparse points so junctions are never followed)
$allEntries = @(Get-ChildItem -LiteralPath $Src -Recurse -Force -ErrorAction Stop)
$allFiles = @($allEntries | Where-Object { (-not $_.PSIsContainer) -and (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) })
$allDirs = @($allEntries | Where-Object { $_.PSIsContainer -and (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) })
$linkCount = $allEntries.Count - $allFiles.Count - $allDirs.Count
$srcBytes = 0L
foreach ($f in $allFiles) { $srcBytes += $f.Length }
$totalFiles = $allFiles.Count
Log ((T "源目录条目：{0} 个文件、{1} 个目录、跳过 {2} 个重解析点；{3:N2} GB" "Source entries: {0} files, {1} directories, {2} reparse point(s) skipped; {3:N2} GB") -f $totalFiles, $allDirs.Count, $linkCount, ($srcBytes / 1GB))
if ($linkCount -gt 0) {
    Log (T "警告：源目录内的重解析点不会归档，也不会被遍历。" "WARNING: reparse points inside the source are not archived and are not traversed.")
}

if (-not $Confirm) {
    Log (T "扫描模式：未做任何更改。请带 -Confirm 重新运行以创建归档；添加 -DeleteBackup 可在校验通过后删除原始备份。" "SCANMODE: no changes made. Re-run with -Confirm to create the archive; add -DeleteBackup to delete the original after verification.")
    Emit-Progress 'done' 0 $totalFiles 0 0 ''
    exit 0
}

Log (T "========== 压缩 ==========" "========== Compress ==========")
if (-not $use7z) {
    $large = @($allFiles | Where-Object { $_.Length -gt 2GB })
    if ($large.Count -gt 0) {
        Log (T "警告：$($large.Count) 个文件超过 2 GB；.NET ZipFile 后端处理超大条目可能失败。建议配合 7-Zip 使用 .7z 归档。" "WARNING: $($large.Count) file(s) exceed 2 GB; the .NET ZipFile backend may fail on very large entries. Prefer a .7z archive with 7-Zip.")
    }
}
Emit-Progress 'preflight' 0 $totalFiles 0 0 ''
Emit-Progress 'compress' 0 $totalFiles 0 0 $srcLeaf

if ($use7z) {
    Log (T "正在运行 7-Zip：$sevenZip a -t7z -mx3 -y <archive> <source>" "Running 7-Zip: $sevenZip a -t7z -mx3 -y <archive> <source>")
    $res = Invoke-7Zip -exe $sevenZip -argList @('a', '-t7z', '-mx3', '-y', '-bso0', $ArchiveFull, $Src)
    if ($res.ExitCode -ne 0) {
        Log (T "7-Zip 输出：$($res.Output.Trim())" "7-Zip output: $($res.Output.Trim())")
        Fail (T "7-Zip 压缩失败（退出码 $($res.ExitCode)）。源目录未受影响。" "7-Zip compression failed (exit code $($res.ExitCode)). Source directory is untouched.")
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
    Fail (T "未生成归档文件：$ArchiveFull" "Archive file was not created: $ArchiveFull")
}
$archiveSize = (Get-Item -LiteralPath $ArchiveFull).Length
Log ((T "已创建归档：{0}（{1:N2} GB）" "Archive created: {0} ({1:N2} GB)") -f $ArchiveFull, ($archiveSize / 1GB))

Log (T "========== 完整性校验 ==========" "========== Integrity verification ==========")
Emit-Progress 'verify' $totalFiles $totalFiles 0 0 $archiveLeaf

if ($use7z) {
    $res = Invoke-7Zip -exe $sevenZip -argList @('t', '-y', $ArchiveFull)
    if ($res.ExitCode -ne 0) {
        Fail (T "完整性校验 '7z t' 失败（退出码 $($res.ExitCode)）。原始备份未被删除。输出：$($res.Output.Trim())" "Integrity check '7z t' failed (exit code $($res.ExitCode)). Original backup is NOT deleted. Output: $($res.Output.Trim())")
    }
    Log (T "完整性校验通过（7z t 通过）。" "Integrity check OK (7z t passed).")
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
            Fail (T "完整性校验失败：归档包含 $($zip.Entries.Count) 个条目，预期 $expectedCount 个。原始备份未被删除。" "Integrity check failed: archive has $($zip.Entries.Count) entries, expected $expectedCount. Original backup is NOT deleted.")
        }
        $seen = 0
        $checkedBytes = 0L
        foreach ($entry in $zip.Entries) {
            if ($entry.FullName.EndsWith('/')) {
                if (-not $expectedDirs.ContainsKey($entry.FullName)) {
                    Fail (T "完整性校验失败：出现意外的目录条目 '$($entry.FullName)'。原始备份未被删除。" "Integrity check failed: unexpected directory entry '$($entry.FullName)'. Original backup is NOT deleted.")
                }
            } else {
                if (-not $expectedFiles.ContainsKey($entry.FullName)) {
                    Fail (T "完整性校验失败：出现意外的文件条目 '$($entry.FullName)'。原始备份未被删除。" "Integrity check failed: unexpected file entry '$($entry.FullName)'. Original backup is NOT deleted.")
                }
                if ($entry.Length -ne $expectedFiles[$entry.FullName]) {
                    Fail (T "完整性校验失败：'$($entry.FullName)' 长度不匹配（$($entry.Length) 与 $($expectedFiles[$entry.FullName])）。原始备份未被删除。" "Integrity check failed: length mismatch for '$($entry.FullName)' ($($entry.Length) vs $($expectedFiles[$entry.FullName])). Original backup is NOT deleted.")
                }
                $stream = $entry.Open()
                try { $stream.CopyTo([System.IO.Stream]::Null) } finally { $stream.Dispose() }
                $checkedBytes += $entry.Length
            }
            $seen++
        }
        if ($seen -ne $expectedCount -or $checkedBytes -ne $srcBytes) {
            Fail (T "完整性校验失败：已校验 $seen/$expectedCount 个条目、$checkedBytes/$srcBytes 字节。原始备份未被删除。" "Integrity check failed: verified $seen/$expectedCount entries and $checkedBytes/$srcBytes bytes. Original backup is NOT deleted.")
        }
    } finally {
        $zip.Dispose()
    }
    Log (T "完整性校验通过（$expectedCount 个条目，$srcBytes 字节已读取并匹配）。" "Integrity check OK ($expectedCount entries, $srcBytes bytes read and matched).")
}

if (-not $DeleteBackup) {
    Log (T "原始备份未受影响（未指定 -DeleteBackup）。" "Original backup left untouched (-DeleteBackup not specified).")
    Log (T "========== 完成 ==========" "========== DONE ==========")
    Emit-Progress 'done' $totalFiles $totalFiles 0 0 ''
    exit 0
}

Log (T "========== 删除安全护栏 ==========" "========== Deletion guardrails ==========")
Assert-WorkBuddyStopped 'delete'

$srcCheck = Get-Item -LiteralPath $Src -Force -ErrorAction Stop
Assert-ReparseFree $srcCheck (T "源目录" "Source")

$envWB = [Environment]::GetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', 'User')
$envCB = [Environment]::GetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', 'User')
if (-not [string]::IsNullOrWhiteSpace($envWB) -and -not [string]::IsNullOrWhiteSpace($envCB) -and $envWB -ne $envCB) {
    Fail (T "WORKBUDDY_CONFIG_DIR 与 CODEBUDDY_CONFIG_DIR 指向不同目录。拒绝删除原始备份。" "WORKBUDDY_CONFIG_DIR and CODEBUDDY_CONFIG_DIR point to different directories. Refusing to delete the original backup.")
}
$activeEnv = if (-not [string]::IsNullOrWhiteSpace($envWB)) { $envWB } else { $envCB }
if ([string]::IsNullOrWhiteSpace($activeEnv)) {
    Fail (T "WORKBUDDY_CONFIG_DIR 与 CODEBUDDY_CONFIG_DIR 均未设置；无法确认活动迁移目标。拒绝删除原始备份。" "Neither WORKBUDDY_CONFIG_DIR nor CODEBUDDY_CONFIG_DIR is set; cannot confirm an active migration target. Refusing to delete the original backup.")
}
$activeFull = Normalize-Path $activeEnv
if (-not (Test-Path -LiteralPath $activeFull -PathType Container)) {
    Fail (T "活动目标不存在：$activeFull。拒绝删除原始备份。" "Active target does not exist: $activeFull. Refusing to delete the original backup.")
}
$activeItem = Get-Item -LiteralPath $activeFull -Force
Assert-ReparseFree $activeItem (T "活动目标目录" "Active target")
if (Test-PathInside -child $activeFull -parent $Src) {
    Fail (T "活动目标 '$activeFull' 位于源目录 '$Src' 内。拒绝删除原始备份。" "Active target '$activeFull' is inside the source '$Src'. Refusing to delete the original backup.")
}
$critical = @('settings.json', 'workbuddy.db', 'auth', 'skills', 'plugins',
              'memory', 'sessions', 'projects', 'cache', 'binaries', 'user-state.json')
$missing = @()
foreach ($name in $critical) {
    if (-not (Test-Path -LiteralPath (Join-Path $activeFull $name))) { $missing += $name }
}
if ($missing.Count -gt 0) {
    Fail (T "活动目标缺少关键项：$($missing -join ', ')。拒绝删除原始备份。" "Active target is missing critical items: $($missing -join ', '). Refusing to delete the original backup.")
}
Log (T "活动目标健康（$($critical.Count) 个关键项齐全）：$activeFull" "Active target healthy ($($critical.Count) critical items present): $activeFull")

Write-Host ''
Write-Host (T "已校验的归档：$ArchiveFull" "Verified archive: $ArchiveFull") -ForegroundColor Green
if ($Permanent) {
    Write-Host (T "警告：永久删除——此操作无法撤销。" "WARNING: PERMANENT DELETE - THIS CANNOT BE UNDONE.") -ForegroundColor Red
    Write-Host (T "原始备份将被永久删除：$Src" "Original backup will be permanently deleted: $Src") -ForegroundColor Red
} else {
    Write-Host (T "警告：原始备份将移至回收站（可恢复）。" "WARNING: Original backup will be moved to the Recycle Bin (recoverable).") -ForegroundColor Yellow
    Write-Host (T "原始备份：$Src" "Original backup: $Src") -ForegroundColor Yellow
}
$answer = Read-Host (T "输入 YES（大写）以删除原始备份" "Type YES (uppercase) to delete the original backup")
if ($answer -ne 'YES') {
    Log (T "已取消，原始备份未被删除。" "Cancelled. Original backup was not deleted.")
    Emit-Progress 'done' $totalFiles $totalFiles 0 0 ''
    exit 0
}

Log (T "========== 删除原始备份 ==========" "========== Delete original backup ==========")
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
        Log (T "警告：$skipped 个文件无法删除（被锁定）。请重启后重新运行以清除残余。" "WARNING: $skipped file(s) could not be deleted (locked). Reboot and re-run to remove leftovers.")
        Write-Host (T "警告：部分文件仍被锁定。请重启 Windows 后再次运行清理。" "WARNING: Some files remained locked. Reboot Windows and run cleanup again.") -ForegroundColor Yellow
    } else {
        Log ((T "已永久删除：{0}（释放 {1:N2} GB）。" "Permanently deleted: {0} ({1:N2} GB reclaimed).") -f $Src, ($freed / 1GB))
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
        Log (T "已移至回收站：$Src（清空回收站以完全释放空间）。" "Moved to Recycle Bin: $Src (empty the Recycle Bin to fully reclaim space).")
    } catch {
        $hr = '0x{0:X8}' -f $_.Exception.HResult
        Fail (T "无法将 '$Src' 移至回收站（HResult $hr，$($_.Exception.GetType().Name)）。常见原因：文件仍被锁定或回收站配额不足。已校验的归档仍完整保存在 $ArchiveFull。原始消息：$($_.Exception.Message)" "Failed to move '$Src' to the Recycle Bin (HResult $hr, $($_.Exception.GetType().Name)). Common causes: a file is still locked or the Recycle Bin quota is insufficient. The verified archive remains intact at $ArchiveFull. Original message: $($_.Exception.Message)")
    }
    Emit-Progress 'done' $totalFiles $totalFiles 0 0 ''
}

Log (T "========== 完成 ==========" "========== DONE ==========")
Write-Host (T "归档成功完成。" "Archive finished successfully.") -ForegroundColor Green
Write-Host (T "归档   ：$ArchiveFull" "Archive : $ArchiveFull")
Write-Host (T "日志   ：$LogFile" "Log     : $LogFile")
