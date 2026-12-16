# topt

用**纯 Windows PowerShell** 重构的编码 agent，参考 [opencode](https://github.com/anomalyco/opencode) 的能力模型与配置习惯，但**不调用 opencode.exe，也不依赖 node/npm**。

> 非官方项目，与 opencode 团队无隶属关系。
>
> **定位**：零额外 agent 运行时、便于审计与 Windows 环境纳管，提供只读模式与权限审批，适用于**受控开发环境**。它**不宣称**自动满足所在单位的 GPO / 应用控制策略，不宣称沙箱化恶意代码，不宣称同机零信任，也不宣称绝对无数据外发；风险取舍与威胁模型见 [安全](docs/security.md)，逐项状态见 [修复记录](docs/repair-log.md)。

## 特性

| 能力 | 说明 |
|---|---|
| 直接运行 | `powershell -File .\True_Opencode_Powershell_Terminal.ps1`，无需安装、无需包装 exe |
| 一键安装 | `irm https://raw.githubusercontent.com/kahnzhang143/topt/main/install-online.ps1 \| iex` 一条命令装到 `%LOCALAPPDATA%\topt`，生成 `topt` 启动器并加入 PATH；**再运行一次就是升级**（覆盖安装、旧副本保留成备份） |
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

**重复运行同一条命令就是升级**：安装目录带着 `install.ps1` 自己的标记，会被当成「自家上一个版本」接受，先暂存新副本再切换上线（旧副本保留成备份，确认没用到才清理），所以不需要额外的「更新」开关；运行结束会打印版本是**变了还是没变**。

## 文档

详细的主题文档都在 `docs/` 下；README 只保留特性、环境要求、快速开始、文档，以及与 opencode 的关系。

| 文档 | 内容 |
|---|---|
| [`docs/configuration.md`](docs/configuration.md) | Provider 配置（优先级、内置模板、自定义服务商）、交互式向导、非交互运行与 Databricks CLI 授权 |
| [`docs/web.md`](docs/web.md) | Web 界面：能力一览、本地接口、浏览器加固与终端状态行 |
| [`docs/workspace.md`](docs/workspace.md) | 工作区切换，以及项目与运行时目录结构 |
| [`docs/commands.md`](docs/commands.md) | 交互命令与输入技巧 |
| [`docs/tools.md`](docs/tools.md) | 内置工具、输出上限与高级选项 |
| [`docs/permissions.md`](docs/permissions.md) | allow / ask / deny 规则与只读模式 |
| [`docs/sessions.md`](docs/sessions.md) | 会话、撤销、上下文压缩与导出 |
| [`docs/subagents.md`](docs/subagents.md) | `task` / `tasks` 只读子代理 |
| [`docs/mcp.md`](docs/mcp.md) | MCP（stdio 与 Streamable HTTP） |
| [`docs/extensions.md`](docs/extensions.md) | 插件、Skill 与自定义命令 |
| [`docs/memory.md`](docs/memory.md) | 记忆与 AGENTS.md 指令 |
| [`docs/first-batch.md`](docs/first-batch.md) | `-Doctor` / `/doctor`、`/context` 与内置文本技能 |
| [`docs/product-workflows.md`](docs/product-workflows.md) | 提案/校验/交接、预算/检查点、团队预置、兼容性检查、本地文档与发行包 |
| [`docs/liquid-glass.md`](docs/liquid-glass.md) | 浏览器本地生效的玻璃材质（均衡/轻量/关闭）与自动降级 |
| [`docs/security.md`](docs/security.md) | 信任边界、敏感文件、链接解析与安装保护 |
| [`docs/testing.md`](docs/testing.md) | 测试覆盖与运行方式 |
| [`docs/troubleshooting.md`](docs/troubleshooting.md) | 已知限制与故障排查 |
| [`docs/repair-log.md`](docs/repair-log.md) | 历次代码审查与逐轮修复记录，含「已修 / 已知未修 / 有意接受 / 可选增强」四种状态 |

## 与 opencode 的关系

本项目参考了 opencode 的产品能力与配置字段（`providers`、`models`、`permission`、`mcp`、`agents` 等），但代码是独立的 PowerShell 实现：

- 不执行 opencode 的 JS/TS 代码
- 不支持 opencode 的 npm 插件包与 `package` 运行时
- `providers.<id>.package` 仅用于推断协议类型
- 仅实现 opencode.json 的一个实用子集，未知字段会被忽略


