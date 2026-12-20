# 安全

信任边界、敏感文件、链接解析、状态契约与安装保护。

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
- Web 端只接受来自本机页面的请求：校验 `Host`、`Origin`、`Sec-Fetch-Site`，并拒绝非 `application/json` 的 POST（**缺 `Content-Type` 或无 `Host` 也拒绝**）。媒体类型要求**恰好是** `application/json`（`; charset=...` 等参数忽略），不是"包含"它：`text/plain; application/json`、`application/jsonp` 这类都拒——`text/plain` 属于 CORS 安全列表类型，跨站页面**无需预检**就能发出来，而这正是这条检查要挡的形状。**回环地址不区分端口**（`127.0.0.1` / `localhost` / `::1` 都放行），所以端口转发、`localhost` 与 `127.0.0.1` 混用都不会误伤；外来 `Host` / `Origin` 或 `cross-site` 一律 403，并在响应体里写明原因（浏览器会直接把这句显示出来）。需要从机器名或局域网地址访问时，把它们加进 `ui.webAllowedHosts`（逗号分隔，例如 `desktop-abc,192.168.1.9`；也可以写 `mybox:7788` 或 `http://mybox/`，端口与协议前缀都会被忽略，见 `Get-OcWebAllowedHostValue`）
- 所有 `POST` 的请求体在**进入任何路由之前**统一校验：必须是 JSON **对象**，非法 JSON / 标量 / 数组直接 400（超预算 413、读取超时 408），空体等同 `{}`。此前每个路由各自读体、各自决定是否检查 `__error`，没检查的路由会把"解析失败"读成"没有字段"——`POST /api/session/rewind` 传一个 `{` 会返回 200 `{"remaining":0,"removed":"u1","ok":true}` 并把整段会话历史清空（因为 `keepUserTurns` 缺失时默认 0 = 一个回合都不留）。同一类问题在**合法**空对象上也存在，因此 `keepUserTurns` 现在是**必填的非负整数**，缺失、写错字段名或非法值一律 400（实测：`{}`、`{"keep":2}`、`{"keepUserTurns":"abc"}`、`-1` 都曾返回 200 并清空会话，或让异常逃出路由、连响应都不写）
- Web 端默认自动批准（等同 `-Yes`）；需要逐个确认时打开 `ui.webPermissionPrompt`
- `/connect` 默认用 Windows DPAPI 加密 API key；同一 Windows 用户可解密，能防止顺手查看和配置同步泄露，但不能防同一用户下的恶意程序。向导**先落盘、成功后才切换当前会话**：加密或保存失败时不仅磁盘没变，当前会话也仍然用原来的 provider（不会再出现「提示未保存、但本会话已换用新 provider 与 key」的状态）；只有明确选择「仅当前会话」时才刻意只改内存
- 高级选项里的 `search.apiKey` 同样走 DPAPI（留空不修改；`{env:VAR}` 占位符保持原样以便从环境变量解析），不会回显给浏览器
- 需要跨机器同步 key 时，向导提供明文写入选项 `[4]`；启用前请自行评估风险
- 敏感文件默认额外确认：`.env`、`.env.*`、`*.pem`、`*.key`、`id_rsa`、`.git-credentials`、`*.pfx`、`*.p12`、`secrets.*`；`@file` 附件也走同一检查
- 敏感文件规则是**附加**限制：`-ReadOnly` 与 `plan` / `review` 只读 agent 对敏感文件的写入依然会被拒绝（不会因为命中敏感模式就被放行）
- 并行的只读工具（read / grep / glob / list / lint）只在**全部路径都在项目内、且这次调用的鉴权结果是 allow** 时才并行：敏感资源需要 `ask` 或 `deny`、任何路径在项目外、或装着插件时一律退回串行并正常询问（显式写成 `allow` 的敏感资源仍然可以并行，这是规则的意图）。子代理（`task`）与并行子任务（`tasks`）同样走父会话的权限状态，不再无条件跳过检查或强制自动批准
- `tasks` 的结果是**逐项状态**：每个子任务在自己的 runspace 里返回结构化的 `ok` / `errorCode`，父进程据此汇总——**全部失败**时整个调用报 `ok=false` / `TOOL_ERROR`，**部分失败**时保持 `ok=true` 并在正文里加一行 `[N of M task(s) failed]`，失败项的标题写成 `### <描述> [failed: <错误码>]`（模型能自己看出是哪一项失败、要不要重试）。所有子任务参数在**启动任何 worker 之前**校验，启动失败也不会漏掉已启动 runspace 的回收
- 大输出会自动保存到 `%USERPROFILE%\.topt\outputs\`，保留 7 天或最多 200 个文件，模型可按需读取完整内容
- `bash` 工具仍拥有当前用户权限，文件级敏感检查无法阻止 `Get-Content .env`；对不信任仓库请配合 `-ReadOnly` 和权限规则
- `webfetch` 现在**仍可**访问 `127.0.0.1` 与局域网地址（按你的选择保留），需要收紧时用权限规则把 `webfetch` 设为 `deny`；响应体改为有上限地读取（2 MB 硬上限 + 读取超时，`Read-OcHttpText`），超大或卡住的响应不会再拖垮回合。MCP HTTP 响应、搜索后端响应与错误响应体同样走这个读取器。**SSE 流式响应是分层的**：按块读取并自行切分 CR / LF / CRLF，单行上限 1 MB、单条流上限 64 MB，超限**报错**而不是静默截断（`Read-OcSseStream`）；这些上限远高于真实 provider 的增量消息。**外部进程的输出同样有硬截止**：`grep` 的 stdout 用「剩余预算」等待（同步 `Read` 无法被计时器打断，所以超时前必须异步读），**所有 deadline 出口统一报超时**——包括在两次读之间到点的那条路径（此前它只标记"提前停止"，会把被截断的部分结果当成完整成功返回，D03）；被排空的 stderr 只保留最后一段（`Start/Close-OcBoundedDrain`：先释放 Reader 结束阻塞读、再限时等待、最后才 `Stop`，且从不读 `Task.Result`）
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
- **结束进程树要先能证明归属**（`Stop-OcProcessTree` / `Get-OcMcpDescendantProcesses`）：Windows 会保留「父进程已退出」的那个 PID，所以按 `ParentProcessId` 查出来的候选里会混进无关进程——实测把 `csrss`、`dwm`、`winlogon`（它们记录的是一个早已回收的 session manager PID）当成子进程去停。现在每一层都要求候选的**创建时间落在 root 的 [启动, 退出] 窗口**（±2 秒宽限；root 仍在运行时窗口末端取「现在」），**读不到创建时间就不算我的**（只在日志里 WARN，不动任何进程）。MCP 清理、rg 超时清理、Web worker 回收共用这一套规则
- Web 端**不做**同机进程鉴权（没有启动令牌 / Bearer）：按你的选择保留现状，来源校验只防跨站页面与 DNS rebinding，挡不住同一台机器上其他本地进程伪造 `Host: 127.0.0.1:<port>` 直接调用 API。需要更强的隔离时，用独立 Windows 账户或防火墙限制本机回环访问
- 调试日志（`options.debugLog` 开启时）在**写出前统一脱敏**：配置里的凭据值、以及形如凭据的文本（`Bearer …`、`sk-…`、`gh*_…`、JWT、`api_key/password/secret/token = …`）都会被替换成 `[redacted]`，每行折叠成一行并截断（工具参数只保留约 300 字符的预览）。脱敏按**结构**匹配，不只是裸 token：带空格/引号的值（`password="correct horse battery staple"`）与 JSON 形状的字段（`{"token":"…"}`）同样被替换，`Bearer` 之后只脱敏凭据本身。值模式**转义感知**（`"(?:[^"\\]|\\.)*"`）：JSON 值里的 `\"` 不再让匹配提前结束，数组/数字/字面量值也一并脱敏——此前 `{"token":"prefix\"SECRET"}`、`{"token":["SECRET"]}` 都会把秘密留在日志里（D02）。这是**一个入口**（`Write-OcLog`）上的处理，所以工具参数之外的例外文本、WARN 与 MCP 非 JSON 输出同样被脱敏——失败路径才是最容易把令牌写进日志的地方。含 `token` 子串的普通词（`webtoken:`）会被**过度**脱敏，方向安全
- 项目里的 `AGENTS.md` / `instructions` 仍然会被加载（这是提示词注入面），只信任你读过的仓库
- 自定义命令（`.opencode/commands/*.md`）与 skills 走同一套规则：每个命令根目录先过 `Test-OcContextRoot` 鉴权（解析后越出授权根的目录直接忽略并记日志），每个文件过 `Read-OcContextFile`（敏感文件与越权路径同样跳过）。命令**同名时按根目录顺序覆盖**，而**项目内**的命令目录本身就在上面那条提示词注入面之内——在不可信仓库里启动会加载它的命令模板，请只信任读过的仓库。命令缓存是会话级的，切换工作区会 `Reset-OcCustomCommands` / `Reset-OcSkills` 清掉，不会把上一个工作区的命令带过来
- 浏览器端加固：所有响应（静态资源、JSON、SSE、503）都带 `Content-Security-Policy`（`script-src 'self'`、`frame-ancestors 'none'`、`object-src 'none'` 等）、`X-Content-Type-Options: nosniff`、`X-Frame-Options: DENY`、`Referrer-Policy: no-referrer`。UI 无 CDN / 内联脚本 / 第三方字体，所以收紧 CSP 不影响功能；模型输出里的 Markdown 图片仍按你选择照常加载（`img-src` 放行 `https:` 与 `data:`），只在每张图上加 `referrerpolicy="no-referrer"`，不回传 referrer
- 安装目录的链接解析：`install.ps1` 的目标保护不再只比较字符串，而是先**沿路径解析 Junction / 符号链接**（`Get-RealDirectoryPath`），再拿解析后的真实路径去比对盘根、用户目录与仓库自身。一个名字看着无害、实际指向受保护目录的联接点会被拒绝；链接读不到或嵌套过深按不安全处理；相对链接的目标按**链接所在目录**解析（而不是进程当前目录），且盘根解析后保留分隔符（`C:\` 不会被当成「C 盘当前目录」）
- 在线安装（`irm ... | iex`）的信任模型：`install-online.ps1` 本身来自当前分支的 `raw.githubusercontent.com`，它只是**解析并锁定提交 SHA**再下载对应归档（归档内容不可能在下载过程中被换成别的提交），但 TLS 不等于「固定版本 + 发行签名」。用于企业受控部署时请优先用**离线包**（`tools/Install-ToptPackage.ps1`：外部可信 SHA256、可选 `-RequiredSigner` 签名校验、资源上限、仅 HTTPS 且逐跳不允许降级），并从一个你独立信任的来源获取 bootstrap 本身
- 归档的**下载与展开都有界**：在线安装先按归档自身的元数据（条目数 ≤5000、解压后总字节 ≤128 MiB）判断，**再**解压，所以一个体积不大但压缩比极高的归档不会先把磁盘写满才被拒绝；离线包则在**传输过程中**按压缩字节上限中止，且整个传输（含逐跳重定向与首部等待）受一个总时长约束，不只是每次读取超时

---

[← 返回 README](../README.md)
