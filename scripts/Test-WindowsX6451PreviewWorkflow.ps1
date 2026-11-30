param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$schema = Join-Path $repo 'packaging/runtime/runtime-windows-x64-51-preview.schema.json'
$contract = Get-Content -LiteralPath (Join-Path $repo 'packaging/runtime/runtime-windows-x64-51-preview.json') -Raw | ConvertFrom-Json
$workflow = [IO.File]::ReadAllText((Join-Path $repo '.github/workflows/windows-x64-51-preview.yml')).Replace("`r`n", "`n")
$implementation = [IO.File]::ReadAllText((Join-Path $repo 'scripts/HostedWindowsX6451.ps1'))
$program = [IO.File]::ReadAllText((Join-Path $repo 'tools/HostedWindowsX64PackageSmoke/Program.cs'))
$project = [IO.File]::ReadAllText((Join-Path $repo 'tools/HostedWindowsX64PackageSmoke/consumer.csproj.in'))
function Require([bool]$Condition, [string]$Issue) { if (-not $Condition) { throw $Issue } }
function Test-Boundary($Contract, [string]$Workflow) {
    Require (Test-Json -Json ($Contract | ConvertTo-Json -Depth 12 -Compress) -SchemaFile $schema -ErrorAction SilentlyContinue) 'Windows X64 preview contract/schema drifted.'
    Require ($Workflow -match '(?m)^on:\n  workflow_dispatch:\n' -and $Workflow -notmatch '(?m)^  (?:push|pull_request|schedule|workflow_call|workflow_run):') 'Windows X64 preview requires manual dispatch.'
    Require ($Workflow -notmatch '(?i)(?:contents|packages|id-token):\s*write|nuget\s+push|gh\s+release') 'Windows X64 preview gained a publishing path.'
    $jobs = [regex]::Split($Workflow, '(?m)(?=^  (?:validate|produce|consume):$)')
    Require ($jobs.Count -eq 4) 'Expected exactly validation, producer and fresh consumer jobs.'
    Require ($jobs[1].Contains('runs-on: ubuntu-24.04') -and $jobs[1].Contains('Test-ProjectInvariants.ps1') -and
        $jobs[1].IndexOf('Initialize-UpstreamMapSourceEvidence.ps1') -lt $jobs[1].IndexOf('Test-ProjectInvariants.ps1')) 'Complete source validation is required alongside both producers.'
    foreach ($index in @(2, 3)) {
        Require ($jobs[$index].Contains('runs-on: windows-latest') -and $jobs[$index].Contains('profile: [full, mini]') -and
            $jobs[$index].Contains('fail-fast: false') -and $jobs[$index].Contains('if: always()')) 'Both profiles require native X64 runners and retained failure evidence.'
    }
    Require ($jobs[2] -notmatch '(?m)^    needs:' -and $jobs[2].Contains("if: github.repository == 'guojin-yan/OpenCV-CSharp-API'") -and $jobs[2].Contains('-Phase Produce') -and
        $jobs[3].Contains('needs: [validate, produce]') -and $jobs[3].Contains('-Phase Consume') -and
        $jobs[3].Contains('name: windows-x64-51-producer-${{ matrix.profile }}') -and
        $jobs[3].Contains('path: ${{ runner.temp }}/windows-x64-producer-input') -and
        $jobs[3] -notmatch '(?m)^\s+(?:run-id|github-token):') 'The fresh consumer must use its same-run profile artifact.'
    foreach ($token in @("github.repository == 'guojin-yan/OpenCV-CSharp-API'", 'contents: read', 'fetch-depth: 0', '10.0.401', '8.0.423',
        'actions/download-artifact@3e5f45b2cfb9172054b4087a40e8e0b5a5461e7c')) {
        Require ($Workflow.Contains($token)) "Windows X64 workflow lost a required boundary: $token"
    }
}
Test-Boundary $contract $workflow
# CTest 4.3 omits the redundant "0 tests failed" phrase. Exercise the actual
# producer parser against both summaries and require every named test to pass.
$implementationAst = [Management.Automation.Language.Parser]::ParseInput($implementation, [ref]$null, [ref]$null)
$ctestFunction = $implementationAst.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Native-Ctest' }, $true)
Require ($null -ne $ctestFunction) 'The native CTest parser is missing.'
. ([scriptblock]::Create($ctestFunction.Extent.Text))
$ctestCases = @(
    '1/3 Test #1: JYPPX.OpenCV.NativeSmoke ...............   Passed    0.46 sec',
    '2/3 Test #2: JYPPX.OpenCV.NativeAbiGeneratedCheck ...   Passed    3.51 sec',
    '3/3 Test #3: JYPPX.OpenCV.NativeAbiExportAudit ......   Passed    4.46 sec'
) -join "`n"
foreach ($summary in @('100% tests passed out of 3', '100% tests passed, 0 tests failed out of 3')) {
    Require (Native-Ctest ($ctestCases + "`n`n" + $summary + "`n")) 'A successful native CTest format was rejected.'
}
$ctestSuccess = $ctestCases + "`n100% tests passed out of 3`n"
$ctestFixtures = @(
    $ctestSuccess.Replace('Passed', 'Failed'),
    $ctestSuccess.Replace('2/3 Test #2: JYPPX.OpenCV.NativeAbiGeneratedCheck ...   Passed    3.51 sec', ''),
    $ctestSuccess.Replace('NativeAbiExportAudit', 'NativeSmoke'),
    $ctestSuccess.Replace('3/3 Test #3', '3/3 Test #2'),
    ($ctestCases + "`n99% tests passed out of 3`n"),
    ($ctestCases + "`n100% tests passed out of 4`n")
)
foreach ($fixture in $ctestFixtures) { Require (-not (Native-Ctest $fixture)) 'Incomplete or failed native CTest output was accepted.' }
. (Join-Path $repo 'scripts/PackageVersion.ps1')
$packageVersions = @([regex]::Matches($implementation, "'-PackageVersion', '([^']+)'") | ForEach-Object { $_.Groups[1].Value })
Require (($packageVersions -join '|') -ceq '5.1.0.0|5.1.0.0') 'Both real packaging commands require the four-part repository version.'
foreach ($version in $packageVersions) {
    $packageIdentity = Assert-OpenCvCSharpPackageVersion -Version $version -OpenCvVersion $contract.openCvVersion -PackageRevision 0
    Require ($packageIdentity.NuGetVersion -ceq $contract.packageVersion) 'The actual packaging arguments normalize to a different NuGet version.'
}
$matrix = Get-Content -LiteralPath (Join-Path $repo 'packaging/runtime/runtime-package-matrix.json') -Raw | ConvertFrom-Json
# Exercise the real pwsh -File argv parser: a separate value beginning with -D
# is treated as a new parameter. The colon form must retain every CMake flag.
foreach ($profile in @('full', 'mini')) {
    $spec = @($matrix.profiles | Where-Object name -CEQ $profile)[0]
    $process = [Diagnostics.Process]::new()
    $process.StartInfo.FileName = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source
    $process.StartInfo.UseShellExecute = $false
    $process.StartInfo.RedirectStandardOutput = $true
    $process.StartInfo.RedirectStandardError = $true
    foreach ($argument in @('-NoProfile', '-File', (Join-Path $repo 'scripts/Build-OpenCV.ps1'), '-Rid', 'win-x64', '-BuildList', $spec.buildList,
        ('-ExtraCMakeArgs:' + $contract.extraCMakeArgs), '-DescribeOnly')) { [void]$process.StartInfo.ArgumentList.Add($argument) }
    Require ($process.Start()) 'Cannot start the actual CMake plan argv check.'
    $outTask = $process.StandardOutput.ReadToEndAsync(); $errTask = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit(30000)) { $process.Kill($true); throw 'CMake argv preflight timed out.' }
    $stdout = $outTask.GetAwaiter().GetResult(); $stderr = $errTask.GetAwaiter().GetResult()
    Require ($process.ExitCode -eq 0 -and [string]::IsNullOrWhiteSpace($stderr)) 'The real pwsh -File CMake argument binding failed.'
    $plan = $stdout | ConvertFrom-Json
    Require ($plan.BuildList -ceq $spec.buildList -and $plan.Platform -ceq 'x64' -and $plan.Generator -ceq 'Visual Studio 18 2026') 'The actual native X64 profile build plan drifted.'
    foreach ($flag in ($contract.extraCMakeArgs -split ' ')) { Require ($plan.CMakeArgs -ccontains $flag) "The CMake argv parser lost a flag: $flag" }
    $process.Dispose()
}
foreach ($token in @('PROCESSOR_ARCHITEW6432', "OSArchitecture.ToString() -ceq 'X64'", "ProcessArchitecture.ToString() -ceq 'X64'",
    'Hostx64', 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64', 'Pe-Machine $cl.FullName', '$cpu.Architecture -eq 9', '-host_arch=x64 -arch=x64', 'MSVC_CXX_ARCHITECTURE_ID',
    'CMAKE_GENERATOR_PLATFORM:INTERNAL=x64', 'CMAKE_CXX_COMPILER_ARCHITECTURE_ID', 'Windows kernels are only available for MSVC ARM64', 'Select-Object -First 1', 'CMAKE_GENERATOR_TOOLSET:INTERNAL=host=x64', "'-T', 'host=x64'", 'CMake selected a foreign host compiler.', 'Pe-Machine $actualCompiler', "'-ExtraCMakeArgs:' +",
    'legacyMlasPatchApplied = $false', 'Require (Native-Ctest ', 'Test-WindowsRuntimePeClosure.ps1', ("'-RuntimeDirectory', " + '$native'), 'The wrapper copied different OpenCV runtime bytes.', "'-PackageVersion', '5.1.0.0'",
    'producerInputs.sourceInputs', 'producer.runId -ceq $env:GITHUB_RUN_ID', 'Microsoft.DotNet.ILCompiler', 'runtime.win-x64.Microsoft.DotNet.ILCompiler',
    'Microsoft.NET.ILLink.Tasks', 'The actual consumer executable is not X64.', 'The consumer restored different package bytes.', 'Unexpected native consumer stderr.')) {
    Require ($implementation.Contains($token)) "Windows X64 implementation lost an execution check: $token"
}
Require ($implementation -notmatch "(?m)^\s+[^#\r\n]*'-WithContrib'" -and $implementation -notmatch 'git.+apply.+windows-x64-mlas') 'Do not expand the fixed Full profile or reapply the obsolete MLAS patch.'
foreach ($token in @('OperatingSystem.IsWindows()', 'Architecture.X64', 'RuntimeFeature.IsDynamicCodeSupported == !aot',
    'RuntimeFeature.IsDynamicCodeCompiled == !aot', 'pngPixelsExact=true', 'videoEof=true', 'dnnInferenceCount=2', 'entrypoint-absent',
    'coreclr.dll', 'clrjit.dll', 'hostfxr.dll', 'Native library loaded outside application directory.', 'HOSTED_WINDOWS_X64_51_SMOKE_OK')) {
    Require ($program.Contains($token)) "Windows X64 actual smoke check missing: $token"
}
foreach ($token in @('<RuntimeIdentifier>win-x64</RuntimeIdentifier>', '<PublishAot>__AOT__</PublishAot>', '<SelfContained>__AOT__</SelfContained>',
    '<PublishTrimmed>__AOT__</PublishTrimmed>', '<PublishSingleFile>__AOT__</PublishSingleFile>', '<NuGetAudit>true</NuGetAudit>', '10.0.15', 'NU1903;IL2026;IL3050')) {
    Require ($project.Contains($token)) "Windows X64 package consumer property missing: $token"
}
$mutations = @(
    { param($c) $c.publicationAllowed = $true },
    { param($c) $c.activeIdentityPromoted = $true },
    { param($c) $c.crossCompilationAllowed = $true },
    { param($c) $c.runner = 'windows-11-vs2026-arm' },
    { param($c) $c.upstream.opencvCommit = '0' * 40 },
    { param($c) $c.upstream.contribCommit = '0' * 40 },
    { param($c) $c.legacyMlasPatchApplied = $true },
    { param($c) $c.profiles = @('mini') },
    { param($c) $c.managedExecutions = 3 },
    { param($c) $c.nativeAotExecutions = 0 },
    { param($c) $c.packageWideAotCompatibility = $true },
    { param($c) $c.completeThirdPartyReview = $true }
)
foreach ($action in $mutations) {
    $fixture = $contract | ConvertTo-Json -Depth 12 | ConvertFrom-Json
    & $action $fixture
    $rejected = $false
    try { Test-Boundary $fixture $workflow } catch { $rejected = $true }
    Require $rejected 'A broadened Windows X64 contract was accepted.'
}
$fixtures = @(
    $workflow.Replace('contents: read', 'contents: write'),
    $workflow.Replace('windows-latest', 'windows-11-vs2026-arm'),
    $workflow.Replace('  workflow_dispatch:', "  push:`n  workflow_dispatch:"),
    $workflow.Replace('Test-ProjectInvariants.ps1', 'Test-SmallSubset.ps1'),
    $workflow.Replace('needs: [validate, produce]', 'needs: produce'),
    $workflow.Replace('needs: [validate, produce]', 'needs: validate'),
    $workflow.Replace('profile: [full, mini]', 'profile: [mini]'),
    $workflow.Replace('name: windows-x64-51-producer-${{ matrix.profile }}', 'name: unrelated-artifact'),
    $workflow.Replace('path: ${{ runner.temp }}/windows-x64-producer-input', "run-id: 123`n          path: `${{ runner.temp }}/windows-x64-producer-input"),
    ($workflow + "`n# dotnet nuget push package.nupkg`n")
)
foreach ($fixture in $fixtures) {
    $rejected = $false
    try { Test-Boundary $contract $fixture } catch { $rejected = $true }
    Require $rejected 'An unvalidated or broadened Windows X64 workflow was accepted.'
}
Write-Host "WINDOWS_X64_51_WORKFLOW_OK profiles=2 managed=4 aot=2 negative_fixtures=$($mutations.Count + $fixtures.Count + $ctestFixtures.Count) publication=false"
