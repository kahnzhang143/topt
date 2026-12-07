# 子代理

task / tasks 只读子代理。

## 子代理

主 agent 可以调用 `task` 派发只读子代理，或用 `tasks` 并行运行多个子代理：

- `explore`：探索代码、定位文件与调用链
- `review`：审查 bug、安全风险、回归和缺失测试
- 独立上下文，不污染主对话
- 只允许 `read` / `grep` / `glob` / `list`
- 默认最多 15 步
- 结果作为工具结果返回主 agent
- 禁止递归

---

[← 返回 README](../README.md)
