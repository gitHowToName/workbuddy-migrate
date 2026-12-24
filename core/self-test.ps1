<#
.SYNOPSIS
    Sandboxed self-test for the WorkBuddy migration engine behaviour.

.DESCRIPTION
    Creates an isolated sandbox at %TEMP%\wb-migrate-selftest-<timestamp> and
    never reads or modifies the real WorkBuddy data directory or real user
    environment variables. Runs 10 groups of assertions (>= 60 total):
      1. Path normalization (drive roots, trailing slashes, relative paths)
      2. Junction create / read / write-through / non-recursive removal
      3. Non-recursive delete protection (real dirs and dangling junctions)
      4. Strict per-file verification (content, compensating sizes, missing, extra)
      5. Source read failure blocking (enumeration errors)
      6. robocopy /XJ and /XO behaviour + idempotency
      7. Long nested paths (> 200 chars) copied successfully
      8. Write probe and environment priority simulation (sandbox-only)
      9. Locked file deletion tolerance
     10. PROGRESS|... line formatting and parsing (pipe escaping)

    Junctions are ALWAYS removed with [System.IO.Directory]::Delete($path, $false).
    The sandbox is cleaned up before exit. Log defaults to
    %TEMP%\workbuddy-migrate-selftest.log. Exits 1 if any assertion fails.

.PARAMETER LogPath
    Path of the self-test log file.

.NOTES
    Version: 1.0
#>

param(
    [string]$LogPath = ''
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8
$Utf8NoBom = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

$LogFile = if ([string]::IsNullOrWhiteSpace($LogPath)) {
    Join-Path $env:TEMP 'workbuddy-migrate-selftest.log'
} else {
    $LogPath
}
$script:LogReady = $false
$script:Total = 0
$script:Passed = 0
$script:Failed = 0
$script:GroupTotal = 0
$script:GroupPassed = 0
$script:GroupFailed = 0

function Log([string]$msg) {
    $line = "[self-test] $msg"
    Write-Host $line
    if ($script:LogReady) { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 }
}

function Fail([string]$msg) {
    $line = "[self-test][ERROR] $msg"
    Write-Host $line -ForegroundColor Red
    if ($script:LogReady) { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 }
    exit 1
}

function Assert([bool]$condition, [string]$desc) {
    $script:Total++
    $script:GroupTotal++
    if ($condition) {
        $script:Passed++
        $script:GroupPassed++
        Write-Host ("  [PASS] {0}" -f $desc)
        if ($script:LogReady) {
            Add-Content -LiteralPath $LogFile -Value ("[self-test]   [PASS] {0}" -f $desc) -Encoding UTF8
        }
    } else {
        $script:Failed++
        $script:GroupFailed++
        Write-Host ("  [FAIL] {0}" -f $desc) -ForegroundColor Red
        if ($script:LogReady) {
            Add-Content -LiteralPath $LogFile -Value ("[self-test]   [FAIL] {0}" -f $desc) -Encoding UTF8
        }
    }
}

function Start-Group([string]$name) {
    $script:GroupTotal = 0
    $script:GroupPassed = 0
    $script:GroupFailed = 0
    Log "========== $name =========="
}

function End-Group([string]$name) {
    $status = if ($script:GroupFailed -eq 0) { '[PASS]' } else { '[FAIL]' }
    $msg = ("{0} Group {1}: {2}/{3} assertions passed" -f $status, $name, $script:GroupPassed, $script:GroupTotal)
    if ($script:GroupFailed -eq 0) { Write-Host $msg -ForegroundColor Green }
    else { Write-Host $msg -ForegroundColor Red }
    if ($script:LogReady) { Add-Content -LiteralPath $LogFile -Value ("[self-test] {0}" -f $msg) -Encoding UTF8 }
}

# ---------- Helpers under test (mirroring the migration engine contract) ----------

function Normalize-DirPath([string]$p) {
    if ([string]::IsNullOrWhiteSpace($p)) { return '' }
    $p = $p.Trim()
    # Never degrade a drive root "X:\" (or bare "X:") to "X:"
    if ($p -match '^[A-Za-z]:$') { return ($p + '\') }
    if (-not [System.IO.Path]::IsPathRooted($p)) {
        $p = [System.IO.Path]::GetFullPath($p)
    }
    if ($p -match '^[A-Za-z]:\\+$') { return $p.Substring(0, 3) }
    return $p.TrimEnd('\', '/')
}

if (-not ('Win32WB.SelfTest' -as [type])) {
    Add-Type -Namespace Win32WB -Name SelfTest -MemberDefinition @'
[DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
public static extern uint GetFileAttributesW(string lpFileName);
[DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
public static extern IntPtr CreateFile(string lpFileName, uint dwDesiredAccess, uint dwShareMode, IntPtr lpSecurityAttributes, uint dwCreationDisposition, uint dwFlagsAndAttributes, IntPtr hTemplateFile);
[DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
public static extern uint GetFinalPathNameByHandle(IntPtr hFile, System.Text.StringBuilder lpszFilePath, uint cchFilePath, uint dwFlags);
[DllImport("kernel32.dll", SetLastError=true)]
public static extern bool CloseHandle(IntPtr hObject);
'@
}

function Test-IsReparsePoint([string]$path) {
    if ([string]::IsNullOrWhiteSpace($path)) { return $false }
    $attrs = [Win32WB.SelfTest]::GetFileAttributesW($path)
    return ($attrs -ne [uint32]::MaxValue -and (($attrs -band 0x400) -ne 0))
}

function Get-FinalPath([string]$path) {
    if ([string]::IsNullOrWhiteSpace($path)) { return '' }
    $h = [Win32WB.SelfTest]::CreateFile($path, 0, 0x7, [IntPtr]::Zero, 3, 0x20000000, [IntPtr]::Zero)
    if ($h -eq [IntPtr]::Zero -or $h.ToInt64() -eq -1) { return '' }
    try {
        $sb = New-Object System.Text.StringBuilder 1024
        $len = [Win32WB.SelfTest]::GetFinalPathNameByHandle($h, $sb, [uint32]$sb.Capacity, 0)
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
        [void][Win32WB.SelfTest]::CloseHandle($h)
    }
}

function Get-LinkTarget([string]$path) {
    try {
        $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if ($item.Target) { return (@($item.Target) -join ', ') }
    } catch {}
    return ''
}

function New-SafeJunction([string]$link, [string]$target) {
    New-Item -ItemType Junction -Path $link -Target $target -ErrorAction Stop | Out-Null
}

function Remove-JunctionNonRecursive([string]$path) {
    if (-not (Test-IsReparsePoint $path)) { throw "Not a reparse point: $path" }
    [System.IO.Directory]::Delete($path, $false)
}

function Write-TestFile([string]$path, [string]$content) {
    $dir = Split-Path -Parent $path
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($path, $content, $Utf8NoBom)
}

function Remove-SandboxTree([string]$root) {
    if ([string]::IsNullOrWhiteSpace($root) -or -not (Test-Path -LiteralPath $root)) { return }
    # 1) Reparse points first, non-recursively, so their targets are never followed
    $links = @(Get-ChildItem -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue |
               Where-Object { Test-IsReparsePoint $_.FullName } |
               Sort-Object { $_.FullName.Length } -Descending)
    foreach ($link in $links) {
        try {
            if (($link.Attributes -band [System.IO.FileAttributes]::Directory) -ne 0) {
                [System.IO.Directory]::Delete($link.FullName, $false)
            } else {
                [System.IO.File]::Delete($link.FullName)
            }
        } catch {}
    }
    # 2) Files
    $files = @(Get-ChildItem -LiteralPath $root -Recurse -Force -File -ErrorAction SilentlyContinue)
    foreach ($f in $files) {
        try {
            if ($f.IsReadOnly) { $f.IsReadOnly = $false }
            [System.IO.File]::Delete($f.FullName)
        } catch {}
    }
    # 3) Empty directories, deepest first
    $dirs = @(Get-ChildItem -LiteralPath $root -Recurse -Force -Directory -ErrorAction SilentlyContinue |
              Sort-Object { $_.FullName.Length } -Descending)
    foreach ($d in $dirs) {
        try { [System.IO.Directory]::Delete($d.FullName, $false) } catch {}
    }
    try { [System.IO.Directory]::Delete($root, $false) } catch {}
}

function Get-RelativeMap([string]$root, [string]$kind, $errorList) {
    $map = @{}
    try {
        $items = @(Get-ChildItem -LiteralPath $root -Recurse -Force -ErrorAction Stop | Where-Object {
            if (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { $false }
            elseif ($kind -eq 'File') { $_.PSIsContainer -eq $false }
            else { $_.PSIsContainer -eq $true }
        })
    } catch {
        $errorList.Add("Enumeration failed for '$root': $($_.Exception.Message)")
        return @{ Map = $map; EnumFailed = $true }
    }
    foreach ($item in $items) {
        $rel = $item.FullName.Substring($root.Length).TrimStart('\')
        if ($kind -eq 'File') {
            $hash = ''
            try {
                $hash = (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256 -ErrorAction Stop).Hash
            } catch {
                $errorList.Add("Hash failed for '$rel': $($_.Exception.Message)")
                return @{ Map = $map; EnumFailed = $true }
            }
            $map[$rel] = [pscustomobject]@{ Length = [long]$item.Length; Hash = $hash }
        } else {
            $map[$rel] = $true
        }
    }
    return @{ Map = $map; EnumFailed = $false }
}

function Compare-TreeStrict([string]$source, [string]$dest) {
    $errList = New-Object 'System.Collections.Generic.List[string]'
    $sRes = Get-RelativeMap $source 'File' $errList
    $dRes = Get-RelativeMap $dest 'File' $errList
    if ($sRes.EnumFailed -or $dRes.EnumFailed) {
        return [pscustomobject]@{ Ok = $false; EnumError = $true; Errors = $errList.ToArray() }
    }
    $sFiles = $sRes.Map
    $dFiles = $dRes.Map
    foreach ($k in $sFiles.Keys) {
        if (-not $dFiles.ContainsKey($k)) {
            $errList.Add("Missing file in dest: $k")
            continue
        }
        if ($sFiles[$k].Length -ne $dFiles[$k].Length) {
            $errList.Add("Size mismatch: $k")
        } elseif ($sFiles[$k].Hash -ne $dFiles[$k].Hash) {
            $errList.Add("Content mismatch: $k")
        }
    }
    foreach ($k in $dFiles.Keys) {
        if (-not $sFiles.ContainsKey($k)) { $errList.Add("Extra file in dest: $k") }
    }
    $sDirs = Get-RelativeMap $source 'Dir' $errList
    $dDirs = Get-RelativeMap $dest 'Dir' $errList
    if ($sDirs.EnumFailed -or $dDirs.EnumFailed) {
        return [pscustomobject]@{ Ok = $false; EnumError = $true; Errors = $errList.ToArray() }
    }
    foreach ($k in $sDirs.Keys) {
        if (-not $dDirs.ContainsKey($k)) { $errList.Add("Missing dir in dest: $k") }
    }
    foreach ($k in $dDirs.Keys) {
        if (-not $sDirs.ContainsKey($k)) { $errList.Add("Extra dir in dest: $k") }
    }
    return [pscustomobject]@{ Ok = ($errList.Count -eq 0); EnumError = $false; Errors = $errList.ToArray() }
}

function Test-SourceReadable([string]$root) {
    if ([string]::IsNullOrWhiteSpace($root)) { return $false }
    $ev = @()
    try {
        $null = @(Get-ChildItem -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue -ErrorVariable ev)
        if ($ev -and @($ev).Count -gt 0) { return $false }
        $null = @(Get-ChildItem -LiteralPath $root -Force -ErrorAction Stop)
        return $true
    } catch {
        return $false
    }
}

function Test-NoEnumErrors($collection) {
    if ($null -eq $collection) { return $true }
    return (@($collection).Count -eq 0)
}

function Invoke-WriteProbe([string]$dir) {
    $probe = Join-Path $dir ('.verify-probe-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff') + '.txt')
    $result = [pscustomobject]@{ Ok = $false; ProbePath = $probe; Created = $false; Cleaned = $false }
    try {
        Set-Content -LiteralPath $probe -Value 'ok' -Encoding ASCII -ErrorAction Stop
        if (Test-Path -LiteralPath $probe) {
            $result.Created = $true
            [System.IO.File]::Delete($probe)
            $result.Cleaned = -not (Test-Path -LiteralPath $probe)
            $result.Ok = $result.Cleaned
        }
    } catch {}
    return $result
}

function Resolve-ConfigTarget([string]$wb, [string]$cb) {
    if (-not [string]::IsNullOrWhiteSpace($wb)) { return $wb.Trim() }
    if (-not [string]::IsNullOrWhiteSpace($cb)) { return $cb.Trim() }
    return ''
}

function Remove-TreeTolerant([string]$root, [string[]]$simulateLocked = @()) {
    $deleted = 0
    $freed = [long]0
    $skipped = New-Object 'System.Collections.Generic.List[string]'
    $allFiles = @(Get-ChildItem -LiteralPath $root -Recurse -Force -File -ErrorAction SilentlyContinue)
    foreach ($f in $allFiles) {
        if ($simulateLocked -contains $f.Name) {
            $skipped.Add($f.FullName)
            continue
        }
        $done = $false
        for ($attempt = 0; $attempt -lt 2; $attempt++) {
            try {
                $len = [long]$f.Length
                if ($f.IsReadOnly) { $f.IsReadOnly = $false }
                [System.IO.File]::Delete($f.FullName)
                $deleted++
                $freed += $len
                $done = $true
                break
            } catch {
                if ($attempt -eq 0) { Start-Sleep -Milliseconds 20 }
            }
        }
        if (-not $done) { $skipped.Add($f.FullName) }
    }
    return [pscustomobject]@{
        Total   = $allFiles.Count
        Deleted = $deleted
        Skipped = $skipped.ToArray()
        Freed   = $freed
    }
}

function Format-ProgressLine([string]$Phase, [long]$Deleted, [long]$Total, [long]$Freed, [long]$Skipped, [string]$Name = '') {
    $safeName = ($Name -replace '[|]', '_')
    return ("PROGRESS|phase={0}|deleted={1}|total={2}|freed={3}|skipped={4}|name={5}" -f $Phase, $Deleted, $Total, $Freed, $Skipped, $safeName)
}

function Parse-ProgressLine([string]$line) {
    if ([string]::IsNullOrWhiteSpace($line)) { return $null }
    $parts = $line -split '\|'
    if ($parts.Count -ne 7 -or $parts[0] -ne 'PROGRESS') { return $null }
    $result = @{}
    foreach ($part in $parts[1..6]) {
        $idx = $part.IndexOf('=')
        if ($idx -lt 1) { return $null }
        $key = $part.Substring(0, $idx)
        $val = $part.Substring($idx + 1)
        if ($result.ContainsKey($key)) { return $null }
        $result[$key] = $val
    }
    foreach ($key in @('phase', 'deleted', 'total', 'freed', 'skipped', 'name')) {
        if (-not $result.ContainsKey($key)) { return $null }
    }
    $dummy = [long]0
    foreach ($key in @('deleted', 'total', 'freed', 'skipped')) {
        if (-not [long]::TryParse($result[$key], [ref]$dummy)) { return $null }
    }
    return $result
}

# ---------- Log setup ----------

try {
    $logDir = Split-Path -Parent $LogFile
    if (-not [string]::IsNullOrWhiteSpace($logDir) -and -not (Test-Path -LiteralPath $logDir)) {
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    }
    Set-Content -LiteralPath $LogFile -Value "=== WorkBuddy migration self-test started $(Get-Date) ===" -Encoding UTF8
    $script:LogReady = $true
} catch {
    Write-Host "[self-test][ERROR] Cannot write log file: $LogFile" -ForegroundColor Red
    exit 1
}

$Sandbox = ''
try {
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
    $Sandbox = Join-Path $env:TEMP ('wb-migrate-selftest-' + $stamp)
    if (Test-Path -LiteralPath $Sandbox) {
        $Sandbox = $Sandbox + '-' + (Get-Random -Minimum 100 -Maximum 999)
    }
    New-Item -ItemType Directory -Path $Sandbox -Force -ErrorAction Stop | Out-Null
    Log "Sandbox: $Sandbox (real WorkBuddy data directories are never accessed)"

    # ---------- 1. Path normalization ----------
    Start-Group '1. Path normalization'
    Assert ((Normalize-DirPath 'X:\') -eq 'X:\') 'drive root X:\ preserved'
    Assert ((Normalize-DirPath 'X:\\\\') -eq 'X:\') 'drive root with extra separators preserved'
    Assert ((Normalize-DirPath 'X:') -eq 'X:\') 'bare drive X: normalized to X:\'
    Assert ((Normalize-DirPath "$Sandbox\sub\") -eq "$Sandbox\sub") 'trailing backslash removed'
    Assert ((Normalize-DirPath "$Sandbox\sub\\\") -eq "$Sandbox\sub") 'multiple trailing backslashes removed'
    Assert ((Normalize-DirPath "$Sandbox\a\..\b") -eq "$Sandbox\b") 'dot-dot segments collapsed'
    Assert ($Sandbox.StartsWith(((Normalize-DirPath $env:TEMP) + '\'), [StringComparison]::OrdinalIgnoreCase)) 'sandbox lives under system temp'
    Push-Location -LiteralPath $Sandbox
    try {
        Assert ((Normalize-DirPath 'rel\child') -eq (Join-Path $Sandbox 'rel\child')) 'relative path converted to absolute'
        Assert ((Normalize-DirPath '.') -eq (Normalize-DirPath $Sandbox)) 'relative dot converted to absolute'
    } finally {
        Pop-Location
    }
    Assert ((Normalize-DirPath '   ') -eq '') 'blank path returns empty string'
    End-Group '1. Path normalization'

    # ---------- 2. Junction create / read / write-through / remove ----------
    Start-Group '2. Junction create / read / write-through / remove'
    $g2 = Join-Path $Sandbox 'g2'
    $targetDir = Join-Path $g2 'target'
    $linkDir = Join-Path $g2 'link'
    New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
    New-SafeJunction $linkDir $targetDir
    Assert (Test-Path -LiteralPath $linkDir) 'junction visible at link path'
    Assert ((Test-IsReparsePoint $linkDir) -eq $true) 'junction carries reparse-point attribute'
    $li = Get-Item -LiteralPath $linkDir -Force
    Assert ($li.LinkType -eq 'Junction') 'LinkType is Junction'
    Assert ((Get-LinkTarget $linkDir) -eq $targetDir) 'Get-Item .Target resolves to target directory'
    Assert ((Normalize-DirPath (Get-FinalPath $linkDir)) -eq (Normalize-DirPath $targetDir)) 'GetFinalPathNameByHandle resolves to target'
    Write-TestFile (Join-Path $linkDir 'through.txt') 'written-via-link'
    Assert ([System.IO.File]::ReadAllText((Join-Path $targetDir 'through.txt')) -eq 'written-via-link') 'write through junction lands in target'
    Write-TestFile (Join-Path $targetDir 'reverse.txt') 'written-via-target'
    Assert ([System.IO.File]::ReadAllText((Join-Path $linkDir 'reverse.txt')) -eq 'written-via-target') 'target file readable through junction'
    Remove-JunctionNonRecursive $linkDir
    Assert (-not (Test-IsReparsePoint $linkDir) -and -not (Test-Path -LiteralPath $linkDir)) 'junction removed non-recursively'
    Assert ([System.IO.File]::ReadAllText((Join-Path $targetDir 'through.txt')) -eq 'written-via-link') 'target file survives junction removal'
    Assert (Test-Path -LiteralPath (Join-Path $targetDir 'reverse.txt')) 'second target file also survives'
    End-Group '2. Junction create / read / write-through / remove'

    # ---------- 3. Non-recursive delete protection ----------
    Start-Group '3. Non-recursive delete protection'
    $g3 = Join-Path $Sandbox 'g3'
    $realDir = Join-Path $g3 'real'
    $childDir = Join-Path $realDir 'child'
    $inner = Join-Path $childDir 'inner.txt'
    New-Item -ItemType Directory -Path $childDir -Force | Out-Null
    Write-TestFile $inner 'keep-me'
    $blocked = $false
    try { [System.IO.Directory]::Delete($childDir, $false) } catch { $blocked = $true }
    Assert $blocked 'Directory.Delete(false) refuses a non-empty real directory'
    Assert (Test-Path -LiteralPath $childDir) 'child directory still exists'
    Assert ([System.IO.File]::ReadAllText($inner) -eq 'keep-me') 'inner file content untouched'
    $dangleTarget = Join-Path $g3 'dangle-target'
    $dangleLink = Join-Path $g3 'dangle-link'
    $sibling = Join-Path $g3 'sibling.txt'
    New-Item -ItemType Directory -Path $dangleTarget -Force | Out-Null
    Write-TestFile $sibling 'sibling-ok'
    New-SafeJunction $dangleLink $dangleTarget
    [System.IO.Directory]::Delete($dangleTarget, $false)
    Assert ((Test-IsReparsePoint $dangleLink) -eq $true) 'dangling junction still carries reparse attribute'
    Assert ((Get-FinalPath $dangleLink) -eq '') 'dangling junction cannot be followed to a final path'
    Remove-JunctionNonRecursive $dangleLink
    Assert (-not (Test-IsReparsePoint $dangleLink)) 'dangling junction removed by Directory.Delete(false)'
    Assert ([System.IO.File]::ReadAllText($sibling) -eq 'sibling-ok') 'sibling file unaffected'
    $rejected = $false
    try { Remove-JunctionNonRecursive $childDir } catch { $rejected = $true }
    Assert $rejected 'Remove-JunctionNonRecursive refuses a real directory'
    End-Group '3. Non-recursive delete protection'

    # ---------- 4. Strict per-file verification ----------
    Start-Group '4. Strict per-file verification'
    $g4 = Join-Path $Sandbox 'g4'
    $a = Join-Path $g4 'A'
    $b = Join-Path $g4 'B'
    New-Item -ItemType Directory -Path (Join-Path $a 'sub') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $b 'sub') -Force | Out-Null
    Write-TestFile (Join-Path $a 'a.txt') 'AAAA'
    Write-TestFile (Join-Path $a 'sub\b.txt') 'BBBB'
    Write-TestFile (Join-Path $b 'a.txt') 'AAAA'
    Write-TestFile (Join-Path $b 'sub\b.txt') 'BBBB'
    $r = Compare-TreeStrict $a $b
    Assert ($r.Ok -eq $true) 'identical trees pass strict verification'
    Assert (@($r.Errors).Count -eq 0) 'identical trees produce zero errors'
    $ca = Join-Path $g4 'CA'
    $cb = Join-Path $g4 'CB'
    New-Item -ItemType Directory -Path $ca -Force | Out-Null
    New-Item -ItemType Directory -Path $cb -Force | Out-Null
    Write-TestFile (Join-Path $ca 'one.txt') ('X' * 100)
    Write-TestFile (Join-Path $ca 'two.txt') ('Y' * 10)
    Write-TestFile (Join-Path $cb 'one.txt') ('X' * 10)
    Write-TestFile (Join-Path $cb 'two.txt') ('Y' * 100)
    $sumA = (Get-ChildItem -LiteralPath $ca -Recurse -File | Measure-Object -Property Length -Sum).Sum
    $sumB = (Get-ChildItem -LiteralPath $cb -Recurse -File | Measure-Object -Property Length -Sum).Sum
    Assert ($sumA -eq $sumB) 'compensating fixture has identical total bytes'
    Assert ((Get-ChildItem -LiteralPath $ca -Recurse -File).Count -eq (Get-ChildItem -LiteralPath $cb -Recurse -File).Count) 'compensating fixture has identical file count'
    $r = Compare-TreeStrict $ca $cb
    Assert ($r.Ok -eq $false) 'compensating size mismatch is detected'
    Assert (@($r.Errors | Where-Object { $_ -match 'Size mismatch' }).Count -ge 2) 'both mismatched files reported'
    $c = Join-Path $g4 'C'
    New-Item -ItemType Directory -Path (Join-Path $c 'sub') -Force | Out-Null
    Write-TestFile (Join-Path $c 'a.txt') 'AAAA'
    $r = Compare-TreeStrict $a $c
    Assert ($r.Ok -eq $false) 'missing file is detected'
    Assert (@($r.Errors | Where-Object { $_ -match 'Missing file' }).Count -eq 1) 'missing file named in errors'
    $d = Join-Path $g4 'D'
    New-Item -ItemType Directory -Path (Join-Path $d 'extra-dir') -Force | Out-Null
    Write-TestFile (Join-Path $d 'a.txt') 'AAAA'
    Write-TestFile (Join-Path $d 'sub\b.txt') 'BBBB'
    $r = Compare-TreeStrict $a $d
    Assert ($r.Ok -eq $false) 'extra directory is detected'
    Assert (@($r.Errors | Where-Object { $_ -match 'Extra dir' }).Count -eq 1) 'extra directory named in errors'
    $e1 = Join-Path $g4 'E1'
    $e2 = Join-Path $g4 'E2'
    New-Item -ItemType Directory -Path $e1 -Force | Out-Null
    New-Item -ItemType Directory -Path $e2 -Force | Out-Null
    Write-TestFile (Join-Path $e1 'same.txt') 'abcd'
    Write-TestFile (Join-Path $e2 'same.txt') 'wxyz'
    $r = Compare-TreeStrict $e1 $e2
    Assert ($r.Ok -eq $false -and @($r.Errors | Where-Object { $_ -match 'Content mismatch' }).Count -eq 1) 'same-size different content caught by hash'
    End-Group '4. Strict per-file verification'

    # ---------- 5. Source read failure blocking ----------
    Start-Group '5. Source read failure blocking'
    $g5 = Join-Path $Sandbox 'g5'
    $missingSrc = Join-Path $g5 'does-not-exist'
    Write-TestFile (Join-Path $g5 'ok.txt') 'ok'
    Assert ((Test-SourceReadable $missingSrc) -eq $false) 'nonexistent source is not readable'
    Assert ((Test-SourceReadable $g5) -eq $true) 'existing source is readable'
    $r = Compare-TreeStrict $missingSrc $g5
    Assert ($r.Ok -eq $false -and $r.EnumError -eq $true) 'strict compare blocks on source enumeration error'
    $errs = New-Object 'System.Collections.Generic.List[string]'
    Assert ((Test-NoEnumErrors $errs) -eq $true) 'empty error collection passes'
    $errs.Add('simulated access denied on source')
    Assert ((Test-NoEnumErrors $errs) -eq $false) 'non-empty error collection blocks'
    $dTarget = Join-Path $g5 'd-target'
    $dLink = Join-Path $g5 'd-link'
    New-Item -ItemType Directory -Path $dTarget -Force | Out-Null
    New-SafeJunction $dLink $dTarget
    [System.IO.Directory]::Delete($dTarget, $false)
    Assert ((Test-SourceReadable $dLink) -eq $false) 'dangling junction source is rejected'
    $r = Compare-TreeStrict $dLink $g5
    Assert ($r.Ok -eq $false -and $r.EnumError -eq $true) 'strict compare blocks on dangling source'
    End-Group '5. Source read failure blocking'

    # ---------- 6. robocopy /XJ /XO behaviour ----------
    Start-Group '6. robocopy /XJ /XO behaviour'
    $g6 = Join-Path $Sandbox 'g6'
    $rcSrc = Join-Path $g6 'src'
    $rcDst = Join-Path $g6 'dst'
    $ext = Join-Path $g6 'external'
    New-Item -ItemType Directory -Path $rcSrc -Force | Out-Null
    New-Item -ItemType Directory -Path $ext -Force | Out-Null
    Write-TestFile (Join-Path $rcSrc 'keep.txt') 'v1'
    Write-TestFile (Join-Path $rcSrc 'sub\nested.txt') 'nested'
    Write-TestFile (Join-Path $ext 'secret.txt') 'external-data'
    New-SafeJunction (Join-Path $rcSrc 'linked') $ext
    & robocopy $rcSrc $rcDst /E /COPY:DAT /DCOPY:DAT /XJ /R:1 /W:1 /NFL /NDL /NP | Out-Null
    $rc = $LASTEXITCODE
    Assert ($rc -lt 8) "robocopy initial copy succeeded (code $rc)"
    Assert ([System.IO.File]::ReadAllText((Join-Path $rcDst 'keep.txt')) -eq 'v1') 'source file copied'
    Assert ([System.IO.File]::ReadAllText((Join-Path $rcDst 'sub\nested.txt')) -eq 'nested') 'nested file copied'
    Assert (-not (Test-Path -LiteralPath (Join-Path $rcDst 'linked\secret.txt'))) '/XJ excluded junction content'
    Assert (-not (Test-IsReparsePoint (Join-Path $rcDst 'linked'))) 'no reparse point created in destination'
    Assert ([System.IO.File]::ReadAllText((Join-Path $ext 'secret.txt')) -eq 'external-data') 'external junction target untouched'
    $dstKeep = Join-Path $rcDst 'keep.txt'
    $srcKeep = Join-Path $rcSrc 'keep.txt'
    [System.IO.File]::WriteAllText($dstKeep, 'newer-dst', $Utf8NoBom)
    [System.IO.File]::SetLastWriteTimeUtc($srcKeep, (Get-Date).AddDays(-2).ToUniversalTime())
    [System.IO.File]::SetLastWriteTimeUtc($dstKeep, (Get-Date).ToUniversalTime())
    & robocopy $rcSrc $rcDst /E /COPY:DAT /DCOPY:DAT /XJ /XO /R:1 /W:1 /NFL /NDL /NP | Out-Null
    $rc2 = $LASTEXITCODE
    Assert ($rc2 -lt 8) "robocopy /XO run succeeded (code $rc2)"
    Assert ([System.IO.File]::ReadAllText($dstKeep) -eq 'newer-dst') '/XO did not roll back newer destination file'
    & robocopy $rcSrc $rcDst /E /COPY:DAT /DCOPY:DAT /XJ /XO /R:1 /W:1 /NFL /NDL /NP | Out-Null
    $rc3 = $LASTEXITCODE
    Assert ($rc3 -lt 8) "robocopy repeat run succeeded (code $rc3)"
    Assert ([System.IO.File]::ReadAllText($dstKeep) -eq 'newer-dst') 'idempotent repeat run kept destination unchanged'
    Assert ((@(Get-ChildItem -LiteralPath $rcDst -Recurse -File).Count) -eq 2) 'no duplicate files after repeat run'
    End-Group '6. robocopy /XJ /XO behaviour'

    # ---------- 7. Long path (>200 chars) ----------
    Start-Group '7. Long path (>200 chars)'
    $g7 = Join-Path $Sandbox 'g7'
    $longRoot = Join-Path $g7 'L'
    $longCopy = Join-Path $g7 'Lcopy'
    New-Item -ItemType Directory -Path $longRoot -Force | Out-Null
    $cur = $longRoot
    $idx = 0
    while ($cur.Length -lt 205 -and $idx -lt 30) {
        $idx++
        $cur = Join-Path $cur ('segment{0:D2}' -f $idx)
    }
    $leaf = Join-Path $cur 'payload.txt'
    $payload = 'long-path-ok-' + $idx
    Write-TestFile $leaf $payload
    Assert ($leaf.Length -gt 200) "created path longer than 200 chars ($($leaf.Length))"
    Assert ($leaf.Length -lt 260) "path stays under legacy MAX_PATH ($($leaf.Length))"
    Assert (Test-Path -LiteralPath $leaf) 'long nested file exists at source'
    & robocopy $longRoot $longCopy /E /COPY:DAT /DCOPY:DAT /XJ /R:1 /W:1 /NFL /NDL /NP | Out-Null
    $rc = $LASTEXITCODE
    Assert ($rc -lt 8) "robocopy long path succeeded (code $rc)"
    $copyLeaf = $leaf.Replace($longRoot, $longCopy)
    Assert (Test-Path -LiteralPath $copyLeaf) 'long nested file copied to destination'
    Assert ([System.IO.File]::ReadAllText($copyLeaf) -eq $payload) 'long path file content preserved'
    $r = Compare-TreeStrict $longRoot $longCopy
    Assert ($r.Ok -eq $true) 'strict verification of long-path trees passes'
    End-Group '7. Long path (>200 chars)'

    # ---------- 8. Write probe and env simulation ----------
    Start-Group '8. Write probe and env simulation'
    $g8 = Join-Path $Sandbox 'g8'
    New-Item -ItemType Directory -Path $g8 -Force | Out-Null
    $envWbBefore = [Environment]::GetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', 'User')
    $envCbBefore = [Environment]::GetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', 'User')
    $p = Invoke-WriteProbe $g8
    Assert ($p.Ok -eq $true) 'write probe succeeds on writable directory'
    Assert ($p.ProbePath -match '^\.verify-probe-.*\.txt$') 'probe uses .verify-probe-<timestamp>.txt pattern'
    Assert ($p.Created -eq $true) 'probe file was actually created'
    Assert ($p.Cleaned -eq $true) 'probe file was cleaned up'
    Assert ((@(Get-ChildItem -LiteralPath $g8 -Force).Count) -eq 0) 'no probe leftovers remain'
    $pBad = Invoke-WriteProbe (Join-Path $g8 'missing-dir')
    Assert ($pBad.Ok -eq $false) 'write probe fails cleanly on missing directory'
    Assert ((Resolve-ConfigTarget 'D:\WorkBuddyData\.workbuddy' 'D:\WorkBuddyData\legacy') -eq 'D:\WorkBuddyData\.workbuddy') 'WORKBUDDY_CONFIG_DIR has priority'
    Assert ((Resolve-ConfigTarget '' 'D:\WorkBuddyData\legacy') -eq 'D:\WorkBuddyData\legacy') 'CODEBUDDY_CONFIG_DIR used as fallback'
    Assert ((Resolve-ConfigTarget '   ' '') -eq '') 'blank env values are ignored'
    Assert ([Environment]::GetEnvironmentVariable('WORKBUDDY_CONFIG_DIR', 'User') -eq $envWbBefore -and
            [Environment]::GetEnvironmentVariable('CODEBUDDY_CONFIG_DIR', 'User') -eq $envCbBefore) 'real user environment variables unchanged'
    End-Group '8. Write probe and env simulation'

    # ---------- 9. Locked file deletion tolerance ----------
    Start-Group '9. Locked file deletion tolerance'
    $g9 = Join-Path $Sandbox 'g9'
    New-Item -ItemType Directory -Path $g9 -Force | Out-Null
    Write-TestFile (Join-Path $g9 'free1.txt') ('1' * 20)
    Write-TestFile (Join-Path $g9 'free2.txt') ('2' * 30)
    $lockedPath = Join-Path $g9 'locked.dat'
    Write-TestFile $lockedPath ('L' * 40)
    $handle = [System.IO.File]::Open($lockedPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    try {
        $res = Remove-TreeTolerant $g9 @('locked.dat')
        Assert ($res.Total -eq 3) 'tolerant cleanup enumerated all 3 files'
        Assert ($res.Deleted -eq 2) 'two unlocked files deleted'
        Assert (@($res.Skipped).Count -eq 1) 'one locked file skipped'
        Assert (@($res.Skipped)[0] -eq $lockedPath) 'skipped entry is the locked file'
        Assert ($res.Freed -eq 50) 'freed byte count covers only deleted files'
        Assert (-not (Test-Path -LiteralPath (Join-Path $g9 'free1.txt')) -and
                -not (Test-Path -LiteralPath (Join-Path $g9 'free2.txt'))) 'unlocked files physically removed'
        Assert (Test-Path -LiteralPath $lockedPath) 'locked file remains intact after tolerant pass'
    } finally {
        $handle.Dispose()
    }
    $after = $false
    try { [System.IO.File]::Delete($lockedPath); $after = -not (Test-Path -LiteralPath $lockedPath) } catch {}
    Assert $after 'locked file deletable after handle released'
    End-Group '9. Locked file deletion tolerance'

    # ---------- 10. Progress line format ----------
    Start-Group '10. Progress line format'
    $line = Format-ProgressLine 'delete' 12 30 4096 1 'a|b|c.txt'
    Assert ($line -match '^PROGRESS\|') 'line starts with PROGRESS|'
    $parts = $line -split '\|'
    Assert ($parts.Count -eq 7) 'line has exactly 7 pipe-separated segments'
    Assert ($line -notmatch '\|b\|') 'pipe characters inside filename escaped'
    $parsed = Parse-ProgressLine $line
    Assert ($null -ne $parsed) 'progress line parses successfully'
    Assert ($parsed['phase'] -eq 'delete') 'phase field parsed'
    Assert ([long]$parsed['deleted'] -eq 12 -and [long]$parsed['total'] -eq 30) 'deleted/total fields parsed'
    Assert ([long]$parsed['freed'] -eq 4096 -and [long]$parsed['skipped'] -eq 1) 'freed/skipped fields parsed'
    Assert ($parsed['name'] -eq 'a_b_c.txt') 'filename pipes converted to underscores'
    $empty = Parse-ProgressLine (Format-ProgressLine 'done' 0 0 0 0 '')
    Assert ($null -ne $empty -and $empty['name'] -eq '') 'empty filename is valid'
    Assert ($null -eq (Parse-ProgressLine 'NOTPROGRESS|phase=delete')) 'malformed line rejected'
    Assert ($null -eq (Parse-ProgressLine 'PROGRESS|phase=delete|deleted=abc|total=1|freed=0|skipped=0|name=x')) 'non-numeric counter rejected'
    End-Group '10. Progress line format'
} catch {
    if (-not [string]::IsNullOrWhiteSpace($Sandbox)) {
        try { Remove-SandboxTree $Sandbox } catch {}
    }
    Fail "Unexpected exception during self-test: $($_.Exception.Message)"
} finally {
    if (-not [string]::IsNullOrWhiteSpace($Sandbox)) {
        try { Remove-SandboxTree $Sandbox } catch {}
    }
}

Log '========== Total =========='
$summary = ("TOTAL: {0} assertions, PASS={1}, FAIL={2}" -f $script:Total, $script:Passed, $script:Failed)
Write-Host $summary
if ($script:LogReady) {
    Add-Content -LiteralPath $LogFile -Value ("[self-test] {0}" -f $summary) -Encoding UTF8
}
if ($script:Failed -gt 0) {
    Fail "Self-test FAILED ($($script:Failed) assertion(s)). Log: $LogFile"
}
Log 'Self-test PASSED.'
Write-Host '[PASS] All self-test groups passed.' -ForegroundColor Green
exit 0
