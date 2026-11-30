# OpenCode-PS 实现计划

> **面向 AI 代理的工作者：** 必需子技能：使用 superpowers:executing-plans 逐任务实现此计划。步骤使用复选框（`- [x]`）语法来跟踪进度。

**目标：** 用纯 Windows PowerShell 5.1 实现一个可直接 `powershell -File True_Opencode_Powershell_Terminal.ps1` 启动的编码 agent，覆盖多 provider、工具、会话、权限、子代理、MCP、插件、Skill、记忆与 Databricks CLI 授权。

**架构：** 单进程 PowerShell 模块：配置层 → provider 流式适配层 → agent 工具循环 → 内置/插件/MCP 工具 → 滚动式 PSReadLine REPL。零第三方运行时依赖，可选 rg/databricks/MCP server。

**技术栈：** Windows PowerShell 5.1、.NET Framework 4.x（HttpClient/HttpListener）、PSReadLine 2.0、ANSI、JSON/JSONC。

**规格：** `docs/superpowers/specs/2026-11-30-opencode-ps-design.md`

---

## 文件结构

| 文件 | 职责 |
|---|---|
| `True_Opencode_Powershell_Terminal.ps1` | 参数解析、模块导入、启动入口 |
| `src/OpenCodePS.psm1` | dot-source 所有模块、导出函数 |
| `src/Core/Util.ps1` | JSONC、hashtable、路径、编码、diff、token 估算、日志 |
| `src/Core/Config.ps1` | 默认配置、文件发现与合并、opencode.json 映射、provider/model 规范化、密钥解析 |
| `src/Core/Http.ps1` | HttpClient、SSE 读取、超时、重试、错误分类 |
| `src/Core/Provider.ps1` | OpenAI-compatible / Anthropic / Databricks 请求与流解析 |
| `src/Core/Databricks.ps1` | CLI token、缓存、endpoint 发现、OAuth 登录 |
| `src/Core/Session.ps1` | 会话 JSON、快照、恢复、撤销 |
| `src/Core/Permission.ps1` | 规则匹配、确认 UI、会话级 always |
| `src/Core/Prompt.ps1` | 系统提示、AGENTS.md、skill/记忆注入 |
| `src/Core/Tools.ps1` | 工具注册表与全部内置工具 |
| `src/Core/Subagent.ps1` | task 子代理循环 |
| `src/Core/Mcp.ps1` | stdio JSON-RPC 客户端与工具注册 |
| `src/Core/Plugin.ps1` | .ps1 插件加载、钩子、自定义工具 |
| `src/Core/Skill.ps1` | SKILL.md 发现与加载 |
| `src/Core/Memory.ps1` | 记忆存储、检索、注入 |
| `src/Core/Agent.ps1` | 主循环、上下文压缩、取消、非交互运行 |
| `src/UI/Theme.ps1` | ANSI 能力、颜色、状态行 |
| `src/UI/Render.ps1` | 流式 Markdown、代码块、diff、banner |
| `src/UI/Input.ps1` | PSReadLine、多行、@文件、Tab 补全、历史 |
| `src/UI/Connect.ps1` | 交互式 provider 向导、密钥存储、模型选择 |
| `src/UI/Commands.ps1` | slash 命令 |
| `tests/run-tests.ps1` | 单元与集成测试 |
| `tests/mock-server.ps1` | OpenAI/Anthropic SSE mock |
| `tests/mock-mcp-server.ps1` | MCP stdio mock |
| `opencode.example.json` | 配置示例 |
| `README.md` | 使用文档 |

## 任务

### 阶段 1：骨架与配置

- [x] 1. 创建 `True_Opencode_Powershell_Terminal.ps1`、`src/OpenCodePS.psm1`、`.gitignore`、版本/帮助输出。验证：`powershell -File .\True_Opencode_Powershell_Terminal.ps1 -Version`、`-Help`。
- [x] 2. 实现 `Util.ps1`：JSONC 去注释/尾逗号、PSCustomObject→hashtable、路径、项目哈希、编码检测（UTF8/UTF16/GBK）、token 估算、文本截断、简单行 diff、日志。
- [x] 3. 实现 `Config.ps1`：默认配置、三级配置发现、深度合并、opencode.json 子集映射、内置 provider 表、provider/model 规范化、`{env:}` 密钥解析、可用模型过滤。
- [x] 4. 编写 `tests/run-tests.ps1` 基础断言，覆盖 JSONC、合并、provider 解析、密钥、token 估算；运行通过。

### 阶段 2：网络与 Provider

- [x] 5. 实现 `Http.ps1`：共享 HttpClient、TLS1.2、SSE 行读取带 chunk 超时、header 超时、429/5xx 重试、错误体截断。
- [x] 6. 实现 `Provider.ps1` 的 OpenAI-compatible：消息转换、tools schema、流式 content/reasoning/tool_calls/usage、非流式兜底。
- [x] 7. 实现 Anthropic Messages：system/content blocks/tool_result 合并、SSE 事件、tool_use 累积、usage。
- [x] 8. 实现 `Databricks.ps1`：`databricks auth token` 解析与缓存、过期刷新、`/api/2.0/serving-endpoints` 发现、OpenAI-compatible 调用。
- [x] 9. 编写 `tests/mock-server.ps1`（HttpListener）与 provider 测试：流式文本、工具调用、Anthropic 事件、重试。

### 阶段 3：核心 Agent 与工具

- [x] 10. 实现 `Session.ps1`：创建/保存/加载/继续/列表、标题、快照与 `/undo`。
- [x] 11. 实现 `Permission.ps1`：允许/询问/拒绝规则、最长模式优先、会话 always、`-Yes`/`-ReadOnly`、diff/命令确认。
- [x] 12. 实现 `Tools.ps1` 注册表与 `read`、`write`、`edit`、`list`、`glob`、`grep`。
- [x] 13. 实现 `bash`（独立 runspace、工作目录、超时、输出截断）、`webfetch`、`todowrite/todoread`、`question`。
- [x] 14. 实现 `Prompt.ps1` 与 `Agent.ps1` 主循环：系统提示、流式回调、工具回填、max steps、错误回填。
- [x] 15. 实现上下文压缩：85% 阈值、工具结果裁剪、模型摘要、硬截断兜底。
- [x] 16. 实现 `Theme.ps1`、`Render.ps1`：ANSI、Markdown、代码块高亮、diff、banner、状态行。
- [x] 17. 实现 `Input.ps1`：PSReadLine、历史、Ctrl+Enter/反斜杠多行、`@file` 展开、Tab 补全。
- [x] 18. 实现 `Commands.ps1` 全部 slash 命令与 `!cmd`。
- [x] 19. 实现非交互 `-Run`/`-Json`，用 mock provider 跑通完整工具循环。

### 阶段 4：扩展

- [x] 20. 实现 `Memory.ps1`：JSON 存储、中英文检索、top-N 注入、`memory` 工具、`/remember`。
- [x] 21. 实现 `Skill.ps1`：SKILL.md 发现/frontmatter/正文加载、系统提示清单、`skill` 工具。
- [x] 22. 实现 `Plugin.ps1`：全局插件加载、钩子、自定义工具、错误隔离、安全边界。
- [x] 23. 实现 `Subagent.ps1`：只读 explore、独立上下文、步数限制、结果回填。
- [x] 24. 实现 `Mcp.ps1`：进程启动、初始化、tools/list、tools/call、超时、清理、工具注册。
- [x] 25. 为 Memory/Skill/Plugin/Subagent/MCP 编写测试与 mock。

### 阶段 5：验证与文档

- [x] 26. 完整回归：`tests/run-tests.ps1` 全部通过。
- [x] 27. 交互冒烟：mock provider 下启动、发消息、工具确认、`/status`、`/exit`。
- [x] 28. 编写 `README.md` 与 `opencode.example.json`：启动、provider、Databricks、工具、权限、扩展、限制。
- [x] 29. 最终 diff review、清理临时文件、按阶段 commit。

## 验收命令

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\True_Opencode_Powershell_Terminal.ps1 -Help
powershell -NoProfile -ExecutionPolicy Bypass -File .\True_Opencode_Powershell_Terminal.ps1 -Version
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
```

## 约束

- 不使用 PowerShell 7 专属语法。
- 所有 `.ps1` 以 UTF-8 BOM 保存（中文界面）。
- 产品路径不写入临时测试文件。
- 不提交真实 API key。
