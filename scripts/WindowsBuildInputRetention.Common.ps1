Add-Type -AssemblyName System.IO.Compression.FileSystem

function ConvertTo-WindowsTrackingPath {
    param([string]$Path)
    # MSVC uses the extended drive spelling once hosted build paths exceed
    # MAX_PATH. It names the same local file; device/UNC namespaces stay invalid.
    if ($Path.StartsWith('\\?\', [StringComparison]::Ordinal) -and $Path.Substring(4) -match '^[A-Za-z]:\\') { $Path = $Path.Substring(4) }
    if ($Path -notmatch '^[A-Za-z]:\\[^|\x00-\x1f]+$' -or $Path.Substring(3) -match '[:*?"<>]') { throw "Tracking log contains an ambiguous Windows path: $Path" }
    $segments = [Collections.Generic.List[string]]::new()
    foreach ($segment in $Path.Substring(3).Split('\')) {
        if ($segment -eq '' -or $segment -eq '.') { continue }
        if ($segment -eq '..') {
            if ($segments.Count -eq 0) { throw 'Tracking path escapes the Windows drive root.' }
            $segments.RemoveAt($segments.Count - 1)
        } else { $segments.Add($segment) }
    }
    if ($segments.Count -eq 0) { throw 'Tracking path does not identify a file.' }
    return $Path.Substring(0, 3) + ($segments -join '\')
}

function Read-WindowsBuildTrackingLog {
    param([byte[]]$Bytes)
    if ($Bytes.Length -lt 2 -or $Bytes[0] -ne 255 -or $Bytes[1] -ne 254 -or $Bytes.Length % 2) { throw 'Tracking logs must retain their original UTF-16LE BOM.' }
    $text = [Text.UnicodeEncoding]::new($false, $true, $true).GetString($Bytes, 2, $Bytes.Length - 2)
    $rows = [Collections.Generic.List[object]]::new()
    $current = $null
    foreach ($line in ($text -split '\r?\n')) {
        if ($line -eq '') { continue }
        if ($line.StartsWith('^')) {
            $keys = @($line.Substring(1).Split('|') | ForEach-Object { ConvertTo-WindowsTrackingPath $_ })
            $current = [ordered]@{ primaries = $keys; files = [Collections.Generic.List[string]]::new() }
            $rows.Add($current)
        } else {
            if ($null -eq $current) { throw 'Tracking dependency precedes its source key.' }
            $path = ConvertTo-WindowsTrackingPath $line
            $current.files.Add($path)
        }
    }
    return @($rows)
}

function Get-WindowsRetentionHash {
    param([string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Save-WindowsRetentionJson {
    param([string]$Path, [object]$Value)
    [IO.File]::WriteAllText($Path, (($Value | ConvertTo-Json -Depth 30).Replace("`r`n", "`n").TrimEnd() + "`n"), [Text.UTF8Encoding]::new($false))
}

function Add-WindowsRetentionFile {
    param([IO.Compression.ZipArchive]$Archive, [string]$Path, [string]$Name)
    $entry = $Archive.CreateEntry($Name, [IO.Compression.CompressionLevel]::Optimal)
    $entry.LastWriteTime = [DateTimeOffset]::new(2000, 1, 1, 0, 0, 0, [TimeSpan]::Zero)
    $source = [IO.File]::OpenRead($Path)
    $target = $entry.Open()
    try { $source.CopyTo($target) } finally { $source.Dispose(); $target.Dispose() }
}

function Resolve-WindowsRetentionEntry {
    param([Collections.IDictionary]$Roots, [string]$Path)
    $absolute = [IO.Path]::GetFullPath($Path)
    foreach ($label in @($Roots.Keys | Sort-Object { ([string]$Roots[$_]).Length } -Descending)) {
        $root = [IO.Path]::GetFullPath($Roots[$label]).TrimEnd('\', '/')
        if ($absolute.StartsWith($root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
            return 'roots/' + $label + '/' + [IO.Path]::GetRelativePath($root, $absolute).Replace('\', '/')
        }
    }
    return $null
}

function New-WindowsBuildInputSnapshot {
    param([Collections.IDictionary]$Roots, [string[]]$TrackingRoots, [object]$Context, [string]$OutputRoot)
    if (-not $IsWindows) { throw 'Actual MSVC input collection requires Windows.' }
    if (Test-Path -LiteralPath $OutputRoot) { throw 'Use a fresh build-input output directory.' }
    foreach ($label in $Roots.Keys) {
        if ($label -notmatch '^[a-z][a-z0-9-]*$' -or -not (Test-Path -LiteralPath $Roots[$label] -PathType Container)) { throw 'Invalid or missing build-input root.' }
        if ($OutputRoot.StartsWith(([string]$Roots[$label]).TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'Snapshot output cannot be inside an observed input root.' }
    }
    [IO.Directory]::CreateDirectory($OutputRoot) | Out-Null
    $referenced = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $mandatory = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $logs = [Collections.Generic.List[object]]::new()
    foreach ($trackingRoot in $TrackingRoots) {
        $all = @(Get-ChildItem -LiteralPath $trackingRoot -Recurse -File | Where-Object {
            $_.FullName -match '[\\/]Release[\\/]' -and
            ($_.Name -match '^(?:CL|link|Lib|Lib-link|MASM|NASM)(?:\.|-).*\.tlog$' -or $_.Extension -in @('.vcxproj', '.props', '.targets'))
        })
        foreach ($file in $all) {
            [void]$referenced.Add($file.FullName)
            [void]$mandatory.Add($file.FullName)
            if ($file.Name -notmatch '\.(?:read|write)\.\d+\.tlog$') { continue }
            try { $records = @(Read-WindowsBuildTrackingLog -Bytes ([IO.File]::ReadAllBytes($file.FullName))) }
            catch {
                # Preserve the original rejected input so a hosted failure can be
                # diagnosed after its ephemeral producer workspace is discarded.
                [IO.File]::WriteAllBytes((Join-Path $OutputRoot 'rejected-tracking-log.tlog'), [IO.File]::ReadAllBytes($file.FullName))
                [IO.File]::WriteAllText((Join-Path $OutputRoot 'rejected-tracking-log-path.txt'), $file.FullName)
                throw "Cannot parse original MSVC tracking log $($file.FullName): $($_.Exception.Message)"
            }
            $dependencyCount = 0
            foreach ($record in $records) {
                foreach ($path in @($record.primaries) + @($record.files)) {
                    [void]$referenced.Add($path)
                    # Linker/PDB/cache outputs can be transient. Source files,
                    # compiled objects and static/import libraries must exist.
                    if ([IO.Path]::GetExtension($path) -notin @('.pdb', '.idb', '.ilk', '.pch', '.tlog', '.lastbuildstate')) { [void]$mandatory.Add($path) }
                }
                $dependencyCount += $record.files.Count
            }
            $logs.Add([ordered]@{ path = Resolve-WindowsRetentionEntry -Roots $Roots -Path $file.FullName
                bytes = $file.Length; sha256 = Get-WindowsRetentionHash $file.FullName; groups = $records.Count; dependencyPaths = $dependencyCount })
        }
    }
    if (@($logs | Where-Object path -Match '/CL\.read\.\d+\.tlog$').Count -eq 0 -or
        @($logs | Where-Object path -Match '/link\.read\.\d+\.tlog$').Count -eq 0 -or
        @($logs | Where-Object path -Match '/Lib-link\.read\.\d+\.tlog$').Count -eq 0) { throw 'Real compiler, linker and static-library tracking records are all required.' }
    # Retain declared build parameters and original candidate license texts.
    # A license candidate does not establish that its component was used.
    foreach ($label in $Roots.Keys) {
        $root = [string]$Roots[$label]
        if ($label -in @('opencv', 'contrib', 'repo')) {
            $paths = @(& git -C $root ls-files)
            if ($LASTEXITCODE -ne 0) { throw 'Cannot enumerate original source license/build declarations.' }
            foreach ($relative in $paths) {
                $name = [IO.Path]::GetFileName($relative)
                if ($name -match '^(?:LICENSE.*|COPYING.*|NOTICE.*|README\.ijg|CMakeLists\.txt)$') {
                    [void]$referenced.Add((Join-Path $root $relative))
                }
            }
        } elseif ($label -in @('build', 'wrapper')) {
            foreach ($file in @(Get-ChildItem -LiteralPath $root -Recurse -File | Where-Object { $_.Name -eq 'CMakeCache.txt' -or $_.Extension -in @('.vcxproj', '.props', '.targets') })) { [void]$referenced.Add($file.FullName) }
        } elseif ($label -eq 'package-native') {
            foreach ($file in @(Get-ChildItem -LiteralPath $root -File)) { [void]$referenced.Add($file.FullName); [void]$mandatory.Add($file.FullName) }
        }
    }
    if ($Context.Contains('nativeBindings')) {
        foreach ($binding in $Context.nativeBindings) {
            foreach ($path in @($binding.buildPath, $binding.packagePath)) { [void]$referenced.Add($path); [void]$mandatory.Add($path) }
        }
    }
    $archivePath = Join-Path $OutputRoot 'msvc-build-inputs.zip'
    $archive = [IO.Compression.ZipFile]::Open($archivePath, [IO.Compression.ZipArchiveMode]::Create)
    $files = [Collections.Generic.List[object]]::new()
    $external = [Collections.Generic.List[object]]::new()
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $sorted = [string[]]@($referenced)
    [Array]::Sort($sorted, [StringComparer]::OrdinalIgnoreCase)
    try {
        foreach ($path in $sorted) {
            $entry = Resolve-WindowsRetentionEntry -Roots $Roots -Path $path
            if ($null -eq $entry) {
                if ($path -notmatch '(?i)^[a-z]:\\(?:Windows\\|Program Files(?: \(x86\))?\\(?:Windows Kits\\|Microsoft Visual Studio\\))') { throw "Unclassified external build input: $path" }
                $exists = Test-Path -LiteralPath $path -PathType Leaf
                $external.Add([ordered]@{ path = $path; exists = $exists; retained = $false
                    bytes = $(if ($exists) { (Get-Item -LiteralPath $path).Length } else { $null })
                    sha256 = $(if ($exists) { Get-WindowsRetentionHash $path } else { $null }) })
                continue
            }
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
                if ($mandatory.Contains($path)) { throw "Observed source/object/library no longer exists: $path" }
                $files.Add([ordered]@{ path = $entry; originalPath = $path; exists = $false; retained = $false; bytes = $null; sha256 = $null })
                continue
            }
            $file = Get-Item -LiteralPath $path
            $hash = Get-WindowsRetentionHash $path
            $retain = $file.Extension -notin @('.pch', '.pdb', '.idb', '.ilk')
            if (-not $names.Add($entry)) { throw 'Case-colliding snapshot entry.' }
            if ($retain) {
                Add-WindowsRetentionFile -Archive $archive -Path $path -Name $entry
            }
            $files.Add([ordered]@{ path = $entry; originalPath = $path; exists = $true; retained = $retain; bytes = $file.Length; sha256 = $hash })
        }
        $record = [ordered]@{ schemaVersion = 1; kind = 'msvc-build-input-retention'; context = $Context; roots = $Roots
            trackingLogs = @($logs | Sort-Object path); files = @($files | Sort-Object path); externalToolchainInputs = @($external | Sort-Object path)
            limits = [ordered]@{ componentAttributionComplete = $false; licenseReviewComplete = $false; vulnerabilityReviewComplete = $false
                precompiledCachesAndDebugSymbolsRetained = $false; externalToolchainFilesRetained = $false; finalReleaseSbomApproved = $false; publicationAllowed = $false } }
        $manifestPath = Join-Path $OutputRoot 'manifest.json'
        Save-WindowsRetentionJson -Path $manifestPath -Value $record
        Add-WindowsRetentionFile -Archive $archive -Path $manifestPath -Name 'manifest.json'
    } finally { $archive.Dispose() }
    Test-WindowsBuildInputSnapshot -Directory $OutputRoot
    return $record
}

function Test-WindowsBuildInputSnapshot {
    param([string]$Directory)
    $manifestPath = Join-Path $Directory 'manifest.json'
    $record = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if ($record.schemaVersion -ne 1 -or $record.kind -cne 'msvc-build-input-retention' -or
        @($record.limits.psobject.Properties | Where-Object { $_.Value -isnot [bool] -or $_.Value }).Count) { throw 'Input retention cannot imply complete attribution or approval.' }
    $expected = @{}
    foreach ($file in $record.files) {
        if ($file.path -notmatch '^roots/[a-z][a-z0-9-]*/[^:\\]+$' -or $file.path -match '(?:^|/)\.\.?($|/)' -or $expected.ContainsKey($file.path)) { throw 'Invalid or duplicated retained input path.' }
        $expected[$file.path] = $file
    }
    $archive = [IO.Compression.ZipFile]::OpenRead((Join-Path $Directory 'msvc-build-inputs.zip'))
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    try {
        foreach ($entry in $archive.Entries) {
            if (-not $seen.Add($entry.FullName) -or $entry.LastWriteTime.DateTime -ne [DateTime]::new(2000, 1, 1)) { throw 'Duplicated or noncanonical retained archive entry.' }
            $stream = $entry.Open()
            try { $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)).ToLowerInvariant() } finally { $stream.Dispose() }
            if ($entry.FullName -ceq 'manifest.json') {
                if ($hash -cne (Get-WindowsRetentionHash $manifestPath)) { throw 'Snapshot manifest bytes drifted.' }
            } elseif (-not $expected.ContainsKey($entry.FullName) -or -not $expected[$entry.FullName].retained -or
                $entry.Length -ne $expected[$entry.FullName].bytes -or $hash -cne $expected[$entry.FullName].sha256) { throw 'Snapshot input bytes drifted.' }
        }
        if (-not $seen.Contains('manifest.json') -or $seen.Count -ne (@($record.files | Where-Object retained).Count + 1)) { throw 'Snapshot archive entry closure drifted.' }
        foreach ($file in @($record.files | Where-Object retained)) { if (-not $seen.Contains($file.path)) { throw 'Retained input is missing from its archive.' } }
        foreach ($log in $record.trackingLogs) {
            if (-not $expected.ContainsKey($log.path) -or -not $expected[$log.path].retained -or $log.sha256 -cne $expected[$log.path].sha256) { throw 'Tracking log is not bound to original retained bytes.' }
            $stream = $archive.GetEntry($log.path).Open()
            $memory = [IO.MemoryStream]::new()
            try { $stream.CopyTo($memory); $parsed = @(Read-WindowsBuildTrackingLog -Bytes $memory.ToArray()) } finally { $stream.Dispose(); $memory.Dispose() }
            $dependencies = 0
            foreach ($group in $parsed) { $dependencies += $group.files.Count }
            if ($parsed.Count -ne $log.groups -or $dependencies -ne $log.dependencyPaths -or $log.bytes -ne $expected[$log.path].bytes) { throw 'Tracking group/dependency counts differ from original log bytes.' }
        }
        $expectedLogs = @($record.files | Where-Object { $_.retained -and $_.path -match '\.(?:read|write)\.\d+\.tlog$' } | Select-Object -ExpandProperty path | Sort-Object)
        if (($expectedLogs -join '|') -cne ((@($record.trackingLogs.path | Sort-Object)) -join '|')) { throw 'Tracking log inventory is incomplete.' }
        if ($record.context.hosted) {
            if ($record.context.rid -cne 'win-x64' -or $record.context.profile -cnotin @('full', 'mini') -or
                $record.context.sourceCommit -notmatch '^[0-9a-f]{40}$' -or [long]$record.context.runId -lt 1 -or
                @($record.context.nativeBindings).Count -ne @($record.context.nativeFiles).Count -or
                @($record.context.nativeBindings).Count -ne $(if ($record.context.profile -ceq 'full') { 18 } else { 7 })) { throw 'Hosted input snapshot native binding identity drifted.' }
            foreach ($binding in $record.context.nativeBindings) {
                foreach ($entry in @($binding.buildEntry, $binding.packageEntry)) {
                    if (-not $expected.ContainsKey($entry) -or -not $expected[$entry].retained -or
                        $expected[$entry].sha256 -cne $binding.sha256 -or $expected[$entry].bytes -ne $binding.bytes) { throw 'Retained build/package DLL bytes differ from the producer.' }
                }
            }
        }
    } finally { $archive.Dispose() }
}
