# codeServer888 重构主源（本机唯一编码 agent 引擎）

> 状态：原 L 系列按 §12 记录；2026-11-19 手机协同方案已纠偏，当前执行顺序见 §6e，尚未完成 App 产品验收。
> 日期：2026-10-02 建立；2026-11-19 修订手机协同规划。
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
* QUIC 首版、hub 存 agent 真相不做。原「原生 APP 不做」仅是 2026-10-02 L 系列边界，已由用户 2026-11-19 的手机 App 目标覆盖，范围与阶段见 §6d/§6e。hub 主动向开发机拨号（入站方向）仍不做；开发机向 hub 出站常驻按 §5（P0-2 前为 daemon 出站自持，现已退役：出站主体归 `codelink888`，`server.relay.dial` 留仓参照，见 `r3-hub-relay-plan.md` P0-2 节）。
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
* 设备：每设备独立票据，丢设备只吊销一块；hub 出站断开时序：退避重连 → cursor 续传 → 回放/去重计数进租户统计 → 本地不受影响（既有 L5 窄门见 `test-server`）。远端 presence 变 stale；后继完整恢复按 §6e 验收，允许回放，要求零重复应用。

## §6d 手机 App 的产品边界（2026-11-19 修订）

目标是可安装、能跨设备接续任务的 App：电脑发起任务，手机能查看正在生成的内容、处理审批或中断；杀掉 App 后重开能恢复同一任务。浏览器使用相同协议与客户端核心，界面允许按平台适配。

- **引擎所有权**：同一规范会话身份在 daemon 内只有一个执行 owner。连接持有身份、授权、订阅和待回包请求，不拥有任务生命周期；共享 owner 不是把带连接凭据的整个 `TAgentServer` 变成全局单例。
- **接口与行为单源**：HTTP、WS、TCP、UDS 复用会话服务与鉴权裁决。当前 `/rpc` 的每请求实例缺陷不成为永久只读政策。`turn/run` 旧版最终结果形状保留；异步调度不等于静默改成另一种响应。
- **客户端核心共享**：同步、状态归约、命令关联、恢复和缓存规则共用。App 资源随包提供；导航、键盘、生命周期、通知、安全存储和分享入口由平台适配。RN、原生与打包 WebView 的选择在 MC4 用真实交互原型比较后登记，不提前冻结为在线网页薄壳。
- **前台与后台分工**：前台优先 WS 批量推送；恢复走有边界的同步；受限网络降级为同语义命令加长轮询。后台允许断线，通知只作提示，返回前台必须同步。关闭 App 后不能依赖页面轮询、15s 心跳或静默推送保证保活。
- **连接与隐私**：可信局域网/tailnet 可直连，中继可选；非回环凭据通路须 TLS 或经过鉴权的加密隧道，不因直连绕过证书/主机身份校验；本地 HTTP fake 只作隔离测试。现有公网入站 TLS、hub 联调外部边界不变。长期 bearer 不进入 URL；二维码只包含短期、单次配对材料与经过验证的目标地址。浏览器会话/Origin 与原生安全存储分别验收，不把一种凭据入口当成跨平台唯一方案。
- **不虚报优势**：单源指所有权与转换规则，不要求所有中止原因只有一个枚举值。是否需要历史迁移取决于格式变化，不能以「零迁移」作为质量指标。目标是否优于对照仓只按相同任务与设备证据判断。

后台约束采用平台原文核验：[Apple background updates](https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app) 明确后台通知可能延迟或不送达；[Android Doze](https://developer.android.com/training/monitoring-device-state/doze-standby) 会暂停网络。鉴权参考 [RFC 9700 §4.3.2](https://www.rfc-editor.org/rfc/rfc9700.html#section-4.3.2) 的访问令牌查询参数禁用要求。本仓自持令牌方案需单独威胁建模，引用 OAuth 规范不表示本仓已实现 OAuth。

## §6e 手机协同执行计划（R-B85-P0；2026-11-19）

> **Goal**：按模块完成「电脑运行、手机接入与控制、断线恢复」闭环，以真实 App 场景验收。
> **Architecture**：daemon 共享会话 owner，持久事件与带版本活动视图分工；前台推送、同步恢复、平台通知复用同一语义核心。
> **Tech Stack**：产品底层仅 `nextpas.core` + Pascal；测试沿用 `nextpas.core.test` / `nextpas.core.bench`，跨进程 e2e 使用 Python 标准库；移动 UI 栈在 MC4 比较后选择。
> **执行方式**：单写者按下列依赖串行推进；只读证据、独立检查可并行。北极星状态只改 ROADMAP §0；本节维护任务与验收，不另建日期计划。执行时逐项勾选并记录提交与红/绿证据。

### 6e.1 先撤销错误依据，再区分证据等级

【历史实测】指 R-B83/R-B84 的当轮记录，不是本轮重跑；【源码读】指当前检出符号与分支；【目标/未验证】必须在实现与设备门通过后才能改为已实现。

| 旧结论（保留撤回痕迹） | 当前裁决 |
|---|---|
| t3code 无直连、两套 UI 必然漂移；codex 无多端材料 | 撤回。五仓当前检出与符号见 §6e.2；有机制不等于已证明体验好或坏 |
| `/rpc` 每请求新建实例，所以 HTTP 必须永久只读 | 撤回推论，保留缺陷事实。修复 engine/connection 所有权，而不是限制传输能力 |
| delta 可任意丢；重连只等最终消息；live 不能有序号 | 撤回。必须检测缺口、补活动快照；live 版本与持久水位分域 |
| 拉取后缀就不用推送、缓存或性能门 | 撤回。拉取是恢复与降级工具，不免除并发、容量与耗电验证 |
| 125ms/30MiB、1.5s、120MiB、16ms、2×RTT 可直接作为本仓产品门限 | 撤回未校准数字。其他仓局部基准只借方法，MC3 冻结本仓工作负载与预算后才作门 |
| 长期 token 放 query 是浏览器唯一通路；后台定时心跳能保活 | 撤回。按 §6d 的凭据与生命周期边界设计 |

【历史实测】R-B83 已挂载 PWA 路由；R-B84 已把 `AppendEvent` 镜像进 hub，并把 hub 传到 HTTP/WS；短 fake turn 可回放对话事件。这不等于跨连接同一运行时、生成期间可中断或完整恢复已经通过。

【源码读】当前需失败优先验证的边界：

- `server.http` 的 WS 循环读帧后同步 `HandleRpcJson`，未装配 turn pump；`StartTurnMachine` 无 pump/pool 即回落 `RunTurnText`。慢流时同连接控制是否被阻塞必须实验。
- HTTP/WS router 目前只接 home/gates/token/hub，未像 daemon 的 LSP 接线那样带入共享审批、断点、配置、provider 名与异步执行面；MC1 必须验证真实配置被消费，不能只接通共享 entry 后仍静默落到默认 fake。
- `server.eventhub.Since` 先把结果置为环尾，再按 `max` 限制条数；需确认分页后 cursor 是否越过未交付事件。
- hub 只有 256 条/会话，超 65536 字节的 payload 置空；reset 快照是 `BuildStateSnapshotJson` 的计数、状态与队列信息，不含完整消息历史。现有短轮门不能证明溢出或大消息可恢复。
- 历史「旁听 2.5s 无帧」未证明对端订阅已生效，也未排除过滤与观察窗口问题；MC3 用有订阅 ACK、发布屏障和独立收件箱的门重做，不把零日志当健康或缺陷定论。

### 6e.2 五仓证据与取舍（均为源码/仓内文档核读）

| 仓与检出 | 核对符号/路径 | 采纳与边界 |
|---|---|---|
| codex `b12ac84be9b5` | `codex-rs/app-server/src/message_processor.rs` 的 `Arc<ThreadManager>`；`thread_state.rs` 的 `try_ensure_connection_subscribed`；`outgoing_message.rs` | 共享执行 owner 与按连接订阅分发；不复制异语言 API，不声称其所有操作均脱离连接 |
| opencode `07965844a5f5` | `packages/core/src/bus.ts` 的 `log({aggregateID,after,follow})` / `EventLog.Synced` | 先建立跟随、捕获回放水位，再转实时；本仓沿用 WAL，不为模仿另建事件数据库 |
| grok-build `2bdd1d6a6369` | `crates/common/xai-tool-protocol/src/bot_relay.rs` 的 `BotEventEnvelope.seq` / `hub:resync_required` | 采纳显式重新同步；连接内序号不作跨连接持久游标，不混淆 live 版本与提交版本 |
| deepseek-harness `fcc0ad462172` | `benchmarks/active-stream-reconnect/README.md` | 借鉴十万 delta 替换、GC 后堆、下一帧接纳与负控；纯 Node 基准不覆盖网络、浏览器与手机渲染 |
| t3code `65accaf23cc5` | `packages/client-runtime/src/connection/{driver,model,resolver,routes}.ts`；`packages/client-runtime/README.md` | 采纳有时间窗的直连/relay 路由与 Web/mobile 共享核心；不照搬其 500ms 探测预算，不以共享层存在宣称设备体验达标 |

这些路径都是设计参照，不成为编译/测试运行依赖。检出改变后先重核符号再沿用结论。

### 6e.3 冻结所有权与恢复不变量，接口由对应模块实现切片落地

1. **会话 owner**：规范会话身份包含 workspace 定位；同一身份在进程内只装配一个 runtime/session/hooks 集合。不要把连接凭据、`FSink` 或订阅表放进共享 owner；查找/认领锁内不做磁盘 IO 或调用外部观察者。
2. **命令与执行分离**：连接读循环不得被长 turn 占住；旧请求 ID 只关联本连接响应，跨重连幂等须独立操作标识并协商支持。旧 `turn/run` 返回形状不变；接受操作、终态完成与工具外部副作用分别定义，不能宣称网络层 exactly-once。
3. **事实与视图**：WAL 保存消息、工具结果、审批与终态。活动视图保存有界、带轮次/attempt/消息块身份的当前生成内容；客户端不是权威。观察者失败不得回滚已提交事实，也不得拖死生产者。
4. **同步边界**：恢复 token 含代际与已提交位置，cursor 只前进到已交付或由一致快照覆盖的位置。hook 环是加速/通知层，不能当持久提交日志；分页、环淘汰、重启同值游标均有显式恢复路径。旧整数 cursor 路径兼容，新语义经能力协商增加。
5. **生成中恢复**：先取得带持久水位和 live 版本的快照，再接续该边界后的更新；建立快照期间发生的事件也不能漏。追加 delta 缺失/版本不符就补活动快照，不静默拼接；完成/取消事实替换对应在飞块，终态后迟到 delta 丢弃且可观测。
6. **身份与审批**：重新连接重新授权；跨端审批按同一请求 ID first-wins，迟到决定不得作用于新请求；撤销某设备不影响其他设备，敏感缓存和草稿保留规则由客户端模块明确。

持久水位、live 版本、字段兼容和错误语义的公开约束只维护在 [server CONTRACT](../server/CONTRACT.md) §9.44，本节给执行顺序。

### 6e.4 分阶段按模块交付，不把地基改造摊成多模块半成品

| 阶段 | 主攻模块与文件边界 | 依赖与完成判据 |
|---|---|---|
| **MC0 规划纠偏** | 现有主规划、server CONTRACT、reference、AGENTS、ROADMAP 与进度 | 本轮：纠错可追溯；独立文档门绿；未改产品代码；提交后下一刀唯一 |
| **MC1.0 执行段作用域前置** | runtime：`runtime.turn/cluster` 与 facade；`tests/runtime/test_steer.lpr` | MC1.1 首条作用域红门后发现的必要前置，先独立收口。宿主可返回引用计数 scope，在同步、首段与续跑段正确释放；保留旧 enter-only API，不在本刀消费 server 新 owner |
| **MC1 会话与异步控制** | server：`server.agent/daemon/http`；新增 `server.sessions` 只承接 owner/lease，连接状态留 agent；`tests/server` 与 `e2e` | MC1.0 前置收口后串行。跨 HTTP 请求、WS/TCP/UDS 接入同一会话；慢流期间控制可处理；断发起连接后原任务继续；鉴权与正常关停不退化 |
| **MC2 同步恢复** | server：`server.eventhub/eventstream/agent/schema` 与 server 测试 | MC1 后串行。多页逐条补齐、溢出/重启显式 reset、完整历史与大 payload 可补取；终态回放无重复；快照/订阅竞态门通过 |
| **MC2b 取消部分输出（R-B82）** | protocol → runtime → TUI，三个模块切片逐一提交；复用既有协议/session 存取面 | MC2 后按模块串行。取消文本与消息标记持久化，下一轮/重启后仍在；工具已提交结果保留；过滤模型输入与审计回放策略先立约再实现 |
| **MC3 活动视图、推送与预算** | runtime 观察者先单独提交，再 server 活动投影/订阅/出站适配；`benchmarks` | MC2b 后按模块串行。生成中重连可立即取当前内容；缺 delta 可恢复；完成/取消无迟到覆盖；慢端隔离；预算按 §6e.6 冻结并通过 |
| **MC4 共享客户端与真实 App** | 客户端核心先提交，再移动平台适配，再 Web；栈比较结果落本节 | MC3 后串行。App 随包资源、离线草稿、键盘/长消息交互与版本协商；电脑发起→手机查看/审批/中断→杀 App→重开恢复，Android/iOS 分别有设备证据 |
| **MC5 离场通知与公网路径** | 客户端通知适配，再外部 codelink/hub 联调；引擎仅已有协议接缝 | MC4 后串行。通知提示完成/失败/待批准，点击后重新鉴权同步；直连可独立工作。APNs/FCM 凭据、签名、iOS 设备与 hub staging 缺席时只标阻塞，不用本地 fake 冒充真机送达 |

旧 R-B85→R-B86→R-B87 的顺序与后来的纯拉取替代建议均撤回；对应需求已分配到 MC1–MC4，不代表已实现。原 A1–A4 不再作为第二套验收。R-B82 保留原编号并前移到 App 之前。

### 6e.5 下一刀只执行 MC1，先得到可证伪的控制面闭环

**文件职责**：`src/code888.server.sessions.pas`（MC1.2 新增）管理共享 owner、认领与 lease；`server.agent` 路由并持连接授权/订阅/回包；`server.daemon` 创建/销毁 owner registry 与执行池；`server.http` 装配同一 registry，MC1.3 再分离读循环与 turn 控制。现有 `server.gate/approval/conn` 复用，不再创建第二套队列/权限判据。新单元受 `docs/module-registry.md` 的 server 通配登记覆盖，uses allowlist 同步生成。产品代码不得直接使用 RTL；core 缺能力时停止消费并走独立 core worktree 反哺。

执行前读取 `docs/server/CONTRACT.md` §9.40/§9.43/§9.44 与 `docs/nextpas-core-bridge.md`，运行：

```sh
git status --porcelain
git worktree list
sh scripts/worktrees.sh
make check-core
```

- [x] **MC1.0 先补执行段作用域**：静态核验发现 `TTurnMachine.LeaveSegment` 是 no-op，且段内终态回调可释放原宿主数据。已增加可选 scope factory，宿主返回引用计数 guard；每个同步/异步首段/续跑段的执行票归还后，在同线程释放 guard，退出不再从可能已释放的 runner 或 turn data 读回调。正常、异常、即时完成与池线程复用四门及两组负控通过；runtime 前置独立收口，旧 `SetTurnSegment` 行为兼容。此 API 不依赖 server、不增加线程，不代表 server 已消费或 MC1 已完成。
- [x] **MC1.1 失败先行（HTTP／断线门已红→绿，同 WS 门仍红）**：`tests/server/test_http.lpr::TestHttpRpcSessionSurvivesRequest` 已从 stash 恢复并重编实跑；独立 H1 请求 create→turn→cancel→state 保持原 runtime，默认 router 与显式 canonical provider 均有断言，撤共享 registry 的负控准确回到 `unknown session`。stash 只作历史备份。MC1.3 新增 `TestHttpWsCancelDuringOpenStream`，复用 `AcceptServeProc`，首 delta 后屏障下准确红；新增 `tests/server/test_daemon.lpr::TestDaemonTurnSurvivesOriginDisconnect` 与 `TestDaemonCancelAfterOriginDisconnect`，修复已有 owner 附着被 gate 挡住后双腿通过。共享 `test_stream_fixture` 与 daemon 的 `SendAsync`、`ClientRecv`／有界收尾；按请求 ID 分流，不用 `ClientSend` 的首响应规则。跨进程 `e2e/mobile_session_control.py` 和 `check-mobile-control` 仍是计划，不声称命令已存在。（2026-11-22 收口注：本项「同 WS 门仍红」的 WS 条件已由 MC1.3 的 `TestHttpWsCancelDuringOpenStream` 转绿——HTTP 存活门、daemon 断线双门、WS 流中控制门三门现均绿；随 MC1 系列闭合勾选。）
  - 慢 provider 必须在首 delta 交付后以 `IEvent` 闩住后续 `NextDelta`，记录 `Cancel` 调用与终态；建流前阻塞不等于流中取消。复用 `TestRelayTapAsyncAnswer` 的 pump 装配。既有 `SetDelayMs` + 固定睡眠只能当回归旁证，不能代替进入流等待的屏障。
  - HTTP 请求 A 创建 `mc1-session`，独立请求 B 执行 turn，均带同一已授权设备身份；期望最终正常结果而非 `absent`。此门可用快 fake 只验证请求作用域，不能替代慢流门。
  - 同一 WS 上发起长 turn，等待 provider 明确进入流式等待，再发 `state/get` 与 `turn/cancel`；在释放完成屏障前必须收到按 ID 匹配的控制结果。
  - A 发起并到达屏障，B 授权后附着同一会话；关闭 A，provider 仍存活且未触发 cancel；B 继续查看并取消原 turn。断订阅与取消分开断言。
  - 同一规范身份并发创建只认领一个 owner/provider 调用；异 workspace 同名与未授权 B 不得串会话。失败路径仍能有界关闭进程与夹具。
  - 向 daemon 注入可记录调用的具名 provider、配置与审批/断点上下文；HTTP 与 WS 发出的请求须命中该实例并遵守策略，不得偷偷使用默认 fake。审批另设真实工具已暂停屏障，不能只调用仲裁函数判已可用。
  - 所有 fixture 的 `finally` 先解除测试闩，再关连接、发 shutdown、做有界等待；行为失败不能变成无界 join。`FreeDeferred` 已可能维持部分断线在飞执行，先记录实际基线，不预称每条场景都必红。
- [x] **MC1.2 共享 owner/lease 已验收（2026-11-20）**：`TAgentEntry` 只持 registry owner lease；creating 槽先认领、唯一 builder 锁外装配；连接凭据/订阅/回包仍私有。daemon canonical provider/配置、approvals、breakpoints 与执行资源一致注入各传输。完成 context/执行段/取消快照以强引用保活 operation，持久观察者不捕获连接；daemon 先拒新操作并排空，再释放 owner 与借用资源。没有共享整个 `TAgentServer`。
  - **最终本版验收**：server **424/0/6、RC=0**，agent 159/0、owner 20/0（含通知预填后的实际异步机器）；`FULL=1 make check` **RC=0**，`FULL=1 make test` **88 套件、3859/0/6、RC=0**。固定 core 100a94635417 与 server/test 源码摘要前后一致，core 工作树干净。原 F10 压力参数不变；全部负控/审查门/失败与修复轮记录在 progress，不借用 MC1.0 或旧版本绿色。此勾选仅收口 MC1.2，不代表 MC1.1 尚未新增的 WS/断线门或 MC1 整体完成。
  - 同 key 先认领 creating 槽再做唯一装配；不能让未发布的 loser 已经触发 bind hook 或落盘。create/load/fork 共用入口，`LoadedEvents` 区分自身已追加水位与外部推进，避免每轮重建 runtime。
  - 现有 gate/approval/hub 按裸 session ID 分域，因此异 root 的同名认领先明确拒绝；仅扩大 registry key 会造成串取消/审批。不能用磁盘首个或最新命中消解歧义。
  - 取消广播目前复制裸 Data 后解锁调用；注销不是回调排空屏障。owner 迁移时改为强引用快照/稳定代际绑定，终态清理以 finally 保证票与 lease 各归还一次。patrol 强制放 gate 后仍须检查实际旧操作已终止，不以 gate ticket 代替 runtime 独占。
  - **全量暴露的必要收尾：终态回包预算**。F10 以原 4 槽配置复现健康连接的终态 `TryEnqueue=False/full=True`（716906 字节），执行已经完成但通知占满队列；不通过加大队列、过滤通知或放宽时限糊绿。仍使用一个 core IChannel、原总容量 N 与 FIFO，只在 daemon 出站装配启用“一槽响应保留”：普通事件额度 N−1，显式 RPC reply 可使用全部剩余容量；入站 inbox 与旧构造器默认行为不变。不加线程、不做阻塞重试、不另建无界队列，也不承诺任意多个并发 reply 都不满；后者仍由 MC1.3 请求/回包关联与接纳预算继续收口。
  - **本补丁五仓复核（沿 §6e.2 固定提交）**：codex `outgoing_message.rs:128–138` 的有界 sender 与待响应上下文支持“不能把回复当可丢通知”；opencode `bus.ts:132–137` 明确 volatile live 与可靠 log 边界，不能将 live 丢弃策略套给 RPC reply；grok `xai-acp-lib/src/channel.rs:39–51` 的 oneshot 与发送失败显式化可借鉴，拒绝其无界 sender 作为本仓预算；deepseek `session-controller/src/control.ts:16–51` 的独立 control stream 生命周期可借鉴，不复制双队列/JS 存储；t3code `connection/driver.ts` 只负责 scoped 连接/路由，未找到同类固定槽预算，记 N/A 而不归因其使用本方案。N−1/1 是本仓在既有总容量和非阻塞池模型下的局部决定，不声称这些仓都采用相同实现。
- [x] **MC1.3 装配异步调度与单写出口**：HTTP/WS/TCP/UDS 接同一 owner；WS 读帧/控制分发与 turn 执行分离，终态响应按原请求 ID 回出站层。复用有界 `IConnSink` 的容量/记账语义；LSP 与 WS 各自编码消息，不靠剥另一传输的帧头。先证明 core WS 读写/控制帧的并发与取消约束，不以「没看见锁」就武断加线程。
  - **2026-11-20 当前切片**：首 delta 后独立完成屏障的同 WS 控制门已注册并准确红；普通 `session/load` 对已发布 owner 只取得 lease，真实 A 断 TCP 后自然完成／B 附着后显式取消两门通过。恢复无条件等 gate、断线时调用真实 RequestCancel 两组负控均准确红，定点恢复后 SHA256 一致；固定 core 100a94635417 的 agent 159/0、owner 20/0、daemon 87/0。此项不等于同 WS 控制已修。
  - **接入选择与依赖。** 同步 core stream 只允许一个 I/O owner。core 候选复用 readiness owner，补齐 accepted/prefix/WS 迁移入口，并通过真实 worker 门修正 H1 重入、迁移期间回包丢失、跨轮 watchdog 与非 poll 异常结算。发布候选 `452d7ff2d1` 以已发布 cookie auth `3d8254adf9` 为基线，原补丁逐字节一致，不纳入并行任务。本地 core 七套 **282/0/0**、应用旧接口兼容 **6/0/0**，证据见 progress。[PR #29](https://github.com/dtamade/nextPas/pull/29) 已于 2026-11-21 合入 `origin/main`（merge `3ebba70302`，parents `6615a5cb26`+`215cb3280d`，重放补丁逐字节一致）。托管 CI 自 11-03 起被账户计费/支出限额阻断，合入依据为合入前本地 16 套 **361/0/0**、HTTP 源码契约与 backfeed-contract RC=0、应用旧接口兼容 **6/0/0**（证据评论见 PR）。应用以专用检出 `/home/dtamade/projects/nextPas/.worktrees/code888-core-main` 消费该 rev；`scripts/core-required-symbols.txt` 登记 `nextpas.core.net.server`/`nextpas.core.http.server`，`make check-core` **193 能力 missing 0**。
  - **2026-11-21 同 WS 控制接线落地（门绿；预算项除外）**：dispatch 注入时 `/ws` 经 `UpgradeWebSocketHandoff` 交 core 帧会话（reactor 单 I/O owner）；`TWsAgentSink` 强引用 server 并持连接占位，Closed 时 `FreeDeferred`+`ReleaseInFlight` 归还。agent 出站三档单源 `EmitRpcText`：FSink（补 LSP 帧头、reply 保留槽/通知记账不变）→ FJsonRpcSinkFn（裸 JSON，经 `RpcSinkCtx` 取本连接帧会话 `SendTextFromWorker`）→ FWriteFn（补帧头直写），5 处写回点统一传裸 JSON。daemon 注入 `WsRpcDaemonDispatch` 复用 `AgentHandlerDaemon` 单源语义（控制同步回复、turn 池异步、终态按原请求 ID 回投）；shed 帧 **Sink 优先**旧语义逐字保留（S1 槽位切换后 shed 归原捕获 Sink），仅 WS 等位者（Sink=nil）经第三档回投；收尾撤注入防跨段残留。红门 `TestHttpWsCancelDuringOpenStream` 改真 daemon 装配（共享 `test_daemon_fixture`，controlled provider 首 delta 屏障）后 **1/0/0、68ms**；撤注入负控准确红在原失败点（state 读截止，1.30s），恢复后 SHA256 逐字节一致、复绿。回归四套 **358/0/6**（agent 159、owner 20、daemon 87、http 92+6 已知跳过）；`make test-server` 9 套 **427/0/6、RC=0、failure_lines=0**，core `3ebba70302` 前后干净。中途 shed 全改经 server 出站曾致 3 门红，定点恢复双语义后复绿；失败/修复/负控证据在 `build/logs/mc13/ws-wiring-*`、`ws-gate-*`。收尾隔离 `FULL=1 make check` RC=0（369.7s）、`FULL=1 make test` **88 套件 3862/0/6、RC=0**（929.7s），源码摘要/core 干净前后一致，failure_lines=0（`final-ws-*`）。
  - **预算边界（第二次 core 反哺已落地并验收，2026-11-22）**：core 现有 WS 输出字节上限与迁移暂存上限，不等于常规 worker completion 队列有界；SendFromWorker 返回也不是实际排空 ACK。WS 侧 reply 保留槽预算经**第二次 core 反哺**落地——[PR #34](https://github.com/dtamade/nextPas/pull/34) 合入 `origin/main`（merge `0569429ddd`）：帧会话 `TNetWsFrameSessionOptions.ReplyReserveBytes`（默认 0=行为逐字不变）+ 纯函数 `NetWsEnqueueDecision`——通知只能用 `limit−reserve`（越界丢弃并计 `NotificationDropCount`，不杀连接），reply/控制/关帧（保护帧）可用满全部额度（仍放不下则维持既有溢出 fail-close）；`SendTextReply`/`SendTextReplyFromWorker`/`SubmitSendTextReply`（worker→reactor 同 completion 通道，无新队列、不扩大容量）。应用接线：`TJsonRpcSinkFn` 携带 `AReply`（真穿透出站第三档）、`WsDaemonSinkFn` reply→保留槽、WS 升级启用 16KiB 保留槽（64KiB 总容量不变）、reactor 同步回包/错误帧走 `SendTextReply`。证据：core `test_net_server_ws_upgrade` **14/0/0**（+4 门：配额边界/确定性保留槽/24MiB 慢消费者洪泛/无保留槽 fail-close 负控；结构负控 reply-as-notification 精确红后恢复）+ net.server 全家族 **104/0/0** + http **102/0/0**；应用 `make test-server` 9 套 **440/0/6 RC=0**（agent 169）、`test_http` **95/0/6**、check-core 193/0（消费检出 `0569429ddd`）、check-modules edges=3333、GEN 4052、docs-check PASS。应用消费提交 **`b9643a4f`**；MC1.3 勾选完成。
- [x] **MC1.4 在 server 模块内完成重试与审批安全门**：仅用连接请求 ID 不能跨重连去重；新增操作标识须先补 schema/能力门，已接受 turn 的重试只回原操作，不再次执行。两端相反审批只有一个生效，旧审批 ID 对新请求无效。未实现这些门之前不得把 MC1 标完成。已知未修窄窗（MC1.3 接线期间定位，归本项收口）：pre-start cancel 被 `DoPrepare.NewTurnCancel` reset 覆盖（K4 已修）。
  - **2026-11-21 五仓对照与本地决策（MC1.4 设计单源；只读核读 file:line 详见 findings 子代理报告 ses_e01e1e804ffe836d8mJr56tE7C）**：
    - **② 跨重连幂等——事件日志推导路线（deepseek），不另建 receipt 表**。借鉴 t3code 命令级 durable receipt 的 accepted/rejected 双态重放语义（accepted→原结果不重执行、rejected→原错误、跨 scope 复用→冲突，`Orchestrator.ts:15494-15724`）与 deepseek 从事件日志推导已接受请求（`hasPromptRequest` 扫 `source.rpcId`，`commands.ts:389-413`）；**拒绝** codex `client_user_message_id` 仅关联无去重（`session/mod.rs:5028`）作为答案。**本地决策**：`turn/run` 增 optional 客户端铸 `operationId`，去重键=(sessionId, operationId)；operationId 落用户消息事件 source（D19 事件真源⇒跨重启天然持久，省第二套存储）；在飞经 operation registry 键控。重试命中已接受→回原操作终态（在飞附着原终态回包，复用 MC1.3 关联；已完成从事件重放），provider 恰一次。shed/模式上限类拒绝不录持久 receipt（借 t3code 豁免 `:15571-15577`）允许重试。缺 operationId→不去重（向后兼容）。保留期随会话事件日志，不另立策略。
    - **③ 审批/取消代际——operation generation 计数器绑定**。借鉴 grok epoch+身份 await 后复验、失配 fail-stop（`cancel.rs:516-532,626-638`）与 AbortAnnouncement 高水位防晚到取消污染后继（`turn_report_slot.rs:148-163`）；codex 取消必带 turn_id 失配显式报错（`turn_processor.rs:1610-1672`）；t3code 审批应答校验状态+能力+会话存活、stale 类型化错误（`Orchestrator.ts:10894-10933`）；opencode 结算前先绑 generation 再发布 started（`execution.ts:143-151`）；deepseek 审批审计对被 turn 边界包围（`user-approval/index.ts:242-250`，契合事件溯源）。**拒绝** codex stale 审批静默丢弃（`session/mod.rs:3367-3386`）——旗舰应给明确错误。**本地决策**：generation=每 session 单调计数，`TryBeginOperation` 时递增并绑 Operation；审批请求携 (sessionId,key,generation)，`decide` 校验 pending generation 匹配，stale→`-32602 approval-stale`（类型化非静默）；first-answer-wins 沿用 `ApprovalRace`/`approval-superseded`。取消 target 绑 generation，`BroadcastCancel`/`RequestCancel` 记录所取消 generation。epoch 用计数器（Pascal 无 Rc 指针身份，较 grok 简化）+ operation begin/end 事件为持久边界（deepseek 路线）。
    - **① pre-start 取消——代际绑定 + 起跑后复验，明文不 latch**。五仓一致不 latch 取消进下一 turn（deepseek 明文 `runtime-types.ts:205-212`、grok 客户端重发替代、t3code receipt 防重放 Stop 误伤）；借鉴 t3code queued-run 一等实体 + provider 启动前中断一等状态（`Orchestrator.ts:11688-11746,13351-13383`）、deepseek keepInbox 默认保留 pending（`commands.ts:538`）、grok 保留真实用户排队 prompt 仅移除 stale 行（`cancel.rs:647-698,289-304`）、opencode 取消仅作用 pending 行（`inbox.ts:378-396`）。**本地决策**：取消绑当前 operation generation，绝不 latch 后继；窄窗修复采 server 侧起跑后复验（`StartTurnMachine` 首段同步含 DoPrepare 已核实）——`ClearCancelled`(3935) 之后到达的取消按 generation 判定属本 operation，起跑后对**新 token** 重 apply `RequestCancel`（借 grok await 后复验 + opencode bind-before-publish）；`ConsumeQueuedCancel` 已覆盖准入前取消（不 RecordMessage），本窄窗是 prepare 期取消，DoPrepare 可能已 RecordMessage，修复保证取消生效（infer 段 cancelled 终态）而非正常完成，副作用诚实记录。是否需 runtime 最小触碰待红门定。
    - **执行序（红门先行，每子项红→绿→负控）**：K1 schema/能力门（operationId optional + caps 标志 + 快照 golden）→ K2 操作幂等（事件推导+registry，重试 provider 恰一次/跨重连同操作）→ K3 审批代际（旧 ID 对新 turn 无效/相反审批仅一生效）→ K4 pre-start 取消代际修复（确定性屏障复现窄窗）。K1 是 K2 前置（需求明示「新增操作标识须先补 schema/能力门」）。
    - **K2 实现形状（2026-11-21 机制核读后定形；K1 已落 `73ef91fa`；K2a+K2b 已绿闭环，caps 翻 true）**：
      - **K2a 时序修正（已实现，推翻原「StartTurnMachine 成功之后」）**：异步首段 DoPrepare 在 StartTurnMachine 内同步录 user 消息，故 accepted 必须在**两条执行路执行前**追加（ApplyExplicitIdentity 之后、StartTurnMachine/同步 RunTurnText 之前），否则 user 先于 accepted、推导窗错位。起机器失败改判**准入后终态**：录 done-error（接受即可能有副作用，重放错误比重跑安全）；原「起机器失败不录」作废。准入前拒绝（shed/忙/cancel-skip/参数错/身份应用失败）仍不录、可重试。
      - **共享态落 owner**（`server.sessions.pas`，MC1.2 既有 FOperationMu 守护）：admitted 态=单条目（FAdmittedId/FAdmittedToken/附件列表；TryBeginOperation 排他⇒每 owner 至多一条在飞接受）。`IServerSessionOwner` 增三法：`TryAttachOperation(opId, attachment): Boolean`（命中在飞条目→挂附件，True=已附着）；`AdmitOperation(opId, token)`（TryBeginOperation+cancel-skip+身份应用之后、accepted 追加之前登记——登记先于日志可见，是双检不变量的锚）；`ResolveAdmittedOperation(opId, ok, responseJson, code, message)`（锁内摘条目取附件、**锁外**逐附件触发，单附件异常不影响其余）。附件=`IServerOperationAttachment`（sessions 域接口，NotifyDone/NotifyError 两法；owner 域不引入 rpc 类型，传输无关）。agent 侧实现捕获 retry server 指针+请求 msg 副本+RetainInFlight（notify 后 ReleaseInFlight；未 notify 即析构亦 Release——在飞纪律保单连接实例活到终态投递）。**EndOperation 安全网**：租约归还时条目仍未 Resolve（意外路径）→附件补 -32603 终态，不永挂。**owner.FToken 已是单调代际**（TryBeginOperation 递增）——K3/K4 直接复用，不另设计数器。（**K3 核读修正 2026-11-22**：FToken 对*每个*排他操作递增——state/bind/cancel 皆推高——不能作审批代际判据；K3 改用 turn-only `FTurnGeneration` 高水位，仅 turn 真接受点 Note，见下「K3 实现形状」；K4 取消代际同锚复用。）
      - **持久记录=两条会话日志事件**（D19 单源，无第二套存储）：`operation_accepted{operationId,injected,ide_injected}` 于真接受后、执行前追加（见 K2a 时序修正）；`operation_done{operationId,ok,response|code+message}` 于终态追加（含错误体，重放精确；error data 恒空与 turn failed 同形）。事件种类属会话日志族（message_appended 同族），非 schema 冻结的 7 个推送核心种类，快照门不动。done 追加 best-effort guarded（日志失败不破响应路；成功终态推导≈重放，竞态无害）。
      - **竞态时序不变量（重试判定序）**：入口先 `TryAttachOperation`（对完成原子，对在飞窗最廉价）→命中即附着（回 `operation-attached` 推送通知，queue-changed 先例的 additive 种类，payload{operationId}；响应由附件 notify 后投，HasResponse=False）；未命中→扫日志：done→精确重放（+deduped:true）；仅 accepted→**再 TryAttach 双检**（登记先于 accepted 追加⇒accepted 可见则条目必曾登记，可能晚于首检；命中→附着，未命中→崩溃中断推导终态：accepted 后首 user 开窗/次 user 冻结/末 assistant 首 text part）；皆无→正常执行。**gate 后复检**（AcquireTicket 之后、TryBeginOperation 之前再跑同一判定）：关「入口扫 miss→排队期间原操作接受并完成→重试再执行」双跑窗；附着命中即 Exit，票由外层 finally 归还。**done 追加先于 Resolve**（条目缺席⇒done 已在日志或从未接受），杜绝双跑窗。拒绝路径（shed/忙/cancel-skip/参数错）在 Admit 之前退出，无条目可 Resolve、不录持久事件、可重试；起机器失败/执行失败/正常终态=done 追加→Resolve（附件同获终态）。
      - **扫描单源**：纯单元 `code888.server.opid`（payload 构造+行扫描+重放推导，K2a 已落）；内存事件经 `TSession.GetEvent/EventCount`（Load 全量恢复，跨重启天然覆盖），`DiskHasMoreEvents` 时补扫 events.jsonl（ReadFileLines 单源，读失败 fail-open 回内存）。重试频率低，O(n) 首版可接受（入口+gate 后双扫同价），性能预算另立则增量 offset（deepseek 形状）后继。
      - **响应形**：重放/附着=原 TurnResult 体 + additive `deduped:true`（parse+rebuild 经 ReplayTurnResult，非字符串手术；旧消费者忽略新键）；错误终态=原码原消息（RespondError 无 data）。缺 operationId 零行为变化（不附着、不登记、不扫描）。
      - **红门分批（已全绿闭环）**：K2a 同步面（test_agent，TRecordingProvider.CallCount 恰一次）：完成重放同 assistant+deduped+消息数不增+CallCount 不增；跨 server 实例同 home 重 load 重放（持久性）。**已绿 162/0/0**（红 160/2→绿→负控撤 dedup 精确红 160/2→SHA256 恢复复绿）。K2b 异步面（test_http，TControlledStreamProbe.Entered/Release 屏障+Calls）三门：①同连接在飞附着（池上限 2，附着释放 worker⇒另会话 turn 过门起跑 Calls 1→2 槽位见证+`operation-attached` 确定性见证）；②跨连接附着（同槽位见证）；③**排队重试 gate 后复检**（池上限 3，blocker 无 opId 占票阻塞屏障，orig/retry 同键入口必 miss 各推 queue-changed×2 见证→放屏障后票 FIFO 先取者执行、后取者复检命中 done 重放；池序无关⇒对称断言恰一方 deduped+provider 恰 2 调）。完成后新连接重放零 provider 调用；异 opId 正常执行。**K2b 负控双精确红**：撤入口 TryAttach→附着门红；撤 gate 后复检→仅排队复检门红（附着两门仍绿，证各守单源），SHA256 一致恢复复绿。**K2 全绿后 caps `operationIdempotency` 翻 true + 诚实门改断言 true**（test_agent 162/0/0、test_http 95/0/6、make test-server 9 套 433/0/6 RC=0、check-core 193/0）。既有 deadline 型门（HttpRoundTrip 读截止 3→10s、MC1.3 IO_BOUND 1500→5000/WS 1200→5000/屏障 3→10s/drain 10→20s）负载鲁棒硬化——仅放宽时间上界、断言与屏障逻辑不动，全套件负载 ~11 连跑两次 95/0/6（根因=共享机并发编译 CPU 饥饿，非顺序依赖/代码缺陷；顺序依赖 GShutdownPhase 已先排除）。
    - **K3 实现形状（2026-11-22 机制核读后定形；红门先行）**：
      - **turn 代际 ≠ 裸 FToken（关键修正）**：`TryBeginOperation` 对**每次成功的排他操作**递增 FToken——state/get 快路径（BuildStateSnapshotJson:4417）、session/bind/unbind、turn/cancel（FSink=nil 分支:2747）全都递增。若 decide 对裸 FToken 校验，turn 中一次 state 读即推高代际、本 turn 后续 decide 全被误判 stale。故 owner 增 `FTurnGeneration`（FOperationMu 守护）+ `NoteTurnGeneration(token)`/`TurnGeneration` 两法（IServerSessionOwner 接口同增）：**仅 turn 真接受点调 Note**（agent.pas K2 accepted 块同锚——ApplyExplicitIdentity 后、StartTurnMachine 前、cancel-skip 后；两执行路共享），录本 turn 操作租约 token；state/bind/cancel 等操作只动 FToken 不动 TurnGeneration。TurnGeneration=turn token 高水位（单调，turn 间不回退；未跑 turn 恒 0）。
      - **claim 代际分区**：`TApprovalClaim` 增 `Generation: Int64`；`ApprovalClaimPure/WinnerPure` 与 `TApprovalRegistry.Claim/Decided` 增代际参，匹配键=(sessionId,key,generation)——跨 turn 同 tool+input 审批落不同槽：旧 turn 迟到 decide 永不赢新 turn 槽、新 turn 不被旧 claim 自动裁决（首决恒定在各代际槽内成立）。4096 帽/已决不淘汰/ClearSession 语义不变（代际分区使条目随 turn 增长更快，长会话更早触帽——fail-closed shed 哲学不变，CONTRACT 注明）。
      - **decide 校验**：`code888/approval/decide` 增 optional `generation`（jnkInt；在场非整数→-32602 缺参同形）。在场且 ≠ owner.TurnGeneration → **-32602 + `ApprovalStaleData` 单源**（`{"code":"approval-stale","retryable":false}`，新码值与 superseded/shed 同形构造，无 approved 键——无首决可回显）；**stale 拒绝先于 Claim，不录痕迹**。在场且相等→按该代际 Claim。**缺席→server 盖当前 TurnGeneration**（向后兼容：旧客户端无代际表达，盖当前代际保新旧端混用仍同槽仲裁首决赢；S2 既有门 wire 逐字节不变——未跑 turn时 TurnGeneration=0）。nil owner（防御路径）→代际 0。
      - **客户端代际来源**：`BuildStateSnapshotJson` 加性 `generation`（Int64=owner.TurnGeneration；Pin 释放后读，零锁序风险；旧端忽略）。state/get 与 event/stream 首帧/reset 共用快照单源⇒双端同值。审批请求携 (sessionId,key,generation)——现 server 常规工具确认非交互（DefaultServerConfirm 只读放行/其余拒绝），交互面仅断点命中（每命中唯一 id+expired 类型化，无跨 turn 键碰撞，**不在 K3 范围**）；generation 字段为后继交互审批流预置，客户端经 state 即可绑 decide。取消 target 绑代际归 K4（BroadcastCancel/RequestCancel 记所取消代际）。
      - **红门（test_agent +3）**：①纯面代际分区（异代际同键各首决/同代际后到 superseded/winner 按代际隔离/空键 shed 不变）；②RPC stale 类型化+双端同代际仲裁（共享 registry+共享 approvals 双 server：turn1→state 读 G1>0→decide G1 首决→turn2 G2>G1→他端 decide G1 必 approval-stale 且 Decided(G1)=False 不录痕→他端 decide G2 首决→本端相反 decide G2 superseded 回显首决→缺席 gen 盖 G2 同槽 superseded）；③state generation 暴露与读不变（turn 后 G1>0，state/get×3+turn/cancel——cancel 经 TryBeginOperation 推裸 FToken——generation 恒 G1；次 turn G2>G1）。负控三腿各精确红：撤分区匹配→仅①红；撤 NoteTurnGeneration→②③红（①绿）；撤 stale 校验→仅②红。SHA256 一致恢复。既有 S2 双端门（未跑 turn，代际 0）与纯面竞态门随签名更新语义不变。
      - **K3 已闭环（2026-11-22，提交 `e453a3b2`，证据 build/logs/mc14/k3-*）**：红 **162/3**（精确红：①gen2 同键独立首决、②turn1 bumps turn generation、③turn bumps generation）→ 绿 **165/0/0**。三负控各精确红：NC1 撤分区匹配 **164/1**（仅①红，②③绿）；NC2 撤 NoteTurnGeneration **163/2**（②③红，①绿）；NC3 撤 stale 校验 **164/1**（仅②红在 `stale data single-source`——迟到 decide 落 superseded 回显而非类型化 stale，证校验守「类型化非静默」）。SHA256 `59dbc56d…`（approval）/`30592736…`（agent）恢复 `sha256sum -c` 双成功后复绿。扩大回归 `make test-server` 9 套 **436/0/6 RC=0**（agent 162→165，余套不变）；check-core 193/0、check-modules PASS（edges=3333 无新 src 边——sessions 接口扩参不增 uses）、GEN 4045→**4048**、docs-check PASS。schema 冻结门不动（方法集 31，additive optional generation + K17CheckParam 断言，K1 先例）；事件 kinds 7 不变。
      - **K3 轮全套件确定性硬化（根因修复，非仅放宽上界）**：①**test_agent 池夹具失败路径 use-after-free**（NC1 首跑 load 20 下 EAV 崩套件实证）：`TestSameSessionSerialized` 等 6 门（same-session/N16/combo/nonblocking-cancel/queued-waiter/cross-server）的 `finally` 在 Check 中途抛错时直接 Free server/gate，而池 worker 仍在飞→worker 触 freed 表 EAV（`UnregisterCancelTarget` gate.pas:1046）。修复=单源助手 `DrainPoolOrFail`（与既有 `FinishGateCancelPool` 同哲学：放屏障+有界排空 30s，超时 Halt(1) 绝不释放仍被使用的夹具）入 6 门 finally；完成上界 5s→20s×4（same-session 负载下实测 4.30s 逼近旧 5s 界＝崩溃根因实证）。②**test_http 诊断被 FPC 实参求值序吞掉**（probe 实证：拼接实参先于 ReadOne 求值⇒`CheckTrue(ReadOne,'…'+ReadError)` 恒报旧值空串）：四 WS 门立 `CheckRead` 两段式助手（先调用再拼新值），12 处读断言收敛；终态 kind 断言 8 处补 error code/msg/data 诊断。③时间上界延续 K2 策略：WS 读 5s→15s×6、HttpRoundTrip 10s→30s（load 20+ 实证 turn 请求超 10s）+ 读错误可见标记（原 `on E: Exception do ;` 吞异常致空响应无诊断）。硬化后 load ~20 下 test_http **95/0/6** + make test-server **436/0/6** 连绿。**诚实注**：k3-http2 一轮 load 21 下 same-conn 门曾红在 `original terminal is result`（orig 终态为 error；旧诊断吞细节未捕获），硬化后两轮全套件未复现；诊断已就位，复现即有 error 详情可查——不声称该单次瞬态已根因定案。
    - **K4 实现形状（2026-11-22 机制核读后定形；红门先行）**：
      - **缺陷机制（三窗精确）**：cancel RPC `HandleTurnCancel`恒调 `EntryRuntime.RequestCancel`（agent.pas:2750，FSink≠nil 异步分支）置 token+FState，并 `MarkCancelled`（:2740）置门表 Cancelled 旗标。但 pre-start 窗内该取消被**双重覆盖**：`ClearCancelled`（:4233）抹旗标 + `DoPrepare.NewTurnCancel`（turn.pas:1899→state.pas:239 重建 token、:242 复位 FCancelEventRecorded）+ `SetStateByEnum(1)`（turn.pas:1900）覆盖 FState。三窗：W0 取票后/TryBegin 前（含 TryDedup 磁盘 IO）、W1 TryBegin 后/登记前、W2 登记后/NewTurnCancel 前。W0 内 `BroadcastCancel`（:2743）亦空转（RegisterCancelTarget@4202 尚未跑）⇒取消无任何存活信号⇒turn 正常完成。
      - **seq 域=gate TItem（FLock 域），非 owner**：门表是跨端共享取消协调域（TestCrossServerCancelInterrupt A/B 各建独立 registry，gate 才共享；生产 daemon 共享 registry 亦兼容）。`TItem` 增 `CancelSeq: Int64`（懒建条目初始 0）；`MarkCancelled`（gate.pas:888，条目须在）内 `Inc(CancelSeq)`——单 choke point，两调用方（:2740 cancel RPC、:4211 queued-cancel-skip）均 bump 无害（skip 路无 turn 可复验；后继 turn baseline 吸收历史 bump）。新公开读 `CancelSeq(AId): Int64`（FLock+FindIndexLocked，缺席=0 **不建条目**）。`ClearCancelled`（:929）只抹旗标**不清 seq**⇒seq 是唯一存活信号。
      - **主形（baseline+复验）**：`HandleTurnRun` 于 `AcquireTicket`@4181/`GateHeld`@4182 后**立即捕获** `CancelBaseline := FGates.CancelSeq(SessId)`（先于 TryDedup@4189）；`StartTurnMachine` 成功分支 `AsyncHanded:=True`@4281/`RegActive:=False`@4282 后复验 `if (FGates<>nil) and (FGates.CancelSeq(SessId)>CancelBaseline) then Target.RequestCancel`（Target=Operation.CancelTarget@4201 在作用域）。`Target.RequestCancel`→`TSessionOperation.RequestCancel`（sessions.pas:749）→`FOwner.RequestCancel(FToken)`（:680）**owner token 守护**（FActive∧FToken=AToken，:685）⇒迟到取消落空不误伤后继；与广播双应用幂等（token 同 turn 只置位）。
      - **待决 a=不扩 owner 应用路**：`owner.RequestCancel`（:688-690）锁外 PinRead/GetPayload/Runtime.RequestCancel 存在 µs 后继 latch 竞态——记**既有暴露**，K4 零 sessions/runtime 改动（mu 内 FireHook→FCEnv 外部执行器=死锁/IO 风险；turn/cancel wire 无 operationId，迟到取消落 N+1 本就该取消 N+1）。复验复用同一 Target.RequestCancel 路⇒不引入新风险。
      - **待决 b=async-only**：复验仅 StartTurnMachine 成功分支。同步回落 `RunTurnText`@4314 阻塞到终态，事后复验无意义⇒pre-start 窗保留既有暴露（诚实文档）。生产 daemon 恒异步（SetAsyncPump 唯一调用点 daemon.pas:2714）。**实现面=gate.pas+agent.pas+test_agent.lpr（+推送夹具）**。
      - **待决 c=终态双锚**：取消后 final FState 可能 asIdle(0) 且 gate.Cancelled 被抹⇒终值不可判别。锚① provider 扣住期间 `state/get` `state='Cancelled'`（无修复 'Inferring'）——`BuildStateSnapshotJson`（:4479）两路（TryEnter 命中/stale）均读 live `Runtime.GetState`，stale:true 不影响 state 值，门持中亦可读。锚② Cancelled 会话事件 `{state:Cancelled,reason:user_cancel}` **恰一次**经 event/stream+TEventHub 环读。
      - **事件锚可判别性（补证）**：异步模式 cancel RPC 走 `.RequestCancel`（state.pas:216 只置 token+FState **不录事件**）；事件仅 `CancelPending`（:185）首真读录（FCancelEventRecorded 每 turn 由 NewTurnCancel:242 重置）⇒无修复 token 被重建→无事件，有修复恰一次。`turn-cancelled` hook 事件由 cancel RPC 恒发（:2752）⇒**不可作判别锚**（须排除）。FSink=nil 空闲 cancel 走 `.Cancel`=CancelSync（:223）立即录事件（TestEventStreamHandler:6905、TestTurnCancelSetsState:2376 即此路）。**Hub 喂入链**：AppendEvent→FEventObserver=@Observe（TSessionPayload）→`FContext.Publish`（sessions.pas:362）→**FHub.Publish 直发**（:371-373，FEventMu 内）+ Route（AgentSessionEventRoute→EmitEvent APublish=False 仅连接投递，不双发 Hub）⇒会话事件独立于 GAgentNotifier 线程局部可达 Hub（TestEventStreamHandler 绿门实证）。
      - **推送夹具修正（本轮关键发现，推翻 TBlockProvider 形状）**：`DoStream`（request.pas:572）**直接 QI** FComp 的 ILLMCompletionPush（FComp:=FHost.ChatComplete@491，**无** StartPushCompletion 包装）；命中→StartPush→`sfSuspend`（:586）准入线程立即归还→StartTurnMachine 返回 True→复验在飞跑。非推送 completion（TBlockProvider/TControlledStreamCompletion 均仅 ILLMCompletion）→同步 PullStream **阻塞准入线程**→StartTurnMachine 到终态才返回→复验事后跑⇒**不可判别**（MC1.3 WS 门绿仅因控制 RPC 在独立线程，非 turn 异步移交）。故 K4 红门必须用**推送型屏障 provider**：completion 实现 ILLMCompletionPush，StartPush 提交读-推循环到泵面（仿 TFakeCompletion.StartPush/TFakePumpProc fake.pas:154-200），NextDelta 首 delta 后扣屏障（仿 TControlledStreamProbe Entered/Release/Exited）。夹具内联 test_agent.lpr（不动共享 test_stream_fixture，免伤 MC1.3）；StartPush **勿委托 StartPushCompletion**——其 native-first QI（adaptercommon.pas:1033）对实现 ILLMCompletionPush 的自身 QI 命中即无限递归，须自 submit 本地读-推 proc。
      - **红门形状（L1/L2/L3，确定性握手）**：缝 `SetTurnAdmitProbe(AProc: TGateCancelProc; AData: Pointer)`（TGateCancelProc=procedure(AData:Pointer)，gate.pas:55），FAdmitProbe/Data字段，红阶段置 GateHeld@4182 后（W0），绿阶段 baseline 捕获插缝前；nil 零开销。**K4 专用 job 记录带 DoneEv: IEvent**（serve proc 调 RunTurnAsync 返回后 SetEvent）⇒主线程确定性见证「准入已返回（含复验）」，L1 state/get 成**单次无竞态读**，L2/L3 Release 前见证复验已跑⇒NC3 红亦确定性（不触碰既有 TTurnJob，其字段未全初始化加字段有垃圾指针风险）。门必装 `SetAsyncPump(NewPoolPump(Pool), Pool)`（NewPoolPump 导出 daemon.pas:206，test_agent 已 uses daemon），Pool=ThreadPool(2)；W0 持票期 Depth=1⇒`RequestQueuedCancel`:2739 不挂 queued⇒准入必进 StartTurnMachine（正是缺陷窗）。**L1**（W0 pre-start）：探针 SetEvent(ProbeIn)→WaitTimeout(CancelDone,20s)；主线程 WaitTimeout(ProbeIn)→直调 Handle(cancel)→SetEvent(CancelDone)；准入续跑→push 移交→复验→DoneEv；主线程 WaitTimeout(DoneEv)+Entered→state/get 单读断言 'Cancelled'（无修复 'Inferring' 红）→Release→drain 后断言 sink 响应（原 ID）+Hub 基线后增量 session_state Cancelled 恰一次（排除 turn-cancelled）。**L2**（mid-block cancel turn1→turn2 正常）：turn1 无探针 mid-block cancel（正常 RequestCancel 路）→cancelled；turn2 **新建**推送 provider/probe（FGate 一次性，Release 后同实例不再扣）→baseline=seq(1)→复验 1>1 否→正常；drain 后断言 turn2 结果正常+增量无 Cancelled session_state。**L3**（turn1 正常→空闲 cancel→turn2 正常）：turn1 正常完成建 gate 条目（MarkCancelled/RequestQueuedCancel 均要求条目在，新会话空闲 cancel 是 no-op）→空闲 cancel seq 0→1→turn2 新建 provider baseline=1→复验 1>1 否→正常。**红线**：不得断言 provider 未被调（DoInfer 提交前无 CancelPending 检查，provider 恒被调一次）；终态 FState/gate.Cancelled/'turn-cancelled'均不可判别；快 provider 会令 NC3 复验与完成竞速→假绿，禁用（必须无限屏障扣住使误复验必然应用）。finally 先置双 event+Release+DrainPoolOrFail(30s) 再释放（UAF 纪律）。
      - **负控（各仅对应面红）**：NC1 撤复验→仅 L1 红（L2/L3 绿，无复验即无误取消）；NC2 撤 MarkCancelled Inc→seq 恒 0→仅 L1 红；NC3 baseline≡0→L1 绿（seq>0 仍命中）+L2/L3 红（turn2 被误复验取消，无限屏障内必然应用，drain 后断言无竞态）。ε 残窗=取票→baseline 几条指令（无 IO），同 :4205 既有 100ns 容忍级。五仓对照已内嵌①:243（deepseek/grok/t3code/opencode 一致不 latch）。
      - **K4 已闭环（2026-11-22，证据 build/logs/mc14/k4-*）**：红 **167/1**（L1 精确红 `state='Inferring'`——取消被 `ClearCancelled`+`DoPrepare` 双重覆盖丢失）→绿 **168/0/0**（锚①扣住期 `Cancelled`；锚② Hub 增量 Cancelled session_state 恰一次）。三负控各精确：NC1 撤复验 / NC2 撤 `Inc(CancelSeq)` 各 **167/1 仅 L1 红**；NC3 baseline≡0 **166/2**（L1 绿、L2/L3 turn2 被误复验取消红——证代际隔离守「不 latch 后继」）。SHA256 恢复复绿。`make test-server` 9 套 **439/0/6 RC=0**（agent 165→168）、check-core 193/0、check-modules PASS（edges=3333 无新边）、GEN 4048→**4051**、docs-check PASS。实现面=gate.pas+agent.pas+test_agent.lpr（零 sessions/runtime/turn 改动；待决 a/b/c 按本形）。wire 零变化（无 schema/方法集/事件 kind 变更）；已提交 `6f824d64`。
- [x] **MC1.5 运行负控与扩大验证后提交**：临时退回每请求 owner→作用域门红；暂使控制与长 turn 同步排队→屏障门红；暂令连接关闭取消任务→断线门红；去掉操作去重→provider 调用数门红。负控只在本刀隔离工作树修改，恢复后先核 diff 再重编；不得覆盖他人文件。
  - **2026-11-22 闭环（隔离 worktree `task/mc15-neg-20261122`，基 `cfe3cfde`，四组负控各自精确红后恢复）**：①**退回每请求 owner**（daemon 两处 `TAgentServer.Create` 的 `ASessions`→nil）→ test_daemon **85/2**：`turn survives origin disconnect` + `cancel after origin disconnect` 红（跨连接共享 owner 失效）。②**撤异步移交**（`SetAsyncPump(GAsyncPump,GPool)`→`(nil,nil)`）→ **84/3**：`turn not starve dispatch`、`turn threads bounded by pool`、`abandoned pools reaped bounded` 红（控制与长 turn 同步排队=线程上界/饥饿门抓住）。③**连接关闭取消在飞任务**（reactor detach 前对 server registry 在飞 owner `Runtime.RequestCancel`；临时方法 `CancelAllOwnedForTest`）→ **85/2**：同两断线门红在 `B sees original runtime still inferring after A disconnected`（实际已 Cancelled）。④**撤操作去重**（`TryDedupOperation` 命中不再 `Exit`，保留解析）→ test_agent **167/2**：`turn/run operationId dedup` + `turn/run operationId replay across reload` 红（provider 调用数/重放门抓住）。**恢复后 `git status --porcelain`/`git diff --stat` 双空（逐字节零残留）**，重编 test_agent **169/0/0** + test_daemon **87/0/0**；隔离树全套件 `make test-server` 9 套 **440/0/6 RC=0**。证据 `mc15-neg-20261122/build/logs/mc15-nc{a,b,c,d}.log` + `mc15-test-server.log`。负控只在隔离树修改，未触碰主工作树与他人文件。

- [x] **MC2 同步恢复已验收（2026-11-22）**：三缺陷（分页 cursor 越页 / >64KiB payload 环内清空 / reset 快照缺正文与审批详情）红→绿；补 daemon 重启同值 cursor epoch 判别与快照发布屏障。实现面=server.eventhub/eventstream/agent/schema/approval/breakpoint + udsrpc（客户端 epoch 回送）+ tui.udssnap（驱动代际续传），零新模块。
  - **分页**：`Since` cursor 落本页最后一条（`AAfter+N`），130 条/每页 16 一页不丢；>256 环溢出显式 reset+快照重建。
  - **大 payload 可补取**：环内 `kEventHubMaxPayloadBytes` 上限不变（>64KiB 只留 kind），快照新增 `messageList:[{id,role,text}]` 给全文；旧 `messages` 计数保留。
  - **审批详情**：快照新增 `approvals`（首决 key/generation/owner/approved 会话切片）与 `pendingApprovals`（断点命中在飞 id/key/tool/seq/decided/approved），重连可对账、可渲染待审批。
  - **重启判别**：hub 实例 `epoch`（UUID v7）随 `event/stream` 回复；请求回送旧 epoch 必 reset+快照（覆盖 seq 恰好同值的心跳假象），同 epoch 才按 cursor 续传；旧客户端空 epoch 语义逐字不变。UDS/TUI 客户端跨重连记住并回送。
  - **发布屏障**：首帧/reset/epoch-reset 快照走 `CaptureSnapshotWithCursor` seqlock（前后 cursor 相等才接受，`snapshotExact=true`；竞态重试 16 次，极端持续发布退回 C0 标 `exact=false`，宁重不丢）；探针门把 Publish 卡在快照捕获中，验证 before/during/after 一致且追平心跳零重复。
  - **证据（`build/logs/mc2/`）**：缺陷 1 红 169/1（`page cursor advances by page size`）→绿；缺陷 2/3 红 172/2（`messageList array present`/`approvals array present`）→绿 **175/0/0**；`test-server` 9 套 **446/0/6 RC=0**（agent 169→175）、`test_loop` **151/0/0**、check-core **194/0**、check-modules PASS（edges=3334 +id.uuid 边）、GEN 4052→**4058**、docs-check PASS。
  - **负控（隔离 `mc2-neg-20261122`，逐字节恢复后 175/0/0 + 151/0/0）**：NC1 撤分页→仅分页门 **174/1**（`page cursor advances by page size: expected 17`）；NC2 撤正文列表→三条内容门 **172/3**（快照/溢出/重启各红在正文断言）；NC3 撤审批两张表→仅审批门 **174/1**（`approvals session scoped`）；NC4 撤 epoch 判别→仅重启门 **174/1**（`stale epoch resets at same-value cursor`）；NC5 撤 seqlock→仅屏障门 **174/1**（`barrier cursor advanced to publish tail: expected 10`）；NC6 撤客户端 epoch 回送→test_loop **150/1**（`stream reconnect carries hub epoch`）；NC7 正文置空→三条内容门 **172/3**（各红在全文断言，证「全文」非存在性假绿）。
  - 未覆盖/诚实边界：`FULL=1 make test` 全绿仍待低负载窗（test-session T-11 环境饥饿，与 server 改动零交集）；托管 CI 计费阻断。客户端消息投影仍只消费 queue/stale，`messageList`/审批字段为后继 MC3/MC4 读面预留，不在本轮声称 UI 已重建。已提交 **`5fdfe50e`**（15 文件 +959/−21，含 CONTRACT/testing/allowlist/id.uuid 能力登记）。

- [x] **MC2b 取消部分输出（R-B82 方案 A）已验收（2026-11-22）**：三模块切片逐一提交，策略先立约（五仓源码核对后经用户裁决：**保留部分文本进模型输入**，撤销原「默认过滤」）。实现面=protocol（TMessage.Cancelled + FoldStreamDeltasPartial）→ runtime（取消折安全前缀+落消息）→ TUI（标记读消息）。
  - **protocol `3cfa30cb`**：`TMessage.Cancelled: Boolean` 加性（仅 true 写 `"cancelled":true`，正常 wire 逐字节不变；旧 payload=False；非 bool 拒载）；`FoldStreamDeltasPartial` 只保留 text/thinking 公开前缀（按流顺序、工具不入、空白/空前缀 False、`Cancelled=True`/`mpCommentary`）。`test_protocol` 88→**91/0/0**。
  - **runtime `20f516e1`**：请求机器全部取消收尾点折半截进 `FAsst`（`FResult` 仍 False，compact/subagent 同步契约不变）；turn 机器 `TakeResult=False+CancelPending` 时落 `Cancelled` 消息；`session.core.CloneMessage` 补拷标记（否则落盘后丢）。空前缀不落消息，`session_state{Cancelled,user_cancel}` 仍是空文本取消终态。`test_runtime` 23→**24/0/0**（推送流半截→RequestCancel→消息/事件/下一轮 provider 三断言）；NC 撤折叠/撤落消息各自精确红。
  - **tui `ac3e45ee`**：树标记由 assistant.Cancelled 消息归属其根，跨下一轮/重启仍在、不误标其他轮；旧 `State='Cancelled'` 保留 legacy 回退。`test_tui_session` 270→**271/0/0**（三轮快照+State=Idle：仅第二轮一次标记、无死路展开提示）；NC 撤消息标记精确红。
  - **证据（`build/logs/mc2b/`）**：`s1-red/green`、`s2-red/nc1/nc2/green/regreen`、`s3-red/nc/green/regreen`。**未覆盖/诚实边界**：真 tmux 流中 Ctrl+C 未在本轮重跑（R-B81 同路径已有真机证据；本轮为确定性门+负控）；FULL=1 make test 全绿仍待低负载窗。


- [x] **MC3 活动视图、推送与预算（已闭环，2026-11-24）**：第一切片 runtime 观察者已提交 **`7814bc38`**（`code888.runtime.activity` 纯状态机 + `TRuntime.ActivitySnapshot`/`SetActivityObserver` + turn/attempt/终态接线），`test_activity` 5/0/0、`test_runtime` 24→25/0/0；server 拉取投影 `code888/activity/get|stream` 已提交 **`f7e5b050`**；第三切片（每连接有界 inbox/多订阅者/增量/慢端 reset）已落；第四切片主动推送 `code888/activity`（ack 后启用、subscriptionId、慢端 inbox 兜底）已落，`test_agent` 177/0/0、`test_runtime` 25/0/0、test-server 448/0/6 RC=0；delta 合批/唯一判别通知独立门/预算门待后续。**NC**（隔离 `mc3-neg-20261123`）：撤 `ActivityApplyObserved` → 两活动门 **23/2**（`one live block: expected 1 actual 0`）；撤 `ActivityEndObserved` → 两终态门 **23/2**（`terminal activity closed`/`activity closed at terminal`）；逐字节恢复后 **25/0/0**。设计单源=server CONTRACT §9.44（活动视图身份/版本/有界/迟到终态规则）与 runtime CONTRACT §3.4.1。五仓身份对照沿用：codex `thread_id+turn_id+item_id`、opencode 稳定 `assistantMessageID` 跨重试、grok `prompt_id+epoch` 终态匹配、deepseek `attemptId+turn+step` 结算握手 + `publishedSeqs` 去重、t3code `message.id` 流跟踪。预算校准第一段已落：`benchmarks/activity/bench_activity.lpr`（`make bench-activity`）四项纯 activity 基线（apply-text 2.58ms/2000、apply-100k 184ms、Inbox.10k 3.25ms、Snapshot.copy 227µs，load≈5.7，**门限未冻结**），并修 `TActivityInbox.OnActivity` O(n²)→O(n)（10k 批 3.225s→3.25ms）；**连接面 1/2/8/32 与门限冻结已闭环（2026-11-24）**：`benchmarks/activity/bench_activity_conn.lpr`（`make bench-activity-conn`）真 socket+生产 reactor 装配，n=5 轮 × 4 档、10 万 delta/连接，实测增量可见 p95 236/246/255/460µs、控制往返 p95 995/1208/2170/7913µs、idle CPU 554/926/2323/7895µs per wall-s、出站余量峰值 0B、10 万后保留堆 +768B（N=1）/净释放（N≥2）；门限 28 行登记 `scripts/bench-check.sh`（延迟 R×2.0、空转/余量/保留堆 T 目标），端到端 **checked=28 pass=27 warn=1 fail=0 RC=0**。过程中发现并修复 reactor 路推送不唤醒出站泵（增量可见退化为回合末一次性）：`TAgentServer.SetOutboundHook` + `ReactorAttachConn` 挂 `WakeAcceptPoller`，负控摘钩子 `N1.stream FAIL/fail=2`、恢复后复绿；`test_agent` 177/0、`test-server` 9 套 448/0/6 RC=0、docs-check PASS、check-modules edges=3355。**高频 delta 合批已落（2026-11-24）**：`PushActivity` 快路逐帧、拥塞攒批（64 条/8KiB/终态即刷 + 攒批首条唤醒 + tick 兜底），N=32 帧数 3.2M→327k（约 10×）、`slow_drop` 384MB→0，快路 p50 不变，3 轮门 `fail=0`，负控关合批后 `slow_drop` 回归 426MB。**行为门矩阵（2026-11-24 起落）**：多 message/block、重试 attempt、UTF-8 多字节、终态迟到更新已在 `tests/runtime/test_activity.lpr` 覆盖（5 门）；本刀补 server 侧三缺：**版本缺口 reset**（窗口首 seq 与 cursor 不连续/超前 → reset 且不夹带半截增量）、**ACK 唯一判别门**（同 server/provider/负载，唯一差异=是否发过 `activity/stream`：未订阅整轮不得出现任何 `code888/activity` 帧，订阅后必须有）、**生成中重连**（turn 进行中重订阅 cursor=0 必须拿到当前快照+新 subscriptionId，随后仍有推送）。逐门负控：撤 `EnablePush`→ACK 门红（3 failed）、撤缺口判定→gap 门红（1 failed）、撤快照内容→重连门红（2 failed），均逐字节恢复复绿；`test_agent` 177→180/0、`test-server` 9 套 451/0/6 RC=0、docs-check PASS、check-modules edges=3355。**「控制响应不被文本洪流饿死」预算门已冻结（2026-11-24）**：基准 P4 在 10 万 delta/连接的洪流中段插 `state/get` 探针，采 `activity.conn.N*.ctrl-flood.p95-us`；5 轮中位 513/471/1122/6097µs（N=1/2/8/32），登记 R×2.0 四门（1027/942/2244.6/12194.2），同轮 `slow_drop=0`。负控两次失败尝试留档：① reply 改普通队列 + 出站容量压到 8 仍不红（客户端读得够快、合批后帧数下降，队列打不满；该慢读形态由 test-daemon F10 覆盖）；② 在 `EmitRpcText` reply 分支合成 20ms 延迟不红——**控制回包不走 `EmitRpcText`，走请求循环的 `ConnWrite`**；最终在 `ConnWrite` 注入 20ms 合成饥饿 → `ctrl-flood` 26856µs > 12194.2 **FAIL**，恢复后 6226µs PASS、产品文件 diff 为空。基准另支持 `BENCH_OUT_CAP`（`SetConnMaxOutCap`，0=默认 256）供慢端容量实验复现。**收尾（2026-11-24）**：`FULL=1 make test` 84 套 **3822 passed / 4 failed / 6 skipped**（4 红全在 `test-phase1` 的 CLI 既有项：`cli exit codes D22`/`cli --format (M11)`/`cli --allow/--deny (M11)`/`cli small provider assembly (P2 knife-12)`——已在 `c0eea55e`（本轮改动前）复现同样 4 红，与本轮 MC3 改动零交集）。**已修（`80049208`）**：根因是套件不密闭——进程内直调 `RunCli` 会按 `Code888Home` 读 `~/.code888/config.toml` 与会话库，开发者本机真实 provider 配置 + 同 id 会话（`cli-analyze` 记 `openai_compat`）触发 `provider mismatch: requested fake but session cli-analyze recorded openai_compat`；实测隔离 HOME 即绿、仅隔离 `CODE888_HOME` 无效（HOME 仍是回落源）。修法：套件入口把 HOME 指向临时目录并清 `CODE888_HOME`，收尾按原值恢复并清理。**复跑 `FULL=1 make test` 89 套 3897 passed / 0 failed / 6 skipped RC=0**（此前 84 套 3822/4/6）。MC3 门矩阵 5(runtime)+3(server)+32(bench) 全绿；`make bench-check` 端到端 `checked=32 pass=32 fail=0`。
- [x] **T-24b MCP wire 失败文本可区分（外部阻塞 ③ 解除，已提交 `a028c6d5`，2026-11-24）**：`McpWireListToolDefs` 原把 `ListTools` 异常压成通用 `'mcp wire: list failed'`，`McpWireConnectEx`/`McpWireCallTool` 同病（`initialize`/`call`）——「子进程死」（aecTransport）与「对端协议违约」（aecProtocol）在用户/模型可见面完全同形，既不可归因，也无法据此选择重试还是改配置。改法=单源助手 `McpWireExceptText`：`mcp wire: <op> failed [<类别>]: <原因>`，类别取 core 单源 `AgentErrorCodeName`（非 EAgentError 记 `unhandled`），原因透传 Message，整体仍受 `kMcpWireMaxErrorText=2048` 约束；前缀与既有消费者分类不变，**关连接/退避行为一律不变**（仍只由 `McpStartServer`→`NoteStartFailure` 与 `McpWireCallTool` 传输分支决定）。红门先行：fixture 新模式 `bad-list`（`result.tools` 非数组→协议违约），`tests/tools/test_tools.lpr::TestMcpWireFailureTextObservable` 断言前缀/类别/原因 + 两类文本必须不同；红=test_tools **395 passed / 1 failed** RC=1（失败点 `transport class token`）→绿 **396/0/0**。**负控两次**（各先红后逐字节恢复，`sha256 -c` 成功）：① 三处退回通用句→395/1；② 保留类别标记但丢弃原因→395/1（失败点转为 `transport cause carried`，证明每条断言各自承重）。真实 CLI 复验（crash-list / bad-list / crash-now 三 server，`build/logs/mcp-obs/cli-probe.log`）输出三行互不相同的错误文本。回归：test_agent 181/0、test-server 9 套 **452/0/6** RC=0、`FULL=1 make test` 89 套 **3899/0/6** RC=0、docs-check PASS、check-modules PASS（edges=3357）、check-core PASS（195 能力，missing 0；新登记 `AgentErrorCodeName` 消费）、GEN 4076。五仓对照：codex `tool_catalog.rs:195` 按 server 逐条回传错误串（借）、deepseek `mcp-client.spec.ts:246` 原因原文透传（借）、t3code `McpClient.test.ts:191-205` 类型化失败（借）、opencode `client.ts:631` 上抛原始错误（借）、grok-build 无 MCP 目录失败文本面（N/A）。

MC1 的最小 HTTP 红门断言可直接纳入上述 e2e（调用方提供已就绪、独立 HOME 的 daemon；这里只验证请求作用域）：

```python
import json
import urllib.request


def assert_http_session_scope(base_url, token, workspace):
    def rpc(request_id, method, params):
        payload = json.dumps({
            "jsonrpc": "2.0", "id": request_id,
            "method": method, "params": params,
        }).encode("utf-8")
        request = urllib.request.Request(
            base_url + "/rpc", data=payload,
            headers={"Content-Type": "application/json",
                     "Authorization": "Bearer " + token},
        )
        with urllib.request.urlopen(request, timeout=15) as response:
            result = json.load(response)
        assert result.get("id") == request_id, result
        assert "error" not in result, result
        return result["result"]

    created = rpc("mc1-create", "code888/session/create",
                  {"id": "mc1-session", "root": workspace})
    assert created["id"] == "mc1-session", created
    completed = rpc("mc1-turn", "code888/turn/run",
                    {"sessionId": created["id"], "text": "scope-check"})
    assert completed.get("assistant") == "fake-reply", completed
```

现有可用命令如下；Make 的二进制目标是绝对路径，不能写成不存在的 `make test_agent`：

```sh
make dirs
make "$(pwd)/build/bin/test_agent" "$(pwd)/build/bin/test_daemon" "$(pwd)/build/bin/test_http"
build/bin/test_agent --filter='event stream'
make test-server
make code888
make check-modules check-duplication docs-check
FULL=1 make check
FULL=1 make test
```

首批编译日志必须证明 test 源及其 `CLOSURE` 已纳入 `compile-pas.sh ... --` 指纹；必要时仅删除对应 `build/bin/test_*` 旧目标后重编。新 e2e 门在 MC1.1 接入后才运行 `make check-mobile-control`；原 `check_server_e2e.py --only` 仅支持 A 子集，禁止虚构新的选择器。

每个命令记录真实退出码，不以 `... | tail` 的退出码充当被测命令结果；每个实现切片的提交写明文件、红门、恢复后绿门与未覆盖范围。

### 6e.6 后继阶段的准入门与性能口径

- **MC2**：确定性构造 130 条事件、每页 16 条，拼接序号/身份恰等于原序列；再覆盖超 256 条、超 64KiB、会话环 LRU、daemon 重启后旧同值 cursor。reset 后必须能重建完整内容；不能拿计数快照当全文。发布屏障置于快照捕获前/中/后，结果一致。恢复支持回放，验收是零重复应用，不要求 `isReplay=false`。**（2026-11-22 已闭环：实现与证据见 §6e.5「MC2 同步恢复已验收」条。）**
- **MC2b**：沿用已批准 R-B82 方案 A；保留范围、模型输入、审计/回放、UI 去重的策略单源见 [TUI CONTRACT](../tui/CONTRACT.md) §132，并在实现切片同步 protocol/runtime 契约。三条负控分别撤文本、撤标记、撤模型输入过滤；策略门先通过再写 TUI。**（2026-11-22 已闭环：模型输入经五仓核对+用户裁决改为「保留」；实现与证据见 §6e.5「MC2b 已验收」条。）**
- **MC3**：同一 turn 的多个 message/block、重试 attempt、UTF-8 多字节、版本缺口、生成中重连、终态迟到更新分别测；慢端独立 inbox 与订阅 ACK 后才发布唯一判别事件。不能用读一条通知或固定旁听超时证明全链路。高频 delta 合批，提交事实与控制响应不得被无限文本队列饿死。**（2026-11-24 已闭环：runtime 5 门覆盖多 block/attempt/UTF-8/迟到终态；server 3 门补版本缺口 reset、ACK 唯一判别、生成中重连；合批落地；控制洪流门冻结 32 门。证据见 §6e.5「MC3」条与 `scripts/bench-check.sh`。）**
- **性能门先校准再冻结**：MC1 建基线，MC3 以同机相同 workload 比较 1/2/8/32 连接的 idle CPU/唤醒、p95 控制与增量可见延迟、队列字节峰值、线程数、10万 delta 后保留堆及下一帧处理；不只测单设备。参考画像、构建选项、样本数、原始结果与门限单源进入现有 bench 预算配置；门限冻结后不因失败放宽，未校准不能声称达标。**（2026-11-24：MC3 的 1/2/8/32 连接面已校准并冻结 32 门，见 §6e.6 下文；MC4/MC5 待各自阶段。）**
  - **2026-11-24 连接面校准与冻结（已闭环）**：新增 `benchmarks/activity/bench_activity_conn.lpr`（`make bench-activity-conn`），真 socket + 生产 daemon 装配（reactor 路），每档 1/2/8/32 连接各建会话、订阅 `activity/stream`，采 idle CPU/唤醒、控制往返 p95、增量可见 p95、出站余量峰值、线程数、10 万 delta/连接后保留堆与下一帧。校准 n=5 轮 × 4 档（同机 44 核，host loadavg 21.9–30.9 共享机），原始日志 `build/logs/mc3-bench/cal-{clean,r6..r9,final}.log`。
  - **实测中位（生产口径 100k delta/连接、stream_steps=16、ctrl=10）**：增量可见 p95 = 236/246/255/460µs（N=1/2/8/32）；控制往返 p95 = 995/1208/2170/7913µs；100k 后下一帧 p95 = 3134/3214/3873/8317µs；idle CPU = 554/926/2323/7895µs per wall-s；idle 唤醒 = 0.67/s（全档）；出站余量峰值 = 0B（全档）；10 万 delta 后保留堆 = +768B（N=1）/负（N≥2，净释放）。
  - **门限已登记**（`scripts/bench-check.sh` THR，`sh bench-check.sh` 判读）：延迟类走 R×2.0 回归门（12 行，n=5、ratio 2.00 满足自检），空转 CPU/唤醒/余量/保留堆走 T 显式目标门（16 行，保留堆目标 256KiB=activity 总帽）。端到端判读 **checked=28 pass=27 warn=1 fail=0 RC=0**（WARN 为 N2 控制往返 1664µs > cal_med×1.25 的波动，不红）。
  - **本刀发现并修复的产品缺陷**：reactor 装配路的出站泵只在可读/可写/巡检唤醒时刷队列，而活动推送 `PushActivity → EmitRpcText` 入队后**不唤醒泵**——流式增量帧全部滞留到 turn 结束（`DaemonTurnDone` 的 wake）才成批到达，§6e.6「增量可见」实测退化为回合末一次性（首版 P3 全 miss 实证）。修复：`TAgentServer.SetOutboundHook`（`EmitRpcText` 入队成功后回调）+ reactor 装配 `Ctx^.Server.SetOutboundHook(@WakeAcceptPoller)`；线程 writer 路不受影响（自有通道唤醒）。
  - **负控（逐字节恢复）**：注释掉钩子注入 → `stream: samples=4 miss=4`、延迟按等待窗下界入样 1,000,000µs → `N1.stream FAIL`、`fail=2`；恢复后同场景 **PASS、0 fail**，源码 diff 仅保留钩子+注记。基准同时修正「漏测假绿」：未在窗口内可见/回包一律按窗口下界入样，不再输出 `-1`（`-1` 会被判成远低于阈值）。
  - **高频 delta 合批（2026-11-24 已落，§6e.6 要求）**：`TAgentServer.PushActivity` 分「快路直推 / 拥塞攒批」——出站无积压（`FSink.PendingBytes=0`）时逐帧推送，延迟零变化（已冻结的增量可见门不受影响）；出站有积压才攒批（64 条 / 8KiB / 终态即刷，tick 兜底 + 攒批首条唤醒一次泵，避免拖到 200ms 切片）。攒批只接 reactor 路（`FOutboundHook<>nil`）；线程 writer 路无 tick 兜底故不攒批。攒批状态在 `FActivityBatchMu` 下跨线程（turn 线程追加 / poller 线程刷出）。
  - **合批实测（N=1/2/8/32，各 100k delta/连接）**：活动帧数 63k/125k/451k/327k 对 100k/200k/800k/3.2M 事件（合并 1.6×/1.6×/1.8×/9.8×），**慢端丢帧 `slow_drop` 由 384MB 降至 0**（合批前 N=32 出站被打满）；快路 p50 仍 239–535µs，门判读 3 轮 `checked=28 fail=0`（N8/N32 增量可见出现 WARN，6 轮内均 < 冻结门限）。
  - **负控**：把 `PushActivity` 恒走直推（关合批）→ N=32 `slow_drop=426MB`、帧数 642k；恢复后 `slow_drop=0`、帧数 50k，逐字节恢复。**回归**：`test_agent` 177/0、`test-server` 9 套 448/0/6 RC=0（首版曾因在 `ReactorPumpConn` 之后解引用 ctx 触发 AV——泵内会摘除并释放 ctx；改为泵前刷，复绿并留注记）。
- **MC4 栈选择门**：同一目标设备比较打包 WebView 与具原生交互能力的跨平台方案，任务固定为中文输入法/键盘遮挡、长代码块与 diff 滚动、附件分享、杀进程后草稿/会话恢复。记录内存、输入延迟和丢帧后再选栈；共享 reducer 的相同事件录制须产生相同最终视图。
  - **仓内可验的一半已落（2026-11-24）**：`TestViewDeterministicFromRecording`（`tests/server/test_agent.lpr`）——同一 `events.jsonl` 录制两次独立 `LoadSession`，快照全字段（身份/状态/消息/部件/工具/错误归属）+ TUI 派生投影（Side/Todo）必须逐字符一致；门内自带负控（改一条录制 → 视图必须不同）。**产品级负控**：`TSession.SnapshotOf` 清空消息文本 → 门红（172/9），逐字节恢复后 `test_agent` 181/0、`test-server` 9 套 452/0 RC=0、docs-check PASS。**设备项（真机内存/输入延迟/丢帧、输入法/键盘遮挡、滚动、附件分享、杀进程恢复）仍待真机，不得以仓内门替代**。
- **MC5 外部边界**：Web Push、APNs、FCM 分渠道；使用平台可用的用户可见通知，静默唤醒只作尽力优化。记录送达/延迟/权限拒绝，缺失通知不丢任务；点开后以引擎状态为准。不得在仓内 fake/回环验收后标记公网、后台或 iOS 真机通过。
  - **仓内可验的一半已落（2026-11-24，提交 `2cc6cb1c`）**：新增纯面单元 `code888.server.notify` + 窄口 `IServerNotifyChannel`（null 通道显式 `nfPermanent`，绝不伪造成功）+ `TAgentServer.SetNotifyChannel`，接三条派发点：turn 同步终态、异步终态（tramp）、断点待批准命中。**只拥有引擎侧**「何时发/发什么/失败怎么归类/注册态怎么迁移」，投递仍在仓外 codelink/hub。不变量 N1–N5 各有门：N1 通知永不承重（渠道抛异常 turn 结果不变）、N2 只三类终态/待批准、N3 去重键 (session,turnId,kind) 重放不二次打扰、N4 同会话同类 60s 合并（边界 `<`）、N5 三渠道失败归类 + 令牌失效摘注册 + 429 Retry-After 作退避下限（封顶 60s）。台账为**每会话有界表**（64 项 LRU + `Evictions`）——单条全局台账会让多会话互踩去重窗口（本轮由门抓出并改正）。门：`test_notify` 13/0/0、`test_agent` +5（185/0/0）、`test-server` 10 套 **469/0/6** RC=0。负控四组（撤 N3 去重→12/1；反 LRU→11/2；撤 N5 迁移→12/1；撤 N1 吞异常→agent 184/1）均精确红、逐字节恢复（sha256 校验）后复绿。证据 `build/logs/mc5/`。**真机/公网送达、权限弹窗、token 轮换、APNs sandbox/prod 仍待设备与 hub 联调，不得以本层门替代。**

**阶段收口顺序**：本阶段 focused 门与负控通过→文档/依赖门通过→公共接口或实现阶段收尾时跑扩大测试→只提交本阶段清单→更新 ROADMAP §0。docs-only 轮只跑文档与一致性门，不重跑未改代码的全量或借用旧结果报本轮通过。

## §6a 多设备首版验收增量

* 手机改标题，本地即时跟随。
* 远端断线期间本地写三条，远端重连补齐；允许 `isReplay=true`，按稳定身份零重复应用。环溢出与分多页恢复另按 §6e 的 MC2 门验证。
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
3. 一端断线一端写：重连 cursor 续传，回放去重后零重复应用、补齐延迟可查（既有窄门名仍为 `test_http: reconnect cursor resume zero-replay`，不据名字推断无回放帧）；真 hub 双端仍需外部联调，完整分页/重建门见 §6e 的 MC2。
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
  历史 27（现行 35，含 hello 自身））。缺失/非 int 的 `protocolVersion` 判 `-32602`
 （既有参数形）；版本失配永不判错——服务端恒报自身
  `kServerProtocolVersion=1`（单源 `code888.server.schema`，产品
  `CODE888_VERSION` 独立演进），协商是 CLIENT 的事。
* 方法表指针：以 `BuildServerSchema`（`code888.server.schema`）为准，
  本节不复制表；版本常量同源。冻结证据：`tests/server/test_loopback_freeze.lpr`
 （hello/auth/status/session-create/turn-run/cancel/state-get/approval-decide/ping
  在 UDS + TCP 回环 + HTTP `/rpc` 上的形状断言，时间戳/id 只做形状容忍），
  跑 `make test-server` 即验。
