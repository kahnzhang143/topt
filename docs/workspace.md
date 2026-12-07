# 工作区与目录结构

工作区切换，以及项目与运行时目录结构。

## 工作区切换

工作区就是项目根目录。会话、快照、记忆、日志按工作区隔离（`%USERPROFILE%\.topt\projects\<hash>\`）。

```powershell
# 启动时指定（目录必须已存在）
topt -Project C:\path\to\新项目
```

运行中：

| 命令 | 作用 |
|---|---|
| `/workspace` | 显示当前工作区、模型、会话与数据目录 |
| `/workspace list` | 列出保存过的工作区，`*` 为当前，`[missing]` 表示目录已不在 |
| `/workspace new ..\新项目` | 新建目录并切过去（相对路径基于当前工作区） |
| `/workspace switch 2` 或 `/workspace 2` | 按列表编号切换 |
| `/workspace switch C:\path\to\dir` | 按路径切换 |

切换时会先保存旧会话、停掉旧工作区的 MCP 连接，然后重新加载配置、会话、工具表、插件、技能与自定义命令；新工作区没有历史会话时会自动新建一个。索引存在 `%USERPROFILE%\.topt\workspaces.json`，最多保留 30 条。

## 目录结构

```text
True_Opencode_Powershell_Terminal.ps1                入口
src/
  OpenCodePS.psm1           模块加载
  Core/                     配置、HTTP、Provider、Agent、工具、扩展
  UI/                       主题、渲染、输入、provider 向导、命令
tests/
  run-tests.ps1             单元 / 集成测试（PS 5.1 与 7）
  mock-server.ps1           OpenAI/Anthropic/Databricks mock
  mock-mcp-server.ps1       MCP stdio mock
  mock-mcp-http.ps1         MCP Streamable HTTP mock
install.ps1                 一键安装脚本
install-core.ps1            安装目录归属 / 暂存发布规则（被 install.ps1 点源，需与本脚本同目录）
.github/workflows/ci.yml    GitHub Actions（PS 5.1 必过、PS 7 观测）
opencode.example.json       配置示例
docs/                       主题文档（配置、工具、权限、安全等；见 README「文档」）
docs/superpowers/           设计规格与实现计划
```

运行时数据：

```text
%USERPROFILE%\.topt\
  config.json
  history.txt
  projects\<hash>\
    sessions\*.json
    snapshots\
    memory.json
  memory\global.json
  skills\
  plugins\
  exports\
  logs\
```

---

[← 返回 README](../README.md)
