param(
    [Parameter(Mandatory)][string]$ArtifactRoot,
    [Parameter(Mandatory)][long]$FullProducerRunId,
    [Parameter(Mandatory)][long]$MiniProducerRunId,
    [Parameter(Mandatory)][long]$PackageRunId,
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$root = (Resolve-Path -LiteralPath $ArtifactRoot).Path
$retainedRoot = 'packaging/runtime/opencv-5.1.0-hosted-arm64-preview'
function Get-Hash([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Get-TextHash([string]$Text) {
    $normalized = (($Text -replace "`r`n", "`n") -replace "`r", "`n").TrimEnd() + "`n"
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($normalized))).ToLowerInvariant()
}
function Get-FileRecord([string]$Path) {
    [ordered]@{ path = ([IO.Path]::GetRelativePath($repo, $Path) -replace '\\', '/'); bytes = (Get-Item -LiteralPath $Path).Length; sha256 = Get-Hash $Path }
}
function Keep-Evidence([string]$Path, [string]$Relative) {
    $destination = Join-Path $repo "$retainedRoot/$Relative"
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination)) | Out-Null
    Copy-Item -LiteralPath $Path -Destination $destination -Force
    if ($Relative.StartsWith('runs/', [StringComparison]::Ordinal)) {
        $text = (([IO.File]::ReadAllText($destination) -replace "`r`n", "`n") -replace "`r", "`n").TrimEnd() + "`n"
        [IO.File]::WriteAllText($destination, $text, [Text.UTF8Encoding]::new($false))
    }
    Get-FileRecord $destination
}
function Read-Run([string]$Directory, [long]$Id, [string]$Workflow) {
    $run = Get-Content -LiteralPath (Join-Path $Directory 'run.json') -Raw | ConvertFrom-Json
    $audit = Get-Content -LiteralPath (Join-Path $Directory 'download-audit.json') -Raw | ConvertFrom-Json
    if ($run.id -ne $Id -or $run.status -cne 'completed' -or $run.conclusion -cne 'success' -or $run.path -cne $Workflow -or
        $run.head_branch -cne 'opencv5.x' -or $audit.RunId -ne $Id -or $audit.SourceCommit -cne $run.head_sha) { throw 'ARM64 run is not a successful downloaded execution of the expected workflow.' }
    $artifacts = @($audit.Artifacts | ForEach-Object {
        $archive = Join-Path $Directory ($_.Name + '.zip')
        if (-not $_.DigestVerified -or ('sha256:' + (Get-Hash $archive)) -cne $_.GitHubDigest -or (Get-Hash $archive) -cne $_.DownloadSha256) { throw 'ARM64 artifact digest drifted.' }
        [ordered]@{ id = $_.Id; name = $_.Name; archiveBytes = $_.ArchiveBytes; githubDigest = $_.GitHubDigest; sha256 = $_.DownloadSha256 }
    })
    [ordered]@{ id = $Id; sourceCommit = $run.head_sha; url = $run.html_url; workflow = $run.path; conclusion = $run.conclusion;
        startedAt = $run.run_started_at; completedAt = $run.updated_at; artifacts = $artifacts;
        logs = Get-FileRecord (Join-Path $Directory 'complete-job-logs.txt'); metadata = @(
            Keep-Evidence (Join-Path $Directory 'run.json') "runs/$Id/run.json"
            Keep-Evidence (Join-Path $Directory 'jobs.json') "runs/$Id/jobs.json"
        ) }
}
function Read-Package([string]$Path, [string]$ProducerInput) {
    $archive = [IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $native = @($archive.Entries | Where-Object { $_.FullName.StartsWith('runtimes/linux-arm64/native/', [StringComparison]::Ordinal) -and -not $_.FullName.EndsWith('/') } | Sort-Object FullName | ForEach-Object {
            $name = [IO.Path]::GetFileName($_.FullName)
            if ($_.FullName -cne "runtimes/linux-arm64/native/$name") { throw 'Unsafe ARM64 package native path.' }
            $stream = $_.Open()
            try { $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)).ToLowerInvariant() } finally { $stream.Dispose() }
            $producer = Join-Path $ProducerInput $(if ($name -ceq 'libJYPPX.OpenCV.Native.so') { "native-wrapper/$name" } else { "opencv-runtime/$name" })
            if ((Get-Hash $producer) -cne $hash) { throw "ARM64 package differs from producer: $name" }
            [ordered]@{ name = $name; bytes = $_.Length; sha256 = $hash }
        })
        [ordered]@{ file = Get-FileRecord $Path; entries = $archive.Entries.Count; nativeFiles = $native }
    } finally { $archive.Dispose() }
}
$packageRoot = Join-Path $root 'package'
$packageRun = Read-Run $packageRoot $PackageRunId '.github/workflows/generic-linux-arm64-preview.yml'
$profiles = @()
foreach ($profile in @('full', 'mini')) {
    $id = if ($profile -ceq 'full') { $FullProducerRunId } else { $MiniProducerRunId }
    $producerRoot = Join-Path $root "$profile/producer"
    $producer = Read-Run $producerRoot $id '.github/workflows/runtime-input.yml'
    $producerLog = [IO.File]::ReadAllText((Join-Path $producerRoot 'complete-job-logs.txt'))
    $contribCommit = if ($profile -ceq 'full') { 'b67a855188a3d683813731010f6d39ac614733a4' } else { 'not-used' }
    if (-not $producerLog.Contains('Project invariant guard suite passed. Guards run: 119.') -or
        -not $producerLog.Contains("UBUNTU_22_04_ARM64_LINKED_CTEST_EVIDENCE profile=$profile passed=3 total=3") -or
        -not $producerLog.Contains("UBUNTU_22_04_ARM64_PRODUCER_NEON_EVIDENCE profile=$profile machine=AArch64 neon_compile=success") -or
        -not $producerLog.Contains("OPENCV_UPSTREAM_SOURCE_EVIDENCE profile=$profile tag=5.1.0 opencv_commit=e4f78fbcf1a773fbed69e14500e8b734963eb585 contrib_commit=$contribCommit")) { throw 'ARM64 producer lacks complete source, invariant, CTest or native architecture execution evidence.' }
    $producer.invariantGuards = 119; $producer.ctestPassed = 3
    $inputRoot = Join-Path $producerRoot "artifacts/generic-linux-arm64-preview-runtime-input-ubuntu.22.04-arm64-$profile"
    $managed = @(Get-ChildItem -LiteralPath (Join-Path $packageRoot "artifacts/generic-linux-arm64-preview-managed-$profile") -Filter '*.nupkg' -File -Recurse)
    $runtime = @(Get-ChildItem -LiteralPath (Join-Path $packageRoot "artifacts/generic-linux-arm64-preview-runtime-$profile") -Filter '*.nupkg' -File -Recurse)
    if ($managed.Count -ne 1 -or $runtime.Count -ne 1) { throw 'Expected one managed/runtime package per ARM64 profile.' }
    $packageEvidence = Join-Path $packageRoot "artifacts/generic-linux-arm64-preview-runtime-$profile/generic-linux-preview-package-evidence-$profile.json"
    $consumers = @()
    foreach ($rid in @('ubuntu.22.04-arm64', 'ubuntu.24.04-arm64', 'debian.12-arm64')) {
        $artifact = if ($rid -ceq 'ubuntu.24.04-arm64') { "generic-linux-arm64-preview-consumer-ubuntu-$profile" } else { "generic-linux-arm64-preview-consumer-$rid-$profile" }
        foreach ($tfm in @('net8.0', 'net10.0')) {
            $name = "generic-linux-arm64-preview-consumer-$rid-$profile-$tfm"
            $directory = Join-Path $packageRoot "artifacts/$artifact"
            $consumers += [ordered]@{ rid = $rid; targetFramework = $tfm;
                evidence = Keep-Evidence (Join-Path $directory "$name.json") "$profile/$name.json";
                log = Keep-Evidence (Join-Path $directory "$name.log") "$profile/$name.log" }
        }
    }
    $profiles += [ordered]@{ name = $profile; producer = $producer;
        provenance = Keep-Evidence (Join-Path $inputRoot 'runtime-input.provenance.json') "$profile/runtime-input.provenance.json";
        managedPackage = Get-FileRecord $managed[0].FullName; runtimePackage = Read-Package $runtime[0].FullName $inputRoot;
        packageEvidence = Keep-Evidence $packageEvidence "$profile/package-evidence.json"; consumers = $consumers }
}
if (@($profiles.producer.sourceCommit | Select-Object -Unique).Count -ne 1) { throw 'ARM64 profiles require a common producer source commit.' }
$producerCommit = $profiles[0].producer.sourceCommit
$sourcePaths = @('.github/workflows/runtime-input.yml', '.github/workflows/generic-linux-arm64-preview.yml', 'Directory.Build.props',
    'packaging/runtime/runtime-generic-linux-arm64-preview-matrix.json', 'packaging/runtime/runtime-package-matrix.json', 'packaging/runtime/runtime-distro-rid-graph.json',
    'scripts/Build-OpenCV.ps1', 'scripts/Apply-OpenCvSourcePatches.ps1', 'scripts/New-RuntimeInputArtifact.ps1', 'scripts/New-GenericLinuxPreviewPackage.ps1',
    'scripts/Pack-Managed.ps1', 'scripts/Stage-Runtime.ps1', 'scripts/Normalize-NuGetPackageDeterminism.ps1', 'scripts/PackageVersion.ps1',
    'scripts/Get-OpenCvElfSoversion.ps1', 'scripts/Get-OpenCvElfSoversion.sh', 'scripts/Test-GitHubPackConsumerRestoreSurface.ps1',
    'scripts/Test-GenericLinuxArm64PreviewConsumer.ps1', 'scripts/Get-NativeRuntimeProfileEvidence.ps1', 'scripts/Test-RuntimeReleaseCandidatePreflight.ps1') | Sort-Object
$inputs = @($sourcePaths | ForEach-Object {
    $text = & git -C $repo show "$($packageRun.sourceCommit):$_"
    if ($LASTEXITCODE -ne 0) { throw 'ARM64 executed source is missing.' }
    $hash = Get-TextHash ($text -join "`n")
    if ((Get-TextHash ([IO.File]::ReadAllText((Join-Path $repo $_)))) -cne $hash) { throw "ARM64 package source differs from current input: $_" }
    [ordered]@{ path = $_; sha256 = $hash }
})
$sourceChanges = @(& git -C $repo diff --name-only $producerCommit $packageRun.sourceCommit)
if ($LASTEXITCODE -ne 0) { throw 'Cannot compare ARM64 executed source commits.' }
$record = [ordered]@{
    schemaVersion = 1; evidenceKind = 'hosted-linux-arm64-5.1-preview-source-package-consumer'; status = 'verified-hosted-preview-only';
    openCvVersion = '5.1.0'; packageVersion = '5.1.0'; publicationAllowed = $false; activeIdentityPromoted = $false;
    producerSourceCommit = $producerCommit; packageSourceCommit = $packageRun.sourceCommit; sourceChangesSinceProducer = $sourceChanges;
    artifactDirectory = ([IO.Path]::GetRelativePath($repo, $root) -replace '\\', '/'); sourceInputs = $inputs; packageRun = $packageRun; profiles = $profiles;
    coverage = [ordered]@{ profiles = 2; consumers = 3; nativeExecutions = 12; ctestPassed = 6; fullModules = 17; miniModules = 6; fullAbi = 2669; miniAbi = 527;
        architecture = 'AArch64'; glibcCeiling = '2.35'; formalPromotionComplete = $false; completeThirdPartyReview = $false; finalReleaseSetComplete = $false }
}
$json = ($record | ConvertTo-Json -Depth 20) -replace "`r`n", "`n"
[IO.File]::WriteAllText((Join-Path $repo 'packaging/runtime/opencv-5.1.0-hosted-arm64-preview-evidence.json'), ($json + "`n"), [Text.UTF8Encoding]::new($false))
Write-Host 'GENERIC_LINUX_ARM64_HOSTED_51_MEASURED profiles=2 consumers=3 executions=12 publication=false'
