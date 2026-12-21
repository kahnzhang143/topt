# topt 修复记录

README 只保留简短指向；这里按轮次保存历次代码审查、复审与逐轮迭代确认并修复的缺陷。

## 当前状态分类（四种，而不是一个「已修」标签）

每一项都按下面四种状态之一记录**当前状态与适用范围**。「路线图」只表示后续工作安排，不代表其中没有缺陷，也不等于「全部缺陷已消除」。

- **已修缺陷**：原问题路径已改，并给出本轮可复现的验证范围（见各轮用例清单）。
- **已知未修缺陷**：有明确触发条件与临时规避方式，写在对应轮次的「仍未修 / 未做」里，按优先级排入后续轮次。
- **有意接受的限制**：产品与威胁模型的取舍——Web 端不做同机进程鉴权、Web 端默认自动批准、`webfetch` 允许访问内网、硬链接别名不解析、取消只结束本 runspace 的管道。它们在 [安全](security.md) 的「已知限制」里逐条写明，**不算「已实现防护」**。
- **可选增强**：企业 profile / GPO 治理、前端断线自动续传与离线草稿、完整输入 schema 诊断、原生子进程生命周期跟踪。属路线图，不是已确认的基础正确性缺陷。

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

## 第十四轮迭代（2026-12-07）

固定版本系统复审（`topt_system_recheck_4991ec9_20261207.html`，基线 `ab2e34a` → 当前 `4991ec9`）确认 14 项关注点：2 项 P1（F01-R、F08-R）＋ 3 项小型完整性（N07-R、N08、N09）＋ 9 项原台账延期。本轮先收掉 P1 与小型完整性 5 项；9 项延期如实保留在下面。

| ID | 内容 |
|---|---|
| F01-R（P1） | **模型名为 `models` 时定义被误判成命名空间，`headers` 逃过剥离**：`Remove-OcUntrustedProviderFields` 递归时用「子键是否叫 `models`」判断映射节点，于是 `providers.p.models.models`（第二个 `models` 是模型 id）把它的定义继续当成 id 映射，`headers` / `apiKey` 等字段不再剥离，随归一化进入请求。改为**按节点角色**（`provider` / `models` / `definition`）显式传递类型：只有 provider 定义那一层的 `models` 才是 id 映射，更深的 `models` 一律按定义剥字段。用例：`models.models` 的 `headers` / `X-Audit` 被剥离、`modelID` 保留，大小写变体同样按角色判定，受信项目原样保留 |
| F08-R（P1） | **取消快照漏掉空集合与可见指针，执行对象捕获也不原子**：①`Clear-OcWebWaitingPermissions` 把「显式空数组」与「未指定」混为一谈（`Count -gt 0` 为假时反而清空全部），无等待提示的取消会清掉新回合的卡片；②helper 尾部无条件 `$State.Permission = $null`，取消又按旧 `permissionId` 清新指针，B 已显示的卡片被抹掉；③`TurnId` 与 `TurnPowerShell` 两次读取之间无锁，A 完成、B 启动时会 `Stop` B 却发 A 的 `done`。现在 `-Ids` 用 `$PSBoundParameters` 区分「未指定＝整回合」与「显式空＝零项」，可见指针只在命中集合内（或整回合）才清，`turnId` 与执行对象在 `State.BusyLock` 下**一次原子捕获**、`Stop` 在锁外；命名旧回合时直接 409，绝不 `Stop` 新回合。用例：空快照不清新回合、指针保留；命名旧回合 409 且不调用 `Stop`；无 `-Ids` 的整回合清理语义不变 |
| N07-R（P2） | **pre-loop 准备失败仍留下 running 状态**：`ExpandMentions`、首次 `SaveSession`、`BuildSystemPrompt`、工具定义、Renderer/CTS 创建夹在两段 try 之间，直接 `Invoke-OcAgentTurn`（Web 回合、模块 API）遇这些异常时 `status` 停在 running。现在 `running` 之后**整段一个 try/catch**，准备与循环都覆盖，资源先置 `$null`、`finally` 条件释放，异常/Data 原样重抛。用例：直接调用、注入 `BuildSystemPrompt` 抛错 → `error` 且异常仍抛出（CLI/Web 退出码语义不变） |
| N08（P2） | **插件 loader 未透传 `PathResource`**：`Load-OcPlugin` 注册 descriptor.tools 只传 `name` / `description` / `parameters` / `handler` / `permission`，`resource` / `pathResource` / `hidden` 被静默丢弃，声明 `pathResource=true` 的插件文件工具用不上别名 deny。现在按文档字段显式透传并校验类型（`resource` 非 scriptblock 时拒绝并记日志，不静默丢弃）。用例：文件插件声明 `permission=read` / `pathResource=true` → 注册表保留 true，`protected.txt`、`.\protected.txt`、`sub\..\protected.txt` 全部被同一条 deny 拒绝且不泄漏内容 |
| N09（P2） | **HTTP 与 SSE 乱序丢新回合内容，迟到取消响应倒退 `turnId`**：`sendMessage` 先 `busy=true` 但保留 A 的 id，B 的文本/done 若先于 `/api/chat` ack 到达会被当旧事件丢弃；反之迟到 cancel ack 会无条件把 `state.turnId` 写回 A。现在 `turngate.js` 增加显式 gate（`turnId` / `pending` / `buffered`）：请求发出后进入 pending，未知回合的事件**缓存**而非丢弃，ack（或 `/api/state` 快照）给出 id 后只回放匹配 id 的事件；取消响应只在「命名的回合仍是当前回合」时才改绑。用例：SSE 先于 ack（缓存后回放）、ack 先于 SSE（直接应用）、失败请求清缓存、迟到 cancel ack 不回退身份 |

**本轮测试**：PowerShell 新增/扩展——`models.models`（含大小写变体）的字段剥离与 `modelID` 保留、受信项目保留；取消的空快照 / 可见指针 / 原子捕获（不 `Stop` 新回合、命名旧回合 409）；pre-loop 准备失败的回合状态；插件 `pathResource` 透传与别名 deny。前端新增——gate 两种到达顺序、失败请求清缓存、迟到取消不回退。合计 **183 PowerShell**（5.1 与 7）+ **28 前端**。

**仍未修（延期，如实保留）**：F09（运行中会话变更的串行化与版本校验）、F11（配置/记忆/会话持久化的跨 runspace/进程事务）、F14（摘要链与 fallback 事实、单回合预算）、F16（模型流完成标志与可停止读取）、F17（SSE/MCP/请求体的分层预算）、F19（MCP isError 与 git 退出状态的结构化上报 + 持久化重放）、F20（MCP HTTP id 关联与 stdio 超时悬挂读）、F21（MCP 名称碰撞与重启差量注销）、F23（刷新时审批卡与历史重建竞态）、R01–R07。这些需要协调器/事务层/协议层，不与安全补丁混在一个提交。

## 第十五轮迭代（2026-12-07）

延期台账的**第一批**：小型协议与状态修正（F16 / F19 / F20 / F21）。

| ID | 内容 |
|---|---|
| F16 | **模型流 EOF 被当正常完成**：`Read-OcSseStream` 读到 EOF 直接返回，adapter 也不要求 `finish_reason` / `[DONE]` / `message_stop`，`[DONE]` 只 `return` 事件回调、不停外层读取。现在 adapter 维护 `Completed`（收到完成标志）与 `Terminated`（收到 `[DONE]` / `message_stop`，据此停止读取）两个状态，`Read-OcSseStream` 新增 `-ShouldStop`；读到关闭时仍未 `Completed` 就抛「流在完成标志前结束」并且**不执行**任何 tool_call。早停只认显式终止标志，因为网关可能在 `finish_reason` 之后补一段 usage（不能连 usage 一起丢）。用例：mock 发完整 tool 参数但无 `finish_reason`/`[DONE]` 就关闭 → 回合失败、工具未执行 |
| F19 | **工具状态契约未覆盖 MCP/git 与重放**：MCP `isError` 只在正文加前缀、git 非零只在正文加 `[git exit code]`，都不 `Set-OcLastToolStatus`，外层于是补 `ok=true`；`toolMessage` 不存状态、`Get-OcWebTurns` 不回放 `reasoning`。现在 MCP/git 执行器直接上报 `ok`/`errorCode`；`toolMessage` 持久化 `ok`/`errorCode`/`ms`；`Get-OcWebTurns` 优先用持久化状态（旧会话才回退到锚定文本分类），并把 `reasoning` 作为 `reasoning` 块回放。用例：MCP isError → `ok=false`/`TOOL_ERROR`；git 无内容可提交 → 失败、`git status` → 成功；重载后 reasoning 仍在 |
| F20 | **MCP HTTP 不校验 id、stdio 超时悬挂读**：JSON 分支直接 `return $message.result`，不核对 `jsonrpc`/`id`；stdio `Read-OcMcpLine` 超时只 `throw`，留着未完成的 `ReadLineAsync`，下次调用复用同一 StreamReader。现在 JSON 分支校验 `jsonrpc`/`id`（错 id 拒绝）；stdio 超时**关闭该传输并注销其工具**，下次调用明确报「未运行」，不再复用挂起的读取。用例：HTTP 返回错 id → 拒绝且同一传输仍能正常应答；stdio 超时 → 服务器被拆除、工具注销、后续调用报不可用 |
| F21 | **MCP 名称清洗碰撞与重启陈旧工具**：清洗把非字母数字换成 `_`，`a-b` 与 `a_b` 撞名并静默覆盖；`Stop-OcMcpServer` 不注销该服务器注册的工具，重启后旧 schema 残留。现在注册时对已存在的同名工具追加原身份的短 hash（稳定、不静默覆盖）；`Stop`/`Restart` 注销该服务器拥有的工具。用例：两个清洗后同名的工具都注册且名字唯一，`Stop` 后都不再暴露 |

**本轮测试**：新增 7 个 PowerShell 用例（上表各条 + 无完成标志的不完整流，另含「同一 HTTP 传输在错 id 之后仍可用」）。合计 **190 PowerShell**（5.1 与 7）+ **28 前端**。

**仍未修（第二批／第三批）**：F09（会话串行化 + 版本）、F11（持久化事务）、F14（摘要链/预算）、F17（分层资源预算）为第二批；F23（审批卡重建）、R01–R07（平台故障注入）为第三批。

## 第十六轮迭代（2026-12-07）

延期台账的**第二批**：架构层（F09 / F11 / F14 / F17）。

| ID | 内容 |
|---|---|
| F11 | **持久化缺跨 runspace/进程事务**：`Save-OcUserConfig` 读-改-写无锁；`Save-OcMemoryStore`/`Save-OcSession` 用固定 `path.tmp` + `Move-Item`；`Add-OcMemory` 读改写会丢条目；损坏 JSON 被当空库读取。现在新增 `Invoke-OcFileTransaction`（进程内 monitor + Windows 命名 mutex，按规范化路径加锁），配置与记忆的读-改-写都在锁内完成；三处写入改用 `Write-OcTextFileAtomic`（唯一临时文件 + 原子替换）；记忆库解析失败先备份为 `*.corrupt-<时间戳>` 再返回空。用例：6 个 runspace 并发加记忆一条不少、并发改两个配置字段都保留、损坏库被备份而非覆盖、无残留 `.tmp` |
| F09 | **运行中可改/删/回退当前会话**：`/api/session/new`、`open`、`delete`、`rename`、`rewind`、`/api/model`、`/api/agent` 与 compact/undo 各自直接改数据，没有协调器也没有版本。现在统一走 `Invoke-OcWebSessionChange`：在 `State.BusyLock` 下检查「是否有回合在跑」与会话版本，运行中一律 409；改动在锁内执行并递增 `sessionVersion`（`/api/state` 暴露，请求可带 `version`，过期 409）；rename 改为锁内**重读 + 原子上写标题**，不再回写整个旧快照。用例：运行中拒绝且动作不执行、过期版本拒绝、当前版本通过 |
| F14 | **重复压缩丢旧摘要 / fallback 事实消失 / 超大单回合无预算**：新摘要输入现在带 `<previous_summary>`（旧摘要作为新摘要的输入）；fallback 改用 `<conversation_summary>`（与真实摘要同型，下一回合才会被恢复，不再消失）；单回合无法在 user 边界切且已超过模型窗口时抛出明确预算错误，不再静默发超限请求。用例：注入摘要调用失败 → fallback 仍是 `<conversation_summary>` 型 |
| F17 | **资源上限缺分层预算**：Web 请求体改为**分块 + 字符上限（4M）+ 读取 deadline**，超限返回 413；每客户端 SSE 队列积压超过 8192 就丢弃事件（浏览器连接后会重取状态与历史）；MCP stderr 由无界的 `ReadToEndAsync` 改为后台 runspace 排空进 **8KB 上限**的环形缓冲（服务器停止时释放该 runspace）。这一项以读取路径本身为主，未单独加断言，相关既有 Web/MCP 用例保持通过。**第二十轮 T04–T08 复核后收紧**：排空/关闭提成共用助手（`Start/Close-OcBoundedDrain`，关闭有 deadline，不碰 `Task.Result`），rg 的 stdout 改成 `ReadAsync` + 剩余预算 `Wait`（同步 `Read` 无法被 deadline 打断），并在 EOF 冲刷未换行的最后一行，见下一轮 |

**本轮测试**：新增 4 个 PowerShell 用例（并发配置合并、并发记忆 + 损坏库隔离、会话变更协调与版本、fallback 摘要类型）。合计 **194 PowerShell**（5.1 与 7）+ **28 前端**。

**仍未修（第三批）**：F23（刷新时审批卡与历史重建竞态）、R01–R07（导出/undo TOCTOU、安装枚举与 Junction、取消传播、原子替换故障矩阵、企业 profile、schema 诊断、前端断线恢复——需真机故障注入）。

## 第十七轮迭代（2026-12-07）

延期台账的**第三批**：前端修复与平台风险处置。

| ID | 内容 |
|---|---|
| F23 | **刷新等待审批时卡片被历史重建清掉**：`loadCurrentSession` 在重建回合后只补 `question`、不补 `permission`（而 `refreshState` 两者都补），于是一次随后的历史加载把授权卡清掉，服务端一直等而页面没有卡，直到下一次事件或超时。现在重建后**同时恢复 question 与 permission**；并对异步历史响应做**身份校验**（会话/工作区在加载期间变化就不上屏），旧响应不会覆盖新视图 |
| R04 | **原子替换故障矩阵**：新增用例——目标被独占锁时 `Write-OcTextFileAtomic` 必须**原文件完好、无半截文件、无残留临时文件**，释放后同一写入正常成功 |
| R01–R03 / R05–R07 | 逐条复核后的处置（**不假称已修**）：R01（导出/undo 目标校验与快照完整性）、R02（安装枚举与 Junction）、R04（原子替换）的代码路径已在前几轮修复并有真实故障用例覆盖（第十三轮真实 Junction 逃逸、清单扫描 fail-closed、回滚注入）；R03 的**原生子进程不被跟踪**、R05（企业 profile / GPO 策略锁）、R06（输入 schema 诊断）、R07（前端断线重连补拉与草稿恢复）属**产品级功能/自知的取舍**，不是已确认缺陷，留在路线图 |

**本轮测试**：新增 1 个 PowerShell 用例（R04 原子写故障矩阵），F23 走前端。合计 **195 PowerShell**（5.1 与 7）+ **28 前端**。

**路线图（可选增强，需专项工作）**：R03 原生子进程生命周期跟踪、R05 企业 profile / GPO 策略锁、R06 输入 schema 诊断、R07 前端断线重连补拉与草稿恢复；以及**有意接受的限制**（Web 无启动令牌 / 不做同机进程鉴权、默认自动批准、`webfetch` 允许内网、硬链接别名不解析）。延期台账 F01–F27 的**每一项已记录当前状态及适用范围**（已修缺陷 / 已知未修缺陷 / 有意接受的限制 / 可选增强），这**不等于**「全部缺陷已消除」。

## 第十八轮迭代（2026-12-08）

上一轮的四项（F14 / F11 / F09 / F21）经复审认定为**修复不完整**，本轮按复审意见补齐；另外三项（F17 / F08 / 文件事务平台边界）是**范围校准**，不是新增功能。

| ID | 复审指出的残留 | 本轮修复 |
|---|---|---|
| F14 | 旧摘要在生成新摘要**之前**就被 `systemMessages` 过滤掉，之后在过滤后的数组里找 `previous_summary` 必然找不到；fallback 分支也不带旧自由文本；`nonSystem -le 12` 的早退先于「单回合超窗」检查 | 在构造 `systemMessages` **之前**从 `$working` 捕获旧摘要；新摘要输入与 fallback 正文都继承它（fallback 去掉外层标签后拼上截断说明）；两处早退之前统一做 fit 检查，单条超大消息直接给预算错误 |
| F11 | `forget` 仍在事务外「先读后写」，能覆盖并发新增 | `forget` 改为与 `Add-OcMemory` 用**同一把文件事务**并在**锁内重读**；`Backup-OcCorruptFile` 现在返回成功/失败，备份失败时**抛错**，而不是把不可恢复的数据静默当空 |
| F09 | API worker 用的是自己那份 `$script:Session` 旧快照，串行 Action 仍会把旧 title/messages 写回；前端没有把 `sessionVersion` 作为变更的预条件；回合结束不递增该版本 | 新增 `Set-OcSessionModel` / `Remove-OcSessionTurns`：**锁内按 `State.SessionId` 重读**、只写自己那个字段（原子上写）；`/api/command` 的 compact 同样重读；回合结束在 `BusyLock` 内递增 `sessionVersion`；前端 `postSessionChange` 带上版本，409 时重载一次视图后重试一次（**第十九轮 UX04 复核后收窄**：只对自带目标、幂等的请求重放，`rewind` / `/api/command` 不再跨界重发，详见下一轮） |
| F21 | 追加一次 hash 后不再复查，合法名与生成名重合时会静默覆盖（`a_b` + `a_b__5125f722` + `a-b`） | 生成候选名后**反复确认唯一**（`__<hash>`、`_1`、`_2`…），仍冲突则**拒绝注册并警告**，绝不覆盖；Stop 只注销本 server 拥有的工具 |
| F17 | `ReadLineAsync` 先分配完整一行；SSE 行 / 事件 / 总文本没有统一上限 | `Read-OcSseStream` 改为**分块读取并自行切分 CR / LF / CRLF**，带**单行上限**（1 MB）与**整流上限**（64 MB），超限抛错而不是静默截断；仍会在看到完成标记时提前停止 |
| F08 | 末尾「还是当前回合才解锁」与指针清空仍是未同步的 check-then-write | 指针比较 / 清空与解锁一起放进 `State.BusyLock`（与 chat start 同一把锁），回合自身的 finally 也在锁内比较后释放 |
| 文件事务 | 命名 mutex 创建失败时，fallback 的 monitor 存在 `$script:` 里，**不是全进程共享** | fallback 锁表改放 **AppDomain 数据**（同进程所有 runspace 共享）；`AbandonedMutexException` 按「已获得锁」处理；注释与文档写清平台边界。**第二十轮 T01 复核后收紧**：该存储的**首次创建本身**仍是 check-then-act（门自身也可能被建两次），改为直接用 CLR 字符串驻留表（`[string]::Intern`）当锁对象——进程级同一实例，且没有我们自己的初始化步骤可竞争，见下一轮 |

**验收（新增 8 个 PowerShell 用例 + 2 个前端用例）**：

- F14：两次压缩都保留只存在于旧摘要里的标记（成功分支用「回显输入」的 `Invoke-OcChat`，失败分支走 fallback）；失败分支保留旧自由文本且不嵌套标签；单条 200k 字符消息在 1k 窗口下给出明确预算错误
- F11：`forget` 与并发 `add` 各在一个 runspace 里同时提交，新条目必须保留、旧条目必须删除
- F09：磁盘上的会话被「另一个 runspace 改名」后，`Set-OcSessionModel` / `Remove-OcSessionTurns` 必须同时保住标题与消息；版本过期 → 409
- F21：`a-b` / `a_b` / `a_b__5125f722` 三种注册顺序各跑一遍，三个名字必须互相区分，Stop 后全部注销
- F17：CR / LF / CRLF 三种行尾、无尾换行的最后一个事件、超单行上限、超整流上限
- 文件事务：第二个 runspace 拿到的锁对象与第一个是同一个（`GetHashCode` 相等）
- 前端：`postSessionChange` 带版本；409 时重载并重试一次；非 409 不重试；未知版本不带

合计 **203 PowerShell**（5.1 与 7 均通过）+ **30 前端**。

**本轮仍有范围限制（如实保留，不宣称已全覆盖）**：

- 跨**进程**（另一个 `topt` 进程、不同 Windows 登录 session）与真实 NTFS `File.Replace` / Junction 交错仍需真机验收；本轮的并发用例是同进程内的 runspace 交错
- MCP 命名在 16 个候选名内仍不唯一时选择**拒绝注册**（跳过并警告），不做无限生成
- F08 的原子性由「与 chat start 共用同一把锁」保证；只读黑盒无法稳定构造「检查与写入之间被抢占」的微窗口，故本轮未加针对该窗口的单测（既有 F08-R 用例保持通过）
- 文件事务的 fallback 只在**同进程**内互斥；命名 mutex 不可用的平台不提供跨进程保证

## 第十九轮迭代（2026-12-08）

来源：`topt_ui_and_feature_review_2a9e4e1_20261208.html`（针对 Web UI 刷新一轮后的 `2a9e4e1`）。逐条复核后**七项全部属实**（含它自己未列出的两处同源缺口），本轮全部修掉。

| ID | 问题 | 本轮修复 |
|---|---|---|
| UX01 | 「加载更早」用 `renderWindow` 清空 `container` 后只按 `historyTurns` 重建：正在流式输出的回合、未答的提问/授权卡、`notice` 全部被删；`beginTurn` 内部强制滚到底，`previousTop=0` 时又不恢复锚点；`renderTurns([])` 不重置 `renderedBaseIndex`/`pageSize`，新会话第一个实时回合会拿到 `index=25` | 改为**前插**：新增 `prependEarlier` 把上一页插到已有节点**之前**，保留当前 `turn` 对象（含 `pending` 卡）与流式文本；`batchRendering` 期间 `autoScroll` 不生效，结束后按「插入了多高就往下挪多少」恢复锚点（包括 `scrollTop=0`）；`beginTurn` 接受显式绝对序号；空历史分支重置窗口状态。滚动/范围计算提成纯函数 `earlierWindow` / `scrollAfterPrepend` 以便单测。**复核时另发现一处更严重的同类缺陷并修掉**：前插会跑 `beginTurn`/`endTurn`，把模块级的 `current` 换成历史回合，于是下一个流式分片、工具结果、问题回答会写进「用户刚翻到的那一页」——`prependEarlier` 现在保存并还原 `current` |
| UX02 | 第一张卡片被收进分组时没有 `card.run`，也没把它已完成的状态同步进 `run.failed`，于是「首卡失败」的分组没有红标且被折叠；`turn.lastToolCard` 存的是元素；`endTurn` 只看 `turn.toolRun`（最后一组），且最终正文 `startTextBlock` 会把 `turn.toolRun` 置空，导致三卡成功组反而**保持展开** | `lastToolCard` 改存卡片对象，收编时绑定 `card.run` 并从卡片自身状态同步 `failed`（`card.ok`）；`turn.allToolRuns` 记录整个回合的每一组，`endTurn` 对**所有**组求值；收起规则提成纯函数 `runCollapseDecisions`：`count >= 3` 且**无失败**且未开「全部展开」才收起，有失败的组强制展开 |
| UX03 | 命令面板与问答卡自建 keydown 没有输入法组合判断：中文候选的确认 Enter 会直接执行命令 / 提交回答；侧栏改名与记忆搜索同样 | 新增 `src/Web/composition.js`（`isComposing` + `trackComposition` + `composingNow`，同时看 `isComposing`、`keyCode 229` 与元素上的组合状态），composer 迁移过来，命令面板 / 问答卡 / 侧栏改名 / 记忆搜索四处补上守卫；组合期间不接管 Enter / 方向键 / Esc |
| UX04 | `postSessionChange` 把**所有** 409 都当可重试：先 `onStaleSession` 刷新（可能已切到另一个会话），再用同一个 body 只换 version 重发。`/api/session/rewind` 的 body 是「本会话的第 N 个回合」，于是 A 的回退会作用到 B；`/api/command` 的 compact/undo 同理 | 重试改为**显式 opt-in**（`{ retryOnConflict: true }`）：只有自带目标、幂等的请求开（rename / delete / model / agent），`rewind`、`/api/command`、`new`、`open` 一律不重放，冲突照常抛给调用方提示。冲突时仍然会刷新视图（否则版本还是旧的），只是不再重发。另外设置里保存只提交**真正改过**的 model / agent，改主题不再顺带触发一次模型变更与历史重建 |
| UX05 | 三个抽屉列表先铺骨架屏、`catch` 为空：请求失败就永远停在 loading，既不报错也不能重试，看起来像卡死 | 新增 `renderListState`（loading / empty / error+重试）与 `loadInto`（每个列表一个递增 token，过期响应不得覆盖当前 tab），记忆 / Skill / MCP 三处接上；会话列表 `/api/state` 失败时也把骨架换成错误 + 重试，但**只在该列表还停在骨架时**替换，后台刷新失败不会抹掉已经在屏幕上的列表 |
| UX06 | 折叠的侧栏只是被 `overflow: hidden` 裁掉、移动端只是 `translateX(-100%)`，里面的搜索框、关闭按钮和每个会话行仍在 Tab 顺序里；命令面板声明了 `aria-modal="true"` 却没有焦点陷阱，也没有 `aria-activedescendant` / `scrollIntoView` | 侧栏按当前布局判定可见性后同步 `inert` + `aria-hidden`（CSS 再加 `visibility: hidden`，移动端用延迟切换让滑出动画照常播）；命令面板选项 `tabindex="-1"`、带 id、选中项写进 `aria-activedescendant` 并 `scrollIntoView({block:"nearest"})`，Tab 收回输入框 |
| UX07 | 注释里「全部 WCAG AA 已反解」过强：token 只对着 `--panel` 验过。`--dim` 在 `--panel-2` 上深色 4.45、浅色 4.21，浅色 `--bg` 上 3.99；浅色主按钮渐变末端白字 violet 3.83、teal 4.52、amber 4.67、rose 4.53，统一的 `brightness(1.07)` 悬停把每个色相都压到 ~4.1 | 按**文字真正落在的表面**（panel / panel-2 / bg / 展平后的 glass、glass-2 / accent-soft）重新反解：深色 `--dim` → `#828ba0`、浅色 `--dim` → `#626b7b`（浅色 `--muted` 一并压深到 `#4e596e`，否则第二、第三级文字只差 0.3:1、读起来是同一级）；浅色 accent 填充色与**新的文字色 token** `--accent-text` 分开反解（填充色要压得住白字，文字色要在白底上读得清，两者要求相反），给出每个色相的取值；浅色主按钮悬停改为**变暗** `brightness(0.94)`，深色保持变亮 |

**验收（前端 30 → 43 个用例 + 无头 Edge 交互脚本）**：

- 主题对比度（`tests/js/contrast.js`，**进 CI**）：深/浅 × 5 个 accent × 文字 token × 5 个表面 + 渐变两端 × 悬停，全部 ≥ 4.5:1；并断言浅色悬停是变暗、深色是变亮（避免有人把方向改回去）
- 纯函数：`earlierWindow`（整页 / 不足一页 / 已到顶）、`scrollAfterPrepend`（顶部、中部、未插入）、`runCollapseDecisions`（2 张不收起 / 3 张收起 / 有失败强制展开 / 开「全部展开」不收起 / 多组只跳过 `null`）、`isComposing` + `composingNow`（标准标志、`keyCode 229`、元素上的组合状态）
- API：带目标的重试一次且带上刷新后的版本；`rewind` 冲突**不重放**（`fetch` 只被调一次）但仍刷新视图；非 409 不重试；未知版本不发送
- 无头 Edge（真实浏览器 + 真实组件）：45 回合历史下点「加载更早」→ 回合数 20→41、首三回合序号 `5,6,7`、实时回合与**3 张 pending 卡**都还在、流式分片只落进实时回合（`chunkElsewhere=1`）、乱序 `finishTool` 仍能配对、`endTurn` 后失败组 `open=1`、无失败的 3 张组 `open=0`、空历史后新回合 `index=0`
- 无头 Edge：命令面板 → `aria-activedescendant` 跟随选中项、选项全部 `tabindex=-1`、Tab 后焦点仍在输入框、Enter 选中项执行并关闭；侧栏在「桌面折叠 / 窄屏关闭」时 `inert`+`aria-hidden`+`visibility:hidden` 且 `focus()` 进不去，在「桌面展开 / 窄屏打开」时三者都正常；抽屉列表在列表接口 500 时显示「加载失败 + 重试」、点重试立刻回到骨架屏
- 输入法：组合期间 Enter 不提交（回合数不变），`compositionend` 后的普通 Enter 照常发送（回合数 +1）

合计 **205 PowerShell**（5.1 与 7 均通过）+ **43 前端**。

**本轮仍有的范围限制（如实保留）**：

- UX07 是**按 token 配对的计算**，不是逐像素截图审计：它覆盖 5 个 accent × 深浅 × 正常/悬停，以及文字 token × 真实表面，但**不**覆盖半透明层叠加在图片/滚动内容上的实际像素、也不覆盖 `:disabled`（`opacity: 0.5`，WCAG 对禁用控件不做对比度要求）
- 输入法守卫是用合成 `CompositionEvent` / `KeyboardEvent` 验的，不是真实 Windows IME 输入
- 无头 Edge 的交互脚本是**手工验收手段，不在 CI 里**（CI 不装浏览器）；CI 保证的是上面那 43 个 Node 用例
- 前插分页仍然要以「整回合」为粒度：单个回合极大时，一次加载更早仍会渲染整页 DOM

## 第二十轮迭代（2026-12-16）

来源：`topt_third_review_0fc9a87.html`（针对 `0fc9a87` 的第三轮静态复审，14 项 + 4 项候选边界 + 4 项测试质量）。审查方同时指出**上一轮「21 项全部关闭」的结论不成立**（13 项原问题静态修复成立、8 项仍有残留），并指出上一轮新增的部分断言**是空断言**：R12 / R21 用整文件正则，在**含漏洞的旧源码上同样匹配通过**；R17 只测顺序调用；R06 用「强制 GC 后的净内存」冒充峰值分配。本轮逐条复核后：**原问题确实是问题，全部按原路径修复**，并把那四个空断言换成**会真的失败**的行为用例（含修前回退验证）。

| ID | 问题 | 本轮修复 |
|---|---|---|
| T01（高） | 文件锁的**首次竞争**仍在：存储有锁，但门自身是「检查后创建」，两个线程可能各建一把 | 不再自建存储/门，改用 CLR 字符串驻留表 `[string]::Intern('topt.filelock|' + $key)` 当锁对象：进程级同一实例、无我们自己的初始化步骤可竞争。用例：6 个 runspace 由同一条 `Barrier` 释放后首次调用，**跨 runspace 互斥**计数必须恒为 1（原先只测顺序调用） |
| T02/T03 | SSE 额度可能泄漏或**重复归还** | 新增 `New/Release-OcWebStreamLease`：额度归**租约对象**所有，归还**幂等**（标志位在 `PendingLock` 内检查）；准入只为 `GET /api/stream` 且本机来源预留；worker 的 `finally`、listener 的失败路径、回收扫描三处都归还同一份租约，先到者生效。用例：两次归还只减一次、非流请求不归还、并发归还仍只减一次、计数不下溢 |
| T04 | rg 超时无效：同步 `Read` 无法被计时器打断，`Wait(3000)` 后再 `.Result` 仍可能无限等待 | stdout 改 `ReadAsync` + **剩余预算** `Wait`（读写共享同一 deadline），超时即停整棵树并抛出「grep timed out after Xs」；不再触碰未完成的任务。用例：静默挂起的假 rg fixture + 1.5s 预算 → 在预算附近返回（同步实现会**挂死**），且 fixture 进程树被回收 |
| T05/T08 | `EndInvoke`/`Task.Result` 在未完成时可无界阻塞 | 新增共用 `Start/Close-OcBoundedDrain`：关闭按 `WaitMs` 等待，未完成先 `Stop()` 再限时等待，**只在句柄真正完成后** `EndInvoke`；rg 的 stderr 与 MCP 的 stderr 都用它，且不再读 `Result` |
| T06 | stderr 用 `ReadToEndAsync` 累积，洪泛无界 | 同一个共用排空助手：固定块读取、**只留最后 N 个字符**（含单行上限与截断标记），并在 EOF **冲刷未换行的最后一行**（否则最后一条诊断会丢）。用例：200k 字符单行 + 尾部标记，保留长度有界、标记仍在；写入端永不停止时关闭仍在预算内返回 |
| T07（高） | MCP 清理可能**误杀无关进程**：只用「创建时间下界」不能排除 PID 复用 | 归属规则提成纯函数 `Select-OcOwnedProcesses`（候选必须落在 root 的 **[Start, Exit]** 窗口±2s，读不到创建时间即**不归我所有**）；`Get-OcProcessLifetime` 对**仍在运行**的进程把窗口末端取「现在」。**复核时发现共用助手 `Stop-OcProcessTree` 每一层都在误杀**：实测它把 `csrss`/`dwm`/`winlogon`（记录的是一个早已回收的 session manager PID）当成「子进程」去停——现在该助手也走同一套归属窗口，四个调用点（MCP / rg / Web worker）一并受益。用例：合成候选（含 5.1 的 DMTF 字符串、时间不可读）只认窗口内的两个；真实 wrapper 树只回收自己的子进程且**不再对系统进程报「拒绝访问」** |
| T09 | 行数统计丢了解码语义（UTF-16 双计、仅有 BOM 的文件算一行） | `StreamReader`（自动识别 BOM）+ 固定 `char[]` 块计数。用例：UTF-8 / 带 BOM / UTF-16LE / UTF-16BE 都算 3 行，只有 BOM 的文件算 0 行 |
| T10 | `files.title` 被上一轮的「去重」删掉，而 `index.html` 仍在引用 | 补回中英两份文案；并新增**引用存在性**用例：扫描 `src/Web/*.js` 里全部 `t("key")`（忽略 3 个运行期前缀）逐个查字典，缺一即失败 |
| T11 | 日志脱敏只匹配裸 token，带空格/JSON 形状的值原样落盘 | 增加**结构**模式：引号值、JSON 字段名与值、`Bearer` 后只脱敏凭据。用例覆盖四种形状与「普通文本不动」 |
| T12 | 附件仍在读时**允许发送**，图片被漏掉并挂到下一跳 | `submit` 在读未完时**拒绝发送**（`pendingChars > 0`）并提示 `toast.imagePending`，文字与附件都留在输入区；草稿代次（`draftSeq`）让提交后被读完的图不会挂到下一条。用例：deferred `FileReader` —— 选图、立刻提交、再 `onload`，必须「不发无图消息」且读完后图片仍在 |
| T13 | 失败恢复未看**仍在读**的新附件预留，可双份超额 | `restoreInput` 在 `pendingChars > 0` 时把失败负载暂存（`failedDraft`），由最后一个读完的附件触发 `tryRestoreFailedDraft` 再统一恢复；恢复仍受 `bodyFits` 约束，且不覆盖用户新加的图片。用例：A（2.5MB）发送失败期间加 B（2MB），失败不得把 A 恢复在 B 的预留之上，B 读完后只发 1 张且整包在预算内 |
| T14 | 非法权限值只拿到 ask 的**排序**，另一处 combine 仍按 allow | 统一 `ConvertTo-OcPermissionDecision`（trim/lower，未知 → `ask`，可显式给默认）作为唯一规范化入口，`Get-OcDecisionRank`、`Select-OcMoreRestrictive`、`Get-OcStricterPermissionDecision` 全部走它（后者原先是**相反的一张表**）。用例：`bogus` 在两个 combine helper 里都得到 `ask`，` allow ` 仍按 allow |
| P01 | 冷启动的 5.1 没有加载 `ZipFile` 所在程序集 | `install-online.ps1` 在探查前显式 `Add-Type -AssemblyName System.IO.Compression.FileSystem`（失败即明确报错） |
| P03 | 跳转超时下限 1000ms 过粗 | 降到 1ms |
| R05（复核） | 归档边界只断言「源码里有这段字」 | 归档边界提成 `Test-OcPackageArchiveBounds`，并加 `OC_ONLINE_HELPERS_ONLY` 装配缝：CI 里用**真实 fixture 归档**（正常 / 5000+ 条目 / 超字节预算 / 不存在）驱动同一函数，冷启动 5.1 子进程运行 |

**把空断言换成行为用例（Q01–Q04，含修前回退验证）**：

- R12：改成纯函数 `pendingMatchIndex` 的行为用例（未知 id 必须 `-1`，不吞掉别的卡片；无 id 才走名字/FIFO）——**回退后确实 FAIL**
- R21：`createPermissionCard` 的网络调用改为可注入（`hooks.postJson`），用 **deferred fake** 驱动：已解答的卡片在请求**之后**失败时不得重新解锁（对照组：未解答的卡片失败后仍可重试）——**回退后确实 FAIL**
- T12/T13：上面两个 composer 用例就是替换 R08 正则的行为用例，同样**回退后确实 FAIL**（四个用例一起回退时同一次运行全部失败）
- R17：顺序调用 → `Barrier` 冷启动并发（见 T01）
- R06：删掉「强制 GC 后净内存」的断言，改为**子进程内对照测量**：同一个文件分别用「被测读取器」和「缺陷做法（`ReadAllLines`，必须整行持有）」各测 3 次，读方取**最小**、对照组取**最大**（任一侧的读数都可能被一次恰好的回收吞掉），断言**差值 > 20MB**；另外单独断言「调用后强制回收的存活堆增长 < 8MB」——把「峰值临时分配」与「低实时内存」分开。这类读数**在两次 CI 上各失败过一次**（第一次是本机待回收垃圾：本机 2.9MB、4 核 runner 14.5MB；第二次是存活读数取在对照组之后，被大对象段的记账污染成 128MB），所以两条断言都改成取多次采样的极值、且存活读数挪到「进程从未碰过大对象」之前；本机两引擎各 4 次运行读数完全稳定（gap 164MB/76MB，live ≈0），把缺陷塞回去时 gap=0 必然失败

**第二十一轮修正**：上面的取极值写法**从公式上不能推出「回退必然失败」**（第五轮复审 N01 指出：min(reader) 对 max(control) 是主动朝通过方向选样，且 `post-call GetTotalMemory` 本身不是峰值也不是分配总量）。实测更证实两点：**累计分配量在这个实现上不可用**（PowerShell 逐字符循环自身的解释器开销就有约 1.8GB，会淹没要检测的 40MB 行），而**进程峰值工作集**是干净信号。现在改为：子进程内测**峰值工作集**增量，并在同一次运行里用「单独持有一行（2000 万字符）」做**机器自校准**，断言 `readerPeak < linePeak / 2` 且 `linePeak > 20MB`（校准必须有效，否则断言会因错误的原因通过）。四种实现实测：修复版 8.7–15.3MB，`ReadAllLines` 49–141MB，`ReadLine` 49–141MB，`ReadAllText` 49–77MB；两引擎下三种 mutant **全部 FAIL**，其中 `ReadLine`/`ReadAllLines` 的 `count` 正确、只靠峰值断言被判失败——这正是旧公式漏掉的那一类；第二次上 CI 时**绝对峰值**写法又在 5.1 runner 上失败（修复版 76.7MB vs 单行 38MB，同一实现本机只有 12MB）——它暴露的是**真问题**：当时用 PowerShell 逐字符循环数 2000 万字符，工作集涨得比整行还多，与「流式、常量内存」的原意不符，因此本轮**顺带改进了实现**（逐字符循环换成 .NET 侧按块正则计数，CR/LF/CRLF、BOM、跨块 CRLF、末尾无换行的语义逐条保持：13 个取值用例 + 4 个编码用例 + 2 个跨块用例）。最终断言改成**差分**：小文件基线、该文件、单独持有一行各在自己的新鲜进程里测（峰值只增不减，必须跨进程相减），断言「相对基线的增长 < 单行峰值的一半」，引擎自身开销两边都有、自动抵消。差分实测（两引擎 × 3 次 × 3 种实现）：修复版增长 8–15MB、单行 50–80MB；`ReadAllLines` 48–140MB、`ReadLine` 49–141MB——三种 mutant 全部 FAIL，其中 `ReadLine`/`ReadAllLines` 的 `count` 正确、只靠峰值断言被判失败（正是旧公式漏掉的那一类）
- 新增：**每个 Web 模块必须能解析并导入**（本轮真的发现 `messages.js` 里一个嵌套 `export` 让整个 UI 模块加载失败——浏览器会整块拒绝，所以这条留成常驻守卫）

**验收**：合计 **284 PowerShell**（5.1 与 7 均通过，各 284）+ **60 前端**（`node tests/js/run-js-tests.mjs`）。四个行为用例的修前回退：同一次运行的输出里四个都是 FAIL，恢复后全绿；R06 的对照实现（`ReadAllLines`）在同一次运行里被当作基准，把缺陷塞回 `Get-OcFileLineCount` 时两条读数相等（gap=0）必然失败；T04 的 fixture 在同步实现下会挂死（该用例没有 per-test 超时，所以「挂住即是证据」）。两次 CI 失败也都是**断言测量方式的问题**而不是代码回归，修法见上。

**本轮仍有的范围限制（如实保留）**：

- T12 的 `draftSeq` 分支是**防御性**的：`submit` 在 `pendingChars > 0` 时已经拒绝，所以「提交成功且仍有在途读取」在当前代码里难以构造，只有 `/command` 路径不检查预留；本轮因此只把**可观测的那一半**（拒绝发送）做成行为用例，`draftSeq` 分支没有对应用例
- T07 的归属窗口是「±2 秒宽限 + 创建时间必须可读」，**不**解决同一时刻同一 PID 的极端竞争，也不做 Job Object；真机验收是这次 `cmd.exe` wrapper + 真实子进程回收用例，系统进程误杀只是不再**尝试**
- T02/T03 的租约用例驱动的是**处理函数**，不驱动真实 accept 循环；SSE 计数与真实连接数的一致性仍以「准入/归还都走同一个 lease」为前提
- R05 的 fixture 归档是本地构造（小体积 + 人为缩小字节预算），不是「小体积高压缩比」的真实炸弹样本
- 归档声明长度与实际写入字节、同一 CLI profile 的身份缓存失效、符号链接 TOCTOU、fallback-CAS worker 一致性、自定义命令/插件/hook 组合，仍是**已记录的边界**，本轮未改

## 第二十一轮迭代（2026-12-20）

来源：`topt_fifth_review_b2c3509.html`（针对 `b2c3509` 的第五轮静态复审，含 `audit/findings-and-coverage.json` 的 12 项修复交付）。审查方给出的 12 项修复（B01–B11、S01，另 H01 为条件性加固）**逐条复核后全部属实**，本轮采纳；同时它指出上一轮结束时的 **5 项仍未修**（D01/D02/D03/Q02）与一项测试方法学问题（N01），本轮全部处理。审查方的定位也一并核实：**这版交付里只有 6 个文件有真实内容变化**，其余 88 个文件之所以"逐字节不同"是整包被统一成 LF 行尾（本仓库是 CRLF），规范化后差异正好是那 6 个文件——所以本轮只按内容采纳，不整包覆盖（否则会产生 94 文件的无意义 diff）。

**采纳的 12 项（均先在本机复现过真实缺陷）**：

| ID | 缺陷 | 复现证据（修复前） | 本轮处置 |
|---|---|---|---|
| B01 | `/api/product/download` 读取未定义的 `$request` | 带合法 `id`/`format` 的请求稳定 400 "Artifact unavailable"；`$request` 是从外层作用域解析的 | 改读 `$Context.Request.QueryString`；用例用**真实交付物**驱动路由，断言 200 且字节与磁盘文件逐字节相同 |
| B02 | 下载字节被文本响应函数转换 | 实测 `[byte[]]@(0,255,128,226,184,173,10,13)` 经 `Send-OcWebResponse` 变成 **38 个 ASCII 字符** `0 255 128 226 184 173 10 13` | 新增 `Send-OcWebBytes`（字节直写）；用例同时断言字节齐全、`ContentLength64` 正确、以及文本写入器确实会损坏它（说明为何要分开） |
| B03 | 非法/非对象/超限 JSON 未统一拒绝 | `POST /api/session/rewind` 体为 `{` 时返回 **200** `{"remaining":0,"removed":"u1","ok":true}` 并**清空整段会话**（6 条消息 → 0） | 请求体在任何路由之前统一校验：必须是 JSON **对象**，否则 400（超预算 413、超时 408）；`Read-OcWebJsonBody` 对非法/非对象返回 `__error` 而不再是 `@{}`。用例：`{`、`[]`、`123`、`"text"` 等一律 400 且**磁盘上的会话文件不变** |
| S01 | Content-Type 用子串匹配 | `application/jsonp`、`text/plain; application/json` 都被放行（`text/plain` 属 CORS 安全列表类型，跨站无需预检即可发出） | 要求媒体类型**恰好**是 `application/json`（忽略 `;` 参数）；用例覆盖 5 个拒绝形状与 4 个接受形状 |
| B04 | 继承属性被当成 SVG 路径数组 | `iconMarkup("constructor")` **抛异常**（`paths.map is not a function`）；`__proto__`/`toString`/`valueOf`/`hasOwnProperty` 同样 | `Object.prototype.hasOwnProperty.call(PATHS, name)`，否则回退 |
| B05 | 工具图标映射返回继承属性 | `toolIconName("constructor")` 返回 **函数**（`__proto__` 返回对象） | 同样用 `hasOwnProperty`，未知一律 `wrench` |
| H01 | SVG 尺寸未校验直接拼进属性 | `iconMarkup("file", '16" onload="alert(1)')` 的输出里确实带 `onload="alert(1)"`（属性注入） | 只接受有限正数（≤1024），否则 16 |
| B06 | 提问提交期间可重复发送 | 连按 3 次 → **发出 3 个请求**，且控件未禁用 | `pending` 标志 + `setPending` 冻结全部选项/输入/提交/跳过 |
| B07 | 摘要用变化后的答案 | 提交 `{text:"orig"}`、期间改成 `later` → 卡片写 **"已回答 B / later"** | 摘要从**已提交的 payload 快照**生成 |
| B08 | 晚到的失败重新启用已解决卡片 | 已 `resolve` 的卡片在请求失败后被**重新启用** | `then/catch` 都先 `if (locked) return`（与 `permission.js` 同规则） |
| B09 | 晚到的成功重复添加结果说明 | 同上，已解决卡片会被再写一次 | 同上 |
| B10 | 切语言后自动生成的 aria-label 不更新 | zh→en 后 aria-label 仍是 `停止`（`t()` 已是 `Stop`） | 用 `WeakMap` 记住"自己生成的"标签：只刷新自己写的，调用方显式设置的永不覆盖 |
| B11 | 异步模块测试被同步 runner 当作通过 | **实测**：把某模块改成语法错误后旧写法仍打印 PASS（失败只表现为未处理拒绝）；补上 stub 后更发现 `app.js` 一直在导入失败却记 PASS | 改用 `await testAsync`；并升级为"每个模块 `node --check` + 全部导入 + **静态校验每条 import 的具名符号真的存在**"（app.js 需要真实浏览器，只做后两项——它导入时不建 SSE 连接就无法通过，这是它自己的依赖） |

**本轮新修的 5 项（第五轮复审指出、交付包未覆盖）**：

| ID | 缺陷 | 复现证据（修复前） | 本轮处置 |
|---|---|---|---|
| D03 | rg 在读循环**顶部**超时只置 `stoppedEarly`，不置 `timedOut`，于是部分结果被当成完整成功 | burst fixture（3 匹配 + 4000 行噪声 + 5 匹配）：**两引擎、40/10/3/1ms 全部**返回 `ok=true`、**0/5 个尾部匹配**、且**完全不提超时**——搜索被截断却报"成功" | 顶部 deadline 出口与 Read 等待超时统一置 `timedOut`，走同一个明确报错。用例断言"要么完整（含尾部匹配且无超时），要么明确报超时且 `ok=false`"，并用**回退验证**确认旧代码会失败（旧代码报 `(no matches)`） |
| D02 | JSON 值里的**转义引号**让脱敏提前结束；数组值完全不脱敏 | `{"token":"prefix\"SECRET_TAIL_9z"}` → 尾部泄漏；`password="a\"SECRET_TAIL_9z"` → 泄漏；`{"token":["SECRET_TAIL_9z"]}` → **整条不脱敏** | 值模式改为**转义感知**的 `"(?:[^"\\]|\\.)*"`，并被允许匹配数字/字面量/数组/扁平对象（数组整段替换成 `[redacted]`，日志过度脱敏无害）。15 个固定装置（含 `\\`、`\u`、嵌套、数组、`client_secret`、`access_token`）**0 泄漏**，普通文本（含 `webtoken: this is fine` 之外的 5 例）保持不变；`webtoken:` 这类**过度**脱敏是既有行为、方向安全，未改 |
| Q02 | i18n 引用存在性测试只扫 `.js`，抓不到只在 HTML 里引用的键 | 实测：**61 个键里 52 个只在 `index.html` 里引用**，包括当初丢掉的 `files.title`——旧测试对这 52 个键没有任何保护 | 同时扫 `data-i18n` / `data-i18n-title` / `data-i18n-ph` 与 JS 字面量（含 `t("key", arg)`，而"紧接 `+`"的才是动态前缀）。**回退验证**：删掉中英两份 `files.title` 后新测试失败并指名 `index.html data-i18n: files.title`（旧测试会全绿） |
| D01 | 排空器关闭在超时后调用同步 `PowerShell.Stop()`，理论上该调用自身无界 | **两引擎均未复现**：写端占着 stderr 管道且一字节不写时，`Close` 实测 63–138ms 就返回（预算 500ms+1000ms） | 仍然做了**针对性加固**：drain 现在保存 Reader，关闭时**先 Dispose Reader** 让阻塞中的 `Read` 结束（这才是"写端占着管道"场景下真正的解法），`Stop()` 退化为最后手段，三条等待都有明确上限。用例覆盖"静默写端"这一形状（如实标注：它在本机修复前也会通过） |
| N01 | 新 R06 内存断言的**取极值采样**从公式上不能保证"回退必然失败"，且 `post-call GetTotalMemory` 既不是峰值也不是分配总量 | 审查方给出的是逻辑反例；本轮**实测**换用累计分配量后确认它在本实现上不可用——PowerShell 逐字符循环自身的解释器开销约 **1.8GB**，会淹没要检测的 40MB 行 | 改测**进程峰值工作集**（不可能被一次回收掩盖），并在同一次运行里用"单独持有一行（2000 万字符）"做**机器自校准**：断言 `readerPeak < linePeak/2` 且 `linePeak > 20MB`（校准无效则断言失去意义）。并且最终改成**差分**测量：小文件基线、该文件、单独持有一行各在自己的新鲜进程里测（峰值只增不减，跨进程才能干净相减），断言「该文件相对基线的增长 < 单行峰值的一半」，这样引擎自身开销两边都有、自动抵消。第一次上 CI 时绝对峰值写法在 5.1 runner 上就撞了这一点：修复版 76.7MB vs 单行 38MB（同一实现本机只有 12MB）——**它暴露的是真问题**：当时的实现用 PowerShell 逐字符循环数 2000 万字符，工作集涨得比整行还多，与「流式、常量内存」的原意不符。因此顺带**改进了实现**：逐字符循环换成 .NET 侧按块正则计数（同样保留 CR/LF/CRLF、BOM、跨块 CRLF 与末尾无换行的全部语义，13 个取值用例 + 4 个编码用例 + 2 个跨块用例逐条对齐）。差分实测（两引擎 × 3 次 × 3 种实现）：修复版增长 8–15MB、单行 50–80MB；`ReadAllLines` 48–140MB、`ReadLine` 49–141MB，**三种 mutant 全部 FAIL**，其中 `ReadLine`/`ReadAllLines` 的 `count` 正确、只靠峰值被判失败（正是旧公式漏掉的那一类） |

**D01 的如实标注**：审查方的触发条件（写端保持管道打开、不输出）在两引擎都**没有**复现出阻塞，所以本轮不能说"D01 已确认并修复"；能说的是**关闭路径现在结构上有界**（先释放 Reader 结束阻塞读，再限时等待，最后才 Stop），并有一条覆盖该形状的用例。真正无法界定的部分（PowerShell 内部 `Stop()` 自身若有未完成等待）只有在实测能复现时才谈。

**验收**：合计 **297 PowerShell**（5.1 与 7 均通过）+ **71 前端**（`node tests/js/run-js-tests.mjs`）。本轮新增 7 个 PowerShell 用例（`tests/static-review-tests.ps1`）与 9 个前端用例（`tests/js/audit-regression.mjs` + i18n/模块守卫升级）。回退验证：B01/B02/B03/S01/D03 各只让对应用例失败；Q02 让 i18n 用例失败；N01 用三种 mutant 在两引擎下全部失败。

**本轮仍有的范围限制（如实保留）**：

- D01 未复现出阻塞（见上），加固属于"结构上有界"，不是"已复现的故障修复"
- `{,}` 会被 JSONC 解析器当成空对象（尾逗号宽容性，与配置文件同一解析器）；因此 rewind 的防护落在**字段校验**（`keepUserTurns` 必填非负整数）而非"体是否合法"上——`{}` 也一样会被拒绝
- `/api/product/download` 的 8MB 上限检查仍在读取**之前**按文件大小做一次；读取后再比对字节长度为防御性冗余，未回退验证
- B04/B05/H01 的 SVG 名称问题在本仓库当前**没有**从不可信输入可达的路径（服务端 `/api/commands` 不下发 `icon`，`data-icon` 全部来自静态 HTML），属于潜在崩溃与纵深加固，不是已证实的可利用漏洞
- `webtoken:` 这类含 `token` 子串的普通词仍会被过度脱敏（既有行为，方向安全）

## 第二十二轮迭代（2026-12-20）

来源：`topt_5989f60da318_review.html`（针对 `5989f60` 的第二轮静态复审，附 `audit/report.html`、`audit/review.patch` 与修复源码包）。这版交付**没有**行尾陷阱：包内文件仍是 LF，但因为内容差异规范化后正好是它声称的 6 个改动文件 + 1 个新测试文件（其余 90 个文件逐字节相同），所以本轮同样只按内容采纳、不整包覆盖。它列出的 8 项（R2-S01…R2-Q01）**在本机逐条复现后全部属实**，全部采纳。

**采纳的 8 项（均先复现真实缺陷，再修）**：

| ID | 缺陷 | 复现证据（修复前） | 本轮处置 |
|---|---|---|---|
| R2-S01 | 共享 `HttpClient` 自动跟随重定向，凭据头可能被转发到别的源 | 本机双源实测：`127.0.0.1` 返回 302 指向 `localhost` 的另一源，目标源**收到** `x-api-key` 与 `Mcp-Session-Id`（`Authorization` 被 .NET 清空）；PS 5.1 与 7 行为一致；走 `Invoke-OcHttp` 的真实调用同样到达第二源 | 请求头按"公开白名单"分类（只有 `accept`、`accept-language`、`accept-encoding`、`content-type`、`user-agent` 算公开，其余按私有），私有头请求改用 `AllowAutoRedirect = false` 的独立客户端，收到 3xx 直接报错并提示配置最终 URL |
| R2-S02 | 日志脱敏漏掉嵌套值与转义键名 | `{"token":[["…"]]}`、`{"token":{"a":{"b":"…"}}}`、`{"to\u006ben":"…"}` 都把秘密留在日志里（旧正则只吃一层括号） | 新增 `Protect-OcJsonLogFields` 扫描器：整段替换值（引号转义感知、括号配平、裸值到分隔符），键名先做 JSON 反转义再比对 |
| R2-S03 | 诊断导出与日志脱敏规则不一致 | `/doctor` 导出路径用的是更弱的一套规则（不含嵌套/数组形状） | `Protect-OcDiagnosticText` 复用日志扫描器，`-SkipConfiguredSecrets` 保住"诊断不读用户配置里的凭据"这一语义 |
| R2-B01 | rewind 的 `keepUserTurns` 接受布尔与小数 | `false`→0、`0.4`→0，照常删除会话 | 专用 `ConvertTo-OcWebNonNegativeInt`（拒绝布尔/字典/数组/小数/负数/NaN/溢出/非数字串），路由层返回 400 |
| R2-B02 | 显式 `version` 非法时抛错或静默跳过 CAS | `[int]` 强转把 `false`→0、`0.4`→0；`"abc"` 直接从路由抛出，**没有响应** | 8 条带版本的会话路由在**进入路由前**统一校验（非法 400）；显式 `-1` 不再等于"跳过检查"，省略字段才是 |
| R2-S04 | `/api/permission` 没有"待决"比较，`deny` 可被后来的 `always` 覆盖 | 先 `deny` 再 `always` → 条目被覆盖为允许，且"始终允许"被装上 | 条目共享 `SyncRoot`，只有 `pending` 能转成终态、先到者胜，晚到返回 409 |
| R2-B03 | 提问的答复/取消可被后来的请求覆盖 | 先答复再 `cancel`（或再答复）→ 覆盖成后者 | 同一条终态转换（`Complete-OcWebPendingEntry`）；`/api/cancel` 与超时清理走同一路径（`Remove-OcWebExpiredEntry`） |
| R2-Q01 | 上一轮新增的模块守卫**在目标模块不存在时通过** | 给 `app.js` 注入 `import { ghost } from "./no-such-module.js"`：旧守卫 exit 0 打印 PASS；修好后同一变异体 exit 1 并指名 `app.js imports a missing or unloadable module no-such-module.js` | 抽出 `collectModuleImportIssues`：缺失/不可加载的目标也报错，并支持单引号导入、别名与默认导入 |

**交付自带的 10 条 PowerShell 回归测试从未被执行过**（其作者环境没有 PowerShell）。本轮落地时逐条跑过，发现并修正 1 处：

- `@{value=[decimal]'1.0000000000000000000000000001'}` 这条"必须拒绝的小数"在 .NET Core 上**字面量本身就被折成 1**（5.1 保留精度），断言的是已经舍入的值 → 改成可移植的 `[decimal]'2.5'` 并注明原因
- 其余 9 条通过，包括 6 runspace + `Barrier` 的真并发"只有一个赢家"

**本轮额外处理（审查未提，我在验收时发现）**：

- 单引号键名同样按凭据键处理：`'token':'SECRET'` 在旧版与交付版里都会原样留下（既有缺口，与 R2-S02 同类）→ 键名引号改为可选匹配，并加断言
- 补**端到端**重定向测试（新增 `tests/redirect-target.ps1` 双源子进程）：私有头请求必须被拒且**第二个源从未被访问**；只有公开头的请求必须**照常跟随**（确保不是"一律拒绝重定向"的过度修复）。两条都有反证：把 `AllowAutoRedirect` 改回 `$true` 后立即 FAIL

**本轮仍有的范围限制（如实保留）**：

- **不带引号的多词裸值**仍只脱敏到空白为止（`token: word TAIL` 的 `TAIL` 留下）；这类形状与自由文本难以区分，与"把诊断信息整行吃掉"相比选择保留（带引号的多词值已完整脱敏）
- "带凭据就不跟随重定向"是**保守**策略：`authorization` 也算私有头，尽管实测 .NET 跨源跳转时会清掉它。代价是配置了自定义头/`Authorization` 且依赖 301/302 的端点会看到明确报错（把最终 URL 写进配置即可）——这是有意取舍：不把最重要的凭证交给框架的"当前行为"来保护
- R2-B02 让显式 `version: -1` 变成 400。自带 UI 只在版本已知（≥0）时才发送该字段（`api.js`），因此不影响自身；外部脚本若曾用 `-1` 表示"不检查"，需要改为**省略**字段
- 第 8 项（R2-Q01）是**上一轮自己**加的测试缺陷，不是产品代码缺陷，已如实记在此处

## 第二十三轮迭代（2026-12-21）

来源：`topt_c32c8313d966_review.html`（针对 `c32c831` 的第三轮静态复审，附 4 项修复与 `audit/review.patch`）。这版交付**仍是 LF 包**（本仓库是 CRLF），但内容差异规范化后正好是它声称的 7 个改动文件 + 1 个新增测试文件（其余 91 个文件逐字节相同），因此仍只按内容采纳、不整包覆盖。它列出的 4 项**在本机逐条复现后全部属实**，全部采纳。

**采纳的 4 项（均先复现，再修）**：

| ID | 缺陷 | 复现证据（修复前） | 本轮处置 |
|---|---|---|---|
| R3-S01 | 单引号键已识别，但**单引号值**仍会漏出尾部 | 5 个夹具全部泄漏：`{'token':'first QUOTED_SECRET_A'}` → `{"[redacted]":"[redacted]" QUOTED_SECRET_A'}`；`{'token':['x] QUOTED_SECRET_A']}` 在内层 `]` 处提前收尾；赋值形式 `password='a\' ASSIGN_SECRET_A'`、`password='a'' ASSIGN_SECRET_A'` 同样漏 | 值扫描记住字符串的**实际引号**（双/单），容器分支同样记忆引号，支持反斜杠转义与 PowerShell 双写单引号；赋值模式补 `$singleQuoted` |
| R3-S02 | HTTP 异常直接展示原始请求 URL 与重定向 URL | `Error.Message` 含 userinfo/query/fragment 三处的秘密；连接失败文本同样含 `?ticket=`；重定向拒绝文本里我上一轮刚加的 Location 也是原样 | 新增 `Get-OcHttpDiagnosticUrl`（只留协议+主机+路径，非 http(s) 显示 `[non-HTTP URL]`）；`New-OcHttpError` 对 message、状态文本、错误正文回显统一清洗，连接失败/"Request failed"/重定向目标同走一条路径；`Exception.Data` 仍保留真实 URL 与正文供内部使用 |
| R3-B01 | 交付物只有读取前长度检查，约束不了实际读取字节 | 读取层无上限：11.9 MiB 文件被 `ReadAllBytes` 与 `Read-OcTextFile`（`Read-OcJsonFile` 的下层）完整读出；镜像路由语句序列（11 字节元数据 → 换成 12.5 MB → 读取）证明元数据约束不了读取。符号链接复现需管理员权限，本机不可用 | 新增 `Read-OcBoundedFileBytes`/`Read-OcBoundedFileText`：**只读句柄 + 读取过程中**按剩余预算逐块读（最多多读 1 字节判断越界）；`/api/product/download` 与 `Read-OcProductObject` 改走它 |
| R3-Q01 | 模块守卫漏掉副作用导入与再导出，并把注释/字符串当成导入 | 给 `app.js` 加 `import "./no-such-module.js";` → **73/73 误通过**；把同样的导入写进**注释** → **误报 FAIL** | 改为 Node VM 真实静态链接（`SourceTextModule` + `SyntheticModule`，只提供导出名、不执行 app），单/双引号、别名、默认、副作用、再导出、查询串全覆盖，注释与字符串不再误报 |

**关于交付自述的验证状态（需区分）**：交付明确写道其沙箱**没有 node / powershell**，因此"75 项适配断言"与"新增 Node VM 子进程"都是**模型替代**而非原生执行。我在本机原生跑通了：VM 链接方案 11/11 断言正确（含 5 类先前漏报/误报），PowerShell 8 条用例在两引擎通过。

**本轮额外处理（审查未提，我自己加并实际执行）**：

- 交付的新测试文件带 **UTF-8 BOM 与中文字面量**（他们说明是为 5.1 解码中文）。本仓库 `.ps1` 约定是 ASCII-only/无 BOM，故把 BOM 夹具改为**用码点构造**（`[char]0x4E2D + [char]0x6587`），既保住 UTF-8/UTF-16LE/BE 的 BOM 往返验证，又让文件保持纯 ASCII
- 新增"**元数据陈旧不能放大读取**"用例（镜像守卫语句序列：3 字节 → 8 字节 → `-MaxBytes 4` 必须拒绝、`-MaxBytes 8` 必须读全），并新增"**下载路由拒绝超限交付物**"用例（JSON 小文件仍 200、同 id 的超限 `.md` 必须 400 且响应不超过预算）
- 写这三条时我自己的两处断言先错了（把"非凭据键下的秘密"当成必须脱敏、把 `UriBuilder` 无路径时的规范化写法当成缺陷、把两种 format 都期望 400），已修正并注明原因——**是我的测试问题，不是实现问题**
- 顺手加固了上一轮引入的重定向测试 helper（本轮新用例也依赖它）：它此前用**进程号推导端口**，在连续多次运行时观察到 **1/12 次偶发失败**（约 8%），复现不出稳定原因。现在 helper 首选该端口、绑定失败则由系统分配空闲端口并把**实际端口写进 ready 文件**回报给测试；实测：两个首选端口被占后自动改用其它端口，端到端仍 HTTP 200。连续 8 次驱动运行全绿

**本轮仍有的范围限制（如实保留）**：

- 脱敏是**按凭据键名**的结构式扫描，不覆盖非凭据键下的不透明字符串，也不是自由文本 DLP；不带引号的多词裸值仍未扩大遮盖
- URL 清洗保留**路径**（路径段本身可能含秘密，未做识别）；响应正文里与请求 URL 不同的其它 URL 不清洗；`Exception.Data` 仍是真实值，别原样导出
- 字节预算只约束**读取字节数**，不是文件系统沙箱；配置/会话等其它读取路径未纳入（读的是用户自己的数据，且没有 8 MiB 这类预算）；并发替换的**稳定复现**未构造出来，故按"结构缺口已关闭"而非"已复现的远程可利用漏洞"记录
- CI 为前端测试固定 Node 22（`actions/setup-node@8fccf151e3ba8038c300f83b40c8fd1e94f9c5ce`，已核实该 SHA 就是 `v7` 标签指向的提交）；VM 守卫只在 Node 上运行，不影响产品运行时

### CI 复盘：运行 80 / 81 / 82 / 84 红在哪里

这四条红运行**是同一个测试的四次"内存测量"改版**，全部是 `util: a line count is streamed and an unreadable file is unknown`（断言"数行不该把那一行物化"）：

| 运行 | 提交 | 失败断言 | 测量的是什么 |
|---|---|---|---|
| 80 | `28c0c08` | `the count must not allocate the line, the heap grew 14.48 MB` | `GetTotalMemory` **不强制回收**的读数：机器上未回收的垃圾也算进去（本机 2.9-3.4 MB，CI 14.5 MB），取其三次中最便宜的一次还会偏向通过 |
| 81 | `4679117` | 同上，14.5 MB | 该提交只改了注释排版，测试未变，因此同样红 |
| 82 | `1d34038` | `the block has to be released, the live heap grew 128.05 MB` | 强制 GC 后的存活堆，但读数**取在对照轮之后**，而对照把 40 MB 的大对象字符串分配了三次 |
| 84 | `6dd4beb` | `reader peak 76.71 MB against one line at 38.09 MB` | 峰值工作集，且当时实现**仍是 PowerShell 逐字符循环**——这一条是**真信号**：2000 万次解释执行的迭代让 20 MB 文件的工作集涨了 76 MB，超过"一行"本身（约 1.8 GB 瞬时对象） |

因此修复是**双管齐下**（`5989f60`）：实现改为按 8 KB 分块的编译正则（.NET 内运算），断言改为**三个新进程的差分**（小文件基线 / 本文件 / 持有一行），并要求"增量 < 一行代价的一半"。此后 85、86、87 两引擎均绿。

本轮补上余量可观测性：**成功时也在余量不足 3× 时打印实测数字**。此前四次红运行只能靠失败信息本身拿数字，而成功运行什么都不打印——这正是它被反复重设计却始终看不到趋势的原因（本机当前余量：`pwsh` 8.6-15.6×，5.1 增量低于峰值分辨率）。

## 第二十四轮迭代（2026-12-21）

来源：`topt_23d6d1491dfe_review.html`（针对 `23d6d14` 的**扩大范围**复审，19 项问题 + 2 项防御性加固，附 `audit/review.patch` 与两个新测试文件）。交付仍是 **LF 包**（本仓库 CRLF），按内容规范化后差异正好是它声称的 28 个修改文件 + 2 个新增文件（其余 71 个逐字节相同），因此只按内容采纳。

**采纳的 19 项（本机逐条复现后再改）**

| ID | 缺陷 | 我的复现证据（修复前） |
|---|---|---|
| S01 | 文件列表/搜索/桌面打开只查字面路径 | 根目录列表**包含**指向项目外的 junction 条目（`Test-OcFileWithinRoot` 判 False）；`Test-OcPathWithin` 本身已解析链接，故"目录级"场景修复前就已拒绝——真实缺口在**条目/搜索结果级**（只泄名称与大小，不含内容） |
| S02 | 只读并行预检与工作线程的实际权限脱节 | 见下文"交付修复自身的两个缺陷"：worker 用 `-SkipPermission`，且父会话授权**到不了**模块作用域 |
| S03 | 标准/自定义头的凭据不在脱敏范围 | `Cookie:`、`Set-Cookie:`、`Ocp-Apim-Subscription-Key:`、`Proxy-Authorization:`、`Mcp-Session-Id:` 全部原样留存；结构化 `{"headers":{"X-Custom…"}}` 内的未知值也留存（`x-api-key`/`X-Auth-Token` 原本已覆盖） |
| S04 | ForceAsk 可越过显式 deny | `ReadOnly` 下 `Get-OcPermissionDecision bash` = **deny**，而 `Request-OcToolPermission -ForceAsk` 返回 **Allowed=True** |
| S05 | 手动 `!command` 绕过 ReadOnly 与 deny | 修复前 REPL 直接调 `Invoke-OcPowerShellCommand`，没有任何 ReadOnly/deny 检查（代码级 + 其新增测试覆盖） |
| B01 | JSON 错误依赖调用者的 ErrorActionPreference | `ConvertFrom-Json` 在两引擎、`Continue`/`SilentlyContinue` 下**仍是终止性错误**，未复现出"非终止错误漏过 catch"；按显式硬化采纳（`-ErrorAction Stop`），并同步两个 SSE 解析点与三个搜索后端 |
| B02 | 畸形逗号/未闭合注释被"修"成另一个文档 | `{,}` → **`{}`**（畸形文档被当成空对象）；`{"a":1} /* unterminated` → 静默解析为 `{"a":1}`；合法尾逗号 `{"a":1,}` 仍须接受 |
| B03 | 空/仅注释 JSON 验证被判 pass | `empty.json=pass`、`comments.json=pass`（`bad.json=fail`，`null.json` 合法保留） ✓ |
| B04 | 配置净化器在类型检查前调 ContainsKey | `-Mapped $null` → "不能对 Null 调用方法"；`OrderedDictionary` → "不包含名为 ContainsKey 的方法" ✓ |
| B05 | 重复/空调用 ID 导致并行结果错配 | 采纳（唯一非空校验 + 退回串行） |
| B06 | 补全把 `[`/`*` 当通配符 | `@[` **抛** "指定的通配符模式无效: [*" ✓ |
| B07 | 会话前缀被当 glob | 前缀 `abc?`（字面应无匹配）解析到 **abc1.json**；前缀 `*` 报"matches multiple sessions: abc1, zzz1" ✓ |
| B08 | Retry-After 解析/截断顺序 | 巨额数字 `99999999999` 与远期日期都退回**短退避 1**（应为 15）✓；修复后另有残留，见下 |
| B09 | 无摘要的搜索结果偷下一条的摘要 | 夹具第一条标题 "First has no snippet" 却拿到 `SECOND_RESULT_SNIPPET` ✓ 两引擎一致 |
| B11 | preset 导出路径未去外围引号 | 命令路径未稳定复现（直调函数本身就容错引号）；采纳其一行的 `.Trim().Trim([char]34)` 与导入分支对齐 |
| B12 | 无命令映射的编辑批准 | 三层一起收紧（API/审批/工具核心只允许 builtin bash；deny 的编辑在记授权前拒绝） |
| B13 | 并行实例在启动成功前不受 finally 管理 | 采纳（创建后立即登记 job，再 AddScript/BeginInvoke） |
| B14 | `Keys`/`Values`/`Count` 数据键遮蔽集合属性 | `ConvertTo-OcHashtable` 遇到 `Keys` 数据键时**丢字段**（`{"other":1}` 消失，反而把数据当键）；`Format-OcToolArgs` 用数据当键名 ✓ |
| H01 | ZIP 只信声明长度 | 采纳：解包前按**实际读取字节**校验（两处安装路径 + 独立安装器各自的读取器） |
| H02 | 真实 TCP 对端须为 loopback | 采纳（IPv4-mapped IPv6 归一化；合成测试对象保留测试缝） |

**交付修复自身的两个缺陷（我的原生运行才发现，其作者环境无 PowerShell/Node）**

1. **Retry-After 的 `Math.Min` 重载溢出**：交付写法 `[Math]::Min(15, [Math]::Ceiling($seconds))` 在 PowerShell 里会把 `Min` 绑到 **Int32 重载**，远期日期的 `3155673600` 转 int 溢出抛异常 → 被函数自身的 `catch` 吞掉 → 仍然退回短退避。**这正是它想修的缺陷**，而它自己的新测试就断言 15。改为 `[Math]::Min(15.0, …)`（double 重载不可能溢出）。
2. **worker 的父会话授权写错了作用域**：`$script:PermissionAlways = …` 写在 worker 的**调用方作用域**，而 worker 的工具内部走**模块作用域**（worker 先 `Import-Module`），模块的那份仍是空的。本机作用域探针：同样授权下"调用方作用域赋值"后 plan 仍为 **ask**，"模块作用域赋值"后才变 **allow**。新增 `Set-OcPermissionAlways`（模块作用域 setter）供 worker 调用。

**交付的两个新测试文件在真套件里根本跑不起来（同样因其环境无 PowerShell）**

- 24 条 PS 用例里 **23 处**用 `& (Get-Module OpenCodePS) { … }` 进入模块作用域，但套件是 **dot-source 架构**：主 runspace 从未导入该模块（唯一的 `Import-Module` 在某个测试的**子 runspace** 里），所以这些用例在断言前就崩（"& 后面的表达式生成了无效对象"）。改为在当前（即模块状态所在的）脚本作用域执行，并在文件头注明原因。
- 1 条用例把局部变量命名为 `$home`——PowerShell 变量名**不区分大小写**，这就是只读自动变量 `$HOME`，赋值直接失败。改为 `$homeDir`。

**这轮改动打破的两条既有测试（已一并修好）**

- `security: a parallel batch authorizes the same resources as a serial call`：父进程预检要求**每个调用都是 allow** 才走并行，而 worker 用自己的（新加载）配置复核时看不到父进程**内存中**的策略改动（本例 `permissions.sensitive`），把本应允许的读取判成拒绝。改为 worker **只在 fresh deny 时拒绝**（父进程的预检就是授权决策），并按上面第 2 点把父会话授权真正送进模块作用域；`Invoke-OcTool` 仍走 `-SkipPermission`，所以"新 deny 优先"的防护保留（其新增用例正是断言 deny 被拒 + 数据不外泄，仍然通过）。
- `log: secrets are redacted by structure, quoted values included`：交付新增的"整行头脱敏"把 `authorization: Bearer <secret>` 里的 **scheme 词**也吃了（既有测试与 `docs/security.md` 都要求 `Bearer [redacted]`）。拆成两条规则：`authorization`/`proxy-authorization` 保留 scheme 词，其余凭据头整值遮盖。

**验证**：PS 7 **338/0**、PS 5.1 **338/0**、前端 **80/0**（新增 5 条真跑 `app.js` 刷新函数的用例）；24 条新 PS 用例全部原生执行。作者自述"24 项确定性源码检查通过"不能替代原生运行——本轮就是在原生运行里发现上述 4 个问题（2 实现 + 2 测试）。

**保留的范围限制（如实记录）**：脱敏仍是按名称/结构的扫描（自由文本任意秘密、非凭据键下的不透明字符串不在覆盖内，可能过度遮盖）；`headers` 映射中的未知值按私有处理；文件边界不承诺关闭所有 TOCTOU/硬链接；ZIP 加固是"解包前读实际字节"，未证实存在 ZIP bomb，也不含硬 IO 超时；loopback 检查不替代反向代理自身的鉴权；`Exception.Data` 仍是真实值。
