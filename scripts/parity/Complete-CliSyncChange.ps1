<#
.SYNOPSIS
After Claude's changes are applied: takes the new inventory and runs the generators the repository requires.
.DESCRIPTION
Copies the new inventory over docs/cli-parity-inventory.json, regenerates the parity report and the command reference. It loads the
modules, so it runs code from the change: only call it in a job that holds no secrets. -Check then fails unless parity is back to 100%.
#>
[CmdletBinding()]
Param(
    [Parameter(Mandatory = $false)][string] $NewInventory,
    [Parameter(Mandatory = $false)][switch] $Check
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if ($Check) {
    . (Join-Path $PSScriptRoot 'CliParity.ps1')
    . (Join-Path $PSScriptRoot 'CliSync.ps1')
    $report = [System.IO.File]::ReadAllText((Join-Path $root (Join-Path 'docs' 'cli-parity.json'))) | ConvertFrom-Json
    $gaps = @(Get-CliSyncGaps -Report $report)
    if ($gaps.Count -gt 0) { throw ("Parity is not complete:" + [Environment]::NewLine + ($gaps -join [Environment]::NewLine)) }
    return 'Parity is complete.'
}
if (-not $NewInventory) { throw 'Give -NewInventory, or -Check.' }
Copy-Item -LiteralPath $NewInventory -Destination (Join-Path $root (Join-Path 'docs' 'cli-parity-inventory.json')) -Force
& (Join-Path $PSScriptRoot 'New-CliParityReport.ps1')
& (Join-Path $root (Join-Path 'site' 'Update-ModuleReference.ps1'))
