# 记忆与指令（AGENTS.md）

项目/全局记忆与 AGENTS.md 指令文件。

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

---

[← 返回 README](../README.md)
