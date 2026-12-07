# topt

用**纯 Windows PowerShell** 重构的编码 agent，参考 [opencode](https://github.com/anomalyco/opencode) 的能力模型与配置习惯，但**不调用 opencode.exe，也不依赖 node/npm**。

> 非官方项目，与 opencode 团队无隶属关系。

## 特性

| 能力 | 说明 |
|---|---|
| 直接运行 | `powershell -File .\True_Opencode_Powershell_Terminal.ps1`，无需安装、无需包装 exe |
| 一键安装 | `.\install.ps1 -AddToPath` 装到 `%LOCALAPPDATA%\topt` 并生成 `topt` 启动器 |
| Web 界面 | `topt -Web` 启动本地网页端：流式输出、Markdown、工具卡片（含 diff）、斜杠命令、@文件、图片粘贴、会话管理、工作区与 MCP 重启、中英切换 |
| 零运行时依赖 | 只用 PowerShell 5.1 自带能力（HttpClient、PSReadLine、正则、JSON） |
| 多 Provider | OpenAI-compatible、Anthropic Messages、Databricks |
| 自定义服务商 | 任意 `providers.<id>` + `baseURL` + `apiKey` + `models` |
| Databricks | 复用 `databricks auth login` 的 OAuth 会话，自动取 token / 刷新 / 发现 endpoints |
| 成本优化 | Anthropic prompt caching 三处断点；OpenAI/DeepSeek 自动前缀缓存命中统计 |
| 工具 | 读、写、改、搜索、glob、PowerShell 命令、webfetch、**websearch**、**lint**、todo、子代理、skill、记忆、图片输入 |
| 代码质量 | `lint` 工具优先 PSScriptAnalyzer，缺失时用 PS 语法解析；改完 `.ps1` 自动提示语法错误 |
| 权限 | `allow / ask / deny` 通配符规则，编辑前 diff，命令确认，`-ReadOnly` |
| 工作区 | `/workspace` 新建、切换、列出工作区；会话/记忆/快照按工作区隔离 |
| 会话 | 自动保存、`-Continue`、`/sessions`、`/undo` 文件快照、`/undo all`、`/compact` 结构化压缩 |
| 工作流 | `/diff` 改动汇总、`/review` 评审子代理、`/commit` 生成 message 并提交 |
| 扩展 | MCP stdio + Streamable HTTP、PowerShell 插件、SKILL.md、项目/全局记忆 |
| 界面语言 | `/language en\|zh` 切换中英文，系统提示词保持英文 |
| 体验 | 流式 Markdown、代码高亮、彩色 diff、PSReadLine 历史与补全、`@file`、`!cmd`、只读工具并行 |

界面文案为英文，是为了让所有 `.ps1` 保持纯 ASCII，避免 Windows PowerShell 5.1 的 GBK 乱码；README 与文档为中文。

## 环境要求

- Windows 10/11
- Windows PowerShell 5.1（内置）或 PowerShell 7
- 可选：`rg`（更快搜索，缺失自动降级 `Select-String`）
- 可选：`databricks` CLI（仅 Databricks OAuth 需要）
- 可选：Node/Python 等（仅当你自己配置的 MCP server 需要）

## 快速开始

```powershell
cd C:\path\to\True_Opencode_Powershell_Terminal

# 方式一：直接运行
.\True_Opencode_Powershell_Terminal.ps1

# 方式二：执行策略受限时
powershell -NoProfile -ExecutionPolicy Bypass -File .\True_Opencode_Powershell_Terminal.ps1

# 方式三：安装到 %LOCALAPPDATA%\topt，生成 topt 启动器并（可选）加入 PATH
.\install.ps1 -AddToPath
topt

# 方式四：网页端（同样复用 CLI 的内核）
topt -Web                 # http://127.0.0.1:7788/
topt -Web -WebPort 8080   # 换端口
```

`install.ps1` 只复制运行文件；配置、会话、记忆仍在 `%USERPROFILE%\.topt`，卸载用 `.\install.ps1 -Uninstall`。

## Web 界面

`topt -Web` 会在本地启动一个 HttpListener 服务（只绑定 `127.0.0.1`），浏览器打开即可使用同一套内核：配置、会话、工具、权限规则全部共享，CLI 和 Web 可以交替使用。

| 能力 | 说明 |
|---|---|
| 流式输出 | SSE 实时推送模型文本与思考过程，支持按步骤堆叠多条回答；文本按**已确定的 Markdown 边界增量渲染**，长回答不会每次 token 都整体重排 |
| Markdown | 标题、有序/无序/嵌套列表、任务列表、表格、引用、行内代码、代码块（带自研语法高亮与复制按钮） |
| 工具调用 | 每个工具一张可折叠卡片，**默认收起**，点开看细节；用调用 id 精确配对，`edit` / `write` / `patch` 显示彩色 diff，其余显示输出，均可复制；执行失败会自动展开 |
| 活动指示 | 顶栏显示当前阶段（等待响应 / 生成中 / 正在调用某工具）与**已用秒数**，运行中的工具卡片同步计时，长时间等待不会看起来像卡死 |
| 提问 | 模型调用 `question` 时弹出选择卡片，点选项或自行输入后回车提交；页面刷新会自动恢复未答的卡片 |
| 权限 | 默认自动批准（等同 `-Yes`）；打开「高级 → Web 端弹卡片确认」后，每个需要授权的动作弹卡片：允许一次 / 本会话始终允许 / 拒绝，`bash` 还可顺手改命令；页面刷新同样会恢复未答的卡片 |
| 用量 | 每个回合显示模型、上下文占用、tokens、缓存命中与耗时，顶栏显示上下文占用 |
| 会话 | 侧栏搜索、重命名、删除；切换会话会重放历史（含工具调用） |
| 命令 | 输入 `/` 弹出命令面板：`/diff` `/undo` `/compact` `/todo` `/status` `/export` `/init` `/theme` `/language` `/models` `/workspace` `/mcp restart` 等；只能命令行跑的（`/review` `/commit`）会明确提示 |
| 文件 | 输入 `@` 弹出文件补全，支持拖拽或粘贴图片（PNG/JPEG/GIF/WebP，≤5MB） |
| 服务端动作 | 切换工作区、重启 MCP 这类必须在内核运行空间执行的操作由 Web 入队执行，结果以 `notice` 事件（成功/失败）显示在对话里，并在 250ms 内生效 |
| 消息操作 | 复制、编辑并重发、重新生成（基于服务端 rewind，不重复上下文） |
| 界面 | 深色 / 浅色主题、中英文切换（与 CLI 设置同步）、响应式侧栏、键盘快捷键、无障碍焦点管理 |
| 状态 | 模型、工作区、工具数、权限模式、连接状态 |

本地接口（只在本机监听，无鉴权，请勿暴露到公网）：

```text
GET  /api/state              配置、会话、模型、用量、工具数
GET  /api/stream             SSE 事件流（连接即推送 ready 快照与状态变更）
POST /api/chat               发送消息 {"text": "...", "images": [{"mediaType","data","name"}]}
POST /api/cancel             取消当前回合
POST /api/question           回答待决提问 {"id", "answers": [{"selected": [0], "text": ""}]}，或 {"id", "cancelled": true}
POST /api/permission         回答待决授权 {"id", "decision": "allow|always|deny", "command"}
GET  /api/commands           斜杠命令与工具名列表
POST /api/command            执行命令 {"name": "/diff", "args": ""}
GET  /api/files?query=       项目文件补全
GET  /api/sessions?query=    会话搜索
GET  /api/session/current    当前会话的完整回合（含工具调用）
POST /api/session/new        新建会话
POST /api/session/open       打开会话 {"id": "..."}
POST /api/session/rename     重命名 {"id", "title"}
POST /api/session/delete     删除 {"id"}
POST /api/session/rewind     回退到第 N 个用户回合 {"keepUserTurns": N}
POST /api/model|/agent|/language|/theme   切换模型 / Agent / 语言 / 主题
GET  /api/memory|/skills|/mcp   记忆 / Skill / MCP
POST /api/mcp/restart        重启 MCP 服务 {"name": "..."}（未知名字返回 400）
GET  /api/workspace          工作区列表与当前项
POST /api/workspace/switch   切换工作区 {"path", "create"}
GET  /api/options|/settings  可调项 / 设置面板数据（密钥只回 secretSet，不回显）
```

Web 端的权限行为与 `-Yes` 相同（自动批准），需要严格限制时用 `topt -Web -ReadOnly` 启动。

启动 `-Web` 的终端只打印**人读的状态行**（不再输出原始 JSON 事件），方便随时确认 agent 是否在正常工作；富内容（流式文本、思考、工具卡片、diff）都在浏览器里：

```text
[09:57:11] >> Run the PowerShell command: Write-Output hello-topt
[09:57:13] .. thinking
[09:57:14] == jiyuan/deepseek-flash  tok 3107/56  ctx 0%  1.8s
[09:57:14] +- bash running  Write-Output hello-topt
[09:57:14] +- bash ok (396 ms)
[09:57:15] == turn finished
```

`-Json`（非交互 JSONL 事件流）不受影响。

首次使用需要配置一个 provider。两种方式：

1. 在 PowerShell 里设置环境变量，然后启动：

```powershell
$env:DEEPSEEK_API_KEY = "sk-..."
.\True_Opencode_Powershell_Terminal.ps1
```

2. 复制示例配置并按需修改：

```powershell
Copy-Item .\opencode.example.json .\opencode.json
notepad .\opencode.json
```

启动后：

```text
/connect deepseek      # 配置 key（交互式向导）
/models                # 列出可用模型
/model deepseek/deepseek-chat
/status
```

非交互运行：

```powershell
.\True_Opencode_Powershell_Terminal.ps1 -Run "找出所有未使用的函数并给出清理建议" -Yes
.\True_Opencode_Powershell_Terminal.ps1 -Run "解释这个项目的入口" -Json
```

## 工作区切换

工作区就是项目根目录。会话、快照、记忆、日志按工作区隔离（`%USERPROFILE%\.topt\projects\<hash>\`）。

```powershell
# 启动时指定（目录必须已存在）
topt -Project C:\path\to\新项目
```

运行中：

| 命令 | 作用 |
|---|---|
| `/workspace` | 显示当前工作区、模型、会话与数据目录 |
| `/workspace list` | 列出保存过的工作区，`*` 为当前，`[missing]` 表示目录已不在 |
| `/workspace new ..\新项目` | 新建目录并切过去（相对路径基于当前工作区） |
| `/workspace switch 2` 或 `/workspace 2` | 按列表编号切换 |
| `/workspace switch C:\path\to\dir` | 按路径切换 |

切换时会先保存旧会话、停掉旧工作区的 MCP 连接，然后重新加载配置、会话、工具表、插件、技能与自定义命令；新工作区没有历史会话时会自动新建一个。索引存在 `%USERPROFILE%\.topt\workspaces.json`，最多保留 30 条。

## Provider 配置

配置优先级从低到高：

1. 内置默认值与 provider 模板
2. `%USERPROFILE%\.topt\config.json(c)`
3. 项目根 `opencode.json(c)`
4. 项目 `.opencode\opencode.json(c)`
5. `-Config <path>`
6. 环境变量（`OPENCODE_PS_MODEL`）
7. CLI 参数（`-Model`、`-Agent`）

第 3、4 层是项目级配置：其中的 `plugins`、`mcp`、`permission(s)` 与 `providers.*` 的密钥/地址字段默认被忽略，直到用 `topt -TrustProject` 信任过该工作区（见「安全」）。

最小自定义服务商示例：

```json
{
  "model": "my-gateway/qwen3-coder",
  "providers": {
    "my-gateway": {
      "type": "openai",
      "baseURL": "https://gateway.example.com/v1",
      "apiKey": "{env:MY_GATEWAY_KEY}",
      "models": {
        "qwen3-coder": {
          "name": "Qwen3 Coder",
          "context": 128000,
          "output": 8192,
          "tools": true
        }
      }
    }
  }
}
```

模型引用格式为 `provider/model`。`type` 可选：

- `openai`：OpenAI Chat Completions 兼容协议（DeepSeek、Kimi、GLM、OpenRouter、Ollama、vLLM、LM Studio、内部网关等）
- `anthropic`：Anthropic Messages 协议
- `databricks`：复用 Databricks CLI token，走 `/serving-endpoints/chat/completions`

内置 provider 模板：

| id | 默认 baseURL | 凭据环境变量 |
|---|---|---|
| `openai` | `https://api.openai.com/v1` | `OPENAI_API_KEY` |
| `anthropic` | `https://api.anthropic.com` | `ANTHROPIC_API_KEY` |
| `deepseek` | `https://api.deepseek.com/v1` | `DEEPSEEK_API_KEY` |
| `openrouter` | `https://openrouter.ai/api/v1` | `OPENROUTER_API_KEY` |
| `ollama` | `http://127.0.0.1:11434/v1` | 无需 key |
| `lmstudio` | `http://127.0.0.1:1234/v1` | 无需 key |
| `vllm` | `http://127.0.0.1:8000/v1` | 无需 key |
| `databricks` | `{host}/serving-endpoints` | CLI OAuth 或 `DATABRICKS_TOKEN` |

密钥支持 `{env:VAR}` 模板、provider 的 `env` 数组，以及默认 `<PROVIDER>_API_KEY`。密钥不会写入调试日志。

## 交互式 Provider 向导

直接运行 `/connect`（不带参数）会打开编号式向导：

```text
Providers
  [1] anthropic     needs key  https://api.anthropic.com
  [2] databricks    OAuth      https://your-workspace.cloud.databricks.com
  [3] deepseek      ready      https://api.deepseek.com/v1
  ...
  [n] New custom provider
Select provider number/id:
```

流程：

1. 选择内置 provider，或输入 `n` 新建自定义 provider。
2. 内置 provider：可以修改 baseURL（代理/网关），输入 API key；如果环境变量里已经有 key，留空即沿用。
3. 自定义 provider：输入 id、显示名、协议（OpenAI-compatible / Anthropic）、baseURL、模型 id、上下文窗口、输出上限、是否支持 tool calling。
4. 密钥存储方式：
   - `[1]` 加密写入用户配置（Windows DPAPI，默认）
   - `[2]` 仅当前会话
   - `[3]` 不存储，显示对应的环境变量名
   - `[4]` 明文写入用户配置（仅用于需要跨机器同步的场景）
5. OpenAI-compatible provider 会自动请求 `/models` 发现模型；失败会警告，但保留手工输入的模型。
6. 从编号列表选择默认模型；如果 provider 已保存，模型也会写入用户配置。
7. 可以选择用一条最小请求测试连接（token 消耗极小）。
8. `/connect deepseek` 可以跳过菜单直接配置指定 provider；`/connect databricks` 进入 OAuth 流程。

只切换模型时仍然可以直接用 `/model`；如果首次启动没有任何可用 provider，会询问是否直接进入向导。

## Databricks CLI 授权

推荐使用 Databricks CLI 的浏览器 OAuth：

```powershell
# 安装并登录（一次性）
databricks auth login --host https://your-workspace.cloud.databricks.com --profile DEFAULT

# 验证
databricks auth token --profile DEFAULT --output json
```

然后在项目配置中：

```json
{
  "model": "databricks/databricks-claude-sonnet-4",
  "providers": {
    "databricks": {
      "type": "databricks",
      "host": "https://your-workspace.cloud.databricks.com",
      "profile": "DEFAULT",
      "auth": "cli",
      "models": {}
    }
  }
}
```

或者启动后直接运行：

```text
/connect databricks
```

它会引导你输入 workspace URL 与 profile、调用 `databricks auth login --host ... --profile ...`、验证 token、拉取可用的 serving endpoints，并询问是否保存到用户配置。

运行时行为：

- 优先调用 `databricks auth token --profile <p> --output json`
- 解析 `access_token` / `expires_on`，内存缓存并在过期前 5 分钟刷新
- 通过 `GET /api/2.0/serving-endpoints` 自动发现 ready 的 chat endpoints
- 请求发往 `POST {host}/serving-endpoints/chat/completions`
- 没有 CLI 时可用 `DATABRICKS_HOST` + `DATABRICKS_TOKEN`

## 交互命令

| 命令 | 作用 |
|---|---|
| `/help` | 命令与快捷键 |
| `/model [p/m]` | 无参数时交互选择并保存模型；带参数直接切换 |
| `/models [refresh]` | 列出模型；刷新动态发现 |
| `/connect [provider]` | 交互式向导：选择/新建 provider、baseURL、密钥、模型 |
| `/agent [build\|plan\|explore]` | 切换 agent |
| `/workspace [new\|switch\|list\|current] <path\|number>` | 查看、新建、切换或列出工作区 |
| `/new` | 新会话 |
| `/sessions` | 列出并恢复会话 |
| `/compact` | 手动压缩上下文 |
| `/diff [path]` | 本会话改动文件 + `git status`/`git diff`（超长自动截断） |
| `/review [path]` | 派 review 子代理评审改动或指定文件 |
| `/commit [message]` | 生成/指定 commit message，确认后 `git add -A` 并提交 |
| `/undo [all]` | 恢复最近一次文件修改；`/undo all` 回滚本会话全部快照 |
| `/todo` | 查看 todo |
| `/memory [list\|search\|get\|forget]` | 记忆管理 |
| `/remember <text>` | 保存一条项目记忆 |
| `/skills` / `/skill <name>` | 列出/查看 skill |
| `/plugins` | 查看已加载插件 |
| `/mcp [restart <name>]` | MCP 状态与重启 |
| `/status` | 配置、模型、会话、token、工具数量 |
| `/output [chars] [lines] [readLines]` | 查看/设置工具输出与 read 上限，`0` = 不限制 |
| `/init` | 生成 `AGENTS.md` 模板 |
| `/export` | 导出会话到**工作区**：`session-<id>.md`（用户输入 + 模型回复 + 思考 + 工具调用结果），下一个会话可直接读取 |
| `/paste` | 多行输入，单独一行 `.` 结束 |
| `/theme dark\|light` | 主题 |
| `/language en\|zh` | 切换界面语言（默认英文），写入用户配置 |
| `/clear` / `/exit` | 清屏 / 退出 |

输入技巧：

- `@path/to/file`：把文件内容附加到下一条消息（支持 `@"path with space"`）
- `@image.png`：附加图片（PNG/JPEG/GIF/WebP，最大 5MB，需模型支持视觉）
- `!command`：直接在当前项目执行 PowerShell，不经过模型
- 输入 `/`：在提示符下方列出全部命令
- 输入前缀后按 `Tab`：列出匹配的命令、模型、provider 或 `@文件`
- `Tab`：补全 `/命令`、`@文件`、模型名、provider、agent、skill
- `Ctrl+Enter`：换行；行尾 `\` 也可续行
- `Ctrl+C`：取消当前请求（在支持的宿主中）

## 工具

| 工具 | 说明 |
|---|---|
| `read` | 带行号读取文本/列目录，支持 offset/limit |
| `write` | 创建或整体覆盖文件，保留原编码/换行 |
| `edit` | 精确字符串替换，要求唯一匹配或 `replaceAll` |
| `list` | 非递归列目录 |
| `glob` | `**/*.ps1` 等通配查找 |
| `grep` | 正则/字面搜索，优先 `rg`，输出 `path:line` |
| `bash` | 在独立 runspace 中执行 PowerShell，锁定项目目录，可设超时 |
| `patch` | 一次应用多个精确替换，跨文件；全部校验通过后才写入 |
| `git` | status/diff/log/show/branch/commit；commit 只提交已暂存内容 |
| `webfetch` | 抓取 HTTP(S) 并转可读文本 |
| `websearch` | 联网搜索：默认 DuckDuckGo（无需密钥），可切 Brave / Bing / SearXNG，见「联网搜索」 |
| `lint` | PowerShell 静态检查：优先 PSScriptAnalyzer，缺失时内置语法解析 |
| `todowrite` / `todoread` | 会话 todo |
| `task` | 派发只读 `explore` 或 `review` 子代理 |
| `tasks` | 并行运行最多 4 个只读子代理并汇总结果 |
| `skill` | 按需加载 SKILL.md 正文 |
| `memory` | 保存/搜索/读取/遗忘记忆 |
| `question` | 向用户提问：选项带说明、可多选、允许自由作答；CLI 与 Web 端行为一致 |

工具输出超过上限会截断，截断处会标注**保留了多少字符/行**，并把完整内容保存到 `outputs/`；上限可配置，默认 **50000 字符 / 2000 行**，任一维度设为 `0` 即**不限制该维度**。但不管怎么配，单次工具结果都受 **硬上限 `options.maxToolOutputCeiling`（默认 100000 字符，不可关闭）** 保护——这样一段被误转成文本的二进制、或者失控的脚本输出，不会一次把上下文窗口灌满（触发时会明确标注是硬上限生效）。`read` 工具未显式传 `limit` 时默认读 **2000 行**（`options.maxReadLines`，`0` = 整个文件）。四种改法：

- 配置：`options.maxToolOutput`（字符）、`options.maxToolOutputLines`（行）、`options.maxReadLines`（read 行数）、`options.maxToolOutputCeiling`（硬上限）
- 命令行：`-MaxToolOutput 0 -MaxToolOutputLines 0`（不传则用配置值）
- 交互命令：`/output 0 0 0`（改完写回用户配置，长期生效）；Web 端「设置 → 高级」可改**全部**可调项
- 子会话：`read` 工具可传 `offset` / `limit` 分页

`bash` 默认超时 120 秒，最大 10 分钟。

等待期间 CLI 会显示一行带秒数的转圈提示（`waiting for model` 或工具名），收到第一条输出或工具结束就清除，因此「卡住了」和「正在跑」一眼可辨。输出被重定向（管道、日志）时该提示自动关闭。

### 提问（`question`）

模型需要你做选择时调用该工具，参数结构：

```json
{
  "questions": [
    {
      "header": "范围",
      "question": "这次要做到什么程度？",
      "multiple": false,
      "options": [
        { "label": "最小改动", "description": "只动必要的文件" },
        { "label": "顺带重构", "description": "顺手清理重复代码" }
      ]
    }
  ]
}
```

- `options` 可省略（纯问答）；选项写成纯字符串也兼容，等价于没有说明
- `multiple` 为 `true` 时多选；`allowCustom` 默认 `true`，用户始终可以自己输入答案
- CLI：数字选择，多选用逗号分隔（如 `1,3`），输入非数字即视为自由作答
- Web：卡片里点选，回车提交；答案通过 `POST /api/question` 回传，页面刷新后卡片会恢复
- 等待超过 `options.questionTimeout` 秒（默认 600，`0` = 不超时）或点「停止」后，工具会返回"用户未作答"，模型据此自行假设继续
- 非交互场景（`-run`、stdin 被重定向）不会挂起：直接返回明确提示，要求模型自行决策并说明假设

### 高级选项（设置 → 高级）

Web 端「设置 → 高级」按分组列出所有可调项，改完写入 `%USERPROFILE%\.topt\config.json` 并立即生效（CLI 下同名字段在 `options` / `ui` / `memory` 里）：

| 分组 | 键 | 默认 | 说明 |
|---|---|---|---|
| 运行 | `options.maxSteps` | 40 | 单轮 agent 最大步数 |
| 运行 | `options.maxSubagentSteps` | 15 | 子代理单次最大步数 |
| 运行 | `options.requestTimeout` | 300 | 单次模型请求超时（秒） |
| 运行 | `options.chunkTimeout` | 180 | 流式分片超时（秒） |
| 运行 | `options.questionTimeout` | 600 | 等待用户作答的超时（秒），0 = 不超时 |
| 运行 | `options.compactionThreshold` | 0.85 | 上下文占用超过该比例触发压缩 |
| 运行 | `options.bashTimeout` | 120000 | bash 默认超时（毫秒），也用于 `!command` |
| 输出 | `options.maxToolOutput` | 50000 | 工具输出字符上限，0 = 不限（仍受硬上限约束） |
| 输出 | `options.maxToolOutputLines` | 2000 | 工具输出行数上限，0 = 不限 |
| 输出 | `options.maxToolOutputCeiling` | 100000 | 单次工具结果字符硬上限，不能关闭 |
| 输出 | `options.maxReadLines` | 2000 | `read` 默认行数，0 = 整个文件 |
| 输出 | `options.maxReadLineLength` | 2000 | `read` 每行字符上限，0 = 不限 |
| 输出 | `options.maxAttachChars` | 200000 | `@file` 附件总字符预算，0 = 不限 |
| 输出 | `options.maxDiffChars` | 12000 | `/commit` 生成提交信息时送给模型的 diff 上限，0 = 不限 |
| 输出 | `options.maxSkillBody` | 50000 | Skill 正文字符上限，0 = 不限 |
| 输出 | `options.maxInstructionChars` | 20000 | 单个指令文件（如 AGENTS.md）字符上限，0 = 不限 |
| 输出 | `options.undo` | true | 记录文件快照以支持 `/undo` |
| 输出 | `options.autoLint` | true | 编辑后自动 lint / 语法检查 |
| 界面 | `ui.showUsage` | true | 每轮显示模型 / 上下文 / token / 耗时 |
| 界面 | `ui.showThinking` | true | 实时打印思考过程 |
| 界面 | `ui.banner` | true | 启动横幅 |
| 搜索 | `search.provider` | duckduckgo | websearch 默认后端：duckduckgo / brave / bing / searxng |
| 搜索 | `search.maxResults` | 8 | websearch 默认返回条数（1–20） |
| 搜索 | `search.baseURL` | 空 | SearxNG 地址，仅 `provider=searxng` 时使用 |
| 搜索 | `search.apiKey` | 空 | Brave / Bing 密钥（界面里不回显，留空表示不修改；明文存用户配置，也可用环境变量） |
| 界面 | `ui.expandDetails` | false | 思考过程与工具卡片（bash 等）默认展开；false = 默认折叠 |
| 界面 | `ui.webPermissionPrompt` | false | Web 端改为弹卡片确认权限（关闭 = 等同 `-Yes` 自动批准） |
| 界面 | `ui.webAllowedHosts` | 空 | 允许通过哪些主机名访问 Web 端（逗号分隔；回环地址始终允许，用于机器名 / 局域网访问） |
| 记忆 | `memory.enabled` | true | 启用记忆与自动注入 |
| 记忆 | `memory.autoInject` | 5 | 每次自动注入的记忆条数 |
| 记忆 | `memory.autoExtract` | false | 提示模型主动保存持久事实（提示词级） |

> 记忆的自动提取（`memory.autoExtract`）是提示词级功能：开启后系统提示词会要求模型在学到持久事实时主动调用 memory 工具保存。
> 工具卡片默认折叠（失败的工具会自动展开以显示错误）；把 `ui.expandDetails` 设为 true 可让思考过程与工具框默认展开。

### 联网搜索

`websearch` 工具（默认权限 `ask`）支持四个后端，参数 `query` 必填，`count`（1–20，默认取 `search.maxResults`）和 `backend` 可由模型覆盖：

| 后端 | 说明 | 需要的配置 |
|---|---|---|
| `duckduckgo`（默认） | 抓取 `html.duckduckgo.com` 的 HTML 结果页并解析；**无需密钥** | 无 |
| `brave` | Brave Search API | `search.apiKey` 或环境变量 `BRAVE_API_KEY` |
| `bing` | Bing Web Search API | `search.apiKey` 或环境变量 `BING_API_KEY` |
| `searxng` | 自建 SearxNG 实例（JSON 格式） | `search.baseURL`，例如 `http://127.0.0.1:8080` |

密钥解析顺序：`search.apiKey` → `OPENCODE_PS_SEARCH_API_KEY` → `BRAVE_API_KEY` → `BING_API_KEY`；`search.apiKey` 支持 `{env:VAR}` 占位符展开。以上四项都可在 Web 端「设置 → 高级 → 搜索」里配置（密钥框不回显已存值，留空即不修改）。

```json
{
  "search": {
    "provider": "searxng",
    "baseURL": "http://127.0.0.1:8080",
    "maxResults": 8
  }
}
```

结果以纯文本编号列表返回（标题 / URL / 摘要）；抓取单个网页用 `webfetch` 工具。

图片输入使用 `@image.png`，会以 base64 图片块发送给模型；OpenAI-compatible 需要模型支持 `image_url`，Anthropic 使用原生 image block。

## 权限

默认：

- `read` / `grep` / `glob` / `list` / `lint` / `task` / `skill` / `memory` / `todo` / `question`：允许
- `edit` / `write` / `bash` / `webfetch` / `websearch`：询问
- 项目外路径：询问
- 敏感文件（`security.sensitivePatterns`，默认含 `.env`、`*.pem`、`*_key`、`id_rsa` 等）：额外再询问
- `websearch` / `webfetch` 的输出同样受上面所有限制；`grep` 会**跳过**敏感文件并把跳过数量写在结果里，所以敏感内容不会经由搜索进入上下文

> 敏感文件规则是**附加**限制，不会替换工具本身的动作：因此 `-ReadOnly`（以及 `plan` / `review` 这类只读 agent）对敏感文件的写入依然会被拒绝，而不是因为匹配到敏感模式就放行。

配置示例：

```json
{
  "permissions": {
    "read": "allow",
    "edit": "ask",
    "bash": {
      "*": "ask",
      "git status*": "allow",
      "git diff*": "allow",
      "rm -rf*": "deny"
    },
    "webfetch": "allow",
    "external_directory": "ask"
  }
}
```

规则使用 PowerShell 通配符，**最长匹配优先**（长度按数值比较，所以 `git push *` 一定盖过 `git *`）。确认时：

- `y` 本次允许
- `n` 拒绝
- `a` 本会话始终允许该动作+资源
- `e` 仅 `bash`：编辑命令后再执行

Web 端默认与 `-Yes` 等价（自动批准，因为它只监听 `127.0.0.1`）。打开「设置 → 高级 → 界面 → Web 端弹卡片确认」（`ui.webPermissionPrompt`）后改为在对话里弹卡片：**允许一次 / 本会话始终允许 / 拒绝**，`bash` 还可以顺手改命令；卡片未作答期间模型会一直等（受 `options.questionTimeout` 限制，超时按拒绝处理）。

CLI 开关：

- `-Yes`：自动批准所有 `ask`（`deny` 仍然拒绝）
- `-ReadOnly`：禁止 `edit` / `write` / `bash`，也禁止切换工作区

`plan` agent 默认拒绝编辑；`explore` 子代理只拿到只读工具。

## 会话、撤销与压缩

- 会话保存在 `%USERPROFILE%\.topt\projects\<hash>\sessions\`
- `-Continue` 恢复当前项目最近会话
- `-Session <id前缀>` 恢复指定会话
- `/sessions` 列表选择
- 每次 `write`/`edit`/`patch` 前自动快照原文件；`/undo` 逐步恢复，`/undo all` 一次回滚全部
- 上下文超过模型窗口 85% 时：先裁剪旧工具输出，再按固定五段（Goal / Decisions / Files changed / Commands and errors / Open tasks）摘要旧对话，并附加会话事实块（改动文件、todo、最近请求）；摘要失败则硬截断，但仍保留事实块
- `/compact` 手动触发

`bash` 对文件的副作用无法撤销，请用 git 或自行备份。

## 导出会话

`/export [路径]`（或 Web 端 **设置 → 关于 → 导出会话**）会把当前会话写成一个 Markdown 文件，**默认直接放在工作区根目录**，文件名 `session-<会话ID>.md`（例如 `session-20261206-140438-6247.md`）；`/export .topt/notes.md` 可以指定位置。Web 端会在对话里显示相对路径并弹出「已导出到 …」。

- `-ReadOnly` 下**不会写工作区**（否则就违背只读承诺）：文件改写到用户数据目录 `%USERPROFILE%\.topt\exports\`，并提示这一点。显式指定路径时按用户的要求写（用户自己的选择）
- 文件在工作区里会被 `/commit` 的 `git add -A` 一起提交，命令行和 Web 端都会提示；不想提交就加进 `.gitignore`
- 文件名里的会话 ID 会被清洗（`Get-OcSessionExportId`），手工改过的会话文件也不能借它写出工作区

文件内容是一段完整、按时间顺序的对话，不做事后摘要：

- 每个用户请求（使用你输入的原文，`@file` 展开后的内容不会重复塞进去）
- 模型的每次回复（含被 Ctrl+C 中断的片段）
- 模型的思考过程（`reasoning`，随消息一起存入会话，导出时放在 `### Thinking` 下）
- 每次工具调用及其结果（结果截断到 1200 字符，思考截断到 4000 字符）

正因为是完整对话，它可以**直接交给下一个会话当上下文**：在新会话里说「读取 `session-xxx.md`」或用 `@session-xxx.md` 附加，也可以把它加进 `AGENTS.md`。文件本身的开头也写了这句用法提示。

代码块围栏按内容自适应（内容里有 ```` ``` ```` 就用更长的围栏，见 `New-OcMarkdownFence`），并且用 CommonMark 的配对规则检测未闭合围栏（`Test-OcMarkdownUnbalancedFence`：同字符、闭合围栏不短于开启围栏、后面只有空白）——否则一条被中断的消息会把后面的内容全吞进代码块里。

## 子代理

主 agent 可以调用 `task` 派发只读子代理，或用 `tasks` 并行运行多个子代理：

- `explore`：探索代码、定位文件与调用链
- `review`：审查 bug、安全风险、回归和缺失测试
- 独立上下文，不污染主对话
- 只允许 `read` / `grep` / `glob` / `list`
- 默认最多 15 步
- 结果作为工具结果返回主 agent
- 禁止递归

## MCP

支持 **stdio** 与 **Streamable HTTP** 两种 transport。配置示例：

```json
{
  "mcp": {
    "filesystem": {
      "command": "npx",
      "args": ["-y", "@modelcontextprotocol/server-filesystem", "C:\\work"],
      "timeout": 30000,
      "enabled": true
    },
    "remote": {
      "type": "http",
      "url": "https://mcp.example.com/mcp",
      "headers": { "Authorization": "Bearer {env:MCP_TOKEN}" },
      "timeout": 30000,
      "enabled": true
    }
  }
}
```

- 有 `command` 走 stdio；有 `url`/`serverUrl` 或 `type: "http"` 走 Streamable HTTP
- HTTP 支持 `application/json` 与 `text/event-stream` 两种响应，自动维护 `Mcp-Session-Id`
- `headers` 支持 `{env:VAR}` 模板，密钥不必写进配置文件
- 自动执行 `initialize` → `notifications/initialized` → `tools/list`
- 工具名格式 `mcp__<server>__<tool>`
- MCP 工具默认需要权限确认
- 启动失败只警告，不阻塞主流程
- `/mcp restart <name>` 重启（结果同步返回，失败会直接报错，不会先提示成功）
- Web 端每个回合在**自己的运行空间**里启动一份 MCP server（否则 Web 对话看不到任何 MCP 工具），回合结束即停止；被取消的回合由服务端回收，回收按进程树结束（`cmd /c npx` 这类包装进程的子进程不会变成孤儿）

老式 HTTP+SSE（`GET /sse` 取 endpoint 的旧协议）不支持，请把 `url` 指向服务端的 streamable HTTP 端点（常见为 `/mcp`）。

MCP server 是外部进程或远程服务，请只配置可信来源。

## 插件

插件是普通 PowerShell `.ps1` 文件，返回一个 hashtable：

```powershell
@{
    name = 'my-plugin'
    version = '1.0'
    hooks = @{
        OnSessionStart = { param($session) }
        OnUserMessage  = { param($text) return $text }
        OnToolBefore   = { param($toolName, $arguments) return $true }
        OnToolAfter    = { param($toolName, $arguments, $result) }
        OnTurnEnd      = { param($session) }
        OnShutdown     = { param($session) }
    }
    tools = @(
        @{
            name = 'hello'
            description = 'Say hello'
            parameters = @{
                type = 'object'
                properties = @{ name = @{ type = 'string' } }
                required = @('name')
            }
            handler = { param($a) "Hello, $($a.name)!" }
        }
    )
}
```

工具条目透传的字段：`name`、`description`、`parameters`、`handler`、`permission`、`resource`（scriptblock，从参数计算鉴权资源）、`pathResource`（`true` 表示该工具的资源就是文件路径，参与别名 deny，见「权限」）、`hidden`。只有这些字段被透传，类型不符（例如 `resource` 不是 scriptblock）会被拒绝并记录日志，而不是静默丢弃。

加载位置：

- 全局：`%USERPROFILE%\.topt\plugins\*.ps1`（自动加载）
- 项目：`.opencode\plugins\*.ps1` **只有**在配置 `plugins` 中显式列出时才加载，避免克隆仓库自动执行代码

插件是任意 PowerShell 代码，拥有当前用户权限。只加载你信任的插件。

## Skill

`SKILL.md` 支持 YAML frontmatter：

```markdown
---
name: release
description: Prepare and verify a release
version: 1.0
---

# Release workflow

1. Run tests.
2. Update the changelog.
```

发现位置：

- `%USERPROFILE%\.topt\skills\*\SKILL.md`
- `<project>\.opencode\skills\*\SKILL.md`
- `<project>\.claude\skills\*\SKILL.md`
- 配置 `skills.paths` 中的目录或文件

系统提示只列出名称与描述；模型需要时用 `skill` 工具加载正文，节省上下文。

## 自定义命令

在 `.opencode\commands\` 或 `%USERPROFILE%\.topt\commands\` 放置 Markdown 文件，即可得到 `/name` 命令：

```markdown
---
name: review
description: Review a file
agent: review
---

Please review $ARGUMENTS and report concrete findings.
```

- 文件名或 frontmatter `name` 作为命令名
- `description` 显示在 `/` 列表和 Tab 候选中
- `agent` 可指定 `explore` / `review`
- `model` 可临时指定 `provider/model`
- 正文中的 `$ARGUMENTS`、`{args}`、`{{args}}` 会替换为命令参数；没有占位符时参数追加到末尾
- 内置命令优先，同名自定义命令不会覆盖

## 记忆

- 全局：`%USERPROFILE%\.topt\memory\global.json`
- 项目：`%USERPROFILE%\.topt\projects\<hash>\memory.json`
- 检索：英文词 + 中文 2-gram，标题/标签加权 + 最近使用
- 启动时注入最多 5 条相关记忆摘要
- `/remember <text>` 手动保存
- `memory` 工具支持 `save/search/get/list/forget`

默认不做模型自动提取记忆，避免额外 token 与误写入。

## AGENTS.md

启动时自动读取：

- `<project>\AGENTS.md`
- `<project>\CLAUDE.md`
- `<project>\.opencode\AGENTS.md`
- `%USERPROFILE%\.topt\AGENTS.md`

内容会注入系统提示，适合写项目约定、构建/测试命令、禁止事项。`/init` 可生成模板。

## 目录结构

```text
True_Opencode_Powershell_Terminal.ps1                入口
src/
  OpenCodePS.psm1           模块加载
  Core/                     配置、HTTP、Provider、Agent、工具、扩展
  UI/                       主题、渲染、输入、provider 向导、命令
tests/
  run-tests.ps1             159 项单元/集成测试
  mock-server.ps1           OpenAI/Anthropic/Databricks mock
  mock-mcp-server.ps1       MCP stdio mock
  mock-mcp-http.ps1         MCP Streamable HTTP mock
install.ps1                 一键安装脚本
install-core.ps1            安装目录归属 / 暂存发布规则（被 install.ps1 点源，需与本脚本同目录）
.github/workflows/ci.yml    GitHub Actions（PS 5.1 必过、PS 7 观测）
opencode.example.json       配置示例
docs/superpowers/           设计规格与实现计划
```

运行时数据：

```text
%USERPROFILE%\.topt\
  config.json
  history.txt
  projects\<hash>\
    sessions\*.json
    snapshots\
    memory.json
  memory\global.json
  skills\
  plugins\
  exports\
  logs\
```

## 测试

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
```

覆盖：

- JSONC、配置合并、opencode.json 兼容、provider 规范化
- UTF-8/UTF-16/GBK 读取与保留写回
- SSE 流式、tool_calls 分片、Anthropic 事件、500 重试
- Anthropic prompt caching 断点与缓存 token 统计
- Databricks CLI token 解析、endpoint 发现、env 模式调用
- 工具读写/编辑/glob/grep/bash/todo/lint
- websearch：DuckDuckGo 解析、结果格式化、后端校验与权限映射
- lint：语法检查、编辑后自动提示
- 工作流：`/diff`、`/commit` 辅助函数、`/undo all`
- 权限规则、会话保存/恢复/undo
- 交互式 provider 向导（自定义 provider、密钥存储、模型选择）
- 安全：DPAPI 密钥、敏感文件保护、大输出落盘
- 模型选择器、Provider 连接测试、首启向导
- 多文件 patch、结构化 Git 工具
- 自定义 Markdown 命令、review 子代理
- 并行子代理、只读工具并行、图片附件
- 结构化压缩事实块
- 记忆、Skill、插件、子代理、MCP（stdio + Streamable HTTP，JSON 与 SSE 响应）
- 非交互 `-Run`、`-Json`、REPL `/status` + `/exit`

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

## 安全

- 会话 "始终允许" 只是**在策略允许的前提下**跳过询问：一旦动作被显式 `deny`（`plan` / `review` agent、改严后的全局规则、`-ReadOnly`），deny 一律优先，旧的授权不会把它盖过去（`Get-OcPermissionDecision`）
- `patch` 是**逐文件鉴权**的：每个目标文件都要过它自己的 `edit` 规则与敏感规则，任何一个被拒就整批拒绝且不写任何文件（`Get-OcToolExtraPermissionChecks`）
- 敏感文件检查会**跟随链接**，而且**授权用的是两个名字**：请求路径和解析后的真实目标（`Get-OcSensitivePathResources`），所以对 `.env` 写的 `deny` 通过 `notes.txt → .env` 这条链接读也会被拦；解析不到目标时按敏感处理（fail closed）。`@file` 附件走同一套
- 工具状态由**执行器**给出（`Set-OcLastToolStatus`：`ok` + `errorCode`，并带 `reported` 标记），不再靠匹配返回文本；只要执行器报告过（成功或失败）就以它为准，没报告时才回退到文本分类（并行批次、回放历史、插件），且分类锚定到框架的精确消息，读到一个写着 "Permission denied" 的 README 或**打印该句子的命令不会**被误判成失败调用
- **子 runspace 的失败由执行器上报**：`bash` 的命令如果在子 runspace 里以终止性错误结束（`throw`），`Invoke-OcPowerShellCommand` 会自己报 `ok=false` / `TOOL_ERROR`，而不是把 `[error] ...` 正文当普通输出返回、外层再补一个成功。判定用 `InvocationStateInfo.State -eq 'Failed'`（`EndInvoke` 抛异常也走这里），**非终止的 `Write-Error` 仍然算成功**（那是部分成功语义，不是失败）
- 嵌套工具调用对状态是**透明**的：子代理（`task`）用同一个函数跑它自己的 read/grep，内层调用的状态不会覆盖外层要报告的结果；只有子代理整体失败才由 `task` 报 `TOOL_ERROR`
- 鉴权只有一份计划（`Get-OcToolPermissionPlan`）：动作、要展示的资源、**全部**敏感资源（请求名 + 解析后真实目标）以及它们与工具自身动作取最严后的决定。顺序执行与并行批次预检都用它——并行预检以前只看第一个敏感资源、且用 `Get-OcToolPermissionResource` 而不是工具自己的 `-Resource`，所以「`alias\.env` → `linktarget-dir\.env`，只 deny 真实名字」这种组合在并行批次里会带着 `-SkipPermission` 把文件读走，而同样一次调用顺序执行会被拒
- 工具被拒时事件里 `ok=false`、`errorCode=PERMISSION_DENIED`（以前会被当成成功）
- `patch` 写多个文件时先登记待回滚状态，并用「同目录临时文件 + 替换」写入（`Write-OcTextFileAtomic`），回滚失败会明确报出还剩哪些文件没恢复
- `bash` 工具的**输出边跑边限长**：超限丢弃并标注，不再先把整段输出收进内存（`1..400000` 这类命令不会撑爆内存）；超时仍然生效。错误/信息流按「取一条、删一条」排空（不能用「先读计数、再清空整个集合」，那会在两次轮询之间丢掉并发写出的记录）；`-Config` 指定的配置文件会随 `Web` 回合、API worker、子代理与并行子任务一起传入，并且每个 runspace 都会记住来源（`Set-OcConfigSource` / `Get-OcConfigSourcePath`），所以「Web 回合 → tasks → worker」这种多跳也不会丢。显式 `-Config` 会在初始化时按**当时的项目根**解析一次并记成**绝对路径**：相对路径不会在切换工作区后用新的项目根重新解析（那会静默加载另一个文件，而且匹配到 `-Config` 的文件被当作 user 级，绕过项目级剥离）
- 只读场景建议 `-ReadOnly`
- 项目里的 `opencode.json` 默认**不能**执行代码：其中的 `plugins`、`mcp`、`permission` / `permissions` 规则、`agents.*.permission`、`security`（敏感文件表）、`search`（搜索后端与密钥）、`instructions`（可指向任意文件）、`ui.webPermissionPrompt`、`ui.webAllowedHosts`（否则仓库能把自己选中的域名放进 Web 来源白名单），以及 `providers.*` 的 `baseURL` / `host` / `apiKey` / `apiKeyEnv` / `tokenEnv` / `profile` / `headers` / `auth`（含 `providers.*.models.*.headers`）都会被忽略并打印警告。确认过内容后用 `topt -TrustProject` 启动一次即可信任该工作区（记录在 `%USERPROFILE%\.topt\trusted.json`），之后这些字段才会生效
- 指令文件（`instructions`）只读取**项目内**或**用户数据目录**里的文件，且不会读取敏感文件（`Get-OcInstructionsContext` 会跳过并记日志），避免仓库用相对路径把 `~/.ssh/id_rsa` 之类塞进 System Prompt
- Web 端只接受来自本机页面的请求：校验 `Host`、`Origin`、`Sec-Fetch-Site`，并拒绝非 `application/json` 的 POST（**缺 `Content-Type` 或无 `Host` 也拒绝**）。**回环地址不区分端口**（`127.0.0.1` / `localhost` / `::1` 都放行），所以端口转发、`localhost` 与 `127.0.0.1` 混用都不会误伤；外来 `Host` / `Origin` 或 `cross-site` 一律 403，并在响应体里写明原因（浏览器会直接把这句显示出来）。需要从机器名或局域网地址访问时，把它们加进 `ui.webAllowedHosts`（逗号分隔，例如 `desktop-abc,192.168.1.9`；也可以写 `mybox:7788` 或 `http://mybox/`，端口与协议前缀都会被忽略，见 `Get-OcWebAllowedHostValue`）
- Web 端默认自动批准（等同 `-Yes`）；需要逐个确认时打开 `ui.webPermissionPrompt`
- `/connect` 默认用 Windows DPAPI 加密 API key；同一 Windows 用户可解密，能防止顺手查看和配置同步泄露，但不能防同一用户下的恶意程序
- 高级选项里的 `search.apiKey` 同样走 DPAPI（留空不修改；`{env:VAR}` 占位符保持原样以便从环境变量解析），不会回显给浏览器
- 需要跨机器同步 key 时，向导提供明文写入选项 `[4]`；启用前请自行评估风险
- 敏感文件默认额外确认：`.env`、`.env.*`、`*.pem`、`*.key`、`id_rsa`、`.git-credentials`、`*.pfx`、`*.p12`、`secrets.*`；`@file` 附件也走同一检查
- 敏感文件规则是**附加**限制：`-ReadOnly` 与 `plan` / `review` 只读 agent 对敏感文件的写入依然会被拒绝（不会因为命中敏感模式就被放行）
- 并行的只读工具（read / grep / glob / list / lint）只在**全部路径都在项目内、且这次调用的鉴权结果是 allow** 时才并行：敏感资源需要 `ask` 或 `deny`、任何路径在项目外、或装着插件时一律退回串行并正常询问（显式写成 `allow` 的敏感资源仍然可以并行，这是规则的意图）。子代理（`task`）与并行子任务（`tasks`）同样走父会话的权限状态，不再无条件跳过检查或强制自动批准
- `tasks` 的结果是**逐项状态**：每个子任务在自己的 runspace 里返回结构化的 `ok` / `errorCode`，父进程据此汇总——**全部失败**时整个调用报 `ok=false` / `TOOL_ERROR`，**部分失败**时保持 `ok=true` 并在正文里加一行 `[N of M task(s) failed]`，失败项的标题写成 `### <描述> [failed: <错误码>]`（模型能自己看出是哪一项失败、要不要重试）。所有子任务参数在**启动任何 worker 之前**校验，启动失败也不会漏掉已启动 runspace 的回收
- 大输出会自动保存到 `%USERPROFILE%\.topt\outputs\`，保留 7 天或最多 200 个文件，模型可按需读取完整内容
- `bash` 工具仍拥有当前用户权限，文件级敏感检查无法阻止 `Get-Content .env`；对不信任仓库请配合 `-ReadOnly` 和权限规则
- `webfetch` 现在**仍可**访问 `127.0.0.1` 与局域网地址（按你的选择保留），需要收紧时用权限规则把 `webfetch` 设为 `deny`；响应体改为有上限地读取（2 MB 硬上限 + 读取超时，`Read-OcHttpText`），超大或卡住的响应不会再拖垮回合。MCP HTTP 响应、搜索后端响应与错误响应体同样走这个读取器
- 路径包含检查会解析 NTFS 目录联接（Junction）与符号链接（`Get-OcLinkResolvedPath`）：仓库里放进一个指向 `C:\Users\...\.ssh` 的联接点不会被当成项目内路径；解析失败（断链、深度超过 8 层）一律按「项目外」处理，测试用真实 Junction 覆盖。这类检查**不做缓存**——缓存「这个目录没有链接」就是 TOCTOU 漏洞（bash 执行完再创建联接即可绕过），而且会在长会话里无限增长
- OneDrive Files On-Demand 的云占位文件、NTFS 去重、WCI 等**非跳转重解析点**同样带 `ReparsePoint` 属性但**不存路径**：它们被当作「不是链接」继续向上遍历，而不是 fail-closed（否则整个 OneDrive 工作区里的每个路径检查都会失败，工具全部不可用）。只有 `SymbolicLink` / `Junction` 才需要读目标，读不到才按「项目外」处理（`Get-OcReparseLinkTarget`）
- **硬链接（HardLink）别名不解析**：它根本不是重解析点（`ReparsePoint` 属性都不带），要发现它就得对每个文件都调一次 `Get-Item`，代价远大于收益。所以「仓库里放一个硬链接把敏感文件改名」这种手法不在防护范围内（要挡住它请用文件系统 ACL 或禁止此类仓库）
- `install.ps1` 有目标目录保护：拒绝盘根、用户主目录、`%LOCALAPPDATA%`、仓库自身及其父目录；卸载要求安装标记（`.topt-install.json`，没有标记必须 `-Force` 才删）
- 安装**只在两种目录上继续**：不存在 / 空目录（全新安装），或带 `.topt-install.json` 标记的自家安装（升级）。**已有的、非空的、没有标记的目录默认拒绝安装**并提示你换个目录或加 `-Force`；加了 `-Force` 之后原目录不会被删，而是改名保留成 `<目录名>-backup-<随机数>` 并打印位置
- 升级时「旧备份能不能删」用**清单**证明，而不是比名字：安装时把整个发行内容写进标记（`.topt-install.json` 的 `manifest`：相对路径 + SHA256，**目录也记录**，重解析点标成 `reparse-point` 且不跟随），升级时把备份与**它自己携带的清单**逐文件比对。顶层看着干净、但用户在 `src\` 里放了文件、新建了空目录、删掉了某个发行文件、或改过 `README.md`，都会被认出来并保留备份，提示里**列出具体文件名**；旧版本装的目录**没有清单**、清单不完整（含 `unreadable` 条目）或**扫描没能读完整**（枚举出错、哈希失败、有重解析点）时同样保留，提示会说明具体原因而不是谎称「发现了用户文件」。清单扫描本身 fail closed：列出任何一项失败都会让 `complete=false`，而安装时若暂存目录的清单不完整会**直接拒绝安装**（不会写一个残缺清单上线）。`install-core.ps1` 里 `Get-InstallBackupKeepReason -Scanner` 可以注入一个只返回部分结果的扫描器，用来复现这些拒绝路径
- 发布前的重命名走 `Move-OcInstallDirectory`，异常后**不靠「源不见了」当成功**：必须目标存在、并且（发布这一步）目标带安装标记，才算成功；如果不成立就把目标移到 `<备份>-rejected`、把旧安装放回，并把路径写进错误信息（什么都不删）
- 清单里的 SHA256 用 `System.Security.Cryptography.SHA256` 自己算，**不用 `Get-FileHash`**：从 PowerShell 7 用 `Start-Process powershell -File install.ps1` 启动 Windows PowerShell 时，子进程继承的是 PS 7 的 `PSModulePath`（`C:\Program Files\PowerShell\Modules` 与商店版 Modules 在最前），5.1 子进程无法自动加载 `Microsoft.PowerShell.Utility`，`Get-FileHash` 会报 “not recognized”（本机实测复现，直接调用 `powershell` 则正常）。.NET API 与模块加载无关，哈希格式与 `Get-FileHash` 完全一致（大写、无分隔符）
- 恢复本身失败的路径是**注入式测试**覆盖的（`Publish-OcInstallDirectory -Mover` 只给测试用）：第二步成功、第三、四步都失败时断言 `ok=false`、`restored=false`、备份仍在且错误信息里有它的路径
- 安装是**完整暂存 + 交换**：把入口、`src`、启动器、标记一起建到 `-staging-` 目录并验证（入口脚本可解析、`src` 与标记都在），再用目录重命名把旧安装移到 `-backup-`、把暂存改名上线；发布失败会把旧安装原样放回（暂存路径必须是目录，指向文件会被拒绝，否则 `Directory.Move` 会把那个文件挪到安装路径上）。重命名有界重试：刚写好的目录可能被杀软/索引器短暂占用，实测会因此抛 `Access ... denied`。旧目录（`OpenCode-PS`）只在新版本装好之后清理，且同样要过安全检查和安装标记
- **所有副作用都在 `ShouldProcess` 后面**：`-WhatIf`（或被 `-Confirm` 拒绝）时目录、用户 `PATH`（`[Environment]::SetEnvironmentVariable` 这类 .NET 调用尤其）都不变，只打印计划；预览不会去验证一个根本没创建的暂存目录
- `bash` 工具的取消/超时只保证结束**这个 runspace 的管道**：它启动的原生子进程（例如 `git`、`npm`）没有被跟踪，卡死的那个可能活过调用。对不可信命令请配合 `-ReadOnly` / 权限 `deny`
- Web 端**不做**同机进程鉴权（没有启动令牌 / Bearer）：按你的选择保留现状，来源校验只防跨站页面与 DNS rebinding，挡不住同一台机器上其他本地进程伪造 `Host: 127.0.0.1:<port>` 直接调用 API。需要更强的隔离时，用独立 Windows 账户或防火墙限制本机回环访问
- 项目里的 `AGENTS.md` / `instructions` 仍然会被加载（这是提示词注入面），只信任你读过的仓库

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

## 修复记录

完整的历次代码审查与逐轮复审修复记录已移到独立文档：[`docs/repair-log.md`](docs/repair-log.md)。

## 与 opencode 的关系

本项目参考了 opencode 的产品能力与配置字段（`providers`、`models`、`permission`、`mcp`、`agents` 等），但代码是独立的 PowerShell 实现：

- 不执行 opencode 的 JS/TS 代码
- 不支持 opencode 的 npm 插件包与 `package` 运行时
- `providers.<id>.package` 仅用于推断协议类型
- 仅实现 opencode.json 的一个实用子集，未知字段会被忽略
