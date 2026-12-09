param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$helper = Join-Path $repo 'scripts/Apply-LibPng51StreamPatch.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) ('opencv-libpng-fixtures-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$archive = [IO.Compression.ZipFile]::OpenRead((Join-Path $repo 'packaging/release/opencv-5.1.0-libpng-review/evidence.zip'))
$names = @('3rdparty/libpng/png.h','3rdparty/libpng/pngrutil.c')
$negative = 0
function Fixture([string]$Name, [bool]$CrLf = $false) {
    $directory = Join-Path $root $Name
    foreach ($name in $names) {
        $reader = [IO.StreamReader]::new($archive.GetEntry('original/' + $name).Open())
        try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
        if ($CrLf) { $text = $text.Replace("`n", "`r`n") }
        $file = Join-Path $directory $name
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
        [IO.File]::WriteAllText($file,$text,[Text.UTF8Encoding]::new($false))
    }
    return $directory
}
function Fingerprint([string]$Directory) { @($names | ForEach-Object { (Get-FileHash -LiteralPath (Join-Path $Directory $_)).Hash }) -join '|' }
function Reject([string]$Directory, [switch]$CheckOnly, [string]$HelperPath = $helper) {
    $before = Fingerprint $Directory
    $rejected = $false
    try { $null = & $HelperPath -OpenCvSourceDir $Directory -CheckOnly:$CheckOnly } catch { $rejected = $true }
    if (-not $rejected -or (Fingerprint $Directory) -cne $before) { throw 'Invalid libpng source accepted or changed before rejection.' }
    $script:negative++
}
try {
    foreach ($line in @('LF','CRLF')) {
        $directory = Fixture $line ($line -ceq 'CRLF')
        Reject $directory -CheckOnly
        $result = & $helper -OpenCvSourceDir $directory | ConvertFrom-Json
        if ($result.Status -cne 'applied') { throw 'Reviewed libpng patch not applied.' }
        $before = Fingerprint $directory
        $again = & $helper -OpenCvSourceDir $directory | ConvertFrom-Json
        $checked = & $helper -OpenCvSourceDir $directory -CheckOnly | ConvertFrom-Json
        if ($again.Status -cne 'already-applied' -or -not $checked.CheckOnly -or (Fingerprint $directory) -cne $before) { throw 'libpng idempotence/check-only failed.' }
    }
    $directory = Fixture 'source-drift'
    [IO.File]::AppendAllText((Join-Path $directory $names[1]), '/* unreviewed change */')
    Reject $directory
    $directory = Fixture 'wrong-version'
    $file = Join-Path $directory $names[0]
    [IO.File]::WriteAllText($file,([IO.File]::ReadAllText($file).Replace('1.6.57','1.6.58')))
    Reject $directory
    $directory = Fixture 'header-drift'
    [IO.File]::AppendAllText((Join-Path $directory $names[0]), '/* unreviewed change */')
    Reject $directory
    $directory = Fixture 'patch-input'
    $other = Join-Path $root 'tampered-helper'
    [void][IO.Directory]::CreateDirectory((Join-Path $other 'scripts'))
    [void][IO.Directory]::CreateDirectory((Join-Path $other 'packaging/runtime/patches'))
    Copy-Item -LiteralPath $helper -Destination (Join-Path $other 'scripts/Apply-LibPng51StreamPatch.ps1')
    [IO.File]::WriteAllText((Join-Path $other 'packaging/runtime/patches/opencv-5.1.0-libpng-stream-detach.patch'),'tampered')
    Reject $directory -HelperPath (Join-Path $other 'scripts/Apply-LibPng51StreamPatch.ps1')
    Write-Host "LIBPNG_51_STREAM_PATCH_GUARD_OK line_endings=2 idempotence=true check_only=true negative_fixtures=$negative source_unchanged_on_rejection=true"
}
finally {
    $archive.Dispose()
    $resolved = [IO.Path]::GetFullPath($root)
    $parent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (-not $resolved.StartsWith($parent,[StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($resolved) -notmatch '^opencv-libpng-fixtures-[a-f0-9]{32}$') { throw 'Unsafe fixture cleanup target.' }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
