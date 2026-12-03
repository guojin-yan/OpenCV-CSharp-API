# Historical receipts retain their executed whole-file hash and SDK selection.
# Android is an independent producer, audited by Test-Android51PreviewWorkflow.
# The exact SDK pin is a reviewed source transition, not a new historical run.
function ConvertTo-51RuntimeInputComparison {
    param(
        [Parameter(Mandatory)][string]$Text,
        [string[]]$IndependentJobs = @(),
        [switch]$CurrentSource
    )
    $text = $Text.Replace("`r`n", "`n").Replace("`r", "`n")
    $sdkPattern = '(?m)^          dotnet-version: \|\n            10\.0\.(?<patch>x|401)\n            9\.0\.316\n            8\.0\.423\n'
    $sdkBlocks = [regex]::Matches($text, $sdkPattern)
    if ($sdkBlocks.Count -ne 5 -or ($CurrentSource -and @($sdkBlocks | Where-Object { $_.Groups['patch'].Value -cne '401' }).Count -ne 0)) {
        throw 'Runtime-input history requires five reviewed SDK blocks; current source must pin 10.0.401.'
    }
    $text = [regex]::Replace($text, $sdkPattern, {
        param($match)
        $match.Value.Replace('            10.0.401', '            10.0.x')
    })
    foreach ($job in @('produce-android') + $IndependentJobs) {
        if ($job -cnotin @('produce-android', 'produce', 'produce-container')) { throw 'Unknown independent runtime-input job.' }
        $pattern = '(?ms)^  ' + [regex]::Escape($job) + ':\n.*?(?=^  [a-z][a-z0-9-]*:$|\z)'
        if ([regex]::Matches($text, $pattern).Count -ne 1) { throw "Independent runtime-input job is missing or ambiguous: $job" }
        $text = [regex]::Replace($text, $pattern, '')
    }
    return $text.TrimEnd() + "`n"
}

function Assert-51RuntimeInputHistory {
    param(
        [Parameter(Mandatory)][string]$CurrentText,
        [Parameter(Mandatory)][string]$ExecutedText,
        [string[]]$IndependentJobs = @()
    )
    $current = ConvertTo-51RuntimeInputComparison -Text $CurrentText -IndependentJobs $IndependentJobs -CurrentSource
    $executed = ConvertTo-51RuntimeInputComparison -Text $ExecutedText -IndependentJobs $IndependentJobs
    if ($current -cne $executed) { throw 'Runtime-input source outside independently audited jobs and the exact SDK pin transition changed.' }
}
