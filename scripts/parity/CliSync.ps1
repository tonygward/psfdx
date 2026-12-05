# Library for the weekly Salesforce CLI sync (issue 210). Dot-sourced by Compare-CliInventory.ps1 and CliSync.Tests.ps1, after
# CliParity.ps1. Plain PowerShell that also runs on Windows PowerShell 5.1. Nothing here talks to an org, GitHub or the CLI.

function Get-CliSyncValue {
    # A property of an inventory object, or $null when the object does not have it.
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)] $InputObject,
        [Parameter(Mandatory = $true)][string] $Name
    )
    $property = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Get-CliSyncList {
    # A property as a sorted array of strings; empty when absent.
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)] $InputObject,
        [Parameter(Mandatory = $true)][string] $Name
    )
    $value = Get-CliSyncValue -InputObject $InputObject -Name $Name
    if ($null -eq $value) { return @() }
    return @(@($value) | ForEach-Object { [string]$_ } | Sort-ParityObject)
}

function New-CliSyncChange {
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][string] $Kind,
        [Parameter(Mandatory = $true)][bool] $Breaking,
        [Parameter(Mandatory = $false)][string] $Command = '',
        [Parameter(Mandatory = $false)][string] $Flag = '',
        [Parameter(Mandatory = $false)][string] $Detail = '',
        [Parameter(Mandatory = $false)][string] $Plugin = '',
        [Parameter(Mandatory = $false)][string] $Signature = ''
    )
    return [pscustomobject][ordered]@{ kind = $Kind; breaking = $Breaking; command = $Command; flag = $Flag; detail = $Detail; plugin = $Plugin; signature = $Signature }
}

function Get-CliSyncFlagSignature {
    # Everything about a flag that a caller depends on. A new command or flag is one change, so this is how a later change to it, seen
    # before the inventory is refreshed, still gives a different fingerprint.
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)] $Flag
    )
    $options = @(Get-CliSyncList -InputObject $Flag -Name 'options') -join ','
    $default = @(Get-CliSyncList -InputObject $Flag -Name 'default') -join ','
    return "$($Flag.name):$($Flag.type):$([bool]$Flag.required):$([bool]$Flag.multiple):$($options):$($default)"
}

function Compare-CliFlag {
    # The material differences between two versions of one flag. "Breaking" means a call that worked before may now fail or behave differently.
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)] $Old,
        [Parameter(Mandatory = $true)] $New,
        [Parameter(Mandatory = $true)][string] $Command,
        [Parameter(Mandatory = $true)][string] $Plugin
    )
    $common = @{ Command = $Command; Flag = [string]$New.name; Plugin = $Plugin }
    if ([string]$Old.type -cne [string]$New.type) { New-CliSyncChange -Kind 'flag type changed' -Breaking $true -Detail "$($Old.type) to $($New.type)" @common }
    if ([bool]$Old.required -ne [bool]$New.required) {
        if ($New.required) { New-CliSyncChange -Kind 'flag now required' -Breaking $true @common }
        else { New-CliSyncChange -Kind 'flag now optional' -Breaking $false @common }
    }
    if ([bool]$Old.multiple -ne [bool]$New.multiple) {
        if ($New.multiple) { New-CliSyncChange -Kind 'flag now repeatable' -Breaking $false @common }
        else { New-CliSyncChange -Kind 'flag no longer repeatable' -Breaking $true @common }
    }
    $oldOptions = @(Get-CliSyncList -InputObject $Old -Name 'options')
    $newOptions = @(Get-CliSyncList -InputObject $New -Name 'options')
    if ($oldOptions.Count -eq 0 -and $newOptions.Count -gt 0) {
        New-CliSyncChange -Kind 'flag now limited to a list' -Breaking $true -Detail ($newOptions -join ', ') @common
    } elseif ($oldOptions.Count -gt 0 -and $newOptions.Count -eq 0) {
        New-CliSyncChange -Kind 'flag no longer limited to a list' -Breaking $false @common
    } else {
        foreach ($value in $newOptions) { if ($oldOptions -cnotcontains $value) { New-CliSyncChange -Kind 'value added' -Breaking $false -Detail $value @common } }
        foreach ($value in $oldOptions) { if ($newOptions -cnotcontains $value) { New-CliSyncChange -Kind 'value removed' -Breaking $true -Detail $value @common } }
    }
    $oldDefault = (Get-CliSyncList -InputObject $Old -Name 'default') -join ', '
    $newDefault = (Get-CliSyncList -InputObject $New -Name 'default') -join ', '
    if ($oldDefault -cne $newDefault) { New-CliSyncChange -Kind 'default changed' -Breaking $true -Detail "'$oldDefault' to '$newDefault'" @common }
}

function Compare-CliInventoryObject {
    # The material differences between two inventories (see ConvertTo-ParityInventory). The CLI version, command summaries and plugin
    # command counts are not material: a release that changes only those must produce an empty result.
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)] $Old,
        [Parameter(Mandatory = $true)] $New
    )

    $changes = New-Object System.Collections.Generic.List[object]
    $oldCommands = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::Ordinal)
    $newCommands = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::Ordinal)
    foreach ($command in @($Old.commands)) { $oldCommands[[string]$command.id] = $command }
    foreach ($command in @($New.commands)) { $newCommands[[string]$command.id] = $command }

    $oldPlugins = @($Old.plugins | ForEach-Object { [string]$_.name })
    $newPlugins = @($New.plugins | ForEach-Object { [string]$_.name })
    foreach ($name in $newPlugins) { if ($oldPlugins -cnotcontains $name) { $changes.Add((New-CliSyncChange -Kind 'plugin added' -Breaking $false -Plugin $name)) } }
    foreach ($name in $oldPlugins) { if ($newPlugins -cnotcontains $name) { $changes.Add((New-CliSyncChange -Kind 'plugin removed' -Breaking $true -Plugin $name)) } }

    foreach ($id in $newCommands.Keys) {
        $command = $newCommands[$id]
        if (-not $oldCommands.ContainsKey($id)) {
            $contract = @(@($command.flags) | Where-Object { $null -ne $_ } | ForEach-Object { Get-CliSyncFlagSignature -Flag $_ } | Sort-ParityObject)
            $contract += 'aliases:' + (@(Get-CliSyncList -InputObject $command -Name 'aliases') -join ',')
            $contract += "hidden:$([bool]$command.hidden)"
            $changes.Add((New-CliSyncChange -Kind 'command added' -Breaking $false -Command $id -Detail ([string]$command.state) -Plugin ([string]$command.plugin) -Signature ($contract -join ';')))
            continue
        }
        $previous = $oldCommands[$id]
        $common = @{ Command = $id; Plugin = [string]$command.plugin }
        if ([string]$previous.plugin -cne [string]$command.plugin) { $changes.Add((New-CliSyncChange -Kind 'command moved plugin' -Breaking $false -Detail "$($previous.plugin) to $($command.plugin)" @common)) }
        # A just-in-time plugin reads as 'jit' until it is installed and as 'user' afterwards, so only core or not core matters.
        if (([string]$previous.pluginType -ceq 'core') -ne ([string]$command.pluginType -ceq 'core')) { $changes.Add((New-CliSyncChange -Kind 'plugin type changed' -Breaking $false -Detail "$($previous.pluginType) to $($command.pluginType)" @common)) }
        if ([string]$previous.state -cne [string]$command.state) { $changes.Add((New-CliSyncChange -Kind 'state changed' -Breaking $false -Detail "$($previous.state) to $($command.state)" @common)) }
        if ([bool]$previous.hidden -ne [bool]$command.hidden) { $changes.Add((New-CliSyncChange -Kind 'visibility changed' -Breaking $false -Detail "hidden: $([bool]$command.hidden)" @common)) }

        $oldAliases = @(Get-CliSyncList -InputObject $previous -Name 'aliases')
        $newAliases = @(Get-CliSyncList -InputObject $command -Name 'aliases')
        foreach ($alias in $newAliases) { if ($oldAliases -cnotcontains $alias) { $changes.Add((New-CliSyncChange -Kind 'alias added' -Breaking $false -Detail $alias @common)) } }
        foreach ($alias in $oldAliases) { if ($newAliases -cnotcontains $alias) { $changes.Add((New-CliSyncChange -Kind 'alias removed' -Breaking $true -Detail $alias @common)) } }
        if ([bool]$previous.deprecatedAliases -ne [bool]$command.deprecatedAliases) { $changes.Add((New-CliSyncChange -Kind 'alias deprecation changed' -Breaking $false -Detail "deprecated: $([bool]$command.deprecatedAliases)" @common)) }

        $oldFlags = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::Ordinal)
        $newFlags = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::Ordinal)
        foreach ($flag in @($previous.flags)) { if ($null -ne $flag) { $oldFlags[[string]$flag.name] = $flag } }
        foreach ($flag in @($command.flags)) { if ($null -ne $flag) { $newFlags[[string]$flag.name] = $flag } }
        foreach ($name in $newFlags.Keys) {
            if ($oldFlags.ContainsKey($name)) {
                foreach ($change in @(Compare-CliFlag -Old $oldFlags[$name] -New $newFlags[$name] @common)) { $changes.Add($change) }
            } else {
                $required = [bool]$newFlags[$name].required
                $kind = 'flag added'
                if ($required) { $kind = 'required flag added' }
                $changes.Add((New-CliSyncChange -Kind $kind -Breaking $required -Flag $name -Signature (Get-CliSyncFlagSignature -Flag $newFlags[$name]) @common))
            }
        }
        foreach ($name in $oldFlags.Keys) { if (-not $newFlags.ContainsKey($name)) { $changes.Add((New-CliSyncChange -Kind 'flag removed' -Breaking $true -Flag $name @common)) } }
    }
    foreach ($id in $oldCommands.Keys) {
        if (-not $newCommands.ContainsKey($id)) { $changes.Add((New-CliSyncChange -Kind 'command removed' -Breaking $true -Command $id -Plugin ([string]$oldCommands[$id].plugin))) }
    }

    # Ordinal order, so the report and its fingerprint are the same on every machine.
    return @($changes.ToArray() | Sort-ParityObject { "$($_.command)|$($_.flag)|$($_.kind)|$($_.detail)|$($_.plugin)" })
}

function Get-CliSyncFingerprint {
    # Identifies a set of material changes, whatever CLI version they were seen in. Used to avoid repeating a tracking issue.
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]] $Changes
    )
    $text = (@($Changes | ForEach-Object { "$($_.kind)|$($_.command)|$($_.flag)|$($_.detail)|$($_.plugin)|$($_.signature)" }) -join "`n")
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $hash = $sha.ComputeHash((New-Object System.Text.UTF8Encoding($false)).GetBytes($text)) } finally { $sha.Dispose() }
    return (($hash | ForEach-Object { $_.ToString('x2') }) -join '').Substring(0, 16)
}

function ConvertTo-CliSyncText {
    # Text from upstream, made safe to put inside a Markdown code span: no backticks, no line breaks. A code span also stops @mentions.
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][AllowEmptyString()][AllowNull()][string] $Value
    )
    if (-not $Value) { return '' }
    return '`' + (($Value -replace '`', "'") -replace "[`r`n]+", ' ') + '`'
}

function ConvertTo-CliSyncMarkdown {
    # The tracking issue body and job summary.
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)] $Result
    )

    $limit = 150
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("Salesforce CLI $(ConvertTo-CliSyncText $Result.newVersion) differs from the committed inventory ($(ConvertTo-CliSyncText $Result.oldVersion)).")
    $lines.Add('')
    $breaking = @($Result.changes | Where-Object { $_.breaking }).Count
    $lines.Add("**$(@($Result.changes).Count) material change(s), $breaking of them possibly breaking.** Release notes: https://github.com/forcedotcom/cli/tree/main/releasenotes")

    if (@($Result.changes).Count -gt 0) {
        $lines.Add('')
        $lines.Add('## Upstream changes')
        $lines.Add('')
        $lines.Add('| Change | Breaking | Command | Flag or value | psfdx runs it in | Plugin |')
        $lines.Add('| :--- | :--- | :--- | :--- | :--- | :--- |')
        foreach ($change in @($Result.changes | Select-Object -First $limit)) {
            $detail = (@((ConvertTo-CliSyncText $change.flag), (ConvertTo-CliSyncText $change.detail)) | Where-Object { $_ }) -join ' '
            $mark = ''
            if ($change.breaking) { $mark = 'yes' }
            $plugin = ''
            if ($change.plugin) { $plugin = "[$(ConvertTo-CliSyncText $change.plugin)](https://www.npmjs.com/package/$([uri]::EscapeUriString($change.plugin)))" }
            $affected = (@($change.psfdx) | Where-Object { $_ } | ForEach-Object { ConvertTo-CliSyncText $_ }) -join ', '
            $command = ''
            if ($change.command) { $command = ConvertTo-CliSyncText ('sf ' + $change.command) }
            $cells = @($change.kind, $mark, $command, $detail, $affected, $plugin) | ForEach-Object { ([string]$_).Replace('|', '|') }
            $lines.Add('| ' + ($cells -join ' | ') + ' |')
        }
        if (@($Result.changes).Count -gt $limit) { $lines.Add(''); $lines.Add("$(@($Result.changes).Count - $limit) more change(s) are in the run's JSON report.") }
    }

    $lines.Add('')
    $lines.Add('## Work needed in psfdx')
    $lines.Add('')
    $work = New-Object System.Collections.Generic.List[string]
    foreach ($row in @($Result.work.commands)) {
        $detail = ''
        if (@($row.uncoveredFlags).Count -gt 0) { $detail += '; flags: ' + ((@($row.uncoveredFlags) | ForEach-Object { ConvertTo-CliSyncText ('--' + $_) }) -join ', ') }
        foreach ($gap in @($row.valuesNotReachable)) { $detail += '; values of ' + (ConvertTo-CliSyncText ('--' + $gap.flag)) + ': ' + ((@($gap.values) | ForEach-Object { ConvertTo-CliSyncText $_ }) -join ', ') }
        $work.Add("- $($row.status): $(ConvertTo-CliSyncText ('sf ' + $row.id))$detail")
    }
    foreach ($item in @($Result.work.unresolved)) { $work.Add("- no longer a command: $(ConvertTo-CliSyncText ('sf ' + $item.words)), run by $(ConvertTo-CliSyncText $item.function)") }
    foreach ($warning in @($Result.work.warnings)) { $work.Add("- warning: $(ConvertTo-CliSyncText $warning)") }
    if ($work.Count -eq 0) { $lines.Add('None: the parity report has no gaps with the new inventory.') }
    else {
        foreach ($line in @($work | Select-Object -First $limit)) { $lines.Add($line) }
        if ($work.Count -gt $limit) { $lines.Add("- and $($work.Count - $limit) more") }
    }

    if (@($Result.pluginVersions).Count -gt 0) {
        $lines.Add('')
        $lines.Add('<details><summary>Plugin versions</summary>')
        $lines.Add('')
        foreach ($version in @($Result.pluginVersions)) { $lines.Add("- $(ConvertTo-CliSyncText $version)") }
        $lines.Add('')
        $lines.Add('</details>')
    }
    $lines.Add('')
    $lines.Add('<!-- cli-sync -->')
    $lines.Add("<!-- cli-drift:$($Result.fingerprint) -->")
    return ($lines -join "`n") + "`n"
}

function New-CliSyncResult {
    # Everything the tracking issue needs: the changes (with the psfdx functions that run each command) and the gaps the new inventory opens.
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)] $OldInventory,
        [Parameter(Mandatory = $true)] $NewInventory,
        [Parameter(Mandatory = $true)] $Scan,
        [Parameter(Mandatory = $true)] $Mapping,
        [Parameter(Mandatory = $false)][AllowEmptyCollection()][string[]] $PluginVersions = @()
    )

    $changes = @(Compare-CliInventoryObject -Old $OldInventory -New $NewInventory)
    $before = New-ParityReport -Inventory $OldInventory -Scan $Scan -Mapping $Mapping
    $after = New-ParityReport -Inventory $NewInventory -Scan $Scan -Mapping $Mapping

    $owners = @{}
    foreach ($capability in $before.capabilities) { foreach ($row in $capability.commands) { $owners[$row.id] = @($row.psfdx) } }
    foreach ($change in $changes) {
        $run = @()
        if ($change.command -and $owners.ContainsKey($change.command)) { $run = @($owners[$change.command]) }
        $change | Add-Member -NotePropertyName psfdx -NotePropertyValue $run
    }
    $gaps = @($after.capabilities | ForEach-Object { $_.commands } | Where-Object { $_.status -in 'missing', 'partially wrapped' } |
            ForEach-Object { [pscustomobject][ordered]@{ id = $_.id; status = $_.status; uncoveredFlags = @($_.uncoveredFlags); valuesNotReachable = @($_.valuesNotReachable) } })

    return [pscustomobject][ordered]@{
        schema         = 1
        oldVersion     = [string]$OldInventory.cliVersion
        newVersion     = [string]$NewInventory.cliVersion
        material       = ($changes.Count -gt 0)
        breaking       = (@($changes | Where-Object { $_.breaking }).Count -gt 0)
        fingerprint    = (Get-CliSyncFingerprint -Changes $changes)
        changes        = $changes
        work           = [pscustomobject][ordered]@{ commands = $gaps; unresolved = @($after.unresolved); warnings = @($after.warnings) }
        pluginVersions = @($PluginVersions)
        # Parity only measures what psfdx does not cover yet, so a removed or changed flag on a command it already runs needs this too.
        needsCode      = ($gaps.Count -gt 0 -or @($after.unresolved).Count -gt 0 -or @($after.warnings).Count -gt 0 -or
            @($changes | Where-Object { $_.breaking -and @($_.psfdx).Count -gt 0 }).Count -gt 0)
    }
}

function Resolve-CliSyncIssueAction {
    # What to do with the tracking issue. -Issues are objects of GitHub's REST issues endpoint, which also lists pull requests. (The
    # workflow does not use 'gh issue list --author', which returned none of the workflow's own issues.) Only issues the workflow itself opened count: anyone can write the marker into an issue on a public
    # repository. A change set already recorded in an issue, open or closed, is never raised again; otherwise the open one is updated.
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][AllowNull()][object[]] $Issues,
        [Parameter(Mandatory = $true)][string] $Fingerprint
    )

    $ours = @($Issues | Where-Object { $null -ne $_ -and -not $_.pull_request -and $_.user -and $_.user.login -eq 'github-actions[bot]' -and ([string]$_.body).Contains('<!-- cli-sync -->') })
    # An open issue before a closed one: the caller comments on this number and the pull request closes it.
    $same = @($ours | Where-Object { ([string]$_.body).Contains("<!-- cli-drift:$Fingerprint -->") } |
            Sort-Object @{ Expression = { $_.state -eq 'open' }; Descending = $true }, @{ Expression = { [int]$_.number }; Descending = $true })
    if ($same.Count -gt 0) { return [pscustomobject]@{ action = 'none'; number = [int]$same[0].number } }
    $open = @($ours | Where-Object { $_.state -eq 'open' } | Sort-Object { [int]$_.number } -Descending)
    if ($open.Count -gt 0) { return [pscustomobject]@{ action = 'update'; number = [int]$open[0].number } }
    return [pscustomobject]@{ action = 'create'; number = 0 }
}

function Test-CliSyncPath {
    # True when a sync may change this file. 'author' is what Claude may write; 'final' adds what the trusted generators write afterwards.
    # Workflows, scripts, tools, installers, VERSION, the policy documents and any hidden path are never allowed.
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string] $Path,
        [Parameter(Mandatory = $true)][ValidateSet('author', 'final')][string] $Stage
    )
    if (-not $Path -or $Path -match '[\\\x00-\x1f"]') { return $false }
    foreach ($part in $Path.Split('/')) { if (-not $part -or $part.StartsWith('.')) { return $false } }
    if ($Path -cmatch '^psfdx[a-z-]*/') { return $true }
    if ($Path -cin 'CHANGELOG.md', 'README.md', 'modules.ps1', 'tests/cli-compatibility.json', 'docs/cli-parity-mapping.json') { return $true }
    if ($Stage -eq 'author') { return $false }
    if ($Path -cin 'docs/cli-parity-inventory.json', 'docs/cli-parity.json', 'docs/cli-parity.md', 'docs/beyond-cli.md', 'site/src/beyond-cli/index.html') { return $true }
    return ($Path -cmatch '^(docs/reference|skills/psfdx/references)/[A-Za-z0-9._-]+\.md\z') -or ($Path -cmatch '^site/src/modules/([A-Za-z0-9-]+/)?index\.html\z')
}

function Get-CliSyncPatchProblems {
    # Why a patch must not be applied; empty when it may. A patch's text cannot be trusted to say what it changes (git takes the file
    # names from other headers than the 'diff --git' line), so this applies it to a throwaway index of -Repository and checks what git
    # actually changed. The working tree and the real index are not touched, and nothing from the patch is run.
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][string] $Patch,
        [Parameter(Mandatory = $true)][ValidateSet('author', 'final')][string] $Stage,
        [Parameter(Mandatory = $true)][string] $Repository
    )
    $file = (Resolve-Path -LiteralPath $Patch).Path
    if (-not [System.IO.File]::ReadAllText($file).Trim()) { return @() }
    $index = Join-Path ([System.IO.Path]::GetTempPath()) ('cli-sync-index-' + [guid]::NewGuid().ToString('N'))
    $previous = $env:GIT_INDEX_FILE
    $raw = ''
    try {
        $env:GIT_INDEX_FILE = $index
        & git -C $Repository read-tree HEAD
        if ($LASTEXITCODE -ne 0) { throw 'git read-tree failed.' }
        & git -C $Repository apply --cached --whitespace=nowarn $file
        if ($LASTEXITCODE -ne 0) { return @('The patch does not apply.') }
        $raw = (& git -C $Repository -c core.quotePath=false diff --cached --raw --no-renames -z HEAD | Out-String)
        if ($LASTEXITCODE -ne 0) { throw 'git diff failed.' }
    } finally {
        $env:GIT_INDEX_FILE = $previous
        Remove-Item -LiteralPath $index -Force -ErrorAction SilentlyContinue
    }

    # ':<old mode> <new mode> <old> <new> <status>' NUL '<path>' NUL, repeated.
    $problems = New-Object System.Collections.Generic.List[string]
    $fields = @($raw.TrimEnd([char]13, [char]10).Split([char]0) | Where-Object { $_ })
    if ($fields.Count -eq 0 -or $fields.Count % 2 -ne 0) { return @('What the patch changes could not be read.') }
    for ($i = 0; $i -lt $fields.Count; $i += 2) {
        $meta = $fields[$i].TrimStart(':') -split ' '
        $path = $fields[$i + 1]
        if (-not (Test-CliSyncPath -Path $path -Stage $Stage)) { $problems.Add("File is outside what a sync may change: $path") }
        # Links, submodules and executables have no place in a module.
        foreach ($mode in $meta[0], $meta[1]) { if ($mode -notin '100644', '000000') { $problems.Add("Unexpected file mode $mode for $path") } }
    }
    return $problems.ToArray()
}

function Get-CliSyncGaps {
    # What still stands between the parity report (docs/cli-parity.json) and 100%. Empty when the sync's work is complete.
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)] $Report
    )
    $gaps = New-Object System.Collections.Generic.List[string]
    foreach ($capability in @($Report.capabilities)) {
        foreach ($row in @($capability.commands)) {
            if ($row.status -in 'missing', 'partially wrapped') {
                $flags = (@($row.uncoveredFlags) | Where-Object { $_ }) -join ', '
                $gaps.Add("$($row.status): sf $($row.id) $flags".Trim())
            }
        }
    }
    foreach ($item in @($Report.unresolved)) { if ($null -ne $item) { $gaps.Add("no longer a command: sf $($item.words), run by $($item.function)") } }
    foreach ($warning in @($Report.warnings)) { if ($warning) { $gaps.Add("warning: $warning") } }
    return $gaps.ToArray()
}
