# code888 ACP — Agent Client Protocol v1 slice (I01a)

> 状态：**golden slice DONE；真实客户端/权限/流式仍 OPEN**（2026-12-10）。
> 主线卡 [`docs/remediation.md`](../remediation.md) I01a。传输：stdio，
> newline-delimited JSON-RPC（每行一个对象；不是 LSP Content-Length 帧）。

## 已实现（golden frames）

```bash
code888 acp
```

| 方法 | 行为 |
|---|---|
| `initialize` | 返回 `protocolVersion=1`、`agentCapabilities{loadSession:true, promptCapabilities{image:false,audio:false,embeddedContext:false}}`、空 `authMethods`、`agentInfo{name:code888,version:0.3.0}` |
| `session/new` | params `cwd`/`mcpServers` → `{sessionId}`；host 创建真实 `TSession` + `TRuntime`（fake/配置 provider，tools off） |
| `session/prompt` | params `sessionId` + `prompt:[{type:text,text}]`；运行 turn，发出 `session/update{agent_message_chunk,content{type:text,text}}`，再返回 `{stopReason:"end_turn"}` |
| `session/cancel` | notification；调用 runtime `RequestCancel`，无响应 |
| `session/load` | params `sessionId`/`cwd` → `{}`；复用已加载或磁盘会话 |
| 错误 | 坏 JSON `-32700`、未知方法 `-32601`、缺参 `-32602`、host 失败 `-32603` |

## 明确未做（诚实）

- **真实 Zed 会话联调**：Zed 1.32.0 已安装且 `agent_servers` 可用，但未把
  `code888 acp` 写入用户 Zed 配置（不未经确认修改共享配置）；未在 Zed UI
  完成 prompt/审批/取消/恢复的真实截图证据。
- **权限请求**：host 当前 `tools=[]`，不触发 `session/request_permission`；
  F01/F02 审批映射与双向 request 泵留后继。
- **流式增量**：prompt 同步完成后一次 `agent_message_chunk`；未按 token
  delta 发送。事件顺序仍为 update 先于 response（golden 钉住）。
- **session/resume/close/delete、v2 协议**未实现；只冻结 v1 最小面。

## 门测

- `tests/server/test_acp.lpr`：initialize/session-new/prompt/cancel/错误
  golden（fake host 直驱 `TAcpServer.HandleLine`，5/0/0）。
- 真进程探针（本轮 scratch）：`code888 acp` 完成 initialize→new→prompt→
  cancel→load→unknown，stdout 逐帧正确、EOF 退出 0。

## 下一步（I01a 后继）

1. 权限桥：host 在工具裁决点发 `session/request_permission`，主循环改为
   turn worker + 双向 request/response，再映射 F01/F02。
2. 用 Zed 项目级/隔离配置完成真实客户端握手与 prompt；若项目级
   `agent_servers` 不可用，按用户确认再改全局配置。
3. 流式 delta 映射与 `session/resume`；golden 扩展。
