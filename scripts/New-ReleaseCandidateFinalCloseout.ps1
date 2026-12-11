[CmdletBinding()]
param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path,
    [string]$OutputPath = "",
    [switch]$Check
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
. (Join-Path $repo 'scripts/DnnClassification51Closeout.Common.ps1')
. (Join-Path $repo 'scripts/DnnSegmentation51Closeout.Common.ps1')
. (Join-Path $repo 'scripts/DnnDetection51Closeout.Common.ps1')
$canonicalRecordRelativePath = "packaging/release/local-release-candidate-closeout.json"
if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $OutputPath = Join-Path $repo ($canonicalRecordRelativePath -replace '/', [IO.Path]::DirectorySeparatorChar)
}
$OutputPath = [IO.Path]::GetFullPath($OutputPath)

$textExtensions = @(
    ".base64", ".c", ".cc", ".cpp", ".cs", ".cmake", ".csproj", ".h", ".hpp", ".json", ".md", ".props", ".ps1", ".py", ".slnx", ".targets", ".txt", ".yml", ".yaml", ".xml"
)
$textFileNames = @("CMakeLists.txt", ".gitignore", "global.json")

function Normalize-Text {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    return (($Text -replace "`r`n", "`n") -replace "`r", "`n").TrimEnd() + "`n"
}

function Get-Sha256Bytes {
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes)

    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Get-OrdinalSortedObjects {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Values,
        [Parameter(Mandatory)][string]$Property
    )

    $copy = [object[]]$Values.Clone()
    $keys = [string[]]@($copy | ForEach-Object { [string]$_.$Property })
    [Array]::Sort[string, object]($keys, $copy, [StringComparer]::Ordinal)
    return $copy
}

function Get-LogicalFileRecord {
    param([Parameter(Mandatory)][string]$RelativePath)

    $normalizedPath = $RelativePath.Replace("\", "/")
    $absolutePath = Join-Path $repo ($normalizedPath -replace '/', [IO.Path]::DirectorySeparatorChar)
    if (-not (Test-Path -LiteralPath $absolutePath -PathType Leaf)) {
        throw "Source-set file is missing: $normalizedPath"
    }

    $extension = [IO.Path]::GetExtension($absolutePath).ToLowerInvariant()
    $name = [IO.Path]::GetFileName($absolutePath)
    if ($extension -in $textExtensions -or $name -in $textFileNames) {
        $logicalBytes = [Text.UTF8Encoding]::new($false).GetBytes(
            (Normalize-Text ([IO.File]::ReadAllText($absolutePath))))
    }
    else {
        $logicalBytes = [IO.File]::ReadAllBytes($absolutePath)
    }

    [pscustomobject]@{
        Path = $normalizedPath
        Length = $logicalBytes.Length
        Sha256 = Get-Sha256Bytes -Bytes $logicalBytes
    }
}

function Get-SourceSet {
    $paths = @(& git -C $repo ls-files --cached --others --exclude-standard)
    if ($LASTEXITCODE -ne 0) {
        throw "git ls-files failed while creating the release closeout source set."
    }

    $paths = @($paths | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
    $records = [System.Collections.Generic.List[object]]::new()
    foreach ($path in $paths) {
        $normalizedPath = $path.Replace("\", "/")
        if ($normalizedPath -eq $canonicalRecordRelativePath) {
            continue
        }
        $records.Add((Get-LogicalFileRecord -RelativePath $normalizedPath))
    }

    $sorted = @(Get-OrdinalSortedObjects -Values $records.ToArray() -Property "Path")
    $digestLines = @($sorted | ForEach-Object { "$($_.Path)|$($_.Length)|$($_.Sha256)" })
    $digest = Get-Sha256Bytes -Bytes ([Text.UTF8Encoding]::new($false).GetBytes((($digestLines -join "`n") + "`n")))
    [pscustomobject]@{
        FileCount = $sorted.Count
        Sha256 = $digest
        Files = $sorted
    }
}

function Get-FileEvidence {
    param([Parameter(Mandatory)][string]$RelativePath)

    $logicalRecord = Get-LogicalFileRecord -RelativePath $RelativePath
    return [pscustomobject]@{
        Path = $logicalRecord.Path
        Sha256 = $logicalRecord.Sha256
        Length = $logicalRecord.Length
    }
}

function Get-Record {
    $sourceSet = Get-SourceSet
    $nativeLibFuzzerEvidencePath = Join-Path $repo 'packaging/codec/codec-native-libfuzzer-5.1.0-evidence.json'
    $nativeLibFuzzerArchivePath = Join-Path $repo 'packaging/codec/codec-native-libfuzzer-5.1.0/evidence.zip'
    $nativeLibFuzzerEvidenceExists = Test-Path -LiteralPath $nativeLibFuzzerEvidencePath -PathType Leaf
    $nativeLibFuzzerArchiveExists = Test-Path -LiteralPath $nativeLibFuzzerArchivePath -PathType Leaf
    if ($nativeLibFuzzerEvidenceExists -ne $nativeLibFuzzerArchiveExists) {
        throw 'OpenCV 5.1 native libFuzzer receipt and raw evidence archive must be present together.'
    }
    $nativeLibFuzzerEvidenceValid = $false
    if ($nativeLibFuzzerEvidenceExists) {
        & (Join-Path $repo 'scripts/Test-CodecNativeLibfuzzerEvidence.ps1') -RepositoryRoot $repo
        $nativeLibFuzzerEvidenceValid = $true
    }
    $support = Get-Content -LiteralPath (Join-Path $repo "packaging/runtime/runtime-support-contract.json") -Raw | ConvertFrom-Json
    $matrixPath = Join-Path $repo "packaging/runtime/runtime-package-matrix.json"
    $matrix = Get-Content -LiteralPath $matrixPath -Raw | ConvertFrom-Json
    $lifecycleRefreshMatrixPath = Join-Path $repo "packaging/runtime/runtime-lifecycle-refresh-matrix.json"
    $lifecycleRefreshMatrix = Get-Content -LiteralPath $lifecycleRefreshMatrixPath -Raw | ConvertFrom-Json
    $summary = Get-Content -LiteralPath (Join-Path $repo "compatibility/managed-public-api-summary.json") -Raw | ConvertFrom-Json
    $gapInventory = Get-Content -LiteralPath (Join-Path $repo "compatibility/api-gap-inventory.json") -Raw | ConvertFrom-Json
    $bindingSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/native-managed-binding-summary.json") -Raw | ConvertFrom-Json
    $spanFamily = Get-Content -LiteralPath (Join-Path $repo "compatibility/imgproc-point-set-span-family.json") -Raw | ConvertFrom-Json
    $imgProcSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/imgproc-upstream-summary.json") -Raw | ConvertFrom-Json
    $imgCodecsSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/imgcodecs-upstream-summary.json") -Raw | ConvertFrom-Json
    $videoIOSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/videoio-upstream-summary.json") -Raw | ConvertFrom-Json
    $videoIORegistry = Get-Content -LiteralPath (Join-Path $repo "compatibility/videoio-registry-surface.json") -Raw | ConvertFrom-Json
    $calib3DSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/calib3d-upstream-summary.json") -Raw | ConvertFrom-Json
    $coreSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/core-upstream-summary.json") -Raw | ConvertFrom-Json
    $dnnSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/dnn-upstream-summary.json") -Raw | ConvertFrom-Json
    $refresh51Summary = Get-Content -LiteralPath (Join-Path $repo "compatibility/opencv-5.1.0/upstream-map-refresh-summary.json") -Raw | ConvertFrom-Json
    $dnnSuperresRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/dnn_superres-upstream-raw.json") -Raw | ConvertFrom-Json
    $dnnSuperresSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/dnn_superres-upstream-summary.json") -Raw | ConvertFrom-Json
    $dnnObjDetectRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/dnn_objdetect-upstream-raw.json") -Raw | ConvertFrom-Json
    $dnnObjDetectSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/dnn_objdetect-upstream-summary.json") -Raw | ConvertFrom-Json
    $ccalibRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/ccalib-upstream-raw.json") -Raw | ConvertFrom-Json
    $ccalibSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/ccalib-upstream-summary.json") -Raw | ConvertFrom-Json
    $superresRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/superres-upstream-raw.json") -Raw | ConvertFrom-Json
    $superresSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/superres-upstream-summary.json") -Raw | ConvertFrom-Json
    $juliaRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/julia-upstream-raw.json") -Raw | ConvertFrom-Json
    $juliaSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/julia-upstream-summary.json") -Raw | ConvertFrom-Json
    $rgbdRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/rgbd-upstream-raw.json") -Raw | ConvertFrom-Json
    $rgbdSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/rgbd-upstream-summary.json") -Raw | ConvertFrom-Json
    $cudaarithmRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/cudaarithm-upstream-raw.json") -Raw | ConvertFrom-Json
    $cudaarithmSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/cudaarithm-upstream-summary.json") -Raw | ConvertFrom-Json
    $cudabgsegmRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/cudabgsegm-upstream-raw.json") -Raw | ConvertFrom-Json
    $cudabgsegmSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/cudabgsegm-upstream-summary.json") -Raw | ConvertFrom-Json
    $cudafiltersRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/cudafilters-upstream-raw.json") -Raw | ConvertFrom-Json
    $cudafiltersSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/cudafilters-upstream-summary.json") -Raw | ConvertFrom-Json
    $cudaimgprocRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/cudaimgproc-upstream-raw.json") -Raw | ConvertFrom-Json
    $cudaimgprocSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/cudaimgproc-upstream-summary.json") -Raw | ConvertFrom-Json
    $cudacodecRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/cudacodec-upstream-raw.json") -Raw | ConvertFrom-Json
    $cudacodecSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/cudacodec-upstream-summary.json") -Raw | ConvertFrom-Json
    $cudawarpingRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/cudawarping-upstream-raw.json") -Raw | ConvertFrom-Json
    $cudawarpingSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/cudawarping-upstream-summary.json") -Raw | ConvertFrom-Json
    $wechatQRCodeRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/wechat_qrcode-upstream-raw.json") -Raw | ConvertFrom-Json
    $wechatQRCodeSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/wechat_qrcode-upstream-summary.json") -Raw | ConvertFrom-Json
    $cnn3DObjRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/cnn_3dobj-upstream-raw.json") -Raw | ConvertFrom-Json
    $cnn3DObjSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/cnn_3dobj-upstream-summary.json") -Raw | ConvertFrom-Json
    $signalRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/signal-upstream-raw.json") -Raw | ConvertFrom-Json
    $signalSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/signal-upstream-summary.json") -Raw | ConvertFrom-Json
    $dpmRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/dpm-upstream-raw.json") -Raw | ConvertFrom-Json
    $dpmSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/dpm-upstream-summary.json") -Raw | ConvertFrom-Json
    $hdfRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/hdf-upstream-raw.json") -Raw | ConvertFrom-Json
    $hdfSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/hdf-upstream-summary.json") -Raw | ConvertFrom-Json
    $textRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/text-upstream-raw.json") -Raw | ConvertFrom-Json
    $textSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/text-upstream-summary.json") -Raw | ConvertFrom-Json
    $featuresSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/features-upstream-summary.json") -Raw | ConvertFrom-Json
    $highGuiSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/highgui-upstream-summary.json") -Raw | ConvertFrom-Json
    $objDetectSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/objdetect-upstream-summary.json") -Raw | ConvertFrom-Json
    $photoSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/photo-upstream-summary.json") -Raw | ConvertFrom-Json
    $mlSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/ml-upstream-summary.json") -Raw | ConvertFrom-Json
    $trackingSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/tracking-upstream-summary.json") -Raw | ConvertFrom-Json
    $stitchingSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/stitching-upstream-summary.json") -Raw | ConvertFrom-Json
    $videoSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/video-upstream-summary.json") -Raw | ConvertFrom-Json
    $surfaceMatchingSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/surface_matching-upstream-summary.json") -Raw | ConvertFrom-Json
    $regRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/reg-upstream-raw.json") -Raw | ConvertFrom-Json
    $regSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/reg-upstream-summary.json") -Raw | ConvertFrom-Json
    $xstereoRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/xstereo-upstream-raw.json") -Raw | ConvertFrom-Json
    $xstereoSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/xstereo-upstream-summary.json") -Raw | ConvertFrom-Json
    $ptcloudRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/ptcloud-upstream-raw.json") -Raw | ConvertFrom-Json
    $ptcloudSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/ptcloud-upstream-summary.json") -Raw | ConvertFrom-Json
    $xobjdetectRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/xobjdetect-upstream-raw.json") -Raw | ConvertFrom-Json
    $xobjdetectSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/xobjdetect-upstream-summary.json") -Raw | ConvertFrom-Json
    $xfeatures2dRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/xfeatures2d-upstream-raw.json") -Raw | ConvertFrom-Json
    $xfeatures2dSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/xfeatures2d-upstream-summary.json") -Raw | ConvertFrom-Json
    $videostabRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/videostab-upstream-raw.json") -Raw | ConvertFrom-Json
    $videostabSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/videostab-upstream-summary.json") -Raw | ConvertFrom-Json
    $datasetsRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/datasets-upstream-raw.json") -Raw | ConvertFrom-Json
    $datasetsSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/datasets-upstream-summary.json") -Raw | ConvertFrom-Json
    $vizRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/viz-upstream-raw.json") -Raw | ConvertFrom-Json
    $vizSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/viz-upstream-summary.json") -Raw | ConvertFrom-Json
    $ovisRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/ovis-upstream-raw.json") -Raw | ConvertFrom-Json
    $ovisSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/ovis-upstream-summary.json") -Raw | ConvertFrom-Json
    $fastcvRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/fastcv-upstream-raw.json") -Raw | ConvertFrom-Json
    $fastcvSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/fastcv-upstream-summary.json") -Raw | ConvertFrom-Json
    $cannopsRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/cannops-upstream-raw.json") -Raw | ConvertFrom-Json
    $cannopsSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/cannops-upstream-summary.json") -Raw | ConvertFrom-Json
    $sfmRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/sfm-upstream-raw.json") -Raw | ConvertFrom-Json
    $sfmSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/sfm-upstream-summary.json") -Raw | ConvertFrom-Json
    $cudevRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/cudev-upstream-raw.json") -Raw | ConvertFrom-Json
    $cudevSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/cudev-upstream-summary.json") -Raw | ConvertFrom-Json
    $matlabRaw = Get-Content -LiteralPath (Join-Path $repo "compatibility/matlab-upstream-raw.json") -Raw | ConvertFrom-Json
    $matlabSummary = Get-Content -LiteralPath (Join-Path $repo "compatibility/matlab-upstream-summary.json") -Raw | ConvertFrom-Json
    $evidencePaths = @(
        ".github/workflows/pack.yml",
        ".github/workflows/publish-nuget.yml",
        ".github/workflows/runtime-input.yml",
        "CHANGELOG.md",
        "CONTRIBUTING.md",
        "README.md",
        "README_cn.md",
        "compatibility/api-gap-inventory.json",
        "compatibility/upstream-map-catalog.json",
        "compatibility/upstream-map-catalog.schema.json",
        "compatibility/calib3d-implemented-families.json",
        "compatibility/calib3d-upstream-classifications.json",
        "compatibility/calib3d-upstream-map.txt",
        "compatibility/calib3d-upstream-raw.json",
        "compatibility/calib3d-upstream-summary.json",
        "compatibility/core-implemented-families.json",
        "compatibility/core-upstream-classifications.json",
        "compatibility/core-upstream-map.txt",
        "compatibility/core-upstream-raw.json",
        "compatibility/core-upstream-summary.json",
        "compatibility/dnn-implemented-families.json",
        "compatibility/dnn-upstream-classifications.json",
        "compatibility/dnn-upstream-map.txt",
        "compatibility/dnn-upstream-raw.json",
        "compatibility/dnn-upstream-summary.json",
        "compatibility/opencv-5.1.0/README.md",
        "compatibility/opencv-5.1.0/upstream-map-refresh-catalog.json",
        "compatibility/opencv-5.1.0/upstream-map-refresh-summary.json",
        "compatibility/opencv-5.1.0/core-upstream-raw.json",
        "compatibility/opencv-5.1.0/core-upstream-classifications.json",
        "compatibility/opencv-5.1.0/core-upstream-map.txt",
        "compatibility/opencv-5.1.0/core-upstream-summary.json",
        "compatibility/opencv-5.1.0/core-upstream-delta.json",
        "compatibility/opencv-5.1.0/core-implemented-families.json",
        "compatibility/opencv-5.1.0/imgproc-upstream-raw.json",
        "compatibility/opencv-5.1.0/imgproc-upstream-classifications.json",
        "compatibility/opencv-5.1.0/imgproc-upstream-map.txt",
        "compatibility/opencv-5.1.0/imgproc-upstream-summary.json",
        "compatibility/opencv-5.1.0/imgproc-upstream-delta.json",
        "compatibility/opencv-5.1.0/imgproc-implemented-families.json",
        "compatibility/opencv-5.1.0/imgcodecs-upstream-raw.json",
        "compatibility/opencv-5.1.0/imgcodecs-upstream-classifications.json",
        "compatibility/opencv-5.1.0/imgcodecs-upstream-map.txt",
        "compatibility/opencv-5.1.0/imgcodecs-upstream-summary.json",
        "compatibility/opencv-5.1.0/imgcodecs-upstream-delta.json",
        "compatibility/opencv-5.1.0/imgcodecs-implemented-families.json",
        "compatibility/opencv-5.1.0/calib3d-upstream-raw.json",
        "compatibility/opencv-5.1.0/calib3d-upstream-classifications.json",
        "compatibility/opencv-5.1.0/calib3d-upstream-map.txt",
        "compatibility/opencv-5.1.0/calib3d-upstream-summary.json",
        "compatibility/opencv-5.1.0/calib3d-upstream-delta.json",
        "compatibility/opencv-5.1.0/calib3d-implemented-families.json",
        "docs/articles/calibration-5.1-migration.md",
        "src/OpenCvSharp/Calib3D/CalibrationFlags.cs",
        "src/OpenCvSharp/Features2D/BFMatcher.cs",
        "tests/OpenCvSharp.Tests/Calib3D/CalibrationFlags51Tests.cs",
        "tests/OpenCvSharp.Tests/Features2D/BFMatcherTests.cs",
        "compatibility/opencv-5.1.0/features-upstream-raw.json",
        "compatibility/opencv-5.1.0/features-upstream-classifications.json",
        "compatibility/opencv-5.1.0/features-upstream-map.txt",
        "compatibility/opencv-5.1.0/features-upstream-summary.json",
        "compatibility/opencv-5.1.0/features-upstream-delta.json",
        "compatibility/opencv-5.1.0/features-implemented-families.json",
        "compatibility/opencv-5.1.0/highgui-upstream-raw.json",
        "compatibility/opencv-5.1.0/highgui-upstream-classifications.json",
        "compatibility/opencv-5.1.0/highgui-upstream-map.txt",
        "compatibility/opencv-5.1.0/highgui-upstream-summary.json",
        "compatibility/opencv-5.1.0/highgui-upstream-delta.json",
        "compatibility/opencv-5.1.0/highgui-implemented-families.json",
        "compatibility/opencv-5.1.0/ml-upstream-raw.json",
        "compatibility/opencv-5.1.0/ml-upstream-classifications.json",
        "compatibility/opencv-5.1.0/ml-upstream-map.txt",
        "compatibility/opencv-5.1.0/ml-upstream-summary.json",
        "compatibility/opencv-5.1.0/ml-upstream-delta.json",
        "compatibility/opencv-5.1.0/ml-implemented-families.json",
        "compatibility/opencv-5.1.0/objdetect-upstream-raw.json",
        "compatibility/opencv-5.1.0/objdetect-upstream-classifications.json",
        "compatibility/opencv-5.1.0/objdetect-upstream-map.txt",
        "compatibility/opencv-5.1.0/objdetect-upstream-summary.json",
        "compatibility/opencv-5.1.0/objdetect-upstream-delta.json",
        "compatibility/opencv-5.1.0/objdetect-implemented-families.json",
        "compatibility/opencv-5.1.0/photo-upstream-raw.json",
        "compatibility/opencv-5.1.0/photo-upstream-classifications.json",
        "compatibility/opencv-5.1.0/photo-upstream-map.txt",
        "compatibility/opencv-5.1.0/photo-upstream-summary.json",
        "compatibility/opencv-5.1.0/photo-upstream-delta.json",
        "compatibility/opencv-5.1.0/photo-implemented-families.json",
        "compatibility/opencv-5.1.0/stitching-upstream-raw.json",
        "compatibility/opencv-5.1.0/stitching-upstream-classifications.json",
        "compatibility/opencv-5.1.0/stitching-upstream-map.txt",
        "compatibility/opencv-5.1.0/stitching-upstream-summary.json",
        "compatibility/opencv-5.1.0/stitching-upstream-delta.json",
        "compatibility/opencv-5.1.0/stitching-implemented-families.json",
        "compatibility/opencv-5.1.0/tracking-upstream-raw.json",
        "compatibility/opencv-5.1.0/tracking-upstream-classifications.json",
        "compatibility/opencv-5.1.0/tracking-upstream-map.txt",
        "compatibility/opencv-5.1.0/tracking-upstream-summary.json",
        "compatibility/opencv-5.1.0/tracking-upstream-delta.json",
        "compatibility/opencv-5.1.0/tracking-implemented-families.json",
        "compatibility/opencv-5.1.0/video-upstream-raw.json",
        "compatibility/opencv-5.1.0/video-upstream-classifications.json",
        "compatibility/opencv-5.1.0/video-upstream-map.txt",
        "compatibility/opencv-5.1.0/video-upstream-summary.json",
        "compatibility/opencv-5.1.0/video-upstream-delta.json",
        "compatibility/opencv-5.1.0/video-implemented-families.json",
        "compatibility/opencv-5.1.0/videoio-upstream-raw.json",
        "compatibility/opencv-5.1.0/videoio-upstream-classifications.json",
        "compatibility/opencv-5.1.0/videoio-upstream-map.txt",
        "compatibility/opencv-5.1.0/videoio-upstream-summary.json",
        "compatibility/opencv-5.1.0/videoio-upstream-delta.json",
        "compatibility/opencv-5.1.0/videoio-implemented-families.json",
        "docs/articles/opencv-5.1-module-mapping.md",
        "compatibility/opencv-5.1.0/xphoto-upstream-raw.json",
        "compatibility/opencv-5.1.0/xphoto-upstream-classifications.json",
        "compatibility/opencv-5.1.0/xphoto-upstream-map.txt",
        "compatibility/opencv-5.1.0/xphoto-upstream-summary.json",
        "compatibility/opencv-5.1.0/xphoto-upstream-delta.json",
        "compatibility/opencv-5.1.0/xphoto-implemented-families.json",
        "compatibility/opencv-5.1.0/ximgproc-upstream-raw.json",
        "compatibility/opencv-5.1.0/ximgproc-upstream-classifications.json",
        "compatibility/opencv-5.1.0/ximgproc-upstream-map.txt",
        "compatibility/opencv-5.1.0/ximgproc-upstream-summary.json",
        "compatibility/opencv-5.1.0/ximgproc-upstream-delta.json",
        "compatibility/opencv-5.1.0/ximgproc-implemented-families.json",
        "compatibility/opencv-5.1.0/optflow-upstream-raw.json",
        "compatibility/opencv-5.1.0/optflow-upstream-classifications.json",
        "compatibility/opencv-5.1.0/optflow-upstream-map.txt",
        "compatibility/opencv-5.1.0/optflow-upstream-summary.json",
        "compatibility/opencv-5.1.0/optflow-upstream-delta.json",
        "compatibility/opencv-5.1.0/optflow-implemented-families.json",
        "compatibility/opencv-5.1.0/bgsegm-upstream-raw.json",
        "compatibility/opencv-5.1.0/bgsegm-upstream-classifications.json",
        "compatibility/opencv-5.1.0/bgsegm-upstream-map.txt",
        "compatibility/opencv-5.1.0/bgsegm-upstream-summary.json",
        "compatibility/opencv-5.1.0/bgsegm-upstream-delta.json",
        "compatibility/opencv-5.1.0/bgsegm-implemented-families.json",
        "compatibility/opencv-5.1.0/face-upstream-raw.json",
        "compatibility/opencv-5.1.0/face-upstream-classifications.json",
        "compatibility/opencv-5.1.0/face-upstream-map.txt",
        "compatibility/opencv-5.1.0/face-upstream-summary.json",
        "compatibility/opencv-5.1.0/face-upstream-delta.json",
        "compatibility/opencv-5.1.0/face-implemented-families.json",
        "compatibility/opencv-5.1.0/quality-upstream-raw.json",
        "compatibility/opencv-5.1.0/quality-upstream-classifications.json",
        "compatibility/opencv-5.1.0/quality-upstream-map.txt",
        "compatibility/opencv-5.1.0/quality-upstream-summary.json",
        "compatibility/opencv-5.1.0/quality-upstream-delta.json",
        "compatibility/opencv-5.1.0/quality-implemented-families.json",
        "compatibility/opencv-5.1.0/img_hash-upstream-raw.json",
        "compatibility/opencv-5.1.0/img_hash-upstream-classifications.json",
        "compatibility/opencv-5.1.0/img_hash-upstream-map.txt",
        "compatibility/opencv-5.1.0/img_hash-upstream-summary.json",
        "compatibility/opencv-5.1.0/img_hash-upstream-delta.json",
        "compatibility/opencv-5.1.0/img_hash-implemented-families.json",
        "compatibility/opencv-5.1.0/line_descriptor-upstream-raw.json",
        "compatibility/opencv-5.1.0/line_descriptor-upstream-classifications.json",
        "compatibility/opencv-5.1.0/line_descriptor-upstream-map.txt",
        "compatibility/opencv-5.1.0/line_descriptor-upstream-summary.json",
        "compatibility/opencv-5.1.0/line_descriptor-upstream-delta.json",
        "compatibility/opencv-5.1.0/line_descriptor-implemented-families.json",
        "docs/articles/opencv-5.1-contrib-mapping.md",
        "compatibility/opencv-5.1.0/freetype-upstream-raw.json",
        "compatibility/opencv-5.1.0/freetype-upstream-classifications.json",
        "compatibility/opencv-5.1.0/freetype-upstream-map.txt",
        "compatibility/opencv-5.1.0/freetype-upstream-summary.json",
        "compatibility/opencv-5.1.0/freetype-upstream-delta.json",
        "compatibility/opencv-5.1.0/freetype-implemented-families.json",
        "compatibility/opencv-5.1.0/alphamat-upstream-raw.json",
        "compatibility/opencv-5.1.0/alphamat-upstream-classifications.json",
        "compatibility/opencv-5.1.0/alphamat-upstream-map.txt",
        "compatibility/opencv-5.1.0/alphamat-upstream-summary.json",
        "compatibility/opencv-5.1.0/alphamat-upstream-delta.json",
        "compatibility/opencv-5.1.0/alphamat-implemented-families.json",
        "compatibility/opencv-5.1.0/intensity_transform-upstream-raw.json",
        "compatibility/opencv-5.1.0/intensity_transform-upstream-classifications.json",
        "compatibility/opencv-5.1.0/intensity_transform-upstream-map.txt",
        "compatibility/opencv-5.1.0/intensity_transform-upstream-summary.json",
        "compatibility/opencv-5.1.0/intensity_transform-upstream-delta.json",
        "compatibility/opencv-5.1.0/intensity_transform-implemented-families.json",
        "compatibility/opencv-5.1.0/plot-upstream-raw.json",
        "compatibility/opencv-5.1.0/plot-upstream-classifications.json",
        "compatibility/opencv-5.1.0/plot-upstream-map.txt",
        "compatibility/opencv-5.1.0/plot-upstream-summary.json",
        "compatibility/opencv-5.1.0/plot-upstream-delta.json",
        "compatibility/opencv-5.1.0/plot-implemented-families.json",
        "compatibility/opencv-5.1.0/bioinspired-upstream-raw.json",
        "compatibility/opencv-5.1.0/bioinspired-upstream-classifications.json",
        "compatibility/opencv-5.1.0/bioinspired-upstream-map.txt",
        "compatibility/opencv-5.1.0/bioinspired-upstream-summary.json",
        "compatibility/opencv-5.1.0/bioinspired-upstream-delta.json",
        "compatibility/opencv-5.1.0/bioinspired-implemented-families.json",
        "compatibility/opencv-5.1.0/phase_unwrapping-upstream-raw.json",
        "compatibility/opencv-5.1.0/phase_unwrapping-upstream-classifications.json",
        "compatibility/opencv-5.1.0/phase_unwrapping-upstream-map.txt",
        "compatibility/opencv-5.1.0/phase_unwrapping-upstream-summary.json",
        "compatibility/opencv-5.1.0/phase_unwrapping-upstream-delta.json",
        "compatibility/opencv-5.1.0/phase_unwrapping-implemented-families.json",
        "compatibility/opencv-5.1.0/hfs-upstream-raw.json",
        "compatibility/opencv-5.1.0/hfs-upstream-classifications.json",
        "compatibility/opencv-5.1.0/hfs-upstream-map.txt",
        "compatibility/opencv-5.1.0/hfs-upstream-summary.json",
        "compatibility/opencv-5.1.0/hfs-upstream-delta.json",
        "compatibility/opencv-5.1.0/hfs-implemented-families.json",
        "compatibility/opencv-5.1.0/fuzzy-upstream-raw.json",
        "compatibility/opencv-5.1.0/fuzzy-upstream-classifications.json",
        "compatibility/opencv-5.1.0/fuzzy-upstream-map.txt",
        "compatibility/opencv-5.1.0/fuzzy-upstream-summary.json",
        "compatibility/opencv-5.1.0/fuzzy-upstream-delta.json",
        "compatibility/opencv-5.1.0/fuzzy-implemented-families.json",
        "compatibility/opencv-5.1.0/rapid-upstream-raw.json",
        "compatibility/opencv-5.1.0/rapid-upstream-classifications.json",
        "compatibility/opencv-5.1.0/rapid-upstream-map.txt",
        "compatibility/opencv-5.1.0/rapid-upstream-summary.json",
        "compatibility/opencv-5.1.0/rapid-upstream-delta.json",
        "compatibility/opencv-5.1.0/rapid-implemented-families.json",
        "compatibility/opencv-5.1.0/shape-upstream-raw.json",
        "compatibility/opencv-5.1.0/shape-upstream-classifications.json",
        "compatibility/opencv-5.1.0/shape-upstream-map.txt",
        "compatibility/opencv-5.1.0/shape-upstream-summary.json",
        "compatibility/opencv-5.1.0/shape-upstream-delta.json",
        "compatibility/opencv-5.1.0/shape-implemented-families.json",
        "compatibility/opencv-5.1.0/structured_light-upstream-raw.json",
        "compatibility/opencv-5.1.0/structured_light-upstream-classifications.json",
        "compatibility/opencv-5.1.0/structured_light-upstream-map.txt",
        "compatibility/opencv-5.1.0/structured_light-upstream-summary.json",
        "compatibility/opencv-5.1.0/structured_light-upstream-delta.json",
        "compatibility/opencv-5.1.0/structured_light-implemented-families.json",
        "compatibility/opencv-5.1.0/saliency-upstream-raw.json",
        "compatibility/opencv-5.1.0/saliency-upstream-classifications.json",
        "compatibility/opencv-5.1.0/saliency-upstream-map.txt",
        "compatibility/opencv-5.1.0/saliency-upstream-summary.json",
        "compatibility/opencv-5.1.0/saliency-upstream-delta.json",
        "compatibility/opencv-5.1.0/saliency-implemented-families.json",
        "compatibility/opencv-5.1.0/surface_matching-upstream-raw.json",
        "compatibility/opencv-5.1.0/surface_matching-upstream-classifications.json",
        "compatibility/opencv-5.1.0/surface_matching-upstream-map.txt",
        "compatibility/opencv-5.1.0/surface_matching-upstream-summary.json",
        "compatibility/opencv-5.1.0/surface_matching-upstream-delta.json",
        "compatibility/opencv-5.1.0/surface_matching-implemented-families.json",
        "compatibility/opencv-5.1.0/reg-upstream-raw.json",
        "compatibility/opencv-5.1.0/reg-upstream-classifications.json",
        "compatibility/opencv-5.1.0/reg-upstream-map.txt",
        "compatibility/opencv-5.1.0/reg-upstream-summary.json",
        "compatibility/opencv-5.1.0/reg-upstream-delta.json",
        "compatibility/opencv-5.1.0/reg-implemented-families.json",
        "docs/articles/opencv-5.1-image-geometry-mapping.md",
        "compatibility/opencv-5.1.0/xstereo-upstream-raw.json",
        "compatibility/opencv-5.1.0/xstereo-upstream-classifications.json",
        "compatibility/opencv-5.1.0/xstereo-upstream-map.txt",
        "compatibility/opencv-5.1.0/xstereo-upstream-summary.json",
        "compatibility/opencv-5.1.0/xstereo-upstream-delta.json",
        "compatibility/opencv-5.1.0/xstereo-implemented-families.json",
        "compatibility/opencv-5.1.0/ptcloud-upstream-raw.json",
        "compatibility/opencv-5.1.0/ptcloud-upstream-classifications.json",
        "compatibility/opencv-5.1.0/ptcloud-upstream-map.txt",
        "compatibility/opencv-5.1.0/ptcloud-upstream-summary.json",
        "compatibility/opencv-5.1.0/ptcloud-upstream-delta.json",
        "compatibility/opencv-5.1.0/ptcloud-implemented-families.json",
        "compatibility/opencv-5.1.0/xobjdetect-upstream-raw.json",
        "compatibility/opencv-5.1.0/xobjdetect-upstream-classifications.json",
        "compatibility/opencv-5.1.0/xobjdetect-upstream-map.txt",
        "compatibility/opencv-5.1.0/xobjdetect-upstream-summary.json",
        "compatibility/opencv-5.1.0/xobjdetect-upstream-delta.json",
        "compatibility/opencv-5.1.0/xobjdetect-implemented-families.json",
        "compatibility/opencv-5.1.0/wechat_qrcode-upstream-raw.json",
        "compatibility/opencv-5.1.0/wechat_qrcode-upstream-classifications.json",
        "compatibility/opencv-5.1.0/wechat_qrcode-upstream-map.txt",
        "compatibility/opencv-5.1.0/wechat_qrcode-upstream-summary.json",
        "compatibility/opencv-5.1.0/wechat_qrcode-upstream-delta.json",
        "compatibility/opencv-5.1.0/wechat_qrcode-implemented-families.json",
        "compatibility/opencv-5.1.0/dnn_superres-upstream-raw.json",
        "compatibility/opencv-5.1.0/dnn_superres-upstream-classifications.json",
        "compatibility/opencv-5.1.0/dnn_superres-upstream-map.txt",
        "compatibility/opencv-5.1.0/dnn_superres-upstream-summary.json",
        "compatibility/opencv-5.1.0/dnn_superres-upstream-delta.json",
        "compatibility/opencv-5.1.0/dnn_superres-implemented-families.json",
        "compatibility/opencv-5.1.0/cnn_3dobj-upstream-raw.json",
        "compatibility/opencv-5.1.0/cnn_3dobj-upstream-classifications.json",
        "compatibility/opencv-5.1.0/cnn_3dobj-upstream-map.txt",
        "compatibility/opencv-5.1.0/cnn_3dobj-upstream-summary.json",
        "compatibility/opencv-5.1.0/cnn_3dobj-upstream-delta.json",
        "compatibility/opencv-5.1.0/cnn_3dobj-implemented-families.json",
        "compatibility/opencv-5.1.0/signal-upstream-raw.json",
        "compatibility/opencv-5.1.0/signal-upstream-classifications.json",
        "compatibility/opencv-5.1.0/signal-upstream-map.txt",
        "compatibility/opencv-5.1.0/signal-upstream-summary.json",
        "compatibility/opencv-5.1.0/signal-upstream-delta.json",
        "compatibility/opencv-5.1.0/signal-implemented-families.json",
        "compatibility/opencv-5.1.0/dpm-upstream-raw.json",
        "compatibility/opencv-5.1.0/dpm-upstream-classifications.json",
        "compatibility/opencv-5.1.0/dpm-upstream-map.txt",
        "compatibility/opencv-5.1.0/dpm-upstream-summary.json",
        "compatibility/opencv-5.1.0/dpm-upstream-delta.json",
        "compatibility/opencv-5.1.0/dpm-implemented-families.json",
        "compatibility/opencv-5.1.0/hdf-upstream-raw.json",
        "compatibility/opencv-5.1.0/hdf-upstream-classifications.json",
        "compatibility/opencv-5.1.0/hdf-upstream-map.txt",
        "compatibility/opencv-5.1.0/hdf-upstream-summary.json",
        "compatibility/opencv-5.1.0/hdf-upstream-delta.json",
        "compatibility/opencv-5.1.0/hdf-implemented-families.json",
        "compatibility/opencv-5.1.0/text-upstream-raw.json",
        "compatibility/opencv-5.1.0/text-upstream-classifications.json",
        "compatibility/opencv-5.1.0/text-upstream-map.txt",
        "compatibility/opencv-5.1.0/text-upstream-summary.json",
        "compatibility/opencv-5.1.0/text-upstream-delta.json",
        "compatibility/opencv-5.1.0/text-implemented-families.json",
        "compatibility/opencv-5.1.0/xfeatures2d-upstream-raw.json",
        "compatibility/opencv-5.1.0/xfeatures2d-upstream-classifications.json",
        "compatibility/opencv-5.1.0/xfeatures2d-upstream-map.txt",
        "compatibility/opencv-5.1.0/xfeatures2d-upstream-summary.json",
        "compatibility/opencv-5.1.0/xfeatures2d-upstream-delta.json",
        "compatibility/opencv-5.1.0/xfeatures2d-implemented-families.json",
        "compatibility/opencv-5.1.0/dnn_objdetect-upstream-raw.json",
        "compatibility/opencv-5.1.0/dnn_objdetect-upstream-classifications.json",
        "compatibility/opencv-5.1.0/dnn_objdetect-upstream-map.txt",
        "compatibility/opencv-5.1.0/dnn_objdetect-upstream-summary.json",
        "compatibility/opencv-5.1.0/dnn_objdetect-upstream-delta.json",
        "compatibility/opencv-5.1.0/dnn_objdetect-implemented-families.json",
        "compatibility/opencv-5.1.0/ccalib-upstream-raw.json",
        "compatibility/opencv-5.1.0/ccalib-upstream-classifications.json",
        "compatibility/opencv-5.1.0/ccalib-upstream-map.txt",
        "compatibility/opencv-5.1.0/ccalib-upstream-summary.json",
        "compatibility/opencv-5.1.0/ccalib-upstream-delta.json",
        "compatibility/opencv-5.1.0/ccalib-implemented-families.json",
        "compatibility/opencv-5.1.0/superres-upstream-raw.json",
        "compatibility/opencv-5.1.0/superres-upstream-classifications.json",
        "compatibility/opencv-5.1.0/superres-upstream-map.txt",
        "compatibility/opencv-5.1.0/superres-upstream-summary.json",
        "compatibility/opencv-5.1.0/superres-upstream-delta.json",
        "compatibility/opencv-5.1.0/superres-implemented-families.json",
        "compatibility/opencv-5.1.0/julia-upstream-raw.json",
        "compatibility/opencv-5.1.0/julia-upstream-classifications.json",
        "compatibility/opencv-5.1.0/julia-upstream-map.txt",
        "compatibility/opencv-5.1.0/julia-upstream-summary.json",
        "compatibility/opencv-5.1.0/julia-upstream-delta.json",
        "compatibility/opencv-5.1.0/julia-implemented-families.json",
        "compatibility/opencv-5.1.0/rgbd-upstream-raw.json",
        "compatibility/opencv-5.1.0/rgbd-upstream-classifications.json",
        "compatibility/opencv-5.1.0/rgbd-upstream-map.txt",
        "compatibility/opencv-5.1.0/rgbd-upstream-summary.json",
        "compatibility/opencv-5.1.0/rgbd-upstream-delta.json",
        "compatibility/opencv-5.1.0/rgbd-implemented-families.json",
        "compatibility/opencv-5.1.0/videostab-upstream-raw.json",
        "compatibility/opencv-5.1.0/videostab-upstream-classifications.json",
        "compatibility/opencv-5.1.0/videostab-upstream-map.txt",
        "compatibility/opencv-5.1.0/videostab-upstream-summary.json",
        "compatibility/opencv-5.1.0/videostab-upstream-delta.json",
        "compatibility/opencv-5.1.0/videostab-implemented-families.json",
        "compatibility/opencv-5.1.0/cvv-upstream-raw.json",
        "compatibility/opencv-5.1.0/cvv-upstream-classifications.json",
        "compatibility/opencv-5.1.0/cvv-upstream-map.txt",
        "compatibility/opencv-5.1.0/cvv-upstream-summary.json",
        "compatibility/opencv-5.1.0/cvv-upstream-delta.json",
        "compatibility/opencv-5.1.0/cvv-implemented-families.json",
        "compatibility/opencv-5.1.0/datasets-upstream-raw.json",
        "compatibility/opencv-5.1.0/datasets-upstream-classifications.json",
        "compatibility/opencv-5.1.0/datasets-upstream-map.txt",
        "compatibility/opencv-5.1.0/datasets-upstream-summary.json",
        "compatibility/opencv-5.1.0/datasets-upstream-delta.json",
        "compatibility/opencv-5.1.0/datasets-implemented-families.json",
        "docs/articles/opencv-5.1-public-module-mapping.md",
        "compatibility/opencv-5.1.0/cannops-upstream-raw.json",
        "compatibility/opencv-5.1.0/cannops-upstream-classifications.json",
        "compatibility/opencv-5.1.0/cannops-upstream-map.txt",
        "compatibility/opencv-5.1.0/cannops-upstream-summary.json",
        "compatibility/opencv-5.1.0/cannops-upstream-delta.json",
        "compatibility/opencv-5.1.0/cannops-implemented-families.json",
        "compatibility/opencv-5.1.0/cudaarithm-upstream-raw.json",
        "compatibility/opencv-5.1.0/cudaarithm-upstream-classifications.json",
        "compatibility/opencv-5.1.0/cudaarithm-upstream-map.txt",
        "compatibility/opencv-5.1.0/cudaarithm-upstream-summary.json",
        "compatibility/opencv-5.1.0/cudaarithm-upstream-delta.json",
        "compatibility/opencv-5.1.0/cudaarithm-implemented-families.json",
        "compatibility/opencv-5.1.0/cudabgsegm-upstream-raw.json",
        "compatibility/opencv-5.1.0/cudabgsegm-upstream-classifications.json",
        "compatibility/opencv-5.1.0/cudabgsegm-upstream-map.txt",
        "compatibility/opencv-5.1.0/cudabgsegm-upstream-summary.json",
        "compatibility/opencv-5.1.0/cudabgsegm-upstream-delta.json",
        "compatibility/opencv-5.1.0/cudabgsegm-implemented-families.json",
        "compatibility/opencv-5.1.0/cudacodec-upstream-raw.json",
        "compatibility/opencv-5.1.0/cudacodec-upstream-classifications.json",
        "compatibility/opencv-5.1.0/cudacodec-upstream-map.txt",
        "compatibility/opencv-5.1.0/cudacodec-upstream-summary.json",
        "compatibility/opencv-5.1.0/cudacodec-upstream-delta.json",
        "compatibility/opencv-5.1.0/cudacodec-implemented-families.json",
        "compatibility/opencv-5.1.0/cudafeatures2d-upstream-raw.json",
        "compatibility/opencv-5.1.0/cudafeatures2d-upstream-classifications.json",
        "compatibility/opencv-5.1.0/cudafeatures2d-upstream-map.txt",
        "compatibility/opencv-5.1.0/cudafeatures2d-upstream-summary.json",
        "compatibility/opencv-5.1.0/cudafeatures2d-upstream-delta.json",
        "compatibility/opencv-5.1.0/cudafeatures2d-implemented-families.json",
        "compatibility/opencv-5.1.0/cudafilters-upstream-raw.json",
        "compatibility/opencv-5.1.0/cudafilters-upstream-classifications.json",
        "compatibility/opencv-5.1.0/cudafilters-upstream-map.txt",
        "compatibility/opencv-5.1.0/cudafilters-upstream-summary.json",
        "compatibility/opencv-5.1.0/cudafilters-upstream-delta.json",
        "compatibility/opencv-5.1.0/cudafilters-implemented-families.json",
        "compatibility/opencv-5.1.0/cudaimgproc-upstream-raw.json",
        "compatibility/opencv-5.1.0/cudaimgproc-upstream-classifications.json",
        "compatibility/opencv-5.1.0/cudaimgproc-upstream-map.txt",
        "compatibility/opencv-5.1.0/cudaimgproc-upstream-summary.json",
        "compatibility/opencv-5.1.0/cudaimgproc-upstream-delta.json",
        "compatibility/opencv-5.1.0/cudaimgproc-implemented-families.json",
        "compatibility/opencv-5.1.0/cudalegacy-upstream-raw.json",
        "compatibility/opencv-5.1.0/cudalegacy-upstream-classifications.json",
        "compatibility/opencv-5.1.0/cudalegacy-upstream-map.txt",
        "compatibility/opencv-5.1.0/cudalegacy-upstream-summary.json",
        "compatibility/opencv-5.1.0/cudalegacy-upstream-delta.json",
        "compatibility/opencv-5.1.0/cudalegacy-implemented-families.json",
        "compatibility/opencv-5.1.0/cudaobjdetect-upstream-raw.json",
        "compatibility/opencv-5.1.0/cudaobjdetect-upstream-classifications.json",
        "compatibility/opencv-5.1.0/cudaobjdetect-upstream-map.txt",
        "compatibility/opencv-5.1.0/cudaobjdetect-upstream-summary.json",
        "compatibility/opencv-5.1.0/cudaobjdetect-upstream-delta.json",
        "compatibility/opencv-5.1.0/cudaobjdetect-implemented-families.json",
        "compatibility/opencv-5.1.0/cudaoptflow-upstream-raw.json",
        "compatibility/opencv-5.1.0/cudaoptflow-upstream-classifications.json",
        "compatibility/opencv-5.1.0/cudaoptflow-upstream-map.txt",
        "compatibility/opencv-5.1.0/cudaoptflow-upstream-summary.json",
        "compatibility/opencv-5.1.0/cudaoptflow-upstream-delta.json",
        "compatibility/opencv-5.1.0/cudaoptflow-implemented-families.json",
        "compatibility/opencv-5.1.0/cudastereo-upstream-raw.json",
        "compatibility/opencv-5.1.0/cudastereo-upstream-classifications.json",
        "compatibility/opencv-5.1.0/cudastereo-upstream-map.txt",
        "compatibility/opencv-5.1.0/cudastereo-upstream-summary.json",
        "compatibility/opencv-5.1.0/cudastereo-upstream-delta.json",
        "compatibility/opencv-5.1.0/cudastereo-implemented-families.json",
        "compatibility/opencv-5.1.0/cudawarping-upstream-raw.json",
        "compatibility/opencv-5.1.0/cudawarping-upstream-classifications.json",
        "compatibility/opencv-5.1.0/cudawarping-upstream-map.txt",
        "compatibility/opencv-5.1.0/cudawarping-upstream-summary.json",
        "compatibility/opencv-5.1.0/cudawarping-upstream-delta.json",
        "compatibility/opencv-5.1.0/cudawarping-implemented-families.json",
        "compatibility/opencv-5.1.0/cudev-upstream-raw.json",
        "compatibility/opencv-5.1.0/cudev-upstream-classifications.json",
        "compatibility/opencv-5.1.0/cudev-upstream-map.txt",
        "compatibility/opencv-5.1.0/cudev-upstream-summary.json",
        "compatibility/opencv-5.1.0/cudev-upstream-delta.json",
        "compatibility/opencv-5.1.0/cudev-implemented-families.json",
        "compatibility/opencv-5.1.0/fastcv-upstream-raw.json",
        "compatibility/opencv-5.1.0/fastcv-upstream-classifications.json",
        "compatibility/opencv-5.1.0/fastcv-upstream-map.txt",
        "compatibility/opencv-5.1.0/fastcv-upstream-summary.json",
        "compatibility/opencv-5.1.0/fastcv-upstream-delta.json",
        "compatibility/opencv-5.1.0/fastcv-implemented-families.json",
        "compatibility/opencv-5.1.0/matlab-upstream-raw.json",
        "compatibility/opencv-5.1.0/matlab-upstream-classifications.json",
        "compatibility/opencv-5.1.0/matlab-upstream-map.txt",
        "compatibility/opencv-5.1.0/matlab-upstream-summary.json",
        "compatibility/opencv-5.1.0/matlab-upstream-delta.json",
        "compatibility/opencv-5.1.0/matlab-implemented-families.json",
        "compatibility/opencv-5.1.0/ovis-upstream-raw.json",
        "compatibility/opencv-5.1.0/ovis-upstream-classifications.json",
        "compatibility/opencv-5.1.0/ovis-upstream-map.txt",
        "compatibility/opencv-5.1.0/ovis-upstream-summary.json",
        "compatibility/opencv-5.1.0/ovis-upstream-delta.json",
        "compatibility/opencv-5.1.0/ovis-implemented-families.json",
        "compatibility/opencv-5.1.0/sfm-upstream-raw.json",
        "compatibility/opencv-5.1.0/sfm-upstream-classifications.json",
        "compatibility/opencv-5.1.0/sfm-upstream-map.txt",
        "compatibility/opencv-5.1.0/sfm-upstream-summary.json",
        "compatibility/opencv-5.1.0/sfm-upstream-delta.json",
        "compatibility/opencv-5.1.0/sfm-implemented-families.json",
        "compatibility/opencv-5.1.0/viz-upstream-raw.json",
        "compatibility/opencv-5.1.0/viz-upstream-classifications.json",
        "compatibility/opencv-5.1.0/viz-upstream-map.txt",
        "compatibility/opencv-5.1.0/viz-upstream-summary.json",
        "compatibility/opencv-5.1.0/viz-upstream-delta.json",
        "compatibility/opencv-5.1.0/viz-implemented-families.json",
        "compatibility/opencv-5.1.0/cudev-source-reviewed-extensions.json",
        "compatibility/opencv-5.1.0/cudev-source-callables.json",
        "compatibility/opencv-5.1.0/matlab-source-reviewed-extensions.json",
        "compatibility/opencv-5.1.0/matlab-source-callables.json",
        "docs/articles/opencv-5.1-backend-mapping.md",
        "tools/UpstreamMapRefresh/SourceInventories.cs",
        "tools/UpstreamMapRefresh/specialized.py",
        "tools/UpstreamMapRefresh/UpstreamMapRefresh.csproj",
        "tools/UpstreamMapRefresh/Program.cs",
        "tools/UpstreamMapRefresh/extract.py",
        "scripts/Generate-UpstreamMap51.ps1",
        "scripts/Test-UpstreamMap51.ps1",
        "docs/articles/opencv-5.1-source-mapping.md",
        "compatibility/opencv-5.1.0/dnn-upstream-raw.json",
        "compatibility/opencv-5.1.0/dnn-upstream-classifications.json",
        "compatibility/opencv-5.1.0/dnn-upstream-map.txt",
        "compatibility/opencv-5.1.0/dnn-upstream-summary.json",
        "compatibility/opencv-5.1.0/dnn-upstream-delta.json",
        "compatibility/opencv-5.1.0/dnn-implemented-families.json",
        "tools/DnnUpstreamMap/Program.Refresh51.cs",
        "scripts/Generate-Dnn51UpstreamMap.ps1",
        "scripts/Test-Dnn51UpstreamMap.ps1",
        "docs/articles/dnn-5.1-migration.md",
        "src/OpenCvSharp.Native/src/dnn/dnn_contract_values.h",
        "tests/OpenCvSharp.Tests/Dnn/DnnUpstream51CompatibilityTests.cs",
        "tests/OpenCvSharp.Tests/Dnn/Fixtures/add-zero.tflite.base64",
        "tests/OpenCvSharp.Tests/Dnn/Fixtures/generate-add-zero-tflite.cpp",
        "tests/OpenCvSharp.Tests/Dnn/Fixtures/README.md",
        "compatibility/dnn_superres-implemented-families.json",
        "compatibility/dnn_superres-upstream-classifications.json",
        "compatibility/dnn_superres-upstream-map.txt",
        "compatibility/dnn_superres-upstream-raw.json",
        "compatibility/dnn_superres-upstream-summary.json",
        "compatibility/dnn_objdetect-implemented-families.json",
        "compatibility/dnn_objdetect-upstream-classifications.json",
        "compatibility/dnn_objdetect-upstream-map.txt",
        "compatibility/dnn_objdetect-upstream-raw.json",
        "compatibility/dnn_objdetect-upstream-summary.json",
        "compatibility/ccalib-implemented-families.json",
        "compatibility/ccalib-upstream-classifications.json",
        "compatibility/ccalib-upstream-map.txt",
        "compatibility/ccalib-upstream-raw.json",
        "compatibility/ccalib-upstream-summary.json",
        "compatibility/superres-implemented-families.json",
        "compatibility/superres-upstream-classifications.json",
        "compatibility/superres-upstream-map.txt",
        "compatibility/superres-upstream-raw.json",
        "compatibility/superres-upstream-summary.json",
        "compatibility/julia-implemented-families.json",
        "compatibility/julia-upstream-classifications.json",
        "compatibility/julia-upstream-map.txt",
        "compatibility/julia-upstream-raw.json",
        "compatibility/julia-upstream-summary.json",
        "compatibility/rgbd-implemented-families.json",
        "compatibility/rgbd-upstream-classifications.json",
        "compatibility/rgbd-upstream-map.txt",
        "compatibility/rgbd-upstream-raw.json",
        "compatibility/rgbd-upstream-summary.json",
        "compatibility/cudaarithm-implemented-families.json",
        "compatibility/cudaarithm-upstream-classifications.json",
        "compatibility/cudaarithm-upstream-map.txt",
        "compatibility/cudaarithm-upstream-raw.json",
        "compatibility/cudaarithm-upstream-summary.json",
        "compatibility/cudabgsegm-implemented-families.json",
        "compatibility/cudabgsegm-upstream-classifications.json",
        "compatibility/cudabgsegm-upstream-map.txt",
        "compatibility/cudabgsegm-upstream-raw.json",
        "compatibility/cudabgsegm-upstream-summary.json",
        "compatibility/cudafilters-implemented-families.json",
        "compatibility/cudafilters-upstream-classifications.json",
        "compatibility/cudafilters-upstream-map.txt",
        "compatibility/cudafilters-upstream-raw.json",
        "compatibility/cudafilters-upstream-summary.json",
        "compatibility/cudaimgproc-implemented-families.json",
        "compatibility/cudaimgproc-upstream-classifications.json",
        "compatibility/cudaimgproc-upstream-map.txt",
        "compatibility/cudaimgproc-upstream-raw.json",
        "compatibility/cudaimgproc-upstream-summary.json",
        "compatibility/cudacodec-implemented-families.json",
        "compatibility/cudacodec-upstream-classifications.json",
        "compatibility/cudacodec-upstream-map.txt",
        "compatibility/cudacodec-upstream-raw.json",
        "compatibility/cudacodec-upstream-summary.json",
        "compatibility/cudawarping-implemented-families.json",
        "compatibility/cudawarping-upstream-classifications.json",
        "compatibility/cudawarping-upstream-map.txt",
        "compatibility/cudawarping-upstream-raw.json",
        "compatibility/cudawarping-upstream-summary.json",
        "compatibility/wechat_qrcode-implemented-families.json",
        "compatibility/wechat_qrcode-upstream-classifications.json",
        "compatibility/wechat_qrcode-upstream-map.txt",
        "compatibility/wechat_qrcode-upstream-raw.json",
        "compatibility/wechat_qrcode-upstream-summary.json",
        "compatibility/cnn_3dobj-implemented-families.json",
        "compatibility/cnn_3dobj-upstream-classifications.json",
        "compatibility/cnn_3dobj-upstream-map.txt",
        "compatibility/cnn_3dobj-upstream-raw.json",
        "compatibility/cnn_3dobj-upstream-summary.json",
        "compatibility/signal-implemented-families.json",
        "compatibility/signal-upstream-classifications.json",
        "compatibility/signal-upstream-map.txt",
        "compatibility/signal-upstream-raw.json",
        "compatibility/signal-upstream-summary.json",
        "compatibility/dpm-implemented-families.json",
        "compatibility/dpm-upstream-classifications.json",
        "compatibility/dpm-upstream-map.txt",
        "compatibility/dpm-upstream-raw.json",
        "compatibility/dpm-upstream-summary.json",
        "compatibility/hdf-implemented-families.json",
        "compatibility/hdf-upstream-classifications.json",
        "compatibility/hdf-upstream-map.txt",
        "compatibility/hdf-upstream-raw.json",
        "compatibility/hdf-upstream-summary.json",
        "compatibility/text-implemented-families.json",
        "compatibility/text-upstream-classifications.json",
        "compatibility/text-upstream-map.txt",
        "compatibility/text-upstream-raw.json",
        "compatibility/text-upstream-summary.json",
        "compatibility/features-implemented-families.json",
        "compatibility/features-source-reviewed-extensions.json",
        "compatibility/features-upstream-classifications.json",
        "compatibility/features-upstream-map.txt",
        "compatibility/features-upstream-raw.json",
        "compatibility/features-upstream-summary.json",
        "compatibility/highgui-implemented-families.json",
        "compatibility/highgui-upstream-classifications.json",
        "compatibility/highgui-upstream-map.txt",
        "compatibility/highgui-upstream-raw.json",
        "compatibility/highgui-upstream-summary.json",
        "compatibility/imgcodecs-implemented-families.json",
        "compatibility/imgcodecs-source-reviewed-extensions.json",
        "compatibility/imgcodecs-upstream-classifications.json",
        "compatibility/imgcodecs-upstream-map.txt",
        "compatibility/imgcodecs-upstream-raw.json",
        "compatibility/imgcodecs-upstream-summary.json",
        "compatibility/imgproc-implemented-families.json",
        "compatibility/imgproc-point-set-span-family.json",
        "compatibility/imgproc-upstream-classifications.json",
        "compatibility/imgproc-upstream-map.txt",
        "compatibility/imgproc-upstream-raw.json",
        "compatibility/imgproc-upstream-summary.json",
        "compatibility/managed-public-api-summary.json",
        "compatibility/managed-public-api.txt",
        "compatibility/ml-implemented-families.json",
        "compatibility/ml-upstream-classifications.json",
        "compatibility/ml-upstream-map.txt",
        "compatibility/ml-upstream-raw.json",
        "compatibility/ml-upstream-summary.json",
        "compatibility/tracking-implemented-families.json",
        "compatibility/tracking-upstream-classifications.json",
        "compatibility/tracking-upstream-map.txt",
        "compatibility/tracking-upstream-raw.json",
        "compatibility/tracking-upstream-summary.json",
        "compatibility/stitching-implemented-families.json",
        "compatibility/stitching-upstream-classifications.json",
        "compatibility/stitching-upstream-map.txt",
        "compatibility/stitching-upstream-raw.json",
        "compatibility/stitching-upstream-summary.json",
        "compatibility/native-managed-binding-map.txt",
        "compatibility/native-managed-binding-summary.json",
        "compatibility/objdetect-implemented-families.json",
        "compatibility/objdetect-upstream-classifications.json",
        "compatibility/objdetect-upstream-map.txt",
        "compatibility/objdetect-upstream-raw.json",
        "compatibility/objdetect-upstream-summary.json",
        "compatibility/photo-implemented-families.json",
        "compatibility/photo-upstream-classifications.json",
        "compatibility/photo-upstream-map.txt",
        "compatibility/photo-upstream-raw.json",
        "compatibility/photo-upstream-summary.json",
        "compatibility/video-implemented-families.json",
        "compatibility/video-upstream-classifications.json",
        "compatibility/video-upstream-map.txt",
        "compatibility/video-upstream-raw.json",
        "compatibility/video-upstream-summary.json",
        "compatibility/videoio-implemented-families.json",
        "compatibility/videoio-registry-surface.json",
        "compatibility/videoio-upstream-classifications.json",
        "compatibility/videoio-upstream-map.txt",
        "compatibility/videoio-upstream-raw.json",
        "compatibility/videoio-upstream-summary.json",
        "compatibility/xphoto-implemented-families.json",
        "compatibility/xphoto-upstream-classifications.json",
        "compatibility/xphoto-upstream-map.txt",
        "compatibility/xphoto-upstream-raw.json",
        "compatibility/xphoto-upstream-summary.json",
        "compatibility/ximgproc-implemented-families.json",
        "compatibility/ximgproc-upstream-classifications.json",
        "compatibility/ximgproc-upstream-map.txt",
        "compatibility/ximgproc-upstream-raw.json",
        "compatibility/ximgproc-upstream-summary.json",
        "compatibility/optflow-implemented-families.json",
        "compatibility/optflow-upstream-classifications.json",
        "compatibility/optflow-upstream-map.txt",
        "compatibility/optflow-upstream-raw.json",
        "compatibility/optflow-upstream-summary.json",
        "compatibility/bgsegm-implemented-families.json",
        "compatibility/bgsegm-upstream-classifications.json",
        "compatibility/bgsegm-upstream-map.txt",
        "compatibility/bgsegm-upstream-raw.json",
        "compatibility/bgsegm-upstream-summary.json",
        "compatibility/face-implemented-families.json",
        "compatibility/face-upstream-classifications.json",
        "compatibility/face-upstream-map.txt",
        "compatibility/face-upstream-raw.json",
        "compatibility/face-upstream-summary.json",
        "compatibility/quality-implemented-families.json",
        "compatibility/quality-upstream-classifications.json",
        "compatibility/quality-upstream-map.txt",
        "compatibility/quality-upstream-raw.json",
        "compatibility/quality-upstream-summary.json",
        "compatibility/img_hash-implemented-families.json",
        "compatibility/img_hash-upstream-classifications.json",
        "compatibility/img_hash-upstream-map.txt",
        "compatibility/img_hash-upstream-raw.json",
        "compatibility/img_hash-upstream-summary.json",
        "compatibility/line_descriptor-implemented-families.json",
        "compatibility/line_descriptor-upstream-classifications.json",
        "compatibility/line_descriptor-upstream-map.txt",
        "compatibility/line_descriptor-upstream-raw.json",
        "compatibility/line_descriptor-upstream-summary.json",
        "compatibility/freetype-implemented-families.json",
        "compatibility/freetype-upstream-classifications.json",
        "compatibility/freetype-upstream-map.txt",
        "compatibility/freetype-upstream-raw.json",
        "compatibility/freetype-upstream-summary.json",
        "compatibility/alphamat-implemented-families.json",
        "compatibility/alphamat-upstream-classifications.json",
        "compatibility/alphamat-upstream-map.txt",
        "compatibility/alphamat-upstream-raw.json",
        "compatibility/alphamat-upstream-summary.json",
        "compatibility/intensity_transform-implemented-families.json",
        "compatibility/intensity_transform-upstream-classifications.json",
        "compatibility/intensity_transform-upstream-map.txt",
        "compatibility/intensity_transform-upstream-raw.json",
        "compatibility/intensity_transform-upstream-summary.json",
        "compatibility/plot-implemented-families.json",
        "compatibility/plot-upstream-classifications.json",
        "compatibility/plot-upstream-map.txt",
        "compatibility/plot-upstream-raw.json",
        "compatibility/plot-upstream-summary.json",
        "compatibility/bioinspired-implemented-families.json",
        "compatibility/bioinspired-upstream-classifications.json",
        "compatibility/bioinspired-upstream-map.txt",
        "compatibility/bioinspired-upstream-raw.json",
        "compatibility/bioinspired-upstream-summary.json",
        "compatibility/phase_unwrapping-implemented-families.json",
        "compatibility/phase_unwrapping-upstream-classifications.json",
        "compatibility/phase_unwrapping-upstream-map.txt",
        "compatibility/phase_unwrapping-upstream-raw.json",
        "compatibility/phase_unwrapping-upstream-summary.json",
        "compatibility/hfs-implemented-families.json",
        "compatibility/hfs-upstream-classifications.json",
        "compatibility/hfs-upstream-map.txt",
        "compatibility/hfs-upstream-raw.json",
        "compatibility/hfs-upstream-summary.json",
        "compatibility/fuzzy-implemented-families.json",
        "compatibility/fuzzy-upstream-classifications.json",
        "compatibility/fuzzy-upstream-map.txt",
        "compatibility/fuzzy-upstream-raw.json",
        "compatibility/fuzzy-upstream-summary.json",
        "compatibility/rapid-implemented-families.json",
        "compatibility/rapid-upstream-classifications.json",
        "compatibility/rapid-upstream-map.txt",
        "compatibility/rapid-upstream-raw.json",
        "compatibility/rapid-upstream-summary.json",
        "compatibility/shape-implemented-families.json",
        "compatibility/shape-upstream-classifications.json",
        "compatibility/shape-upstream-map.txt",
        "compatibility/shape-upstream-raw.json",
        "compatibility/shape-upstream-summary.json",
        "compatibility/structured_light-implemented-families.json",
        "compatibility/structured_light-upstream-classifications.json",
        "compatibility/structured_light-upstream-map.txt",
        "compatibility/structured_light-upstream-raw.json",
        "compatibility/structured_light-upstream-summary.json",
        "compatibility/saliency-implemented-families.json",
        "compatibility/saliency-upstream-classifications.json",
        "compatibility/saliency-upstream-map.txt",
        "compatibility/saliency-upstream-raw.json",
        "compatibility/saliency-upstream-summary.json",
        "compatibility/surface_matching-implemented-families.json",
        "compatibility/surface_matching-upstream-classifications.json",
        "compatibility/surface_matching-upstream-map.txt",
        "compatibility/surface_matching-upstream-raw.json",
        "compatibility/surface_matching-upstream-summary.json",
        "compatibility/reg-implemented-families.json",
        "compatibility/reg-upstream-classifications.json",
        "compatibility/reg-upstream-map.txt",
        "compatibility/reg-upstream-raw.json",
        "compatibility/reg-upstream-summary.json",
        "compatibility/xstereo-implemented-families.json",
        "compatibility/xstereo-upstream-classifications.json",
        "compatibility/xstereo-upstream-map.txt",
        "compatibility/xstereo-upstream-raw.json",
        "compatibility/xstereo-upstream-summary.json",
        "compatibility/ptcloud-implemented-families.json",
        "compatibility/ptcloud-upstream-classifications.json",
        "compatibility/ptcloud-upstream-map.txt",
        "compatibility/ptcloud-upstream-raw.json",
        "compatibility/ptcloud-upstream-summary.json",
        "compatibility/xobjdetect-implemented-families.json",
        "compatibility/xobjdetect-upstream-classifications.json",
        "compatibility/xobjdetect-upstream-map.txt",
        "compatibility/xobjdetect-upstream-raw.json",
        "compatibility/xobjdetect-upstream-summary.json",
        "compatibility/xfeatures2d-implemented-families.json",
        "compatibility/xfeatures2d-upstream-classifications.json",
        "compatibility/xfeatures2d-upstream-map.txt",
        "compatibility/xfeatures2d-upstream-raw.json",
        "compatibility/xfeatures2d-upstream-summary.json",
        "compatibility/videostab-implemented-families.json",
        "compatibility/videostab-upstream-classifications.json",
        "compatibility/videostab-upstream-map.txt",
        "compatibility/videostab-upstream-raw.json",
        "compatibility/videostab-upstream-summary.json",
        "compatibility/datasets-implemented-families.json",
        "compatibility/datasets-upstream-classifications.json",
        "compatibility/datasets-upstream-map.txt",
        "compatibility/datasets-upstream-raw.json",
        "compatibility/datasets-upstream-summary.json",
        "compatibility/viz-implemented-families.json",
        "compatibility/viz-upstream-classifications.json",
        "compatibility/viz-upstream-map.txt",
        "compatibility/viz-upstream-raw.json",
        "compatibility/viz-upstream-summary.json",
        "compatibility/ovis-implemented-families.json",
        "compatibility/ovis-upstream-classifications.json",
        "compatibility/ovis-upstream-map.txt",
        "compatibility/ovis-upstream-raw.json",
        "compatibility/ovis-upstream-summary.json",
        "compatibility/fastcv-implemented-families.json",
        "compatibility/fastcv-upstream-classifications.json",
        "compatibility/fastcv-upstream-map.txt",
        "compatibility/fastcv-upstream-raw.json",
        "compatibility/fastcv-upstream-summary.json",
        "compatibility/cannops-implemented-families.json",
        "compatibility/cannops-upstream-classifications.json",
        "compatibility/cannops-upstream-map.txt",
        "compatibility/cannops-upstream-raw.json",
        "compatibility/cannops-upstream-summary.json",
        "compatibility/sfm-implemented-families.json",
        "compatibility/sfm-upstream-classifications.json",
        "compatibility/sfm-upstream-map.txt",
        "compatibility/sfm-upstream-raw.json",
        "compatibility/sfm-upstream-summary.json",
        "compatibility/cudev-implemented-families.json",
        "compatibility/cudev-upstream-classifications.json",
        "compatibility/cudev-upstream-map.txt",
        "compatibility/cudev-upstream-raw.json",
        "compatibility/cudev-upstream-summary.json",
        "compatibility/cudev-source-reviewed-extensions.json",
        "compatibility/cudev-source-callables.json",
        "compatibility/matlab-implemented-families.json",
        "compatibility/matlab-upstream-classifications.json",
        "compatibility/matlab-upstream-map.txt",
        "compatibility/matlab-upstream-raw.json",
        "compatibility/matlab-upstream-summary.json",
        "compatibility/matlab-source-reviewed-extensions.json",
        "compatibility/matlab-source-callables.json",
        "compatibility/v5.1.0-change-ledger.json",
        "compatibility/v5.1.0-change-ledger.schema.json",
        "packaging/runtime/opencv-5.1.0-package-consumer-evidence.json",
        "packaging/runtime/opencv-5.1.0-package-pe-closure-evidence.json",
        "packaging/runtime/opencv-5.1.0-source-build-evidence.json",
        "docs/articles/api-abi-compatibility-policy.md",
        "docs/articles/upstream-map-toolchain.md",
        "docs/articles/videostab-upstream-parity-guide.md",
        "docs/articles/datasets-upstream-parity-guide.md",
        "docs/articles/viz-upstream-parity-guide.md",
        "docs/articles/ovis-upstream-parity-guide.md",
        "docs/articles/fastcv-upstream-parity-guide.md",
        "docs/articles/cannops-upstream-parity-guide.md",
        "docs/articles/sfm-upstream-parity-guide.md",
        "docs/articles/cudev-upstream-parity-guide.md",
        "docs/articles/matlab-upstream-parity-guide.md",
        "docs/articles/xfeatures2d-upstream-parity-guide.md",
        "docs/articles/dnn-objdetect-upstream-parity-guide.md",
        "docs/articles/ccalib-upstream-parity-guide.md",
        "docs/articles/julia-upstream-parity-guide.md",
        "docs/articles/rgbd-upstream-parity-guide.md",
        "docs/articles/cudaarithm-upstream-parity-guide.md",
        "docs/articles/cudabgsegm-upstream-parity-guide.md",
        "docs/articles/cudafilters-upstream-parity-guide.md",
        "docs/articles/cudaimgproc-upstream-parity-guide.md",
        "docs/articles/cudacodec-upstream-parity-guide.md",
        "docs/articles/cudawarping-upstream-parity-guide.md",
        "docs/articles/signal-upstream-parity-guide.md",
        "docs/articles/dpm-upstream-parity-guide.md",
        "docs/articles/hdf-upstream-parity-guide.md",
        "docs/articles/text-upstream-parity-guide.md",
        "docs/articles/xphoto-upstream-parity-guide.md",
        "docs/articles/ximgproc-upstream-parity-guide.md",
        "docs/articles/optflow-bgsegm-upstream-parity-guide.md",
        "docs/articles/face-guide.md",
        "docs/articles/quality-guide.md",
        "docs/articles/img-hash-guide.md",
        "docs/articles/line-descriptor-guide.md",
        "docs/articles/intensity-transform-guide.md",
        "docs/articles/plot-guide.md",
        "docs/articles/bioinspired-guide.md",
        "docs/articles/phase-unwrapping-guide.md",
        "docs/articles/hfs-guide.md",
        "docs/articles/fuzzy-guide.md",
        "docs/articles/rapid-guide.md",
        "docs/articles/shape-guide.md",
        "docs/articles/structured-light-guide.md",
        "docs/articles/saliency-guide.md",
        "docs/articles/saliency-objectness-guide.md",
        "docs/articles/surface-matching-guide.md",
        "docs/articles/reg-guide.md",
        "docs/articles/xobjdetect-guide.md",
        "docs/articles/calib3d-upstream-parity-guide.md",
        "docs/articles/core-upstream-parity-guide.md",
        "docs/articles/dnn-structured-parity-guide.md",
        "docs/articles/dnn-named-io-dynamic-shape-adr.md",
        "docs/articles/dnn-model-wrapper-adr.md",
        "docs/articles/dnn-quantization-backend-diagnostics-adr.md",
        "docs/articles/dnn-tokenizer-text-adr.md",
        "docs/articles/features-upstream-parity-guide.md",
        "docs/articles/generic-linux-rid-adr.md",
        "docs/articles/headless-runtime-profile-adr.md",
        "docs/articles/generic-linux-musl-feasibility-adr.md",
        "docs/articles/domestic-platform-certification-adr.md",
        "docs/articles/opencl-tapi-umat-adr.md",
        "docs/articles/highgui-interaction-guide.md",
        "docs/articles/imgcodecs-upstream-parity-guide.md",
        "docs/articles/codec-buffer-lease-adr.md",
        "docs/articles/codec-buffer-and-owner-adr.md",
        "docs/articles/codec-benchmark-baseline.md",
        "docs/articles/image-adapter-selection-adr.md",
        "docs/articles/codec-preflight-and-limits.md",
        "docs/articles/imgproc-geometry-guide.md",
        "docs/articles/imgproc-upstream-parity-guide.md",
        "docs/articles/ml-guide.md",
        "docs/articles/tracking-guide.md",
        "docs/articles/stitching-structured-parity-guide.md",
        "docs/articles/objdetect-structured-parity-guide.md",
        "docs/articles/photo-ccm-guide.md",
        "docs/articles/photo-hdr-workflow-guide.md",
        "docs/articles/photo-intelligent-scissors-guide.md",
        "docs/articles/photo-tvl1-chromatic-aberration-guide.md",
        "docs/articles/point-set-marshalling-guide.md",
        "docs/articles/release-candidate-closeout.md",
        "docs/articles/sample-model-assets-guide.md",
        "docs/articles/support-lifecycle-policy.md",
        "docs/articles/tutorial-series.md",
        "docs/articles/tutorial-01-image-pipeline.md",
        "docs/articles/tutorial-02-chinese-puttext.md",
        "docs/articles/tutorial-03-contours.md",
        "docs/articles/tutorial-04-orb-features.md",
        "docs/articles/tutorial-05-template-matching.md",
        "docs/articles/tutorial-06-knn-classification.md",
        "docs/articles/tutorial-07-android-runtime.md",
        "docs/images/showcase/chinese-text.png",
        "docs/images/showcase/contours.png",
        "docs/images/showcase/image-pipeline.png",
        "docs/images/showcase/knn-classification.png",
        "docs/images/showcase/orb-features.png",
        "docs/images/showcase/showcase-overview.png",
        "docs/images/showcase/source.png",
        "docs/images/showcase/template-match.png",
        "docs/index.md",
        "docs/toc.yml",
        "docs/articles/video-upstream-parity-guide.md",
        "docs/articles/videoio-upstream-parity-guide.md",
        "docs/articles/async-video-owner-adr.md",
        "docs/articles/async-file-video-prototype.md",
        "docs/articles/async-file-video-preview.md",
        "src/OpenCvSharp/VideoIO/CountedVideoFileSource.cs",
        "src/OpenCvSharp/VideoIO/VideoFileFrameReader.cs",
        "src/OpenCvSharp/VideoIO/VideoFrameReaderTypes.cs",
        "tests/OpenCvSharp.Tests/VideoIO/VideoFileFrameReaderTests.cs",
        "src/OpenCvSharp/Dnn/DnnClassificationModel.cs",
        "src/OpenCvSharp/Dnn/DnnClassificationTypes.cs",
        "tests/OpenCvSharp.Tests/Dnn/DnnClassificationModelTests.cs",
        "tests/OpenCvSharp.Tests/Dnn/Fixtures/classification-flatten.README.md",
        "tests/OpenCvSharp.Tests/Dnn/Fixtures/classification-flatten.onnx.base64",
        "tests/OpenCvSharp.Tests/Dnn/Fixtures/generate-classification-flatten.py",
        "src/OpenCvSharp/Dnn/DnnSegmentationModel.cs",
        "src/OpenCvSharp/Dnn/DnnSegmentationTypes.cs",
        "tests/OpenCvSharp.Tests/Dnn/DnnSegmentationModelTests.cs",
        "tests/OpenCvSharp.Tests/Dnn/Fixtures/segmentation-identity.README.md",
        "tests/OpenCvSharp.Tests/Dnn/Fixtures/segmentation-identity.onnx.base64",
        "tests/OpenCvSharp.Tests/Dnn/Fixtures/generate-segmentation-identity.py",
        "scripts/DnnSegmentation51History.py",
        "scripts/DnnSegmentation51Evidence.py",
        "scripts/Test-DnnSegmentation51Evidence.ps1",
        "packaging/dnn/segmentation-5.1.0-evolution.json",
        "packaging/dnn/segmentation-5.1.0-evidence.schema.json",
        "scripts/DnnSegmentation51Closeout.Common.ps1",
        "scripts/Test-DnnSegmentation51ReleaseGate.ps1",
        "scripts/fixtures/dnn-segmentation51-consumer/Consumer.csproj",
        "scripts/fixtures/dnn-segmentation51-consumer/Program.cs",
        "scripts/Measure-DnnSegmentation51Consumers.py",
        "packaging/dnn/segmentation-5.1.0-evidence.json",
        "packaging/dnn/segmentation-5.1.0/evidence.zip",
        "docs/articles/dnn-segmentation-preview.md",
        "compatibility/opencv-5.1.0/dnn-managed-segmentation-preview.json",
        "src/OpenCvSharp/Dnn/DnnDetectionModel.cs",
        "src/OpenCvSharp/Dnn/DnnDetectionTypes.cs",
        "tests/OpenCvSharp.Tests/Dnn/DnnDetectionModelTests.cs",
        "tests/OpenCvSharp.Tests/Dnn/Fixtures/detection-identity.README.md",
        "tests/OpenCvSharp.Tests/Dnn/Fixtures/detection-identity.onnx.base64",
        "tests/OpenCvSharp.Tests/Dnn/Fixtures/generate-detection-identity.py",
        "scripts/DnnDetection51History.py",
        "scripts/DnnDetection51Evidence.py",
        "scripts/Test-DnnDetection51Evidence.ps1",
        "packaging/dnn/detection-5.1.0-evolution.json",
        "packaging/dnn/detection-5.1.0-evidence.schema.json",
        "scripts/DnnDetection51Closeout.Common.ps1",
        "scripts/Test-DnnDetection51ReleaseGate.ps1",
        "scripts/fixtures/dnn-detection51-consumer/Consumer.csproj",
        "scripts/fixtures/dnn-detection51-consumer/Program.cs",
        "scripts/Measure-DnnDetection51Consumers.py",
        "packaging/dnn/detection-5.1.0-evidence.json",
        "packaging/dnn/detection-5.1.0/evidence.zip",
        "docs/articles/dnn-detection-preview.md",
        "compatibility/opencv-5.1.0/dnn-managed-detection-preview.json",
        "scripts/DnnClassification51History.py",
        "scripts/DnnClassification51Evidence.py",
        "scripts/Test-DnnClassification51Evidence.ps1",
        "scripts/DnnClassification51Closeout.Common.ps1",
        "scripts/Test-DnnClassification51ReleaseGate.ps1",
        "docs/articles/dnn-classification-release-gate.md",
        "scripts/fixtures/dnn-classification51-consumer/Consumer.csproj",
        "scripts/fixtures/dnn-classification51-consumer/Program.cs",
        "scripts/Measure-DnnClassification51Consumers.py",
        "packaging/dnn/classification-5.1.0-evolution.json",
        "packaging/dnn/classification-5.1.0-evidence.json",
        "packaging/dnn/classification-5.1.0-evidence.schema.json",
        "packaging/dnn/classification-5.1.0/evidence.zip",
        "docs/articles/dnn-classification-preview.md",
        "compatibility/opencv-5.1.0/dnn-managed-classification-preview.json",
        "scripts/AsyncLinux51History.py",
        "scripts/AsyncLinux51Evidence.py",
        "scripts/Test-AsyncLinux51Evidence.ps1",
        "scripts/Measure-AsyncLinux51Consumers.py",
        "scripts/fixtures/async-linux51-consumer/Consumer.csproj",
        "scripts/fixtures/async-linux51-consumer/Program.cs",
        "packaging/video/async-linux-5.1.0-evolution.json",
        "packaging/video/async-linux-5.1.0-evidence.json",
        "packaging/video/async-linux-5.1.0-evidence.schema.json",
        "packaging/video/async-linux-5.1.0/evidence.zip",
        "packaging/video/async-linux-5.1.0-contract.json",
        "packaging/video/async-linux-5.1.0-contract.schema.json",
        "docs/articles/async-file-linux-preview.md",
        "scripts/AsyncPublic51History.py",
        "scripts/AsyncPublic51Evidence.py",
        "scripts/Test-AsyncPublic51Evidence.ps1",
        "scripts/fixtures/async-public51-consumer/Consumer.csproj",
        "scripts/fixtures/async-public51-consumer/Program.cs",
        "packaging/video/async-public-5.1.0-evolution.json",
        "packaging/video/async-public-5.1.0-evidence.json",
        "packaging/video/async-public-5.1.0-evidence.schema.json",
        "packaging/video/async-public-5.1.0/evidence.zip",
        "packaging/video/async-public-5.1.0-contract.json",
        "packaging/video/async-public-5.1.0-contract.schema.json",
        "scripts/AsyncQueue51History.py",
        "scripts/AsyncQueue51Evidence.py",
        "scripts/Test-AsyncQueue51Evidence.ps1",
        "packaging/video/async-queue-5.1.0-evolution.json",
        "packaging/video/async-queue-5.1.0-evidence.json",
        "packaging/video/async-queue-5.1.0-evidence.schema.json",
        "packaging/video/async-queue-5.1.0/evidence.zip",
        "src/OpenCvSharp/VideoIO/AsyncVideoPrototype.cs",
        "src/OpenCvSharp/VideoIO/AsyncFileVideoPrototype.cs",
        "tests/OpenCvSharp.Tests/VideoIO/AsyncVideoPrototypeTests.cs",
        "packaging/video/async-file-5.1.0-evolution.json",
        "packaging/video/async-file-5.1.0-evidence.json",
        "packaging/video/async-file-5.1.0-evidence.schema.json",
        "packaging/video/async-file-5.1.0/evidence.zip",
        "scripts/AsyncVideo51History.py",
        "scripts/AsyncVideo51Evidence.py",
        "scripts/Test-AsyncVideo51Evidence.ps1",
        "scripts/fixtures/async-video51-consumer/Consumer.csproj",
        "scripts/fixtures/async-video51-consumer/Program.cs",
        "docs/articles/v501-modern-api-preview-guide.md",
        "docs/articles/video-dnn-benchmark-baseline.md",
        "docs/articles/perf-001-regression-baseline.md",
        "docs/articles/performance-5.1-baseline.md",
        "docs/articles/native-aot-trim-single-file-adr.md",
        "nuget/logo.jpg",
        "packaging/runtime/JYPPX.OpenCV.runtime/buildTransitive/JYPPX.OpenCV.runtime.targets",
        "packaging/runtime/android-runtime-evidence.json",
        "packaging/runtime/runtime-generic-linux-feasibility.json",
        "packaging/runtime/runtime-generic-linux-feasibility.schema.json",
        "packaging/runtime/runtime-generic-linux-preview-matrix.json",
        "packaging/runtime/runtime-generic-linux-preview-matrix.schema.json",
        "packaging/runtime/runtime-generic-linux-arm64-preview-matrix.json",
        "packaging/runtime/runtime-generic-linux-arm64-preview-matrix.schema.json",
        "packaging/runtime/runtime-headless-profile-contract.json",
        "packaging/runtime/runtime-headless-profile-contract.schema.json",
        "packaging/runtime/runtime-headless-candidate-evidence.json",
        "packaging/runtime/runtime-headless-candidate-evidence.schema.json",
        "packaging/runtime/runtime-generic-linux-musl-feasibility.json",
        "packaging/runtime/runtime-generic-linux-musl-feasibility.schema.json",
        "packaging/runtime/runtime-distro-rid-graph.json",
        "packaging/platform/domestic-platform-certification-matrix.json",
        "packaging/platform/domestic-platform-certification-matrix.schema.json",
        "packaging/runtime/runtime-opencl-tapi-umat-contract.json",
        "packaging/runtime/runtime-opencl-tapi-umat-contract.schema.json",
        "packaging/runtime/runtime-capabilities-json.schema.json",
        "packaging/runtime/capability-profile-evidence.json",
        "packaging/runtime/capability-profile-evidence.schema.json",
        "packaging/runtime/modern-api-5.1.0-evidence.json",
        "packaging/runtime/modern-api-5.1.0-evidence.schema.json",
        "packaging/codec/image-preflight-mutation-corpus.json",
        "packaging/codec/image-preflight-mutation-corpus.schema.json",
        "packaging/codec/image-preflight-fuzz-evidence.json",
        "packaging/codec/image-preflight-fuzz-evidence.schema.json",
        "packaging/codec/codec-native-mutation-evidence.json",
        "packaging/codec/codec-native-mutation-evidence.schema.json",
        "packaging/codec/codec-native-mutation-5.1.0-evidence.json",
        "packaging/codec/codec-native-mutation-5.1.0-evidence.schema.json",
        "packaging/codec/codec-native-mutation-5.1.0/evidence.zip",
        "scripts/Measure-CodecNativeMutation51Evidence.ps1",
        "scripts/Test-CodecNativeMutation51Evidence.ps1",
        "scripts/Test-CodecNativeMutationAllEvidence.ps1",
        "docs/articles/codec-native-mutation-5.1.md",
        "docs/articles/codec-native-libfuzzer-5.1.md",
        ".github/workflows/codec-native-libfuzzer.yml",
        "native/fuzz/CMakeLists.txt",
        "native/fuzz/ImDecodeFuzzer.cpp",
        "native/fuzz/SeedGenerator.cpp",
        "scripts/Measure-CodecNativeLibfuzzer.py",
        "scripts/Test-CodecNativeLibfuzzerEvidence.ps1",
        "scripts/Test-CodecNativeLibfuzzerEvidence.py",
        "scripts/Test-CodecNativeLibfuzzerWorkflow.ps1",
        "scripts/test_codec_native_libfuzzer.py",
        "packaging/codec/codec-native-libfuzzer-5.1.0-evidence.schema.json",
        "packaging/performance/codec-typed-mat-benchmark-evidence.json",
        "packaging/performance/codec-typed-mat-benchmark-evidence.schema.json",
        "packaging/performance/codec-writer-native-evidence.json",
        "packaging/performance/codec-writer-native-evidence.schema.json",
        "packaging/performance/codec-writer-allocation-evidence.json",
        "packaging/performance/codec-writer-allocation-evidence.schema.json",
        "packaging/performance/video-dnn-benchmark-evidence.json",
        "packaging/performance/video-dnn-benchmark-evidence.schema.json",
        "packaging/performance/perf-001-regression-baseline.json",
        "packaging/performance/perf-001-regression-baseline.schema.json",
        "packaging/codec/avif-icc-5.1.0-evidence.json",
        "packaging/codec/avif-icc-5.1.0-evidence.schema.json",
        "packaging/codec/avif-icc-5.1.0/evidence.zip",
        "scripts/Test-AvifIcc51Evidence.ps1",
        "scripts/Test-AvifIcc51Evidence.py",
        "scripts/Jp2Icc51Evidence.py",
        "scripts/Test-Jp2Icc51Evidence.ps1",
        "scripts/ManagedPreflight51History.py",
        "scripts/ManagedPreflight51History.Common.ps1",
        "scripts/fixtures/jp2-icc51-consumer/Consumer.csproj",
        "scripts/fixtures/jp2-icc51-consumer/Program.cs",
        "tests/OpenCvSharp.Tests/ImgCodecs/Jp2IccPreflightTests.cs",
        "packaging/codec/jp2-icc-5.1.0-evolution.json",
        "packaging/codec/jp2-icc-5.1.0-evidence.json",
        "packaging/codec/jp2-icc-5.1.0-evidence.schema.json",
        "packaging/codec/jp2-icc-5.1.0/evidence.zip",
        "scripts/TiffIcc51History.py",
        "scripts/TiffIcc51Evidence.py",
        "scripts/Test-TiffIcc51Evidence.ps1",
        "scripts/fixtures/tiff-icc51-consumer/Consumer.csproj",
        "scripts/fixtures/tiff-icc51-consumer/Program.cs",
        "tests/OpenCvSharp.Tests/ImgCodecs/TiffIccPreflightTests.cs",
        "packaging/codec/tiff-icc-5.1.0-evolution.json",
        "packaging/codec/tiff-icc-5.1.0-evidence.json",
        "packaging/codec/tiff-icc-5.1.0-evidence.schema.json",
        "packaging/codec/tiff-icc-5.1.0/evidence.zip",
        "packaging/performance/perf-001-avif-icc-5.1.0-before.json",
        "packaging/performance/perf-001-avif-icc-5.1.0-after.json",
        "packaging/performance/perf-001-5.1.0-baseline.json",
        "packaging/performance/perf-001-5.1.0-baseline.schema.json",
        "packaging/runtime/opencv-5.1.0-local-linux-preview-evidence.json",
        "packaging/runtime/opencv-5.1.0-local-linux-preview-evidence.schema.json",
        "packaging/runtime/opencv-5.1.0-elf-workflow-evidence.json",
        "packaging/runtime/opencv-5.1.0-elf-workflow-evidence.schema.json",
        "packaging/runtime/opencv-5.1.0-local-linux-distro-consumer-evidence.json",
        "packaging/runtime/opencv-5.1.0-local-linux-distro-consumer-evidence.schema.json",
        "packaging/runtime/runtime-generic-linux-5.1-local-consumer-matrix.json",
        "scripts/Initialize-LocalLinux51DistroConsumer.sh",
        "scripts/Invoke-LocalLinux51DistroConsumer.ps1",
        "scripts/LocalLinux51Distro.Common.ps1",
        "scripts/Measure-LocalLinux51DistroEvidence.ps1",
        "scripts/Test-LocalLinux51DistroEvidence.ps1",
        "tools/LinuxPackageModuleSmoke/Program.cs",
        "tools/LinuxPackageModuleSmoke/consumer.csproj.in",
        "scripts/Initialize-LocalLinux51ModuleConsumer.sh",
        "scripts/Invoke-LocalLinux51ModuleConsumer.ps1",
        "scripts/LocalLinux51Module.Common.ps1",
        "scripts/Measure-LocalLinux51ModuleEvidence.ps1",
        "scripts/Test-LocalLinux51ModuleEvidence.ps1",
        "packaging/runtime/opencv-5.1.0-local-linux-module-consumer-evidence.json",
        "packaging/runtime/opencv-5.1.0-local-linux-module-consumer-evidence.schema.json",
        "tools/LinuxAotPackageSmoke/Program.cs",
        "tools/LinuxAotPackageSmoke/consumer.csproj.in",
        "scripts/Initialize-LocalLinux51AotProducer.sh",
        "scripts/Build-LocalLinux51AotConsumer.ps1",
        "scripts/Initialize-LocalLinux51AotConsumer.sh",
        "scripts/Invoke-LocalLinux51AotConsumer.sh",
        "scripts/LocalLinux51Aot.Common.ps1",
        "scripts/Measure-LocalLinux51AotEvidence.ps1",
        "scripts/Test-LocalLinux51AotEvidence.ps1",
        "scripts/Measure-WindowsArm6451Evidence.py",
        "scripts/Test-WindowsArm6451Evidence.ps1",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64-evidence.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64-evidence.schema.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/aot/Consumer.csproj",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/aot/consumer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/aot/execute.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/aot/execute.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/aot/global.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/aot/project.assets.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/aot/publish.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/aot/publish.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/aot/restore.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/aot/restore.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/aot/sdk-version.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/aot/three-frames.avi",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/aot/two-pixels.png",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/execution.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/inputs.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net10.0/Consumer.csproj",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net10.0/consumer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net10.0/execute.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net10.0/execute.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net10.0/global.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net10.0/project.assets.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net10.0/publish.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net10.0/publish.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net10.0/restore.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net10.0/restore.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net10.0/sdk-version.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net10.0/three-frames.avi",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net10.0/two-pixels.png",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net8.0/Consumer.csproj",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net8.0/consumer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net8.0/execute.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net8.0/execute.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net8.0/global.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net8.0/project.assets.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net8.0/publish.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net8.0/publish.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net8.0/restore.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net8.0/restore.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net8.0/sdk-version.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net8.0/three-frames.avi",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/consumer/net8.0/two-pixels.png",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/producer/build-plan.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/producer/inputs.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/producer/opencv-CMakeCXXCompiler.cmake",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/producer/opencv-CMakeCache.txt",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/producer/opencv-revision.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/producer/opencv_contrib-revision.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/producer/pe-audit.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/producer/pe-audit.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/producer/producer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/producer/wrapper-CMakeCXXCompiler.cmake",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/producer/wrapper-CMakeCache.txt",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/producer/wrapper-build.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/full/producer/wrapper-build.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/independent-artifact-audit.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/aot/Consumer.csproj",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/aot/consumer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/aot/execute.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/aot/execute.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/aot/global.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/aot/project.assets.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/aot/publish.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/aot/publish.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/aot/restore.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/aot/restore.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/aot/sdk-version.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/aot/three-frames.avi",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/aot/two-pixels.png",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/execution.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/inputs.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net10.0/Consumer.csproj",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net10.0/consumer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net10.0/execute.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net10.0/execute.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net10.0/global.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net10.0/project.assets.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net10.0/publish.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net10.0/publish.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net10.0/restore.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net10.0/restore.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net10.0/sdk-version.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net10.0/three-frames.avi",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net10.0/two-pixels.png",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net8.0/Consumer.csproj",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net8.0/consumer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net8.0/execute.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net8.0/execute.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net8.0/global.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net8.0/project.assets.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net8.0/publish.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net8.0/publish.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net8.0/restore.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net8.0/restore.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net8.0/sdk-version.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net8.0/three-frames.avi",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/consumer/net8.0/two-pixels.png",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/producer/build-plan.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/producer/inputs.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/producer/opencv-CMakeCXXCompiler.cmake",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/producer/opencv-CMakeCache.txt",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/producer/opencv-revision.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/producer/pe-audit.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/producer/pe-audit.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/producer/producer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/producer/wrapper-CMakeCXXCompiler.cmake",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/producer/wrapper-CMakeCache.txt",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/producer/wrapper-build.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/mini/producer/wrapper-build.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/runs/46445461523/artifacts.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/runs/46445461523/jobs.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-arm64/runs/46445461523/run.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86-evidence.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86-evidence.schema.json",
        "scripts/Measure-WindowsX8651Evidence.py",
        "scripts/Test-WindowsX8651Evidence.ps1",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/execution.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/inputs.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net10.0/Consumer.csproj",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net10.0/consumer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net10.0/execute.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net10.0/execute.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net10.0/global.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net10.0/project.assets.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net10.0/publish.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net10.0/publish.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net10.0/restore.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net10.0/restore.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net10.0/sdk-version.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net10.0/three-frames.avi",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net10.0/two-pixels.png",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net8.0/Consumer.csproj",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net8.0/consumer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net8.0/execute.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net8.0/execute.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net8.0/global.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net8.0/project.assets.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net8.0/publish.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net8.0/publish.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net8.0/restore.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net8.0/restore.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net8.0/sdk-version.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net8.0/three-frames.avi",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/consumer/net8.0/two-pixels.png",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/producer/build-plan.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/producer/inputs.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/producer/opencv-CMakeCXXCompiler.cmake",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/producer/opencv-CMakeCache.txt",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/producer/opencv-revision.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/producer/opencv_contrib-revision.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/producer/pe-audit.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/producer/pe-audit.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/producer/producer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/producer/wrapper-CMakeCXXCompiler.cmake",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/producer/wrapper-CMakeCache.txt",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/producer/wrapper-build.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/full/producer/wrapper-build.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/independent-artifact-audit.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/runs/46466003891/artifacts.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/runs/46466003891/jobs.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x86/runs/46466003891/run.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64-evidence.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64-evidence.schema.json",
        "scripts/Measure-WindowsX6451Evidence.py",
        "scripts/Test-WindowsX6451Evidence.ps1",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/aot/Consumer.csproj",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/aot/consumer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/aot/execute.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/aot/execute.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/aot/global.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/aot/project.assets.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/aot/publish.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/aot/publish.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/aot/restore.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/aot/restore.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/aot/sdk-version.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/aot/three-frames.avi",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/aot/two-pixels.png",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/execution.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/inputs.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net10.0/Consumer.csproj",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net10.0/consumer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net10.0/execute.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net10.0/execute.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net10.0/global.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net10.0/project.assets.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net10.0/publish.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net10.0/publish.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net10.0/restore.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net10.0/restore.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net10.0/sdk-version.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net10.0/three-frames.avi",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net10.0/two-pixels.png",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net8.0/Consumer.csproj",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net8.0/consumer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net8.0/execute.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net8.0/execute.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net8.0/global.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net8.0/project.assets.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net8.0/publish.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net8.0/publish.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net8.0/restore.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net8.0/restore.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net8.0/sdk-version.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net8.0/three-frames.avi",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/consumer/net8.0/two-pixels.png",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/producer/build-plan.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/producer/inputs.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/producer/opencv-CMakeCXXCompiler.cmake",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/producer/opencv-CMakeCache.txt",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/producer/opencv-revision.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/producer/opencv_contrib-revision.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/producer/pe-audit.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/producer/pe-audit.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/producer/producer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/producer/wrapper-CMakeCXXCompiler.cmake",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/producer/wrapper-CMakeCache.txt",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/producer/wrapper-build.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/full/producer/wrapper-build.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/independent-artifact-audit.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/aot/Consumer.csproj",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/aot/consumer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/aot/execute.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/aot/execute.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/aot/global.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/aot/project.assets.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/aot/publish.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/aot/publish.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/aot/restore.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/aot/restore.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/aot/sdk-version.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/aot/three-frames.avi",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/aot/two-pixels.png",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/execution.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/inputs.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net10.0/Consumer.csproj",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net10.0/consumer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net10.0/execute.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net10.0/execute.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net10.0/global.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net10.0/project.assets.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net10.0/publish.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net10.0/publish.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net10.0/restore.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net10.0/restore.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net10.0/sdk-version.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net10.0/three-frames.avi",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net10.0/two-pixels.png",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net8.0/Consumer.csproj",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net8.0/consumer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net8.0/execute.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net8.0/execute.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net8.0/global.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net8.0/project.assets.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net8.0/publish.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net8.0/publish.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net8.0/restore.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net8.0/restore.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net8.0/sdk-version.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net8.0/three-frames.avi",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/consumer/net8.0/two-pixels.png",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/producer/build-plan.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/producer/inputs.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/producer/opencv-CMakeCXXCompiler.cmake",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/producer/opencv-CMakeCache.txt",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/producer/opencv-revision.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/producer/pe-audit.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/producer/pe-audit.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/producer/producer.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/producer/wrapper-CMakeCXXCompiler.cmake",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/producer/wrapper-CMakeCache.txt",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/producer/wrapper-build.stderr.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/mini/producer/wrapper-build.stdout.log",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/runs/46475269463/artifacts.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/runs/46475269463/jobs.json",
        "packaging/runtime/opencv-5.1.0-hosted-windows-x64/runs/46475269463/run.json",
        ".github/workflows/windows-x64-51-preview.yml",
        "scripts/HostedWindowsX6451.ps1",
        "scripts/Test-WindowsX6451PreviewWorkflow.ps1",
        "packaging/runtime/runtime-windows-x64-51-preview.json",
        "packaging/runtime/runtime-windows-x64-51-preview.schema.json",
        "tools/HostedWindowsX64PackageSmoke/Program.cs",
        "tools/HostedWindowsX64PackageSmoke/consumer.csproj.in",
        "docs/articles/windows-x64-5.1-preview.md",
        ".github/workflows/windows-x86-51-preview.yml",
        "packaging/runtime/runtime-windows-x86-51-preview.json",
        "packaging/runtime/runtime-windows-x86-51-preview.schema.json",
        "scripts/HostedWindowsX8651.ps1",
        "scripts/Test-WindowsX8651PreviewWorkflow.ps1",
        "tools/HostedWindowsX86PackageSmoke/Program.cs",
        "tools/HostedWindowsX86PackageSmoke/consumer.csproj.in",
        "docs/articles/windows-x86-5.1-preview.md",
        ".github/workflows/windows-arm64-51-preview.yml",
        "packaging/runtime/runtime-windows-arm64-51-preview.json",
        "packaging/runtime/runtime-windows-arm64-51-preview.schema.json",
        "scripts/HostedWindowsArm6451.ps1",
        "scripts/Test-WindowsArm6451PreviewWorkflow.ps1",
        "tools/HostedWindowsArm64PackageSmoke/Program.cs",
        "tools/HostedWindowsArm64PackageSmoke/consumer.csproj.in",
        ".github/workflows/linux-native-aot-preview.yml",
        "packaging/runtime/runtime-hosted-linux-aot-preview.json",
        "packaging/runtime/runtime-hosted-linux-aot-preview.schema.json",
        "scripts/HostedLinux51Aot.py",
        "scripts/Initialize-HostedLinux51Aot.sh",
        "scripts/Test-HostedLinux51AotWorkflow.ps1",
        "tools/HostedLinuxAotPackageSmoke/Program.cs",
        "tools/HostedLinuxAotPackageSmoke/consumer.csproj.in",
        "scripts/Measure-HostedLinux51AotEvidence.py",
        "scripts/Test-HostedLinux51AotEvidence.ps1",
        "packaging/runtime/opencv-5.1.0-hosted-linux-aot-evidence.json",
        "packaging/runtime/opencv-5.1.0-hosted-linux-aot-evidence.schema.json",
        "packaging/runtime/opencv-5.1.0-local-linux-aot-evidence.json",
        "packaging/runtime/opencv-5.1.0-local-linux-aot-evidence.schema.json",
        "scripts/Build-Linux51HeadlessCandidate.py",
        "scripts/Initialize-Linux51HeadlessConsumer.sh",
        "scripts/Invoke-Linux51HeadlessConsumer.ps1",
        "scripts/Linux51Headless.Common.ps1",
        "scripts/Measure-Linux51HeadlessEvidence.ps1",
        "scripts/Test-Linux51HeadlessEvidence.ps1",
        "tools/LinuxHeadlessPackageSmoke/Program.cs",
        "tools/LinuxHeadlessPackageSmoke/consumer.csproj.in",
        "packaging/runtime/opencv-5.1.0-local-linux-headless-evidence.json",
        "packaging/runtime/opencv-5.1.0-local-linux-headless-evidence.schema.json",
        "packaging/release/opencv-5.1.0-local-headless-sbom/JYPPX.OpenCV.runtime.linux-x64.preview.5.1.0-headless.2963ce5.spdx.json",
        "packaging/release/opencv-5.1.0-local-headless-sbom/JYPPX.OpenCV.runtime.linux-x64.preview.mini.5.1.0-headless.2963ce5.spdx.json",
        "scripts/Initialize-LocalFedora51Producer.sh",
        "scripts/Build-LocalFedora51Candidate.py",
        "scripts/Audit-LocalFedora51Runtime.py",
        "scripts/New-LocalFedora51Packages.ps1",
        "scripts/Invoke-LocalFedora51Consumer.ps1",
        "scripts/LocalFedora51.Common.ps1",
        "scripts/Measure-LocalFedora51Evidence.ps1",
        "scripts/Test-LocalFedora51Evidence.ps1",
        "tools/LinuxPackageModuleSmoke/fedora-consumer.csproj.in",
        "packaging/runtime/runtime-fedora-5.1-local-consumer-rid-graph.json",
        "packaging/runtime/opencv-5.1.0-local-fedora44-evidence.json",
        "packaging/runtime/opencv-5.1.0-local-fedora44-evidence.schema.json",
        "scripts/Measure-LifecycleRefreshHosted51Evidence.ps1",
        "scripts/Test-LifecycleRefreshHosted51Evidence.ps1",
        "packaging/runtime/opencv-5.1.0-hosted-lifecycle-evidence.json",
        "packaging/runtime/opencv-5.1.0-hosted-lifecycle-evidence.schema.json",
        "scripts/Measure-GenericLinuxArm64Hosted51Evidence.ps1",
        "scripts/Test-GenericLinuxArm64Hosted51Evidence.ps1",
        "packaging/runtime/opencv-5.1.0-hosted-arm64-preview-evidence.json",
        "packaging/runtime/opencv-5.1.0-hosted-arm64-preview-evidence.schema.json",
        "scripts/Measure-GenericLinuxHosted51Evidence.ps1",
        "scripts/Test-GenericLinuxHosted51Evidence.ps1",
        "packaging/runtime/opencv-5.1.0-hosted-x64-preview-evidence.json",
        "packaging/runtime/opencv-5.1.0-hosted-x64-preview-evidence.schema.json",
        "scripts/Collect-Linux51ThirdPartyBuild.py",
        "scripts/New-Linux51ThirdPartyCandidates.py",
        "scripts/Invoke-Linux51ThirdPartyConsumer.ps1",
        "scripts/Measure-Linux51ThirdPartyEvidence.py",
        "scripts/Test-Linux51ThirdPartyEvidence.ps1",
        "packaging/release/opencv-5.1.0-linux-thirdparty-evidence.json",
        "packaging/release/opencv-5.1.0-linux-thirdparty-evidence.schema.json",
        "packaging/release/opencv-5.1.0-linux-thirdparty-sbom/JYPPX.OpenCV.runtime.linux-x64.preview.5.1.0-licenses.53a4b3d.spdx.json",
        "packaging/release/opencv-5.1.0-linux-thirdparty-sbom/JYPPX.OpenCV.runtime.linux-x64.preview.mini.5.1.0-licenses.53a4b3d.spdx.json",
        "packaging/release/opencv-5.1.0-linux-thirdparty-sbom/JYPPX.OpenCV.runtime.linux-x64.preview.5.1.0-headless-licenses.53a4b3d.spdx.json",
        "packaging/release/opencv-5.1.0-linux-thirdparty-sbom/JYPPX.OpenCV.runtime.linux-x64.preview.mini.5.1.0-headless-licenses.53a4b3d.spdx.json",
        "docs/articles/linux-5.1-local-preview.md",
        "scripts/Build-LocalLinux51Preview.ps1",
        "scripts/Audit-Linux51Runtime.py",
        "scripts/LocalLinux51.Common.ps1",
        "scripts/Measure-LocalLinux51Evidence.ps1",
        "scripts/Invoke-LocalLinux51Consumer.ps1",
        "scripts/Test-LocalLinux51Evidence.ps1",
        "scripts/Get-OpenCvElfSoversion.ps1",
        "scripts/Get-OpenCvElfSoversion.sh",
        "scripts/Test-OpenCvElfSonameSurface.ps1",
        "packaging/performance/native-aot-smoke-evidence.json",
        "packaging/performance/native-aot-smoke-evidence.schema.json",
        "packaging/performance/native-aot-trim-warning-ledger.json",
        "packaging/performance/native-aot-trim-warning-ledger.schema.json",
        "packaging/performance/typed-mat-native-lifetime-evidence.json",
        "packaging/performance/typed-mat-native-lifetime-evidence.schema.json",
        "packaging/performance/typed-mat-native-lifetime-evidence-5.1.0.json",
        "packaging/performance/typed-mat-native-lifetime-evidence-5.1.0.schema.json",
        "packaging/performance/typed-mat-owner-lifetime-matrix.json",
        "packaging/performance/typed-mat-owner-lifetime-matrix.schema.json",
        "packaging/performance/typed-mat-package-lifetime-5.1.0.json",
        "packaging/performance/typed-mat-package-lifetime-5.1.0.schema.json",
        "packaging/performance/typed-mat-package-lifetime-5.1.0/evidence.zip",
        "packaging/release/opencv-5.1.0-libpng-review-evidence.json",
        "packaging/release/opencv-5.1.0-libpng-default-runtime-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-libpng-first-attempt.json",
        "packaging/release/opencv-5.1.0-hosted-libpng-x64-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-libpng-x64-evidence.schema.json",
        "packaging/release/opencv-5.1.0-hosted-libpng-x64/evidence.zip",
        "scripts/HostedLibPng51X64Evidence.py",
        "scripts/Test-HostedLibPng51X64Evidence.ps1",
        "packaging/release/opencv-5.1.0-hosted-libpng-first-attempt/evidence.zip",
        "scripts/LibPng51HostedHistory.py",
        "scripts/Test-LibPng51HostedHistory.ps1",
        "packaging/release/opencv-5.1.0-libpng-default-runtime-evidence.schema.json",
        "packaging/release/opencv-5.1.0-libpng-default-runtime/evidence.zip",
        "packaging/release/opencv-5.1.0-libpng-default-flow-evolution.json",
        "scripts/Build-LibPng51Runtime.ps1",
        "scripts/Measure-LibPng51RuntimeProbe.py",
        "scripts/Measure-LibPng51BuildBinding.py",
        "scripts/New-LibPng51RuntimeCandidates.py",
        "scripts/Invoke-LibPng51LinuxConsumer.ps1",
        "scripts/LibPng51RuntimeEvidence.py",
        "scripts/Test-LibPng51RuntimeEvidence.ps1",
        "scripts/LibPng51DefaultHistory.py",
        "scripts/LibPng51DefaultHistory.Common.ps1",
        "scripts/Test-LibPng51DefaultFlowHistory.ps1",
        "packaging/release/opencv-5.1.0-libpng-review-evidence.schema.json",
        "packaging/release/opencv-5.1.0-libpng-review/evidence.zip",
        "packaging/runtime/patches/opencv-5.1.0-libpng-stream-detach.patch",
        "scripts/Apply-LibPng51StreamPatch.ps1",
        "scripts/Test-LibPng51StreamPatch.ps1",
        "scripts/Test-LibPng51ReviewEvidence.ps1",
        "scripts/LibPng51ReviewEvidence.py",
        "scripts/fixtures/libpng51-stream/CMakeLists.txt",
        "scripts/fixtures/libpng51-stream/stream_state.c",
        "scripts/fixtures/libpng51-stream/run-controls.py",
        "docs/articles/libpng-5.1-stream-review.md",
        "scripts/Measure-TypedMat51PackageLifetime.ps1",
        "scripts/TypedMatLifetime51Evidence.py",
        "scripts/fixtures/typed-mat-lifetime51/Consumer.csproj",
        "scripts/fixtures/typed-mat-lifetime51/Program.cs",
        "packaging/performance/typed-mat-target-framework-evidence.json",
        "packaging/performance/typed-mat-target-framework-evidence.schema.json",
        "packaging/video/runtime-async-video-contract.json",
        "packaging/video/runtime-async-video-contract.schema.json",
        "Directory.Build.props",
        "compatibility/opencv-5.1.0/dnn-diagnostics-internal.json",
        "global.json",
        "packaging/dnn/diagnostics-5.1.0-evidence.json",
        "packaging/dnn/diagnostics-5.1.0-evidence.schema.json",
        "packaging/dnn/diagnostics-5.1.0/evidence.zip",
        "scripts/DnnDiagnostics51Evidence.py",
        "scripts/Measure-DnnDiagnostics51Consumers.py",
        "scripts/Test-DnnDiagnostics51Evidence.ps1",
        "tools/DnnDiagnosticsProbe/DnnDiagnosticsProbe.csproj",
        "tools/DnnDiagnosticsProbe/Fixtures/README.md",
        "tools/DnnDiagnosticsProbe/Fixtures/absent-zero.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/absent-zero.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-ambiguous-scale.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-ambiguous-scale.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-axis-length.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-axis-length.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-axis.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-axis.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-duplicate-input.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-duplicate-input.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-length.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-length.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-scale-inf.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-scale-inf.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-scale-nan.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-scale-nan.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-scale-rank.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-scale-rank.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-scale-zero.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-scale-zero.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-scale.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-scale.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-zero-dtype.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/bad-zero-dtype.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/external-scale.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/external-scale.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/future-opset.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/future-opset.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/generate.py",
        "tools/DnnDiagnosticsProbe/Fixtures/identity.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/identity.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/implicit-axis.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/implicit-axis.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/manifest.json",
        "tools/DnnDiagnosticsProbe/Fixtures/negative-axis.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/negative-axis.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/per-channel.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/per-channel.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/qdq.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/qdq.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/signed-zero.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/signed-zero.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/tensor-attribute.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/tensor-attribute.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/unknown-rank.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/unknown-rank.probe.json",
        "tools/DnnDiagnosticsProbe/Fixtures/unsupported.onnx.base64",
        "tools/DnnDiagnosticsProbe/Fixtures/unsupported.probe.json",
        "tools/DnnDiagnosticsProbe/OnnxMetadata.cs",
        "tools/DnnDiagnosticsProbe/Probe.cs",
        "tools/DnnDiagnosticsProbe/ProbeChecks.cs",
        "tools/DnnDiagnosticsProbe/Program.cs",
        "tools/DnnDiagnosticsProbe/README.md",
        "packaging/dnn/runtime-dnn-diagnostics-contract.json",
        "packaging/dnn/runtime-dnn-diagnostics-contract.schema.json",
        "packaging/codec/image-format-policy.json",
        "packaging/codec/image-format-policy.schema.json",
        "packaging/runtime/runtime-support-contract.schema.json",
        "packaging/runtime/runtime-support-contract.json",
        "samples/AndroidSmoke/AndroidSmoke.csproj",
        "samples/AndroidSmoke/MainActivity.cs",
        "samples/Common/ModelAssetSupport.cs",
        "samples/ConsoleSamples/Program.cs",
        "samples/ConsoleSamples/ShowcaseRunner.cs",
        "samples/assets/models/model-assets.json",
        "scripts/Generate-Calib3DUpstreamMap.ps1",
        "scripts/Generate-CoreUpstreamMap.ps1",
        "scripts/Generate-DnnUpstreamMap.ps1",
        "scripts/Generate-DnnSuperresUpstreamMap.ps1",
        "scripts/Generate-DnnObjDetectUpstreamMap.ps1",
        "scripts/Generate-CcalibUpstreamMap.ps1",
        "scripts/Generate-SuperresUpstreamMap.ps1",
        "scripts/Generate-JuliaUpstreamMap.ps1",
        "scripts/Generate-RgbdUpstreamMap.ps1",
        "scripts/Generate-CudaArithmUpstreamMap.ps1",
        "scripts/Generate-CudaBgSegmUpstreamMap.ps1",
        "scripts/Generate-CudaFiltersUpstreamMap.ps1",
        "scripts/Generate-CudaImgProcUpstreamMap.ps1",
        "scripts/Generate-CudaCodecUpstreamMap.ps1",
        "scripts/Generate-CudaWarpingUpstreamMap.ps1",
        "scripts/Generate-WechatQRCodeUpstreamMap.ps1",
        "scripts/Generate-Cnn3DObjUpstreamMap.ps1",
        "scripts/Generate-SignalUpstreamMap.ps1",
        "scripts/Generate-DpmUpstreamMap.ps1",
        "scripts/Generate-HdfUpstreamMap.ps1",
        "scripts/Generate-TextUpstreamMap.ps1",
        "scripts/Generate-FeaturesUpstreamMap.ps1",
        "scripts/Generate-HighGuiUpstreamMap.ps1",
        "scripts/Generate-ImgProcUpstreamMap.ps1",
        "scripts/Generate-ImgCodecsUpstreamMap.ps1",
        "scripts/Generate-ManagedPublicApiBaseline.ps1",
        "scripts/Generate-MlUpstreamMap.ps1",
        "scripts/Generate-TrackingUpstreamMap.ps1",
        "scripts/Generate-StitchingUpstreamMap.ps1",
        "scripts/Generate-NativeAbiManifest.ps1",
        "scripts/Generate-NativeManagedBindingMap.ps1",
        "scripts/Test-NoUnpublishedCompatibilitySurface.ps1",
        "scripts/Generate-ObjDetectUpstreamMap.ps1",
        "scripts/Generate-PhotoUpstreamMap.ps1",
        "scripts/Generate-VideoUpstreamMap.ps1",
          "scripts/Build-AndroidRuntimeInput.ps1",
          "scripts/Build-OpenCV.ps1",
          "scripts/Apply-OpenCvSourcePatches.ps1",
          "scripts/Get-NativeRuntimeProfileEvidence.ps1",
          "scripts/Invoke-LifecycleRefreshContainerProducer.ps1",
          "scripts/Invoke-LifecycleRefreshContainerProducer.sh",
          "scripts/Test-LifecycleRefreshCandidateProducerSurface.ps1",
          "scripts/Test-LifecycleRefreshCandidatePackageSurface.ps1",
        "scripts/Test-LifecycleRefreshRuntimeInputArtifact.ps1",
        "scripts/Test-GenericLinuxFeasibilityContract.ps1",
        "scripts/Test-GenericLinuxPreviewMatrix.ps1",
        "scripts/New-GenericLinuxPreviewPackage.ps1",
        "scripts/Test-GenericLinuxPreviewPackageSurface.ps1",
        "scripts/Test-GenericLinuxPreviewRepositoryProvenance.ps1",
        "scripts/Test-Linux51PackageProvenanceEvidence.py",
        "packaging/release/opencv-5.1.0-linux-package-provenance-evidence.json",
        "packaging/release/opencv-5.1.0-linux-package-provenance/evidence.zip",
        "scripts/Test-GenericLinuxPreviewConsumer.ps1",
        "scripts/Test-GenericLinuxHosted51Consumer.ps1",
        "scripts/Test-GenericLinuxArm64PreviewMatrix.ps1",
        "scripts/Test-GenericLinuxArm64PreviewPackageSurface.ps1",
        "scripts/Test-GenericLinuxArm64PreviewConsumer.ps1",
        "scripts/Test-HeadlessRuntimeProfileContract.ps1",
        "scripts/Measure-HeadlessCandidateEvidence.ps1",
        "scripts/Test-HeadlessCandidateEvidence.ps1",
        "scripts/Test-GenericLinuxMuslFeasibilityContract.ps1",
        "scripts/Test-DomesticPlatformCertificationMatrix.ps1",
        "scripts/Test-OpenClTapiUmatContract.ps1",
        "scripts/Test-CapabilitiesJsonContract.ps1",
        "scripts/Measure-CapabilityProfileEvidence.ps1",
        "scripts/Test-CapabilityProfileEvidence.ps1",
        "scripts/ModernApi51Evidence.Common.ps1",
        "scripts/Measure-ModernApi51Evidence.ps1",
        "scripts/Test-ModernApi51Evidence.ps1",
        ".github/workflows/generic-linux-arm64-preview.yml",
        "scripts/Test-GitHubPackConsumerRestoreSurface.ps1",
        "scripts/Test-PackagedWindowsRuntimePeClosure.ps1",
          "packaging/runtime/patches/opencv-5.0.0-photo-ccm-instance-color-space.patch",
          "packaging/runtime/patches/opencv-5.1.0-photo-ccm-instance-color-space.patch",
          "scripts/New-RuntimeInputArtifact.ps1",
        "scripts/Get-SampleModelAssets.ps1",
        "scripts/New-ReleaseCandidateFinalCloseout.ps1",
        "scripts/New-NuGetPublicationBundle.ps1",
        "scripts/Test-NuGetPublicationManifest.ps1",
        "scripts/New-ReleasePackageSbom.ps1",
        "scripts/Test-ApiAbiBaselineContract.ps1",
        "scripts/Test-Calib3DUpstreamMap.ps1",
        "scripts/Test-CoreUpstreamMap.ps1",
        "scripts/Test-DnnUpstreamMap.ps1",
        "scripts/Test-DnnSuperresUpstreamMap.ps1",
        "scripts/Test-DnnObjDetectUpstreamMap.ps1",
        "scripts/Test-CcalibUpstreamMap.ps1",
        "scripts/Test-SuperresUpstreamMap.ps1",
        "scripts/Test-JuliaUpstreamMap.ps1",
        "scripts/Test-RgbdUpstreamMap.ps1",
        "scripts/Test-CudaArithmUpstreamMap.ps1",
        "scripts/Test-CudaBgSegmUpstreamMap.ps1",
        "scripts/Test-CudaFiltersUpstreamMap.ps1",
        "scripts/Test-CudaImgProcUpstreamMap.ps1",
        "scripts/Test-CudaCodecUpstreamMap.ps1",
        "scripts/Test-CudaWarpingUpstreamMap.ps1",
        "scripts/Test-WechatQRCodeUpstreamMap.ps1",
        "scripts/Test-Cnn3DObjUpstreamMap.ps1",
        "scripts/Test-SignalUpstreamMap.ps1",
        "scripts/Test-DpmUpstreamMap.ps1",
        "scripts/Test-HdfUpstreamMap.ps1",
        "scripts/Test-TextUpstreamMap.ps1",
        "scripts/Test-FeaturesUpstreamMap.ps1",
        "scripts/Test-HighGuiUpstreamMap.ps1",
        "scripts/Test-ImgProcUpstreamMap.ps1",
        "scripts/Test-LifecycleRefreshRuntimeMatrix.ps1",
        "scripts/Test-GitHubPackArtifactMatrixSurface.ps1",
        "scripts/Test-ManagedPackageIsolatedArtifactSurface.ps1",
        "scripts/Test-ManagedPackageStandaloneLocalConsumerCompile.ps1",
        "scripts/Test-MlUpstreamMap.ps1",
        "scripts/Test-TrackingUpstreamMap.ps1",
        "scripts/Test-StitchingUpstreamMap.ps1",
        "scripts/Test-ImgCodecsUpstreamMap.ps1",
        "scripts/Test-NativeManagedBindingMap.ps1",
        "scripts/Test-ObjDetectUpstreamMap.ps1",
        "scripts/Test-PhotoUpstreamMap.ps1",
        "scripts/Test-ReleaseCandidateFinalCloseout.ps1",
        "scripts/Test-ReleaseCandidateProvenance.ps1",
        "scripts/Test-ReleaseChangeControlRecord.ps1",
        "scripts/Test-ReleasePackageReproducibility.ps1",
        "scripts/Test-ReleasePackageSbom.ps1",
        "scripts/LocalPackageSbom51.Common.ps1",
        "scripts/Measure-LocalPackageSbom51Evidence.ps1",
        "scripts/Test-LocalPackageSbom51Evidence.ps1",
        "scripts/HostedWindows51Sbom.Common.ps1",
        "scripts/New-HostedWindows51PackageSbom.ps1",
        "scripts/Test-HostedWindows51PackageSbom.ps1",
        "packaging/release/opencv-5.1.0-hosted-windows-security-sbom-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-windows-security-sbom-evidence.schema.json",
        "scripts/HostedWindows51SecuritySbom.Common.ps1",
        "scripts/New-HostedWindows51SecurityPackageSbom.ps1",
        "scripts/Test-HostedWindows51SecurityPackageSbom.ps1",
        "packaging/release/opencv-5.1.0-hosted-windows-security-sbom/win-x64/JYPPX.OpenCV.CSharp.API.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-hosted-windows-security-sbom/win-x64/JYPPX.OpenCV.runtime.win-x64.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-hosted-windows-security-sbom/win-x64/JYPPX.OpenCV.runtime.win-x64.mini.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-hosted-windows-security-sbom/win-arm64/JYPPX.OpenCV.CSharp.API.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-hosted-windows-security-sbom/win-arm64/JYPPX.OpenCV.runtime.win-arm64.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-hosted-windows-security-sbom/win-arm64/JYPPX.OpenCV.runtime.win-arm64.mini.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-hosted-windows-security-sbom/win-x86/JYPPX.OpenCV.CSharp.API.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-hosted-windows-security-sbom/win-x86/JYPPX.OpenCV.runtime.win-x86.5.1.0.spdx.json",
        ".github/workflows/windows-x64-51-build-inputs.yml",
        "scripts/WindowsBuildInputRetention.Common.ps1",
        "scripts/Collect-Windows51BuildInputs.ps1",
        "scripts/Test-WindowsBuildInputRetention.ps1",
        "scripts/New-Windows51ThirdPartyCandidates.py",
        "scripts/Invoke-Windows51ThirdPartyConsumer.ps1",
        "scripts/Measure-Windows51ThirdPartyEvidence.py",
        "scripts/Test-Windows51ThirdPartyEvidence.py",
        "scripts/Test-Windows51ThirdPartyEvidence.ps1",
        "tools/Windows51ThirdPartyPackageSmoke/consumer.csproj.in",
        "packaging/release/opencv-5.1.0-windows-thirdparty-evidence.schema.json",
        "packaging/release/opencv-5.1.0-windows-thirdparty-evidence.json",
        "packaging/release/opencv-5.1.0-default-patch-flow-evidence.json",
        "packaging/release/opencv-5.1.0-default-patch-flow-evidence.schema.json",
        "packaging/release/opencv-5.1.0-default-patch-flow-evolution.json",
        "packaging/release/opencv-5.1.0-default-patch-flow/linux.json",
        "packaging/release/opencv-5.1.0-default-patch-flow/linux.log",
        "packaging/release/opencv-5.1.0-default-patch-flow/windows.json",
        "packaging/release/opencv-5.1.0-default-patch-flow/windows.log",
        "scripts/HistoricalBuild51.Common.ps1",
        "scripts/Test-Default51PatchFlowEvidence.ps1",
        "scripts/Test-Default51SourcePatchFlow.ps1",
        ".github/workflows/windows-51-security-rebuild.yml",
        "scripts/Collect-Windows51SecurityBuild.ps1",
        "scripts/Windows51Security.Common.ps1",
        "scripts/Test-Windows51SecurityBuild.ps1",
        "scripts/Test-Windows51SecurityWorkflow.ps1",
        ".github/workflows/linux-51-security-rebuild.yml",
        "packaging/runtime/runtime-hosted-linux-security-preview.json",
        "scripts/HostedLinux51Security.py",
        "scripts/Linux51Security.py",
        "scripts/Initialize-HostedLinux51Security.sh",
        "scripts/Test-HostedLinux51SecurityWorkflow.py",
        "scripts/Test-HostedLinux51SecurityWorkflow.ps1",
        ".github/workflows/linux-arm64-51-security-rebuild.yml",
        "packaging/runtime/runtime-hosted-linux-arm64-security-preview.json",
        "packaging/runtime/linux-arm64-security-images/ubuntu-index.json",
        "packaging/runtime/linux-arm64-security-images/ubuntu-arm64-manifest.json",
        "packaging/runtime/linux-arm64-security-images/debian-index.json",
        "packaging/runtime/linux-arm64-security-images/debian-arm64-manifest.json",
        "packaging/runtime/linux-arm64-security-images/fedora-index.json",
        "packaging/runtime/linux-arm64-security-images/fedora-arm64-manifest.json",
        "scripts/Build-Linux51Arm64SecurityCandidate.ps1",
        "scripts/Audit-Linux51Arm64Runtime.py",
        "scripts/Initialize-HostedLinux51Arm64Security.sh",
        "scripts/Test-HostedLinux51Arm64SecurityWorkflow.py",
        "scripts/Test-HostedLinux51Arm64SecurityWorkflow.ps1",
        "packaging/runtime/runtime-hosted-linux-arm64-security-aot-preview.json",
        "packaging/runtime/runtime-hosted-linux-arm64-security-aot-preview.schema.json",
        ".github/workflows/linux-arm64-51-security-aot-preview.yml",
        "scripts/HostedLinux51Arm64SecurityAot.py",
        "scripts/Test-HostedLinux51Arm64SecurityAotWorkflow.py",
        "scripts/Test-HostedLinux51Arm64SecurityAotWorkflow.ps1",
        "packaging/release/opencv-5.1.0-hosted-linux-arm64-security-aot-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-linux-arm64-security-aot-evidence.schema.json",
        "packaging/release/opencv-5.1.0-hosted-linux-arm64-security-aot/evidence.zip",
        "scripts/Test-HostedLinux51Arm64SecurityAotEvidence.py",
        "scripts/Test-HostedLinux51Arm64SecurityAotEvidence.ps1",
        "packaging/release/opencv-5.1.0-hosted-linux-arm64-security-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-linux-arm64-security-evidence.schema.json",
        "packaging/release/opencv-5.1.0-hosted-linux-arm64-security/evidence.zip",
        "scripts/Test-HostedLinux51Arm64SecurityEvidence.py",
        "scripts/Test-HostedLinux51Arm64SecurityEvidence.ps1",
        "packaging/release/opencv-5.1.0-local-alpine-security-evidence.json",
        "packaging/release/opencv-5.1.0-local-alpine-security-evidence.schema.json",
        "packaging/release/opencv-5.1.0-local-alpine-security/evidence.zip",
        "scripts/Collect-Alpine51SecurityBuild.py",
        "scripts/Invoke-Alpine51SecurityConsumer.py",
        "scripts/Initialize-Alpine51SecurityConsumer.sh",
        "scripts/Test-Alpine51SecurityEvidence.py",
        "scripts/Test-Alpine51SecurityEvidence.ps1",
        "packaging/release/opencv-5.1.0-local-alpine-mini-security-evidence.json",
        "packaging/release/opencv-5.1.0-local-alpine-mini-security-evidence.schema.json",
        "packaging/release/opencv-5.1.0-local-alpine-mini-security/evidence.zip",
        "scripts/Invoke-Alpine51MiniSecurityProducer.py",
        "scripts/Invoke-Alpine51MiniSecurityConsumer.py",
        "scripts/Test-Alpine51MiniSecurityEvidence.py",
        "scripts/Test-Alpine51MiniSecurityEvidence.ps1",
        "packaging/release/opencv-5.1.0-local-alpine-security-aot-evidence.json",
        "packaging/release/opencv-5.1.0-local-alpine-security-aot-evidence.schema.json",
        "packaging/release/opencv-5.1.0-local-alpine-security-aot/evidence.zip",
        "scripts/Alpine51SecurityAot.py",
        "scripts/Test-Alpine51SecurityAotEvidence.py",
        "scripts/Test-Alpine51SecurityAotEvidence.ps1",
        ".github/workflows/alpine-51-security-rebuild.yml",
        "scripts/HostedAlpine51Security.py",
        "scripts/Collect-HostedAlpine51SecurityBuild.py",
        "scripts/Initialize-HostedAlpine51SecurityConsumer.sh",
        "scripts/Test-HostedAlpine51SecurityWorkflow.py",
        "scripts/Test-HostedAlpine51SecurityWorkflow.ps1",
        ".github/workflows/fedora-51-security-rebuild.yml",
        ".github/workflows/headless-51-preview.yml",
        "scripts/HostedLinux51Headless.py",
        "packaging/release/opencv-5.1.0-local-headless-aot-evidence.json",
        "packaging/release/opencv-5.1.0-local-headless-aot-evidence.schema.json",
        "packaging/release/opencv-5.1.0-local-headless-aot/evidence.zip",
        "scripts/Headless51Aot.py",
        "scripts/Test-Headless51AotEvidence.py",
        "scripts/Test-Headless51AotEvidence.ps1",
        "tools/HeadlessAotPackageSmoke/Program.cs",
        "tools/HeadlessAotPackageSmoke/consumer.csproj.in",
        "packaging/release/opencv-5.1.0-hosted-linux-headless-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-linux-headless-evidence.schema.json",
        "packaging/release/opencv-5.1.0-hosted-linux-headless/evidence.zip",
        "scripts/Test-HostedLinux51HeadlessEvidence.py",
        "scripts/Test-HostedLinux51HeadlessEvidence.ps1",
        "scripts/New-HostedLinux51HeadlessSbom.py",
        "packaging/release/opencv-5.1.0-hosted-linux-headless-sbom/JYPPX.OpenCV.CSharp.API.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-hosted-linux-headless-sbom/JYPPX.OpenCV.runtime.linux-x64.preview.5.1.0-headless.6f9402c.spdx.json",
        "packaging/release/opencv-5.1.0-hosted-linux-headless-sbom/JYPPX.OpenCV.runtime.linux-x64.preview.mini.5.1.0-headless.6f9402c.spdx.json",
        "scripts/Test-HostedLinux51HeadlessWorkflow.py",
        "scripts/Test-HostedLinux51HeadlessWorkflow.ps1",
        "scripts/HostedFedora51Security.py",
        "scripts/Collect-HostedFedora51SecurityBuild.py",
        "scripts/Initialize-HostedFedora51SecurityConsumer.sh",
        "scripts/Test-HostedFedora51SecurityWorkflow.py",
        "scripts/Test-HostedFedora51SecurityWorkflow.ps1",
        "packaging/release/opencv-5.1.0-hosted-android-arm64-build-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-android-arm64-build-evidence.schema.json",
        "packaging/release/opencv-5.1.0-hosted-android-arm64-build/evidence.zip",
        "scripts/Test-Android51Arm64BuildEvidence.py",
        "scripts/Test-Android51Arm64BuildEvidence.ps1",
        "packaging/release/opencv-5.1.0-hosted-android-arm32-build-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-android-arm32-build-evidence.schema.json",
        "packaging/release/opencv-5.1.0-hosted-android-arm32-build/evidence.zip",
        "scripts/Test-Android51Arm32BuildEvidence.py",
        "scripts/Test-Android51Arm32BuildEvidence.ps1",
        "scripts/Android51Arm32Build.py",
        "scripts/Test-Android51Arm32BuildWorkflow.py",
        "scripts/Test-Android51Arm32BuildWorkflow.ps1",
        "scripts/Android51Arm64Build.py",
        "scripts/Test-Android51Arm64BuildWorkflow.py",
        "scripts/Test-Android51Arm64BuildWorkflow.ps1",
        "scripts/Android51Preview.py",
        "scripts/Android51Elf.py",
        "scripts/Test-Android51PreviewWorkflow.py",
        "scripts/Test-Android51PreviewWorkflow.ps1",
        "scripts/Test-Android51ToolchainSetup.ps1",
        "scripts/Test-Android51SmokeCompilation.ps1",
        "scripts/Test-Android51PreviewEvidence.py",
        "scripts/Test-Android51PreviewEvidence.ps1",
        "packaging/release/opencv-5.1.0-hosted-android-x64-preview-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-android-x64-preview-evidence.schema.json",
        "packaging/release/opencv-5.1.0-hosted-android-x64-preview/evidence.zip",
        "scripts/Test-Android51X86PreviewEvidence.py",
        "scripts/Test-Android51X86PreviewEvidence.ps1",
        "packaging/release/opencv-5.1.0-hosted-android-x86-preview-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-android-x86-preview-evidence.schema.json",
        "packaging/release/opencv-5.1.0-hosted-android-x86-preview/evidence.zip",
        "packaging/release/opencv-5.1.0-final173-source-validation-evidence.json",
        "packaging/release/opencv-5.1.0-final173-source-validation-evidence.schema.json",
        "packaging/release/opencv-5.1.0-final173-source-validation/evidence.zip",
        "scripts/Test-ProjectInvariant173Evidence.py",
        "scripts/Test-ProjectInvariant173Evidence.ps1",
        "packaging/release/opencv-5.1.0-final165-source-validation-evidence.json",
        "packaging/release/opencv-5.1.0-final165-source-validation/evidence.zip",
        "scripts/RuntimeInput51History.Common.ps1",
        "scripts/Test-RuntimeInput51History.ps1",
        "packaging/release/opencv-5.1.0-hosted-fedora-security-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-fedora-security-evidence.schema.json",
        "packaging/release/opencv-5.1.0-hosted-fedora-security/evidence.zip",
        "scripts/Test-HostedFedora51SecurityEvidence.py",
        "scripts/Test-HostedFedora51SecurityEvidence.ps1",
        "packaging/release/opencv-5.1.0-hosted-alpine-security-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-alpine-security-evidence.schema.json",
        "packaging/release/opencv-5.1.0-hosted-alpine-security/evidence.zip",
        "scripts/Test-HostedAlpine51SecurityEvidence.py",
        "scripts/Test-HostedAlpine51SecurityEvidence.ps1",
        "scripts/Repair-Alpine51HostSdkMetadata.ps1",
        "packaging/release/opencv-5.1.0-hosted-linux-security-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-linux-security-evidence.schema.json",
        "packaging/release/opencv-5.1.0-hosted-linux-security/evidence.zip",
        "scripts/Test-HostedLinux51SecurityEvidence.py",
        "scripts/Test-HostedLinux51SecurityEvidence.ps1",
        "packaging/release/opencv-5.1.0-hosted-linux-security-refresh-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-linux-security-refresh-evidence.schema.json",
        "packaging/release/opencv-5.1.0-hosted-linux-security-refresh/evidence.zip",
        "scripts/Test-HostedLinux51SecurityRefreshEvidence.py",
        "scripts/Test-HostedLinux51SecurityRefreshEvidence.ps1",
        "packaging/release/opencv-5.1.0-hosted-linux-security-sbom-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-linux-security-sbom-evidence.schema.json",
        "packaging/release/opencv-5.1.0-hosted-linux-security-sbom/linux-x64/JYPPX.OpenCV.CSharp.API.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-hosted-linux-security-sbom/linux-x64/JYPPX.OpenCV.runtime.linux-x64.preview.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-hosted-linux-security-sbom/linux-x64/JYPPX.OpenCV.runtime.linux-x64.preview.mini.5.1.0.spdx.json",
        "scripts/HostedLinux51SecuritySbom.Common.ps1",
        "scripts/New-HostedLinux51SecurityPackageSbom.ps1",
        "scripts/Test-HostedLinux51SecurityPackageSbom.ps1",
        ".github/workflows/linux-51-security-aot-preview.yml",
        "packaging/runtime/runtime-hosted-linux-security-aot-preview.json",
        "packaging/runtime/runtime-hosted-linux-security-aot-preview.schema.json",
        "packaging/runtime/runtime-hosted-linux-security-refresh-aot-preview.json",
        "packaging/runtime/runtime-hosted-linux-security-refresh-aot-preview.schema.json",
        "scripts/HostedLinux51SecurityAot.py",
        "scripts/Initialize-HostedLinux51SecurityAot.sh",
        "scripts/Test-HostedLinux51SecurityAotWorkflow.py",
        "scripts/Test-HostedLinux51SecurityAotWorkflow.ps1",
        "packaging/release/opencv-5.1.0-hosted-linux-security-aot-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-linux-security-aot-evidence.schema.json",
        "packaging/release/opencv-5.1.0-hosted-linux-security-aot/evidence.zip",
        "scripts/Test-HostedLinux51SecurityAotEvidence.py",
        "scripts/Test-HostedLinux51SecurityAotEvidence.ps1",
        "packaging/release/opencv-5.1.0-hosted-linux-security-refresh-aot-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-linux-security-refresh-aot-evidence.schema.json",
        "packaging/release/opencv-5.1.0-hosted-linux-security-refresh-aot/evidence.zip",
        "scripts/Test-HostedLinux51SecurityRefreshAotEvidence.py",
        "scripts/Test-HostedLinux51SecurityRefreshAotEvidence.ps1",
        "packaging/release/opencv-5.1.0-windows-security-evidence.json",
        "packaging/release/opencv-5.1.0-windows-security-evidence.schema.json",
        "packaging/release/opencv-5.1.0-windows-security/evidence.zip",
        "scripts/Test-Windows51SecurityEvidence.py",
        "scripts/Test-Windows51SecurityEvidence.ps1",
        "scripts/Test-HostedProtobuf51Evidence.py",
        "scripts/Test-HostedProtobuf51Evidence.ps1",
        "packaging/release/opencv-5.1.0-hosted-protobuf-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-protobuf-evidence.schema.json",
        "packaging/release/opencv-5.1.0-hosted-protobuf/evidence.zip",
        "packaging/release/opencv-5.1.0-protobuf-remediation-evidence.json",
        "packaging/release/opencv-5.1.0-protobuf-remediation-evidence.schema.json",
        "packaging/release/opencv-5.1.0-protobuf-remediation/windows-build.zip",
        "packaging/release/opencv-5.1.0-protobuf-remediation/windows-consumers.zip",
        "packaging/release/opencv-5.1.0-protobuf-remediation/linux-build.zip",
        "packaging/release/opencv-5.1.0-protobuf-remediation/linux-consumers.zip",
        "packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch",
        "scripts/Apply-Protobuf51SecurityPatch.ps1",
        "scripts/Build-Protobuf51RemediatedCandidate.ps1",
        "scripts/Test-Protobuf51SecurityPatch.ps1",
        "scripts/New-Protobuf51SecurityCandidates.py",
        "scripts/Invoke-Protobuf51LinuxConsumer.ps1",
        "scripts/Measure-Protobuf51RemediationEvidence.py",
        "scripts/Test-Protobuf51RemediationEvidence.ps1",
        "scripts/Test-Protobuf51RemediationEvidence.py",
        "packaging/release/opencv-5.1.0-protobuf-security-evidence.json",
        "packaging/release/opencv-5.1.0-protobuf-security-evidence.schema.json",
        "packaging/release/opencv-5.1.0-protobuf-security/api/cve-2022-1941-fix.json",
        "packaging/release/opencv-5.1.0-protobuf-security/api/github-advisories-request.json",
        "packaging/release/opencv-5.1.0-protobuf-security/api/github-advisories.json",
        "packaging/release/opencv-5.1.0-protobuf-security/api/osv-java-request.json",
        "packaging/release/opencv-5.1.0-protobuf-security/api/osv-java.json",
        "packaging/release/opencv-5.1.0-protobuf-security/api/osv-python-request.json",
        "packaging/release/opencv-5.1.0-protobuf-security/api/osv-python.json",
        "packaging/release/opencv-5.1.0-protobuf-security/api/upstream-3.19.5-compare.json",
        "packaging/release/opencv-5.1.0-protobuf-security/api/upstream-message-set-fix.patch",
        "packaging/release/opencv-5.1.0-protobuf-security/control-build.json",
        "packaging/release/opencv-5.1.0-protobuf-security/linux-fixed-control/compile.stderr.log",
        "packaging/release/opencv-5.1.0-protobuf-security/linux-fixed-control/compile.stdout.log",
        "packaging/release/opencv-5.1.0-protobuf-security/linux-fixed-control/probe.stderr.log",
        "packaging/release/opencv-5.1.0-protobuf-security/linux-fixed-control/probe.stdout.json",
        "packaging/release/opencv-5.1.0-protobuf-security/linux-fixed-control/run.json",
        "packaging/release/opencv-5.1.0-protobuf-security/linux-original/compile.stderr.log",
        "packaging/release/opencv-5.1.0-protobuf-security/linux-original/compile.stdout.log",
        "packaging/release/opencv-5.1.0-protobuf-security/linux-original/probe.stderr.log",
        "packaging/release/opencv-5.1.0-protobuf-security/linux-original/probe.stdout.json",
        "packaging/release/opencv-5.1.0-protobuf-security/linux-original/run.json",
        "packaging/release/opencv-5.1.0-protobuf-security/probe-binaries.zip",
        "packaging/release/opencv-5.1.0-protobuf-security/probe-source.cpp",
        "packaging/release/opencv-5.1.0-protobuf-security/source-review.zip",
        "packaging/release/opencv-5.1.0-protobuf-security/windows-original/compile.stderr.log",
        "packaging/release/opencv-5.1.0-protobuf-security/windows-original/compile.stdout.log",
        "packaging/release/opencv-5.1.0-protobuf-security/windows-original/probe.stderr.log",
        "packaging/release/opencv-5.1.0-protobuf-security/windows-original/probe.stdout.json",
        "packaging/release/opencv-5.1.0-protobuf-security/windows-original/run.json",
        "scripts/Invoke-ProtobufMessageSetProbe.py",
        "scripts/Measure-Protobuf51SecurityEvidence.py",
        "scripts/Test-Protobuf51SecurityEvidence.ps1",
        "scripts/Test-Protobuf51SecurityEvidence.py",
        "tools/ProtobufMessageSetProbe/Program.cpp",
        "packaging/release/opencv-5.1.0-windows-thirdparty/execution.json",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net10.0/Consumer.csproj",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net10.0/NuGet.Config",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net10.0/Program.cs",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net10.0/consumer.json",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net10.0/execute.stderr.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net10.0/execute.stdout.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net10.0/global.json",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net10.0/obj/project.assets.json",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net10.0/publish.stderr.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net10.0/publish.stdout.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net10.0/restore.stderr.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net10.0/restore.stdout.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net10.0/results/three-frames.avi",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net10.0/results/two-pixels.png",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net10.0/sdk.stderr.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net10.0/sdk.stdout.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net8.0/Consumer.csproj",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net8.0/NuGet.Config",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net8.0/Program.cs",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net8.0/consumer.json",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net8.0/execute.stderr.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net8.0/execute.stdout.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net8.0/global.json",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net8.0/obj/project.assets.json",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net8.0/publish.stderr.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net8.0/publish.stdout.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net8.0/restore.stderr.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net8.0/restore.stdout.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net8.0/results/three-frames.avi",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net8.0/results/two-pixels.png",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net8.0/sdk.stderr.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full-net8.0/sdk.stdout.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full/additions.zip",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full/candidate.spdx.json",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full/metadata.zip",
        "packaging/release/opencv-5.1.0-windows-thirdparty/full/original-metadata.zip",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net10.0/Consumer.csproj",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net10.0/NuGet.Config",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net10.0/Program.cs",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net10.0/consumer.json",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net10.0/execute.stderr.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net10.0/execute.stdout.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net10.0/global.json",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net10.0/obj/project.assets.json",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net10.0/publish.stderr.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net10.0/publish.stdout.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net10.0/restore.stderr.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net10.0/restore.stdout.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net10.0/results/three-frames.avi",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net10.0/results/two-pixels.png",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net10.0/sdk.stderr.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net10.0/sdk.stdout.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net8.0/Consumer.csproj",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net8.0/NuGet.Config",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net8.0/Program.cs",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net8.0/consumer.json",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net8.0/execute.stderr.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net8.0/execute.stdout.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net8.0/global.json",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net8.0/obj/project.assets.json",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net8.0/publish.stderr.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net8.0/publish.stdout.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net8.0/restore.stderr.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net8.0/restore.stdout.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net8.0/results/three-frames.avi",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net8.0/results/two-pixels.png",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net8.0/sdk.stderr.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini-net8.0/sdk.stdout.log",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini/additions.zip",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini/candidate.spdx.json",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini/metadata.zip",
        "packaging/release/opencv-5.1.0-windows-thirdparty/mini/original-metadata.zip",
        "scripts/Collect-Windows51ComponentGraph.py",
        "scripts/Reproduce-Windows51NasmInputs.py",
        "scripts/Measure-Windows51ComponentEvidence.py",
        "scripts/Test-Windows51ComponentEvidence.py",
        "scripts/Test-Windows51ComponentEvidence.ps1",
        "packaging/release/opencv-5.1.0-windows-components-evidence.schema.json",
        "packaging/release/opencv-5.1.0-windows-components-evidence.json",
        "packaging/release/opencv-5.1.0-windows-components/full-graph.json.gz",
        "packaging/release/opencv-5.1.0-windows-components/mini-graph.json.gz",
        "packaging/release/opencv-5.1.0-windows-components/official-sources.json.gz",
        "packaging/release/opencv-5.1.0-windows-components/source-notices.zip",
        "packaging/release/opencv-5.1.0-windows-components/nasm-reproduction.json",
        "packaging/release/opencv-5.1.0-windows-components/nasm-reproduction-files.zip",
        "scripts/Measure-Windows51BuildInputEvidence.py",
        "scripts/Test-Windows51BuildInputEvidence.ps1",
        "packaging/release/opencv-5.1.0-windows-build-inputs-evidence.schema.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs-evidence.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/run.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/jobs.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/artifacts.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/validate-job.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/failed-runs/46490908752/run.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/failed-runs/46490908752/jobs.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/failed-runs/46490908752/failure-job.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/failed-runs/46492821411/run.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/failed-runs/46492821411/jobs.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/failed-runs/46492821411/failure-job.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/failed-runs/46496226308/run.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/failed-runs/46496226308/jobs.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/failed-runs/46496226308/failure-job.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/failed-runs/46496226308/rejected-tracking-log.tlog",
        "packaging/release/opencv-5.1.0-windows-build-inputs/failed-runs/46496226308/rejected-tracking-log-path.txt",
        "packaging/release/opencv-5.1.0-windows-build-inputs/failed-runs/46499575697/run.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/failed-runs/46499575697/jobs.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/failed-runs/46499575697/failure-job.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/full/producer/producer.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/full/producer/inputs.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/full/producer/build-plan.stdout.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/full/producer/wrapper-build.stdout.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/full/producer/pe-audit.stdout.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/full/producer/build-inputs/manifest.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/full/producer/build-inputs/retention.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/full/consumer/inputs.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/full/consumer/execution.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/full/consumer/net8.0/consumer.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/full/consumer/net8.0/execute.stdout.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/full/consumer/net8.0/execute.stderr.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/full/consumer/net10.0/consumer.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/full/consumer/net10.0/execute.stdout.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/full/consumer/net10.0/execute.stderr.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/full/consumer/aot/consumer.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/full/consumer/aot/execute.stdout.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/full/consumer/aot/execute.stderr.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/mini/producer/producer.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/mini/producer/inputs.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/mini/producer/build-plan.stdout.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/mini/producer/wrapper-build.stdout.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/mini/producer/pe-audit.stdout.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/mini/producer/build-inputs/manifest.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/mini/producer/build-inputs/retention.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/mini/consumer/inputs.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/mini/consumer/execution.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/mini/consumer/net8.0/consumer.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/mini/consumer/net8.0/execute.stdout.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/mini/consumer/net8.0/execute.stderr.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/mini/consumer/net10.0/consumer.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/mini/consumer/net10.0/execute.stdout.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/mini/consumer/net10.0/execute.stderr.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/mini/consumer/aot/consumer.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs/mini/consumer/aot/execute.stdout.log",
        "packaging/release/opencv-5.1.0-windows-build-inputs/mini/consumer/aot/execute.stderr.log",
        "packaging/release/opencv-5.1.0-hosted-windows-sbom-evidence.schema.json",
        "packaging/release/opencv-5.1.0-hosted-windows-sbom-evidence.json",
        "packaging/release/opencv-5.1.0-hosted-windows-sbom/win-x64/JYPPX.OpenCV.CSharp.API.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-hosted-windows-sbom/win-x64/JYPPX.OpenCV.runtime.win-x64.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-hosted-windows-sbom/win-x64/JYPPX.OpenCV.runtime.win-x64.mini.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-hosted-windows-sbom/win-arm64/JYPPX.OpenCV.CSharp.API.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-hosted-windows-sbom/win-arm64/JYPPX.OpenCV.runtime.win-arm64.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-hosted-windows-sbom/win-arm64/JYPPX.OpenCV.runtime.win-arm64.mini.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-hosted-windows-sbom/win-x86/JYPPX.OpenCV.CSharp.API.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-hosted-windows-sbom/win-x86/JYPPX.OpenCV.runtime.win-x86.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-local-sbom-evidence.schema.json",
        "packaging/release/opencv-5.1.0-local-sbom-evidence.json",
        "packaging/release/opencv-5.1.0-local-sbom/JYPPX.OpenCV.CSharp.API.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-local-sbom/JYPPX.OpenCV.runtime.win-x64.5.1.0.spdx.json",
        "packaging/release/opencv-5.1.0-local-sbom/JYPPX.OpenCV.runtime.win-x64.mini.5.1.0.spdx.json",
        "scripts/Test-ReleaseReadinessContract.ps1",
        "scripts/Test-ReleaseNotesContract.ps1",
        "scripts/Test-ReleaseSigningBoundary.ps1",
        "scripts/Test-SampleModelAssetContract.ps1",
        "scripts/Test-NuGetRepositorySignedPackage.ps1",
        "scripts/Test-NuGetRepositorySigningBoundary.ps1",
        "scripts/Test-ImageAdapterLicenseGate.ps1",
        "scripts/AvifIcc51History.Common.ps1",
        "scripts/Test-AvifIcc51HistoricalPackageScope.ps1",
        "scripts/RepositoryScan.Common.ps1",
        "scripts/Test-RepositoryScanScope.ps1",
        "scripts/Test-VersionNeutralNaming.ps1",
        "scripts/Test-ConsumerFacingNaming.ps1",
        "scripts/Invoke-ProjectInvariantEvidence.py",
        "scripts/Test-PackageMetadataNeutrality.ps1",
        "scripts/Test-ReleaseSupportContract.ps1",
        "scripts/Test-VideoIORegistrySurface.ps1",
        "scripts/Test-VideoIOUpstreamMap.ps1",
        "scripts/Test-VideoUpstreamMap.ps1",
        "scripts/Test-WorkflowInvariantCoverage.ps1",
        "docs/releases/README.md",
        "docs/releases/5.0.0-preview.1.md",
        "docs/releases/5.0.0.md",
        "docs/releases/5.1.0.md",
        "src/OpenCvSharp.Native/generated/native_abi_manifest.txt",
        "src/OpenCvSharp.Native/generated/native_abi_mini_manifest.txt",
        "src/OpenCvSharp.Native/include/open_cv_sharp/highgui/highgui.h",
        "src/OpenCvSharp.Native/src/highgui/highgui.cpp",
        "src/OpenCvSharp.Native/include/open_cv_sharp/stitching/stitching.h",
        "src/OpenCvSharp.Native/src/stitching/stitching.cpp",
        "src/OpenCvSharp.Native/src/stitching/stitching_handles.h",
        "src/OpenCvSharp.Native/src/imgproc.cpp",
        "src/OpenCvSharp.Native/tests/native_smoke.cpp",
        "src/OpenCvSharp/ImgProc/Cv2.RemainingParity.cs",
        "src/OpenCvSharp/ImgProc/FontFace.cs",
        "src/OpenCvSharp/Plot/Plot2d.cs",
        "src/OpenCvSharp/Plot/PlotCv2.cs",
        "src/OpenCvSharp/BioInspired/BioInspiredCv2.cs",
        "src/OpenCvSharp/BioInspired/BioInspiredStringConvert.cs",
        "src/OpenCvSharp/BioInspired/Retina.cs",
        "src/OpenCvSharp/BioInspired/RetinaColorSamplingMethod.cs",
        "src/OpenCvSharp/BioInspired/RetinaFastToneMapping.cs",
        "src/OpenCvSharp/BioInspired/RetinaMagnoParameters.cs",
        "src/OpenCvSharp/BioInspired/RetinaParameters.cs",
        "src/OpenCvSharp/BioInspired/RetinaParvoParameters.cs",
        "src/OpenCvSharp/BioInspired/SegmentationParameters.cs",
        "src/OpenCvSharp/BioInspired/TransientAreasSegmentationModule.cs",
        "src/OpenCvSharp.Native/src/bioinspired/bioinspired.cpp",
        "src/OpenCvSharp.Native/src/bioinspired/bioinspired_handles.h",
        "tests/OpenCvSharp.Tests/BioInspired/BioInspiredTests.cs",
        "src/OpenCvSharp/PhaseUnwrapping/HistogramPhaseUnwrapping.cs",
        "src/OpenCvSharp/PhaseUnwrapping/HistogramPhaseUnwrappingParams.cs",
        "src/OpenCvSharp/PhaseUnwrapping/PhaseUnwrappingCv2.cs",
        "src/OpenCvSharp/PhaseUnwrapping/PhaseUnwrappingObject.cs",
        "src/OpenCvSharp.Native/src/phase_unwrapping/phase_unwrapping.cpp",
        "src/OpenCvSharp.Native/src/phase_unwrapping/phase_unwrapping_handles.h",
        "tests/OpenCvSharp.Tests/PhaseUnwrapping/PhaseUnwrappingTests.cs",
        "src/OpenCvSharp/Hfs/HfsSegment.cs",
        "src/OpenCvSharp/Hfs/HfsSegmentParams.cs",
        "src/OpenCvSharp/Hfs/HfsCv2.cs",
        "src/OpenCvSharp/Internal/Interop/NativeHfsSegmentHandle.cs",
        "src/OpenCvSharp/Internal/Interop/NativeMethods.Hfs.DllImport.cs",
        "src/OpenCvSharp/Internal/Interop/NativeMethods.Hfs.LibraryImport.cs",
        "src/OpenCvSharp.Native/include/open_cv_sharp/hfs/hfs.h",
        "src/OpenCvSharp.Native/src/hfs/hfs.cpp",
        "src/OpenCvSharp.Native/src/hfs/hfs_handles.h",
        "tests/OpenCvSharp.Tests/Hfs/HfsTests.cs",
        "src/OpenCvSharp/Fuzzy/FuzzyCv2.cs",
        "src/OpenCvSharp/Fuzzy/FuzzyFunctionType.cs",
        "src/OpenCvSharp/Fuzzy/FuzzyInpaintAlgorithm.cs",
        "src/OpenCvSharp/Internal/Interop/NativeMethods.Fuzzy.DllImport.cs",
        "src/OpenCvSharp/Internal/Interop/NativeMethods.Fuzzy.LibraryImport.cs",
        "src/OpenCvSharp.Native/include/open_cv_sharp/fuzzy/fuzzy.h",
        "src/OpenCvSharp.Native/src/fuzzy/fuzzy.cpp",
        "tests/OpenCvSharp.Tests/Fuzzy/FuzzyTests.cs",
        "src/OpenCvSharp/Rapid/RapidCv2.cs",
        "src/OpenCvSharp/Rapid/RapidResult.cs",
        "src/OpenCvSharp/Rapid/RapidTracker.cs",
        "src/OpenCvSharp/Rapid/RapidSilhouetteTracker.cs",
        "src/OpenCvSharp/Rapid/OlsTracker.cs",
        "src/OpenCvSharp/Internal/Interop/NativeMethods.Rapid.DllImport.cs",
        "src/OpenCvSharp/Internal/Interop/NativeMethods.Rapid.LibraryImport.cs",
        "src/OpenCvSharp.Native/include/open_cv_sharp/rapid/rapid.h",
        "src/OpenCvSharp.Native/src/rapid/rapid.cpp",
        "src/OpenCvSharp.Native/src/rapid/rapid_handles.h",
        "tests/OpenCvSharp.Tests/Rapid/RapidTests.cs",
        "src/OpenCvSharp/Shape/ShapeCv2.cs",
        "src/OpenCvSharp/Shape/HistogramCostExtractor.cs",
        "src/OpenCvSharp/Shape/NormHistogramCostExtractor.cs",
        "src/OpenCvSharp/Shape/EMDHistogramCostExtractor.cs",
        "src/OpenCvSharp/Shape/ChiHistogramCostExtractor.cs",
        "src/OpenCvSharp/Shape/EMDL1HistogramCostExtractor.cs",
        "src/OpenCvSharp/Shape/ShapeDistanceExtractor.cs",
        "src/OpenCvSharp/Shape/ShapeContextDistanceExtractor.cs",
        "src/OpenCvSharp/Shape/HausdorffDistanceExtractor.cs",
        "src/OpenCvSharp/Internal/Interop/NativeMethods.Shape.DllImport.cs",
        "src/OpenCvSharp/Internal/Interop/NativeMethods.Shape.LibraryImport.cs",
        "src/OpenCvSharp.Native/include/open_cv_sharp/shape/shape.h",
        "src/OpenCvSharp.Native/src/shape/shape.cpp",
        "src/OpenCvSharp.Native/src/shape/shape_handles.h",
        "tests/OpenCvSharp.Tests/Shape/ShapeTests.cs",
        "src/OpenCvSharp/Internal/Interop/NativeBlenderHandle.cs",
        "src/OpenCvSharp/Internal/Interop/NativeFeaturesMatcherHandle.cs",
        "src/OpenCvSharp/Internal/Interop/NativeHighGuiCallbackRegistrationHandle.cs",
        "src/OpenCvSharp/Internal/CodecBufferLease.cs",
        "scripts/Test-CodecBufferLeasePrototype.ps1",
        "src/OpenCvSharp/Properties/InternalsVisibleTo.cs",
        "src/OpenCvSharp/Internal/Interop/NativeMethods.HighGui.DllImport.cs",
        "src/OpenCvSharp/Internal/Interop/NativeMethods.HighGui.LibraryImport.cs",
        "src/OpenCvSharp/Internal/Interop/NativeImageFeaturesHandle.cs",
        "src/OpenCvSharp/Internal/Interop/NativeMatchesInfoHandle.cs",
        "src/OpenCvSharp/Internal/Interop/NativeEstimatorHandle.cs",
        "src/OpenCvSharp/Internal/Interop/NativeMethods.Stitching.DllImport.cs",
        "src/OpenCvSharp/Internal/Interop/NativeMethods.Stitching.LibraryImport.cs",
        "src/OpenCvSharp/Stitching/AffineBestOf2NearestMatcher.cs",
        "src/OpenCvSharp/Stitching/BestOf2NearestMatcher.cs",
        "src/OpenCvSharp/Stitching/BestOf2NearestRangeMatcher.cs",
        "src/OpenCvSharp/Stitching/Blender.cs",
        "src/OpenCvSharp/Stitching/BlenderType.cs",
        "src/OpenCvSharp/Stitching/Blenders.cs",
        "src/OpenCvSharp/Stitching/BundleAdjusters.cs",
        "src/OpenCvSharp/Stitching/Estimator.cs",
        "src/OpenCvSharp/Stitching/FeaturesMatcher.cs",
        "src/OpenCvSharp/Stitching/ImageFeatures.cs",
        "src/OpenCvSharp/Stitching/MatchesInfo.cs",
        "src/OpenCvSharp/Stitching/StitcherCameraParams.cs",
        "src/OpenCvSharp/Stitching/StitchingMotion.cs",
        "src/OpenCvSharp/HighGui/Cv2.cs",
        "src/OpenCvSharp/HighGui/HighGuiStringConvert.cs",
        "src/OpenCvSharp/HighGui/HighGuiTrackbar.cs",
        "tests/OpenCvSharp.Tests/Stitching/BlenderTests.cs",
        "tests/OpenCvSharp.Tests/Stitching/FeaturesMatcherTests.cs",
        "tests/OpenCvSharp.Tests/Stitching/MotionEstimatorTests.cs",
        "tests/OpenCvSharp.Tests/HighGui/HighGuiInteractionTests.cs",
        "tests/OpenCvSharp.Tests/HighGui/HighGuiTests.cs",
        "tests/OpenCvSharp.Tests/ImgProc/ImgProcRemainingParityTests.cs",
        "tests/OpenCvSharp.Tests/Core/CodecBufferLeaseTests.cs",
        "tests/OpenCvSharp.Tests/ImgCodecs/Cv2InteropTests.cs",
        "tools/Calib3DUpstreamMap/Calib3DUpstreamMap.csproj",
        "tools/Calib3DUpstreamMap/Program.cs",
        "tools/Calib3DUpstreamMap/extract_calib3d.py",
        "tools/CoreUpstreamMap/CoreUpstreamMap.csproj",
        "tools/CoreUpstreamMap/Program.cs",
        "tools/CoreUpstreamMap/extract_core.py",
        "tools/DnnUpstreamMap/DnnUpstreamMap.csproj",
        "tools/DnnUpstreamMap/Program.cs",
        "tools/DnnUpstreamMap/extract_dnn.py",
        "tools/DnnSuperresUpstreamMap/DnnSuperresUpstreamMap.csproj",
        "tools/DnnSuperresUpstreamMap/Program.cs",
        "tools/DnnSuperresUpstreamMap/extract_dnn_superres.py",
        "tools/WechatQRCodeUpstreamMap/WechatQRCodeUpstreamMap.csproj",
        "tools/WechatQRCodeUpstreamMap/Program.cs",
        "tools/WechatQRCodeUpstreamMap/extract_wechat_qrcode.py",
        "tools/Cnn3DObjUpstreamMap/Cnn3DObjUpstreamMap.csproj",
        "tools/Cnn3DObjUpstreamMap/Program.cs",
        "tools/Cnn3DObjUpstreamMap/extract_cnn_3dobj.py",
        "tools/SignalUpstreamMap/SignalUpstreamMap.csproj",
        "tools/SignalUpstreamMap/Program.cs",
        "tools/SignalUpstreamMap/extract_signal.py",
        "tools/DpmUpstreamMap/DpmUpstreamMap.csproj",
        "tools/DpmUpstreamMap/Program.cs",
        "tools/DpmUpstreamMap/extract_dpm.py",
        "tools/HdfUpstreamMap/HdfUpstreamMap.csproj",
        "tools/HdfUpstreamMap/Program.cs",
        "tools/HdfUpstreamMap/extract_hdf.py",
        "tools/TextUpstreamMap/TextUpstreamMap.csproj",
        "tools/TextUpstreamMap/Program.cs",
        "tools/TextUpstreamMap/extract_text.py",
        "tools/FeaturesUpstreamMap/FeaturesUpstreamMap.csproj",
        "tools/FeaturesUpstreamMap/Program.cs",
        "tools/FeaturesUpstreamMap/extract_features.py",
        "tools/HighGuiUpstreamMap/HighGuiUpstreamMap.csproj",
        "tools/HighGuiUpstreamMap/Program.cs",
        "tools/HighGuiUpstreamMap/extract_highgui.py",
        "tools/ImgProcUpstreamMap/ImgProcUpstreamMap.csproj",
        "tools/ImgProcUpstreamMap/Program.cs",
        "tools/ImgProcUpstreamMap/extract_imgproc.py",
        "tools/MlUpstreamMap/MlUpstreamMap.csproj",
        "tools/MlUpstreamMap/Program.cs",
        "tools/MlUpstreamMap/extract_ml.py",
        "tools/TrackingUpstreamMap/TrackingUpstreamMap.csproj",
        "tools/TrackingUpstreamMap/Program.cs",
        "tools/TrackingUpstreamMap/extract_tracking.py",
        "tools/StitchingUpstreamMap/StitchingUpstreamMap.csproj",
        "tools/StitchingUpstreamMap/Program.cs",
        "tools/StitchingUpstreamMap/extract_stitching.py",
        "tools/ImgCodecsUpstreamMap/ImgCodecsUpstreamMap.csproj",
        "tools/ImgCodecsUpstreamMap/Program.cs",
        "tools/ImgCodecsUpstreamMap/extract_imgcodecs.py",
        "tools/NativeManagedBindingMap/NativeManagedBindingMap.csproj",
        "tools/NativeManagedBindingMap/Program.cs",
        "tools/ObjDetectUpstreamMap/ObjDetectUpstreamMap.csproj",
        "tools/ObjDetectUpstreamMap/Program.cs",
        "tools/ObjDetectUpstreamMap/extract_objdetect.py",
        "tools/PhotoUpstreamMap/PhotoUpstreamMap.csproj",
        "tools/PhotoUpstreamMap/Program.cs",
        "tools/PhotoUpstreamMap/extract_photo.py",
        "tools/VideoUpstreamMap/VideoUpstreamMap.csproj",
        "tools/NuGetRepositorySignatureVerifier/NuGetRepositorySignatureVerifier.csproj",
        "tools/NuGetRepositorySignatureVerifier/Program.cs",
        "tools/VideoUpstreamMap/Program.cs",
        "tools/VideoUpstreamMap/extract_video.py",
        "tools/XPhotoUpstreamMap/XPhotoUpstreamMap.csproj",
        "tools/XPhotoUpstreamMap/Program.cs",
        "tools/XPhotoUpstreamMap/extract_xphoto.py",
        "tools/XImgProcUpstreamMap/XImgProcUpstreamMap.csproj",
        "tools/XImgProcUpstreamMap/Program.cs",
        "tools/XImgProcUpstreamMap/extract_ximgproc.py",
        "tools/OptFlowUpstreamMap/OptFlowUpstreamMap.csproj",
        "tools/OptFlowUpstreamMap/Program.cs",
        "tools/OptFlowUpstreamMap/extract_optflow.py",
        "tools/BgSegmUpstreamMap/BgSegmUpstreamMap.csproj",
        "tools/BgSegmUpstreamMap/Program.cs",
        "tools/BgSegmUpstreamMap/extract_bgsegm.py",
        "tools/FaceUpstreamMap/FaceUpstreamMap.csproj",
        "tools/FaceUpstreamMap/Program.cs",
        "tools/FaceUpstreamMap/extract_face.py",
        "tools/QualityUpstreamMap/QualityUpstreamMap.csproj",
        "tools/QualityUpstreamMap/Program.cs",
        "tools/QualityUpstreamMap/extract_quality.py",
        "tools/ImgHashUpstreamMap/ImgHashUpstreamMap.csproj",
        "tools/ImgHashUpstreamMap/Program.cs",
        "tools/ImgHashUpstreamMap/extract_img_hash.py",
        "tools/LineDescriptorUpstreamMap/LineDescriptorUpstreamMap.csproj",
        "tools/LineDescriptorUpstreamMap/Program.cs",
        "tools/LineDescriptorUpstreamMap/extract_line_descriptor.py",
        "tools/FreetypeUpstreamMap/FreetypeUpstreamMap.csproj",
        "tools/FreetypeUpstreamMap/Program.cs",
        "tools/FreetypeUpstreamMap/extract_freetype.py",
        "tools/AlphaMatUpstreamMap/AlphaMatUpstreamMap.csproj",
        "tools/AlphaMatUpstreamMap/Program.cs",
        "tools/AlphaMatUpstreamMap/extract_alphamat.py",
        "tools/IntensityTransformUpstreamMap/IntensityTransformUpstreamMap.csproj",
        "tools/IntensityTransformUpstreamMap/Program.cs",
        "tools/IntensityTransformUpstreamMap/extract_intensity_transform.py",
        "tools/PlotUpstreamMap/PlotUpstreamMap.csproj",
        "tools/PlotUpstreamMap/Program.cs",
        "tools/PlotUpstreamMap/extract_plot.py",
        "tools/BioInspiredUpstreamMap/BioInspiredUpstreamMap.csproj",
        "tools/BioInspiredUpstreamMap/Program.cs",
        "tools/BioInspiredUpstreamMap/extract_bioinspired.py",
        "tools/PhaseUnwrappingUpstreamMap/PhaseUnwrappingUpstreamMap.csproj",
        "tools/PhaseUnwrappingUpstreamMap/Program.cs",
        "tools/PhaseUnwrappingUpstreamMap/extract_phase_unwrapping.py",
        "tools/HfsUpstreamMap/HfsUpstreamMap.csproj",
        "tools/HfsUpstreamMap/Program.cs",
        "tools/HfsUpstreamMap/extract_hfs.py",
        "tools/FuzzyUpstreamMap/FuzzyUpstreamMap.csproj",
        "tools/FuzzyUpstreamMap/Program.cs",
        "tools/FuzzyUpstreamMap/extract_fuzzy.py",
        "tools/RapidUpstreamMap/RapidUpstreamMap.csproj",
        "tools/RapidUpstreamMap/Program.cs",
        "tools/RapidUpstreamMap/extract_rapid.py",
        "tools/ShapeUpstreamMap/ShapeUpstreamMap.csproj",
        "tools/ShapeUpstreamMap/Program.cs",
        "tools/ShapeUpstreamMap/extract_shape.py",
        "tools/StructuredLightUpstreamMap/StructuredLightUpstreamMap.csproj",
        "tools/StructuredLightUpstreamMap/Program.cs",
        "tools/StructuredLightUpstreamMap/extract_structured_light.py",
        "tools/SaliencyUpstreamMap/SaliencyUpstreamMap.csproj",
        "tools/SaliencyUpstreamMap/Program.cs",
        "tools/SaliencyUpstreamMap/extract_saliency.py",
        "tools/SurfaceMatchingUpstreamMap/SurfaceMatchingUpstreamMap.csproj",
        "tools/SurfaceMatchingUpstreamMap/Program.cs",
        "tools/SurfaceMatchingUpstreamMap/extract_surface_matching.py",
        "tools/RegUpstreamMap/RegUpstreamMap.csproj",
        "tools/RegUpstreamMap/Program.cs",
        "tools/RegUpstreamMap/extract_reg.py",
        "tools/XStereoUpstreamMap/XStereoUpstreamMap.csproj",
        "tools/XStereoUpstreamMap/Program.cs",
        "tools/XStereoUpstreamMap/extract_xstereo.py",
        "tools/PtCloudUpstreamMap/PtCloudUpstreamMap.csproj",
        "tools/PtCloudUpstreamMap/Program.cs",
        "tools/PtCloudUpstreamMap/extract_ptcloud.py",
        "tools/XObjDetectUpstreamMap/XObjDetectUpstreamMap.csproj",
        "tools/XObjDetectUpstreamMap/Program.cs",
        "tools/XObjDetectUpstreamMap/extract_xobjdetect.py",
        "tools/XFeatures2DUpstreamMap/XFeatures2DUpstreamMap.csproj",
        "tools/XFeatures2DUpstreamMap/Program.cs",
        "tools/XFeatures2DUpstreamMap/extract_xfeatures2d.py",
        "tools/VideoStabUpstreamMap/VideoStabUpstreamMap.csproj",
        "tools/VideoStabUpstreamMap/Program.cs",
        "tools/VideoStabUpstreamMap/extract_videostab.py",
        "tools/DatasetsUpstreamMap/DatasetsUpstreamMap.csproj",
        "tools/DatasetsUpstreamMap/Program.cs",
        "tools/DatasetsUpstreamMap/extract_datasets.py",
        "tools/VizUpstreamMap/VizUpstreamMap.csproj",
        "tools/VizUpstreamMap/Program.cs",
        "tools/VizUpstreamMap/extract_viz.py",
        "tools/OvisUpstreamMap/OvisUpstreamMap.csproj",
        "tools/OvisUpstreamMap/Program.cs",
        "tools/OvisUpstreamMap/extract_ovis.py",
        "tools/FastCVUpstreamMap/FastCVUpstreamMap.csproj",
        "tools/FastCVUpstreamMap/Program.cs",
        "tools/FastCVUpstreamMap/extract_fastcv.py",
        "tools/CannOpsUpstreamMap/CannOpsUpstreamMap.csproj",
        "tools/CannOpsUpstreamMap/Program.cs",
        "tools/CannOpsUpstreamMap/extract_cannops.py",
        "tools/SfmUpstreamMap/SfmUpstreamMap.csproj",
        "tools/SfmUpstreamMap/Program.cs",
        "tools/SfmUpstreamMap/extract_sfm.py",
        "tools/CudevUpstreamMap/CudevUpstreamMap.csproj",
        "tools/CudevUpstreamMap/Program.cs",
        "tools/CudevUpstreamMap/extract_cudev.py",
        "tools/CudevUpstreamMap/source_inventory.py",
        "tools/CudevUpstreamMap/extract_source_callables.py",
        "tools/CudevUpstreamMap/test_source_callables.py",
        "tools/CudevUpstreamMap/syntax-requirements.txt",
        "tools/MatlabUpstreamMap/MatlabUpstreamMap.csproj",
        "tools/MatlabUpstreamMap/Program.cs",
        "tools/MatlabUpstreamMap/extract_matlab.py",
        "tools/MatlabUpstreamMap/extract_matlab_callables.py",
        "scripts/Test-MatlabSourceCallables.ps1",
        "tools/DnnObjDetectUpstreamMap/DnnObjDetectUpstreamMap.csproj",
        "tools/DnnObjDetectUpstreamMap/Program.cs",
        "tools/DnnObjDetectUpstreamMap/extract_dnn_objdetect.py",
        "tools/CcalibUpstreamMap/CcalibUpstreamMap.csproj",
        "tools/CcalibUpstreamMap/Program.cs",
        "tools/CcalibUpstreamMap/extract_ccalib.py",
        "tools/SuperresUpstreamMap/SuperresUpstreamMap.csproj",
        "tools/SuperresUpstreamMap/Program.cs",
        "tools/SuperresUpstreamMap/extract_superres.py",
        "tools/JuliaUpstreamMap/JuliaUpstreamMap.csproj",
        "tools/JuliaUpstreamMap/Program.cs",
        "tools/JuliaUpstreamMap/extract_julia.py",
        "tools/RgbdUpstreamMap/RgbdUpstreamMap.csproj",
        "tools/RgbdUpstreamMap/Program.cs",
        "tools/RgbdUpstreamMap/extract_rgbd.py",
        "tools/CudaArithmUpstreamMap/CudaArithmUpstreamMap.csproj",
        "tools/CudaArithmUpstreamMap/Program.cs",
        "tools/CudaArithmUpstreamMap/extract_cudaarithm.py",
        "tools/CudaBgSegmUpstreamMap/CudaBgSegmUpstreamMap.csproj",
        "tools/CudaBgSegmUpstreamMap/Program.cs",
        "tools/CudaBgSegmUpstreamMap/extract_cudabgsegm.py",
        "tools/CudaFiltersUpstreamMap/CudaFiltersUpstreamMap.csproj",
        "tools/CudaFiltersUpstreamMap/Program.cs",
        "tools/CudaFiltersUpstreamMap/extract_cudafilters.py",
        "tools/CudaImgProcUpstreamMap/CudaImgProcUpstreamMap.csproj",
        "tools/CudaImgProcUpstreamMap/Program.cs",
        "tools/CudaImgProcUpstreamMap/extract_cudaimgproc.py",
        "tools/CudaCodecUpstreamMap/CudaCodecUpstreamMap.csproj",
        "tools/CudaCodecUpstreamMap/Program.cs",
        "tools/CudaCodecUpstreamMap/extract_cudacodec.py",
        "tools/CudaWarpingUpstreamMap/CudaWarpingUpstreamMap.csproj",
        "tools/CudaWarpingUpstreamMap/Program.cs",
        "tools/CudaWarpingUpstreamMap/extract_cudawarping.py",
        "docs/articles/dnn-superres-upstream-parity-guide.md",
        "docs/articles/wechat-qrcode-upstream-parity-guide.md",
        "docs/articles/cnn-3dobj-upstream-parity-guide.md",
        "docs/articles/superres-upstream-parity-guide.md",
        "tools/CodecBenchmark/CodecBenchmark.csproj",
        "tools/CodecBenchmark/Program.cs",
        "scripts/Measure-CodecTypedMatBenchmark.ps1",
        "scripts/Test-CodecBenchmarkHarness.ps1",
        "scripts/Measure-CodecWriterNativeEvidence.ps1",
        "scripts/Test-CodecWriterNativeEvidence.ps1",
        "tools/ScenarioBenchmark/ScenarioBenchmark.csproj",
        "tools/ScenarioBenchmark/Program.cs",
        "scripts/Test-ScenarioBenchmarkHarness.ps1",
        "scripts/Measure-VideoDnnBenchmark.ps1",
        "scripts/Test-ImagePreflightMutationCorpus.ps1",
        "tests/OpenCvSharp.Tests/ImgCodecs/GifMetadataPreflightTests.cs",
        "scripts/Measure-ImagePreflightFuzz.ps1",
        "scripts/Test-ImagePreflightFuzzEvidence.ps1",
        "scripts/Measure-CodecNativeMutationEvidence.ps1",
        "scripts/Test-CodecNativeMutationEvidence.ps1",
        "scripts/Test-NativeAotSmoke.ps1",
        "scripts/Measure-NativeAotSmokeEvidence.ps1",
        "scripts/Test-NativeAotSmokeEvidence.ps1",
        "scripts/Test-NativeAotTrimWarningLedger.ps1",
        "scripts/Test-PerformanceBenchmarkEvidence.ps1",
        "scripts/Test-VideoDnnBenchmarkEvidence.ps1",
        "scripts/New-PerformanceRegressionBaseline.ps1",
        "scripts/Test-PerformanceRegressionBaseline.ps1",
        "scripts/Performance51.Common.ps1",
        "scripts/Measure-Performance51Evidence.ps1",
        "scripts/Test-Performance51Evidence.ps1",
        "scripts/Test-TypedMatTargetFrameworks.ps1",
        "scripts/Measure-TypedMatNativeLifetime.ps1",
        "scripts/Measure-TypedMat51NativeLifetime.ps1",
        "scripts/Test-TypedMatNativeLifetimeEvidence.ps1",
        "scripts/Measure-TypedMatOwnerLifetimeMatrix.ps1",
        "scripts/Test-TypedMatOwnerLifetimeMatrix.ps1",
        "scripts/Test-AsyncVideoOwnerContract.ps1",
        "scripts/Test-DnnDiagnosticsContract.ps1",
        "scripts/Test-ImageFormatPolicy.ps1",
        "scripts/Test-ModernApiPreviewSamples.ps1",
        "scripts/Test-PlatformProbeSample.ps1",
        "scripts/Test-V510ChangeLedger.ps1",
        "scripts/New-UpstreamMapCatalog.ps1",
        "scripts/Test-UpstreamMapCatalog.ps1",
        "scripts/Generate-XPhotoUpstreamMap.ps1",
        "scripts/Test-XPhotoUpstreamMap.ps1",
        "scripts/Generate-XImgProcUpstreamMap.ps1",
        "scripts/Test-XImgProcUpstreamMap.ps1",
        "scripts/Generate-ContribUpstreamMap.ps1",
        "scripts/Generate-OptFlowUpstreamMap.ps1",
        "scripts/Test-OptFlowUpstreamMap.ps1",
        "scripts/Generate-BgSegmUpstreamMap.ps1",
        "scripts/Test-BgSegmUpstreamMap.ps1",
        "scripts/Generate-FaceUpstreamMap.ps1",
        "scripts/Test-FaceUpstreamMap.ps1",
        "scripts/Generate-QualityUpstreamMap.ps1",
        "scripts/Test-QualityUpstreamMap.ps1",
        "scripts/Generate-ImgHashUpstreamMap.ps1",
        "scripts/Test-ImgHashUpstreamMap.ps1",
        "scripts/Generate-LineDescriptorUpstreamMap.ps1",
        "scripts/Test-LineDescriptorUpstreamMap.ps1",
        "scripts/Generate-FreetypeUpstreamMap.ps1",
        "scripts/Test-FreetypeUpstreamMap.ps1",
        "scripts/Generate-AlphaMatUpstreamMap.ps1",
        "scripts/Test-AlphaMatUpstreamMap.ps1",
        "scripts/Generate-IntensityTransformUpstreamMap.ps1",
        "scripts/Test-IntensityTransformUpstreamMap.ps1",
        "scripts/Generate-PlotUpstreamMap.ps1",
        "scripts/Test-PlotUpstreamMap.ps1",
        "scripts/Generate-BioInspiredUpstreamMap.ps1",
        "scripts/Test-BioInspiredUpstreamMap.ps1",
        "scripts/Generate-PhaseUnwrappingUpstreamMap.ps1",
        "scripts/Test-PhaseUnwrappingUpstreamMap.ps1",
        "scripts/Generate-HfsUpstreamMap.ps1",
        "scripts/Test-HfsUpstreamMap.ps1",
        "scripts/Generate-FuzzyUpstreamMap.ps1",
        "scripts/Test-FuzzyUpstreamMap.ps1",
        "scripts/Generate-RapidUpstreamMap.ps1",
        "scripts/Test-RapidUpstreamMap.ps1",
        "scripts/Generate-ShapeUpstreamMap.ps1",
        "scripts/Test-ShapeUpstreamMap.ps1",
        "scripts/Generate-StructuredLightUpstreamMap.ps1",
        "scripts/Test-StructuredLightUpstreamMap.ps1",
        "scripts/Generate-SaliencyUpstreamMap.ps1",
        "scripts/Test-SaliencyUpstreamMap.ps1",
        "scripts/Generate-SurfaceMatchingUpstreamMap.ps1",
        "scripts/Test-SurfaceMatchingUpstreamMap.ps1",
        "scripts/Generate-RegUpstreamMap.ps1",
        "scripts/Test-RegUpstreamMap.ps1",
        "scripts/Generate-XStereoUpstreamMap.ps1",
        "scripts/Test-XStereoUpstreamMap.ps1",
        "scripts/Generate-PtCloudUpstreamMap.ps1",
        "scripts/Test-PtCloudUpstreamMap.ps1",
        "scripts/Generate-XObjDetectUpstreamMap.ps1",
        "scripts/Test-XObjDetectUpstreamMap.ps1",
        "scripts/Generate-XFeatures2DUpstreamMap.ps1",
        "scripts/Test-XFeatures2DUpstreamMap.ps1",
        "scripts/Generate-VideoStabUpstreamMap.ps1",
        "scripts/Test-VideoStabUpstreamMap.ps1",
        "scripts/Generate-DatasetsUpstreamMap.ps1",
        "scripts/Test-DatasetsUpstreamMap.ps1",
        "scripts/Generate-VizUpstreamMap.ps1",
        "scripts/Test-VizUpstreamMap.ps1",
        "scripts/Generate-OvisUpstreamMap.ps1",
        "scripts/Test-OvisUpstreamMap.ps1",
        "scripts/Generate-FastCVUpstreamMap.ps1",
        "scripts/Test-FastCVUpstreamMap.ps1",
        "scripts/Generate-CannOpsUpstreamMap.ps1",
        "scripts/Test-CannOpsUpstreamMap.ps1",
        "scripts/Generate-SfmUpstreamMap.ps1",
        "scripts/Test-SfmUpstreamMap.ps1",
        "scripts/Generate-CudevUpstreamMap.ps1",
        "scripts/Test-CudevUpstreamMap.ps1",
        "scripts/Test-CudevSourceCallables.ps1",
        "scripts/Initialize-CudevSyntaxParser.ps1",
        "scripts/Generate-MatlabUpstreamMap.ps1",
        "scripts/Test-MatlabUpstreamMap.ps1",
        "scripts/Initialize-UpstreamMapSourceEvidence.ps1",
        "tools/TypedMatBenchmark/TypedMatBenchmark.csproj",
        "tools/TypedMatBenchmark/Program.cs",
        "scripts/Test-TypedMatBenchmarkHarness.ps1",
        "tools/AotSmoke/AotSmoke.csproj",
        "tools/AotSmoke/Program.cs"
    )
    if ($nativeLibFuzzerEvidenceValid) {
        $evidencePaths += @(
            'packaging/codec/codec-native-libfuzzer-5.1.0-evidence.json',
            'packaging/codec/codec-native-libfuzzer-5.1.0/evidence.zip'
        )
    }
    $evidence = @(Get-OrdinalSortedObjects -Values @($evidencePaths | ForEach-Object { Get-FileEvidence -RelativePath $_ }) -Property "Path")
    $winX86FullStatus = if (@($support.realSupport) -contains 'win-x86/full') { 'real-supported' } else { [string](@($support.pending | Where-Object target -eq 'win-x86/full')[0].status) }

    $blockers = @(
        [ordered]@{ Id = "android-arm-device-evidence"; Status = "android-evidence-pending"; Evidence = "Android x64/x86 Full and Mini have authoritative single-loader emulator loading evidence. Android ARM/ARM64 NDK, ELF, same-run package, and APK evidence has passed; matching device loading evidence remains required before promotion." },
        [ordered]@{ Id = "api-gap-implementation"; Status = "open-local-follow-up"; Evidence = "The structured ImgProc, ImgCodecs, VideoIO, Calib3D, Core, DNN, Features, ObjDetect, main CPU Photo, and main Video slices are closed at zero missing callable declarations. Repository-wide upstream parity and prioritized ownership/marshalling work remain open." },
        [ordered]@{ Id = "macos-support-decision"; Status = "decision-deferred"; Evidence = "macOS is outside the declared matrix until an explicit decision and native/consumer evidence exist." },
        [ordered]@{ Id = "opencv-5.1-evidence-refresh"; Status = "cross-rid-and-promotion-evidence-pending"; Evidence = "OpenCV 5.1.0 Windows x64/ARM64 Full/Mini and x86 Full hosted packages/consumers, eight original Windows package-bound SPDX inventories, all 73 parser refresh scopes, Linux x64/ARM64 hosted preview chains and Alpine/Fedora hosted candidate executions are verified within their recorded scopes. Historical 5.0.0 support records retain their original revision. Remaining current-version RID evidence, active support promotion, complete third-party review, final SBOM promotion, signing and publication remain open." },
        [ordered]@{ Id = "protobuf-cve-2022-1941"; Status = "remediation-and-rebuild-required"; Evidence = "Original Windows/Linux Protobuf 3.19.1 libraries reproduce CVE-2022-1941. Dedicated local Windows/Linux x64 Full/Mini security candidates now apply the reviewed upstream fix, pass 36 rebuilt-library cases, 12 native CTests and 8 package consumers. Default production source patching and pre-artifact source validation are integrated and verified on Windows/Linux. Windows x64 hosted Full/Mini security builds and six fresh-runner net8/net10/AOT consumers now pass; the exact hosted Full Protobuf library passes 18 fixed cases locally. Mini independently omits Protobuf. Windows ARM64 Full/Mini and x86 Full hosted security rebuilds now pass nine native CTests and eight fresh-runner package consumers; the two actual Full libraries pass 36 fixed cases on producers and 36 exact-binary replays on fresh runners. Linux x64 hosted security rebuild now passes six native CTests, twelve fresh Ubuntu 22.04/Debian 12/Fedora 44 net8/net10 package consumers, eighteen actual-library producer cases and fifty-four exact-binary replays. The exact Linux x64 security packages additionally pass two warning-free net10 NativeAOT publishes and six fresh Ubuntu 22.04/Debian 12/Fedora 44 executions without .NET, JIT or native compilers. The refreshed provenance-correct packages from run 46653336105 separately pass two warning-free NativeAOT publishes and six isolated executions. Linux ARM64 security rebuild run 46708166034 separately passes all 152 ordered invariants, six Full/Mini native CTests, eighteen actual-library producer cases, fifty-four exact-binary replays and twelve fresh Ubuntu 22.04/Debian 12/Fedora 44 net8/net10 package consumers. Mini shares the Full upstream installation. ARM64 security packages from run 46708166034 separately pass two warning-free native net10 NativeAOT publishes and six disconnected Ubuntu 22.04/Debian 12/Fedora 44 executions without .NET, JIT or native compilers. A separate local native Alpine 3.23 x64 Full security rebuild passes three native CTests, eighteen actual-library producer cases, eighteen exact-binary replays and two isolated net8/net10 package consumers. Its managed package retains fifteen TFMs and the runtime retains fifty-two musl native files. A supplemental Alpine Mini wrapper is built from a72083f against the retained remediated Full installation from 0511a20, without rebuilding upstream. Three Mini CTests, 527 exports, nineteen native files, two isolated net8/net10 package consumers and two disconnected reexecutions pass. Mini omits DNN and Protobuf. The exact original Alpine Full/Mini security packages additionally pass two warning-free native musl net10 NativeAOT publishes and two disconnected Alpine 3.23 x64 executions without .NET, JIT, native compilers, producer paths or loader overrides. The isolated candidate RID projection does not establish generic-musl compatibility. A separate native hosted Alpine 3.23 x64 security rebuild at run 46852665017 passes all 159 ordered invariants, six Full/Mini native CTests, eighteen actual-library producer cases, eighteen fresh-consumer replays, eighteen disconnected original-probe replays, four isolated net8/net10 package consumers and four disconnected exact-program reexecutions. The same run creates all three managed/Full/Mini packages; Mini shares the Full upstream installation. This hosted run does not establish NativeAOT or generic-musl compatibility. A separate native hosted Fedora 44 x64 security rebuild at run 47021153735 passes all 161 ordered invariants, six Full/Mini native CTests, eighteen actual-library producer cases, eighteen fresh-consumer replays, eighteen disconnected original-probe replays, four isolated net8/net10 package consumers and four disconnected exact-program reexecutions. The same run creates managed/Full/Mini packages; Mini shares the Full upstream installation. This Fedora run does not establish NativeAOT or generic glibc compatibility. Active support promotion remains unestablished. Other RIDs and their hosted security rebuilds remain pending; original packages remain unremediated. OpenCV ONNX/managed exploitability has not been demonstrated." },
        [ordered]@{ Id = "publication-authorization"; Status = "not-authorized"; Evidence = "No publish, tag, release, or mutable feed operation is authorized in the current quota state." },
        [ordered]@{ Id = "release-approval"; Status = "candidate-token-required"; Evidence = "OpenCV 5.1.0 requires new candidate review and authorization; the stable 5.0.0 exception does not apply to this version." },
        [ordered]@{ Id = "repository-signing-verification"; Status = "post-publication-required"; Evidence = "NuGet.org must add a Repository primary signature and pass exact payload comparison; GitHub Packages must be public, repository-linked, and byte-identical to the reviewed candidate." },
        [ordered]@{ Id = "sbom-inputs"; Status = "candidate-refresh-required"; Evidence = "The deterministic SPDX-2.3 generator and guard are provisioned; final package-bound documents must be regenerated from the final source commit and approved." }
    )

    [ordered]@{
        SchemaVersion = 2
        RecordKind = "local-release-candidate-closeout"
        CandidateId = "local-closeout/sha256/$($sourceSet.Sha256.Substring(0, 16))"
        SourceIdentity = "sha256:$($sourceSet.Sha256)"
        OpenCvRevision = "5.1.0"
        RevisionValidation = [ordered]@{
            CurrentDnnSegmentation51 = New-DnnSegmentation51CloseoutScope -RepositoryRoot $repo
            CurrentDnnDetection51 = New-DnnDetection51CloseoutScope -RepositoryRoot $repo
            CurrentDnnClassification51 = New-DnnClassification51CloseoutScope -RepositoryRoot $repo
            CurrentCodecNativeMutation51Evidence = Get-FileEvidence -RelativePath 'packaging/codec/codec-native-mutation-5.1.0-evidence.json'
            CurrentCodecNativeMutation51Matrix = @('full/net8.0', 'full/net10.0', 'mini/net8.0', 'mini/net10.0')
            CurrentCodecNativeMutation51Validated = $true
            CurrentCodecNativeMutation51CoverageGuided = $false
            CurrentCodecNativeMutation51NightlyRunnerValidated = $false
            CurrentCodecNativeLibFuzzerEvidence = if ($nativeLibFuzzerEvidenceExists) { Get-FileEvidence -RelativePath 'packaging/codec/codec-native-libfuzzer-5.1.0-evidence.json' } else { $null }
            CurrentCodecNativeLibFuzzerCoverageGuidedImplemented = $true
            CurrentCodecNativeLibFuzzerNightlyWorkflowImplemented = $true
            CurrentCodecNativeLibFuzzerNightlyValidated = $nativeLibFuzzerEvidenceValid
            CurrentLibPng51ReviewEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-libpng-review-evidence.json"
            CurrentLibPng51IsolatedLibraryControlsValidated = $true
            CurrentLibPng51DefaultRuntimeEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-libpng-default-runtime-evidence.json"
            CurrentLibPng51ProductionDefaultIntegrated = $true
            CurrentLibPng51RuntimePackagesRebuilt = $true
            CurrentLibPng51LocalCandidatePackageCount = 4
            CurrentLibPng51LocalPackageConsumerRuns = 8
            CurrentLibPng51HostedRuntimeFixValidated = $true
            CurrentLibPng51HostedX64Evidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-hosted-libpng-x64-evidence.json"
            CurrentLibPng51HostedX64ManagedExecutions = 4
            CurrentLibPng51HostedX64AotExecutions = 2
            CurrentLibPng51HostedX64ExecutedSource = '2b3942afbf7da13bb6526cd9146699acc734bf64'
            CurrentLibPng51HostedX64StaticLibraryControlMeasured = $false
            CurrentLibPng51HistoricalPackagesRemediated = $false
            CurrentLibPng51AllRidsRemediated = $false
            CurrentLibPng51ManagedExploitabilityDemonstrated = $false
            CurrentLibPng51AllComponentsReviewed = $false
            CurrentTypedMat51PackageLifetimeEvidence = Get-FileEvidence -RelativePath "packaging/performance/typed-mat-package-lifetime-5.1.0.json"
            CurrentTypedMat51NativeVerifiedFrameworks = @('netcoreapp3.1','net5.0','net6.0','net7.0','net8.0','net9.0','net10.0')
            CurrentTypedMat51CompileOnlyFrameworks = @()
            CurrentTypedMat51StablePromotionAllowed = $false
            CurrentTypedMat51CrossRidExecutionClaimed = $false
            CurrentTypedMat51EolSupportAdded = $false
            CurrentBuildEvidence = Get-FileEvidence -RelativePath "packaging/runtime/opencv-5.1.0-source-build-evidence.json"
            Complete173SourceValidationEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-final173-source-validation-evidence.json"
            Complete173ExecutedSourceCommit = "1823fc4c73f71821b03478a787c05601310a45da"
            Complete173ExecutedSourceTree = "a08c05ed37b6331c43b2c4ea8037b2a7bdb2ed2a"
            Complete173GuardsPerPlatform = 173
            Complete173Platforms = @("windows", "linux")
            LaterRevisionComplete173Claimed = $false
            Complete173PublicationAllowed = $false
            CurrentPackageConsumerEvidence = Get-FileEvidence -RelativePath "packaging/runtime/opencv-5.1.0-package-consumer-evidence.json"
            CurrentPackageConsumer51Validated = $true
            CurrentPackagePeClosureEvidence = Get-FileEvidence -RelativePath "packaging/runtime/opencv-5.1.0-package-pe-closure-evidence.json"
            CurrentPackagePeClosure51Validated = $true
            CurrentPerformance51Baseline = Get-FileEvidence -RelativePath "packaging/performance/perf-001-5.1.0-baseline.json"
            CurrentAvifIcc51Evidence = Get-FileEvidence -RelativePath "packaging/codec/avif-icc-5.1.0-evidence.json"
            CurrentJp2Icc51Evidence = Get-FileEvidence -RelativePath "packaging/codec/jp2-icc-5.1.0-evidence.json"
            CurrentJp2Icc51ManagedValidated = $true
            CurrentJp2Icc51NativeRebuilt = $false
            CurrentJp2Icc51CompleteMetadataValidated = $false
            CurrentTiffIcc51Evidence = Get-FileEvidence -RelativePath "packaging/codec/tiff-icc-5.1.0-evidence.json"
            CurrentTiffIcc51ManagedValidated = $true
            CurrentTiffIcc51NativeRebuilt = $false
            CurrentTiffIcc51CompleteMetadataValidated = $false
            CurrentAsyncFile51Evidence = Get-FileEvidence -RelativePath "packaging/video/async-file-5.1.0-evidence.json"
            CurrentAsyncFile51InternalPrototypeValidated = $true
            CurrentAsyncFile51PublicApiPromoted = $false
            CurrentAsyncFile51NativeReadInterruptibilityProven = $false
            CurrentAsyncLinux51Evidence = Get-FileEvidence -RelativePath "packaging/video/async-linux-5.1.0-evidence.json"
            CurrentAsyncLinux51NativeExecutionValidated = $true
            CurrentAsyncLinux51ManagedPackageRebuilt = $false
            CurrentAsyncLinux51NativeRebuilt = $false
            CurrentAsyncLinux51StableApiPromoted = $false
            CurrentAsyncLinux51ProducerIsolationClaimed = $false
            CurrentAsyncPublic51Evidence = Get-FileEvidence -RelativePath "packaging/video/async-public-5.1.0-evidence.json"
            CurrentAsyncPublic51PreviewValidated = $true
            CurrentAsyncPublic51StableApiPromoted = $false
            CurrentAsyncPublic51NativeRebuilt = $false
            CurrentAsyncPublic51NativeReadInterruptibilityProven = $false
            CurrentAsyncQueue51Evidence = Get-FileEvidence -RelativePath "packaging/video/async-queue-5.1.0-evidence.json"
            CurrentAsyncQueue51InternalSerializationValidated = $true
            CurrentAsyncQueue51PublicApiPromoted = $false
            CurrentAsyncQueue51NativeRebuilt = $false
            CurrentAvifIcc51ManagedValidated = $true
            CurrentAvifIcc51NativeValidated = $false
            CurrentAvifIcc51OriginalNativeBuildPreserved = $true
            CurrentAvifIcc51PerformanceBefore = Get-FileEvidence -RelativePath "packaging/performance/perf-001-avif-icc-5.1.0-before.json"
            CurrentAvifIcc51PerformanceAfter = Get-FileEvidence -RelativePath "packaging/performance/perf-001-avif-icc-5.1.0-after.json"
            CurrentAvifIcc51SameVersionPerformanceCompared = $true
            CurrentLocalLinux51Preview = Get-FileEvidence -RelativePath "packaging/runtime/opencv-5.1.0-local-linux-preview-evidence.json"
            CurrentLocalLinux51PreviewValidated = $true
            CurrentElfWorkflowEvidence = Get-FileEvidence -RelativePath "packaging/runtime/opencv-5.1.0-elf-workflow-evidence.json"
            CurrentElfWorkflowEvidenceValidated = $true
            CurrentLocalLinux51DistroConsumerEvidence = Get-FileEvidence -RelativePath "packaging/runtime/opencv-5.1.0-local-linux-distro-consumer-evidence.json"
            CurrentLocalLinux51ThreeDistroConsumersValidated = $true
            CurrentLocalLinux51ModuleConsumerEvidence = Get-FileEvidence -RelativePath "packaging/runtime/opencv-5.1.0-local-linux-module-consumer-evidence.json"
            CurrentLocalLinux51VideoOnnxConsumersValidated = $true
            CurrentLocalLinux51AotEvidence = Get-FileEvidence -RelativePath "packaging/runtime/opencv-5.1.0-local-linux-aot-evidence.json"
            CurrentLocalLinux51AotConsumersValidated = $true
            CurrentHostedLinux51AotEvidence = Get-FileEvidence -RelativePath "packaging/runtime/opencv-5.1.0-hosted-linux-aot-evidence.json"
            CurrentHostedLinux51AotConsumersValidated = $true
            CurrentHostedLinux51AotActiveIdentityPromoted = $false
            CurrentHostedWindowsArm6451Evidence = Get-FileEvidence -RelativePath "packaging/runtime/opencv-5.1.0-hosted-windows-arm64-evidence.json"
            CurrentHostedWindowsArm6451ConsumersValidated = $true
            CurrentHostedWindowsArm6451ActiveIdentityPromoted = $false
            CurrentHostedWindowsX8651Evidence = Get-FileEvidence -RelativePath "packaging/runtime/opencv-5.1.0-hosted-windows-x86-evidence.json"
            CurrentHostedWindowsX8651ConsumersValidated = $true
            CurrentHostedWindowsX8651ActiveIdentityPromoted = $false
            CurrentHostedWindowsX6451Evidence = Get-FileEvidence -RelativePath "packaging/runtime/opencv-5.1.0-hosted-windows-x64-evidence.json"
            CurrentHostedWindowsX6451ConsumersValidated = $true
            CurrentHostedWindowsX6451ActiveIdentityPromoted = $false
            CurrentHostedWindows51SbomEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-hosted-windows-sbom-evidence.json"
            CurrentHostedWindows51PackageInventoryValidated = $true
            CurrentHostedWindows51FinalSbomApproved = $false
            CurrentHostedWindows51SecuritySbomEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-hosted-windows-security-sbom-evidence.json"
            CurrentHostedWindows51SecurityPackageInventoryValidated = $true
            CurrentHostedWindows51SecurityFinalSbomApproved = $false
            CurrentHostedWindows51BuildInputEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-windows-build-inputs-evidence.json"
            CurrentHostedWindows51BuildInputsValidated = $true
            CurrentHostedWindows51ComponentAttributionComplete = $false
            CurrentWindows51ComponentInputEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-windows-components-evidence.json"
            CurrentWindows51ComponentInputsValidated = $true
            CurrentWindows51FinalComponentAttributionComplete = $false
            CurrentWindows51NoticeSupplementEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-windows-thirdparty-evidence.json"
            CurrentWindows51NoticeSupplementConsumersValidated = $true
            CurrentWindows51NoticeSupplementReleaseApproved = $false
            CurrentProtobuf51SecurityReviewEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-protobuf-security-evidence.json"
            CurrentProtobuf51OriginalCandidateRemediated = $false
            CurrentProtobuf51ManagedExploitabilityDemonstrated = $false
            CurrentProtobuf51RemediationEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-protobuf-remediation-evidence.json"
            CurrentProtobuf51DedicatedX64CandidatesValidated = $true
            CurrentProtobuf51DefaultBuildFlowRemediated = $true
            CurrentProtobuf51DefaultBuildFlowEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-default-patch-flow-evidence.json"
            CurrentProtobuf51HostedWindowsArm64X86Evidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-windows-security-evidence.json"
            CurrentProtobuf51HostedWindowsArm64X86Validated = $true
            CurrentProtobuf51HostedLinuxX64Validated = $true
            CurrentProtobuf51HostedLinuxArm64WorkflowProvisioned = $true
            CurrentHostedLinux51Arm64SecurityAotWorkflowProvisioned = $true
            CurrentHostedLinux51Arm64SecurityAotValidated = $true
            CurrentHostedLinux51Arm64SecurityAotEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-hosted-linux-arm64-security-aot-evidence.json"
            CurrentProtobuf51HostedLinuxArm64Validated = $true
            CurrentProtobuf51LocalAlpineFullValidated = $true
            CurrentProtobuf51LocalAlpineEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-local-alpine-security-evidence.json"
            CurrentProtobuf51LocalAlpineMiniValidated = $true
            CurrentProtobuf51LocalAlpineMiniEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-local-alpine-mini-security-evidence.json"
            CurrentProtobuf51LocalAlpineMiniUpstreamRebuilt = $false
            CurrentProtobuf51LocalAlpineAotValidated = $true
            CurrentProtobuf51LocalAlpineAotEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-local-alpine-security-aot-evidence.json"
            CurrentProtobuf51LocalAlpineHostedValidated = $false
            CurrentHostedAlpine51SecurityWorkflowProvisioned = $true
            CurrentHostedAlpine51SecurityValidated = $true
            CurrentHostedAlpine51SecurityEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-hosted-alpine-security-evidence.json"
            CurrentHostedAlpine51SecurityAotValidated = $false
            CurrentHostedFedora51SecurityWorkflowProvisioned = $true
            CurrentHostedFedora51SecurityValidated = $true
            CurrentHostedFedora51SecurityEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-hosted-fedora-security-evidence.json"
            CurrentHostedFedora51SecurityAotValidated = $false
            CurrentHostedAndroid51PreviewValidated = $true
            CurrentHostedAndroid51PreviewEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-hosted-android-x64-preview-evidence.json"
            CurrentHostedAndroid51PhysicalDeviceValidated = $false
            CurrentHostedAndroid51NativeAotValidated = $false
            CurrentHostedAndroid51Arm64BuildValidated = $true
            CurrentHostedAndroid51Arm64BuildEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-hosted-android-arm64-build-evidence.json"
            CurrentHostedAndroid51Arm64DeviceValidated = $false
            CurrentHostedAndroid51Arm64ProtobufExecuted = $false
            CurrentHostedAndroid51Arm32BuildValidated = $true
            CurrentHostedAndroid51Arm32BuildEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-hosted-android-arm32-build-evidence.json"
            CurrentHostedAndroid51Arm32DeviceValidated = $false
            CurrentHostedAndroid51Arm32ProtobufExecuted = $false
            CurrentHostedAndroid51X86PreviewValidated = $true
            CurrentHostedAndroid51X86PreviewEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-hosted-android-x86-preview-evidence.json"
            CurrentProtobuf51HostedLinuxArm64Evidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-hosted-linux-arm64-security-evidence.json"
            CurrentProtobuf51HostedLinuxArm64Contract = Get-FileEvidence -RelativePath "packaging/runtime/runtime-hosted-linux-arm64-security-preview.json"
            CurrentProtobuf51HostedLinuxX64Evidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-hosted-linux-security-evidence.json"
            CurrentProtobuf51HostedLinuxSecurityAotValidated = $true
            CurrentProtobuf51HostedLinuxSecurityAotEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-hosted-linux-security-aot-evidence.json"
            CurrentHostedLinux51SecurityRefreshEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-hosted-linux-security-refresh-evidence.json"
            CurrentHostedLinux51SecurityRefreshValidated = $true
            CurrentHostedLinux51SecurityRefreshAotValidated = $true
            CurrentHostedLinux51SecurityRefreshAotEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-hosted-linux-security-refresh-aot-evidence.json"
            CurrentHostedLinux51SecuritySbomEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-hosted-linux-security-sbom-evidence.json"
            CurrentHostedLinux51SecurityPackageInventoryValidated = $true
            CurrentHostedLinux51SecurityFinalSbomApproved = $false
            CurrentProtobuf51HostedWindowsX64Validated = $true
            CurrentProtobuf51HostedWindowsX64Evidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-hosted-protobuf-evidence.json"
            CurrentProtobuf51AllRidsRemediated = $false
            CurrentLocalLinux51HeadlessEvidence = Get-FileEvidence -RelativePath "packaging/runtime/opencv-5.1.0-local-linux-headless-evidence.json"
            CurrentLocalLinux51HeadlessCandidatesValidated = $true
            CurrentLocalLinux51ThirdPartyEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-linux-thirdparty-evidence.json"
            CurrentLocalLinux51ThirdPartyCandidatesValidated = $true
            CurrentLocalFedora51Evidence = Get-FileEvidence -RelativePath "packaging/runtime/opencv-5.1.0-local-fedora44-evidence.json"
            CurrentLocalFedora51ProducerAndConsumersValidated = $true
            CurrentHostedLifecycle51Evidence = Get-FileEvidence -RelativePath "packaging/runtime/opencv-5.1.0-hosted-lifecycle-evidence.json"
            CurrentHostedLifecycle51ProducerPackageConsumersValidated = $true
            CurrentLifecycle51ActiveIdentitiesPromoted = $false
            CurrentHostedArm64Preview51Evidence = Get-FileEvidence -RelativePath "packaging/runtime/opencv-5.1.0-hosted-arm64-preview-evidence.json"
            CurrentHostedArm64Preview51ProducerPackageConsumersValidated = $true
            CurrentArm64Preview51ActiveIdentityPromoted = $false
            CurrentHostedX64Preview51Evidence = Get-FileEvidence -RelativePath "packaging/runtime/opencv-5.1.0-hosted-x64-preview-evidence.json"
            CurrentHostedX64Preview51ProducerPackageConsumersValidated = $true
            CurrentX64Preview51ActiveIdentityPromoted = $false
            CurrentFedora44ActiveIdentityPromoted = $false
            CurrentCompleteSourceLicenseReviewClaimed = $false
            CurrentLocalLinux51HeadlessAotValidated = $true
            CurrentLocalLinux51HeadlessAotEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-local-headless-aot-evidence.json"
            CurrentHostedLinux51HeadlessAotValidated = $false
            CurrentHeadlessAotPackageWideCompatibilityClaimed = $false
            CurrentHostedLinux51HeadlessValidated = $true
            CurrentHostedLinux51HeadlessEvidence = Get-FileEvidence -RelativePath "packaging/release/opencv-5.1.0-hosted-linux-headless-evidence.json"
            CurrentHostedLinux51HeadlessCameraNetworkValidated = $false
            CurrentHostedLinux51HeadlessTimedOutBackendRecoveryValidated = $false
            CurrentHostedLinux51HeadlessNativeAotValidated = $false
            CurrentHeadlessActiveIdentityPromoted = $false
            CurrentLinux51ThreeDistroGateComplete = $false
            HistoricalPerformanceRevision = "5.0.0"
            CurrentPerformanceHistoricalComparisonClaimed = $false
            LocalBuildRid = "win-x64"
            HistoricalUpstreamMapRevision = "5.0.0"
            CurrentDnnParserSlice = Get-FileEvidence -RelativePath "compatibility/opencv-5.1.0/dnn-upstream-summary.json"
            CurrentDnnParserDeclarationCount = 185
            CurrentDnnCompleteCppParityClaimed = $false
            HistoricalCatalogMapCount = 73
            CurrentParserRefreshInventory = Get-FileEvidence -RelativePath "compatibility/opencv-5.1.0/upstream-map-refresh-summary.json"
            CurrentRevisionRefreshedParserSliceCount = [int]$refresh51Summary.refreshedParserSliceCount
            CurrentRevisionPendingCatalogMapCount = [int]$refresh51Summary.pendingCatalogMapCount
            HistoricalSupportEvidenceRevision = "5.0.0"
            CurrentRevisionMultiRidValidated = $false
            CurrentRevisionUpstreamParityClaimed = $false
        }
        SourceSet = [ordered]@{
            FileCount = $sourceSet.FileCount
            Sha256 = $sourceSet.Sha256
            HashPolicy = "UTF-8 text normalized to LF; non-text bytes hashed raw; closeout record excluded"
        }
        PackageMatrix = [ordered]@{
            Path = "packaging/runtime/runtime-package-matrix.json"
            Sha256 = (Get-FileHash -LiteralPath $matrixPath -Algorithm SHA256).Hash.ToLowerInvariant()
            RidCount = @($matrix.rids).Count
            ProfileCount = @($matrix.profiles).Count
            EntryCount = @($matrix.rids).Count * @($matrix.profiles).Count
        }
        LifecycleRefreshMatrix = [ordered]@{
            Path = "packaging/runtime/runtime-lifecycle-refresh-matrix.json"
            Sha256 = (Get-FileHash -LiteralPath $lifecycleRefreshMatrixPath -Algorithm SHA256).Hash.ToLowerInvariant()
            Status = [string]$lifecycleRefreshMatrix.status
            RidCount = @($lifecycleRefreshMatrix.rids).Count
            ProfileCount = @($lifecycleRefreshMatrix.profiles).Count
            TargetCount = @($lifecycleRefreshMatrix.rids | ForEach-Object { @($_.producer.profiles).Count } | Measure-Object -Sum).Sum
            PublicationAllowed = [bool]$lifecycleRefreshMatrix.publicationAllowed
        }
        SupportContract = [ordered]@{
            Path = "packaging/runtime/runtime-support-contract.json"
            Sha256 = (Get-FileHash -LiteralPath (Join-Path $repo "packaging/runtime/runtime-support-contract.json") -Algorithm SHA256).Hash.ToLowerInvariant()
            MatrixEntryCount = @($support.realSupport).Count + @($support.compatibilityOnly).Count + @($support.pending).Count + @($support.excluded).Count
            RealSupportCount = @($support.realSupport).Count
            CompatibilityOnlyCount = @($support.compatibilityOnly).Count
            PendingSupportCount = @($support.pending).Count
            ExcludedSupportCount = @($support.excluded).Count
            OutsideMatrixCount = @($support.outsideMatrix).Count
            LifecycleRefreshCandidateCount = @($support.lifecycleRefreshCandidates).Count
            LifecycleRefreshCandidates = @($support.lifecycleRefreshCandidates | Sort-Object rid)
            WinX86FullStatus = $winX86FullStatus
            WinX86MiniStatus = ($support.excluded | Where-Object { $_.target -eq "win-x86/mini" }).status
            PackageSurfaceDefinesSupport = [bool]$support.policy.packageSurfaceIsSupport
            HostedPromotionEvidence = $support.hostedPromotionEvidence
        }
        ApiAbiBaseline = [ordered]@{
            Managed = [ordered]@{
                Path = "compatibility/managed-public-api.txt"
                SummaryPath = "compatibility/managed-public-api-summary.json"
                Sha256 = $summary.baselineSha256
                TypeCount = [int]$summary.typeCount
                MemberCount = [int]$summary.memberCount
                NamespaceCount = [int]$summary.namespaceCount
                TargetFramework = $summary.targetFramework
            }
            NativeFull = [ordered]@{
                Path = "src/OpenCvSharp.Native/generated/native_abi_manifest.txt"
                Sha256 = (Get-FileHash -LiteralPath (Join-Path $repo "src/OpenCvSharp.Native/generated/native_abi_manifest.txt") -Algorithm SHA256).Hash.ToLowerInvariant()
                FunctionCount = 2669
            }
            NativeMini = [ordered]@{
                Path = "src/OpenCvSharp.Native/generated/native_abi_mini_manifest.txt"
                Sha256 = (Get-FileHash -LiteralPath (Join-Path $repo "src/OpenCvSharp.Native/generated/native_abi_mini_manifest.txt") -Algorithm SHA256).Hash.ToLowerInvariant()
                FunctionCount = 527
            }
            NativeManagedBindingMap = [ordered]@{
                Path = "compatibility/native-managed-binding-map.txt"
                SummaryPath = "compatibility/native-managed-binding-summary.json"
                Sha256 = $bindingSummary.mappingSha256
                NativeFunctionCount = [int]$bindingSummary.nativeFunctionCount
                ManagedBoundCount = [int]$bindingSummary.managedBoundCount
                UnboundCount = [int]$bindingSummary.unboundCount
                ManagedOnlyCount = [int]$bindingSummary.managedOnlyCount
            }
            ImgProcUpstreamMap = [ordered]@{
                Path = "compatibility/imgproc-upstream-map.txt"
                SummaryPath = "compatibility/imgproc-upstream-summary.json"
                FamilyInventoryPath = "compatibility/imgproc-implemented-families.json"
                Sha256 = $imgProcSummary.mappingSha256
                DeclarationCount = [int]$imgProcSummary.declarationCount
                CallableCount = [int]$imgProcSummary.callableCount
                ImplementedCount = [int]$imgProcSummary.classificationCounts.implemented
                MissingCount = [int]$imgProcSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$imgProcSummary.classificationCounts.'intentionally-omitted'
                SelectedFamilyCount = [int]$imgProcSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$imgProcSummary.selectedDeclarationCount
                ManagedPublicMemberAdditionCount = [int]$imgProcSummary.managedPublicMemberAdditionCount
                RepositoryWideParityClaimed = [bool]$imgProcSummary.repositoryWideUpstreamParityClaimed
            }
            ImgCodecsUpstreamMap = [ordered]@{
                Path = "compatibility/imgcodecs-upstream-map.txt"
                SummaryPath = "compatibility/imgcodecs-upstream-summary.json"
                FamilyInventoryPath = "compatibility/imgcodecs-implemented-families.json"
                SourceReviewedExtensionsPath = "compatibility/imgcodecs-source-reviewed-extensions.json"
                Sha256 = $imgCodecsSummary.mappingSha256
                DeclarationCount = [int]$imgCodecsSummary.declarationCount
                CallableCount = [int]$imgCodecsSummary.callableCount
                ImplementedCount = [int]$imgCodecsSummary.classificationCounts.implemented
                MissingCount = [int]$imgCodecsSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$imgCodecsSummary.classificationCounts.'intentionally-omitted'
                SelectedFamilyCount = [int]$imgCodecsSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$imgCodecsSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$imgCodecsSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$imgCodecsSummary.managedPublicMemberAdditionCount
                RepositoryWideParityClaimed = [bool]$imgCodecsSummary.repositoryWideUpstreamParityClaimed
            }
            VideoIOUpstreamMap = [ordered]@{
                Path = "compatibility/videoio-upstream-map.txt"
                SummaryPath = "compatibility/videoio-upstream-summary.json"
                FamilyInventoryPath = "compatibility/videoio-implemented-families.json"
                RegistrySurfacePath = "compatibility/videoio-registry-surface.json"
                Sha256 = $videoIOSummary.mappingSha256
                RegistrySurfaceSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/videoio-registry-surface.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$videoIOSummary.declarationCount
                CallableCount = [int]$videoIOSummary.callableCount
                ImplementedCount = [int]$videoIOSummary.classificationCounts.implemented
                MissingCount = [int]$videoIOSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$videoIOSummary.classificationCounts.'intentionally-omitted'
                RegistryOperationCount = @($videoIORegistry.operations).Count
                RepositoryWideParityClaimed = [bool]$videoIOSummary.repositoryWideUpstreamParityClaimed
            }
            Calib3DUpstreamMap = [ordered]@{
                Path = "compatibility/calib3d-upstream-map.txt"
                SummaryPath = "compatibility/calib3d-upstream-summary.json"
                FamilyInventoryPath = "compatibility/calib3d-implemented-families.json"
                Sha256 = $calib3DSummary.mappingSha256
                DeclarationCount = [int]$calib3DSummary.declarationCount
                CallableCount = [int]$calib3DSummary.callableCount
                ImplementedCount = [int]$calib3DSummary.classificationCounts.implemented
                MissingCount = [int]$calib3DSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$calib3DSummary.classificationCounts.'intentionally-omitted'
                SourceHeaderCount = [int]$calib3DSummary.sourceHeaderCount
                SelectedFamilyCount = [int]$calib3DSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$calib3DSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$calib3DSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$calib3DSummary.managedPublicMemberAdditionCount
                RepositoryWideParityClaimed = [bool]$calib3DSummary.repositoryWideUpstreamParityClaimed
            }
            CoreUpstreamMap = [ordered]@{
                Path = "compatibility/core-upstream-map.txt"
                SummaryPath = "compatibility/core-upstream-summary.json"
                ClassificationPath = "compatibility/core-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/core-implemented-families.json"
                Sha256 = $coreSummary.mappingSha256
                DeclarationCount = [int]$coreSummary.declarationCount
                CallableCount = [int]$coreSummary.callableCount
                ImplementedCount = [int]$coreSummary.classificationCounts.implemented
                MissingCount = [int]$coreSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$coreSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$coreSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$coreSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = [int]$coreSummary.sourceHeaderCount
                SelectedFamilyCount = [int]$coreSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$coreSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$coreSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$coreSummary.managedPublicMemberAdditionCount
                RepositoryWideParityClaimed = [bool]$coreSummary.repositoryWideUpstreamParityClaimed
            }
            DnnUpstreamMap = [ordered]@{
                Path = "compatibility/dnn-upstream-map.txt"
                SummaryPath = "compatibility/dnn-upstream-summary.json"
                ClassificationPath = "compatibility/dnn-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/dnn-implemented-families.json"
                Sha256 = $dnnSummary.mappingSha256
                DeclarationCount = [int]$dnnSummary.declarationCount
                CallableCount = [int]$dnnSummary.callableCount
                ImplementedCount = [int]$dnnSummary.classificationCounts.implemented
                MissingCount = [int]$dnnSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$dnnSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$dnnSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$dnnSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = [int]$dnnSummary.sourceHeaderCount
                SelectedFamilyCount = [int]$dnnSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$dnnSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$dnnSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$dnnSummary.managedPublicMemberAdditionCount
                RepositoryWideParityClaimed = [bool]$dnnSummary.repositoryWideUpstreamParityClaimed
            }
            DnnSuperresUpstreamMap = [ordered]@{
                Path = "compatibility/dnn_superres-upstream-map.txt"
                SummaryPath = "compatibility/dnn_superres-upstream-summary.json"
                ClassificationPath = "compatibility/dnn_superres-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/dnn_superres-implemented-families.json"
                RawExtractionPath = "compatibility/dnn_superres-upstream-raw.json"
                Sha256 = $dnnSuperresSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/dnn_superres-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$dnnSuperresSummary.declarationCount
                CallableCount = [int]$dnnSuperresSummary.callableCount
                ImplementedCount = [int]$dnnSuperresSummary.classificationCounts.implemented
                MissingCount = [int]$dnnSuperresSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$dnnSuperresSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$dnnSuperresSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$dnnSuperresSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($dnnSuperresRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$dnnSuperresSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$dnnSuperresSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$dnnSuperresSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$dnnSuperresSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$dnnSuperresSummary.nativeEvidenceCount
                RepositoryWideParityClaimed = [bool]$dnnSuperresSummary.repositoryWideUpstreamParityClaimed
            }
            SuperresUpstreamMap = [ordered]@{
                Path = "compatibility/superres-upstream-map.txt"
                SummaryPath = "compatibility/superres-upstream-summary.json"
                ClassificationPath = "compatibility/superres-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/superres-implemented-families.json"
                RawExtractionPath = "compatibility/superres-upstream-raw.json"
                Sha256 = $superresSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/superres-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$superresSummary.declarationCount
                CallableCount = [int]$superresSummary.callableCount
                ImplementedCount = [int]$superresSummary.classificationCounts.implemented
                MissingCount = [int]$superresSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$superresSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$superresSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$superresSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($superresRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$superresSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$superresSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$superresSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$superresSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$superresSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$superresSummary.externalDataDependencyCount
                RepositoryWideParityClaimed = [bool]$superresSummary.repositoryWideUpstreamParityClaimed
            }
            JuliaUpstreamMap = [ordered]@{
                Path = "compatibility/julia-upstream-map.txt"
                SummaryPath = "compatibility/julia-upstream-summary.json"
                ClassificationPath = "compatibility/julia-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/julia-implemented-families.json"
                RawExtractionPath = "compatibility/julia-upstream-raw.json"
                Sha256 = $juliaSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/julia-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$juliaSummary.declarationCount
                CallableCount = [int]$juliaSummary.callableCount
                ImplementedCount = [int]$juliaSummary.classificationCounts.implemented
                MissingCount = [int]$juliaSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$juliaSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$juliaSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$juliaSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($juliaRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$juliaSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$juliaSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$juliaSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$juliaSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$juliaSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$juliaSummary.externalDataDependencyCount
                RepositoryWideParityClaimed = [bool]$juliaSummary.repositoryWideUpstreamParityClaimed
            }
            RgbdUpstreamMap = [ordered]@{
                Path = "compatibility/rgbd-upstream-map.txt"
                SummaryPath = "compatibility/rgbd-upstream-summary.json"
                ClassificationPath = "compatibility/rgbd-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/rgbd-implemented-families.json"
                RawExtractionPath = "compatibility/rgbd-upstream-raw.json"
                Sha256 = $rgbdSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/rgbd-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$rgbdSummary.declarationCount
                CallableCount = [int]$rgbdSummary.callableCount
                ImplementedCount = [int]$rgbdSummary.classificationCounts.implemented
                MissingCount = [int]$rgbdSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$rgbdSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$rgbdSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$rgbdSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($rgbdRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$rgbdSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$rgbdSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$rgbdSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$rgbdSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$rgbdSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$rgbdSummary.externalDataDependencyCount
                RepositoryWideParityClaimed = [bool]$rgbdSummary.repositoryWideUpstreamParityClaimed
            }
            CudaArithmUpstreamMap = [ordered]@{
                Path = "compatibility/cudaarithm-upstream-map.txt"
                SummaryPath = "compatibility/cudaarithm-upstream-summary.json"
                ClassificationPath = "compatibility/cudaarithm-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/cudaarithm-implemented-families.json"
                RawExtractionPath = "compatibility/cudaarithm-upstream-raw.json"
                Sha256 = $cudaarithmSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/cudaarithm-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$cudaarithmSummary.declarationCount
                CallableCount = [int]$cudaarithmSummary.callableCount
                ImplementedCount = [int]$cudaarithmSummary.classificationCounts.implemented
                MissingCount = [int]$cudaarithmSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$cudaarithmSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$cudaarithmSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$cudaarithmSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($cudaarithmRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$cudaarithmSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$cudaarithmSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$cudaarithmSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$cudaarithmSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$cudaarithmSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$cudaarithmSummary.externalDataDependencyCount
                CompatibilityBuildPath = [string]$cudaarithmRaw.compatibilityHeaders[0].path
                CompatibilityBuildSha256 = [string]$cudaarithmRaw.compatibilityHeaders[0].sha256
                ModuleBuildCondition = [string]$cudaarithmRaw.moduleBuildCondition
                RepositoryWideParityClaimed = [bool]$cudaarithmSummary.repositoryWideUpstreamParityClaimed
            }
            CudaBgSegmUpstreamMap = [ordered]@{
                Path = "compatibility/cudabgsegm-upstream-map.txt"
                SummaryPath = "compatibility/cudabgsegm-upstream-summary.json"
                ClassificationPath = "compatibility/cudabgsegm-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/cudabgsegm-implemented-families.json"
                RawExtractionPath = "compatibility/cudabgsegm-upstream-raw.json"
                Sha256 = $cudabgsegmSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/cudabgsegm-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$cudabgsegmSummary.declarationCount
                CallableCount = [int]$cudabgsegmSummary.callableCount
                ImplementedCount = [int]$cudabgsegmSummary.classificationCounts.implemented
                MissingCount = [int]$cudabgsegmSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$cudabgsegmSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$cudabgsegmSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$cudabgsegmSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($cudabgsegmRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$cudabgsegmSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$cudabgsegmSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$cudabgsegmSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$cudabgsegmSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$cudabgsegmSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$cudabgsegmSummary.externalDataDependencyCount
                CompatibilityBuildPath = [string]$cudabgsegmRaw.compatibilityHeaders[0].path
                CompatibilityBuildSha256 = [string]$cudabgsegmRaw.compatibilityHeaders[0].sha256
                ModuleBuildCondition = [string]$cudabgsegmRaw.moduleBuildCondition
                RepositoryWideParityClaimed = [bool]$cudabgsegmSummary.repositoryWideUpstreamParityClaimed
            }
            CudaFiltersUpstreamMap = [ordered]@{
                Path = "compatibility/cudafilters-upstream-map.txt"
                SummaryPath = "compatibility/cudafilters-upstream-summary.json"
                ClassificationPath = "compatibility/cudafilters-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/cudafilters-implemented-families.json"
                RawExtractionPath = "compatibility/cudafilters-upstream-raw.json"
                Sha256 = $cudafiltersSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/cudafilters-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$cudafiltersSummary.declarationCount
                CallableCount = [int]$cudafiltersSummary.callableCount
                ImplementedCount = [int]$cudafiltersSummary.classificationCounts.implemented
                MissingCount = [int]$cudafiltersSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$cudafiltersSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$cudafiltersSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$cudafiltersSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($cudafiltersRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$cudafiltersSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$cudafiltersSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$cudafiltersSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$cudafiltersSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$cudafiltersSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$cudafiltersSummary.externalDataDependencyCount
                CompatibilityBuildPath = [string]$cudafiltersRaw.compatibilityHeaders[0].path
                CompatibilityBuildSha256 = [string]$cudafiltersRaw.compatibilityHeaders[0].sha256
                ModuleBuildCondition = [string]$cudafiltersRaw.moduleBuildCondition
                RepositoryWideParityClaimed = [bool]$cudafiltersSummary.repositoryWideUpstreamParityClaimed
            }
            CudaImgProcUpstreamMap = [ordered]@{
                Path = "compatibility/cudaimgproc-upstream-map.txt"
                SummaryPath = "compatibility/cudaimgproc-upstream-summary.json"
                ClassificationPath = "compatibility/cudaimgproc-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/cudaimgproc-implemented-families.json"
                RawExtractionPath = "compatibility/cudaimgproc-upstream-raw.json"
                Sha256 = $cudaimgprocSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/cudaimgproc-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$cudaimgprocSummary.declarationCount
                CallableCount = [int]$cudaimgprocSummary.callableCount
                ImplementedCount = [int]$cudaimgprocSummary.classificationCounts.implemented
                MissingCount = [int]$cudaimgprocSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$cudaimgprocSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$cudaimgprocSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$cudaimgprocSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($cudaimgprocRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$cudaimgprocSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$cudaimgprocSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$cudaimgprocSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$cudaimgprocSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$cudaimgprocSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$cudaimgprocSummary.externalDataDependencyCount
                CompatibilityBuildPath = [string]$cudaimgprocRaw.compatibilityHeaders[0].path
                CompatibilityBuildSha256 = [string]$cudaimgprocRaw.compatibilityHeaders[0].sha256
                ModuleBuildCondition = [string]$cudaimgprocRaw.moduleBuildCondition
                RepositoryWideParityClaimed = [bool]$cudaimgprocSummary.repositoryWideUpstreamParityClaimed
            }
            CudaCodecUpstreamMap = [ordered]@{
                Path = "compatibility/cudacodec-upstream-map.txt"
                SummaryPath = "compatibility/cudacodec-upstream-summary.json"
                ClassificationPath = "compatibility/cudacodec-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/cudacodec-implemented-families.json"
                RawExtractionPath = "compatibility/cudacodec-upstream-raw.json"
                Sha256 = $cudacodecSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/cudacodec-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$cudacodecSummary.declarationCount
                CallableCount = [int]$cudacodecSummary.callableCount
                ImplementedCount = [int]$cudacodecSummary.classificationCounts.implemented
                MissingCount = [int]$cudacodecSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$cudacodecSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$cudacodecSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$cudacodecSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($cudacodecRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$cudacodecSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$cudacodecSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$cudacodecSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$cudacodecSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$cudacodecSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$cudacodecSummary.externalDataDependencyCount
                CompatibilityBuildPath = [string]$cudacodecRaw.compatibilityHeaders[0].path
                CompatibilityBuildSha256 = [string]$cudacodecRaw.compatibilityHeaders[0].sha256
                ModuleBuildCondition = [string]$cudacodecRaw.moduleBuildCondition
                RepositoryWideParityClaimed = [bool]$cudacodecSummary.repositoryWideUpstreamParityClaimed
            }
            CudaWarpingUpstreamMap = [ordered]@{
                Path = "compatibility/cudawarping-upstream-map.txt"
                SummaryPath = "compatibility/cudawarping-upstream-summary.json"
                ClassificationPath = "compatibility/cudawarping-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/cudawarping-implemented-families.json"
                RawExtractionPath = "compatibility/cudawarping-upstream-raw.json"
                Sha256 = $cudawarpingSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/cudawarping-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$cudawarpingSummary.declarationCount
                CallableCount = [int]$cudawarpingSummary.callableCount
                ImplementedCount = [int]$cudawarpingSummary.classificationCounts.implemented
                MissingCount = [int]$cudawarpingSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$cudawarpingSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$cudawarpingSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$cudawarpingSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($cudawarpingRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$cudawarpingSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$cudawarpingSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$cudawarpingSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$cudawarpingSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$cudawarpingSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$cudawarpingSummary.externalDataDependencyCount
                CompatibilityBuildPath = [string]$cudawarpingRaw.compatibilityHeaders[0].path
                CompatibilityBuildSha256 = [string]$cudawarpingRaw.compatibilityHeaders[0].sha256
                ModuleBuildCondition = [string]$cudawarpingRaw.moduleBuildCondition
                RepositoryWideParityClaimed = [bool]$cudawarpingSummary.repositoryWideUpstreamParityClaimed
            }
            WechatQRCodeUpstreamMap = [ordered]@{
                Path = "compatibility/wechat_qrcode-upstream-map.txt"
                SummaryPath = "compatibility/wechat_qrcode-upstream-summary.json"
                ClassificationPath = "compatibility/wechat_qrcode-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/wechat_qrcode-implemented-families.json"
                RawExtractionPath = "compatibility/wechat_qrcode-upstream-raw.json"
                Sha256 = $wechatQRCodeSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/wechat_qrcode-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$wechatQRCodeSummary.declarationCount
                CallableCount = [int]$wechatQRCodeSummary.callableCount
                ImplementedCount = [int]$wechatQRCodeSummary.classificationCounts.implemented
                MissingCount = [int]$wechatQRCodeSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$wechatQRCodeSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$wechatQRCodeSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$wechatQRCodeSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($wechatQRCodeRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$wechatQRCodeSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$wechatQRCodeSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$wechatQRCodeSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$wechatQRCodeSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$wechatQRCodeSummary.nativeEvidenceCount
                RepositoryWideParityClaimed = [bool]$wechatQRCodeSummary.repositoryWideUpstreamParityClaimed
            }
            Cnn3DObjUpstreamMap = [ordered]@{
                Path = "compatibility/cnn_3dobj-upstream-map.txt"
                SummaryPath = "compatibility/cnn_3dobj-upstream-summary.json"
                ClassificationPath = "compatibility/cnn_3dobj-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/cnn_3dobj-implemented-families.json"
                RawExtractionPath = "compatibility/cnn_3dobj-upstream-raw.json"
                Sha256 = $cnn3DObjSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/cnn_3dobj-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$cnn3DObjSummary.declarationCount
                CallableCount = [int]$cnn3DObjSummary.callableCount
                ImplementedCount = [int]$cnn3DObjSummary.classificationCounts.implemented
                MissingCount = [int]$cnn3DObjSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$cnn3DObjSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$cnn3DObjSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$cnn3DObjSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($cnn3DObjRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$cnn3DObjSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$cnn3DObjSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$cnn3DObjSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$cnn3DObjSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$cnn3DObjSummary.nativeEvidenceCount
                RepositoryWideParityClaimed = [bool]$cnn3DObjSummary.repositoryWideUpstreamParityClaimed
            }
            SignalUpstreamMap = [ordered]@{
                Path = "compatibility/signal-upstream-map.txt"
                SummaryPath = "compatibility/signal-upstream-summary.json"
                ClassificationPath = "compatibility/signal-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/signal-implemented-families.json"
                RawExtractionPath = "compatibility/signal-upstream-raw.json"
                Sha256 = $signalSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/signal-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$signalSummary.declarationCount
                CallableCount = [int]$signalSummary.callableCount
                ImplementedCount = [int]$signalSummary.classificationCounts.implemented
                MissingCount = [int]$signalSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$signalSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$signalSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$signalSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($signalRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$signalSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$signalSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$signalSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$signalSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$signalSummary.nativeEvidenceCount
                RepositoryWideParityClaimed = [bool]$signalSummary.repositoryWideUpstreamParityClaimed
            }
             DpmUpstreamMap = [ordered]@{
                 Path = "compatibility/dpm-upstream-map.txt"
                 SummaryPath = "compatibility/dpm-upstream-summary.json"
                 ClassificationPath = "compatibility/dpm-upstream-classifications.json"
                 FamilyInventoryPath = "compatibility/dpm-implemented-families.json"
                 RawExtractionPath = "compatibility/dpm-upstream-raw.json"
                 Sha256 = $dpmSummary.mappingSha256
                 RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/dpm-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                 DeclarationCount = [int]$dpmSummary.declarationCount
                 CallableCount = [int]$dpmSummary.callableCount
                 ImplementedCount = [int]$dpmSummary.classificationCounts.implemented
                 MissingCount = [int]$dpmSummary.classificationCounts.missing
                 IntentionallyOmittedCount = [int]$dpmSummary.classificationCounts.'intentionally-omitted'
                 UnsupportedCount = [int]$dpmSummary.classificationCounts.unsupported
                 UpstreamConditionalCount = [int]$dpmSummary.classificationCounts.'upstream-conditional'
                 SourceHeaderCount = @($dpmRaw.sourceHeaders).Count
                 SelectedFamilyCount = [int]$dpmSummary.selectedFamilyCount
                 SelectedDeclarationCount = [int]$dpmSummary.selectedDeclarationCount
                 ManagedPublicTypeAdditionCount = [int]$dpmSummary.managedPublicTypeAdditionCount
                 ManagedPublicMemberAdditionCount = [int]$dpmSummary.managedPublicMemberAdditionCount
                 NativeEntrypointAdditionCount = [int]$dpmSummary.nativeEvidenceCount
                 RepositoryWideParityClaimed = [bool]$dpmSummary.repositoryWideUpstreamParityClaimed
             }
             HdfUpstreamMap = [ordered]@{
                 Path = "compatibility/hdf-upstream-map.txt"
                 SummaryPath = "compatibility/hdf-upstream-summary.json"
                 ClassificationPath = "compatibility/hdf-upstream-classifications.json"
                 FamilyInventoryPath = "compatibility/hdf-implemented-families.json"
                 RawExtractionPath = "compatibility/hdf-upstream-raw.json"
                 Sha256 = $hdfSummary.mappingSha256
                 RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/hdf-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                 DeclarationCount = [int]$hdfSummary.declarationCount
                 CallableCount = [int]$hdfSummary.callableCount
                 ImplementedCount = [int]$hdfSummary.classificationCounts.implemented
                 MissingCount = [int]$hdfSummary.classificationCounts.missing
                 IntentionallyOmittedCount = [int]$hdfSummary.classificationCounts.'intentionally-omitted'
                 UnsupportedCount = [int]$hdfSummary.classificationCounts.unsupported
                 UpstreamConditionalCount = [int]$hdfSummary.classificationCounts.'upstream-conditional'
                 SourceHeaderCount = @($hdfRaw.sourceHeaders).Count
                 SelectedFamilyCount = [int]$hdfSummary.selectedFamilyCount
                 SelectedDeclarationCount = [int]$hdfSummary.selectedDeclarationCount
                 ManagedPublicTypeAdditionCount = [int]$hdfSummary.managedPublicTypeAdditionCount
                 ManagedPublicMemberAdditionCount = [int]$hdfSummary.managedPublicMemberAdditionCount
                 NativeEntrypointAdditionCount = [int]$hdfSummary.nativeEvidenceCount
                 ExternalDataDependencyCount = [int]$hdfSummary.externalDataDependencyCount
                 RepositoryWideParityClaimed = [bool]$hdfSummary.repositoryWideUpstreamParityClaimed
             }
             TextUpstreamMap = [ordered]@{
                 Path = "compatibility/text-upstream-map.txt"
                 SummaryPath = "compatibility/text-upstream-summary.json"
                 ClassificationPath = "compatibility/text-upstream-classifications.json"
                 FamilyInventoryPath = "compatibility/text-implemented-families.json"
                 RawExtractionPath = "compatibility/text-upstream-raw.json"
                 Sha256 = $textSummary.mappingSha256
                 RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/text-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                 DeclarationCount = [int]$textSummary.declarationCount
                 CallableCount = [int]$textSummary.callableCount
                 ImplementedCount = [int]$textSummary.classificationCounts.implemented
                 MissingCount = [int]$textSummary.classificationCounts.missing
                 IntentionallyOmittedCount = [int]$textSummary.classificationCounts.'intentionally-omitted'
                 UnsupportedCount = [int]$textSummary.classificationCounts.unsupported
                 UpstreamConditionalCount = [int]$textSummary.classificationCounts.'upstream-conditional'
                 SourceHeaderCount = @($textRaw.sourceHeaders).Count
                 SelectedFamilyCount = [int]$textSummary.selectedFamilyCount
                 SelectedDeclarationCount = [int]$textSummary.selectedDeclarationCount
                 ManagedPublicTypeAdditionCount = [int]$textSummary.managedPublicTypeAdditionCount
                 ManagedPublicMemberAdditionCount = [int]$textSummary.managedPublicMemberAdditionCount
                 NativeEntrypointAdditionCount = [int]$textSummary.nativeEvidenceCount
                 ExternalDataDependencyCount = [int]$textSummary.externalDataDependencyCount
                 RepositoryWideParityClaimed = [bool]$textSummary.repositoryWideUpstreamParityClaimed
             }
            FeaturesUpstreamMap = [ordered]@{
                Path = "compatibility/features-upstream-map.txt"
                SummaryPath = "compatibility/features-upstream-summary.json"
                ClassificationPath = "compatibility/features-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/features-implemented-families.json"
                SourceReviewedExtensionsPath = "compatibility/features-source-reviewed-extensions.json"
                Sha256 = $featuresSummary.mappingSha256
                DeclarationCount = [int]$featuresSummary.declarationCount
                CallableCount = [int]$featuresSummary.callableCount
                ImplementedCount = [int]$featuresSummary.classificationCounts.implemented
                MissingCount = [int]$featuresSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$featuresSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$featuresSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$featuresSummary.classificationCounts.'upstream-conditional'
                CompatibilityHeaderCount = [int]$featuresSummary.compatibilityHeaderCount
                SourceHeaderCount = [int]$featuresSummary.sourceHeaderCount
                SourceReviewedExtensionCount = [int]$featuresSummary.sourceReviewedExtensionDeclarationCount
                SelectedFamilyCount = [int]$featuresSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$featuresSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$featuresSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$featuresSummary.managedPublicMemberAdditionCount
                RepositoryWideParityClaimed = [bool]$featuresSummary.repositoryWideUpstreamParityClaimed
            }
            HighGuiUpstreamMap = [ordered]@{
                Path = "compatibility/highgui-upstream-map.txt"
                SummaryPath = "compatibility/highgui-upstream-summary.json"
                ClassificationPath = "compatibility/highgui-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/highgui-implemented-families.json"
                RawExtractionPath = "compatibility/highgui-upstream-raw.json"
                Sha256 = $highGuiSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/highgui-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$highGuiSummary.declarationCount
                CallableCount = [int]$highGuiSummary.callableCount
                ImplementedCount = [int]$highGuiSummary.classificationCounts.implemented
                MissingCount = [int]$highGuiSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$highGuiSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$highGuiSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$highGuiSummary.classificationCounts.'upstream-conditional'
                CompatibilityHeaderCount = [int]$highGuiSummary.compatibilityHeaderCount
                ExcludedPublicHeaderCount = [int]$highGuiSummary.excludedPublicHeaderCount
                SourceHeaderCount = [int]$highGuiSummary.sourceHeaderCount
                SourceReviewedExtensionCount = [int]$highGuiSummary.sourceReviewedExtensionCount
                SelectedFamilyCount = [int]$highGuiSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$highGuiSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$highGuiSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$highGuiSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$highGuiSummary.nativeEntrypointAdditionCount
                RepositoryWideParityClaimed = [bool]$highGuiSummary.repositoryWideUpstreamParityClaimed
            }
            ObjDetectUpstreamMap = [ordered]@{
                Path = "compatibility/objdetect-upstream-map.txt"
                SummaryPath = "compatibility/objdetect-upstream-summary.json"
                ClassificationPath = "compatibility/objdetect-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/objdetect-implemented-families.json"
                RawExtractionPath = "compatibility/objdetect-upstream-raw.json"
                Sha256 = $objDetectSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/objdetect-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$objDetectSummary.declarationCount
                CallableCount = [int]$objDetectSummary.callableCount
                ImplementedCount = [int]$objDetectSummary.classificationCounts.implemented
                MissingCount = [int]$objDetectSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$objDetectSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$objDetectSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$objDetectSummary.classificationCounts.'upstream-conditional'
                CompatibilityHeaderCount = [int]$objDetectSummary.compatibilityHeaderCount
                SourceHeaderCount = [int]$objDetectSummary.sourceHeaderCount
                SelectedFamilyCount = [int]$objDetectSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$objDetectSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$objDetectSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$objDetectSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$objDetectSummary.nativeEntrypointAdditionCount
                RepositoryWideParityClaimed = [bool]$objDetectSummary.repositoryWideUpstreamParityClaimed
            }
            PhotoUpstreamMap = [ordered]@{
                Path = "compatibility/photo-upstream-map.txt"
                SummaryPath = "compatibility/photo-upstream-summary.json"
                ClassificationPath = "compatibility/photo-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/photo-implemented-families.json"
                RawExtractionPath = "compatibility/photo-upstream-raw.json"
                Sha256 = $photoSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/photo-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$photoSummary.declarationCount
                CallableCount = [int]$photoSummary.callableCount
                ImplementedCount = [int]$photoSummary.classificationCounts.implemented
                MissingCount = [int]$photoSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$photoSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$photoSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$photoSummary.classificationCounts.'upstream-conditional'
                CompatibilityHeaderCount = [int]$photoSummary.compatibilityHeaderCount
                ExcludedPublicHeaderCount = [int]$photoSummary.excludedPublicHeaderCount
                SourceHeaderCount = [int]$photoSummary.sourceHeaderCount
                SelectedFamilyCount = [int]$photoSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$photoSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$photoSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$photoSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$photoSummary.nativeEntrypointAdditionCount
                RepositoryWideParityClaimed = [bool]$photoSummary.repositoryWideUpstreamParityClaimed
            }
            MlUpstreamMap = [ordered]@{
                Path = "compatibility/ml-upstream-map.txt"
                SummaryPath = "compatibility/ml-upstream-summary.json"
                ClassificationPath = "compatibility/ml-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/ml-implemented-families.json"
                RawExtractionPath = "compatibility/ml-upstream-raw.json"
                Sha256 = $mlSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/ml-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$mlSummary.declarationCount
                CallableCount = [int]$mlSummary.callableCount
                ImplementedCount = [int]$mlSummary.classificationCounts.implemented
                MissingCount = [int]$mlSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$mlSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$mlSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$mlSummary.classificationCounts.'upstream-conditional'
                CompatibilityHeaderCount = [int]$mlSummary.compatibilityHeaderCount
                ExcludedPublicHeaderCount = [int]$mlSummary.excludedPublicHeaderCount
                SourceHeaderCount = [int]$mlSummary.sourceHeaderCount
                SourceReviewedExtensionCount = [int]$mlSummary.sourceReviewedExtensionCount
                SelectedFamilyCount = [int]$mlSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$mlSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$mlSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$mlSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$mlSummary.nativeEntrypointAdditionCount
                RepositoryWideParityClaimed = [bool]$mlSummary.repositoryWideUpstreamParityClaimed
            }
            TrackingUpstreamMap = [ordered]@{
                Path = "compatibility/tracking-upstream-map.txt"
                SummaryPath = "compatibility/tracking-upstream-summary.json"
                ClassificationPath = "compatibility/tracking-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/tracking-implemented-families.json"
                RawExtractionPath = "compatibility/tracking-upstream-raw.json"
                Sha256 = $trackingSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/tracking-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$trackingSummary.declarationCount
                CallableCount = [int]$trackingSummary.callableCount
                ImplementedCount = [int]$trackingSummary.classificationCounts.implemented
                MissingCount = [int]$trackingSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$trackingSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$trackingSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$trackingSummary.classificationCounts.'upstream-conditional'
                PrimaryDeclarationCount = [int]$trackingSummary.primaryDeclarationCount
                PrimaryCallableCount = [int]$trackingSummary.primaryCallableCount
                LegacyDeclarationCount = [int]$trackingSummary.legacyDeclarationCount
                LegacyCallableCount = [int]$trackingSummary.legacyCallableCount
                CompatibilityHeaderCount = [int]$trackingSummary.compatibilityHeaderCount
                ExcludedPublicHeaderCount = [int]$trackingSummary.excludedPublicHeaderCount
                SourceHeaderCount = [int]$trackingSummary.sourceHeaderCount
                SourceReviewedExtensionCount = [int]$trackingSummary.sourceReviewedExtensionCount
                SelectedFamilyCount = [int]$trackingSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$trackingSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$trackingSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$trackingSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$trackingSummary.nativeEntrypointAdditionCount
                MainVideoRowsDoubleCounted = [bool]$trackingSummary.mainVideoRowsDoubleCounted
                LegacyRowsMixedIntoPrimary = [bool]$trackingSummary.legacyRowsMixedIntoPrimary
                RepositoryWideParityClaimed = [bool]$trackingSummary.repositoryWideUpstreamParityClaimed
            }
            StitchingUpstreamMap = [ordered]@{
                Path = "compatibility/stitching-upstream-map.txt"
                SummaryPath = "compatibility/stitching-upstream-summary.json"
                ClassificationPath = "compatibility/stitching-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/stitching-implemented-families.json"
                RawExtractionPath = "compatibility/stitching-upstream-raw.json"
                Sha256 = $stitchingSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/stitching-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$stitchingSummary.declarationCount
                CallableCount = [int]$stitchingSummary.callableCount
                ImplementedCount = [int]$stitchingSummary.classificationCounts.implemented
                MissingCount = [int]$stitchingSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$stitchingSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$stitchingSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$stitchingSummary.classificationCounts.'upstream-conditional'
                HighLevelDeclarationCount = [int]$stitchingSummary.surfaceCounts.primary.declarations
                HighLevelCallableCount = [int]$stitchingSummary.surfaceCounts.primary.callables
                HighLevelImplementedCount = [int]$stitchingSummary.surfaceCounts.primary.implemented
                PublicWarperDeclarationCount = [int]$stitchingSummary.surfaceCounts.'public-warpers'.declarations
                PublicWarperCallableCount = [int]$stitchingSummary.surfaceCounts.'public-warpers'.callables
                PublicWarperImplementedCount = [int]$stitchingSummary.surfaceCounts.'public-warpers'.implemented
                BlenderDeclarationCount = [int]$stitchingSummary.surfaceCounts.'detail-blenders'.declarations
                BlenderCallableCount = [int]$stitchingSummary.surfaceCounts.'detail-blenders'.callables
                BlenderImplementedCount = [int]$stitchingSummary.surfaceCounts.'detail-blenders'.implemented
                ExposureDeclarationCount = [int]$stitchingSummary.surfaceCounts.'detail-exposure'.declarations
                ExposureCallableCount = [int]$stitchingSummary.surfaceCounts.'detail-exposure'.callables
                ExposureImplementedCount = [int]$stitchingSummary.surfaceCounts.'detail-exposure'.implemented
                MatcherDeclarationCount = [int]$stitchingSummary.surfaceCounts.'detail-matchers'.declarations
                MatcherCallableCount = [int]$stitchingSummary.surfaceCounts.'detail-matchers'.callables
                MatcherImplementedCount = [int]$stitchingSummary.surfaceCounts.'detail-matchers'.implemented
                SeamFinderDeclarationCount = [int]$stitchingSummary.surfaceCounts.'detail-seam-finders'.declarations
                SeamFinderCallableCount = [int]$stitchingSummary.surfaceCounts.'detail-seam-finders'.callables
                SeamFinderImplementedCount = [int]$stitchingSummary.surfaceCounts.'detail-seam-finders'.implemented
                TimelapserDeclarationCount = [int]$stitchingSummary.surfaceCounts.'detail-timelapsers'.declarations
                TimelapserCallableCount = [int]$stitchingSummary.surfaceCounts.'detail-timelapsers'.callables
                TimelapserImplementedCount = [int]$stitchingSummary.surfaceCounts.'detail-timelapsers'.implemented
                UtilityDeclarationCount = [int]$stitchingSummary.surfaceCounts.'detail-util'.declarations
                UtilityCallableCount = [int]$stitchingSummary.surfaceCounts.'detail-util'.callables
                UtilityImplementedCount = [int]$stitchingSummary.surfaceCounts.'detail-util'.implemented
                DetailWarperDeclarationCount = [int]$stitchingSummary.surfaceCounts.'detail-warpers'.declarations
                DetailWarperCallableCount = [int]$stitchingSummary.surfaceCounts.'detail-warpers'.callables
                DetailWarperImplementedCount = [int]$stitchingSummary.surfaceCounts.'detail-warpers'.implemented
                CompatibilityHeaderCount = [int]$stitchingSummary.compatibilityHeaderCount
                SourceHeaderCount = [int]$stitchingSummary.sourceHeaderCount
                SourceReviewedExtensionCount = [int]$stitchingSummary.sourceReviewedExtensionCount
                SelectedFamilyCount = [int]$stitchingSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$stitchingSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$stitchingSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$stitchingSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$stitchingSummary.nativeEntrypointAdditionCount
                UMatExecutionClaimed = [bool]$stitchingSummary.uMatExecutionClaimed
                DetailRowsMixedIntoHighLevel = [bool]$stitchingSummary.detailRowsMixedIntoHighLevel
                RepositoryWideParityClaimed = [bool]$stitchingSummary.repositoryWideUpstreamParityClaimed
            }
            VideoUpstreamMap = [ordered]@{
                Path = "compatibility/video-upstream-map.txt"
                SummaryPath = "compatibility/video-upstream-summary.json"
                ClassificationPath = "compatibility/video-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/video-implemented-families.json"
                RawExtractionPath = "compatibility/video-upstream-raw.json"
                Sha256 = $videoSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/video-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$videoSummary.declarationCount
                CallableCount = [int]$videoSummary.callableCount
                ImplementedCount = [int]$videoSummary.classificationCounts.implemented
                MissingCount = [int]$videoSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$videoSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$videoSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$videoSummary.classificationCounts.'upstream-conditional'
                CompatibilityHeaderCount = [int]$videoSummary.compatibilityHeaderCount
                ExcludedPublicHeaderCount = [int]$videoSummary.excludedPublicHeaderCount
                SourceHeaderCount = [int]$videoSummary.sourceHeaderCount
                SelectedFamilyCount = [int]$videoSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$videoSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$videoSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$videoSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$videoSummary.nativeEntrypointAdditionCount
                RepositoryWideParityClaimed = [bool]$videoSummary.repositoryWideUpstreamParityClaimed
            }
            SurfaceMatchingUpstreamMap = [ordered]@{
                Path = "compatibility/surface_matching-upstream-map.txt"
                SummaryPath = "compatibility/surface_matching-upstream-summary.json"
                ClassificationPath = "compatibility/surface_matching-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/surface_matching-implemented-families.json"
                RawExtractionPath = "compatibility/surface_matching-upstream-raw.json"
                Sha256 = $surfaceMatchingSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/surface_matching-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$surfaceMatchingSummary.declarationCount
                CallableCount = [int]$surfaceMatchingSummary.callableCount
                ImplementedCount = [int]$surfaceMatchingSummary.classificationCounts.implemented
                MissingCount = [int]$surfaceMatchingSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$surfaceMatchingSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$surfaceMatchingSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$surfaceMatchingSummary.classificationCounts.'upstream-conditional'
                SelectedFamilyCount = [int]$surfaceMatchingSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$surfaceMatchingSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$surfaceMatchingSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$surfaceMatchingSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$surfaceMatchingSummary.nativeEvidenceCount
                RepositoryWideParityClaimed = [bool]$surfaceMatchingSummary.repositoryWideUpstreamParityClaimed
            }
            RegUpstreamMap = [ordered]@{
                Path = "compatibility/reg-upstream-map.txt"
                SummaryPath = "compatibility/reg-upstream-summary.json"
                ClassificationPath = "compatibility/reg-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/reg-implemented-families.json"
                RawExtractionPath = "compatibility/reg-upstream-raw.json"
                Sha256 = $regSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/reg-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$regSummary.declarationCount
                CallableCount = [int]$regSummary.callableCount
                ImplementedCount = [int]$regSummary.classificationCounts.implemented
                MissingCount = [int]$regSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$regSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$regSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$regSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($regRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$regSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$regSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$regSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$regSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$regSummary.nativeEvidenceCount
                RepositoryWideParityClaimed = [bool]$regSummary.repositoryWideUpstreamParityClaimed
            }
            XStereoUpstreamMap = [ordered]@{
                Path = "compatibility/xstereo-upstream-map.txt"
                SummaryPath = "compatibility/xstereo-upstream-summary.json"
                ClassificationPath = "compatibility/xstereo-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/xstereo-implemented-families.json"
                RawExtractionPath = "compatibility/xstereo-upstream-raw.json"
                Sha256 = $xstereoSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/xstereo-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$xstereoSummary.declarationCount
                CallableCount = [int]$xstereoSummary.callableCount
                ImplementedCount = [int]$xstereoSummary.classificationCounts.implemented
                MissingCount = [int]$xstereoSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$xstereoSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$xstereoSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$xstereoSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($xstereoRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$xstereoSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$xstereoSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$xstereoSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$xstereoSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$xstereoSummary.nativeEvidenceCount
                RepositoryWideParityClaimed = [bool]$xstereoSummary.repositoryWideUpstreamParityClaimed
            }
            PtCloudUpstreamMap = [ordered]@{
                Path = "compatibility/ptcloud-upstream-map.txt"
                SummaryPath = "compatibility/ptcloud-upstream-summary.json"
                ClassificationPath = "compatibility/ptcloud-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/ptcloud-implemented-families.json"
                RawExtractionPath = "compatibility/ptcloud-upstream-raw.json"
                Sha256 = $ptcloudSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/ptcloud-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$ptcloudSummary.declarationCount
                CallableCount = [int]$ptcloudSummary.callableCount
                ImplementedCount = [int]$ptcloudSummary.classificationCounts.implemented
                MissingCount = [int]$ptcloudSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$ptcloudSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$ptcloudSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$ptcloudSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($ptcloudRaw.sourceHeaders).Count
                ExcludedPublicHeaderCount = @($ptcloudRaw.excludedPublicHeaders).Count
                SelectedFamilyCount = [int]$ptcloudSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$ptcloudSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$ptcloudSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$ptcloudSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$ptcloudSummary.nativeEvidenceCount
                RepositoryWideParityClaimed = [bool]$ptcloudSummary.repositoryWideUpstreamParityClaimed
            }
            XObjDetectUpstreamMap = [ordered]@{
                Path = "compatibility/xobjdetect-upstream-map.txt"
                SummaryPath = "compatibility/xobjdetect-upstream-summary.json"
                ClassificationPath = "compatibility/xobjdetect-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/xobjdetect-implemented-families.json"
                RawExtractionPath = "compatibility/xobjdetect-upstream-raw.json"
                Sha256 = $xobjdetectSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/xobjdetect-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$xobjdetectSummary.declarationCount
                CallableCount = [int]$xobjdetectSummary.callableCount
                ImplementedCount = [int]$xobjdetectSummary.classificationCounts.implemented
                MissingCount = [int]$xobjdetectSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$xobjdetectSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$xobjdetectSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$xobjdetectSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($xobjdetectRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$xobjdetectSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$xobjdetectSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$xobjdetectSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$xobjdetectSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$xobjdetectSummary.nativeEvidenceCount
                RepositoryWideParityClaimed = [bool]$xobjdetectSummary.repositoryWideUpstreamParityClaimed
            }
            XFeatures2DUpstreamMap = [ordered]@{
                Path = "compatibility/xfeatures2d-upstream-map.txt"
                SummaryPath = "compatibility/xfeatures2d-upstream-summary.json"
                ClassificationPath = "compatibility/xfeatures2d-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/xfeatures2d-implemented-families.json"
                RawExtractionPath = "compatibility/xfeatures2d-upstream-raw.json"
                Sha256 = $xfeatures2dSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/xfeatures2d-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$xfeatures2dSummary.declarationCount
                CallableCount = [int]$xfeatures2dSummary.callableCount
                ImplementedCount = [int]$xfeatures2dSummary.classificationCounts.implemented
                MissingCount = [int]$xfeatures2dSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$xfeatures2dSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$xfeatures2dSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$xfeatures2dSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($xfeatures2dRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$xfeatures2dSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$xfeatures2dSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$xfeatures2dSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$xfeatures2dSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$xfeatures2dSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$xfeatures2dSummary.externalDataDependencyCount
                RepositoryWideParityClaimed = [bool]$xfeatures2dSummary.repositoryWideUpstreamParityClaimed
            }
            VideoStabUpstreamMap = [ordered]@{
                Path = "compatibility/videostab-upstream-map.txt"
                SummaryPath = "compatibility/videostab-upstream-summary.json"
                ClassificationPath = "compatibility/videostab-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/videostab-implemented-families.json"
                RawExtractionPath = "compatibility/videostab-upstream-raw.json"
                Sha256 = $videostabSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/videostab-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$videostabSummary.declarationCount
                CallableCount = [int]$videostabSummary.callableCount
                ClassCount = [int]$videostabSummary.classCount
                EnumCount = [int]$videostabSummary.enumCount
                MetadataCount = [int]$videostabSummary.classificationCounts.'non-callable-metadata'
                ProtectedExclusionCount = 22
                ParserMode = [string]$videostabRaw.parserMode
                ImplementedCount = [int]$videostabSummary.classificationCounts.implemented
                MissingCount = [int]$videostabSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$videostabSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$videostabSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$videostabSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($videostabRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$videostabSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$videostabSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$videostabSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$videostabSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$videostabSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$videostabSummary.externalDataDependencyCount
                RepositoryWideParityClaimed = [bool]$videostabSummary.repositoryWideUpstreamParityClaimed
            }
            DatasetsUpstreamMap = [ordered]@{
                Path = "compatibility/datasets-upstream-map.txt"
                SummaryPath = "compatibility/datasets-upstream-summary.json"
                ClassificationPath = "compatibility/datasets-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/datasets-implemented-families.json"
                RawExtractionPath = "compatibility/datasets-upstream-raw.json"
                Sha256 = $datasetsSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/datasets-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$datasetsSummary.declarationCount
                CallableCount = [int]$datasetsSummary.callableCount
                ClassCount = [int]$datasetsSummary.classCount
                EnumCount = [int]$datasetsSummary.enumCount
                MetadataCount = [int]$datasetsSummary.classificationCounts.'non-callable-metadata'
                ImplementedCount = [int]$datasetsSummary.classificationCounts.implemented
                MissingCount = [int]$datasetsSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$datasetsSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$datasetsSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$datasetsSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($datasetsRaw.sourceHeaders).Count
                CompatibilityHeaderCount = @($datasetsRaw.compatibilityHeaders).Count
                ParserMode = [string]$datasetsRaw.parserMode
                SelectedFamilyCount = [int]$datasetsSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$datasetsSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$datasetsSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$datasetsSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$datasetsSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$datasetsSummary.externalDataDependencyCount
                RepositoryWideParityClaimed = [bool]$datasetsSummary.repositoryWideUpstreamParityClaimed
            }
            VizUpstreamMap = [ordered]@{
                Path = "compatibility/viz-upstream-map.txt"
                SummaryPath = "compatibility/viz-upstream-summary.json"
                ClassificationPath = "compatibility/viz-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/viz-implemented-families.json"
                RawExtractionPath = "compatibility/viz-upstream-raw.json"
                Sha256 = $vizSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/viz-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$vizSummary.declarationCount
                CallableCount = [int]$vizSummary.callableCount
                ClassCount = [int]$vizSummary.classCount
                EnumCount = [int]$vizSummary.enumCount
                MetadataCount = [int]$vizSummary.classificationCounts.'non-callable-metadata'
                ImplementedCount = [int]$vizSummary.classificationCounts.implemented
                MissingCount = [int]$vizSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$vizSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$vizSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$vizSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($vizRaw.sourceHeaders).Count
                CompatibilityHeaderCount = @($vizRaw.compatibilityHeaders).Count
                ParserMode = [string]$vizRaw.parserMode
                SelectedFamilyCount = [int]$vizSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$vizSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$vizSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$vizSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$vizSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$vizSummary.externalDataDependencyCount
                RepositoryWideParityClaimed = [bool]$vizSummary.repositoryWideUpstreamParityClaimed
            }
            OvisUpstreamMap = [ordered]@{
                Path = "compatibility/ovis-upstream-map.txt"
                SummaryPath = "compatibility/ovis-upstream-summary.json"
                ClassificationPath = "compatibility/ovis-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/ovis-implemented-families.json"
                RawExtractionPath = "compatibility/ovis-upstream-raw.json"
                Sha256 = $ovisSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/ovis-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$ovisSummary.declarationCount
                CallableCount = [int]$ovisSummary.callableCount
                ClassCount = [int]$ovisSummary.classCount
                EnumCount = [int]$ovisSummary.enumCount
                MetadataCount = [int]$ovisSummary.classificationCounts.'non-callable-metadata'
                ImplementedCount = [int]$ovisSummary.classificationCounts.implemented
                MissingCount = [int]$ovisSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$ovisSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$ovisSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$ovisSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($ovisRaw.sourceHeaders).Count
                CompatibilityHeaderCount = @($ovisRaw.compatibilityHeaders).Count
                SelectedFamilyCount = [int]$ovisSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$ovisSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$ovisSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$ovisSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$ovisSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$ovisSummary.externalDataDependencyCount
                RepositoryWideParityClaimed = [bool]$ovisSummary.repositoryWideUpstreamParityClaimed
            }
            FastCVUpstreamMap = [ordered]@{
                Path = "compatibility/fastcv-upstream-map.txt"
                SummaryPath = "compatibility/fastcv-upstream-summary.json"
                ClassificationPath = "compatibility/fastcv-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/fastcv-implemented-families.json"
                RawExtractionPath = "compatibility/fastcv-upstream-raw.json"
                Sha256 = $fastcvSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/fastcv-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$fastcvSummary.declarationCount
                CallableCount = [int]$fastcvSummary.callableCount
                ClassCount = [int]$fastcvSummary.classCount
                EnumCount = [int]$fastcvSummary.enumCount
                MetadataCount = [int]$fastcvSummary.classificationCounts.'non-callable-metadata'
                ImplementedCount = [int]$fastcvSummary.classificationCounts.implemented
                MissingCount = [int]$fastcvSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$fastcvSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$fastcvSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$fastcvSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($fastcvRaw.sourceHeaders).Count
                CompatibilityHeaderCount = @($fastcvRaw.compatibilityHeaders).Count
                ParserMode = [string]$fastcvRaw.parserMode
                SelectedFamilyCount = [int]$fastcvSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$fastcvSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$fastcvSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$fastcvSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$fastcvSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$fastcvSummary.externalDataDependencyCount
                RepositoryWideParityClaimed = [bool]$fastcvSummary.repositoryWideUpstreamParityClaimed
            }
            CannOpsUpstreamMap = [ordered]@{
                Path = "compatibility/cannops-upstream-map.txt"
                SummaryPath = "compatibility/cannops-upstream-summary.json"
                ClassificationPath = "compatibility/cannops-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/cannops-implemented-families.json"
                RawExtractionPath = "compatibility/cannops-upstream-raw.json"
                Sha256 = $cannopsSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/cannops-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$cannopsSummary.declarationCount
                CallableCount = [int]$cannopsSummary.callableCount
                ClassCount = [int]$cannopsSummary.classCount
                EnumCount = [int]$cannopsSummary.enumCount
                MetadataCount = [int]$cannopsSummary.classificationCounts.'non-callable-metadata'
                ImplementedCount = [int]$cannopsSummary.classificationCounts.implemented
                MissingCount = [int]$cannopsSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$cannopsSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$cannopsSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$cannopsSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($cannopsRaw.sourceHeaders).Count
                CompatibilityHeaderCount = @($cannopsRaw.compatibilityHeaders).Count
                ParserMode = [string]$cannopsRaw.parserMode
                ModuleBuildCondition = [string]$cannopsRaw.moduleBuildCondition
                InlineReconciledCount = @($cannopsRaw.inlineDefinitionIdentities).Count
                PrivateInlineExcludedCount = @($cannopsRaw.excludedPrivateInlineDefinitions).Count
                BindingOnlyPlaceholderBlockCount = [int]$cannopsRaw.bindingOnlyPlaceholderBlockCount
                SelectedFamilyCount = [int]$cannopsSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$cannopsSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$cannopsSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$cannopsSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$cannopsSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$cannopsSummary.externalDataDependencyCount
                RepositoryWideParityClaimed = [bool]$cannopsSummary.repositoryWideUpstreamParityClaimed
            }
            SfmUpstreamMap = [ordered]@{
                Path = "compatibility/sfm-upstream-map.txt"
                SummaryPath = "compatibility/sfm-upstream-summary.json"
                ClassificationPath = "compatibility/sfm-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/sfm-implemented-families.json"
                RawExtractionPath = "compatibility/sfm-upstream-raw.json"
                Sha256 = $sfmSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/sfm-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$sfmSummary.declarationCount
                CallableCount = [int]$sfmSummary.callableCount
                ClassCount = [int]$sfmSummary.classCount
                EnumCount = [int]$sfmSummary.enumCount
                MetadataCount = [int]$sfmSummary.classificationCounts.'non-callable-metadata'
                ImplementedCount = [int]$sfmSummary.classificationCounts.implemented
                MissingCount = [int]$sfmSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$sfmSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$sfmSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$sfmSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($sfmRaw.sourceHeaders).Count
                CompatibilityHeaderCount = @($sfmRaw.compatibilityHeaders).Count
                ParserMode = [string]$sfmRaw.parserMode
                ModuleBuildCondition = [string]$sfmRaw.moduleBuildCondition
                CeresBuildCondition = [string]$sfmRaw.ceresBuildCondition
                BaseDeclarationCount = [int]$sfmRaw.baseDeclarationCount
                CeresDeclarationCount = [int]$sfmRaw.ceresDeclarationCount
                CeresCallableCount = [int]$sfmRaw.ceresCallableCount
                StandaloneHeaderCount = @($sfmRaw.standaloneInstalledHeaders).Count
                CeresHeaderGuardProbeCount = @($sfmRaw.ceresHeaderGuardProbes).Count
                AffineNotImplementedBranchCount = [int]$sfmRaw.affineReconstructionNotImplementedBranchCount
                SelectedFamilyCount = [int]$sfmSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$sfmSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$sfmSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$sfmSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$sfmSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$sfmSummary.externalDataDependencyCount
                RepositoryWideParityClaimed = [bool]$sfmSummary.repositoryWideUpstreamParityClaimed
            }
            CudevUpstreamMap = [ordered]@{
                Path = "compatibility/cudev-upstream-map.txt"
                SummaryPath = "compatibility/cudev-upstream-summary.json"
                ClassificationPath = "compatibility/cudev-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/cudev-implemented-families.json"
                RawExtractionPath = "compatibility/cudev-upstream-raw.json"
                SourceInventoryPath = $cudevSummary.sourceReviewedExtensionPath
                SourceInventorySha256 = $cudevSummary.sourceReviewedExtensionSha256
                SourceCallableInventory = $cudevSummary.sourceCallableInventory
                Sha256 = $cudevSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/cudev-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$cudevSummary.declarationCount
                CallableCount = [int]$cudevSummary.callableCount
                ClassCount = [int]$cudevSummary.classCount
                EnumCount = [int]$cudevSummary.enumCount
                MetadataCount = [int]$cudevSummary.classificationCounts.'non-callable-metadata'
                ImplementedCount = [int]$cudevSummary.classificationCounts.implemented
                MissingCount = [int]$cudevSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$cudevSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$cudevSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$cudevSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($cudevRaw.sourceHeaders).Count
                CompatibilityHeaderCount = @($cudevRaw.compatibilityHeaders).Count
                StaticParserNameRepairCount = @($cudevRaw.staticParserNameRepairs).Count
                ParserConfigurationProbeCount = @($cudevRaw.parserConfigurationProbes).Count
                ParserMode = [string]$cudevRaw.parserMode
                ModuleBuildCondition = [string]$cudevRaw.moduleBuildCondition
                SourceInventoryCounts = $cudevSummary.sourceInventoryCounts
                CoverageStatus = [string]$cudevSummary.coverageStatus
                CompleteCallableCoverageClaimed = [bool]$cudevSummary.completeCallableCoverageClaimed
                CudaExecutionVerified = [bool]$cudevSummary.cudaExecutionVerified
                SelectedFamilyCount = [int]$cudevSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$cudevSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$cudevSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$cudevSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$cudevSummary.nativeEvidenceCount
                ManagedEvidenceCount = [int]$cudevSummary.managedEvidenceCount
                ExternalDataDependencyCount = [int]$cudevSummary.externalDataDependencyCount
                NegativeFixtureCount = [int]$cudevSummary.negativeFixtureCount
                RepositoryWideParityClaimed = [bool]$cudevSummary.repositoryWideUpstreamParityClaimed
            }
            MatlabUpstreamMap = [ordered]@{
                Path = "compatibility/matlab-upstream-map.txt"
                SummaryPath = "compatibility/matlab-upstream-summary.json"
                ClassificationPath = "compatibility/matlab-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/matlab-implemented-families.json"
                RawExtractionPath = "compatibility/matlab-upstream-raw.json"
                SourceInventoryPath = $matlabSummary.sourceReviewedExtensionPath
                SourceInventorySha256 = $matlabSummary.sourceReviewedExtensionSha256
                SourceCallableInventory = $matlabSummary.sourceCallableInventory
                Sha256 = $matlabSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/matlab-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$matlabSummary.declarationCount
                CallableCount = [int]$matlabSummary.callableCount
                ClassCount = [int]$matlabSummary.classCount
                EnumCount = [int]$matlabSummary.enumCount
                MetadataCount = [int]$matlabSummary.classificationCounts.'non-callable-metadata'
                ImplementedCount = [int]$matlabSummary.classificationCounts.implemented
                MissingCount = [int]$matlabSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$matlabSummary.classificationCounts.'intentionally-omitted'
                SourceHeaderCount = @($matlabRaw.sourceHeaders).Count
                CompatibilityHeaderCount = @($matlabRaw.compatibilityHeaders).Count
                ParserNameRepairCount = @($matlabRaw.parserNameRepairs).Count
                InlineReconciliationCount = @($matlabRaw.reconciledInlineDefinitions).Count
                ParserConfigurationProbeCount = @($matlabRaw.parserConfigurationProbes).Count
                ParserMode = [string]$matlabRaw.parserMode
                ModuleBuildCondition = [string]$matlabRaw.moduleBuildCondition
                SourceInventoryCounts = $matlabSummary.sourceInventoryCounts
                CoverageStatus = [string]$matlabSummary.coverageStatus
                CompleteCallableCoverageClaimed = [bool]$matlabSummary.completeCallableCoverageClaimed
                MatlabExecutionVerified = [bool]$matlabSummary.matlabExecutionVerified
                GeneratedBindingSurfaceIncluded = [bool]$matlabSummary.generatedBindingSurfaceIncluded
                NoOpAssignmentDefinitionCount = [int]$matlabRaw.upstreamPlaceholderBoundaries.noOpAssignmentDefinitionCount
                SelectedDeclarationCount = [int]$matlabSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$matlabSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$matlabSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$matlabSummary.nativeEvidenceCount
                ManagedEvidenceCount = [int]$matlabSummary.managedEvidenceCount
                ExternalDataDependencyCount = [int]$matlabSummary.externalDataDependencyCount
                NegativeFixtureCount = [int]$matlabSummary.negativeFixtureCount
                RepositoryWideParityClaimed = [bool]$matlabSummary.repositoryWideUpstreamParityClaimed
            }
            DnnObjDetectUpstreamMap = [ordered]@{
                Path = "compatibility/dnn_objdetect-upstream-map.txt"
                SummaryPath = "compatibility/dnn_objdetect-upstream-summary.json"
                ClassificationPath = "compatibility/dnn_objdetect-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/dnn_objdetect-implemented-families.json"
                RawExtractionPath = "compatibility/dnn_objdetect-upstream-raw.json"
                Sha256 = $dnnObjDetectSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/dnn_objdetect-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$dnnObjDetectSummary.declarationCount
                CallableCount = [int]$dnnObjDetectSummary.callableCount
                ImplementedCount = [int]$dnnObjDetectSummary.classificationCounts.implemented
                MissingCount = [int]$dnnObjDetectSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$dnnObjDetectSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$dnnObjDetectSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$dnnObjDetectSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($dnnObjDetectRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$dnnObjDetectSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$dnnObjDetectSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$dnnObjDetectSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$dnnObjDetectSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$dnnObjDetectSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$dnnObjDetectSummary.externalDataDependencyCount
                RepositoryWideParityClaimed = [bool]$dnnObjDetectSummary.repositoryWideUpstreamParityClaimed
            }
            CcalibUpstreamMap = [ordered]@{
                Path = "compatibility/ccalib-upstream-map.txt"
                SummaryPath = "compatibility/ccalib-upstream-summary.json"
                ClassificationPath = "compatibility/ccalib-upstream-classifications.json"
                FamilyInventoryPath = "compatibility/ccalib-implemented-families.json"
                RawExtractionPath = "compatibility/ccalib-upstream-raw.json"
                Sha256 = $ccalibSummary.mappingSha256
                RawSha256 = (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/ccalib-upstream-raw.json") -Algorithm SHA256).Hash.ToLowerInvariant()
                DeclarationCount = [int]$ccalibSummary.declarationCount
                CallableCount = [int]$ccalibSummary.callableCount
                ImplementedCount = [int]$ccalibSummary.classificationCounts.implemented
                MissingCount = [int]$ccalibSummary.classificationCounts.missing
                IntentionallyOmittedCount = [int]$ccalibSummary.classificationCounts.'intentionally-omitted'
                UnsupportedCount = [int]$ccalibSummary.classificationCounts.unsupported
                UpstreamConditionalCount = [int]$ccalibSummary.classificationCounts.'upstream-conditional'
                SourceHeaderCount = @($ccalibRaw.sourceHeaders).Count
                SelectedFamilyCount = [int]$ccalibSummary.selectedFamilyCount
                SelectedDeclarationCount = [int]$ccalibSummary.selectedDeclarationCount
                ManagedPublicTypeAdditionCount = [int]$ccalibSummary.managedPublicTypeAdditionCount
                ManagedPublicMemberAdditionCount = [int]$ccalibSummary.managedPublicMemberAdditionCount
                NativeEntrypointAdditionCount = [int]$ccalibSummary.nativeEvidenceCount
                ExternalDataDependencyCount = [int]$ccalibSummary.externalDataDependencyCount
                RepositoryWideParityClaimed = [bool]$ccalibSummary.repositoryWideUpstreamParityClaimed
            }
            GapInventoryPath = "compatibility/api-gap-inventory.json"
            GapInventoryStatus = $gapInventory.status
            UpstreamParityMeasured = [bool]$gapInventory.measurements.upstreamCppParityMeasured
            NativeToManagedParityMeasured = [bool]$gapInventory.measurements.nativeToManagedParityMeasured
            ImplementedSpanFamilyPath = "compatibility/imgproc-point-set-span-family.json"
            ImplementedSpanFamilyStatus = $spanFamily.status
        }
        EvidenceReferences = $evidence
        LocalValidation = [ordered]@{
            Status = "locally-validated"
            InvariantGuardCount = [regex]::Matches([IO.File]::ReadAllText((Join-Path $repo 'scripts/Test-ProjectInvariants.ps1')), '(?m)^\s+Name = "[^"]+"\s*$').Count
            RequiredChecks = @("actionlint-1.7.12", "api-abi-baseline", "docfx-2.78.5", "git-diff-check", "repository-powershell-ast", "workflow-bash-syntax", "workflow-powershell-syntax")
            SdkPolicy = ".NET 10 (any installed feature band)"
            PublicationAllowed = $false
        }
        Signing = [ordered]@{
            Status = "repository-signing-pending"
            Strategy = "nuget.org-repository-signing"
            NormalizedInputRequired = $true
            AuthorCertificateRequired = $false
            PrivateKeyRequired = $false
            PrivateKeyMaterialPresent = $false
            ServiceIndex = "https://api.nuget.org/v3/index.json"
            ExpectedSignatureType = "Repository"
            ExpectedOwner = "GuojinYan"
            VerificationScript = "scripts/Test-NuGetRepositorySignedPackage.ps1"
            Verification = "post-publication-required"
        }
        Sbom = [ordered]@{
            Status = "not-ready"
            Format = "SPDX-2.3"
            Generator = "scripts/New-ReleasePackageSbom.ps1"
            Guard = "scripts/Test-ReleasePackageSbom.ps1"
            Deterministic = $true
            FinalCandidateDocumentGenerated = $false
            Verification = "generator-verified-final-candidate-not-generated"
        }
        Approval = [ordered]@{
            Status = "not-approved"
            Reviewer = "automated-local-preflight"
            Approver = "unassigned"
            EvidenceKind = "local-source-and-offline-fixture"
            RemoteMutationAllowed = $false
        }
        PublicFeed = [ordered]@{
            Mode = "read-only"
            ServiceIndex = "https://api.nuget.org/v3/index.json"
            GitHubPackagesServiceIndex = "https://nuget.pkg.github.com/guojin-yan/index.json"
            GitHubPackagesRepository = "guojin-yan/OpenCV-CSharp-API"
            RequiredPublicVisibility = "public"
            RequiredFeedCount = 2
            CandidatePackage = "https://api.nuget.org/v3-flatcontainer/jyppx.opencv.csharp.api/5.1.0/jyppx.opencv.csharp.api.5.1.0.nupkg"
            Methods = @("GET", "HEAD")
            Mutable = $false
            CandidateStatus = "not-published"
            UploadAttempted = $false
        }
        Rollback = [ordered]@{
            Status = "not-published"
            PriorKnownGood = ""
            PackageRemovalRequired = $false
        }
        ReleaseApproval = [ordered]@{
            Status = "not-approved"
            ReleaseReady = $false
            PublicationDecision = "do-not-publish"
        }
        ExternalBlockers = @(Get-OrdinalSortedObjects -Values $blockers -Property "Id")
        PrivateKeyMaterialPresent = $false
        SecretMaterialPresent = $false
        Deterministic = $true
    }
}

$record = Get-Record
$json = Normalize-Text ($record | ConvertTo-Json -Depth 30)
if ($Check) {
    if (-not (Test-Path -LiteralPath $OutputPath -PathType Leaf)) {
        throw "Final release closeout record is missing: $OutputPath"
    }
    $current = Normalize-Text ([IO.File]::ReadAllText($OutputPath))
    if ($current -cne $json) {
        throw "Final release closeout record is out of date: $OutputPath"
    }
}
else {
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($OutputPath)) | Out-Null
    [IO.File]::WriteAllText($OutputPath, $json, [Text.UTF8Encoding]::new($false))
}

Write-Host "RELEASE_CANDIDATE_CLOSEOUT_RECORD_OK candidate=$($record.CandidateId) files=$($record.SourceSet.FileCount) source_sha256=$($record.SourceSet.Sha256) mode=$(if($Check){'check'}else{'write'})"
