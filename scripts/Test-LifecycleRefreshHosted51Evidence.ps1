param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path,
    [switch]$RequireArtifacts
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'HistoricalBuild51.Common.ps1')
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$recordPath = Join-Path $repo 'packaging/runtime/opencv-5.1.0-hosted-lifecycle-evidence.json'
$schemaPath = Join-Path $repo 'packaging/runtime/opencv-5.1.0-hosted-lifecycle-evidence.schema.json'
if (-not (Test-Json -LiteralPath $recordPath -SchemaFile $schemaPath -ErrorAction Stop)) { throw 'Hosted lifecycle evidence failed JSON Schema validation.' }
$matrix = Get-Content -LiteralPath (Join-Path $repo 'packaging/runtime/runtime-lifecycle-refresh-matrix.json') -Raw | ConvertFrom-Json
function Assert-True([bool]$Condition, [string]$Issue) { if (-not $Condition) { throw $Issue } }
function Get-Hash([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Get-TextHash([string]$Text) {
    $normalized = (($Text -replace "`r`n", "`n") -replace "`r", "`n").TrimEnd() + "`n"
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.UTF8Encoding]::new($false).GetBytes($normalized))).ToLowerInvariant()
}
function Assert-ArtifactFile($File) {
    $path = [IO.Path]::GetFullPath((Join-Path $repo $File.path))
    Assert-True ($path.StartsWith($repo + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) 'Artifact path escaped the repository.'
    Assert-True ((Get-Item -LiteralPath $path).Length -eq $File.bytes -and (Get-Hash $path) -ceq $File.sha256) 'Artifact bytes or hash drifted.'
}
function Test-Record($Record, [bool]$CheckArtifacts) {
    Assert-True ($Record.schemaVersion -eq 1 -and $Record.evidenceKind -ceq 'hosted-lifecycle-refresh-5.1-source-package-native-consumer' -and
        $Record.status -ceq 'verified-hosted-candidate-only' -and $Record.openCvVersion -ceq '5.1.0' -and $Record.packageVersion -ceq '5.1.0') 'Hosted lifecycle evidence identity drifted.'
    Assert-True ($Record.candidateOnly -and -not $Record.publicationAllowed -and -not $Record.activeIdentityPromoted -and
        -not $Record.coverage.formalPromotionComplete -and -not $Record.coverage.finalReleaseSetComplete -and -not $Record.coverage.completeThirdPartyReview) 'Candidate evidence cannot authorize promotion or publication.'
    Assert-True ($Record.coverage.targets -eq 4 -and $Record.coverage.nativeExecutions -eq 8 -and $Record.coverage.fullModules -eq 17 -and $Record.coverage.miniModules -eq 6 -and
        $Record.coverage.fullAbi -eq 2669 -and $Record.coverage.miniAbi -eq 527 -and $Record.coverage.fullSmoke -ceq 'core,imgproc,imgcodecs,videoio,dnn,ml_knn' -and
        $Record.coverage.miniSmoke -ceq 'core,imgproc,imgcodecs,videoio,not_linked') 'Candidate native coverage drifted.'
    Assert-True ($Record.producerSourceCommit -match '^[0-9a-f]{40}$' -and $Record.packageSourceCommit -match '^[0-9a-f]{40}$' -and
        $Record.artifactDirectory -ceq "artifacts/opencv-5.1.0-hosted-lifecycle/$($Record.producerSourceCommit)") 'Candidate source/artifact identity drifted.'
    & git -C $repo merge-base --is-ancestor $Record.producerSourceCommit $Record.packageSourceCommit 2>$null
    Assert-True ($LASTEXITCODE -eq 0) 'Producer source is not an ancestor of package source.'
    & git -C $repo merge-base --is-ancestor $Record.packageSourceCommit HEAD 2>$null
    Assert-True ($LASTEXITCODE -eq 0) 'Candidate package source is not an ancestor of HEAD.'
    $sourceChanges = @(& git -C $repo diff --name-only $Record.producerSourceCommit $Record.packageSourceCommit)
    Assert-True ($LASTEXITCODE -eq 0 -and ($sourceChanges -join '|') -ceq ($Record.sourceChangesSinceProducer -join '|') -and
        @($sourceChanges | Where-Object { $_ -cnotin @('packaging/release/local-release-candidate-closeout.json', 'scripts/Test-LifecycleRefreshCandidatePackageSurface.ps1', 'scripts/Test-LifecycleRefreshPackageConsumer.ps1') }).Count -eq 0) 'Producer reuse contains an unverified source change.'
    $expectedInputs = @('.github/workflows/pack.yml', '.github/workflows/runtime-input.yml', 'Directory.Build.props',
        'packaging/runtime/runtime-distro-rid-graph.json', 'packaging/runtime/runtime-lifecycle-refresh-matrix.json',
        'scripts/Apply-OpenCvSourcePatches.ps1', 'scripts/Build-OpenCV.ps1', 'scripts/Get-OpenCvElfSoversion.ps1', 'scripts/Get-OpenCvElfSoversion.sh',
        'scripts/Invoke-LifecycleRefreshContainerConsumer.sh', 'scripts/Invoke-LifecycleRefreshContainerProducer.ps1', 'scripts/Invoke-LifecycleRefreshContainerProducer.sh',
        'scripts/New-RuntimeInputArtifact.ps1', 'scripts/Pack-Managed.ps1', 'scripts/Pack-Runtime.ps1', 'scripts/PackageVersion.ps1',
        'scripts/Stage-Runtime.ps1', 'scripts/Test-GitHubPackConsumerRestoreSurface.ps1', 'scripts/Test-LifecycleRefreshPackageConsumer.ps1') | Sort-Object
    Assert-True (($Record.sourceInputs.path -join '|') -ceq ($expectedInputs -join '|')) 'Candidate build/consumer source input scope drifted.'
    foreach ($inputFile in $Record.sourceInputs) {
        $executedSource = & git -C $repo show "$($Record.packageSourceCommit):$($inputFile.path)"
        Assert-True ($LASTEXITCODE -eq 0 -and (Get-TextHash ($executedSource -join "`n")) -ceq $inputFile.sha256) 'Candidate source input differs from its executed commit.'
        $currentSource = [IO.File]::ReadAllText((Join-Path $repo $inputFile.path))
        if ($inputFile.path -ceq '.github/workflows/runtime-input.yml') {
            # Preserve the executed whole-file hash. The two separate generic jobs
            # do not execute either lifecycle candidate producer.
            $scopePattern = '(?ms)^  (?:produce|produce-container):\r?\n.*?(?=^  [a-z][a-z0-9-]*:\r?$|\z)'
            Assert-True ([regex]::Matches($currentSource, $scopePattern).Count -eq 2 -and
                [regex]::Matches(($executedSource -join "`n"), $scopePattern).Count -eq 2) 'Generic producer scope is missing or ambiguous.'
            Assert-True ((Get-TextHash ($currentSource -replace $scopePattern, '')) -ceq
                (Get-TextHash (($executedSource -join "`n") -replace $scopePattern, ''))) 'Candidate workflow scope requires fresh hosted evidence.'
        } elseif ($inputFile.path -ceq '.github/workflows/pack.yml') {
            # Independent generic consumers do not package or consume lifecycle
            # candidates. Keep all lifecycle jobs and the executed full hash bound.
            $scopePattern = '(?ms)^  verify-generic-linux-preview-(?:ubuntu|debian|fedora):\r?\n.*?(?=^  [a-z][a-z0-9-]*:\r?$|\z)'
            Assert-True ([regex]::Matches($currentSource, $scopePattern).Count -eq 3 -and
                [regex]::Matches(($executedSource -join "`n"), $scopePattern).Count -eq 3 -and
                (Get-TextHash ($currentSource -replace $scopePattern, '')) -ceq
                (Get-TextHash (($executedSource -join "`n") -replace $scopePattern, ''))) 'Candidate package workflow scope requires fresh hosted evidence.'
        } else {
            Assert-Reviewed51HistoricalText $repo $inputFile.path ($executedSource -join "`n")
        }
    }
    $keys = @($Record.chains | ForEach-Object { "$($_.rid)/$($_.profile)" })
    Assert-True (($keys -join '|') -ceq 'alpine.3.23-x64/full|alpine.3.23-x64/mini|fedora.44-x64/full|fedora.44-x64/mini') 'Candidate evidence must close all four unique chains.'
    $runIds = [Collections.Generic.HashSet[long]]::new()
    $artifactIds = [Collections.Generic.HashSet[long]]::new()
    foreach ($chain in $Record.chains) {
        $target = "$($chain.rid)-$($chain.profile)"
        $row = @($matrix.rids | Where-Object rid -CEQ $chain.rid)[0]
        $profile = @($matrix.profiles | Where-Object name -CEQ $chain.profile)[0]
        $full = $chain.profile -ceq 'full'
        $moduleCount = if ($full) { 17 } else { 6 }
        $abiCount = if ($full) { 2669 } else { 527 }
        $sourceCount = if ($full) { 49 } else { 9 }
        foreach ($role in @('producer', 'package')) {
            $run = $chain.$role
            $workflow = if ($role -ceq 'producer') { '.github/workflows/runtime-input.yml' } else { '.github/workflows/pack.yml' }
            $sourceCommit = if ($role -ceq 'producer') { $Record.producerSourceCommit } else { $Record.packageSourceCommit }
            Assert-True ($run.id -gt 0 -and $runIds.Add([long]$run.id) -and $run.conclusion -ceq 'success' -and $run.sourceCommit -ceq $sourceCommit -and
                $run.url -ceq "https://github.com/guojin-yan/OpenCV-CSharp-API/actions/runs/$($run.id)" -and $run.workflow -ceq $workflow) 'Candidate producer/package run binding drifted.'
            $expectedNames = if ($role -ceq 'producer') { @("lifecycle-refresh-runtime-input-$target") } else {
                @("lifecycle-refresh-nupkg-managed-$target", "lifecycle-refresh-nupkg-runtime-$target", "lifecycle-refresh-package-consumer-evidence-$target")
            }
            Assert-True ((@($run.artifacts.name | Sort-Object) -join '|') -ceq (@($expectedNames | Sort-Object) -join '|')) 'Candidate artifact closure drifted.'
            foreach ($artifact in $run.artifacts) {
                Assert-True ($artifact.id -gt 0 -and $artifactIds.Add([long]$artifact.id) -and $artifact.archiveBytes -gt 0 -and
                    $artifact.sha256 -match '^[0-9a-f]{64}$' -and $artifact.githubDigest -ceq ('sha256:' + $artifact.sha256)) 'Candidate GitHub/download artifact digest binding drifted.'
                if ($CheckArtifacts) {
                    $archive = Join-Path (Split-Path -Parent (Join-Path $repo $run.logs.path)) ($artifact.name + '.zip')
                    Assert-True ((Get-Item -LiteralPath $archive).Length -eq $artifact.archiveBytes -and (Get-Hash $archive) -ceq $artifact.sha256) 'Original GitHub artifact archive drifted.'
                }
            }
            if ($CheckArtifacts) { Assert-ArtifactFile $run.logs }
        }
        Assert-True ($chain.producer.invariantGuards -eq 118 -and $chain.producer.ctestPassed -eq 3) 'Candidate producer validation is incomplete.'
        $names = @('producer-evidence.json', 'runtime-input.provenance.json', 'consumer-evidence.json', 'container-toolchain.log', 'native-consumer-net8.0.log', 'native-consumer-net10.0.log', 'package-elf.log')
        $expectedPaths = @($names | ForEach-Object { "packaging/runtime/opencv-5.1.0-hosted-lifecycle/$target/$_" } | Sort-Object)
        Assert-True ((@($chain.evidence.path | Sort-Object) -join '|') -ceq ($expectedPaths -join '|')) 'Retained candidate evidence closure drifted.'
        foreach ($file in $chain.evidence) { Assert-ArtifactFile $file }
        $base = Join-Path $repo "packaging/runtime/opencv-5.1.0-hosted-lifecycle/$target"
        $producer = Get-Content -LiteralPath (Join-Path $base 'producer-evidence.json') -Raw | ConvertFrom-Json
        $input = Get-Content -LiteralPath (Join-Path $base 'runtime-input.provenance.json') -Raw | ConvertFrom-Json
        $consumer = Get-Content -LiteralPath (Join-Path $base 'consumer-evidence.json') -Raw | ConvertFrom-Json
        $repoDigest = ($row.producer.containerImage -replace ':[^/:@]+@', '@')
        Assert-True ($producer.Status -ceq 'candidate-only' -and -not $producer.PublicationAllowed -and $producer.Rid -ceq $chain.rid -and
            $producer.RuntimeProfile -ceq $chain.profile -and $producer.OpenCvVersion -ceq '5.1.0' -and
            $producer.ContainerImage -ceq $row.producer.containerImage -and $producer.ContainerImageDigest -ceq $repoDigest -and
            $producer.RuntimeInputProvenanceSha256 -ceq (Get-Hash (Join-Path $base 'runtime-input.provenance.json'))) 'Producer provenance/image binding drifted.'
        Assert-True (-not $input.SyntheticRuntimeInputs -and $input.Rid -ceq $chain.rid -and $input.RuntimeProfile -ceq $chain.profile -and
            $input.OpenCvVersion -ceq '5.1.0' -and $input.NativeWrapperSourceCount -eq $sourceCount -and $input.NativeAbiFunctionCount -eq $abiCount -and
            @($input.NativeLoaderFiles).Count -eq 1 -and @($input.RuntimeFiles).Count -eq 3 * $moduleCount -and
            ($input.RequiredModules -join '|') -ceq ($profile.modules -join '|') -and $input.BuildList -ceq $profile.buildList -and
            $input.ContainerImage -ceq $producer.ContainerImage -and $input.ContainerImageDigest -ceq $repoDigest -and
            $input.ElfAuditEvidence.Contains("files=$($moduleCount+1) runtime_files=$($moduleCount*3+1) machine=X86-64 origin=$($moduleCount+1) producer_paths=0 direct_opencv=$moduleCount missing_dependencies=0")) 'Producer native/profile evidence drifted.'
        Assert-True ($consumer.EvidenceKind -ceq 'lifecycle-refresh-package-consumer-native-execution' -and $consumer.SourceCommit -ceq $Record.packageSourceCommit -and
            $consumer.Rid -ceq $chain.rid -and $consumer.RuntimeProfile -ceq $chain.profile -and $consumer.OpenCvVersion -ceq '5.1.0' -and $consumer.PackageVersion -ceq '5.1.0.0' -and
            [long]$consumer.ProducerRunId -eq $chain.producer.id -and [long]$consumer.PackageRunId -eq $chain.package.id -and
            $consumer.ConsumerContainerImage -ceq $row.producer.containerImage -and @($consumer.ConsumerContainerRepoDigests) -ccontains $repoDigest -and
            $consumer.NativeSmokeCompiled -and $consumer.NativeSmokeExecuted -and $consumer.NativeElfAuditSucceeded -and -not $consumer.PublicationAllowed -and
            ($consumer.ConsumerTargetFrameworks -join '|') -ceq 'net8.0|net10.0') 'Consumer execution, run or image binding drifted.'
        Assert-True ($consumer.ManagedPackageSha256 -ceq $chain.managedPackage.sha256 -and $consumer.RuntimePackageSha256 -ceq $chain.runtimePackage.file.sha256) 'Consumer package hash binding drifted.'
        foreach ($log in $consumer.ExecutionLogs) {
            Assert-True ($names -ccontains $log.Path -and (Get-Hash (Join-Path $base $log.Path)) -ceq $log.Sha256) 'Native execution log hash drifted.'
        }
        Assert-True ((@($consumer.ExecutionLogs.Path | Sort-Object) -join '|') -ceq 'container-toolchain.log|native-consumer-net10.0.log|native-consumer-net8.0.log|package-elf.log') 'Consumer execution log closure drifted.'
        foreach ($tfm in @('net8.0', 'net10.0')) {
            $log = [IO.File]::ReadAllText((Join-Path $base "native-consumer-$tfm.log"))
            $smoke = if ($full) { $Record.coverage.fullSmoke } else { $Record.coverage.miniSmoke }
            Assert-True ($log.Contains("TARGETED_NATIVE_SMOKE_OK $smoke profile=$($chain.profile)") -and $log.Contains('GitHub pack consumer restore guard passed.')) 'Native execution success marker is missing.'
            $sdkMajor = if ($tfm -ceq 'net8.0') { 8 } else { 10 }
            Assert-True ($log.Contains("LIFECYCLE_REFRESH_CONSUMER_SDK framework=$tfm sdk=$sdkMajor.")) 'Consumer execution lacks the matching SDK selection.'
        }
        $elf = [IO.File]::ReadAllText((Join-Path $base 'package-elf.log'))
        Assert-True ($elf.Contains("LIFECYCLE_REFRESH_CONSUMER_ELF_OK profile=$($chain.profile) files=$($moduleCount+1)") -and $elf.Contains('producer_paths=0') -and $elf.Contains('missing_dependencies=0')) 'Consumer ELF audit is incomplete.'
        $expectedNativeNames = @('libJYPPX.OpenCV.Native.so') + @($profile.modules | ForEach-Object { "libopencv_$_.so"; "libopencv_$_.so.501"; "libopencv_$_.so.5.1.0" })
        Assert-True ((@($chain.runtimePackage.nativeFiles.name | Sort-Object) -join '|') -ceq (@($expectedNativeNames | Sort-Object) -join '|')) 'Packaged native closure drifted.'
        foreach ($file in $chain.runtimePackage.nativeFiles) { Assert-True ($file.bytes -gt 0 -and $file.sha256 -match '^[0-9a-f]{64}$') 'Packaged native file evidence is invalid.' }
        if ($CheckArtifacts) {
            Assert-ArtifactFile $chain.managedPackage
            Assert-ArtifactFile $chain.runtimePackage.file
            $archive = [IO.Compression.ZipFile]::OpenRead((Join-Path $repo $chain.runtimePackage.file.path))
            try {
                foreach ($file in $chain.runtimePackage.nativeFiles) {
                    $entry = $archive.GetEntry("runtimes/$($chain.rid)/native/$($file.name)")
                    Assert-True ($null -ne $entry -and $entry.Length -eq $file.bytes) 'Packaged native entry is missing or its size drifted.'
                    $stream = $entry.Open()
                    try { $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)).ToLowerInvariant() } finally { $stream.Dispose() }
                    $producerDirectory = Join-Path $repo "$($Record.artifactDirectory)/$target/producer/artifacts/lifecycle-refresh-runtime-input-$target"
                    $producerFile = Join-Path $producerDirectory $(if ($file.name -ceq 'libJYPPX.OpenCV.Native.so') { "native-wrapper/$($file.name)" } else { "opencv-runtime/$($file.name)" })
                    Assert-True ($hash -ceq $file.sha256 -and (Get-Hash $producerFile) -ceq $file.sha256) 'Packaged native entry differs from its recorded hash or original producer.'
                }
            } finally { $archive.Dispose() }
            $logs = [IO.File]::ReadAllText((Join-Path $repo $chain.producer.logs.path))
            Assert-True ($logs.Contains('Project invariant guard suite passed. Guards run: 118.') -and $logs.Contains('100% tests passed, 0 tests failed out of 3')) 'Original producer validation logs drifted.'
        }
    }
}
$record = Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json
Test-Record $record $RequireArtifacts.IsPresent
$fixtures = @(
    { param($r) $r.publicationAllowed = $true },
    { param($r) $r.activeIdentityPromoted = $true },
    { param($r) $r.coverage.formalPromotionComplete = $true },
    { param($r) $r.coverage.finalReleaseSetComplete = $true },
    { param($r) $r.coverage.completeThirdPartyReview = $true },
    { param($r) $r.chains = @($r.chains | Select-Object -Skip 1) },
    { param($r) $r.chains[0].package.sourceCommit = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' },
    { param($r) $r.chains[0].package.id = $r.chains[0].producer.id },
    { param($r) $r.chains[0].producer.invariantGuards = 117 },
    { param($r) $r.chains[0].producer.artifacts[0].githubDigest = 'sha256:' + ('0' * 64) },
    { param($r) $r.chains[0].runtimePackage.file.sha256 = '0' * 64 },
    { param($r) $r.chains[0].runtimePackage.nativeFiles = @($r.chains[0].runtimePackage.nativeFiles | Select-Object -Skip 1) },
    { param($r) $r.chains[0].evidence[0].sha256 = '0' * 64 },
    { param($r) $r.sourceInputs[0].sha256 = '0' * 64 },
    { param($r) $r.sourceChangesSinceProducer = @('native/changed.cpp') }
)
foreach ($action in $fixtures) {
    $fixture = $record | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    & $action $fixture
    $rejected = $false
    try { Test-Record $fixture $false } catch { $rejected = $true }
    Assert-True $rejected 'A mutated hosted lifecycle record was accepted.'
}
Write-Host "LIFECYCLE_REFRESH_HOSTED_51_OK targets=4 executions=8 negative_fixtures=$($fixtures.Count) artifact_checks=$($RequireArtifacts.IsPresent) active_promotion=false publication=false"
