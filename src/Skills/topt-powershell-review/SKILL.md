---
name: topt-powershell-review
description: Review PowerShell scripts and target-version compatibility.
version: 1.0.0
---

# Review a PowerShell script
Confirm the target: Windows PowerShell 5.1 or the installed PowerShell 7 version.
Inspect first. Use the existing lint tool; parser success is not a runtime or security guarantee.
Check version-specific syntax/parameters, encoding/BOM, quoting, pipeline output, error handling,
permissions, cancellation and file writes. Do not execute an unknown script to analyze it.
Report concrete issues with file/line evidence, severity, a focused fix and a regression test.
Missing modules/interpreters are unverified, not a pass. Do not install them automatically.
