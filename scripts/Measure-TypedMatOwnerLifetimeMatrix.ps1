param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path,
    [string]$OutputPath = 'packaging/performance/typed-mat-owner-lifetime-matrix.json'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$status = @(& git -C $repo status --porcelain -- src/OpenCvSharp tests/OpenCvSharp.Tests)
if ($LASTEXITCODE -ne 0 -or $status.Count -ne 0) { throw 'Commit managed source and test changes before reviewing the Typed Mat owner/lifetime matrix.' }

$frameworks = @('net46','net461','net462','net47','net471','net472','net48','net481','netcoreapp3.1','net5.0','net6.0','net7.0','net8.0','net9.0','net10.0')
$legacy = @('net46','net461','net462','net47','net471','net472','net48','net481')
$verified = @('netcoreapp3.1','net5.0','net6.0','net7.0','net8.0','net9.0','net10.0')
$compileOnly = @()
$targetEvidencePath = Join-Path $repo 'packaging/performance/typed-mat-target-framework-evidence.json'
$lifetimeEvidencePath = Join-Path $repo 'packaging/performance/typed-mat-native-lifetime-evidence.json'
$lifetime51EvidencePath = Join-Path $repo 'packaging/performance/typed-mat-native-lifetime-evidence-5.1.0.json'
$packageLifetimePath = Join-Path $repo 'packaging/performance/typed-mat-package-lifetime-5.1.0.json'
$benchmarkEvidencePath = Join-Path $repo 'packaging/performance/codec-typed-mat-benchmark-evidence.json'
foreach ($path in @($targetEvidencePath,$lifetimeEvidencePath,$lifetime51EvidencePath,$packageLifetimePath,$benchmarkEvidencePath)) { if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Typed Mat evidence input is missing: $path" } }
$targetEvidence = Get-Content -LiteralPath $targetEvidencePath -Raw | ConvertFrom-Json
if (-not (Test-Json -LiteralPath $lifetime51EvidencePath -SchemaFile (Join-Path $repo 'packaging/performance/typed-mat-native-lifetime-evidence-5.1.0.schema.json') -ErrorAction Stop)) { throw 'Typed Mat 5.1 native lifetime evidence failed schema validation.' }
$lifetimeEvidence = Get-Content -LiteralPath $lifetime51EvidencePath -Raw | ConvertFrom-Json
if (-not (Test-Json -LiteralPath $packageLifetimePath -SchemaFile (Join-Path $repo 'packaging/performance/typed-mat-package-lifetime-5.1.0.schema.json') -ErrorAction Stop)) { throw 'Typed Mat package lifetime evidence failed schema validation.' }
$packageLifetime = Get-Content -LiteralPath $packageLifetimePath -Raw | ConvertFrom-Json
$sourceCommit = [string]$packageLifetime.managedSourceCommit
& git -C $repo merge-base --is-ancestor $sourceCommit HEAD 2>$null
if ($LASTEXITCODE -ne 0) { throw 'Typed Mat native lifetime source commit is not an ancestor of HEAD.' }
& git -C $repo diff --quiet $sourceCommit -- src/OpenCvSharp tests/OpenCvSharp.Tests
if ($LASTEXITCODE -ne 0) { throw 'Typed Mat managed source or tests differ from the native lifetime evidence.' }
if ((@($targetEvidence.frameworks) -join '|') -cne ($frameworks -join '|')) { throw 'Typed Mat compilation evidence framework set drifted.' }
$lifetimeFrameworks = @($packageLifetime.frameworks)
if ((@($lifetimeFrameworks | Sort-Object) -join '|') -cne (@($verified | Sort-Object) -join '|')) { throw 'Typed Mat native lifetime evidence framework set drifted.' }

$rows = [System.Collections.Generic.List[object]]::new()
foreach ($framework in $frameworks) {
    if ($legacy -contains $framework) {
        $rows.Add([ordered]@{ framework = $framework; surface = 'legacy-excluded'; compileEvidence = 'release-build'; ownerReview = 'not-applicable'; lifetimeEvidence = 'not-applicable'; rationale = 'MatView and ReadOnlyMatView are excluded by NETCOREAPP3_1_OR_GREATER; existing byte and typed row APIs remain available.' })
    } elseif ($verified -contains $framework) {
        $rows.Add([ordered]@{ framework = $framework; surface = 'span-preview'; compileEvidence = 'release-build'; ownerReview = 'native-verified'; lifetimeEvidence = 'native-verified'; rationale = 'All nine unchanged owner/header lifetime Fact bodies passed using this exact delivered 5.1.0 package TFM assembly, a matching CLR with roll-forward disabled, and the original Windows x64 Full 43-DLL artifact. Local execution does not add ongoing EOL runtime support.' })
    } elseif ($compileOnly -contains $framework) {
        $rows.Add([ordered]@{ framework = $framework; surface = 'span-preview'; compileEvidence = 'release-build'; ownerReview = 'reviewed'; lifetimeEvidence = 'compile-only'; rationale = 'Conditional Span preview compiles on this TFM; a matching .NET runtime is not installed for owner/lifetime execution.' })
    } else { throw "Unhandled Typed Mat framework: $framework" }
}

$evidence = [ordered]@{
    '$schema' = 'typed-mat-owner-lifetime-matrix.schema.json'
    schemaVersion = 1
    status = 'reviewed'
    sourceCommit = $sourceCommit
    policy = [ordered]@{
        previewStatus = 'conditional-preview'
        stablePromotionAllowed = $false
        ownerModel = 'borrowed-view-retains-mat-owner'
        nativeLifetimeEvidenceFrameworks = @($verified)
        compileOnlyFrameworks = @($compileOnly)
        legacyExcludedFrameworks = @($legacy)
    }
    frameworks = @($rows)
    summary = [ordered]@{
        frameworkCount = 15
        legacyExcludedCount = 8
        compileOnlyCount = 0
        nativeVerifiedCount = 7
        stablePromotionAllowed = $false
    }
    evidence = [ordered]@{
        targetFrameworkCompilation = 'packaging/performance/typed-mat-target-framework-evidence.json'
        nativeLifetime = 'packaging/performance/typed-mat-native-lifetime-evidence.json'
        benchmark = 'packaging/performance/codec-typed-mat-benchmark-evidence.json'
        nativeLifetime51 = 'packaging/performance/typed-mat-native-lifetime-evidence-5.1.0.json'
        packageLifetime51 = 'packaging/performance/typed-mat-package-lifetime-5.1.0.json'
    }
    limitations = @(
        'All 15 package target frameworks have Release compilation evidence; legacy frameworks intentionally exclude the Span preview surface.',
        'Native owner/lifetime execution is verified on Windows x64 for all seven Span-preview TFMs using each matching CLR and exact package assembly; no Span-preview TFM remains compile-only. Earlier three-TFM TRX evidence is preserved separately.',
        'The matrix keeps MatView and ReadOnlyMatView conditional preview contracts. Broader runner, cross-RID and long-running lifetime review remain open; local historical CLR execution does not add ongoing EOL runtime support.'
    )
}
$outputFullPath = if ([IO.Path]::IsPathRooted($OutputPath)) { [IO.Path]::GetFullPath($OutputPath) } else { [IO.Path]::GetFullPath((Join-Path $repo ($OutputPath -replace '/', [IO.Path]::DirectorySeparatorChar))) }
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $outputFullPath) | Out-Null
[IO.File]::WriteAllText($outputFullPath, (($evidence | ConvertTo-Json -Depth 12) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))
Write-Host "TYPED_MAT_OWNER_LIFETIME_MATRIX_MEASURED source_commit=$sourceCommit frameworks=15 legacy_excluded=8 compile_only=0 native_verified=7 output=$outputFullPath"
