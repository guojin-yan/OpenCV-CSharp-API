[CmdletBinding()]
param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$revision = '848854416a20954645a02cc3a51d0f3ac5ed04a4'
$root = Join-Path ([IO.Path]::GetTempPath()) ('opencv-original-default51-' + [Guid]::NewGuid().ToString('N'))
$archive = $root + '.zip'
try {
    & git -C $repo merge-base --is-ancestor $revision HEAD
    if ($LASTEXITCODE -ne 0) { throw 'Original default-flow review source is not an ancestor.' }
    & git clone --shared --no-checkout --quiet -- $repo $root
    if ($LASTEXITCODE -ne 0) { throw 'Cannot isolate the immutable default-flow review.' }
    & git -C $root reset --soft $revision
    if ($LASTEXITCODE -ne 0) { throw 'Cannot select the immutable review revision.' }
    & git -C $repo archive --format=zip "--output=$archive" $revision -- scripts packaging/runtime/patches `
        packaging/release/opencv-5.1.0-default-patch-flow-evolution.json packaging/release/opencv-5.1.0-default-patch-flow-evidence.json `
        packaging/release/opencv-5.1.0-default-patch-flow-evidence.schema.json packaging/release/opencv-5.1.0-default-patch-flow `
        packaging/release/opencv-5.1.0-protobuf-security/source-review.zip src/OpenCvSharp.Native/CMakeLists.txt
    if ($LASTEXITCODE -ne 0) { throw 'Cannot extract immutable default-flow inputs.' }
    [IO.Compression.ZipFile]::ExtractToDirectory($archive,$root)
    $originalGuard = Join-Path $root 'scripts/Test-Default51PatchFlowEvidence.ps1'
    $identity = (& git -C $root hash-object --no-filters -- $originalGuard).Trim()
    if ($LASTEXITCODE -ne 0 -or $identity -cne '989101e5a43888479a042d6964b79317c42fe266') { throw 'Original default-flow validator bytes differ.' }
    & $originalGuard -RepositoryRoot $root
    if (-not $?) { throw 'Original default-flow review failed its original validator.' }
    Write-Host "DEFAULT_51_ORIGINAL_FLOW_REPLAY_OK source=$revision current_libpng_integration_claimed=false"
}
finally {
    $resolved=[IO.Path]::GetFullPath($root)
    $parent=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)+[IO.Path]::DirectorySeparatorChar
    if(-not $resolved.StartsWith($parent,[StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($resolved) -notmatch '^opencv-original-default51-[a-f0-9]{32}$'){throw 'Unsafe original-flow cleanup target.'}
    if(Test-Path -LiteralPath $resolved){Remove-Item -LiteralPath $resolved -Recurse -Force}
    if(Test-Path -LiteralPath $archive){Remove-Item -LiteralPath $archive -Force}
}
