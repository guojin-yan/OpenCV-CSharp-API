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
$patchRelative = 'packaging/runtime/patches/opencv-5.1.0-libpng-stream-detach.patch'
$patch = Join-Path $repo $patchRelative
$patchHash = 'd43e95a5478bdc07e4e4d02f4baea2d4a0655810caecf5e0bfe797084b23ac50'
$targetRelative = '3rdparty/libpng/pngrutil.c'
$target = Join-Path $source $targetRelative
function Canonical([string]$Path) { [IO.File]::ReadAllText($Path).Replace("`r`n", "`n") }
function TextHash([string]$Text) { [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text))).ToLowerInvariant() }
if ((Get-FileHash -LiteralPath $patch -Algorithm SHA256).Hash.ToLowerInvariant() -cne $patchHash) { throw 'Reviewed upstream libpng patch bytes differ.' }
$header = Canonical (Join-Path $source '3rdparty/libpng/png.h')
if ((TextHash $header) -cne 'c1a2804226f10b6019e782f04543a514ac8888ee9ca39db93ba9cbe0649bc46a' -or $header -notmatch '(?m)^#define PNG_LIBPNG_VER_STRING "1\.6\.57"$') { throw 'This patch requires the exact OpenCV 5.1.0 libpng 1.6.57 header.' }
$originalHash = '748f956c603df9bafeaf82ad23f5d9ce57e2d7b0be21a68868eba46615cf8ddc'
$patchedHash = '1a493c2e753105bf3a6532156427386cc90f1702db62d69b96b8d90b02a837fe'
$current = TextHash (Canonical $target)
if ($current -cne $originalHash -and $current -cne $patchedHash) { throw 'Unexpected libpng source; no bytes changed.' }
if ($CheckOnly -and $current -cne $patchedHash) { throw 'The reviewed libpng stream-detachment patch is required.' }
$state = 'already-applied'
if ($current -ceq $originalHash -and -not $CheckOnly) {
    $temporary = Join-Path ([IO.Path]::GetTempPath()) ('opencv-libpng-patch-' + [Guid]::NewGuid().ToString('N'))
    $temporaryTarget = Join-Path $temporary $targetRelative
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($temporaryTarget))
    try {
        [IO.File]::WriteAllText($temporaryTarget, (Canonical $target), [Text.UTF8Encoding]::new($false))
        & git -C $temporary apply --check -- $patch
        if ($LASTEXITCODE -ne 0) { throw 'Upstream libpng patch context check failed.' }
        & git -C $temporary apply -- $patch
        if ($LASTEXITCODE -ne 0 -or (TextHash (Canonical $temporaryTarget)) -cne $patchedHash) { throw 'Upstream libpng patched bytes differ.' }
        [IO.File]::WriteAllBytes($target, [IO.File]::ReadAllBytes($temporaryTarget))
        $state = 'applied'
    }
    finally {
        $resolved = [IO.Path]::GetFullPath($temporary)
        $parent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
        if (-not $resolved.StartsWith($parent, [StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($resolved) -notmatch '^opencv-libpng-patch-[a-f0-9]{32}$') { throw 'Unsafe temporary cleanup target.' }
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
if ((TextHash (Canonical $target)) -cne $patchedHash) { throw 'Final libpng source verification failed.' }
[ordered]@{ SchemaVersion = 1; OpenCvVersion = $OpenCvVersion; LibPngVersion = '1.6.57'; Status = $state; CheckOnly = [bool]$CheckOnly;
    Target = $targetRelative; Path = $patchRelative; Sha256 = $patchHash; OriginalCanonicalSha256 = $originalHash; PatchedCanonicalSha256 = $patchedHash;
    UpstreamFixCommit = 'aa77ef38c17ab2fc1b41bec09fb973c6a386641d'; Cve = 'CVE-2026-46675' } | ConvertTo-Json -Compress
Write-Host "LIBPNG_51_STREAM_PATCH_OK status=$state check_only=$([bool]$CheckOnly)"
