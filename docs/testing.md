# 测试

测试运行方式与覆盖范围。

## 测试

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
```

覆盖：

- JSONC、配置合并、opencode.json 兼容、provider 规范化
- UTF-8/UTF-16/GBK 读取与保留写回
- SSE 流式、tool_calls 分片、Anthropic 事件、500 重试
- Anthropic prompt caching 断点与缓存 token 统计
- Databricks CLI token 解析、endpoint 发现、env 模式调用
- 工具读写/编辑/glob/grep/bash/todo/lint
- websearch：DuckDuckGo 解析、结果格式化、后端校验与权限映射
- lint：语法检查、编辑后自动提示
- 工作流：`/diff`、`/commit` 辅助函数、`/undo all`
- 权限规则、会话保存/恢复/undo
- 交互式 provider 向导（自定义 provider、密钥存储、模型选择）
- 安全：DPAPI 密钥、敏感文件保护、大输出落盘
- 模型选择器、Provider 连接测试、首启向导
- 多文件 patch、结构化 Git 工具
- 自定义 Markdown 命令、review 子代理
- 并行子代理、只读工具并行、图片附件
- 结构化压缩事实块
- 记忆、Skill、插件、子代理、MCP（stdio + Streamable HTTP，JSON 与 SSE 响应）
- 非交互 `-Run`、`-Json`、REPL `/status` + `/exit`

## 前端测试

前端模块（Markdown 渲染、i18n、图标、权限卡、turngate、API 客户端与并排 diff 配对）用零依赖的 Node 运行器测试：

```powershell
node tests\js\run-js-tests.mjs
```

只有**不依赖 DOM** 的模块在这里自动测；依赖 DOM 的部分（消息渲染、分页、命令面板、主题切换）通过启动 `topt -Web` 核对——这部分没有自动断言，改动时请手动过一遍。

---

[← 返回 README](../README.md)
