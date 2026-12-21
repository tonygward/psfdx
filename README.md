![PSFDX](images/psfdx-logo.png)
[![CI](https://github.com/tonygward/psfdx/actions/workflows/ci.yml/badge.svg)](https://github.com/tonygward/psfdx/actions/workflows/ci.yml)
[![Mentioned in Awesome PowerShell Modules](https://awesome.re/mentioned-badge.svg)](https://github.com/markwragg/awesome-powershell-modules#readme)

# Salesforce. Meet PowerShell.

Powerful Salesforce tools. Familiar PowerShell commands. One `|` away from anything.

psfdx brings the Salesforce CLI into PowerShell: familiar commands and structured objects for Salesforce development, administration and automation. Open source, MIT licensed. The website is [psfdx.com](https://psfdx.com).

```powershell
Install-Module psfdx
```

PowerShell 7 on Windows, macOS and Linux, or Windows PowerShell 5.1. Commands that use `sf` require [Salesforce CLI](https://developer.salesforce.com/tools/salesforcecli) v2 or newer: see [Set up Salesforce CLI](#set-up-salesforce-cli).

## A simpler, more intuitive way to work with Salesforce

psfdx brings the power of the Salesforce CLI into PowerShell, making everyday Salesforce development, administration and automation easier.

- **Objects, not JSON.** Every command returns real PowerShell objects, not text to parse. Pipe them straight into `Where-Object`, `Sort-Object`, `Group-Object` or `Export-Csv`. No `jq`, no string handling.
- **Runs everywhere.** PowerShell 7 on Windows, macOS and Linux. Windows PowerShell 5.1 is supported too.
- **Everything is discoverable.** `Get-Command` and `Get-Help` are all you need to find every command and every parameter, with examples.
- **Deploy and test as you save.** Run `Watch-SalesforceApex` in your project. Every save deploys the change and runs its tests.
- **PSFDX Agent Skill.** Give Claude Code and compatible agents the PSFDX command for 17 everyday Salesforce tasks, plus the rules for checking the target org and asking before changes. See [Install the PSFDX Agent Skill](#install-the-psfdx-agent-skill).

## Get started

```powershell
Install-Module psfdx
Import-Module psfdx
Get-Command -Module psfdx*
```

PowerShell asks about the untrusted PSGallery repository. Answer `Y` or `A`:

![Install-Module psfdx asks about the untrusted PSGallery repository](images/psfdx-install-trust-prompt.png)

That one command installs every module: there are no other packages to install. How the package works, upgrades and troubleshooting are in [docs/install.md](docs/install.md).

### Set up Salesforce CLI

If `sf` is missing and Node.js and npm are on PATH, set `$env:PSFDX_CLI_INSTALL = 'Prompt'` to ask before installing. In CI, set it to `Install` to explicitly allow unattended installation. The default is `Never`. PSFDX leaves existing CLI installations alone.

You can also install or update the CLI yourself with `Install-SalesforceCli` and `Update-SalesforceCli`, which use npm (`@salesforce/cli`), the install method Salesforce supports. If you installed the CLI with the old Homebrew tap (`sfdx-cli/tap/sf`), uninstall it with `brew uninstall sfdx-cli/tap/sf` first. psfdx is tested against the latest stable Salesforce CLI; see [docs/cli-compatibility.md](docs/cli-compatibility.md).

### 1. Connect to your sandbox

```powershell
Connect-Salesforce -Sandbox
```

A web browser opens: log in to Salesforce as you normally would. Add `-Verbose` (or set `$VerbosePreference = 'Continue'`) to see the Salesforce CLI commands psfdx runs:

![Connect-Salesforce with Verbose](images/connect-verbose.png)

### 2. Explore built-in help

```powershell
Get-Help Select-SalesforceRecords -Full
```

Every command has full help: synopsis, syntax, every parameter, examples and a **SALESFORCE CLI** section naming the `sf` command it runs.

### 3. Export Salesforce records to CSV

```powershell
Select-SalesforceRecords `
    -Query 'SELECT Id, Name FROM Account LIMIT 10' `
    -TargetOrg myorg |
    Export-Csv -Path './accounts.csv' -NoTypeInformation
```

### 4. Update the entire suite

```powershell
Update-Module psfdx
```

### Discover every command and parameter

Use `Get-Command -Module psfdx` to list the core cmdlets or `Get-Command -Module 'psfdx*'` to list all modules after `Import-Module psfdx`. PowerShell's built-in help includes descriptions, parameters, examples and the underlying `sf` mapping. Further reference: the [command reference](docs/reference/README.md) · the [Salesforce CLI parity report](docs/cli-parity.md).

### Install the PSFDX Agent Skill

With Node.js installed, run this from your project directory:

```powershell
npx skills add tonygward/psfdx --skill psfdx --agent claude-code
```

Run `/psfdx` in Claude Code. To install the skill across projects, add `--global` to the install command. The `npx` command installs the skill and its offline command reference. For prerequisites, see the [full installation guide](docs/agent-skill.md).

## Beyond Salesforce CLI

PSFDX goes beyond wrapping Salesforce CLI commands. It combines queries, metadata and structured PowerShell objects into higher-level workflows for Salesforce developers, administrators and architects.

**[More beyond Salesforce CLI →](docs/beyond-cli.md)**

### Compare Salesforce environments

**The problem:** a release works in UAT but not in production, and you suspect the fields have drifted apart.

```powershell
Compare-SalesforceFields -SourceOrg uat -TargetOrg prod -ObjectName Account, Opportunity |
    Format-Table ObjectName, FieldName, Difference, Property, SourceValue, TargetValue
```

```text
ObjectName  FieldName           Difference      Property       SourceValue                  TargetValue
----------  ---------           ----------      --------       -----------                  -----------
Account     Customer_Tier__c    Changed         PicklistValues ["Gold","Platinum","Silver"] ["Gold","Silver"]
Account     Region__c           MissingInTarget Type           picklist
Opportunity Discount_Percent__c Changed         Precision      5                            3
Opportunity Partner_Code__c     Changed         Length         20                           10
Opportunity Partner_Code__c     Changed         Nillable       true                         false
```

Illustrative output from made-up orgs. Its shape and formatting are what the command returns.

One row per difference: fields missing from either org, and each changed property with both values. It only reads the orgs. With the CLI alone you would run `sf sobject describe` for each object in each org, then match the fields and compare the properties in your own script. See also `Compare-SalesforcePermissions` and `Compare-SalesforceMetadata` in [Beyond Salesforce CLI](docs/beyond-cli.md#compare-orgs).

## Modules

One install, every module. Each module has a full command reference, generated from the commands' own help (the same reference as [psfdx.com/modules](https://psfdx.com/modules/)); the [full reference index](docs/reference/README.md) lists them all.

| Module | What it is for |
| :--- | :--- |
| [psfdx](docs/reference/psfdx.md) | Connection, users, permissions and APIs |
| [psfdx-data](docs/reference/psfdx-data.md) | SOQL, records, files, tree data and Bulk API 2.0 |
| [psfdx-org](docs/reference/psfdx-org.md) | Sandboxes and scratch orgs |
| [psfdx-metadata](docs/reference/psfdx-metadata.md) | Retrieve, deploy and describe metadata |
| [psfdx-logs](docs/reference/psfdx-logs.md) | Debug logs, flow interviews, login history and event monitoring |
| [psfdx-development](docs/reference/psfdx-development.md) | Projects, tests and deploys |
| [psfdx-devops](docs/reference/psfdx-devops.md) | DevOps Center projects, work items, pipelines and promotion |
| [psfdx-packages](docs/reference/psfdx-packages.md) | Create, version, promote and install packages |
| [psfdx-agentforce](docs/reference/psfdx-agentforce.md) | Agents, Agentforce tests, Data Libraries and MCP |
| [psfdx-plugins](docs/reference/psfdx-plugins.md) | Install, inspect and manage Salesforce CLI plugins |

```powershell
Update-Module psfdx    # one command updates every module
```

## Salesforce CLI coverage

How much of the Salesforce CLI does psfdx wrap? The [Salesforce CLI parity report](docs/cli-parity.md) answers it command by command, down to the flags and their values. It is generated from the commands the modules actually run; how to read and regenerate it is at the end of the report.

## Working on psfdx

The Gallery is the supported way to install psfdx. To change psfdx itself, clone the repository and run `./install.ps1` (Mac or Linux) or `./install-windows.ps1` (Windows). That installs the modules separately, so each one is imported on its own (for example `Import-Module psfdx-logs`). Don't combine it with the Gallery install on the same machine. See [CLAUDE.md](CLAUDE.md) and [docs/](docs/) for how the project is built and tested.

## Licence

psfdx is released under the MIT licence. See [LICENSE](LICENSE). psfdx is an independent open-source project and is not affiliated with or endorsed by Salesforce.
