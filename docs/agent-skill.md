# Install the PSFDX Agent Skill

The [PSFDX skill](../skills/psfdx/SKILL.md) helps agents discover PowerShell commands and safely work with authorized Salesforce orgs. Install PowerShell, the Salesforce CLI and [PSFDX](install.md) on the machine where the agent runs.

With Node.js installed, run this from the Salesforce project's directory. Add `--global` to install it for every project:

```powershell
npx skills add tonygward/psfdx --skill psfdx --agent claude-code
```

Or, from a clone of this repository, run the following in PowerShell. Replace `<project>` with the Salesforce project's path.

```powershell
$skill = '<project>/.claude/skills/psfdx'
New-Item -ItemType Directory -Path $skill -Force | Out-Null
Copy-Item -Path ./skills/psfdx/SKILL.md, ./skills/psfdx/references -Destination $skill -Recurse -Force
```

For a personal Claude Code installation, use `Join-Path $HOME '.claude/skills/psfdx'` for `$skill`. For another compatible agent, use its configured skills directory and keep the `psfdx/SKILL.md` and `psfdx/references/` layout. In Claude Code, try `/psfdx` or ask for a read-only Salesforce task using PSFDX.

Both routes install `SKILL.md` and its `references/` folder. The references in `skills/psfdx/references/` are generated from command help by `site/Update-ModuleReference.ps1`, together with `docs/reference/` and the website, and website CI fails if they are stale. Website CI publishes a `psfdx-agent-skill` artifact with the same folder layout. Refresh the skill and references from the same checkout when upgrading.

See [Claude Code skills](https://code.claude.com/docs/en/skills) and the [Agent Skills specification](https://agentskills.io/specification) for loader details.

## What the skill contains

The skill starts with a table of 17 everyday tasks and the PSFDX command for each: checking which org an alias is and whether it is a sandbox, SOQL, objects and fields, limits, code coverage, Apex tests, flows, metadata listing and retrieval, deployment preview, validation and summary, org comparison and users. `Get-Command` and `Get-Help` are the fallback for anything else. It keeps the rules on confirming the target org, credentials and approval for destructive or production changes.

A test parses every command in the skill and checks it against the modules' own metadata: the command exists, each parameter exists, and a literal value is one the parameter accepts. A renamed command or parameter fails the build instead of misleading an agent.

### Size and discovery (estimate)

| | Before (discovery first) | After (task table) |
| --- | ---: | ---: |
| `SKILL.md` | 3,582 characters, about 900 tokens | 5,601 characters, about 1,400 tokens |
| Discovery calls before a listed task | 2: the command list, then `Get-Help -Full` | 0 |
| Discovery output before the first task | about 25,000 characters (the list of 306 commands, 19,642, plus a median `Get-Help -Full` of 5,537), about 6,300 tokens | none |
| Discovery output for each later task | a median `Get-Help -Full`, about 1,400 tokens | none |

Tokens are estimated at four characters each, from the help in this repository. This is a static estimate of what the instructions ask an agent to read, not a measured agent run; the evaluation benchmark records real tool calls and tokens.

## Validation and v1.0

The [fixture tests](../skills/psfdx/AgentSkill.Tests.ps1) run the two read-only examples from the skill and compare them with PowerShell scripts that call raw `sf`, parse its JSON, and check its status explicitly.

| Workflow | PSFDX lines | Raw `sf` script lines | Result |
| --- | ---: | ---: | --- |
| Bounded account query | 1 | 3 | Same projected fields |
| Group accounts by industry | 4 | 6 | Same sorted counts |
| CLI failure | | | Both surface the supplied error |

Both approaches emit the same compact JSON for equivalent projected results. For the grouping fixture, the compact summary is smaller than the original CLI JSON envelope. This measures the returned text for that fixture and does not measure network traffic, latency, or live-org reliability.

The skill targets v1.0 after a compatible agent loads the installed skill and completes the read-only workflows against an authorized sandbox. The automated checks use synthetic data.
