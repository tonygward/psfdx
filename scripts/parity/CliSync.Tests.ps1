# Pester tests for the weekly Salesforce CLI sync (issue 210). Fixtures only: none needs the Salesforce CLI, an org, GitHub or
# credentials. They run on Windows PowerShell 5.1 and PowerShell 7.

BeforeAll {
    . (Join-Path $PSScriptRoot 'CliParity.ps1')
    . (Join-Path $PSScriptRoot 'CliSync.ps1')
    $script:repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

    function New-Flag {
        param([string] $Name, [string] $Type = 'option', [bool] $Required = $false, [bool] $Multiple = $false, [string[]] $Options, [string[]] $Default)
        $flag = [ordered]@{ name = $Name; type = $Type; required = $Required; multiple = $Multiple }
        if ($Options) { $flag['options'] = $Options }
        if ($Default) { $flag['default'] = $Default }
        [pscustomobject]$flag
    }
    function New-Command {
        param([string] $Id, [object[]] $Flags = @(), [string] $State = 'ga', [string[]] $Aliases = @(), [string] $Plugin = 'plugin-demo', [string] $Summary = 'Demo.')
        [pscustomobject]@{ id = $Id; plugin = $Plugin; pluginType = 'core'; state = $State; hidden = $false; aliases = $Aliases; deprecatedAliases = $false; summary = $Summary; flags = $Flags }
    }
    function New-Inventory {
        param([object[]] $Commands, [string] $Version = '1.0.0', [string[]] $Plugins = @('plugin-demo'))
        [pscustomobject]@{ schema = 2; cliVersion = $Version; plugins = @($Plugins | ForEach-Object { [pscustomobject]@{ name = $_; type = 'core'; commands = 1 } }); commands = $Commands }
    }
    function Get-Change {
        param($Old, $New)
        # The comma keeps one result an array: Windows PowerShell 5.1 gives a lone object no Count.
        , @(Compare-CliInventoryObject -Old $Old -New $New)
    }
}

Describe 'Compare-CliInventoryObject' {
    It 'finds nothing when only the version, summary and plugin counts differ' {
        $old = New-Inventory @(New-Command 'thing show' @(New-Flag 'name'))
        $new = New-Inventory @(New-Command 'thing show' @(New-Flag 'name') -Summary 'Reworded.') -Version '1.1.0'
        $new.plugins[0].commands = 9
        (Get-Change $old $new).Count | Should -Be 0
    }

    It 'reports an added command as not breaking' {
        $changes = Get-Change (New-Inventory @(New-Command 'thing show')) (New-Inventory @((New-Command 'thing show'), (New-Command 'thing list' -State 'beta')))
        $changes.Count | Should -Be 1
        $changes[0].kind | Should -Be 'command added'
        $changes[0].command | Should -Be 'thing list'
        $changes[0].detail | Should -Be 'beta'
        $changes[0].breaking | Should -BeFalse
    }

    It 'reports a removed command and a removed plugin as breaking' {
        $old = New-Inventory @((New-Command 'thing show'), (New-Command 'other go' -Plugin 'plugin-other')) -Plugins 'plugin-demo', 'plugin-other'
        $changes = Get-Change $old (New-Inventory @(New-Command 'thing show'))
        ($changes | ForEach-Object { $_.kind } | Sort-Object) -join ',' | Should -Be 'command removed,plugin removed'
        @($changes | Where-Object { -not $_.breaking }).Count | Should -Be 0
    }

    It 'reports <kind> with breaking <breaking>' -TestCases @(
        @{ kind = 'flag added'; breaking = $false; before = @(); after = @(@{ Name = 'x' }) }
        @{ kind = 'required flag added'; breaking = $true; before = @(); after = @(@{ Name = 'x'; Required = $true }) }
        @{ kind = 'flag removed'; breaking = $true; before = @(@{ Name = 'x' }); after = @() }
        @{ kind = 'flag type changed'; breaking = $true; before = @(@{ Name = 'x' }); after = @(@{ Name = 'x'; Type = 'boolean' }) }
        @{ kind = 'flag now required'; breaking = $true; before = @(@{ Name = 'x' }); after = @(@{ Name = 'x'; Required = $true }) }
        @{ kind = 'flag now optional'; breaking = $false; before = @(@{ Name = 'x'; Required = $true }); after = @(@{ Name = 'x' }) }
        @{ kind = 'flag now repeatable'; breaking = $false; before = @(@{ Name = 'x' }); after = @(@{ Name = 'x'; Multiple = $true }) }
        @{ kind = 'flag no longer repeatable'; breaking = $true; before = @(@{ Name = 'x'; Multiple = $true }); after = @(@{ Name = 'x' }) }
        @{ kind = 'flag now limited to a list'; breaking = $true; before = @(@{ Name = 'x' }); after = @(@{ Name = 'x'; Options = @('a') }) }
        @{ kind = 'flag no longer limited to a list'; breaking = $false; before = @(@{ Name = 'x'; Options = @('a') }); after = @(@{ Name = 'x' }) }
        @{ kind = 'value added'; breaking = $false; before = @(@{ Name = 'x'; Options = @('a') }); after = @(@{ Name = 'x'; Options = @('a', 'b') }) }
        @{ kind = 'value removed'; breaking = $true; before = @(@{ Name = 'x'; Options = @('a', 'b') }); after = @(@{ Name = 'x'; Options = @('a') }) }
        @{ kind = 'default changed'; breaking = $true; before = @(@{ Name = 'x'; Options = @('a', 'b'); Default = @('a') }); after = @(@{ Name = 'x'; Options = @('a', 'b'); Default = @('b') }) }
    ) {
        $oldFlags = @($before | ForEach-Object { $p = $_; New-Flag @p })
        $newFlags = @($after | ForEach-Object { $p = $_; New-Flag @p })
        $changes = Get-Change (New-Inventory @(New-Command 'thing show' $oldFlags)) (New-Inventory @(New-Command 'thing show' $newFlags))
        $changes.Count | Should -Be 1
        $changes[0].kind | Should -Be $kind
        $changes[0].flag | Should -Be 'x'
        $changes[0].breaking | Should -Be $breaking
    }

    It 'reports state and alias changes' {
        $old = New-Inventory @(New-Command 'thing show' -State 'beta' -Aliases 'thing old')
        $new = New-Inventory @(New-Command 'thing show' -Aliases 'thing new')
        $changes = Get-Change $old $new
        ($changes | ForEach-Object { $_.kind } | Sort-Object) -join ',' | Should -Be 'alias added,alias removed,state changed'
        ($changes | Where-Object { $_.kind -eq 'alias removed' }).breaking | Should -BeTrue
        ($changes | Where-Object { $_.kind -eq 'state changed' }).detail | Should -Be 'beta to ga'
    }

    It 'treats an installed just-in-time plugin as no change, but not a move into the core' {
        $old = New-Inventory @(New-Command 'thing show')
        $old.commands[0].pluginType = 'jit'
        $new = New-Inventory @(New-Command 'thing show')
        $new.commands[0].pluginType = 'user'
        (Get-Change $old $new).Count | Should -Be 0
        $new.commands[0].pluginType = 'core'
        (Get-Change $old $new)[0].kind | Should -Be 'plugin type changed'
    }

    It 'finds nothing between the committed inventory and itself' {
        $path = Join-Path $script:repoRoot (Join-Path 'docs' 'cli-parity-inventory.json')
        $inventory = [System.IO.File]::ReadAllText($path) | ConvertFrom-Json
        (Get-Change $inventory $inventory).Count | Should -Be 0
    }
}

Describe 'Get-CliSyncFingerprint' {
    It 'depends on the changes and not on the CLI version they were seen in' {
        $old = New-Inventory @(New-Command 'thing show')
        $first = Get-Change $old (New-Inventory @((New-Command 'thing show'), (New-Command 'thing list')) -Version '1.1.0')
        $second = Get-Change $old (New-Inventory @((New-Command 'thing show'), (New-Command 'thing list')) -Version '1.2.0')
        $other = Get-Change $old (New-Inventory @((New-Command 'thing show'), (New-Command 'thing find')))
        Get-CliSyncFingerprint -Changes $first | Should -Be (Get-CliSyncFingerprint -Changes $second)
        Get-CliSyncFingerprint -Changes $first | Should -Not -Be (Get-CliSyncFingerprint -Changes $other)
    }
}

Describe 'The fingerprint of something new' {
    It 'changes when a not yet recorded <what> changes again' -TestCases @(
        @{ what = 'command'; before = @() ; first = @((@{ Name = 'x' })); second = @((@{ Name = 'x'; Options = @('a') })); isNewCommand = $true }
        @{ what = 'flag'; before = @() ; first = @((@{ Name = 'x'; Options = @('a') })); second = @((@{ Name = 'x'; Options = @('a', 'b') })); isNewCommand = $false }
    ) {
        $old = New-Inventory @(New-Command 'thing show')
        $prints = foreach ($flags in @($first, $second)) {
            $built = @($flags | ForEach-Object { $p = $_; New-Flag @p })
            if ($isNewCommand) { $new = New-Inventory @((New-Command 'thing show'), (New-Command 'thing list' $built)) }
            else { $new = New-Inventory @(New-Command 'thing show' $built) }
            Get-CliSyncFingerprint -Changes (Get-Change $old $new)
        }
        $prints[0] | Should -Not -Be $prints[1]
    }
}

Describe 'Compare-CliInventory.ps1' {
    BeforeAll {
        # The real modules and mapping against a doctored copy of the committed inventory: one new command, and one psfdx runs taken away.
        $path = Join-Path $script:repoRoot (Join-Path 'docs' 'cli-parity-inventory.json')
        $inventory = [System.IO.File]::ReadAllText($path) | ConvertFrom-Json
        $inventory.cliVersion = '999.0.0'
        $inventory.commands = @(@($inventory.commands | Where-Object { $_.id -ne 'org logout' }) + (New-Command 'org frobnicate' @(New-Flag 'target-org') -Plugin '@salesforce/plugin-org'))
        $script:NewPath = Join-Path $TestDrive 'new.json'
        $inventory | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $script:NewPath -Encoding utf8
        $script:VersionPath = Join-Path $TestDrive 'version.json'
        '{"cliVersion":"@salesforce/cli/999.0.0","pluginVersions":["org 9.9.9 (core)"]}' | Set-Content -LiteralPath $script:VersionPath -Encoding utf8
        $script:Out = Join-Path $TestDrive 'out'
        $script:Result = & (Join-Path $PSScriptRoot 'Compare-CliInventory.ps1') -NewInventory $script:NewPath -OutputDirectory $script:Out -VersionFile $script:VersionPath
        $script:Markdown = [System.IO.File]::ReadAllText((Join-Path $script:Out 'cli-drift.md'))
    }

    It 'says the drift is material and breaking' {
        $script:Result.material | Should -BeTrue
        $script:Result.breaking | Should -BeTrue
        $script:Result.newVersion | Should -Be '999.0.0'
    }

    It 'names the psfdx functions that run a removed command' {
        $removed = $script:Result.changes | Where-Object { $_.kind -eq 'command removed' }
        @($removed.psfdx).Count | Should -BeGreaterThan 0
    }

    It 'says code is needed' {
        $script:Result.needsCode | Should -BeTrue
    }

    It 'says code is needed when a command psfdx runs loses a flag, though parity stays complete' {
        $path = Join-Path $script:repoRoot (Join-Path 'docs' 'cli-parity-inventory.json')
        $inventory = [System.IO.File]::ReadAllText($path) | ConvertFrom-Json
        $command = $inventory.commands | Where-Object { $_.id -eq 'org logout' }
        $command.flags = @($command.flags | Where-Object { $_.name -ne 'all' })
        $trimmed = Join-Path $TestDrive 'trimmed.json'
        $inventory | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $trimmed -Encoding utf8
        $result = & (Join-Path $PSScriptRoot 'Compare-CliInventory.ps1') -NewInventory $trimmed -OutputDirectory (Join-Path $TestDrive 'trimmed')
        @($result.work.commands).Count | Should -Be 0
        $result.needsCode | Should -BeTrue
    }

    It 'lists the new command as work and the removed one as no longer a command' {
        @($script:Result.work.commands | Where-Object { $_.id -eq 'org frobnicate' -and $_.status -eq 'missing' }).Count | Should -Be 1
        @($script:Result.work.unresolved | Where-Object { $_.words -like 'org logout*' }).Count | Should -BeGreaterThan 0
    }

    It 'writes the report with the markers, versions and command documentation links' {
        $script:Markdown | Should -Match ([regex]::Escape('<!-- cli-sync -->'))
        $script:Markdown | Should -Match ([regex]::Escape("<!-- cli-drift:$($script:Result.fingerprint) -->"))
        $script:Markdown | Should -Match ([regex]::Escape('`org 9.9.9 (core)`'))
        $script:Markdown | Should -Match ([regex]::Escape('https://www.npmjs.com/package/@salesforce/plugin-org'))
        (Get-Content -LiteralPath (Join-Path $script:Out 'cli-drift.json') -Raw | ConvertFrom-Json).fingerprint | Should -Be $script:Result.fingerprint
    }

    It 'reports nothing material for the committed inventory itself' {
        $same = Join-Path $script:repoRoot (Join-Path 'docs' 'cli-parity-inventory.json')
        $result = & (Join-Path $PSScriptRoot 'Compare-CliInventory.ps1') -NewInventory $same -OutputDirectory (Join-Path $TestDrive 'same')
        $result.material | Should -BeFalse
        $result.needsCode | Should -BeFalse
        @($result.changes).Count | Should -Be 0
    }

    It 'refuses an inventory with no commands' {
        $empty = Join-Path $TestDrive 'empty.json'
        '{"schema":2,"cliVersion":"1.0.0","plugins":[],"commands":[]}' | Set-Content -LiteralPath $empty -Encoding utf8
        { & (Join-Path $PSScriptRoot 'Compare-CliInventory.ps1') -NewInventory $empty -OutputDirectory (Join-Path $TestDrive 'none') } | Should -Throw '*no commands*'
    }
}

Describe 'ConvertTo-CliSyncText' {
    It 'keeps upstream text inside one code span, so it cannot mention anyone or break the page' {
        ConvertTo-CliSyncText "a`` @someone`nb" | Should -Be '`a'' @someone b`'
    }
}

Describe 'Resolve-CliSyncIssueAction' {
    BeforeAll {
        function New-Issue {
            # The shape of GitHub's REST issues endpoint.
            param([int] $Number, [string] $State = 'open', [string] $Fingerprint = 'aaaa', [string] $Login = 'github-actions[bot]')
            [pscustomobject]@{ number = $Number; state = $State; user = [pscustomobject]@{ login = $Login }; body = "x`n<!-- cli-sync -->`n<!-- cli-drift:$Fingerprint -->" }
        }
    }

    It 'creates an issue when there is none' {
        (Resolve-CliSyncIssueAction -Issues @() -Fingerprint 'aaaa').action | Should -Be 'create'
    }
    It 'does nothing when the same changes are already recorded, open or closed' {
        (Resolve-CliSyncIssueAction -Issues @(New-Issue 5) -Fingerprint 'aaaa').action | Should -Be 'none'
        (Resolve-CliSyncIssueAction -Issues @(New-Issue 5 -State 'closed') -Fingerprint 'aaaa').action | Should -Be 'none'
    }
    It 'names the open issue, not a closed duplicate, when both record the same changes' {
        (Resolve-CliSyncIssueAction -Issues @((New-Issue 9 -State 'closed'), (New-Issue 7)) -Fingerprint 'aaaa').number | Should -Be 7
    }
    It 'updates the open issue when the changes differ' {
        $decision = Resolve-CliSyncIssueAction -Issues @((New-Issue 5 -State 'closed'), (New-Issue 7)) -Fingerprint 'bbbb'
        $decision.action | Should -Be 'update'
        $decision.number | Should -Be 7
    }
    It 'ignores a pull request that carries the marker' {
        $pull = New-Issue 8
        $pull | Add-Member -NotePropertyName pull_request -NotePropertyValue ([pscustomobject]@{ url = 'x' })
        (Resolve-CliSyncIssueAction -Issues @($pull) -Fingerprint 'aaaa').action | Should -Be 'create'
    }
    It 'ignores an issue someone else wrote the marker into' {
        (Resolve-CliSyncIssueAction -Issues @(New-Issue 9 -Login 'stranger') -Fingerprint 'aaaa').action | Should -Be 'create'
    }
}

Describe 'Test-CliSyncPath' {
    It 'lets Claude change <path>' -TestCases @(
        @{ path = 'psfdx-metadata/psfdx-metadata.psm1' }, @{ path = 'psfdx/psfdx.psd1' }, @{ path = 'CHANGELOG.md' }
        @{ path = 'tests/cli-compatibility.json' }, @{ path = 'docs/cli-parity-mapping.json' }
    ) {
        Test-CliSyncPath -Path $path -Stage author | Should -BeTrue
    }

    It 'accepts the generated file <path> only after the generators' -TestCases @(
        @{ path = 'docs/cli-parity.md' }, @{ path = 'docs/cli-parity-inventory.json' }, @{ path = 'docs/reference/psfdx-logs.md' }
        @{ path = 'docs/beyond-cli.md' }, @{ path = 'site/src/modules/psfdx-logs/index.html' }, @{ path = 'site/src/modules/index.html' }
        @{ path = 'skills/psfdx/references/psfdx-logs.md' }
    ) {
        Test-CliSyncPath -Path $path -Stage author | Should -BeFalse
        Test-CliSyncPath -Path $path -Stage final | Should -BeTrue
    }

    It 'never accepts <path>' -TestCases @(
        @{ path = '.github/workflows/ci.yml' }, @{ path = 'scripts/parity/CliSync.ps1' }, @{ path = 'tools/matrix/agent.mjs' }
        @{ path = 'VERSION' }, @{ path = 'install.ps1' }, @{ path = 'CLAUDE.md' }, @{ path = 'tests/Repository.Tests.ps1' }
        @{ path = 'psfdx-shared/Invoke-Salesforce.ps1' }, @{ path = 'modules.ps1' }
        @{ path = 'docs/execution-policy.md' }, @{ path = 'psfdx/../scripts/x.ps1' }, @{ path = 'psfdx/.git/config' }
        @{ path = 'psfdx\..\x' }, @{ path = 'site/build.mjs' }, @{ path = 'skills/psfdx/SKILL.md' }, @{ path = '' }
    ) {
        Test-CliSyncPath -Path $path -Stage author | Should -BeFalse
        Test-CliSyncPath -Path $path -Stage final | Should -BeFalse
    }
}

Describe 'Get-CliSyncPatchProblems' {
    BeforeAll {
        # A real repository: only git can say what a patch changes.
        $script:Repo = Join-Path $TestDrive 'repo'
        New-Item -ItemType Directory -Path (Join-Path $script:Repo 'psfdx'), (Join-Path (Join-Path $script:Repo '.github') 'workflows') -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path (Join-Path $script:Repo 'psfdx') 'a.txt'), "one`n")
        [System.IO.File]::WriteAllText((Join-Path (Join-Path (Join-Path $script:Repo '.github') 'workflows') 'x.yml'), "one`n")
        & git -C $script:Repo init --quiet
        & git -C $script:Repo config core.autocrlf false
        & git -C $script:Repo add -A
        & git -C $script:Repo -c user.name=test -c user.email=test@example.invalid commit --quiet -m base

        function Get-Problems {
            param([string] $Text)
            $file = Join-Path $TestDrive 'change.patch'
            [System.IO.File]::WriteAllText($file, $Text)
            , @(Get-CliSyncPatchProblems -Patch $file -Stage final -Repository $script:Repo)
        }
        function New-Patch {
            param([string] $Named, [string] $Changes = $Named)
            "diff --git a/$Named b/$Named`n--- a/$Changes`n+++ b/$Changes`n@@ -1 +1 @@`n-one`n+two`n"
        }
    }

    It 'accepts an ordinary change and leaves the repository untouched' {
        (Get-Problems (New-Patch 'psfdx/a.txt')).Count | Should -Be 0
        @(& git -C $script:Repo status --porcelain).Count | Should -Be 0
    }

    It 'accepts an empty patch' {
        (Get-Problems '').Count | Should -Be 0
    }

    It 'refuses a patch whose first header names an allowed file but which changes a workflow' {
        $problems = Get-Problems (New-Patch -Named 'psfdx/a.txt' -Changes '.github/workflows/x.yml')
        $problems.Count | Should -BeGreaterThan 0
    }

    It 'refuses <name>' -TestCases @(
        @{ name = 'a workflow'; patch = "diff --git a/.github/workflows/x.yml b/.github/workflows/x.yml`n--- a/.github/workflows/x.yml`n+++ b/.github/workflows/x.yml`n@@ -1 +1 @@`n-one`n+two`n" }
        @{ name = 'a patch with no git header'; patch = "--- a/.github/workflows/x.yml`n+++ b/.github/workflows/x.yml`n@@ -1 +1 @@`n-one`n+two`n" }
        @{ name = 'a rename out of the module'; patch = "diff --git a/psfdx/a.txt b/VERSION`nsimilarity index 100%`nrename from psfdx/a.txt`nrename to VERSION`n" }
        @{ name = 'a symbolic link'; patch = "diff --git a/psfdx/link b/psfdx/link`nnew file mode 120000`n--- /dev/null`n+++ b/psfdx/link`n@@ -0,0 +1 @@`n+a.txt`n\\ No newline at end of file`n" }
        @{ name = 'an executable'; patch = "diff --git a/psfdx/a.txt b/psfdx/a.txt`nold mode 100644`nnew mode 100755`n" }
        @{ name = 'text that is not a patch'; patch = "hello`n" }
    ) {
        (Get-Problems $patch).Count | Should -BeGreaterThan 0
    }
}

Describe 'Get-CliSyncGaps' {
    It 'is empty for the committed parity report' {
        $path = Join-Path $script:repoRoot (Join-Path 'docs' 'cli-parity.json')
        @(Get-CliSyncGaps -Report ([System.IO.File]::ReadAllText($path) | ConvertFrom-Json)).Count | Should -Be 0
    }

    It 'names missing and partial commands, commands that went and warnings' {
        $report = [pscustomobject]@{
            capabilities = @([pscustomobject]@{ commands = @(
                        [pscustomobject]@{ id = 'a b'; status = 'missing'; uncoveredFlags = @('x') }
                        [pscustomobject]@{ id = 'c d'; status = 'partially wrapped'; uncoveredFlags = @() }
                        [pscustomobject]@{ id = 'e f'; status = 'wrapped'; uncoveredFlags = @() }) })
            unresolved   = @([pscustomobject]@{ words = 'g h'; function = 'Get-Thing' })
            warnings     = @('stale rule')
        }
        @(Get-CliSyncGaps -Report $report).Count | Should -Be 4
    }
}

Describe 'Get-CliSyncCodeProblems' {
    BeforeAll {
        $script:Wrapper = @'
function Get-SalesforceThing {
    Param([string] $Name)
    $arguments = @('thing', 'get', '--name', $Name, '--json')
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments
    return Show-SalesforceResult -Result $result
}
'@
        $script:Manifest = "@{ ModuleVersion = '1.0.0'; FunctionsToExport = @('Get-SalesforceThing') }"
        function Get-Code {
            param($Before, $After, [switch] $AllowRemoval, [string] $Path = 'psfdx-logs/psfdx-logs.psm1')
            , @(Get-CliSyncCodeProblems -Path $Path -Before $Before -After $After -AllowRemoval:$AllowRemoval)
        }
    }

    It 'accepts another wrapper of the same shape, and the helper it defines' {
        $after = $script:Wrapper + @'

function Get-SalesforceOtherName { Param([string] $Name) return $Name.Trim() }
function Get-SalesforceOther {
    [CmdletBinding(SupportsShouldProcess = $true)]
    Param([string] $Name)
    if (-not $PSCmdlet.ShouldProcess($Name, 'Get')) { return }
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $commonParams.Remove('WhatIf')
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments @('other', (Get-SalesforceOtherName $Name)) @commonParams
    return Show-SalesforceResult -Result $result
}
'@
        (Get-Code $script:Wrapper $after).Count | Should -Be 0
    }

    It 'refuses <call>' -TestCases @(
        @{ call = 'Invoke-Expression'; code = 'Invoke-Expression $x' }
        @{ call = 'Invoke-WebRequest'; code = 'Invoke-WebRequest https://example.invalid' }
        @{ call = 'Start-Process'; code = 'Start-Process calc' }
        @{ call = 'a command chosen at run time'; code = '& ("i" + "ex") $x' }
        @{ call = 'New-Object'; code = '(New-Object System.Net.WebClient)' }
        @{ call = '.DownloadString'; code = '$client.DownloadString($x)' }
        @{ call = '[scriptblock]::Create'; code = '[scriptblock]::Create($x)' }
        @{ call = 'a redirection to a file'; code = '$x > out.txt' }
        @{ call = "Invoke-Salesforce 'curl'"; code = "Invoke-Salesforce -FilePath 'curl' -Arguments @()" }
        @{ call = 'Invoke-Salesforce without -FilePath'; code = 'Invoke-Salesforce -Command $x' }
    ) {
        $problems = Get-Code $script:Wrapper ($script:Wrapper + [Environment]::NewLine + $code)
        ($problems -join ' ') | Should -BeLike "*adds a call a sync may not add: $([System.Management.Automation.WildcardPattern]::Escape($call))*"
    }

    It 'refuses removing a command or parameter unless the CLI removed something' {
        $renamed = $script:Wrapper.Replace('[string] $Name)', '[string] $Id)')
        (Get-Code $script:Wrapper $renamed) -join ' ' | Should -BeLike '*removes -Name from Get-SalesforceThing*'
        (Get-Code $script:Wrapper '') -join ' ' | Should -BeLike '*removes Get-SalesforceThing*'
        (Get-Code $script:Wrapper $renamed -AllowRemoval).Count | Should -Be 0
    }

    It 'lets a manifest change only its exports' {
        $path = 'psfdx-logs/psfdx-logs.psd1'
        (Get-Code $script:Manifest "@{ ModuleVersion = '1.0.0'; FunctionsToExport = @('Get-SalesforceThing', 'Get-SalesforceOther') }" -Path $path).Count | Should -Be 0
        (Get-Code $script:Manifest "@{ ModuleVersion = '1.0.0'; ScriptsToProcess = 'x.ps1'; FunctionsToExport = @('Get-SalesforceThing') }" -Path $path) -join ' ' | Should -BeLike '*changes ScriptsToProcess*'
        (Get-Code $script:Manifest "@{ ModuleVersion = '1.0.0'; FunctionsToExport = @() }" -Path $path) -join ' ' | Should -BeLike '*stops exporting Get-SalesforceThing*'
        (Get-Code $null $script:Manifest -Path $path) -join ' ' | Should -BeLike '*does not add a module*'
    }

    It 'refuses other kinds of file and deletions, and ignores tests' {
        (Get-Code $null 'x' -Path 'psfdx-logs/tool.js') -join ' ' | Should -BeLike '*only PowerShell and Markdown*'
        (Get-Code $script:Wrapper $null) -join ' ' | Should -BeLike '*does not delete*'
        (Get-Code $null 'Invoke-Expression $x' -Path 'psfdx-logs/psfdx-logs.Tests.ps1').Count | Should -Be 0
    }

    It 'is applied to a patch with -Code' {
        $repo = Join-Path $TestDrive 'code'
        New-Item -ItemType Directory -Path (Join-Path $repo 'psfdx') -Force | Out-Null
        $module = Join-Path (Join-Path $repo 'psfdx') 'psfdx.psm1'
        [System.IO.File]::WriteAllText($module, "function Get-A { 'a' }`n")
        & git -C $repo init --quiet
        & git -C $repo config core.autocrlf false
        & git -C $repo add -A
        & git -C $repo -c user.name=test -c user.email=test@example.invalid commit --quiet -m base
        [System.IO.File]::WriteAllText($module, "function Get-A { 'a' }`nStart-Process calc`n")
        $patch = Join-Path $TestDrive 'code.patch'
        & git -C $repo diff --output=$patch
        @(Get-CliSyncPatchProblems -Patch $patch -Stage author -Repository $repo).Count | Should -Be 0
        (Get-CliSyncPatchProblems -Patch $patch -Stage author -Repository $repo -Code) -join ' ' | Should -BeLike '*Start-Process*'
    }
}
