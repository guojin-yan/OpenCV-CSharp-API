param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$sourceRoot = Join-Path $repo "src/OpenCvSharp"
$directoryBuildPropsPath = Join-Path $repo "Directory.Build.props"
if (-not (Test-Path -LiteralPath $sourceRoot -PathType Container)) {
    throw "Managed source root was not found: $sourceRoot"
}
if (-not (Test-Path -LiteralPath $directoryBuildPropsPath -PathType Leaf)) {
    throw "Directory.Build.props was not found: $directoryBuildPropsPath"
}

$violations = [System.Collections.Generic.List[string]]::new()
$files = @(
    Get-ChildItem -LiteralPath $sourceRoot -Recurse -File -Filter "*.cs" |
        Where-Object { $_.FullName -notmatch '\\(?:bin|obj)\\' } |
        Sort-Object FullName)
$namespaceCount = 0
$publicTypeCount = 0
$repositoryNamespaceCount = 0

# These validation sources retain the namespaces bound by their package/test
# receipts. They are outside the shipped API and belong to non-packable projects.
# Exact file hashes keep this exception from admitting new or edited sources.
$recordedValidationNamespaces = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
$testProject = 'tests/OpenCvSharp.Tests/OpenCvSharp.Tests.csproj'
$diagnosticProject = 'tools/DnnDiagnosticsProbe/DnnDiagnosticsProbe.csproj'
foreach ($entry in @(
    @('tests/OpenCvSharp.Tests/VideoIO/AsyncVideoPrototypeTests.cs', 'OpenCvSharp.Tests.VideoIO', '97826913856728f1715a60ea7155a9e9043e4d75711c7ec6672cab25351f39cb', $testProject),
    @('tests/OpenCvSharp.Tests/VideoIO/VideoFileFrameReaderTests.cs', 'OpenCvSharp.Tests.VideoIO', '4d55a74b2b8dab47ce6da78a42c0f81cd72695c3c092dfd25c9564f95bb09dfd', $testProject),
    @('tools/DnnDiagnosticsProbe/OnnxMetadata.cs', 'DnnDiagnosticsProbe', 'c03c2b51f0339e6aebc88dc1242ac78915413bb0019c206635359f9fd6034085', $diagnosticProject),
    @('tools/DnnDiagnosticsProbe/Probe.cs', 'DnnDiagnosticsProbe', '308da7c3a80058e8c471f4e720d29f5f6aec801c19cadf9d3d156a705d24e509', $diagnosticProject),
    @('tools/DnnDiagnosticsProbe/ProbeChecks.cs', 'DnnDiagnosticsProbe', 'dcbf49e352b75860b41e6bd4e2e888bbe078165b40419248a62aeaa16a7df9eb', $diagnosticProject),
    @('tools/DnnDiagnosticsProbe/Program.cs', 'DnnDiagnosticsProbe', 'b535c83986d14c9259e029051169494da336d329980f14396db1bf1ee0b2e4c1', $diagnosticProject)
)) {
    $recordedValidationNamespaces.Add($entry[0], [pscustomobject]@{ Namespace = $entry[1]; Sha256 = $entry[2]; Project = $entry[3] })
}
$recordedNamespaceCount = 0

function Test-RecordedValidationNamespace([string]$RelativePath, [string]$Namespace, [string]$Sha256, [bool]$NonPackable) {
    return $NonPackable -and $recordedValidationNamespaces.ContainsKey($RelativePath) -and
        $Namespace -ceq $recordedValidationNamespaces[$RelativePath].Namespace -and
        $Sha256 -ceq $recordedValidationNamespaces[$RelativePath].Sha256
}

$directoryBuildProps = [System.IO.File]::ReadAllText($directoryBuildPropsPath)
if (-not $directoryBuildProps.Contains('<OpenCvCSharpRootNamespace>JYPPX.OpenCvSharp</OpenCvCSharpRootNamespace>', [StringComparison]::Ordinal)) {
    $violations.Add('Directory.Build.props must define JYPPX.OpenCvSharp as the exact managed root namespace.')
}

$repositoryCodeFiles = @(
    foreach ($relativeRoot in @('src', 'samples', 'tests', 'tools')) {
        Get-ChildItem -LiteralPath (Join-Path $repo $relativeRoot) -Recurse -File -Filter '*.cs' |
            Where-Object { $_.FullName -notmatch '\\(?:bin|obj)\\' }
    }
) | Sort-Object FullName -Unique

foreach ($file in $repositoryCodeFiles) {
    $relativePath = [System.IO.Path]::GetRelativePath($repo, $file.FullName).Replace("\", "/")
    $lineNumber = 0
    foreach ($line in [System.IO.File]::ReadLines($file.FullName)) {
        $lineNumber++
        $namespaceMatch = [regex]::Match($line, '^\s*namespace\s+(?<name>[A-Za-z_][A-Za-z0-9_.]*)')
        if ($namespaceMatch.Success) {
            $repositoryNamespaceCount++
            $name = $namespaceMatch.Groups['name'].Value
            if ($name -ne 'JYPPX.OpenCvSharp' -and -not $name.StartsWith('JYPPX.OpenCvSharp.', [StringComparison]::Ordinal)) {
                $recorded = $false
                if ($recordedValidationNamespaces.ContainsKey($relativePath)) {
                    $entry = $recordedValidationNamespaces[$relativePath]
                    $text = ([IO.File]::ReadAllText($file.FullName) -replace "`r`n", "`n" -replace "`r", "`n").TrimEnd() + "`n"
                    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.UTF8Encoding]::new($false).GetBytes($text))).ToLowerInvariant()
                    [xml]$project = [IO.File]::ReadAllText((Join-Path $repo $entry.Project))
                    $packable = @($project.SelectNodes('//IsPackable'))
                    $nonPackable = $packable.Count -eq 1 -and $packable[0].InnerText -ceq 'false' -and
                        [string]::IsNullOrEmpty($packable[0].GetAttribute('Condition'))
                    $recorded = Test-RecordedValidationNamespace $relativePath $name $hash $nonPackable
                }
                if ($recorded) { $recordedNamespaceCount++ }
                else { $violations.Add("$relativePath`:$lineNumber namespace must remain under JYPPX.OpenCvSharp: $name") }
            }
        }

        if ($line -match '^\s*(?:global\s+)?using\s+(?:static\s+)?OpenCvSharp(?:\.|\s*;)' -or $line -match 'global::OpenCvSharp\.') {
            $violations.Add("$relativePath`:$lineNumber references the retired unprefixed OpenCvSharp namespace.")
        }
    }
}

foreach ($file in $files) {
    $relativePath = [System.IO.Path]::GetRelativePath($repo, $file.FullName).Replace("\", "/")
    $lineNumber = 0
    foreach ($line in [System.IO.File]::ReadLines($file.FullName)) {
        $lineNumber++
        $namespaceMatch = [regex]::Match($line, '^\s*namespace\s+(?<name>[A-Za-z_][A-Za-z0-9_.]*)')
        if ($namespaceMatch.Success) {
            $namespaceCount++
            $name = $namespaceMatch.Groups['name'].Value
            if ($name -ne 'JYPPX.OpenCvSharp' -and -not $name.StartsWith('JYPPX.OpenCvSharp.', [StringComparison]::Ordinal)) {
                $violations.Add("$relativePath`:$lineNumber namespace must remain under JYPPX.OpenCvSharp: $name")
            }
        }

        if ($line -match '^\s*public\s+(?:(?:new|abstract|sealed|static|partial|readonly|unsafe)\s+)*(?:class|struct|enum|interface|record|delegate)\b') {
            $publicTypeCount++
        }
        if ($line -match '\bOpenCv[0-9]+Sharp\b') {
            $violations.Add("$relativePath`:$lineNumber contains a fixed-major managed identity.")
        }
    }
}

$probe = $recordedValidationNamespaces['tools/DnnDiagnosticsProbe/Program.cs']
foreach ($rejected in @(
    (Test-RecordedValidationNamespace 'src/OpenCvSharp/Program.cs' $probe.Namespace $probe.Sha256 $true),
    (Test-RecordedValidationNamespace 'tools/OtherProbe/Program.cs' $probe.Namespace $probe.Sha256 $true),
    (Test-RecordedValidationNamespace 'tools/DnnDiagnosticsProbe/Program.cs' 'Unreviewed.Namespace' $probe.Sha256 $true),
    (Test-RecordedValidationNamespace 'tools/DnnDiagnosticsProbe/Program.cs' $probe.Namespace ('0' * 64) $true),
    (Test-RecordedValidationNamespace 'tools/DnnDiagnosticsProbe/Program.cs' $probe.Namespace $probe.Sha256 $false)
)) {
    if ($rejected) { throw 'Recorded validation namespace boundary accepted an unreviewed or packable source.' }
}

if ($violations.Count -gt 0) {
    Write-Host "Public API namespace neutrality guard failed with $($violations.Count) violation(s)."
    $violations | Sort-Object | ForEach-Object { Write-Host "- $_" }
    exit 1
}

Write-Host "Public API namespace neutrality guard passed."
Write-Host "Managed source files scanned: $($files.Count)."
Write-Host "Repository C# files scanned: $($repositoryCodeFiles.Count)."
Write-Host "Namespaces scanned: $namespaceCount."
Write-Host "Repository namespace declarations scanned: $repositoryNamespaceCount."
Write-Host "Public type declarations scanned: $publicTypeCount."
Write-Host "Recorded non-packable validation namespaces: $recordedNamespaceCount; boundary rejection fixtures: 5."
