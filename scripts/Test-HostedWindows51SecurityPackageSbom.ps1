[CmdletBinding()]
param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path,
    [switch]$RequirePackageArtifacts
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'HostedWindows51SecuritySbom.Common.ps1')
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$recordPath = Join-Path $repo 'packaging/release/opencv-5.1.0-hosted-windows-security-sbom-evidence.json'
$json = [IO.File]::ReadAllText($recordPath)
if (-not (Test-Json -Json $json -SchemaFile (Join-Path $repo 'packaging/release/opencv-5.1.0-hosted-windows-security-sbom-evidence.schema.json'))) { throw 'Hosted Windows SBOM evidence schema validation failed.' }
$record = ConvertFrom-LocalPackageSbom51Json -Json $json
$bindings = Get-HostedWindows51SecuritySbomBindings -RepositoryRoot $repo
$documents = @{}
foreach ($package in $record.packages) { $documents[$package.sbom.path] = ConvertFrom-LocalPackageSbom51Json -Json ([IO.File]::ReadAllText((Join-Path $repo $package.sbom.path))) }
Assert-HostedWindows51SecuritySbomRecord -RepositoryRoot $repo -Record $record -Bindings $bindings -Documents $documents
$archives = 0
foreach ($package in $record.packages) {
    $regenerated = $false
    foreach ($copy in $package.artifactCopies) {
        $path = Join-Path $repo $copy
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            if ($RequirePackageArtifacts) { throw "Required original hosted package missing: $copy" }
            continue
        }
        $actual = Get-HostedWindows51SecuritySbomFile -RepositoryRoot $repo -Path $copy
        if ($actual.sha256 -cne $package.sha256 -or $actual.bytes -ne $package.bytes) { throw 'Original hosted archive differs from SPDX evidence.' }
        if (-not $regenerated) {
            if (((Get-LocalPackageSbom51Manifest -PackagePath $path) | ConvertTo-Json -Depth 5 -Compress) -cne ($package.entries | ConvertTo-Json -Depth 5 -Compress)) { throw 'Original hosted archive manifest differs from SPDX evidence.' }
            & (Join-Path $repo 'scripts/New-ReleasePackageSbom.ps1') -PackagePath $path -SourceCommit $package.sourceCommit -Created $record.created -OpenCvVersion '5.1.0' -OutputPath (Join-Path $repo $package.sbom.path) -Check
            $regenerated = $true
        }
        $archives++
    }
}
$fixtures = [ordered]@{
    'original producer ZIP digest' = { param($r) $r.originalProducerArtifacts[0].archive.sha256 = '0' * 64 }
    'nuspec substitution' = { param($r) (@($r.packages[1].entries | Where-Object path -Like '*.nuspec'))[0].sha256 = '0' * 64 }
    'missing provenance' = { param($r) $r.packages[1].entries = @($r.packages[1].entries | Where-Object path -CNE 'build/JYPPX.OpenCV.runtime.provenance.json'); $r.packages[1].entryCount = $r.packages[1].entries.Count }
    'source record drift' = { param($r) $r.sources[0].sha256 = '0' * 64 }
    'generator drift' = { param($r) $r.generatorInputs[0].sha256 = '0' * 64 }
    'archive hash drift' = { param($r) $r.packages[0].sha256 = '0' * 64 }
    'wrong source commit' = { param($r) $r.packages[0].sourceCommit = '0' * 40 }
    'wrong hosted run' = { param($r) $r.packages[1].hostedRunId = 1 }
    'wrong RID' = { param($r) $r.packages[1].rid = 'win-x86' }
    'managed build conflation' = { param($r) $r.packages[3] = $r.packages[0] }
    'missing package' = { param($r) $r.packages = @($r.packages | Select-Object -Skip 1) }
    'copy omitted' = { param($r) $r.packages[0].artifactCopies = @($r.packages[0].artifactCopies[0]) }
    'native substitution' = { param($r) (@($r.packages[1].entries | Where-Object path -Like 'runtimes/*'))[0].sha256 = '0' * 64 }
    'missing TFM' = { param($r) $r.packages[0].entries = @($r.packages[0].entries | Where-Object path -NotLike 'lib/net46/*'); $r.packages[0].entryCount = $r.packages[0].entries.Count }
    'missing license' = { param($r) $r.packages[1].entries = @($r.packages[1].entries | Where-Object path -NotLike 'licenses/*'); $r.packages[1].entryCount = $r.packages[1].entries.Count }
    'document bytes' = { param($r) $r.packages[0].sbom.sha256 = '0' * 64 }
    'unproven regeneration' = { param($r) $r.packages[0].sbom.regenerationIdentical = $false }
}
foreach ($limit in @('published', 'signed', 'approved', 'finalReleaseSetComplete', 'activeIdentityPromoted', 'transitiveComponentInventoryComplete', 'vulnerabilityReviewComplete', 'allRidsRemediated')) {
    $limitName = $limit
    $fixtures["premature $limit"] = { param($r) $r.limits.$limitName = $true }.GetNewClosure()
}
foreach ($fixture in $fixtures.GetEnumerator()) {
    $mutant = ConvertFrom-LocalPackageSbom51Json -Json $json
    & $fixture.Value $mutant
    $rejected = $false
    try { Assert-HostedWindows51SecuritySbomRecord -RepositoryRoot $repo -Record $mutant -Bindings $bindings -Documents $documents } catch { $rejected = $true }
    if (-not $rejected) { throw "Hosted Windows SBOM guard accepted negative fixture: $($fixture.Key)" }
}
$documentFixtures = [ordered]@{
    'checksum' = { param($d) $d.files[0].checksums[1].checksumValue = '0' * 64 }
    'verification code' = { param($d) $d.packages[0].packageVerificationCode.packageVerificationCodeValue = '0' * 40 }
    'missing file' = { param($d) $d.files = @($d.files | Select-Object -Skip 1) }
    'missing relationship' = { param($d) $d.relationships = @($d.relationships | Select-Object -Skip 1) }
    'upstream version' = { param($d) $d.packages[1].versionInfo = '5.0.0' }
    'source provenance' = { param($d) $d.packages[0].sourceInfo = 'unbound' }
    'license' = { param($d) $d.packages[0].licenseDeclared = 'NOASSERTION' }
    'timestamp' = { param($d) $d.creationInfo.created = '2000-01-01T00:00:00Z' }
}
foreach ($fixture in $documentFixtures.GetEnumerator()) {
    $mutants = $documents.Clone()
    $key = $record.packages[0].sbom.path
    $mutants[$key] = ConvertFrom-LocalPackageSbom51Json -Json ([IO.File]::ReadAllText((Join-Path $repo $key)))
    & $fixture.Value $mutants[$key]
    $rejected = $false
    try { Assert-HostedWindows51SecuritySbomRecord -RepositoryRoot $repo -Record $record -Bindings $bindings -Documents $mutants } catch { $rejected = $true }
    if (-not $rejected) { throw "Hosted Windows SBOM guard accepted document fixture: $($fixture.Key)" }
}
$metadataRecord = ConvertFrom-LocalPackageSbom51Json -Json $json
$metadataDocuments = $documents.Clone()
$metadataKey = $record.packages[1].sbom.path
$metadataDocuments[$metadataKey] = ConvertFrom-LocalPackageSbom51Json -Json ([IO.File]::ReadAllText((Join-Path $repo $metadataKey)))
$nuspec = @($metadataRecord.packages[1].entries | Where-Object path -Like '*.nuspec')[0]
$nuspec.sha256 = '0' * 64
$metadataFile = @($metadataDocuments[$metadataKey].files | Where-Object fileName -CEQ "./$($nuspec.path)")[0]
@($metadataFile.checksums | Where-Object algorithm -CEQ 'SHA256')[0].checksumValue = '0' * 64
$rejected = $false
try { Assert-HostedWindows51SecuritySbomRecord -RepositoryRoot $repo -Record $metadataRecord -Bindings $bindings -Documents $metadataDocuments }
catch { $rejected = $_.Exception.Message -like '*original metadata*' }
if (-not $rejected) { throw 'Windows security SPDX accepted matching forged nuspec/document checksums.' }

$runtimeDocuments = $documents.Clone()
$runtimeKey = $record.packages[1].sbom.path
$runtimeDocuments[$runtimeKey] = ConvertFrom-LocalPackageSbom51Json -Json ([IO.File]::ReadAllText((Join-Path $repo $runtimeKey)))
$runtimeDocuments[$runtimeKey].packages[0].comment = $runtimeDocuments[$runtimeKey].packages[0].comment.Replace('win-x64/full', 'win-arm64/mini')
$rejected = $false
try { Assert-HostedWindows51SecuritySbomRecord -RepositoryRoot $repo -Record $record -Bindings $bindings -Documents $runtimeDocuments }
catch { $rejected = $_.Exception.Message -like '*RID/profile/module*' }
if (-not $rejected) { throw 'Windows security SPDX accepted wrong document RID/profile provenance.' }
Write-Host "HOSTED_WINDOWS_51_SECURITY_SBOM_OK packages=8 documents=8 rids=3 distinct_archives=7 native_dlls=68 archive_copies_checked=$archives negative_fixtures=$($fixtures.Count + $documentFixtures.Count + 2)"
