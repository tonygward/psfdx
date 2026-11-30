---
name: psfdx
description: Use PSFDX PowerShell commands to query Salesforce, inspect orgs and metadata, and compose object pipelines. Activate for Salesforce tasks where PowerShell is available and PSFDX is installed or the user wants to set it up.
---

# PSFDX

PSFDX wraps the Salesforce CLI (`sf`) in PowerShell commands that return objects. Run `Import-Module psfdx` once per session. If `Get-Module -ListAvailable psfdx` finds nothing, ask before installing: install the [Salesforce CLI](https://developer.salesforce.com/tools/salesforcecli), then `Install-Module psfdx -Scope CurrentUser`.

Use an org the user has already authorized. If sign-in is needed, ask the user to run `Connect-Salesforce -Sandbox` (or `-CustomUrl` for My Domain) themselves. Never ask for tokens, auth URLs, passwords or client secrets in chat, and keep them out of commands, logs and output.

## Everyday tasks

Pass `-TargetOrg <alias>` to every org command. Replace `my-sandbox`, object names and IDs with the user's.

| Task | Command |
| --- | --- |
| Confirm which org an alias is (no secrets in the result) | `Get-SalesforceOrgDetails -TargetOrg my-sandbox` |
| Check it is a sandbox | `Select-SalesforceRecords -Query 'SELECT IsSandbox, OrganizationType FROM Organization' -TargetOrg my-sandbox` |
| Run SOQL (add `-UseToolingApi` for Tooling objects) | `Select-SalesforceRecords -Query 'SELECT Id, Name FROM Account LIMIT 10' -TargetOrg my-sandbox` |
| List custom objects | `Describe-SalesforceObjects -Category custom -TargetOrg my-sandbox` |
| Field inventory (type, nillable, lookups, formulas, namespace) | `Get-SalesforceFieldInventory -ObjectName Account -CustomOnly -TargetOrg my-sandbox` |
| Every describe property of each field | `Describe-SalesforceFields -ObjectName Account -TargetOrg my-sandbox` |
| Limits that are nearly used up | `Get-SalesforceLimits -Threshold 80 -TargetOrg my-sandbox` |
| Classes and triggers below 75% coverage | `Get-SalesforceCodeCoverage -Aggregate -Threshold 75 -TargetOrg my-sandbox` |
| Run Apex tests and wait for the result | `Test-SalesforceApex -ClassName AccountServiceTest -CodeCoverage -TargetOrg my-sandbox` |
| Active flows and their versions | `Get-SalesforceFlows -ActiveOnly -TargetOrg my-sandbox` |
| Components of a metadata type | `Get-SalesforceMetadataComponents -MetadataType ApexClass -TargetOrg my-sandbox` |
| Retrieve a component into the current project | `Retrieve-SalesforceComponent -Type ApexClass -Name AccountService -TargetOrg my-sandbox` |
| Preview what a deployment would change | `Get-SalesforceDeployPreview -SourceDirectory force-app -TargetOrg my-sandbox` |
| Validate a deployment without deploying | `Test-SalesforceDeploy -SourceDirectory force-app -TestLevel TestsInOrg -TargetOrg my-sandbox` |
| Summarise a deployment or validation | `Get-SalesforceDeploySummary -JobId 0Af000000000001AAA -TargetOrg my-sandbox` |
| Compare fields, permissions or metadata between orgs | `Compare-SalesforceFields -SourceOrg uat -TargetOrg prod -ObjectName Account` |
| Active users | `Get-SalesforceUsers -ActiveOnly -TargetOrg my-sandbox` |

Results are objects: filter and shape them with `Where-Object`, `Select-Object`, `Sort-Object` and `Group-Object` instead of parsing text. A query with no rows returns nothing (wrap it in `@()` to count), and a failed command throws the CLI's message. `Compare-SalesforcePermissions` and `Compare-SalesforceMetadata` take the same `-SourceOrg` and `-TargetOrg`.

For anything not in the table, find the command with `Get-Command -Module 'psfdx*' -Noun '*Flow*'` (change the noun), then read `Get-Help <command> -Examples`. Offline references for each module are in [references](references/README.md), for example [psfdx-metadata](references/psfdx-metadata.md); if that folder is missing, use `Get-Help` or the [website reference](https://psfdx.com/modules/). Prefer the installed command's help when it differs from a reference.

## Verify the org and get approval

Confirm the alias resolves to the org the user means before running anything else:

```powershell
Get-SalesforceOrgDetails -TargetOrg my-sandbox | Select-Object id, username, instanceUrl
```

`Get-SalesforceOrgDetails` removes the access token, refresh token, authorization URL and other secrets from its result. Never pass `-IncludeToken`, and never run `sf org display` or `sf org display --verbose` directly: their output contains the access token. An alias alone does not establish that the org is a sandbox; check `IsSandbox` as in the table.

Get explicit approval before anything destructive and before any deployment to production. Say which org, which components and what will change. Prefer `Get-SalesforceDeployPreview`, `Test-SalesforceDeploy` or `-WhatIf` first. Never use `-NoPrompt`, `-Confirm:$false` or similar flags in place of the user's approval.

## Read-only workflows

Run a bounded query against the confirmed alias and select only the fields needed:

```powershell
Select-SalesforceRecords -Query 'SELECT Id, Name FROM Account LIMIT 10' -TargetOrg my-sandbox
```

For a grouped summary, keep the results as objects and project only what the next step needs. This groups a sample of accounts by industry:

```powershell
Select-SalesforceRecords -Query 'SELECT Industry FROM Account WHERE Industry != null LIMIT 100' -TargetOrg my-sandbox |
    Group-Object -Property Industry |
    Select-Object Name, Count |
    Sort-Object Count -Descending
```

Say when a summary covers only the returned sample. If a command fails, keep the actionable error and check the target, permissions and parameters before retrying.
