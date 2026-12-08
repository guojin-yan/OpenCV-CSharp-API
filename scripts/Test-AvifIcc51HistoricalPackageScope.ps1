param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
. (Join-Path $repo 'scripts/HistoricalBuild51.Common.ps1')
. (Join-Path $repo 'scripts/AvifIcc51History.Common.ps1')
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('opencv-avif-history-' + [Guid]::NewGuid().ToString('N'))
$revision = 'b623dd44a32b4ab8a998a48b3f9536d18bce6eb6'
$rejected = 0
function Reject([scriptblock]$Action) {
    $failed = $false
    try { $null = & $Action } catch { $failed = $true }
    if (-not $failed) { throw 'Historical package bridge accepted an unmeasured transition.' }
    $script:rejected++
}
try {
    & git clone --shared --quiet -- $repo $fixture
    if ($LASTEXITCODE -ne 0) { throw 'Cannot create isolated historical-package mutation checkout.' }
    Assert-AvifIcc51HistoricalPackageScope $fixture $revision
    Assert-AvifIcc51HistoricalPackageScope $fixture '3ede853449affee0f79ff08b02d518a81dfdd65a'
    Assert-AvifIcc51HistoricalPackageScope $fixture '39c73be01bb1a568d9db4051f75ca1516bdfae51'
    Reject { Assert-AvifIcc51HistoricalPackageScope $fixture '446f711c3ba5f67a908a6a41083b16b4ab1bdfa9' }
    foreach ($path in @(
        'src/OpenCvSharp/ImgCodecs/Cv2.Preflight.Avif.cs',
        'src/OpenCvSharp/ImgCodecs/Cv2.Preflight.cs',
        'src/OpenCvSharp/Core/Mat.cs',
        'src/OpenCvSharp.Native/CMakeLists.txt',
        'tests/OpenCvSharp.Tests/ImgCodecs/AvifIccPreflightTests.cs',
        'packaging/runtime/JYPPX.OpenCV.runtime/JYPPX.OpenCV.runtime.csproj'
    )) {
        $target = Join-Path $fixture $path
        $bytes = [IO.File]::ReadAllBytes($target)
        try {
            [IO.File]::AppendAllText($target, "`n<!-- unmeasured change -->`n")
            Reject { Assert-AvifIcc51HistoricalPackageScope $fixture $revision }
        }
        finally { [IO.File]::WriteAllBytes($target, $bytes) }
    }
    foreach ($path in @('src/OpenCvSharp/Unmeasured.cs', 'src/unmeasured.txt')) {
        $target = Join-Path $fixture $path
        [IO.File]::WriteAllText($target, 'unmeasured source')
        try { Reject { Assert-AvifIcc51HistoricalPackageScope $fixture $revision } }
        finally { Remove-Item -LiteralPath $target -ErrorAction Stop }
    }
    $receipt = Join-Path $fixture 'packaging/codec/avif-icc-5.1.0-evidence.json'
    $bytes = [IO.File]::ReadAllBytes($receipt)
    try {
        $record = [Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json
        $record.limits.nativeBinariesRebuilt = $true
        [IO.File]::WriteAllText($receipt, ($record | ConvertTo-Json -Depth 10))
        Reject { Assert-AvifIcc51HistoricalPackageScope $fixture $revision }
        Remove-Item -LiteralPath $receipt -ErrorAction Stop
        Reject { Assert-AvifIcc51HistoricalPackageScope $fixture $revision }
    }
    finally { [IO.File]::WriteAllBytes($receipt, $bytes) }
    Assert-AvifIcc51HistoricalPackageScope $fixture $revision
    Write-Host "AVIF_ICC_51_HISTORICAL_PACKAGE_SCOPE_OK package_sources=3 negative_fixtures=$rejected historical_native_rules_unchanged=true old_packages_rebuilt=false"
}
finally {
    $absolute = [IO.Path]::GetFullPath($fixture)
    if (-not $absolute.StartsWith([IO.Path]::GetFullPath([IO.Path]::GetTempPath()), [StringComparison]::OrdinalIgnoreCase) -or
        [IO.Path]::GetFileName($absolute) -notmatch '^opencv-avif-history-[0-9a-f]{32}$') { throw 'Unexpected historical fixture cleanup path.' }
    if (Test-Path -LiteralPath $absolute) { Remove-Item -LiteralPath $absolute -Recurse -Force }
}
