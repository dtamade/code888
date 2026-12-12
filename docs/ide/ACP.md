# code888 ACP — Agent Client Protocol v1

> 状态：**stdio v1 引擎 + 真实 runtime + 权限泵 + 流式增量 + load/cancel DONE；
> 真实 Zed 握手/审批/写盘 DONE；I01a-c 切片（resume capability +
> `tool_call`/`tool_call_update` 事件 + 顺序门）DONE**（2026-12-11）。
> `session/close` 空闲卸载、`session/delete` 显式删除与磁盘恢复 DONE；已应用文件 diff content 与 Zed 真实写入/删除显示 DONE（R24）；
> Zed 取消后继续 DONE（R25）；load 历史回放/静默 resume DONE（R28）；Zed 1.32.0 跨进程 `session/load` 可见恢复 DONE（R31：user/assistant 文本、ReadFile 工具调用与展开后的原始输出均显示）；`session/delete` 生命周期 DONE（R32）；预算内完整长历史 load 与 Zed 冷启动 DONE（R34：2105 条连续消息）。超过全局 replay 上限的接续协商另列后继。
> 主线卡 [`docs/remediation.md`](../remediation.md) I01a。传输：stdio，
> newline-delimited JSON-RPC（每行一个对象；不是 LSP Content-Length 帧）。

## 已实现

```bash
code888 acp
```

| 方法 | 行为 |
|---|---|
| `initialize` | 返回 `protocolVersion=1`、`agentCapabilities{loadSession:true, sessionCapabilities{resume:{},close:{},delete:{}}, promptCapabilities{image:false,audio:false,embeddedContext:false}}`、空 `authMethods`、`agentInfo{name:code888,version:0.3.0}` |
| `tool_call` / `tool_call_update` | runtime `message_appended` 的 `tool_use`/`tool_result` parts 经 `TSession.EventObserver` 单源映射为会话更新：pending → permission → completed/failed；`toolCallId` 与 runtime call id 一致，`rawInput`/`rawOutput` 透传；当次文件事实投影标准 `content` diff，未知/超帽降级文本 |
| `session/new` | params `cwd`/`mcpServers` → `{sessionId}`；host 创建真实 `TSession` + `TRuntime`，装配 phase3 工具表（与 TUI 同一 `EnablePhase3Tools` 入口） |
| `session/prompt` | worker 泵执行 turn；assistant `text_delta` 逐帧发 `session/update{agent_message_chunk}`，终态回 `{stopReason}`（`end_turn`/`cancelled`/`refusal`） |
| `session/request_permission` | 工具需确认时向客户端发**反向请求**（toolCall + 三选项），等待 `result.outcome`；`allow_once`/`allow_always`/`reject_once`/`cancelled` 映射到 runtime 确认通道；超时 fail-closed |
| `session/cancel` | notification；标记当时已接收的目标回合，打断在飞 turn/在等权限，后续新prompt独立准入；收尾为 `stopReason:"cancelled"`，无响应帧 |
| `session/load` | params `sessionId`/`cwd` → 内部读取全部语义历史页，完整预检成功后按顺序发送历史 `session/update`，最后 `{}`；warm/fresh 路径一致；active/queued 为 `-32000`，预算/内容拒绝为 `-32602` 且零历史帧 |
| `session/close` | `{sessionId}` → `{}`；空闲释放内存并保留磁盘历史，目标 session 活动/排队时 `-32000`；未知/重复幂等，空 id `-32602` |
| `session/delete` | initialize 声明 `sessionCapabilities.delete`；显式请求成功 `{}`，未知/重复幂等；非法 id `-32602`，active/queued 或外部租约 `-32000`，存储失败 `-32603`；通知不执行，显式 `id:null` 为 `-32600`；删除关闭 ACP owner 后复用 session facade 删除磁盘目录、索引并写审计 |
| `session/resume` | `sessionCapabilities.resume` 声明的同名方法；共用磁盘恢复，静默附着；active/queued 为 `-32000`，随后新 prompt 可执行 |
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

- **Zed 跨进程历史恢复** 已通过 R31 真实客户端验收：同一隔离 user-data 完全退出并重启后，Zed 对既有会话调用 `session/load`；文本与 ReadFile 工具更新在 ACP 响应前回放，UI 重现 user/assistant 消息与工具行，展开后可见原始输入/输出。恢复后 text prompt 在同一线程继续成功。证据见 [`../plans/verify/zed-acp-history-20261212/README.md`](../plans/verify/zed-acp-history-20261212/README.md)。
- **会话删除** 已通过 R32 ACP 单元与真实 stdio 生命周期验收：成功后目录/检查点/索引条目消失并写入 0600 审计；active/queued 先于 host 调用拒绝，不取消提示；外部共享租约拒绝后 owner 已卸载、历史文件字节不变，可显式 resume 后重试；未装载的唯一 workspace 可直接删除，跨 workspace 同 ID 拒绝歧义，已装载 owner 可消歧；存储失败返回内部错误，权限拒绝夹具下文件字节不变且修复权限后可重试。现有递归删除不是事务操作，发生中途 I/O 错误时不保证回滚已删除条目。未知/重复删除幂等，删除后不能 load/resume/prompt，旁会话继续可用。证据见 [`../plans/verify/acp-delete.log`](../plans/verify/acp-delete.log)。
- **完整长历史 load**：R34 已消费 R33 reader，越过内存消息窗恢复完整语义 transcript。内部每页最多 256 消息/4 MiB payload；所有页面共享 4096 updates、4 MiB 源字段和 4 MiB 编码对象上限。全部页预检完成才发送第一帧，后页损坏或超预算整体失败、零历史帧，fresh owner 不注册。真实 stdio 与 Zed 1.32.0 冷启动均覆盖 2105 条连续消息，Zed 历史尾部与恢复后续答可见。原帧逐条核对身份/顺序，UI 仅核对可见区域；历史由真实 seed 后离线扩展 WAL 构造。证据见 [`../plans/verify/acp-history-r34.log`](../plans/verify/acp-history-r34.log) 和 [`../plans/verify/zed-acp-long-history-20261212/README.md`](../plans/verify/zed-acp-long-history-20261212/README.md)。
- 会话内并发 `session/prompt` 仍按单 worker 串行（多会话可排队）；stdio 单客户端。

## 门测（本轮证据）

- `tests/server/test_acp.lpr`：initialize/session-new/prompt/cancel/错误 golden + 权限 allow/reject/timeout/cancel-during-permission + **他会话 cancel 不影响在等权限**；R34 实现提交 `4c3962be` 的最终 `test_acp` 全套 **33/0/0**（提交后验收，包含最后的页边工具关联断言），含 delete capability/错误映射、active/queued 不触 host、2105 消息逐条连续性、跨页 source/encoded/update 预算、页边 toolCallId 关联和后页坏 payload 原子失败门。
- `scripts/check_acp.py` + `make check-acp`：真实 stdio 共 **18/18 场景通过**，包括 approve/reject、流式/取消、load/resume、close、R32 删除生命周期/外部共享锁/未加载歧义/存储失败，以及 EOF 与协议负控。删除用例覆盖目录/检查点/索引/0600审计、删后 load/resume/prompt 失败及旁会话继续。R34 长历史用例核对 2105 与 2305 条消息的完整身份/角色/文本顺序、成功响应前的完整批次、WAL/meta 不变与恢复后 prompt；另覆盖四类跨页/内容失败的零更新、fresh owner 未注册和 WAL 不变。
- R32 红绿：原实现 protocol `0/1/0` 且真实请求为 `-32601 method not found`；外部租约失败门先抓到 clean meta 时间戳变化，使用 facade 的条件确认后全目录快照不变。最终门与静态结果见 [`../plans/verify/acp-delete.log`](../plans/verify/acp-delete.log)。

## 下一步（ACP 历史）

1. I01a-m 超预算历史接续协商：4097 updates 或超 4 MiB transcript 当前整体拒绝。先设计客户端能力协商、完成边界、重试及重复消息处理，再实施独立切片；当前 ACP v1 没有标准 load continuation，Zed 1.32 使用完整 load 语义。既有全局上限保持，session reader/cursor 继续作为内部复用基础。
2. 诊断与 plan 视图保持单独后继，不与 transcript 分页合并。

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

## 历史回放契约（I01a-h R28 / I01a-l R34）

`session/load` 在成功响应前按会话快照的消息、part 顺序投影标准更新；
`session/resume` 静默附着。reader 拒绝目标会话 active/queued 的 load/resume
（`-32000`），其他空闲会话可独立装载。投影一次完成校验再发送，失败不发送
部分历史；新装载对象在校验通过后才发布到 host 注册表。

- owner=`acp.replay`：数组入口与 reader 入口共用唯一消息投影和预算检查；host 经 session facade 打开固定 WAL 前缀的语义 reader。reader-local cursor 仅用于内部读页，ACP v1 wire 无 cursor，也不发送 v2 `replay_complete`。所有页全部校验后公开 updates，host 才注册 fresh owner 并发送批次，最后 protocol 返回 `{}`。
  复用 `AcpMessageChunkUpdate`、`AcpToolCallUpdate` 和既有工具结果/diff 投影。
- user/assistant 文本与 assistant thinking 各用标准 chunk，`messageId` 取持久
  消息 id；取消前缀保留 `_meta.code888.cancelled=true`。系统消息整条跳过，
  不透明元数据不透传。图片用原角色的显式文字提示，引用地址保持私有。
- 全局准入预算：跨全部页累计最多 4096 updates、4 MiB 源字段合计与 4 MiB 已编码 update 对象；先检查源字段再序列化，后页任一预算/内容失败都丢弃预检结果，返回 `-32602`。单页读取上限 256 消息/4 MiB payload，打开的 WAL 前缀最多 64 MiB。完整 JSON-RPC 信封另有固定开销。系统消息跳过；其他消息 id 即使无 parts 也计入源字段。
- 历史投影零 provider/工具调用、零审批、零事件追加。磁盘恢复仍复用既有
  session 装载和派生索引维护；只读投影的承诺覆盖 transcript/events 真相。

| 五仓源码（固定检出） | 借鉴与边界 |
|---|---|
| codex `b12ac84be9b5`，`app-server/src/request_processors/thread_lifecycle.rs::populate_thread_turns_from_history` | 从持久 history 构造展示 turns，采用真源投影与同一快照边界；其 app-server resume 会带历史，与 ACP 静默 resume 词义不同，wire 同形 N/A。 |
| opencode `83fffc8b53de`，`packages/cli/src/acp/service.ts::loadSession/resumeSession` | load 调 `ACPReplay.history`，resume 仅 attach；采用方法决定行为，拒绝客户端 meta 改写此策略。 |
| grok-build `2bdd1d6a6369`，`agent/mvp_agent/session_setup.rs::AttachPolicy` | 性能/UI 维度锚：Load/Resume 单点决定 replay，resume 不恢复代码；采用明确策略，保持本仓纯展示、零 checkout。 |
| deepseek-harness `fcc0ad462172`，`packages/api/session-controller/src/history.ts`、`packages/acp/acp/src/updates.ts` / `index.ts::resumeSession` | 采用共享语义历史入口、地址/页预算校验、committed message id 与 resume 独立准入；其 ACP 切片无 load history，wire N/A；拒绝复制 JS 生命周期框架或另建 WAL parser。 |
| t3code `65accaf23cc5`，`packages/effect-acp/src/_generated/schema-v1.gen.ts::SessionUpdate/LoadSessionResponse`（load schema:7063） | 采用标准 chunk、messageId 与工具关联；v1 load response 无 continuation cursor，选择内部多页、updates → `{}` 既有边界。拒绝将 v2 `replay_complete` 或自造 cursor 暴露给当前 v1 客户端。 |

通用 JSON、数组、同步和持久化均复用 core/既有 session；新增能力属于 ACP
领域映射，无 core 反哺需求。内部 `IAcpHost.LoadSession` 增只读
`AReplayHistory:Boolean`，server、真实 host 与测试 host 同轮迁移；CLI 参数、
配置与会话格式保持；R34 facade 仅导出既有 reader 页类型/常量。真实 Zed 短历史由 R31 验收，2105 条长历史由 R34 验收。迁移：无需更改配置或存储格式；超过 replay 全局上限继续整体拒绝。

R28 验收：`make test-acp` **26/0/0**；真实 stdio **13 场景通过**。生产禁回放
负控为单元 **25/1/0** 和客户端三条断言红，精确恢复源码后重建复绿；最终
真实门含超预算装载的零帧、未发布runtime与events不变。系统/图片/取消元数据、
精确预算、busy/其他session隔离均有门；传输中断可能截断已发送批次，客户端以
load成功响应作为完成边界。R28 输出见 [acp-history.log](../plans/verify/acp-history.log)；R34 内部分页、全局预算与真实客户端证据见 [acp-history-r34.log](../plans/verify/acp-history-r34.log)。


## 显式删除契约（I01a-k，R32 DONE）

`session/delete` 是显式破坏性请求，调用方负责用户确认。请求需提供非空 `sessionId`，成功返回 `{}`，`initialize.agentCapabilities.sessionCapabilities.delete={}` 声明能力。未知和重复删除幂等。非法 ID 返回 `-32602`；active/queued 或外部活跃租约返回 `-32000`；存储失败返回 `-32603`。缺少 JSON-RPC `id` 的 notification 按通用路由忽略；显式 `id:null` 返回 `-32600`；两者均不执行删除。CLI `--yes` 行为保持不变。

协议层复用 `SessionBusy` 检查，拒绝忙态且不取消工作。对已加载的空闲目标，host 先用 `SessionAwaitAckMode` 经 session facade 确认脏写，再 close 并释放内存 owner/租约，然后经既有 facade 删除。对未加载目标，`session.gc.FindSessionWorkspaces` 要求 ID 唯一；无匹配时幂等成功，跨 workspace 重名拒绝；已加载 owner 以其 workspace 消歧。物理删除、活动锁检查、索引清理均复用 session 真源。审计大小/原因复用 `SessionBytesAt` 与 `AppendSessionGcAudit`，采用已有 `active`/`explicit` reason 和 best-effort 审计失败语义。

如果外部租约阻止删除，ACP owner 保持卸载，磁盘历史保留；客户端可显式 load/resume 后重试。权限拒绝场景经门测确认目录字节不变并可修复后重试。底层递归删除遇到中途 I/O 错误时可能已移除部分条目，不提供事务回滚保证。busy 准入在释放 owner 前拒绝，活动/排队 prompt 与权限等待保持原状。`session/close`、EOF 和断连继续保留磁盘历史。删除成功后旧 ID 不能 load/resume/prompt，其他会话继续工作。自动化场景使用隔离临时 home。

### 五仓对照与选择

| 参照（只读 HEAD） | 已打开源码 | 选择与理由 |
|---|---|---|
| codex `b12ac84be` | `codex-rs/app-server/src/request_processors/thread_delete.rs`、`thread-store/src/local/delete_thread.rs` | 借鉴先准备 owner 再调用存储真源、删除成功后才报告；本轮无子树级联/DB，保持单 session 范围。 |
| opencode `83fffc8b53` | `packages/cli-rs/crates/acp/src/agent.rs`、`service.rs::delete_session/initialize` | 采用标准 method、delete capability、缺席幂等和 detach；保持本仓 busy 拒绝，自动 cancel 属独立行为变更。 |
| grok-build `2bdd1d6a` | `crates/codegen/xai-grok-shell/src/agent/mvp_agent/session_lifecycle.rs::teardown_live_session_before_delete`、`session/persistence.rs::delete_session_history` | 采用销毁 owner 后删除磁盘/清索引，close 与 delete 分离；其产品专属 RPC、远程副本和子代理硬停不在本轮范围。 |
| deepseek-harness `fcc0ad46` | `packages/session/session-persistence-jsonl/src/lease.ts`、`packages/session-query/session-query-sqlite/src/index.ts::_deleteSession` | 借鉴租约随 owner 关闭释放、索引跟随存储事实；无对应 ACP delete handler，方法映射记 N/A，本仓使用既有 flock/索引 facade。 |
| t3code `65accaf23c` | `apps/server/src/ws.ts::deleteAcpRegistrySession`、`provider/AcpRegistryProbe.test.ts`、`packages/effect-acp/src/compat.ts` | 采用 capability 探测与会话变更串行化，借鉴外部 owner 约束；不新增第二套 owner 表。 |

复用归属：`acp.protocol` 管理 wire/准入/错误映射；`acp.host` 管理 ACP owner 生命周期；session facade/gc 管理磁盘、租约、索引及审计。`SessionAwaitAckMode` 将 core 的确认模式封装在 app session facade 内，host 不直接依赖 core session unit。无新增通用算法、底层能力或 core 反哺需求。

R32 验收：旧协议真实 stdio `-32601` 红门；外部租约场景抓到首次实现刷新 clean `meta.updated_at` 的文件变化，改为条件确认后复验历史文件逐字节不变。`test_acp` **28/0/0**，`make check-acp` 的真实 stdio **17/17 场景通过**，`check-core` **234 checked / 0 missing**；其他边界与命令见 [`../plans/verify/acp-delete.log`](../plans/verify/acp-delete.log)。
