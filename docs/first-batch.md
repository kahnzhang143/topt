# First-batch lightweight features

## Doctor

```powershell
.\True_Opencode_Powershell_Terminal.ps1 -Doctor
.\True_Opencode_Powershell_Terminal.ps1 -Doctor -Json
.\True_Opencode_Powershell_Terminal.ps1 -DoctorOnline -Json
```

Offline checks work before normal model/session startup. They do not initialize plugins/MCP, discover models, grant project trust, create/migrate data directories or probe write permissions. A 2 MiB diagnostic limit applies per config file. Warning-only checks exit 0, fatal checks 1; task/Web flags cannot be combined. Offline local readiness does not imply connectivity.

`-DoctorOnline` or `/doctor online` is explicit consent for a small API request which may be charged. It sends no project/history/skill/memory data, caps visible output at 32 tokens and uses 15-second per-request timeouts. Provider retries/credential helpers may take longer. Custom request-body overrides are omitted; a gateway requiring extra fields can fail this minimal probe. TLS and policy are not relaxed. Raw config/key/error/response values are not exported. This is not universal DLP. Web refuses an online probe during a running turn.

## Context

`/context` in CLI/Web shows metadata. Before the first request it inventories instruction candidates, skill roots and memory policy without loading their bodies. Afterwards it shows the last constructed model-request snapshot, including source identifiers, model/agent and message/tool/image/token estimates. Source character counts are partial and need not sum to the complete prompt. File mentions appear in message statistics, not per-file ranges.

No file/message/memory bodies, image base64 or credential fields are dumped. This is not a wire audit, future-request guarantee, DLP or sandbox. Snapshots are bound to project hash + session ID. They are kept in memory/private Web state and persist via existing session saves, without an extra model call or new public SSE event.

## Bundled skills

Six text skills ship under `src/Skills`: `topt-explain-project`, `topt-powershell-review`, `topt-config-check`, `topt-log-triage`, `topt-csv-check`, `topt-change-summary`. They add small name/description catalog text, not a runtime or model call. Full text uses the existing skill tool. Skill instructions are guidance, not permission controls. Loaded bundled names are reserved against silent project/global shadowing.

```json
{ "skills": { "builtinEnabled": false } }
```

Restart the CLI after config-file changes; Web loads its fresh config per turn. Existing path/sensitive checks remain in force.

## Regression

The normal `tests/run-tests.ps1` includes `first-batch-tests.ps1` (eleven cases). Original directory-discovery fixtures explicitly disable builtins; separate cases cover six shipped skills and shadow prevention. No extra test module is needed. Run under both Windows PowerShell5.1 and PowerShell7.
