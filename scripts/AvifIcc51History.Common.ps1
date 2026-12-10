# The old generic Linux packages retain their executed managed implementation.
# The later AVIF receipt measures today's complete managed/test source set.
# Keep this explicit bridge separate from the general historical-build rules.
function Assert-AvifIcc51HistoricalPackageScope([string]$RepositoryRoot, [string]$Revision) {
    $accepted = @('b623dd44a32b4ab8a998a48b3f9536d18bce6eb6', '3ede853449affee0f79ff08b02d518a81dfdd65a',
        '39c73be01bb1a568d9db4051f75ca1516bdfae51')
    if ($Revision -cnotin $accepted) { throw 'Unreviewed historical package source identity.' }
    $scopes = @('src', 'Directory.Build.props', 'LICENSE', 'nuget', 'packaging/runtime/JYPPX.OpenCV.runtime', 'packaging/runtime/patches')
    $managed = @('src/OpenCvSharp/ImgCodecs/Cv2.Preflight.Avif.cs', 'src/OpenCvSharp/ImgCodecs/Cv2.Preflight.cs')
    if (Test-Path -LiteralPath (Join-Path $RepositoryRoot 'packaging/codec/jp2-icc-5.1.0-evolution.json')) {
        # The exact supplemental transition is verified by the AVIF verifier below.
        # Original package/native bytes keep their original measurements.
        $managed += @('src/OpenCvSharp/ImgCodecs/Cv2.Preflight.Jp2.cs',
            'src/OpenCvSharp/ImgCodecs/Cv2.Preflight.Jpeg2000.cs')
    }
    if (Test-Path -LiteralPath (Join-Path $RepositoryRoot 'packaging/codec/tiff-icc-5.1.0-evolution.json')) {
        # The AVIF verifier below validates the exact TIFF receipt and complete
        # managed/test transition before these two source paths are excluded.
        $managed += @('src/OpenCvSharp/ImgCodecs/Cv2.Preflight.Tiff.cs',
            'src/OpenCvSharp/ImgCodecs/Cv2.Preflight.Tiff.Directory.cs')
    }
    if (Test-Path -LiteralPath (Join-Path $RepositoryRoot 'packaging/video/async-file-5.1.0-evolution.json')) {
        # The AVIF verifier transitively checks the complete async measurement and
        # exact source transition before these added internal sources are projected out.
        $managed += @('src/OpenCvSharp/VideoIO/AsyncVideoPrototype.cs', 'src/OpenCvSharp/VideoIO/AsyncFileVideoPrototype.cs')
    }
    if (Test-Path -LiteralPath (Join-Path $RepositoryRoot 'packaging/video/async-public-5.1.0-evolution.json')) {
        # The transitive verifier checks the complete exact public-preview source.
        $managed += @('src/OpenCvSharp/VideoIO/CountedVideoFileSource.cs',
            'src/OpenCvSharp/VideoIO/VideoFileFrameReader.cs','src/OpenCvSharp/VideoIO/VideoFrameReaderTypes.cs')
    }
    & git -C $RepositoryRoot merge-base --is-ancestor $Revision HEAD 2>$null
    # The mandatory transitive source verifier below proves the exact classifier
    # measurement before these additive managed sources are projected out.
    $managed += @('src/OpenCvSharp/Dnn/DnnClassificationModel.cs','src/OpenCvSharp/Dnn/DnnClassificationTypes.cs')
    # The exact segmentation bridge is checked transitively before projection.
    $managed += @('src/OpenCvSharp/Dnn/DnnSegmentationModel.cs','src/OpenCvSharp/Dnn/DnnSegmentationTypes.cs')
    # The exact detection bridge is checked transitively before projection.
    $managed += @('src/OpenCvSharp/Dnn/DnnDetectionModel.cs','src/OpenCvSharp/Dnn/DnnDetectionTypes.cs')
    if ($LASTEXITCODE -ne 0) { throw 'Historical package source is not an ancestor of HEAD.' }
    & git -C $RepositoryRoot diff --quiet $Revision '446f711c3ba5f67a908a6a41083b16b4ab1bdfa9' -- src
    if ($LASTEXITCODE -ne 0) { throw 'Historical package product source differs from the measured AVIF predecessor.' }
    $python = Get-Command python3, python -CommandType Application -ErrorAction SilentlyContinue |
        Where-Object { $_.Source -notmatch '[\\/]WindowsApps[\\/]' } | Select-Object -First 1
    $executable = if ($null -ne $python) { $python.Source } elseif ($IsWindows) { Join-Path $env:USERPROFILE '.cache/codex-runtimes/codex-primary-runtime/dependencies/python/python.exe' }
    if (-not $executable -or -not (Test-Path -LiteralPath $executable -PathType Leaf)) { throw 'Python 3 is required for managed AVIF evolution evidence.' }
    $null = & $executable (Join-Path $RepositoryRoot 'scripts/Test-AvifIcc51Evidence.py') --repository-root $RepositoryRoot --original-build-summary
    if ($LASTEXITCODE -ne 0) { throw 'Current AVIF managed measurement or immutable native build fingerprint differs.' }
    $changed = @(& git -C $RepositoryRoot diff --name-only $Revision -- @scopes)
    if ($LASTEXITCODE -ne 0) { throw 'Cannot compare historical package scope.' }
    $untracked = @(& git -C $RepositoryRoot ls-files --others --exclude-standard -- @scopes)
    if ($LASTEXITCODE -ne 0) { throw 'Cannot enumerate historical package scope.' }
    $remaining = @($changed + $untracked | Sort-Object -Unique | Where-Object { $_ -cnotin $managed })
    if ($remaining.Count -gt 0) { Assert-Reviewed51HistoricalScope $RepositoryRoot $Revision $remaining }
}
