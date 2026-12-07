# Salesforce CLI compatibility checks

psfdx is tested against the **latest stable Salesforce CLI** (`sf`). No CLI version is pinned anywhere. Two lanes guard against CLI changes; neither needs an org or credentials. Both live in `tests/CliCompatibility.Tests.ps1`, with shared code in `tests/CliCompatibility.Helpers.ps1` and the command list in `tests/cli-compatibility.json`.

| Lane | Needs the CLI | Where it runs | What it proves |
| :--- | :--- | :--- | :--- |
| Offline | No | Every `Invoke-Pester -Path . -CI`, on every leg | psfdx builds no removed command, no legacy flag and no command outside the known list. It compares against a list, **not** against the CLI, so it is **not proof** that psfdx works with the current CLI. |
| Live | Yes, the latest stable | `CI - Salesforce CLI compatibility`: pull requests that touch a module, every Monday, and by hand; Ubuntu and Windows | Every command psfdx runs answers `sf <command> --help` on the current CLI, and every flag psfdx passes is listed in that help. |

For how much of the CLI psfdx covers, rather than whether what it runs still works, see the [parity report](cli-parity.md).

## Upstream Salesforce CLI references

- [Official Salesforce CLI source](https://github.com/salesforcecli/cli) for the `sf` executable.
- [Salesforce CLI releases](https://github.com/salesforcecli/cli/releases) for release history and version changes.
- [Salesforce CLI GitHub organisation](https://github.com/salesforcecli) for command plugin source, including [org commands](https://github.com/salesforcecli/plugin-org) and [Apex commands](https://github.com/salesforcecli/plugin-apex).

## Offline lane

It parses every module `.psm1` and `psfdx-shared` script and takes each string that starts with `sf `. It checks them against `tests/cli-compatibility.json`:

| Check | Fails when | Suggestion in the message |
| :--- | :--- | :--- |
| Removed command | the command is in `removedCommands` (`sfdx`, `sf force ...`, `sf deploy metadata`, `sf org clone sandbox`) | the replacement |
| Legacy flag | a string contains a flag in `legacyFlags` (for example `--targetusername`) | the new flag |
| Unknown command | the command is not in `knownCommands` | run `sf <command> --help`, then add it or replace it |

A failure reads `psfdx-logs/psfdx-logs.psm1 Get-Thing: <problem> (<command>). Suggested: <replacement>`. Only the command words are reported, never flag values, so no secrets reach the output or the report. Commands whose later words are variables (`sf lightning dev $Mode`) match on the leading words.

## Live lane

Run it yourself:

```powershell
npm install --global @salesforce/cli@latest   # the latest stable release; never a release candidate
$env:PSFDX_SF_CLI_HELP = '1'
Invoke-Pester -Path ./tests/CliCompatibility.Tests.ps1 -CI -Output Detailed
```

- **The CLI version is logged.** The test prints `Salesforce CLI version under test: X.Y.Z`, and the same version is in the JSON report, the job summary and the uploaded artifact.
- **It fails, never skips.** With `PSFDX_SF_CLI_HELP=1`, a missing CLI is a failure: `Salesforce CLI ('sf') was not found on PATH. Install the latest stable CLI...`.
- **Commands.** `sf <command> --help` must succeed for every command psfdx uses. A command that vanished, or whose plugin is missing, is reported with the suggestion `sf <command> --help` and `sf commands`.
- **Flags.** The flags psfdx passes in a function (a string that is an `sf` command or starts with `--`) must all appear in the FLAGS or GLOBAL FLAGS section of the help for that function's commands. A missing flag is reported as `<file> <function>: Flag '--x' is not listed by the CLI help (sf <command>)`.
- **Topic commands.** `sf lightning dev` is a topic whose help lists subcommands, not flags, so its flags are not checked. The report lists these under `topicCommands`.
- **Plugins.** The agent and Lightning plugins come bundled with the CLI. If a command's plugin is ever not bundled, install it in the workflow and the failure message will say so.

### Report

Both lanes write a JSON report: `lane` (`offline` or `live-help`), `cliVersion` (the exact version, or `not checked (offline lane)`), the commands checked and any findings. Set `PSFDX_CLI_COMPAT_REPORT` to a path to keep it. The workflow uploads it as the artifact `cli-compatibility-ubuntu` / `cli-compatibility-windows` and writes the version and findings into the job summary.

### What a failure means

The live lane fails when the **CLI** changed, not only when psfdx did, so a Monday run can fail with no code change. Fix psfdx (the cmdlet's command string and its test), then update `knownCommands`, `removedCommands` or `legacyFlags` if needed. The merge gate also holds Matrix pull requests while a workflow run for their commit is failing, so a failing live lane stops auto-merge for module changes until it is fixed.

## Keeping the list current

`tests/cli-compatibility.json` holds `knownCommands`, `removedCommands` and `legacyFlags`. It has no CLI version. When psfdx starts using a new `sf` command, add it to `knownCommands`; the live lane then checks it against the real CLI.

## Weekly upstream drift

The lanes above catch what **breaks**. `Housekeeping - Weekly Salesforce CLI sync` also catches what is **new**: every Friday, and by hand, it takes the command list of the latest stable CLI and compares it with the committed [`cli-parity-inventory.json`](cli-parity-inventory.json) (`scripts/parity/Compare-CliInventory.ps1`). It needs no org or credentials and never blocks a pull request.

- **Material changes:** a command, flag or listed value added or removed; a flag's type, default, required or repeatable setting; an alias, state or visibility; a plugin added or removed, or a command moving plugin. The CLI version, summaries and plugin versions alone are not material and raise nothing.
- **One tracking issue**, titled `CLI sync: Salesforce CLI X.Y.Z`. It lists the changes, which may break callers, the psfdx functions that run each command, and the gaps the new inventory opens in the [parity report](cli-parity.md). The same changes are never raised twice, even after the issue is closed; different changes update the open issue.
- **Artifacts:** each run keeps the new inventory, the plugin versions and the report as JSON and Markdown.
- **Switches:** the repository variable `CLI_SYNC_ISSUE=false` keeps the report in the run only; `CLI_SYNC_ENABLED=false` stops the scheduled run.
- **By hand:** the `cli_version` input compares an exact version, and the issue is only touched when `update_issue` is ticked.

### Writing and merging the change

On the Friday run, or a manual run with `author` ticked, the workflow then writes the change, opens a pull request on `sync/cli-<version>`, and the merge gate merges it. No person approves it (owner's decision, 2026-12-07; see the [execution policy](execution-policy.md)).

1. **Author** ([`housekeeping-cli-sync-attempt.yml`](../.github/workflows/housekeeping-cli-sync-attempt.yml)): Claude follows [`sync-prompt.md`](../scripts/parity/sync-prompt.md) with the same arguments Matrix uses: file tools only, confined to the repository and the task folder, with a turn and cost limit. The job holds the Claude token, no GitHub write access, and runs nothing Claude wrote.
2. **Verify:** a second job with no secrets applies the change, takes the new inventory, regenerates the parity report and command reference, requires parity back at 100% and runs the Pester and website tests.
3. **Review:** a second Claude session, which did not write the change, reads it against the new `sf` help ([`review-prompt.md`](../scripts/parity/review-prompt.md)). Only an explicit pass counts. A failed test or a refused review gets one repair attempt.
4. **Open:** a last job runs no code from the change. It checks every path and call (`Test-CliSyncPatch.ps1`), applies the patch and opens the pull request with `RELEASE_TOKEN`, so CI runs. An earlier unmerged sync pull request is closed as superseded.
5. **Merge:** the gate's [sync lane](pipelines.md#gate---matrix-auto-merge) merges the reviewed commit once every check passes. The usual release and Gallery publish follow, and the tracking issue is told at each step.

The code checks (`Get-CliSyncCodeProblems`) refuse a change that adds anything a wrapper does not need (network, process, file-writing or run-time-chosen calls), changes a manifest beyond its exports, adds a module, touches `psfdx-shared`, or removes a command or parameter when the CLI removed nothing.

A version whose pull request was merged or closed is not written again; one still open at the next run did not merge, and is rewritten from the current `main`. To stop a pull request, close it.

**What can still go wrong.** The tests are mocked and no org is used, and a review by a model can miss a defect. A published Gallery version cannot be replaced: unlist it and release a fix.

The sync sees only what the command list records. A change in what a command does or prints, with the same flags, does not show.

## First-generation (`package1`) commands

Decision for issue 250: psfdx wraps the four `sf package1 version` commands (`create`, `create get`, `display`, `list`) in psfdx-packages, as `New-SalesforceFirstGenPackageVersion`, `Get-SalesforceFirstGenPackageVersionCreateStatus`, `Get-SalesforceFirstGenPackageVersion` and `Get-SalesforceFirstGenPackageVersions`.

- **Why wrap them.** They are GA commands, not deprecated aliases, and a team that is moving a managed package to second generation needs them: `Convert-SalesforcePackage` converts a released 1GP package, and these commands show which 1GP versions exist and upload new ones from the packaging org.
- **Why separate names.** The cmdlets say `FirstGen` so they are not confused with the second-generation `Get-SalesforcePackageVersions` and `New-SalesforcePackageVersion`. Nothing about the 2GP cmdlets changed.
- **Risk.** Salesforce is steering new work to second generation, so these commands may be deprecated in a later CLI release. The live lane (`PSFDX_SF_CLI_HELP=1`) fails when a command or flag disappears, which is the signal to remove the matching cmdlet in a breaking release.
- **Nothing left out.** These four are the only `package1` commands in the CLI version that `docs/cli-parity.md` was generated from, so `sf package1` is fully covered. A new `package1` command shows up as missing in the next parity report.

## Rollback

The checks are test-only. To stop the live lane, disable or delete `.github/workflows/ci-cli-compat.yml`. To remove the checks entirely, revert the test files; nothing in the modules depends on them.
