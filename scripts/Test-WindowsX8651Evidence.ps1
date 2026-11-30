param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path,
    [switch]$RequireArtifacts
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$record = Get-Content -LiteralPath (Join-Path $repo 'packaging/runtime/opencv-5.1.0-hosted-windows-x86-evidence.json') -Raw | ConvertFrom-Json
$schema = Join-Path $repo 'packaging/runtime/opencv-5.1.0-hosted-windows-x86-evidence.schema.json'
$contract = Get-Content -LiteralPath (Join-Path $repo 'packaging/runtime/runtime-windows-x86-51-preview.json') -Raw | ConvertFrom-Json
$matrix = Get-Content -LiteralPath (Join-Path $repo 'packaging/runtime/runtime-package-matrix.json') -Raw | ConvertFrom-Json
function Require([bool]$Condition, [string]$Issue) { if (-not $Condition) { throw $Issue } }
function Hash([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Same($First, $Second) { ($First | ConvertTo-Json -Depth 60 -Compress) -ceq ($Second | ConvertTo-Json -Depth 60 -Compress) }
function Bound($File) {
    $path = [IO.Path]::GetFullPath((Join-Path $repo $File.path))
    Require ($path.StartsWith($repo + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) 'Windows x86 evidence path escaped the repository.'
    Require ((Get-Item -LiteralPath $path).Length -eq $File.bytes -and (Hash $path) -ceq $File.sha256) "Windows x86 evidence bytes drifted: $($File.path)"
    return $path
}
function Read-Bound($File) { Get-Content -LiteralPath (Bound $File) -Raw | ConvertFrom-Json }
$producerAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'scripts/HostedWindowsX8651.ps1'), [ref]$null, [ref]$null)
$ctestFunction = $producerAst.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Native-Ctest' }, $true)
Require ($null -ne $ctestFunction) 'The native CTest output validator is missing.'
. ([scriptblock]::Create($ctestFunction.Extent.Text))
$expectedPaths = [string[]]@('.github/workflows/windows-x86-51-preview.yml', 'packaging/runtime/runtime-windows-x86-51-preview.json',
    'packaging/runtime/runtime-windows-x86-51-preview.schema.json', 'scripts/HostedWindowsX8651.ps1', 'scripts/Test-WindowsX8651PreviewWorkflow.ps1',
    'tools/HostedWindowsX86PackageSmoke/Program.cs', 'tools/HostedWindowsX86PackageSmoke/consumer.csproj.in', 'scripts/Build-OpenCV.ps1',
    'scripts/Build-Native.ps1', 'scripts/Stage-Runtime.ps1', 'scripts/Pack-Runtime.ps1', 'scripts/Pack-Managed.ps1', 'scripts/PackageVersion.ps1',
    'scripts/Normalize-NuGetPackageDeterminism.ps1', 'scripts/Apply-OpenCvSourcePatches.ps1', 'scripts/Test-WindowsRuntimePeClosure.ps1',
    'packaging/runtime/runtime-package-matrix.json', 'packaging/runtime/JYPPX.OpenCV.runtime/JYPPX.OpenCV.runtime.csproj', 'Directory.Build.props')
[Array]::Sort($expectedPaths, [StringComparer]::Ordinal)
$sourceInputs = @($expectedPaths | ForEach-Object {
    $path = Join-Path $repo $_
    $executed = & git -C $repo show "$($record.executedSourceCommit):$_"
    Require ($LASTEXITCODE -eq 0) 'Executed Windows x86 source is missing.'
    $text = ($executed -join "`n").TrimEnd() + "`n"
    Require ($text -ceq ([IO.File]::ReadAllText($path).Replace("`r`n", "`n").TrimEnd() + "`n")) "Executed Windows x86 source changed: $_"
    $bytes = [Text.Encoding]::UTF8.GetBytes($text)
    [pscustomobject]@{ path = $_; bytes = $bytes.Length; sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() }
})
& git -C $repo merge-base --is-ancestor $record.executedSourceCommit HEAD 2>$null
Require ($LASTEXITCODE -eq 0) 'Executed Windows x86 source is not an ancestor of HEAD.'
function Test-Record($Record, [bool]$CheckArtifacts) {
    Require (Test-Json -Json ($Record | ConvertTo-Json -Depth 60 -Compress) -SchemaFile $schema -ErrorAction SilentlyContinue) 'Windows x86 evidence/schema drifted.'
    Require ($Record.status -ceq 'verified-hosted-preview-only' -and $Record.openCvVersion -ceq '5.1.0' -and $Record.packageVersion -ceq '5.1.0' -and
        $Record.rid -ceq 'win-x86' -and $Record.hosted -and -not $Record.publicationAllowed -and -not $Record.activeIdentityPromoted) 'Windows x86 preview identity drifted.'
    Require (Same $Record.sourceInputs $sourceInputs) 'Windows x86 executed source input binding drifted.'
    Require ($Record.artifactDirectory -ceq "artifacts/opencv-5.1.0-hosted-windows-x86/$($Record.executedSourceCommit)" -and
        $Record.run.sourceCommit -ceq $Record.executedSourceCommit -and $Record.run.conclusion -ceq 'success' -and
        $Record.run.workflow -ceq '.github/workflows/windows-x86-51-preview.yml' -and
        $Record.run.url -ceq "https://github.com/guojin-yan/OpenCV-CSharp-API/actions/runs/$($Record.run.id)") 'Windows x86 run identity drifted.'
    $coverage = '{"nativeUpstreamBuilds":1,"nativeCtestPassed":3,"managedFrameworks":15,"managedExecutions":2,"nativeAotPublishes":0,"nativeAotExecutions":0,"publishWarnings":0,"hostArchitecture":"X64","targetArchitecture":"X86","wow64Executions":2,"nativeWindowsX86OsValidated":false,"legacyMlasPatchApplied":false,"packageWideAotCompatibility":false,"consumersWithoutInstalledSdk":false,"arbitraryModelsValidated":false,"cameraNetworkValidated":false,"completeThirdPartyReview":false,"finalReleaseSetComplete":false}' | ConvertFrom-Json
    Require (Same $Record.coverage $coverage) 'Windows x86 coverage exceeded actual preview execution.'
    Require ($Record.run.metadata.Count -eq 3) 'Windows x86 run metadata is incomplete.'
    $run = Read-Bound $Record.run.metadata[0]; $jobs = Read-Bound $Record.run.metadata[1]; $artifacts = Read-Bound $Record.run.metadata[2]
    Require ($run.id -eq $Record.run.id -and $run.head_sha -ceq $Record.executedSourceCommit -and $run.path -ceq $Record.run.workflow -and
        $run.event -ceq 'workflow_dispatch' -and $run.head_branch -ceq 'opencv5.x' -and $run.status -ceq 'completed' -and $run.conclusion -ceq 'success') 'Actual Windows x86 run metadata drifted.'
    Require ($jobs.total_count -eq 3 -and $jobs.jobs.Count -eq 3 -and
        (@($jobs.jobs.name | Sort-Object) -join '|') -ceq 'consume (full)|produce (full)|validate' -and
        @($jobs.jobs | Where-Object { $_.conclusion -cne 'success' -or $_.run_id -ne $run.id -or $_.head_sha -cne $run.head_sha }).Count -eq 0) 'Native Windows x86 jobs did not all finish successfully.'
    Require ($Record.run.artifacts.Count -eq 2 -and $artifacts.total_count -eq 2 -and $artifacts.artifacts.Count -eq 2 -and
        @($Record.run.artifacts.id | Select-Object -Unique).Count -eq 2 -and
        (@($Record.run.artifacts.name | Sort-Object) -join '|') -ceq 'windows-x86-51-consumer-full|windows-x86-51-producer-full') 'Windows x86 artifact set is incomplete.'
    foreach ($artifact in $Record.run.artifacts) {
        $actual = @($artifacts.artifacts | Where-Object id -EQ $artifact.id)
        Require ($actual.Count -eq 1 -and $actual[0].name -ceq $artifact.name -and -not $actual[0].expired -and
            $actual[0].digest -ceq $artifact.githubDigest -and $artifact.githubDigest -ceq ('sha256:' + $artifact.sha256)) 'Windows x86 artifact GitHub digest binding drifted.'
        if ($CheckArtifacts) {
            $path = Join-Path $repo "$($Record.artifactDirectory)/$($artifact.name).zip"
            Require ((Get-Item -LiteralPath $path).Length -eq $artifact.archiveBytes -and (Hash $path) -ceq $artifact.sha256) 'Original Windows x86 artifact bytes drifted.'
        }
    }
    $audit = Read-Bound $Record.independentAudit
    Require ($audit.status -ceq 'passed' -and $audit.runId -eq $run.id -and $audit.sourceCommit -ceq $run.head_sha -and
        $audit.githubArtifactArchives -eq 2 -and $audit.fullInvariantSuite -eq 126 -and $audit.nativePeFiles -eq 18 -and $audit.consumerExecutables -eq 2 -and
        $audit.nativeManagedExecutions -eq 2 -and $audit.nativeAotExecutions -eq 0 -and $audit.wow64Executions -eq 2 -and $audit.independentlyDecodedPngs -eq 2 -and
        $audit.independentlyDecodedVideoFrames -eq 6) 'Independent PE/package/media/full-guard audit is incomplete.'
    Require ($Record.variants.Count -eq 1 -and $Record.variants[0].profile -ceq 'full') 'Windows x86 profile set drifted.'
    foreach ($variant in $Record.variants) {
        $profile = $variant.profile; $modules = @($matrix.profiles | Where-Object name -CEQ $profile)[0].modules
        $producer = Read-Bound $variant.producer
        Require ($producer.profile -ceq $profile -and $producer.rid -ceq 'win-x86' -and $producer.sourceCommit -ceq $run.head_sha -and
            $producer.runId -ceq [string]$run.id -and $producer.ctestPassed -eq 3 -and (Same $producer.modules $modules) -and
            $producer.abiFunctions -eq $(if ($profile -ceq 'full') { 2669 } else { 527 }) -and (Same $producer.upstream $contract.upstream) -and
            $producer.nativeArchitecture -ceq 'X86' -and $producer.hostArchitecture -ceq 'X64' -and $producer.targetExecution -ceq 'WoW64' -and
            -not $producer.legacyMlasPatchApplied -and -not $producer.publicationAllowed -and -not $producer.activeIdentityPromoted) 'Windows x86 producer profile/source/build identity drifted.'
        Require ($producer.nativeFiles.Count -eq ($modules.Count + 1) -and $variant.packages.Count -eq 2) 'Windows x86 package/module closure count drifted.'
        $nativeNames = @('JYPPX.OpenCV.Native.dll') + @($modules | ForEach-Object { "opencv_$($_)510.dll" })
        Require ((@($producer.nativeFiles.path | Sort-Object) -join '|') -ceq (@($nativeNames | Sort-Object) -join '|')) 'Windows x86 native module names drifted.'
        $audited = @($audit.variants | Where-Object profile -CEQ $profile)
        Require ($audited.Count -eq 1 -and $audited[0].nativePeFiles -eq $producer.nativeFiles.Count -and $audited[0].abiExports -eq $producer.abiFunctions -and
            ($audited[0].packageHashes -join '|') -ceq ($variant.packages.sha256 -join '|')) 'Independent Windows x86 package/ABI audit binding drifted.'
        foreach ($package in $variant.packages) {
            $packageName = ($package.path -split '/')[-1]
            $measured = @($producer.packages | Where-Object path -CEQ $packageName)
            Require ($measured.Count -eq 1 -and $measured[0].sha256 -ceq $package.sha256 -and $measured[0].bytes -eq $package.bytes) 'Original Windows x86 package manifest binding drifted.'
        }
        foreach ($inputFile in @($variant.producerInputs, $variant.consumerInputs)) {
            $identity = Read-Bound $inputFile; $hostInfo = $identity.host
            Require ($identity.sourceCommit -ceq $run.head_sha -and $identity.runId -ceq [string]$run.id -and $identity.profile -ceq $profile -and
                (Same $identity.sourceInputs $Record.sourceInputs) -and $hostInfo.runnerArch -ceq 'X64' -and $hostInfo.osArchitecture -ceq 'X64' -and
                $hostInfo.processArchitecture -ceq 'X64' -and $hostInfo.cpuArchitecture -eq 9 -and $hostInfo.compilerPeMachine -eq 0x8664 -and $hostInfo.targetArchitecture -ceq 'X86' -and
                $hostInfo.visualStudio.StartsWith('18.') -and $hostInfo.compiler -match '[\\/]Hostx64[\\/]x86[\\/]cl\.exe$' -and
                $hostInfo.cmakeGeneratorToolset -ceq 'host=x64') 'Actual hosted compiler/CPU architecture drifted.'
        }
        $execution = Read-Bound $variant.execution
        Require ($execution.sourceCommit -ceq $run.head_sha -and $execution.runId -ceq [string]$run.id -and $execution.profile -ceq $profile -and
            $execution.nativeManagedExecutions -eq 2 -and $execution.nativeAotPublishes -eq 0 -and $execution.nativeAotExecutions -eq 0 -and $execution.wow64ExecutionRequired -and
            $execution.producerManifest.sha256 -ceq $variant.producer.sha256 -and -not $execution.publicationAllowed) 'Windows x86 execution/producer binding drifted.'
        foreach ($log in $variant.producerLogs) { [void](Bound $log) }
        foreach ($name in @('opencv', 'wrapper')) {
            $cache = @($variant.producerLogs | Where-Object { $_.path.EndsWith('/' + $name + '-CMakeCache.txt') })
            Require ($cache.Count -eq 1 -and [IO.File]::ReadAllText((Bound $cache[0])).Contains('CMAKE_GENERATOR_TOOLSET:INTERNAL=host=x64')) 'Actual CMake native Windows x86 host toolset cache is missing.'
            $proof = @($variant.producerLogs | Where-Object { $_.path.EndsWith('/' + $name + '-CMakeCXXCompiler.cmake') })
            Require ($proof.Count -eq 1 -and [IO.File]::ReadAllText((Bound $proof[0])) -match '(?im)^set\(CMAKE_CXX_COMPILER "[^"\n]+[\\/]Hostx64[\\/]x86[\\/]cl\.exe"\)') 'Actual CMake compiler path is not native Windows x86.'
        }
        $ctest = @($variant.producerLogs | Where-Object { $_.path.EndsWith('/wrapper-build.stdout.log') })[0]
        Require (Native-Ctest ([IO.File]::ReadAllText((Bound $ctest)))) 'Actual native CTest results are incomplete.'
        $peLog = @($variant.producerLogs | Where-Object { $_.path.EndsWith('/pe-audit.stdout.log') })[0]
        Require ([IO.File]::ReadAllText((Bound $peLog)).Contains("WINDOWS_PE_AUDIT_OK rid=win-x86 profile=$profile files=$($modules.Count+1) machine=I386")) 'Actual native PE closure audit is missing.'
        Require ($variant.consumers.Count -eq 2 -and ($variant.consumers.mode -join '|') -ceq 'net8.0|net10.0') 'Windows x86 managed consumer set drifted.'
        foreach ($consumer in $variant.consumers) {
            $actual = Read-Bound $consumer.evidence; $values = $consumer.results
            Require ($actual.sourceCommit -ceq $run.head_sha -and $actual.runId -ceq [string]$run.id -and $actual.profile -ceq $profile -and
                $actual.mode -ceq $consumer.mode -and $actual.exitCode -eq 0 -and $actual.warningCount -eq 0 -and (Same $actual.nativeFiles $producer.nativeFiles) -and
                -not $actual.publishAot -and -not $actual.publishTrimmed -and -not $actual.publishSingleFile -and $actual.selfContained -and -not $actual.publicationAllowed -and -not $actual.activeIdentityPromoted) 'Actual native Windows x86 managed result drifted.'
            Require ($values.architecture -ceq 'X86' -and $values.wow64 -ceq 'true' -and $values.pointerBits -ceq '32' -and
                $values.processMachine -ceq '0x014c' -and $values.nativeMachine -ceq '0x8664' -and $values.profile -ceq $profile -and $values.openCvVersion -ceq '5.1.0' -and
                $values.managedPackageVersion -ceq '5.1.0' -and $values.nativeAbi -ceq '1' -and $values.pngPixelsExact -ceq 'true' -and
                $values.pngBytes -ceq '71' -and $values.videoFrames -ceq '3' -and $values.videoEof -ceq 'true' -and [int]$values.videoMaxError -le 5 -and
                $values.dynamicCodeSupported -ceq 'true' -and $values.dynamicCodeCompiled -ceq $values.dynamicCodeSupported -and
                $values.externalClrLoaded -ceq $values.dynamicCodeSupported -and $consumer.nativeLoaded.Count -eq $producer.nativeFiles.Count -and
                $values.modelSha256 -ceq '326793cdb2fc2da739a715c3f3ff71d09779b389ad29e56bbfccc4313e900744' -and
                $values.dnnInferenceCount -ceq $(if ($profile -ceq 'full') { '2' } else { '0' }) -and
                $values.dnn -ceq $(if ($profile -ceq 'full') { 'OpenCV-CPU-identity-values-exact' } else { 'entrypoint-absent' })) 'Windows x86 PNG/video/ONNX/JIT result values drifted.'
            Require ($consumer.logs.Count -eq 6 -and $consumer.projectFiles.Count -eq 4 -and $consumer.media.Count -eq 2) 'Windows x86 retained execution files are incomplete.'
            foreach ($log in $consumer.logs) {
                $text = [IO.File]::ReadAllText((Bound $log))
                if ($log.path -match '/(?:restore|publish)\.') { Require ($text -notmatch '(?im)\bwarning\b|\bIL[23]\d{3}\b|\bNU\d{4}\b') 'Unreviewed Windows x86 restore/publish warning.' }
                if ($log.path.EndsWith('/execute.stdout.log')) {
                    Require ($text.TrimEnd().EndsWith('HOSTED_WINDOWS_X86_51_SMOKE_OK')) 'Actual Windows x86 execution success marker is missing.'
                    foreach ($property in $values.PSObject.Properties) { Require (($text -split '\r?\n') -ccontains ($property.Name + '=' + $property.Value)) 'Windows x86 result does not match actual stdout.' }
                }
                if ($log.path.EndsWith('/execute.stderr.log')) {
                    $lines = @($text -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                    Require (($profile -ceq 'mini' -and $lines.Count -eq 0) -or ($profile -ceq 'full' -and $lines.Count -le 1 -and
                        @($lines | Where-Object { $_ -notmatch '^\[ WARN:0@\d+(?:\.\d+)?\] global .*net_impl_backend\.cpp:\d+ setPreferableTarget Targets are not supported by the new graph engine for now$' }).Count -eq 0)) 'Unexpected actual Windows x86 execution stderr.'
                }
            }
            foreach ($projectFile in $consumer.projectFiles) { [void](Bound $projectFile) }
            $sdkFile = @($consumer.projectFiles | Where-Object { $_.path.EndsWith('/sdk-version.stdout.log') })[0]
            $sdk = [IO.File]::ReadAllText((Bound $sdkFile)).Trim()
            Require ($sdk -ceq $actual.sdkVersion -and $sdk -ceq $(if ($consumer.mode -ceq 'net8.0') { '8.0.423' } else { '10.0.401' })) 'Actual Windows x86 SDK version drifted.'
            if ($consumer.mode -ceq 'net10.0') { Require ($values.runtimeVersion -ceq '10.0.15') 'Actual x86 runtime version drifted.' }
            Require ((Hash (Bound $consumer.media[0])) -ceq $values.pngSha256 -and $consumer.media[0].bytes -eq 71 -and
                (Hash (Bound $consumer.media[1])) -ceq $values.videoSha256) 'Windows x86 actual PNG/video bytes drifted.'
            foreach ($package in $producer.packages) {
                $cache = @($actual.packageArchives | Where-Object { ($_.path -split '[\\/]')[-1] -ieq $package.path })
                Require ($cache.Count -eq 1 -and $cache[0].bytes -eq $package.bytes -and $cache[0].sha256 -ceq $package.sha256) 'Windows x86 consumer restored different package bytes.'
            }
        }
        if ($CheckArtifacts) { foreach ($package in $variant.packages) { [void](Bound $package) } }
    }
}
Test-Record $record ([bool]$RequireArtifacts)
$mutations = @(
    { param($r) $r.publicationAllowed = $true },
    { param($r) $r.activeIdentityPromoted = $true },
    { param($r) $r.run.id++ },
    { param($r) $r.executedSourceCommit = '0' * 40 },
    { param($r) $r.run.artifacts[0].sha256 = '0' * 64 },
    { param($r) $r.sourceInputs[0].sha256 = '0' * 64 },
    { param($r) $r.coverage.hostArchitecture = 'X86' },
    { param($r) $r.coverage.nativeWindowsX86OsValidated = $true },
    { param($r) $r.coverage.nativeAotExecutions = 1 },
    { param($r) $r.coverage.wow64Executions = 0 },
    { param($r) $r.coverage.packageWideAotCompatibility = $true },
    { param($r) $r.coverage.consumersWithoutInstalledSdk = $true },
    { param($r) $r.coverage.legacyMlasPatchApplied = $true },
    { param($r) $r.variants[0].producer.sha256 = '0' * 64 },
    { param($r) $r.variants[0].consumers[0].results.pngPixelsExact = 'false' },
    { param($r) $r.variants[0].consumers[1].results.dynamicCodeSupported = 'false' },
    { param($r) $r.variants[0].consumers[0].results.dnnInferenceCount = '0' },
    { param($r) $r.variants[0].consumers[0].results.wow64 = 'false' },
    { param($r) $r.variants[0].consumers[0].results.pointerBits = '64' },
    { param($r) $r.variants[0].consumers[0].results.processMachine = '0x8664' },
    { param($r) $r.variants[0].consumers[0].results.nativeMachine = '0xaa64' },
    { param($r) $r.variants[0].consumers = @($r.variants[0].consumers[0]) },
    { param($r) $r.variants[0].profile = 'mini' },
    { param($r) $r.independentAudit.sha256 = '0' * 64 }
)
foreach ($mutation in $mutations) {
    $fixture = $record | ConvertTo-Json -Depth 60 | ConvertFrom-Json
    & $mutation $fixture
    $rejected = $false
    try { Test-Record $fixture $false } catch { $rejected = $true }
    Require $rejected 'A tampered or broadened Windows x86 measurement was accepted.'
}
Write-Host "WINDOWS_X86_51_EVIDENCE_OK builds=1 ctest=3 managed=2 aot=0 wow64=true negative_fixtures=$($mutations.Count) publication=false"
