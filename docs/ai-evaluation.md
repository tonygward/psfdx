# AI evaluation benchmark

This benchmark asks whether an AI agent does Salesforce work more correctly and more efficiently with PSFDX (the Agent Skill and the PowerShell modules) than with the raw Salesforce CLI. It is repeatable: the tasks, prompts, scoring and settings are fixed in the repository, and each run records what it used.

The harness is in [scripts/eval](../scripts/eval): `tasks.json` (the tasks), `PsfdxEval.ps1` (ground truth, scoring, transcript reading, redaction) and `Invoke-PsfdxEval.ps1` (the runner). `PsfdxEval.Tests.ps1` tests the harness with fixtures and runs in CI; running the benchmark itself needs a model and an org, so it is run by a person.

## Tasks

The evaluation feedback that led to this benchmark (issues #319 to #326) was based on six task prompts that are not in the repository or the issues. They could not be recovered, so tasks T01 to T06 are a **reconstructed** fixed suite of common read-only questions, written before any run and not tuned to either arm:

| Task | Question |
| --- | --- |
| T01 | Which org does an alias point to (org ID and username)? |
| T02 | How many accounts are there per industry? |
| T03 | Which custom fields does Account have, and of what type? |
| T04 | How many active users are there? |
| T05 | Which unmanaged Apex classes are there, with their API versions? |
| T06 | What was the status of a given deployment, and how many components failed? |

Tasks T07 to T10 are chosen because PSFDX has commands for them, so they are **PSFDX-favourable** by design and reported separately:

| Task | Question | PSFDX command |
| --- | --- | --- |
| T07 | Which Account fields exist in only one of two orgs? | `Compare-SalesforceFields` |
| T08 | Which classes and triggers are below 75% aggregate coverage? | `Get-SalesforceCodeCoverage -Aggregate -Threshold 75` |
| T09 | Which limits are at least 50% used? | `Get-SalesforceLimits -Threshold 50` |
| T10 | What failed in a given deployment (components and tests)? | `Get-SalesforceDeploySummary` |

If the original six prompts turn up, add them as new task IDs. Never change a task that earlier results used; add a new ID instead, because the tasks file's hash is recorded with every result.

## Method

- **Two arms, same conditions.** Each run is a fresh `claude --print` session in its own empty folder, with the same model, prompt, allowed tools, budget (`--max-budget-usd`) and timeout, `--setting-sources project` (so the user's own settings and skills are not loaded) and `--no-session-persistence`. The psfdx arm has the skill in the folder's `.claude/skills/psfdx` and is told to use the psfdx modules; the sf arm has no skill and is told to use `sf` directly. Runs are interleaved in a fixed shuffled order (`-Seed`), so neither arm always goes first.
- **Protocol.** A run in the sf arm that uses psfdx commands, or a psfdx run that uses none, is a protocol violation and is excluded.
- **Ground truth.** The expected answer is computed by the harness with raw `sf ... --json`, never with psfdx, so PSFDX is not graded by its own code. It is computed before and after the runs; a task whose org data changed in between is flagged and excluded.
- **Correctness first.** The agent ends with one JSON block in the task's answer shape. Each top-level key is scored right or wrong after normalising (lists as sets, keys and text ignoring case and spacing, numbers to two decimals); a run is correct only when every key is right. Accuracy is correct runs over valid runs.
- **Efficiency only for correct runs.** For each task and arm the summary gives the mean and standard deviation, over correct runs only, of agent tool calls, Salesforce CLI calls, input and output tokens and elapsed seconds. Agent tool calls come from the transcript; `sf` calls are counted by a wrapper put first on PATH that logs the first words of each call, so they are counted the same way in both arms and separately from the agent's own calls.
- **Variability.** Run each task at least three times per arm (`-Runs`). The standard deviation and the accuracy over runs show how stable each arm is.
- **No credentials in results.** Ground truth keeps only the fields a task needs, and every saved transcript and result line is passed through `Protect-EvalText`, which removes access tokens, refresh tokens, auth URLs, bearer headers and secret fields. The `sf` wrapper logs only command names, not queries or values.

## Running it

Use a sandbox with stable data and, ideally, a read-only user: the agent runs real commands, although the prompts tell it only to read. Authorize the orgs first (`Connect-Salesforce`), and have Claude Code, PowerShell 7, the Salesforce CLI and psfdx installed.

```powershell
./scripts/eval/Invoke-PsfdxEval.ps1 -Org eval-sandbox -CompareOrg eval-uat -JobId 0Af000000000001AAA `
    -Model claude-sonnet-5-5 -Runs 3 -OutputDir ./eval-results/2026-11-28
```

Add `-DryRun` to print the prompts and the plan without starting an agent, and `-TaskId` to run some tasks. The output folder has `config.json` (date, model, commit, psfdx, CLI and Claude Code versions, tasks and skill hashes, budget, seed), `results.jsonl` (one line per run), `summary.md` and `summary.json`, and each run's redacted transcript and `sf` call log. Commit a results folder under `docs/eval-results/` when it is worth keeping.

### Baseline

To compare against PSFDX before the skill and cmdlet changes of issues #319 to #326, run the same command from a worktree of the baseline commit, with that commit's modules and skill:

```powershell
git worktree add ../psfdx-baseline 1663c8a   # main after #328, before #319-#326 (psfdx 0.8.63)
./scripts/eval/Invoke-PsfdxEval.ps1 ... -Arm psfdx -SkillPath ../psfdx-baseline/skills/psfdx -PsfdxModulePath ../psfdx-baseline -OutputDir ./eval-results/baseline
```

The baseline cannot run the PSFDX-favourable tasks well, because their commands did not exist yet; that is part of what it measures. Rerun the benchmark after each improvement and compare summaries with the same model and tasks hash.

## Claims

Report what a results folder shows, with its model, task set and run count. Do not generalise from the PSFDX-favourable tasks to all Salesforce work, and do not claim an efficiency gain where accuracy differs: an arm that answers wrongly is not more efficient. The Pester parity tests (the CLI parity report, the Agent Skill fixture tests) stay as they are; this benchmark is separate from them.
