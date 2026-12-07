<#
.SYNOPSIS
Fails when a CLI sync patch changes anything it may not (see Test-CliSyncPath) and, with -Code, when module code does something a sync
may not add (see Get-CliSyncCodeProblems). Run it before applying the patch.
#>
[CmdletBinding()]
Param(
    [Parameter(Mandatory = $true)][string] $Patch,
    [Parameter(Mandatory = $true)][ValidateSet('author', 'final')][string] $Stage,
    [Parameter(Mandatory = $false)][switch] $Code,
    # The drift report of the run. Only a CLI release with breaking changes may remove commands or parameters.
    [Parameter(Mandatory = $false)][string] $Drift
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'CliParity.ps1')
. (Join-Path $PSScriptRoot 'CliSync.ps1')
$repository = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$allowRemoval = $false
if ($Drift) { $allowRemoval = ([System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $Drift).Path) | ConvertFrom-Json).breaking -eq $true }
$problems = @(Get-CliSyncPatchProblems -Patch $Patch -Stage $Stage -Repository $repository -Code:$Code -AllowRemoval:$allowRemoval)
if ($problems.Count -gt 0) { throw ($problems -join [Environment]::NewLine) }
"The patch is acceptable ($Stage)."
