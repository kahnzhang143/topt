# Web 界面

`topt -Web` 会在本地启动一个 HttpListener 服务（只绑定 `127.0.0.1`），浏览器打开即可使用同一套内核：配置、会话、工具、权限规则全部共享，CLI 和 Web 可以交替使用。

```powershell
topt -Web                 # http://127.0.0.1:7788/
topt -Web -WebPort 8080   # 换端口
topt -Web -ReadOnly       # 需要严格限制时（默认权限行为等同 -Yes）
```

## 能力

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
| 文件 | 输入 `@` 弹出文件补全，支持拖拽或粘贴图片（PNG/JPEG/GIF/WebP，单张上限由服务端请求体预算推导，**合计**预算按真实要发送的 JSON 计算，含转义膨胀；超限在本地拒绝并保留输入）；右侧**文件栏**浏览当前工作区（文件夹优先、可按面包屑返回），每行显示**文件名、类型、大小、修改时间**，单击进入子目录、**双击用系统默认程序打开**（路径限制在工作区内），顶栏文件按钮可折叠/展开 |
| 服务端动作 | 切换工作区、重启 MCP 这类必须在内核运行空间执行的操作由 Web 入队执行，结果以 `notice` 事件（成功/失败）显示在对话里，并在 250ms 内生效 |
| 消息操作 | 复制、编辑并重发、重新生成（基于服务端 rewind，不重复上下文） |
| 界面 | 深色 / 浅色 / **跟随系统**主题，5 种强调色（强调色分**填充色**与**文字色**两个 token，两者对 WCAG AA 的要求相反：填充色要压得住白字，文字色要在白底上读得清；对比度按**文字真正落在的那个表面**逐个校验，见 [测试](testing.md)）；中英文切换（与 CLI 设置同步）；设置面板为**居中的模态弹窗**；侧栏可折叠（`Ctrl+B`）；玻璃拟态面板 + 统一动效；响应式；无障碍（隐藏侧栏 `inert`、命令面板焦点陷阱、逐回合播报而非逐 token、`prefers-reduced-motion` / `prefers-contrast` / `forced-colors` 兜底） |
| 状态 | 模型、工作区、工具数、权限模式、连接状态 |
| 模型与思考 | 设置 → 常规里选模型（自动发现该服务商的**全部**模型，含「刷新」按钮）与「思考强度」（`reasoning_effort`，默认不发送），无需在对话框里切换 |

## 本地接口

只在本机监听，**无鉴权**，请勿暴露到公网：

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
POST /api/session/rewind     回退到第 N 个用户回合 {"keepUserTurns": N}（**必填**，非负整数；缺失或非法返回 400）
POST /api/model|/agent|/language|/theme   切换模型 / Agent / 语言 / 主题
GET  /api/memory|/skills|/mcp   记忆 / Skill / MCP
POST /api/mcp/restart        重启 MCP 服务 {"name": "..."}（未知名字返回 400）
GET  /api/workspace          工作区列表与当前项
POST /api/workspace/switch   切换工作区 {"path", "create"}
GET  /api/options|/settings  可调项 / 设置面板数据（密钥只回 secretSet，不回显）
POST /api/models/refresh     重新发现所有可达服务商的模型并返回完整列表（会发起网络请求）
GET  /api/files/list         列出一个工作区目录（name/dir/ext/size/mtime，文件夹优先，限 2000 项；目标与每个条目都按**解析后的真实路径**校验，指向工作区外的链接条目会被跳过）
POST /api/files/open         用系统默认程序打开一个工作区文件 {"path"}（路径限制在工作区内，且解析后的真实目标必须在工作区内）
```

**请求体约定**：所有 `POST` 的体必须是 **JSON 对象**——非法 JSON、标量、数组一律在进入任何路由之前拒绝（400；超预算 413、读取超时 408），不会再被当成"没有字段"的空对象。带注释与尾逗号的 JSONC 仍然接受（与配置文件同一套解析器），空体等同于 `{}`，但**畸形 JSONC 不再被"修"成另一个文档**：缺失值的尾逗号（`{"key":,}`）、连续逗号（`[1,,]`）、只有逗号（`{,}`）与未闭合块注释（`{"a":1} /*`）都会显式失败，而不是变成空对象或静默吞掉注释；合法尾逗号与字符串里的 `,}` 不受影响。JSON 解析显式使用终止性错误（不跟随调用方的 `ErrorActionPreference`），`/verify` 的 JSON 检查也把空文件与"仅注释"判为失败（合法的 `null` 文档仍然有效）。下载类响应（`/api/product/download`）以字节写出，不经过文本编码，并受**读取时的字节预算**约束（8 MiB）：长度检查之外，读取本身有上限，因此文件在检查之后变大也不会被整份读出（机制见 [安全](security.md)）。

**会话版本号**：`/api/command`、`/api/session/new|open|rename|delete|rewind`、`/api/model`、`/api/agent` 可以带 `"version": N`，声明这份改动基于哪个会话版本；与服务端当前版本不一致返回 409，客户端刷新后重试。**给了就必须合法**：`false`、`1.5`、`-1`、`"abc"`、`[]`、`{}`、`2147483648` 这类值在路由执行前就被 400 拒绝（此前 `[int]` 强转会把 `false`/`0.4` 折成 0 并照常执行，非法值还会从路由里抛出去导致没有响应）；**省掉该字段**才表示"不做检查"。

**答复先到先得**：`/api/question` 与 `/api/permission` 对同一个 id 只接受**第一个终态**——晚到的第二次答复（含 `{"cancelled": true}`）返回 409，不会覆盖已经生效的决定或答案；超时过期的条目走同一条终态转换，因此"拒绝授权后又被 `always` 覆盖"这类竞态不再可能。条目过期由持有它的处理器在锁内标记，避免"已完成"和"已过期"互相覆盖。

所有响应都带 `Content-Security-Policy`（`script-src 'self'`、`frame-ancestors 'none'`、`object-src 'none'` 等）、`X-Content-Type-Options: nosniff`、`X-Frame-Options: DENY` 与 `Referrer-Policy: no-referrer`；模型输出里的 Markdown 图片仍照常加载，但每张图不回传 referrer。信任边界（无同机令牌等）见 [安全](security.md)。

Web 端的权限行为与 `-Yes` 相同（自动批准），需要严格限制时用 `topt -Web -ReadOnly` 启动。

并发上限分两类：**SSE 流**单独有 8 个上限（它一条连接会占住整个页面生命期，若与短请求共用同一额度，几个打开的标签页就能把额度占满，让 `/api/chat`、`/api/cancel`、切换工作区在完全正常的服务上返回 503），**其余 API** 共用 32 个上限，因此始终为短请求保留至少 24 个位置。超出上限的请求直接回 503 而不是排队，已运行的请求保持响应；流断开后额度立即归还。额度归**每条请求自己的租约对象**所有（`New/Release-OcWebStreamLease`），归还**幂等**：拒绝、初始化失败、登记失败与正常断开都会归还，而重复归还是一句 no-op——直接用计数器的话，双重归还（被 `Math.Max` 掩盖）会让服务器少算一个在跑的流，然后放进多于上限的连接。

## 终端输出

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

---

[← 返回 README](../README.md)
