[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ProducerRoot,
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WindowsBuildInputRetention.Common.ps1')
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$root = (Resolve-Path -LiteralPath $ProducerRoot).Path
$work = $root + '-work'
$producer = Get-Content -LiteralPath (Join-Path $root 'producer.json') -Raw | ConvertFrom-Json
$inputs = Get-Content -LiteralPath (Join-Path $root 'inputs.json') -Raw | ConvertFrom-Json
$plan = Get-Content -LiteralPath (Join-Path $root 'build-plan.stdout.log') -Raw | ConvertFrom-Json
$commit = ([string](& git -C $repo rev-parse HEAD)).Trim()
if ($LASTEXITCODE -ne 0 -or $env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_REPOSITORY -cne 'guojin-yan/OpenCV-CSharp-API' -or
    $producer.sourceCommit -cne $commit -or $commit -cne $env:GITHUB_SHA -or $producer.runId -cne $env:GITHUB_RUN_ID -or
    $producer.rid -cne 'win-x64' -or $producer.status -cne 'verified-hosted-preview-only' -or $producer.ctestPassed -ne 3 -or
    $producer.publicationAllowed -or $producer.activeIdentityPromoted -or $inputs.sourceCommit -cne $commit -or
    $producer.profile -cnotin @('full', 'mini') -or $producer.nativeArchitecture -cne 'X64' -or
    $producer.upstream.opencvCommit -cne 'e4f78fbcf1a773fbed69e14500e8b734963eb585' -or
    $producer.upstream.contribCommit -cne 'b67a855188a3d683813731010f6d39ac614733a4' -or
    @($producer.nativeFiles).Count -ne $(if ($producer.profile -ceq 'full') { 18 } else { 7 })) { throw 'Expected the real same-run Windows x64 producer.' }
foreach ($directory in @($plan.BuildDir, $plan.InstallRoot)) {
    if (-not ([IO.Path]::GetFullPath($directory)).StartsWith($work + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'Producer build/install directory escaped its fresh workspace.' }
}
$roots = [ordered]@{ opencv = Join-Path $work 'source/opencv-5.1.0'; repo = $repo; build = $plan.BuildDir
    install = $plan.InstallRoot; wrapper = Join-Path $work 'native'; workspace = $work
    'package-native' = Join-Path $work 'package-expanded/runtimes/win-x64/native' }
if ($producer.profile -ceq 'full') { $roots.contrib = Join-Path $work 'source/opencv_contrib-5.1.0' }
$nativeBindings = foreach ($file in $producer.nativeFiles) {
    $path = Join-Path $roots['package-native'] $file.path
    if ((Get-Item -LiteralPath $path).Length -ne $file.bytes -or (Get-WindowsRetentionHash $path) -cne $file.sha256) { throw 'Packaged native file differs from its actual producer.' }
    $built = if ($file.path -ceq 'JYPPX.OpenCV.Native.dll') { Join-Path $roots.wrapper ('Release/' + $file.path) } else { Join-Path $roots.build ('bin/Release/' + $file.path) }
    if ((Get-Item -LiteralPath $built).Length -ne $file.bytes -or (Get-WindowsRetentionHash $built) -cne $file.sha256) { throw 'Build output differs from the original packaged DLL bytes.' }
    [ordered]@{ buildPath = $built; packagePath = $path; buildEntry = Resolve-WindowsRetentionEntry -Roots $roots -Path $built
        packageEntry = Resolve-WindowsRetentionEntry -Roots $roots -Path $path; bytes = $file.bytes; sha256 = $file.sha256 }
}
$sourceInputs = foreach ($relative in @('.github/workflows/windows-x64-51-build-inputs.yml', 'scripts/Collect-Windows51BuildInputs.ps1', 'scripts/WindowsBuildInputRetention.Common.ps1')) {
    $path = Join-Path $repo $relative
    [ordered]@{ path = $relative; bytes = (Get-Item -LiteralPath $path).Length; sha256 = Get-WindowsRetentionHash $path }
}
$context = [ordered]@{ hosted = $true; rid = 'win-x64'; profile = $producer.profile; sourceCommit = $commit; runId = $producer.runId
    nativeFiles = @($producer.nativeFiles); nativeBindings = @($nativeBindings); packages = @($producer.packages); sourceInputs = @($sourceInputs) }
$output = Join-Path $root 'build-inputs'
$record = New-WindowsBuildInputSnapshot -Roots $roots -TrackingRoots @($roots.build, $roots.wrapper) -Context $context -OutputRoot $output
$summary = [ordered]@{ schemaVersion = 1; status = 'verified-input-retention-only'; context = $context
    files = @($record.files).Count; retainedFiles = @($record.files | Where-Object retained).Count; trackingLogs = @($record.trackingLogs).Count
    externalToolchainInputs = @($record.externalToolchainInputs).Count; limits = $record.limits
    artifacts = @(@('manifest.json', 'msvc-build-inputs.zip') | ForEach-Object {
        $path = Join-Path $output $_
        [ordered]@{ path = $_; bytes = (Get-Item -LiteralPath $path).Length; sha256 = Get-WindowsRetentionHash $path }
    }) }
Save-WindowsRetentionJson -Path (Join-Path $output 'retention.json') -Value $summary
Write-Host "WINDOWS_51_BUILD_INPUTS_RETAINED profile=$($producer.profile) files=$($summary.retainedFiles) tracking_logs=$($summary.trackingLogs) attribution_complete=false publication=false"
