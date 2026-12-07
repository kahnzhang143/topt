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

全项目代码审查（2026-12-06）确认并修复的缺陷：

| 严重度 | 问题 | 修复 |
|---|---|---|
| 高 | 敏感文件路径会**覆盖**工具权限动作，导致 `-ReadOnly` 与 `plan` / `review` 只读 agent 仍可写 `.env`、`*.pem`、`id_rsa` | 敏感规则改为附加限制，与工具自身动作取更严者（deny > ask > allow） |
| 中 | Web 端 `/todo` 读取不存在的 `todo.title`，列表为空 | 改用 `todo.content` |
| 中 | Web 端每个请求的 PowerShell 运行空间从不释放 | 请求/回合/SSE 运行空间在结束后统一回收（`Clear-OcWebRunspaces`） |
| 中 | 所有 Web 客户端共用一个 SSE 队列，事件会被抢或丢失；无客户端时队列无界增长 | 每连接独立队列 + 扇出发布；无客户端时丢弃事件 |
| 中 | `/api/chat` 的忙检查与启动非原子，两个并发请求可能同时开始一个回合 | 加锁使检查与启动原子化 |
| 低 | Skill/自定义命令的 frontmatter 只有 frontmatter 时，降序区间会把结尾 `---` 当作正文 | 加边界判断，正文为空字符串 |

另有两条经核实为**有意设计**，非缺陷：CLI `/theme` 不持久化（见「已知限制」）；`ConvertTo-OcRelativePath` 的前缀比较不带分隔符（快照路径必在项目内，不可达）。

### 第二轮迭代（2026-12-06）

| 类型 | 内容 |
|---|---|
| 新增 | 前端单元测试 `tests/js/run-js-tests.mjs`（Markdown、代码高亮、增量渲染边界、i18n 键对齐），并纳入 CI |
| 新增 | 增量 Markdown 渲染：`stableBoundary` 找出不会被后续 token 改动的边界，只重绘尾部；结果与整体渲染逐字节一致 |
| 新增 | Web 端补齐 `/models`、`/workspace`、`/mcp restart <name>`（原先重启是 501 占位） |
| 新增 | Web 端 `notice` 事件：服务端动作的结果（成功 / 失败原因）直接出现在对话里 |
| 新增 | `memory.autoExtract` 落地：开启后系统提示词要求模型把持久事实写进记忆，并在「设置 → 高级」暴露 |
| 修复 | 死配置：`options.temperature`、`ui.animations` 在默认配置里存在但从未被读取，已移除。`temperature` 保持 per-model（`o3-mini` 用 `temperature=$null` 表示「不发送」，全局兜底会把它重新打开） |
| 修复 | 10 处静默 `catch { }` 会掩盖真实故障，改为 `Write-OcLogOnce` 记录（同一键只记一次，避免刷屏）；MCP 诊断里的两处改为在错误文本里输出可见标记 |
| 修复 | Web 监听循环阻塞在 accept，入队的服务端命令要等下一个请求才生效（表现为「切了工作区但界面还是旧的」）；改为 250ms 分片等待，命令立即执行 |
| 修复 | 会话文件被删除（或传入的会话 id 失效）后 Web 端每个请求都返回 500；现在警告并回退为新建会话 |
| 修复 | Web 端 500 响应没有响应体，前端只看到「HTTP 500」；现在返回 JSON 错误信息 |

### 第三轮迭代（2026-12-06）

逐条复核上一轮审查报告后确认并修复（误报的项目见本节末尾）：

| 类型 | 内容 |
|---|---|
| 安全 | 权限规则的“最长匹配”用字符串比较长度（`[string]$pattern.Length`），导致 `"5"` 大于 `"10"`：`git *` 会盖过 `git push *`。改为数值比较，并加回归测试 |
| 安全 | 并行只读工具只检查普通动作，不看敏感文件/项目外路径，且子运行空间强制 `Yes=$true; ReadOnly=$false`：`read .env`、`read C:\Windows\...` 可在无人值守下执行。改为“敏感路径 + 项目外路径一律不并行”，并让子运行空间沿用真实权限状态 |
| 安全 | `grep` 会把 `.env`、`secrets.*` 的内容直接送进上下文（绕开敏感文件检查）。现在会跳过敏感文件并在结果里标注跳过数量 |
| 安全 | 项目 `opencode.json` 里的 `plugins` / `mcp` / `permission(s)` / `providers.*` 密钥与地址会被直接执行或生效（克隆不信任仓库即等于跑它的代码）。现在默认忽略并告警，确认后用 `topt -TrustProject` 信任该工作区（记在 `trusted.json`） |
| 安全 | Web 端没有来源校验：任意恶意网页都能 CSRF 调用本地 API（含 `/api/workspace/switch`，叠加自动批准 = 0-click 执行）。第四轮才真正落地：`Host` / `Origin` / `Sec-Fetch-Site` / `Content-Type` 校验（伪造来源返回 403）——本条当时只在提交信息里写了，代码没跟上 |
| 安全 | `search.apiKey` 明文写进 `config.json`。改为与 provider key 相同的 DPAPI 加密（`{env:VAR}` 占位符保持原样），浏览器端仍只回 `secretSet` |
| 新增 | Web 端可选**权限确认卡片**（`ui.webPermissionPrompt`）：允许一次 / 本会话始终允许 / 拒绝，`bash` 可改命令；`/api/permission` + `permission`/`permission_done` 事件，刷新后卡片恢复 |
| 修复 | Web `/workspace`：编号与展示不一致（当前工作区被前置后 `switch 1` 打到 `[4]`）、整段参数被小写化导致路径变小写、`StartsWith('new')` 无分隔符判定（`/workspace newsletter` 会建出 `sletter` 目录）、不剥引号、相对路径按进程启动目录而非当前工作区解析、`-ReadOnly` 下仍可建目录、对话进行中可切换工作区 |
| 修复 | Web 端会话文件被删后**每个请求**都新建并保存一个空会话（写回 `$State.SessionId` 后每个被删会话只补一个），且 CLI `-Session` 输错不再报错（改为显式 `FallbackToNew`，仅 Web 使用） |
| 修复 | 增量 Markdown 渲染：每帧重建已稳定的 head DOM（破坏选中/复制、重置代码块按钮）、闭合围栏判定过宽（```` ```js ```` 会被当成闭合，把代码块从中间切开）、松散列表在空行处被切开（流式时两个列表都从 1 开始）、连续空行拼出多余换行。now 只在 head 增长时 `insertAdjacentHTML` 追加，并让边界判定顾及松散列表与未成形的列表标记 |
| 修复 | Web 对话其实**看不到任何 MCP 工具**（MCP 在主监听运行空间，回合在独立运行空间）。回合现在启动自己的 MCP server 并在结束时停止，被取消的回合由服务端回收子进程 |
| 修复 | `/api/mcp/restart` 先返回 `queued: true` 再异步执行，前端于是先弹“已重启”；改为同步等待真实结果（失败直接返回错误），`/api/workspace/switch` 同样同步 |
| 修复 | Web 端切工作区后对话内容不刷新（标题/侧栏变了、正文还是旧项目）。`/api/state` 的 project+session 身份变化时会重新加载当前会话 |
| 修复 | PS 5.1 下 `git`/`databricks` 的 stderr 会让 `2>&1` 抛 RemoteException（git 的普通警告就能让工具失败）。新增 `Invoke-OcNativeCapture` 在调用期间放宽 `$ErrorActionPreference`，退出码照常返回 |
| 修复 | `Render.ps1` 用 `` `e `` 拼 ANSI 正则，PS 5.1 不展开 `` `e ``（得到字符 `e`），颜色剥不掉。改用 `[char]27` |
| 修复 | Databricks 模型发现的 CLI 回退路径对普通数组调用 `.ToArray()`，必然抛异常；改用 `ConvertTo-OcArray`（同时兼顾泛型 `List`——`@()` 对泛型 List 反而会抛） |
| 修复 | Web `@` 文件补全面板永远打不开（只在面板已打开时才显示结果）；命令面板过滤后 `size` 未更新，方向键/回车会越界；`snake_case` 标识符被误判为斜体 |

复核后判定为**误报**的项：`options.temperature` / `ui.animations` 已经在上一轮删除（本轮复查确认无引用）；`WaitAny(@($accept.AsyncWaitHandle))` 并非泄漏（Task 的 AsyncWaitHandle 按需创建、随 Task 释放），但仍按建议改为 `Task.Wait(ms)` 以减少句柄分配。

### 第四轮迭代（2026-12-06）

> 第三轮把“Web 端来源校验”写进了提交信息，但代码里其实没有实现；本轮补上并做了端到端验证。

| 类型 | 内容 |
|---|---|
| 安全 | 落地 Web 来源校验：`Test-OcWebLocalRequest` 检查 `Host`、`Origin`、`Sec-Fetch-Site`、POST 的 `Content-Type`，伪造来源返回 403（已对真实服务验证：伪造 Host / 外部 Origin / cross-site 均 403，同源请求正常） |
| 安全 | 并行预检对敏感路径也按 `-Action $actionKey`（如 `read`）询问，永远得到 allow——敏感规则挂在 `sensitive` 动作下，因此并发读 `.env` 仍能绕过。改用 `-Action 'sensitive'`，并把 `Get-OcParallelToolResults` 纳入单测 |
| 安全 | 不可信项目配置的黑名单漏了 7 类：`agents.*.permission`（agent 规则优先全局规则，可开 `bash/edit/sensitive = allow`）、`instructions`（可指向项目外任意文件，首轮对话即发送给模型）、`security.sensitivePatterns`（可清空敏感表）、`search`、`ui.webPermissionPrompt`、`providers.*` 的 `host` / `profile` / `tokenEnv` / `auth`。全部补齐，并给指令文件加“仅项目内或数据目录 + 非敏感”校验 |
| 安全 | 子代理 `task` 仍用 `-SkipPermission`、`tasks` 仍硬编码 `Yes=$true; ReadOnly=$false`：`-ReadOnly` / `plan` 下可无提示读取敏感文件与全盘路径。现在子代理走权限检查，并行子任务继承父会话权限状态 |
| 修复 | 权限卡片点「拒绝 / 始终允许」后界面永远显示「已允许」：`permission_done` 事件没带 `allowed` / `always`。现在带上并按单测断言 |
| 修复 | 「本会话始终允许」只记住 `动作\|资源`，而敏感规则是独立动作，导致敏感文件反复弹窗；现在同时记住 `sensitive\|资源` |
| 修复 | `/api/cancel` 没清空待决授权（`$State.Permission` 与 Permissions 表），刷新后僵尸卡片复活 |
| 修复 | 会话内 `/workspace switch` 仍走异步入队，与 `/api/workspace/switch` 的同步行为不一致；现在两者都同步返回真实结果 |
| 修复 | 中止回合时只结束包装进程（`cmd /c npx`），真正的 MCP server 变成孤儿；新增 `Stop-OcProcessTree` 递归结束整棵进程树，停服与回收路径都改用它 |
| 修复 | grep 的“跳过敏感文件”按命中行计数（`.env` 命中 20 行会显示 `20 sensitive file(s) skipped`）；改为按文件计数 |
| 修复 | 上下文压缩可能在 assistant(`tool_calls`) 与其 tool 结果之间切断，下一轮被 Provider 拒为 HTTP 400；切点现在前移到不带 tool 结果的边界 |
| 修复 | Provider 流式重试沿用失败那一轮的 `$state`（文本/工具调用片段残留），重试后重复输出或 JSON 残缺；重试回调里重置状态（OpenAI 与 Anthropic 两条路径） |
| 修复 | `write` 新建文件不记录快照，`/undo` 无法删除新建文件；快照移到存在性判断之前 |
| 修复 | `Test-OcBinaryFile` 只看 NUL 字节，UTF-16 文本被误判为二进制；现在识别 UTF-16 / UTF-32 BOM |
| 修复 | 浮点选项解析随当前区域，十进制逗号区域下 `0.85` 解析失败；改用 InvariantCulture |
| 修复 | 记忆检索的“近期加分”无条件叠加，任何查询都会把无关的新记忆注入；现在只对有关键词命中者计近期分 |
| 测试 | 新增“所有 `.ps1` 必须能被当前引擎解析”，防止再引入 PS 7 专有语法（如 `` `e ``）回归 |
| 修复 | 来源校验的第一个版本把**端口**也算进了 `Host` / `Origin` 的比较：一旦服务端记录的端口与实际访问端口不一致（例如加载到的是中间状态的进程），**所有请求**都会被 403，表现为对话里一条 “HTTP 403” 加状态栏一直“连接中”。现在回环地址不区分端口、`same-site` 也放行，403 响应体带上具体原因，前端也会把这句话显示出来（`parseError` 不再只显示状态码） |

### 第五轮迭代（2026-12-06）

| 类型 | 内容 |
|---|---|
| 安全 | `Stop-OcProcessTree` 先杀子进程、后校验进程名：原 MCP 进程提前退出后 PID 可能被 Windows 复用，函数会先把无辜进程的子进程杀光，最后才发现名字不匹配。改为**先校验根进程存在且匹配 `-ExpectedName`**，不匹配直接返回，并加回归单测（名字不匹配时父子进程都必须存活） |
| 安全 | `/api/cancel` 广播一条**不带 id** 的 `permission_done{cancelled}`，前端会把它套用到本轮**所有**权限卡片上，把用户刚点过「允许」的卡片改写成「已拒绝」。改为抽出 `Clear-OcWebWaitingPermissions`：只处理仍在等待的卡片，并**按 id** 逐个推送（已答复的卡片原样保留），前端 `resolve()` 加幂等保护（`resolved` 标记）+ `isPending()`；回合结束（`done`）时兜底清理没人处理过的卡片 |
| 安全 | 上下文压缩把保留段切在 `assistant` 上：Anthropic Messages API 要求 `messages[0]` 必须是 `user`（system 消息在 Anthropic 走顶层字段），一旦切在 assistant 就 HTTP 400。切点改为**回退到最近的 `user` 消息**（回退到 0 则表示本次不压缩），并断言 `ConvertTo-OcAnthropicPayload` 的首条消息是 `user`、且没有孤立的 tool 结果 |
| 安全 | `Test-OcWebLocalRequest` 两处收紧：POST **缺失** `Content-Type` 时原先会放行（跨站表单正是这个形状），现在要求必须含 `application/json`；`Host` 缺失（HTTP/1.0 之类）原先跳过校验，现在直接拒绝。补齐无端口（80 端口）的 `Host` / `Origin` 用例 |
| 安全 | 不可信项目配置还能通过 `providers.*.models.*.headers`（模型级请求头会被合并进每次请求）指向别处；现已一并剥离并加断言 |
| 安全 | 路径包含检查只看字符串前缀，仓库里放一个指向项目外的 NTFS 联接点（Junction）即可绕过。新增 `Get-OcLinkResolvedPath` 逐段解析联接/符号链接（最多 8 层，带缓存），`Test-OcPathWithin` 对 `Path` 与 `Root` 都解析后再比较，解析失败按“项目外”处理；单测用真实 Junction 验证逃逸被拦 |
| 安全 | `webfetch`（以及 MCP HTTP、搜索后端、错误响应体）用 `ReadAsStringAsync()` 读整个响应体：既没有大小上限，也没有读取超时。新增 `Read-OcHttpText`（按块读取 + 字节上限 + 读取截止时间，并尊重 charset），`webfetch` 保持 2 MB 上限、超限标注 `[truncated]` |
| 修复 | `memory(action=list/search)` 在不指定 `scope` 时默认只查 `project`，用户保存的**全局记忆**对模型不可见；现在不指定即查 project + global（`save` 不带 scope 仍写入 project） |
| 修复 | 权限卡片 `resolve()` 不幂等（同一事件重放会在卡片上叠加第二条说明并把绿色卡片改回拒绝），顺带删掉 `el.appendChild(body)` 的重复调用 |
| 测试 | 新增：进程树名字不匹配、停止回合只取消等待中的授权、压缩保留段以 user 开头、Web 来源校验的 Host/Content-Type/无端口用例、不可信模型请求头、记忆全局 scope、`Read-OcHttpText` 上限，以及前端权限卡片幂等（新增零依赖 DOM 桩，19 个前端测试） |

经你确认后**保留现状**的两项（不是遗漏）：Web 端权限卡片默认仍为关闭（未加 `-Yes` 即自动批准，需要时在「设置 → 高级」打开 `ui.webPermissionPrompt`）；Web 端不加启动令牌 / Bearer，也不做同机进程鉴权。

### 第六轮迭代（2026-12-06）

| 类型 | 内容 |
|---|---|
| 修复 | **OneDrive 工作区直接不可用**：`Get-OcLinkResolvedPath` 把任何带 `ReparsePoint` 的路径都当成链接，而 OneDrive Files On-Demand 的云占位文件、NTFS 去重、WCI 等非跳转重解析点**不存路径**（`Target` 为空），于是 fail-closed 让**项目内每个路径检查都返回 false**，所有工具全废。新增 `Get-OcReparseLinkTarget`：只有 `SymbolicLink` / `Junction` 才算链接，非跳转重解析点继续向上遍历；真正的链接读不到目标才按「项目外」处理 |
| 安全 | 链接检查缓存被**彻底移除**：缓存「此目录没有链接」是 TOCTOU 漏洞——先检查一次，再用 `bash` 执行 `mklink /J`，第三次检查直接命中缓存绕过；缓存还会在长会话里无限增长（且把不存在的路径也记进去）。现在每次检查都真实读取属性；性能上不受影响，因为逐文件的展示路径走的是纯字符串的 `Test-OcPathLexicalWithin` |
| 安全 | 不可信项目配置漏了 `ui.webAllowedHosts`：仓库可以在 `opencode.json` 里把攻击者域名放进 Web 来源白名单。现在与 `ui.webPermissionPrompt` 一起剥离 |
| 修复 | `ui.webAllowedHosts` 的值没有规范化：写成 `mybox:7788` 或 `http://mybox/` 时与「已去掉端口」的 `Host` 永远匹配不上，白名单静默失效。新增 `Get-OcWebAllowedHostValue`（去协议前缀、去路径、去端口与方括号） |
| 安全 | `/export` 无视 `-ReadOnly`，直接往工作区根目录写文件。现在只读会话写到用户数据目录 `exports\` 并明确提示；显式给出路径时按用户要求写 |
| 修复 | 导出的 `session-<id>.md` 落在工作区会被 `/commit`（`git add -A`）一起提交；命令行与 Web 端都会提示这一点。会话 ID 也会清洗（`Get-OcSessionExportId`），手工改过的会话文件无法借 id 写出工作区 |
| 修复 | `Read-OcHttpText` 三处：① 超时只标 `[truncated]` 静默返回，JSON/MCP 调用方会拿到半截 JSON 报「语法错误」，新增 `-ThrowOnTimeout` / `-ThrowOnTruncated` 让它们报明确原因；② `ReadAsync` 不传 CancellationToken，改用 CTS（超时干净取消）；③ 响应体恰好等于上限时误报截断，现在多读一个字节来区分「还有数据」与「正好读完」 |
| 修复 | `Test-OcMarkdownUnbalancedFence` 原先只数围栏行奇偶，`~~~` 块里出现一行 ` ``` ` 会误判为已闭合（把后面内容吞进代码块）；改为按 CommonMark 规则配对（同字符、闭合不短于开启、后面只有空白） |
| 测试 | 新增：非跳转重解析点判定（云占位/硬链接/不可读链接）、链接检查不做缓存（真实 Junction 的 TOCTOU 复现）、写入白名单规范化、不可信 `ui.webAllowedHosts`、导出 id 清洗、只读导出落数据目录、恰好等于上限不截断 + `-ThrowOnTruncated`、`~~~` 围栏配对 |

### 第七轮迭代（2026-12-07）

依据外部静态审查报告（`topt_review_20261207.html`，审查提交 `81bdf31`）逐条复核并修复。该报告明确说明未运行测试、结论为静态证据，因此每条都先在代码里复现再改：

| 类型 | 内容 |
|---|---|
| 安全 | **会话「始终允许」压过了显式 deny**：`Get-OcPermissionDecision` 在读取 agent / 全局规则之前就命中 `PermissionAlways` 并返回 allow，于是以 `build` 身份点过「始终允许」后切到 `plan` / `review`（或之后改严的全局规则）就不再拦截。现在先算策略，`deny` 一律优先，授权只在**策略允许的前提下**跳过询问；新增回归用例（预置 `edit\|notes.txt=true` 后切 plan → deny、全局改 deny → deny） |
| 安全 | **`patch` 只鉴权第一个敏感文件**：`Get-OcToolSensitiveResource` 命中即 `break`，且 handler 不再逐文件检查，「第一个 allow、第二个 deny」时第二个限制完全不参与判定。新增 `Get-OcToolSensitiveResources`（全部资源）与 `Get-OcToolExtraPermissionChecks`（每个目标文件的 `edit` 规则），`Request-OcToolPermission` 支持多检查 + 多敏感资源并取**最严**结果，任何一个被拒即整批拒绝；新增用例断言两文件都被检查、第二个 deny 时整批拒绝且文件内容不变 |
| 安全 | **敏感路径检查不解析链接**：`Test-OcSensitivePath` 只比对 `GetFullPath` 后的名字，项目里名为 `notes.txt`、指向 `.env` 的链接就能把内容读出来。现在 `-FollowLinks` 会复用 `Get-OcLinkResolvedPath` 解析目标，原路径或目标任一敏感即为敏感，解析失败 fail closed；`read` / `patch` / `@file` / 指令文件全部开启，`grep` 也开启（用本次扫描的目录缓存控制开销）。测试用真实 Junction + 只在解析后才命中的模式确定性地证明「检查的是解析后的路径」，符号链接部分在无权限主机上明确跳过 |
| 安全 | **`install.ps1` 目录保护**：`-Uninstall` 可递归删任意 `-InstallDir`，且安装目录等于源码目录时会先删源码再复制（必然失败并留下残缺）。现在 `Test-SafeInstallDir` 拒绝盘根、用户主目录 / `%LOCALAPPDATA%` / `%APPDATA%` / `%WINDIR%` / `Program Files`、仓库自身与仓库的父目录；卸载要求 `.topt-install.json` 安装标记（否则必须 `-Force`）；安装改为「先 `-staging-` 目录复制 + 解析入口脚本验证，再发布」；支持 `-WhatIf`。已实测：卸载仓库被拒且仓库完好、临时目录安装/升级/卸载全部成功 |
| 修复 | **权限拒绝被标成成功**：工具返回 `Permission denied by user for tool ...` 但 `toolOk` 的正则不含这句，事件里仍是 `ok=true`。新增 `Get-OcToolResultStatus`（`ok` + `errorCode`，含 `PERMISSION_DENIED` / `TOOL_ERROR` / `ARGUMENT_ERROR`），`tool_result` 事件带 `errorCode`，状态行显示错误码而非笼统 FAILED |
| 修复 | **`patch` 回滚漏掉正在失败的那个文件**：`$written += $state` 在写成功之后才执行，写到一半失败时当前文件不在回滚列表里，前面文件恢复了、当前文件却是坏的。现在**先登记再写**，写入改为「同目录临时文件 + `File.Replace`」（`Write-OcTextFileAtomic`，注意 `Replace` 的备份参数不能传 `$null`，Windows PowerShell 会报「path is not of a legal form」），回滚失败会记录日志并把「仍未恢复的文件」附在错误信息里 |
| 修复 | **`bash` 输出上限在执行后才生效**：`EndInvoke` 先收集全部输出再截断，高输出命令能在到达上限前把内存吃满。现在子 runspace 内就用有界收集（输出对象逐个转文本并计入字符预算，超限丢弃并标注 `[output truncated by topt ...]`），错误/信息流按 `Count`+索引周期性排空（**不能用 `@()` 枚举**：`PSDataCollection` 的枚举器在管道运行时会阻塞，会让超时彻底失效——这正是本轮踩到的坑）。同时修掉一个既有缺陷：`SetLocation` 的返回值泄漏成工具输出的第一个元素（模型会看到工作目录粘在首行输出前） |
| 修复 | **Web / 子代理 / 并行 worker 丢失 `-Config` 来源**：`Start-OcWebTurn`、API worker、子代理与并行子任务都用 `Config = $null` 重新发现配置，`-Config <非标准路径>` 指定的网关与策略在 worker 里消失（workspace switch 却会继承）。现在把 `ConfigPath` 显式传进这些 runspace（Web 记在 `$State.ConfigPath`），并新增端到端用例：项目本身没有 provider，`-Config` 里的 mock provider 只有传进去才可能让并行子任务真正调用模型 |
| 测试 | 新增 9 个用例：deny 优先于 always、`patch` 逐文件鉴权、敏感链接解析（Junction 确定性证明 + 符号链接可跳过）、`patch` 回滚登记与原子写（含不留 `.tmp`）、`bash` 输出上限与超时、拒绝结果的状态码、`-Config` 传播。合计 150 PowerShell（5.1 与 7）+ 19 前端 |

本轮**未改**的项（报告列为路线图，不是已确认缺陷）：结构化 ToolResult（现以 `ok`/`errorCode` 的轻量形式落地）、`bash` 子进程树跟踪、企业 profile / GPO 策略锁、`webfetch` SSRF 拦截（仍按你此前选择保留）。

### 第八轮迭代（2026-12-07）

依据增量复审（`topt_incremental_review_20261207.html`，审查提交 `bc3157d`）逐条复核后修复。该报告同样声明未运行测试：

| 类型 | 内容 |
|---|---|
| 安全 | **敏感链接只把「是否敏感」当布尔，真实目标的定向 `deny` 仍可漏过**：资源列表里加的是 `notes.txt` 的显示名，`sensitive={"*":"allow", ".env":"deny"}` 时通过链接读 `.env` 不匹配 `.env`。新增 `Get-OcSensitivePathResources`：请求路径与解析目标**两个名字**都进资源列表，`read` / `patch` / `@file` 全部按最严判定。用例：只对 `.env` 写 deny（不碰 `notes.txt`），直接读与别名读都必须拒绝且不泄漏内容 |
| 修复 | **`-WhatIf` 挡不住用户 PATH 修改**：`Add-UserPath` / `Remove-UserPath` 直接调 `[Environment]::SetEnvironmentVariable`，不在任何 ShouldProcess 之后；而且预览时暂存目录本就没创建，代码却去验证它并报错。现在两个 PATH 函数各自 Gate，安装/卸载整体也有一个 Gate，预览只报告计划（实测 `-WhatIf` 前后目录与 PATH 完全不变） |
| 修复 | **发布阶段仍是「先删再复制」**：暂存只保护了第一次复制，发布失败可能留下缺 `src` 的 live 安装，`finally` 还会删掉暂存。现在暂存是**完整安装**（入口 + src + 启动器 + 标记）并验证，然后用目录重命名交换：旧安装先改名到 `-backup-`，暂存改名上线，失败则把备份放回。**注意**：这里必须用 `Directory.Move` 而不是 `Move-Item`——后者在目录里有被占用文件时会退化成「复制 + 删除」，把旧安装拆散到两个路径（实测复现）。注入锁文件后实测：新版安装失败，旧安装的文件、标记、启动器全部原样保留，无残留暂存/备份目录 |
| 修复 | **旧目录清理时机与标识**：`OpenCode-PS` 原先在新版本验证之前就被删掉，且不检查安装标记。现在只在新版本发布成功后处理，并且要过安全检查与 `.topt-install.json` 标记（没有标记只提示，不删） |
| 修复 | **`ConfigPath` 只传一跳**：worker 里 `AppOptions` 是 `null`，而 `Invoke-OcParallelTasks` / 子代理 / workspace switch 都从 `AppOptions.Config` 取来源，于是「CLI `-Config` → Web 回合（对）→ tasks worker（又空了）」仍会丢配置。新增 `Set-OcConfigSource` / `Get-OcConfigSourcePath`，每个初始化配置的 runspace 都记录来源，所有消费者统一走 getter；顺带删掉只有声明没有实现的 `PolicyRevision`。用例：外部文件是唯一 mock provider，在「Web 回合」式 runspace 里调 `tasks`，子代理必须真的调到模型 |
| 修复 | **流排空的并发丢记录**：先读 `Count` 再 `Clear()`，两次轮询之间新写入的记录会被一并清掉（实测旧写法 300 条丢 1 条）。改为「取 index 0、`RemoveAt(0)`」逐条消费（实测 400 条 Write-Host + 133 条 Write-Error 全到、跨多个轮询周期无丢失），且仍然不会阻塞（不能改成枚举：`PSDataCollection` 的枚举器在管道运行时会阻塞，会让超时失效） |
| 修复 | **文本分类误判**：`Permission denied\|Blocked by permission` 没锚定，读到含该短语的正常文本也会被标成 `PERMISSION_DENIED`。执行器现在通过 `Set-OcLastToolStatus` 直接给出 `ok`/`errorCode`，agent 循环优先用它；文本分类只作回退且锚定到框架的精确消息（`^Permission denied by user for tool '...'` 等），Web 回放历史也复用同一个分类函数 |
| 测试 | 把名不符实的「回滚」用例改成**真的注入写失败**（目标文件设为只读，让暂存替换失败）：断言第一个文件被恢复、失败文件内容不变、事件 `ok=false`/`TOOL_ERROR`、无残留临时文件；新增「安装 `-WhatIf` 零副作用 + 发布失败旧安装完好」与「Web 回合式 runspace → tasks 多跳继承配置」两个端到端用例。合计 152 PowerShell（5.1 与 7）+ 19 前端 |

本轮**未做**（报告归为路线图，非已确认缺陷）：把工具返回值全面改成结构化对象（现以执行器状态 + 锚定回退实现同等效果）、原生子进程生命周期跟踪、企业 profile / GPO、`webfetch` SSRF 拦截、Web 启动令牌（仍按你此前选择保留）。

### 第九轮迭代（2026-12-07）

依据第三轮复审（`topt_review_round3_20261207.html`，其审查范围是 `bc3157d` → `c7cc9b9`；本轮的修复提交是 `14671ae`）逐条复核后修复：

| 类型 | 内容 |
|---|---|
| 修复 | **安装到「已有的、非空的、不是我们的」目录会删掉别人的文件**：上一轮改成「暂存 + 目录重命名交换」后，旧代码的「逐项复制、保留无关文件」语义丢了，`-InstallDir` 指向一个已有内容的目录会直接把它换掉。现在先判归属（`Get-InstallDirectoryState`：`missing` / `empty` / `marked` / `unmarked`）：`unmarked` 且非空默认**拒绝安装**并说明怎么处理；显式 `-Force` 才继续，且原目录被改名保留成 `-<name>-backup-<random>` 并打印位置。标记安装升级时，如果备份里含发行版之外的文件（`Test-InstallBackupHasUserContent`）也保留并提示，只有「纯发行版内容」的备份才会被删。实测：默认安装退出码非 0 且目录逐字节不变；`-Force` 后 `keep.txt` / `documents\notes.md` 都还在备份里 |
| 修复 | **重命名「暂时被占用」会让安装直接失败**：实测（真机装到 `%TEMP%`）出现 `Directory.Move` 抛 `Access to the path ... is denied`——刚写好的目录被实时防护/索引器短暂持有，这是间歇性的，第一次重命名（旧安装 → 备份）与第二次（暂存 → 上线）都可能踩到。新增 `Move-OcInstallDirectory`：有界重试（5 次，150/300/450/600ms 递增），并且失败后先确认源路径是否已经消失（把「异常但已成功」当成功）。用例：锁住源目录里的文件、在重试期间释放，移动必须成功 |
| 修复 | **相对 `-Config` 在切换工作区后会变成另一个文件**：`Get-OcConfigFiles` 把 `-Config` 按**当前**项目根解析，而匹配到 `-Config` 的文件会被当作 **user 级**（跳过不可信项目剥离）。于是 `-Config ..\shared.json` 在工作区切换后可能命中新仓库里的同名文件，而且不再受项目级剥离保护。现在 `Initialize-OcConfig` 在初始化时按**当时的项目根**解析一次，并把绝对路径记进 `Set-OcConfigSource`（`-Path` 设置、`-Keep` 保留、`-Base` 指定解析基准，永远存绝对路径），之后工作区切换 / tasks worker / Web worker 传递的都是这个绝对路径。用例：A 有相对 `-Config`，切到同样放了一个同名文件的不可信项目 B，生效的仍是 A 的文件 |
| 修复 | **执行器报告的成功也会被文本分类覆盖**：`Set-OcLastToolStatus -Ok $true` 以前不标记「已报告」，agent 循环于是对所有成功结果再跑一遍文本分类——一条**执行成功**但输出里带 `Permission denied by user for tool 'read'.` 的命令（例如搜索日志、打印测试夹具）会被标成 `ok=false` / `PERMISSION_DENIED`。现在状态带 `reported` 标记：执行器报告过的（成功或失败）一律优先，只有没报告的（并行批次、回放历史、插件）才回退到锚定分类。用例：`-Json` 下让模型真的跑一条打印该句子的 `bash`，事件必须是 `ok=true`；对照组 `-ReadOnly` 下同一个调用必须是 `ok=false` + `PERMISSION_DENIED` |
| 修复 | **`Publish-OcInstallDirectory` 接受「文件」当暂存目录**：`Test-Path` 对文件也为真，于是 `Directory.Move(文件, 目标)` 会把这个文件挪到安装目录路径上（.NET 允许）。现在要求暂存路径必须是目录，否则按「暂存目录缺失」拒绝且不动目标 |
| 测试 | 新增 `install-core.ps1`（无依赖，可直接单测）与用例：四种目录状态、备份用户内容判定、成功发布、暂存缺失、**第二次重命名失败后旧安装被放回**、第一次重命名被占用文件挡住、**被短暂占用的重命名会自动重试**；端到端用例：未标记目录默认拒绝 + 目录不变、`-Force` 安装并把内容留在备份里、标记安装升级不产生多余备份与残留暂存；`bash` 输出 200 条 `Write-Host` + 50 条 `Write-Error` **跨轮询周期不丢不重**、持续刷屏的命令仍然按 deadline 超时；相对 `-Config` 的身份保持（含「B 没有同名文件」也必须继承）。合计 156 PowerShell（5.1 与 7）+ 19 前端 |

本轮**修好的自伤**：让 `Initialize-OcConfig` 记录来源路径，等于它会**原地修改调用方传进来的 options 哈希表**——测试里「保存 options、finally 还原」的写法因此还原的是被改过的对象，把「显式 `-Config` 传播」用例留下的一个**已被删除的文件路径**带给了后面的并行子任务 worker，让 `agent: parallel tasks` 稳定失败。测试改为保存 / 还原**值**（`Get-OcConfigSourcePath`），并在用例里写清原因。

本轮**未做**（报告归为路线图，非已确认缺陷）：把 Web API worker 换成预热 RunspacePool、企业 profile / GPO 策略锁、`webfetch` SSRF 拦截与 DLP 脱敏管道、Web 启动令牌（仍按你此前选择保留）。

### 第十轮迭代（2026-12-07）

依据第四轮复审（`topt_review_round4_20261207_v2.html`，审查范围 `c7cc9b9` → `14671ae`）逐条复核后修复。报告先确认上一轮三项都已修（含把「第二次发布移动失败」补成真实失败测试），再指出同一策略在不同执行路径上的三处不一致：

| 类型 | 内容 |
|---|---|
| 安全 | **并行预检与顺序执行用的不是同一套鉴权**：顺序路径已经遍历全部敏感资源，并行预检却调用单数的 `Get-OcToolSensitiveResource`（返回资源列表第一项，也就是**请求名**），而且用的是 `Get-OcToolPermissionResource` 而不是工具自己的 `-Resource`（glob / grep 是按 pattern 鉴权的）。于是 `alias\.env` → `linktarget-dir\.env`、只 deny 真实名字时：顺序 read 被拒，同一回合 2–4 个只读调用的并行批次却带着 `-SkipPermission` 把文件读走。现在只有一个计划（`Get-OcToolPermissionPlan`）产出「动作 + 展示资源 + 全部敏感资源 + 取最严后的决定」，**顺序执行与并行预检都用它**，任何一个资源不是 allow 就整批退回串行。用例：junction 指向项目内另一个目录（不需要符号链接权限），只 deny 解析后的名字 → 并行批次必须返回空（退回串行）、串行必须拒绝且不泄漏内容；把规则改成显式 allow 后同一批次必须真的并行跑起来（证明拒绝来自鉴权而不是参数形状） |
| 数据丢失 | **备份只比顶层名字，用户文件藏在 `src\` 里就照删**：`Test-InstallBackupHasUserContent` 只枚举一层，而 `src` 在发行名单里，所以带标记的升级会把 `src\custom-notes.txt`（或改过的 `README.md`）连同备份一起删掉。现在安装时把**完整清单**写进安装标记（`.topt-install.json` 的 `manifest`：相对路径 + SHA256；重解析点标成 `reparse-point` 且**不跟着哈希**），升级时把备份与**它自己携带的清单**逐文件比对：多出文件、内容变了都保留备份，提示里点名具体文件（实测 `README.md, src\custom-notes.txt`）；旧版本的目录没有清单、无法证明，**也保留**并说明原因（实测「the previous install recorded no file manifest...」）；枚举或哈希失败按「有用户内容」处理，绝不静默当作纯发行版。用例：`src\` 里加文件、改 `src\Util.ps1`、无清单的旧标记三种情况都必须保留且理由正确 |
| 状态契约 | **子 runspace 的真实失败被外层补成成功**：`bash` 的命令在子 runspace 里 `throw` 时，`Invoke-OcPowerShellCommand` 只把 `[error] ...` 拼进正文并正常返回，外层 `Invoke-OcTool` 于是无条件 `Ok=true`，agent 尊重的正是这个错误的成功。现在执行器按 `InvocationStateInfo.State -eq 'Failed'`（`EndInvoke` 抛异常同样落到这里）自己报 `ok=false` / `TOOL_ERROR`，外层**只在没人报告过状态时**才补成功；非终止 `Write-Error` 保持成功语义（部分成功）。顺带让嵌套调用**透明**：子代理内部 read/grep 的状态不再覆盖外层 `task` 的结果，只有子代理整体失败才由 `task` 报错。用例：`-Json` 下让模型真的跑 `throw "probe failure"` 的 bash → `ok=false` + `TOOL_ERROR` 且错误正文仍在；打印精确拒绝句的成功命令仍 `ok=true`；`-ReadOnly` 拒绝仍 `PERMISSION_DENIED` |
| 可靠性 | **「源不见了」不等于「移动成功」**：`Move-OcInstallDirectory` 现在要求目标存在，并且（发布那一步）目标带安装标记才算成功；不成立就把目标挪到 `<备份>-rejected`、把旧安装放回，并把路径写进错误信息（什么都不删） |
| 修复 | **无显式 `-Config` 的初始化会留下上一个项目的来源**：同一 runspace 先初始化 A（带显式配置）再初始化 B（`Config = $null`），生效配置已不含 A，`Get-OcConfigSourcePath` 却还返回 A 的文件，会让后续 worker 继承错文件。现在来源在初始化**成功提交时**统一记录（`Set-OcConfigSource -Path $explicitConfig`），没有显式配置就清空；初始化**失败不会**提前覆盖旧来源。用例：连续两次初始化（第二次无配置）后来源必须为空；`-Config` 指向不存在的文件时初始化必须抛错且来源不变 |
| 测试 | 新增 1 个用例（并行批次鉴权一致性），并在已有用例里补：清单 / 递归备份证明（`src\` 内文件、改过的文件、无清单的旧安装、非目录路径、清单不含标记自身）、**注入式恢复失败**（`Publish-OcInstallDirectory -Mover`：第二步成功、后续失败 → `ok=false`、`restored=false`、备份仍在且错误信息含路径；「移动成功但无法证明」→ 目标被移到 `-rejected`、旧安装放回）、来源清空与失败不覆盖。合计 **157 PowerShell**（5.1 与 7）+ 19 前端 |

本轮**未做**（报告归为路线图或测试建议，非已确认缺陷）：调用级 `ToolResult`（现以「报告优先 + 嵌套透明」达到同等效果，共享 last-status 仍是已知边界）、原生子进程退出码检查、`patch` 的「第二次提交失败但回滚成功 / 回滚也失败」两个注入用例（目前回滚失败分支只有代码审查与既有的真实写失败用例覆盖）、Web 预热 RunspacePool、企业 profile / GPO、`webfetch` SSRF 拦截、Web 启动令牌（仍按你此前选择保留）。

### 第十三轮迭代（2026-12-07）

固定版本闭环复审（`topt_system_recheck_ab2e34a_20261207.html`，基线 `44c4c9a` → 当前 `ab2e34a`）确认原 27 项中 15 项已修、3 项部分修复、9 项延期，并新增 7 项回归/测试/状态缺口（N01–N07）。本轮先把 3 项「修复未闭环」与 7 项新增全部收掉；延期项如实留在下面。

| ID | 内容 |
|---|---|
| F02-R（P1） | **自动发现的技能/命令根目录本身可以把信任边界搬到外面**：`Read-OcContextFile` 比较的是「文件 vs 它被发现的根」，把 `project\.opencode\skills`（或 `.opencode` 祖先、`.opencode\commands`）换成指向外部目录的 Junction 后，文件与根**一起**解析到外部，比较为真（原用例只链接了根里的子目录）。新增 `Test-OcContextRoot`：发现根记录 `Path + Source + AuthorityRoot`，项目自动根对**稳定的项目目录**校验、全局根对数据目录校验、用户显式 `skills.paths` 不校验（那是用户自己的选择）；技能条目另存 `authorityRoot`，加载时再校验一次；命令根同样处理 |
| F06-R（P1） | **parallel tasks worker 不加载插件，仍绕过 read 拦截**：worker 是全新 runspace，只 `Initialize-OcTools`，`$script:PluginHooks` 为空，父插件拒 read 却被 tasks 绕过。新增 `Initialize-OcHostTools`（builtin tools → plugins → 可选 MCP），tasks worker、CLI 主机、并行工具 worker、Web 回合四处统一使用（CLI 的 MCP 启动时机保持不变） |
| F08-R（P1） | **取消清理仍可打到新回合，前端也不过过滤旧 turn 事件**：取消在 `Stop()` **之后**才读 `$State.TurnId`，而 Stop 会让回合 finally 解锁，B 可在清理前启动；于是取消清掉 B 的提问/审批、以 B 的 id 发 `done` 并无条件解锁。现在取消逻辑抽成 `Invoke-OcWebCancelTurn`（可单测）：进入时先快照 turnId / PowerShell / 提问与审批 id，清理只动快照内的记录（条目保留，阻塞中的 handler 仍能读到状态），事件只带快照 id，只有 `State.TurnId` 仍等于快照时才解锁；`/api/chat` 返回 `turnId`、`/api/state` 暴露 `turnId`；前端新增 `turngate.js` 单点规则（当前回合运行中丢弃别的回合事件，空闲时才采纳新 id），取消失败也不再静默吞掉 |
| N01（P2） | **别名检查误用于非文件资源**：只要参数里有 `path` 就把别名按工具自身动作判定，于是 grep 的 pattern、git 的 action 被路径规则污染（`src=deny` 会连 `pattern=src` 一起拒；`git diff -- path` 由 allow 变 ask）。注册表现在显式声明 `-PathResource`（read/write/edit/list/lint），只有文件资源才做别名展开 |
| N02（P2） | **lint 全部跳过仍报 clean**：`Count=0` 时提前返回「no problems」，`Skipped` 提示永不显示。现在返回 `Analyzed/Skipped/Candidates` 并分四种输出：真有问题、部分跳过、**nothing was analyzed**（显式目标被拒或整目录跳过）、真正干净（`no problems in N file(s)`） |
| N03（P3） | **全量/增量 Markdown 不再共享规范化与围栏规则**：`renderMarkdown` 去 NUL / 归一 CRLF，而 `stableBoundary`、`renderMarkdownIncremental` 用**原文**算偏移；围栏判定也各写一份（`` ```bad`info `` 被增量侧当 opener）。现在统一 `normalizeMarkdownText` + `classifyFenceLine`，三个入口共用；前端新增「逐前缀」属性测试（7 类文档、每个长度都必须全量 == 增量） |
| N04（P2） | **handler 抛错时 OnToolAfter 不再调用**：catch 里的 `return` 早于 hook，做审计/统计的插件丢失每次失败调用的结束记录。现在失败也走完整收尾（限长 → 提示 → after 恰好一次，且带失败结果），hook 自己抛错也不会覆盖工具结果 |
| N05（P3） | **递归字段剥离误删名为 auth/env 的模型条目**：`models` 是 modelId→定义 的映射，键是名字不是字段。剥离改为 schema 感知（映射节点保留键、定义节点才剥字段），并且深度超过上限时**整体丢弃**（fail closed），不再原样返回 |
| N06（P2） | **测试 catch-all 吞掉断言失败**（我上一轮新增的符号链接用例）：平台准备放 try，断言移到外面，权限不足时显式 SKIP；全文件同类构造已复查 |
| N07（P2） | **回合异常时 `Get-OcTurnStatus` 仍是 running 或上次 completed**：回合入口先置 running，前置（配置/会话/模型）失败、循环内异常（如 provider 401）、`Invoke-OcRun` 前置失败全部记录 error 并保留原异常；退出码语义不变 |

**文档校准**（复审指出的表述歧义，已改正）：F18 新增的是 `New-OcProviderError`（原 `New-OcHttpError` 仍在，负责构造传输异常）；递归剥离的深度上限现在是 fail closed，不再写「任意深度」；`Undo-OcAllSnapshots` 返回的是汇总（恢复数 + 失败路径 + 原因），不是逐项明细；F05 现在用 `Get-OcAgentToolPolicy` 的 `Restricted` 标志（不是「空数组判断」——PowerShell 管道会把 `return @()` 变成 `$null`）。

**本轮测试**：新增/扩展 PowerShell 用例——发现根 Junction（skills / commands / `.opencode` 祖先三条路径 + 用户显式路径仍可用 + `Test-OcContextRoot` 单点判定）、tasks worker 的插件门禁（拦截生效 + 去掉插件后同一批能读到内容的对照）、取消的快照语义（假 PowerShell 的 `Stop` 在停止期间启动 B：B 的审批保留、B 仍 busy、事件仍属 A、命名 A 的取消 409、空闲取消无害）、非文件资源的授权一致性（grep/glob pattern 与 git action 带不带 path 结论一致，文件资源仍按别名 deny）、lint 四种输出、after hook 恰好一次（失败与成功各一）、模型名 auth/env 的命名空间（未受信剥离字段 / 信任后保留）、回合错误状态（模型解析失败与 provider 401）。前端新增：逐前缀等价性、共享规范化与围栏分类、turngate 陈旧事件规则。合计 **178 PowerShell**（5.1 与 7）+ **24 前端**。

**仍未修（延期，如实保留，未算作新增）**：F09（运行中会话变更的串行化与版本校验）、F11（跨 runspace/进程持久化事务）、F14（摘要链与 fallback 事实、单回合预算）、F16（模型流的完成标志与可停止读取）、F17（SSE/MCP/请求体的分层预算）、F19（MCP isError 与 git 退出状态的结构化上报 + 持久化重放）、F20（MCP HTTP id 关联与 stdio 超时悬挂读）、F21（MCP 名称碰撞与重启差量注销）、F23（刷新时审批卡与历史重建竞态）、R01–R07（导出/undo TOCTOU、安装枚举与 Junction、取消传播、原子替换故障矩阵、保留边界与 profile、schema 诊断、前端断线恢复）。这些需要协调器/事务层/协议层，不与安全补丁混在一个提交。

### 第十二轮迭代（2026-12-07）

固定版本系统审查（`topt_system_audit_44c4c9a_20261207.html`，审查提交 `44c4c9a`）列出 27 项发现（8 P1 / 16 P2 / 3 P3）。逐条复核后分成「本轮修复」与「明确留待下一轮」，不再只报「剩三项」：

| ID | 内容 |
|---|---|
| F01（P1） | **不可信项目仍可用 provider 别名选端点与凭据**：剥离只查顶层 `baseURL/apiKey/apiKeyEnv/headers/host/profile/tokenEnv/auth`，而归一化器还会读 `settings.baseURL`、`options.baseURL/apiKey` 与 `env`（凭据环境变量名）。现在对 provider 定义做**递归**字段剥离（同一份字段名单，任意深度、任意别名位置都删，并记录到 skipped 警告），`providers.<id>.models.<m>.headers` 也在同一条路径上 |
| F02（P1） | **技能与自定义命令读取绕过自动上下文边界**：`skills.paths` 未剥离（可指向仓库外任意目录），`SKILL.md` / 命令 md 既不校验项目边界也不查敏感文件，而它们的内容（含首行 description）会自动进 prompt。新增 `Read-OcContextFile`（**真实目标必须留在被扫描的根目录内** + 敏感文件跳过 + 解析失败 fail closed），指令文件、技能、自定义命令三处统一使用；不可信项目配置里的 `skills.paths` 被剥离（项目自身的 `.opencode/.claude` 技能目录仍然默认发现） |
| F03（P1） | **递归 grep/lint 只看根目录**：`Get-OcProjectFiles` 枚举出项目树，但**文件符号链接指向项目外**时，fallback grep（Select-String）与 lint（Read-OcTextFile / PSScriptAnalyzer）都不再逐文件校验。新增 `Test-OcFileWithinRoot`（解析链接后必须仍在根内），rg 与 fallback 两条 grep 路径、lint 的语法检查与 PSScriptAnalyzer 路径、glob 的枚举全部使用；跳过的文件只计入「skipped」数字，**不把被拒绝的文件名或错误正文输出给模型** |
| F04（P1） | **普通文件的定向 deny 可被路径写法绕过**：资源身份就是 `Arguments.path` 原文，`./protected.txt`、`sub/../protected.txt`、别名链接都不会命中同一条 deny（而真正读的是同一个文件）；patch 会规范化、单文件不会，两条路径不一致。新增 `Get-OcPathResourceAliases`（原文 + 项目相对规范路径 + 解析后的真实目标），鉴权计划把这些别名一并按工具自身动作判定，patch 的逐文件检查同样展开别名 |
| F05（P1） | **主代理工具白名单只在描述里生效**：`Get-OcToolDefinitions` 按 `agent.tools` 过滤给模型看的清单，执行时却只查全局注册表，模型返回一个「没给它的」已注册工具照样能跑；`tools = @()`（显式空数组）还被真值判断当成「不限制」。新增 `Get-OcAgentToolPolicy`（`Restricted = $false` 才是默认全量，`Restricted = $true` + 空 `Tools` ＝零工具），`Invoke-OcTool` 执行前强制校验并返回明确的「not available in this agent」。**为什么用显式标志而不是空数组判断**：PowerShell 的管道会把 `return @()` 展开成「无输出」，赋给变量后读作 `$null`——正是「零工具」会静默变成「不限制」。本轮的回归测试还发现空列表这条路径曾经就是这样漏过去的（见下方「本轮小补丁」） |
| F06（P1） | **插件工具与拦截钩子在 Web/task 路径缺失**：钩子只在 CLI 主回合调用，Web 回合（新 runspace，连 `Initialize-OcPlugins` 都没调）与顺序子代理都绕过，做审批/脱敏的插件被 task/web 绕开。钩子移进**统一的 `Invoke-OcTool`**（before 门禁 + after 观察，每条路径恰好一次），Web 回合按同一可信配置初始化插件；CLI 主循环里的重复调用已删除 |
| F07（P1） | **`-ReadOnly` 没覆盖命令侧写入**：`/init` 会建 AGENTS.md、`/undo` 会恢复文件、`/commit` 会 `git add -A`，都不看只读状态（Web 端同样）。新增 `Assert-OcWritesAllowed`（调用方传自己知道的只读标志：CLI 用 `$script:PermissionOptions.ReadOnly`、Web 用 `$State.ReadOnly`），CLI 三个命令、Web 的 `init/commit/undo` 分支、以及仅 `-ReadOnly` 下的项目内写入全部拒绝；导出（写 data 目录）保持既有例外 |
| F08（P1） | **SSE 消费者会把旧 done 写回 busy**：任何连接消费到 `done` 就把 `State.Busy=false`，慢客户端消费上一轮 done 即可解开新一轮的锁，第三次 chat 得以通过 BusyLock。现在**消费者只观察**，Busy 由回合执行器与取消路径独占；新增 `turnId`（每个回合一个，随事件下发，前端记住并随 `cancel` 回传），回合自己的 `finally` 只在 `TurnId` 仍属于自己时解锁，取消旧回合的请求返回 409 而不影响当前回合 |
| F10（P2） | **Web 回合初始化异常会永久 busy**：Busy=true 之后 Import-Module / InitializeConfig / InitializeSession / 事件与 MCP 准备都在 try 之外，配置被删坏时 worker 直接退出，没有 busy=false 也没有 done。现在**整个 worker 都在 try/catch/finally 内**，失败也发 error + done 并解锁（可修复后重试） |
| F12（P2） | **单文件 write/edit 仍原地截断**：只有 patch 用原子写，I/O 失败或进程被杀会留下半个文件。write/edit（以及 patch 的回滚）统一走 `Write-OcTextFileAtomic`（保留编码/BOM，`File.Replace` 保留目标属主与 ACL） |
| F13（P2） | **undo 恢复失败仍宣称成功**：`Copy-Item`/`Remove-Item` 没有 Stop、也不校验结果，Web 新 runspace 的 Continue 语义下会继续执行：快照被弹出并保存，API 仍返回 Restored；`UndoAll` 还把异常吞成 0。现在恢复显式 `-ErrorAction Stop` + **逐字节比对**目标与快照，失败就抛错**并保留快照**；`Undo-OcAllSnapshots` 返回逐项结果（恢复数 + 失败路径 + 原因），CLI 与 Web 都如实报告 |
| F15（P2） | **达到 maxSteps 仍返回成功退出码**：回合在上限时只发 error 事件并返回空串，`Invoke-OcRun` 于是发 result 并 `return 0`。新增回合状态（`running/completed/limit/cancelled/error`，每条退出路径都写），`-Run` 映射为：completed → 0、cancel → 3、limit → 2、其他失败 → 1，并在 JSON 里带上 `status` |
| F18（P2） | **HTTP 错误被转成字符串后丢掉 StatusCode**：adapters 的最终 catch 直接 `throw <格式化字符串>`，`Exception.Data['StatusCode']` 与异常类型一起丢失，Databricks 外层「401 → 强制刷新 token」因此永不触发；取消识别也退化成文字匹配。新增 `New-OcHttpError`：保留可读消息，同时把原异常作为 InnerException 并把 `Data`（StatusCode/RetryAfter）复制过去；取消判定改为**先看类型**（`OperationCanceledException`），只保留框架自身的窄文本形状 |
| F22（P2） | **中文输入法确认 Enter 会误发送**：keydown 只看 `Enter && !shiftKey`。现在跟踪 compositionstart/end 并检查 `event.isComposing`（兼容旧浏览器的 keyCode 229），组合输入期间的 Enter 不发送、不清空 |
| F24（P3） | **plain-text HTTP 错误正文二次读取失败**：真实 `Response` 的 body 只能读一次（先 `json()` 再 `text()` 必然为空）。`parseError` 改为**只读一次 text**，再尝试 `JSON.parse`，并限制错误正文长度 |
| F25（P3） | **Markdown 占位符可伪造 / 长闭合围栏多渲染一个字符**：`\u0000CODE<n>\u0000` 可以由模型文本伪造（`codes[9]` 未定义直接抛 TypeError）；闭合围栏要求与开头**等长**（正则 `\1`），四个反引号关三个会被吞进正文。现在输入先去掉 NUL（占位符不可伪造）并对索引做边界兜底；围栏抽取改为与 `stableBoundary` **同一套规则**的状态机（闭合围栏可以更长、不能更短、未闭合延伸到结尾） |
| F26（P3） | **UTF-32 被当文本却按 UTF-16/GBK 解码**：Binary 检测接受 `FF FE 00 00` 与 `00 00 FE FF` 为文本，解码器却没有 UTF-32 分支（LE 会先撞上 UTF-16 分支，整篇变成 NUL-字符对）。现在在 UTF-16 之前识别 UTF-32LE/BE 并保留 BOM（写入时会写回 BOM，往返不损坏） |
| F27（P2） | **Web 端 MCP 工具会在第一次取 definitions 时被清空**：Web 回合先 `Initialize-OcMcpServers`（在 `$script:Tools` 还没建起来时注册），随后 AgentTurn 的 `GetToolDefinitions` 触发 `Initialize-OcTools` → 重建注册表 → 所有 `mcp__` 工具消失。Web 回合改为**统一顺序**：builtin tools → plugins → MCP（CLI 与 workspace 本来就是这个顺序，现已统一） |

**本轮回归测试发现的后续小补丁**（给上面这些修复写用例时，又抓到三处同样属于「安全承诺没兑现」的问题，一并修掉）：

| 位置 | 问题 |
|---|---|
| `src/Core/Tools.ps1` | **`tools = @()` 实际等于「不限制」**：`Get-OcAgentAllowedTools` 用 `return @($agent.tools)` 返回空列表，PowerShell 管道把它展开成「无输出」，调用方读到 `$null`——而 `$null` 正是「默认全量」的意思，于是显式声明零工具的 agent 反而拿到全部工具。改为显式策略对象 `Get-OcAgentToolPolicy`（`Restricted` 标志区分「没有清单」与「空清单」），definitions 与执行器两处都按标志判断；`Get-OcAgentAllowedTools` 保留为只读视图 |
| `src/UI/Commands.ps1` | **`-ReadOnly` 只拦住 `/undo <文件>`，`/undo all` 照样恢复**：`/undo all` 分支没走 `Assert-OcWritesAllowed`。现在两个分支都拦；用例验证只读下快照保留、文件内容不变，去掉标志后同一个命令正常恢复 |
| `src/Core/WebServer.ps1` | **Web 回合在配置阶段失败仍然不会推送 `done`**：事件 sink 原先装在 `Initialize-OcConfig` 之后，配置损坏或项目目录不存在时，catch/finally 里的事件没有出口，浏览器只能等下一次状态刷新。现在 sink 紧跟 `Import-Module` 安装，任何后续失败都会推 `error` + `done` 并解锁（用例用一个不存在的项目目录验证：Busy 归零、两类事件都到、runspace 回收） |

**本轮的测试**（新增/扩展 PowerShell 用例）：provider 别名与 `auth/tokenEnv` 的递归剥离（值级断言，信任后逐字段回读）、技能/命令/指令三条上下文读取路径（junction 出项目、敏感目标、符号链接可用时）、grep/glob/lint 的逐文件目标校验（junction 逃逸不被读取、项目内文件仍正常）、资源别名（原文 + `sub\..` + junction + 绝对路径全部命中同一条 deny，read 与 patch 都拒绝）、白名单策略与执行器强制（含空列表）、插件门禁、只读拒绝 `/init`（抛错）与 `/commit`（`Invoke-OcCommitCommand` 门禁）与 `/undo all`（快照保留）与 Web 三个命令、回合状态与退出码（limit → 2、completed → 0、模型失败 → 1）、typed HTTP 错误（401 保留 StatusCode/原异常、不被判定为可重试）、UTF-32 LE/BE 往返、Web 回合初始化失败仍解锁、原子写与 undo 失败保留快照。前端用例新增：伪造占位符不抛、长闭合围栏与嵌套围栏（全量渲染与增量渲染一致）。合计 **171 PowerShell**（5.1 与 7）+ **21 前端**。

**明确留待下一轮**（本轮**未改**，报告中列为路线图/需要更大重构）：F09（Web 运行中会话变更的串行化与 version 校验：需要协调器 + sessionVersion + 前端身份校验）、F11（配置/记忆/会话持久化的跨 runspace/跨进程锁与损坏数据隔离）、F14（摘要链保留旧摘要、fallback 事实持久化、单回合预算错误语义）、F16（SSE 终止标志与不完整流：需要可停止的读取器与 `started/completed` 状态机）、F17（分层字节预算与并发上限）、F19 的持久化重放部分（调用级 ToolResult 落到会话记录）、F20（MCP HTTP 关联校验与 stdio 悬挂读）、F21（MCP 名称碰撞编码与 Stop/Restart 差量注销）、F23（刷新时审批卡与历史重建的竞态）、R01–R07（导出/undo 路径的 TOCTOU、安装目标枚举与根目录链接、取消传播与 worker 回收、原子替换故障矩阵、保留边界与企业安全 profile、输入 schema 诊断、前端断线恢复）。这些都需要新的协调器/事务/协议层，不适合和安全补丁混在一个提交里。

### 第十一轮迭代（2026-12-07）

依据第五轮复审（`topt_review_round5_20261207.html`，审查范围 `14671ae` → `751c54e`）逐条复核后修复：

| 类型 | 内容 |
|---|---|
| 数据丢失（fail closed） | **清单扫描失败会被当成「干净」**：`Get-ChildItem -Recurse ... -ErrorAction SilentlyContinue` 会静默跳过读不到的子树，函数只返回哈希字典（没有 `complete`/`problems`），比较时又只遍历实际扫描到的键——于是「被跳过的子树里藏着用户文件」可以返回空理由并触发递归删除；两个 `unreadable` 哨兵相等也被当成「没变化」。现在 `Get-OcInstallManifest` 改成显式遍历（不跟随重解析点、**目录也记录**），返回 `files` / `complete` / `problems`；`Get-InstallBackupKeepReason` 只要扫描不完整、有重解析点、有 `unreadable` 条目、或清单里列出的文件不见了，就一律保留备份并说明原因；安装时若暂存目录的清单不完整**直接拒绝安装**（绝不写一个残缺清单上线）。用例：注入只返回部分结果的扫描器（`-Scanner`）→ 保留且理由点名读不到的路径；双方 `unreadable` 不算证明；新增空目录、目录联接、缺失条目都保留。**兼容说明**：旧版本写的清单没有目录条目，这类清单只比较文件（目录条目忽略），所以升级这样的安装不会被误报，代价是「旧清单 + 用户新建的空目录」这一种情况检测不到（从本轮起写入的清单包含目录，已用 v3 标记的 `manifestComplete` 区分） |
| 状态契约 | **并行 `tasks` 的子任务失败会变成整批成功**：worker 只返回字符串，子代理在自己的 runspace 里设的失败状态随 runspace 一起丢弃，父进程只取正文、从不设置状态，外层于是补上 `ok=true`。现在 worker 返回结构化的 `ok`/`errorCode`/`text`（子代理的**每条**退出路径都会报告状态：未知 agent、嵌套上限、步数上限、异常、成功），父进程按明确策略汇总：**全部失败 → `ok=false` / `TOOL_ERROR`**，**部分失败 → `ok=true`** 并在正文加一行 `[N of M task(s) failed]`、把失败项标题写成 `### <描述> [failed: <错误码>]`（该策略已写进 README 作为契约）。用例：全失败（未知 agent，不依赖模型）+ 部分失败（一成一败）+ 顺序 `task` 同样失败 |
| 可靠性 | **`tasks` 边校验边启动会泄漏 runspace**：参数校验留在启动循环里，第二项缺 `prompt` 时第一项已经跑起来，抛异常后不会进入 EndInvoke/Dispose。现在**先校验全部任务**再启动，启动与回收整体放进 `try/finally`（启动途中失败也会回收已启动的 runspace） |
| 测试 | 新增 2 个用例（逐项状态与预检不启动 worker），并在清单用例里补反例：部分扫描、双方 `unreadable`、目录联接、新增空目录、清单缺条目、非目录；嵌套透明性用「外层成功 + 内层被拒」与「外层失败 + 内层成功（400 不可重试，`mock-bad-request`）」覆盖；预检用例用 mock 请求日志证明**没有任何 worker 到达模型**。合计 **159 PowerShell**（5.1 与 7）+ 19 前端 |
| 文档 | 修掉安全章节里两条被拼在一起的列表项；把并行说明从「不涉及敏感文件」改为「鉴权结果是 allow（`ask`/`deny` 才退回串行）」——显式 `allow` 的敏感资源本来就会并行；清单的说明在 fail-closed 修好后才重新写回「扫描不完整不误删」 |
| 兼容 | **从 PowerShell 7 里 `Start-Process powershell -File install.ps1` 装不上**（本轮跑 PS 7 测试时发现）：子进程继承 PS 7 的 `PSModulePath`，5.1 无法自动加载 `Microsoft.PowerShell.Utility`，`Get-FileHash` 报 “not recognized”，清单扫描因此整体失败（fail closed 让它变成拒绝安装，而不是静默放行）。清单哈希改用 `System.Security.Cryptography.SHA256` 直接算（哈希格式与 `Get-FileHash` 逐字符一致，实测对比过），不再依赖模块自动加载 |

## 与 opencode 的关系

本项目参考了 opencode 的产品能力与配置字段（`providers`、`models`、`permission`、`mcp`、`agents` 等），但代码是独立的 PowerShell 实现：

- 不执行 opencode 的 JS/TS 代码
- 不支持 opencode 的 npm 插件包与 `package` 运行时
- `providers.<id>.package` 仅用于推断协议类型
- 仅实现 opencode.json 的一个实用子集，未知字段会被忽略
