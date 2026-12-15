# 工具

内置工具、输出上限与高级选项。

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
| 运行 | `options.reasoningEffort` | default | 发给模型的 `reasoning_effort`：`default`/`none`/`minimal`/`low`/`medium`/`high`/`xhigh`；`default` 表示**不发送该参数**。入口在**设置 → 常规**的「思考强度」，因此不出现在高级列表 |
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
| 界面 | `ui.showUsage` | true | 每轮显示模型 / 上下文 / token / 缓存命中率 / 耗时 |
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

---

[← 返回 README](../README.md)
