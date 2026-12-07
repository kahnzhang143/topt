# 权限

allow / ask / deny 规则与只读模式。

## 权限

默认：

- `read` / `grep` / `glob` / `list` / `lint` / `task` / `skill` / `memory` / `todo` / `question`：允许
- `edit` / `write` / `bash` / `webfetch` / `websearch`：询问
- 项目外路径：询问
- 敏感文件（`security.sensitivePatterns`，默认含 `.env`、`*.pem`、`*_key`、`id_rsa` 等）：额外再询问
- `websearch` / `webfetch` 的输出同样受上面所有限制；`grep` 会**跳过**敏感文件并把跳过数量写在结果里，所以敏感内容不会经由搜索进入上下文

> 敏感文件规则是**附加**限制，不会替换工具本身的动作：因此 `-ReadOnly`（以及 `plan` / `review` 这类只读 agent）对敏感文件的写入依然会被拒绝，而不是因为匹配到敏感模式就放行。

配置示例：

```json
{
  "permissions": {
    "read": "allow",
    "edit": "ask",
    "bash": {
      "*": "ask",
      "git status*": "allow",
      "git diff*": "allow",
      "rm -rf*": "deny"
    },
    "webfetch": "allow",
    "external_directory": "ask"
  }
}
```

规则使用 PowerShell 通配符，**最长匹配优先**（长度按数值比较，所以 `git push *` 一定盖过 `git *`）。确认时：

- `y` 本次允许
- `n` 拒绝
- `a` 本会话始终允许该动作+资源
- `e` 仅 `bash`：编辑命令后再执行

Web 端默认与 `-Yes` 等价（自动批准，因为它只监听 `127.0.0.1`）。打开「设置 → 高级 → 界面 → Web 端弹卡片确认」（`ui.webPermissionPrompt`）后改为在对话里弹卡片：**允许一次 / 本会话始终允许 / 拒绝**，`bash` 还可以顺手改命令；卡片未作答期间模型会一直等（受 `options.questionTimeout` 限制，超时按拒绝处理）。

CLI 开关：

- `-Yes`：自动批准所有 `ask`（`deny` 仍然拒绝）
- `-ReadOnly`：禁止 `edit` / `write` / `bash`，也禁止切换工作区

`plan` agent 默认拒绝编辑；`explore` 子代理只拿到只读工具。

---

[← 返回 README](../README.md)
