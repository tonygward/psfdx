# Functions for the PSFDX evaluation benchmark (docs/ai-evaluation.md). Dot-source this file; Invoke-PsfdxEval.ps1 uses it.
# Ground truth comes from raw `sf ... --json` calls made here, never from psfdx, so the PSFDX arm is not graded by its own code.
# Nothing here writes a credential: org details are reduced to the fields a task needs, and every saved text goes through Protect-EvalText.

$script:EvalTruthKinds = @('orgIdentity', 'soqlGroupCount', 'customFields', 'soqlCount', 'toolingMap', 'deployStatus', 'fieldDiff', 'coverageBelow', 'limitsAtLeast', 'deploySummary')

function Read-EvalTasks {
    Param([Parameter(Mandatory = $true)][string] $Path)
    $suite = [System.IO.File]::ReadAllText($Path) | ConvertFrom-Json
    return @($suite.tasks)
}

# The prompt for one task and arm. Both arms get the same question and answer format; only the tool instruction differs.
function Format-EvalPrompt {
    Param(
        [Parameter(Mandatory = $true)] $Task,
        [Parameter(Mandatory = $true)][hashtable] $Context,
        [Parameter(Mandatory = $true)][ValidateSet('psfdx', 'sf')][string] $Arm
    )
    $question = [string]$Task.prompt
    foreach ($key in @($Context.Keys)) { $question = $question.Replace('{' + $key + '}', [string]$Context[$key]) }
    if ($question -match '\{[A-Za-z]+\}') { throw "Task $($Task.id) needs a value for $($Matches[0]); pass it to Invoke-PsfdxEval.ps1." }
    $tools = 'Use the psfdx PowerShell modules (Import-Module psfdx) through PowerShell. The psfdx skill describes them.'
    if ($Arm -eq 'sf') { $tools = 'Use the Salesforce CLI (sf) directly with --json. Do not use the psfdx PowerShell modules.' }
    return @(
        $question
        ''
        $tools + ' Only read from the org: do not create, change, deploy or delete anything.'
        'End your reply with exactly one fenced json code block containing only the answer, in this shape:'
        [string]$Task.answer
    ) -join "`n"
}

# Runs `sf <arguments> --json` and returns the parsed JSON (the whole envelope). Used only for ground truth.
function Invoke-EvalSf {
    Param([Parameter(Mandatory = $true)][string[]] $Arguments)
    $text = (& sf @Arguments 2>$null | Out-String)
    if ([string]::IsNullOrWhiteSpace($text)) { throw "sf $($Arguments[0..1] -join ' ') returned nothing." }
    return ($text | ConvertFrom-Json)
}

function Get-EvalRecords {
    Param([Parameter(Mandatory = $true)][scriptblock] $Sf, [Parameter(Mandatory = $true)][string] $Org, [Parameter(Mandatory = $true)][string] $Query, [switch] $Tooling)
    $arguments = @('data', 'query', '--query', $Query, '--target-org', $Org, '--json')
    if ($Tooling) { $arguments += '--use-tooling-api' }
    $response = & $Sf $arguments
    if ($response.status -ne 0) { throw "Ground truth query failed in $($Org): $($response.message)" }
    return $response.result
}

function Get-EvalDeployResult {
    Param([Parameter(Mandatory = $true)][scriptblock] $Sf, [Parameter(Mandatory = $true)][string] $Org, [Parameter(Mandatory = $true)][string] $JobId)
    $response = & $Sf @('project', 'deploy', 'report', '--job-id', $JobId, '--target-org', $Org, '--json')
    # A failed deployment is reported with status 1 and the deployment result; only a report without one is an error.
    if ($response.result -and $response.result.id) { return $response.result }
    throw "Ground truth deploy report failed in $($Org): $($response.message)"
}

# The expected answer for a task, as an ordered dictionary in the task's answer shape.
function Get-EvalTruth {
    Param(
        [Parameter(Mandatory = $true)] $Task,
        [Parameter(Mandatory = $true)][hashtable] $Context,
        [Parameter(Mandatory = $false)][scriptblock] $Sf = { param($arguments) Invoke-EvalSf -Arguments $arguments }
    )
    $truth = $Task.truth
    $org = [string]$Context.org
    $answer = [ordered]@{}
    switch ([string]$truth.kind) {
        'orgIdentity' {
            $response = & $Sf @('org', 'display', '--target-org', $org, '--json')
            if ($response.status -ne 0) { throw "Ground truth org display failed: $($response.message)" }
            $answer.orgId = [string]$response.result.id
            $answer.username = [string]$response.result.username
        }
        'soqlGroupCount' {
            $counts = [ordered]@{}
            foreach ($row in @((Get-EvalRecords -Sf $Sf -Org $org -Query $truth.query).records)) { $counts[[string]$row.key] = [long]$row.n }
            $answer.counts = $counts
        }
        'customFields' {
            $response = & $Sf @('sobject', 'describe', '--sobject', [string]$truth.object, '--target-org', $org, '--json')
            if ($response.status -ne 0) { throw "Ground truth describe failed: $($response.message)" }
            $fields = [ordered]@{}
            foreach ($field in @($response.result.fields | Where-Object { $_.custom -eq $true } | Sort-Object name)) { $fields[[string]$field.name] = [string]$field.type }
            $answer.fields = $fields
        }
        'soqlCount' {
            $answer[[string]$truth.key] = [long](Get-EvalRecords -Sf $Sf -Org $org -Query $truth.query).totalSize
        }
        'toolingMap' {
            $map = [ordered]@{}
            foreach ($row in @((Get-EvalRecords -Sf $Sf -Org $org -Query $truth.query -Tooling).records | Sort-Object { [string]$_.($truth.name) })) { $map[[string]$row.($truth.name)] = $row.($truth.value) }
            $answer[[string]$truth.key] = $map
        }
        'deployStatus' {
            $result = Get-EvalDeployResult -Sf $Sf -Org $org -JobId ([string]$Context.jobId)
            $answer.status = [string]$result.status
            $answer.componentErrors = [long]$result.numberComponentErrors
        }
        'deploySummary' {
            $result = Get-EvalDeployResult -Sf $Sf -Org $org -JobId ([string]$Context.jobId)
            $answer.status = [string]$result.status
            $answer.failedComponents = @(@($result.details.componentFailures) | Where-Object { $_ } | ForEach-Object { [string]$_.fullName } | Sort-Object -Unique)
            $answer.failedTests = @(@($result.details.runTestResult.failures) | Where-Object { $_ } | ForEach-Object { [string]$_.name + '.' + [string]$_.methodName } | Sort-Object -Unique)
        }
        'fieldDiff' {
            $names = @{}
            foreach ($side in @(@('source', $org), @('target', [string]$Context.compareOrg))) {
                if ([string]::IsNullOrWhiteSpace($side[1])) { throw "Task $($Task.id) needs -CompareOrg." }
                $response = & $Sf @('sobject', 'describe', '--sobject', [string]$truth.object, '--target-org', $side[1], '--json')
                if ($response.status -ne 0) { throw "Ground truth describe failed in $($side[1]): $($response.message)" }
                $names[$side[0]] = @($response.result.fields | ForEach-Object { ([string]$_.name).ToLowerInvariant() })
            }
            $answer.onlyInSource = @($names.source | Where-Object { $names.target -notcontains $_ } | Sort-Object)
            $answer.onlyInTarget = @($names.target | Where-Object { $names.source -notcontains $_ } | Sort-Object)
        }
        'coverageBelow' {
            $below = foreach ($row in @((Get-EvalRecords -Sf $Sf -Org $org -Query 'SELECT ApexClassOrTrigger.Name, NumLinesCovered, NumLinesUncovered FROM ApexCodeCoverageAggregate' -Tooling).records)) {
                $lines = [long]$row.NumLinesCovered + [long]$row.NumLinesUncovered
                if ($lines -gt 0 -and ((100.0 * [long]$row.NumLinesCovered / $lines) -lt [double]$truth.threshold)) { [string]$row.ApexClassOrTrigger.Name }
            }
            $answer.below = @($below | Sort-Object -Unique)
        }
        'limitsAtLeast' {
            $response = & $Sf @('org', 'list', 'limits', '--target-org', $org, '--json')
            if ($response.status -ne 0) { throw "Ground truth limits failed: $($response.message)" }
            $answer.limits = @(@($response.result) | Where-Object { [double]$_.max -gt 0 -and ((100.0 * ([double]$_.max - [double]$_.remaining) / [double]$_.max) -ge [double]$truth.threshold) } | ForEach-Object { [string]$_.name } | Sort-Object)
        }
        default { throw "Unknown truth kind '$($truth.kind)' in task $($Task.id)." }
    }
    return $answer
}

# The answer an agent gave: the last fenced json block in its final text, or $null when there is none or it does not parse.
function ConvertFrom-EvalAnswer {
    Param([Parameter(Mandatory = $false)][AllowEmptyString()][AllowNull()][string] $Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $blocks = [regex]::Matches($Text, '(?s)```json\s*(.*?)```')
    if ($blocks.Count -eq 0) { return $null }
    try { return ($blocks[$blocks.Count - 1].Groups[1].Value | ConvertFrom-Json -ErrorAction Stop) } catch { return $null }
}

# A canonical string for a value: maps by lower-case key, lists as sorted sets, numbers to two decimal places, strings trimmed
# and lower-case. Two answers that mean the same thing get the same string.
function ConvertTo-EvalCanonical {
    Param([Parameter(Mandatory = $false)][AllowNull()] $Value)
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [System.Collections.IDictionary] -or $Value -is [System.Management.Automation.PSCustomObject]) {
        $pairs = @()
        $keys = if ($Value -is [System.Collections.IDictionary]) { @($Value.Keys) } else { @($Value.PSObject.Properties.Name) }
        foreach ($key in $keys) { $pairs += ([string]$key).Trim().ToLowerInvariant() + '=' + (ConvertTo-EvalCanonical -Value $Value.$key) }
        return '{' + ((@($pairs) | Sort-Object) -join ';') + '}'
    }
    if (($Value -is [System.Collections.IEnumerable]) -and -not ($Value -is [string])) {
        return '[' + ((@($Value | ForEach-Object { ConvertTo-EvalCanonical -Value $_ }) | Sort-Object -Unique) -join ';') + ']'
    }
    if ($Value -is [bool]) { return $Value.ToString().ToLowerInvariant() }
    $number = 0.0
    if (($Value -is [ValueType]) -or [double]::TryParse([string]$Value, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$number)) {
        if ($Value -is [ValueType]) { $number = [double]$Value }
        return ([math]::Round($number, 2)).ToString('0.##', [System.Globalization.CultureInfo]::InvariantCulture)
    }
    return ([string]$Value).Trim().ToLowerInvariant()
}

# Scores an answer against the truth: each top-level key is right or wrong; the run is correct only when every key is right.
function Compare-EvalAnswer {
    Param([Parameter(Mandatory = $true)][System.Collections.IDictionary] $Expected, [Parameter(Mandatory = $false)][AllowNull()] $Actual)
    $mismatches = New-Object System.Collections.Generic.List[string]
    $right = 0
    foreach ($key in @($Expected.Keys)) {
        $actualValue = $null
        if ($null -ne $Actual -and $null -ne $Actual.PSObject.Properties[$key]) { $actualValue = $Actual.$key }
        if ((ConvertTo-EvalCanonical -Value $Expected[$key]) -eq (ConvertTo-EvalCanonical -Value $actualValue)) { $right++ } else { $mismatches.Add([string]$key) }
    }
    $total = @($Expected.Keys).Count
    $score = 0.0
    if ($total -gt 0) { $score = [math]::Round($right / $total, 2) }
    return [pscustomobject]@{ Correct = ($null -ne $Actual -and $mismatches.Count -eq 0); Score = $score; Mismatches = $mismatches.ToArray(); Answered = ($null -ne $Actual) }
}

# Facts from a `claude -p --output-format stream-json --verbose` transcript: agent tool calls (separately from sf calls, which the
# sf shim counts), tokens, time, turns, cost, errors and the final text.
function Read-EvalTranscript {
    Param([Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]] $Lines)
    $tools = New-Object System.Collections.Generic.List[string]
    $commands = New-Object System.Collections.Generic.List[string]
    $toolErrors = 0
    $final = $null
    foreach ($line in $Lines) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try { $event = $line | ConvertFrom-Json -ErrorAction Stop } catch { continue }
        if ($event.type -eq 'assistant' -and $event.message.content) {
            foreach ($block in @($event.message.content)) {
                if ($block.type -eq 'tool_use') {
                    $tools.Add([string]$block.name)
                    if ($block.input -and $block.input.command) { $commands.Add([string]$block.input.command) }
                }
            }
        } elseif ($event.type -eq 'user' -and $event.message.content) {
            foreach ($block in @($event.message.content)) { if ($block.type -eq 'tool_result' -and $block.is_error -eq $true) { $toolErrors++ } }
        } elseif ($event.type -eq 'result') {
            $final = $event
        }
    }
    $usage = $null
    if ($final) { $usage = $final.usage }
    $facts = [ordered]@{}
    $facts['ToolCalls'] = $tools.Count
    $facts['ToolNames'] = $tools.ToArray()
    $facts['Commands'] = $commands.ToArray()
    $facts['ToolErrors'] = $toolErrors
    $facts['InputTokens'] = Get-EvalProperty -InputObject $usage -Name 'input_tokens'
    $facts['OutputTokens'] = Get-EvalProperty -InputObject $usage -Name 'output_tokens'
    $facts['CacheReadTokens'] = Get-EvalProperty -InputObject $usage -Name 'cache_read_input_tokens'
    $facts['CacheCreationTokens'] = Get-EvalProperty -InputObject $usage -Name 'cache_creation_input_tokens'
    $facts['DurationMs'] = Get-EvalProperty -InputObject $final -Name 'duration_ms'
    $facts['Turns'] = Get-EvalProperty -InputObject $final -Name 'num_turns'
    $facts['CostUsd'] = Get-EvalProperty -InputObject $final -Name 'total_cost_usd'
    $facts['IsError'] = ($null -eq $final) -or ((Get-EvalProperty -InputObject $final -Name 'is_error') -eq $true)
    $facts['FinalText'] = Get-EvalProperty -InputObject $final -Name 'result'
    return [pscustomobject]$facts
}

function Get-EvalProperty {
    Param([Parameter(Mandatory = $false)][AllowNull()] $InputObject, [Parameter(Mandatory = $true)][string] $Name)
    if ($null -eq $InputObject -or $null -eq $InputObject.PSObject.Properties[$Name]) { return $null }
    return $InputObject.$Name
}

# Removes Salesforce credentials from text before it is saved: access tokens, refresh tokens, sfdx auth URLs and bearer headers.
function Protect-EvalText {
    Param([Parameter(Mandatory = $false)][AllowEmptyString()][AllowNull()][string] $Text)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    $out = [regex]::Replace($Text, '00D[A-Za-z0-9]{12,15}![A-Za-z0-9._\-]+', '<redacted-access-token>')
    $out = [regex]::Replace($out, 'force://[^\s"''<>]+', '<redacted-auth-url>')
    $out = [regex]::Replace($out, '(?i)(bearer\s+)[A-Za-z0-9._!\-]+', '$1<redacted>')
    $out = [regex]::Replace($out, '(?i)("?(accessToken|refreshToken|sfdxAuthUrl|clientSecret|password|privateKey)"?\s*[:=]\s*)"[^"]*"', '$1"<redacted>"')
    # The same fields inside a JSON string, as stream-json embeds tool output: \"refreshToken\":\"...\" (any depth of escaping).
    $out = [regex]::Replace($out, '(?i)((\\+)"(accessToken|refreshToken|sfdxAuthUrl|clientSecret|password|privateKey)\2"\s*:\s*)\2"(?:(?!\2").)*?\2"', '$1$2"<redacted>$2"')
    return $out
}

# The protocol rule: the sf arm must not use psfdx commands, and the psfdx arm must use at least one.
function Test-EvalProtocol {
    Param([Parameter(Mandatory = $true)][ValidateSet('psfdx', 'sf')][string] $Arm, [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]] $Commands)
    $usesPsfdx = @($Commands | Where-Object { $_ -match '\b[A-Z][a-z]+-Salesforce[A-Za-z]+\b' -or $_ -match 'Import-Module\s+psfdx' }).Count -gt 0
    if ($Arm -eq 'sf') { return -not $usesPsfdx }
    return $usesPsfdx
}

function Get-EvalStatistic {
    Param([Parameter(Mandatory = $false)][AllowEmptyCollection()][double[]] $Values)
    $items = @($Values | Where-Object { $null -ne $_ })
    if ($items.Count -eq 0) { return [pscustomobject]@{ Mean = $null; StdDev = $null; Min = $null; Max = $null } }
    $mean = ($items | Measure-Object -Average).Average
    $variance = 0.0
    if ($items.Count -gt 1) { $variance = (($items | ForEach-Object { ($_ - $mean) * ($_ - $mean) }) | Measure-Object -Sum).Sum / ($items.Count - 1) }
    return [pscustomobject]@{ Mean = [math]::Round($mean, 2); StdDev = [math]::Round([math]::Sqrt($variance), 2); Min = ($items | Measure-Object -Minimum).Minimum; Max = ($items | Measure-Object -Maximum).Maximum }
}

# One row per task and arm. Correctness counts every run; efficiency is measured over correct runs only, as the method requires.
function Measure-EvalSummary {
    Param([Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]] $Results)
    $rows = foreach ($group in @($Results | Group-Object -Property TaskId, Arm | Sort-Object Name)) {
        $runs = @($group.Group)
        $valid = @($runs | Where-Object { $_.ProtocolOk -and -not $_.OrgChanged })
        $correct = @($valid | Where-Object { $_.Correct })
        $accuracy = $null
        if ($valid.Count -gt 0) { $accuracy = [math]::Round($correct.Count / $valid.Count, 2) }
        $row = [ordered]@{}
        $row['TaskId'] = $runs[0].TaskId
        $row['Arm'] = $runs[0].Arm
        $row['Runs'] = $runs.Count
        $row['ValidRuns'] = $valid.Count
        $row['CorrectRuns'] = $correct.Count
        $row['Accuracy'] = $accuracy
        $row['MeanScore'] = (Get-EvalStatistic -Values @($valid | ForEach-Object { [double]$_.Score })).Mean
        foreach ($name in 'ToolCalls', 'SfCalls', 'InputTokens', 'OutputTokens', 'Seconds') {
            $row[$name] = Get-EvalStatistic -Values @($correct | ForEach-Object { $_.$name } | Where-Object { $null -ne $_ } | ForEach-Object { [double]$_ })
        }
        $row['ProtocolViolations'] = @($runs | Where-Object { -not $_.ProtocolOk }).Count
        $row['Errors'] = @($runs | Where-Object { $_.IsError }).Count
        [pscustomobject]$row
    }
    return @($rows)
}

function Format-EvalReport {
    Param([Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]] $Summary, [Parameter(Mandatory = $true)] $Config)
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# PSFDX evaluation results')
    $lines.Add('')
    $lines.Add(('Model {0}; {1} runs per task and arm; psfdx {2} at commit {3}; Salesforce CLI {4}; Claude Code {5}; tasks file sha256 {6}.' -f $Config.model, $Config.runs, $Config.psfdxVersion, $Config.commit, $Config.sfVersion, $Config.claudeVersion, $Config.tasksSha256))
    $lines.Add('')
    $lines.Add('Correctness comes first. Efficiency columns are means over correct runs only (standard deviation in brackets); a dash means no correct run. Runs that broke the protocol or ran while the org changed are excluded.')
    $lines.Add('')
    $lines.Add('| Task | Arm | Correct | Accuracy | Agent tool calls | sf calls | Input tokens | Output tokens | Seconds |')
    $lines.Add('| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |')
    $cell = { param($s) if ($null -eq $s -or $null -eq $s.Mean) { '-' } else { [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0} ({1})', $s.Mean, $s.StdDev) } }
    foreach ($row in $Summary) {
        $accuracy = '-'
        # Formatted by hand: the P format follows the current culture (67 % on some systems).
        if ($null -ne $row.Accuracy) { $accuracy = ([string][math]::Round([double]$row.Accuracy * 100)) + '%' }
        $lines.Add(('| {0} | {1} | {2}/{3} | {4} | {5} | {6} | {7} | {8} | {9} |' -f $row.TaskId, $row.Arm, $row.CorrectRuns, $row.ValidRuns, $accuracy, (& $cell $row.ToolCalls), (& $cell $row.SfCalls), (& $cell $row.InputTokens), (& $cell $row.OutputTokens), (& $cell $row.Seconds)))
    }
    return ($lines -join "`n") + "`n"
}

# Puts an `sf` wrapper first on PATH that logs each call (one line) and runs the real CLI, so sf calls are counted the same way in both arms.
function New-EvalSfShim {
    Param([Parameter(Mandatory = $true)][string] $Folder, [Parameter(Mandatory = $true)][string] $LogFile, [Parameter(Mandatory = $true)][string] $RealSf)
    New-Item -ItemType Directory -Path $Folder -Force | Out-Null
    $onWindows = [System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([System.Runtime.InteropServices.OSPlatform]::Windows)
    if ($onWindows) {
        $shim = Join-Path $Folder 'sf.cmd'
        [System.IO.File]::WriteAllText($shim, ("@echo sf %1 %2 %3>>`"{0}`"`r`n@call `"{1}`" %*`r`n" -f $LogFile, $RealSf))
    } else {
        $shim = Join-Path $Folder 'sf'
        [System.IO.File]::WriteAllText($shim, ("#!/usr/bin/env bash`necho ""sf `$1 `$2 `$3"" >> '{0}'`nexec '{1}' ""`$@""`n" -f $LogFile, $RealSf))
        & chmod +x $shim
    }
    return $shim
}
