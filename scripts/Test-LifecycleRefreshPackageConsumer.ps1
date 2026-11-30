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
$previousBuildTargetsPath = [Environment]::GetEnvironmentVariable('DirectoryBuildTargetsPath')
try {
    foreach ($relativePath in @('Directory.Build.props', 'scripts/PackageVersion.ps1', 'packaging/runtime/runtime-distro-rid-graph.json')) {
        $destination = Join-Path $temporaryRoot $relativePath
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination)) | Out-Null
        Copy-Item -LiteralPath (Join-Path $repo $relativePath) -Destination $destination
    }
    [IO.File]::WriteAllText((Join-Path $temporaryRoot $matrixPath), ($matrix | ConvertTo-Json -Depth 12) + "`n", [Text.UTF8Encoding]::new($false))
    # Distro SDKs can target different servicing releases. Select the matching
    # major so an offline net8 restore uses the packs installed by its SDK.
    $sdkMajor = if ($ConsumerTargetFramework -ceq 'net8.0') { 8 } else { 10 }
    $sdkVersions = @(& dotnet --list-sdks | ForEach-Object {
        if ($_ -match "^($sdkMajor\.\d+\.\d+)\s+\[(.+)\]$") {
            [pscustomobject]@{ Version = [version]$Matches[1]; BasePath = $Matches[2] }
        }
    } | Sort-Object Version -Descending)
    if ($LASTEXITCODE -ne 0 -or $sdkVersions.Count -eq 0) { throw "The net$sdkMajor consumer requires an installed .NET $sdkMajor SDK." }
    $sdkVersion = $sdkVersions[0].Version.ToString()
    $sdkJson = @{ sdk = @{ version = $sdkVersion; rollForward = 'disable'; allowPrerelease = $false } } | ConvertTo-Json
    [IO.File]::WriteAllText((Join-Path $temporaryRoot 'global.json'), $sdkJson + "`n", [Text.UTF8Encoding]::new($false))
    # Alpine services targeting packs independently of its SDK. If the exact
    # bundled patch was replaced, use an installed newer pack of the same major
    # and minor in this isolated consumer only; never download packs from NuGet.
    $sdkRoot = Join-Path $sdkVersions[0].BasePath $sdkVersion
    $dotnetRoot = Split-Path -Parent $sdkVersions[0].BasePath
    [xml]$bundled = Get-Content -LiteralPath (Join-Path $sdkRoot 'Microsoft.NETCoreSdk.BundledVersions.props') -Raw
    $overrides = [Collections.Generic.List[string]]::new()
    foreach ($reference in @($bundled.Project.ItemGroup.KnownFrameworkReference | Where-Object {
                $_.TargetFramework -ceq $ConsumerTargetFramework -and $_.Include -in @('Microsoft.NETCore.App', 'Microsoft.AspNetCore.App')
            })) {
        $packRoot = Join-Path $dotnetRoot "packs/$($reference.TargetingPackName)"
        $expectedVersion = [version]$reference.TargetingPackVersion
        if (Test-Path -LiteralPath (Join-Path $packRoot $expectedVersion.ToString()) -PathType Container) { continue }
        $installed = @(Get-ChildItem -LiteralPath $packRoot -Directory | ForEach-Object {
            $packVersion = $null
            if ([version]::TryParse($_.Name, [ref]$packVersion) -and $packVersion.Major -eq $expectedVersion.Major -and
                $packVersion.Minor -eq $expectedVersion.Minor -and $packVersion -ge $expectedVersion) { $packVersion }
        } | Sort-Object -Descending)
        if ($installed.Count -eq 0) { throw "No compatible installed targeting pack for $($reference.TargetingPackName) $expectedVersion." }
        $packVersion = $installed[0].ToString()
        $overrides.Add("<KnownFrameworkReference Update=`"$($reference.Include)`"><TargetingPackVersion Condition=`"'%(KnownFrameworkReference.TargetFramework)' == '$ConsumerTargetFramework'`">$packVersion</TargetingPackVersion></KnownFrameworkReference>")
        Write-Host "LIFECYCLE_REFRESH_CONSUMER_TARGETING_PACK framework=$ConsumerTargetFramework pack=$($reference.TargetingPackName) bundled=$expectedVersion installed=$packVersion"
    }
    if ($overrides.Count -gt 0) {
        $buildTargetsPath = Join-Path $temporaryRoot 'Directory.Build.targets'
        [IO.File]::WriteAllText($buildTargetsPath, "<Project><ItemGroup>`n$($overrides -join "`n")`n</ItemGroup></Project>`n", [Text.UTF8Encoding]::new($false))
        [Environment]::SetEnvironmentVariable('DirectoryBuildTargetsPath', $buildTargetsPath)
    }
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
    Push-Location -LiteralPath $temporaryRoot
    try {
        Write-Host "LIFECYCLE_REFRESH_CONSUMER_SDK framework=$ConsumerTargetFramework sdk=$sdkVersion"
        & (Join-Path $repo 'scripts/Test-GitHubPackConsumerRestoreSurface.ps1') @arguments
        if ($LASTEXITCODE -ne 0) { throw 'Lifecycle-refresh package consumer failed.' }
    }
    finally { Pop-Location }
}
finally {
    [Environment]::SetEnvironmentVariable('DirectoryBuildTargetsPath', $previousBuildTargetsPath)
    if (Test-Path -LiteralPath $temporaryRoot) { [IO.Directory]::Delete($temporaryRoot, $true) }
}
