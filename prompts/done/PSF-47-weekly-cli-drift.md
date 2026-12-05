---
id: PSF-47
priority: medium
effort: medium
---

# PSF-47: Detect newly added, changed and deprecated Salesforce CLI commands weekly

Issue: https://github.com/tonygward/psfdx/issues/210

## Objective

Automatically identify material upstream Salesforce CLI capability changes and route actionable gaps into the backlog.

## Scope

A scheduled latest-stable CLI inventory compared with the committed baseline; added, removed and changed commands and flags and plugin changes; no report when nothing material changes; manual runs; exact CLI and plugin versions; one deduplicated tracking issue; drift never blocks other pull requests.

## Acceptance criteria and tests

Fixture tests prove added, removed and changed command detection; unchanged runs create nothing new; the report links upstream documentation and affected psfdx functions; the issue can be switched off and the raw JSON and Markdown are kept; no org credentials.

## Delivered

Pull requests 368 and 371. Writing the change and merging it automatically are later work the owner asked for, outside this issue.
