param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
. (Join-Path $repo 'scripts/DnnClassification51Closeout.Common.ps1')
. (Join-Path $repo 'scripts/DnnSegmentation51Closeout.Common.ps1')
. (Join-Path $repo 'scripts/DnnDetection51Closeout.Common.ps1')
$recordRelativePath = "packaging/release/local-release-candidate-closeout.json"
$recordPath = Join-Path $repo ($recordRelativePath -replace '/', [IO.Path]::DirectorySeparatorChar)
$violations = [System.Collections.Generic.List[object]]::new()
$textExtensions = @(
    ".base64", ".c", ".cc", ".cpp", ".cs", ".cmake", ".csproj", ".h", ".hpp", ".json", ".md", ".props", ".ps1", ".py", ".slnx", ".targets", ".txt", ".yml", ".yaml", ".xml"
)
$textFileNames = @("CMakeLists.txt", ".gitignore", "global.json")

function Add-Violation {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$List,
        [Parameter(Mandatory)][string]$Issue,
        [string]$Text = ""
    )

    $List.Add([pscustomobject]@{ Path = $recordRelativePath; Issue = $Issue; Text = $Text.Trim() })
}

function Assert-True {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$List,
        [Parameter(Mandatory)][bool]$Condition,
        [Parameter(Mandatory)][string]$Issue,
        [string]$Text = ""
    )

    if (-not $Condition) { Add-Violation -List $List -Issue $Issue -Text $Text }
}

function Normalize-Text {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    return (($Text -replace "`r`n", "`n") -replace "`r", "`n").TrimEnd() + "`n"
}

function Get-LogicalFileEvidence {
    param([Parameter(Mandatory)][string]$Path)

    $extension = [IO.Path]::GetExtension($Path).ToLowerInvariant()
    $name = [IO.Path]::GetFileName($Path)
    if ($extension -in $textExtensions -or $name -in $textFileNames) {
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes((Normalize-Text ([IO.File]::ReadAllText($Path))))
    }
    else {
        $bytes = [IO.File]::ReadAllBytes($Path)
    }

    return [pscustomobject]@{
        Sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        Length = $bytes.Length
    }
}

function Get-OrdinalSorted {
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Values)
    $copy = [string[]]$Values.Clone()
    [Array]::Sort($copy, [StringComparer]::Ordinal)
    return $copy
}

function Get-ExpectedEvidencePaths {
    $paths = @(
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
        "compatibility/stitching-implemented-families.json",
        "compatibility/stitching-upstream-classifications.json",
        "compatibility/stitching-upstream-map.txt",
        "compatibility/stitching-upstream-raw.json",
        "compatibility/stitching-upstream-summary.json",
        "compatibility/tracking-implemented-families.json",
        "compatibility/tracking-upstream-classifications.json",
        "compatibility/tracking-upstream-map.txt",
        "compatibility/tracking-upstream-raw.json",
        "compatibility/tracking-upstream-summary.json",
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
        "docs/articles/superres-upstream-parity-guide.md",
        "docs/articles/signal-upstream-parity-guide.md",
        "docs/articles/dpm-upstream-parity-guide.md",
        "docs/articles/hdf-upstream-parity-guide.md",
        "docs/articles/text-upstream-parity-guide.md",
        "docs/articles/dnn-superres-upstream-parity-guide.md",
        "docs/articles/wechat-qrcode-upstream-parity-guide.md",
        "docs/articles/cnn-3dobj-upstream-parity-guide.md",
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
        "docs/articles/objdetect-structured-parity-guide.md",
        "docs/articles/photo-ccm-guide.md",
        "docs/articles/photo-hdr-workflow-guide.md",
        "docs/articles/photo-intelligent-scissors-guide.md",
        "docs/articles/photo-tvl1-chromatic-aberration-guide.md",
        "docs/articles/point-set-marshalling-guide.md",
        "docs/articles/release-candidate-closeout.md",
        "docs/articles/sample-model-assets-guide.md",
        "docs/articles/stitching-structured-parity-guide.md",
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
        "docs/articles/tracking-guide.md",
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
        "scripts/Generate-VizUpstreamMap.ps1",
        "scripts/Generate-FeaturesUpstreamMap.ps1",
        "scripts/Generate-HighGuiUpstreamMap.ps1",
        "scripts/Generate-ImgCodecsUpstreamMap.ps1",
        "scripts/Generate-ImgProcUpstreamMap.ps1",
        "scripts/Generate-ManagedPublicApiBaseline.ps1",
        "scripts/Generate-MlUpstreamMap.ps1",
        "scripts/Generate-NativeAbiManifest.ps1",
        "scripts/Generate-NativeManagedBindingMap.ps1",
        "scripts/Test-NoUnpublishedCompatibilitySurface.ps1",
        "scripts/Generate-ObjDetectUpstreamMap.ps1",
        "scripts/Generate-PhotoUpstreamMap.ps1",
        "scripts/Generate-StitchingUpstreamMap.ps1",
        "scripts/Generate-TrackingUpstreamMap.ps1",
        "scripts/Generate-VideoUpstreamMap.ps1",
        "packaging/runtime/JYPPX.OpenCV.runtime/buildTransitive/JYPPX.OpenCV.runtime.targets",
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
        "scripts/Test-VizUpstreamMap.ps1",
        "scripts/Test-FeaturesUpstreamMap.ps1",
        "scripts/Test-HighGuiUpstreamMap.ps1",
        "scripts/Test-ImgCodecsUpstreamMap.ps1",
        "scripts/Test-ImgProcUpstreamMap.ps1",
        "scripts/Test-LifecycleRefreshRuntimeMatrix.ps1",
        "scripts/Test-GitHubPackArtifactMatrixSurface.ps1",
        "scripts/Test-ManagedPackageIsolatedArtifactSurface.ps1",
        "scripts/Test-ManagedPackageStandaloneLocalConsumerCompile.ps1",
        "scripts/Test-MlUpstreamMap.ps1",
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
        "scripts/Test-StitchingUpstreamMap.ps1",
        "scripts/Test-TrackingUpstreamMap.ps1",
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
        "src/OpenCvSharp/Internal/Interop/NativeEstimatorHandle.cs",
        "src/OpenCvSharp/Internal/Interop/NativeFeaturesMatcherHandle.cs",
        "src/OpenCvSharp/Internal/Interop/NativeHighGuiCallbackRegistrationHandle.cs",
        "src/OpenCvSharp/Internal/CodecBufferLease.cs",
        "scripts/Test-CodecBufferLeasePrototype.ps1",
        "src/OpenCvSharp/Properties/InternalsVisibleTo.cs",
        "src/OpenCvSharp/Internal/Interop/NativeMethods.HighGui.DllImport.cs",
        "src/OpenCvSharp/Internal/Interop/NativeMethods.HighGui.LibraryImport.cs",
        "src/OpenCvSharp/Internal/Interop/NativeImageFeaturesHandle.cs",
        "src/OpenCvSharp/Internal/Interop/NativeMatchesInfoHandle.cs",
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
        "tools/ImgCodecsUpstreamMap/ImgCodecsUpstreamMap.csproj",
        "tools/ImgCodecsUpstreamMap/Program.cs",
        "tools/ImgCodecsUpstreamMap/extract_imgcodecs.py",
        "tools/ImgProcUpstreamMap/ImgProcUpstreamMap.csproj",
        "tools/ImgProcUpstreamMap/Program.cs",
        "tools/ImgProcUpstreamMap/extract_imgproc.py",
        "tools/MlUpstreamMap/MlUpstreamMap.csproj",
        "tools/MlUpstreamMap/Program.cs",
        "tools/MlUpstreamMap/extract_ml.py",
        "tools/NativeManagedBindingMap/NativeManagedBindingMap.csproj",
        "tools/NativeManagedBindingMap/Program.cs",
        "tools/ObjDetectUpstreamMap/ObjDetectUpstreamMap.csproj",
        "tools/ObjDetectUpstreamMap/Program.cs",
        "tools/ObjDetectUpstreamMap/extract_objdetect.py",
        "tools/PhotoUpstreamMap/PhotoUpstreamMap.csproj",
        "tools/PhotoUpstreamMap/Program.cs",
        "tools/PhotoUpstreamMap/extract_photo.py",
        "tools/StitchingUpstreamMap/Program.cs",
        "tools/StitchingUpstreamMap/StitchingUpstreamMap.csproj",
        "tools/StitchingUpstreamMap/extract_stitching.py",
        "tools/TrackingUpstreamMap/Program.cs",
        "tools/TrackingUpstreamMap/TrackingUpstreamMap.csproj",
        "tools/TrackingUpstreamMap/extract_tracking.py",
        "tools/NuGetRepositorySignatureVerifier/NuGetRepositorySignatureVerifier.csproj",
        "tools/NuGetRepositorySignatureVerifier/Program.cs",
        "tools/VideoUpstreamMap/Program.cs",
        "tools/VideoUpstreamMap/VideoUpstreamMap.csproj",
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
    $nativeLibFuzzerEvidencePath = Join-Path $repo 'packaging/codec/codec-native-libfuzzer-5.1.0-evidence.json'
    $nativeLibFuzzerArchivePath = Join-Path $repo 'packaging/codec/codec-native-libfuzzer-5.1.0/evidence.zip'
    if ((Test-Path -LiteralPath $nativeLibFuzzerEvidencePath -PathType Leaf) -or
        (Test-Path -LiteralPath $nativeLibFuzzerArchivePath -PathType Leaf)) {
        $paths += @(
            'packaging/codec/codec-native-libfuzzer-5.1.0-evidence.json',
            'packaging/codec/codec-native-libfuzzer-5.1.0/evidence.zip'
        )
    }
    return @(Get-OrdinalSorted -Values $paths)
}

function Test-Record {
    param(
        [Parameter(Mandatory)][object]$Record,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$List,
        [Parameter(Mandatory)][string]$ExpectedSourceHash
    )

    $required = @("SchemaVersion","RecordKind","CandidateId","SourceIdentity","OpenCvRevision","RevisionValidation","SourceSet","PackageMatrix","LifecycleRefreshMatrix","SupportContract","ApiAbiBaseline","EvidenceReferences","LocalValidation","Signing","Sbom","Approval","PublicFeed","Rollback","ReleaseApproval","ExternalBlockers","PrivateKeyMaterialPresent","SecretMaterialPresent","Deterministic")
    foreach ($field in $required) {
        Assert-True -List $List -Condition ($null -ne $Record.PSObject.Properties[$field]) -Issue "Final closeout record is missing required field" -Text $field
    }
    if ($null -eq $Record.PSObject.Properties['RevisionValidation']) { return }
    if ($null -eq $Record.SourceSet -or $null -eq $Record.LifecycleRefreshMatrix -or $null -eq $Record.SupportContract -or $null -eq $Record.ApiAbiBaseline -or $null -eq $Record.LocalValidation) { return }

    Assert-True -List $List -Condition ($Record.SchemaVersion -eq 2 -and $Record.RecordKind -eq "local-release-candidate-closeout" -and $Record.OpenCvRevision -eq "5.1.0") -Issue "Final closeout record identity drifted"
    $expectedCandidateId = "local-closeout/sha256/$(([string]$Record.SourceSet.Sha256).Substring(0, 16))"
    $expectedSourceIdentity = "sha256:$([string]$Record.SourceSet.Sha256)"
    Assert-True -List $List -Condition ($Record.CandidateId -eq $expectedCandidateId -and $Record.SourceIdentity -eq $expectedSourceIdentity) -Issue "Final closeout candidate identity is malformed or is not derived from the source-set digest"
    Assert-True -List $List -Condition ([int]$Record.SourceSet.FileCount -gt 0 -and $Record.SourceSet.Sha256 -match "^[0-9a-f]{64}$" -and $Record.SourceSet.HashPolicy -like "UTF-8 text normalized*") -Issue "Final closeout source-set digest is missing or malformed"
    Assert-True -List $List -Condition ($Record.SourceSet.Sha256 -eq $ExpectedSourceHash) -Issue "Final closeout source-set digest drifted" -Text "expected=$ExpectedSourceHash actual=$($Record.SourceSet.Sha256)"

    Assert-True -List $List -Condition ([int]$Record.PackageMatrix.RidCount -gt 0 -and [int]$Record.PackageMatrix.ProfileCount -eq 2 -and [int]$Record.PackageMatrix.EntryCount -eq 34 -and $Record.PackageMatrix.Sha256 -match "^[0-9a-f]{64}$") -Issue "Final closeout package matrix evidence drifted"
    $lifecycleRefreshMatrixPath = Join-Path $repo 'packaging/runtime/runtime-lifecycle-refresh-matrix.json'
    $lifecycleRefreshMatrixSha256 = (Get-FileHash -LiteralPath $lifecycleRefreshMatrixPath -Algorithm SHA256).Hash.ToLowerInvariant()
    Assert-True -List $List -Condition (
        $Record.LifecycleRefreshMatrix.Path -eq 'packaging/runtime/runtime-lifecycle-refresh-matrix.json' -and
        $Record.LifecycleRefreshMatrix.Sha256 -eq $lifecycleRefreshMatrixSha256 -and
        $Record.LifecycleRefreshMatrix.Status -eq 'candidate-only' -and
        [int]$Record.LifecycleRefreshMatrix.RidCount -eq 2 -and
        [int]$Record.LifecycleRefreshMatrix.ProfileCount -eq 2 -and
        [int]$Record.LifecycleRefreshMatrix.TargetCount -eq 4 -and
        -not [bool]$Record.LifecycleRefreshMatrix.PublicationAllowed
    ) -Issue 'Final closeout lifecycle refresh matrix evidence drifted'
    Assert-True -List $List -Condition ($Record.SupportContract.MatrixEntryCount -eq 34 -and $Record.SupportContract.RealSupportCount -eq 25 -and $Record.SupportContract.CompatibilityOnlyCount -eq 4 -and $Record.SupportContract.PendingSupportCount -eq 4 -and $Record.SupportContract.ExcludedSupportCount -eq 1 -and $Record.SupportContract.OutsideMatrixCount -eq 1 -and $Record.SupportContract.LifecycleRefreshCandidateCount -eq 2 -and $Record.SupportContract.WinX86FullStatus -eq "real-supported" -and $Record.SupportContract.WinX86MiniStatus -eq "excluded" -and -not [bool]$Record.SupportContract.PackageSurfaceDefinesSupport) -Issue "Final closeout support partition or policy drifted"
    $lifecycleCandidates = @($Record.SupportContract.LifecycleRefreshCandidates)
    $expectedLifecycleCandidateDigests = @{
        'alpine.3.23-x64' = 'alpine:3.23@sha256:fd791d74b68913cbb027c6546007b3f0d3bc45125f797758156952bc2d6daf40'
        'fedora.44-x64' = 'fedora:44@sha256:43b29f65a41eb9c35e1cd5323e3bdf3b655c2357a9f4f1ff2f9c2798e5045d80'
    }
    foreach ($rid in @('alpine.3.23-x64', 'fedora.44-x64')) {
        $candidate = @($lifecycleCandidates | Where-Object { [string]$_.rid -ceq $rid })
        Assert-True -List $List -Condition ($candidate.Count -eq 1 -and [string]$candidate[0].status -ceq 'lifecycle-refresh-pending' -and [string]$candidate[0].containerImage -ceq $expectedLifecycleCandidateDigests[$rid]) -Issue 'Final closeout lifecycle refresh candidate drifted' -Text $rid
    }
    $hostedEvidence = $Record.SupportContract.HostedPromotionEvidence
    Assert-True -List $List -Condition ($null -ne $hostedEvidence -and $hostedEvidence.target -eq 'win-x86/full' -and $hostedEvidence.status -eq 'verified-hosted-evidence' -and $hostedEvidence.sourceCommit -eq '7f53e03e7d6ad5839711ba5ea32a0fcc02d8d5b8' -and [long]$hostedEvidence.runtimeInputRunId -eq 31162854992 -and [long]$hostedEvidence.packRunId -eq 31171822232 -and [long]$hostedEvidence.consumerRunId -eq 31171822232) -Issue 'Final closeout Windows x86 hosted promotion evidence drifted'
    Assert-True -List $List -Condition ($hostedEvidence.hostedCloseoutSha256 -eq '61f3ce0263fa41126c7ac857cde56ce6096147f0a1f9a3f3fa499fab1478bd81' -and $hostedEvidence.artifactDigestAuditSha256 -eq 'c0bf6886787fbbc105390ec8861acd6d608b60e9b86c63aef2c7456d436d9ded' -and $hostedEvidence.hostedPackageManifestSha256 -eq 'eedb212724a7f176bc913cc92b09ca086a4d7129f069a964c3195a3b8557c353' -and $hostedEvidence.hostedChangeControlSha256 -eq '69b1444692d389bb3452575a494035faddf5eb4c2f111bf3b60a686986841332') -Issue 'Final closeout Windows x86 hosted audit hashes drifted'

    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.Managed.Sha256 -eq "2c0ea94e9a836fcc640106a288c6f9e45b9a7b9e92bb7603b4af70b02c4c043b" -and $Record.ApiAbiBaseline.Managed.TypeCount -eq 671 -and $Record.ApiAbiBaseline.Managed.MemberCount -eq 7136 -and $Record.ApiAbiBaseline.Managed.NamespaceCount -eq 41 -and $Record.ApiAbiBaseline.Managed.TargetFramework -eq "net8.0") -Issue "Final closeout managed API baseline evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.NativeFull.Sha256 -eq "991e8b88349bc012805a2506c89681a572cc650f0ea90fb9d3f0d37de7e5ccb9" -and $Record.ApiAbiBaseline.NativeFull.FunctionCount -eq 2669 -and $Record.ApiAbiBaseline.NativeMini.Sha256 -eq "aac22280e4b88aa45bbc3710ecf0633ba0658e0ba40a0c80a031bb1cf287a9ec" -and $Record.ApiAbiBaseline.NativeMini.FunctionCount -eq 527) -Issue "Final closeout native ABI baseline evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.NativeManagedBindingMap.Sha256 -eq "18f1b48a44860e06a1179db7020bd3dc93dd4b60c18cc3f1415b05a824d22733" -and $Record.ApiAbiBaseline.NativeManagedBindingMap.NativeFunctionCount -eq 2669 -and $Record.ApiAbiBaseline.NativeManagedBindingMap.ManagedBoundCount -eq 2669 -and $Record.ApiAbiBaseline.NativeManagedBindingMap.UnboundCount -eq 0 -and $Record.ApiAbiBaseline.NativeManagedBindingMap.ManagedOnlyCount -eq 0) -Issue "Final closeout native-to-managed binding evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.ImgProcUpstreamMap.Sha256 -eq "5b4bf38bfb2dd40868d8631b8d527bed1290c51f6a9f94bebc316f2526868b6a" -and $Record.ApiAbiBaseline.ImgProcUpstreamMap.DeclarationCount -eq 203 -and $Record.ApiAbiBaseline.ImgProcUpstreamMap.CallableCount -eq 167 -and $Record.ApiAbiBaseline.ImgProcUpstreamMap.ImplementedCount -eq 161 -and $Record.ApiAbiBaseline.ImgProcUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.ImgProcUpstreamMap.IntentionallyOmittedCount -eq 6 -and $Record.ApiAbiBaseline.ImgProcUpstreamMap.SelectedFamilyCount -eq 8 -and $Record.ApiAbiBaseline.ImgProcUpstreamMap.SelectedDeclarationCount -eq 90 -and $Record.ApiAbiBaseline.ImgProcUpstreamMap.ManagedPublicMemberAdditionCount -eq 174 -and -not [bool]$Record.ApiAbiBaseline.ImgProcUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout ImgProc upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.ImgCodecsUpstreamMap.Sha256 -eq "fedb1e9cc6713238cec6043af94b55d346ecdcf568b12c1da1b88ab49ae761f5" -and $Record.ApiAbiBaseline.ImgCodecsUpstreamMap.DeclarationCount -eq 39 -and $Record.ApiAbiBaseline.ImgCodecsUpstreamMap.CallableCount -eq 22 -and $Record.ApiAbiBaseline.ImgCodecsUpstreamMap.ImplementedCount -eq 22 -and $Record.ApiAbiBaseline.ImgCodecsUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.ImgCodecsUpstreamMap.IntentionallyOmittedCount -eq 0 -and $Record.ApiAbiBaseline.ImgCodecsUpstreamMap.SelectedFamilyCount -eq 5 -and $Record.ApiAbiBaseline.ImgCodecsUpstreamMap.SelectedDeclarationCount -eq 40 -and $Record.ApiAbiBaseline.ImgCodecsUpstreamMap.ManagedPublicTypeAdditionCount -eq 16 -and $Record.ApiAbiBaseline.ImgCodecsUpstreamMap.ManagedPublicMemberAdditionCount -eq 168 -and -not [bool]$Record.ApiAbiBaseline.ImgCodecsUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout ImgCodecs upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.VideoIOUpstreamMap.Sha256 -eq "b7605406830526c0b1afc4afc674aaa4a0cf307f1cb3652a489f8545a5cb8de8" -and $Record.ApiAbiBaseline.VideoIOUpstreamMap.RegistrySurfaceSha256 -eq "b629bec86d9bd6dbf428a4b524fd473c01454e6a9ece39aaadf672b4f93373f8" -and $Record.ApiAbiBaseline.VideoIOUpstreamMap.DeclarationCount -eq 71 -and $Record.ApiAbiBaseline.VideoIOUpstreamMap.CallableCount -eq 40 -and $Record.ApiAbiBaseline.VideoIOUpstreamMap.ImplementedCount -eq 40 -and $Record.ApiAbiBaseline.VideoIOUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.VideoIOUpstreamMap.IntentionallyOmittedCount -eq 0 -and $Record.ApiAbiBaseline.VideoIOUpstreamMap.RegistryOperationCount -eq 12 -and -not [bool]$Record.ApiAbiBaseline.VideoIOUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout VideoIO upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.Calib3DUpstreamMap.Sha256 -eq "d171ffc695c3eae70ffe415a3ef75c83cee21cdfe0add3d990b8304f17cb5ed5" -and $Record.ApiAbiBaseline.Calib3DUpstreamMap.DeclarationCount -eq 194 -and $Record.ApiAbiBaseline.Calib3DUpstreamMap.CallableCount -eq 167 -and $Record.ApiAbiBaseline.Calib3DUpstreamMap.ImplementedCount -eq 167 -and $Record.ApiAbiBaseline.Calib3DUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.Calib3DUpstreamMap.IntentionallyOmittedCount -eq 0 -and $Record.ApiAbiBaseline.Calib3DUpstreamMap.SourceHeaderCount -eq 4 -and $Record.ApiAbiBaseline.Calib3DUpstreamMap.SelectedFamilyCount -eq 11 -and $Record.ApiAbiBaseline.Calib3DUpstreamMap.SelectedDeclarationCount -eq 194 -and $Record.ApiAbiBaseline.Calib3DUpstreamMap.ManagedPublicTypeAdditionCount -eq 12 -and $Record.ApiAbiBaseline.Calib3DUpstreamMap.ManagedPublicMemberAdditionCount -eq 120 -and -not [bool]$Record.ApiAbiBaseline.Calib3DUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout Calib3D upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.CoreUpstreamMap.Sha256 -eq "cfaaed815e4c7f0173739f17fdb8b13fc5f995cee7c26542b52640a9fefcb1f1" -and $Record.ApiAbiBaseline.CoreUpstreamMap.DeclarationCount -eq 258 -and $Record.ApiAbiBaseline.CoreUpstreamMap.CallableCount -eq 215 -and $Record.ApiAbiBaseline.CoreUpstreamMap.ImplementedCount -eq 176 -and $Record.ApiAbiBaseline.CoreUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.CoreUpstreamMap.IntentionallyOmittedCount -eq 29 -and $Record.ApiAbiBaseline.CoreUpstreamMap.UnsupportedCount -eq 5 -and $Record.ApiAbiBaseline.CoreUpstreamMap.UpstreamConditionalCount -eq 5 -and $Record.ApiAbiBaseline.CoreUpstreamMap.SourceHeaderCount -eq 11 -and $Record.ApiAbiBaseline.CoreUpstreamMap.SelectedFamilyCount -eq 4 -and $Record.ApiAbiBaseline.CoreUpstreamMap.SelectedDeclarationCount -eq 108 -and $Record.ApiAbiBaseline.CoreUpstreamMap.ManagedPublicTypeAdditionCount -eq 11 -and $Record.ApiAbiBaseline.CoreUpstreamMap.ManagedPublicMemberAdditionCount -eq 226 -and -not [bool]$Record.ApiAbiBaseline.CoreUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout Core upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.DnnUpstreamMap.Sha256 -eq "2c7674703c8a5104839e0bc80e610e2a7939e6b8842b0df742ad226de05a0d19" -and $Record.ApiAbiBaseline.DnnUpstreamMap.DeclarationCount -eq 182 -and $Record.ApiAbiBaseline.DnnUpstreamMap.CallableCount -eq 159 -and $Record.ApiAbiBaseline.DnnUpstreamMap.ImplementedCount -eq 74 -and $Record.ApiAbiBaseline.DnnUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.DnnUpstreamMap.IntentionallyOmittedCount -eq 77 -and $Record.ApiAbiBaseline.DnnUpstreamMap.UnsupportedCount -eq 2 -and $Record.ApiAbiBaseline.DnnUpstreamMap.UpstreamConditionalCount -eq 6 -and $Record.ApiAbiBaseline.DnnUpstreamMap.SourceHeaderCount -eq 3 -and $Record.ApiAbiBaseline.DnnUpstreamMap.SelectedFamilyCount -eq 5 -and $Record.ApiAbiBaseline.DnnUpstreamMap.SelectedDeclarationCount -eq 85 -and $Record.ApiAbiBaseline.DnnUpstreamMap.ManagedPublicTypeAdditionCount -eq 12 -and $Record.ApiAbiBaseline.DnnUpstreamMap.ManagedPublicMemberAdditionCount -eq 106 -and -not [bool]$Record.ApiAbiBaseline.DnnUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout DNN upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.DnnSuperresUpstreamMap.Sha256 -eq "5d8b06d467c592322f1c63513600b0fe0e53904c3978573cf95b55dc90667f9f" -and $Record.ApiAbiBaseline.DnnSuperresUpstreamMap.DeclarationCount -eq 10 -and $Record.ApiAbiBaseline.DnnSuperresUpstreamMap.CallableCount -eq 9 -and $Record.ApiAbiBaseline.DnnSuperresUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.DnnSuperresUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.DnnSuperresUpstreamMap.IntentionallyOmittedCount -eq 9 -and $Record.ApiAbiBaseline.DnnSuperresUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.DnnSuperresUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.DnnSuperresUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.DnnSuperresUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.DnnSuperresUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.DnnSuperresUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.DnnSuperresUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.DnnSuperresUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and -not [bool]$Record.ApiAbiBaseline.DnnSuperresUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout DNN Super Resolution upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.WechatQRCodeUpstreamMap.Sha256 -eq "64a6a4fca4b75318a4cdf72784548c302872728033045be09068fd2f5957920c" -and $Record.ApiAbiBaseline.WechatQRCodeUpstreamMap.DeclarationCount -eq 5 -and $Record.ApiAbiBaseline.WechatQRCodeUpstreamMap.CallableCount -eq 4 -and $Record.ApiAbiBaseline.WechatQRCodeUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.WechatQRCodeUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.WechatQRCodeUpstreamMap.IntentionallyOmittedCount -eq 4 -and $Record.ApiAbiBaseline.WechatQRCodeUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.WechatQRCodeUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.WechatQRCodeUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.WechatQRCodeUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.WechatQRCodeUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.WechatQRCodeUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.WechatQRCodeUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.WechatQRCodeUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and -not [bool]$Record.ApiAbiBaseline.WechatQRCodeUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout WeChat QRCode upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.Cnn3DObjUpstreamMap.Sha256 -eq "7f764a01806a9e8c730a2f0966e5b8156aeaa77d525191d87f1da04d1b7f170e" -and $Record.ApiAbiBaseline.Cnn3DObjUpstreamMap.DeclarationCount -eq 7 -and $Record.ApiAbiBaseline.Cnn3DObjUpstreamMap.CallableCount -eq 5 -and $Record.ApiAbiBaseline.Cnn3DObjUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.Cnn3DObjUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.Cnn3DObjUpstreamMap.IntentionallyOmittedCount -eq 5 -and $Record.ApiAbiBaseline.Cnn3DObjUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.Cnn3DObjUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.Cnn3DObjUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.Cnn3DObjUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.Cnn3DObjUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.Cnn3DObjUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.Cnn3DObjUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.Cnn3DObjUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and -not [bool]$Record.ApiAbiBaseline.Cnn3DObjUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout Cnn3DObj upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.SignalUpstreamMap.Sha256 -eq "88662b9743a6825cad8695fe8fc788f99196c0430dddfd8b09f9b8908bfe7678" -and $Record.ApiAbiBaseline.SignalUpstreamMap.DeclarationCount -eq 1 -and $Record.ApiAbiBaseline.SignalUpstreamMap.CallableCount -eq 1 -and $Record.ApiAbiBaseline.SignalUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.SignalUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.SignalUpstreamMap.IntentionallyOmittedCount -eq 1 -and $Record.ApiAbiBaseline.SignalUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.SignalUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.SignalUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.SignalUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.SignalUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.SignalUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.SignalUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.SignalUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and -not [bool]$Record.ApiAbiBaseline.SignalUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout Signal upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.DpmUpstreamMap.Sha256 -eq "b0e24a5485d5b3dbeb6add5228bd2ed450d91bcec4df4079fa6fddde6ea274d7" -and $Record.ApiAbiBaseline.DpmUpstreamMap.DeclarationCount -eq 2 -and $Record.ApiAbiBaseline.DpmUpstreamMap.CallableCount -eq 0 -and $Record.ApiAbiBaseline.DpmUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.DpmUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.DpmUpstreamMap.IntentionallyOmittedCount -eq 0 -and $Record.ApiAbiBaseline.DpmUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.DpmUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.DpmUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.DpmUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.DpmUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.DpmUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and -not [bool]$Record.ApiAbiBaseline.DpmUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout DPM upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.HdfUpstreamMap.Sha256 -eq "73c94abdcc189dca33b3b0e5eb191269ec5a34a90dd8b86c5d95a9edb626914a" -and $Record.ApiAbiBaseline.HdfUpstreamMap.DeclarationCount -eq 38 -and $Record.ApiAbiBaseline.HdfUpstreamMap.CallableCount -eq 37 -and $Record.ApiAbiBaseline.HdfUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.HdfUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.HdfUpstreamMap.IntentionallyOmittedCount -eq 37 -and $Record.ApiAbiBaseline.HdfUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.HdfUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.HdfUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.HdfUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.HdfUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.HdfUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.HdfUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.HdfUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.HdfUpstreamMap.ExternalDataDependencyCount -eq 1 -and -not [bool]$Record.ApiAbiBaseline.HdfUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout HDF upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.TextUpstreamMap.Sha256 -eq "1b804578982bb04e1d5728850db13de25dfd5e4d8fe6155f6f4302a5211a2513" -and $Record.ApiAbiBaseline.TextUpstreamMap.DeclarationCount -eq 47 -and $Record.ApiAbiBaseline.TextUpstreamMap.CallableCount -eq 30 -and $Record.ApiAbiBaseline.TextUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.TextUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.TextUpstreamMap.IntentionallyOmittedCount -eq 30 -and $Record.ApiAbiBaseline.TextUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.TextUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.TextUpstreamMap.SourceHeaderCount -eq 4 -and $Record.ApiAbiBaseline.TextUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.TextUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.TextUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.TextUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.TextUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.TextUpstreamMap.ExternalDataDependencyCount -eq 2 -and -not [bool]$Record.ApiAbiBaseline.TextUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout Text upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.FeaturesUpstreamMap.Sha256 -eq "af315fa7f08a8f88a391a710297372fb11997b84c1084fab10adfcb19ce7e20b" -and $Record.ApiAbiBaseline.FeaturesUpstreamMap.DeclarationCount -eq 183 -and $Record.ApiAbiBaseline.FeaturesUpstreamMap.CallableCount -eq 160 -and $Record.ApiAbiBaseline.FeaturesUpstreamMap.ImplementedCount -eq 134 -and $Record.ApiAbiBaseline.FeaturesUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.FeaturesUpstreamMap.IntentionallyOmittedCount -eq 26 -and $Record.ApiAbiBaseline.FeaturesUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.FeaturesUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.FeaturesUpstreamMap.CompatibilityHeaderCount -eq 2 -and $Record.ApiAbiBaseline.FeaturesUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.FeaturesUpstreamMap.SourceReviewedExtensionCount -eq 9 -and $Record.ApiAbiBaseline.FeaturesUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.FeaturesUpstreamMap.SelectedDeclarationCount -eq 12 -and $Record.ApiAbiBaseline.FeaturesUpstreamMap.ManagedPublicTypeAdditionCount -eq 2 -and $Record.ApiAbiBaseline.FeaturesUpstreamMap.ManagedPublicMemberAdditionCount -eq 18 -and -not [bool]$Record.ApiAbiBaseline.FeaturesUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout Features upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.HighGuiUpstreamMap.Sha256 -eq "83d4e9b279217e6315176cb344dd56bcfb90ae4d6c9afbc645be72c162752961" -and $Record.ApiAbiBaseline.HighGuiUpstreamMap.RawSha256 -eq "8d21c928dc3edd89fd3f57ee8b43aafc415c55b59bccf8e817d01cc2c9b2ba82" -and $Record.ApiAbiBaseline.HighGuiUpstreamMap.DeclarationCount -eq 33 -and $Record.ApiAbiBaseline.HighGuiUpstreamMap.CallableCount -eq 26 -and $Record.ApiAbiBaseline.HighGuiUpstreamMap.ImplementedCount -eq 20 -and $Record.ApiAbiBaseline.HighGuiUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.HighGuiUpstreamMap.IntentionallyOmittedCount -eq 3 -and $Record.ApiAbiBaseline.HighGuiUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.HighGuiUpstreamMap.UpstreamConditionalCount -eq 3 -and $Record.ApiAbiBaseline.HighGuiUpstreamMap.CompatibilityHeaderCount -eq 3 -and $Record.ApiAbiBaseline.HighGuiUpstreamMap.ExcludedPublicHeaderCount -eq 0 -and $Record.ApiAbiBaseline.HighGuiUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.HighGuiUpstreamMap.SourceReviewedExtensionCount -eq 4 -and $Record.ApiAbiBaseline.HighGuiUpstreamMap.SelectedFamilyCount -eq 3 -and $Record.ApiAbiBaseline.HighGuiUpstreamMap.SelectedDeclarationCount -eq 20 -and $Record.ApiAbiBaseline.HighGuiUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.HighGuiUpstreamMap.ManagedPublicMemberAdditionCount -eq 6 -and $Record.ApiAbiBaseline.HighGuiUpstreamMap.NativeEntrypointAdditionCount -eq 10 -and -not [bool]$Record.ApiAbiBaseline.HighGuiUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout HighGui upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.ObjDetectUpstreamMap.Sha256 -eq "7fa633737f1967bbb38f6d31c632a41f0b136f3d06f1e0f81bf984f5349097e7" -and $Record.ApiAbiBaseline.ObjDetectUpstreamMap.RawSha256 -eq "e61cc23d241ae1582e45b085ffaabf066f1996d11ee188fcda6180820cb147e0" -and $Record.ApiAbiBaseline.ObjDetectUpstreamMap.DeclarationCount -eq 195 -and $Record.ApiAbiBaseline.ObjDetectUpstreamMap.CallableCount -eq 163 -and $Record.ApiAbiBaseline.ObjDetectUpstreamMap.ImplementedCount -eq 153 -and $Record.ApiAbiBaseline.ObjDetectUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.ObjDetectUpstreamMap.IntentionallyOmittedCount -eq 10 -and $Record.ApiAbiBaseline.ObjDetectUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.ObjDetectUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.ObjDetectUpstreamMap.CompatibilityHeaderCount -eq 2 -and $Record.ApiAbiBaseline.ObjDetectUpstreamMap.SourceHeaderCount -eq 9 -and $Record.ApiAbiBaseline.ObjDetectUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.ObjDetectUpstreamMap.SelectedDeclarationCount -eq 33 -and $Record.ApiAbiBaseline.ObjDetectUpstreamMap.ManagedPublicTypeAdditionCount -eq 4 -and $Record.ApiAbiBaseline.ObjDetectUpstreamMap.ManagedPublicMemberAdditionCount -eq 55 -and $Record.ApiAbiBaseline.ObjDetectUpstreamMap.NativeEntrypointAdditionCount -eq 35 -and -not [bool]$Record.ApiAbiBaseline.ObjDetectUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout ObjDetect upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.PhotoUpstreamMap.Sha256 -eq "34a940bdd523e26d508d6fd20896f5347e3c39d21ccd97d9c5f5909f55be8428" -and $Record.ApiAbiBaseline.PhotoUpstreamMap.RawSha256 -eq "ac887c44492de0fdd533555c11c043c418ce02698b2332ac0e93dda3d35f239a" -and $Record.ApiAbiBaseline.PhotoUpstreamMap.DeclarationCount -eq 145 -and $Record.ApiAbiBaseline.PhotoUpstreamMap.CallableCount -eq 120 -and $Record.ApiAbiBaseline.PhotoUpstreamMap.ImplementedCount -eq 120 -and $Record.ApiAbiBaseline.PhotoUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.PhotoUpstreamMap.IntentionallyOmittedCount -eq 0 -and $Record.ApiAbiBaseline.PhotoUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.PhotoUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.PhotoUpstreamMap.CompatibilityHeaderCount -eq 2 -and $Record.ApiAbiBaseline.PhotoUpstreamMap.ExcludedPublicHeaderCount -eq 1 -and $Record.ApiAbiBaseline.PhotoUpstreamMap.SourceHeaderCount -eq 3 -and $Record.ApiAbiBaseline.PhotoUpstreamMap.SelectedFamilyCount -eq 3 -and $Record.ApiAbiBaseline.PhotoUpstreamMap.SelectedDeclarationCount -eq 83 -and $Record.ApiAbiBaseline.PhotoUpstreamMap.ManagedPublicTypeAdditionCount -eq 18 -and $Record.ApiAbiBaseline.PhotoUpstreamMap.ManagedPublicMemberAdditionCount -eq 181 -and $Record.ApiAbiBaseline.PhotoUpstreamMap.NativeEntrypointAdditionCount -eq 80 -and -not [bool]$Record.ApiAbiBaseline.PhotoUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout Photo upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.MlUpstreamMap.Sha256 -eq "e446feada2420463a08fd02934f9610ba6773ad757c131915000e3d8021fb2ee" -and $Record.ApiAbiBaseline.MlUpstreamMap.RawSha256 -eq "b7c850093e07b04739bff28a81b0248d3a646933f1d51bf6cc25fcab47ab1001" -and $Record.ApiAbiBaseline.MlUpstreamMap.DeclarationCount -eq 241 -and $Record.ApiAbiBaseline.MlUpstreamMap.CallableCount -eq 208 -and $Record.ApiAbiBaseline.MlUpstreamMap.ImplementedCount -eq 208 -and $Record.ApiAbiBaseline.MlUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.MlUpstreamMap.IntentionallyOmittedCount -eq 0 -and $Record.ApiAbiBaseline.MlUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.MlUpstreamMap.CompatibilityHeaderCount -eq 1 -and $Record.ApiAbiBaseline.MlUpstreamMap.ExcludedPublicHeaderCount -eq 1 -and $Record.ApiAbiBaseline.MlUpstreamMap.SourceReviewedExtensionCount -eq 2 -and $Record.ApiAbiBaseline.MlUpstreamMap.SelectedFamilyCount -eq 6 -and $Record.ApiAbiBaseline.MlUpstreamMap.SelectedDeclarationCount -eq 121 -and $Record.ApiAbiBaseline.MlUpstreamMap.ManagedPublicTypeAdditionCount -eq 18 -and $Record.ApiAbiBaseline.MlUpstreamMap.ManagedPublicMemberAdditionCount -eq 147 -and $Record.ApiAbiBaseline.MlUpstreamMap.NativeEntrypointAdditionCount -eq 75 -and -not [bool]$Record.ApiAbiBaseline.MlUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout ML upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.TrackingUpstreamMap.Sha256 -eq "798f07fee6f6648a2c1faf74004b92e740f50c552685b48f97f73432c983a0b5" -and $Record.ApiAbiBaseline.TrackingUpstreamMap.RawSha256 -eq "b4eb3792e5b20d98922568555557f3c77b8a10cee06a6a1cf1d46d628728a899" -and $Record.ApiAbiBaseline.TrackingUpstreamMap.DeclarationCount -eq 35 -and $Record.ApiAbiBaseline.TrackingUpstreamMap.CallableCount -eq 21 -and $Record.ApiAbiBaseline.TrackingUpstreamMap.ImplementedCount -eq 21 -and $Record.ApiAbiBaseline.TrackingUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.TrackingUpstreamMap.IntentionallyOmittedCount -eq 0 -and $Record.ApiAbiBaseline.TrackingUpstreamMap.PrimaryDeclarationCount -eq 10 -and $Record.ApiAbiBaseline.TrackingUpstreamMap.PrimaryCallableCount -eq 5 -and $Record.ApiAbiBaseline.TrackingUpstreamMap.LegacyDeclarationCount -eq 25 -and $Record.ApiAbiBaseline.TrackingUpstreamMap.LegacyCallableCount -eq 16 -and $Record.ApiAbiBaseline.TrackingUpstreamMap.SourceHeaderCount -eq 2 -and $Record.ApiAbiBaseline.TrackingUpstreamMap.CompatibilityHeaderCount -eq 2 -and $Record.ApiAbiBaseline.TrackingUpstreamMap.ExcludedPublicHeaderCount -eq 8 -and $Record.ApiAbiBaseline.TrackingUpstreamMap.SourceReviewedExtensionCount -eq 4 -and $Record.ApiAbiBaseline.TrackingUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.TrackingUpstreamMap.SelectedDeclarationCount -eq 6 -and $Record.ApiAbiBaseline.TrackingUpstreamMap.ManagedPublicTypeAdditionCount -eq 5 -and $Record.ApiAbiBaseline.TrackingUpstreamMap.ManagedPublicMemberAdditionCount -eq 23 -and $Record.ApiAbiBaseline.TrackingUpstreamMap.NativeEntrypointAdditionCount -eq 10 -and -not [bool]$Record.ApiAbiBaseline.TrackingUpstreamMap.MainVideoRowsDoubleCounted -and -not [bool]$Record.ApiAbiBaseline.TrackingUpstreamMap.LegacyRowsMixedIntoPrimary -and -not [bool]$Record.ApiAbiBaseline.TrackingUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout Tracking upstream-map evidence drifted"
    $stitchingEvidenceMatches =
        $Record.ApiAbiBaseline.StitchingUpstreamMap.Sha256 -eq "dd89f9bac6104644aa040d7c7dbc77597f8b28597441487dbef02edd1b6b71f0" -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.RawSha256 -eq "e712d4faed827e0c3e35ed584cde22fe11c60a9ca7589c3d87f6b840321399ad" -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.DeclarationCount -eq 207 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.CallableCount -eq 158 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.ImplementedCount -eq 156 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.MissingCount -eq 0 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.IntentionallyOmittedCount -eq 0 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.UnsupportedCount -eq 2 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.UpstreamConditionalCount -eq 0 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.HighLevelDeclarationCount -eq 24 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.HighLevelCallableCount -eq 21 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.HighLevelImplementedCount -eq 21 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.PublicWarperDeclarationCount -eq 12 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.PublicWarperCallableCount -eq 10 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.PublicWarperImplementedCount -eq 10 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.BlenderDeclarationCount -eq 28 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.BlenderCallableCount -eq 24 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.BlenderImplementedCount -eq 24 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.ExposureDeclarationCount -eq 53 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.ExposureCallableCount -eq 45 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.ExposureImplementedCount -eq 45 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.MatcherDeclarationCount -eq 23 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.MatcherCallableCount -eq 16 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.MatcherImplementedCount -eq 14 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.SeamFinderDeclarationCount -eq 18 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.SeamFinderCallableCount -eq 9 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.SeamFinderImplementedCount -eq 9 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.TimelapserDeclarationCount -eq 7 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.TimelapserCallableCount -eq 4 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.TimelapserImplementedCount -eq 4 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.UtilityDeclarationCount -eq 7 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.UtilityCallableCount -eq 7 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.UtilityImplementedCount -eq 7 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.DetailWarperDeclarationCount -eq 4 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.DetailWarperCallableCount -eq 2 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.DetailWarperImplementedCount -eq 2 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.SourceHeaderCount -eq 14 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.CompatibilityHeaderCount -eq 14 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.SourceReviewedExtensionCount -eq 4 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.SelectedFamilyCount -eq 9 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.SelectedDeclarationCount -eq 146 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.ManagedPublicTypeAdditionCount -eq 14 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.ManagedPublicMemberAdditionCount -eq 38 -and
        $Record.ApiAbiBaseline.StitchingUpstreamMap.NativeEntrypointAdditionCount -eq 22 -and
        -not [bool]$Record.ApiAbiBaseline.StitchingUpstreamMap.UMatExecutionClaimed -and
        -not [bool]$Record.ApiAbiBaseline.StitchingUpstreamMap.DetailRowsMixedIntoHighLevel -and
        -not [bool]$Record.ApiAbiBaseline.StitchingUpstreamMap.RepositoryWideParityClaimed
    Assert-True -List $List -Condition $stitchingEvidenceMatches -Issue "Final closeout Stitching upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.VideoUpstreamMap.Sha256 -eq "3b0c00ec0f05ed3cf27b28f56a7679abf2f351d384d0c88910a03bb39d8627f0" -and $Record.ApiAbiBaseline.VideoUpstreamMap.RawSha256 -eq "67921346dfbe6f8f2d6a1c850cb88b34bf6eb46a89c4aa6c788ff893f74596af" -and $Record.ApiAbiBaseline.VideoUpstreamMap.DeclarationCount -eq 168 -and $Record.ApiAbiBaseline.VideoUpstreamMap.CallableCount -eq 145 -and $Record.ApiAbiBaseline.VideoUpstreamMap.ImplementedCount -eq 138 -and $Record.ApiAbiBaseline.VideoUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.VideoUpstreamMap.IntentionallyOmittedCount -eq 7 -and $Record.ApiAbiBaseline.VideoUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.VideoUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.VideoUpstreamMap.CompatibilityHeaderCount -eq 2 -and $Record.ApiAbiBaseline.VideoUpstreamMap.ExcludedPublicHeaderCount -eq 2 -and $Record.ApiAbiBaseline.VideoUpstreamMap.SourceHeaderCount -eq 2 -and $Record.ApiAbiBaseline.VideoUpstreamMap.SelectedFamilyCount -eq 3 -and $Record.ApiAbiBaseline.VideoUpstreamMap.SelectedDeclarationCount -eq 83 -and $Record.ApiAbiBaseline.VideoUpstreamMap.ManagedPublicTypeAdditionCount -eq 13 -and $Record.ApiAbiBaseline.VideoUpstreamMap.ManagedPublicMemberAdditionCount -eq 110 -and $Record.ApiAbiBaseline.VideoUpstreamMap.NativeEntrypointAdditionCount -eq 45 -and -not [bool]$Record.ApiAbiBaseline.VideoUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout Video upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.SurfaceMatchingUpstreamMap.Sha256 -eq "2f7f088ed4de9c554f46a79a7e08bb5deb5b11dbfd3e9480a6b5ff9ba2e7cbd2" -and $Record.ApiAbiBaseline.SurfaceMatchingUpstreamMap.RawSha256 -eq "96b62399b1af18fa485faeb452a177651b094e62dee03ec208823c0eec12603f" -and $Record.ApiAbiBaseline.SurfaceMatchingUpstreamMap.DeclarationCount -eq 27 -and $Record.ApiAbiBaseline.SurfaceMatchingUpstreamMap.CallableCount -eq 23 -and $Record.ApiAbiBaseline.SurfaceMatchingUpstreamMap.ImplementedCount -eq 7 -and $Record.ApiAbiBaseline.SurfaceMatchingUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.SurfaceMatchingUpstreamMap.IntentionallyOmittedCount -eq 16 -and $Record.ApiAbiBaseline.SurfaceMatchingUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.SurfaceMatchingUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.SurfaceMatchingUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.SurfaceMatchingUpstreamMap.SelectedDeclarationCount -eq 7 -and $Record.ApiAbiBaseline.SurfaceMatchingUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.SurfaceMatchingUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.SurfaceMatchingUpstreamMap.NativeEntrypointAdditionCount -eq 6 -and -not [bool]$Record.ApiAbiBaseline.SurfaceMatchingUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout Surface Matching upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.RegUpstreamMap.Sha256 -eq "1dd55da90fd1d92c14ba492db33fbd727e97141180d1e4caff1a62f4ccec855f" -and $Record.ApiAbiBaseline.RegUpstreamMap.RawSha256 -eq "5b13f257cb33678389d15ea51f7650657be27e973fce347bda357bb3d016faf6" -and $Record.ApiAbiBaseline.RegUpstreamMap.DeclarationCount -eq 63 -and $Record.ApiAbiBaseline.RegUpstreamMap.CallableCount -eq 51 -and $Record.ApiAbiBaseline.RegUpstreamMap.ImplementedCount -eq 48 -and $Record.ApiAbiBaseline.RegUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.RegUpstreamMap.IntentionallyOmittedCount -eq 3 -and $Record.ApiAbiBaseline.RegUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.RegUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.RegUpstreamMap.SourceHeaderCount -eq 11 -and $Record.ApiAbiBaseline.RegUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.RegUpstreamMap.SelectedDeclarationCount -eq 48 -and $Record.ApiAbiBaseline.RegUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.RegUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.RegUpstreamMap.NativeEntrypointAdditionCount -eq 20 -and -not [bool]$Record.ApiAbiBaseline.RegUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout Reg upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.XStereoUpstreamMap.Sha256 -eq "5878d163e02c9a20c65df5745e145184b8340ca1cd8fe95fe06a7dc3c28673a7" -and $Record.ApiAbiBaseline.XStereoUpstreamMap.DeclarationCount -eq 14 -and $Record.ApiAbiBaseline.XStereoUpstreamMap.CallableCount -eq 10 -and $Record.ApiAbiBaseline.XStereoUpstreamMap.ImplementedCount -eq 8 -and $Record.ApiAbiBaseline.XStereoUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.XStereoUpstreamMap.IntentionallyOmittedCount -eq 2 -and $Record.ApiAbiBaseline.XStereoUpstreamMap.SourceHeaderCount -eq 2 -and $Record.ApiAbiBaseline.XStereoUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.XStereoUpstreamMap.SelectedDeclarationCount -eq 8 -and $Record.ApiAbiBaseline.XStereoUpstreamMap.NativeEntrypointAdditionCount -eq 10 -and -not [bool]$Record.ApiAbiBaseline.XStereoUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout XStereo upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.PtCloudUpstreamMap.Sha256 -eq "ad6cb09f4de25b611e255fa5fa61b02ceea19cb8ac4d8aec34b1923452d0bc4c" -and $Record.ApiAbiBaseline.PtCloudUpstreamMap.DeclarationCount -eq 22 -and $Record.ApiAbiBaseline.PtCloudUpstreamMap.CallableCount -eq 19 -and $Record.ApiAbiBaseline.PtCloudUpstreamMap.ImplementedCount -eq 19 -and $Record.ApiAbiBaseline.PtCloudUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.PtCloudUpstreamMap.IntentionallyOmittedCount -eq 0 -and $Record.ApiAbiBaseline.PtCloudUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.PtCloudUpstreamMap.ExcludedPublicHeaderCount -eq 1 -and $Record.ApiAbiBaseline.PtCloudUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.PtCloudUpstreamMap.SelectedDeclarationCount -eq 19 -and $Record.ApiAbiBaseline.PtCloudUpstreamMap.NativeEntrypointAdditionCount -eq 13 -and -not [bool]$Record.ApiAbiBaseline.PtCloudUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout PtCloud upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.XObjDetectUpstreamMap.Sha256 -eq "e95d33dbf2f2b35b5fdbb0aced3d926b9940d9cd843b02f2ebe0149839c161ab" -and $Record.ApiAbiBaseline.XObjDetectUpstreamMap.DeclarationCount -eq 34 -and $Record.ApiAbiBaseline.XObjDetectUpstreamMap.CallableCount -eq 27 -and $Record.ApiAbiBaseline.XObjDetectUpstreamMap.ImplementedCount -eq 20 -and $Record.ApiAbiBaseline.XObjDetectUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.XObjDetectUpstreamMap.IntentionallyOmittedCount -eq 7 -and $Record.ApiAbiBaseline.XObjDetectUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.XObjDetectUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.XObjDetectUpstreamMap.SelectedDeclarationCount -eq 20 -and $Record.ApiAbiBaseline.XObjDetectUpstreamMap.NativeEntrypointAdditionCount -eq 27 -and -not [bool]$Record.ApiAbiBaseline.XObjDetectUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout XObjDetect upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.XFeatures2DUpstreamMap.Sha256 -eq "cc37b07619c0a359b2413b8757d3387c092f93269c90bb610a9743999060ab73" -and $Record.ApiAbiBaseline.XFeatures2DUpstreamMap.RawSha256 -eq "44e5991dadc1cfc14f431b23954582cab0946878f14553d4aec384c85aedb48c" -and $Record.ApiAbiBaseline.XFeatures2DUpstreamMap.DeclarationCount -eq 21 -and $Record.ApiAbiBaseline.XFeatures2DUpstreamMap.CallableCount -eq 18 -and $Record.ApiAbiBaseline.XFeatures2DUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.XFeatures2DUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.XFeatures2DUpstreamMap.IntentionallyOmittedCount -eq 18 -and $Record.ApiAbiBaseline.XFeatures2DUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.XFeatures2DUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.XFeatures2DUpstreamMap.SourceHeaderCount -eq 2 -and $Record.ApiAbiBaseline.XFeatures2DUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.XFeatures2DUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.XFeatures2DUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.XFeatures2DUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.XFeatures2DUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.XFeatures2DUpstreamMap.ExternalDataDependencyCount -eq 2 -and -not [bool]$Record.ApiAbiBaseline.XFeatures2DUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout XFeatures2D upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.DnnObjDetectUpstreamMap.Sha256 -eq "08af4fda797cce9272e953b6e8c212987dafa0ebed69c8517aa3ef02f860ed64" -and $Record.ApiAbiBaseline.DnnObjDetectUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.DnnObjDetectUpstreamMap.DeclarationCount -eq 4 -and $Record.ApiAbiBaseline.DnnObjDetectUpstreamMap.CallableCount -eq 2 -and $Record.ApiAbiBaseline.DnnObjDetectUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.DnnObjDetectUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.DnnObjDetectUpstreamMap.IntentionallyOmittedCount -eq 2 -and $Record.ApiAbiBaseline.DnnObjDetectUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.DnnObjDetectUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.DnnObjDetectUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.DnnObjDetectUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.DnnObjDetectUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.DnnObjDetectUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.DnnObjDetectUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.DnnObjDetectUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.DnnObjDetectUpstreamMap.ExternalDataDependencyCount -eq 1 -and -not [bool]$Record.ApiAbiBaseline.DnnObjDetectUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout DNN Object Detection upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.CcalibUpstreamMap.Sha256 -eq "26a22b4fb1445990395aebd4965bd99b41425502effe6dc7b7c0cad46c0757d3" -and $Record.ApiAbiBaseline.CcalibUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.CcalibUpstreamMap.DeclarationCount -eq 12 -and $Record.ApiAbiBaseline.CcalibUpstreamMap.CallableCount -eq 8 -and $Record.ApiAbiBaseline.CcalibUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.CcalibUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.CcalibUpstreamMap.IntentionallyOmittedCount -eq 8 -and $Record.ApiAbiBaseline.CcalibUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.CcalibUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.CcalibUpstreamMap.SourceHeaderCount -eq 3 -and $Record.ApiAbiBaseline.CcalibUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.CcalibUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.CcalibUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CcalibUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CcalibUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CcalibUpstreamMap.ExternalDataDependencyCount -eq 1 -and -not [bool]$Record.ApiAbiBaseline.CcalibUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout Ccalib upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.VideoStabUpstreamMap.Sha256 -eq "89bfcd3658f739039a555b7a3ca79d05162a8505774029f5bae974ffecc85c64" -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.DeclarationCount -eq 278 -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.CallableCount -eq 232 -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.ClassCount -eq 45 -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.EnumCount -eq 1 -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.MetadataCount -eq 46 -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.ProtectedExclusionCount -eq 22 -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.ParserMode -eq "non-wrapper-public-declarations" -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.IntentionallyOmittedCount -eq 232 -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.SourceHeaderCount -eq 14 -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.VideoStabUpstreamMap.ExternalDataDependencyCount -eq 1 -and -not [bool]$Record.ApiAbiBaseline.VideoStabUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout VideoStab upstream-map evidence drifted"
      Assert-True -List $List -Condition ($Record.ApiAbiBaseline.SuperresUpstreamMap.Sha256 -eq "0be576cfa48aad6a71ec8bcc2eca48ff31afbca0fb35e0601d13349f7459f209" -and $Record.ApiAbiBaseline.SuperresUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.SuperresUpstreamMap.DeclarationCount -eq 96 -and $Record.ApiAbiBaseline.SuperresUpstreamMap.CallableCount -eq 89 -and $Record.ApiAbiBaseline.SuperresUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.SuperresUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.SuperresUpstreamMap.IntentionallyOmittedCount -eq 89 -and $Record.ApiAbiBaseline.SuperresUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.SuperresUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.SuperresUpstreamMap.SourceHeaderCount -eq 2 -and $Record.ApiAbiBaseline.SuperresUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.SuperresUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.SuperresUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.SuperresUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.SuperresUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.SuperresUpstreamMap.ExternalDataDependencyCount -eq 1 -and -not [bool]$Record.ApiAbiBaseline.SuperresUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout Superres upstream-map evidence drifted"
      Assert-True -List $List -Condition ($Record.ApiAbiBaseline.JuliaUpstreamMap.Sha256 -eq "61ce611dca97076a13c9cf1abdd6c1c54ce9864778364d132690e964d995e7b8" -and $Record.ApiAbiBaseline.JuliaUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.JuliaUpstreamMap.DeclarationCount -eq 1 -and $Record.ApiAbiBaseline.JuliaUpstreamMap.CallableCount -eq 1 -and $Record.ApiAbiBaseline.JuliaUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.JuliaUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.JuliaUpstreamMap.IntentionallyOmittedCount -eq 1 -and $Record.ApiAbiBaseline.JuliaUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.JuliaUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.JuliaUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.JuliaUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.JuliaUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.JuliaUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.JuliaUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.JuliaUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.JuliaUpstreamMap.ExternalDataDependencyCount -eq 1 -and -not [bool]$Record.ApiAbiBaseline.JuliaUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout Julia upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.RgbdUpstreamMap.Sha256 -eq "22f26e53c89975523e113da4aa9b06702df829a3a4b03294d31c3858a91e1ae9" -and $Record.ApiAbiBaseline.RgbdUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.RgbdUpstreamMap.DeclarationCount -eq 105 -and $Record.ApiAbiBaseline.RgbdUpstreamMap.CallableCount -eq 88 -and $Record.ApiAbiBaseline.RgbdUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.RgbdUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.RgbdUpstreamMap.IntentionallyOmittedCount -eq 88 -and $Record.ApiAbiBaseline.RgbdUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.RgbdUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.RgbdUpstreamMap.SourceHeaderCount -eq 6 -and $Record.ApiAbiBaseline.RgbdUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.RgbdUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.RgbdUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.RgbdUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.RgbdUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.RgbdUpstreamMap.ExternalDataDependencyCount -eq 2 -and -not [bool]$Record.ApiAbiBaseline.RgbdUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout RGBD upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.CudaArithmUpstreamMap.Sha256 -eq "78bead26e13d6d32eec141ab8d48b0636e4f27201f8d60d90316852f6078da22" -and $Record.ApiAbiBaseline.CudaArithmUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.CudaArithmUpstreamMap.DeclarationCount -eq 89 -and $Record.ApiAbiBaseline.CudaArithmUpstreamMap.CallableCount -eq 86 -and $Record.ApiAbiBaseline.CudaArithmUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.CudaArithmUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.CudaArithmUpstreamMap.IntentionallyOmittedCount -eq 86 -and $Record.ApiAbiBaseline.CudaArithmUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.CudaArithmUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.CudaArithmUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.CudaArithmUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.CudaArithmUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.CudaArithmUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudaArithmUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudaArithmUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudaArithmUpstreamMap.ExternalDataDependencyCount -eq 2 -and $Record.ApiAbiBaseline.CudaArithmUpstreamMap.CompatibilityBuildPath -eq "opencv-source/opencv_contrib-5.0.0/modules/cudaarithm/CMakeLists.txt" -and $Record.ApiAbiBaseline.CudaArithmUpstreamMap.CompatibilityBuildSha256 -eq "328e3ad715f2f02909007fee2c83b708a3a0707320db80fb2722ceb00da337a7" -and $Record.ApiAbiBaseline.CudaArithmUpstreamMap.ModuleBuildCondition -eq "NOT_IOS_AND_NOT_WINRT_AND_(HAVE_CUDA_OR_BUILD_CUDA_STUBS)" -and -not [bool]$Record.ApiAbiBaseline.CudaArithmUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout CudaArithm upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.Sha256 -eq "0c29d37fff4ad7de411ef038b95665c589bb745be1ccc4aa6f8c3f4273315a09" -and $Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.DeclarationCount -eq 18 -and $Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.CallableCount -eq 16 -and $Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.IntentionallyOmittedCount -eq 16 -and $Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.ExternalDataDependencyCount -eq 2 -and $Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.CompatibilityBuildPath -eq "opencv-source/opencv_contrib-5.0.0/modules/cudabgsegm/CMakeLists.txt" -and $Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.CompatibilityBuildSha256 -eq "6717aa128d815fbb1608e077aa07aa2e9cc78c017eb6c1dc1853d3542e231b30" -and $Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.ModuleBuildCondition -eq "NOT_IOS_AND_(HAVE_CUDA_OR_BUILD_CUDA_STUBS)" -and -not [bool]$Record.ApiAbiBaseline.CudaBgSegmUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout CudaBgSegm upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.CudaFiltersUpstreamMap.Sha256 -eq "0024d60bf6653fb834e6f8b13f2a8729846060e4ef84d13e1e3902303a16e743" -and $Record.ApiAbiBaseline.CudaFiltersUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.CudaFiltersUpstreamMap.DeclarationCount -eq 16 -and $Record.ApiAbiBaseline.CudaFiltersUpstreamMap.CallableCount -eq 15 -and $Record.ApiAbiBaseline.CudaFiltersUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.CudaFiltersUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.CudaFiltersUpstreamMap.IntentionallyOmittedCount -eq 15 -and $Record.ApiAbiBaseline.CudaFiltersUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.CudaFiltersUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.CudaFiltersUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.CudaFiltersUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.CudaFiltersUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.CudaFiltersUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudaFiltersUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudaFiltersUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudaFiltersUpstreamMap.ExternalDataDependencyCount -eq 2 -and $Record.ApiAbiBaseline.CudaFiltersUpstreamMap.CompatibilityBuildPath -eq "opencv-source/opencv_contrib-5.0.0/modules/cudafilters/CMakeLists.txt" -and $Record.ApiAbiBaseline.CudaFiltersUpstreamMap.CompatibilityBuildSha256 -eq "e498766a5d3ac834615b433744c0333b56574ad6987840107dd7b580bfcdcc0c" -and $Record.ApiAbiBaseline.CudaFiltersUpstreamMap.ModuleBuildCondition -eq "NOT_IOS_AND_NOT_WINRT_AND_(HAVE_CUDA_OR_BUILD_CUDA_STUBS)" -and -not [bool]$Record.ApiAbiBaseline.CudaFiltersUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout CudaFilters upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.CudaImgProcUpstreamMap.Sha256 -eq "d52b5dbd5ba1a33208910a903ffd7eb52eca37a030dda28e77dd1b9c0b1b527f" -and $Record.ApiAbiBaseline.CudaImgProcUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.CudaImgProcUpstreamMap.DeclarationCount -eq 93 -and $Record.ApiAbiBaseline.CudaImgProcUpstreamMap.CallableCount -eq 83 -and $Record.ApiAbiBaseline.CudaImgProcUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.CudaImgProcUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.CudaImgProcUpstreamMap.IntentionallyOmittedCount -eq 83 -and $Record.ApiAbiBaseline.CudaImgProcUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.CudaImgProcUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.CudaImgProcUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.CudaImgProcUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.CudaImgProcUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.CudaImgProcUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudaImgProcUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudaImgProcUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudaImgProcUpstreamMap.ExternalDataDependencyCount -eq 2 -and $Record.ApiAbiBaseline.CudaImgProcUpstreamMap.CompatibilityBuildPath -eq "opencv-source/opencv_contrib-5.0.0/modules/cudaimgproc/CMakeLists.txt" -and $Record.ApiAbiBaseline.CudaImgProcUpstreamMap.CompatibilityBuildSha256 -eq "32a2d00d0101aecb1658016b729daa6bb99b4733103a1c0938a50046434d8c0d" -and $Record.ApiAbiBaseline.CudaImgProcUpstreamMap.ModuleBuildCondition -eq "NOT_IOS_AND_NOT_WINRT_AND_(HAVE_CUDA_OR_BUILD_CUDA_STUBS)" -and -not [bool]$Record.ApiAbiBaseline.CudaImgProcUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout CudaImgProc upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.CudaCodecUpstreamMap.Sha256 -eq "da38018a05b2487671a04c275b9bb04ecff98f4e8dce4affc6c78e8cb2a2e573" -and $Record.ApiAbiBaseline.CudaCodecUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.CudaCodecUpstreamMap.DeclarationCount -eq 45 -and $Record.ApiAbiBaseline.CudaCodecUpstreamMap.CallableCount -eq 23 -and $Record.ApiAbiBaseline.CudaCodecUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.CudaCodecUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.CudaCodecUpstreamMap.IntentionallyOmittedCount -eq 23 -and $Record.ApiAbiBaseline.CudaCodecUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.CudaCodecUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.CudaCodecUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.CudaCodecUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.CudaCodecUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.CudaCodecUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudaCodecUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudaCodecUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudaCodecUpstreamMap.ExternalDataDependencyCount -eq 2 -and $Record.ApiAbiBaseline.CudaCodecUpstreamMap.CompatibilityBuildPath -eq "opencv-source/opencv_contrib-5.0.0/modules/cudacodec/CMakeLists.txt" -and $Record.ApiAbiBaseline.CudaCodecUpstreamMap.CompatibilityBuildSha256 -eq "65494cc7c2a8c1067378466fbe1c7d28b2e3a622abd61e71a8770c4c1301fe81" -and $Record.ApiAbiBaseline.CudaCodecUpstreamMap.ModuleBuildCondition -eq "NOT_IOS_AND_NOT_APPLE_AND_NOT_WINRT_AND_(HAVE_CUDA_OR_BUILD_CUDA_STUBS)" -and -not [bool]$Record.ApiAbiBaseline.CudaCodecUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout CudaCodec upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.CudaWarpingUpstreamMap.Sha256 -eq "135ba3ce8b955e15c74f0cd2ae57b66cd64e801efc0e8df244765e50feab07c1" -and $Record.ApiAbiBaseline.CudaWarpingUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.CudaWarpingUpstreamMap.DeclarationCount -eq 13 -and $Record.ApiAbiBaseline.CudaWarpingUpstreamMap.CallableCount -eq 13 -and $Record.ApiAbiBaseline.CudaWarpingUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.CudaWarpingUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.CudaWarpingUpstreamMap.IntentionallyOmittedCount -eq 13 -and $Record.ApiAbiBaseline.CudaWarpingUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.CudaWarpingUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.CudaWarpingUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.CudaWarpingUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.CudaWarpingUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.CudaWarpingUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudaWarpingUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudaWarpingUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudaWarpingUpstreamMap.ExternalDataDependencyCount -eq 2 -and $Record.ApiAbiBaseline.CudaWarpingUpstreamMap.CompatibilityBuildPath -eq "opencv-source/opencv_contrib-5.0.0/modules/cudawarping/CMakeLists.txt" -and $Record.ApiAbiBaseline.CudaWarpingUpstreamMap.CompatibilityBuildSha256 -eq "91934e75b3aae4cf246783004d4b5dcbd87dd948bc4919cf85d23ed6d2dc11d3" -and $Record.ApiAbiBaseline.CudaWarpingUpstreamMap.ModuleBuildCondition -eq "NOT_IOS_AND_NOT_WINRT_AND_(HAVE_CUDA_OR_BUILD_CUDA_STUBS)" -and -not [bool]$Record.ApiAbiBaseline.CudaWarpingUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout CudaWarping upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.GapInventoryStatus -eq "baseline-established-native-managed-parity-measured" -and -not [bool]$Record.ApiAbiBaseline.UpstreamParityMeasured -and [bool]$Record.ApiAbiBaseline.NativeToManagedParityMeasured -and $Record.ApiAbiBaseline.ImplementedSpanFamilyStatus -eq "implemented-verified") -Issue "Final closeout measured parity distinction or Span family status drifted"

    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.DatasetsUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.Sha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.DeclarationCount -eq 163 -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.CallableCount -eq 83 -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.ClassCount -eq 72 -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.EnumCount -eq 8 -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.MetadataCount -eq 80 -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.ParserMode -eq "non-wrapper-public-declarations" -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.IntentionallyOmittedCount -eq 83 -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.SourceHeaderCount -eq 32 -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.CompatibilityHeaderCount -eq 1 -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.DatasetsUpstreamMap.ExternalDataDependencyCount -eq 1 -and -not [bool]$Record.ApiAbiBaseline.DatasetsUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout Datasets upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.VizUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.VizUpstreamMap.Sha256 -eq "dfff0e359914083dcef58b133e0ea7597a8b84d4c33e4bea77f89d5d967ba2e6" -and $Record.ApiAbiBaseline.VizUpstreamMap.DeclarationCount -eq 269 -and $Record.ApiAbiBaseline.VizUpstreamMap.CallableCount -eq 225 -and $Record.ApiAbiBaseline.VizUpstreamMap.ClassCount -eq 35 -and $Record.ApiAbiBaseline.VizUpstreamMap.EnumCount -eq 9 -and $Record.ApiAbiBaseline.VizUpstreamMap.MetadataCount -eq 44 -and $Record.ApiAbiBaseline.VizUpstreamMap.ParserMode -eq "non-wrapper-public-declarations" -and $Record.ApiAbiBaseline.VizUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.VizUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.VizUpstreamMap.IntentionallyOmittedCount -eq 225 -and $Record.ApiAbiBaseline.VizUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.VizUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.VizUpstreamMap.SourceHeaderCount -eq 5 -and $Record.ApiAbiBaseline.VizUpstreamMap.CompatibilityHeaderCount -eq 1 -and $Record.ApiAbiBaseline.VizUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.VizUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.VizUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.VizUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.VizUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.VizUpstreamMap.ExternalDataDependencyCount -eq 2 -and -not [bool]$Record.ApiAbiBaseline.VizUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout Viz upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.OvisUpstreamMap.Sha256 -eq "b01fedba6e266fd7d7eb2459b2e80aa01ac7edd36080ef4e860c45e5e272c9d2" -and $Record.ApiAbiBaseline.OvisUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.OvisUpstreamMap.DeclarationCount -eq 42 -and $Record.ApiAbiBaseline.OvisUpstreamMap.CallableCount -eq 38 -and $Record.ApiAbiBaseline.OvisUpstreamMap.ClassCount -eq 1 -and $Record.ApiAbiBaseline.OvisUpstreamMap.EnumCount -eq 3 -and $Record.ApiAbiBaseline.OvisUpstreamMap.MetadataCount -eq 4 -and $Record.ApiAbiBaseline.OvisUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.OvisUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.OvisUpstreamMap.IntentionallyOmittedCount -eq 38 -and $Record.ApiAbiBaseline.OvisUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.OvisUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.OvisUpstreamMap.SourceHeaderCount -eq 1 -and $Record.ApiAbiBaseline.OvisUpstreamMap.CompatibilityHeaderCount -eq 1 -and $Record.ApiAbiBaseline.OvisUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.OvisUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.OvisUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.OvisUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.OvisUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.OvisUpstreamMap.ExternalDataDependencyCount -eq 2 -and -not [bool]$Record.ApiAbiBaseline.OvisUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout OVIS upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.FastCVUpstreamMap.Sha256 -eq "fcb81059010d51821cc881dcb32017cb7ca098ca58286cc141bcee678c2512ae" -and $Record.ApiAbiBaseline.FastCVUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.FastCVUpstreamMap.DeclarationCount -eq 71 -and $Record.ApiAbiBaseline.FastCVUpstreamMap.CallableCount -eq 66 -and $Record.ApiAbiBaseline.FastCVUpstreamMap.ClassCount -eq 4 -and $Record.ApiAbiBaseline.FastCVUpstreamMap.EnumCount -eq 1 -and $Record.ApiAbiBaseline.FastCVUpstreamMap.MetadataCount -eq 5 -and $Record.ApiAbiBaseline.FastCVUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.FastCVUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.FastCVUpstreamMap.IntentionallyOmittedCount -eq 66 -and $Record.ApiAbiBaseline.FastCVUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.FastCVUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.FastCVUpstreamMap.SourceHeaderCount -eq 30 -and $Record.ApiAbiBaseline.FastCVUpstreamMap.CompatibilityHeaderCount -eq 2 -and $Record.ApiAbiBaseline.FastCVUpstreamMap.ParserMode -eq "non-wrapper-public-declarations" -and $Record.ApiAbiBaseline.FastCVUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.FastCVUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.FastCVUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.FastCVUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.FastCVUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.FastCVUpstreamMap.ExternalDataDependencyCount -eq 2 -and -not [bool]$Record.ApiAbiBaseline.FastCVUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout FastCV upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.CannOpsUpstreamMap.Sha256 -eq "9c5a07d6cd0130c44eed6292a70cde1d2f6282d0bbd28100c16d5ac906547fb0" -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.DeclarationCount -eq 201 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.CallableCount -eq 188 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.ClassCount -eq 12 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.EnumCount -eq 1 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.MetadataCount -eq 13 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.IntentionallyOmittedCount -eq 188 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.SourceHeaderCount -eq 8 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.CompatibilityHeaderCount -eq 4 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.ParserMode -eq "non-wrapper-public-declarations" -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.ExternalDataDependencyCount -eq 3 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.ModuleBuildCondition -eq "HAVE_CANN_AND_SUPPORTED_UNIX_X86_64_OR_AARCH64_AND_NOT_IOS_WINRT_ANDROID_APPLE_WIN32_AND_ASCENDC_TOOLCHAIN" -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.InlineReconciledCount -eq 16 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.PrivateInlineExcludedCount -eq 2 -and $Record.ApiAbiBaseline.CannOpsUpstreamMap.BindingOnlyPlaceholderBlockCount -eq 7 -and -not [bool]$Record.ApiAbiBaseline.CannOpsUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout CannOps upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.SfmUpstreamMap.Sha256 -eq "4c4ce06f25b3fb4821c779dd4d2c95658e44894bba21b6563e0a72b25f7016bc" -and $Record.ApiAbiBaseline.SfmUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.SfmUpstreamMap.DeclarationCount -eq 62 -and $Record.ApiAbiBaseline.SfmUpstreamMap.CallableCount -eq 55 -and $Record.ApiAbiBaseline.SfmUpstreamMap.ClassCount -eq 4 -and $Record.ApiAbiBaseline.SfmUpstreamMap.EnumCount -eq 3 -and $Record.ApiAbiBaseline.SfmUpstreamMap.MetadataCount -eq 7 -and $Record.ApiAbiBaseline.SfmUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.SfmUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.SfmUpstreamMap.IntentionallyOmittedCount -eq 55 -and $Record.ApiAbiBaseline.SfmUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.SfmUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.SfmUpstreamMap.SourceHeaderCount -eq 10 -and $Record.ApiAbiBaseline.SfmUpstreamMap.CompatibilityHeaderCount -eq 8 -and $Record.ApiAbiBaseline.SfmUpstreamMap.ParserMode -eq "non-wrapper-public-declarations" -and $Record.ApiAbiBaseline.SfmUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.SfmUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.SfmUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.SfmUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.SfmUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.SfmUpstreamMap.ExternalDataDependencyCount -eq 3 -and $Record.ApiAbiBaseline.SfmUpstreamMap.ModuleBuildCondition -eq "HAVE_EIGEN_AND_SFM_DEPS_OK" -and $Record.ApiAbiBaseline.SfmUpstreamMap.CeresBuildCondition -eq "HAVE_EIGEN_AND_SFM_DEPS_OK_AND_CERES_FOUND" -and $Record.ApiAbiBaseline.SfmUpstreamMap.BaseDeclarationCount -eq 28 -and $Record.ApiAbiBaseline.SfmUpstreamMap.CeresDeclarationCount -eq 34 -and $Record.ApiAbiBaseline.SfmUpstreamMap.CeresCallableCount -eq 28 -and $Record.ApiAbiBaseline.SfmUpstreamMap.StandaloneHeaderCount -eq 1 -and $Record.ApiAbiBaseline.SfmUpstreamMap.CeresHeaderGuardProbeCount -eq 3 -and $Record.ApiAbiBaseline.SfmUpstreamMap.AffineNotImplementedBranchCount -eq 4 -and -not [bool]$Record.ApiAbiBaseline.SfmUpstreamMap.RepositoryWideParityClaimed) -Issue "Final closeout Sfm upstream-map evidence drifted"
    Assert-True -List $List -Condition ($Record.ApiAbiBaseline.CudevUpstreamMap.Sha256 -eq "5ccae967640c4a2230675f63531145384854797463eb8499601467571351ae16" -and $Record.ApiAbiBaseline.CudevUpstreamMap.RawSha256 -match "^[0-9a-f]{64}$" -and $Record.ApiAbiBaseline.CudevUpstreamMap.SourceInventoryPath -eq "compatibility/cudev-source-reviewed-extensions.json" -and $Record.ApiAbiBaseline.CudevUpstreamMap.SourceInventorySha256 -eq (Get-FileHash -LiteralPath (Join-Path $repo "compatibility/cudev-source-reviewed-extensions.json") -Algorithm SHA256).Hash.ToLowerInvariant() -and $Record.ApiAbiBaseline.CudevUpstreamMap.DeclarationCount -eq 144 -and $Record.ApiAbiBaseline.CudevUpstreamMap.CallableCount -eq 110 -and $Record.ApiAbiBaseline.CudevUpstreamMap.ClassCount -eq 24 -and $Record.ApiAbiBaseline.CudevUpstreamMap.EnumCount -eq 10 -and $Record.ApiAbiBaseline.CudevUpstreamMap.MetadataCount -eq 34 -and $Record.ApiAbiBaseline.CudevUpstreamMap.ImplementedCount -eq 0 -and $Record.ApiAbiBaseline.CudevUpstreamMap.MissingCount -eq 0 -and $Record.ApiAbiBaseline.CudevUpstreamMap.IntentionallyOmittedCount -eq 110 -and $Record.ApiAbiBaseline.CudevUpstreamMap.UnsupportedCount -eq 0 -and $Record.ApiAbiBaseline.CudevUpstreamMap.UpstreamConditionalCount -eq 0 -and $Record.ApiAbiBaseline.CudevUpstreamMap.SourceHeaderCount -eq 76 -and $Record.ApiAbiBaseline.CudevUpstreamMap.CompatibilityHeaderCount -eq 1 -and $Record.ApiAbiBaseline.CudevUpstreamMap.StaticParserNameRepairCount -eq 13 -and $Record.ApiAbiBaseline.CudevUpstreamMap.ParserConfigurationProbeCount -eq 5 -and $Record.ApiAbiBaseline.CudevUpstreamMap.ParserMode -eq "non-wrapper-non-template-subset" -and $Record.ApiAbiBaseline.CudevUpstreamMap.ModuleBuildCondition -eq "HAVE_CUDA" -and $Record.ApiAbiBaseline.CudevUpstreamMap.SourceInventoryCounts.templatesCount -eq 1100 -and $Record.ApiAbiBaseline.CudevUpstreamMap.SourceInventoryCounts.templateParametersCount -eq 11 -and $Record.ApiAbiBaseline.CudevUpstreamMap.SourceInventoryCounts.macroDefinitionsCount -eq 49 -and $Record.ApiAbiBaseline.CudevUpstreamMap.SourceInventoryCounts.macroInvocationsCount -eq 1206 -and $Record.ApiAbiBaseline.CudevUpstreamMap.SourceInventoryCounts.conditionalDirectivesCount -eq 397 -and $Record.ApiAbiBaseline.CudevUpstreamMap.SourceInventoryCounts.macroBodyTemplateKeywordCount -eq 92 -and $Record.ApiAbiBaseline.CudevUpstreamMap.CoverageStatus -eq "parser-subset-with-expanded-source-callable-inventory" -and $Record.ApiAbiBaseline.CudevUpstreamMap.CompleteCallableCoverageClaimed -eq $false -and $Record.ApiAbiBaseline.CudevUpstreamMap.CudaExecutionVerified -eq $false -and $Record.ApiAbiBaseline.CudevUpstreamMap.SelectedFamilyCount -eq 1 -and $Record.ApiAbiBaseline.CudevUpstreamMap.SelectedDeclarationCount -eq 0 -and $Record.ApiAbiBaseline.CudevUpstreamMap.ManagedPublicTypeAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudevUpstreamMap.ManagedPublicMemberAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudevUpstreamMap.NativeEntrypointAdditionCount -eq 0 -and $Record.ApiAbiBaseline.CudevUpstreamMap.ManagedEvidenceCount -eq 0 -and $Record.ApiAbiBaseline.CudevUpstreamMap.ExternalDataDependencyCount -eq 3 -and $Record.ApiAbiBaseline.CudevUpstreamMap.NegativeFixtureCount -eq 28 -and $Record.ApiAbiBaseline.CudevUpstreamMap.RepositoryWideParityClaimed -eq $false) -Issue "Final closeout Cudev partial source-map evidence drifted"
    $cudevSyntaxBinding = $Record.ApiAbiBaseline.CudevUpstreamMap.SourceCallableInventory
    Assert-True -List $List -Condition ($cudevSyntaxBinding.path -ceq 'compatibility/cudev-source-callables.json' -and $cudevSyntaxBinding.sha256 -ceq (Get-FileHash -LiteralPath (Join-Path $repo 'compatibility/cudev-source-callables.json') -Algorithm SHA256).Hash.ToLowerInvariant()) -Issue 'Final closeout Cudev source callable hash binding drifted'
    $cudevSyntaxCounts = @{ callableDeclarationCount = 5433; directCallableCount = 1096; macroGeneratedCallableCount = 4337; templateContextCallableCount = 1979; definitionCount = 5382; declarationOnlyCount = 51; declarationMacroDefinitionCount = 44; expandedMacroInvocationCount = 1088; nonCallableExpansionCount = 213; reconciledParserCallableCount = 110; declarationErrorCount = 0; bodyParseDiagnosticCount = 28 }
    foreach ($key in $cudevSyntaxCounts.Keys) { Assert-True -List $List -Condition ([int]$cudevSyntaxBinding.counts.$key -eq $cudevSyntaxCounts[$key]) -Issue "Final closeout Cudev source callable count drifted: $key" }
    $matlab = $Record.ApiAbiBaseline.MatlabUpstreamMap
    $matlabNumbers = @{ DeclarationCount = 190; CallableCount = 185; ClassCount = 5; EnumCount = 0; MetadataCount = 5; ImplementedCount = 0; MissingCount = 0; IntentionallyOmittedCount = 185; SourceHeaderCount = 4; CompatibilityHeaderCount = 12; ParserNameRepairCount = 14; InlineReconciliationCount = 2; ParserConfigurationProbeCount = 3; NoOpAssignmentDefinitionCount = 48; SelectedDeclarationCount = 0; ManagedPublicTypeAdditionCount = 0; ManagedPublicMemberAdditionCount = 0; NativeEntrypointAdditionCount = 0; ManagedEvidenceCount = 0; ExternalDataDependencyCount = 3; NegativeFixtureCount = 36 }
    foreach ($key in $matlabNumbers.Keys) { Assert-True -List $List -Condition ([int]$matlab.$key -eq $matlabNumbers[$key]) -Issue "Final closeout MATLAB count drifted: $key" }
    Assert-True -List $List -Condition ($matlab.Sha256 -ceq '2a603a38769e3952ce74646b74c2fb8a86f06f421169b97f9aed4c9382533592' -and $matlab.RawSha256 -ceq (Get-FileHash -LiteralPath (Join-Path $repo 'compatibility/matlab-upstream-raw.json') -Algorithm SHA256).Hash.ToLowerInvariant() -and $matlab.SourceInventoryPath -ceq 'compatibility/matlab-source-reviewed-extensions.json' -and $matlab.SourceInventorySha256 -ceq (Get-FileHash -LiteralPath (Join-Path $repo 'compatibility/matlab-source-reviewed-extensions.json') -Algorithm SHA256).Hash.ToLowerInvariant()) -Issue 'Final closeout MATLAB source-map hashes drifted'
    Assert-True -List $List -Condition ($matlab.ParserMode -ceq 'non-wrapper-non-template-subset' -and $matlab.ModuleBuildCondition -ceq 'MATLAB_FOUND_AND_PYTHON_AND_JINJA2_AND_MATCHING_BITNESS_AND_MEX_PROBES_AND_NOT_ANDROID_APPLE_FRAMEWORK' -and $matlab.CoverageStatus -ceq 'parser-subset-with-expanded-source-callable-inventory' -and $matlab.SourceInventoryCounts.templatesCount -eq 38 -and $matlab.SourceInventoryCounts.conditionalDirectivesCount -eq 22 -and $matlab.SourceInventoryCounts.templateKindCounts.'class-template' -eq 15 -and $matlab.SourceInventoryCounts.templateKindCounts.'function-template' -eq 22 -and $matlab.SourceInventoryCounts.templateKindCounts.'alias-template' -eq 1 -and $matlab.CompleteCallableCoverageClaimed -eq $false -and $matlab.MatlabExecutionVerified -eq $false -and $matlab.GeneratedBindingSurfaceIncluded -eq $false -and $matlab.RepositoryWideParityClaimed -eq $false) -Issue 'Final closeout MATLAB partial scope/runtime boundary drifted'
    $matlabSyntax = $matlab.SourceCallableInventory
    Assert-True -List $List -Condition ($matlabSyntax.path -ceq 'compatibility/matlab-source-callables.json' -and $matlabSyntax.sha256 -ceq (Get-FileHash -LiteralPath (Join-Path $repo 'compatibility/matlab-source-callables.json') -Algorithm SHA256).Hash.ToLowerInvariant()) -Issue 'Final closeout MATLAB source callable hash binding drifted'
    $matlabSyntaxCounts = @{ callableDeclarationCount = 242; directCallableCount = 242; templateContextCallableCount = 39; definitionCount = 238; declarationOnlyCount = 4; friendFunctionCount = 1; constructorInitializerCount = 10; conditionalScopeBoundaryCount = 1; reconciledParserCallableCount = 185; declarationErrorCount = 0; bodyParseDiagnosticCount = 1 }
    foreach ($key in $matlabSyntaxCounts.Keys) { Assert-True -List $List -Condition ([int]$matlabSyntax.counts.$key -eq $matlabSyntaxCounts[$key]) -Issue "Final closeout MATLAB source callable count drifted: $key" }
    $expectedEvidence = @(Get-ExpectedEvidencePaths)
    $actualEvidence = @($Record.EvidenceReferences | ForEach-Object { [string]$_.Path })
    $sortedEvidence = @(Get-OrdinalSorted -Values $actualEvidence)
    Assert-True -List $List -Condition (($actualEvidence -join "`n") -ceq ($sortedEvidence -join "`n") -and ($actualEvidence -join "`n") -eq ($expectedEvidence -join "`n")) -Issue "Final closeout evidence references are missing, reordered, or unexpected"
    Assert-True -List $List -Condition ($actualEvidence.Count -eq @($actualEvidence | Sort-Object -Unique).Count) -Issue "Final closeout evidence references must be unique"
    foreach ($evidence in $Record.EvidenceReferences) {
        $path = Join-Path $repo ($evidence.Path -replace '/', [IO.Path]::DirectorySeparatorChar)
        Assert-True -List $List -Condition (Test-Path -LiteralPath $path -PathType Leaf) -Issue "Final closeout evidence file is missing" -Text $evidence.Path
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $logicalEvidence = Get-LogicalFileEvidence -Path $path
            Assert-True -List $List -Condition ($evidence.Sha256 -eq $logicalEvidence.Sha256 -and [int]$evidence.Length -eq $logicalEvidence.Length) -Issue "Final closeout evidence hash or length drifted" -Text $evidence.Path
        }
    }

    $expectedChecks = @("actionlint-1.7.12", "api-abi-baseline", "docfx-2.78.5", "git-diff-check", "repository-powershell-ast", "workflow-bash-syntax", "workflow-powershell-syntax")
    $sdkPolicyValid = ($Record.LocalValidation.SdkPolicy -eq ".NET 10 (any installed feature band)") -or ($Record.LocalValidation.ExactSdk -match '^10\.0\.\d+$')
    $guardCount = [regex]::Matches([IO.File]::ReadAllText((Join-Path $repo 'scripts/Test-ProjectInvariants.ps1')), '(?m)^\s+Name = "[^"]+"\s*$').Count
    Assert-True -List $List -Condition ($Record.LocalValidation.Status -eq "locally-validated" -and $Record.LocalValidation.InvariantGuardCount -eq $guardCount -and $sdkPolicyValid -and -not [bool]$Record.LocalValidation.PublicationAllowed -and (@($Record.LocalValidation.RequiredChecks) -join ",") -eq ($expectedChecks -join ",")) -Issue "Final closeout local validation state or check list drifted"
    Assert-True -List $List -Condition ($Record.Signing.Status -eq "repository-signing-pending" -and $Record.Signing.Strategy -eq "nuget.org-repository-signing" -and $Record.Signing.NormalizedInputRequired -and -not [bool]$Record.Signing.AuthorCertificateRequired -and -not [bool]$Record.Signing.PrivateKeyRequired -and -not [bool]$Record.Signing.PrivateKeyMaterialPresent -and $Record.Signing.ServiceIndex -eq "https://api.nuget.org/v3/index.json" -and $Record.Signing.ExpectedSignatureType -eq "Repository" -and $Record.Signing.ExpectedOwner -eq "GuojinYan" -and $Record.Signing.VerificationScript -eq "scripts/Test-NuGetRepositorySignedPackage.ps1" -and $Record.Signing.Verification -eq "post-publication-required") -Issue "Final closeout repository-signing state drifted"
    Assert-True -List $List -Condition ($Record.Sbom.Status -eq "not-ready" -and $Record.Sbom.Format -eq "SPDX-2.3" -and $Record.Sbom.Generator -eq "scripts/New-ReleasePackageSbom.ps1" -and $Record.Sbom.Guard -eq "scripts/Test-ReleasePackageSbom.ps1" -and [bool]$Record.Sbom.Deterministic -and -not [bool]$Record.Sbom.FinalCandidateDocumentGenerated -and $Record.Sbom.Verification -eq "generator-verified-final-candidate-not-generated") -Issue "Final closeout SBOM state must retain a verified generator without claiming final-candidate output"
    Assert-True -List $List -Condition ($Record.Approval.Status -eq "not-approved" -and $Record.Approval.Reviewer -eq "automated-local-preflight" -and $Record.Approval.Approver -eq "unassigned" -and $Record.Approval.EvidenceKind -eq "local-source-and-offline-fixture" -and -not [bool]$Record.Approval.RemoteMutationAllowed) -Issue "Final closeout approval state drifted"

    $expectedMethods = @("GET", "HEAD")
    Assert-True -List $List -Condition ($Record.PublicFeed.Mode -eq "read-only" -and $Record.PublicFeed.ServiceIndex -eq "https://api.nuget.org/v3/index.json" -and $Record.PublicFeed.GitHubPackagesServiceIndex -eq "https://nuget.pkg.github.com/guojin-yan/index.json" -and $Record.PublicFeed.GitHubPackagesRepository -eq "guojin-yan/OpenCV-CSharp-API" -and $Record.PublicFeed.RequiredPublicVisibility -eq "public" -and [int]$Record.PublicFeed.RequiredFeedCount -eq 2) -Issue "Final closeout dual public-feed boundary drifted"
    Assert-True -List $List -Condition ($Record.PublicFeed.CandidatePackage -eq "https://api.nuget.org/v3-flatcontainer/jyppx.opencv.csharp.api/5.1.0/jyppx.opencv.csharp.api.5.1.0.nupkg") -Issue "Final closeout public-feed candidate URL drifted" -Text $Record.PublicFeed.CandidatePackage
    Assert-True -List $List -Condition ((@($Record.PublicFeed.Methods) -join ",") -eq ($expectedMethods -join ",")) -Issue "Final closeout public-feed method list drifted"
    Assert-True -List $List -Condition (-not [bool]$Record.PublicFeed.Mutable -and $Record.PublicFeed.CandidateStatus -eq "not-published" -and -not [bool]$Record.PublicFeed.UploadAttempted) -Issue "Final closeout public-feed state is not immutable and not-published"
    Assert-True -List $List -Condition ($Record.Rollback.Status -eq "not-published" -and -not [bool]$Record.Rollback.PackageRemovalRequired -and $Record.ReleaseApproval.Status -eq "not-approved" -and -not [bool]$Record.ReleaseApproval.ReleaseReady -and $Record.ReleaseApproval.PublicationDecision -eq "do-not-publish") -Issue "Final closeout rollback or publication decision drifted"
    Assert-True -List $List -Condition (-not [bool]$Record.PrivateKeyMaterialPresent -and -not [bool]$Record.SecretMaterialPresent -and [bool]$Record.Deterministic) -Issue "Final closeout must exclude secrets and remain deterministic"

    $revision = $Record.RevisionValidation
    $mutationReceipt = Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/codec/codec-native-mutation-5.1.0-evidence.json')
    Assert-True -List $List -Condition ($revision.CurrentCodecNativeMutation51Evidence.Path -ceq 'packaging/codec/codec-native-mutation-5.1.0-evidence.json' -and
        $revision.CurrentCodecNativeMutation51Evidence.Sha256 -ceq $mutationReceipt.Sha256 -and
        $revision.CurrentCodecNativeMutation51Evidence.Length -eq $mutationReceipt.Length -and
        ($revision.CurrentCodecNativeMutation51Matrix -join '|') -ceq 'full/net8.0|full/net10.0|mini/net8.0|mini/net10.0' -and
        $revision.CurrentCodecNativeMutation51Validated -is [bool] -and $revision.CurrentCodecNativeMutation51Validated -and
        $revision.CurrentCodecNativeMutation51CoverageGuided -is [bool] -and -not $revision.CurrentCodecNativeMutation51CoverageGuided -and
        $revision.CurrentCodecNativeMutation51NightlyRunnerValidated -is [bool] -and -not $revision.CurrentCodecNativeMutation51NightlyRunnerValidated) -Issue 'Final closeout OpenCV 5.1 native mutation evidence scope drifted'
    $fuzzerEvidencePath = Join-Path $repo 'packaging/codec/codec-native-libfuzzer-5.1.0-evidence.json'
    $fuzzerEvidenceExists = Test-Path -LiteralPath $fuzzerEvidencePath -PathType Leaf
    $fuzzerEvidenceValid = $false
    if ($fuzzerEvidenceExists) {
        & (Join-Path $repo 'scripts/Test-CodecNativeLibfuzzerEvidence.ps1') -RepositoryRoot $repo
        $fuzzerEvidenceValid = $LASTEXITCODE -eq 0
        $fuzzerFileEvidence = Get-LogicalFileEvidence -Path $fuzzerEvidencePath
    }
    Assert-True -List $List -Condition ($revision.CurrentCodecNativeLibFuzzerCoverageGuidedImplemented -is [bool] -and $revision.CurrentCodecNativeLibFuzzerCoverageGuidedImplemented -and
        $revision.CurrentCodecNativeLibFuzzerNightlyWorkflowImplemented -is [bool] -and $revision.CurrentCodecNativeLibFuzzerNightlyWorkflowImplemented -and
        $revision.CurrentCodecNativeLibFuzzerNightlyValidated -is [bool] -and [bool]$revision.CurrentCodecNativeLibFuzzerNightlyValidated -eq $fuzzerEvidenceValid -and
        (($fuzzerEvidenceExists -and $revision.CurrentCodecNativeLibFuzzerEvidence.Path -ceq 'packaging/codec/codec-native-libfuzzer-5.1.0-evidence.json' -and
          $revision.CurrentCodecNativeLibFuzzerEvidence.Sha256 -ceq $fuzzerFileEvidence.Sha256 -and
          $revision.CurrentCodecNativeLibFuzzerEvidence.Length -eq $fuzzerFileEvidence.Length) -or
         (-not $fuzzerEvidenceExists -and $null -eq $revision.CurrentCodecNativeLibFuzzerEvidence))) -Issue 'Final closeout OpenCV 5.1 native libFuzzer workflow/receipt scope drifted'
    Assert-True -List $List -Condition ($revision.CurrentLibPng51ReviewEvidence.Path -ceq 'packaging/release/opencv-5.1.0-libpng-review-evidence.json' -and
        $revision.CurrentLibPng51ReviewEvidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-libpng-review-evidence.json')).Sha256 -and
        $revision.CurrentLibPng51DefaultRuntimeEvidence.Path -ceq 'packaging/release/opencv-5.1.0-libpng-default-runtime-evidence.json' -and
        $revision.CurrentLibPng51DefaultRuntimeEvidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-libpng-default-runtime-evidence.json')).Sha256 -and
        $revision.CurrentLibPng51IsolatedLibraryControlsValidated -and $revision.CurrentLibPng51ProductionDefaultIntegrated -and
        $revision.CurrentLibPng51RuntimePackagesRebuilt -and $revision.CurrentLibPng51LocalCandidatePackageCount -eq 4 -and
        $revision.CurrentLibPng51LocalPackageConsumerRuns -eq 8 -and $revision.CurrentLibPng51HostedRuntimeFixValidated -and
        $revision.CurrentLibPng51HostedX64Evidence.Path -ceq 'packaging/release/opencv-5.1.0-hosted-libpng-x64-evidence.json' -and
        $revision.CurrentLibPng51HostedX64Evidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-hosted-libpng-x64-evidence.json')).Sha256 -and
        $revision.CurrentLibPng51HostedX64ManagedExecutions -eq 4 -and $revision.CurrentLibPng51HostedX64AotExecutions -eq 2 -and
        $revision.CurrentLibPng51HostedX64ExecutedSource -ceq '2b3942afbf7da13bb6526cd9146699acc734bf64' -and
        -not $revision.CurrentLibPng51HostedX64StaticLibraryControlMeasured -and
        -not $revision.CurrentLibPng51HistoricalPackagesRemediated -and -not $revision.CurrentLibPng51AllRidsRemediated -and
        -not $revision.CurrentLibPng51ManagedExploitabilityDemonstrated -and
        -not $revision.CurrentLibPng51AllComponentsReviewed) -Issue 'Final closeout libpng isolated review scope drifted'
    Assert-True -List $List -Condition ($revision.CurrentTypedMat51PackageLifetimeEvidence.Path -ceq 'packaging/performance/typed-mat-package-lifetime-5.1.0.json' -and
        $revision.CurrentTypedMat51PackageLifetimeEvidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/performance/typed-mat-package-lifetime-5.1.0.json')).Sha256 -and
        ($revision.CurrentTypedMat51NativeVerifiedFrameworks -join '|') -ceq 'netcoreapp3.1|net5.0|net6.0|net7.0|net8.0|net9.0|net10.0' -and
        @($revision.CurrentTypedMat51CompileOnlyFrameworks).Count -eq 0 -and -not $revision.CurrentTypedMat51StablePromotionAllowed -and
        -not $revision.CurrentTypedMat51CrossRidExecutionClaimed -and -not $revision.CurrentTypedMat51EolSupportAdded) -Issue 'Final closeout Typed Mat package lifetime scope drifted'
    Assert-True -List $List -Condition ($revision.LocalBuildRid -ceq 'win-x64' -and $revision.HistoricalUpstreamMapRevision -ceq '5.0.0' -and $revision.HistoricalSupportEvidenceRevision -ceq '5.0.0' -and -not $revision.CurrentRevisionMultiRidValidated -and -not $revision.CurrentRevisionUpstreamParityClaimed) -Issue 'Final closeout 5.1 revision evidence boundary drifted'
    $currentBuildHash = (Get-FileHash -LiteralPath (Join-Path $repo 'packaging/runtime/opencv-5.1.0-source-build-evidence.json') -Algorithm SHA256).Hash.ToLowerInvariant()
    $currentPackageConsumerHash = (Get-FileHash -LiteralPath (Join-Path $repo 'packaging/runtime/opencv-5.1.0-package-consumer-evidence.json') -Algorithm SHA256).Hash.ToLowerInvariant()
    $currentPackagePeClosureHash = (Get-FileHash -LiteralPath (Join-Path $repo 'packaging/runtime/opencv-5.1.0-package-pe-closure-evidence.json') -Algorithm SHA256).Hash.ToLowerInvariant()
    Assert-True -List $List -Condition ($revision.Complete173SourceValidationEvidence.Path -ceq 'packaging/release/opencv-5.1.0-final173-source-validation-evidence.json' -and
        $revision.Complete173SourceValidationEvidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-final173-source-validation-evidence.json')).Sha256 -and
        $revision.Complete173ExecutedSourceCommit -ceq '1823fc4c73f71821b03478a787c05601310a45da' -and
        $revision.Complete173ExecutedSourceTree -ceq 'a08c05ed37b6331c43b2c4ea8037b2a7bdb2ed2a' -and
        $revision.Complete173GuardsPerPlatform -eq 173 -and ($revision.Complete173Platforms -join '|') -ceq 'windows|linux' -and
        -not $revision.LaterRevisionComplete173Claimed -and -not $revision.Complete173PublicationAllowed) -Issue 'Final closeout complete 173 source execution boundary drifted'
    $currentPerformanceHash = (Get-FileHash -LiteralPath (Join-Path $repo 'packaging/performance/perf-001-5.1.0-baseline.json') -Algorithm SHA256).Hash.ToLowerInvariant()
    $currentLinuxHash = (Get-FileHash -LiteralPath (Join-Path $repo 'packaging/runtime/opencv-5.1.0-local-linux-preview-evidence.json') -Algorithm SHA256).Hash.ToLowerInvariant()
    Assert-True -List $List -Condition ($revision.CurrentLocalLinux51Preview.Path -ceq 'packaging/runtime/opencv-5.1.0-local-linux-preview-evidence.json' -and
        $revision.CurrentLocalLinux51Preview.Sha256 -ceq $currentLinuxHash -and $revision.CurrentLocalLinux51PreviewValidated -and
        -not $revision.CurrentLinux51ThreeDistroGateComplete) -Issue 'Final closeout local Linux 5.1 preview scope drifted'
    $currentElfWorkflowHash = (Get-FileHash -LiteralPath (Join-Path $repo 'packaging/runtime/opencv-5.1.0-elf-workflow-evidence.json') -Algorithm SHA256).Hash.ToLowerInvariant()
    Assert-True -List $List -Condition ($revision.CurrentElfWorkflowEvidence.Path -ceq 'packaging/runtime/opencv-5.1.0-elf-workflow-evidence.json' -and
        $revision.CurrentElfWorkflowEvidence.Sha256 -ceq $currentElfWorkflowHash -and $revision.CurrentElfWorkflowEvidenceValidated -and
        -not $revision.CurrentLinux51ThreeDistroGateComplete) -Issue 'Final closeout local Linux ELF workflow audit scope drifted'
    $currentDistroConsumerHash = (Get-FileHash -LiteralPath (Join-Path $repo 'packaging/runtime/opencv-5.1.0-local-linux-distro-consumer-evidence.json') -Algorithm SHA256).Hash.ToLowerInvariant()
    Assert-True -List $List -Condition ($revision.CurrentLocalLinux51DistroConsumerEvidence.Path -ceq 'packaging/runtime/opencv-5.1.0-local-linux-distro-consumer-evidence.json' -and
        $revision.CurrentLocalLinux51DistroConsumerEvidence.Sha256 -ceq $currentDistroConsumerHash -and $revision.CurrentLocalLinux51ThreeDistroConsumersValidated -and
        -not $revision.CurrentLinux51ThreeDistroGateComplete) -Issue 'Final closeout local three-distro consumers must retain the pending hosted/release gate'
    $currentModuleConsumerHash = (Get-FileHash -LiteralPath (Join-Path $repo 'packaging/runtime/opencv-5.1.0-local-linux-module-consumer-evidence.json') -Algorithm SHA256).Hash.ToLowerInvariant()
    Assert-True -List $List -Condition ($revision.CurrentLocalLinux51ModuleConsumerEvidence.Path -ceq 'packaging/runtime/opencv-5.1.0-local-linux-module-consumer-evidence.json' -and
        $revision.CurrentLocalLinux51ModuleConsumerEvidence.Sha256 -ceq $currentModuleConsumerHash -and $revision.CurrentLocalLinux51VideoOnnxConsumersValidated -and
        -not $revision.CurrentLinux51ThreeDistroGateComplete) -Issue 'Final closeout local VideoIO/ONNX consumers must retain the pending hosted/release gate'
    $currentAotHash = (Get-FileHash -LiteralPath (Join-Path $repo 'packaging/runtime/opencv-5.1.0-local-linux-aot-evidence.json') -Algorithm SHA256).Hash.ToLowerInvariant()
    Assert-True -List $List -Condition ($revision.CurrentLocalLinux51AotEvidence.Path -ceq 'packaging/runtime/opencv-5.1.0-local-linux-aot-evidence.json' -and
        $revision.CurrentLocalLinux51AotEvidence.Sha256 -ceq $currentAotHash -and $revision.CurrentLocalLinux51AotConsumersValidated -and
        -not $revision.CurrentLinux51ThreeDistroGateComplete) -Issue 'Final closeout Linux NativeAOT consumers must retain the pending hosted/release gate'
    $currentHostedAotHash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/runtime/opencv-5.1.0-hosted-linux-aot-evidence.json')).Sha256
    Assert-True -List $List -Condition ($revision.CurrentHostedLinux51AotEvidence.Path -ceq 'packaging/runtime/opencv-5.1.0-hosted-linux-aot-evidence.json' -and
        $revision.CurrentHostedLinux51AotEvidence.Sha256 -ceq $currentHostedAotHash -and $revision.CurrentHostedLinux51AotConsumersValidated -and
        -not $revision.CurrentHostedLinux51AotActiveIdentityPromoted -and -not $revision.CurrentLinux51ThreeDistroGateComplete) -Issue 'Final closeout hosted Linux NativeAOT must retain promotion and final release gates'
    $currentHostedWindowsArm64Hash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/runtime/opencv-5.1.0-hosted-windows-arm64-evidence.json')).Sha256
    Assert-True -List $List -Condition ($revision.CurrentHostedWindowsArm6451Evidence.Path -ceq 'packaging/runtime/opencv-5.1.0-hosted-windows-arm64-evidence.json' -and
        $revision.CurrentHostedWindowsArm6451Evidence.Sha256 -ceq $currentHostedWindowsArm64Hash -and $revision.CurrentHostedWindowsArm6451ConsumersValidated -and
        -not $revision.CurrentHostedWindowsArm6451ActiveIdentityPromoted) -Issue 'Final closeout hosted Windows ARM64 must retain preview-only promotion gates'
    $currentHostedWindowsX86Hash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/runtime/opencv-5.1.0-hosted-windows-x86-evidence.json')).Sha256
    Assert-True -List $List -Condition ($revision.CurrentHostedWindowsX8651Evidence.Path -ceq 'packaging/runtime/opencv-5.1.0-hosted-windows-x86-evidence.json' -and
        $revision.CurrentHostedWindowsX8651Evidence.Sha256 -ceq $currentHostedWindowsX86Hash -and $revision.CurrentHostedWindowsX8651ConsumersValidated -and
        -not $revision.CurrentHostedWindowsX8651ActiveIdentityPromoted) -Issue 'Final closeout hosted Windows x86 must retain preview-only promotion gates'
    $currentHostedWindowsX64Hash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/runtime/opencv-5.1.0-hosted-windows-x64-evidence.json')).Sha256
    Assert-True -List $List -Condition ($revision.CurrentHostedWindowsX6451Evidence.Path -ceq 'packaging/runtime/opencv-5.1.0-hosted-windows-x64-evidence.json' -and
        $revision.CurrentHostedWindowsX6451Evidence.Sha256 -ceq $currentHostedWindowsX64Hash -and $revision.CurrentHostedWindowsX6451ConsumersValidated -and
        -not $revision.CurrentHostedWindowsX6451ActiveIdentityPromoted) -Issue 'Final closeout hosted Windows x64 must retain preview-only promotion gates'
    $hostedWindowsSbomHash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-hosted-windows-sbom-evidence.json')).Sha256
    Assert-True -List $List -Condition ($revision.CurrentHostedWindows51SbomEvidence.Path -ceq 'packaging/release/opencv-5.1.0-hosted-windows-sbom-evidence.json' -and
        $revision.CurrentHostedWindows51SbomEvidence.Sha256 -ceq $hostedWindowsSbomHash -and $revision.CurrentHostedWindows51PackageInventoryValidated -and
        -not $revision.CurrentHostedWindows51FinalSbomApproved) -Issue 'Final closeout hosted Windows SPDX inventory cannot imply final SBOM approval'
    $hostedWindowsSecuritySbomHash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-hosted-windows-security-sbom-evidence.json')).Sha256
    Assert-True -List $List -Condition ($revision.CurrentHostedWindows51SecuritySbomEvidence.Path -ceq 'packaging/release/opencv-5.1.0-hosted-windows-security-sbom-evidence.json' -and
        $revision.CurrentHostedWindows51SecuritySbomEvidence.Sha256 -ceq $hostedWindowsSecuritySbomHash -and $revision.CurrentHostedWindows51SecurityPackageInventoryValidated -and
        -not $revision.CurrentHostedWindows51SecurityFinalSbomApproved) -Issue 'Final closeout Windows security SPDX binding and final approval boundary drifted'
    $hostedWindowsBuildInputHash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-windows-build-inputs-evidence.json')).Sha256
    Assert-True -List $List -Condition ($revision.CurrentHostedWindows51BuildInputEvidence.Path -ceq 'packaging/release/opencv-5.1.0-windows-build-inputs-evidence.json' -and
        $revision.CurrentHostedWindows51BuildInputEvidence.Sha256 -ceq $hostedWindowsBuildInputHash -and $revision.CurrentHostedWindows51BuildInputsValidated -and
        -not $revision.CurrentHostedWindows51ComponentAttributionComplete) -Issue 'Final closeout MSVC input retention cannot imply complete component attribution'
    $currentHeadlessHash = (Get-FileHash -LiteralPath (Join-Path $repo 'packaging/runtime/opencv-5.1.0-local-linux-headless-evidence.json') -Algorithm SHA256).Hash.ToLowerInvariant()
    $windowsComponentInputHash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-windows-components-evidence.json')).Sha256
    Assert-True -List $List -Condition ($revision.CurrentWindows51ComponentInputEvidence.Path -ceq 'packaging/release/opencv-5.1.0-windows-components-evidence.json' -and
        $revision.CurrentWindows51ComponentInputEvidence.Sha256 -ceq $windowsComponentInputHash -and $revision.CurrentWindows51ComponentInputsValidated -and
        -not $revision.CurrentWindows51FinalComponentAttributionComplete) -Issue 'Final closeout component input graph cannot imply selected member attribution'
    $windowsNoticeHash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-windows-thirdparty-evidence.json')).Sha256
    Assert-True -List $List -Condition ($revision.CurrentWindows51NoticeSupplementEvidence.Path -ceq 'packaging/release/opencv-5.1.0-windows-thirdparty-evidence.json' -and
        $revision.CurrentWindows51NoticeSupplementEvidence.Sha256 -ceq $windowsNoticeHash -and $revision.CurrentWindows51NoticeSupplementConsumersValidated -and
        -not $revision.CurrentWindows51NoticeSupplementReleaseApproved) -Issue 'Final closeout Windows notice supplements cannot imply release approval'
    Assert-True -List $List -Condition ($revision.CurrentLocalLinux51HeadlessEvidence.Path -ceq 'packaging/runtime/opencv-5.1.0-local-linux-headless-evidence.json' -and
        $revision.CurrentLocalLinux51HeadlessEvidence.Sha256 -ceq $currentHeadlessHash -and $revision.CurrentLocalLinux51HeadlessCandidatesValidated -and
        -not $revision.CurrentHeadlessActiveIdentityPromoted -and -not $revision.CurrentLinux51ThreeDistroGateComplete) -Issue 'Final closeout headless candidates must retain the pending active-identity/hosted/release gates'
    $currentThirdPartyHash = (Get-FileHash -LiteralPath (Join-Path $repo 'packaging/release/opencv-5.1.0-linux-thirdparty-evidence.json') -Algorithm SHA256).Hash.ToLowerInvariant()
    Assert-True -List $List -Condition ($revision.CurrentLocalLinux51ThirdPartyEvidence.Path -ceq 'packaging/release/opencv-5.1.0-linux-thirdparty-evidence.json' -and
        $revision.CurrentLocalLinux51ThirdPartyEvidence.Sha256 -ceq $currentThirdPartyHash -and $revision.CurrentLocalLinux51ThirdPartyCandidatesValidated -and
        -not $revision.CurrentCompleteSourceLicenseReviewClaimed -and -not $revision.CurrentHeadlessActiveIdentityPromoted -and
        -not $revision.CurrentLinux51ThreeDistroGateComplete) -Issue 'Final closeout third-party supplement must retain the pending complete-source/hosted/release gates'
    $currentFedoraHash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/runtime/opencv-5.1.0-local-fedora44-evidence.json')).Sha256
    Assert-True -List $List -Condition ($revision.CurrentLocalFedora51Evidence.Path -ceq 'packaging/runtime/opencv-5.1.0-local-fedora44-evidence.json' -and
        $revision.CurrentLocalFedora51Evidence.Sha256 -ceq $currentFedoraHash -and $revision.CurrentLocalFedora51ProducerAndConsumersValidated -and
        -not $revision.CurrentFedora44ActiveIdentityPromoted -and -not $revision.CurrentLinux51ThreeDistroGateComplete) -Issue 'Final closeout Fedora local build evidence must retain hosted and active identity gates'
    $currentHostedLifecycleHash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/runtime/opencv-5.1.0-hosted-lifecycle-evidence.json')).Sha256
    Assert-True -List $List -Condition ($revision.CurrentHostedLifecycle51Evidence.Path -ceq 'packaging/runtime/opencv-5.1.0-hosted-lifecycle-evidence.json' -and
        $revision.CurrentHostedLifecycle51Evidence.Sha256 -ceq $currentHostedLifecycleHash -and $revision.CurrentHostedLifecycle51ProducerPackageConsumersValidated -and
        -not $revision.CurrentLifecycle51ActiveIdentitiesPromoted -and -not $revision.CurrentLinux51ThreeDistroGateComplete) -Issue 'Final closeout hosted lifecycle candidates must retain promotion and final release gates'
    $currentHostedX64Hash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/runtime/opencv-5.1.0-hosted-x64-preview-evidence.json')).Sha256
    Assert-True -List $List -Condition ($revision.CurrentHostedX64Preview51Evidence.Path -ceq 'packaging/runtime/opencv-5.1.0-hosted-x64-preview-evidence.json' -and
        $revision.CurrentHostedX64Preview51Evidence.Sha256 -ceq $currentHostedX64Hash -and $revision.CurrentHostedX64Preview51ProducerPackageConsumersValidated -and
        -not $revision.CurrentX64Preview51ActiveIdentityPromoted -and -not $revision.CurrentLinux51ThreeDistroGateComplete) -Issue 'Final closeout hosted x64 preview must retain promotion and final release gates'
    $currentHostedArm64Hash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/runtime/opencv-5.1.0-hosted-arm64-preview-evidence.json')).Sha256
    Assert-True -List $List -Condition ($revision.CurrentHostedArm64Preview51Evidence.Path -ceq 'packaging/runtime/opencv-5.1.0-hosted-arm64-preview-evidence.json' -and
        $revision.CurrentHostedArm64Preview51Evidence.Sha256 -ceq $currentHostedArm64Hash -and $revision.CurrentHostedArm64Preview51ProducerPackageConsumersValidated -and
        -not $revision.CurrentArm64Preview51ActiveIdentityPromoted -and -not $revision.CurrentLinux51ThreeDistroGateComplete) -Issue 'Final closeout hosted ARM64 preview must retain promotion and final release gates'
    Assert-True -List $List -Condition ($revision.CurrentPerformance51Baseline.Path -ceq 'packaging/performance/perf-001-5.1.0-baseline.json' -and
        $revision.CurrentPerformance51Baseline.Sha256 -ceq $currentPerformanceHash -and $revision.HistoricalPerformanceRevision -ceq '5.0.0' -and
        -not $revision.CurrentPerformanceHistoricalComparisonClaimed) -Issue 'Final closeout 5.1 performance measurement boundary drifted'
    Assert-True -List $List -Condition ($revision.CurrentJp2Icc51Evidence.Path -ceq 'packaging/codec/jp2-icc-5.1.0-evidence.json' -and
        $revision.CurrentJp2Icc51Evidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/codec/jp2-icc-5.1.0-evidence.json')).Sha256 -and
        $revision.CurrentJp2Icc51ManagedValidated -and -not $revision.CurrentJp2Icc51NativeRebuilt -and
        -not $revision.CurrentJp2Icc51CompleteMetadataValidated) -Issue 'Final closeout JP2 ICC managed admission scope drifted'
    $segmentationScopeProperty = $revision.PSObject.Properties['CurrentDnnSegmentation51']
    $segmentationScope = if ($null -eq $segmentationScopeProperty) { $null } else { $segmentationScopeProperty.Value }
    foreach ($issue in @(Get-DnnSegmentation51CloseoutIssues -Scope $segmentationScope -RepositoryRoot $repo)) {
        Add-Violation -List $List -Issue $issue
    }
    $detectionScopeProperty = $revision.PSObject.Properties['CurrentDnnDetection51']
    $detectionScope = if ($null -eq $detectionScopeProperty) { $null } else { $detectionScopeProperty.Value }
    foreach ($issue in @(Get-DnnDetection51CloseoutIssues -Scope $detectionScope -RepositoryRoot $repo)) {
        Add-Violation -List $List -Issue $issue
    }
    $classificationScopeProperty = $revision.PSObject.Properties['CurrentDnnClassification51']
    $classificationScope = if ($null -eq $classificationScopeProperty) { $null } else { $classificationScopeProperty.Value }
    foreach ($issue in @(Get-DnnClassification51CloseoutIssues -Scope $classificationScope -RepositoryRoot $repo)) {
        Add-Violation -List $List -Issue $issue
    }
    Assert-True -List $List -Condition ($revision.CurrentAsyncLinux51Evidence.Path -ceq 'packaging/video/async-linux-5.1.0-evidence.json' -and
        $revision.CurrentAsyncLinux51Evidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/video/async-linux-5.1.0-evidence.json')).Sha256 -and
        $revision.CurrentAsyncLinux51NativeExecutionValidated -and -not $revision.CurrentAsyncLinux51ManagedPackageRebuilt -and
        -not $revision.CurrentAsyncLinux51NativeRebuilt -and -not $revision.CurrentAsyncLinux51StableApiPromoted -and
        -not $revision.CurrentAsyncLinux51ProducerIsolationClaimed) -Issue 'Final closeout Linux async native execution scope drifted'
    Assert-True -List $List -Condition ($revision.CurrentAsyncPublic51Evidence.Path -ceq 'packaging/video/async-public-5.1.0-evidence.json' -and
        $revision.CurrentAsyncPublic51Evidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/video/async-public-5.1.0-evidence.json')).Sha256 -and
        $revision.CurrentAsyncPublic51PreviewValidated -and -not $revision.CurrentAsyncPublic51StableApiPromoted -and
        -not $revision.CurrentAsyncPublic51NativeRebuilt -and -not $revision.CurrentAsyncPublic51NativeReadInterruptibilityProven) -Issue 'Final closeout public async file preview scope drifted'
    Assert-True -List $List -Condition ($revision.CurrentAsyncQueue51Evidence.Path -ceq 'packaging/video/async-queue-5.1.0-evidence.json' -and
        $revision.CurrentAsyncQueue51Evidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/video/async-queue-5.1.0-evidence.json')).Sha256 -and
        $revision.CurrentAsyncQueue51InternalSerializationValidated -and -not $revision.CurrentAsyncQueue51PublicApiPromoted -and
        -not $revision.CurrentAsyncQueue51NativeRebuilt) -Issue 'Final closeout internal async queue serialization scope drifted'
    Assert-True -List $List -Condition ($revision.CurrentAsyncFile51Evidence.Path -ceq 'packaging/video/async-file-5.1.0-evidence.json' -and
        $revision.CurrentAsyncFile51Evidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/video/async-file-5.1.0-evidence.json')).Sha256 -and
        $revision.CurrentAsyncFile51InternalPrototypeValidated -and -not $revision.CurrentAsyncFile51PublicApiPromoted -and
        -not $revision.CurrentAsyncFile51NativeReadInterruptibilityProven) -Issue 'Final closeout internal async file prototype scope drifted'
    Assert-True -List $List -Condition ($revision.CurrentTiffIcc51Evidence.Path -ceq 'packaging/codec/tiff-icc-5.1.0-evidence.json' -and
        $revision.CurrentTiffIcc51Evidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/codec/tiff-icc-5.1.0-evidence.json')).Sha256 -and
        $revision.CurrentTiffIcc51ManagedValidated -and -not $revision.CurrentTiffIcc51NativeRebuilt -and
        -not $revision.CurrentTiffIcc51CompleteMetadataValidated) -Issue 'Final closeout TIFF ICC managed admission scope drifted'
    Assert-True -List $List -Condition ($revision.CurrentAvifIcc51Evidence.Path -ceq 'packaging/codec/avif-icc-5.1.0-evidence.json' -and
        $revision.CurrentAvifIcc51Evidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/codec/avif-icc-5.1.0-evidence.json')).Sha256 -and
        $revision.CurrentAvifIcc51ManagedValidated -and -not $revision.CurrentAvifIcc51NativeValidated -and
        $revision.CurrentAvifIcc51OriginalNativeBuildPreserved) -Issue 'Final closeout AVIF ICC managed transition boundary drifted'
    Assert-True -List $List -Condition ($revision.CurrentAvifIcc51PerformanceBefore.Path -ceq 'packaging/performance/perf-001-avif-icc-5.1.0-before.json' -and
        $revision.CurrentAvifIcc51PerformanceBefore.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/performance/perf-001-avif-icc-5.1.0-before.json')).Sha256 -and
        $revision.CurrentAvifIcc51PerformanceAfter.Path -ceq 'packaging/performance/perf-001-avif-icc-5.1.0-after.json' -and
        $revision.CurrentAvifIcc51PerformanceAfter.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/performance/perf-001-avif-icc-5.1.0-after.json')).Sha256 -and
        $revision.CurrentAvifIcc51SameVersionPerformanceCompared) -Issue 'Final closeout AVIF ICC paired performance evidence drifted'
    $currentDnnHash = (Get-FileHash -LiteralPath (Join-Path $repo 'compatibility/opencv-5.1.0/dnn-upstream-summary.json') -Algorithm SHA256).Hash.ToLowerInvariant()
    Assert-True -List $List -Condition ($revision.CurrentDnnParserSlice.Path -ceq 'compatibility/opencv-5.1.0/dnn-upstream-summary.json' -and $revision.CurrentDnnParserSlice.Sha256 -ceq $currentDnnHash -and $revision.CurrentDnnParserDeclarationCount -eq 185 -and -not $revision.CurrentDnnCompleteCppParityClaimed -and $revision.HistoricalCatalogMapCount -eq 73) -Issue 'Final closeout 5.1 DNN parser refresh boundary drifted'
    $refresh51Path = Join-Path $repo 'compatibility/opencv-5.1.0/upstream-map-refresh-summary.json'
    $refresh51 = Get-Content -LiteralPath $refresh51Path -Raw | ConvertFrom-Json
    $refresh51Hash = (Get-FileHash -LiteralPath $refresh51Path -Algorithm SHA256).Hash.ToLowerInvariant()
    Assert-True -List $List -Condition ($revision.CurrentParserRefreshInventory.Path -ceq 'compatibility/opencv-5.1.0/upstream-map-refresh-summary.json' -and
        $revision.CurrentParserRefreshInventory.Sha256 -ceq $refresh51Hash -and $refresh51.refreshedParserSliceCount -eq 73 -and $refresh51.pendingCatalogMapCount -eq 0 -and
        (@($refresh51.slices.id) -join '|') -ceq 'alphamat|bgsegm|bioinspired|calib3d|cannops|ccalib|cnn_3dobj|core|cudaarithm|cudabgsegm|cudacodec|cudafeatures2d|cudafilters|cudaimgproc|cudalegacy|cudaobjdetect|cudaoptflow|cudastereo|cudawarping|cudev|cvv|datasets|dnn|dnn_objdetect|dnn_superres|dpm|face|fastcv|features|freetype|fuzzy|hdf|hfs|highgui|img_hash|imgcodecs|imgproc|intensity_transform|julia|line_descriptor|matlab|ml|objdetect|optflow|ovis|phase_unwrapping|photo|plot|ptcloud|quality|rapid|reg|rgbd|saliency|sfm|shape|signal|stitching|structured_light|superres|surface_matching|text|tracking|video|videoio|videostab|viz|wechat_qrcode|xfeatures2d|ximgproc|xobjdetect|xphoto|xstereo' -and -not $refresh51.repositoryWideUpstreamParityClaimed -and -not $refresh51.completeCppParityClaimed -and
        $revision.CurrentRevisionRefreshedParserSliceCount -eq $refresh51.refreshedParserSliceCount -and $revision.CurrentRevisionPendingCatalogMapCount -eq $refresh51.pendingCatalogMapCount) -Issue 'Final closeout 5.1 shared parser refresh boundary drifted'
    Assert-True -List $List -Condition ($revision.CurrentBuildEvidence.Path -ceq 'packaging/runtime/opencv-5.1.0-source-build-evidence.json' -and $revision.CurrentBuildEvidence.Sha256 -ceq $currentBuildHash) -Issue 'Final closeout 5.1 source build evidence drifted'
    Assert-True -List $List -Condition ($revision.CurrentPackageConsumer51Validated -eq $true -and $revision.CurrentPackageConsumerEvidence.Path -ceq 'packaging/runtime/opencv-5.1.0-package-consumer-evidence.json' -and $revision.CurrentPackageConsumerEvidence.Sha256 -ceq $currentPackageConsumerHash) -Issue 'Final closeout 5.1 package consumer evidence drifted'
    Assert-True -List $List -Condition ($revision.CurrentPackagePeClosure51Validated -eq $true -and $revision.CurrentPackagePeClosureEvidence.Path -ceq 'packaging/runtime/opencv-5.1.0-package-pe-closure-evidence.json' -and $revision.CurrentPackagePeClosureEvidence.Sha256 -ceq $currentPackagePeClosureHash) -Issue 'Final closeout 5.1 package PE closure evidence drifted'
    $expectedBlockers = @("android-arm-device-evidence","api-gap-implementation","macos-support-decision","opencv-5.1-evidence-refresh","protobuf-cve-2022-1941","publication-authorization","release-approval","repository-signing-verification","sbom-inputs")
    $actualBlockers = @($Record.ExternalBlockers | ForEach-Object { [string]$_.Id })
    Assert-True -List $List -Condition (($actualBlockers -join ",") -eq ($expectedBlockers -join ",")) -Issue "Final closeout blocker ledger is missing, reordered, or incomplete"
    foreach ($blocker in $Record.ExternalBlockers) {
        Assert-True -List $List -Condition (-not [string]::IsNullOrWhiteSpace([string]$blocker.Status) -and -not [string]::IsNullOrWhiteSpace([string]$blocker.Evidence)) -Issue "Final closeout blocker lacks status/evidence" -Text $blocker.Id
    }
    $protobufBlocker = @($Record.ExternalBlockers | Where-Object { $_.Id -eq "protobuf-cve-2022-1941" })
    Assert-True -List $List -Condition ($protobufBlocker.Count -eq 1 -and $protobufBlocker[0].Status -ceq "remediation-and-rebuild-required" -and $protobufBlocker[0].Evidence -ceq "Original Windows/Linux Protobuf 3.19.1 libraries reproduce CVE-2022-1941. Dedicated local Windows/Linux x64 Full/Mini security candidates now apply the reviewed upstream fix, pass 36 rebuilt-library cases, 12 native CTests and 8 package consumers. Default production source patching and pre-artifact source validation are integrated and verified on Windows/Linux. Windows x64 hosted Full/Mini security builds and six fresh-runner net8/net10/AOT consumers now pass; the exact hosted Full Protobuf library passes 18 fixed cases locally. Mini independently omits Protobuf. Windows ARM64 Full/Mini and x86 Full hosted security rebuilds now pass nine native CTests and eight fresh-runner package consumers; the two actual Full libraries pass 36 fixed cases on producers and 36 exact-binary replays on fresh runners. Linux x64 hosted security rebuild now passes six native CTests, twelve fresh Ubuntu 22.04/Debian 12/Fedora 44 net8/net10 package consumers, eighteen actual-library producer cases and fifty-four exact-binary replays. The exact Linux x64 security packages additionally pass two warning-free net10 NativeAOT publishes and six fresh Ubuntu 22.04/Debian 12/Fedora 44 executions without .NET, JIT or native compilers. The refreshed provenance-correct packages from run 46653336105 separately pass two warning-free NativeAOT publishes and six isolated executions. Linux ARM64 security rebuild run 46708166034 separately passes all 152 ordered invariants, six Full/Mini native CTests, eighteen actual-library producer cases, fifty-four exact-binary replays and twelve fresh Ubuntu 22.04/Debian 12/Fedora 44 net8/net10 package consumers. Mini shares the Full upstream installation. ARM64 security packages from run 46708166034 separately pass two warning-free native net10 NativeAOT publishes and six disconnected Ubuntu 22.04/Debian 12/Fedora 44 executions without .NET, JIT or native compilers. A separate local native Alpine 3.23 x64 Full security rebuild passes three native CTests, eighteen actual-library producer cases, eighteen exact-binary replays and two isolated net8/net10 package consumers. Its managed package retains fifteen TFMs and the runtime retains fifty-two musl native files. A supplemental Alpine Mini wrapper is built from a72083f against the retained remediated Full installation from 0511a20, without rebuilding upstream. Three Mini CTests, 527 exports, nineteen native files, two isolated net8/net10 package consumers and two disconnected reexecutions pass. Mini omits DNN and Protobuf. The exact original Alpine Full/Mini security packages additionally pass two warning-free native musl net10 NativeAOT publishes and two disconnected Alpine 3.23 x64 executions without .NET, JIT, native compilers, producer paths or loader overrides. The isolated candidate RID projection does not establish generic-musl compatibility. A separate native hosted Alpine 3.23 x64 security rebuild at run 46852665017 passes all 159 ordered invariants, six Full/Mini native CTests, eighteen actual-library producer cases, eighteen fresh-consumer replays, eighteen disconnected original-probe replays, four isolated net8/net10 package consumers and four disconnected exact-program reexecutions. The same run creates all three managed/Full/Mini packages; Mini shares the Full upstream installation. This hosted run does not establish NativeAOT or generic-musl compatibility. A separate native hosted Fedora 44 x64 security rebuild at run 47021153735 passes all 161 ordered invariants, six Full/Mini native CTests, eighteen actual-library producer cases, eighteen fresh-consumer replays, eighteen disconnected original-probe replays, four isolated net8/net10 package consumers and four disconnected exact-program reexecutions. The same run creates managed/Full/Mini packages; Mini shares the Full upstream installation. This Fedora run does not establish NativeAOT or generic glibc compatibility. Active support promotion remains unestablished. Other RIDs and their hosted security rebuilds remain pending; original packages remain unremediated. OpenCV ONNX/managed exploitability has not been demonstrated.") -Issue "Final closeout Protobuf remediation blocker drifted"
    $arm64AotHash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-hosted-linux-arm64-security-aot-evidence.json')).Sha256
    Assert-True -List $List -Condition ($revision.CurrentHostedLinux51Arm64SecurityAotWorkflowProvisioned -eq $true -and $revision.CurrentHostedLinux51Arm64SecurityAotValidated -eq $true -and $revision.CurrentHostedLinux51Arm64SecurityAotEvidence.Path -ceq 'packaging/release/opencv-5.1.0-hosted-linux-arm64-security-aot-evidence.json' -and $revision.CurrentHostedLinux51Arm64SecurityAotEvidence.Sha256 -ceq $arm64AotHash) -Issue "Final closeout ARM64 security AOT evidence binding differs"
    $protobufEvidence = Get-Content -LiteralPath (Join-Path $repo "packaging/release/opencv-5.1.0-protobuf-security-evidence.json") -Raw | ConvertFrom-Json
    $protobufHash = (Get-FileHash -LiteralPath (Join-Path $repo "packaging/release/opencv-5.1.0-protobuf-security-evidence.json") -Algorithm SHA256).Hash.ToLowerInvariant()
    Assert-True -List $List -Condition ($revision.CurrentProtobuf51SecurityReviewEvidence.Path -ceq "packaging/release/opencv-5.1.0-protobuf-security-evidence.json" -and $revision.CurrentProtobuf51SecurityReviewEvidence.Sha256 -ceq $protobufHash -and $revision.CurrentProtobuf51OriginalCandidateRemediated -eq $false -and $revision.CurrentProtobuf51ManagedExploitabilityDemonstrated -eq $false -and $protobufEvidence.status -ceq "library-vulnerability-confirmed-remediation-required" -and $protobufEvidence.limits.originalCandidateRemediated -eq $false) -Issue "Final closeout Protobuf review must preserve the unremediated candidate boundary"
    $androidBlocker = @($Record.ExternalBlockers | Where-Object { $_.Id -eq "android-arm-device-evidence" })
    $remediationHash = (Get-LogicalFileEvidence -Path (Join-Path $repo "packaging/release/opencv-5.1.0-protobuf-remediation-evidence.json")).Sha256
    Assert-True -List $List -Condition ($revision.CurrentProtobuf51RemediationEvidence.Path -ceq "packaging/release/opencv-5.1.0-protobuf-remediation-evidence.json" -and $revision.CurrentProtobuf51RemediationEvidence.Sha256 -ceq $remediationHash -and $revision.CurrentProtobuf51DedicatedX64CandidatesValidated -eq $true -and $revision.CurrentProtobuf51DefaultBuildFlowRemediated -eq $true -and $revision.CurrentProtobuf51AllRidsRemediated -eq $false) -Issue "Final closeout dedicated security rebuild and default flow must preserve remaining-RID boundaries"
    $defaultFlowHash = (Get-LogicalFileEvidence -Path (Join-Path $repo "packaging/release/opencv-5.1.0-default-patch-flow-evidence.json")).Sha256
    $windowsSecurityHash = (Get-LogicalFileEvidence -Path (Join-Path $repo "packaging/release/opencv-5.1.0-windows-security-evidence.json")).Sha256
    Assert-True -List $List -Condition ($revision.CurrentProtobuf51HostedWindowsArm64X86Validated -eq $true -and $revision.CurrentProtobuf51HostedWindowsArm64X86Evidence.Path -ceq "packaging/release/opencv-5.1.0-windows-security-evidence.json" -and $revision.CurrentProtobuf51HostedWindowsArm64X86Evidence.Sha256 -ceq $windowsSecurityHash) -Issue "Final closeout ARM64/x86 security evidence binding drifted"
    $linuxSecurityHash = (Get-LogicalFileEvidence -Path (Join-Path $repo "packaging/release/opencv-5.1.0-hosted-linux-security-evidence.json")).Sha256
    Assert-True -List $List -Condition ($revision.CurrentProtobuf51HostedLinuxX64Validated -eq $true -and $revision.CurrentProtobuf51HostedLinuxX64Evidence.Path -ceq "packaging/release/opencv-5.1.0-hosted-linux-security-evidence.json" -and $revision.CurrentProtobuf51HostedLinuxX64Evidence.Sha256 -ceq $linuxSecurityHash -and $revision.CurrentProtobuf51HostedLinuxSecurityAotValidated -eq $true) -Issue "Final closeout Linux x64 security evidence and AOT boundary drifted"
    $linuxSecurityAotHash = (Get-LogicalFileEvidence -Path (Join-Path $repo "packaging/release/opencv-5.1.0-hosted-linux-security-aot-evidence.json")).Sha256
    Assert-True -List $List -Condition ($revision.CurrentProtobuf51HostedLinuxSecurityAotEvidence.Path -ceq "packaging/release/opencv-5.1.0-hosted-linux-security-aot-evidence.json" -and $revision.CurrentProtobuf51HostedLinuxSecurityAotEvidence.Sha256 -ceq $linuxSecurityAotHash) -Issue "Final closeout Linux security AOT evidence hash drifted"
    $linuxRefreshHash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-hosted-linux-security-refresh-evidence.json')).Sha256
    $linuxArm64EvidenceHash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-hosted-linux-arm64-security-evidence.json')).Sha256
    $alpineSecurityHash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-local-alpine-security-evidence.json')).Sha256
    Assert-True -List $List -Condition ($revision.CurrentProtobuf51LocalAlpineFullValidated -eq $true -and
        $revision.CurrentProtobuf51LocalAlpineEvidence.Path -ceq 'packaging/release/opencv-5.1.0-local-alpine-security-evidence.json' -and
        $revision.CurrentProtobuf51LocalAlpineEvidence.Sha256 -ceq $alpineSecurityHash -and
        $revision.CurrentProtobuf51LocalAlpineMiniValidated -eq $true -and
        $revision.CurrentProtobuf51LocalAlpineMiniEvidence.Path -ceq "packaging/release/opencv-5.1.0-local-alpine-mini-security-evidence.json" -and
        $revision.CurrentProtobuf51LocalAlpineMiniEvidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo "packaging/release/opencv-5.1.0-local-alpine-mini-security-evidence.json")).Sha256 -and
        $revision.CurrentProtobuf51LocalAlpineMiniUpstreamRebuilt -eq $false -and
        $revision.CurrentProtobuf51LocalAlpineAotValidated -eq $true -and
        $revision.CurrentProtobuf51LocalAlpineAotEvidence.Path -ceq "packaging/release/opencv-5.1.0-local-alpine-security-aot-evidence.json" -and
        $revision.CurrentProtobuf51LocalAlpineAotEvidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo "packaging/release/opencv-5.1.0-local-alpine-security-aot-evidence.json")).Sha256 -and
        $revision.CurrentProtobuf51LocalAlpineHostedValidated -eq $false -and
        $revision.CurrentHostedAlpine51SecurityWorkflowProvisioned -eq $true -and
        $revision.CurrentHostedAlpine51SecurityValidated -eq $true -and
        $revision.CurrentHostedAlpine51SecurityEvidence.Path -ceq "packaging/release/opencv-5.1.0-hosted-alpine-security-evidence.json" -and
        $revision.CurrentHostedAlpine51SecurityEvidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo "packaging/release/opencv-5.1.0-hosted-alpine-security-evidence.json")).Sha256 -and
        $revision.CurrentHostedAlpine51SecurityAotValidated -eq $false -and
        $revision.CurrentHostedFedora51SecurityWorkflowProvisioned -eq $true -and
        $revision.CurrentHostedFedora51SecurityValidated -eq $true -and
        $revision.CurrentHostedFedora51SecurityEvidence.Path -ceq "packaging/release/opencv-5.1.0-hosted-fedora-security-evidence.json" -and
        $revision.CurrentHostedFedora51SecurityEvidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo "packaging/release/opencv-5.1.0-hosted-fedora-security-evidence.json")).Sha256 -and
        $revision.CurrentHostedFedora51SecurityAotValidated -eq $false -and
        $revision.CurrentProtobuf51AllRidsRemediated -eq $false) -Issue 'Final closeout local Alpine Full security evidence must preserve its measured scope'
    Assert-True -List $List -Condition ($revision.CurrentHostedAndroid51PreviewValidated -eq $true -and
        $revision.CurrentHostedAndroid51PreviewEvidence.Path -ceq 'packaging/release/opencv-5.1.0-hosted-android-x64-preview-evidence.json' -and
        $revision.CurrentHostedAndroid51PreviewEvidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-hosted-android-x64-preview-evidence.json')).Sha256 -and
        $revision.CurrentHostedAndroid51PhysicalDeviceValidated -eq $false -and
        $revision.CurrentHostedAndroid51NativeAotValidated -eq $false) -Issue 'Final closeout Android 5.1 emulator evidence must retain its measured scope'
    Assert-True -List $List -Condition ($revision.CurrentHostedAndroid51Arm64BuildValidated -eq $true -and
        $revision.CurrentHostedAndroid51Arm64BuildEvidence.Path -ceq 'packaging/release/opencv-5.1.0-hosted-android-arm64-build-evidence.json' -and
        $revision.CurrentHostedAndroid51Arm64BuildEvidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-hosted-android-arm64-build-evidence.json')).Sha256 -and
        $revision.CurrentHostedAndroid51Arm64DeviceValidated -eq $false -and
        $revision.CurrentHostedAndroid51Arm64ProtobufExecuted -eq $false -and
        $revision.CurrentHostedAndroid51PhysicalDeviceValidated -eq $false) -Issue 'Final closeout Android ARM64 build evidence must preserve pending device execution'
    Assert-True -List $List -Condition ($revision.CurrentHostedAndroid51Arm32BuildValidated -eq $true -and
        $revision.CurrentHostedAndroid51Arm32BuildEvidence.Path -ceq 'packaging/release/opencv-5.1.0-hosted-android-arm32-build-evidence.json' -and
        $revision.CurrentHostedAndroid51Arm32BuildEvidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-hosted-android-arm32-build-evidence.json')).Sha256 -and
        $revision.CurrentHostedAndroid51Arm32DeviceValidated -eq $false -and
        $revision.CurrentHostedAndroid51Arm32ProtobufExecuted -eq $false -and
        $revision.CurrentHostedAndroid51PhysicalDeviceValidated -eq $false) -Issue 'Final closeout Android ARM32 build evidence must preserve pending device execution'
    Assert-True -List $List -Condition ($revision.CurrentHostedAndroid51X86PreviewValidated -eq $true -and
        $revision.CurrentHostedAndroid51X86PreviewEvidence.Path -ceq 'packaging/release/opencv-5.1.0-hosted-android-x86-preview-evidence.json' -and
        $revision.CurrentHostedAndroid51X86PreviewEvidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-hosted-android-x86-preview-evidence.json')).Sha256 -and
        $revision.CurrentHostedAndroid51PhysicalDeviceValidated -eq $false -and
        $revision.CurrentHostedAndroid51NativeAotValidated -eq $false) -Issue 'Final closeout Android x86 5.1 emulator evidence must retain its measured scope'
    Assert-True -List $List -Condition ($revision.CurrentLocalLinux51HeadlessAotValidated -eq $true -and
        $revision.CurrentLocalLinux51HeadlessAotEvidence.Path -ceq 'packaging/release/opencv-5.1.0-local-headless-aot-evidence.json' -and
        $revision.CurrentLocalLinux51HeadlessAotEvidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-local-headless-aot-evidence.json')).Sha256 -and
        $revision.CurrentHostedLinux51HeadlessAotValidated -eq $false -and
        $revision.CurrentHeadlessAotPackageWideCompatibilityClaimed -eq $false -and
        $revision.CurrentHeadlessActiveIdentityPromoted -eq $false) -Issue 'Final closeout local headless AOT evidence must retain hosted and package-wide boundaries'
    Assert-True -List $List -Condition ($revision.CurrentHostedLinux51HeadlessValidated -eq $true -and
        $revision.CurrentHostedLinux51HeadlessEvidence.Path -ceq 'packaging/release/opencv-5.1.0-hosted-linux-headless-evidence.json' -and
        $revision.CurrentHostedLinux51HeadlessEvidence.Sha256 -ceq (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-hosted-linux-headless-evidence.json')).Sha256 -and
        $revision.CurrentHostedLinux51HeadlessCameraNetworkValidated -eq $false -and
        $revision.CurrentHostedLinux51HeadlessTimedOutBackendRecoveryValidated -eq $false -and
        $revision.CurrentHostedLinux51HeadlessNativeAotValidated -eq $false -and
        $revision.CurrentHeadlessActiveIdentityPromoted -eq $false) -Issue 'Final closeout hosted headless evidence must preserve measured package and backend scope'
    $linuxArm64ContractHash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/runtime/runtime-hosted-linux-arm64-security-preview.json')).Sha256
    Assert-True -List $List -Condition ($revision.CurrentProtobuf51HostedLinuxArm64WorkflowProvisioned -eq $true -and
        $revision.CurrentProtobuf51HostedLinuxArm64Validated -eq $true -and
        $revision.CurrentProtobuf51HostedLinuxArm64Evidence.Path -ceq 'packaging/release/opencv-5.1.0-hosted-linux-arm64-security-evidence.json' -and
        $revision.CurrentProtobuf51HostedLinuxArm64Evidence.Sha256 -ceq $linuxArm64EvidenceHash -and
        $revision.CurrentProtobuf51HostedLinuxArm64Contract.Path -ceq 'packaging/runtime/runtime-hosted-linux-arm64-security-preview.json' -and
        $revision.CurrentProtobuf51HostedLinuxArm64Contract.Sha256 -ceq $linuxArm64ContractHash -and
        $revision.CurrentProtobuf51AllRidsRemediated -eq $false) -Issue 'Final closeout ARM64 security workflow must bind successful execution and preserve remaining-RID boundaries'
    $linuxSbomHash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-hosted-linux-security-sbom-evidence.json')).Sha256
    $linuxRefreshAotHash = (Get-LogicalFileEvidence -Path (Join-Path $repo 'packaging/release/opencv-5.1.0-hosted-linux-security-refresh-aot-evidence.json')).Sha256
    Assert-True -List $List -Condition ($revision.CurrentHostedLinux51SecurityRefreshAotEvidence.Path -ceq 'packaging/release/opencv-5.1.0-hosted-linux-security-refresh-aot-evidence.json' -and $revision.CurrentHostedLinux51SecurityRefreshAotEvidence.Sha256 -ceq $linuxRefreshAotHash) -Issue 'Final closeout refreshed Linux AOT evidence hash drifted'
    Assert-True -List $List -Condition ($revision.CurrentHostedLinux51SecurityRefreshEvidence.Path -ceq 'packaging/release/opencv-5.1.0-hosted-linux-security-refresh-evidence.json' -and
        $revision.CurrentHostedLinux51SecurityRefreshEvidence.Sha256 -ceq $linuxRefreshHash -and $revision.CurrentHostedLinux51SecurityRefreshValidated -and
        $revision.CurrentHostedLinux51SecurityRefreshAotValidated) -Issue 'Final closeout refreshed Linux packages require their own evidence and AOT boundary'
    Assert-True -List $List -Condition ($revision.CurrentHostedLinux51SecuritySbomEvidence.Path -ceq 'packaging/release/opencv-5.1.0-hosted-linux-security-sbom-evidence.json' -and
        $revision.CurrentHostedLinux51SecuritySbomEvidence.Sha256 -ceq $linuxSbomHash -and $revision.CurrentHostedLinux51SecurityPackageInventoryValidated -and
        -not $revision.CurrentHostedLinux51SecurityFinalSbomApproved) -Issue 'Final closeout Linux SPDX inventory cannot imply final SBOM approval'
    $hostedSecurityHash = (Get-LogicalFileEvidence -Path (Join-Path $repo "packaging/release/opencv-5.1.0-hosted-protobuf-evidence.json")).Sha256
    Assert-True -List $List -Condition ($revision.CurrentProtobuf51DefaultBuildFlowEvidence.Path -ceq "packaging/release/opencv-5.1.0-default-patch-flow-evidence.json" -and $revision.CurrentProtobuf51DefaultBuildFlowEvidence.Sha256 -ceq $defaultFlowHash -and $revision.CurrentProtobuf51HostedWindowsX64Validated -eq $true -and $revision.CurrentProtobuf51HostedWindowsX64Evidence.Path -ceq "packaging/release/opencv-5.1.0-hosted-protobuf-evidence.json" -and $revision.CurrentProtobuf51HostedWindowsX64Evidence.Sha256 -ceq $hostedSecurityHash) -Issue "Final closeout hosted security/default-flow evidence binding drifted"
    Assert-True -List $List -Condition ($androidBlocker.Count -eq 1 -and $androidBlocker[0].Status -eq "android-evidence-pending" -and $androidBlocker[0].Evidence -match "x64/x86 Full and Mini" -and $androidBlocker[0].Evidence -match "single-loader emulator loading evidence" -and $androidBlocker[0].Evidence -match "ARM/ARM64" -and $androidBlocker[0].Evidence -match "device loading evidence") -Issue "Final closeout Android blocker must distinguish verified x64/x86 emulators from pending ARM device evidence"
}

function Assert-FixtureRejected {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Action,
        [Parameter(Mandatory)][string]$ExpectedIssue
    )
    $fixtureViolations = [System.Collections.Generic.List[object]]::new()
    & $Action $fixtureViolations
    if ($fixtureViolations.Count -eq 0) { throw "Negative final closeout fixture was accepted: $Name" }
    if (-not @($fixtureViolations | Where-Object { $_.Issue -like "*$ExpectedIssue*" })) {
        throw "Negative final closeout fixture '$Name' failed for the wrong reason: $($fixtureViolations.Issue -join '; ')"
    }
}

if (-not (Test-Path -LiteralPath $recordPath -PathType Leaf)) {
    throw "Final release closeout record was not found: $recordPath"
}
& (Join-Path $repo 'scripts/Test-CodecNativeMutation51Evidence.ps1') -RepositoryRoot $repo
& (Join-Path $repo 'scripts/Test-CodecNativeLibfuzzerWorkflow.ps1') -RepositoryRoot $repo
& (Join-Path $repo 'scripts/Test-DnnDiagnosticsContract.ps1') -RepositoryRoot $repo
if ($LASTEXITCODE -ne 0) { throw 'Internal DNN diagnostic evidence failed.' }
& (Join-Path $repo 'scripts/Test-LibPng51ReviewEvidence.ps1') -RepositoryRoot $repo
if (-not $?) { throw 'Final closeout libpng review proof failed.' }
& (Join-Path $repo 'scripts/Test-DnnSegmentation51Evidence.ps1') -RepositoryRoot $repo
if (-not $?) { throw 'CPU ONNX segmentation preview evidence failed.' }
& (Join-Path $repo 'scripts/Test-DnnSegmentation51ReleaseGate.ps1') -RepositoryRoot $repo
if (-not $?) { throw 'CPU ONNX segmentation preview release scope failed.' }
& (Join-Path $repo 'scripts/Test-DnnDetection51Evidence.ps1') -RepositoryRoot $repo
if (-not $?) { throw 'CPU ONNX detection preview evidence failed.' }
& (Join-Path $repo 'scripts/Test-DnnDetection51ReleaseGate.ps1') -RepositoryRoot $repo
if (-not $?) { throw 'CPU ONNX detection preview release scope failed.' }
& (Join-Path $repo 'scripts/Test-DnnClassification51Evidence.ps1') -RepositoryRoot $repo
if (-not $?) { throw 'CPU ONNX classification preview evidence failed.' }
& (Join-Path $repo 'scripts/Test-DnnClassification51ReleaseGate.ps1') -RepositoryRoot $repo
if (-not $?) { throw 'CPU ONNX classification preview release scope failed.' }
& (Join-Path $repo 'scripts/Test-LibPng51RuntimeEvidence.ps1') -RepositoryRoot $repo
if (-not $?) { throw 'Libpng default runtime evidence failed.' }
& (Join-Path $repo 'scripts/Test-LibPng51HostedHistory.ps1') -RepositoryRoot $repo
if (-not $?) { throw 'Libpng hosted historical input scope failed.' }
& (Join-Path $repo 'scripts/Test-HostedLibPng51X64Evidence.ps1') -RepositoryRoot $repo
if (-not $?) { throw 'Current hosted libpng x64 build and consumer evidence failed.' }
& (Join-Path $repo 'scripts/Test-Jp2Icc51Evidence.ps1') -RepositoryRoot $repo
if (-not $?) { throw 'Current JP2 ICC admission evidence failed.' }
& (Join-Path $repo 'scripts/Test-AsyncLinux51Evidence.ps1') -RepositoryRoot $repo
if ($LASTEXITCODE -ne 0) { throw 'Linux native async file preview evidence failed.' }
& (Join-Path $repo 'scripts/Test-AsyncPublic51Evidence.ps1') -RepositoryRoot $repo
if ($LASTEXITCODE -ne 0) { throw 'Public async file preview evidence failed.' }
& (Join-Path $repo 'scripts/Test-AsyncQueue51Evidence.ps1') -RepositoryRoot $repo
if ($LASTEXITCODE -ne 0) { throw 'Async queue serialization evidence failed.' }
& (Join-Path $repo 'scripts/Test-AsyncVideo51Evidence.ps1') -RepositoryRoot $repo
if ($LASTEXITCODE -ne 0) { throw 'Internal async file video evidence failed.' }
& (Join-Path $repo 'scripts/Test-TiffIcc51Evidence.ps1') -RepositoryRoot $repo
if (-not $?) { throw 'Current TIFF ICC admission evidence failed.' }
& (Join-Path $repo "scripts/New-ReleaseCandidateFinalCloseout.ps1") -RepositoryRoot $repo -Check
if (-not $?) { throw "Final release closeout record freshness check failed." }

$recordText = [IO.File]::ReadAllText($recordPath)
$record = $recordText | ConvertFrom-Json
$expectedSourceHash = [string]$record.SourceSet.Sha256
Test-Record -Record $record -List $violations -ExpectedSourceHash $expectedSourceHash

Assert-FixtureRejected -Name 'missing segmentation release scope' -ExpectedIssue 'segmentation preview scope' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.PSObject.Properties.Remove('CurrentDnnSegmentation51')
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'segmentation automatic resize promotion' -ExpectedIssue 'segmentation preview scope' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentDnnSegmentation51.Limits.automaticMaskResizeImplemented = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'missing detection release scope' -ExpectedIssue 'detection preview scope' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.PSObject.Properties.Remove('CurrentDnnDetection51')
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'detection crop/letterbox promotion' -ExpectedIssue 'detection preview scope' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentDnnDetection51.Limits.cropLetterboxSupported = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'missing classifier release scope' -ExpectedIssue 'classification preview scope' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.PSObject.Properties.Remove('CurrentDnnClassification51')
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'classifier stable promotion' -ExpectedIssue 'classification preview scope' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentDnnClassification51.Limits.stableApiPromoted = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "missing evidence" -ExpectedIssue "evidence references" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.EvidenceReferences = @($fixture.EvidenceReferences | Select-Object -Skip 1)
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "Protobuf blocker prematurely cleared" -ExpectedIssue "Protobuf remediation blocker" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    ($fixture.ExternalBlockers | Where-Object Id -eq 'protobuf-cve-2022-1941').Status = 'remediated'
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "Protobuf blocker removed" -ExpectedIssue "blocker ledger" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.ExternalBlockers = @($fixture.ExternalBlockers | Where-Object Id -ne 'protobuf-cve-2022-1941')
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "Protobuf candidates falsely remediated" -ExpectedIssue "Protobuf review" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentProtobuf51OriginalCandidateRemediated = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "libpng actual runtime rebuild erased" -ExpectedIssue "libpng isolated review scope" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentLibPng51RuntimePackagesRebuilt = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "libpng proof erased" -ExpectedIssue "libpng isolated review scope" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentLibPng51ReviewEvidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "libpng new runtime proof erased" -ExpectedIssue "libpng isolated review scope" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentLibPng51DefaultRuntimeEvidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "libpng historical packages promoted" -ExpectedIssue "libpng isolated review scope" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentLibPng51HistoricalPackagesRemediated = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "libpng hosted x64 evidence erased" -ExpectedIssue "libpng isolated review scope" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentLibPng51HostedX64Evidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "libpng hosted static probe inferred" -ExpectedIssue "libpng isolated review scope" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentLibPng51HostedX64StaticLibraryControlMeasured = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "libpng managed exploitability promoted" -ExpectedIssue "libpng isolated review scope" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentLibPng51ManagedExploitabilityDemonstrated = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "Typed Mat stable promotion" -ExpectedIssue "Typed Mat package lifetime scope" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentTypedMat51StablePromotionAllowed = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "Typed Mat missing framework" -ExpectedIssue "Typed Mat package lifetime scope" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentTypedMat51NativeVerifiedFrameworks = @('net8.0','net9.0','net10.0')
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "Typed Mat EOL support promotion" -ExpectedIssue "Typed Mat package lifetime scope" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentTypedMat51EolSupportAdded = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "Typed Mat forged receipt" -ExpectedIssue "Typed Mat package lifetime scope" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentTypedMat51PackageLifetimeEvidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "source hash drift" -ExpectedIssue "source-set digest" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.SourceSet.Sha256 = "0" * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "Protobuf default build remediation erased" -ExpectedIssue "dedicated security rebuild" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentProtobuf51DefaultBuildFlowRemediated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "Protobuf hosted evidence forged" -ExpectedIssue "hosted security/default-flow" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentProtobuf51HostedWindowsX64Evidence.Sha256 = "0" * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "Protobuf all RIDs falsely remediated" -ExpectedIssue "dedicated security rebuild" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentProtobuf51AllRidsRemediated = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "historical evidence promoted to 5.1" -ExpectedIssue "5.1 revision evidence boundary" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentRevisionMultiRidValidated = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "source identity drift" -ExpectedIssue "candidate identity" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.CandidateId = "local-closeout/sha256/$('0' * 16)"
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "initial performance baseline promoted to historical comparison" -ExpectedIssue "5.1 performance measurement boundary" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentPerformanceHistoricalComparisonClaimed = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "DNN parser slice promoted to full mapping set" -ExpectedIssue "DNN parser refresh boundary" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentRevisionRefreshedParserSliceCount = 73
    $fixture.RevisionValidation.CurrentDnnCompleteCppParityClaimed = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "shared parser inventory loses a reviewed scope" -ExpectedIssue "shared parser refresh boundary" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentRevisionRefreshedParserSliceCount = 72
    $fixture.RevisionValidation.CurrentRevisionPendingCatalogMapCount = 1
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "shared parser inventory hash drift" -ExpectedIssue "shared parser refresh boundary" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentParserRefreshInventory.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "stale invariant guard count" -ExpectedIssue "local validation state" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.LocalValidation.InvariantGuardCount = 105
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "support count drift" -ExpectedIssue "support partition" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.SupportContract.RealSupportCount = 24
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "false hosted promotion" -ExpectedIssue "hosted promotion" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.SupportContract.HostedPromotionEvidence.status = "pending-hosted-evidence"
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "false signing readiness" -ExpectedIssue "signing state" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.Signing.Status = "verified"
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "premature approval/publication" -ExpectedIssue "approval state" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.Approval.Status = "approved"
    $fixture.Approval.Approver = "external-reviewer"
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "mutable public reference" -ExpectedIssue "public-feed state" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.PublicFeed.Mutable = $true
    $fixture.PublicFeed.CandidatePackage = "https://api.nuget.org/v3-flatcontainer/jyppx.opencv.csharp.api/latest/package.nupkg"
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "nondeterministic evidence ordering" -ExpectedIssue "evidence references" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $first = $fixture.EvidenceReferences[0]
    $fixture.EvidenceReferences[0] = $fixture.EvidenceReferences[1]
    $fixture.EvidenceReferences[1] = $first
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "premature Fedora active identity promotion" -ExpectedIssue "Fedora local build evidence" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentFedora44ActiveIdentityPromoted = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name "premature ARM64 preview promotion" -ExpectedIssue "hosted ARM64 preview" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentArm64Preview51ActiveIdentityPromoted = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name "premature x64 preview promotion" -ExpectedIssue "hosted x64 preview" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentX64Preview51ActiveIdentityPromoted = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name "premature hosted Linux AOT promotion" -ExpectedIssue "hosted Linux NativeAOT" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedLinux51AotActiveIdentityPromoted = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name "premature hosted Windows ARM64 promotion" -ExpectedIssue "hosted Windows ARM64" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedWindowsArm6451ActiveIdentityPromoted = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name "premature hosted Windows x64 promotion" -ExpectedIssue "hosted Windows x64" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedWindowsX6451ActiveIdentityPromoted = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name "premature hosted Windows final SBOM approval" -ExpectedIssue "hosted Windows SPDX" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedWindows51FinalSbomApproved = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name "premature hosted MSVC component attribution" -ExpectedIssue "MSVC input retention" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedWindows51ComponentAttributionComplete = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name "premature Windows selected member attribution" -ExpectedIssue "selected member attribution" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentWindows51FinalComponentAttributionComplete = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name "premature Windows notice supplement approval" -ExpectedIssue "notice supplements cannot imply release approval" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentWindows51NoticeSupplementReleaseApproved = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name "hosted Linux security evidence hash drift" -ExpectedIssue "Linux x64 security evidence and AOT boundary" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentProtobuf51HostedLinuxX64Evidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "missing Linux security candidate AOT validation" -ExpectedIssue "Linux x64 security evidence and AOT boundary" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentProtobuf51HostedLinuxSecurityAotValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name "Linux security AOT evidence hash drift" -ExpectedIssue "Linux security AOT evidence hash" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentProtobuf51HostedLinuxSecurityAotEvidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name "refreshed Linux AOT receipt hash drift" -ExpectedIssue "refreshed Linux AOT evidence hash" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedLinux51SecurityRefreshAotEvidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name "Windows security SPDX receipt hash" -ExpectedIssue "Windows security SPDX binding" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedWindows51SecuritySbomEvidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "Windows security SPDX missing inventory" -ExpectedIssue "Windows security SPDX binding" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedWindows51SecurityPackageInventoryValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "Windows security SPDX premature final approval" -ExpectedIssue "Windows security SPDX binding" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedWindows51SecurityFinalSbomApproved = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name "missing ARM64 security AOT" -ExpectedIssue "ARM64 security AOT evidence" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedLinux51Arm64SecurityAotValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name "ARM64 security AOT receipt hash drift" -ExpectedIssue "ARM64 security AOT evidence" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedLinux51Arm64SecurityAotEvidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

if ($violations.Count -gt 0) {
    Write-Host "Final release closeout guard failed with $($violations.Count) violation(s)."
    $violations | Sort-Object Issue, Text | Format-Table Path, Issue, Text -AutoSize
    exit 1
}

Assert-FixtureRejected -Name "refreshed Linux source receipt drift" -ExpectedIssue "refreshed Linux packages" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedLinux51SecurityRefreshEvidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "missing refreshed Linux NativeAOT" -ExpectedIssue "refreshed Linux packages" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedLinux51SecurityRefreshAotValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "Linux SPDX source receipt drift" -ExpectedIssue "Linux SPDX inventory" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedLinux51SecuritySbomEvidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name "premature Linux final SPDX approval" -ExpectedIssue "Linux SPDX inventory" -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedLinux51SecurityFinalSbomApproved = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'missing ARM64 security workflow' -ExpectedIssue 'ARM64 security workflow' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentProtobuf51HostedLinuxArm64WorkflowProvisioned = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'ARM64 security contract hash drift' -ExpectedIssue 'ARM64 security workflow' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentProtobuf51HostedLinuxArm64Contract.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'missing ARM64 security execution validation' -ExpectedIssue 'ARM64 security workflow' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentProtobuf51HostedLinuxArm64Validated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'ARM64 security receipt hash drift' -ExpectedIssue 'ARM64 security workflow' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentProtobuf51HostedLinuxArm64Evidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'missing local Alpine Full result' -ExpectedIssue 'local Alpine Full security' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentProtobuf51LocalAlpineFullValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'missing Alpine Mini result' -ExpectedIssue 'local Alpine Full security' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentProtobuf51LocalAlpineMiniValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'unmeasured Alpine hosted result' -ExpectedIssue 'local Alpine Full security' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentProtobuf51LocalAlpineHostedValidated = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'invented Alpine Mini upstream rebuild' -ExpectedIssue 'local Alpine Full security' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentProtobuf51LocalAlpineMiniUpstreamRebuilt = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'missing Alpine security AOT execution' -ExpectedIssue 'local Alpine Full security' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentProtobuf51LocalAlpineAotValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'Alpine security AOT receipt hash drift' -ExpectedIssue 'local Alpine Full security' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentProtobuf51LocalAlpineAotEvidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'missing hosted Alpine security execution' -ExpectedIssue 'local Alpine Full security' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedAlpine51SecurityValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'hosted Alpine security receipt hash drift' -ExpectedIssue 'local Alpine Full security' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedAlpine51SecurityEvidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'missing hosted Fedora security execution' -ExpectedIssue 'local Alpine Full security' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedFedora51SecurityValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'hosted Fedora security receipt hash drift' -ExpectedIssue 'local Alpine Full security' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedFedora51SecurityEvidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'missing ARM64 cross-build execution' -ExpectedIssue 'Android ARM64 build evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedAndroid51Arm64BuildValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'ARM64 receipt hash drift' -ExpectedIssue 'Android ARM64 build evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedAndroid51Arm64BuildEvidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'ARM64 build promoted to device execution' -ExpectedIssue 'Android ARM64 build evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedAndroid51Arm64DeviceValidated = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'ARM64 compile promoted to Protobuf execution' -ExpectedIssue 'Android ARM64 build evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedAndroid51Arm64ProtobufExecuted = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'missing ARM32 cross-build execution' -ExpectedIssue 'Android ARM32 build evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedAndroid51Arm32BuildValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'ARM32 receipt hash drift' -ExpectedIssue 'Android ARM32 build evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedAndroid51Arm32BuildEvidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'ARM32 build promoted to device execution' -ExpectedIssue 'Android ARM32 build evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedAndroid51Arm32DeviceValidated = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'ARM32 compile promoted to Protobuf execution' -ExpectedIssue 'Android ARM32 build evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedAndroid51Arm32ProtobufExecuted = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'missing hosted headless execution' -ExpectedIssue 'Hosted headless evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedLinux51HeadlessValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'hosted headless receipt hash drift' -ExpectedIssue 'Hosted headless evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedLinux51HeadlessEvidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'headless file backend promoted to camera network' -ExpectedIssue 'Hosted headless evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedLinux51HeadlessCameraNetworkValidated = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'headless process timeout promoted to backend recovery' -ExpectedIssue 'Hosted headless evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedLinux51HeadlessTimedOutBackendRecoveryValidated = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'headless CLR execution promoted to NativeAOT' -ExpectedIssue 'Hosted headless evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedLinux51HeadlessNativeAotValidated = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'missing local headless AOT execution' -ExpectedIssue 'Headless AOT evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentLocalLinux51HeadlessAotValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'local headless AOT receipt hash drift' -ExpectedIssue 'Headless AOT evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentLocalLinux51HeadlessAotEvidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'local headless AOT promoted to hosted' -ExpectedIssue 'Headless AOT evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedLinux51HeadlessAotValidated = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'fixed headless AOT promoted to package-wide compatibility' -ExpectedIssue 'Headless AOT evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHeadlessAotPackageWideCompatibilityClaimed = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'missing Android 5.1 emulator execution' -ExpectedIssue 'Android 5.1 emulator evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedAndroid51PreviewValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'Android 5.1 receipt hash drift' -ExpectedIssue 'Android 5.1 emulator evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedAndroid51PreviewEvidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'Android emulator promoted to a physical device' -ExpectedIssue 'Android 5.1 emulator evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedAndroid51PhysicalDeviceValidated = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'missing Android x86 5.1 emulator execution' -ExpectedIssue 'Android x86 5.1 emulator evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedAndroid51X86PreviewValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'Android x86 5.1 receipt hash drift' -ExpectedIssue 'Android x86 5.1 emulator evidence' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentHostedAndroid51X86PreviewEvidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name '5.1 native mutation receipt hash drift' -ExpectedIssue '5.1 native mutation evidence scope' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentCodecNativeMutation51Evidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name '5.1 native mutation Mini matrix removed' -ExpectedIssue '5.1 native mutation evidence scope' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentCodecNativeMutation51Matrix = @('full/net8.0','full/net10.0')
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name '5.1 native mutation promoted to coverage-guided fuzz' -ExpectedIssue '5.1 native mutation evidence scope' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentCodecNativeMutation51CoverageGuided = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name '5.1 native mutation promoted to nightly runner' -ExpectedIssue '5.1 native mutation evidence scope' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentCodecNativeMutation51NightlyRunnerValidated = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name '5.1 native mutation string validation boolean' -ExpectedIssue '5.1 native mutation evidence scope' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentCodecNativeMutation51Validated = 'true'
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name '5.1 libFuzzer nightly validation differs from receipt' -ExpectedIssue '5.1 native libFuzzer workflow/receipt scope' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentCodecNativeLibFuzzerNightlyValidated = -not [bool]$record.RevisionValidation.CurrentCodecNativeLibFuzzerNightlyValidated
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name '5.1 coverage-guided harness scope removed' -ExpectedIssue '5.1 native libFuzzer workflow/receipt scope' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentCodecNativeLibFuzzerCoverageGuidedImplemented = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'missing AVIF ICC managed execution' -ExpectedIssue 'AVIF ICC managed transition' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAvifIcc51ManagedValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'AVIF ICC preflight promoted to native validation' -ExpectedIssue 'AVIF ICC managed transition' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAvifIcc51NativeValidated = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'AVIF native build source promoted' -ExpectedIssue 'AVIF ICC managed transition' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAvifIcc51OriginalNativeBuildPreserved = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'AVIF ICC performance hash drift' -ExpectedIssue 'AVIF ICC paired performance' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAvifIcc51PerformanceAfter.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'missing AVIF ICC paired performance comparison' -ExpectedIssue 'AVIF ICC paired performance' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAvifIcc51SameVersionPerformanceCompared = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'JP2 managed admission removed' -ExpectedIssue 'JP2 ICC managed admission' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentJp2Icc51ManagedValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'JP2 admission promoted to native rebuild' -ExpectedIssue 'JP2 ICC managed admission' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentJp2Icc51NativeRebuilt = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'TIFF managed admission removed' -ExpectedIssue 'TIFF ICC managed admission' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentTiffIcc51ManagedValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'TIFF admission promoted to native rebuild' -ExpectedIssue 'TIFF ICC managed admission' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentTiffIcc51NativeRebuilt = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'TIFF admission promoted to complete metadata' -ExpectedIssue 'TIFF ICC managed admission' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentTiffIcc51CompleteMetadataValidated = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'TIFF evidence hash drift' -ExpectedIssue 'TIFF ICC managed admission' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentTiffIcc51Evidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'missing complete173 platform' -ExpectedIssue 'complete 173 source execution' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.Complete173Platforms = @("windows")
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'complete173 source drift' -ExpectedIssue 'complete 173 source execution' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.Complete173ExecutedSourceCommit = '0' * 40
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'complete173 promoted to later source' -ExpectedIssue 'complete 173 source execution' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.LaterRevisionComplete173Claimed = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'complete173 promoted to release authorization' -ExpectedIssue 'complete 173 source execution' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.Complete173PublicationAllowed = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Write-Host "RELEASE_CANDIDATE_FINAL_CLOSEOUT_OK candidate=$($record.CandidateId) blockers=$(@($record.ExternalBlockers).Count) evidence=$(@($record.EvidenceReferences).Count) source_files=$($record.SourceSet.FileCount)"
Write-Host "Final release closeout guard passed."
Assert-FixtureRejected -Name 'missing async prototype measurement' -ExpectedIssue 'internal async file prototype' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncFile51InternalPrototypeValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'public async promotion' -ExpectedIssue 'internal async file prototype' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncFile51PublicApiPromoted = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'native read interruption promotion' -ExpectedIssue 'internal async file prototype' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncFile51NativeReadInterruptibilityProven = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'async evidence hash drift' -ExpectedIssue 'internal async file prototype' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncFile51Evidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'missing queue serialization measurement' -ExpectedIssue 'internal async queue serialization' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncQueue51InternalSerializationValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'queue fix public promotion' -ExpectedIssue 'internal async queue serialization' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncQueue51PublicApiPromoted = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'queue fix native rebuild promotion' -ExpectedIssue 'internal async queue serialization' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncQueue51NativeRebuilt = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'queue receipt hash drift' -ExpectedIssue 'internal async queue serialization' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncQueue51Evidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'public async file PreviewValidated' -ExpectedIssue 'public async file preview' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncPublic51PreviewValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'public async file StableApiPromoted' -ExpectedIssue 'public async file preview' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncPublic51StableApiPromoted = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'public async file NativeRebuilt' -ExpectedIssue 'public async file preview' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncPublic51NativeRebuilt = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'public async file NativeReadInterruptibilityProven' -ExpectedIssue 'public async file preview' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncPublic51NativeReadInterruptibilityProven = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'public async file Evidence.Sha256' -ExpectedIssue 'public async file preview' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncPublic51Evidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Assert-FixtureRejected -Name 'Linux async native NativeExecutionValidated' -ExpectedIssue 'Linux async native execution' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncLinux51NativeExecutionValidated = $false
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'Linux async native ManagedPackageRebuilt' -ExpectedIssue 'Linux async native execution' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncLinux51ManagedPackageRebuilt = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'Linux async native NativeRebuilt' -ExpectedIssue 'Linux async native execution' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncLinux51NativeRebuilt = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'Linux async native StableApiPromoted' -ExpectedIssue 'Linux async native execution' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncLinux51StableApiPromoted = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'Linux async native ProducerIsolationClaimed' -ExpectedIssue 'Linux async native execution' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncLinux51ProducerIsolationClaimed = $true
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}
Assert-FixtureRejected -Name 'Linux async native Evidence.Sha256' -ExpectedIssue 'Linux async native execution' -Action {
    param($list)
    $fixture = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $fixture.RevisionValidation.CurrentAsyncLinux51Evidence.Sha256 = '0' * 64
    Test-Record -Record $fixture -List $list -ExpectedSourceHash $expectedSourceHash
}

Write-Host "Negative fixtures rejected: missing evidence, source hash drift, source identity drift, support-count drift, false hosted promotion, false signing readiness, premature approval/publication, mutable public reference, nondeterministic ordering."
