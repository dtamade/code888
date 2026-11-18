# codeServer888 重构主源（本机唯一编码 agent 引擎）

> 状态：规划冻结，L5 多设备友好与 hub 可选传输已并入，待按 §12 分阶段落地。
> 日期：2026-10-02。
> 一事一主源：本文件是 codeServer888 重构的唯一主源，不另起日期后缀文档。
> 北极星仍是 `docs/plans/ROADMAP.md`，本文件只登记，不替代 ROADMAP。
> 基线：`docs/architecture/overview.md` §1 两层五平面、`docs/module-registry.md`、
> `docs/plans/ROADMAP.md` §1.3 M14、`docs/superpowers/specs/2026-09-30-r3-hub-relay-design.md`、
> `docs/plans/concurrency-scheduling-draft.md`、`docs/plans/grok-build-baseline.md`、
> `docs/plans/physical-isolation-decision.md`。

## §0 术语冻结

| 名 | 指 | 备注 |
|---|---|---|
| `codeServer888` | 本机唯一常驻引擎进程 | 本重构的目标进程，唯一名 |
| `code888` | 客户端命令（tui 渲染、cli 解析） | 默认连 `codeServer888`，`--local` 保留直跑 |
| `codehub888` | 公网薄 hub（纯反代，只运字节） | 注册、票据、路由、限流、审计，不存 agent 真相 |
| `codelink888` | 开发机侧转译适配器（hub 团队写，只转译不执行） | 持有出站 WSS 常驻；`codeServer888` 只接本机回环，不再拨号（P0-2 移交，见 `r3-hub-relay-plan.md` P0-2 节） |

`daemon hub / engine888 / codeEngine888 / codeAgent888` 一律作废，只在 §10 对照表出现一次。
全仓改名达标线：除 §0 声明与 §10 对照表外零残留（`check-duplication` 旧名规则看守，见 §9d 行）。

```mermaid
flowchart LR
  TUI["code888 tui/cli"] --> CS["codeServer888<br/>唯一常驻引擎"]
  IDE["VSCode"] --> CS
  CS --> H["codehub888<br/>公网薄hub"]
```

## §1 目标形态

本机常驻一个 `codeServer888`，所有入口连它，真相只在它里面一份。

* 引擎进程唯一：Accept 循环 + 连接任务 + turn 池 + 出站队列 + `TSessionGateTable`。
* 引擎实例按 Session：每 Session 独立 `TRuntime`，同 Session 跨连接串行，不同 Session 并行。
* 客户端变薄：TUI 留渲染和窄口命令，CLI 解析后走 RPC，不再各带内嵌引擎。
* 远端复用同一路由：`codeServer888` 经可配传输接 `codehub888`（默认 WSS，见 §5），路由键 `(tenant,sessionId)`，手机 PWA 与远端 Web 回连自己机子。
* 专注编码：工具、权限、工作树、提示词全部按编码域做深，不做通用平台抽象。

## §2 非目标

* `writer888 / work888 / Team888` 不进本期，记后继档案。
* 团队常驻自触发、成员互 @ 自由讨论、团队级共识协议不做。团队保持单发扇出：上限 8、按装配序回填、跑完即散。
* QUIC 首版、原生 APP、hub 存 agent 真相不做；hub 主动向开发机拨号（入站方向）不做，开发机向 hub 出站常驻按 §5（P0-2 前为 daemon 出站自持，现已退役：出站主体归 `codelink888`，`server.relay.dial` 留仓参照，见 `r3-hub-relay-plan.md` P0-2 节）。
* `runtime` 状态机、`session` 落轨格式、`protocol` 类型不重写，只加字段。
* 不搬 `src/` 物理布局，双模过渡约束见 `physical-isolation-decision.md`。

## §3 切口

### §3a 入口变薄

* TUI：`LaunchTui` 主循环保留，走快照轮询 + 事件订阅连 `codeServer888`，`--local` 直跑保留。
* CLI：短命令先走 RPC（`session list / state / export / permission rules`），`analyze` 最后切；`doctor` 加 hub 探活行。
* VSCode：单窗口 stdio 保留，多窗口经 UDS/TCP 共享同一进程。

### §3b 发现拉起

* UDS 固定路径探活（缺省 `<Code888Home>/codeServer888.sock`，`Code888Home` 决议 env `CODE888_HOME` → `~/.code888/`，见 session CONTRACT §6.1；显式 `--uds` 覆盖；TCP 回退缺省 `127.0.0.1:0` 系统分配），`server.auth` 0600 复用，就绪后再连（不新增就绪 RPC；就绪语义复用 R1/R2 现有 HTTP `/readyz` 与 `control/status`）。
* 无进程自动拉起，双 TUI 同时拉起以 pid 文件（`<Code888Home>/codeServer888.pid`）互斥 + `control/ping` 复核；僵尸 pid/socket（锁主 crash 残留）探活失败后删 pid + unlink socket 重建。
* 版本握手不一致拒绝启动并报明确错误码，token 缺失按现有三源解析失败即拒。

### §3c 内核冻结清单

* `runtime` 装配语义、`session` append-only、`protocol` 纯数据、`sched` 三层门（全局门 → 通道门 → 会话 FIFO 门，定义见 concurrency-scheduling-draft §3.2 三层结构）、`workspace` 逻辑根、`tools` 编码专用集全部原地复用。
* 依赖只朝内，`workspace → tools` 禁令、`tools → workspace` 仅 `workspace.permission` 中性类型例外，判据以 `scripts/check-modules.sh` exit code 为准。

## §4 模块顺序

一次主攻一个 registry 模块，先读 CONTRACT，再实现，再 `tests/<module>` 门测绿，再下一模块。
通用能力下沉 `nextpas.core`，缺口走 git worktree 反哺，不在 code888 手写第二套。
三仓对照短表：codex 同 workspace 双进程、opencode 同仓 server+cli、grok-build 同 workspace leader 独立进程。借布局思想，不抄包名与 API。

## §5 传输（hub 可选，三档可配）

> P0-2 出站移交（2026-10-09）：本节“`hub.enabled=true` 才建出站常驻”口径退役为历史快照；出站 WSS 持有主体移交 `codelink888`，`codeServer888` daemon 只接回环不再拨号（CLI 见出站请求即 `exit 3`，见 `r3-hub-relay-plan.md` P0-2 七接缝）；下文传输表与五键形状保留备查，拨号行为以 P0-2 为准。

`hub.enabled=false` 为默认：本机全功能，不拨出站。`hub.enabled=true` 为历史快照（P0-2 前 daemon 出站口径，现已退役；现行 daemon 见出站请求即 `exit 3` 拒，出站由 `codelink888` 持有），只做透传；hub 断线只影响远端，本地 turn、取消、steer 不停。

| 档位 | 链路 | 默认形态 |
|---|---|---|
| 本地 | TUI/CLI 连 `codeServer888` | UDS 长连接 + 长度帧 JSON-RPC 优先，TCP 127.0.0.1 回退 |
| 本地 | VSCode | 单窗口 stdio，多窗口 UDS/TCP |
| 本地 | 健康检查 | HTTP `healthz / readyz`，同端口嗅探 |
| 远端 `hub.transport=auto` | 开发机到 hub | 默认 WSS：443 穿透最稳，心跳 + 指数退避，cursor 续传；出站由 `codelink888` 持有（P0-2 起 daemon 不拨号，`server.relay.dial` 留仓参照），禁 `http.impl.*`/QUIC 直连；QUIC 可用再议 |
| 远端 `hub.transport=wss` | 开发机到 hub | 显式锁定 WSS，长连接常驻（持有主体归 `codelink888`，见上） |
| 远端 `hub.transport=quic` | 开发机到 hub | 后继 opt-in：有门面后运行时失败回落 WSS；core 门面未到前启动拒（退出码 3）不静默回落、不进默认路径（Transport 仅统计/审计键用） |
| 远端 `hub.transport=tcp` | 局域网自托管（入站监听形态；出站 `hub.transport` 落定值仅统计/审计键用，拨号恒 WSS，见本节传输分工与 remediation X 章） | 仅限局域网，不进公网默认 |
| 远端 | 浏览器到 hub | WSS 优先，WebTransport 后继 |

配置单源进 config schema（L5，缺省 fail-closed）：`hub.enabled=false` / `hub.url=""`（空即不拨）/ `hub.transport=auto` / `hub.heartbeat_s=15` / `hub.backoff_s=1,60`（指数退避 1s 起 60s 封顶 + jitter）；钳制：`heartbeat_s` 1..120，`backoff` 上限 ≤300s，`transport=quic` 无门面时启动拒（退出码 3）不静默回落；env overlay `CODE888_HUB_*` 可覆，`GetOrigin` 可溯每键来源。

底座只经 `core http.server/router/websocket/sse` + `net tcp/uds` + `platform_poller` 门面，不直链 `http.impl.*`。

## §5a hub 安全与可观测增量

* 票据三源：env `CODE888_HUB_TOKEN` → 文件 0600 → 首启生成，TTL 600s，轮换双窗口 300s，每次路由查撤销表（沿 server S15 三源语义；link 拨号头回退链 `旗标 > CODE888_HUB__TICKET/TENANT env > 缺席` 为出站拨号取值口径，与三源存储语义正交：前者管票据哪来，后者管本轮拨号用什么）。
* 出站 relay 队列有界：`TRelayOutbox` 128 帧封顶，满而拒按租户记账（`relay.stats` shed + `relay.audit` rakShed），超限 `-32002` 带 `retryable:true` + `data.source=tenant-relay`（H-series 落发射点；缺席态实际仍单值 `local-d37`）。
* 统计按传输分列：握手耗时、重连次数、`isReplay` 去重数进租户级统计。
* 转发三输入（H-series 展开）：租户允许（`RelayTenantAllows`） + 方法可重放（`RelayFrameReplayable`：查询/订阅可重放，turn/cancel/approval/create 未知一律不可重放） + 载荷 64KiB 内；三真才转。
* 安全默认：公网只出站不起入站，`127.0.0.1` 默认绑定，`Origin:null` 拒绝，TLS 必校验。

## §5b 工具执行上限（OOM 防线配置）

* `tools.exec_mem_limit_mb` 缺省 512MB（钳制 64..8192，0=缺省走 512；越界 daemon 启动拒 exit 3 + `ToolExec` pre-spawn 拒，子进程永不建）：code888 只填纯数据，经 `core.process` 落实（Linux `RLIMIT_AS` / cgroup 切片、Windows Job Objects、macOS `RLIMIT_AS` 只存在于 core 内）；超限内核杀子进程，引擎收结构化错误继续服务。OOM 为具名失败 part + hook，不静默；`doctor` 第 6 行显隐生效值（裁决层，内核强制落地为 core 反哺项，未到前无内核帽）。
* `tools.exec_cpu_limit_s` 缺省 60s（钳制 5..3600，超时走进程组杀含孙进程）。
* 单次输出 64KiB 截断全平台同值：超限截断加 `truncated:true`，`events.jsonl` 只记截断后结果。已按 L6 对齐为 64KiB（`tools/CONTRACT.md` §5 修订刀 f035c81，双值并存期结束），验收以 CONTRACT §5 为准（本主源只提需求，不替代 CONTRACT 权威）。
* 并发乘法封顶：`max_exec_concurrent × exec_mem_limit ≤ RAM × 0.6`，转 D37 进程执行通道配额（`Exec` 映射执行通道，见 runtime CONTRACT §3.8 已落地 f035c81），超限排队再 shed。
* `doctor` 显隐生效值：第 6 行 `hub/exec limits` 报标量生效值（`hub.enabled/transport（auto 落定 wss）/heartbeat/backoff/exec_mem/exec_cpu`，越界标 `(invalid: …)`、nil 标 `(defaults)`）；只报不拦，daemon 启动门处 fail-closed 拦（exit 3）。

## §6 双端同会话（多设备首版：可看可排队，不做合并）

本地与远端同开一个 `sessionId` 时，共用同一真相，写串行，看并行。多写合并（OT/CRDT）不做，以单写排队代替。

* 执行：同会话单 `TRuntime`，先到先跑，后到排队（三信号：排队位 + 预计等待 + 主动取消；回显合并后生效序），排队满统一 `-32002 retryable`（工具内排队仍走 tool_result），出站 relay 队列满按租户 shed（码同形 `-32002` 不同源：本地 D37 vs 出站租户桶，`data` 注来源）。
* 取消：`cancel` 并发打断当前 turn，两端同见中止标记。
* 输入：两端 `steer` 进同一输入盒按到达序消费，回显实际生效序。
* 审批：tool confirm 先到为准，后到回明确拒绝码。
* 跟随者改排队可写：读放行，写进排队（满才具名 shed），仅审批后到回明确拒绝码；现 server CONTRACT §9.4 `IsFollower` 恒真四写全拒按本主源改排队语义（见 §9d 行）。
* 观看：同一 `events.jsonl`，同一快照，`presence` 三字段与 `superset` 首条一致。送达按连接独立记账，慢端只丢自己的字节。
*  Kill -9 语义：重启只恢复 `events.jsonl` 真相，在飞一律按取消/重放处理，`isReplay` 去重兜底；排队位与出站余量不恢复，门席位重建（`server.diag` 转储备查，L3）。
* 设备：每设备独立票据，丢设备只吊销一块；hub 出站断开时序：退避重连 → cursor 续传 → `isReplay` 去重计数进租户统计 → 本地不受影响（门测 `test-server` 内命名用例，L5）；远端 presence 变 stale，重连一次补齐零重放。

## §6e 远程协同最佳形态（2026-11-19 定稿；证据分级）

> **写法约定**：每条断言标证据等级——**【实测】**本机真进程/真 HTTP/真 WS 观测；
> **【源码读】**读源码得出，未运行时验证；**【未验证】**尚未取证，只作设计假设。
> 禁止把【源码读】当【实测】引用。

### 6e.1 结论：一个客户端 = 一条长连接；事件分两级

```
┌────────── 客户端（同一份 UI）─────────────┐
│ 浏览器 PWA /ui/chat  │  手机壳（只做 3 件事） │
│                      │  推送 · 令牌 · 保活    │
└──────┬───────────────┴───────────┬────────┘
       │ 长连接（WS / TCP / UDS）   │ 出站推送（可选）
┌──────┴───────────────────────────┴────────┐
│ codeServer888（唯一真相）                   │
│  ├ 真相轨 events.jsonl → 环 → stream(cursor)│
│  └ 增量轨 runtime delta → 在线连接（可丢）   │
└──────────────────┬─────────────────────────┘
                   │ 出站 WSS（字节级）
             ┌─────┴──────┐
             │ codehub888 │ 只运字节，不解析语义
             └────────────┘
```

### 6e.2 六条裁决（含证据）

**D1 · 状态型能力只在长连接上；`/rpc` 降级为只读**

- **【实测】** `POST /rpc` 每请求新建 `TAgentServer`，`FEntries` 为空：
  `session/create {"id":"wb"}` → `{id:"wb"}`；紧接着 `turn/run {"sessionId":"wb"}`
  → `-32602 unknown session: wb`。即 `/rpc` **无状态**。
- **【实测】** `GET /ws?auth_token=…` 是连接内单实例：`auth → session/create →
  turn/run → event/stream` 全通，返回 8 条含 assistant 全文的事件。
- 裁决：create / turn / cancel / approve **只**走长连接。`/rpc` 保留只读查询与
  `event/stream` 轮询（hub 共享后可用），并对需要会话实例的方法**明确拒绝**——
  禁止「创建成功、下个请求不存在」的假成功。

**D2 · 事件分两级（整个设计的地基）**

| | 真相轨 | 增量轨 |
|---|---|---|
| 来源 | `events.jsonl`（唯一真相） | runtime `TOpsStreamCallback` |
| 粒度 | 整条消息 | 逐 delta |
| 落盘 | 是 | **永不** |
| 续传 | `cursor` + `isReplay` | 不续传 |
| 丢失 | 不允许 | 允许 |
| 帧名 | `code888/event` | `code888/stream` |

- **【实测】** 真相轨粒度是「整条消息」：`events.jsonl` 的 `message_appended`
  payload 已含完整 assistant 文本，一步到达。
- **【源码读】** `TOpsStreamCallback = procedure(const ADelta: TStreamDelta)`
  （`runtime.ops.pas:33`），`TStreamDelta` 携带 `Text` / `ToolArgsFrag` / `ToolId` /
  `Usage` / `FinishReason`（`protocol.types.pas:215`）——完整细粒度流可用。
- **【源码读】** `grep -rn 'SetObserver' src/code888.server.*` 零命中：server 侧从未
  接增量观察者。故远程端今天只有粗粒度真相。
- **【未验证】** `/ws` 是否主动推帧。源码读只见「读帧→处理→回写响应」循环、无出站
  队列；但本轮 WS 探针按 `id` 分流会跳过事件帧，**该探针不能证明它不推**。留待
  R-B85 用「双连接旁听」实验判定。
- 合并规则（契约级，唯一一条）：**增量只画在飞气泡；同一 `message_appended` 到达即
  整体替换该气泡；重连只补真相，绝不重放增量。**

**D3 · UI 单源：界面只有一份，由引擎 `/ui/*` 提供**

- **【实测】** R-B83 后 `/ui`、`/ui/`、`/ui/index.html`、`/ui/chat`、`/ui/approve`、
  manifest、`sw.js` 均 200；挂载前全 404。
- 壳只做推送唤醒 / 令牌安全存储 / 后台保活，壳内零业务分支。
- 拒绝对照：t3code `apps/web` + `apps/mobile` 两套 UI（必然漂移）。

**D4 · 推送可缺省，正确性不依赖推送**
推送只解决及时性，`cursor` 解决正确性。无推送 → 重连补齐；有推送 → 三类（完成 /
失败 / 待批准）。自持 VAPID / APNs；订阅表只存 endpoint+token，不存 agent 真相。

**D5 · 配对带地址，不做 mDNS**
二维码/配对码一次带出「地址 + 一次性票据」；每设备独立票据可单独吊销；令牌只进
Keychain/Keystore。

- **【实测】** `ExtractAuthToken` 接受 `?auth_token=`：`/event` 无 token → 401、
  `?auth_token=…` → 200、`Authorization: Bearer` → 200。这是浏览器侧唯一可行的
  鉴权通路（WebSocket 无法设 header）。

**D6 · hub 只运字节**
按 `(tenant, sessionId)` 多路复用，不解析 kind/payload；断开不影响本地。

- **【实测】** 引擎缺省 `hub.enabled=false`、`hub.transport=wss`（daemon 启动行）。
  「直连优先」已是缺省事实，不是待办。

### 6e.3 五仓对照（只记与 D1–D6 相关面）

| 仓 | 真源 | 它怎么做 | 裁决 |
|---|---|---|---|
| **opencode** | `packages/schema/src/v1/session.ts` | 细粒度 part 事件与消息分离 | **借鉴** → D2 两级模型 |
| **deepseek-harness** | `benchmarks/active-stream-reconnect/` | 测重连携带 10 万 delta 前缀时折叠替换：50ms 参考 ×2 CI ×1.25 = 125ms 上限；保留堆 30MiB | **借鉴**：D2 替换必须有预算，R-B86 复用该口径 |
| **grok-build** | `crates/codegen/xai-grok-pager/src/app/turn_completion.rs` | 中断是一等状态，turn 完成/中断独立收口 | **借鉴**：中断一等；收敛为单状态机 |
| **t3code** | `apps/mobile/src/lib/connection.ts`、`orchestration-v2/RunExecutionService.ts` | relay 托管缺省、`cancelled`/`interrupted` 双值、迁移脚本补 settlement | **拒绝**：云绑定 / 双 UI / 状态分裂 |
| **codex** | `codex-rs`、`codex-cli` | 单机 CLI + exec，无多端面 | 多端 N/A（无材料可借） |

### 6e.4 超越 t3code 的三条硬判据

1. **零重放补齐**：杀 App → 重连 → `cursor` 补齐，`isReplay` 去重后无重复气泡。
2. **直连优先**：拔掉 hub，局域网/Tailscale 全功能；t3code 拔 relay 整链哑。
3. **单状态机 + 取消留痕**：`cancelled` 不是第二个 `interrupted`；取消后手机可见
   半截回答 + `⊘ 已中断`（依赖 R-B82）。

### 6e.5 落地顺序与门

| 刀 | 做什么 | 门（可证伪） |
|---|---|---|
| **R-B85** | `/ws` 接出站队列：TCP/WS 一套推送缝；双连接旁听实验定基线 | WS 连接收到 `code888/event`；旁听连接若零帧则把「WS 无推送」记成事实 |
| **R-B86** | runtime delta observer → `code888/stream`（ephemeral，不落盘） | 在线逐字；强杀连接重连后只有真相、无增量；替换 ≤125ms、堆 ≤30MiB |
| **R-B87** | `/ui/chat` 真客户端：WS + 双轨合并 + 中断/审批 | 浏览器发消息逐字出；断网 30s 重连补齐；点中断立刻停 |
| **R-B82** | 取消保留部分输出（已批准） | 事件流有带 `cancelled` 标记的 `message_appended` |
| **A1 壳** | 原生壳推送/存储/保活 | 关掉 App 收到三类通知 |

**顺序理由**：D2 是契约级规则，先写进 CONTRACT 才好判对错；R-B85 是推送缝，R-B86 的
增量必须挂同一缝，否则会出现第二条出站路径（违反单源）。

## §6d 手机 App（原生壳 + 一份 UI）— 规划与分阶（2026-11-19 立项）

**目标**：手机上是**真 App**（可安装、有推送、能离场），而不是「手机浏览器打开一个网页」。
**超越 t3code**：它把手机协同做成云托管 relay + 独立移动端 UI；本仓反过来——
**直连优先、真相单源、UI 单源、状态机单源**。

### 架构不变量（五条，违反即回退设计）

1. **协议单源**：App 只说 `server schema` 里的那套 JSON-RPC（`initialize` →
   `code888/auth` → `code888/session/*` / `turn/*` / `approval/decide` /
   `event/subscribe` / `event/stream`）。**不新增第二套 API**，也不在壳里做业务逻辑。
2. **UI 单源**：界面就是引擎自带的 `/ui/chat`、`/ui/approve`（PWA），壳只**加载**它。
   与 t3code 的 `apps/web` + `apps/mobile` 双 UI 相反——一份界面，多端一致。
3. **真相单源**：状态只在 `codeServer888`；hub/壳**不持有** agent 真相。
4. **直连优先**：同网段/Tailscale 直连（`--addr` / `--uds` 隧道）为**缺省路径**；
   `hub.enabled=false` 是缺省（引擎启动日志已证），relay 只作公网备选。
5. **状态机单源**：轮次状态一个枚举一条判据；`cancelled` 不是第二个 `interrupted`。
   部分输出用 payload 布尔（R-B82 方案 A），**不用迁移脚本补历史**。

### 分层（谁负责什么）

```
┌─────────────── App（原生壳：Swift/Kotlin 或 RN 壳）───────────────┐
│ 只做四件事：① 加载 /ui/chat、/ui/approve  ② 推送（自持 VAPID/APNs）│
│ ③ 后台保活与断线重连（event/stream + cursor） ④ 令牌进 Keychain/Keystore │
└───────────────┬───────────────────────────────────────────────────┘
                │ HTTPS/WS（局域网直连优先；relay 备选）
┌───────────────┴──────── codeServer888（唯一真相）─────────────────┐
│ /rpc  /event  /ui/*  /readyz ；turn 状态机；events.jsonl          │
└───────────────────────────────────────────────────────────────────┘
```

### 分阶与验收（A 系列，与 §12 L 系列并行编号，不替代）

| 阶 | 内容 | DoD（可证伪） | 门/证据 |
|---|---|---|---|
| **A1 只读可达** | 壳加载 `/ui/chat`；配对令牌入安全存储；局域网直连 `--addr` | 手机发出 `turn/run` 并**流式**看到回复；App 杀掉重开仍在同一 `sessionId`；断网 30s 重连后**从 cursor 补齐**、无重复气泡 | 真机/模拟器录屏 + `server schema` 方法清单 + 一次 `event/stream cursor` 抓包 |
| **A2 可写与审批** | `/ui/approve` 接 `approval/decide`；`turn/cancel`；`pair` 一次性码 | 手机批准一次工具授权 → 引擎侧审计可查；未配对设备一律 `-32001`；手机 `turn/cancel` 与 TUI 同时看到中止 | `test-server` 既有审批竞态 + 新增「跨端 cancel 同见」命名用例 |
| **A3 离场通知** | 自持 Web Push（VAPID）+ 长轮询兜底；三类事件：完成 / 失败 / 待批准 | 关掉 App 仍收到三类通知，点开落到对应会话与行；无云账号也能用 | 推送到达率日志 + 三事件各一条真机截图 |
| **A4 超越项（t3code 短板）** | ①本地直连（它无）②hub 只运字节（它托管）③单状态机（它分裂）④**中断后半截回答可见**（依赖 R-B82） | 四条各一条证据：局域网无 relay 跑通 / hub 断开会话不受影响 / 状态枚举只有一处判据 / 取消后手机能看到部分文本 + `⊘ 已中断` | 四条独立门；④ 直接复用 R-B81/R-B82 的门 |

### 性能预算（先记录后断言，失败不放宽——对齐 dsh `benchmarks/AGENTS.md`）

| 指标 | 预算 | 口径 |
|---|---|---|
| 事件帧 | ≤ 64 KiB/帧（超帽按 `truncate` 语义分片，不丢事件） | `event/stream` 单帧 size |
| 重连补齐 | 零重放（`isReplay` 计数为 0）+ 补齐延迟 ≤ 2×RTT | §6a-2 同口径 |
| 冷启动到可交互 | ≤ 1.5s（壳 + 首屏 `/ui/chat`） | 真机录屏时间戳 |
| 后台心跳 | 15s（沿用 `heartbeat=15s`），退避 1→60s | 引擎日志 |
| 壳内存 | ≤ 120 MiB（仅壳，不含引擎） | 真机 profiler |
| 流式渲染 | 新增文本 ≤ 16ms 上屏（沿用 16ms 帧节拍） | 帧间隔采样 |

### 优雅约束（不满足就不算完成）

- **不写第二套 UI**：任何界面改动只改 `/ui/*`；
- **不写第二个协议**：新能力先在 `server schema` 加方法/事件，App 跟随；
- **不写第二份状态判据**：轮次状态只在引擎侧一处推导；
- **不做「壳内业务逻辑」**：壳里出现 if/else 业务分支即视为设计错误；
- **不加迁移脚本补历史**：新字段一律「缺键按默认」向后兼容（R-B82 已立此例）。

### 风险表

| 风险 | 影响 | 处置 |
|---|---|---|
| iOS 后台保活限制 | 断线期间收不到推送 | 用 APNs 静默推送唤醒 + 重连补 cursor；不承诺实时 |
| 自持 VAPID 的 iOS 支持面 | Web Push 在 iOS 需 16.4+，且仅 PWA 安装态 | 壳内改用 APNs（原生桥），PWA 路径保留兜底 |
| 局域网发现 | 手机找不到电脑 IP | 首版不做 mDNS（§13.1 已记「不建 mDNS」），用**配对码 + 二维码**带出地址 |
| 令牌泄漏 | 设备丢失即被接管 | 每设备独立票据 + 吊销（§6 已有语义）；令牌只进 Keychain/Keystore |
| 壳与 PWA 版本漂移 | 界面行为不一致 | 壳只加载引擎的 `/ui/*`（不打包前端），版本永远同源 |

## §6a 多设备首版验收增量

* 手机改标题，本地即时跟随。
* 远端断线期间本地写三条，远端重连一次补齐，`isReplay` 去重数为零重放。
* 门测矩阵：WSS 必绿，TCP 局域网绿，QUIC 只见证不卡门；§9b 四场景在 WSS 下全绿。

## §6b 工具调用四层管控（生杀权在引擎）

客户端只表达意图，四层裁决全部在 `codeServer888` 内闭环，冒烟与测试走同一条 `ToolExec` 链，不开旁路。

* 准入：全局 16/144，agent lane 8/48（server C3 `scMeta` 已按本主源对齐为 8/48，见 §9d 行），`Exec` 走进程执行通道（= 执行通道，映射已落地 runtime CONTRACT §3.8 f035c81）；会话多只涨队列深度，不涨线程数（门在池前，排队者不占运行位）。
* 裁决：permission 三档 `read-only / workspace / full-access` + `Exec` 主名白名单 + 网域 allowlist；冒烟与全量测试默认 `workspace` 档，高风险进审批。
* 执行：超时杀 + 进程组回收 + 64KiB 输出帽 + §5b 内存帽与 CPU 帽（裁决层：pre-spawn 拒 + 超时门合并；内核强制落地为 core 反哺项） + 沙箱经 `core.process.sandbox`（`BuildBwrapCommand` 纯组装 + `BwrapAvailable` 探测，不可用 fail-closed 拒绝；默认禁网、私有 `/tmp`、仅逻辑根可写）；引擎主进程 OOM 分数调低、子进程调高为 core 反哺候选。
* 观测：租户级 `TurnStats` + 池 `PoolPending` + 出站送达等式 + SHUT 阶段机；慢连接停读不踢，关停先刷再摘。
* E-T1 三门口径冻结注记（docs-only，行为零改）：门序恒为会话 FIFO（`TSessionGateTable`）→ 全局/通道门（`TSchedGate`，判定序同路径→全局→通道）→ turn 有界等位（`GTurnWait`，帽取 `TurnCaps.MaxQueued` 活值）→ 执行池（dispatch 短帧池 / turn 长池分离）；全局 `144 = turn 排队 128 + 16 余量`，turn 预留仅注记不改判定序、不做配额隔离；租户键二分——引擎侧 `RelayNormalizeTenant` 统计/审计键 vs 外部真桶键，生产 shed 全落本地聚合键，误读真桶即错，真桶 harness 缺席挂账；有界三副本 `O(n)` 冻结（`TRelayOutbox` 128 / `Unacked` 32 / `audit` 256 / `stats` 64，不抽 Ring）；`coord` 悬空（`CoordAdmit/Start/Finish` 无生产调用，`MaxQueued` 含终态不剪，接线另刀）、presence 全量截帽成本（帽 100/标题 72，大 home `[未验证]`，不建分页）、入站 TLS 缺口（仓内无证据 `[不确定]`，不建 TLS/mDNS，公网禁入站）、D 章注记以代码注释为准（P0-2 出站归属不变）。

## §7 可观测

* 路由可查：三分码按 `absent/forbidden/readonly` 区分，跟随门先于查找。
* 送达可算：每连接字节 `Enqueued = Flushed + PumpLost + SlowDrop + DetachLost`；`DropClosed` 为帧数口径，以 0 字节参与等式（帧数面由 `ConnDeliveryStats.DropClosed` 另查，diag 行 `dropclosed_frames` 列同查；帧与字节量纲不同，相加即错）。
* turn 可量：租户级 `TurnStats` + 池 `PoolPending` + feeder 存活数。
* 关停有序：SHUT 阶段机等位排空 → dispatch 池 → turn 池 → 摘除 → 续跑池 → 门表释放，丢弃数可查。
* 慢端裁决：先停读（C4），泵仍零送达且满才断（F10），`SlowDrop` 与 `DetachLost` 分桶记，以送达等式为准。

## §8 对标 grok-build

只对 grok-build 一对一，同数据、预热、多轮统计、固定优化、CPU 亲和、环境留痕。
口径三项：turn 吞吐、reactor 三事上限、TUI 帧成本。端到端 agent 延迟大头仍是 LLM 首 token 与工具执行，调度对比只量调度器自身成本。

L4 对标报告（2026-10-02，见 `docs/plans/verify/codeserver888-l4-bench-20261002.md`）：本机 44 核 bench-check 全绿（`BENCH_REPEAT=3` 取最优，基线=THR/5）；三口径实测：turn 吞吐（C8.1：`ceil(N/44)×单turn`，fake 300ms 下 N=256→1865ms，饱和约 137 turn/s）/ reactor 三事（F2：frames 恒等请求数、perWake=1、pumpPartial=0/watchPeak=0，三事跟得上不拆）/ TUI 帧成本（bench_tui 19 项 + t18b ms 硬门）。grok-build 侧无同机可跑二进制，本次为单边基线报告（同数据/预热/多轮/固定优化/CPU/环境六要素留痕），非双边胜负结论；`bench_turn_real` 为三口径外补充（H1+SSE 真实端点），FAST 快体绿不替代 `bench_turn` 波形结论。

L4 双边见证（首份 2026-10-08，见 `docs/plans/verify/codeserver888-l4-bilateral-20261008.md`）：同机 + 同六要素 + 双边 rev pin + `CARGO_TARGET_DIR` 外置构建（对照仓零改动）+ 全链路未比诚实行；只补数，不判胜负，不设新门，阈值零改。

三仓对照（借布局不抄 API）：借 codex 出站穿透 + 双循环读写分离，借 opencode 同仓 server+cli 与调用点配额，借 grok-build leader 独立进程 + 三级准入 + 具名 shed；拒 P2P 直连（NAT 复杂度）、多 hub（真相分裂与审计分散）、入站监听（扩大攻击面）。对照仓实现细节见 `reference-codebases.md`，本期不新增 hub 专项实证行。

## §9 验收

### §9a 门测矩阵

`check-modules + check-duplication + docs-check` 任一红即停；`tests/<module>` focused-gate 子集绿；`make test` 聚合绿。

### §9b e2e 四场景（状态 2026-10-02：S1/S2/S4 本地命名门测绿；S3 本地续传绿 + 远端三条写一次补齐零重放为真 hub 必过项另刀）

1. 双端同发 turn：一跑一排，排空自动跑，排队位可见（`test_agent: gate queue depth visible` + `queue signals pure`）。
2. 双端同点审批：一准一拒，后到有明确码（`test_agent: approval race first wins` + `approval decide dual-end`，后到 `-32602 approval-superseded`）。
3. 一端断线一端写：重连 cursor 续传，`isReplay` 去重，补齐延迟可查（`test_http: reconnect cursor resume zero-replay`；远端三条本地写一次补齐零重放需真 hub，另刀（= ①）；远端断线期间三条本地写一次补齐零重放为必过项。
4. 洪泛 shed：160 并发下具名 shed，短帧与 cancel 不饿死（C10 + `data.source=local-d37` 断言）；出站 relay 队列满时按租户 shed（`tenant-relay` 源键已定，需真 hub 租户桶验证，另刀（= ⑤），本地 turn 不受影响。

### §9c bench 三口径

`bench_turn / bench_reactor / bench_sched` 回归，阈值文件零改动，真 TTY 对跑逐字节一致；内存帽杀伤门测一条：超限子进程被杀回明确码，引擎继续服务。

### §9d 文档同步清单（节 → CONTRACT → 门测）

| 主源节 | 落到哪些 CONTRACT/ARCH | 门测名 |
|---|---|---|
| §0 术语 + §10 改名 | `architecture/overview.md` 入口图与 §2 交界表、`module-registry.md` server 行、`cli/server/tui` 三份 ARCH、`docs/cli/README` 命令表、ROADMAP §1.3 M14 | 旧名仅本文件 §0/§10（规则 12） + `docs-check` |
| §3a 入口变薄 | `docs/cli/CONTRACT.md` §4 命令表（短命令 RPC 语义已落地 2026-10-03，见 §12 L2，L2）、`docs/tui/CONTRACT.md`（快照订阅 D2 纯面已落地 2026-10-04 + D-UDS-L1 收尾冻结 §40.1 已落地 2026-10-04：裁决 A 保持摘要、订阅声明/事件流二分、错误映射与超时表）、`docs/server/CONTRACT.md` 会话池方法面（`code888/session/*` + 无 id `state/get` 列表形已落地 2026-10-02 + `event/subscribe` 现有 + §11 L1 服务端冻结已落地 2026-10-04，L1） | `test-server`（`test_rpc`/`test_superset`/`test_daemon d uds wired pollfollow`） + `test-tui`（`test_tui_session` + `uds snapshot error map` + `test_loop d uds 接线四例`） |
| §3b 发现拉起 | `docs/server/CONTRACT.md` 控制面（`control/ping` 现有 + HTTP `/readyz` 复用，不新增 RPC）、`docs/config/CONTRACT.md` 三源解析（待建，L5/L6） | `test-server`（`test_daemon`） + `test-config` |
| §5 + §5a hub 传输 | `docs/config/CONTRACT.md` 五键 schema（已落地 2026-10-02，见 §19，L5）、`docs/server/CONTRACT.md` relay 行（R3 现有）+ 出站 dial 面纯面/link 件已落地 2026-10-02/2026-10-03（见 §12 L5 + CONTRACT §9.4，真 hub 双端另刀，L5）、`docs/server/diag-coverage.md` | `test-server`（`test_transport`/`test_http`） + `test-config` |
| §5b 执行上限 | `docs/config/CONTRACT.md` 两键（已落地 f035c81，L6）、`docs/tools/CONTRACT.md` 执行面（64KiB 修订刀本轮收口 + `version/README` 工具输出行 + `tools/ARCHITECTURE` S4 同改 + 2026-10-04 内核强制块，L6）、`docs/cli/CONTRACT.md` doctor 行（生效值行已落地 b91218d/37a4db6 + 2026-10-04 内核态后缀，L6） | `test-tools` + `test-config` + 内存帽杀伤门测（2026-10-04 真杀伤 `TestExecMemCapKillsChildReal` + 裁决面 `TestExecMemCpuResolveDeny`（旧借名 `TestExecMemCapKillsChild` 诚实化改名），L6） |
| §6 + §6a 双端多设备 | `docs/server/CONTRACT.md` 去重三分码（本地 `isReplay` 去重 + `reconnect cursor resume zero-replay` 已落地，见 CONTRACT §9.4 + §12 L3；`tenant-relay` 租户桶另刀，L3）+ 跟随者排队语义（已落地 2026-10-02，见 CONTRACT §9.4 + §12 L3，L3）、`docs/session/CONTRACT.md` cursor 索引（待建，旧 R3-spec L1a 口径；本地续传 cursor 已落地见 §12 L3，L3） | `test-server`（`test_agent`：4 会话 × 2 turn 真并发，见 concurrency-draft §5；`test_daemon` 四场景 L3 命名用例本地三项已落地 2026-10-03，远端三条另刀，见 §12 L3） |
| §6b 四层管控 | `docs/tools/CONTRACT.md`（Exec 行补三档引用 + 冒烟默认 `workspace` 档，L6）、`docs/workspace/permission/CONTRACT.md`（三档真源现有）、`docs/runtime/CONTRACT.md` 调度节（`Exec`→执行通道映射已落地 f035c81，L6）+ `docs/server/CONTRACT.md` C3（scMeta 8/32→8/48 修订刀本轮收口 + `TestTurnSubmitShed` 重跑，L6） | `test-tools` + `test-permission` + `test-runtime`（`test_sched`） |
| §7 可观测 | `docs/server/diag-coverage.md`、`docs/server/CONTRACT.md` 关停序列 | `test-daemon`、`test-agent` |

代码与文档同一次任务内闭环：实现落哪个模块，对应 CONTRACT 与 focused-gate 同批绿。

证据格式：每层记录命令、通过数、失败数、跳过数，先落盘再进下一层。

## §10 改名对照

| 旧名 | 新名 | 说明 |
|---|---|---|
| daemon hub | `codeServer888` | 作废 |
| engine888 | `codeServer888` | 作废 |
| codeEngine888 | `codeServer888` | 作废 |
| codeAgent888 | `codeServer888` | 作废 |

## §11 风险表

| 风险 | 守法 |
|---|---|
| 单进程 crash 带走全会话 | append-only 日志 + 重载恢复，重启重建 |
| 双写排队被当卡死 | 排队位、预计等待、主动取消三信号 |
| 审批竞态静默吞 | 后到明确拒绝码，不静默 |
| steer 排序惊喜 | 回显合并后生效序 |
| 票据撤销窗口 | 每次路由查撤销表，审计可追 |
| 长 turn 占满池 | dispatch/turn 双池分离，短帧与 cancel 保活 |
| kill -9 下在飞与排队 | 重启只恢复 `events.jsonl` 真相，在飞一律按取消/重放处理，`isReplay` 去重兜底（`server.diag` 转储备查） |
| 子进程堆吃光整机 | §5b 内存帽：超限内核只杀子进程；并发乘法封顶；引擎 OOM 分数调低 |
| 单次输出撑爆内存 | 64KiB 截断加标记，会话落轨不二次膨胀 |
| 死循环空转烧 CPU | 超时杀 + 进程组回收 + CPU 帽 + doom-loop 问询 |

## §12 分阶段 DoD

* L0 命名冻结：本文件落盘，全仓旧名除 §0 声明与 §10 对照表外零残留（门测 `check-duplication` 旧名规则 + `docs-check`）。
* L1 只读面：TUI 经 UDS 跑通列表、快照、订阅（门测 `test-server` 内 `test_rpc`/`test_superset`/`test_daemon d uds wired pollfollow` + `test-tui` 内 `test_tui_session`（D-UDS-L1 收尾：+ `uds snapshot error map` + `test_loop d uds 接线四例`）；手动 `control/ping` + HTTP `/readyz` + `session list`）。
* L2 短命令 RPC（`session list` + `export` 已落地 2026-10-03：`cli` 经 UDS 连 daemon 发 `state/get` 列表形 + `control/status` 快照形 + `session/export` 导出形，通道件 `server.udsrpc` RPC 优先本地兜底，daemon 列表内存 + 磁盘合并 64 帽；`session state` 已落地 2026-10-03：`state/get` 单快照形 RPC 优先本地兜底，daemon 侧内存缺席按磁盘真相加载、磁盘缺席 `-32602 unknown session` 且永不创建会话，CLI 缺席映退出码 1；`permission rules` 已落地 2026-10-03：`code888/permission/rules` 无参只读查 daemon 生效档位（`{"rules":行协议}`，与本地形同源 `ExportPermRules`），CLI 无 override 旗时 RPC 优先（连上后硬错映退出 2）、override 旗在场走本地、缺席回退本地）；`analyze` 已切（L2-A，2026-10-05：bare + plain RPC 优先经 UDS 走 daemon turn，同连接先 `state/get` 暖加载再 `turn/run`，通道件 `server.udsrpc.UdsAnalyzeTurn` 长读限时 120s，socket 缺席/未知会话回退本地，连上后硬错映退出 2，`--local`/json 系/override 旗/显式 `--config` 在场走本地；举证分家隔离 D3c（daemon 家确切 4 条 + CLI 家确切仍 2 条零回写）；详见 `docs/remediation.md` M14-L2 章）。
* L3 双端闭环：§9b 四场景全绿（含 §6a 多设备两项，门测 `test-server` 内 `test_agent`（4 会话 × 2 turn 真并发，见 concurrency-draft §5）/`test_daemon` 四场景命名用例已落地，L3） + §9a 门测绿。本地三项已落地 2026-10-03（`test_daemon` 命名用例：S1-daemon 双端同发 4 turn 串行累积 messages=8 + S2-daemon 双端审批竞态 `-32602 approval-superseded` + cancel 跨端打断立即响应 null；S3 本地续传 `reconnect cursor resume zero-replay` + S4 洪泛 shed C10 + `data.source=local-d37` 断言既有；§6a-1 本地跟随 = S1/cancel 双端跨连接证据 + state/get 磁盘真相 reload 行；§6a-2 远端三条一次补齐零重放需真 hub 另刀）。旧 R3 spec 最小闭环 DONE（2026-10-01 L0–L3b）不等价本主源 L3–L5：旧闭环缺 UDS 只读面、短命令 RPC、`auto/wss` 双端闭环绿、`tcp` 局域网绿、五键 + `doctor` 行，差集按本主源补齐才算 L3–L5 DONE。S2 双端审批仲裁已闭环（2026-10-02）：`code888/approval/decide` 先到为准、后到 `-32602 approval-superseded`（`test_agent` pure/双端 RPC/schema 快照 25 冻结；daemon 段共享注册表跨连接生效）。§9b 四场景状态：S1 排队位可见（`gate queue depth` + `queue signals` 门测）/ S2 审批竞态（本波闭环）/ S3 断线续传（`reconnect cursor resume zero-replay`）/ S4 洪泛 shed（C10 + `data.source` 断言）。
* L4 bench 钉数：§9c 三口径绿（本地引擎成本，不卡 hub；落盘 `benchmarks/` 阈值行） + §8 对标报告落盘（`docs/plans/verify/`）。`bench_quic` 占位（M14-L5-③）：编译过不卡门，结果落盘，不设阈值（core 侧 FPC 内部错阻塞沿用，未豁免）；bench 规格（docs-only）：负载窗 8 streams×16384B + 3 次重跑取优 + 握手时延/续传零重放/退避抖动三指标；L4 三口径阈值零改动。
* 执行顺序（L 为稳定编号非执行序）：L0 → L6 → L1 → L2 → L3 → L4 → L5；L6（帽与映射）是 L3/L5 的前置依赖，一次一波，同波内独立文件可并行（见 remediation 章并发表）。
* L5 hub 可选传输：`hub.enabled` 默认关本地全功能全绿（断言 `control/ping` + HTTP `/readyz` + `session list`）；`auto/wss` 双端闭环绿；`tcp` 局域网绿；`quic` 只见证（编译过不卡门、见证日志落盘，本期不验收）；config 五键 + `doctor` 探活行落地；断线时序（退避→重连→cursor 续传→`isReplay` 去重→审计）按本节验收；执行顺序 L6 先于 L5（无帽不多租户验收；L 仅为稳定编号非执行序）。> P0-2 退役注记（2026-10-09）：本段“`auto/wss` 双端闭环绿 / `tcp` 局域网绿”指 P0-2 前 daemon 出站自持口径，现已退役为历史快照；现行出站主体归 `codelink888`，daemon 只接回环（见 `r3-hub-relay-plan.md` P0-2 节与 ROADMAP §4 codelink 行）；重入验收标准见本文件 §13.1（出站链路可断线指 codelink 持有链路）。L5 状态（2026-10-03，被:219覆盖）：传输档纯面已闭环（`RelayTransportEffective/Gate`：auto→wss 缺省、quic 无门面启动拒退出码 3、未知串拒；`test_http relay transport gate`；serverops 接线）；常驻 link 件 + 纯面门测 + 解析/装配/缺席行为已落；`auto/wss` 真 hub 双端闭环、`tcp` 第二主机局域网、`quic` 真门面见证、真重连 e2e 时序、`isReplay` 租户级计数、hub 审计 DB 六项需真对端/组网/外部存储，另刀排期（见 server CONTRACT §9.4 出站 link 行；重入验收标准见本文件 §13.1）。
* L5 本地最佳形态增量（2026-10-03）：`TRelayLinkConfig.Transport`（门过后原值带入，落定由 link 侧算；daemon 双入口随 `ACfg.hub.transport`，nil 即 auto）+ `relay.stats`（`(transport, tenant)` 64 键表，握手耗时/重连/isReplay/shed + 均时；link 记握手/重连、agent 去重分支记 `transport=local`）+ `relay.audit`（六形 256 环，hub DB 90d 归 codehub888 外部存储）；`test_http` 25→30（stats/audit 纯面 + refused redial 退避重拨 + wildcard 通配绑定 + hub route 双端帧级路由 + 越租 REFUSED；reconnect 门测加 isReplay 记数/dedup 审计断言）；quic 见证：真 daemon `hub.transport=quic` 启动拒退出码 3（`docs/plans/verify/codeserver888-l5-quic-witness-20261003.log`）。`test_http` 30→**32**（+ `relay link lan-ip dial`：桩 listen `CODE888_TEST_LAN_IP` 缺省回环绿 + `relay link reconnect timing`：up→down→backoff→reconnect→up 10.1s 绿）。仍另刀（与 ROADMAP 六项口径衔接）：跨物理主机组网（= ②）、hub DB 落盘（= ⑥，归 codehub888 外部存储 90d）、引擎 turn 载荷经 link 转发归入① `auto/wss` 真 hub 双端闭环（帧级路由已绿，载荷转发后继）。
* L6 工具调用管控：§5b 两键 + `doctor` 生效值行落地；§6b 四层全绿（`test-tools` + `test-permission` + `test-runtime` 内 `test_sched`）；内存帽杀伤门测绿（归 `tests/tools`）；`core.process` 缺口走 worktree 反哺（`MemoryLimitBytes` 纯数据字段，QUIC 门面缺口同列反哺、规格与 pin 模板见 bridge §4.2，未到前默认路径只有 WSS/TCP），code888 只传数据不手写平台调用。

本节 L0–L6 为 codeServer888 口径，区别于 `r3-hub-relay-plan.md` 旧口径 L0–L4（该文件冻结备查，现行排期以本节与 ROADMAP §4 为准）。

## §13 hub 规约（文档-only，零 `src/` 改动，不写跨主机代码）

> 本节是 codehub888 侧规约在本仓的唯一落盘位：引擎侧只留纯面/环/统计键，
> hub 权威桶算法与 DB schema 归外部 codehub888 拥有，本节只留指针与重入判据。
> P0-2 接替关系（2026-10-09）：出站链路持有主体归 `codelink888`，daemon 只接回环；下文“真 hub 出站链路可断线 / 出站拨通”指 codelink 持有链路，本仓重入判据与门测开关不变（见 `r3-hub-relay-plan.md` P0-2 七接缝与 ROADMAP §4 codelink 行）。
> 六项 DEFERRED 口径以 ROADMAP §8:1196 为准（归 L5，非 DROP），本节只补重入验收标准。
> 本地闭环声明：六项缺席默认全 Skip + 套件绿 + 零加时；gate 内证据（peer matrix S1–S4 + stitch 四元缝合）已绿；置 §13.1a 开关 env 即重入，无其他前置。
> 命名对照：`M14-L5-⑥`（对外）= R-series L5 ⑥ = H-series 本章⑥；旧 `R-T1⑥/L-T1⑥` 为历史编号，只引用不改旧章。

### §13.1 六项 DEFERRED 重入验收标准（逐项 DoD + 门测口径）

* ① `auto/wss` 真 hub 双端闭环：重入条件为公网可达的 codehub888 对端就位；
  DoD 为双端问答一轮 + 审批一轮 + 远端三条写一次补齐零重放（补齐=3、
  `isReplay` 去重数可查、bearer/tenant 头断言）；门测按 §9b 远端三条 + §9d 口径补齐。
  转发分界（U-T1，2026-10-08）：引擎侧响应帧经 `RelayResponseAdmitted`（租户维恒放行 +
  64KiB 唯一拒因）入 `TRelayOutbox` 有界队（满则 `-32002 tenant-relay` 具名 shed + 记数审计），
  不可重放执行帧永不经请求侧三门；入站帧经 `TRelayInboundFunc` 消费者缝（nil 即旧保活，
  daemon/测试注入，锁外调用，Stop 清槽）；应用层 `-32000` 经 `RelayLinkNoteAppCode`
  直驱 verdict（鉴权拒记 route + 不复位）；转发默认关（无 tap 调用=空队零行为）。
  toward-DoD 本地配对（无真 hub 可跑）：响应 tap 准入 + 应用层 code 缝 + cursor 头单源
  三断言在 gated ①用例内与在场三件同形（不做 wall-clock 单点断言）。
  握手根因（2026-10-08）：`ConnectWebSocket` 回环 dial 全红（`expected 101, got 400`）
  系 core `WsAppendChunk` inline + `Move(ASrc[1])` 常量折叠拷垃圾（FPC 3.3.1 实测），
  已去 inline 反哺 core main（d2679918），pin 已跟进；本仓 `test-server` 全绿
  （test_http 73/0/6，dial/loopback/wildcard/lan-ip/route/reap 全绿）为证。
* ② `tcp` 跨物理主机局域网：重入条件为第二物理主机就位（异 IP、可路由、
  防火墙放行）；DoD 为跨主机拨通 + 同 §9b 四场景在 TCP 下全绿；
  单机 NIC 绑定绿不等价跨主机（见 server CONTRACT §9.4 `lan-ip dial` 行）。
  现行单源见 `docs/remediation.md` X 章（M14-L5-②，2026-10-08）；术语分工：
  入站称 `daemon --addr/--port` 监听绑定，出站称 `hub.transport` 落定键（拨号恒 WSS）。
* ③ `quic` 真门面：重入条件为 core QUIC 门面到达 + 跟进三要素齐（规格见 bridge §4.2）；
  DoD 为 `hub.transport=quic` 启动不再退出码 3 + §9b 四场景在 QUIC 下见证转验收；
  未到前默认路径只有 WSS/TCP（见 §5 传输表）。
  QUIC 转验收参数（文档-only，零 `src/` 改动）：退避与 WSS 同值（1s 起 60s 封顶 + jitter + 上限 300s 钳制）+ `liveness=min(4×heartbeat,120s)` RTT-only（仅 RTT 重装）+ settle 定义为 serve 重放完成（socket-up 后重放对账完成才标就绪）+ ALPN `h3` / UDP 443 / TLS1.3 必校验 / 0-RTT 关 / bearer-tenant 头同 WSS（`Authorization` + `X-Code888-Tenant`）+ `isReplay` 零重放判据（远端三条写一次补齐=3、去重数可查）+ 首帧预算 QUIC 到达刀 5s 取严（codex MASQUE 握手 timeout 同形；现行 `kRelayFirstFrameBudgetMs=1000` 保持 WSS 路径零变）。
* ④ 真重连 e2e 时序：重入条件为真 hub 出站链路可断线（杀 hub/断网/iptables 任一可复现）；
  DoD 为 up→down→backoff（1s 起 60s 封顶 + jitter）→reconnect→up 全时序 + 重连记数/
  connect/disconnect/reconnect 审计 + cursor 续传零重放 + 本地 turn 不受影响。
* ⑤ `isReplay` 租户级计数：重入条件为真 hub 租户桶就位；DoD 为 2 租户 × 128 并发下
  A 超限时 B 成功率 100%（hub 桶 64+32/s）+ 租户级送达等式成立 + `relay.stats` 键断言。
* ⑥ hub 审计 DB 落盘：重入条件为 codehub888 外部存储就位；DoD 为六环→四类映射落盘 +
  90d 留存验证查询可跑 + 写失败/背压/批处理策略冻结；实现归 codehub888，本仓只验指针。

### §13.1a 六项重入 checklist（开关 × 桩形 × 规模 × Skip 口径，R-series 落盘）

| # | 开关 | 桩形/规模 | 缺席行为 | 门测名 |
|---|------|-----------|----------|--------|
| ① | `CODE888_TEST_HUB_URL`（+ `..._TICKET` / `..._TENANT`） | 真 hub 出站拨通 + 关闭（bearer/tenant 头透传） | Skip（hub 缺席） | `reentry hub dual-end (gated 1)` |
| ② | `CODE888_TEST_CROSS_HOST`（`tcp://host:port` 直拨端点 + `CODE888_TEST_CROSS_HOST_TOKEN` 对端 token） | 第二主机真 daemon 上双连接 S1/S2 + 真断开重连 S3（4 turn 串行收发 messages=8/审批竞态 `-32602 approval-superseded`/断开重连幂等零重放；run id 唯一防复用 home 撞历史快照）+ S4 由 160 并发洪泛 harness（`e2e/cross_host_flood.py`，与 C10 `TIER_C=160` 同源）同端点覆盖（具名 shed `local-d37`）；缺席 Skip | Skip（跨机缺席） | `reentry cross-host tcp (gated 2)` |
| ③ | `CODE888_TEST_QUIC_FACADE` | 门面就位后落定放行（纯判定；pin 三列：rev 全哈希 + date + core 落定门测名，待 core 落定，本轮不动 pin 值，现行 pin rev=d50572fc532e69cdb4b345598c7160947d4eff14 date=2026-10-13；模板见 bridge §4.2） | Skip（门面未到） | `reentry quic facade (gated 3)` |
| ④ | `CODE888_TEST_CHAOS`（出站 URL） | 三段在场：① 常驻约 2s（记数/审计/统计键/单调）→ ② 受控重启 up-down-up（拨通过重拨通，全拒看重连意图）→ ③ 本地缝合抽查（真 disconnect + cursor 续传 + down 窗本地 turn，键级事后断言） | Skip（真链路缺席） | `reentry chaos reconnect (gated 4)` |
| ⑤ | `CODE888_TEST_TENANT_SCALE`（每线程轮数，缺省 32，上限 500） | 4 线程双租户 contention 锤 stats/audit（偶 scale-a / 奇 scale-b + `local` 去重键 + 审计 route/dedup/shed 2:1:1 混合 + 双租户真 Handle 去重隔离；toward-DoD 映射：线程×轮数为计数层并发证据，2 租户×128 真桶并发随 hub 租户桶就位重入，见 §13.1⑤） | Skip（租户桶缺席） | `reentry tenant scale (gated 5)` |
| ⑥ | `CODE888_TEST_AUDIT_DB` | 六环→四类映射断言（DB 实现归 codehub888；90d/写策略见§13.1⑥与§13.3，后继归hub冻结；readiness 五项见§13.3 hub-readiness checklist） | Skip（外部存储缺席） | `reentry audit db mapping (gated 6)` |

开关经 Makefile test-server 段透传；默认全缺席 = 全 Skip + 套件绿 + 零加时。

env 双命名对照（M14-L5 注记）：`CODE888_HUB__*`（双下划线）为产品键（URL/TICKET/TENANT 进 link 回退链，缺席即只入站）；`CODE888_TEST_*` 为门测开关（本表六项 + `CODE888_TEST_SLOW/LAN_IP` 形态开关，缺席即 Skip）。两者用途正交，不混用。

本地缝合对应（M14-L5-④，2026-10-07）：DoD 四元（时序 + 记数 + 续传 + 隔离）在常驻门测 `relay link stitch timing-cursor-local (L5-4)` 单用例内缝合——up 拨通→写三条→杀桩 down→down 窗本地 turn 照跑→显式重绑同端口 up→cursor 续传 `deduped` + `IsReplay` 推进→首→次 attempts 间隔下界 900ms；gated-4 在场断言与本用例同形（真断线手段由环境提供）。R-T4 六断言清单：在场即 up（dials/connect 推进 + 统计键一致）→down（attempts/reconnect 推进 + disconnect 按传输事实）→up（dials/connect 再推进）+ `RelayLinkStatKey` 重启前后一致 + outbox 回零可观测 + stitch 键事后配对。2026-10-08 绿证：core 主线 `6deec8ca13`（SortFlat 去 `inline` 已合流，`NEXTPAS_CORE.pin` 已跟进）默认共享检出 `make test-server` 6 套件全绿（`test_http` 83 注册 = 77 通过 + 6 门控 Skip，含 N-T4、quic matrix、N-T4b、U-T1/U-T3），8 个历史 websocket 桩失败归因 core 侧握手 400 已清零。

### §13.2 租户桶计数设计（引擎侧只留纯面与统计键）

* hub 权威桶：按租户分桶容量 64 + refill 32/s，超限 `-32002` + `retryable:true`
 （里程碑口径见 ROADMAP §4；桶算法 tick 源/时钟源/跨连接共享语义归 hub 侧冻结）。
* 引擎出站同形不同源：本地 D37 与出站租户桶同码 `-32002`，`data.source` 注来源
 （`local-d37` / `tenant-relay`；现发射值仅 `local-d37`，后者随真 hub 落发射点；
  见 server CONTRACT §9.4 shed 行）。
* 引擎观测键：`relay.stats` 为 `(transport 落定值, tenant)` 64 键封顶表
 （握手耗时/重连/isReplay/shed 五计数 + 均时；64 键溢出记数、驱逐策略与均时窗口
  随真桶冻结：现行满键忽略新键记 `DroppedKeys`、无驱逐、无窗口均值（进程累计，`RelayStatsReset` 为测试与运维复位点）；audit 满环丢最旧记 `DroppedOldest`；新旧胜不对称为设计（stats 保已有租户连续性，audit 保近期可审））；`TenantAllows` 仅纯面（见 server CONTRACT §9.4 出站 link 行）。
* 交接三件套（M14-L5-⑤ F-series 冻结，2026-10-08）：环 256 + `DroppedOldest`、键 64 + `DroppedKeys`、六环→四类映射单源句为 hub DB 前置交接件；DB 本体归 codehub888 外部存储。

### §13.3 审计 DB 接口（引擎环为前置，DB 归外部）

* 引擎前置环：`relay.audit` 为 connect/disconnect/reconnect/route/dedup/shed 六形
  256 条环形，溢出丢最旧记数（见 server CONTRACT §9.4 出站 link 行）。
* hub DB：四类（签发/撤销/接入/路由，含租户/设备/会话/结果）+ 90d 留存；
  六环→四类映射（connect/disconnect→access，reconnect/route/dedup/shed→route；issue/revoke 为 hub 侧签发面无环来源）、表/字段/索引、写接口
  （同步/异步/批量/失败策略与引擎环交接点）、读/运维接口（按租户/时间查询 +
  90d 删除验证查询）归 codehub888 冻结，本仓只留本指针。
* 可观测指针：`diag-coverage.md` relay 可审行只指 server CONTRACT + `test_http`，
  DB 行待 hub 侧落盘后补指针，不在本仓重定义语义。
* DB交接点清单（归 codehub888 冻结，本仓只留指针）：表/字段/索引、写接口（同步/异步/批量/失败策略与引擎环交接点）、读/运维接口（按租户/时间查询 + 90d 删除验证查询）；本仓交接点为环256 + `DroppedOldest`、键64 + `DroppedKeys`、映射单源句；hub 借鉴注记（opencode commit原子 + 序列失配拒、codex 只读审计行、grok 有界满错 + 坏行隔离，供 hub 参考；server 对照表不增 db 行，core sqlite/kv 现货仅 hub 侧可选底座，不在本仓消费）。
* hub-readiness checklist（N-T5，归 codehub888 冻结，本仓只列冻结物名，不定义 schema/接口原文）：① owner 仓与 schema 冻结位（DB 归属仓 + 表/字段/索引冻结提交位）② 验证查询原文（按租户/时间查询 + 90d 删除验证查询的可跑语句）③ 时钟规则（hub 以 ingest_ms 为准；引擎 `Seq` 进程重启归零、`Ms` 为 tick 单调非 wall，只作参考，不作跨重启序）④ 批量原子（all-or-nothing + seq-gap 转人工 + torn 批拒收，沿 opencode 原子提交与 grok torn-tail 思想）⑤ 读接口只读约束（沿 codex 只读审计行思想：读不建不迁不修）。重入条件为五项齐备；实现仍归 codehub888。

### §13.4 turn 载荷分界（hub 只转，引擎才跑）

* hub 只转不透明 JSON-RPC 帧：按 `(tenant,sessionId)` 路由，查票据/撤销/限流/审计；
  不解析 `turn/run` 参数/结果、不跑 `TRuntime`、不合并请求、不存 `events.jsonl` 真相。
* 引擎拥有执行：门串行、`isReplay` 去重、三分码、审批仲裁、cancel/steer、
  输出 64KiB 截断、流式 chunk 经 link 透传（帧级路由已绿，载荷转发后继归入①；
  见 §12 L5 尾句与 server CONTRACT §9.4 出站 link 行尾句）。
* 可观测边界：审计记头（租户/设备/会话/结果）不记载荷体；`-32002` 按 `source`
  分流后调用方按源分流重试（本地排队 vs 出站按租户 shed）。
* 审计发射冻结（⑥设计如此，零新增）：`rakRoute/rakShed` 有形无产品发射，发射随①载荷转发后继；`RelayLinkRecordLocalShed` 为纯面调用约定（落定值键、未知串 no-op），本章不接线；daemon shed 帧体（`RelayShedData`）与记数分工冻结，接线条件列后继。

## §14 回环冻结契约（codelink888 本地回环，P01）

> hub 侧只走 localhost 回环与本节对话；本节冻结 wire，方法表不另抄第二份。

* 冻结范围：UDS 主用（`codeServer888.sock` 0600，见 §3b）+ TCP 回环回退
 （`127.0.0.1:0` 系统分配）+ HTTP 同端口 `/rpc` | `/ws` | `/event`
 （+ `/healthz` `/readyz` 免鉴权边界，见 §5）。stdio（S1）显式 OUT-OF-SCOPE：
  本地直跑保留，不进冻结断言。
* 鉴权门不变：设 token 的连接除 `code888/auth` 与 `code888/hello` 外一律
  `-32001`（`unauthorized: call code888/auth first`）；`/rpc` 传输门对 hello
  免 bearer（`HttpRpcIsHello` 单源），`/ws` 升级门保持既有 bearer（最小变更）。
* hello 语义：`code888/hello` 参数 `{protocolVersion:int!, client?:string}`，
  结果 `{protocolVersion, serverVersion, methods}`（methods = 方法表长度，
  现行 27，含 hello 自身）。缺失/非 int 的 `protocolVersion` 判 `-32602`
 （既有参数形）；版本失配永不判错——服务端恒报自身
  `kServerProtocolVersion=1`（单源 `code888.server.schema`，产品
  `CODE888_VERSION` 独立演进），协商是 CLIENT 的事。
* 方法表指针：以 `BuildServerSchema`（`code888.server.schema`）为准，
  本节不复制表；版本常量同源。冻结证据：`tests/server/test_loopback_freeze.lpr`
 （hello/auth/status/session-create/turn-run/cancel/state-get/approval-decide/ping
  在 UDS + TCP 回环 + HTTP `/rpc` 上的形状断言，时间戳/id 只做形状容忍），
  跑 `make test-server` 即验。
