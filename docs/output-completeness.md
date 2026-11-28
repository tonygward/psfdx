# Output completeness

psfdx returns what the Salesforce CLI returns. This page records where a cmdlet changes the CLI's `--json` result, and why. It comes from the audit in issue #320, which put correctness ahead of saving tokens: a cmdlet does not drop a meaningful field to make its output shorter.

## The rule

- A cmdlet that wraps one `sf` command returns the CLI's `result` unchanged. `Show-SalesforceResult` converts the JSON and throws when `status` is not 0. About 165 cmdlets work this way. False, null, empty and nested values come back exactly as the CLI sent them.
- A SOQL query (`Select-SalesforceRecords`, and cmdlets built on it) returns the records with only the `attributes` envelope removed.
- A narrower or friendlier view goes in the default display (`PSStandardMembers.DefaultDisplayPropertySet`) or in an explicit switch, not in the returned object.
- A CLI failure throws. A successful empty result returns nothing, not a fake record.

## Intentional changes

| Cmdlet | Change | Why |
| --- | --- | --- |
| `Get-SalesforceOrgDetails`, `Get-SalesforceAuthorizations`, `Connect-SalesforceAccessToken`, `Connect-SalesforceAuthUrl`, `Connect-SalesforceJwt`, `Get-SalesforceAuthenticatedUser`, `Get-SalesforceOrgUser`, `New-SalesforceUser` | Remove `accessToken`, `refreshToken`, `sfdxAuthUrl`, `password`, `clientSecret` and `privateKey`. Every other field is kept. `Get-SalesforceOrgDetails -IncludeToken` returns the raw result. | Anyone holding a token or authorization URL can act as that user. |
| `Get-SalesforceConnections`, `Get-SalesforceScratchOrgs` | Copy only named non-secret fields (an allowlist in `psfdx-shared/SalesforceOrgList.ps1`). The seven original fields are always present; others such as `instanceApiVersion`, `isSandbox`, `expirationDate`, `devHubUsername` and `edition` appear when the CLI reports them. | Every `sf org list` row carries an access token, and an allowlist means a new credential field in a future CLI can never leak. Before #320 only the seven fields were kept, which dropped a scratch org's expiry date. |
| `Describe-SalesforceFields` | Returns the complete field describe, sorted by name. The default table shows `name`, `label`, `type` and `byteLength`. | Before #320 it returned only those four properties, dropping `custom`, `nillable`, `referenceTo`, `calculated` and the rest. |
| `Describe-SalesforceMetadataTypes` | Returns type names by default (the `-Type` validation and completers depend on that). `-Detailed` returns the complete objects. | Names are what most callers need; the full objects stay available. Before #320 a CLI failure returned an empty list; it now throws. |
| `Get-SalesforceLimits` | Adds `Used` and `UsedPercent`; `-Threshold` filters. The CLI fields are unchanged. | Utilisation without arithmetic in every caller (#322). |
| `Get-SalesforceCodeCoverage` | Builds its own objects from Tooling API queries; `-Aggregate` joins aggregate coverage to classes and triggers. | It is not a wrapper of one CLI command (#321). |

## Compatibility

Adding properties to an object does not break code that reads the properties it used before. It does change `Export-Csv` and `ConvertTo-Json` output, which write every property, so `Describe-SalesforceFields | Export-Csv` now has more columns. Select the columns first to keep the old file.

## Checking a cmdlet

The tests feed each changed cmdlet a fixture containing false, null, nested and namespaced values, plus a credential where the command can return one, and check what comes out. Compare a cmdlet with `sf <command> --json` on a sandbox when you change it, and add a row here for any deliberate change.
