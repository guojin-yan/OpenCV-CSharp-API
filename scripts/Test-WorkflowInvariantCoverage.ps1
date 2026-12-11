param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$aggregateScriptToken = "scripts/Test-ProjectInvariants.ps1"
$sourceEvidenceScriptToken = "scripts/Initialize-UpstreamMapSourceEvidence.ps1"

function Get-RepositoryRelativePath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    return ([System.IO.Path]::GetRelativePath($repo, $Path)) -replace "\\", "/"
}

function Add-Violation {
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[object]]$Violations,
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [int]$Line = 0,
        [Parameter(Mandatory = $true)]
        [string]$Issue,
        [string]$Text = ""
    )

    $Violations.Add([pscustomobject]@{
        Path = $Path
        Line = $Line
        Issue = $Issue
        Text = $Text.Trim()
    })
}

function Read-RequiredText {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RelativePath
    )

    $path = Join-Path $repo $RelativePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Required CI/release gate surface was not found: $RelativePath"
    }

    return [System.IO.File]::ReadAllText($path)
}

function Normalize-CiText {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Text
    )

    return $Text.Replace("\", "/")
}

function Get-TokenIndex {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Text,
        [Parameter(Mandatory = $true)]
        [string]$Token
    )

    $normalizedText = Normalize-CiText -Text $Text
    $normalizedToken = (Normalize-CiText -Text $Token).TrimStart("./".ToCharArray())
    return $normalizedText.IndexOf($normalizedToken, [System.StringComparison]::OrdinalIgnoreCase)
}

function Assert-ContainsAggregateGate {
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[object]]$Violations,
        [Parameter(Mandatory = $true)]
        [string]$RelativePath,
        [Parameter(Mandatory = $true)]
        [string]$Text
    )

    $gateIndex = Get-TokenIndex -Text $Text -Token $aggregateScriptToken
    if ($gateIndex -lt 0) {
        Add-Violation `
            -Violations $Violations `
            -Path $RelativePath `
            -Issue "Workflow or PR surface must reference $aggregateScriptToken"
    }

    return $gateIndex
}

function Test-FullHistoryCheckout {
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][int]$GateIndex)

    $prefix = $Text.Substring(0, $GateIndex)
    $checkouts = [regex]::Matches($prefix, '(?m)^      - uses: actions/checkout@[^\r\n]+')
    $jobs = [regex]::Matches($prefix, '(?m)^  [A-Za-z0-9_-]+:[ \t]*(?:#[^\r\n]*)?\r?$')
    if ($checkouts.Count -eq 0 -or $jobs.Count -eq 0) { return $false }
    $checkout = $checkouts[$checkouts.Count - 1]
    if ($checkout.Index -lt $jobs[$jobs.Count - 1].Index) { return $false }
    $nextStep = [regex]::Match($Text.Substring($checkout.Index + $checkout.Length), '(?m)^      - \S')
    $length = if ($nextStep.Success) { $checkout.Length + $nextStep.Index } else { $GateIndex - $checkout.Index }
    $block = $Text.Substring($checkout.Index, $length)
    return [regex]::IsMatch($block, '(?m)^          fetch-depth:[ \t]*0[ \t]*(?:#[^\r\n]*)?\r?$')
}

$historyFixture = @"
jobs:
  validation:
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1
        with:
          fetch-depth: 0
      - run: pwsh $aggregateScriptToken
"@
if (-not (Test-FullHistoryCheckout -Text $historyFixture -GateIndex (Get-TokenIndex -Text $historyFixture -Token $aggregateScriptToken))) {
    throw 'A full-history checkout was rejected by its regression fixture.'
}
$historyFixtures = [ordered]@{
    'shallow checkout' = $historyFixture.Replace('fetch-depth: 0', 'fetch-depth: 1')
    'missing depth' = [regex]::Replace($historyFixture, '(?m)^[ \t]*fetch-depth: 0\r?\n', '')
    'checkout in another job' = $historyFixture.Replace('      - run:', "  other:`n    steps:`n      - run:")
    'depth in another step' = $historyFixture.Replace('fetch-depth: 0', 'fetch-depth: 1').Replace('      - run:', "      - uses: actions/setup-dotnet@a98b56852c35b8e3190ac28c8c2271da59106c68`n        with:`n          fetch-depth: 0`n      - run:")
}
foreach ($fixture in $historyFixtures.GetEnumerator()) {
    if (Test-FullHistoryCheckout -Text $fixture.Value -GateIndex (Get-TokenIndex -Text $fixture.Value -Token $aggregateScriptToken)) {
        throw "Invalid source-history checkout accepted: $($fixture.Key)"
    }
}

$violations = [System.Collections.Generic.List[object]]::new()
$historyCheckoutCount = 0

$workflowRequirements = @(
    [pscustomobject]@{
        Path = ".github/workflows/build-managed.yml"
        MustRunBefore = @("dotnet restore", "dotnet build")
    },
    [pscustomobject]@{
        Path = ".github/workflows/pack.yml"
        MustRunBefore = @("dotnet restore", "dotnet build", "scripts/Pack-Managed.ps1", "scripts/Pack-Runtime.ps1")
    },
    [pscustomobject]@{
        Path = ".github/workflows/publish-nuget.yml"
        MustRunBefore = @("dotnet nuget push", "gh release create")
    },
    [pscustomobject]@{
        Path = ".github/workflows/docs.yml"
        MustRunBefore = @("dotnet restore", "dotnet build", "dotnet tool restore", "dotnet tool run docfx ./docs/docfx.json", "upload-pages-artifact", "path: docs/_site")
    },
    [pscustomobject]@{
        Path = ".github/workflows/build-native.yml"
        MustRunBefore = @("cmakeArgs = @(", "& `$cmakeExe @cmakeArgs", "cmake --build", "ctest --test-dir")
    }
)

foreach ($requirement in $workflowRequirements) {
    $text = Read-RequiredText -RelativePath $requirement.Path
    $gateIndex = Assert-ContainsAggregateGate -Violations $violations -RelativePath $requirement.Path -Text $text

    if ($gateIndex -ge 0) {
        if ((Get-TokenIndex -Text $text -Token "Check project invariants") -lt 0) {
            Add-Violation `
                -Violations $violations `
                -Path $requirement.Path `
                -Issue "Workflow invariant step should be named 'Check project invariants'"
        }

        foreach ($token in $requirement.MustRunBefore) {
            $tokenIndex = Get-TokenIndex -Text $text -Token $token
            if ($tokenIndex -ge 0 -and $gateIndex -gt $tokenIndex) {
                Add-Violation `
                    -Violations $violations `
                    -Path $requirement.Path `
                    -Issue "Project invariant gate must run before '$token'"
            }
        }
    }
}

$sourceEvidenceCounts = [ordered]@{
    ".github/workflows/build-managed.yml" = 1
    ".github/workflows/build-native.yml" = 1
    ".github/workflows/docs.yml" = 1
    ".github/workflows/pack.yml" = 1
    ".github/workflows/publish-nuget.yml" = 1
    ".github/workflows/runtime-input.yml" = 5
}
foreach ($entry in $sourceEvidenceCounts.GetEnumerator()) {
    $text = Normalize-CiText -Text (Read-RequiredText -RelativePath $entry.Key)
    $sourceToken = $sourceEvidenceScriptToken.TrimStart("./".ToCharArray())
    $aggregateToken = $aggregateScriptToken.TrimStart("./".ToCharArray())
    $sourceMatches = @([regex]::Matches($text, [regex]::Escape($sourceToken), [Text.RegularExpressions.RegexOptions]::IgnoreCase))
    $aggregateMatches = @([regex]::Matches($text, [regex]::Escape($aggregateToken), [Text.RegularExpressions.RegexOptions]::IgnoreCase))
    if ($sourceMatches.Count -ne $entry.Value -or $aggregateMatches.Count -ne $entry.Value) {
        Add-Violation -Violations $violations -Path $entry.Key -Issue "Every aggregate invariant invocation must have one upstream source-evidence bootstrap" -Text "expected=$($entry.Value) source=$($sourceMatches.Count) aggregate=$($aggregateMatches.Count)"
        continue
    }
    for ($index = 0; $index -lt $entry.Value; $index++) {
        if (-not (Test-FullHistoryCheckout -Text $text -GateIndex $aggregateMatches[$index].Index)) {
            Add-Violation -Violations $violations -Path $entry.Key -Issue "Aggregate invariants require an explicit full-history checkout in the same job" -Text "invocation=$($index + 1) fetch-depth=0 required"
        }
        else { $historyCheckoutCount++ }
        if ($sourceMatches[$index].Index -gt $aggregateMatches[$index].Index) {
            Add-Violation -Violations $violations -Path $entry.Key -Issue "Upstream source evidence must be initialized before aggregate invariants" -Text "invocation=$($index + 1)"
        }
    }
}

$sourceEvidenceText = Read-RequiredText -RelativePath $sourceEvidenceScriptToken
foreach ($token in @(
        '40738fb16ceddb5fb3fea747585f7ce6abb0605b',
        '755e50675d97db9b7d449d8bd6b09888646f6c6e',
        'https://raw.githubusercontent.com/opencv/$repositoryName/$commit/$relativePath',
        'Get-FileHash -LiteralPath $downloadPath -Algorithm SHA256',
        '$maximumDownloadAttempts = 4',
        'for ($attempt = 1; $attempt -le $maximumDownloadAttempts; $attempt++)',
        'compatibility/upstream-map-catalog.json',
        '$catalog.maps',
        '$catalog.moduleCount',
        '$rawNames | Select-Object -Unique',
        'opencv-source/opencv-5.0.0/',
        'opencv-source/opencv_contrib-5.0.0/')) {
    if ((Get-TokenIndex -Text $sourceEvidenceText -Token $token) -lt 0) {
        Add-Violation -Violations $violations -Path $sourceEvidenceScriptToken -Issue "Upstream source-evidence bootstrap must retain exact commit/path/hash contract" -Text $token
    }
}

$attributesPath = ".gitattributes"
$attributesText = Read-RequiredText -RelativePath $attributesPath
if ((Get-TokenIndex -Text $attributesText -Token '* text=auto eol=lf') -lt 0) {
    Add-Violation -Violations $violations -Path $attributesPath -Issue "Hosted checkouts must retain canonical LF text bytes" -Text '* text=auto eol=lf'
}

$dailyCompileCondition = "if: github.repository == 'grape-yan/OpenCV-CSharp-API' || (github.repository == 'guojin-yan/OpenCV-CSharp-API' && github.event_name == 'workflow_dispatch')"
foreach ($workflowPath in @(
        ".github/workflows/build-managed.yml",
        ".github/workflows/build-native.yml",
        ".github/workflows/docs.yml")) {
    $workflowText = Normalize-CiText -Text (Read-RequiredText -RelativePath $workflowPath)
    $conditionCount = [regex]::Matches($workflowText, [regex]::Escape($dailyCompileCondition), [Text.RegularExpressions.RegexOptions]::IgnoreCase).Count
    if ($conditionCount -ne 1) {
        Add-Violation -Violations $violations -Path $workflowPath -Issue "Daily compilation must run on the mirror while authoritative compilation requires explicit dispatch" -Text $dailyCompileCondition
    }

    if ([regex]::IsMatch($workflowText, '(?m)^  (?:push|pull_request):')) {
        Add-Violation -Violations $violations -Path $workflowPath -Issue "Daily compilation workflows must not consume Actions quota automatically on push or pull request"
    }

    if (-not [regex]::IsMatch($workflowText, '(?m)^  workflow_dispatch:\s*$')) {
        Add-Violation -Violations $violations -Path $workflowPath -Issue "Daily compilation workflows must remain available for explicit mirror dispatch"
    }
}

$docsWorkflowText = Normalize-CiText -Text (Read-RequiredText -RelativePath ".github/workflows/docs.yml")
$authoritativePagesCondition = "if: github.repository == 'guojin-yan/OpenCV-CSharp-API' && github.event_name == 'workflow_dispatch' && github.ref == 'refs/heads/main'"
$pagesConditionCount = [regex]::Matches($docsWorkflowText, [regex]::Escape($authoritativePagesCondition), [Text.RegularExpressions.RegexOptions]::IgnoreCase).Count
if ($pagesConditionCount -ne 1) {
    Add-Violation -Violations $violations -Path ".github/workflows/docs.yml" -Issue "Pages deployment must remain authoritative-only and explicitly dispatched from main" -Text $authoritativePagesCondition
}

$authoritativeReleaseCondition = "if: github.repository == 'guojin-yan/OpenCV-CSharp-API'"
foreach ($workflowPath in @(
        ".github/workflows/pack.yml",
        ".github/workflows/publish-nuget.yml",
        ".github/workflows/runtime-input.yml")) {
    $workflowText = Normalize-CiText -Text (Read-RequiredText -RelativePath $workflowPath)
    $conditionCount = [regex]::Matches($workflowText, [regex]::Escape($authoritativeReleaseCondition), [Text.RegularExpressions.RegexOptions]::IgnoreCase).Count
    if ($conditionCount -ne 1) {
        Add-Violation -Violations $violations -Path $workflowPath -Issue "Release and runtime-input workflow entry must remain authoritative-only" -Text $authoritativeReleaseCondition
    }
}

$publishWorkflowText = Read-RequiredText -RelativePath ".github/workflows/publish-nuget.yml"
foreach ($token in @(
        "environment: nuget-production",
        "publish_authorization",
        "single_maintainer_exception",
        "single-maintainer-stable-5.0.0-exception",
        "explicit-owner-authorized-stable-5.0.0-no-independent-reviewer",
        "scripts/New-NuGetPublicationBundle.ps1",
        "scripts/Test-NuGetRepositorySignedPackage.ps1",
        "https://api.nuget.org/v3/index.json",
        "https://nuget.pkg.github.com/guojin-yan/index.json",
        "verify_publication",
        "github-packages-publication-proof.json",
        "packages: write",
        "packages: read",
        "github.repository == 'guojin-yan/OpenCV-CSharp-API'")) {
    if ((Get-TokenIndex -Text $publishWorkflowText -Token $token) -lt 0) {
        Add-Violation -Violations $violations -Path ".github/workflows/publish-nuget.yml" -Issue "Dual-feed publication workflow lost a required authoritative trust boundary" -Text $token
    }
}
if ((Get-TokenIndex -Text $publishWorkflowText -Token "dotnet nuget sign") -ge 0 -or
    (Get-TokenIndex -Text $publishWorkflowText -Token "--skip-duplicate") -ge 0) {
    Add-Violation -Violations $violations -Path ".github/workflows/publish-nuget.yml" -Issue "NuGet.org repository-signing workflow must not author-sign or hide duplicate publication"
}

$buildManagedWorkflowPath = ".github/workflows/build-managed.yml"
$buildManagedWorkflowText = Read-RequiredText -RelativePath $buildManagedWorkflowPath
if ((Get-TokenIndex -Text $buildManagedWorkflowText -Token "dotnet test") -ge 0) {
    Add-Violation `
        -Violations $violations `
        -Path $buildManagedWorkflowPath `
        -Issue "Build-managed workflow must not run the full test suite without staged native runtime assets"
}

if ((Get-TokenIndex -Text (Read-RequiredText -RelativePath $aggregateScriptToken) -Token "scripts/Test-ManagedPackageStandaloneLocalConsumerCompile.ps1") -lt 0) {
    Add-Violation `
        -Violations $violations `
        -Path $aggregateScriptToken `
        -Issue "Aggregate invariant suite must verify the representative managed package consumer compile surface used by build-managed"
}

$packWorkflowText = Read-RequiredText -RelativePath ".github/workflows/pack.yml"
foreach ($token in @(
        "verify-artifacts:",
        "verify-consumers:",
        "uses: actions/download-artifact@",
        "scripts/Test-GitHubPackArtifactMatrixSurface.ps1",
        "scripts/Test-GitHubPackConsumerRestoreSurface.ps1",
        "artifacts/pack-download",
        "inputs.rid == 'all' && inputs.runtime_profile == 'all'")) {
    if ((Get-TokenIndex -Text $packWorkflowText -Token $token) -lt 0) {
        Add-Violation `
            -Violations $violations `
            -Path ".github/workflows/pack.yml" `
            -Issue "Pack workflow must keep full-matrix artifact self-validation wired through '$token'"
    }
}

$prTemplateText = Read-RequiredText -RelativePath ".github/pull_request_template.md"
[void](Assert-ContainsAggregateGate -Violations $violations -RelativePath ".github/pull_request_template.md" -Text $prTemplateText)

$fixedMajorReleaseSurfaceRegex = [System.Text.RegularExpressions.Regex]::new(
    "OpenCv5Sharp|opencv5sharp|OpenCV-CSharp-API-opencv5\.x",
    [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)

$githubPath = Join-Path $repo ".github"
$githubFiles = Get-ChildItem -LiteralPath $githubPath -Recurse -File |
    Where-Object { $_.Extension -in @(".yml", ".yaml", ".md") } |
    Sort-Object FullName

foreach ($file in $githubFiles) {
    $relativePath = Get-RepositoryRelativePath -Path $file.FullName
    $lineNumber = 0
    foreach ($line in [System.IO.File]::ReadLines($file.FullName)) {
        $lineNumber++
        if ($fixedMajorReleaseSurfaceRegex.IsMatch($line)) {
            Add-Violation `
                -Violations $violations `
                -Path $relativePath `
                -Line $lineNumber `
                -Issue "GitHub workflow, PR, issue, and release surfaces must not use fixed-major project identities" `
                -Text $line
        }
    }
}

if ($violations.Count -gt 0) {
    Write-Host "Workflow invariant coverage guard failed with $($violations.Count) violation(s)."
    $violations |
        Sort-Object Path, Line, Issue |
        Format-Table Path, Line, Issue, Text -AutoSize
    exit 1
}

Write-Host "Workflow invariant coverage guard passed."
Write-Host "Workflow gates checked: $($workflowRequirements.Count)."
Write-Host "Full-history invariant invocations: $historyCheckoutCount; rejected checkout fixtures: $($historyFixtures.Count)."
Write-Host "GitHub surface files scanned: $($githubFiles.Count)."
