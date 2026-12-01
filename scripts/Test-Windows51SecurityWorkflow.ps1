[CmdletBinding()]
param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
. (Join-Path $repo 'scripts/Windows51Security.Common.ps1')
$workflow = [IO.File]::ReadAllText((Join-Path $repo '.github/workflows/windows-51-security-rebuild.yml')).Replace("`r`n", "`n")
function Assert-Workflow([string]$Text) {
    Assert-Windows51Security ($Text -match '(?m)^on:\n  workflow_dispatch:\n' -and
        $Text -notmatch '(?m)^  (?:push|pull_request|schedule|workflow_call|workflow_run):' -and
        $Text -notmatch '(?im)(?:contents|packages|id-token):\s*write|nuget\s+push|gh\s+release|^\s+(?:run-id|github-token):') 'Security rebuild must be manual and non-publishing.'
    $jobs = [regex]::Split($Text, '(?m)(?=^  (?:validate|produce|consume):$)')
    Assert-Windows51Security ($jobs.Count -eq 4 -and $jobs[1].Contains('runs-on: ubuntu-24.04') -and
        $jobs[1].IndexOf('Initialize-UpstreamMapSourceEvidence.ps1') -lt $jobs[1].IndexOf('Test-ProjectInvariants.ps1') -and
        $jobs[1].Contains('Test-ProjectInvariants.ps1')) 'Security rebuild requires the full source/invariant validation.'
    $expected = 'win-arm64|full|windows-11-vs2026-arm|HostedWindowsArm6451.ps1;win-arm64|mini|windows-11-vs2026-arm|HostedWindowsArm6451.ps1;win-x86|full|windows-latest|HostedWindowsX8651.ps1'
    foreach ($index in @(2, 3)) {
        $rows = [regex]::Matches($jobs[$index], '(?m)^          - rid: ([^\n]+)\n            profile: ([^\n]+)\n            runner: ([^\n]+)\n            script: ([^\n]+)$')
        $actual = @($rows | ForEach-Object { ($_.Groups[1..4].Value -join '|') }) -join ';'
        Assert-Windows51Security ($actual -ceq $expected -and $jobs[$index].Contains('runs-on: ${{ matrix.runner }}') -and
            $jobs[$index].Contains('fail-fast: false') -and $jobs[$index].Contains('if: always()') -and
            $jobs[$index].Contains('fetch-depth: 0')) 'Security RID/profile/native-runner matrix differs.'
    }
    Assert-Windows51Security ($jobs[2] -notmatch '(?m)^    needs:' -and
        $jobs[2].Contains("if: github.repository == 'guojin-yan/OpenCV-CSharp-API'") -and
        $jobs[2].IndexOf('-Phase Produce') -lt $jobs[2].IndexOf('Collect-Windows51SecurityBuild.ps1') -and
        $jobs[2].Contains('Collect-Windows51SecurityBuild.ps1') -and
        $jobs[3].Contains('needs: [validate, produce]') -and
        $jobs[3].Contains('Test-Windows51SecurityBuild.ps1') -and $jobs[3].Contains('-Phase Consume') -and
        $jobs[3].Contains('name: windows-51-security-producer-${{ matrix.rid }}-${{ matrix.profile }}') -and
        $jobs[3].Contains('path: ${{ runner.temp }}/windows-security-input')) 'Fresh security consumer must use the exact same-run producer.'
}
Assert-Workflow $workflow
$negative = 0
function Reject([scriptblock]$Action) {
    $rejected = $false
    try { & $Action } catch { $rejected = $true }
    Assert-Windows51Security $rejected 'An invalid security workflow/probe was accepted.'
    $script:negative++
}
foreach ($fixture in @(
    $workflow.Replace('contents: read', 'contents: write'),
    $workflow.Replace('  workflow_dispatch:', "  push:`n  workflow_dispatch:"),
    $workflow.Replace('windows-11-vs2026-arm', 'windows-latest'),
    $workflow.Replace('HostedWindowsX8651.ps1', 'HostedWindowsX6451.ps1'),
    $workflow.Replace('Test-ProjectInvariants.ps1', 'Test-SmallSubset.ps1'),
    $workflow.Replace('Collect-Windows51SecurityBuild.ps1', 'Skip-Security.ps1'),
    $workflow.Replace('Test-Windows51SecurityBuild.ps1', 'Skip-Security.ps1'),
    $workflow.Replace('needs: [validate, produce]', 'needs: produce'),
    $workflow.Replace('name: windows-51-security-producer-${{ matrix.rid }}-${{ matrix.profile }}', 'name: unrelated'),
    $workflow.Replace('path: ${{ runner.temp }}/windows-security-input', "run-id: 123`n          path: `${{ runner.temp }}/windows-security-input")
)) { Reject { Assert-Workflow $fixture } }
$fixed = Get-Content (Join-Path $repo 'packaging/release/opencv-5.1.0-protobuf-security/linux-fixed-control/probe.stdout.json') -Raw | ConvertFrom-Json
Assert-Windows51Security (@(Read-Windows51SecurityTrackingLog ([byte[]]@())).Count -eq 0) 'An empty MSBuild task log must not establish an input.'
$tracking = [Text.Encoding]::Unicode.GetPreamble() + [Text.Encoding]::Unicode.GetBytes("^D:\source\wire_format.cc`r`nD:\source\wire_format_lite.h`r`n")
Assert-Windows51Security (@(Read-Windows51SecurityTrackingLog $tracking).Count -eq 1) 'Original nonempty tracking must still parse.'
foreach ($name in @('CL.read.1.tlog', 'Lib-link.write.1.tlog', 'opencv_dnn.tlog/link.read.1.tlog')) {
    Assert-Windows51Security (Test-Windows51SecurityDependencyLog $name) 'Required compiler/archive/linker log was omitted.'
}
foreach ($name in @('CustomBuild.read.1.tlog', 'CustomBuild.write.1.tlog', 'CL.command.1.tlog', 'CL.read.1.tlog.forged')) {
    Assert-Windows51Security (-not (Test-Windows51SecurityDependencyLog $name)) 'A non-dependency log must not establish the compile/link chain.'
}
Reject { Read-Windows51SecurityTrackingLog ([Text.Encoding]::UTF8.GetBytes('not a UTF-16LE tracking log')) }
Reject { Read-Windows51SecurityTrackingLog ([byte[]]@(255)) }
Assert-Windows51FixedProbe $fixed
foreach ($change in @(
    {param($r) $r.protobufVersion = 3019000},
    {param($r) $r.fixedBehaviorFailures = 8},
    {param($r) $r.rows = @($r.rows | Select-Object -First 17)},
    {param($r) $r.rows[0].matchesFixedBehavior = $false},
    {param($r) $r.rows[0].unknownFields = 64},
    {param($r) $r.rows[-2].payloadBytes = 2097152}
)) {
    $fixture = $fixed | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    & $change $fixture
    Reject { Assert-Windows51FixedProbe $fixture }
}
# Synthetic PE headers exercise architecture rejection only; they are never executed.
foreach ($rid in @('win-arm64', 'win-x86')) {
    $bytes = [byte[]]::new(128); $bytes[0] = 77; $bytes[1] = 90
    [BitConverter]::GetBytes([int]64).CopyTo($bytes, 60)
    [BitConverter]::GetBytes([uint32]17744).CopyTo($bytes, 64)
    [BitConverter]::GetBytes([uint16]$(if ($rid -ceq 'win-arm64') { 0xaa64 } else { 0x014c })).CopyTo($bytes, 68)
    Assert-Windows51ProbeMachine $bytes $rid
    Reject { Assert-Windows51ProbeMachine $bytes $(if ($rid -ceq 'win-arm64') { 'win-x86' } else { 'win-arm64' }) }
    $bytes[0] = 0; Reject { Assert-Windows51ProbeMachine $bytes $rid }
}
# Exercise retained archive verification with reviewed source bytes. This is an
# input-retention fixture, not an OpenCV build or an executable probe.
$temporary = Join-Path ([IO.Path]::GetTempPath()) ('opencv-security51-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($temporary)
try {
    $files = [ordered]@{}
    $targets = @()
    $review = [IO.Compression.ZipFile]::OpenRead((Join-Path $repo 'packaging/release/opencv-5.1.0-protobuf-security/source-review.zip'))
    try {
        foreach ($name in @('extension_set_inl.h', 'wire_format.cc', 'wire_format_lite.h')) {
            $path = '3rdparty/protobuf/src/google/protobuf/' + $name
            $stream = $review.GetEntry('fixed-control/' + $path).Open(); $memory = [IO.MemoryStream]::new()
            try { $stream.CopyTo($memory); $bytes = $memory.ToArray() } finally { $stream.Dispose(); $memory.Dispose() }
            $files['source/' + $path] = $bytes
            $targets += [ordered]@{ Path = $path; Sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() }
        }
    } finally { $review.Dispose() }
    $sourceInputs = foreach ($name in @('.github/workflows/windows-51-security-rebuild.yml', 'scripts/Collect-Windows51SecurityBuild.ps1',
        'scripts/Windows51Security.Common.ps1', 'scripts/WindowsBuildInputRetention.Common.ps1', 'scripts/Test-Windows51SecurityBuild.ps1',
        'scripts/Apply-Protobuf51SecurityPatch.ps1', 'tools/ProtobufMessageSetProbe/Program.cpp',
        'packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch')) {
        $files['executed/' + $name] = [IO.File]::ReadAllBytes((Join-Path $repo $name))
        Get-Windows51SecurityFile (Join-Path $repo $name) $name
    }
    $baseline = [ordered]@{ schemaVersion = 1; status = 'verified-hosted-security-build-only'; rid = 'win-arm64'; profile = 'mini'
        sourceCommit = '1' * 40; runId = '1'; cve = 'CVE-2022-1941'; protobufBuilt = $false; probe = $null
        sourceInputs = @($sourceInputs); sourcePatch = [ordered]@{ CheckOnly = $true; Cve = 'CVE-2022-1941'; Sha256 = 'db231c523bea3fa5e79e8739a796d78fb42ed4b60a1ae60ed483f63229cf41f2'; Targets = $targets }
        limits = [ordered]@{ allRidsRemediated = $false; historicalCandidatesRemediated = $false; completeThirdPartyReview = $false
            finalLinkedMemberSelectionProven = $false; finalReleaseSbomApproved = $false; activeIdentityPromoted = $false; publicationAllowed = $false } }
    function Write-Fixture($Record, $Files) {
        $archivePath = Join-Path $temporary 'inputs.zip'
        $stream = [IO.File]::Open($archivePath, [IO.FileMode]::Create)
        $archive = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($name in $Files.Keys) {
                $entry = $archive.CreateEntry($name); $entry.LastWriteTime = [DateTimeOffset]::new(2000, 1, 1, 0, 0, 0, [TimeSpan]::Zero)
                $output = $entry.Open()
                try { $output.Write($Files[$name]) } finally { $output.Dispose() }
            }
        } finally { $archive.Dispose(); $stream.Dispose() }
        $Record.files = @($Files.Keys | ForEach-Object { [ordered]@{ path = $_; bytes = $Files[$_].Length; sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([byte[]]$Files[$_])).ToLowerInvariant() } })
        $Record.archive = Get-Windows51SecurityFile $archivePath 'inputs.zip'
        [IO.File]::WriteAllText((Join-Path $temporary 'build.json'), ($Record | ConvertTo-Json -Depth 25), [Text.UTF8Encoding]::new($false))
    }
    # Add writable fields before cloning through JSON into PSCustomObject.
    $baseline.files = @(); $baseline.archive = $null
    $record = $baseline | ConvertTo-Json -Depth 25 | ConvertFrom-Json
    Write-Fixture $record $files
    $null = Read-Windows51SecuritySnapshot $temporary
    foreach ($change in @(
        {param($r) $r.limits.allRidsRemediated = $true},
        {param($r) $r.limits.publicationAllowed = $true},
        {param($r) $r.sourcePatch.CheckOnly = $false},
        {param($r) $r.sourceInputs = @($r.sourceInputs | Select-Object -Skip 1)},
        {param($r) $r.rid = 'win-x86'},
        {param($r) $r.protobufBuilt = $true}
    )) {
        $record = $baseline | ConvertTo-Json -Depth 25 | ConvertFrom-Json
        & $change $record; Write-Fixture $record $files
        Reject { $null = Read-Windows51SecuritySnapshot $temporary }
    }
    # Recompute both the outer ZIP hash and every inner file hash. Source/paths
    # must still be rejected by the reviewed-source and closure checks.
    $sourcePath = 'source/3rdparty/protobuf/src/google/protobuf/wire_format.cc'
    $original = $files[$sourcePath]
    $files[$sourcePath] = [Text.Encoding]::UTF8.GetBytes('old or unrelated source')
    $record = $baseline | ConvertTo-Json -Depth 25 | ConvertFrom-Json; Write-Fixture $record $files
    Reject { $null = Read-Windows51SecuritySnapshot $temporary }
    $files[$sourcePath] = $original
    $files['../escape.txt'] = [byte[]]@(1)
    $record = $baseline | ConvertTo-Json -Depth 25 | ConvertFrom-Json; Write-Fixture $record $files
    Reject { $null = Read-Windows51SecuritySnapshot $temporary }
} finally {
    $resolved = [IO.Path]::GetFullPath($temporary)
    Assert-Windows51Security ([IO.Path]::GetFileName($resolved) -match '^opencv-security51-[a-f0-9]{32}$' -and
        [IO.Path]::GetDirectoryName($resolved) -eq ([IO.Path]::GetFullPath([IO.Path]::GetTempPath())).TrimEnd([IO.Path]::DirectorySeparatorChar)) 'Unsafe security fixture cleanup.'
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
Write-Host "WINDOWS_51_SECURITY_WORKFLOW_OK profiles=3 rids=2 negative_fixtures=$negative synthetic_pe_headers_not_executed=true archive_fixture_not_opencv_build=true publication=false"
