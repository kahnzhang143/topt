# OpenCode-PS 设计规格

日期：2026-11-30
状态：已批准
目标：基于 opencode 的能力模型，用纯 Windows PowerShell 5.1 重构一个可直接用 `powershell.exe -File True_Opencode_Powershell_Terminal.ps1` 启动的编码 agent。不调用 opencode 可执行文件，不以 exe 作为底层运行时。

## 1. 产品形态

- 入口：项目根 `True_Opencode_Powershell_Terminal.ps1`，`.\True_Opencode_Powershell_Terminal.ps1` 或 `powershell -ExecutionPolicy Bypass -File .\True_Opencode_Powershell_Terminal.ps1` 直接进入交互 REPL。
- 非交互：`.\True_Opencode_Powershell_Terminal.ps1 -Run "任务"`，支持 `-Json` 输出事件流。
- 无需安装、无需 npm、无需 node。可选把项目目录加入 PATH 或 PowerShell profile，但不是必需。
- 运行环境：Windows PowerShell 5.1 与 PowerShell 7 均兼容；以 5.1 为验收基线。
- 第三方运行时依赖：零。可选增强项：`rg`（缺失自动降级）、`databricks` CLI（仅 Databricks 授权）、用户配置的 MCP server。

## 2. 目录结构

```
True_Opencode_Powershell_Terminal.ps1
src/
  OpenCodePS.psm1
  Core/Util.ps1        通用工具、JSONC、哈希、路径、参数转换
  Core/Config.ps1      配置发现、合并、provider/model 规范化
  Core/Http.ps1        HttpClient、SSE、超时、重试
  Core/Provider.ps1    openai-compatible / anthropic / databricks 适配
  Core/Databricks.ps1  CLI token、缓存、endpoint 发现
  Core/Session.ps1     会话、快照、恢复
  Core/Permission.ps1  权限规则与确认
  Core/Prompt.ps1      系统提示、AGENTS.md、记忆/skill 注入
  Core/Agent.ps1       agent loop、压缩、取消
  Core/Tools.ps1       工具注册表与内置工具
  Core/Subagent.ps1    task 子代理
  Core/Mcp.ps1         MCP stdio 客户端
  Core/Plugin.ps1      .ps1 插件加载与钩子
  Core/Skill.ps1       SKILL.md 发现与加载
  Core/Memory.ps1      记忆存储与检索
  UI/Theme.ps1         ANSI 主题与能力检测
  UI/Render.ps1        流式 Markdown、代码块、diff、状态行
  UI/Input.ps1         PSReadLine 集成、多行、@文件、历史
  UI/Connect.ps1       交互式 provider 向导
  UI/Commands.ps1      slash 命令
tests/
  run-tests.ps1
  mock-server.ps1
  mock-mcp-server.ps1
  fixtures/
opencode.example.json
README.md
```

## 3. 配置

优先级（低到高）：内置默认 → `%USERPROFILE%\.opencode-ps\config.json(c)` → 项目 `opencode.json(c)` → 项目 `.opencode/opencode.json(c)` → `-Config` → 环境变量 → CLI 参数。

自有字段：

```jsonc
{
  "model": "deepseek/deepseek-chat",
  "smallModel": "deepseek/deepseek-chat",
  "providers": {
    "deepseek": {
      "type": "openai",
      "baseURL": "https://api.deepseek.com/v1",
      "apiKey": "{env:DEEPSEEK_API_KEY}",
      "models": {
        "deepseek-chat": { "name": "DeepSeek Chat", "context": 128000, "output": 8192, "tools": true }
      }
    },
    "databricks": {
      "type": "databricks",
      "host": "https://example.cloud.databricks.com",
      "profile": "DEFAULT",
      "auth": "cli",
      "models": {}
    }
  },
  "agents": {
    "build": {},
    "plan": { "permission": { "edit": "deny", "write": "deny", "bash": "ask" } },
    "explore": { "tools": ["read", "grep", "glob", "list", "webfetch"] }
  },
  "permissions": {
    "read": "allow", "grep": "allow", "glob": "allow", "list": "allow",
    "edit": "ask", "write": "ask", "bash": "ask", "webfetch": "ask",
    "task": "allow", "skill": "allow", "memory": "allow", "todowrite": "allow"
  },
  "mcp": {},
  "plugins": [],
  "skills": { "paths": [] },
  "memory": { "enabled": true, "autoInject": 5 },
  "instructions": ["AGENTS.md", "CLAUDE.md"],
  "ui": { "theme": "dark", "language": "zh", "showUsage": true, "animations": true },
  "options": { "maxSteps": 40, "temperature": 0.2, "maxToolOutput": 50000 }
}
```

兼容 opencode.json 子集：

- 顶层 `model`、`providers`（V2）或 `provider`（V1）、`agent(s)`、`permission(s)`、`mcp`、`instructions`、`plugins`。
- provider 的 `settings.baseURL`、`env`、`models`、`package` 被识别；`package` 仅用于推断协议（`anthropic` → anthropic，其余 OpenAI-compatible → openai）。
- 未识别字段忽略，`-Debug` 时记录日志。
- JSONC 支持 `//`、`/* */` 注释和尾随逗号。

密钥：支持 `{env:VAR}`、provider `env` 列表、默认 `<PROVIDER>_API_KEY`。不写入日志，配置示例不含真实密钥。

## 4. Provider

统一接口：

```powershell
Invoke-OcChat -Provider -Model -Messages -Tools -OnDelta -Options -CancellationToken
# => @{ text; reasoning; toolCalls; usage; finishReason }
```

- `openai`：POST `{baseURL}/chat/completions`，SSE。支持 `delta.content`、`delta.reasoning_content`、`delta.tool_calls` 累积、`usage`。模型可配置 `tools=false`、`temperature` 省略。
- `anthropic`：POST `{baseURL}/v1/messages`，`x-api-key` + `anthropic-version`。内部消息转为 content blocks；tool_result 合并为连续 user 消息；解析 `content_block_delta` / `input_json_delta`。
- `databricks`：
  - `auth=cli` 时调用 `databricks auth token --profile <p> --output json`，兼容纯 token 与 JSON，缓存并在过期前 5 分钟刷新；`auth=env` 使用 `DATABRICKS_TOKEN`。
  - 默认 baseURL `{host}/serving-endpoints`，请求 `/chat/completions`。
  - `/connect databricks` 引导 `databricks auth login --host ... --profile ...`。
  - 模型发现：`GET {host}/api/2.0/serving-endpoints`，过滤 ready 的 chat endpoint；失败时回退 `databricks serving-endpoints list --output json`。
- 动态模型发现（`/models refresh`）：OpenAI-compatible `GET {baseURL}/models`，Ollama `GET /api/tags`。
- 重试：429/5xx 最多 3 次，尊重 `Retry-After`；认证错误给出明确修复提示。

## 5. Agent 循环

1. 构建系统提示：身份、环境（OS、PowerShell 版本、cwd、git 分支/状态、日期）、工具原则、AGENTS.md/CLAUDE.md（≤20KB）、skills 清单、记忆 top-N 摘要、当前 agent。
2. 发送消息 + 工具 schema，流式渲染文本/推理。
3. 收集 tool calls，顺序执行（5.1 无线程级并行）：权限 → 执行 → 截断输出（50KB/2000 行）→ 回填 tool 消息。
4. 无 tool calls 时结束；最多 40 步。
5. 取消：Ctrl+C 取消当前 HTTP 请求，保留已生成内容，回到输入。
6. 上下文：估算 token；超过 85% 时先裁剪旧工具结果，再调用模型摘要旧对话；失败则硬截断并标注。
7. 子代理 `task`：只读 `explore`，独立上下文，同步返回结论，禁止递归，最多 15 步。

## 6. 工具与权限

内置：`read`、`write`、`edit`、`bash`、`grep`、`glob`、`list`、`todowrite`、`todoread`、`webfetch`、`task`、`skill`、`memory`、`question`。

- `bash` 在独立 runspace 中执行 PowerShell 代码，工作目录为项目根，超时 120s，合并输出，超时 Stop。不启动外部 shell 进程。
- `read` 返回带行号文本，支持 offset/limit，单行截断 2000 字符，目录返回非递归列表。
- `edit` 要求 oldString 唯一匹配（除非 replaceAll），保留原编码/BOM/换行，写前快照。
- `write` 创建父目录，写前快照。
- `grep` 优先 rg（忽略 .gitignore），否则 Select-String；`glob` 支持 `**`。
- 权限：`allow | ask | deny`，支持字符串和 `{pattern, action}` 规则，最后匹配生效。`ask` 提供 `y/n/a/e`；`a` 记入当前会话。`--yes` 全部允许，`--read-only` 禁止写与命令。
- 外部目录默认 ask。插件/MCP 工具默认 ask。

## 7. 扩展

### MCP

- stdio JSON-RPC 2.0；`initialize` → `notifications/initialized` → `tools/list`；`tools/call`。
- 工具名 `mcp__<server>__<tool>`，schema 直接使用 `inputSchema`。
- 进程 stdout/stderr 重定向，UTF-8，带超时读取；退出/异常清理；启动失败只警告，不阻塞。
- 支持 `enabled`、`timeout`、`env`、`cwd`。

### 插件

- PowerShell `.ps1`，返回 hashtable：`name`、`version`、`hooks`、`tools`。
- Hooks：`OnSessionStart`、`OnUserMessage`、`OnToolBefore`、`OnToolAfter`、`OnTurnEnd`、`OnShutdown`。
- 自定义工具：`{name, description, parameters, handler, permission}`。
- 全局 `~/.opencode-ps/plugins/*.ps1` 自动加载；项目 `.opencode/plugins/*.ps1` 仅在配置显式列出时加载（防克隆仓库自动执行）。
- 插件是任意 PowerShell 代码，README 明确安全边界。

### Skill

- 发现 `~/.opencode-ps/skills/*/SKILL.md`、`<project>/.opencode/skills/*/SKILL.md`、`<project>/.claude/skills/*/SKILL.md`、配置路径。
- 解析 YAML frontmatter 的 `name`/`description`/`version`。
- 系统提示只列名称与描述；`skill` 工具按需加载正文（≤50KB）。

### 记忆

- 全局 `~/.opencode-ps/memory/global.json`，项目 `~/.opencode-ps/projects/<hash>/memory.json`。
- 字段：`id/title/content/tags/scope/createdAt/updatedAt/useCount/lastUsedAt`。
- 检索：英文词 + 中文 2-gram，标题/标签加权 + 最近性；启动注入 top-5 摘要（≤1200 token）。
- `memory` 工具：`save/search/get/list/forget`；`/remember` 手动保存。默认不做模型自动提取。

## 8. 会话与撤销

- 路径：`~/.opencode-ps/projects/<sha256(cwd)[0..12]>/sessions/<id>.json`。
- 内容：id、title、cwd、model、agent、messages、todos、usage、timestamps、snapshots。
- `--continue` 恢复最近；`--session <id前缀>`；`/sessions` 列表切换；`/new` 新建。
- 自动保存：每轮结束、每次工具执行后。
- 撤销：write/edit 前把原文件复制到 `snapshots/<seq>/`，`/undo` 恢复最近一次；bash 副作用不可撤销并明确提示。

## 9. UI

- 滚动式 REPL，不做 alt-screen。PSReadLine 负责行编辑、历史、粘贴。
- 提示符 `❯ `；Ctrl+Enter 多行；行尾 `\` 续行；`/paste` 多行粘贴。
- Tab 补全：`/` 命令、`@` 文件、`/model` 模型名。
- 流式 Markdown：标题、列表、引用、行内代码、代码块（边框 + 简单语法高亮）、链接；彩色 diff。
- 工具调用行内展示：`● Read path`、`● Bash command`、结果摘要。
- 等待阶段显示 `· thinking...`，首 token 后清除；每轮状态行显示模型、上下文占用、耗时、token、session。
- 错误红色 `✗`，警告黄色 `!`。
- 主题 dark/light，支持 `NO_COLOR` 降级。
- 中文输入依赖控制台 UTF-8 与 PSReadLine，避免自绘全屏。

## 10. 非功能

- 5.1 兼容：不使用 `??`/`?.`/三元/`-AsHashtable`/`ForEach-Object -Parallel`；脚本 UTF-8 BOM；TLS 1.2。
- 性能：流式按行渲染；大输出截断；会话 JSON 增量保存；不轮询。
- 安全：不记录密钥；插件/MCP 明确信任边界；破坏性命令可 deny；外部路径确认。
- 可观测：`-Debug` 写 `~/.opencode-ps/logs/`；错误包含修复建议。

## 11. 验收

- `tests/run-tests.ps1` 全部通过（JSONC、配置、SSE、工具、权限、记忆、skill、session/undo、MCP mock）。
- `tests/mock-server.ps1` 驱动完整 agent 循环：流式文本、tool_calls、工具结果回填、最终回答、取消。
- `.\True_Opencode_Powershell_Terminal.ps1 -Run "..."` 与交互模式在 5.1 下可启动、可退出、无未处理异常。
- `-Help`、`-Version`、`/help`、`/status` 输出正确。
- README 覆盖启动、provider 配置、Databricks 授权、工具、权限、扩展、限制。

## 12. 明确不做（v2）

- 全屏 TUI、图片输入、LSP 诊断、websearch、worktree、JS 插件、Code Mode、桌面/浏览器集成。
