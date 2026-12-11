function Get-RepositorySourcePaths {
    param(
        [Parameter(Mandatory)][string]$RepositoryRoot,
        [string[]]$Patterns = @('*.ps1', '*.json', '*.yml', '*.yaml', '*.props', '*.targets')
    )

    # Include tracked and non-ignored source without traversing build output,
    # package caches or directory junctions under artifacts.
    $sourcePatterns = @($Patterns | ForEach-Object { ':(icase)' + $_ })
    $listed = @(& git -C $RepositoryRoot ls-files -z --cached --others --exclude-standard -- @sourcePatterns)
    if ($LASTEXITCODE -ne 0) { throw 'Cannot enumerate repository sources for release validation.' }
    $relativePaths = (($listed -join "`n") -split "`0") | Where-Object { $_.Length -gt 0 } | Sort-Object -CaseSensitive -Unique
    foreach ($relativePath in $relativePaths) {
        Join-Path $RepositoryRoot $relativePath
    }
}
