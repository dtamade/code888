# code888 ACP — Agent Client Protocol v1

> 状态：**stdio v1 引擎 + 真实 runtime + 权限泵 + 流式增量 + load/cancel DONE；
> 真实 Zed 握手仍 OPEN**（2026-12-10）。
> 主线卡 [`docs/remediation.md`](../remediation.md) I01a。传输：stdio，
> newline-delimited JSON-RPC（每行一个对象；不是 LSP Content-Length 帧）。

## 已实现

```bash
code888 acp
```

| 方法 | 行为 |
|---|---|
| `initialize` | 返回 `protocolVersion=1`、`agentCapabilities{loadSession:true, promptCapabilities{image:false,audio:false,embeddedContext:false}}`、空 `authMethods`、`agentInfo{name:code888,version:0.3.0}` |
| `session/new` | params `cwd`/`mcpServers` → `{sessionId}`；host 创建真实 `TSession` + `TRuntime`，装配 phase3 工具表（与 TUI 同一 `EnablePhase3Tools` 入口） |
| `session/prompt` | worker 泵执行 turn；assistant `text_delta` 逐帧发 `session/update{agent_message_chunk}`，终态回 `{stopReason}`（`end_turn`/`cancelled`/`refusal`） |
| `session/request_permission` | 工具需确认时向客户端发**反向请求**（toolCall + 三选项），等待 `result.outcome`；`allow_once`/`allow_always`/`reject_once`/`cancelled` 映射到 runtime 确认通道；超时 fail-closed |
| `session/cancel` | notification；置取消位并打断在飞 turn/在等的权限请求，prompt 收尾为 `stopReason:"cancelled"`，无响应帧 |
| `session/load` | params `sessionId`/`cwd` → `{}`；复用已加载或磁盘会话（真实 resume 的 load 半面） |
| 错误 | 坏 JSON `-32700`、未知方法 `-32601`、缺参 `-32602`、host 失败 `-32603`；未知响应 id 忽略 |

### 权限线形

```json
{"jsonrpc":"2.0","id":7,"method":"session/request_permission","params":{
  "sessionId":"acp-…",
  "toolCall":{"toolCallId":"acp-call-7","title":"WriteFile: …","kind":"edit","status":"pending"},
  "options":[
    {"optionId":"allow_once","name":"Allow once","kind":"allow_once"},
    {"optionId":"allow_always","name":"Always allow","kind":"allow_always"},
    {"optionId":"reject_once","name":"Reject","kind":"reject_once"}]}}
```

客户端回 `{"jsonrpc":"2.0","id":7,"result":{"outcome":{"outcome":"selected","optionId":"allow_once"}}}`
或 `{"outcome":{"outcome":"cancelled"}}`。等待上限 `PermissionTimeoutMs`
（默认 300000；测试可调）。超时 = 确认通道失败 → 工具授权错误，turn 收尾不挂死。

### 会话默认权限

ACP 会话默认 `permission.profile=workspace`（编辑器工作区可信；显式
`permission.profile=read-only|workspace|full-access` 仍优先）。需要逐次审批时
用配置规则，例如：

```toml
permission.rules = ["confirm WriteFile \"out.txt\""]
```

`CODE888_ACP_PROVIDER` 是 ACP 局部装配缝（编辑器无参数启动；smoke/实验室用它
点名 `fake|replay|…`），不改变其它命令的 provider 判定。

### 流式与多轮 replay

- host 通过 `SetAssistantStreamCallback` 观察 `sdkTextDelta`，逐帧
  `agent_message_chunk`；无 delta 的 turn 回退为最终 assistant 文本。
- replay 夹具新增多轮序列（确定性回归）：`{"responses":[[delta…],[delta…]]}`，
  每次 `ChatCompletion` 推进一段，耗尽后保持末段；单轮 `{"deltas":[…]}` 行为不变。

## 明确未做（诚实）

- **真实 Zed 会话联调**：Zed 1.32.0 已安装、`DISPLAY=:1` 在场，但尚未在 Zed UI
  完成 prompt/审批/取消的真实截图证据；下一步用隔离 `XDG_CONFIG_HOME` +
  project 级配置发起握手（不改用户全局 Zed 配置）。
- **session/resume/close/delete、v2 协议**未实现；只冻结 v1 最小面。
- **编辑 diff/诊断/plan 视图**未映射；本刀只做消息/权限/取消/恢复最小面。

## 门测（本轮证据）

- `tests/server/test_acp.lpr`：initialize/session-new/prompt/cancel/错误 golden +
  权限 allow/reject/timeout/cancel-during-permission（**9/0/0**；真实线程池泵）。
- `scripts/check_acp.py` + `make check-acp`：真进程 approve（流式两段 + 权限请求
  + 写文件 + load + 二轮 prompt）、reject（不写文件）、延迟 turn 中途 cancel
  （`stopReason:"cancelled"`）、协议负控（`-32700/-32601/-32602`）。
- 负控：把 `initialize.protocolVersion` 临时改为 2 → `test-acp` 红并点名
  `protocol version: expected: 1`，还原后 9/0/0。

## 下一步

1. 隔离 Zed 配置的真实握手证据（initialize/new/prompt/审批/取消截图 + 日志）。
2. `session/resume` 与 `session/close/delete`；`tool_call`/`tool_call_update` 事件映射。
3. 编辑 diff 内容（`toolCall.content` diff）与诊断回传。
