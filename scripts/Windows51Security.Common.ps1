Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'WindowsBuildInputRetention.Common.ps1')

function Assert-Windows51Security([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Get-Windows51SecurityHash([string]$Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Read-Windows51SecurityTrackingLog([byte[]]$Bytes) {
    # MSBuild creates zero-byte placeholder read/write logs for unused tasks.
    # Retain those bytes, but only nonempty BOM-bearing logs establish inputs.
    if ($Bytes.Length -eq 0) { return @() }
    Read-WindowsBuildTrackingLog $Bytes
}

function Test-Windows51SecurityDependencyLog([string]$Name) {
    # CustomBuild logs have a task-specific format and do not establish the
    # C++ compiler/archive/linker chain. Keep them as opaque original bytes.
    return $Name -match '(?i)(?:^|[\\/])(?:CL|Lib-link|link)\.(?:read|write)\.\d+\.tlog$'
}

function Get-Windows51SecurityFile([string]$Path, [string]$Name) {
    [ordered]@{ path = $Name; bytes = (Get-Item -LiteralPath $Path).Length; sha256 = Get-Windows51SecurityHash $Path }
}

function Get-Windows51SecurityPeMachine([byte[]]$Bytes) {
    Assert-Windows51Security ($Bytes.Length -ge 128 -and $Bytes[0] -eq 77 -and $Bytes[1] -eq 90) 'Invalid security probe PE.'
    $offset = [BitConverter]::ToInt32($Bytes, 60)
    Assert-Windows51Security ($offset -ge 64 -and $offset + 24 -le $Bytes.Length -and [BitConverter]::ToUInt32($Bytes, $offset) -eq 17744) 'Invalid security probe PE header.'
    [int][BitConverter]::ToUInt16($Bytes, $offset + 4)
}

function Assert-Windows51FixedProbe($Result) {
    Assert-Windows51Security ($Result.protobufVersion -eq 3019001 -and $Result.fixedBehaviorFailures -eq 0 -and @($Result.rows).Count -eq 18) 'Expected all 18 fixed MessageSet cases.'
    foreach ($row in $Result.rows) {
        Assert-Windows51Security ($row.parsed -eq $true -and $row.matchesFixedBehavior -eq $true -and $row.unknownFields -eq 1) 'A MessageSet case does not match fixed behavior.'
    }
    Assert-Windows51Security ($Result.rows[-2].inputBytes -eq 32902 -and $Result.rows[-2].payloadBytes -eq 32768) 'Amplification regression differs.'
}

function Assert-Windows51ProbeMachine([byte[]]$Bytes, [string]$Rid) {
    Assert-Windows51Security ($Rid -cin @('win-arm64', 'win-x86')) 'Unsupported security probe RID.'
    $machine = Get-Windows51SecurityPeMachine $Bytes
    Assert-Windows51Security ($machine -eq $(if ($Rid -ceq 'win-arm64') { 0xaa64 } else { 0x014c })) 'Probe executable has a foreign architecture.'
}

function Invoke-Windows51SecurityProcess([string]$Executable, [string[]]$Arguments, [string]$Directory, [string]$Prefix, [int]$TimeoutSeconds) {
    $process = [Diagnostics.Process]::new()
    $process.StartInfo.FileName = $Executable
    $process.StartInfo.WorkingDirectory = $Directory
    $process.StartInfo.UseShellExecute = $false
    $process.StartInfo.CreateNoWindow = $true
    $process.StartInfo.RedirectStandardOutput = $true
    $process.StartInfo.RedirectStandardError = $true
    foreach ($argument in $Arguments) { [void]$process.StartInfo.ArgumentList.Add($argument) }
    Assert-Windows51Security ($process.Start()) 'Cannot start security probe process.'
    $stdout = [IO.MemoryStream]::new(); $stderr = [IO.MemoryStream]::new()
    try {
        $outTask = $process.StandardOutput.BaseStream.CopyToAsync($stdout)
        $errTask = $process.StandardError.BaseStream.CopyToAsync($stderr)
        $completed = $process.WaitForExit($TimeoutSeconds * 1000)
        if (-not $completed) { $process.Kill($true); $process.WaitForExit() }
        $outTask.GetAwaiter().GetResult(); $errTask.GetAwaiter().GetResult()
        [IO.File]::WriteAllBytes($Prefix + '.stdout.log', $stdout.ToArray())
        [IO.File]::WriteAllBytes($Prefix + '.stderr.log', $stderr.ToArray())
        Assert-Windows51Security $completed 'Security probe process timed out.'
        Assert-Windows51Security ($process.ExitCode -eq 0) ('Security probe process failed: ' + $Prefix)
    } finally { $stdout.Dispose(); $stderr.Dispose(); $process.Dispose() }
}

function Read-Windows51SecuritySnapshot([string]$Directory) {
    $record = Get-Content -LiteralPath (Join-Path $Directory 'build.json') -Raw | ConvertFrom-Json
    Assert-Windows51Security ($record.schemaVersion -eq 1 -and $record.status -ceq 'verified-hosted-security-build-only' -and
        $record.rid -cin @('win-arm64', 'win-x86') -and $record.profile -cin @('full', 'mini') -and
        -not ($record.rid -ceq 'win-x86' -and $record.profile -ceq 'mini') -and $record.sourceCommit -match '^[0-9a-f]{40}$' -and
        [long]$record.runId -gt 0 -and $record.cve -ceq 'CVE-2022-1941') 'Security build identity differs.'
    $limitNames = @('allRidsRemediated', 'historicalCandidatesRemediated', 'completeThirdPartyReview', 'finalLinkedMemberSelectionProven', 'finalReleaseSbomApproved', 'activeIdentityPromoted', 'publicationAllowed')
    Assert-Windows51Security ((@($record.limits.psobject.Properties.Name | Sort-Object) -join '|') -ceq (@($limitNames | Sort-Object) -join '|')) 'Security completion boundaries are incomplete.'
    foreach ($property in $record.limits.psobject.Properties) {
        Assert-Windows51Security ($property.Value -is [bool] -and $property.Value -eq $false) 'Security build overstates completion.'
    }
    $archivePath = Join-Path $Directory 'inputs.zip'
    Assert-Windows51Security ($record.archive.path -ceq 'inputs.zip' -and (Get-Item $archivePath).Length -eq $record.archive.bytes -and
        (Get-Windows51SecurityHash $archivePath) -ceq $record.archive.sha256) 'Security input archive differs.'
    $expected = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($file in $record.files) {
        Assert-Windows51Security ($file.path -notmatch '[:\\]|(?:^|/)\.\.?(?:/|$)|^/' -and -not $expected.ContainsKey($file.path)) 'Unsafe or duplicate security input.'
        $expected.Add($file.path, $file)
    }
    $archive = [IO.Compression.ZipFile]::OpenRead($archivePath)
    $files = [Collections.Generic.Dictionary[string, byte[]]]::new([StringComparer]::OrdinalIgnoreCase)
    try {
        foreach ($entry in $archive.Entries) {
            Assert-Windows51Security ($expected.ContainsKey($entry.FullName) -and -not $files.ContainsKey($entry.FullName) -and
                $entry.LastWriteTime.DateTime -eq [DateTime]::new(2000, 1, 1)) 'Unexpected security archive entry.'
            $stream = $entry.Open(); $memory = [IO.MemoryStream]::new()
            try { $stream.CopyTo($memory); $bytes = $memory.ToArray() } finally { $stream.Dispose(); $memory.Dispose() }
            $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
            Assert-Windows51Security ($bytes.Length -eq $expected[$entry.FullName].bytes -and $hash -ceq $expected[$entry.FullName].sha256) 'Security snapshot bytes differ.'
            $files.Add($entry.FullName, $bytes)
        }
    } finally { $archive.Dispose() }
    Assert-Windows51Security ($files.Count -eq $expected.Count) 'Incomplete security snapshot.'
    $fixed = [ordered]@{ 'extension_set_inl.h' = '54935d04afab2bd448d8637447fbdf3443c60f48718fed9d27b6a82515ace69f'
        'wire_format.cc' = '52d8c266a2e3e426b8afa15e7b26b36835eef730256026d0be2172dcbf6373a6'
        'wire_format_lite.h' = 'b0917bc93e9c7cbc2e6109a5f3f7891ec4f6825c5e893327539e3bb4bb5949d2' }
    Assert-Windows51Security ($record.sourcePatch.CheckOnly -eq $true -and $record.sourcePatch.Cve -ceq 'CVE-2022-1941' -and
        $record.sourcePatch.Sha256 -ceq 'db231c523bea3fa5e79e8739a796d78fb42ed4b60a1ae60ed483f63229cf41f2' -and
        @($record.sourcePatch.Targets).Count -eq 3) 'Reviewed source-patch receipt differs.'
    foreach ($name in $fixed.Keys) {
        $path = '3rdparty/protobuf/src/google/protobuf/' + $name
        $text = [Text.Encoding]::UTF8.GetString($files['source/' + $path]).Replace("`r`n", "`n")
        $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($text))).ToLowerInvariant()
        $target = @($record.sourcePatch.Targets | Where-Object Path -CEQ $path)
        Assert-Windows51Security ($hash -ceq $fixed[$name] -and $target.Count -eq 1 -and $target[0].Sha256 -ceq $expected['source/' + $path].sha256) 'Snapshot source is not the reviewed fix.'
    }
    $toolPaths = @('.github/workflows/windows-51-security-rebuild.yml', 'scripts/Collect-Windows51SecurityBuild.ps1',
        'scripts/Windows51Security.Common.ps1', 'scripts/WindowsBuildInputRetention.Common.ps1', 'scripts/Test-Windows51SecurityBuild.ps1',
        'scripts/Apply-Protobuf51SecurityPatch.ps1', 'tools/ProtobufMessageSetProbe/Program.cpp',
        'packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch')
    Assert-Windows51Security ((@($record.sourceInputs.path | Sort-Object) -join '|') -ceq (@($toolPaths | Sort-Object) -join '|')) 'Security tooling inventory is incomplete.'
    foreach ($inputFile in $record.sourceInputs) {
        Assert-Windows51Security ($expected.ContainsKey('executed/' + $inputFile.path) -and
            $expected['executed/' + $inputFile.path].sha256 -ceq $inputFile.sha256) 'Executed security input differs.'
    }
    if ($record.profile -ceq 'full') {
        Assert-Windows51Security ($record.protobufBuilt -eq $true -and $null -ne $record.probe -and
            $files.ContainsKey('library/libprotobuf.lib') -and $record.probe.library.sha256 -ceq $expected['library/libprotobuf.lib'].sha256) 'Missing actual compiled Protobuf library.'
        Assert-Windows51FixedProbe $record.probe.result
        Assert-Windows51Security ($record.probe.compileExitCode -eq 0 -and $record.probe.executeExitCode -eq 0 -and
            $record.probe.timeoutSeconds -eq 15 -and $null -eq $record.probe.addressSpaceLimitBytes) 'Probe execution limits or result differ.'
        Assert-Windows51ProbeMachine $files['probe/probe.exe'] $record.rid
        Assert-Windows51Security ($record.probe.binary.sha256 -ceq $expected['probe/probe.exe'].sha256 -and
            ($record.probe.result | ConvertTo-Json -Depth 20 -Compress) -ceq ([Text.Encoding]::UTF8.GetString($files['probe/execute.stdout.log']) | ConvertFrom-Json | ConvertTo-Json -Depth 20 -Compress) -and
            $files['probe/execute.stderr.log'].Length -eq 0) 'Probe binary or raw result differs.'
        $libraryWritten = $false; $libraryLinked = $false; $dnnWritten = $false
        $sourceSeen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $dnn = @($record.nativeBindings | Where-Object { $_.buildPath -match '[\\/]opencv_dnn510\.dll$' })
        Assert-Windows51Security ($dnn.Count -eq 1) 'Missing exact DNN native output binding.'
        foreach ($name in $files.Keys) {
            if ($name -notlike 'tracking/*' -or -not (Test-Windows51SecurityDependencyLog $name)) { continue }
            $groups = @(Read-Windows51SecurityTrackingLog $files[$name])
            foreach ($group in $groups) {
                if ($name -match '(?i)libprotobuf\.tlog/CL\.read\.1\.tlog$') {
                    foreach ($path in @($group.primaries) + @($group.files)) { [void]$sourceSeen.Add($path) }
                }
                if ($name -match '(?i)libprotobuf\.tlog/Lib-link\.write\.1\.tlog$' -and $group.files -icontains $record.probe.libraryBuildPath) { $libraryWritten = $true }
                if ($name -match '(?i)opencv_dnn\.tlog/link\.read\.1\.tlog$' -and $group.files -icontains $record.probe.libraryBuildPath) { $libraryLinked = $true }
                if ($name -match '(?i)opencv_dnn\.tlog/link\.write\.1\.tlog$' -and $group.files -icontains $dnn[0].buildPath) { $dnnWritten = $true }
            }
        }
        Assert-Windows51Security ($libraryWritten -and $libraryLinked -and $dnnWritten) 'Compiled archive-to-DNN input/output chain is missing.'
        foreach ($name in $fixed.Keys) { Assert-Windows51Security ($sourceSeen.Contains((Join-Path $record.sourceRoot ('3rdparty/protobuf/src/google/protobuf/' + $name)))) 'A fixed source is absent from actual compiler inputs.' }
    } else {
        Assert-Windows51Security ($record.protobufBuilt -eq $false -and $null -eq $record.probe -and
            -not $files.ContainsKey('library/libprotobuf.lib') -and @($files.Keys | Where-Object { $_ -like 'tracking/*libprotobuf*' }).Count -eq 0) 'Mini unexpectedly compiled Protobuf.'
    }
    [pscustomobject]@{ Record = $record; Files = $files }
}
