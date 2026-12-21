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

### 唯一一条按内存测量的断言

整套里只有一条断言依赖**机器相关的内存读数**：「数行不能把那一行物化」（20 MB 单行文件）。它之所以特殊，是因为它曾经连续四次在 CI 上误红（运行 80、81、82、84，根因与修法见 `docs/repair-log.md`）。现在它遵守两条规则：

- **只比较差值，不比较绝对值**：小文件基线、本文件、以及"持有一行"的标定各在一个**全新的子进程**里测峰值工作集（峰值只会上升，所以不能共用进程），断言比较的是「本文件 − 基线」与「一行代价」的比值，引擎自身的增长在两边抵消。
- **标定必须成立**：先断言"持有一行"在峰值里可见（> 20 MB），否则比较可能因错误的理由通过。
- 余量不足 **3×** 时，**成功**运行也会打印实测数字；余量充足则保持安静。这样下一次红运行之前就能从日志里看到趋势。

新增这类断言时请照此办理：任何固定上限（"堆增长不得超过 8 MB"）在不同 runner 上都会失败，因为未回收的垃圾、GC 记账粒度与大对象堆的行为都随机器变化。

### 测试与产品的"作用域"约定

套件把 `src/Core`、`src/UI` 与各测试文件 **dot-source 到同一个脚本作用域**，所以那个作用域**就是模块状态**：测试里直接写 `$script:CurrentAgent`、`$script:Config.permissions`、`$script:PermissionAlways` 就是对被测代码生效的写法，既有测试一直这么做。**不要**用 `& (Get-Module OpenCodePS) { … }` 进模块作用域——套件（以及任何 dot-source 运行方式）都不会在主 runspace 里 `Import-Module`（唯一的 `Import-Module` 在某个测试的子 runspace 里），那样的写法在断言之前就崩（"& 后面的表达式生成了无效对象"，本仓库第二十四轮 23 处用例因此全部未跑）。同理，要**影子替换**一个函数用 `function script:名字 { … }` 并在 `finally` 里用 `Set-Item Function:script:名字 <原脚本块>` 还原。另外：PowerShell 变量名不区分大小写，`$home`/`$host`/`$error` 这类**只读自动变量**不能赋值（第二十四轮有一条用例因此跑不起来）。

## 前端测试

前端模块（Markdown 渲染、i18n、图标、权限卡、turngate、命令面板 / 问答卡的输入法组合守卫、消息分页与工具分组决策、API 客户端的会话变更重试策略、主题对比度）用零依赖的 Node 运行器测试：

```powershell
node tests\js\run-js-tests.mjs
```

`tests/js/contrast.js` 直接从 `src/Web/style.css` 读 token，把半透明的 `--glass*` / `--accent-soft` 按真实背景展平后，逐个校验「文字 token × 它真正落在的表面」以及「按钮渐变两端 × 悬停后的亮度」，低于 WCAG AA（4.5:1）即失败。它**读的是样式表本身**而不是复制的常量，所以改 token 会让测试跟着变；把 `--dim` 或某个 accent 调暗、或把浅色主题的主按钮悬停改回「变亮」，这个测试会立刻红。

需要在**真实浏览器**里驱动 DOM 的部分（分页不丢实时回合、工具分组的展开/收起、隐藏侧栏的 `inert`、命令面板的焦点陷阱与 `aria-activedescendant`、抽屉列表的四态与重试）用无头 Edge 跑：起一个只服务 `src/Web` + mock `/api/*` 的静态服务器，页面加载后执行一段脚本，把断言结果 `fetch` 回 `/__selftest`，服务器写文件、命令行读回。这部分**不在 CI 里**（CI 不装浏览器），是改动这些交互时的手工验收手段；`docs/repair-log.md` 第十九轮的「验收」一节记录了每个断言的实际取值。

同时依赖 DOM 但无法用脚本稳定触发的观感问题（玻璃层次、动效、窄屏布局）仍以启动 `topt -Web` 肉眼核对为准。

---

[← 返回 README](../README.md)
