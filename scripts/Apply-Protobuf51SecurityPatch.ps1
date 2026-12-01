[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$OpenCvSourceDir,
    [ValidateSet('5.1.0')][string]$OpenCvVersion = '5.1.0',
    [switch]$CheckOnly
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$source = (Resolve-Path -LiteralPath $OpenCvSourceDir).Path
$patchName = 'packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch'
$patch = Join-Path $repo $patchName
$patchHash = 'db231c523bea3fa5e79e8739a796d78fb42ed4b60a1ae60ed483f63229cf41f2'
if ((Get-FileHash -LiteralPath $patch -Algorithm SHA256).Hash.ToLowerInvariant() -cne $patchHash) { throw 'The reviewed Protobuf patch bytes differ.' }
$targets = @(
    [ordered]@{ Path = '3rdparty/protobuf/src/google/protobuf/extension_set_inl.h'; Before = 'f3789de71230782b4bf041fe141191aaf29fe68f990e811d8bd04a75638cd639'; After = '54935d04afab2bd448d8637447fbdf3443c60f48718fed9d27b6a82515ace69f' },
    [ordered]@{ Path = '3rdparty/protobuf/src/google/protobuf/wire_format.cc'; Before = '910bb4883f3ee72e8763c73d4a9bcd90f724b1ff2bd260eb4c036b54661525c6'; After = '52d8c266a2e3e426b8afa15e7b26b36835eef730256026d0be2172dcbf6373a6' },
    [ordered]@{ Path = '3rdparty/protobuf/src/google/protobuf/wire_format_lite.h'; Before = '9ae1d70846936924167977ff40d0b6a3bd534f866b7ff55299766e3296bc7f50'; After = 'b0917bc93e9c7cbc2e6109a5f3f7891ec4f6825c5e893327539e3bb4bb5949d2' }
)
function Canonical([string]$Path) { [IO.File]::ReadAllText($Path).Replace("`r`n", "`n") }
function TextHash([string]$Text) { [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text))).ToLowerInvariant() }
$versionFile = Join-Path $source '3rdparty/protobuf/src/google/protobuf/stubs/common.h'
if ((Canonical $versionFile) -notmatch '(?m)^#define GOOGLE_PROTOBUF_VERSION 3019001$') { throw 'The reviewed patch requires the OpenCV 5.1 Protobuf 3.19.1 source.' }
$before = @{}
$hashes = @($targets | ForEach-Object {
    $path = Join-Path $source $_.Path
    $before[$_.Path] = [IO.File]::ReadAllBytes($path)
    TextHash (Canonical $path)
})
$unfixed = @($targets | Where-Object { $hashes[[Array]::IndexOf($targets, $_)] -ceq $_.Before }).Count
$fixed = @($targets | Where-Object { $hashes[[Array]::IndexOf($targets, $_)] -ceq $_.After }).Count
if ($fixed -ne 3 -and $unfixed -ne 3) { throw 'Unexpected or partially patched Protobuf source; no source was changed.' }
if ($CheckOnly -and $fixed -ne 3) { throw 'Protobuf CVE-2022-1941 production patch is required.' }
$state = 'already-applied'
if ($unfixed -eq 3 -and -not $CheckOnly) {
    $temporary = Join-Path ([IO.Path]::GetTempPath()) ('opencv-protobuf-patch-' + [Guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($temporary)
    try {
        foreach ($target in $targets) {
            $path = Join-Path $temporary $target.Path
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
            [IO.File]::WriteAllText($path, (Canonical (Join-Path $source $target.Path)), [Text.UTF8Encoding]::new($false))
        }
        & git -C $temporary apply --check -- $patch
        if ($LASTEXITCODE -ne 0) { throw 'Upstream Protobuf patch context check failed.' }
        & git -C $temporary apply -- $patch
        if ($LASTEXITCODE -ne 0) { throw 'Upstream Protobuf patch application failed.' }
        foreach ($target in $targets) {
            if ((TextHash (Canonical (Join-Path $temporary $target.Path))) -cne $target.After) { throw 'Patched Protobuf source hash differs.' }
        }
        try {
            foreach ($target in $targets) {
                [IO.File]::WriteAllBytes((Join-Path $source $target.Path), [IO.File]::ReadAllBytes((Join-Path $temporary $target.Path)))
            }
        }
        catch {
            foreach ($target in $targets) { [IO.File]::WriteAllBytes((Join-Path $source $target.Path), $before[$target.Path]) }
            throw
        }
        $state = 'applied'
    }
    finally {
        $resolvedTemporary = [IO.Path]::GetFullPath($temporary)
        $expectedParent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
        if (-not $resolvedTemporary.StartsWith($expectedParent, [StringComparison]::OrdinalIgnoreCase) -or
            [IO.Path]::GetFileName($resolvedTemporary) -notmatch '^opencv-protobuf-patch-[a-f0-9]{32}$') { throw 'Unsafe temporary cleanup target.' }
        Remove-Item -LiteralPath $resolvedTemporary -Recurse -Force
    }
}
$files = @($targets | ForEach-Object {
    $path = Join-Path $source $_.Path
    if ((TextHash (Canonical $path)) -cne $_.After) { throw 'Protobuf final source verification failed.' }
    [ordered]@{ Path = $_.Path; OriginalCanonicalSha256 = $_.Before; PatchedCanonicalSha256 = $_.After;
        Bytes = (Get-Item -LiteralPath $path).Length; Sha256 = (Get-FileHash -LiteralPath $path).Hash.ToLowerInvariant() }
})
[ordered]@{ SchemaVersion = 1; OpenCvVersion = $OpenCvVersion; ProtobufVersion = '3.19.1'; Cve = 'CVE-2022-1941';
    Path = $patchName; Sha256 = $patchHash; UpstreamFixCommit = '0299c03005fbfe086d8394fb7a873a8a21fe327f';
    Status = $state; CheckOnly = [bool]$CheckOnly; Targets = $files } | ConvertTo-Json -Depth 5 -Compress
Write-Host "PROTOBUF_51_SOURCE_PATCH_OK status=$state targets=3 check_only=$([bool]$CheckOnly)"
