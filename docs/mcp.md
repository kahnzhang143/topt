# MCP

MCP（stdio 与 Streamable HTTP）。

## MCP

支持 **stdio** 与 **Streamable HTTP** 两种 transport。配置示例：

```json
{
  "mcp": {
    "filesystem": {
      "command": "npx",
      "args": ["-y", "@modelcontextprotocol/server-filesystem", "C:\\work"],
      "timeout": 30000,
      "enabled": true
    },
    "remote": {
      "type": "http",
      "url": "https://mcp.example.com/mcp",
      "headers": { "Authorization": "Bearer {env:MCP_TOKEN}" },
      "timeout": 30000,
      "enabled": true
    }
  }
}
```

- 有 `command` 走 stdio；有 `url`/`serverUrl` 或 `type: "http"` 走 Streamable HTTP
- HTTP 支持 `application/json` 与 `text/event-stream` 两种响应，自动维护 `Mcp-Session-Id`
- `headers` 支持 `{env:VAR}` 模板，密钥不必写进配置文件
- 自动执行 `initialize` → `notifications/initialized` → `tools/list`
- 工具名格式 `mcp__<server>__<tool>`
- MCP 工具默认需要权限确认
- 启动失败只警告，不阻塞主流程
- `/mcp restart <name>` 重启（结果同步返回，失败会直接报错，不会先提示成功）
- Web 端每个回合在**自己的运行空间**里启动一份 MCP server（否则 Web 对话看不到任何 MCP 工具），回合结束即停止；被取消的回合由服务端回收，回收按进程树结束（`cmd /c npx` 这类包装进程的子进程不会变成孤儿）

老式 HTTP+SSE（`GET /sse` 取 endpoint 的旧协议）不支持，请把 `url` 指向服务端的 streamable HTTP 端点（常见为 `/mcp`）。

MCP server 是外部进程或远程服务，请只配置可信来源。

---

[← 返回 README](../README.md)
