# Naming guards inspect repository text and outer paths. Compressed evidence
# payloads have their own archive/content verifiers; never decode them as lines.
function Get-RepositoryScanInputPaths {
    param(
        [Parameter(Mandatory)][string]$RepositoryRoot,
        [string[]]$Paths = @()
    )
    # NUL separators preserve spaces, non-ASCII names and literal newlines;
    # Git's quoted display format is not a filesystem path.
    $inventory = (& git -C $RepositoryRoot ls-files -z --cached --others --exclude-standard -- @Paths) -join "`n"
    if ($LASTEXITCODE -ne 0) { throw 'Cannot enumerate repository naming inputs.' }
    $inventory.Split([char]0, [StringSplitOptions]::RemoveEmptyEntries) | Sort-Object -Unique -CaseSensitive
}

function Test-RepositoryScanArchive {
    param([Parameter(Mandatory)][string]$Path)

    if ([IO.Path]::GetExtension($Path) -notin @('.zip', '.nupkg', '.snupkg')) { return $false }
    $stream = [IO.File]::OpenRead($Path)
    $archive = $null
    try {
        $magic = [byte[]]::new(4)
        if ($stream.Read($magic, 0, 4) -ne 4 -or $magic[0] -ne 80 -or $magic[1] -ne 75 -or
            -not (($magic[2] -eq 3 -and $magic[3] -eq 4) -or
                  ($magic[2] -eq 5 -and $magic[3] -eq 6) -or
                  ($magic[2] -eq 7 -and $magic[3] -eq 8))) { return $false }
        $stream.Position = 0
        try {
            $archive = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Read, $true)
            $null = $archive.Entries.Count
            return $true
        }
        catch [IO.InvalidDataException] { return $false }
    }
    finally {
        if ($null -ne $archive) { $archive.Dispose() }
        $stream.Dispose()
    }
}

# Prune build/output directories before descent, including on Unix. Filtering
# the result of Get-ChildItem -Recurse still enumerates every ignored output.
function Get-RepositoryMetadataFiles {
    param(
        [Parameter(Mandatory)][string]$Directory,
        [string[]]$Extensions = @('.csproj', '.props', '.targets', '.nuspec')
    )

    foreach ($item in Get-ChildItem -LiteralPath $Directory -Force -ErrorAction Stop) {
        if ($item.PSIsContainer) {
            if ($item.Name -notin @('.git', 'bin', 'obj', 'artifacts', 'packages') -and
                ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) {
                Get-RepositoryMetadataFiles -Directory $item.FullName -Extensions $Extensions
            }
        }
        elseif ($item.Extension -in $Extensions) { $item }
    }
}
