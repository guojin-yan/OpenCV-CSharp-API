[CmdletBinding()]
param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$helper = Join-Path $repo 'scripts/Apply-Protobuf51SecurityPatch.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) ('opencv-protobuf-fixtures-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$archive = [IO.Compression.ZipFile]::OpenRead((Join-Path $repo 'packaging/release/opencv-5.1.0-protobuf-security/source-review.zip'))
$names = @('extension_set_inl.h', 'wire_format.cc', 'wire_format_lite.h', 'stubs/common.h') | ForEach-Object { '3rdparty/protobuf/src/google/protobuf/' + $_ }
function Fixture([string]$Name, [bool]$CrLf = $false) {
    $path = Join-Path $root $Name
    foreach ($name in $names) {
        $entry = $archive.GetEntry('original/' + $name)
        $stream = $entry.Open(); $reader = [IO.StreamReader]::new($stream)
        try { $text = $reader.ReadToEnd() } finally { $reader.Dispose(); $stream.Dispose() }
        if ($CrLf) { $text = $text.Replace("`n", "`r`n") }
        $target = Join-Path $path $name
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        [IO.File]::WriteAllText($target, $text, [Text.UTF8Encoding]::new($false))
    }
    return $path
}
function Fingerprint([string]$Path) { (@($names | ForEach-Object { (Get-FileHash -LiteralPath (Join-Path $Path $_)).Hash }) -join '|') }
function Reject([string]$Path, [switch]$CheckOnly) {
    $before = Fingerprint $Path
    $rejected = $false
    try { $null = & $helper -OpenCvSourceDir $Path -CheckOnly:$CheckOnly } catch { $rejected = $true }
    if (-not $rejected -or (Fingerprint $Path) -cne $before) { throw 'Invalid source was accepted or modified before rejection.' }
}
try {
    foreach ($lineEnding in @('LF', 'CRLF')) {
        $path = Fixture $lineEnding ($lineEnding -ceq 'CRLF')
        Reject $path -CheckOnly
        $result = & $helper -OpenCvSourceDir $path | ConvertFrom-Json
        if ($result.Status -cne 'applied' -or $result.Targets.Count -ne 3) { throw 'Patch was not applied.' }
        $before = Fingerprint $path
        $second = & $helper -OpenCvSourceDir $path | ConvertFrom-Json
        $checked = & $helper -OpenCvSourceDir $path -CheckOnly | ConvertFrom-Json
        if ($second.Status -cne 'already-applied' -or -not $checked.CheckOnly -or (Fingerprint $path) -cne $before) { throw 'Patch idempotence/check-only failed.' }
    }
    $path = Fixture 'drift'
    [IO.File]::AppendAllText((Join-Path $path $names[0]), '// unreviewed edit')
    Reject $path
    $path = Fixture 'partial'
    Copy-Item -LiteralPath (Join-Path $root ('LF/' + $names[0])) -Destination (Join-Path $path $names[0])
    Reject $path
    $path = Fixture 'wrong-version'
    $version = Join-Path $path $names[-1]
    [IO.File]::WriteAllText($version, ([IO.File]::ReadAllText($version).Replace('3019001', '3019002')))
    Reject $path
    $path = Join-Path $root 'tampered-patch-source'
    $fixture = Fixture 'tampered-patch-input'
    [void][IO.Directory]::CreateDirectory((Join-Path $path 'scripts'))
    [void][IO.Directory]::CreateDirectory((Join-Path $path 'packaging/runtime/patches'))
    Copy-Item -LiteralPath $helper -Destination (Join-Path $path 'scripts/Apply-Protobuf51SecurityPatch.ps1')
    [IO.File]::WriteAllText((Join-Path $path 'packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch'), 'tampered')
    $before = Fingerprint $fixture
    $rejected = $false
    try { $null = & (Join-Path $path 'scripts/Apply-Protobuf51SecurityPatch.ps1') -OpenCvSourceDir $fixture } catch { $rejected = $true }
    if (-not $rejected -or (Fingerprint $fixture) -cne $before) { throw 'Tampered patch accepted or source changed.' }
    Write-Host 'PROTOBUF_51_PATCH_GUARD_OK line_endings=2 application_idempotence_checkonly=passed negative_fixtures=6 source_unchanged_on_rejection=true'
}
finally {
    $archive.Dispose()
    $full = [IO.Path]::GetFullPath($root)
    $parent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (-not $full.StartsWith($parent, [StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($full) -notmatch '^opencv-protobuf-fixtures-[a-f0-9]{32}$') { throw 'Unsafe fixture cleanup path.' }
    Remove-Item -LiteralPath $full -Recurse -Force
}
