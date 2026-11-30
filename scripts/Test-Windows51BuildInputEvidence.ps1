[CmdletBinding()]
param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path,
    [switch]$RequireArtifacts
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WindowsBuildInputRetention.Common.ps1')
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$prefix = 'packaging/release/opencv-5.1.0-windows-build-inputs'
$schemaPath = $prefix + '-evidence.schema.json'
$recordPath = $prefix + '-evidence.json'
$json = [IO.File]::ReadAllText((Join-Path $repo $recordPath))
$record = $json | ConvertFrom-Json -AsHashtable
function Require([bool]$Condition, [string]$Issue) { if (-not $Condition) { throw $Issue } }
function Same($A, $B) { ($A | ConvertTo-Json -Depth 100 -Compress) -ceq ($B | ConvertTo-Json -Depth 100 -Compress) }
function Read-Json([string]$Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable }
function Bound($File, [string]$ExpectedPath) {
    Require ($File.path -ceq $ExpectedPath -and $ExpectedPath.StartsWith($prefix + '/')) 'Retained evidence path drifted.'
    $path = Join-Path $repo $ExpectedPath
    Require ((Get-Item -LiteralPath $path).Length -eq $File.bytes -and (Get-WindowsRetentionHash $path) -ceq $File.sha256) "Retained evidence bytes drifted: $ExpectedPath"
    return $path
}
$limitNames = @('componentAttributionComplete', 'licenseReviewComplete', 'vulnerabilityReviewComplete',
    'precompiledCachesAndDebugSymbolsRetained', 'externalToolchainFilesRetained', 'finalReleaseSbomApproved', 'publicationAllowed')
function Assert-Limits($Limits) {
    Require ((($Limits.Keys | Sort-Object) -join '|') -ceq (($limitNames | Sort-Object) -join '|')) 'Input retention limit set drifted.'
    foreach ($name in $limitNames) { Require ($Limits[$name] -is [bool] -and -not $Limits[$name]) "Input retention cannot approve $name." }
}
function Assert-Manifest($Manifest, $Producer, $Summary) {
    Require ($Manifest.schemaVersion -eq 1 -and $Manifest.kind -ceq 'msvc-build-input-retention' -and $Manifest.context.hosted -eq $true) 'Actual hosted MSVC manifest required.'
    Assert-Limits $Manifest.limits
    $rootNames = @('opencv', 'repo', 'build', 'install', 'wrapper', 'workspace', 'package-native')
    if ($Producer.profile -ceq 'full') { $rootNames += 'contrib' }
    Require ((($Manifest.roots.Keys | Sort-Object) -join '|') -ceq (($rootNames | Sort-Object) -join '|')) 'Source/build/install/generated input root inventory drifted.'
    foreach ($name in @('profile', 'rid', 'sourceCommit', 'runId', 'nativeFiles', 'packages')) {
        Require (Same $Manifest.context[$name] $Producer[$name]) "Snapshot producer binding drifted: $name"
    }
    $files = @{}; $originals = @{}
    foreach ($file in $Manifest.files) {
        Require ($file.path -match '^roots/[a-z][a-z0-9-]*/[^:\\]+$' -and $file.path -notmatch '(?:^|/)\.\.?($|/)' -and
            -not $files.ContainsKey($file.path) -and -not $originals.ContainsKey($file.originalPath)) 'Snapshot path inventory drifted.'
        Require (-not $file.retained -or $file.exists) 'Snapshot retained input is absent.'
        if ($file.exists) { Require ($file.bytes -ge 0 -and $file.sha256 -match '^[0-9a-f]{64}$') 'Snapshot input hash is invalid.' }
        else { Require ($null -eq $file.bytes -and $null -eq $file.sha256) 'Absent snapshot input has invented bytes.' }
        $files[$file.path] = $file; $originals[$file.originalPath] = $file
    }
    $external = @{}
    foreach ($file in $Manifest.externalToolchainInputs) {
        Require (-not $external.ContainsKey($file.path) -and -not $originals.ContainsKey($file.path) -and $file.retained -eq $false -and
            $file.path -match '^[a-z]:\\(?:Windows\\|Program Files(?: \(x86\))?\\(?:Windows Kits\\|Microsoft Visual Studio\\))') 'External toolchain inventory drifted.'
        $external[$file.path] = $file
    }
    $logs = @{}; $groups = 0; $dependencies = 0
    foreach ($log in $Manifest.trackingLogs) {
        Require (-not $logs.ContainsKey($log.path) -and $files.ContainsKey($log.path) -and $files[$log.path].retained -and
            $files[$log.path].bytes -eq $log.bytes -and $files[$log.path].sha256 -ceq $log.sha256) 'Tracking log byte binding drifted.'
        $logs[$log.path] = $log; $groups += $log.groups; $dependencies += $log.dependencyPaths
    }
    $expectedLogs = @($Manifest.files | Where-Object { $_.retained -and $_.path -match '\.(?:read|write)\.\d+\.tlog$' } | ForEach-Object path | Sort-Object)
    Require (($expectedLogs -join '|') -ceq (($logs.Keys | Sort-Object) -join '|')) 'Tracking log closure drifted.'
    Require ($Manifest.context.nativeBindings.Count -eq $Producer.nativeFiles.Count) 'Native build/package binding count drifted.'
    $native = @{}; foreach ($file in $Producer.nativeFiles) { $native[$file.path] = $file }
    foreach ($binding in $Manifest.context.nativeBindings) {
        foreach ($entry in @($binding.buildEntry, $binding.packageEntry)) {
            Require ($files.ContainsKey($entry) -and $files[$entry].retained -and $files[$entry].sha256 -ceq $binding.sha256 -and $files[$entry].bytes -eq $binding.bytes) 'Original MSVC build/package DLL binding drifted.'
        }
        $name = ($binding.packageEntry -split '/')[-1]
        Require ($native.ContainsKey($name) -and $native[$name].sha256 -ceq $binding.sha256 -and $native[$name].bytes -eq $binding.bytes) 'Native producer/snapshot bytes drifted.'
    }
    $expected = [ordered]@{
        files = $Manifest.files.Count; retainedFiles = @($Manifest.files | Where-Object retained).Count; trackingLogs = $logs.Count
        trackingGroups = $groups; dependencyPaths = $dependencies
        externalToolchainInputs = $external.Count; compiledObjects = @($Manifest.files | Where-Object { $_.retained -and $_.path -match '\.obj$' }).Count
        libraries = @($Manifest.files | Where-Object { $_.retained -and $_.path -match '\.lib$' }).Count; nativeBindings = $native.Count
    }
    Require (Same $Summary $expected) 'Snapshot measured summary drifted.'
    Require ($Summary.compiledObjects -gt 100 -and $Summary.libraries -gt 3 -and $Summary.trackingLogs -gt 20) 'Actual compiler/link evidence is incomplete.'
}
$boundSets = @{}; $producers = @{}; $manifests = @{}; $retentions = @{}; $consumers = @{}; $executions = @{}
foreach ($variant in $record.variants) {
    $profile = $variant.profile
    $producerNames = @('producer.json', 'inputs.json', 'build-plan.stdout.log', 'wrapper-build.stdout.log', 'pe-audit.stdout.log', 'build-inputs/manifest.json', 'build-inputs/retention.json')
    $consumerNames = @('inputs.json', 'execution.json')
    foreach ($mode in @('net8.0', 'net10.0', 'aot')) { foreach ($name in @('consumer.json', 'execute.stdout.log', 'execute.stderr.log')) { $consumerNames += "$mode/$name" } }
    Require ($variant.producerFiles.Count -eq $producerNames.Count -and $variant.consumerFiles.Count -eq $consumerNames.Count) 'Retained profile file set is incomplete.'
    foreach ($role in @('producer', 'consumer')) {
        $names = if ($role -ceq 'producer') { $producerNames } else { $consumerNames }
        $rows = $variant[$role + 'Files']
        for ($i = 0; $i -lt $names.Count; $i++) { [void](Bound $rows[$i] "$prefix/$profile/$role/$($names[$i])") }
    }
    $boundSets[$profile] = @{ producerFiles = $variant.producerFiles; consumerFiles = $variant.consumerFiles }
    $producers[$profile] = Read-Json (Join-Path $repo "$prefix/$profile/producer/producer.json")
    $manifests[$profile] = Read-Json (Join-Path $repo "$prefix/$profile/producer/build-inputs/manifest.json")
    $retentions[$profile] = Read-Json (Join-Path $repo "$prefix/$profile/producer/build-inputs/retention.json")
    $executions[$profile] = Read-Json (Join-Path $repo "$prefix/$profile/consumer/execution.json")
    $consumers[$profile] = @{}
    foreach ($mode in @('net8.0', 'net10.0', 'aot')) { $consumers[$profile][$mode] = Read-Json (Join-Path $repo "$prefix/$profile/consumer/$mode/consumer.json") }
}
$metadataPaths = @('run.json', 'jobs.json', 'artifacts.json')
Require ($record.metadata.Count -eq 3) 'Run metadata set drifted.'
$metadata = @(); for ($i = 0; $i -lt 3; $i++) { $metadata += Read-Json (Bound $record.metadata[$i] "$prefix/$($metadataPaths[$i])") }
$run, $jobs, $artifacts = $metadata
& git -C $repo merge-base --is-ancestor $run.head_sha HEAD 2>$null
Require ($LASTEXITCODE -eq 0) 'Executed MSVC source is not an ancestor of the current source.'
$invariantLog = [IO.File]::ReadAllText((Bound $record.invariants.log "$prefix/validate-job.log"))
$executedDeclarations = (& git -C $repo show "$($run.head_sha):scripts/Test-ProjectInvariants.ps1") -join "`n"
Require ($LASTEXITCODE -eq 0) 'Executed invariant declarations unavailable.'
$declaredNames = @([regex]::Matches($executedDeclarations, '(?m)^\s+Name = "([^"\n]+)"\s*$') | ForEach-Object { $_.Groups[1].Value })
$actualSources = @($record.sourceInputs | ForEach-Object {
    $entry = $_; $path = [string]$entry.path
    Require ($path -notmatch '(?:^|/)\.\.?($|/)|[:\\]') 'Executed source path is unsafe.'
    $lines = @(& git -C $repo show "$($run.head_sha):$path")
    Require ($LASTEXITCODE -eq 0) 'Executed MSVC source input unavailable.'
    $text = ($lines -join "`n").TrimEnd() + "`n"
    Require ($text -ceq ([IO.File]::ReadAllText((Join-Path $repo $path)).Replace("`r`n", "`n").TrimEnd() + "`n")) 'Executed MSVC source input changed.'
    $bytes = [Text.Encoding]::UTF8.GetBytes($text)
    [ordered]@{ path = $path; bytes = $bytes.Length; sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() }
})
$generatorPaths = @('scripts/Measure-Windows51BuildInputEvidence.py', 'scripts/Test-Windows51BuildInputEvidence.ps1', $schemaPath)
$actualGenerators = @($generatorPaths | ForEach-Object {
    $bytes = [Text.Encoding]::UTF8.GetBytes([IO.File]::ReadAllText((Join-Path $repo $_)).Replace("`r`n", "`n"))
    [ordered]@{ path = $_; bytes = $bytes.Length; sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() }
})
$failedPaths = @('run.json', 'jobs.json', 'failure-job.log')
$failures = @{}
foreach ($failed in $record.failedRuns) {
    Require ($failed.files.Count -eq 3 -and -not $failures.ContainsKey([string]$failed.id)) 'Failed run evidence set drifted.'
    for ($i = 0; $i -lt 3; $i++) { [void](Bound $failed.files[$i] "$prefix/failed-runs/$($failed.id)/$($failedPaths[$i])") }
    foreach ($diagnostic in $failed.diagnostics) { [void](Bound $diagnostic "$prefix/failed-runs/$($failed.id)/$([IO.Path]::GetFileName($diagnostic.path))") }
    $failures[[string]$failed.id] = @{
        run = Read-Json (Join-Path $repo "$prefix/failed-runs/$($failed.id)/run.json")
        jobs = Read-Json (Join-Path $repo "$prefix/failed-runs/$($failed.id)/jobs.json")
    }
}
function Assert-Record($R) {
    Require (Test-Json -Json ($R | ConvertTo-Json -Depth 100 -Compress) -SchemaFile (Join-Path $repo $schemaPath) -ErrorAction SilentlyContinue) 'MSVC evidence schema drifted.'
    Require ($R.status -ceq 'verified-hosted-msvc-input-retention-only' -and $R.openCvVersion -ceq '5.1.0' -and $R.packageVersion -ceq '5.1.0' -and $R.rid -ceq 'win-x64') 'MSVC evidence identity drifted.'
    Assert-Limits $R.limits
    Require ($R.runId -eq $run.id -and $R.executedSourceCommit -ceq $run.head_sha -and $run.status -ceq 'completed' -and $run.conclusion -ceq 'success' -and
        $run.path -ceq '.github/workflows/windows-x64-51-build-inputs.yml' -and $run.event -ceq 'workflow_dispatch' -and $run.head_branch -ceq 'opencv5.x' -and
        $run.repository.full_name -ceq 'guojin-yan/OpenCV-CSharp-API') 'Actual successful MSVC run identity drifted.'
    Require ($jobs.total_count -eq 5 -and $jobs.jobs.Count -eq 5 -and (@($jobs.jobs.name | Sort-Object) -join '|') -ceq 'consume (full)|consume (mini)|produce (full)|produce (mini)|validate' -and
        @($jobs.jobs | Where-Object { $_.conclusion -cne 'success' -or $_.run_id -ne $R.runId -or $_.head_sha -cne $R.executedSourceCommit }).Count -eq 0) 'All same-source MSVC jobs must succeed.'
    Require (Same $R.metadata $record.metadata) 'Run metadata byte bindings drifted.'
    Require (Same $R.sourceInputs $actualSources) 'Executed MSVC source bindings drifted.'
    Require (Same $R.generatorInputs $actualGenerators) 'MSVC evidence generator bindings drifted.'
    Require ($R.sourceInputs.Count -eq 22 -and @($R.sourceInputs.path | Select-Object -Unique).Count -eq 22) 'Executed build/collector source inventory incomplete.'
    $expectedSourcePaths = @('.github/workflows/windows-x64-51-preview.yml', '.github/workflows/windows-x64-51-build-inputs.yml',
        'packaging/runtime/runtime-windows-x64-51-preview.json', 'packaging/runtime/runtime-windows-x64-51-preview.schema.json',
        'scripts/HostedWindowsX6451.ps1', 'scripts/Test-WindowsX6451PreviewWorkflow.ps1', 'scripts/Collect-Windows51BuildInputs.ps1',
        'scripts/WindowsBuildInputRetention.Common.ps1', 'tools/HostedWindowsX64PackageSmoke/Program.cs', 'tools/HostedWindowsX64PackageSmoke/consumer.csproj.in',
        'scripts/Build-OpenCV.ps1', 'scripts/Build-Native.ps1', 'scripts/Stage-Runtime.ps1', 'scripts/Pack-Runtime.ps1', 'scripts/Pack-Managed.ps1',
        'scripts/PackageVersion.ps1', 'scripts/Normalize-NuGetPackageDeterminism.ps1', 'scripts/Apply-OpenCvSourcePatches.ps1',
        'scripts/Test-WindowsRuntimePeClosure.ps1', 'packaging/runtime/runtime-package-matrix.json',
        'packaging/runtime/JYPPX.OpenCV.runtime/JYPPX.OpenCV.runtime.csproj', 'Directory.Build.props')
    Require ((($R.sourceInputs.path | Sort-Object) -join '|') -ceq (($expectedSourcePaths | Sort-Object) -join '|')) 'Executed MSVC source path set drifted.'
    Require ($R.invariants.count -eq 131 -and (Same $R.invariants.names $declaredNames) -and (Same $R.invariants.log $record.invariants.log)) 'Executed invariant declaration binding drifted.'
    $started = @([regex]::Matches($invariantLog, 'Z ==> ([^\r\n]+)') | ForEach-Object { $_.Groups[1].Value })
    $passed = @([regex]::Matches($invariantLog, 'Z <== ([^\r\n]+) passed') | ForEach-Object { $_.Groups[1].Value })
    Require ((Same $started $declaredNames) -and (Same $passed $declaredNames) -and $invariantLog.Contains('Project invariant guard suite passed. Guards run: 131.')) 'Original full invariant execution/order drifted.'
    Require ($R.artifacts.Count -eq 4 -and $artifacts.total_count -eq 4 -and $artifacts.artifacts.Count -eq 4 -and
        (@($R.artifacts.name | Sort-Object) -join '|') -ceq 'windows-x64-51-input-consumer-full|windows-x64-51-input-consumer-mini|windows-x64-51-input-producer-full|windows-x64-51-input-producer-mini') 'Original four artifact set drifted.'
    foreach ($artifact in $R.artifacts) {
        $actual = @($artifacts.artifacts | Where-Object id -EQ $artifact.id)
        Require ($actual.Count -eq 1 -and $actual[0].name -ceq $artifact.name -and $actual[0].digest -ceq ('sha256:' + $artifact.archive.sha256) -and $actual[0].size_in_bytes -eq $artifact.archive.bytes -and
            $actual[0].workflow_run.id -eq $R.runId -and $actual[0].workflow_run.head_sha -ceq $R.executedSourceCommit -and
            $artifact.archive.path -ceq "artifacts/opencv-5.1.0-windows-build-inputs/$($R.executedSourceCommit)/$($artifact.name).zip") 'Original artifact digest/run binding drifted.'
    }
    Require (($R.variants.profile -join '|') -ceq 'full|mini') 'MSVC Full/Mini profile inventory drifted.'
    foreach ($variant in $R.variants) {
        $profile = $variant.profile; $producer = $producers[$profile]; $manifest = $manifests[$profile]; $retention = $retentions[$profile]
        Require ((Same $variant.producerFiles $boundSets[$profile].producerFiles) -and (Same $variant.consumerFiles $boundSets[$profile].consumerFiles)) 'Retained profile byte bindings drifted.'
        Require ($producer.sourceCommit -ceq $R.executedSourceCommit -and $producer.runId -ceq [string]$R.runId -and $producer.profile -ceq $profile -and $producer.rid -ceq 'win-x64' -and
            $producer.status -ceq 'verified-hosted-preview-only' -and $producer.nativeArchitecture -ceq 'X64' -and $producer.ctestPassed -eq 3 -and
            $producer.upstream.opencvCommit -ceq 'e4f78fbcf1a773fbed69e14500e8b734963eb585' -and $producer.upstream.contribCommit -ceq 'b67a855188a3d683813731010f6d39ac614733a4' -and
            $producer.nativeFiles.Count -eq $(if ($profile -ceq 'full') { 18 } else { 7 }) -and -not $producer.publicationAllowed -and -not $producer.activeIdentityPromoted) 'Official same-run producer identity drifted.'
        Assert-Manifest $manifest $producer $variant.summary
        $buildPlan = Read-Json (Join-Path $repo "$prefix/$profile/producer/build-plan.stdout.log")
        Require ($manifest.roots.build -ceq $buildPlan.BuildDir -and $manifest.roots.install -ceq $buildPlan.InstallRoot) 'Actual build/install root binding drifted.'
        foreach ($label in @('opencv', 'build', 'install', 'wrapper', 'package-native')) {
            Require ($manifest.roots[$label].Replace('\', '/').StartsWith($manifest.roots.workspace.Replace('\', '/').TrimEnd('/') + '/', [StringComparison]::OrdinalIgnoreCase)) 'An internal producer root escaped its fresh workspace.'
        }
        $collectorPaths = @('.github/workflows/windows-x64-51-build-inputs.yml', 'scripts/Collect-Windows51BuildInputs.ps1', 'scripts/WindowsBuildInputRetention.Common.ps1')
        Require ((($manifest.context.sourceInputs.path | Sort-Object) -join '|') -ceq (($collectorPaths | Sort-Object) -join '|')) 'Snapshot collector source set drifted.'
        foreach ($collectorInput in $manifest.context.sourceInputs) {
            $original = @($R.sourceInputs | Where-Object path -CEQ $collectorInput.path)
            Require ($original.Count -eq 1 -and (Same $collectorInput $original[0])) 'Original collector source bytes drifted.'
        }
        Require ((Same $retention.context $manifest.context) -and $retention.status -ceq 'verified-input-retention-only') 'Original retention summary identity drifted.'
        Assert-Limits $retention.limits
        foreach ($name in @('files', 'retainedFiles', 'trackingLogs', 'externalToolchainInputs')) { Require ($retention[$name] -eq $variant.summary[$name]) 'Original retention summary count drifted.' }
        $archive = @($retention.artifacts | Where-Object path -CEQ 'msvc-build-inputs.zip')
        Require ($archive.Count -eq 1 -and $variant.snapshotArchive.sha256 -ceq $archive[0].sha256 -and $variant.snapshotArchive.bytes -eq $archive[0].bytes -and
            $variant.snapshotArchive.path -ceq "artifacts/opencv-5.1.0-windows-build-inputs/$($R.executedSourceCommit)/artifacts/windows-x64-51-input-producer-$profile/build-inputs/msvc-build-inputs.zip") 'Nested snapshot archive binding drifted.'
        $execution = $executions[$profile]
        Require ($execution.sourceCommit -ceq $R.executedSourceCommit -and $execution.runId -ceq [string]$R.runId -and $execution.profile -ceq $profile -and
            $execution.producerManifest.sha256 -ceq $variant.producerFiles[0].sha256 -and $execution.nativeManagedExecutions -eq 2 -and $execution.nativeAotPublishes -eq 1 -and
            $execution.nativeAotExecutions -eq 1 -and -not $execution.publicationAllowed -and -not $execution.activeIdentityPromoted) 'Same-run fresh consumer execution binding drifted.'
        foreach ($mode in @('net8.0', 'net10.0', 'aot')) {
            $consumer = $consumers[$profile][$mode]
            foreach ($name in @('sourceCommit', 'runId', 'profile', 'rid', 'nativeFiles', 'publicationAllowed', 'activeIdentityPromoted')) { Require (Same $consumer[$name] $producer[$name]) 'Fresh consumer producer/native identity drifted.' }
            Require ($consumer.mode -ceq $mode -and $consumer.exitCode -eq 0 -and $consumer.warningCount -eq 0) 'Fresh consumer status drifted.'
            if ($mode -ceq 'aot') { foreach ($name in @('publishAot', 'publishTrimmed', 'publishSingleFile', 'selfContained')) { Require ($consumer[$name] -eq $true) 'NativeAOT execution mode drifted.' } }
            foreach ($package in $producer.packages) {
                $restored = @($consumer.packageArchives | Where-Object { ($_.path -split '/')[-1] -ceq $package.path.ToLowerInvariant() })
                Require ($restored.Count -eq 1 -and $restored[0].sha256 -ceq $package.sha256 -and $restored[0].bytes -eq $package.bytes) 'Original package restore bytes drifted.'
            }
            $stdout = [IO.File]::ReadAllText((Join-Path $repo "$prefix/$profile/consumer/$mode/execute.stdout.log"))
            Require ($stdout.TrimEnd().EndsWith('HOSTED_WINDOWS_X64_51_SMOKE_OK')) 'Fresh consumer native smoke marker missing.'
        }
    }
    Require ((Same $R.failedRuns $record.failedRuns) -and ($R.failedRuns.id -join '|') -ceq '46490908752|46492821411|46496226308|46499575697') 'Failed validation/retention history was lost or promoted.'
    foreach ($failed in $R.failedRuns) {
        $actual = $failures[[string]$failed.id]
        Require ($failed.sourceCommit -ceq $actual.run.head_sha -and $actual.run.conclusion -ceq 'failure' -and $actual.run.status -ceq 'completed' -and
            $actual.run.id -eq $failed.id -and $failed.id -ne $run.id -and @($actual.jobs.jobs | Where-Object { $_.name -ceq $failed.failedJob -and $_.conclusion -ceq 'failure' }).Count -eq 1) 'Original failed run identity drifted.'
        if ($failed.id -eq 46496226308) {
            Require ($failed.diagnostics.Count -eq 2 -and $failed.artifact.id -eq 15416680022 -and $failed.artifact.archive.sha256 -ceq '0228ad6974f9152fdabbd3a48b746ab6f7208f09e42a4668b3ed9fa4cf536b44') 'Original extended-drive failure artifact binding drifted.'
            $bytes = [IO.File]::ReadAllBytes((Join-Path $repo $failed.diagnostics[0].path))
            Require ([Text.Encoding]::Unicode.GetString($bytes).Contains('\\?\D:\')) 'Original MSVC extended-drive spelling is missing.'
            $parsed = @(Read-WindowsBuildTrackingLog -Bytes $bytes)
            Require ($parsed.Count -eq 1 -and $parsed[0].files.Count -eq 49 -and $parsed[0].files[0] -match '^D:\\A\\_TEMP\\.*\\HB-COMMON\.OBJ$') 'Real MSVC long-path regression sample no longer resolves.'
        } else { Require ($failed.diagnostics.Count -eq 0 -and $null -eq $failed.artifact) 'Unobserved failure diagnostics were invented.' }
    }
}
Assert-Record $record
$fixtures = [ordered]@{
    'wrong source' = { param($r) $r.executedSourceCommit = '0' * 40 }
    'wrong run' = { param($r) $r.runId = 1 }
    'wrong RID' = { param($r) $r.rid = 'win-arm64' }
    'wrong version' = { param($r) $r.packageVersion = '5.0.0' }
    'source bytes' = { param($r) $r.sourceInputs[0].sha256 = '0' * 64 }
    'source omitted' = { param($r) $r.sourceInputs = @($r.sourceInputs | Select-Object -Skip 1) }
    'generator bytes' = { param($r) $r.generatorInputs[0].sha256 = '0' * 64 }
    'artifact bytes' = { param($r) $r.artifacts[0].archive.sha256 = '0' * 64 }
    'artifact omitted' = { param($r) $r.artifacts = @($r.artifacts | Select-Object -Skip 1) }
    'profile omitted' = { param($r) $r.variants = @($r.variants[0]) }
    'profile substituted' = { param($r) $r.variants[1] = $r.variants[0] }
    'manifest bytes' = { param($r) $r.variants[0].producerFiles[5].sha256 = '0' * 64 }
    'snapshot bytes' = { param($r) $r.variants[0].snapshotArchive.sha256 = '0' * 64 }
    'retained count' = { param($r) $r.variants[0].summary.retainedFiles-- }
    'tracking count' = { param($r) $r.variants[0].summary.trackingGroups-- }
    'consumer bytes' = { param($r) $r.variants[0].consumerFiles[0].sha256 = '0' * 64 }
    'suite order' = { param($r) $r.invariants.names = @($r.invariants.names | Sort-Object) }
    'suite omitted' = { param($r) $r.invariants.count-- }
    'failure promoted' = { param($r) $r.failedRuns[0].id = $r.runId }
}
foreach ($limit in $limitNames) { $name = $limit; $fixtures["premature $limit"] = { param($r) $r.limits[$name] = $true }.GetNewClosure() }
foreach ($fixture in $fixtures.GetEnumerator()) {
    $mutant = $json | ConvertFrom-Json -AsHashtable
    & $fixture.Value $mutant
    $rejected = $false; try { Assert-Record $mutant } catch { $rejected = $true }
    Require $rejected "MSVC evidence guard accepted tampering: $($fixture.Key)"
}
$manifestFixtures = [ordered]@{
    'local substituted for hosted' = { param($m) $m.context.hosted = $false }
    'unretained original log' = { param($m) $m.files[0].retained = $false; $m.trackingLogs[0].sha256 = '0' * 64 }
    'unsafe original path' = { param($m) $m.files[0].path = 'roots/build/../escape.obj' }
    'omitted observed file' = { param($m) $m.files = @($m.files | Select-Object -Skip 1) }
    'native object substitution' = { param($m) $m.context.nativeBindings[0].sha256 = '0' * 64 }
    'external files promoted to retained' = { param($m) $m.externalToolchainInputs[0].retained = $true }
    'tracking log omitted' = { param($m) $m.trackingLogs = @($m.trackingLogs | Select-Object -Skip 1) }
    'original paths duplicated' = { param($m) $m.files[1].originalPath = $m.files[0].originalPath }
    'installed headers omitted' = { param($m) [void]$m.roots.Remove('install') }
    'generated workspace omitted' = { param($m) [void]$m.roots.Remove('workspace') }
}
foreach ($fixture in $manifestFixtures.GetEnumerator()) {
    $mutant = ($manifests.full | ConvertTo-Json -Depth 100) | ConvertFrom-Json -AsHashtable
    & $fixture.Value $mutant
    $rejected = $false; try { Assert-Manifest $mutant $producers.full $record.variants[0].summary } catch { $rejected = $true }
    Require $rejected "MSVC manifest guard accepted tampering: $($fixture.Key)"
}
$archivesChecked = 0
foreach ($variant in $record.variants) {
    $archive = Join-Path $repo $variant.snapshotArchive.path
    if (Test-Path -LiteralPath $archive -PathType Leaf) {
        Require ((Get-Item -LiteralPath $archive).Length -eq $variant.snapshotArchive.bytes -and (Get-WindowsRetentionHash $archive) -ceq $variant.snapshotArchive.sha256) 'Original snapshot archive bytes drifted.'
        Test-WindowsBuildInputSnapshot -Directory (Split-Path -Parent $archive)
        $archivesChecked++
    } elseif ($RequireArtifacts) { throw 'Required original MSVC snapshot archive missing.' }
}
Write-Host "WINDOWS_51_BUILD_INPUT_EVIDENCE_OK profiles=2 native_bindings=25 same_run_consumers=6 executed_invariants=131 negative_fixtures=$($fixtures.Count + $manifestFixtures.Count) snapshot_archives_checked=$archivesChecked attribution_complete=false publication=false"
