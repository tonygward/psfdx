<#
.SYNOPSIS
Fails when a CLI sync patch changes anything it may not (see Test-CliSyncPath). Run it before applying the patch.
#>
[CmdletBinding()]
Param(
    [Parameter(Mandatory = $true)][string] $Patch,
    [Parameter(Mandatory = $true)][ValidateSet('author', 'final')][string] $Stage
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'CliParity.ps1')
. (Join-Path $PSScriptRoot 'CliSync.ps1')
$repository = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$problems = @(Get-CliSyncPatchProblems -Patch $Patch -Stage $Stage -Repository $repository)
if ($problems.Count -gt 0) { throw ($problems -join [Environment]::NewLine) }
"The patch is acceptable ($Stage)."
