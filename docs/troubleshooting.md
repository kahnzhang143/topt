# 已知限制与故障排查

已知限制与常见问题处理。

## 已知限制

- 不做全屏 TUI（alt-screen），使用滚动式 REPL，保证复制/粘贴、IME 和 PS 5.1 兼容
- 不支持 LSP 诊断、worktree、JS 插件、Code Mode、浏览器集成
- MCP 支持 stdio 与 Streamable HTTP；不支持老式 HTTP+SSE（`GET /sse` 端点）
- `bash` 工具运行在干净 runspace，不继承你当前会话的函数/别名；交互式程序（如 `git rebase -i`、`vim`）不支持
- 工具输出超限会截断，完整内容写入 `%USERPROFILE%\.topt\outputs\`（保留 7 天或最多 200 个文件）
- 只读工具（read / grep / glob / list / lint）可并行执行，其余工具仍串行；有插件或 `-Json` 时全部串行
- 不做自动 git commit；`/commit` 默认要你确认，`-Yes` 时自动确认并提交
- 插件、MCP server 都是受信任代码，默认只自动加载全局插件
- CLI `/theme` 只切换当前会话，不写入配置；要长期生效请改 `ui.theme` 或在 Web 端「设置 → 通用」切换

## 故障排查

| 现象 | 处理 |
|---|---|
| `No provider is configured` | 设置环境变量或 `/connect`，再 `/model` |
| 401 / 403 | 检查 key、模型权限、baseURL |
| Databricks 认证失败 | `databricks auth login --host ... --profile ...`，或设置 `DATABRICKS_TOKEN` |
| Databricks 没有模型 | workspace 中没有 ready 的 chat endpoint，或 token 无权读取 serving endpoints |
| 中文输出乱码 | 使用 Windows Terminal；脚本本身保持 ASCII，控制台设为 UTF-8 |
| PSReadLine 补全/斜杠提示不生效 | 确认使用控制台宿主，且没有设置 `$env:OPENCODE_PS_NO_PSREADLINE=1`；该变量会禁用 PSReadLine |
| MCP 启动失败 | 检查 command 是否在 PATH、`/mcp restart <name>`、`-DebugLog` 查看日志 |
| 想看日志 | `.\True_Opencode_Powershell_Terminal.ps1 -DebugLog`，日志在 `%USERPROFILE%\.topt\logs\` |

---

[← 返回 README](../README.md)
