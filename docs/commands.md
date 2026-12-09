# 交互命令

CLI 交互命令与输入技巧。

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
| `/language en\|zh` | 切换**界面**语言（默认英文），写入用户配置 |
| `/clear` / `/exit` | 清屏 / 退出 |

界面语言（`ui.language`）只管菜单、状态行等程序自带的文字。**模型回复与 `question` 提问的语言跟着你打字用的语言走**：你用中文写，回复和选项就是中文；用英文写就是英文。两者相互独立，模型思考用哪种语言都不影响。

输入技巧：

- `@path/to/file`：把文件内容附加到下一条消息（支持 `@"path with space"`）
- `@image.png`：附加图片（PNG/JPEG/GIF/WebP，最大 5MB，需模型支持视觉）
- `!command`：直接在当前项目执行 PowerShell，不经过模型
- 输入 `/`：在提示符下方列出全部命令
- 输入前缀后按 `Tab`：列出匹配的命令、模型、provider 或 `@文件`
- `Tab`：补全 `/命令`、`@文件`、模型名、provider、agent、skill
- `Ctrl+Enter`：换行；行尾 `\` 也可续行
- `Ctrl+C`：取消当前请求（在支持的宿主中）

---

[← 返回 README](../README.md)

## Diagnostics and context

- `/doctor` — offline environment check; `/doctor online` explicitly calls the configured API and may be charged.
- `/context` — last-request metadata or a pre-request path inventory, not a body dump.

Standalone CLI: `-Doctor [-Json]` or `-DoctorOnline`. [Details](first-batch.md).

## Product workflows

See [product workflows](product-workflows.md) for /why, /propose, /apply, /verify, /deliver, /checkpoint, /budget, /preset, /compat, /index, /finddoc and /knowledge. Destructive operators require user invocation and retain current policy/ReadOnly. See [material modes](liquid-glass.md) for browser-local low-load appearance.
