# topt

用**纯 Windows PowerShell** 重构的编码 agent，参考 [opencode](https://github.com/anomalyco/opencode) 的能力模型与配置习惯，但**不调用 opencode.exe，也不依赖 node/npm**。

> 非官方项目，与 opencode 团队无隶属关系。
>
> **定位**：零额外 agent 运行时、便于审计与 Windows 环境纳管，提供只读模式与权限审批，适用于**受控开发环境**。它**不宣称**自动满足所在单位的 GPO / 应用控制策略，不宣称沙箱化恶意代码，不宣称同机零信任，也不宣称绝对无数据外发；风险取舍与威胁模型见 [安全](docs/security.md)，逐项状态见 [修复记录](docs/repair-log.md)。

## 特性

| 能力 | 说明 |
|---|---|
| 直接运行 | `powershell -File .\True_Opencode_Powershell_Terminal.ps1`，无需安装、无需包装 exe |
| 一键安装 | `irm https://raw.githubusercontent.com/kahnzhang143/topt/main/install-online.ps1 \| iex` 一条命令装到 `%LOCALAPPDATA%\topt`，生成 `topt` 启动器并加入 PATH |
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
# 方式零：一条命令安装（不用先下载仓库）
irm https://raw.githubusercontent.com/kahnzhang143/topt/main/install-online.ps1 | iex

cd C:\path\to\True_Opencode_Powershell_Terminal

# 方式一：直接运行
.\True_Opencode_Powershell_Terminal.ps1

# 方式二：执行策略受限时
powershell -NoProfile -ExecutionPolicy Bypass -File .\True_Opencode_Powershell_Terminal.ps1

# 方式三：装到 %LOCALAPPDATA%\topt，生成 topt 启动器并加入 PATH（-NoAddToPath 可跳过 PATH）
.\install.ps1
topt

# 方式四：网页端（同样复用 CLI 的内核）
topt -Web                 # http://127.0.0.1:7788/
topt -Web -WebPort 8080   # 换端口
```

`install.ps1` 只复制运行文件；配置、会话、记忆仍在 `%USERPROFILE%\.topt`，卸载用 `.\install.ps1 -Uninstall`。装完**新开一个终端**，`topt` 就能直接用。

「方式零」是从 GitHub 取 `main` 分支的当前代码，解压后在本机跑 `install.ps1` —— 想先审代码就先自己下载压缩包、解开、看过 `install.ps1` 再运行（`install.ps1` 没法直接 `irm | iex`，它要复制自己旁边的项目文件）。

## 文档

详细的主题文档都在 `docs/` 下；README 只保留特性、环境要求、快速开始、Web 界面与 Provider 向导。

| 文档 | 内容 |
|---|---|
| [`docs/configuration.md`](docs/configuration.md) | Provider 配置（优先级、内置模板、自定义服务商）与 Databricks CLI 授权 |
| [`docs/workspace.md`](docs/workspace.md) | 工作区切换，以及项目与运行时目录结构 |
| [`docs/commands.md`](docs/commands.md) | 交互命令与输入技巧 |
| [`docs/tools.md`](docs/tools.md) | 内置工具、输出上限与高级选项 |
| [`docs/permissions.md`](docs/permissions.md) | allow / ask / deny 规则与只读模式 |
| [`docs/sessions.md`](docs/sessions.md) | 会话、撤销、上下文压缩与导出 |
| [`docs/subagents.md`](docs/subagents.md) | `task` / `tasks` 只读子代理 |
| [`docs/mcp.md`](docs/mcp.md) | MCP（stdio 与 Streamable HTTP） |
| [`docs/extensions.md`](docs/extensions.md) | 插件、Skill 与自定义命令 |
| [`docs/memory.md`](docs/memory.md) | 记忆与 AGENTS.md 指令 |
| [`docs/security.md`](docs/security.md) | 信任边界、敏感文件、链接解析与安装保护 |
| [`docs/testing.md`](docs/testing.md) | 测试覆盖与运行方式 |
| [`docs/troubleshooting.md`](docs/troubleshooting.md) | 已知限制与故障排查 |
| [`docs/repair-log.md`](docs/repair-log.md) | 历次代码审查与逐轮修复记录，含「已修 / 已知未修 / 有意接受 / 可选增强」四种状态 |

## Web 界面

`topt -Web` 会在本地启动一个 HttpListener 服务（只绑定 `127.0.0.1`），浏览器打开即可使用同一套内核：配置、会话、工具、权限规则全部共享，CLI 和 Web 可以交替使用。

| 能力 | 说明 |
|---|---|
| 流式输出 | SSE 实时推送模型文本与思考过程，支持按步骤堆叠多条回答；文本按**已确定的 Markdown 边界增量渲染**，长回答不会每次 token 都整体重排 |
| Markdown | 标题、有序/无序/嵌套列表、任务列表、表格、引用、行内代码、代码块（带自研语法高亮与复制按钮） |
| 工具调用 | 每个工具一张可折叠卡片，**默认收起**，点开看细节；用调用 id 精确配对，`edit` / `write` / `patch` 显示彩色 diff（可切换**并排视图**），其余显示输出，均可复制；执行失败会自动展开。**连续的工具调用折叠成一行**「工具调用 N 次」，其中只要有一个失败，这一行标红**且保持展开**（包括被收进来的第一张卡片就已经失败的情况）；一个回合里被正文隔开的每一组都会各自按规则收起 |
| 长会话 | 历史**按页渲染**（默认最近 20 个回合），更早的回合点一下再加载——是**往前插入**而不是重排整段，所以正在流式输出的回合、未答的卡片和滚动位置都不会丢；回合序号是绝对的，重发/编辑回退仍然指向正确的回合 |
| 活动指示 | 顶栏显示当前阶段（等待响应 / 生成中 / 正在调用某工具）与**已用秒数**，运行中的工具卡片同步计时，长时间等待不会看起来像卡死 |
| 提问 | 模型调用 `question` 时弹出选择卡片，点选项或自行输入后回车提交；页面刷新会自动恢复未答的卡片 |
| 权限 | 默认自动批准（等同 `-Yes`）；打开「高级 → Web 端弹卡片确认」后，每个需要授权的动作弹卡片：允许一次 / 本会话始终允许 / 拒绝，`bash` 还可顺手改命令；页面刷新同样会恢复未答的卡片 |
| 用量 | 每个回合的脚注显示**该回合**的模型、上下文占用、耗时、输入/输出与**缓存命中率**；鼠标悬停看缓存读取 / 缓存写入 / 提示 tokens / 响应步数（多步工具调用会合并）。这些数字随会话保存，重新打开或刷新后依然正确。顶栏显示**会话累计**，点开看完整明细 |
| 会话 | 侧栏搜索、重命名、删除（方向键可浏览）；切换会话会重放历史（含工具调用）；空会话页给出最近会话与常用命令的快捷入口 |
| 命令 | 输入 `/` 弹出命令面板：`/diff` `/undo` `/compact` `/todo` `/status` `/export` `/init` `/theme` `/language` `/models` `/workspace` `/mcp restart` 等；只能命令行跑的（`/review` `/commit`）会明确提示。`Ctrl+K` 打开**全局命令面板**（同时搜索命令、会话与设置项），支持上下键选择（选中项随 `aria-activedescendant` 播报且始终滚进视野），Tab 不会跑到背景去 |
| 文件 | 输入 `@` 弹出文件补全，支持拖拽或粘贴图片（PNG/JPEG/GIF/WebP，≤5MB）；右侧**文件栏**浏览当前工作区（文件夹优先、可按面包屑返回），每行显示**文件名、类型、大小、修改时间**，单击进入子目录、**双击用系统默认程序打开**（路径限制在工作区内），顶栏文件按钮可折叠/展开 |
| 服务端动作 | 切换工作区、重启 MCP 这类必须在内核运行空间执行的操作由 Web 入队执行，结果以 `notice` 事件（成功/失败）显示在对话里，并在 250ms 内生效 |
| 消息操作 | 复制、编辑并重发、重新生成（基于服务端 rewind，不重复上下文） |
| 界面 | 深色 / 浅色 / **跟随系统**主题，5 种强调色（强调色分**填充色**与**文字色**两个 token，两者对 WCAG AA 的要求相反：填充色要压得住白字，文字色要在白底上读得清；对比度按**文字真正落在的那个表面**逐个校验，见 [测试](docs/testing.md)）；中英文切换（与 CLI 设置同步）；设置面板为**居中的模态弹窗**；侧栏可折叠（`Ctrl+B`）；玻璃拟态面板 + 统一动效；响应式；无障碍（隐藏侧栏 `inert`、命令面板焦点陷阱、逐回合播报而非逐 token、`prefers-reduced-motion` / `prefers-contrast` / `forced-colors` 兜底） |
| 状态 | 模型、工作区、工具数、权限模式、连接状态 |
| 模型与思考 | 设置 → 常规里选模型（自动发现该服务商的**全部**模型，含「刷新」按钮）与「思考强度」（`reasoning_effort`，默认不发送），无需在对话框里切换 |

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
POST /api/models/refresh     重新发现所有可达服务商的模型并返回完整列表（会发起网络请求）
GET  /api/files/list         列出一个工作区目录（name/dir/ext/size/mtime，文件夹优先，限 2000 项）
POST /api/files/open         用系统默认程序打开一个工作区文件 {"path"}（路径限制在工作区内）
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

## 与 opencode 的关系

本项目参考了 opencode 的产品能力与配置字段（`providers`、`models`、`permission`、`mcp`、`agents` 等），但代码是独立的 PowerShell 实现：

- 不执行 opencode 的 JS/TS 代码
- 不支持 opencode 的 npm 插件包与 `package` 运行时
- `providers.<id>.package` 仅用于推断协议类型
- 仅实现 opencode.json 的一个实用子集，未知字段会被忽略


## 首批轻量功能

离线 `-Doctor` / `/doctor`、仅元数据的 `/context`，以及六个内置文本技能。显式的在线探测可能产生费用。详见[首批功能说明](docs/first-batch.md)。


## 轻量工作流与材质

其余 MVP 工作流：[提案/校验/交接、预算/检查点、团队预置、兼容性检查、本地文档与发行包](docs/product-workflows.md)。浏览器本地生效的[均衡/轻量/关闭玻璃材质](docs/liquid-glass.md)保持对话区不透明，并提供保守的自动降级。不引入额外的 agent 运行时或 API key。
