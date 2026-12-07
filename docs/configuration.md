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

---

[← 返回 README](../README.md)
