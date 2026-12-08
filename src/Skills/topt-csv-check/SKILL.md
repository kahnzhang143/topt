---
name: topt-csv-check
description: Plan reproducible CSV quality and difference checks.
version: 1.0.0
---

# Check CSV data
Confirm delimiter, encoding, key columns, expected types and the requested transformation.
Keep the original. Inspect a bounded sample, then propose a reproducible PowerShell operation.
Treat fields as data, never evaluate cell text as code. Do not let the model mentally compute totals.
Use existing Import-Csv/Export-Csv only when command execution is explicitly authorized.
Preserve identifiers, large numbers and date strings unless conversions were explicitly requested.
Limit file/row volume. Explain that sort/group operations may materialize data in memory.
Write a separate output; report row counts, rules, invalid rows and unverified assumptions.
Warn about spreadsheet formula cells before an export is opened elsewhere.
