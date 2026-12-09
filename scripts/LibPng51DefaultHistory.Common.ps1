# The old default-flow transition remains immutable. This second, pinned table
# describes only the reviewed producer and evidence-caller script changes.
function ConvertTo-LibPng51PreviousBuildText([string]$RepositoryRoot,[string]$Path,[string]$Text) {
    $allowed=@('scripts/Apply-OpenCvSourcePatches.ps1','scripts/Build-LocalFedora51Candidate.py','scripts/Build-LocalLinux51Preview.ps1',
        'scripts/HostedWindowsArm6451.ps1','scripts/HostedWindowsX6451.ps1','scripts/HostedWindowsX8651.ps1',
        'scripts/New-RuntimeInputArtifact.ps1','scripts/Test-Default51PatchFlowEvidence.ps1','scripts/Test-Default51SourcePatchFlow.ps1',
        'scripts/Test-HostedProtobuf51Evidence.py','scripts/Test-Windows51SecurityEvidence.py')
    $file=Join-Path $RepositoryRoot 'packaging/release/opencv-5.1.0-libpng-default-flow-evolution.json'
    if($Path -cnotin $allowed -or -not (Test-Path -LiteralPath $file -PathType Leaf)){return $Text}
    if((Get-FileHash -LiteralPath $file).Hash.ToLowerInvariant() -cne '3807ecacaf8d0e6fa0de36e61d644f3283a703b615bac34fc50a2299cf0f603f'){throw 'Unreviewed libpng default-flow transition table.'}
    $manifest=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
    if($manifest.baselineCommit -cne '848854416a20954645a02cc3a51d0f3ac5ed04a4' -or $manifest.historicalBinariesRemediated -or $manifest.publicationAllowed -or
        ($manifest.changedInputs.path -join '|') -cne ($allowed -join '|')){throw 'Historical libpng source transition boundary drifted.'}
    $entry=@($manifest.changedInputs|Where-Object path -CEQ $Path)
    $before=Read-Historical51GitText $RepositoryRoot $manifest.baselineCommit $Path
    if($entry.Count -ne 1 -or (Get-Historical51TextHash $Text) -cne $entry[0].currentCanonicalSha256 -or
        (Get-Historical51TextHash $before) -cne $entry[0].previousCanonicalSha256){throw 'Unreviewed current or predecessor libpng build script.'}
    return $before
}
