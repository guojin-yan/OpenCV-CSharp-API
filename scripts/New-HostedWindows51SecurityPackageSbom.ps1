[CmdletBinding()]
param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path,
    [Parameter(Mandatory)][ValidatePattern('^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$')][string]$Created
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'HostedWindows51SecuritySbom.Common.ps1')
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$bindings = Get-HostedWindows51SecuritySbomBindings -RepositoryRoot $repo
$inputs = @(Get-HostedWindows51SecuritySbomInputs -RepositoryRoot $repo)
$documents = @{}
$packages = foreach ($binding in $bindings.packages) {
    foreach ($copy in $binding.artifactCopies) {
        $actual = Get-HostedWindows51SecuritySbomFile -RepositoryRoot $repo -Path $copy
        if ($actual.sha256 -cne $binding.sha256 -or $actual.bytes -ne $binding.bytes) { throw 'Original hosted package bytes differ from retained evidence.' }
    }
    $packagePath = Join-Path $repo $binding.artifactCopies[0]
    $relative = "packaging/release/opencv-5.1.0-hosted-windows-security-sbom/$($binding.rid)/$($binding.packageId).5.1.0.spdx.json"
    $documentPath = Join-Path $repo $relative
    $arguments = @{ PackagePath = $packagePath; SourceCommit = $binding.sourceCommit; Created = $Created; OpenCvVersion = '5.1.0'; OutputPath = $documentPath }
    & (Join-Path $repo 'scripts/New-ReleasePackageSbom.ps1') @arguments
    $first = Get-ModernApi51Sha256 -Path $documentPath
    & (Join-Path $repo 'scripts/New-ReleasePackageSbom.ps1') @arguments -Check
    if ($first -cne (Get-ModernApi51Sha256 -Path $documentPath)) { throw 'Repeated hosted SPDX generation changed bytes.' }
    $row = [ordered]@{}
    foreach ($name in @('rid', 'role', 'sourceCommit', 'hostedRunId', 'packageId', 'fileName', 'artifactCopies', 'bytes', 'sha256')) { $row[$name] = $binding[$name] }
    $row.entries = @(Get-LocalPackageSbom51Manifest -PackagePath $packagePath)
    $row.entryCount = $row.entries.Count
    $row.sbom = Get-HostedWindows51SecuritySbomFile -RepositoryRoot $repo -Path $relative
    $row.sbom.regenerationIdentical = $true
    $row.sbom.checkPassed = $true
    $documents[$relative] = ConvertFrom-LocalPackageSbom51Json -Json ([IO.File]::ReadAllText($documentPath))
    $row
}
$record = [ordered]@{
    '$schema' = 'opencv-5.1.0-hosted-windows-security-sbom-evidence.schema.json'; schemaVersion = 1
    status = 'verified-hosted-windows-security-package-inventory'; openCvVersion = '5.1.0'; packageVersion = '5.1.0'; created = $Created
    generatorInputs = $inputs; sources = $bindings.sources; originalProducerArtifacts = $bindings.originalProducerArtifacts; packages = @($packages)
    limits = [ordered]@{ published = $false; signed = $false; approved = $false; finalReleaseSetComplete = $false; activeIdentityPromoted = $false
        transitiveComponentInventoryComplete = $false; vulnerabilityReviewComplete = $false; allRidsRemediated = $false }
    limitations = @('Eight RID/role inventories cover seven distinct original unsigned archives and ten producer copies from two successful Windows security rebuild runs. ARM64 and x86 managed bytes coincide; x64 managed bytes differ.',
        'Documents bind every original package entry, all 15 managed frameworks, five runtime payloads and their 68 DLLs, exact source commits and the retained security producer artifacts. This is not one final release set.',
        'Complete build-derived third-party attribution, transitive license/vulnerability review, other-RID security work, final candidate approval, signing, active support promotion and publication remain pending.')
}
Assert-HostedWindows51SecuritySbomRecord -RepositoryRoot $repo -Record $record -Bindings $bindings -Documents $documents
$json = (($record | ConvertTo-Json -Depth 30) -replace "`r`n", "`n").TrimEnd() + "`n"
if (-not (Test-Json -Json $json -SchemaFile (Join-Path $repo 'packaging/release/opencv-5.1.0-hosted-windows-security-sbom-evidence.schema.json'))) { throw 'Hosted Windows SBOM evidence schema validation failed.' }
[IO.File]::WriteAllText((Join-Path $repo 'packaging/release/opencv-5.1.0-hosted-windows-security-sbom-evidence.json'), $json, [Text.UTF8Encoding]::new($false))
Write-Host 'HOSTED_WINDOWS_51_SECURITY_SBOM_MEASURED packages=8 documents=8 rids=3 original_archive_copies=10'
