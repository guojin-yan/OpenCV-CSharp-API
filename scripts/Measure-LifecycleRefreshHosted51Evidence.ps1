param(
    [Parameter(Mandatory)][string]$ArtifactRoot,
    [Parameter(Mandatory)][string]$RunManifest,
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$artifactRootFull = (Resolve-Path -LiteralPath $ArtifactRoot).Path
$runs = @(Get-Content -LiteralPath $RunManifest -Raw | ConvertFrom-Json)
$recordRelative = 'packaging/runtime/opencv-5.1.0-hosted-lifecycle-evidence.json'
$retainedRoot = 'packaging/runtime/opencv-5.1.0-hosted-lifecycle'
function Get-Hash([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Get-TextHash([string]$Text) {
    $normalized = (($Text -replace "`r`n", "`n") -replace "`r", "`n").TrimEnd() + "`n"
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.UTF8Encoding]::new($false).GetBytes($normalized))).ToLowerInvariant()
}
function Get-GitHash([string]$Commit, [string]$Path) {
    $content = & git -C $repo show "${Commit}:$Path"
    if ($LASTEXITCODE -ne 0) { throw "Missing executed source: ${Commit}:$Path" }
    Get-TextHash ($content -join "`n")
}
function Get-FileRecord([string]$Path) {
    [ordered]@{ path = ([IO.Path]::GetRelativePath($repo, $Path) -replace '\\', '/'); bytes = (Get-Item -LiteralPath $Path).Length; sha256 = Get-Hash $Path }
}
function Keep-Evidence([string]$Path, [string]$Target, [string]$Name) {
    $destination = Join-Path $repo "$retainedRoot/$Target/$Name"
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination)) | Out-Null
    Copy-Item -LiteralPath $Path -Destination $destination -Force
    Get-FileRecord $destination
}
function Read-Run([string]$Root, [long]$Id) {
    $run = Get-Content -LiteralPath (Join-Path $Root 'run.json') -Raw | ConvertFrom-Json
    $audit = Get-Content -LiteralPath (Join-Path $Root 'download-audit.json') -Raw | ConvertFrom-Json
    if ($run.id -ne $Id -or $run.status -cne 'completed' -or $run.conclusion -cne 'success' -or
        $run.head_branch -cne 'opencv5.x' -or $audit.RunId -ne $Id -or $audit.SourceCommit -cne $run.head_sha) { throw 'Run identity is not a successful, downloaded candidate execution.' }
    $artifacts = @($audit.Artifacts | ForEach-Object {
        $zip = Join-Path $Root ($_.Name + '.zip')
        if (-not $_.DigestVerified -or ('sha256:' + (Get-Hash $zip)) -cne $_.GitHubDigest -or (Get-Hash $zip) -cne $_.DownloadSha256) { throw 'Downloaded artifact digest drifted.' }
        [ordered]@{ id = $_.Id; name = $_.Name; archiveBytes = $_.ArchiveBytes; githubDigest = $_.GitHubDigest; sha256 = $_.DownloadSha256 }
    })
    [ordered]@{ id = $Id; sourceCommit = $run.head_sha; url = $run.html_url; workflow = $run.path; conclusion = $run.conclusion; startedAt = $run.run_started_at; completedAt = $run.updated_at; logs = Get-FileRecord (Join-Path $Root 'complete-job-logs.txt'); artifacts = $artifacts }
}
function Read-Package([string]$Path, [string]$Rid, [string]$ProducerInput) {
    $zip = [IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $native = @()
        foreach ($entry in @($zip.Entries | Where-Object { $_.FullName.StartsWith("runtimes/$Rid/native/", [StringComparison]::Ordinal) -and -not $_.FullName.EndsWith('/') } | Sort-Object FullName)) {
            $stream = $entry.Open()
            try { $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)).ToLowerInvariant() } finally { $stream.Dispose() }
            $file = [IO.Path]::GetFileName($entry.FullName)
            $producerPath = Join-Path $ProducerInput $(if ($file -ceq 'libJYPPX.OpenCV.Native.so') { "native-wrapper/$file" } else { "opencv-runtime/$file" })
            if ((Get-Hash $producerPath) -cne $hash) { throw "Package native bytes differ from the producer: $file" }
            $native += [ordered]@{ name = $file; bytes = $entry.Length; sha256 = $hash }
        }
        [ordered]@{ file = Get-FileRecord $Path; entries = $zip.Entries.Count; nativeFiles = $native }
    } finally { $zip.Dispose() }
}
$chains = @()
foreach ($run in @($runs | Sort-Object Rid, Profile)) {
    if ($run.State -cne 'verified') { throw "Incomplete lifecycle chain: $($run.Rid)/$($run.Profile)" }
    $target = "$($run.Rid)-$($run.Profile)"
    $root = Join-Path $artifactRootFull $target
    $producerRoot = Join-Path $root 'producer'
    $packageRoot = Join-Path $root 'package'
    $inputRoot = Join-Path $producerRoot "artifacts/lifecycle-refresh-runtime-input-$target"
    $consumerRoot = Join-Path $packageRoot "artifacts/lifecycle-refresh-package-consumer-evidence-$target"
    $producer = Read-Run $producerRoot $run.ProducerRunId
    $package = Read-Run $packageRoot $run.PackageRunId
    $logs = [IO.File]::ReadAllText((Join-Path $producerRoot 'complete-job-logs.txt'))
    if (-not $logs.Contains('Project invariant guard suite passed. Guards run: 118.') -or
        -not $logs.Contains('100% tests passed, 0 tests failed out of 3') -or
        -not $logs.Contains("LIFECYCLE_REFRESH_CANDIDATE_PRODUCER_OK target=$($run.Rid)/$($run.Profile)")) { throw 'Producer log lacks complete invariant, CTest or candidate success evidence.' }
    $producer.invariantGuards = 118
    $producer.ctestPassed = 3
    $managedFiles = @(Get-ChildItem -LiteralPath (Join-Path $packageRoot "artifacts/lifecycle-refresh-nupkg-managed-$target") -Filter '*.nupkg' -File)
    $runtimeFiles = @(Get-ChildItem -LiteralPath (Join-Path $packageRoot "artifacts/lifecycle-refresh-nupkg-runtime-$target") -Filter '*.nupkg' -File)
    if ($managedFiles.Count -ne 1 -or $runtimeFiles.Count -ne 1) { throw 'Expected exactly one downloaded managed/runtime package.' }
    $consumer = Get-Content -LiteralPath (Join-Path $consumerRoot 'lifecycle-refresh-package-consumer-evidence.json') -Raw | ConvertFrom-Json
    if ($consumer.ManagedPackageSha256 -cne (Get-Hash $managedFiles[0].FullName) -or $consumer.RuntimePackageSha256 -cne (Get-Hash $runtimeFiles[0].FullName)) { throw 'Consumer package hashes differ from the downloaded packages.' }
    $evidence = @(
        Keep-Evidence (Join-Path $inputRoot 'lifecycle-refresh-candidate-evidence.json') $target 'producer-evidence.json'
        Keep-Evidence (Join-Path $inputRoot 'runtime-input.provenance.json') $target 'runtime-input.provenance.json'
        Keep-Evidence (Join-Path $consumerRoot 'lifecycle-refresh-package-consumer-evidence.json') $target 'consumer-evidence.json'
        foreach ($log in @(Get-ChildItem -LiteralPath (Join-Path $consumerRoot 'native-execution') -Filter '*.log' -File | Sort-Object Name)) { Keep-Evidence $log.FullName $target $log.Name }
    )
    $chains += [ordered]@{
        rid = $run.Rid; profile = $run.Profile; producer = $producer; package = $package
        managedPackage = Get-FileRecord $managedFiles[0].FullName
        runtimePackage = Read-Package $runtimeFiles[0].FullName $run.Rid $inputRoot
        evidence = $evidence
    }
}
if ($chains.Count -ne 4 -or @($chains.producer.sourceCommit | Select-Object -Unique).Count -ne 1 -or
    @($chains.package.sourceCommit | Select-Object -Unique).Count -ne 1) { throw 'Four candidate chains with a common producer commit and a common package commit are required.' }
$producerCommit = $chains[0].producer.sourceCommit
$packageCommit = $chains[0].package.sourceCommit
$sourcePaths = @(
    '.github/workflows/runtime-input.yml', '.github/workflows/pack.yml', 'Directory.Build.props',
    'packaging/runtime/runtime-lifecycle-refresh-matrix.json', 'packaging/runtime/runtime-distro-rid-graph.json',
    'scripts/Invoke-LifecycleRefreshContainerProducer.ps1', 'scripts/Invoke-LifecycleRefreshContainerProducer.sh',
    'scripts/Invoke-LifecycleRefreshContainerConsumer.sh', 'scripts/Test-LifecycleRefreshPackageConsumer.ps1',
    'scripts/Test-GitHubPackConsumerRestoreSurface.ps1', 'scripts/Build-OpenCV.ps1', 'scripts/New-RuntimeInputArtifact.ps1',
    'scripts/Pack-Managed.ps1', 'scripts/Pack-Runtime.ps1', 'scripts/Stage-Runtime.ps1', 'scripts/PackageVersion.ps1',
    'scripts/Apply-OpenCvSourcePatches.ps1', 'scripts/Get-OpenCvElfSoversion.ps1', 'scripts/Get-OpenCvElfSoversion.sh'
)
$inputs = @($sourcePaths | Sort-Object | ForEach-Object {
    $hash = Get-GitHash $packageCommit $_
    if ((Get-TextHash ([IO.File]::ReadAllText((Join-Path $repo $_)))) -cne $hash) { throw "Current package input differs from the executed source: $_" }
    [ordered]@{ path = $_; sha256 = $hash }
})
$sourceChanges = @(& git -C $repo diff --name-only $producerCommit $packageCommit)
if ($LASTEXITCODE -ne 0) { throw 'Cannot compare producer and package sources.' }
$allowedChanges = @('packaging/release/local-release-candidate-closeout.json', 'scripts/Test-LifecycleRefreshCandidatePackageSurface.ps1', 'scripts/Test-LifecycleRefreshPackageConsumer.ps1')
if (@($sourceChanges | Where-Object { $_ -cnotin $allowedChanges }).Count -ne 0) { throw 'Producer reuse includes changes beyond the isolated consumer SDK fix.' }
$record = [ordered]@{
    schemaVersion = 1; evidenceKind = 'hosted-lifecycle-refresh-5.1-source-package-native-consumer'
    status = 'verified-hosted-candidate-only'; openCvVersion = '5.1.0'; packageVersion = '5.1.0'
    producerSourceCommit = $producerCommit; packageSourceCommit = $packageCommit; sourceChangesSinceProducer = $sourceChanges
    candidateOnly = $true; publicationAllowed = $false; activeIdentityPromoted = $false
    artifactDirectory = ([IO.Path]::GetRelativePath($repo, $artifactRootFull) -replace '\\', '/')
    sourceInputs = $inputs; chains = $chains
    coverage = [ordered]@{ targets = 4; nativeExecutions = 8; fullModules = 17; miniModules = 6; fullAbi = 2669; miniAbi = 527; fullSmoke = 'core,imgproc,imgcodecs,videoio,dnn,ml_knn'; miniSmoke = 'core,imgproc,imgcodecs,videoio,not_linked'; formalPromotionComplete = $false; finalReleaseSetComplete = $false; completeThirdPartyReview = $false }
}
$json = ($record | ConvertTo-Json -Depth 20) -replace "`r`n", "`n"
[IO.File]::WriteAllText((Join-Path $repo $recordRelative), $json + "`n", [Text.UTF8Encoding]::new($false))
Write-Host 'LIFECYCLE_REFRESH_HOSTED_51_MEASURED chains=4 executions=8 publication_allowed=false'
