[CmdletBinding()]
param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'HistoricalBuild51.Common.ps1')
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$manifestPath = 'packaging/release/opencv-5.1.0-default-patch-flow-evolution.json'
$evidencePath = 'packaging/release/opencv-5.1.0-default-patch-flow-evidence.json'
$manifest = Get-Content (Join-Path $repo $manifestPath) -Raw | ConvertFrom-Json
$record = Get-Content (Join-Path $repo $evidencePath) -Raw | ConvertFrom-Json
function Require([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
Require (Test-Json -LiteralPath (Join-Path $repo $evidencePath) -SchemaFile (Join-Path $repo 'packaging/release/opencv-5.1.0-default-patch-flow-evidence.schema.json') -ErrorAction Stop) 'Default-flow evidence schema failed.'
Require ($record.transitionManifest.path -ceq $manifestPath -and (Get-Item (Join-Path $repo $manifestPath)).Length -eq $record.transitionManifest.bytes -and
    (Get-FileHash (Join-Path $repo $manifestPath)).Hash.ToLowerInvariant() -ceq $record.transitionManifest.sha256) 'Reviewed transition manifest bytes drifted.'
$expected = @('scripts/Apply-OpenCvSourcePatches.ps1', 'scripts/New-RuntimeInputArtifact.ps1',
    'scripts/New-GenericLinuxPreviewPackage.ps1',
    'scripts/Build-LocalLinux51Preview.ps1', 'scripts/Build-LocalFedora51Candidate.py',
    'scripts/HostedWindowsArm6451.ps1', 'scripts/HostedWindowsX6451.ps1', 'scripts/HostedWindowsX8651.ps1',
    'scripts/Test-V510ChangeLedger.ps1', 'scripts/Test-LocalLinux51Evidence.ps1', 'scripts/Test-LocalFedora51Evidence.ps1',
    'scripts/Test-GenericLinuxHosted51Evidence.ps1', 'scripts/Test-GenericLinuxArm64Hosted51Evidence.ps1',
    'scripts/Test-LifecycleRefreshHosted51Evidence.ps1', 'scripts/Test-Windows51BuildInputEvidence.ps1',
    'scripts/Test-WindowsX6451Evidence.ps1', 'scripts/Test-WindowsX8651Evidence.ps1', 'scripts/Test-WindowsArm6451Evidence.ps1',
    'packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch') | Sort-Object -CaseSensitive
Require (($manifest.changedInputs.path -join '|') -ceq ($expected -join '|')) 'The reviewed historical transition scope drifted.'
# These evidence guards separate later Android workflow and managed AVIF
# measurements from the immutable native build. Preserve the original manifest
# and receipt bytes; bind each later guard to its exact reviewed predecessor.
$guardReviewCommit = '8748ee87fde9a226789ffafeefd11ca530d07a22'
$guardReviewHashes = @{
    'scripts/Test-V510ChangeLedger.ps1' = '3fb17556f21707b892fdcb41c7848aa8992a19194637478caf396aeccf1b2356'
    'scripts/Test-GenericLinuxArm64Hosted51Evidence.ps1' = '69780b3fbd3966508742643aaf73e5a412c44bca48c3fdee8969815f07c47f95'
    'scripts/Test-GenericLinuxHosted51Evidence.ps1' = '033bdb68e5ac3f0f9d4ae9caef9685db1e9b5f73e6d5cd68eaf49a73fbafd555'
    'scripts/Test-LifecycleRefreshHosted51Evidence.ps1' = '0ccc58f7d1d69be675db17f7b2792b11b969d10c5f05c1fda88d242a4fc1d8ea'
}
function Assert-WorkflowGuardReview([string]$Path, [string]$Current, [string]$Previous, [string]$Baseline, $Entry) {
    Require ($guardReviewHashes.ContainsKey($Path) -and $Entry.path -ceq $Path -and
        (Get-Historical51TextHash $Current) -ceq $guardReviewHashes[$Path] -and
        (Get-Historical51TextHash $Previous) -ceq $Entry.currentCanonicalSha256 -and
        (Get-Historical51TextHash $Baseline) -ceq $Entry.baselineCanonicalSha256) 'Unreviewed historical workflow guard transition.'
}
& git -C $repo merge-base --is-ancestor $manifest.baselineCommit HEAD 2>$null
Require ($LASTEXITCODE -eq 0) 'The historical baseline is not an ancestor of HEAD.'
& git -C $repo merge-base --is-ancestor $guardReviewCommit HEAD 2>$null
Require ($LASTEXITCODE -eq 0) 'The workflow guard review source is not an ancestor of HEAD.'
$guardReviewRejected = 0
foreach ($path in $expected) {
    if ($guardReviewHashes.ContainsKey($path)) {
        $entry = @($manifest.changedInputs | Where-Object path -CEQ $path)
        Require ($entry.Count -eq 1) 'Workflow guard transition must be unique.'
        $current = [IO.File]::ReadAllText((Join-Path $repo $path))
        $previous = Read-Historical51GitText $repo $guardReviewCommit $path
        $baseline = Read-Historical51GitText $repo $manifest.baselineCommit $path
        Assert-WorkflowGuardReview $path $current $previous $baseline $entry[0]
        foreach ($values in @(
            @(($current + '# unreviewed current guard'), $previous, $baseline),
            @($current, ($previous + '# forged previous guard'), $baseline),
            @($current, $previous, ($baseline + '# forged historical guard'))
        )) {
            $rejected = $false
            try { Assert-WorkflowGuardReview $path $values[0] $values[1] $values[2] $entry[0] } catch { $rejected = $true }
            Require $rejected 'Workflow guard review accepted changed source.'
            $guardReviewRejected++
        }
        continue
    }
    $null = Get-Historical51Transition $repo $path
    $before = Read-Historical51GitText $repo $manifest.baselineCommit $path
    Assert-Reviewed51HistoricalText $repo $path $before
}
Require ($record.schemaVersion -eq 1 -and $record.openCvVersion -ceq '5.1.0' -and $record.status -ceq 'verified-default-source-patch-flow' -and
    $record.defaultIntegrationComplete -and -not $record.newOpenCvBinaryBuild -and -not $record.historicalBinariesRemediated -and
    -not $record.remainingRidsRemediated -and -not $record.hostedSecurityRebuildComplete -and -not $record.publicationAllowed) 'Default patch flow evidence overstates its execution.'
Require (($record.executions.platform -join '|') -ceq 'windows|linux') 'Both platforms must be retained.'
foreach ($run in $record.executions) {
    foreach ($file in @($run.report, $run.log)) {
        Require ($file.path -match '^packaging/release/opencv-5\.1\.0-default-patch-flow/(windows|linux)\.(json|log)$') 'Unexpected default-flow evidence path.'
        $path = Join-Path $repo $file.path
        Require ((Get-Item $path).Length -eq $file.bytes -and (Get-FileHash $path).Hash.ToLowerInvariant() -ceq $file.sha256) 'Retained default-flow evidence bytes drifted.'
    }
    $report = Get-Content (Join-Path $repo $run.report.path) -Raw | ConvertFrom-Json
    $log = [IO.File]::ReadAllText((Join-Path $repo $run.log.path))
    Require ($report.status -ceq 'passed' -and $report.openCvVersion -ceq '5.1.0' -and $report.platform -ceq $run.platform -and
        $report.lineEndings -eq 2 -and $report.idempotence -and $report.legacy50Compatible -and ($report.runtimeProfiles -join '|') -ceq 'full|mini' -and
        $report.rejectedInputs -eq 10 -and $report.rejectedInputsPreserveSourceAndOutput -and $report.describeOnlyPreservesSource -and
        $report.realBuildEntrypoint -and $report.realCMakeOrderingFixture -and -not $report.freshOpenCvBuild -and -not $report.binariesValidatedByThisFixture -and
        $log.Contains('DEFAULT_51_SOURCE_PATCH_FLOW_OK line_endings=2 profiles=2 negatives=10 real_cmake_ordering=true fresh_opencv_build=false') -and
        $log.Contains('Configuring OpenCV 5.1.0') -and $log.Contains('Installing:')) 'Retained flow execution scope drifted.'
    $expectedSources = @('scripts/Apply-OpenCvSourcePatches.ps1', 'scripts/Apply-Protobuf51SecurityPatch.ps1', 'scripts/Build-OpenCV.ps1',
        'scripts/New-RuntimeInputArtifact.ps1', 'scripts/HistoricalBuild51.Common.ps1', 'scripts/Test-Default51SourcePatchFlow.ps1',
        'packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch') | Sort-Object -CaseSensitive
    Require (($report.sourceInputs.path -join '|') -ceq ($expectedSources -join '|')) 'Executed default-flow source scope drifted.'
    foreach ($inputFile in $report.sourceInputs) {
        $text = ConvertTo-Historical51CanonicalText ([IO.File]::ReadAllText((Join-Path $repo $inputFile.path)))
        Require ([Text.Encoding]::UTF8.GetByteCount($text) -eq $inputFile.bytes -and (Get-Historical51TextHash $text) -ceq $inputFile.sha256) 'The executed default flow differs from the current scripts.'
    }
    Require ($report.fixtureSourceArchiveSha256 -ceq (Get-FileHash (Join-Path $repo 'packaging/release/opencv-5.1.0-protobuf-security/source-review.zip')).Hash.ToLowerInvariant()) 'Reviewed fixture source archive differs.'
}
foreach ($arch in @('X64', 'X86', 'Arm64')) {
    $text = [IO.File]::ReadAllText((Join-Path $repo "scripts/HostedWindows${arch}51.ps1"))
    Require ($text.Contains("'scripts/Apply-Protobuf51SecurityPatch.ps1'") -and
        $text.Contains("'packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch'")) 'A future hosted source inventory omits the security inputs.'
}

# A sparse shared clone supplies the real immutable Git objects while mutations
# remain confined to a disposable fixture. Never change the working repository.
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('opencv-history51-fixtures-' + [Guid]::NewGuid().ToString('N'))
$negative = 0
function Reject([scriptblock]$Operation) {
    $rejected = $false
    try { $null = & $Operation } catch { $rejected = $true }
    Require $rejected 'A forged historical/current input was accepted.'
    $script:negative++
}
function Put([string]$Path, [string]$Text) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}
try {
    & git clone --shared --no-checkout --quiet -- $repo $fixture
    Require ($LASTEXITCODE -eq 0) 'Cannot create isolated historical-input fixture.'
    $target = 'scripts/Apply-OpenCvSourcePatches.ps1'
    $current = [IO.File]::ReadAllText((Join-Path $repo $target))
    $originalManifest = [IO.File]::ReadAllText((Join-Path $repo $manifestPath))
    Put (Join-Path $fixture $target) $current
    Put (Join-Path $fixture $manifestPath) $originalManifest
    $before = Read-Historical51GitText $repo $manifest.baselineCommit $target
    Assert-Reviewed51HistoricalText $fixture $target $before
    Reject { Assert-Reviewed51HistoricalText $fixture $target ($before + '# forged executed text') }
    Put (Join-Path $fixture $target) ($current + '# unreviewed current edit')
    Reject { Assert-Reviewed51HistoricalText $fixture $target $before }
    Put (Join-Path $fixture $target) $current
    foreach ($mutation in @(
        {param($m) $m.baselineCommit = '0' * 40},
        {param($m) $m.historicalBinariesRemediated = $true},
        {param($m) $m.freshHostedBuildClaimed = $true},
        {param($m) ($m.changedInputs | Where-Object path -CEQ $target).baselineCanonicalSha256 = '0' * 64},
        {param($m) ($m.changedInputs | Where-Object path -CEQ $target).currentCanonicalSha256 = '0' * 64},
        {param($m) $m.changedInputs = @($m.changedInputs | Where-Object path -CNE $target)},
        {param($m) $m.changedInputs += @($m.changedInputs | Where-Object path -CEQ $target)}
    )) {
        $changed = $originalManifest | ConvertFrom-Json
        & $mutation $changed
        Put (Join-Path $fixture $manifestPath) ($changed | ConvertTo-Json -Depth 8)
        Reject { Assert-Reviewed51HistoricalText $fixture $target $before }
    }
    Put (Join-Path $fixture $manifestPath) $originalManifest
    $nativePath = 'src/OpenCvSharp.Native/CMakeLists.txt'
    $nativeBefore = Read-Historical51GitText $repo $manifest.baselineCommit $nativePath
    Put (Join-Path $fixture $nativePath) ($nativeBefore + '# forged native change')
    Reject { Assert-Reviewed51HistoricalText $fixture $nativePath $nativeBefore }
    $changed = $originalManifest | ConvertFrom-Json
    $changed.changedInputs += [pscustomobject]@{ path = $nativePath; baselineCanonicalSha256 = Get-Historical51TextHash $nativeBefore; currentCanonicalSha256 = Get-Historical51TextHash ($nativeBefore + '# forged native change') }
    Put (Join-Path $fixture $manifestPath) ($changed | ConvertTo-Json -Depth 8)
    Reject { Assert-Reviewed51HistoricalText $fixture $nativePath $nativeBefore }
    $historicalNegative = $negative

    # Exercise the actual source-inventory validators from both local producers.
    $producerAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'scripts/Build-LocalLinux51Preview.ps1'), [ref]$null, [ref]$null)
    $validator = $producerAst.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Get-LocalLinux51PatchedSourceChanges' }, $true)
    Require ($null -ne $validator) 'The local Linux source inventory validator is missing.'
    . ([scriptblock]::Create($validator.Extent.Text))
    $python = Get-Command python3, python -CommandType Application -ErrorAction SilentlyContinue | Where-Object Source -NotMatch '[\\/]WindowsApps[\\/]' | Select-Object -First 1
    $pythonPath = if ($null -ne $python) { $python.Source } elseif ($IsWindows) { Join-Path $env:USERPROFILE '.cache/codex-runtimes/codex-primary-runtime/dependencies/python/python.exe' } else { throw 'Python 3 is required.' }
    $pythonValidator = 'import importlib.util,sys; from pathlib import Path; p=Path(sys.argv[1]); s=importlib.util.spec_from_file_location("producer",p/"scripts/Build-LocalFedora51Candidate.py"); m=importlib.util.module_from_spec(s); s.loader.exec_module(m); print(len(m.validated_source_changes(p,Path(sys.argv[2]))))'
    $sourceFixture = Join-Path $fixture 'source-inventory'
    [void][IO.Directory]::CreateDirectory($sourceFixture)
    $sourceZip = [IO.Compression.ZipFile]::OpenRead((Join-Path $repo 'packaging/release/opencv-5.1.0-protobuf-security/source-review.zip'))
    try {
        foreach ($name in @('extension_set_inl.h', 'wire_format.cc', 'wire_format_lite.h', 'stubs/common.h')) {
            $path = '3rdparty/protobuf/src/google/protobuf/' + $name
            $reader = [IO.StreamReader]::new($sourceZip.GetEntry('original/' + $path).Open())
            try { Put (Join-Path $sourceFixture $path) ($reader.ReadToEnd()) } finally { $reader.Dispose() }
        }
    } finally { $sourceZip.Dispose() }
    Put (Join-Path $sourceFixture 'modules/photo/src/ccm/ccm.cpp') "    RGBBase_& cs;`n"
    Put (Join-Path $sourceFixture 'unrelated.txt') "unchanged`n"
    $hooks = Join-Path $fixture 'empty-hooks'; [void][IO.Directory]::CreateDirectory($hooks)
    & git -C $sourceFixture init --quiet
    Require ($LASTEXITCODE -eq 0) 'Cannot initialize the source-inventory fixture.'
    & git -c core.autocrlf=false -C $sourceFixture add .
    Require ($LASTEXITCODE -eq 0) 'Cannot stage the source-inventory fixture.'
    & git -c user.name=SourceFixture -c user.email=fixture@example.invalid -c "core.hooksPath=$hooks" -C $sourceFixture commit --quiet -m 'Original reviewed fixture sources'
    Require ($LASTEXITCODE -eq 0) 'Cannot commit the source-inventory fixture.'
    Reject { Get-LocalLinux51PatchedSourceChanges $repo $sourceFixture }
    Reject {
        $null = & $pythonPath -X utf8 -c $pythonValidator $repo $sourceFixture 2>$null
        if ($LASTEXITCODE -ne 0) { throw 'Fedora validator rejected unpatched input.' }
    }
    $null = & (Join-Path $repo 'scripts/Apply-OpenCvSourcePatches.ps1') -OpenCvSourceDir $sourceFixture
    Require (@(Get-LocalLinux51PatchedSourceChanges $repo $sourceFixture).Count -eq 4) 'Linux producer rejected the reviewed four-file patch inventory.'
    $count = & $pythonPath -X utf8 -c $pythonValidator $repo $sourceFixture
    Require ($LASTEXITCODE -eq 0 -and $count -ceq '4') 'Fedora producer rejected the reviewed four-file patch inventory.'
    Put (Join-Path $sourceFixture 'unrelated.txt') "unexpected edit`n"
    Reject { Get-LocalLinux51PatchedSourceChanges $repo $sourceFixture }
    Reject {
        $null = & $pythonPath -X utf8 -c $pythonValidator $repo $sourceFixture 2>$null
        if ($LASTEXITCODE -ne 0) { throw 'Fedora validator rejected unrelated edits.' }
    }
    Write-Host "DEFAULT_51_PATCH_FLOW_EVIDENCE_OK platforms=2 transition_inputs=$($expected.Count) historical_negative_fixtures=$historicalNegative guard_review_negative_fixtures=$guardReviewRejected local_producer_inventories=2 producer_negative_fixtures=$($negative - $historicalNegative) historical_binaries_remediated=false hosted_rebuild=false"
}
finally {
    $full = [IO.Path]::GetFullPath($fixture)
    $parent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (-not $full.StartsWith($parent, [StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($full) -notmatch '^opencv-history51-fixtures-[a-f0-9]{32}$') { throw 'Unsafe historical fixture cleanup.' }
    if (Test-Path -LiteralPath $full) { Remove-Item -LiteralPath $full -Recurse -Force }
}
