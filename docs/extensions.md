# 扩展（插件、Skill、自定义命令）

PowerShell 插件、SKILL.md 与自定义斜杠命令。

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

工具条目透传的字段：`name`、`description`、`parameters`、`handler`、`permission`、`resource`（scriptblock，从参数计算鉴权资源）、`pathResource`（`true` 表示该工具的资源就是文件路径，参与别名 deny，见 [权限](permissions.md)）、`hidden`。只有这些字段被透传，类型不符（例如 `resource` 不是 scriptblock）会被拒绝并记录日志，而不是静默丢弃。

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

---

[← 返回 README](../README.md)
