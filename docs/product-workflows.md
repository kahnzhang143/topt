# Lightweight product workflows (PS 5.1 / PS 7)

## Commands

| Command | Supported MVP |
|---|---|
| `/why read path` | permission rules + agent allowlist + external-path gate, no file body or operation |
| `/propose plan.json` | read `{title,edits:[{path,content}]}`; 1-20 complete replacements, 2 MiB/file, 4 MiB content, 8 MiB serialized artifact |
| `/proposals`, `/apply p-id` | local review; apply is operator-only, current policy/ReadOnly and baseHash checks, atomic per-file writes with guarded rollback |
| `/verify [path]` | native PS/JSON/XML checks, 200 files and bounded directory walk; no DTD/network; skipped != pass |
| `/verify recipe:name --run` | explicit trusted-project commands, max 10, 30s per configured command; existing bash permission/limitations, no auto install |
| `/deliver` | recorded files (session scope) + checks + MD/JSON downloads; separates freshness (unchanged/stale/unknown) from coverage (verifiedFiles, uncovered changes); no extra model request |
| `/checkpoint [name]`, `/checkpoint restore c-id` | latest tagged completed user turn, copied snapshots; later edits are conflicts; no shell/DB rollback |
| `/budget [requests tools reportedTokens]`, `/budget reset` | disabled by default, shared logical chat/tool counts; attach to child runspaces; no precise billing/native/provider-internal retry promise |
| `/preset export company.json` | no secret/executable fields, keeps the wire modelID; rejects credential/query URLs; workspace write policy |
| `/preset import company.json [--apply]` | preview first, explicit apply writes user config; no project trust/permission/plugin/MCP import |
| `/compat script.ps1` | syntax + PS7 constructs/parameters + BOM risk; static subset, not target runtime certification |
| `/index [folder]`, `/finddoc query` | explicit local lexical index, 200 files/10MiB raw/8MiB serialized, up to 3000 lines/file; 40-line chunks; partial coverage reported; changed/disallowed files omitted; no embedding/database/watcher |
| `/knowledge` | native read/list/glob/grep/finddoc agent, source citations encouraged, no model shell/write/network tools; not OS sandbox |

New `propose`, native `verify` and `finddoc` tools let the model prepare changes and use indexed evidence. `apply` is never a model tool. Arbitrary PowerShell dry-run, full target-language diagnostics, vector search, Office/PDF rendering and tamper-proof audit are not claimed. Trusted plugins still execute as the current Windows user.

Artifacts live under project data/product, not automatic uploads. The frame has file/role bounds; full replacement preserves original encoding/BOM/newline. Reject linked/sensitive/outside paths. Partial/failed restore is reported and does not overwrite later edits. If an apply receipt fails after writes, inspect the real files before retrying.

## A proposal
```json
{
  "title": "Update configuration",
  "edits": [{"path":"settings.json","content":"{\"enabled\":true}\n"}]
}
```

## Optional trusted recipe
```json
{"validation":{"recipes":{"check":[{"name":"Existing tests","command":".\\tests\\run-tests.ps1"}]}}}
```
Project recipes are removed from untrusted project configuration. A user must trust the project and explicitly use `--run`; default `/verify` never runs project code. The commands may depend on project tooling; topt never installs it.

## Release tools
`tools/New-ToptRelease.ps1 -Output release.zip -Version version` creates a versioned runtime zip, per-file manifest and SHA256 sidecar; optional CurrentUser certificate signing.
`tools/Install-ToptPackage.ps1 -Package <local-or-HTTPS> -Sha256 <trusted-hash> [-Preset file]` validates paths, size, manifest and optional signer, bounds the download (an HTTPS transfer is streamed through a fixed buffer and aborted the moment it exceeds the compressed limit, with timeouts and entry-count/expanded-size/manifest caps; the caps are tunable via -MaxDownloadSeconds/-MaxCompressedMiB/-MaxExpandedMiB/-MaxEntries/-MaxManifestMiB), validates an optional preset before publishing, calls the original installer with KeepBackup, and returns a receipt (installPath/backupPath/runtimeInstalled/presetApplied) so a post-publish failure is reported as a partial success rather than as "nothing was installed". Hash must come from a trusted channel; same-channel hash alone does not authenticate publisher. No TLS/policy bypass or silent update.
`tools/Restore-ToptPackage.ps1 -InstallDir path` switches to a marked sibling previous release and preserves the current copy. Stop CLI/Web before upgrade/restore. User config/session/memory remain outside the install folder.

## Regression
The normal PS runner includes product-tests.ps1. Actual Windows 5.1/7 and I/O/ACL/concurrency tests must be run; structural scans are not engine tests. No new module, agent runtime, extra API key or background service is required.
