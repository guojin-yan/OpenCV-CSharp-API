[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ArtifactRoot,
    [Parameter(Mandatory)][string]$ExpectedPackageVersion,
    [Parameter(Mandatory)][ValidateSet('alpine.3.23-x64', 'fedora.44-x64')][string]$SelectedRid,
    [Parameter(Mandatory)][ValidateSet('full', 'mini')][string]$SelectedRuntimeProfile,
    [Parameter(Mandatory)][string]$OpenCvVersion,
    [ValidateSet('net8.0', 'net10.0')][string]$ConsumerTargetFramework = 'net8.0',
    [switch]$CompileNativeSmoke,
    [switch]$RunNativeSmoke,
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$matrixPath = 'packaging/runtime/runtime-lifecycle-refresh-matrix.json'
$matrix = Get-Content -LiteralPath (Join-Path $repo $matrixPath) -Raw | ConvertFrom-Json
if ([string]$matrix.status -cne 'candidate-only' -or [bool]$matrix.publicationAllowed -or
    @($matrix.rids | Where-Object { $_.rid -ceq $SelectedRid }).Count -ne 1 -or
    @($matrix.profiles | Where-Object { $_.name -ceq $SelectedRuntimeProfile }).Count -ne 1) {
    throw 'Candidate consumer requires one non-publishable lifecycle RID/profile.'
}

# The shared consumer accepts preview matrices with a targetRid property.
# Project the x64 candidate overlay into that input shape in a temporary root;
# its Alpine row still imports linux-musl-x64, and Fedora imports linux-x64.
# The canonical overlay and active RID graph are never modified.
$matrix | Add-Member -NotePropertyName targetRid -NotePropertyValue 'linux-x64'
$temporaryRoot = Join-Path ([IO.Path]::GetTempPath()) ('opencv-lifecycle-consumer-' + [Guid]::NewGuid().ToString('N'))
try {
    foreach ($relativePath in @('Directory.Build.props', 'scripts/PackageVersion.ps1', 'packaging/runtime/runtime-distro-rid-graph.json')) {
        $destination = Join-Path $temporaryRoot $relativePath
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination)) | Out-Null
        Copy-Item -LiteralPath (Join-Path $repo $relativePath) -Destination $destination
    }
    [IO.File]::WriteAllText((Join-Path $temporaryRoot $matrixPath), ($matrix | ConvertTo-Json -Depth 12) + "`n", [Text.UTF8Encoding]::new($false))
    $arguments = @{
        ArtifactRoot = (Resolve-Path -LiteralPath $ArtifactRoot).Path
        RepositoryRoot = $temporaryRoot
        ExpectedPackageVersion = $ExpectedPackageVersion
        ExpectedSyntheticRuntimeInputs = 'false'
        SelectedRid = $SelectedRid
        SelectedRuntimeProfile = $SelectedRuntimeProfile
        RuntimePackageMatrix = $matrixPath
        OpenCvVersion = $OpenCvVersion
        ConsumerTargetFramework = $ConsumerTargetFramework
        CompileNativeSmoke = $CompileNativeSmoke
        RunNativeSmoke = $RunNativeSmoke
    }
    & (Join-Path $repo 'scripts/Test-GitHubPackConsumerRestoreSurface.ps1') @arguments
    if ($LASTEXITCODE -ne 0) { throw 'Lifecycle-refresh package consumer failed.' }
}
finally {
    if (Test-Path -LiteralPath $temporaryRoot) { [IO.Directory]::Delete($temporaryRoot, $true) }
}
