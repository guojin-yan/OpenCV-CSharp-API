param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path,
    [switch]$RequireArtifacts
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$recordPath = Join-Path $repo 'packaging/runtime/opencv-5.1.0-hosted-linux-aot-evidence.json'
$schema = Join-Path $repo 'packaging/runtime/opencv-5.1.0-hosted-linux-aot-evidence.schema.json'
$record = Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json
$contract = Get-Content -LiteralPath (Join-Path $repo 'packaging/runtime/runtime-hosted-linux-aot-preview.json') -Raw | ConvertFrom-Json
function Assert-True([bool]$Condition, [string]$Issue) { if (-not $Condition) { throw $Issue } }
function Get-Hash([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Same($First, $Second) { ($First | ConvertTo-Json -Depth 40 -Compress) -ceq ($Second | ConvertTo-Json -Depth 40 -Compress) }
function Assert-File($File) {
    $path = [IO.Path]::GetFullPath((Join-Path $repo $File.path))
    Assert-True ($path.StartsWith($repo + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) 'AOT evidence escaped the repository.'
    Assert-True ((Get-Item -LiteralPath $path).Length -eq $File.bytes -and (Get-Hash $path) -ceq $File.sha256) "AOT evidence bytes drifted: $($File.path)"
    return $path
}
function Read-Bound($File) { Get-Content -LiteralPath (Assert-File $File) -Raw | ConvertFrom-Json }
$expectedSources = [string[]]@('.github/workflows/linux-native-aot-preview.yml', 'packaging/runtime/runtime-hosted-linux-aot-preview.json',
    'packaging/runtime/runtime-hosted-linux-aot-preview.schema.json', 'scripts/Test-HostedLinux51AotWorkflow.ps1',
    'scripts/HostedLinux51Aot.py', 'scripts/Initialize-HostedLinux51Aot.sh', 'tools/HostedLinuxAotPackageSmoke/Program.cs',
    'tools/HostedLinuxAotPackageSmoke/consumer.csproj.in')
[Array]::Sort($expectedSources, [StringComparer]::Ordinal)
$sourceInputs = @($expectedSources | ForEach-Object {
    $text = & git -C $repo show "$($record.executedSourceCommit):$_"
    Assert-True ($LASTEXITCODE -eq 0) 'Executed NativeAOT input is missing.'
    $executed = ($text -join "`n").TrimEnd() + "`n"
    $current = [IO.File]::ReadAllText((Join-Path $repo $_)).Replace("`r`n", "`n").TrimEnd() + "`n"
    Assert-True ($current -ceq $executed) "NativeAOT input changed after execution: $_"
    $bytes = [Text.Encoding]::UTF8.GetBytes($executed)
    [pscustomobject]@{ path = $_; bytes = $bytes.Length; sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() }
})
& git -C $repo merge-base --is-ancestor $record.executedSourceCommit HEAD 2>$null
Assert-True ($LASTEXITCODE -eq 0) 'Executed NativeAOT source is not an ancestor of HEAD.'
function Test-Record($Record, [bool]$Artifacts) {
    Assert-True (Test-Json -Json ($Record | ConvertTo-Json -Depth 40 -Compress) -SchemaFile $schema -ErrorAction SilentlyContinue) 'Hosted NativeAOT evidence/schema drifted.'
    Assert-True ($Record.hosted -and -not $Record.publicationAllowed -and -not $Record.activeIdentityPromoted -and
        $Record.status -ceq 'verified-hosted-preview-only' -and $Record.packageVersion -ceq '5.1.0' -and $Record.openCvVersion -ceq '5.1.0') 'NativeAOT preview identity drifted.'
    Assert-True (Same $Record.sourceInputs $sourceInputs) 'NativeAOT source input binding drifted.'
    $expectedCoverage = '{"architectures":2,"profiles":2,"publishes":4,"consumers":3,"nativeExecutions":12,"publishWarnings":0,"crossCompilation":false,"packageWideAotCompatibility":false,"arbitraryModelsValidated":false,"cameraNetworkValidated":false,"completeThirdPartyReview":false,"finalReleaseSetComplete":false}' | ConvertFrom-Json
    Assert-True (Same $Record.coverage $expectedCoverage) 'NativeAOT coverage exceeded its measured scope.'
    Assert-True ($Record.artifactDirectory -ceq "artifacts/opencv-5.1.0-hosted-linux-aot/$($Record.executedSourceCommit)" -and
        $Record.run.sourceCommit -ceq $Record.executedSourceCommit -and $Record.run.conclusion -ceq 'success' -and
        $Record.run.workflow -ceq '.github/workflows/linux-native-aot-preview.yml' -and
        $Record.run.url -ceq "https://github.com/guojin-yan/OpenCV-CSharp-API/actions/runs/$($Record.run.id)") 'NativeAOT run identity drifted.'
    Assert-True ($Record.run.metadata.Count -eq 3) 'NativeAOT run metadata is incomplete.'
    $run = Read-Bound $Record.run.metadata[0]
    $jobs = Read-Bound $Record.run.metadata[1]
    $rawArtifacts = Read-Bound $Record.run.metadata[2]
    Assert-True ($run.id -eq $Record.run.id -and $run.head_sha -ceq $Record.executedSourceCommit -and
        $run.path -ceq $Record.run.workflow -and $run.head_branch -ceq 'opencv5.x' -and $run.event -ceq 'workflow_dispatch' -and
        $run.status -ceq 'completed' -and $run.conclusion -ceq 'success') 'Actual NativeAOT hosted run drifted.'
    Assert-True ($jobs.total_count -eq 5 -and $jobs.jobs.Count -eq 5 -and
        @($jobs.jobs | Where-Object { $_.conclusion -cne 'success' -or $_.run_id -ne $run.id -or $_.head_sha -cne $run.head_sha }).Count -eq 0 -and
        (@($jobs.jobs.name | Sort-Object) -join '|') -ceq 'aot (arm64, full, ubuntu-24.04-arm)|aot (arm64, mini, ubuntu-24.04-arm)|aot (x64, full, ubuntu-24.04)|aot (x64, mini, ubuntu-24.04)|validate') 'NativeAOT jobs did not all execute successfully.'
    foreach ($job in @($jobs.jobs | Where-Object name -NE 'validate')) {
        foreach ($name in @('Download and verify exact hosted preview package artifacts', 'Publish native AOT and run three independent containers without dotnet', 'Retain actual AOT binaries, package bindings and execution logs')) {
            $step = @($job.steps | Where-Object name -CEQ $name)
            Assert-True ($step.Count -eq 1 -and $step[0].conclusion -ceq 'success') 'NativeAOT hosted execution step failed.'
        }
    }
    Assert-True ($Record.run.artifacts.Count -eq 4 -and $rawArtifacts.total_count -eq 4 -and $rawArtifacts.artifacts.Count -eq 4 -and
        @($Record.run.artifacts.id | Select-Object -Unique).Count -eq 4) 'NativeAOT artifact set is incomplete.'
    foreach ($artifact in $Record.run.artifacts) {
        $actual = @($rawArtifacts.artifacts | Where-Object id -EQ $artifact.id)
        Assert-True ($actual.Count -eq 1 -and $actual[0].name -ceq $artifact.name -and $actual[0].digest -ceq $artifact.githubDigest -and
            $artifact.githubDigest -ceq ('sha256:' + $artifact.sha256) -and -not $actual[0].expired) 'NativeAOT GitHub artifact binding drifted.'
        if ($Artifacts) {
            $path = Join-Path $repo "$($Record.artifactDirectory)/$($artifact.name).zip"
            Assert-True ((Get-Item -LiteralPath $path).Length -eq $artifact.archiveBytes -and (Get-Hash $path) -ceq $artifact.sha256) 'Original NativeAOT artifact bytes drifted.'
        }
    }
    Assert-True ($Record.references.Count -eq 2 -and ($Record.references.path -join '|') -ceq 'packaging/runtime/opencv-5.1.0-hosted-x64-preview-evidence.json|packaging/runtime/opencv-5.1.0-hosted-arm64-preview-evidence.json') 'NativeAOT original package references drifted.'
    foreach ($reference in $Record.references) { [void](Assert-File $reference) }
    Assert-True (($Record.variants | ForEach-Object { "$($_.architecture)/$($_.profile)" }) -join '|' -ceq 'x64/full|x64/mini|arm64/full|arm64/mini') 'NativeAOT requires four unique native publishes.'
    foreach ($variant in $Record.variants) {
        $arch = $variant.architecture; $profile = $variant.profile
        $spec = @($contract.architectures | Where-Object name -CEQ $arch)[0]
        $machine = if ($arch -ceq 'arm64') { 'AArch64' } else { 'X86-64' }
        $packageRecord = Get-Content -LiteralPath (Join-Path $repo $spec.packageEvidence) -Raw | ConvertFrom-Json
        $original = @($packageRecord.profiles | Where-Object name -CEQ $profile)[0]
        $inputs = Read-Bound $variant.inputs; $producer = Read-Bound $variant.producer; $execution = Read-Bound $variant.execution
        Assert-True ($variant.artifact -ceq "hosted-linux-aot-$arch-$profile" -and $variant.artifact -cin $Record.run.artifacts.name -and
            $inputs.architecture -ceq $arch -and $producer.architecture -ceq $arch -and $execution.architecture -ceq $arch -and
            $inputs.profile -ceq $profile -and $producer.profile -ceq $profile -and $execution.profile -ceq $profile -and
            $inputs.hosted -and $execution.hosted -and $execution.status -ceq 'verified-preview-only' -and
            $inputs.sourceCommit -ceq $run.head_sha -and $producer.sourceCommit -ceq $run.head_sha -and $execution.sourceCommit -ceq $run.head_sha -and
            [string]$inputs.runId -ceq [string]$run.id -and [string]$execution.runId -ceq [string]$run.id -and
            $execution.nativeExecutions -eq 3 -and -not $execution.publicationAllowed -and -not $execution.activeIdentityPromoted) 'NativeAOT actual execution identity drifted.'
        Assert-True ($inputs.packageRunId -eq $packageRecord.packageRun.id -and $producer.packageRunId -eq $packageRecord.packageRun.id -and
            $inputs.packageSourceCommit -ceq $packageRecord.packageSourceCommit -and (Same $inputs.sourceInputs $sourceInputs) -and
            (Same $inputs.nativeFiles $original.runtimePackage.nativeFiles)) 'NativeAOT package/source inputs drifted.'
        [void](Assert-File $inputs.packageEvidence)
        foreach ($key in @('managedPackage', 'runtimePackage')) {
            $expected = if ($key -ceq 'managedPackage') { $original.managedPackage } else { $original.runtimePackage.file }
            Assert-True ($inputs.$key.path -ceq $expected.path -and $inputs.$key.bytes -eq $expected.bytes -and $inputs.$key.sha256 -ceq $expected.sha256) 'NativeAOT used a different package.'
            $cached = @($producer.packageArchives | Where-Object { [IO.Path]::GetFileName($_.path) -ieq $inputs.$key.name })
            Assert-True ($cached.Count -eq 1 -and $cached[0].sha256 -ceq $expected.sha256 -and $cached[0].bytes -eq $expected.bytes) 'NativeAOT NuGet cache contains different package bytes.'
        }
        Assert-True ($inputs.artifactDownloads.Count -eq 2) 'NativeAOT did not download both original package artifacts.'
        foreach ($download in $inputs.artifactDownloads) {
            $expected = @($packageRecord.packageRun.artifacts | Where-Object id -EQ $download.id)
            Assert-True ($expected.Count -eq 1 -and $download.name -ceq $expected[0].name -and $download.sha256 -ceq $expected[0].sha256 -and $download.githubDigest -ceq $expected[0].githubDigest) 'NativeAOT original package artifact digest drifted.'
        }
        Assert-True ($producer.uname -ceq $spec.uname -and $producer.libc -ceq 'glibc 2.35' -and $producer.runtimeIdentifier -ceq $spec.rid -and
            $producer.sdkVersion -ceq '10.0.401' -and $producer.runtimeFrameworkVersion -ceq '10.0.15' -and $producer.targetFramework -ceq 'net10.0' -and
            $producer.publishAot -and $producer.publishTrimmed -and $producer.publishSingleFile -and $producer.selfContained -and $producer.trimMode -ceq 'partial' -and
            $producer.nugetAuditEnabled -and $producer.nu1903TreatedAsError -and $producer.freshProjectAndCache -and $producer.warningCount -eq 0 -and
            $producer.packageArchives.Count -eq 9) 'NativeAOT compiler/publish boundary drifted.'
        foreach ($id in @('microsoft.dotnet.ilcompiler', "runtime.$($spec.rid).microsoft.dotnet.ilcompiler", 'microsoft.net.illink.tasks')) {
            Assert-True (@($producer.packageArchives | Where-Object { $_.path -ceq "$id/10.0.15/$id.10.0.15.nupkg" }).Count -eq 1) 'NativeAOT compiler/linker package version drifted.'
        }
        $native = @($producer.publishedFiles | Where-Object path -CNE 'HostedLinuxAotConsumer')
        Assert-True ($producer.publishedFiles.Count -eq ($original.runtimePackage.nativeFiles.Count + 1) -and
            @($producer.publishedFiles | Where-Object path -CEQ 'HostedLinuxAotConsumer').Count -eq 1 -and
            @($producer.publishedFiles | Where-Object path -Match '\.dll$').Count -eq 0 -and $producer.executableElf.machine -ceq $machine -and
            $producer.nativeElf.Count -eq $(if ($profile -ceq 'full') { 18 } else { 7 })) 'NativeAOT publish payload or ELF architecture drifted.'
        foreach ($file in $original.runtimePackage.nativeFiles) {
            $published = @($native | Where-Object path -CEQ $file.name)
            Assert-True ($published.Count -eq 1 -and $published[0].bytes -eq $file.bytes -and $published[0].sha256 -ceq $file.sha256) 'NativeAOT native bytes differ from original package.'
        }
        foreach ($elf in @($producer.executableElf) + @($producer.nativeElf)) {
            Assert-True ($elf.machine -ceq $machine) 'NativeAOT ELF architecture drifted.'
            foreach ($field in $elf.symbolMaxima.PSObject.Properties) { Assert-True ([version]$field.Value -le [version]$contract.requiredSymbolMaxima.($field.Name)) 'NativeAOT ELF symbol ceiling exceeded.' }
        }
        Assert-True ($variant.buildLogs.Count -eq 4) 'NativeAOT build diagnostic logs are incomplete.'
        foreach ($log in $variant.buildLogs) {
            $text = [IO.File]::ReadAllText((Assert-File $log))
            Assert-True ($text -notmatch '(?im)\bwarning\b|\bIL[23]\d{3}\b|\bNU\d{4}\b') 'NativeAOT restore/publish contains warnings.'
        }
        Assert-True ($execution.runnerArch -ceq $spec.runnerArch -and $execution.containers.Count -eq 4 -and
            (@($execution.containers | Where-Object role -CEQ 'consumer').distro -join '|') -ceq 'ubuntu|debian|fedora') 'NativeAOT isolation container set drifted.'
        foreach ($container in $execution.containers) {
            Assert-True (-not $container.oomKilled -and $container.imageArchitecture -ceq $spec.dockerPlatform.Split('/')[1] -and $container.imageOs -ceq 'linux') 'NativeAOT emulation/OOM evidence drifted.'
            if ($container.role -ceq 'consumer') {
                $distro = @($contract.consumers | Where-Object distro -CEQ $container.distro)[0]
                Assert-True ($container.image -ceq $distro.image -and $container.networks.Count -eq 0 -and $container.mounts.Count -eq 2 -and
                    @($container.mounts | Where-Object { $_.destination -ceq '/kit' -and -not $_.writable }).Count -eq 1 -and
                    @($container.mounts | Where-Object { $_.destination -ceq '/results' -and $_.writable }).Count -eq 1) 'NativeAOT consumer network or mount isolation drifted.'
            } else { Assert-True ($container.role -ceq 'producer' -and $container.image -ceq $contract.producerImage) 'NativeAOT producer image drifted.' }
        }
        Assert-True (($variant.consumers.distro -join '|') -ceq 'ubuntu|debian|fedora') 'NativeAOT needs three independent consumers.'
        foreach ($consumer in $variant.consumers) {
            $actual = Read-Bound $consumer.evidence
            $distro = @($contract.consumers | Where-Object distro -CEQ $consumer.distro)[0]
            Assert-True ($actual.status -ceq 'verified-preview-only' -and $actual.architecture -ceq $arch -and $actual.profile -ceq $profile -and
                $actual.distro -ceq $distro.distro -and ($actual.distroVersion -ceq $distro.version -or $actual.distroVersion.StartsWith($distro.version + '.')) -and
                $actual.libc -ceq $distro.libc -and $actual.uname -ceq $spec.uname -and $actual.exitCode -eq 0 -and
                $actual.dotnetAbsent -and $actual.compilerAbsent -and $actual.producerPathsAbsent -and $actual.loaderOverridesAbsent -and
                (Same $actual.publishedFiles $producer.publishedFiles)) 'Actual NativeAOT consumer environment or payload drifted.'
            $stdoutPath = Assert-File $consumer.stdout; $stderrPath = Assert-File $consumer.stderr
            Assert-True ($actual.stdout.sha256 -ceq $consumer.stdout.sha256 -and $actual.stderr.sha256 -ceq $consumer.stderr.sha256) 'NativeAOT execution logs drifted.'
            $stdout = [IO.File]::ReadAllText($stdoutPath); $stderr = [IO.File]::ReadAllText($stderrPath)
            $fields = @{}; $loaded = @()
            foreach ($line in ($stdout.TrimEnd() -split "`n")) {
                if ($line -notmatch '=') { continue }
                $key, $value = $line -split '=', 2
                if ($key -ceq 'nativeLoaded') { $loaded += [IO.Path]::GetFileName($value) }
                else { Assert-True (-not $fields.ContainsKey($key)) 'Duplicate NativeAOT result field.'; $fields[$key] = $value }
            }
            $expectedResults = @{ architecture = $(if ($arch -ceq 'arm64') { 'Arm64' } else { 'X64' }); profile = $profile;
                openCvVersion = '5.1.0'; managedPackageVersion = '5.1.0'; nativeAbi = '1'; runtimeVersion = '10.0.15';
                dynamicCodeSupported = 'false'; dynamicCodeCompiled = 'false'; externalClrLoaded = 'false'; pngPixelsExact = 'true'; pngBytes = '71';
                videoBackend = 'CV_MJPEG'; videoFrames = '3'; videoEof = 'true'; modelSha256 = '326793cdb2fc2da739a715c3f3ff71d09779b389ad29e56bbfccc4313e900744';
                dnn = $(if ($profile -ceq 'full') { 'OpenCV-CPU-identity-values-exact' } else { 'entrypoint-absent' });
                dnnInferenceCount = $(if ($profile -ceq 'full') { '2' } else { '0' }) }
            foreach ($key in $expectedResults.Keys) { Assert-True ($actual.results.$key -ceq $expectedResults[$key] -and $fields[$key] -ceq $expectedResults[$key]) "Actual NativeAOT result drifted: $key" }
            Assert-True ($stdout.TrimEnd().EndsWith('HOSTED_LINUX_AOT_SMOKE_OK') -and [int]$fields.videoMaxError -le 5 -and
                $actual.results.videoMaxError -ceq $fields.videoMaxError -and $actual.results.videoChecksum -ceq $fields.videoChecksum -and
                $actual.video.sha256 -ceq $fields.videoSha256 -and $actual.results.videoSha256 -ceq $fields.videoSha256 -and
                ($loaded -join '|') -ceq ($actual.loadedNativeFiles -join '|') -and @($loaded | Select-Object -Unique).Count -eq $(if ($profile -ceq 'full') { 18 } else { 7 })) 'Actual NativeAOT PNG/video/module execution drifted.'
            $warning = '^\[ WARN:0@\d+(?:\.\d+)?\] global net_impl_backend\.cpp:\d+ setPreferableTarget Targets are not supported by the new graph engine for now$'
            $stderrLines = @($stderr.TrimEnd() -split "`n" | Where-Object { $_ })
            Assert-True ($(if ($profile -ceq 'mini') { $stderr.Length -eq 0 } else { $stderrLines.Count -le 1 -and @($stderrLines | Where-Object { $_ -cnotmatch $warning }).Count -eq 0 })) 'Unreviewed NativeAOT runtime stderr.'
            if ($Artifacts) {
                $raw = Join-Path $repo "$($Record.artifactDirectory)/artifacts/$($variant.artifact)"
                Assert-True ((Get-Hash (Join-Path $raw "consumers/$($consumer.distro)/three-frames.avi")) -ceq $actual.video.sha256) 'Original NativeAOT video bytes drifted.'
            }
        }
        if ($Artifacts) {
            foreach ($file in $producer.publishedFiles) {
                $path = Join-Path $repo "$($Record.artifactDirectory)/artifacts/$($variant.artifact)/build/publish/$($file.path)"
                Assert-True ((Get-Item -LiteralPath $path).Length -eq $file.bytes -and (Get-Hash $path) -ceq $file.sha256) 'Original NativeAOT published bytes drifted.'
            }
        }
    }
    if ($Artifacts) { [void](Assert-File $Record.run.logs) }
}
Test-Record $record ([bool]$RequireArtifacts)
$mutations = @(
    { param($r) $r.publicationAllowed = $true }, { param($r) $r.activeIdentityPromoted = $true },
    { param($r) $r.hosted = $false }, { param($r) $r.packageVersion = '5.0.0' },
    { param($r) $r.executedSourceCommit = '0' * 40 }, { param($r) $r.sourceInputs[0].sha256 = '0' * 64 },
    { param($r) $r.references[0].sha256 = '0' * 64 }, { param($r) $r.coverage.nativeExecutions = 11 },
    { param($r) $r.coverage.packageWideAotCompatibility = $true }, { param($r) $r.coverage.crossCompilation = $true },
    { param($r) $r.run.artifacts[0].githubDigest = 'sha256:' + ('0' * 64) },
    { param($r) $r.run.metadata[1].sha256 = '0' * 64 }, { param($r) $r.run.conclusion = 'failure' },
    { param($r) $r.variants[2].architecture = 'x64' }, { param($r) $r.variants[0].producer.sha256 = '0' * 64 },
    { param($r) $r.variants[0].inputs = $r.variants[1].inputs },
    { param($r) $r.variants[0].consumers[0].evidence = $r.variants[1].consumers[0].evidence },
    { param($r) $r.variants[0].consumers[0].stdout.sha256 = '0' * 64 },
    { param($r) $r.variants[3].consumers = @($r.variants[3].consumers[0]) },
    { param($r) $r.variants[0].execution = $r.variants[1].execution }
)
foreach ($action in $mutations) {
    $fixture = $record | ConvertTo-Json -Depth 40 | ConvertFrom-Json
    & $action $fixture
    $rejected = $false
    try { Test-Record $fixture $false } catch { $rejected = $true }
    Assert-True $rejected 'An altered NativeAOT evidence fixture was accepted.'
}
Write-Host "HOSTED_LINUX_AOT_EVIDENCE_OK publishes=4 executions=12 architectures=2 negative_fixtures=$($mutations.Count) publication=false"
