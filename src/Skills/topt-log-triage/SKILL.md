---
name: topt-log-triage
description: Analyze a bounded log sample with timestamps and evidence.
version: 1.0.0
---

# Triage a log
Confirm the file, time range and symptom. Limit reads and avoid sensitive files.
Do not collect system-wide logs or upload entire files. Warn about possible secrets in snippets.
Find errors, repeated patterns and the sequence before failure. Cite line ranges and timestamps.
Separate evidence from hypotheses; a message containing "error" is not automatically the root cause.
Suggest a safe next check. Do not restart services, change registry, install tools or elevate silently.
Finish with evidence, likely causes, unknowns and a minimal verification plan.
