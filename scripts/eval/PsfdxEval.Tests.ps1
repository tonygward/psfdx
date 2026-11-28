# Tests for the evaluation benchmark functions. They use fixtures only: no agent, no Salesforce CLI and no org.
BeforeAll {
    . (Join-Path $PSScriptRoot 'PsfdxEval.ps1')
    $script:tasks = @(Read-EvalTasks -Path (Join-Path $PSScriptRoot 'tasks.json'))
    $script:context = @{ org = 'eval'; compareOrg = 'uat'; jobId = '0Af000000000001AAA' }
}

Describe 'The task suite' {
    It 'has ten tasks with unique IDs: six reconstructed and four favouring PSFDX' {
        $script:tasks.Count | Should -Be 10
        @($script:tasks.id | Sort-Object -Unique).Count | Should -Be 10
        @($script:tasks | Where-Object group -eq 'reconstructed').Count | Should -Be 6
        @($script:tasks | Where-Object group -eq 'psfdx-favourable').Count | Should -Be 4
    }

    It 'uses only truth kinds the harness implements, and every answer shape is JSON' {
        foreach ($task in $script:tasks) {
            $script:EvalTruthKinds | Should -Contain $task.truth.kind
            { [string]$task.answer -replace '<[^>]+>', '1' -replace '\.\.\.', 'x' | Out-Null } | Should -Not -Throw
            $task.answer | Should -Match '^\{'
        }
    }

    It 'gives both arms the same question and answer format, and differs only in the tool instruction' {
        foreach ($task in $script:tasks) {
            $psfdx = Format-EvalPrompt -Task $task -Context $script:context -Arm psfdx
            $sf = Format-EvalPrompt -Task $task -Context $script:context -Arm sf
            ($psfdx -split "`n")[0] | Should -Be (($sf -split "`n")[0])
            ($psfdx -split "`n")[-1] | Should -Be (($sf -split "`n")[-1])
            $psfdx | Should -Match 'psfdx PowerShell modules'
            $sf | Should -Match 'Do not use the psfdx'
            $psfdx | Should -Not -Match '\{(org|compareOrg|jobId)\}'
        }
    }

    It 'refuses to build a prompt when a placeholder has no value' {
        $task = $script:tasks | Where-Object id -eq 'T07-org-field-diff'
        { Format-EvalPrompt -Task $task -Context @{ org = 'eval' } -Arm sf } | Should -Throw -ExpectedMessage '*{compareOrg}*'
    }
}

Describe 'Ground truth from raw sf' {
    It 'computes aggregate coverage from line counts, not per-test percentages' {
        $task = $script:tasks | Where-Object id -eq 'T08-coverage-below-75'
        $sf = { param($arguments) [pscustomobject]@{ status = 0; result = [pscustomobject]@{ records = @(
            [pscustomobject]@{ ApexClassOrTrigger = [pscustomobject]@{ Name = 'Low' }; NumLinesCovered = 1; NumLinesUncovered = 3 },
            [pscustomobject]@{ ApexClassOrTrigger = [pscustomobject]@{ Name = 'Exactly' }; NumLinesCovered = 3; NumLinesUncovered = 1 },
            [pscustomobject]@{ ApexClassOrTrigger = [pscustomobject]@{ Name = 'Empty' }; NumLinesCovered = 0; NumLinesUncovered = 0 }) } } }
        (Get-EvalTruth -Task $task -Context $script:context -Sf $sf).below | Should -Be @('Low')
    }

    It 'reads a failed deployment from its report and lists failed components and tests' {
        $task = $script:tasks | Where-Object id -eq 'T10-deploy-summary'
        $sf = { param($arguments) [pscustomobject]@{ status = 1; message = 'Deploy failed'; result = [pscustomobject]@{ id = '0Af1'; status = 'Failed'; numberComponentErrors = 1
            details = [pscustomobject]@{ componentFailures = [pscustomobject]@{ fullName = 'Broken' }; runTestResult = [pscustomobject]@{ failures = @([pscustomobject]@{ name = 'T'; methodName = 'm' }) } } } } }
        $truth = Get-EvalTruth -Task $task -Context $script:context -Sf $sf
        $truth.status | Should -Be 'Failed'
        $truth.failedComponents | Should -Be @('Broken')
        $truth.failedTests | Should -Be @('T.m')
    }

    It 'keeps only the org ID and username from org display' {
        $task = $script:tasks | Where-Object id -eq 'T01-org-identity'
        $sf = { param($arguments) [pscustomobject]@{ status = 0; result = [pscustomobject]@{ id = '00D000000000001AAA'; username = 'a@b.c'; accessToken = '00D000000000001!SECRET' } } }
        $truth = Get-EvalTruth -Task $task -Context $script:context -Sf $sf
        @($truth.Keys) | Should -Be @('orgId', 'username')
        ($truth | ConvertTo-Json) | Should -Not -Match 'SECRET'
    }

    It 'diffs field names between two orgs ignoring case' {
        $task = $script:tasks | Where-Object id -eq 'T07-org-field-diff'
        $sf = { param($arguments)
            $names = if ($arguments -contains 'uat') { @('Name', 'B__c') } else { @('name', 'A__c') }
            [pscustomobject]@{ status = 0; result = [pscustomobject]@{ fields = @($names | ForEach-Object { [pscustomobject]@{ name = $_ } }) } } }
        $truth = Get-EvalTruth -Task $task -Context $script:context -Sf $sf
        $truth.onlyInSource | Should -Be @('a__c')
        $truth.onlyInTarget | Should -Be @('b__c')
    }

    It 'throws when a ground truth query fails, rather than scoring against nothing' {
        $task = $script:tasks | Where-Object id -eq 'T04-active-users'
        { Get-EvalTruth -Task $task -Context $script:context -Sf { param($a) [pscustomobject]@{ status = 1; message = 'No authorization' } } } | Should -Throw -ExpectedMessage '*No authorization*'
    }
}

Describe 'Scoring' {
    It 'reads the last fenced json block of the final text' {
        $answer = ConvertFrom-EvalAnswer -Text ("Draft:`n" + '```json' + "`n{""n"": 1}`n" + '```' + "`nFinal:`n" + '```json' + "`n{""n"": 2}`n" + '```')
        $answer.n | Should -Be 2
        ConvertFrom-EvalAnswer -Text 'no json here' | Should -BeNullOrEmpty
        ConvertFrom-EvalAnswer -Text ('```json' + "`n{not json`n" + '```') | Should -BeNullOrEmpty
    }

    It 'treats the same meaning as equal: order, case, spacing and number formats' {
        $expected = [ordered]@{ limits = @('DailyApiRequests', 'DataStorageMB'); counts = [ordered]@{ Energy = 2; Media = 1 }; version = 62 }
        $actual = '{"limits":["datastoragemb "," DailyApiRequests"],"counts":{"media":1,"ENERGY":2.0},"version":"62.0"}' | ConvertFrom-Json
        $score = Compare-EvalAnswer -Expected $expected -Actual $actual
        $score.Correct | Should -BeTrue
        $score.Score | Should -Be 1
    }

    It 'gives partial credit per key and is never correct without an answer' {
        $expected = [ordered]@{ status = 'Failed'; componentErrors = 1 }
        $score = Compare-EvalAnswer -Expected $expected -Actual ('{"status":"failed","componentErrors":2}' | ConvertFrom-Json)
        $score.Correct | Should -BeFalse
        $score.Score | Should -Be 0.5
        $score.Mismatches | Should -Be @('componentErrors')
        $none = Compare-EvalAnswer -Expected $expected -Actual $null
        $none.Correct | Should -BeFalse
        $none.Answered | Should -BeFalse
    }

    It 'scores an extra or missing list item as wrong' {
        (Compare-EvalAnswer -Expected ([ordered]@{ below = @('A', 'B') }) -Actual ('{"below":["A"]}' | ConvertFrom-Json)).Correct | Should -BeFalse
        (Compare-EvalAnswer -Expected ([ordered]@{ below = @('A') }) -Actual ('{"below":["A","B"]}' | ConvertFrom-Json)).Correct | Should -BeFalse
    }
}

Describe 'Transcripts, protocol and redaction' {
    It 'counts agent tool calls, tool errors, tokens and time from stream-json' {
        $lines = @(
            '{"type":"system","subtype":"init"}',
            '{"type":"assistant","message":{"content":[{"type":"text","text":"Checking"},{"type":"tool_use","name":"Bash","input":{"command":"sf org list limits --target-org eval --json"}}]}}',
            '{"type":"user","message":{"content":[{"type":"tool_result","is_error":true,"content":"boom"}]}}',
            '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"sf org list limits -o eval --json"}}]}}',
            'not json',
            '{"type":"result","subtype":"success","is_error":false,"duration_ms":4200,"num_turns":3,"total_cost_usd":0.02,"result":"done","usage":{"input_tokens":1200,"output_tokens":300,"cache_read_input_tokens":5000,"cache_creation_input_tokens":100}}'
        )
        $facts = Read-EvalTranscript -Lines $lines
        $facts.ToolCalls | Should -Be 2
        $facts.ToolErrors | Should -Be 1
        $facts.InputTokens | Should -Be 1200
        $facts.OutputTokens | Should -Be 300
        $facts.CacheReadTokens | Should -Be 5000
        $facts.DurationMs | Should -Be 4200
        $facts.Turns | Should -Be 3
        $facts.IsError | Should -BeFalse
        $facts.FinalText | Should -Be 'done'
        $facts.Commands[0] | Should -BeLike 'sf org list limits*'
    }

    It 'marks a transcript without a result event as an error' {
        (Read-EvalTranscript -Lines @('{"type":"system"}')).IsError | Should -BeTrue
    }

    It 'flags psfdx use in the sf arm and no psfdx use in the psfdx arm' {
        Test-EvalProtocol -Arm sf -Commands @('sf data query --query "SELECT Id FROM Account" --json') | Should -BeTrue
        Test-EvalProtocol -Arm sf -Commands @('pwsh -c "Import-Module psfdx; Get-SalesforceLimits"') | Should -BeFalse
        Test-EvalProtocol -Arm psfdx -Commands @('pwsh -c "Get-SalesforceLimits -Threshold 50 -TargetOrg eval"') | Should -BeTrue
        Test-EvalProtocol -Arm psfdx -Commands @('sf org list limits --json') | Should -BeFalse
    }

    It 'removes access tokens, auth URLs, bearer headers and secret fields' {
        $text = 'token 00D5g000000AbCdE!AQ8AQKj.x_y-z url force://PlatformCLI::5Aep861@x.my.salesforce.com Authorization: Bearer abc.def {"accessToken":"keep-out","username":"a@b.c"}'
        $clean = Protect-EvalText -Text $text
        $clean | Should -Not -Match 'AQ8AQKj|5Aep861|abc\.def|keep-out'
        $clean | Should -Match 'a@b\.c'
    }

    It 'removes secret fields from tool output embedded as an escaped JSON string in a stream-json line' {
        $toolOutput = '{"status":0,"result":{"username":"a@b.c","refreshToken":"5Aep-secret-value","clientSecret":"cs-secret","password":"pw-secret"}}'
        $line = [pscustomobject]@{ type = 'user'; message = [pscustomobject]@{ content = @([pscustomobject]@{ type = 'tool_result'; content = $toolOutput }) } } | ConvertTo-Json -Compress -Depth 6
        $line | Should -Match '\\"refreshToken\\"'
        $clean = Protect-EvalText -Text $line
        $clean | Should -Not -Match '5Aep-secret-value|cs-secret|pw-secret'
        $clean | Should -Match 'a@b\.c'
        { $clean | ConvertFrom-Json -ErrorAction Stop } | Should -Not -Throw -Because 'the line is still valid JSON'
        (($clean | ConvertFrom-Json).message.content[0].content | ConvertFrom-Json).result.refreshToken | Should -Be '<redacted>'
    }
}

Describe 'Summary' {
    It 'measures efficiency over correct, valid runs only and reports variability' {
        $results = @(
            [pscustomobject]@{ TaskId = 'T1'; Arm = 'psfdx'; Correct = $true; Score = 1; ProtocolOk = $true; OrgChanged = $false; ToolCalls = 2; SfCalls = 1; InputTokens = 100; OutputTokens = 10; Seconds = 10; IsError = $false },
            [pscustomobject]@{ TaskId = 'T1'; Arm = 'psfdx'; Correct = $true; Score = 1; ProtocolOk = $true; OrgChanged = $false; ToolCalls = 4; SfCalls = 1; InputTokens = 300; OutputTokens = 30; Seconds = 20; IsError = $false },
            [pscustomobject]@{ TaskId = 'T1'; Arm = 'psfdx'; Correct = $false; Score = 0.5; ProtocolOk = $true; OrgChanged = $false; ToolCalls = 40; SfCalls = 9; InputTokens = 9000; OutputTokens = 900; Seconds = 99; IsError = $false },
            [pscustomobject]@{ TaskId = 'T1'; Arm = 'psfdx'; Correct = $true; Score = 1; ProtocolOk = $false; OrgChanged = $false; ToolCalls = 1; SfCalls = 1; InputTokens = 1; OutputTokens = 1; Seconds = 1; IsError = $false }
        )
        $row = @(Measure-EvalSummary -Results $results)[0]
        $row.Runs | Should -Be 4
        $row.ValidRuns | Should -Be 3 -Because 'a protocol violation is excluded'
        $row.CorrectRuns | Should -Be 2
        $row.Accuracy | Should -Be 0.67
        $row.ToolCalls.Mean | Should -Be 3 -Because 'the incorrect run is not averaged in'
        $row.ToolCalls.StdDev | Should -Be 1.41
        $row.ProtocolViolations | Should -Be 1
        $report = Format-EvalReport -Summary @($row) -Config ([pscustomobject]@{ model = 'm'; runs = 4; psfdxVersion = '1'; commit = 'c'; sfVersion = 's'; claudeVersion = 'v'; tasksSha256 = 'h' })
        $report | Should -Match '\| T1 \| psfdx \| 2/3 \| 67% \| 3 \(1\.41\)'
    }
}

Describe 'Invoke-PsfdxEval.ps1 dry run' {
    It 'plans every run, task and arm without starting an agent' {
        $output = & (Join-Path $PSScriptRoot 'Invoke-PsfdxEval.ps1') -Org eval -CompareOrg uat -JobId 0Af000000000001AAA -Model test-model -Runs 2 -OutputDir (Join-Path $TestDrive 'out') -DryRun 6>&1 | Out-String
        $output | Should -Match '40 runs planned\. Nothing was started\.'
        Test-Path -LiteralPath (Join-Path $TestDrive 'out') | Should -BeFalse
    }

    It 'stops before running when a task needs a value that was not given' {
        { & (Join-Path $PSScriptRoot 'Invoke-PsfdxEval.ps1') -Org eval -Model test-model -OutputDir (Join-Path $TestDrive 'out2') -DryRun 6>$null } | Should -Throw -ExpectedMessage '*{jobId}*'
    }
}
