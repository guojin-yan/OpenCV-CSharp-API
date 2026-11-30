param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$workflowPath = '.github/workflows/pack.yml'
$workflowFullPath = Join-Path $repo $workflowPath
if (-not (Test-Path -LiteralPath $workflowFullPath -PathType Leaf)) {
    throw "Required workflow was not found: $workflowPath"
}
$workflow = [IO.File]::ReadAllText($workflowFullPath)
$violations = [Collections.Generic.List[object]]::new()

function Assert-Contains {
    param([string]$Needle, [string]$Issue)
    if ($workflow.IndexOf($Needle, [StringComparison]::OrdinalIgnoreCase) -lt 0) {
        $violations.Add([pscustomobject]@{ Issue = $Issue; Text = $Needle })
    }
}

function Assert-NotContains {
    param([string]$Text, [string]$Needle, [string]$Issue)
    if ($Text.IndexOf($Needle, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
        $violations.Add([pscustomobject]@{ Issue = $Issue; Text = $Needle })
    }
}

function Assert-Matches {
    param([string]$Pattern, [string]$Issue)
    if (-not [regex]::IsMatch($workflow, $Pattern, [Text.RegularExpressions.RegexOptions]::Singleline)) {
        $violations.Add([pscustomobject]@{ Issue = $Issue; Text = $Pattern })
    }
}

foreach ($token in @(
        'lifecycle_refresh_candidate:',
        'lifecycle_refresh_rid:',
        'lifecycle_refresh_profile:',
        'lifecycle_refresh_artifact_run_id:',
        'validate-lifecycle-refresh-candidate:',
        'pack-lifecycle-refresh-managed:',
        'pack-lifecycle-refresh-runtime:',
        'verify-lifecycle-refresh-candidate:',
        "packaging/runtime/runtime-lifecycle-refresh-matrix.json",
        'lifecycle-refresh-runtime-input-${{ matrix.rid }}-${{ matrix.profile }}',
        'scripts/Test-LifecycleRefreshRuntimeInputArtifact.ps1',
        'scripts/Pack-Managed.ps1',
        'scripts/Pack-Runtime.ps1',
        'scripts/Test-GitHubPackArtifactMatrixSurface.ps1',
        'scripts/Test-GitHubPackConsumerRestoreSurface.ps1',
        'scripts/Invoke-LifecycleRefreshContainerConsumer.sh',
        'scripts/Test-LifecycleRefreshPackageConsumer.ps1',
        '-CompileNativeSmoke',
        "if (Test-Path -LiteralPath `$openCvInstallDir -PathType Container)",
        "'-OpenCvInstallDir', `$openCvInstallDir",
        'NativeSmokeExecuted = $true',
        'NativeElfAuditSucceeded = $true',
        "'net8.0', 'net10.0'",
        'ConsumerContainerImageId = [string]$image.Id',
        'PublicationAllowed = $false')) {
    Assert-Contains -Needle $token -Issue 'Lifecycle-refresh package/consumer workflow lost a required token'
}

foreach ($jobName in @(
        'pack-lifecycle-refresh-managed:',
        'pack-lifecycle-refresh-runtime:',
        'verify-lifecycle-refresh-candidate:')) {
    $jobMatch = [regex]::Match($workflow, "(?ms)^  $([regex]::Escape($jobName.TrimEnd(':'))):(?<body>.*?)(?=^  [A-Za-z0-9_-]+:|\z)")
    if (-not $jobMatch.Success) {
        $violations.Add([pscustomobject]@{ Issue = 'Lifecycle-refresh package/consumer job was not found'; Text = $jobName })
        continue
    }

    $body = $jobMatch.Groups['body'].Value
    Assert-NotContains -Text $body -Needle 'dotnet nuget push' -Issue 'Candidate package jobs must never publish to a package feed'
    Assert-NotContains -Text $body -Needle 'publish_github_packages' -Issue 'Candidate package jobs must not consume the active publication input'
    Assert-NotContains -Text $body -Needle 'gh release' -Issue 'Candidate package jobs must never create a GitHub release'
}

Assert-Matches -Pattern '(?m)^  pack-managed:\s+needs: validate\s+if: \$\{\{ !inputs\.lifecycle_refresh_candidate && !inputs\.generic_linux_preview \}\}' -Issue 'Active managed packaging must be skipped in candidate and generic preview modes'
Assert-Matches -Pattern '(?m)^  pack-runtime:\s+needs: validate\s+if: \$\{\{ !inputs\.lifecycle_refresh_candidate && !inputs\.generic_linux_preview \}\}' -Issue 'Active runtime packaging must be skipped in candidate and generic preview modes'
Assert-Contains -Needle 'actions: read' -Issue 'Candidate cross-run artifact consumers must request only Actions read permission'

$consumerJob = [regex]::Match($workflow, '(?ms)^  verify-lifecycle-refresh-candidate:(?<body>.*?)(?=^  [A-Za-z0-9_-]+:|\z)').Groups['body'].Value
foreach ($token in @('docker run --rm', '-v "$GITHUB_WORKSPACE:/workspace:ro"', '-v "$evidence_root:/evidence"', 'matrix.container_image', 'native-consumer-$framework.log', 'TARGETED_NATIVE_SMOKE_OK', 'NativeSmokeExecuted = $true')) {
    if (-not $consumerJob.Contains($token, [StringComparison]::Ordinal)) {
        $violations.Add([pscustomobject]@{ Issue = 'Candidate native execution must use an independent pinned container and checked execution logs'; Text = $token })
    }
}
$consumerScript = [IO.File]::ReadAllText((Join-Path $repo 'scripts/Invoke-LifecycleRefreshContainerConsumer.sh'))
foreach ($token in @('alpine.3.23-x64)', 'fedora.44-x64)', 'sha256sum -c -', 'for framework in net8.0 net10.0; do', '-RunNativeSmoke', 'LIFECYCLE_REFRESH_CONSUMER_ELF_OK', 'LD_LIBRARY_PATH', 'OPENCV_RUNTIME_ROOT', 'missing_dependencies=0')) {
    if (-not $consumerScript.Contains($token, [StringComparison]::Ordinal)) {
        $violations.Add([pscustomobject]@{ Issue = 'Candidate container consumer lost its native execution or dependency boundary'; Text = $token })
    }
}
$consumerWrapper = [IO.File]::ReadAllText((Join-Path $repo 'scripts/Test-LifecycleRefreshPackageConsumer.ps1'))
foreach ($token in @('dotnet --list-sdks', "rollForward = 'disable'", "Join-Path `$temporaryRoot 'global.json'", 'Push-Location -LiteralPath $temporaryRoot', 'LIFECYCLE_REFRESH_CONSUMER_SDK',
        'Microsoft.NETCoreSdk.BundledVersions.props', 'KnownFrameworkReference Update=', 'LIFECYCLE_REFRESH_CONSUMER_TARGETING_PACK',
        '$packVersion.Major -eq $expectedVersion.Major', '$packVersion.Minor -eq $expectedVersion.Minor', '$packVersion -ge $expectedVersion',
        "[Environment]::SetEnvironmentVariable('DirectoryBuildTargetsPath', `$previousBuildTargetsPath)")) {
    if (-not $consumerWrapper.Contains($token, [StringComparison]::Ordinal)) {
        $violations.Add([pscustomobject]@{ Issue = 'Candidate consumer must select its matching installed SDK in an isolated directory'; Text = $token })
    }
}

if ($violations.Count -gt 0) {
    Write-Host "Lifecycle-refresh candidate package surface failed with $($violations.Count) violation(s)."
    $violations | ForEach-Object { Write-Host "$($_.Issue) :: $($_.Text)" }
    exit 1
}

Write-Host 'Lifecycle-refresh candidate package/consumer surface passed.'
Write-Host 'Candidate packages execute native smoke on net8.0/net10.0 in an independent pinned container through a non-publishing dispatch path.'
