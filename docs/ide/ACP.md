# code888 ACP — Agent Client Protocol v1

> 状态：**stdio v1 引擎 + 真实 runtime + 权限泵 + 流式增量 + load/cancel DONE；
> 真实 Zed 握手/审批/写盘 DONE；I01a-c 切片（resume capability +
> `tool_call`/`tool_call_update` 事件 + 顺序门）DONE**（2026-12-11）。
> `session/close` 空闲卸载、`session/delete` 显式删除与磁盘恢复 DONE；已应用文件 diff content 与 Zed 真实写入/删除显示 DONE（R24）；
> Zed 取消后继续 DONE（R25）；load 历史回放/静默 resume DONE（R28）；Zed 1.32.0 跨进程 `session/load` 可见恢复 DONE（R31：user/assistant 文本、ReadFile 工具调用与展开后的原始输出均显示）；`session/delete` 生命周期 DONE（R32）；预算内完整长历史 load 与 Zed 冷启动 DONE（R34：2105 条连续消息）。R36 已交付标准 v1 两遍有界回放；R37 已交付异步 load/resume、请求 ID 取消与 EOF 回收，Zed 4105 条冷启动/续答通过。
> 主线卡 [`docs/remediation.md`](../remediation.md) I01a。传输：stdio，
> newline-delimited JSON-RPC（每行一个对象；不是 LSP Content-Length 帧）。
> R38 已交付单帧 4 MiB 与未完成请求 16 MiB 原始字节预算；ACP 53/0/0、真实 stdio 20/20 场景通过。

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
| `session/load` | 单 worker 任务；params `sessionId`/`cwd` → 完整预检后有界分批回放历史，最后 `{}`；warm/fresh 一致；目标忙态 `-32000`，内容/预算拒绝 `-32602` 且零帧；取消 `-32800`，发送中可保留前缀 |
| `session/close` | `{sessionId}` → `{}`；空闲释放内存并保留磁盘历史，目标 session 活动/排队时 `-32000`；未知/重复幂等，空 id `-32602` |
| `session/delete` | initialize 声明 `sessionCapabilities.delete`；显式请求成功 `{}`，未知/重复幂等；非法 id `-32602`，active/queued 或外部租约 `-32000`，存储失败 `-32603`；通知不执行，显式 `id:null` 为 `-32600`；删除关闭 ACP owner 后复用 session facade 删除磁盘目录、索引并写审计 |
| `session/resume` | 与 load 共用单 worker 和取消/完成裁决，静默附着；目标忙态 `-32000`，取消 `-32800`，随后新 prompt 可执行 |
| `$/cancel_request` | notification `{requestId: integer|string}`；按类型和值定向取消已接收请求，load/resume 为 `-32800`，prompt 为 `stopReason:"cancelled"`；未知/无效/完成 ID 无副作用 |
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
- **完整长历史 load**：R36 使用 R33 固定语义快照，第一遍校验全部历史并只保存批次描述，第二遍逐批重物化发送；全部预检成功才发送第一帧；R37 将 fresh owner 发布延后至全部发送及完成裁决成功。单批最多 4096 updates / 4 MiB 源字段 / 4 MiB 编码对象；整段最多 65536 updates / 64 MiB 源字段 / 64 MiB 编码对象 / 4096 批次，reader WAL 前缀仍最多 64 MiB。原子拒绝覆盖单消息超限、整段超限及坏后页；传输失败按未完成 load 处理。真实 stdio 覆盖旧上限以上的更新数/source/encoded；Zed 1.32.0 原帧核对全部 4105 条历史和响应顺序，UI 历史尾部/续答可见。证据见 [`../plans/verify/acp-bounded-replay-r36.log`](../plans/verify/acp-bounded-replay-r36.log) 和 [`../plans/verify/zed-acp-bounded-replay-20261212/README.md`](../plans/verify/zed-acp-bounded-replay-20261212/README.md)。
- `session/prompt`、load 和 resume 共用单 worker，多会话任务可排队；最多 128 个未结算任务。同会话 load/resume 与 prompt 互斥；读循环可处理取消、初始化、权限响应和旁会话 close/new/delete。旁会话 load 也排在该 worker；stdio 单客户端，输出阻塞仍影响响应写入。

## 门测（本轮证据）

- `tests/server/test_acp.lpr`：R37 最终全套 **48/0/0**；新增 10 门涵盖异步准入、带类型取消、完成裁决、128 上限、异常清理、请求取消权限隔离、EOF 活动/排队任务及响应屏障、reader/plan 取消与真实 host owner 清理；覆盖协议/权限/取消/删除、旧聚合 helper 的精确预算、语义顺序、新计划空历史/非法批次/不可分割消息/编码膨胀分批/幂等重读/追加隔离、65536 精确总数与溢出、坏后页及跨批 toolCallId。
- `scripts/check_acp.py` + `make check-acp`：真实 stdio **18/18 场景通过**。长历史组覆盖 2105/4105 连续消息与恢复后 prompt，4097 updates、累计源字段/编码超过旧 4 MiB 成功且 resume 静默；65537 updates、编码 >64 MiB、损坏在第4097条的6505消息夹具均整体失败、零历史帧、fresh owner不注册、WAL不变。新增 fresh/warm 发送中取消、取消后完整重试、旁请求响应和 EOF 活动 load/排队 resume；close 场景按单 worker 队列语义验证权限应答和旁会话 load。其他权限/流式/取消/delete 回归保持。
- R32 红绿：原实现 protocol `0/1/0` 且真实请求为 `-32601 method not found`；外部租约失败门先抓到 clean meta 时间戳变化，使用 facade 的条件确认后全目录快照不变。最终门与静态结果见 [`../plans/verify/acp-delete.log`](../plans/verify/acp-delete.log)。

## ACP 输入帧与请求载荷字节预算（I01a-o，R38 DONE）

R37 的 128 个任务上限限制任务数量，不能限制每个请求保留的文本大小。R38 在 ACP stdio 入口和协议任务登记处增加共享字节上限；完整方案、五仓来源及验收标准以本节为唯一设计主源。

### 预算与错误语义

| 层级 | 上限 | 计量与处理 |
|---|---:|---|
| 单输入帧 | 4 MiB | UTF-8 原始帧字节；不计 `LF`，计入 `CRLF` 中的 `CR`。读取器只按 `LF` 分帧，交给 JSON 前剥去紧邻 `LF` 的 `CR`。EOF 前没有 `LF` 的末帧按完整末帧处理。 |
| 未完成请求 | 16 MiB | 对已接收的 `session/prompt`、`session/load`、`session/resume`，按完整原始帧字节保守计费；包括排队、活动、取消清理和终响应写入期间。 |
| 并发任务数 | 128 | 沿用 R37 上限；数量和字节额度都必须通过才建立 job、占用 session 或提交 executor。 |

读取器在累积缓冲达到单帧上限后停止接收该帧。再收到第 4 MiB + 1 个帧字节（无论后续是否有换行）即向 stderr 报告帧超限并以退出码 `2` 结束 ACP 进程；不把截断内容送入 JSON parser，也不尝试丢弃到下一个换行重同步。有效 JSON 的末帧允许以 EOF 结束。帧上限在协议 `HandleLine` 入口再次检查，且发生在空白扫描和 `JsonParse` 之前；显式传入的帧字节数不得小于实际行字符串长度，避免内部调用方低报绕过帧帽或少计额度。超限帧没有可信 request ID，因此不写 JSON-RPC 错误响应。

当总请求额度不足时，协议在同一 jobs 锁内、创建 job 前拒绝请求，返回 `-32000` busy；不进入 host 或 executor，不占 session。每个已接收 job 以 job 自身持有 prompt 文本或 load/resume cwd，executor 闭包只捕获 job。`EndJob` 在终响应写入结束后清除载荷并恰好返还一次原始帧额度；取消、host/submit 异常、EOF 排空和响应写失败都复用这条释放路径。额度在 job 与响应生命周期结束前保持占用。

该额度约束输入帧和由未完成请求拥有的载荷，不承诺 JSON parser 内部放大、运行时/会话固定内存、序列化临时值或 stdout 阻塞下的进程 RSS 上限。CLI、配置、ACP v1 方法/消息形状和会话存储格式无需迁移；超上限请求的行为变化如上。

### 五仓与 core 选择

| 参照（只读固定检出） | 源码事实 | 选择与边界 |
|---|---|---|
| codex `b12ac84be` | `codex-rs/protocol/src/user_input.rs:10` 将用户输入限为 1 Mi 字符；`app-server/src/request_processors/turn_processor.rs:503–522` 累计 item 字符并拒绝。 | 借鉴在业务准入处累计并明确拒绝；字符预算不等于 UTF-8 帧字节，故不照搬数值或单位。 |
| opencode `8c74af2695` | `packages/process-daemon/src/protocol.rs:20,333–347` 先读 4 字节长度并在分配 payload 前检查 8 MiB；另有 1 MiB 输入业务帽。 | 借鉴先验边界再物化、区分帧与业务额度；其二进制长度前缀不适用于 ACP NDJSON，本轮取更保守的 4 MiB 帧帽。 |
| grok-build `2bdd1d6a` | `xai-acp-lib/src/line_reader.rs:137–177` 有界 `fill_buf/consume` 行读取；实际 shell `stdin_reader.rs:60–90,169–190` 仍通过 `read_until` 进入 64 项 channel，`agent/app.rs:245–263` 消费该路径。 | 借鉴跨块保持未完成行有界；逐条区分工具实现与真实调用路径，不把独立 bounded reader 误当实际入口已限额。 |
| deepseek-harness `fcc0ad46` | `packages/acp/acp/src/index.ts:374–377` 接入 SDK `ndJsonStream`；wrapper 未显式限输入帧，SDK 内部上限未核实。 | 记录为无可确认的 wrapper 预算；不推断 SDK 无帽，也不照搬未知语义。 |
| t3code `65accaf23c` | `packages/effect-acp/src/protocol.ts:184–220` 按 chunk 最后换行解析；notification pending queue 为 32 项/16 Mi UTF-16 code units，允许淘汰最旧项。 | 借鉴跨 chunk 保留后缀；通知 best-effort 淘汰不适用于已接受的 ACP request，request 采用拒绝和精确归还。 |

core 现货核对：`IoFdReadLine`/`StdInReadLine` 是交互行读取，超限后排空且不报告溢出，底层分块读遇换行会丢同块余下数据；固定 1 Mi token 的 `Scanner` 不能区分 EOF 与超帽，且不是 ACP 行读取契约。选择复用 `nextpas.core.platform.console.platform_console_read` 分块读取、`nextpas.core.bytes.TBytesBuilder` 有界累积及 `BytesToString` 转换；这些符号均已在 `origin/main` 存在并在本轮 `core-required-symbols.txt` 登记。读取器保留同块未消费后缀并只在 LF 处分帧。Windows 管道写端关闭时，`ReadFile` 可通过 `PLATFORM_ERR_PIPE` 报告 EOF；读取器用 `nextpas.core.platform.error` 的单次 portable/raw 错误捕获将该码归为 EOF，其他读取错误仍失败关闭。无需 core 反哺，也不在 app 新写通用 reader、byte builder 或 JSON parser。

### R38 验收结果

- `tests/server/test_acp.lpr`：**53/0/0**。新增五门覆盖：协议 `HandleLine` 精确帧帽/+1 与 `AFrameBytes` 低报拒绝；16 MiB 精确累计/+1 与取消后额度复用；submit/host 异常后额度释放；终响应阻塞期间额度继续占用、释放后满额重试；响应写失败后的额度归还。
- `scripts/check_acp.py` + `make check-acp`：真实 stdio **20/20 场景通过**。新场景覆盖精确 4 MiB LF/CRLF、同一输入流多帧和 EOF 末帧；4 MiB + 1 的 LF/CRLF/EOF 帧均以 rc=2 退出、stdout 无响应且 stderr 有诊断；另保持 stdin 打开、不发送 LF，确认读循环收到第 4 MiB + 1 字节后立即退出。
- `make NEXTPAS_CORE=/home/dtamade/projects/nextPas/core check-core docs-check check-docs-truth check-cli-contract check-cli-docs check-modules && git diff --check`：收尾通过；core 242 项/缺失 0，CLI 契约 193 项一致，模块图 383 单元/3766 边/3761 行/12 语义边，测试注册 4388 项，文档引用和状态一致。`check-duplication` 也已通过；完整门测证据见 [`../plans/verify/acp-input-budget-r38.log`](../plans/verify/acp-input-budget-r38.log)。Windows EOF 路径以 core 错误源码映射为依据，本机为 Linux，未执行 Windows 运行时验收。
- 本轮只改 ACP CLI 边界，无 UI、ACP 方法/消息形状、CLI 参数、配置或会话格式变化；无需真实 Zed UI 复验。R37 Zed 4105 条正常恢复结果保持原证据范围，不作为新帧边界的证明。

## ACP JSON parser 分配预算（I01a-p，R39 DONE）

R38 的 4 MiB 原始帧帽限制了输入长度，不能限制 core JSON parser 按输入长度预估的节点表及重分配峰值。R39 在 `TAcpServer.HandleLine` 单帧解析调用点注入现有 `TBoundedAllocator`，每个 JSON 文档的同时存活 allocator 请求载荷预算为 **64 MiB**；预算在整次同步解析期间独立建立，解析结束/失败释放文档后归零。它统计 allocator 请求的活跃载荷字节，不含 allocator wrapper/header、原始 Pascal 字符串及运行时固定开销，也不代表进程 RSS 上限或多连接总预算。

解析输入使用借用的 `TStringView`，在同步调用期间裁去 JSON 外部首尾 `<=32` 字节，与 core parser 的外层空白规则一致。这样 4 MiB 帧尾部填充不会放大 core 按 `AInput.Len div 4` 计算的节点初始容量；帧额度仍按 R38 原始行字节计费。视图不跨 `HandleLine` 生命周期保存，ACP 异步 job 仍持有自己的字符串载荷。

allocator 拒绝，或 core parser 报告 `out of memory`，返回 JSON-RPC `-32000`、消息 `JSON parser allocation budget exceeded`。失败解析尚未完成外层 JSON-RPC 对象，request ID 不可信，响应使用 `id:null`；后续输入帧继续由同一 ACP 进程处理。语法错误与非对象根仍返回 `-32700 parse error`。该限制只影响 ACP 入口，不改变 core JSON 全局分配策略、其他 JSON 调用方、ACP wire 形状、CLI 参数、配置或会话格式，无迁移步骤。

### allocator 测量与门测

256 MiB 测量预算下，未裁剪的 core `JsonParseWith`：

| 输入 | 长度 | PeakBytes | 结果 |
|---|---:|---:|---|
| 4 MiB 尾部空白稀疏 notification | 4,194,304 B | 41,946,368 B | 解析成功，拒绝数 0；释放文档后 ActiveBytes=0 |
| 1,000,000 项标量数组 | 2,000,056 B | 60,002,704 B | 解析成功，拒绝数 0；释放后 ActiveBytes=0 |
| 1,200,000 项标量数组 | 2,400,056 B | 72,002,704 B | 测量预算下解析成功；64 MiB生产预算拒绝重分配，释放失败文档后 ActiveBytes=0 |

PeakBytes 包含 `realloc` 迁移时旧块与新块的同时存活请求，故高密度案例的峰值高于解析完成后的活动分配。未裁剪测量用于观察 core 现有路径；生产入口已先剥离两端空白。ACP 单元 **55/0/0**，真实 stdio **21/21 场景通过**，覆盖 exact-cap 稀疏帧、密集请求资源拒绝、`id:null` / `-32000`、后续合法 initialize 恢复。证据见 [`../plans/verify/acp-json-budget-r39.log`](../plans/verify/acp-json-budget-r39.log)。

### 五仓对照与选择

| 参照（固定只读检出） | 源码事实 | 选择与边界 |
|---|---|---|
| codex `b12ac84be` | `codex-rs/app-server-client/src/remote.rs:67,816–817` WebSocket frame/message 128 MiB；`cloud-client/src/lib.rs:33` gRPC 消息 64 MiB | 借鉴传输层显式消息边界；其协议帧限不能替代本仓 JSON parser 每次调用的 allocator 预算。 |
| opencode `8c74af2695` | `packages/client/src/mcp.ts:157–164` 通过 `JSON.parse` 后检查对象；`packages/plugin-browser/src/stream-wire.ts` 有独立 64 KiB 流帧边界 | 保留帧与解析资源分层；拒绝把浏览器子协议帧帽等同 MCP parser 内存帽。 |
| grok-build `2bdd1d6a` | ACP connection 路径在 `connection.rs:1423` 分类 `serde_json` 错误，hello 在 `handshake.rs:56` 解析；连接建立位于 `connection.rs:1367` | 借鉴解析错误在协议连接边界归类；没有依据把别处 serde 错误处理推成通用 allocator 上限。 |
| deepseek-harness `fcc0ad46` | `packages/sdk/protocol/src/transport.ts:65–280` 缓冲到换行后 `JSON.parse` | 当前 transport 层未见 parser allocator 预算；范围限于已读 SDK transport，不概括其他路径。 |
| t3code `65accaf23c` | `apps/server/src/guest/http.ts:128–137` 限制 64 KiB 请求体；`scheduledTasks/webhookRoute.ts:58–78` 对声明长度与实际 reader 均设帽 | 借鉴声明长度与实际读入双重限制；这些 HTTP/Webhook 限额不能证明 ACP JSON parser 有逐文档 allocator 预算。 |

**取舍**：只在 ACP protocol 入口复用已经存在且位于 core `origin/main` 的 `JsonParseWith`、`TBoundedAllocator`、`DefaultAllocator` 与 `TStringView`；不复制 parser、不修改 core 的全局节点估算、不把请求帧帽降到妨碍现有客户端的值。64 MiB 可容纳已测 1,000,000 项解析峰值并拒绝 1,200,000 项的 72,002,704 B 峰值。R39 对 4 MiB 尾空白的峰值测量是未裁剪 core parser 的直接调用；生产 ACP 已剥离外层空白。结构内空白仍进入 core 节点长度估算，生产形状的内部空白夹具需在后继 core 优化候选中实测。

## 长历史请求任务与取消（I01a-n，R37 DONE）

实现：load/resume与prompt复用CLI的单worker执行器和同一任务登记/EOF排空计数，读循环继续处理初始化、通知、权限响应和旁会话生命周期。单worker保持runtime与投影串行，最多128个已接收未结算任务（含写响应），超限返回busy；不增加独立线程池或第二owner表。

- `$/cancel_request{requestId}`通知按JSON类型和值匹配已登记请求；数字与字符串不同，等价转义字符串相同。未知/已完成/无效ID无副作用，重复未结算ID返回 `-32600`；请求身份保留至终响应写完，成功裁决后的取消无副作用。同会话load/resume与全部prompt互斥，原prompt队列语义保留。
- 共享请求控制对象持有cancel event及完成锁；取消和TryComplete单点裁决。load/resume取消返回原请求`-32800`，不能返回`{}`；prompt定向取消仍返回cancelled stopReason。`session/cancel`只取消目标已接收prompt，不能污染load或未来请求。
- host及预检计划在读页/批次/逐帧间协作检查；已有有界session打开/fold和单次序列化不强制中断。实际读循环已解耦，输出写入仍受stdio backpressure约束，无亚毫秒或硬实时承诺。
- 全量预检仍在首帧前完成。取消前未发送则零历史，发送后允许已发前缀但最终为取消错误；保留已有owner，fresh owner仅在全部发送且请求完成裁决成功后发布。失败/取消/异常清掉未发布Sess/Rt和reader/plan，busy登记至host返回清理完成；排空计数延续至响应写完。
- EOF宽限后取消所有已登记任务，排队load不进入host，活动load在检查点退出；等待任务与响应写入结束再释放server/host/pool。阻塞输出须进程监督者处理，本轮不放宽原排空生命周期。

内部 API 迁移：`IAcpHost.LoadSession(...; const AControl: IAcpRequestControl; out AErr)` 接收请求控制对象；host 在检查点读取其 `CancellationEvent`，全部发送后以 `TryComplete` 裁决，再发布 fresh owner。server、生产 host 与测试 host 同轮迁移。`AcpPrepareHistoryReplay` / `ReadBatch` 追加可选 `IEvent=nil`，旧调用保持。`IAcpExecutor` 接收后异步执行且恰好一次；提交失败须在接收前抛出。CLI/config/持久格式无迁移，wire 使用标准取消通知。

```json
{"jsonrpc":"2.0","id":"restore-1","method":"session/load","params":{"sessionId":"acp-…","cwd":"/workspace"}}
{"jsonrpc":"2.0","method":"$/cancel_request","params":{"requestId":"restore-1"}}
```

取消赢得裁决时原请求返回 `{"jsonrpc":"2.0","id":"restore-1","error":{"code":-32800,"message":"request cancelled"}}`。客户端等待终响应后重试；成功裁决已赢时仍返回成功。`session/cancel` 保持 prompt-only。

对照：codex `b12ac84be` thread_lifecycle.rs:443/505保留线程所有权再取消请求；opencode当前`8c74af2695`（R36比较后外部推进）acp/turn.ts:425-446注册先于运行、请求取消等待join；grok-build`2bdd1d6a` extensions/auth.rs:61带request_seq避免延迟取消误伤新请求（load取消同形N/A）；deepseek-harness`fcc0ad46` acp/index.ts:241的activating集合/AbortSignal/finally及失败关闭；t3code`65accaf23c` effect-acp/protocol.ts:40带类型request身份与出站响应ACK。采用请求身份、准入先登记、协作取消及响应完成归属；保留单worker与core Event/Mutex、拒绝强制杀线程/仅超时释放。v1 CancelRequestNotification的requestId与-32800由本地schema-v1.gen.ts:7702/1402核对；官方cancellation页面本轮抓取返回 `CRAWL_NOT_FOUND`（HTTP状态未核实），规范锚点使用该固定schema与既有官方文档链接。

验收：同一生产HandleLine入口的manual executor先0/1/0（expected 0 / actual 3），实现后转绿；活动/排队取消、请求ID类型/转义、同会话busy、旁会话响应、取消后后续load、错误/异常/排队上限、EOF活动load和响应屏障、生产host前缀取消无fresh owner。最终ACP48/0/0、stdio18/18（含新增取消子路径）与Zed4105条正常恢复/续答1/0/0通过。证据见 [`../plans/verify/acp-load-cancel-r37.log`](../plans/verify/acp-load-cancel-r37.log) 与 [`../plans/verify/zed-acp-load-cancel-20261212/README.md`](../plans/verify/zed-acp-load-cancel-20261212/README.md)。

## 标准 v1 两遍有界回放（I01a-m，R36 DONE）

实际客户端采用已支持标准 v1 的 Zed 1.32.0。第一遍消费全部语义历史并执行消息校验、投影和预算准入，仅保存 reader-local cursor、该批读取消息数及统计；成功后第二遍同源读取/投影并顺序发送，最后才返回 `{}`。全部预检前零历史更新、fresh owner不注册；`session/resume`继续静默。

| 层级 | 硬上限与所有者 |
|---|---|
| 固定 source | session reader 打开时最多 64 MiB WAL，保留字节前缀与同源 marker 语义视图；后续追加不进入已打开快照 |
| source页 | 256 消息、4 MiB payload；单条超页预算拒绝 |
| 成功批次 | 4096 updates、4 MiB 源字段、4 MiB 已编码 update对象；投影膨胀时沿完整消息边界减半重试；单消息无法容纳则拒绝 |
| 整段load | 65536 updates、64 MiB 源字段、64 MiB 编码update对象、4096批次；全部累计成功才发布计划 |
| 内存工作集 | 固定WAL/语义views、受限批次描述、当前解码页和当前投影缓冲；不持有完整编码transcript。序列化临时值/JSON-RPC信封/客户端存储另有开销；未给出RSS硬上限承诺 |

`acp.replay` 是唯一投影/预算 owner：`AcpPrepareHistoryReplay` 成功返回 `TAcpHistoryReplayPlan`，失败保持 nil。调用方借用 reader，在 `Plan.Free` 后再释放 reader；`ReadBatch(index)` 可重复调用且无共享推进状态，非法index返回错误和空输出。第二遍复核next cursor、更新数及字节统计；同快照/逻辑根的投影内容纯确定。不可重物化属于内部不变量故障，host停止该请求，绝不补写成功响应。

host完整预检后逐批消费计划；R37 在全部发送及 `TryComplete` 成功后按唯一注册表发布 fresh owner，load返回后协议响应 `{}`。批次仅存在于agent内部，不增加wire cursor、扩展方法、v2事件、CLI参数或配置。历史回放不执行provider/工具/审批、不追加WAL；已有session加载的派生索引流程保持。传输断开/写入失败可能截断已发批次；客户端以成功load响应识别完整回放，重新load从新快照起点恢复。

**预算迁移**：R34整段4096/4 MiB限制显式改为实际host的单批限制，整段受上述新硬上限保护。原数组入口 `AcpReplayMessages` 和聚合入口 `AcpReplayHistoryReader` 保留4096/4 MiB全局契约；需要完整大型历史的调用方使用计划入口。CLI/config/存储格式与ACP v1 framing无迁移操作，客户端无需改造。

## 超预算历史接续能力核验（I01a-m，R35）

**R35能力核验保留为设计依据；R36选择标准v1两遍回放，取代独立扩展优先建议。**

R34 的4097 updates及跨4 MiB夹具确认旧聚合缓冲配额限制。R36进一步区分了「完整请求工作量」与「当前批次驻留量」：标准v1流式通知配合两遍同快照投影即可满足现有客户端的完整恢复；客户端按需翻页仍属独立需求。

### 官方能力与已验收客户端

以下官方页面于 2026-12-12 读取，属于当时的规范快照；后续实施前重新核对对应版本。

| 来源 | 可验证事实 | 对本仓的约束 |
|---|---|---|
| [ACP v1 Session Setup](https://agentclientprotocol.com/protocol/session-setup) | `session/load` MUST 重放整个 conversation，全部条目流出后才响应；`session/resume` 静默附着 | 当前 `{}` 表示完整 load 完成；把首批页面当成功 load 会改变客户端语义 |
| [ACP v1 Extensibility](https://agentclientprotocol.com/protocol/extensibility) | 自定义方法以 `_` 开头，能力通过 capability `_meta` 声明；标准对象根字段保留给未来协议 | 专用页接口应有独立协商与自定义方法；采用双方确认的扩展命名，保持标准 load/resume 契约 |
| [ACP v2 Session Setup](https://agentclientprotocol.com/protocol/v2/session-setup) | `session/resume(replayFrom:{type:"start"})` 重放全部 retained history；`replay_complete` 标记所选重放结束；未知 cursor type 必须 `-32602` 拒绝 | 标准 `start` 与完成标记仍未定义有界页大小、next cursor 或分页重试；custom/future cursor 的 schema 容纳能力需要实际客户端语义支撑 |
| [ACP v2 Migration](https://agentclientprotocol.com/protocol/v2/migration) | v2 整体处于 Preview；逐连接协商版本；prompt 响应改为准入、完成移至 `state_update`，消息改为 patch/upsert，capability 重组 | v2 应另立双版本迁移切片；仅移植 replayFrom/replay_complete 无法满足其完整生命周期 |

本仓已归档的 Zed `1.32.0+stable.402.53049128656d3c46bf910399794d78b2ae83c10e` 真实连接使用 `protocolVersion=1`，请求为 `session/load` 后 `session/prompt`；initialize 未声明本仓自定义历史页能力。原帧见 [`../plans/verify/zed-acp-long-history-20261212/requests.jsonl`](../plans/verify/zed-acp-long-history-20261212/requests.jsonl)。这是该已验收连接的事实，其他 Zed 版本和配置的 v2/扩展支持尚未验证。

### 五仓对照与取舍

固定检出与源码均已打开。路径相对于各自仓库根，作为设计参照；实现依赖继续只用 nextpas.core 与 code888。

| 仓库 / 固定检出 | 源码与事实 | 借鉴 / 选择 / 边界 |
|---|---|---|
| codex `b12ac84be` | `codex-rs/app-server/src/request_processors/thread_processor.rs:3092` turns list；`:3418` resume backwards cursors；`thread_lifecycle.rs:805` resume 返回初页/历史页 cursor | 采用显式页响应、恢复状态与历史获取分层；其 app-server 协议具备配套消费方，ACP wire N/A。旧存储分支每页仍需重放全轨，拒绝把网络分页等同 O(page) 存储读取 |
| opencode `83fffc8b53` | `packages/cli/src/acp/replay.ts:15` 内部分页 200 消息并逐条发送；`service.ts:174` load 等完整 history，`:241` resume 仅 attach；session/list 的 nextCursor 用于会话列表 | 保留现有 load/resume 分工；内部源分页可复用，现货未提供本卡所需的协商式 transcript page/事务完成。直接逐页发送会改变本仓 R34 的预检原子性 |
| grok-build `2bdd1d6a` | `crates/codegen/xai-grok-shell/src/agent/mvp_agent/session_setup.rs:1102,1490` `_meta.cursor` 和 replay gate；`src/session/storage/replay.rs:484` 先 rewind-filter，匹配 eventId 后从下一条继续；未找到回全轨 | **性能/UI 维度锚**：借鉴 replay 与 live 输出隔离、明确切点；该 cursor 是重连增量锚点，缺少有界页完成契约。其 exclusive eventId 与 v2 inclusive cursor 不同，不能照搬；本仓页 token 错误必须显式拒绝，避免静默全轨/重复 |
| deepseek-harness `fcc0ad46` | `packages/api/session-controller/src/history.ts:132` 消息对齐倒页；`types.ts:473` `throughSeq/beforeSeq/maxMessages`；`index.ts:525` 统一 history controller；`packages/acp/acp/README.md` 明示 load 不支持 | 采用固定切点、消息对齐、地址/预算校验及取消入口；ACP load/续读 wire 为 N/A，不能由通用 API 推断 ACP 客户端支持。性能预算维度采用硬限额原则，现有阈值继续由本仓契约决定 |
| t3code `65accaf23c` | `packages/effect-acp/src/client.ts:94,1154` 依据协商版本把 load 转为 v2 resume(start)；`_generated/schema-v1.gen.ts:7063` load response 无 cursor；`_generated/schema.gen.ts:1727` 标准 ReplayFrom 只有 start，另容纳 custom/future；`agent.ts:329` 按 start 选择 load handler | 采用按连接选择版本、保持兼容层单源；schema 接受未知类型/提供 raw request 仅证明传输缝，尚无本扩展的实际页面消费与可见提交证据 |

### 选择与否决

- **选定：标准v1两遍固定快照回放**。opencode提供内部分页/完整load边界，grok-build提供replay gate，deepseek提供固定切点，codex提供源/页/消费分层，t3code提供版本隔离。本仓保持全量预检后发送并增加独立整段硬配额，现有Zed可直接消费。
- **专用协商扩展+受控客户端**保留给主动按需翻页；当前完整冷启动目标可通过标准wire达成，新增客户端/事务协议的维护成本缺少本轮必要性。
- **v1/v2双版本迁移**独立排期。v2的prompt/state/patch/capability整体契约继续按官方来源审查，R36不声明v2支持。
- **保持旧整段配额**已由4097红门和实际Zed4105绿门取代。R36保留单批缓冲上限，新增整段限额并保持预算失败原子性。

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

## 历史回放契约（I01a-h R28 / I01a-l R34 / I01a-m R36）

`session/load` 在成功响应前按会话快照的消息、part 顺序投影标准更新；
`session/resume` 静默附着。protocol 在入队前拒绝目标会话忙态
（`-32000`），旁会话 load/resume 进入同一 worker 队列。所有内容与预算先校验，
随后发送；内容拒绝零历史，发送中取消允许已发前缀。fresh owner 在全部发送和完成裁决后发布。

- owner=`acp.replay`：数组入口与 reader 入口共用唯一消息投影和预算检查；host 经 session facade 打开固定 WAL 前缀的语义 reader。reader-local cursor 仅用于内部读页，ACP v1 wire 无 cursor，也不发送 v2 `replay_complete`。所有页全部校验后公开预检计划，第二遍逐批重物化/发送，完成裁决后 host 注册 fresh owner，最后 protocol 返回 `{}`。
  复用 `AcpMessageChunkUpdate`、`AcpToolCallUpdate` 和既有工具结果/diff 投影。
- user/assistant 文本与 assistant thinking 各用标准 chunk，`messageId` 取持久
  消息 id；取消前缀保留 `_meta.code888.cancelled=true`。系统消息整条跳过，
  不透明元数据不透传。图片用原角色的显式文字提示，引用地址保持私有。
- 分层准入预算：实际host的整段/单批上限由上节「标准v1两遍有界回放」表定义。先检查源字段再序列化；单消息不可分割，后页任一内容/预算失败都丢弃计划并返回 `-32602`。系统消息跳过；其他消息id即使无parts也计入源字段。数组/聚合helper保留旧单数组全局预算。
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
`AReplayHistory:Boolean`；R37 追加 `IAcpRequestControl`，server、真实 host 与测试 host 同轮迁移；CLI 参数、
配置与会话格式保持；R34 facade 仅导出既有 reader 页类型/常量。真实 Zed 短历史由 R31 验收，2105 条长历史由 R34 验收，R36 的4105条标准v1冷启动/续答有新证据。迁移：无需更改配置或存储格式；预算分层的行为变化见R36表，超过新整段或单消息上限继续整体拒绝。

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
