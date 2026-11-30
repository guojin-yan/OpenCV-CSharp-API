param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$contractPath = Join-Path $repo 'packaging/runtime/runtime-hosted-linux-aot-preview.json'
$schema = Join-Path $repo 'packaging/runtime/runtime-hosted-linux-aot-preview.schema.json'
$contract = Get-Content -LiteralPath $contractPath -Raw | ConvertFrom-Json
$workflow = [IO.File]::ReadAllText((Join-Path $repo '.github/workflows/linux-native-aot-preview.yml')).Replace("`r`n", "`n")
$python = [IO.File]::ReadAllText((Join-Path $repo 'scripts/HostedLinux51Aot.py'))
$initializer = [IO.File]::ReadAllText((Join-Path $repo 'scripts/Initialize-HostedLinux51Aot.sh'))
$program = [IO.File]::ReadAllText((Join-Path $repo 'tools/HostedLinuxAotPackageSmoke/Program.cs'))
$project = [IO.File]::ReadAllText((Join-Path $repo 'tools/HostedLinuxAotPackageSmoke/consumer.csproj.in'))
function Assert-True([bool]$Condition, [string]$Issue) { if (-not $Condition) { throw $Issue } }
function Test-Boundary($Contract, [string]$Workflow) {
    Assert-True (Test-Json -Json ($Contract | ConvertTo-Json -Depth 12 -Compress) -SchemaFile $schema -ErrorAction SilentlyContinue) 'AOT preview contract/schema boundary drifted.'
    Assert-True ($Workflow -match '(?m)^on:\n  workflow_dispatch:\n' -and $Workflow -notmatch '(?m)^  (?:push|pull_request|schedule|workflow_call):') 'AOT execution must remain an explicit manual dispatch.'
    Assert-True ($Workflow -notmatch '(?i)(?:contents|packages|id-token):\s*write|nuget\s+push|gh\s+release|gh\s+api.+--method|workflow_run:') 'AOT workflow acquired publication or write permission.'
    foreach ($token in @("github.repository == 'guojin-yan/OpenCV-CSharp-API'", 'fetch-depth: 0', 'actions: read',
        'Test-GenericLinuxHosted51Evidence.ps1', 'Test-GenericLinuxArm64Hosted51Evidence.ps1', 'Test-HostedLinux51AotWorkflow.ps1',
        'needs: validate', 'fail-fast: false', 'runs-on: ${{ matrix.runner }}', 'HostedLinux51Aot.py prepare',
        'HostedLinux51Aot.py host', 'if: always()', 'hosted-linux-aot-${{ matrix.architecture }}-${{ matrix.profile }}')) {
        Assert-True ($Workflow.Contains($token)) "AOT workflow is missing a required input/execution boundary: $token"
    }
    $rows = @([regex]::Matches($Workflow, '(?m)^          - architecture: (x64|arm64)\n            profile: (full|mini)\n            runner: ([a-z0-9.-]+)$') | ForEach-Object {
        "$($_.Groups[1].Value)/$($_.Groups[2].Value)/$($_.Groups[3].Value)"
    })
    Assert-True (($rows -join '|') -ceq 'x64/full/ubuntu-24.04|x64/mini/ubuntu-24.04|arm64/full/ubuntu-24.04-arm|arm64/mini/ubuntu-24.04-arm') 'AOT matrix must use native x64 and ARM64 runners for both profiles.'
    Assert-True ($Workflow.IndexOf('Test-HostedLinux51AotWorkflow.ps1') -lt $Workflow.IndexOf('  aot:')) 'AOT boundary validation must precede compilation.'
    foreach ($architecture in $Contract.architectures) {
        Assert-True ($initializer.Contains($architecture.sdkSha512)) 'Initializer lost its pinned official SDK digest.'
    }
}
Test-Boundary $contract $workflow
foreach ($token in @('SafeApiRedirect', 'redirected.remove_header("Authorization")', 'githubDigest', 'bundle.testzip()',
    'packageSourceCommit', 'sourceInputs', 'cross compilation is forbidden', 'packageArchives', 'publishedFiles',
    'Microsoft.DotNet.ILCompiler', 'Microsoft.NET.ILLink.Tasks', 'network", "disconnect', 'producerPathsAbsent',
    'dotnetAbsent', 'dynamicCodeSupported', 'loaderOverridesAbsent', 'digest(output / "three-frames.avi")')) {
    Assert-True ($python.Contains($token)) "AOT implementation lost a package/toolchain/execution check: $token"
}
foreach ($token in @('Architecture.Arm64', 'Architecture.X64', '!RuntimeFeature.IsDynamicCodeSupported', '!RuntimeFeature.IsDynamicCodeCompiled',
    'pngPixelsExact=true', 'videoEof=true', 'dnnInferenceCount=2', 'entrypoint-absent', 'libcoreclr', 'HOSTED_LINUX_AOT_SMOKE_OK')) {
    Assert-True ($program.Contains($token)) "AOT smoke lost a required actual execution check: $token"
}
foreach ($token in @('<RuntimeIdentifier>__RID__</RuntimeIdentifier>', '<PublishAot>true</PublishAot>', '<SelfContained>true</SelfContained>',
    '<PublishTrimmed>true</PublishTrimmed>', '<PublishSingleFile>true</PublishSingleFile>', '<NuGetAudit>true</NuGetAudit>',
    '<RuntimeFrameworkVersion>10.0.15</RuntimeFrameworkVersion>', 'NU1903;IL2026;IL3050', '__RUNTIME_PACKAGE__')) {
    Assert-True ($project.Contains($token)) "AOT consumer project lost a required property: $token"
}
$mutations = @(
    { param($c) $c.publicationAllowed = $true },
    { param($c) $c.activeIdentityPromoted = $true },
    { param($c) $c.crossCompilationAllowed = $true },
    { param($c) $c.architectures[1].runner = 'ubuntu-24.04' },
    { param($c) $c.architectures[1].sdkSha512 = '0' * 128 },
    { param($c) $c.requiredSymbolMaxima.GLIBC = '2.43' },
    { param($c) $c.targetFramework = 'net8.0' },
    { param($c) $c.consumers = @($c.consumers[0]) },
    { param($c) $c.consumers[0].image = 'ubuntu:latest' },
    { param($c) $c.executions = 11 },
    { param($c) $c.limits.arbitraryModelsValidated = $true }
)
foreach ($action in $mutations) {
    $fixture = $contract | ConvertTo-Json -Depth 12 | ConvertFrom-Json
    & $action $fixture
    $rejected = $false
    try { Test-Boundary $fixture $workflow } catch { $rejected = $true }
    Assert-True $rejected 'A broadened AOT preview contract was accepted.'
}
$workflowFixtures = @(
    $workflow.Replace('contents: read', 'contents: write'),
    $workflow.Replace('runner: ubuntu-24.04-arm', 'runner: ubuntu-24.04'),
    $workflow.Replace('  workflow_dispatch:', "  push:`n  workflow_dispatch:"),
    $workflow.Replace('HostedLinux51Aot.py prepare', 'unverified-download.py prepare'),
    $workflow.Replace('needs: validate', 'needs: unrelated'),
    ($workflow + "`n# dotnet nuget push package.nupkg`n")
)
foreach ($fixture in $workflowFixtures) {
    $rejected = $false
    try { Test-Boundary $contract $fixture } catch { $rejected = $true }
    Assert-True $rejected 'A broadened or unverified AOT workflow was accepted.'
}
Write-Host "HOSTED_LINUX_AOT_WORKFLOW_OK architectures=2 profiles=2 consumers=3 executions=12 negative_fixtures=$($mutations.Count + $workflowFixtures.Count) publication=false"
