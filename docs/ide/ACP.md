# code888 ACP — Agent Client Protocol v1

> 状态：**stdio v1 引擎 + 真实 runtime + 权限泵 + 流式增量 + load/cancel DONE；
> 真实 Zed 握手/审批/写盘 DONE；I01a-c 切片（resume capability +
> `tool_call`/`tool_call_update` 事件 + 顺序门）DONE**（2026-12-11）。
> `session/close` 空闲卸载与磁盘恢复 DONE；已应用文件 diff content 与 Zed 真实写入/删除显示 DONE（R24）；
> Zed取消后继续 DONE（R25）；`session/delete` 与 Zed 跨进程 UI 恢复仍待后继验收。
> 主线卡 [`docs/remediation.md`](../remediation.md) I01a。传输：stdio，
> newline-delimited JSON-RPC（每行一个对象；不是 LSP Content-Length 帧）。

## 已实现

```bash
code888 acp
```

| 方法 | 行为 |
|---|---|
| `initialize` | 返回 `protocolVersion=1`、`agentCapabilities{loadSession:true, sessionCapabilities{resume:{},close:{}}, promptCapabilities{image:false,audio:false,embeddedContext:false}}`、空 `authMethods`、`agentInfo{name:code888,version:0.3.0}` |
| `tool_call` / `tool_call_update` | runtime `message_appended` 的 `tool_use`/`tool_result` parts 经 `TSession.EventObserver` 单源映射为会话更新：pending → permission → completed/failed；`toolCallId` 与 runtime call id 一致，`rawInput`/`rawOutput` 透传；当次文件事实投影标准 `content` diff，未知/超帽降级文本 |
| `session/new` | params `cwd`/`mcpServers` → `{sessionId}`；host 创建真实 `TSession` + `TRuntime`，装配 phase3 工具表（与 TUI 同一 `EnablePhase3Tools` 入口） |
| `session/prompt` | worker 泵执行 turn；assistant `text_delta` 逐帧发 `session/update{agent_message_chunk}`，终态回 `{stopReason}`（`end_turn`/`cancelled`/`refusal`） |
| `session/request_permission` | 工具需确认时向客户端发**反向请求**（toolCall + 三选项），等待 `result.outcome`；`allow_once`/`allow_always`/`reject_once`/`cancelled` 映射到 runtime 确认通道；超时 fail-closed |
| `session/cancel` | notification；标记当时已接收的目标回合，打断在飞 turn/在等权限，后续新prompt独立准入；收尾为 `stopReason:"cancelled"`，无响应帧 |
| `session/load` | params `sessionId`/`cwd` → `{}`；复用已加载或磁盘会话（跨进程恢复门已覆盖） |
| `session/close` | `{sessionId}` → `{}`；空闲释放内存并保留磁盘历史，目标 session 活动/排队时 `-32000`；未知/重复幂等，空 id `-32602` |
| `session/resume` | `sessionCapabilities.resume` 声明的同名方法；与 `session/load` 共用磁盘恢复路径，跨进程 resume 门已覆盖 |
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

## 真实 Zed 证据（2026-12-10）

隔离 `--user-data-dir` + 私有 Xvfb（不改用户全局 Zed 配置）完成：

1. Zed “External Agents” 识别 `agent_servers.code888`，新建线程时启动
   `build/bin/code888 acp` 并创建会话 `acp-01a26015a25179df9e144ecbfcfff5c0`。
2. Prompt `write it` 触发 `session/request_permission`，Zed 显示
   “WriteFile: permission policy requires confirmation”（Allow once/Always allow/Reject）。
3. 点击 **Allow once** 后工具执行，项目内 `zed-approved.txt` 内容
   `zed-write-ok`（12 bytes），assistant 文本 `done`。

截图与事件摘录：`docs/plans/verify/zed-acp-20261210/`（README + 3 张 PNG +
session events + 隔离 settings）。关键坑：Zed `--user-data-dir` 的配置在
`<data>/config/settings.json`，不是 `$XDG_CONFIG_HOME/zed/settings.json`。

## 当前边界

- **`session/delete`** 未实现；磁盘删除使用现有 CLI `session delete` 的确认/互斥路径。
- **诊断/plan 视图** 留后继；文件 diff 已有当次事实投影与真实Zed写删证据。
- **Zed 跨进程历史恢复** 未验收；取消后同线程继续已有R25真实截图。
  当前 fresh-process load/resume 证明runtime磁盘恢复与下一轮可运行，
  `session/load` 尚未向客户端回放历史更新，I01a-h将单独驱动该红门。
- 会话内并发 `session/prompt` 仍按单 worker 串行（多会话可排队）；stdio 单客户端。

## 门测（本轮证据）

- `tests/server/test_acp.lpr`：initialize/session-new/prompt/cancel/错误 golden +
  权限 allow/reject/timeout/cancel-during-permission + **他会话 cancel 不影响
  在等权限**（**14/0/0**；含 close busy、EOF 慢 host 与响应写入保护）。
- `scripts/check_acp.py` + `make check-acp`：真进程 approve（流式 + 权限 +
  **tool_call pending → permission → tool_call_update completed** 顺序断言 +
  写文件 + load + 二轮 prompt）、reject（不写文件）、延迟 turn 中途 cancel
  （`stopReason:"cancelled"`）、**prompt 期间 session/new**、**跨进程 load**、
  **跨进程 session/resume**、**close-lifecycle**（活动/排队 busy、其他空闲 session 可关闭、磁盘轨不变、关闭后 prompt 拒绝再 load/resume）、**eof-pending**（在等权限取消、排队 turn 无 host 调用且每个 prompt 有 cancelled 响应）、协议负控（`-32700/-32601/-32602`）。
- 本轮 red→green：新增 close 用例在旧实现为 **10/2/0**（未知方法
  `-32601`），实现后 **12/0/0**；旧 CLI 的 close-lifecycle 因缺少 capability
  失败，重编后七场景通过。证据：[`iacp-close.log`](../plans/verify/iacp-close.log)。

## 下一步（I01a-c 剩余）

1. I01a-h：真实stdio fresh-load保留响应前更新，先证明历史未回放；随后load回放/resume静默附着分离，补真实Zed跨进程可见恢复。完整卡见remediation。
2. `session/delete` 复用既有删除/互斥流程。诊断/plan视图保持后继。

## 会话关闭契约（I01a-c，2026-12-11）

`session/close{sessionId}` 返回 `{}`；空 id 为 `-32602`，重复关闭与未知 id
幂等成功。活动或排队的该会话返回 `-32000 session is busy`，提示先取消再等
prompt 响应；其他空闲会话可独立关闭。关闭释放 runtime/会话内存和 observer，
磁盘事件轨保持原样，随后 `session/load`/`session/resume` 重新装载。
所有 prompt 在提交时登记 session 身份，完成后撤销；关闭准入覆盖排队窗口。

设计对照：codex `app-server/src/request_processors/thread_lifecycle.rs`
的 idle unload 保留历史；opencode `cli/src/acp/service.ts` 先 close turn 再
`detach`；grok-build `session_setup.rs` 的 `close_session_inner` 复用卸载；
deepseek-harness `packages/acp/acp/src/index.ts` 先 abort/wait 再释放；
t3code `effect-acp/src/rpc.ts` 对 close/delete 分方法建模。
本仓采用空闲卸载 + busy 拒绝，保留异步取消为独立操作，读循环无需阻塞等待
整个 turn；磁盘删除继续走既有 `session delete` 的确认和互斥契约。

开发验证节奏（用户 2026-12-11 确认）：当前以模块实现和定向回归推进，
本地 scoped commit 保存进展；CI、全量集成与推送集中到阶段落地/发布验收。


## EOF 收口契约（I01a-e，R16）

EOF 保留 2 秒自然完成窗口；随后关闭 prompt 准入，取消活动 turn（含在等
权限），排队 turn 直接以 `cancelled` 回复。新的 prompt 返回 `-32000`，
停机后新权限申请立即失败。再等 10 秒后仍在运行时写 stderr 诊断；所有者
继续等待任务及响应写入完成，然后依次释放 server/host/pool。卡死或不可协作
的外部调用由进程监督者强制停止；本层安全排空没有硬退出时限。

取舍：采用 codex `app-server/src/lib.rs` 的关闭准入→排空与
deepseek-harness `packages/acp/acp/src/index.ts::quiesce` 的 closed→cancel→
await owned records；opencode `packages/cli/src/acp/service.ts` 的 turn.close
后 detach 支持同一释放顺序；grok-build `agent/app.rs` 将 stdin EOF 传给连接
后由 LocalSet 作用域收口，保留取消/清理先后；t3code
`effect-acp/src/client.ts` 的 `Effect.forkScoped` 让 RPC 任务归作用域所有。
本仓使用 core event join 与既有单 worker；有界诊断保留可观察性，明确把
硬退出交给进程监督者。无 per-job 线程或第二套线程池实现。


R16 验证：真实 CLI 新门先因“queued turn executed after EOF”失败；当前
八场景通过。单元 14/0/0；去掉诊断后的 join，慢 host 与输出屏障两门精准
失败（12/2/0），逐字节还原后复绿。证据：[`iacp-eof.log`](../plans/verify/iacp-eof.log)。


I01a-d2（R18）已交付 tools 的执行拥有文件变更快照：真实写入/补丁返回 FileChanges，含有界原像与部分失败事实。I01a-d3（R19）已保留 runtime 错误封装中的事实，实际事件与释放后恢复均有门。I01a-d4已接入runtime全部目标与根路径词法锁；I01a-d5（R24）现消费当次文件事实，真实Zed写入/删除显示已验证，细节见下节。


## 已应用diff内容契约（I01a-d5，R24）

- owner=acp.toolresult纯投影；host.EmitToolResult取绑定会话runtime.ToolLogicalRoot与原tool_result part交给同一函数。只消费protocol.filechanges有界decoder与事件owned事实，零文件读取/事后重建/额外权限；旧status/rawOutput/toolCallId保持，缺facts零新键（旧字节兼容）。
- 已知完整old/new产生`content:[{type:"diff",path:<绝对路径>,oldText:<原文或create时null>,newText:<实际新文或delete时空串>,_meta:{"code888.action":<create|update|delete>}}]`。顺序沿当次成功操作，同文件重复不合并。路径以实际root解析并限根内；非法root/越根路径只给提示，保持原结果。
- unknown/truncated/omitted显示标准`{type:"content",content:{type:"text",text:<具名提示>}}`，不以空文本伪完整diff；坏schema/超wire帽同样降级，原错误状态和rawOutput继续发。单次失败工具的已应用事实仍显示，dry-run/拒绝/零应用不产生diff。预算单源protocol.filechanges（64项、64KiB/侧、256KiB decoded合计、2MiB wire）。
- 五仓选择：grok-build2bdd1d6a6369 `shell/src/session/acp_conversion.rs`438–459逐result文件构造Diff，采用结果拥有内容；opencode83fffc8b53de `cli/src/acp/permission.ts::diff/withCompletedDiffs`标准path/oldText/newText和拒脚本事后读取，采用已提交事实边界；deepseek-harnessfcc0ad462172 `acp/acp/src/updates.ts::toolResultUpdate`由committed结果保留failed/completed，采用；codexb12ac84be9b5 `core/src/tools/handlers/apply_patch.rs`错误带committed_delta，采用部分失败保留，ACP wire同形N/A；t3code65accaf23cc5 `effect-acp/src/_generated/schema-v1.gen.ts::ToolCallContent`5203–5240标准内容schema，采用，newText保持必string。无对照仓依赖。
- 验收：真实CLI连续覆盖每call旧新像+实际磁盘；create/update/delete/部分失败/未知/dry-run；纯投影坏类型/预算/越根/缺事实字节兼容；漏content负控必须红。Zed真实打开工具卡检查diff与删除元数据效果，UI取消恢复单独记录实际可达范围。配置/CLI参数/会话格式无迁移。


## 取消所有权（I01a-f，R25）

每个已接收prompt拥有独立手动复位event，生命周期从提交登记到响应写完。
`session/cancel`在同一jobs互斥内标记当时已接收的目标会话回合；活动回合
同步请求runtime取消并解除其权限等待，排队回合在进入host前结算cancelled。
空闲cancel没有未来回合所有权；取消后新增prompt具有新的event。收尾判定
与撤销活动注册共用同一临界区，已结算回合不会把取消带给后续准入。

host的 `IAcpHost.Prompt` 增加只读借用 `ACancel:IEvent`（内部接口迁移，调用方
server与测试host同轮更新）。host入口检查该signal；runtime的Preparing事件在
新令牌创建后再次检查，覆盖取消早于runtime令牌创建的窗口。原无delta文本回退
只查当次新增消息，取消不会重放前轮答案。所有回调/active signal在finally撤销。

五仓取舍：grok-build `acp_session_impl/cancel.rs::CancelledTurn`以prompt_id/epoch
绑定取消与收尾，采用回合所有权；deepseek-harness `acp/acp/src/session.ts`每次
prompt建InflightPrompt/admissionController，采用独立准入signal；opencode
`cli/src/acp/turn.ts::cancel`移除当前session的FiberMap任务，空闲后续不受影响，采用；
codex `app-server/src/request_processors/thread_lifecycle.rs`独立oneshot与stale turn
Interrupted归属，采用取消作用域，ACP同形N/A；t3code `effect-acp/src/client.ts`
promptCompletions在ensuring按同一completion身份删除，采用按身份结算。性能/UI锚
grok，Pascal实现复用core event/mutex与现有单worker，零新线程/取消框架。

CLI/config/会话格式保持；内部host实现须接收对应prompt event并保持只读，server
负责设置取消。完整跨进程Zed历史回放继续OPEN，wire load/resume与UI恢复分开验收。

R25验证：`make test-acp` 21/0/0，真实CLI十二场景全绿；旧生产host/protocol负控四断言红并逐字节恢复。真实Zed停止后同线程继续显示fake-reply，证据 [`zed-acp-cancel`](../plans/verify/zed-acp-cancel/README.md) 与 [`acp-cancel.log`](../plans/verify/acp-cancel.log)。


## 消息取消元数据（I01a-g，R27）

完整消息与fold输出由protocol全记录初始化，真实runtime取消半截后续答、
flush并释放后重载保持旧前缀Cancelled=True、新完整回复False；真实ACP门
检查两个正常回复的事件均省略cancelled。原源码两个失败输出残留由红门确认；
R25 Zed成功回复异常的唯一逐栈来源仍未确定。历史已存消息保持原事实。
契约与证据主源见 [protocol §13](../protocol/CONTRACT.md#13-消息构造与完整折叠默认值i01a-gr27)。
