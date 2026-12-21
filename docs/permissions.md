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

## 几个容易误解的边界

- **`ForceAsk` 不能把 deny 变成询问**：它是宿主/公共 API 上的一个开关（当前产品里没有生产调用点），只能把 `allow` 提升为询问；显式 `deny` 与 `-ReadOnly` 直接拒绝，**不会**调用审批处理器——否则一个"总是允许"的处理器就能绕过 deny 合同。
- **手动 `!command` 是直接用户同意**：不再走模型，也不会重复询问 `ask`；但它**受 `-ReadOnly` 与显式 `deny` 约束**，与 `/commit`、`/undo` 一致（此前 REPL 直接执行，ReadOnly 下也能跑）。
- **编辑命令（`e`）只对内置 `bash` 有效**：其它工具的编辑请求在 API、审批与工具核心三处一致拒绝（不会用"编辑后的参数"去执行原工具）。被 deny 的编辑命令在**记下任何"始终允许"之前**就被拒绝，所以拒绝过的编辑不会留下可复用的授权。
- **并行批次（`task` 之外，`read`/`grep`/`glob`/`list`/`lint` 的批量调用）**：父进程先为每个调用定权限，全部 `allow` 才并行；worker 复核自己的新配置，只有**新的 deny** 才阻止它，父会话的"始终允许"授权随批带过去（见 [安全](security.md)）。需要交互的调用不会进并行路径。

---

[← 返回 README](../README.md)
