param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path,
    [switch]$RequireArtifacts
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'HistoricalBuild51.Common.ps1')
. (Join-Path $PSScriptRoot 'RuntimeInput51History.Common.ps1')
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$recordPath = Join-Path $repo 'packaging/runtime/opencv-5.1.0-hosted-x64-preview-evidence.json'
$schemaPath = Join-Path $repo 'packaging/runtime/opencv-5.1.0-hosted-x64-preview-evidence.schema.json'
if (-not (Test-Json -LiteralPath $recordPath -SchemaFile $schemaPath -ErrorAction Stop)) { throw 'Hosted x64 evidence failed JSON Schema validation.' }
$matrix = Get-Content -LiteralPath (Join-Path $repo 'packaging/runtime/runtime-generic-linux-preview-matrix.json') -Raw | ConvertFrom-Json
function Assert-True([bool]$Condition, [string]$Issue) { if (-not $Condition) { throw $Issue } }
function Get-Hash([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Get-TextHash([string]$Text) {
    $normalized = (($Text -replace "`r`n", "`n") -replace "`r", "`n").TrimEnd() + "`n"
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($normalized))).ToLowerInvariant()
}
function Assert-File($File) {
    $path = [IO.Path]::GetFullPath((Join-Path $repo $File.path))
    Assert-True ($path.StartsWith($repo + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) 'x64 evidence path escaped the repository.'
    Assert-True ((Get-Item -LiteralPath $path).Length -eq $File.bytes -and (Get-Hash $path) -ceq $File.sha256) "x64 evidence bytes drifted: $($File.path)"
}
function Test-Record($Record, [bool]$Artifacts) {
    Assert-True ($Record.schemaVersion -eq 1 -and $Record.evidenceKind -ceq 'hosted-linux-x64-5.1-preview-source-package-consumer' -and
        $Record.status -ceq 'verified-hosted-preview-only' -and $Record.openCvVersion -ceq '5.1.0' -and $Record.packageVersion -ceq '5.1.0' -and
        -not $Record.publicationAllowed -and -not $Record.activeIdentityPromoted) 'x64 preview identity or publication boundary drifted.'
    $expectedCoverage = '{"profiles":2,"consumers":3,"nativeExecutions":12,"ctestPassed":6,"fullModules":17,"miniModules":6,"fullAbi":2669,"miniAbi":527,"architecture":"X86-64","glibcCeiling":"2.35","formalPromotionComplete":false,"completeThirdPartyReview":false,"finalReleaseSetComplete":false}' | ConvertFrom-Json
    foreach ($field in $expectedCoverage.PSObject.Properties) { Assert-True ($Record.coverage.($field.Name) -ceq $field.Value) "x64 coverage drifted: $($field.Name)" }
    Assert-True ($Record.artifactDirectory -ceq "artifacts/opencv-5.1.0-hosted-x64-preview/$($Record.producerSourceCommit)") 'x64 artifact root identity drifted.'
    foreach ($revision in @($Record.producerSourceCommit, $Record.packageSourceCommit)) {
        & git -C $repo merge-base --is-ancestor $revision HEAD 2>$null
        Assert-True ($LASTEXITCODE -eq 0) 'x64 executed source is not an ancestor of HEAD.'
    }
    & git -C $repo merge-base --is-ancestor $Record.producerSourceCommit $Record.packageSourceCommit 2>$null
    Assert-True ($LASTEXITCODE -eq 0) 'x64 package source does not descend from its producer.'
    $changes = @(& git -C $repo diff --name-only $Record.producerSourceCommit $Record.packageSourceCommit)
    Assert-True ($LASTEXITCODE -eq 0 -and ($changes -join '|') -ceq ($Record.sourceChangesSinceProducer -join '|')) 'x64 producer reuse source change list drifted.'
    $allowed = @('.github/workflows/pack.yml', 'compatibility/v5.1.0-change-ledger.json',
        'scripts/Test-GenericLinuxHosted51Consumer.ps1', 'scripts/Test-GenericLinuxPreviewPackageSurface.ps1',
        'scripts/Test-LifecycleRefreshHosted51Evidence.ps1', 'scripts/Test-OpenCvElfSonameSurface.ps1',
        'scripts/Test-RuntimeAvailabilityWorkflowReleaseSurface.ps1', 'scripts/New-ReleaseCandidateFinalCloseout.ps1',
        'scripts/Test-ReleaseCandidateFinalCloseout.ps1', 'packaging/release/local-release-candidate-closeout.json')
    Assert-True (@($changes | Where-Object { $_ -cnotin $allowed }).Count -eq 0) 'x64 producer reuse changed a native build input.'
    $nativeScopes = @('src', 'Directory.Build.props', 'LICENSE', 'nuget', 'packaging/runtime/JYPPX.OpenCV.runtime', 'packaging/runtime/patches')
    Assert-Reviewed51HistoricalScope $repo $Record.packageSourceCommit $nativeScopes
    $expectedInputs = @('.github/workflows/runtime-input.yml', '.github/workflows/pack.yml', 'Directory.Build.props',
        'packaging/runtime/runtime-generic-linux-preview-matrix.json', 'packaging/runtime/runtime-package-matrix.json', 'packaging/runtime/runtime-distro-rid-graph.json',
        'scripts/Build-OpenCV.ps1', 'scripts/Apply-OpenCvSourcePatches.ps1', 'scripts/New-RuntimeInputArtifact.ps1', 'scripts/New-GenericLinuxPreviewPackage.ps1',
        'scripts/Pack-Managed.ps1', 'scripts/Stage-Runtime.ps1', 'scripts/Normalize-NuGetPackageDeterminism.ps1', 'scripts/PackageVersion.ps1',
        'scripts/Get-OpenCvElfSoversion.ps1', 'scripts/Get-OpenCvElfSoversion.sh', 'scripts/Test-GitHubPackConsumerRestoreSurface.ps1',
        'scripts/Test-GenericLinuxHosted51Consumer.ps1', 'scripts/Get-NativeRuntimeProfileEvidence.ps1', 'scripts/Test-RuntimeReleaseCandidatePreflight.ps1') | Sort-Object
    Assert-True (($Record.sourceInputs.path -join '|') -ceq ($expectedInputs -join '|')) 'x64 source input scope drifted.'
    foreach ($inputFile in $Record.sourceInputs) {
        $executed = & git -C $repo show "$($Record.packageSourceCommit):$($inputFile.path)"
        Assert-True ($LASTEXITCODE -eq 0 -and (Get-TextHash ($executed -join "`n")) -ceq $inputFile.sha256) 'x64 executed source input hash drifted.'
        if ($inputFile.path -ceq '.github/workflows/runtime-input.yml') {
            # Keep every executed Linux step; Android has its own source audit.
            Assert-51RuntimeInputHistory ([IO.File]::ReadAllText((Join-Path $repo $inputFile.path))) ($executed -join "`n")
        } else {
            Assert-Reviewed51HistoricalText $repo $inputFile.path ($executed -join "`n")
        }
    }
    Assert-True (($Record.profiles.name -join '|') -ceq 'full|mini') 'x64 evidence requires both unique profiles.'
    $runs = @($Record.packageRun) + @($Record.profiles.producer)
    Assert-True (@($runs.id | Select-Object -Unique).Count -eq 3) 'x64 producer/package runs are not independent.'
    $artifactIds = [Collections.Generic.HashSet[long]]::new()
    foreach ($run in $runs) {
        Assert-True ($run.conclusion -ceq 'success' -and $run.url -ceq "https://github.com/guojin-yan/OpenCV-CSharp-API/actions/runs/$($run.id)") 'x64 hosted run identity drifted.'
        foreach ($file in $run.metadata) { Assert-File $file }
        $raw = Get-Content -LiteralPath (Join-Path $repo $run.metadata[0].path) -Raw | ConvertFrom-Json
        $jobs = Get-Content -LiteralPath (Join-Path $repo $run.metadata[1].path) -Raw | ConvertFrom-Json
        Assert-True ($raw.id -eq $run.id -and $raw.head_sha -ceq $run.sourceCommit -and $raw.conclusion -ceq 'success' -and
            $raw.path -ceq $run.workflow -and $raw.head_branch -ceq 'opencv5.x' -and
            $jobs.total_count -ge 7 -and
            $jobs.jobs.Count -eq $jobs.total_count -and
            @($jobs.jobs | Where-Object { $_.conclusion -cnotin @('success', 'skipped') -or $_.run_id -ne $run.id -or $_.head_sha -cne $run.sourceCommit }).Count -eq 0) 'x64 retained hosted run metadata drifted.'
        if ($run.workflow -ceq '.github/workflows/runtime-input.yml') {
            Assert-True ($jobs.total_count -eq 7) 'x64 producer metadata is incomplete.'
            $nativeJob = @($jobs.jobs | Where-Object { $_.name -match '^produce \(ubuntu\.22\.04-x64, (full|mini), ubuntu-22\.04\)$' })
            Assert-True ($nativeJob.Count -eq 1 -and $nativeJob[0].conclusion -ceq 'success') 'x64 producer did not execute its native job.'
            foreach ($name in @('Check project invariants', 'Verify selected upstream source revisions', 'Build OpenCV runtime', 'Build linked native wrapper', 'Test linked native wrapper', 'Audit generic Linux preview ELF dependency policy')) {
                $steps = @($nativeJob[0].steps | Where-Object name -CEQ $name)
                Assert-True ($steps.Count -eq 1 -and $steps[0].conclusion -ceq 'success') 'x64 native producer step did not succeed.'
            }
        } else {
            $consumerJobs = @($jobs.jobs | Where-Object { $_.name -match '^verify-generic-linux-preview-(ubuntu|debian|fedora) \(' })
            Assert-True ($consumerJobs.Count -eq 6 -and @($consumerJobs | Where-Object conclusion -CNE 'success').Count -eq 0) 'x64 hosted consumers did not all succeed.'
            foreach ($job in $consumerJobs) {
                $steps = @($job.steps | Where-Object { $_.name -match '^Restore, build, and run (Ubuntu 22\.04|Debian 12|Fedora 40) preview consumer$' })
                Assert-True ($steps.Count -eq 1 -and $steps[0].conclusion -ceq 'success') 'x64 hosted consumer step did not succeed.'
            }
        }
        foreach ($artifact in $run.artifacts) {
            Assert-True ($artifact.id -gt 0 -and $artifactIds.Add([long]$artifact.id) -and $artifact.githubDigest -ceq ('sha256:' + $artifact.sha256)) 'x64 GitHub artifact digest binding drifted.'
            if ($Artifacts) {
                $directory = [IO.Path]::GetDirectoryName((Join-Path $repo $run.logs.path))
                $archive = Join-Path $directory ($artifact.name + '.zip')
                Assert-True ((Get-Item -LiteralPath $archive).Length -eq $artifact.archiveBytes -and (Get-Hash $archive) -ceq $artifact.sha256) 'x64 original artifact archive drifted.'
            }
        }
        if ($Artifacts) { Assert-File $run.logs }
    }
    Assert-True ($Record.packageRun.sourceCommit -ceq $Record.packageSourceCommit -and
        $Record.packageRun.workflow -ceq '.github/workflows/pack.yml' -and $Record.packageRun.artifacts.Count -eq 10) 'x64 standalone package execution drifted.'
    foreach ($profile in $Record.profiles) {
        $definition = @($matrix.profiles | Where-Object name -CEQ $profile.name)[0]
        $isFull = $profile.name -ceq 'full'
        $modules = $definition.modules.Count; $canonical = $modules + 1; $nativeCount = 1 + 3 * $modules
        $producer = $profile.producer
        Assert-True ($producer.sourceCommit -ceq $Record.producerSourceCommit -and $producer.workflow -ceq '.github/workflows/runtime-input.yml' -and
            $producer.invariantGuards -eq 120 -and $producer.ctestPassed -eq 3 -and $producer.artifacts.Count -eq 1 -and
            $producer.artifacts[0].name -ceq "generic-linux-preview-runtime-input-ubuntu.22.04-x64-$($profile.name)") 'x64 producer validation scope drifted.'
        Assert-File $profile.provenance; Assert-File $profile.packageEvidence
        $provenance = Get-Content -LiteralPath (Join-Path $repo $profile.provenance.path) -Raw | ConvertFrom-Json
        Assert-True ($provenance.Rid -ceq 'ubuntu.22.04-x64' -and $provenance.OpenCvVersion -ceq '5.1.0' -and $provenance.RuntimeProfile -ceq $profile.name -and
            -not $provenance.SyntheticRuntimeInputs -and $provenance.GenericLinuxPreview -and $provenance.BuildList -ceq $definition.buildList -and
            $provenance.HostedProcessArchitecture -ceq 'X64' -and $provenance.HostedArchitecture -ceq 'x86_64' -and
            $provenance.HostedPackageArchitecture -ceq 'amd64' -and $provenance.HostedDistro -ceq 'ubuntu' -and $provenance.HostedDistroVersion -ceq '22.04' -and
            $provenance.HostedLibc -ceq 'glibc 2.35' -and $provenance.HostedRunner -ceq 'ubuntu-22.04' -and
            $provenance.NativeWrapperSourceCount -eq $(if ($isFull) { 49 } else { 9 }) -and $provenance.NativeAbiFunctionCount -eq $(if ($isFull) { 2669 } else { 527 }) -and
            $provenance.ElfAuditEvidence.Contains('machine=X86-64')) 'x64 native build provenance drifted.'
        $package = Get-Content -LiteralPath (Join-Path $repo $profile.packageEvidence.path) -Raw | ConvertFrom-Json
        Assert-True ($package.Status -ceq 'preview-only' -and -not $package.PublicationAllowed -and $package.TargetRid -ceq 'linux-x64' -and
            $package.PackageVersion -ceq '5.1.0.0' -and
            $package.PackageId -ceq $definition.packageId -and $package.ProducerSourceRid -ceq 'ubuntu.22.04-x64' -and
            $package.ProducerInputProvenanceSha256 -ceq $profile.provenance.sha256 -and $package.PackageSha256 -ceq $profile.runtimePackage.file.sha256 -and
            $package.PackageBytes -eq $profile.runtimePackage.file.bytes) 'x64 package/provenance binding drifted.'
        $expectedNames = @('libJYPPX.OpenCV.Native.so') + @($definition.modules | ForEach-Object { "libopencv_$_.so"; "libopencv_$_.so.501"; "libopencv_$_.so.5.1.0" })
        Assert-True ($profile.runtimePackage.nativeFiles.Count -eq $nativeCount -and
            ((@($profile.runtimePackage.nativeFiles.name | Sort-Object) -join '|') -ceq (@($expectedNames | Sort-Object) -join '|'))) 'x64 native package closure drifted.'
        $consumerKeys = @($profile.consumers | ForEach-Object { "$($_.rid)/$($_.targetFramework)" })
        Assert-True (($consumerKeys -join '|') -ceq 'ubuntu.22.04-x64/net8.0|ubuntu.22.04-x64/net10.0|debian.12-x64/net8.0|debian.12-x64/net10.0|fedora.40-x64/net8.0|fedora.40-x64/net10.0') 'x64 consumer matrix is incomplete or duplicated.'
        foreach ($consumer in $profile.consumers) {
            Assert-File $consumer.evidence; Assert-File $consumer.log
            $raw = Get-Content -LiteralPath (Join-Path $repo $consumer.evidence.path) -Raw | ConvertFrom-Json
            $distro = @($matrix.consumers | Where-Object rid -CEQ $consumer.rid)[0]
            Assert-True ($raw.evidenceKind -ceq 'generic-linux-x64-preview-package-consumer' -and $raw.status -ceq 'verified-hosted-preview-only' -and
                $raw.schemaVersion -eq 1 -and $raw.openCvVersion -ceq '5.1.0' -and $raw.packageVersion -ceq '5.1.0.0' -and
                -not $raw.publicationAllowed -and -not $raw.activeIdentityPromoted -and $raw.sourceCommit -ceq $Record.packageSourceCommit -and
                $raw.packageRunId -eq $Record.packageRun.id -and $raw.consumerRid -ceq $consumer.rid -and $raw.profile -ceq $profile.name -and
                $raw.targetFramework -ceq $consumer.targetFramework -and $raw.sdkVersion.StartsWith($(if ($consumer.targetFramework -ceq 'net8.0') { '8.' } else { '10.' })) -and
                $raw.distro -ceq $distro.distro -and ($raw.distroVersion -ceq $distro.distroVersion -or $raw.distroVersion.StartsWith($distro.distroVersion + '.')) -and
                $raw.architecture -ceq 'x86_64' -and $raw.runnerArchitecture -ceq 'X64' -and $raw.runtimeAssetRid -ceq 'linux-x64' -and $raw.nativeSmokeExecuted -and
                $raw.managedPackageSha256 -ceq $profile.managedPackage.sha256 -and $raw.runtimePackageSha256 -ceq $profile.runtimePackage.file.sha256 -and
                $raw.canonicalElfFiles -eq $canonical -and $raw.elfAudit.machine -ceq 'X86-64' -and $raw.elfAudit.soname -ceq '501' -and
                $raw.elfAudit.origin -eq $canonical -and $raw.elfAudit.missingDependencies -eq 0 -and $raw.elfAudit.externalDistroDependencies -eq 0 -and
                [version]$raw.elfAudit.glibcMaximum -le [version]'2.35' -and [version]$raw.elfAudit.glibcxxMaximum -le [version]'3.4.30' -and [version]$raw.elfAudit.cxxabiMaximum -le [version]'1.3.13' -and
                $raw.log.sha256 -ceq $consumer.log.sha256 -and $raw.log.path -ceq [IO.Path]::GetFileName($consumer.log.path)) 'x64 actual consumer execution or ELF binding drifted.'
            Assert-True ($raw.nativeFiles.Count -eq $nativeCount -and @($raw.nativeFiles.name | Select-Object -Unique).Count -eq $nativeCount) 'x64 consumer native file scope is incomplete or duplicated.'
            foreach ($file in $profile.runtimePackage.nativeFiles) {
                $consumed = @($raw.nativeFiles | Where-Object name -CEQ $file.name)
                Assert-True ($consumed.Count -eq 1 -and $consumed[0].bytes -eq $file.bytes -and $consumed[0].sha256 -ceq $file.sha256) 'x64 consumer native bytes differ from the package.'
            }
            $log = [IO.File]::ReadAllText((Join-Path $repo $consumer.log.path))
            $smoke = if ($isFull) { 'core,imgproc,imgcodecs,videoio,dnn,ml_knn' } else { 'core,imgproc,imgcodecs,videoio,not_linked' }
            Assert-True ($log.Contains("TARGETED_NATIVE_SMOKE_OK $smoke profile=$($profile.name)") -and
                $log.Contains("LINUX_X64_PREVIEW_CONSUMER_TOOLCHAIN rid=$($consumer.rid) profile=$($profile.name) framework=$($consumer.targetFramework) sdk=$($raw.sdkVersion) architecture=X64 runner_arch=X64")) 'x64 consumer did not execute its actual native smoke/toolchain.'
        }
        if ($Artifacts) {
            Assert-File $profile.managedPackage; Assert-File $profile.runtimePackage.file
            $archive = [IO.Compression.ZipFile]::OpenRead((Join-Path $repo $profile.runtimePackage.file.path))
            try {
                Assert-True ($archive.Entries.Count -eq $profile.runtimePackage.entries) 'x64 package entry count drifted.'
                foreach ($file in $profile.runtimePackage.nativeFiles) {
                    $entry = $archive.GetEntry("runtimes/linux-x64/native/$($file.name)")
                    Assert-True ($null -ne $entry -and $entry.Length -eq $file.bytes) 'x64 packaged native file size drifted.'
                    $stream = $entry.Open()
                    try { $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)).ToLowerInvariant() } finally { $stream.Dispose() }
                    $producerRoot = Join-Path $repo "$($Record.artifactDirectory)/$($profile.name)/producer/artifacts/generic-linux-preview-runtime-input-ubuntu.22.04-x64-$($profile.name)"
                    $producerFile = Join-Path $producerRoot $(if ($file.name -ceq 'libJYPPX.OpenCV.Native.so') { "native-wrapper/$($file.name)" } else { "opencv-runtime/$($file.name)" })
                    Assert-True ($hash -ceq $file.sha256 -and (Get-Hash $producerFile) -ceq $file.sha256) 'x64 native bytes differ between producer/package/consumer.'
                }
            } finally { $archive.Dispose() }
            $logs = [IO.File]::ReadAllText((Join-Path $repo $producer.logs.path))
            $contrib = if ($isFull) { 'b67a855188a3d683813731010f6d39ac614733a4' } else { 'not-used' }
            Assert-True ($logs.Contains('Project invariant guard suite passed. Guards run: 120.') -and
                $logs.Contains('100% tests passed, 0 tests failed out of 3') -and
                $logs.Contains("OPENCV_UPSTREAM_SOURCE_EVIDENCE profile=$($profile.name) tag=5.1.0 opencv_commit=e4f78fbcf1a773fbed69e14500e8b734963eb585 contrib_commit=$contrib")) 'x64 original producer log lacks source/guard/CTest evidence.'
        }
    }
}
$record = Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json
Test-Record $record $RequireArtifacts.IsPresent
$fixtures = @(
    { param($r) $r.publicationAllowed = $true },
    { param($r) $r.activeIdentityPromoted = $true },
    { param($r) $r.coverage.formalPromotionComplete = $true },
    { param($r) $r.coverage.nativeExecutions = 11 },
    { param($r) $r.coverage.glibcCeiling = '2.39' },
    { param($r) $r.packageRun.sourceCommit = 'a' * 40 },
    { param($r) $r.profiles = @($r.profiles[0]) },
    { param($r) $r.profiles[0].producer.invariantGuards = 117 },
    { param($r) $r.profiles[0].producer.artifacts[0].githubDigest = 'sha256:' + ('0' * 64) },
    { param($r) $r.profiles[0].runtimePackage.file.sha256 = '0' * 64 },
    { param($r) $r.profiles[0].runtimePackage.nativeFiles = @($r.profiles[0].runtimePackage.nativeFiles | Select-Object -Skip 1) },
    { param($r) $r.profiles[0].consumers = @($r.profiles[0].consumers | Select-Object -Skip 1) },
    { param($r) $r.profiles[0].consumers[0].targetFramework = 'net9.0' },
    { param($r) $r.profiles[0].consumers[0].log.sha256 = '0' * 64 },
    { param($r) $r.sourceInputs[0].sha256 = '0' * 64 },
    { param($r) $r.sourceChangesSinceProducer = @('src/native-changed.cpp') },
    { param($r) $r.coverage.architecture = 'AArch64' },
    { param($r) $r.packageRun.metadata[1].sha256 = '0' * 64 }
)
foreach ($action in $fixtures) {
    $fixture = $record | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    & $action $fixture
    $rejected = $false
    try { Test-Record $fixture $false } catch { $rejected = $true }
    Assert-True $rejected 'A mutated x64 hosted evidence record was accepted.'
}
Write-Host "GENERIC_LINUX_X64_HOSTED_51_OK profiles=2 consumers=3 executions=12 negative_fixtures=$($fixtures.Count) artifact_checks=$($RequireArtifacts.IsPresent) active_promotion=false publication=false"
