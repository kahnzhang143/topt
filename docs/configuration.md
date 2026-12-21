# 配置

Provider 配置与 Databricks CLI 授权（「快速开始」与「交互式 Provider 向导」是入门路径，见 README）。

## Provider 配置

配置优先级从低到高：

1. 内置默认值与 provider 模板
2. `%USERPROFILE%\.topt\config.json(c)`
3. 项目根 `opencode.json(c)`
4. 项目 `.opencode\opencode.json(c)`
5. `-Config <path>`
6. 环境变量（`OPENCODE_PS_MODEL`）
7. CLI 参数（`-Model`、`-Agent`）

第 3、4 层是项目级配置：其中的 `plugins`、`mcp`、`permission(s)` 与 `providers.*` 的密钥/地址字段默认被忽略，直到用 `topt -TrustProject` 信任过该工作区（见 [安全](security.md)）。

最小自定义服务商示例：

```json
{
  "model": "my-gateway/qwen3-coder",
  "providers": {
    "my-gateway": {
      "type": "openai",
      "baseURL": "https://gateway.example.com/v1",
      "apiKey": "{env:MY_GATEWAY_KEY}",
      "models": {
        "qwen3-coder": {
          "name": "Qwen3 Coder",
          "context": 128000,
          "output": 8192,
          "tools": true
        }
      }
    }
  }
}
```

模型引用格式为 `provider/model`。`type` 可选：

- `openai`：OpenAI Chat Completions 兼容协议（DeepSeek、Kimi、GLM、OpenRouter、Ollama、vLLM、LM Studio、内部网关等）
- `anthropic`：Anthropic Messages 协议
- `databricks`：复用 Databricks CLI token，走 `/serving-endpoints/chat/completions`

**baseURL 必须指向最终地址**：带凭据（`apiKey`、provider/模型自定义 `headers`）的请求**不会跟随重定向**，网关返回 301/302 时会直接报错并给出目标地址——把跳转后的最终地址写进 `baseURL` 即可。原因见 [安全](security.md)（`HttpClient` 会清掉 `Authorization`，但其余自定义头会原样转发到别的源）。失败信息里的 URL 已去掉 `userinfo`/查询串/fragment（只留协议+主机+路径），所以报错文本通常已不含网关签发的票据；要定位具体端点时以配置里的 `baseURL` 为准。

内置 provider 模板：

| id | 默认 baseURL | 凭据环境变量 |
|---|---|---|
| `openai` | `https://api.openai.com/v1` | `OPENAI_API_KEY` |
| `anthropic` | `https://api.anthropic.com` | `ANTHROPIC_API_KEY` |
| `deepseek` | `https://api.deepseek.com/v1` | `DEEPSEEK_API_KEY` |
| `openrouter` | `https://openrouter.ai/api/v1` | `OPENROUTER_API_KEY` |
| `ollama` | `http://127.0.0.1:11434/v1` | 无需 key |
| `lmstudio` | `http://127.0.0.1:1234/v1` | 无需 key |
| `vllm` | `http://127.0.0.1:8000/v1` | 无需 key |
| `databricks` | `{host}/serving-endpoints` | CLI OAuth 或 `DATABRICKS_TOKEN` |

密钥支持 `{env:VAR}` 模板、provider 的 `env` 数组，以及默认 `<PROVIDER>_API_KEY`。密钥不会写入调试日志。

## Databricks CLI 授权

推荐使用 Databricks CLI 的浏览器 OAuth：

```powershell
# 安装并登录（一次性）
databricks auth login --host https://your-workspace.cloud.databricks.com --profile DEFAULT

# 验证
databricks auth token --profile DEFAULT --output json
```

然后在项目配置中：

```json
{
  "model": "databricks/databricks-claude-sonnet-4",
  "providers": {
    "databricks": {
      "type": "databricks",
      "host": "https://your-workspace.cloud.databricks.com",
      "profile": "DEFAULT",
      "auth": "cli",
      "models": {}
    }
  }
}
```

或者启动后直接运行：

```text
/connect databricks
```

它会引导你输入 workspace URL 与 profile、调用 `databricks auth login --host ... --profile ...`、验证 token、拉取可用的 serving endpoints，并询问是否保存到用户配置。

运行时行为：

- 优先调用 `databricks auth token --profile <p> --output json`
- 解析 `access_token` / `expires_on`，内存缓存并在过期前 5 分钟刷新
- 通过 `GET /api/2.0/serving-endpoints` 自动发现 ready 的 chat endpoints
- 请求发往 `POST {host}/serving-endpoints/chat/completions`
- 没有 CLI 时可用 `DATABRICKS_HOST` + `DATABRICKS_TOKEN`

## 交互式 Provider 向导

直接运行 `/connect`（不带参数）会打开编号式向导：

```text
Providers
  [1] anthropic     needs key  https://api.anthropic.com
  [2] databricks    OAuth      https://your-workspace.cloud.databricks.com
  [3] deepseek      ready      https://api.deepseek.com/v1
  ...
  [n] New custom provider
Select provider number/id:
```

流程：

1. 选择内置 provider，或输入 `n` 新建自定义 provider。
2. 内置 provider：可以修改 baseURL（代理/网关），输入 API key；如果环境变量里已经有 key，留空即沿用。
3. 自定义 provider：输入 id、显示名、协议（OpenAI-compatible / Anthropic）、baseURL、模型 id、上下文窗口、输出上限、是否支持 tool calling。
4. 密钥存储方式：
   - `[1]` 加密写入用户配置（Windows DPAPI，默认）
   - `[2]` 仅当前会话
   - `[3]` 不存储，显示对应的环境变量名
   - `[4]` 明文写入用户配置（仅用于需要跨机器同步的场景）
5. OpenAI-compatible provider 会自动请求 `/models` 发现模型；失败会警告，但保留手工输入的模型。
6. 从编号列表选择默认模型；如果 provider 已保存，模型也会写入用户配置。
7. 可以选择用一条最小请求测试连接（token 消耗极小）。
8. `/connect deepseek` 可以跳过菜单直接配置指定 provider；`/connect databricks` 进入 OAuth 流程。

只切换模型时仍然可以直接用 `/model`；如果首次启动没有任何可用 provider，会询问是否直接进入向导。

### 第一次使用一个 provider

```powershell
# 1) 直接用环境变量
$env:DEEPSEEK_API_KEY = "sk-..."
.\True_Opencode_Powershell_Terminal.ps1

# 2) 或者复制示例配置再改
Copy-Item .\opencode.example.json .\opencode.json
notepad .\opencode.json
```

启动后：

```text
/connect deepseek      # 配置 key（交互式向导）
/models                # 列出可用模型
/model deepseek/deepseek-chat
/status
```

## 非交互运行

```powershell
.\True_Opencode_Powershell_Terminal.ps1 -Run "找出所有未使用的函数并给出清理建议" -Yes
.\True_Opencode_Powershell_Terminal.ps1 -Run "解释这个项目的入口" -Json
```

`-Json` 输出 JSONL 事件流（每行一个事件），适合脚本消费；`-Yes` 自动批准权限询问。

---

[← 返回 README](../README.md)
