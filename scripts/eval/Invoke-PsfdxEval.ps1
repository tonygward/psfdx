<#
.SYNOPSIS
Runs the PSFDX evaluation benchmark: the same Salesforce tasks with the PSFDX skill and with the raw Salesforce CLI, several times each.

.DESCRIPTION
For every task, arm and run it starts a fresh `claude -p` session in its own empty folder, with the same model, prompt, tools and budget.
The psfdx arm has the skill installed in that folder; the sf arm has no skill and is told to use sf directly. An sf wrapper put first on
PATH counts the Salesforce CLI calls in both arms. The ground truth is computed with raw sf before and after the runs, so a task whose
org data changed during the runs is flagged and left out of the summary. Results (results.jsonl, summary.md, config.json and each run's
redacted transcript) go to -OutputDir and contain no credentials. See docs/ai-evaluation.md.

Use a sandbox and, ideally, a read-only user: the agent runs commands in the org. The prompts ask it only to read.

.EXAMPLE
./scripts/eval/Invoke-PsfdxEval.ps1 -Org eval-sandbox -CompareOrg eval-uat -JobId 0Af000000000001AAA -Model claude-sonnet-5-5 -Runs 3 -OutputDir ./eval-results/2026-11-28

.EXAMPLE
./scripts/eval/Invoke-PsfdxEval.ps1 -Org eval-sandbox -Model claude-sonnet-5-5 -TaskId T02-accounts-by-industry -Runs 1 -OutputDir $env:TEMP/eval -DryRun
Print the prompts and the planned runs without starting an agent.
#>
[CmdletBinding()]
Param(
    [Parameter(Mandatory = $true)][string] $Org,
    [Parameter(Mandatory = $false)][string] $CompareOrg,
    [Parameter(Mandatory = $false)][string] $JobId,
    [Parameter(Mandatory = $true)][string] $Model,
    [Parameter(Mandatory = $false)][ValidateRange(1, 50)][int] $Runs = 3,
    [Parameter(Mandatory = $false)][string[]] $TaskId,
    [Parameter(Mandatory = $false)][ValidateSet('psfdx', 'sf')][string[]] $Arm = @('psfdx', 'sf'),
    [Parameter(Mandatory = $false)][double] $MaxBudgetUsd = 1.0,
    [Parameter(Mandatory = $false)][int] $TimeoutMinutes = 15,
    [Parameter(Mandatory = $true)][string] $OutputDir,
    [Parameter(Mandatory = $false)][string] $SkillPath,
    [Parameter(Mandatory = $false)][string] $PsfdxModulePath,
    [Parameter(Mandatory = $false)][string[]] $AllowedTools,
    [Parameter(Mandatory = $false)][int] $Seed = 326,
    [Parameter(Mandatory = $false)][switch] $DryRun
)
$ErrorActionPreference = 'Stop'
# Paths are made absolute now: each agent runs in its own folder, where a relative path would point somewhere else.
foreach ($name in 'SkillPath', 'PsfdxModulePath') {
    $value = Get-Variable -Name $name -ValueOnly
    if ($value) { Set-Variable -Name $name -Value (Resolve-Path -LiteralPath $value -ErrorAction Stop).ProviderPath }
}
$here = $PSScriptRoot
$root = Split-Path -Parent (Split-Path -Parent $here)
. (Join-Path $here 'PsfdxEval.ps1')
if (-not $SkillPath) { $SkillPath = Join-Path (Join-Path $root 'skills') 'psfdx' }
$tasksFile = Join-Path $here 'tasks.json'
$tasks = @(Read-EvalTasks -Path $tasksFile)
if ($TaskId) { $tasks = @($tasks | Where-Object { $TaskId -contains $_.id }) }
if ($tasks.Count -eq 0) { throw 'No tasks selected.' }
$context = @{ org = $Org }
if ($CompareOrg) { $context.compareOrg = $CompareOrg }
if ($JobId) { $context.jobId = $JobId }
# Fail now, not halfway through, when a task needs a value that was not given.
foreach ($task in $tasks) { $null = Format-EvalPrompt -Task $task -Context $context -Arm 'sf' }

$onWindows = [System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([System.Runtime.InteropServices.OSPlatform]::Windows)
if (-not $AllowedTools) {
    $AllowedTools = @('Bash', 'Read')
    if ($onWindows) { $AllowedTools += 'PowerShell' }
}
$flags = @('--print', '--output-format', '--verbose', '--model', '--max-budget-usd', '--no-session-persistence', '--setting-sources', '--allowedTools')

# The plan: every (run, task, arm) in a fixed shuffled order, so neither arm always runs first.
$random = New-Object System.Random($Seed)
$plan = @(foreach ($n in 1..$Runs) { foreach ($task in $tasks) { foreach ($a in $Arm) { [pscustomobject]@{ Run = $n; Task = $task; Arm = $a; Order = $random.Next() } } } }) | Sort-Object Run, Order
if ($DryRun) {
    foreach ($item in $plan) { Write-Host ("[{0}] {1} {2}`n{3}`n" -f $item.Run, $item.Task.id, $item.Arm, (Format-EvalPrompt -Task $item.Task -Context $context -Arm $item.Arm)) }
    Write-Host "$($plan.Count) runs planned. Nothing was started."
    return
}

$help = (& claude --help 2>&1 | Out-String)
foreach ($flag in $flags) { if ($help -notmatch [regex]::Escape($flag)) { throw "This Claude Code does not support $flag, which the benchmark needs. Update Claude Code or adjust the harness." } }
$realSf = (Get-Command sf -CommandType Application, ExternalScript -ErrorAction Stop | Select-Object -First 1).Source
New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
$OutputDir = (Resolve-Path -LiteralPath $OutputDir).ProviderPath

$sha = [System.Security.Cryptography.SHA256]::Create()
$tasksHash = ([System.BitConverter]::ToString($sha.ComputeHash([System.IO.File]::ReadAllBytes($tasksFile)))).Replace('-', '').ToLowerInvariant()
$psfdxVersion = (Get-Content -LiteralPath (Join-Path $root 'VERSION') -Raw).Trim()
if ($PsfdxModulePath) { $psfdxVersion = 'from ' + $PsfdxModulePath }
$config = [ordered]@{
    date = (Get-Date).ToUniversalTime().ToString('o'); model = $Model; runs = $Runs; arms = $Arm; tasks = @($tasks.id); tasksSha256 = $tasksHash
    commit = ((& git -C $root rev-parse HEAD) | Out-String).Trim(); psfdxVersion = $psfdxVersion
    sfVersion = ((& sf --version) | Out-String).Trim(); claudeVersion = ((& claude --version) | Out-String).Trim()
    maxBudgetUsd = $MaxBudgetUsd; timeoutMinutes = $TimeoutMinutes; allowedTools = $AllowedTools; seed = $Seed
    skillSha256 = ([System.BitConverter]::ToString($sha.ComputeHash([System.IO.File]::ReadAllBytes((Join-Path $SkillPath 'SKILL.md'))))).Replace('-', '').ToLowerInvariant()
}
($config | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath (Join-Path $OutputDir 'config.json') -Encoding utf8

Write-Host 'Computing the ground truth with raw sf...'
$truthBefore = @{}
foreach ($task in $tasks) { $truthBefore[$task.id] = Get-EvalTruth -Task $task -Context $context }

$results = New-Object System.Collections.Generic.List[object]
$resultsFile = Join-Path $OutputDir 'results.jsonl'
foreach ($item in $plan) {
    $task = $item.Task
    $runDir = Join-Path $OutputDir (Join-Path 'runs' (Join-Path $task.id (Join-Path $item.Arm ('run' + $item.Run))))
    $work = Join-Path $runDir 'workspace'
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    if ($item.Arm -eq 'psfdx') {
        $skillTarget = Join-Path (Join-Path (Join-Path $work '.claude') 'skills') 'psfdx'
        New-Item -ItemType Directory -Path $skillTarget -Force | Out-Null
        Copy-Item -Path (Join-Path $SkillPath '*') -Destination $skillTarget -Recurse -Force
    }
    $sfLog = Join-Path $runDir 'sf-calls.log'
    $bin = Join-Path $runDir 'bin'
    $null = New-EvalSfShim -Folder $bin -LogFile $sfLog -RealSf $realSf
    $prompt = Format-EvalPrompt -Task $task -Context $context -Arm $item.Arm
    $arguments = @('--print', $prompt, '--output-format', 'stream-json', '--verbose', '--model', $Model, '--max-budget-usd', $MaxBudgetUsd.ToString([System.Globalization.CultureInfo]::InvariantCulture),
        '--no-session-persistence', '--setting-sources', 'project', '--allowedTools') + $AllowedTools
    Write-Host ("[{0}] {1} {2}" -f $item.Run, $task.id, $item.Arm)

    $savedPath = $env:PATH; $savedModules = $env:PSModulePath
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $timedOut = $false
    try {
        $env:PATH = $bin + [System.IO.Path]::PathSeparator + $env:PATH
        if ($PsfdxModulePath) { $env:PSModulePath = $PsfdxModulePath + [System.IO.Path]::PathSeparator + $env:PSModulePath }
        $job = Start-Job -ScriptBlock { param($dir, $argv) Set-Location -LiteralPath $dir; & claude @argv 2>&1 | ForEach-Object { [string]$_ } } -ArgumentList $work, $arguments
        if (-not (Wait-Job -Job $job -Timeout ($TimeoutMinutes * 60))) { Stop-Job -Job $job; $timedOut = $true }
        $lines = @(Receive-Job -Job $job -ErrorAction SilentlyContinue)
        Remove-Job -Job $job -Force
    } finally {
        $env:PATH = $savedPath; $env:PSModulePath = $savedModules
        $stopwatch.Stop()
    }
    [System.IO.File]::WriteAllText((Join-Path $runDir 'transcript.jsonl'), (Protect-EvalText -Text ($lines -join "`n")))
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue

    $facts = Read-EvalTranscript -Lines $lines
    $answer = ConvertFrom-EvalAnswer -Text $facts.FinalText
    $score = Compare-EvalAnswer -Expected $truthBefore[$task.id] -Actual $answer
    $sfCalls = 0
    if (Test-Path -LiteralPath $sfLog) { $sfCalls = @(Get-Content -LiteralPath $sfLog | Where-Object { $_.Trim() }).Count }
    $row = [ordered]@{
        TaskId = $task.id; Group = $task.group; Arm = $item.Arm; Run = $item.Run; Correct = $score.Correct; Score = $score.Score; Answered = $score.Answered
        Mismatches = $score.Mismatches; ProtocolOk = (Test-EvalProtocol -Arm $item.Arm -Commands $facts.Commands); OrgChanged = $false
        ToolCalls = $facts.ToolCalls; ToolErrors = $facts.ToolErrors; SfCalls = $sfCalls; InputTokens = $facts.InputTokens; OutputTokens = $facts.OutputTokens
        CacheReadTokens = $facts.CacheReadTokens; CacheCreationTokens = $facts.CacheCreationTokens; Turns = $facts.Turns; CostUsd = $facts.CostUsd
        Seconds = [math]::Round($stopwatch.Elapsed.TotalSeconds, 1); IsError = ($facts.IsError -or $timedOut); TimedOut = $timedOut
    }
    $results.Add([pscustomobject]$row)
    # Written as each run ends, so an interrupted benchmark keeps its results; rewritten below once the org-change flags are known.
    Add-Content -LiteralPath $resultsFile -Value (Protect-EvalText -Text ([pscustomobject]$row | ConvertTo-Json -Compress -Depth 5))
}

Write-Host 'Checking the ground truth again...'
foreach ($task in $tasks) {
    $after = Get-EvalTruth -Task $task -Context $context
    if ((ConvertTo-EvalCanonical -Value $after) -ne (ConvertTo-EvalCanonical -Value $truthBefore[$task.id])) {
        Write-Warning "The org data for $($task.id) changed during the runs; its results are excluded from the summary."
        foreach ($result in $results) { if ($result.TaskId -eq $task.id) { $result.OrgChanged = $true } }
    }
}
[System.IO.File]::WriteAllText($resultsFile, ((@($results | ForEach-Object { Protect-EvalText -Text ($_ | ConvertTo-Json -Compress -Depth 5) }) -join "`n") + "`n"))
$summary = Measure-EvalSummary -Results $results.ToArray()
$report = Format-EvalReport -Summary $summary -Config ([pscustomobject]$config)
[System.IO.File]::WriteAllText((Join-Path $OutputDir 'summary.md'), $report)
($summary | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath (Join-Path $OutputDir 'summary.json') -Encoding utf8
Write-Host $report
