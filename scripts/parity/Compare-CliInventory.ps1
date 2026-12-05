<#
.SYNOPSIS
Compares a new Salesforce CLI inventory with the committed one and writes the drift report (issue 210).
.DESCRIPTION
Offline: it needs no Salesforce CLI, no org and no credentials. Make the new inventory with New-CliInventorySnapshot.ps1 -Output <file>.
Writes cli-drift.json and cli-drift.md to -OutputDirectory and returns the result object. 'material' is false when nothing but the CLI
version, summaries or counts changed. -VersionFile is the output of 'sf version --verbose --json', recorded for the exact plugin versions.
#>
[CmdletBinding()]
Param(
    [Parameter(Mandatory = $true)][string] $NewInventory,
    [Parameter(Mandatory = $true)][string] $OutputDirectory,
    [Parameter(Mandatory = $false)][string] $OldInventory,
    [Parameter(Mandatory = $false)][string] $VersionFile,
    [Parameter(Mandatory = $false)][string] $Root
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'CliParity.ps1')
. (Join-Path $PSScriptRoot 'CliSync.ps1')
if (-not $Root) { $Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot) }
$docs = Join-Path $Root 'docs'
if (-not $OldInventory) { $OldInventory = Join-Path $docs 'cli-parity-inventory.json' }

foreach ($file in $OldInventory, $NewInventory) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "Inventory '$file' does not exist." }
}
$old = [System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $OldInventory).Path) | ConvertFrom-Json
$new = [System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $NewInventory).Path) | ConvertFrom-Json
# An empty or cut-off listing would read as every command removed.
if (@($new.commands).Count -eq 0) { throw 'The new inventory has no commands.' }

$versions = @()
if ($VersionFile) {
    $version = [System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $VersionFile).Path) | ConvertFrom-Json
    if ($version.PSObject.Properties['pluginVersions']) { $versions = @($version.pluginVersions | ForEach-Object { [string]$_ }) }
}

$result = New-CliSyncResult -OldInventory $old -NewInventory $new -Scan (Get-ParityPsfdxScan -Root $Root) `
    -Mapping (Read-ParityMapping -Path (Join-Path $docs 'cli-parity-mapping.json')) -PluginVersions $versions

New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$directory = (Resolve-Path -LiteralPath $OutputDirectory).Path
$utf8 = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText((Join-Path $directory 'cli-drift.json'), (($result | ConvertTo-Json -Depth 10) -replace "`r`n", "`n") + "`n", $utf8)
[System.IO.File]::WriteAllText((Join-Path $directory 'cli-drift.md'), (ConvertTo-CliSyncMarkdown -Result $result), $utf8)
return $result
