# Org list rows from `sf org list --json` carry an access token. These helpers copy only named, non-secret properties,
# so a new credential field added by a future CLI can never reach the pipeline (an allowlist, never a denylist).

# Always present on every row, even when the CLI leaves them out (the shape psfdx has always returned).
$script:SalesforceOrgListCoreProperties = @('orgId', 'instanceUrl', 'username', 'connectedStatus', 'isDevHub', 'lastUsed', 'alias')

# Added when the CLI reports them. None of them is a credential.
$script:SalesforceOrgListExtraProperties = @(
    'aliases', 'orgName', 'namespacePrefix', 'namespace', 'instanceApiVersion', 'instanceApiVersionLastRetrieved',
    'isDefaultUsername', 'isDefaultDevHubUsername', 'defaultMarker', 'isSandbox', 'isScratch', 'loginUrl', 'oauthMethod',
    'tracksSource', 'trailExpirationDate', 'isExpired', 'expirationDate', 'createdDate', 'createdBy', 'edition', 'status',
    'devHubUsername', 'devHubId', 'signupUsername'
)

function Select-SalesforceOrgListProperty {
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false, ValueFromPipeline = $true)][AllowNull()] $InputObject
    )
    process {
        if ($null -eq $InputObject) { return }
        $row = [ordered]@{}
        foreach ($name in $script:SalesforceOrgListCoreProperties) {
            $value = $null
            if ($null -ne $InputObject.PSObject.Properties[$name]) { $value = $InputObject.$name }
            $row[$name] = $value
        }
        foreach ($name in $script:SalesforceOrgListExtraProperties) {
            if ($null -ne $InputObject.PSObject.Properties[$name]) { $row[$name] = $InputObject.$name }
        }
        [pscustomobject]$row
    }
}
