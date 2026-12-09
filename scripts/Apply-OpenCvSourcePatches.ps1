param(
    [Parameter(Mandatory = $true)]
    [string]$OpenCvSourceDir,
    [string]$OpenCvVersion = "5.1.0"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..")).Path
$sourceDir = (Resolve-Path -LiteralPath $OpenCvSourceDir).Path
$patchRelativePath = "packaging/runtime/patches/opencv-$OpenCvVersion-photo-ccm-instance-color-space.patch"
$patchPath = Join-Path $repoRoot $patchRelativePath
$targetRelativePath = "modules/photo/src/ccm/ccm.cpp"
$targetPath = Join-Path $sourceDir $targetRelativePath

if ($OpenCvVersion -notin @("5.0.0", "5.1.0")) {
    throw "The audited photo CCM source patch is only defined for OpenCV 5.0.0 and 5.1.0, not '$OpenCvVersion'."
}
if (-not (Test-Path -LiteralPath $patchPath -PathType Leaf)) {
    throw "OpenCV source patch was not found: $patchPath"
}
if (-not (Test-Path -LiteralPath $targetPath -PathType Leaf)) {
    throw "OpenCV photo CCM source file was not found: $targetPath"
}

$text = [System.IO.File]::ReadAllText($targetPath)
$original = "    RGBBase_& cs;"
$patched = "    RGBBase_ cs;"
$originalCount = ([regex]::Matches($text, [regex]::Escape($original))).Count
$patchedCount = ([regex]::Matches($text, [regex]::Escape($patched))).Count

if ($originalCount -eq 1 -and $patchedCount -eq 0) {
    $applyPhoto = $true
}
elseif ($originalCount -eq 0 -and $patchedCount -eq 1) {
    # Idempotent for a source tree reused by a local build or a workflow retry.
    $applyPhoto = $false
}
else {
    throw "OpenCV photo CCM source patch precondition failed: original=$originalCount patched=$patchedCount."
}

# Stage every security change before writing any original input. A bad libpng
# input must not leave an otherwise valid Protobuf/photo tree partially patched.
$securityEvidence = $null
$libPngEvidence = $null
if ($OpenCvVersion -eq '5.1.0') {
    $staging = Join-Path ([IO.Path]::GetTempPath()) ('opencv-source-patches-' + [Guid]::NewGuid().ToString('N'))
    $securityTargets = @('3rdparty/protobuf/src/google/protobuf/extension_set_inl.h',
        '3rdparty/protobuf/src/google/protobuf/wire_format.cc', '3rdparty/protobuf/src/google/protobuf/wire_format_lite.h',
        '3rdparty/protobuf/src/google/protobuf/stubs/common.h', '3rdparty/libpng/png.h', '3rdparty/libpng/pngrutil.c')
    $savedInputs = @{}
    try {
        foreach ($name in $securityTargets) {
            $file = Join-Path $sourceDir $name
            $savedInputs[$name] = [IO.File]::ReadAllBytes($file)
            $copy = Join-Path $staging $name
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($copy))
            [IO.File]::WriteAllBytes($copy, $savedInputs[$name])
        }
        $securityEvidence = & (Join-Path $PSScriptRoot 'Apply-Protobuf51SecurityPatch.ps1') `
            -OpenCvSourceDir $staging -OpenCvVersion $OpenCvVersion | ConvertFrom-Json
        $libPngEvidence = & (Join-Path $PSScriptRoot 'Apply-LibPng51StreamPatch.ps1') `
            -OpenCvSourceDir $staging -OpenCvVersion $OpenCvVersion | ConvertFrom-Json
        $savedInputs[$targetRelativePath] = [IO.File]::ReadAllBytes($targetPath)
        try {
            foreach ($name in $securityTargets) { [IO.File]::WriteAllBytes((Join-Path $sourceDir $name), [IO.File]::ReadAllBytes((Join-Path $staging $name))) }
            if ($applyPhoto) { [IO.File]::WriteAllText($targetPath, $text.Replace($original, $patched), [Text.UTF8Encoding]::new($false)) }
        }
        catch {
            foreach ($name in $savedInputs.Keys) { [IO.File]::WriteAllBytes((Join-Path $sourceDir $name), $savedInputs[$name]) }
            throw
        }
    }
    finally {
        $resolved = [IO.Path]::GetFullPath($staging)
        $parent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
        if (-not $resolved.StartsWith($parent, [StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($resolved) -notmatch '^opencv-source-patches-[a-f0-9]{32}$') { throw 'Unsafe source staging cleanup.' }
        if (Test-Path -LiteralPath $resolved) { Remove-Item -LiteralPath $resolved -Recurse -Force }
    }
}
elseif ($applyPhoto) {
    $text = $text.Replace($original, $patched)
    [System.IO.File]::WriteAllText($targetPath, $text, [System.Text.UTF8Encoding]::new($false))
}

$finalText = [System.IO.File]::ReadAllText($targetPath)
if (([regex]::Matches($finalText, [regex]::Escape($original))).Count -ne 0 -or
    ([regex]::Matches($finalText, [regex]::Escape($patched))).Count -ne 1) {
    throw "OpenCV photo CCM source patch verification failed: $targetRelativePath"
}

$patchSha256 = (Get-FileHash -LiteralPath $patchPath -Algorithm SHA256).Hash
$evidence = [ordered]@{
    Path = $patchRelativePath
    Sha256 = $patchSha256
    Target = $targetRelativePath
    Reason = "keep ColorCorrectionModel color-space state per instance"
}
Write-Host "OPENCV_SOURCE_PATCH_OK path=$patchRelativePath sha256=$patchSha256 target=$targetRelativePath"
# Emit one JSON value last for both PowerShell pipelines and shell tail -n 1.
if ($null -ne $securityEvidence) {
    ConvertTo-Json -InputObject @($evidence, $securityEvidence, $libPngEvidence) -Depth 8 -Compress
}
else {
    $evidence | ConvertTo-Json -Compress
}
