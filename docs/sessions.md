# 会话、撤销与压缩

会话保存与恢复、文件快照撤销、上下文压缩与导出。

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

---

[← 返回 README](../README.md)
