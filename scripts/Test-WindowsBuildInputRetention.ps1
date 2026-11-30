param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WindowsBuildInputRetention.Common.ps1')
function Encode-Tlog([string]$Text) { return [byte[]]([Text.Encoding]::Unicode.GetPreamble() + [Text.Encoding]::Unicode.GetBytes($Text)) }
$scope = [ordered]@{ workspace = Join-Path ([IO.Path]::GetTempPath()) 'msvc-input-root-fixture'
    install = Join-Path ([IO.Path]::GetTempPath()) 'msvc-input-root-fixture/install' }
if ((Resolve-WindowsRetentionEntry -Roots $scope -Path (Join-Path $scope.install 'include/opencv2/core.hpp')) -cne 'roots/install/include/opencv2/core.hpp' -or
    (Resolve-WindowsRetentionEntry -Roots $scope -Path (Join-Path $scope.workspace 'generated/extra.h')) -cne 'roots/workspace/generated/extra.h' -or
    $null -ne (Resolve-WindowsRetentionEntry -Roots $scope -Path (Join-Path ([IO.Path]::GetTempPath()) 'other-producer/input.h'))) { throw 'Installed and generated producer inputs must retain their most specific owned root; unrelated paths must remain external.' }
$valid = "^C:\source\a.cpp|C:\source\b.cpp`r`nC:\source\shared.h`r`nC:\build\generated.h`r`n^C:\source\c.cpp`r`nC:\source\other.h`r`n"
$rows = @(Read-WindowsBuildTrackingLog -Bytes (Encode-Tlog $valid))
if ($rows.Count -ne 2 -or $rows[0].primaries.Count -ne 2 -or $rows[0].files.Count -ne 2 -or $rows[1].files.Count -ne 1) { throw 'MSBuild grouped source/header tracking was not preserved.' }
if (@(Read-WindowsBuildTrackingLog -Bytes (Encode-Tlog '^C:\build\a.obj')).Count -ne 1 -or
    @(Read-WindowsBuildTrackingLog -Bytes (Encode-Tlog '')).Count -ne 0) { throw 'Empty dependency groups/BOM-only tracking records must retain their actual meaning.' }
$relativeSegments = @(Read-WindowsBuildTrackingLog -Bytes (Encode-Tlog "^C:\source\nested\..\a.cpp`nC:\source\nested\..\shared.h"))
if ($relativeSegments[0].primaries[0] -cne 'C:\source\a.cpp' -or $relativeSegments[0].files[0] -cne 'C:\source\shared.h') { throw 'Absolute MSVC paths with parent segments must resolve to canonical input paths.' }
$extended = @(Read-WindowsBuildTrackingLog -Bytes (Encode-Tlog "^\\?\D:\A\_TEMP\LIBHARFBUZZ\HB-COMMON.OBJ`n\\?\D:\A\_TEMP\LIBHARFBUZZ\HB-COMMON.OBJ"))
if ($extended[0].primaries[0] -cne 'D:\A\_TEMP\LIBHARFBUZZ\HB-COMMON.OBJ' -or $extended[0].files[0] -cne $extended[0].primaries[0]) { throw 'Original hosted MSVC extended-drive paths must resolve to the same local file.' }
$bad = @(
    [Text.Encoding]::UTF8.GetBytes($valid),
    [byte[]]@(255, 254, 1),
    (Encode-Tlog "C:\source\a.h`n^C:\source\a.cpp"),
    (Encode-Tlog '^C:\source\a.cpp|'),
    (Encode-Tlog '^relative.cpp'),
    (Encode-Tlog "^C:\source\a.cpp`nC:\..\escape.h"),
    (Encode-Tlog "^C:\source\a.cpp`nC:\source\bad|name.h"),
    (Encode-Tlog '^\\server\uncontrolled\a.cpp'),
    (Encode-Tlog '^\\?\UNC\server\uncontrolled\a.cpp'),
    (Encode-Tlog '^\\.\C:\device\a.cpp')
)
foreach ($bytes in $bad) {
    $rejected = $false
    try { [void](Read-WindowsBuildTrackingLog -Bytes $bytes) } catch { $rejected = $true }
    if (-not $rejected) { throw 'Tracking parser accepted malformed/ambiguous dependency data.' }
}
$temp = Join-Path ([IO.Path]::GetTempPath()) ('opencv-build-input-fixtures-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($temp) | Out-Null
$logBytes = Encode-Tlog $valid
$logHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($logBytes)).ToLowerInvariant()
$logPath = 'roots/build/Release/fixture.tlog/CL.read.1.tlog'
function Write-Fixture([string]$Name, [scriptblock]$Mutate, [switch]$Corrupt, [switch]$Omit, [switch]$Duplicate) {
    $directory = Join-Path $temp $Name
    [IO.Directory]::CreateDirectory($directory) | Out-Null
    $record = [ordered]@{ schemaVersion = 1; kind = 'msvc-build-input-retention'; context = @{ hosted = $false }
        files = @([ordered]@{ path = $logPath; originalPath = 'C:\build\Release\fixture.tlog\CL.read.1.tlog'; exists = $true; retained = $true; bytes = $logBytes.Length; sha256 = $logHash })
        trackingLogs = @([ordered]@{ path = $logPath; bytes = $logBytes.Length; sha256 = $logHash; groups = 2; dependencyPaths = 3 })
        limits = [ordered]@{ componentAttributionComplete = $false; licenseReviewComplete = $false; vulnerabilityReviewComplete = $false
            precompiledCachesAndDebugSymbolsRetained = $false; externalToolchainFilesRetained = $false; finalReleaseSbomApproved = $false; publicationAllowed = $false } }
    if ($null -ne $Mutate) { & $Mutate $record }
    $manifest = Join-Path $directory 'manifest.json'
    Save-WindowsRetentionJson -Path $manifest -Value $record
    $zip = [IO.Compression.ZipFile]::Open((Join-Path $directory 'msvc-build-inputs.zip'), [IO.Compression.ZipArchiveMode]::Create)
    try {
        Add-WindowsRetentionFile -Archive $zip -Path $manifest -Name 'manifest.json'
        if (-not $Omit) {
            foreach ($i in 1..$(if ($Duplicate) { 2 } else { 1 })) {
                $e = $zip.CreateEntry($logPath)
                $e.LastWriteTime = [DateTimeOffset]::new(2000, 1, 1, 0, 0, 0, [TimeSpan]::Zero)
                $stream = $e.Open()
                try { if ($Corrupt) { $stream.WriteByte(0) } else { $stream.Write($logBytes, 0, $logBytes.Length) } } finally { $stream.Dispose() }
            }
        }
    } finally { $zip.Dispose() }
    return $directory
}
try {
    Test-WindowsBuildInputSnapshot -Directory (Write-Fixture -Name valid)
    $fixtures = [ordered]@{
        'hash-drift' = { param($r) $r.files[0].sha256 = '0' * 64 }
        'group-count-drift' = { param($r) $r.trackingLogs[0].groups = 3 }
        'dependency-count-drift' = { param($r) $r.trackingLogs[0].dependencyPaths = 2 }
        'omitted-tracking-record' = { param($r) $r.trackingLogs = @() }
        'unsafe-path' = { param($r) $r.files[0].path = 'roots/build/../escape' }
        'duplicate-path' = { param($r) $r.files += $r.files[0] }
        'wrong-kind' = { param($r) $r.kind = 'approved-sbom' }
        'premature-attribution' = { param($r) $r.limits.componentAttributionComplete = $true }
        'premature-license-review' = { param($r) $r.limits.licenseReviewComplete = $true }
        'premature-vulnerability-review' = { param($r) $r.limits.vulnerabilityReviewComplete = $true }
        'premature-sbom-approval' = { param($r) $r.limits.finalReleaseSbomApproved = $true }
        'premature-publication' = { param($r) $r.limits.publicationAllowed = $true }
    }
    foreach ($fixture in $fixtures.GetEnumerator()) {
        $directory = Write-Fixture -Name $fixture.Key -Mutate $fixture.Value
        $rejected = $false
        try { Test-WindowsBuildInputSnapshot -Directory $directory } catch { $rejected = $true }
        if (-not $rejected) { throw "Input snapshot guard accepted mutation: $($fixture.Key)" }
    }
    foreach ($name in @('corrupt', 'omit', 'duplicate')) {
        $arguments = @{ Name = $name }
        $arguments[$name] = $true
        $directory = Write-Fixture @arguments
        $rejected = $false
        try { Test-WindowsBuildInputSnapshot -Directory $directory } catch { $rejected = $true }
        if (-not $rejected) { throw "Input snapshot guard accepted archive corruption: $name" }
    }
} finally {
    $resolved = [IO.Path]::GetFullPath($temp)
    $allowed = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    if (-not $resolved.StartsWith($allowed, [StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($resolved) -notmatch '^opencv-build-input-fixtures-[0-9a-f]{32}$') { throw 'Fixture cleanup escaped its temporary directory.' }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
Write-Host 'WINDOWS_BUILD_INPUT_RETENTION_GUARD_OK parser_negative_fixtures=10 snapshot_negative_fixtures=15 root_scope_checks=3'

$workflow = [IO.File]::ReadAllText((Join-Path $RepositoryRoot '.github/workflows/windows-x64-51-build-inputs.yml')).Replace("`r`n", "`n")
function Assert-InputRetentionWorkflow([string]$Text) {
    if ($Text -notmatch '(?m)^on:\n  workflow_dispatch:\n' -or $Text -match '(?m)^  (?:push|pull_request|schedule|workflow_call|workflow_run):' -or
        $Text -match '(?i)(?:contents|packages|id-token):\s*write|nuget\s+push|gh\s+release') { throw 'Build-input collection requires manual, read-only preview execution.' }
    foreach ($token in @('profile: [full, mini]', 'needs: [validate, produce]', 'scripts/Test-ProjectInvariants.ps1',
        './scripts/HostedWindowsX6451.ps1 -Phase Produce', './scripts/HostedWindowsX6451.ps1 -Phase Consume',
        './scripts/Collect-Windows51BuildInputs.ps1 -ProducerRoot', 'Test-WindowsBuildInputSnapshot -Directory',
        'name: windows-x64-51-input-producer-${{ matrix.profile }}', 'name: windows-x64-51-input-consumer-${{ matrix.profile }}',
        'timeout-minutes: 110', 'if-no-files-found: error')) {
        if (-not $Text.Contains($token)) { throw "Build-input workflow lost a required binding: $token" }
    }
    if ([regex]::Matches($Text, 'runs-on: windows-latest').Count -ne 2 -or
        $Text.IndexOf('./scripts/Collect-Windows51BuildInputs.ps1') -lt $Text.IndexOf('./scripts/HostedWindowsX6451.ps1 -Phase Produce') -or
        $Text.IndexOf('Test-WindowsBuildInputSnapshot -Directory') -gt $Text.IndexOf('./scripts/HostedWindowsX6451.ps1 -Phase Consume')) { throw 'Build/retention/consumer ordering or native host boundary drifted.' }
}
Assert-InputRetentionWorkflow $workflow
$workflowFixtures = @(
    $workflow.Replace('contents: read', 'contents: write'),
    $workflow.Replace('  workflow_dispatch:', "  push:`n  workflow_dispatch:"),
    $workflow.Replace('profile: [full, mini]', 'profile: [full]'),
    $workflow.Replace('needs: [validate, produce]', 'needs: [validate]'),
    $workflow.Replace('./scripts/Collect-Windows51BuildInputs.ps1 -ProducerRoot', './scripts/Skipped.ps1 -ProducerRoot'),
    $workflow.Replace('Test-WindowsBuildInputSnapshot -Directory', 'Skipped-Snapshot -Directory'),
    $workflow.Replace('runs-on: windows-latest', 'runs-on: windows-11-arm'),
    $workflow.Replace('scripts/Test-ProjectInvariants.ps1', 'scripts/Skipped.ps1'),
    $workflow.Replace('name: windows-x64-51-input-producer-${{ matrix.profile }}', 'name: stale-producer'),
    $workflow.Replace('if-no-files-found: error', 'if-no-files-found: ignore')
)
foreach ($fixture in $workflowFixtures) {
    $rejected = $false
    try { Assert-InputRetentionWorkflow $fixture } catch { $rejected = $true }
    if (-not $rejected) { throw 'Build-input workflow guard accepted an incomplete or broadened fixture.' }
}
Write-Host 'WINDOWS_BUILD_INPUT_WORKFLOW_GUARD_OK negative_fixtures=10'
