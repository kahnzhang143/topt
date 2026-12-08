---
name: topt-change-summary
description: Prepare a concise handoff from recorded changes and checks.
version: 1.0.0
---

# Summarize the work
Use the recorded tool results and existing diff/export capabilities; do not invent test results.
Separate pre-existing changes from changes observed in this task; do not revert unrelated work.
List changed files, purpose, checks run, checks skipped, remaining issues and manual follow-up.
Include only necessary snippets and no credentials. Do not auto-commit or upload the summary.
Snapshots only cover tracked file tools, not arbitrary shell, service, database or network effects.
This is a work handoff, not a tamper-proof audit or proof the code has no bugs.
