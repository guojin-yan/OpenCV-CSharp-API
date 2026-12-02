param(
    [Parameter(Mandatory)][string]$RepositoryRoot,
    [Parameter(Mandatory)][ValidatePattern('^10\.0\.\d+$')][string]$ActualHostDotNetVersion
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
if ((& git -C $repo rev-parse HEAD) -cne '0511a204b3a67bff8199732a462f02a1e7deb551') { throw 'Native producer commit differs.' }
$workspace = Split-Path $repo -Parent
$inputRoot = Join-Path $repo 'artifacts/lifecycle-refresh-runtime-inputs/alpine.3.23-x64-full'
$provenancePath = Join-Path $inputRoot 'runtime-input.provenance.json'
$originalPath = Join-Path $workspace 'alpine-original-runtime-input.provenance.json'
$correctionPath = Join-Path $workspace 'alpine-host-sdk-metadata-correction.json'
if ((Test-Path -LiteralPath $originalPath) -or (Test-Path -LiteralPath $correctionPath)) { throw 'Preserve the previous metadata correction.' }
$originalBytes = [IO.File]::ReadAllBytes($provenancePath)
$original = [Text.Encoding]::UTF8.GetString($originalBytes) | ConvertFrom-Json
if ($original.DotNetVersion -cne '10.0.302' -or $ActualHostDotNetVersion -cne '10.0.401') { throw 'Expected the measured stale orchestration SDK field and actual packing SDK.' }
function Get-NativeInventory {
    @(foreach ($name in @('native-wrapper', 'opencv-runtime')) {
        Get-ChildItem -LiteralPath (Join-Path $inputRoot $name) -File | Sort-Object Name -CaseSensitive | ForEach-Object {
            [ordered]@{ path = "$name/$($_.Name)"; bytes = [IO.File]::ReadAllBytes($_.FullName).Length; sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() }
        }
    })
}
$before = @(Get-NativeInventory)
if ($before.Count -ne 52) { throw 'Expected all 52 original native files.' }
[IO.File]::WriteAllBytes($originalPath, $originalBytes)
$generator = Join-Path $repo 'scripts/New-RuntimeInputArtifact.ps1'
$parameters = (Get-Command $generator).Parameters
$arguments = @{}
foreach ($property in $original.PSObject.Properties) {
    if ($parameters.ContainsKey($property.Name)) { $arguments[$property.Name] = $property.Value }
}
foreach ($property in $original.InputRoots.PSObject.Properties) { $arguments[$property.Name] = $property.Value }
$arguments['DotNetVersion'] = $ActualHostDotNetVersion
$arguments['OutputRoot'] = 'artifacts/lifecycle-refresh-runtime-inputs'
$arguments['RuntimePackageMatrix'] = 'packaging/runtime/runtime-lifecycle-refresh-matrix.json'
& $generator @arguments
$correctedBytes = [IO.File]::ReadAllBytes($provenancePath)
$corrected = [Text.Encoding]::UTF8.GetString($correctedBytes) | ConvertFrom-Json
$original.DotNetVersion = $ActualHostDotNetVersion
if (($original | ConvertTo-Json -Depth 20 -Compress) -cne ($corrected | ConvertTo-Json -Depth 20 -Compress)) { throw 'Provenance changed beyond the single SDK metadata field.' }
$after = @(Get-NativeInventory)
if (($before | ConvertTo-Json -Depth 5 -Compress) -cne ($after | ConvertTo-Json -Depth 5 -Compress)) { throw 'Native file bytes changed during metadata reissue.' }
function Get-Sha256([byte[]]$Bytes) { [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant() }
$record = [ordered]@{
    schemaVersion = 1
    status = 'verified-host-sdk-metadata-only-correction'
    reason = 'The local launch helper supplied a stale orchestration SDK string; native compilation itself uses CMake and C/C++.'
    field = 'DotNetVersion'
    originalValue = '10.0.302'
    correctedValue = $ActualHostDotNetVersion
    originalProvenanceSha256 = Get-Sha256 $originalBytes
    correctedProvenanceSha256 = Get-Sha256 $correctedBytes
    nativeFiles = $after
    nativeBytesUnchanged = $true
}
[IO.File]::WriteAllText($correctionPath, (($record | ConvertTo-Json -Depth 6) + "`n"), [Text.UTF8Encoding]::new($false))
Write-Host 'ALPINE_HOST_SDK_METADATA_CORRECTED original=10.0.302 actual=10.0.401 native_files=52 unchanged=true'
