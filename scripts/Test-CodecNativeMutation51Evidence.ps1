param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$evidenceRel = 'packaging/codec/codec-native-mutation-5.1.0-evidence.json'
$schemaRel = 'packaging/codec/codec-native-mutation-5.1.0-evidence.schema.json'
$corpusRel = 'packaging/codec/image-preflight-mutation-corpus.json'
$evidencePath = Join-Path $repo ($evidenceRel -replace '/', [IO.Path]::DirectorySeparatorChar)
$schemaPath = Join-Path $repo ($schemaRel -replace '/', [IO.Path]::DirectorySeparatorChar)
$corpusPath = Join-Path $repo ($corpusRel -replace '/', [IO.Path]::DirectorySeparatorChar)
foreach ($path in @($evidencePath,$schemaPath,$corpusPath)) { if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "OpenCV 5.1.0 native codec mutation evidence input is missing: $path" } }
if (-not (Test-Json -LiteralPath $evidencePath -SchemaFile $schemaPath -ErrorAction Stop)) { throw 'OpenCV 5.1.0 native codec mutation evidence failed JSON Schema validation.' }

function Get-Sha256 {
    param([Parameter(Mandatory)][string]$Path)
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-TextSha256 {
    param([Parameter(Mandatory)][string]$Path)
    $text = [IO.File]::ReadAllText($Path).Replace("`r`n", "`n").Replace("`r", "`n")
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($text))).ToLowerInvariant()
}

$evidence = Get-Content -LiteralPath $evidencePath -Raw | ConvertFrom-Json
$corpus = Get-Content -LiteralPath $corpusPath -Raw | ConvertFrom-Json
if ([string]$evidence.openCvVersion -cne '5.1.0' -or [string]$evidence.packageVersion -cne '5.1.0' -or [string]$evidence.status -cne 'verified') { throw 'OpenCV 5.1.0 native mutation evidence version/status is invalid.' }
if ([string]$evidence.sourceCommit -notmatch '^[0-9a-f]{40}$') { throw 'OpenCV 5.1.0 native mutation source commit is invalid.' }
$commitType = ((& git -C $repo cat-file -t ([string]$evidence.sourceCommit) 2>$null) | Select-Object -First 1).Trim()
if ($LASTEXITCODE -ne 0 -or $commitType -cne 'commit') { throw 'OpenCV 5.1.0 native mutation source commit is not present in the repository.' }
& git -C $repo merge-base --is-ancestor ([string]$evidence.sourceCommit) HEAD 2>$null
if ($LASTEXITCODE -ne 0) { throw 'OpenCV 5.1.0 native mutation source commit is not an ancestor of HEAD.' }
if ([string]$evidence.testFilter -cne 'FullyQualifiedName~ImDecodeDeterministicMutationCorpusStaysWithinNativeBoundary' -or
    [bool]$evidence.nativeRuntimeRequired -ne $true -or [string]$evidence.runner.architecture -cne 'x64' -or
    [string]$evidence.runner.configuration -cne 'Release' -or [string]$evidence.runner.dotnet -notmatch '^10\.0\.\d+$') {
    throw 'OpenCV 5.1.0 native mutation runner or test identity drifted.'
}
$corpusHash = Get-TextSha256 $corpusPath
if ([string]$evidence.corpusManifestSha256 -cne $corpusHash -or @($corpus.fixtures).Count -ne 14 -or [bool]$corpus.nativeRuntimeRequired) {
    throw 'OpenCV 5.1.0 native mutation corpus binding drifted.'
}

$expectedSourcePaths = @(
    'Directory.Build.props',
    'global.json',
    'src/OpenCvSharp/OpenCvSharp.csproj',
    'tests/OpenCvSharp.Tests/OpenCvSharp.Tests.csproj',
    'tests/OpenCvSharp.Tests/ImgCodecs/ImagePreflightTests.cs',
    'packaging/codec/image-preflight-mutation-corpus.json'
)
$sourceRows = @($evidence.sourceInputs)
if ($sourceRows.Count -ne $expectedSourcePaths.Count) { throw 'OpenCV 5.1.0 native mutation source-input count drifted.' }
foreach ($sourcePath in $expectedSourcePaths) {
    $rows = @($sourceRows | Where-Object { [string]$_.path -ceq $sourcePath })
    $filePath = Join-Path $repo ($sourcePath -replace '/', [IO.Path]::DirectorySeparatorChar)
    if ($rows.Count -ne 1 -or -not (Test-Path -LiteralPath $filePath -PathType Leaf) -or [string]$rows[0].sha256 -cne (Get-TextSha256 $filePath)) {
        throw "OpenCV 5.1.0 native mutation source input changed: $sourcePath"
    }
}
$measurePath = Join-Path $PSScriptRoot 'Measure-CodecNativeMutation51Evidence.ps1'
$verifierPath = Join-Path $PSScriptRoot 'Test-CodecNativeMutation51Evidence.ps1'
if ([string]$evidence.tooling.measureScriptSha256 -cne (Get-TextSha256 $measurePath) -or
    [string]$evidence.tooling.verifierScriptSha256 -cne (Get-TextSha256 $verifierPath)) { throw 'OpenCV 5.1.0 native mutation tooling hash drifted.' }

$fullNames = @('JYPPX.OpenCV.Native.dll','opencv_calib510.dll','opencv_core510.dll','opencv_dnn510.dll','opencv_features510.dll','opencv_flann510.dll','opencv_geometry510.dll','opencv_highgui510.dll','opencv_imgcodecs510.dll','opencv_imgproc510.dll','opencv_ml510.dll','opencv_objdetect510.dll','opencv_photo510.dll','opencv_ptcloud510.dll','opencv_stereo510.dll','opencv_stitching510.dll','opencv_video510.dll','opencv_videoio510.dll')
$miniNames = @('JYPPX.OpenCV.Native.dll','opencv_core510.dll','opencv_flann510.dll','opencv_geometry510.dll','opencv_imgcodecs510.dll','opencv_imgproc510.dll','opencv_videoio510.dll')
$expectedPackageHashes = @{
    full = 'c966ece8b9cf271ff1cdcba046df136ad80edd1e7fecb46c4f292ecac9fbaeb0'
    mini = '490f77cccd0f3879b1d28a304aee82c19f098d9a0823cb7d581e08dcfae74be2'
}
$hostedPath = Join-Path $repo 'packaging/release/opencv-5.1.0-hosted-libpng-x64-evidence.json'
if ((Get-TextSha256 $hostedPath) -cne 'fd31631ebc32a3cf064da31731828477bcfcb5a11a006c01834ba1222fb8fb13') { throw 'Original hosted OpenCV 5.1.0 package inventory changed.' }
$hosted = Get-Content -LiteralPath $hostedPath -Raw | ConvertFrom-Json
$packageRows = @($evidence.runtimePackages)
if ($packageRows.Count -ne 2) { throw 'OpenCV 5.1.0 native mutation evidence must bind Full and Mini packages.' }
foreach ($profile in @('full','mini')) {
    $rows = @($packageRows | Where-Object { [string]$_.profile -ceq $profile })
    if ($rows.Count -ne 1) { throw "OpenCV 5.1.0 package identity is not unique for $profile." }
    $package = $rows[0]
    $expectedFile = if ($profile -ceq 'full') { 'JYPPX.OpenCV.runtime.win-x64.5.1.0.nupkg' } else { 'JYPPX.OpenCV.runtime.win-x64.mini.5.1.0.nupkg' }
    $expectedNames = if ($profile -ceq 'full') { $fullNames } else { $miniNames }
    if ([string]$package.packageFileName -cne $expectedFile -or [string]$package.packageSha256 -cne $expectedPackageHashes[$profile]) { throw "OpenCV 5.1.0 exact $profile package hash/name drifted." }
    $originalPackages = @(@($hosted.variants | Where-Object { [string]$_.profile -ceq $profile }).packages | Where-Object { [string]$_.fileName -ceq $expectedFile })
    if ($originalPackages.Count -ne 1 -or $originalPackages[0].sha256 -cne $expectedPackageHashes[$profile] -or [int]$package.nativeDllCount -ne $expectedNames.Count) { throw "Original hosted $profile package binding drifted." }
    $actualNames = @($package.payload | ForEach-Object { [string]$_.name } | Sort-Object -CaseSensitive)
    $wantedNames = @($expectedNames | Sort-Object -CaseSensitive)
    if (($actualNames -join '|') -cne ($wantedNames -join '|')) { throw "OpenCV 5.1.0 $profile DLL inventory drifted." }
    foreach ($row in @($package.payload)) {
        $originalEntries = @($originalPackages[0].entries | Where-Object { [string]$_.path -ceq ('runtimes/win-x64/native/' + [string]$row.name) })
        if ($originalEntries.Count -ne 1 -or [int64]$row.bytes -ne [int64]$originalEntries[0].bytes -or [string]$row.sha256 -cne [string]$originalEntries[0].sha256) {
            throw "OpenCV 5.1.0 package payload differs from the original hosted inventory: $profile/$($row.name)."
        }
    }
}

$frameworkRows = @($evidence.frameworks)
$expectedKeys = @('full/net8.0','full/net10.0','mini/net8.0','mini/net10.0')
$actualKeys = @($frameworkRows | ForEach-Object { "$($_.profile)/$($_.targetFramework)" } | Sort-Object -CaseSensitive)
if (($actualKeys -join '|') -cne (@($expectedKeys | Sort-Object -CaseSensitive) -join '|')) { throw 'OpenCV 5.1.0 native mutation matrix drifted.' }
foreach ($row in $frameworkRows) {
    if ([string]$row.status -cne 'clean' -or [string]$row.failureClass -cne 'clean' -or [int]$row.exitCode -ne 0 -or
        -not [bool]$row.passed -or [int]$row.testCount -ne 1 -or -not [bool]$row.nativeSmokeEnabled -or [bool]$row.resourceLeakObserved) {
        throw "OpenCV 5.1.0 native mutation did not pass for $($row.profile)/$($row.targetFramework)."
    }
    if ([int]$row.fixtureCount -ne @($corpus.fixtures).Count -or [long]$row.maxProcessTreeWorkingSetGrowthBytes -ne [long]$evidence.maxWorkingSetGrowthBytes -or
        [long]$row.baselineProcessTreeWorkingSetBytes -le 0 -or [long]$row.peakProcessTreeWorkingSetBytes -lt [long]$row.baselineProcessTreeWorkingSetBytes -or
        [long]$row.processTreeWorkingSetGrowthBytes -ne ([long]$row.peakProcessTreeWorkingSetBytes - [long]$row.baselineProcessTreeWorkingSetBytes) -or
        [long]$row.processTreeWorkingSetGrowthBytes -gt [long]$row.maxProcessTreeWorkingSetGrowthBytes) {
        throw "OpenCV 5.1.0 native mutation corpus/resource bound drifted for $($row.profile)/$($row.targetFramework)."
    }
    foreach ($field in @('oomCount','crashCount','hangCount')) { if ([int]$row.$field -ne 0) { throw "OpenCV 5.1.0 failure class is non-zero for $($row.profile)/$($row.targetFramework)/$field." } }
}
foreach ($field in @('oom','crash','hang','managedTestFailure','resourceLeak')) { if ([int]$evidence.classifications.$field -ne 0) { throw "OpenCV 5.1.0 native mutation classification is non-zero: $field." } }
if ([int]$evidence.classifications.clean -ne 4) { throw 'OpenCV 5.1.0 native mutation clean count drifted.' }

$archiveRecord = $evidence.executionArchive
$expectedArchivePath = 'packaging/codec/codec-native-mutation-5.1.0/evidence.zip'
if ([string]$archiveRecord.path -cne $expectedArchivePath) { throw 'OpenCV 5.1.0 native mutation execution archive path drifted.' }
$archivePath = Join-Path $repo ($expectedArchivePath -replace '/', [IO.Path]::DirectorySeparatorChar)
if (-not (Test-Path -LiteralPath $archivePath -PathType Leaf) -or [int64](Get-Item -LiteralPath $archivePath).Length -ne [int64]$archiveRecord.bytes -or
    (Get-Sha256 $archivePath) -cne [string]$archiveRecord.sha256) { throw 'OpenCV 5.1.0 native mutation execution archive hash/length drifted.' }
$expectedArchiveEntries = @()
foreach ($row in $frameworkRows) { $expectedArchiveEntries += @([string]$row.restoreLog,[string]$row.buildLog,[string]$row.testLog,[string]$row.trxFile) }
$expectedArchiveEntries = @($expectedArchiveEntries | Sort-Object -CaseSensitive)
$archiveRows = @($archiveRecord.entries)
if ($archiveRows.Count -ne $expectedArchiveEntries.Count) { throw 'OpenCV 5.1.0 native mutation archive entry count drifted.' }
$archive = [IO.Compression.ZipFile]::OpenRead($archivePath)
try {
    $zipEntries = @($archive.Entries | Where-Object { -not $_.FullName.EndsWith('/') })
    $zipNames = @($zipEntries | ForEach-Object { [string]$_.FullName } | Sort-Object -CaseSensitive)
    if (($zipNames -join '|') -cne ($expectedArchiveEntries -join '|')) { throw 'OpenCV 5.1.0 native mutation archive payload set drifted.' }
    foreach ($recorded in $archiveRows) {
        $entryMatches = @($zipEntries | Where-Object { [string]$_.FullName -ceq [string]$recorded.name })
        if ($entryMatches.Count -ne 1 -or [int64]$entryMatches[0].Length -ne [int64]$recorded.bytes) { throw "OpenCV 5.1.0 archive entry is missing or changed: $($recorded.name)." }
        $stream = $entryMatches[0].Open()
        try { $entryHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)).ToLowerInvariant() }
        finally { $stream.Dispose() }
        if ($entryHash -cne [string]$recorded.sha256) { throw "OpenCV 5.1.0 archive entry hash drifted: $($recorded.name)." }
        if ([string]$recorded.name -match '\.trx$') {
            $stream = $entryMatches[0].Open()
            try {
                $reader = [IO.StreamReader]::new($stream)
                try { [xml]$trx = $reader.ReadToEnd() } finally { $reader.Dispose() }
            }
            finally { $stream.Dispose() }
            $counters = $trx.TestRun.ResultSummary.Counters
            $testResult = @($trx.TestRun.Results.UnitTestResult | Where-Object { [string]$_.testName -match 'ImDecodeDeterministicMutationCorpusStaysWithinNativeBoundary' })
            if ([int]$counters.total -ne 1 -or [int]$counters.executed -ne 1 -or [int]$counters.passed -ne 1 -or [int]$counters.failed -ne 0 -or
                [int]$counters.notExecuted -ne 0 -or $testResult.Count -ne 1 -or [string]$testResult[0].outcome -cne 'Passed') {
                throw "OpenCV 5.1.0 TRX did not contain one passing native decode mutation test: $($recorded.name)."
            }
        }
    }
}
finally { $archive.Dispose() }
Write-Host "CODEC_NATIVE_MUTATION_51_EVIDENCE_OK source_commit=$($evidence.sourceCommit) profiles=full,mini frameworks=net8.0,net10.0 clean=4 oom=0 crash=0 hang=0 archive_sha256=$($archiveRecord.sha256)"
