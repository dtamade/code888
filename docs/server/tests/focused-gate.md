# focused-gate.md

> code888/server — 单元门测试（Phase 0）

## 目标

验证 [CONTRACT.md](../CONTRACT.md) 公开表面与 [ARCHITECTURE.md](../ARCHITECTURE.md) 边界：

- `StartLspServer` / `ServerCommand` / `ServerEvent` 可编译、可路由
- stdio 与非 stdio 路径可区分
- **只翻译请求为 runtime 命令**，不执行 agent 语义、不直访 git/workspace
- 握手、关闭、错误映射与依赖方向可测

## 前置条件

- 编译工具链可用（FPC / 项目约定）
- `runtime` / `protocol` 桩可用（Submit 命令、假 Event）
- 测试隔离：不启真实 VSCode、不绑特权端口、不访问真实 git
- 已读 CONTRACT 全文与 ARCHITECTURE §5–§7

---

## 1. 编译测试

**TC-COMPILE-001**：server 模块独立编译

| 输入 | 预期 |
|------|------|
| 编译 `code888.server.*` | 成功；无强制链接 workspace/git 实现 |

**TC-COMPILE-002**：公开类型符号

| 输入 | 预期 |
|------|------|
| 引用 `ServerCommand`、`ServerEvent`、`StartLspServer` | 均可解析；字段与 CONTRACT 一致 |

**TC-COMPILE-003**：无上层业务 uses 泄漏

| 输入 | 预期 |
|------|------|
| 静态检查 `uses` | 无 `code888.workspace` / `tools` / `hooks` 业务 unit 作为必选依赖 |

**TC-COMPILE-004**：允许依赖存在

| 输入 | 预期 |
|------|------|
| 依赖图 | 允许 `protocol`、`runtime`（及 core json/process）；与 module-registry 一致 |

---

## 2. 核心功能测试

**TC-FUNC-001**：`StartLspServer(True)` 进入 stdio 路径

| 输入 | 预期 |
|------|------|
| `StartLspServer(True)` + 桩传输 | 打开 stdin/stdout 路径；不监听 TCP |

**TC-FUNC-002**：`StartLspServer(False)` 进入非 stdio 路径

| 输入 | 预期 |
|------|------|
| `StartLspServer(False)` + 桩 | 走 socket/listen 分支（端口由配置/参数桩提供） |

**TC-FUNC-003**：构造 `ServerCommand`

| 输入 | 预期 |
|------|------|
| `method='initialize'`, `params={}` | 记录合法；可交给路由 |

**TC-FUNC-004**：构造 `ServerEvent`

| 输入 | 预期 |
|------|------|
| `notification='code888/progress'`, `params` 含百分比 | 可序列化为 JSON-RPC notification 形状 |

**TC-FUNC-005**：method 路由到 runtime 桩

| 输入 | 预期 |
|------|------|
| 入站业务 method | 产生恰好一次 `ServerCommand` 投递；runtime 桩被调用 |

**TC-FUNC-006**：runtime 事件包装为 `ServerEvent`

| 输入 | 预期 |
|------|------|
| 桩推送进度事实 | server 发出对应 notification；不改写事实语义 |

**TC-FUNC-007**：initialize → initialized 握手

| 输入 | 预期 |
|------|------|
| 标准握手序列 | 进入 Ready；此前业务 method 被拒绝或排队策略符合 ARCH |

**TC-FUNC-008**：shutdown + exit 有序关闭

| 输入 | 预期 |
|------|------|
| `shutdown` 后 `exit` | 停止接受新业务；传输关闭；无悬挂桩调用 |

**TC-FUNC-009**：cli 委托入口兼容

| 输入 | 预期 |
|------|------|
| 模拟 `DispatchServerLsp(--stdio)` | 最终调用 `StartLspServer(True)` |

**TC-FUNC-010**：静态 schema 覆盖已分发方法（B185）

| 输入 | 预期 |
|------|------|
| `BuildServerSchema` 输出全文 | 含全部 11 个 agent 分发方法（含 `code888/session/load` + fork 参数 `beforeMessageId`；实现前 load 缺行，客户端代码生成失真；`pain-red.log` 方法集 diff 取证） |

---

## 3. 边界测试

**TC-EDGE-001**：未知 method

| 输入 | 预期 |
|------|------|
| `method='code888/noSuchMethod'` | JSON-RPC method not found（或项目约定错误码）；不崩溃；不调用 agent 业务桩 |

**TC-EDGE-002**：非法 JSON 帧

| 输入 | 预期 |
|------|------|
| 截断/非 JSON 输入 | 错误响应或断开；进程不未定义行为 |

**TC-EDGE-003**：`params` 为 null / 缺省

| 输入 | 预期 |
|------|------|
| `params=null` | 可表示；handler 返回合法错误或默认，不 AV |

**TC-EDGE-004**：超大 params（模拟）

| 输入 | 预期 |
|------|------|
| 很大的 JSONValue | 可拒绝或流式限制；server 不在本地执行 agent |

**TC-EDGE-005**：Ready 前业务请求

| 输入 | 预期 |
|------|------|
| 未 initialized 即发业务 method | 按 LSP 约定拒绝；不投递 RunTurn 语义 |

**TC-EDGE-006**：重复 `shutdown`

| 输入 | 预期 |
|------|------|
| 连续两次 shutdown | 幂等或第二次合法错误；不崩溃 |

**TC-EDGE-007**：多通知连发

| 输入 | 预期 |
|------|------|
| 连续 N 个 `ServerEvent` | 顺序保留（FIFO）；不丢不重排（与会话事件有序对齐） |

**TC-EDGE-008**：列表 64 硬钳位（`CODE888_SERVER_LIST_LIMIT`）

| 输入 | 预期 |
|------|------|
| `code888/state/get` 无 `sessionId`（列表分支，不读 `cursor`/`limit`） | `sessions` 至多 64 行；`FEntries` 只追加先创先排，留前 64（最旧在内）+ 磁盘补位即停；游标分页另刀（见 CONTRACT 分页节）；门测 `TestListMergeConvergence`（磁盘 + 内存收敛） |

---

## 4. 错误 / 不变量 / 依赖

### 4.1 错误契约

**TC-ERR-001**：runtime 失败映射为 JSON-RPC error

| 输入 | 预期 |
|------|------|
| runtime 桩返回失败 | 客户端收到 error；message 可读；无密钥明文 |

**TC-ERR-002**：传输层读写失败

| 输入 | 预期 |
|------|------|
| 桩模拟 broken pipe | 进入 Failed/Exited；资源释放 |

**TC-ERR-003**：握手参数非法

| 输入 | 预期 |
|------|------|
| `initialize` 缺必需字段 | 错误响应；不进入 Ready |

### 4.2 不变量

**TC-INV-001**：不执行 agent 语义

| 验证方式 | 预期 |
|----------|------|
| 符号/源审 + 桩计数 | server 无 `ExecuteTool`、无直接 `AppendMessage`、无 git API |

**TC-INV-002**：不直访 workspace

| 验证方式 | 预期 |
|----------|------|
| uses / 调用图 | 无 workspace command 直发；仅经 runtime |

**TC-INV-003**：不持有会话真相源

| 输入 | 预期 |
|------|------|
| 投递命令后改 session 桩 | server 无第二份 messages 权威拷贝被当作写路径 |

**TC-INV-004**：事件只含事实

| 输入 | 预期 |
|------|------|
| `ServerEvent.params` | 无可调用句柄；纯 JSON 数据 |

**TC-INV-005**：stdio 标志语义

| 输入 | 预期 |
|------|------|
| `stdio` True/False | 传输分支正确；与 cli 透传一致 |

### 4.3 依赖约束

**TC-DEP-001**：允许 protocol + runtime

| 验证方式 | 预期 |
|----------|------|
| module-registry + uses | 与注册表一致 |

**TC-DEP-002**：禁止 tools/hooks 业务依赖

| 验证方式 | 预期 |
|----------|------|
| 代码审查 | 无直接工具执行/钩子引擎 |

**TC-DEP-003**：core 仅通用 I/O

| 验证方式 | 预期 |
|----------|------|
| 代码审查 | 可用 json/process/socket；不引入 agent 概念下沉 |

**TC-DEP-004**：反哺边界抽检

| 验证方式 | 预期 |
|----------|------|
| 设计审查 | 纯帧编解码若通用应候选 nextpas.core，而非扩张 server 业务 |

**TC-DEP-005**：L1 只读面服务端冻结（D-UDS-L1，2026-10-04）

| 验证方式 | 预期 |
|----------|------|
| 契约审查 | `state/get` 摘要形权威不扩全量方法；`event/subscribe` 声明语义；后刀生产者以 `TODO(L1-next)` 标记；TUI 侧 daemon-backed 接线复用本层 UDS 具柄 |

---

## 测试矩阵

| 测试类别 | 用例 ID 前缀 | 用例数 | 优先级 |
|----------|--------------|--------|--------|
| 编译测试 | TC-COMPILE | 4 | P0 |
| 核心功能 | TC-FUNC | 10 | P0 |
| 边界测试 | TC-EDGE | 7 | P1 |
| 错误契约 | TC-ERR | 3 | P0 |
| 不变量 | TC-INV | 5 | P0 |
| 依赖约束 | TC-DEP | 4 | P1 |
| 多会话并发 | TC-MS | 9 | P0 |
| **合计** | — | **42** | — |

> **R710 未知会话文案单源（2026-10-15）**：`test_agent` 138→139（+1 `unknown session text single-source`：纯面全串钉住 + 真路等值；首跑即绿；wire 零变）。
>
> **R713 满表文案单源（2026-10-15）**：`test_agent` 139→140（+1 `session table full single-source`：纯面全串钉住；真路需 4096 真会话故只钉纯面；首跑即绿；wire 零变）。
>
> **R714 缺 sessionId 文案单源（2026-10-15）**：`test_agent` 140→141（+1 `sessionId required single-source`：纯面全串钉住 + 真路等值；首跑即绿；wire 零变）。
>
> **R821 JSON-RPC 版本文面单源（2026-10-16）**：`test_rpc` 23→24（+1 `R821 jsonrpc-version single-source`：常量全串钉住 + 编码成帧含入 + 自产自收 round-trip 接受 + 异版 `1.0` 拒收 + 错误文面含入；failing-first 红转绿；wire 零变）。
>
> **R822 缺 sessionId 拒收文面单源（2026-10-16）**：`test_daemon` 81→82（+1 `R822 prime sessionId required single-source`：常量全串钉住 + TCP/UDS 双通道真 listener 预取腿坏 JSON/空 id 双失败模式同码同文（通道对称漂移即红）；failing-first 红转绿；wire 零变）。
>
> **R829 无响应文面单源（2026-10-16）**：`test_daemon` 82→83（+1 `R829 no response text single-source`：双通道常量全串钉住 + 两通道真 listener 8 腿逐腿真路（rpc / 预取 load / 预取主请求 / analyze 双阶段；夹具两态「读一帧即关」「读一帧回 `result {}` 再读一帧即关」——关闭恒在客户端帧落地之后，写-先-关 EPIPE 竞态在夹具层消除）；复跑零 flake；failing-first 红转绿（10 unknown identifier）；wire 零变）。
>
> **口径注记**：合计 42 = 本门测**规范用例数**（设计态）；实现态执行 = `make test-server` 6 个二进制套件（2026-10-17 合流树 `grep -c T.Test(` 复验：test_rpc 24 / test_transport 13 / test_agent 143 / test_daemon 84 / test_superset 13；2026-10-17 合流树实跑 24/0/0 + 13/0/0 + 143/0/0 + 84/0/0 + 13/0/0 + test_http 87/0/6（87+6=93 注册对齐），见 round-835-merged-suites.log；2026-10-16 `grep -c T.Test(` 复验 24/13/141/83/13 + 实跑 24/0/0 + 13/0/0 + 141/0/0 + 83/0/0 + 13/0/0 + test_http 86/0/6（86+6=92 注册对齐），见 round-834-accept-testfull.log；2026-10-15 旧值 23/13/138/81/13；2026-10-15 实跑 23/0/0 + 13/0/0 + 138/0/0 + 81/0/0 + 13/0/0，见 round-58-verify.log；2026-10-15 长间隔复跑 `build/bin/test_agent` 138/0/0（R86 round-86-verify.log）；（2026-10-09 旧值 18/13/127/79/12；+1 presence 72；126/75 为 R-T1 时点值，Wave 1–4 新增 shed 同形断言/budget nil/orphan end/synth/tap 各 1 后现行；daemon 组成含 M14-L5-② LAN 6（63 基线内含 L2-A 3：uds turn run + analyze via daemon + hard-error no fallback）+ T-X2 产品拨号 4 + D2 2 + 关停/门表/K66 增量，明细以注册段为准） / test_http T.Test 行 93（2026-10-17 合流树复验；现行 93=87 通过 + 6 门控跳过；旧 89 注册=83 常驻通过 + 6 门控跳过系 R-T1 后时点快照；通过/跳过拆分以 `make test-server` 实测为准；旧 83=77+6 系 R-T1 时点组成快照，Wave 新增 R-G22 信封 tap×2 + R-G28 synth×3 + U-T1 tap 缝已在注册段内，缺席 Skip 仍 6 项不变）（78 基线（S1–S4 peer matrix 常驻；gated ②在场 78 通过 + 5 跳过）+ H-series +12 + M14-L5-③ +3 纯面/矩阵 + M14-L5-⑤ +6 + N-T4/N-T4b +2 + U-T1/U-T3 +4（response tap inbound seam + app code verdict + response admitted + hub transport effective single-source；gated ①本地配对不占新注册）+ H-T2d +1（relay link config heartbeat honored）；6 跳过系 `CODE888_TEST_*` 缺席项；重绑失败条件分支显式 Skip 时 67+7，down 段已断言）；H-series 门闩跟进后 test_loop 86（2026-10-15 `grep -c T.Test(` 实测；68 为门闩跟进时点值，其后 P2-36/37 跟随队列 + P2-67/69 桥 + P2-88 断点前缀 + P2-150 跟随硬错等增量后现行，明细以注册段为准）；历史 trail：test_agent 57→77 系 E4 后实测、+1 系 C5 TC-MS-008a 后实测 78；test_daemon 21→23 系 C1 后实测 +1 系 C2 TC-MS-004 后实测 +3 系 C3 TC-MS-005/006+边界后实测 +1 系 C4 TC-MS-007 后实测 +1 系 C5 TC-MS-008 后实测 +1 系 C6 TC-MS-009 后实测 30；其余增量系 H-series/R-series/L5/D3/S2/approval 关停有界深化；条目数见 ROADMAP §8）。两者不混算。
>
> **M14-L5-④增量（2026-10-08，R-T1–R-T4 硬化，零行为）**：纯面加 end-slot 稳定断言（高 attempt 同值守 60s 封顶）+ stitch 加 outbox 回零与 liveness 近活可观测 + gated-4 加重启前后 `RelayLinkStatKey` 一致断言；阈值零改，开关/Skip 不变。2026-10-08 对 core 主线 `d26799188d`（`WsAppendChunk` 去 `inline` 已合流，`NEXTPAS_CORE.pin` 已跟进）默认共享检出实测全绿：`make test-server` 6 套件 `18/0/0 + 13/0/0 + 125/0/0 + 69/0/0 + 12/0/0 + 72/0/6`（另 `test-config` 64/0/0），`MAKE_EXIT=0`（8 旧 websocket 桩失败逐名转绿，根因为 core 侧 `inline` 误编译致握手 400，非本仓 relay/dial/link 代码问题；合流后含 N-T4、quic matrix、N-T4b 各 +1）。
>
> **gated5 toward-DoD 规模映射冻结**：`CODE888_TEST_TENANT_SCALE` 为每线程轮数（缺省 32，上限 500）；4 线程偶 scale-a / 奇 scale-b contention 锤计数层（总量精确 + 双键互不串扰 + 审计 2:1:1 混合）+ 双租户同 cursor 真 Handle 去重隔离；线程×轮数为计数层并发证据，§13.1⑤ 的 2 租户×128 真桶并发（A 超限 B 100% + 租户级等式）随 hub 租户桶就位重入；缺席记 Skip，默认门零加时。
>
> **M14-L5-⑤ F-series 口径冻结（2026-10-08，打磨单源见 `docs/remediation.md` F-series 章）**：42 规范 = 设计态规范用例数，83 注册（77 通过 + 6 门控跳过）= 该冻结时点实现态执行注册数（=82 + H-T2d heartbeat honored 1；含 N-T4 与 quic matrix 各 +1 及 U-T1/U-T3 +4；现行 93 注册（2026-10-17 合流树实跑 87 通过 + 6 跳过，见 round-835-merged-suites.log）见本节口径注记 R77/R78），两者不混算（G-series 时点限定：本段 83 注册为 F-series 时点快照，现行以口径注记 + `make test-server` 实测为准，数字不改写历史。）（历史 trail `39/50/62/68` 为时点快照，实测以 `make test-server` 为准）；gated5 hammer 的 isReplay 总量精确记 `('local','')` 聚合键，分租户 contention 由 e2e 段 `('local',scale-a/b)` 各 1 断言，总量精确不等同分租户 contention；审计 2:1:1 为发射配比（每 4 轮），残留构成受 `min(累计,256)` 环截断约束。
>
> **M14-L5-⑥增量（2026-10-08，N-series daemon shed 记数接线）**：`test_http` +1 常驻 `daemon shed recorded (N-T4)`（强制 `TurnWaitShedLocked` 真路径直驱：`('local', tenant)` 统计 + `rakShed` 审计各 +1，映射 route；cap 值不动）+1 常驻 `daemon fast shed recorded (N-T4b)`（第二臂 `TurnFastSubmitRefused` 真路径直驱：非空租户 `('local', tenant)` 统计 + `rakShed` 审计各 +1，Submitted 零动、在飞归零、-32002 retryable；租户释放前快照防 UAF；`RelayNormalizeTenant` 单源归一保留；cap 值不动）；78 注册 = 72 通过 + 6 门控跳过（gated ②在场 73 + 5）；其后 U-T1/U-T3 +4（response tap inbound seam + app code verdict + response admitted + hub transport effective single-source）+ H-T2d +1（relay link config heartbeat honored），83 注册 = 77 通过 + 6 门控跳过（以上均为时点值；现行 92 注册见本节口径注记；条目数见 ROADMAP §8）。

>
>
> **M14-L5-②增量（2026-10-07 LAN 入站形态；2026-10-08 T-X2/T-X5/T-X6 单源收敛）**：`test_daemon` +6（`lan bind loopback serves` / `lan bind wildcard serves` / `lan bind open segment serves`（空 token 段通配绑定照常放行，与 `ServeAcceptTask` 口径一致；具 token 鉴权门由既有 `auth gate over tcp` 覆盖） / `lan bind queue accumulates` S1 / `lan bind approval race first wins` S2 / `lan bind reconnect zero replay` S3；C10 加 LAN 批次，`CODE888_TEST_LAN_IP` 缺席时单回环轮零加时）+ T-X2 产品拨号 4（`tcp channel state list via product dial` / `tcp channel refused is explicit` / `tcp channel snapshot via product dial` / `tcp channel wrong token is explicit`，真 listener 经 `server.tcprpc` 直拨）；`test_phase1` +4（`lan bind class` / `lan dial host` / `lan non-loopback parity` / doctor 第 7 行 `lan tcp probe` 只报不拦）+ T-X2 纯面 2（`tcp endpoint options` / `state options tcp`）；`cli.support` doctor 6→7 行（`hub/exec limits` 文案零变）；`test_http` gated ②升级为 `tcp://host:port` 直拨 + `CODE888_TEST_CROSS_HOST_TOKEN` 鉴权后双连接 S1/S2（4 turn 串行收发 messages=8 / `-32602 approval-superseded`）+ 真断开重连 S3（缺席 Skip 口径不变）+ S4 由 `e2e/cross_host_flood.py`（TIER=160 与 C10 同源）同端点覆盖；`test_http` +1 常驻 peer matrix（S1–S4 全 gate 内证据；计数以 `make test-server` 实测为准，时点值见 ROADMAP §8）；gated ② S1 串行收发 + 排空 60s 有界 + run id（pid×tick）唯一防复用远端 home 撞 stale 快照；现行单源见 remediation X 章。
>
> **M14-L5-① 增量（2026-10-07，H-series 真 hub 双端接线；2026-10-08 U-T1/U-T3 接线）**：`backoff should reset`（接受证明四象限）/ `liveness should reap`（驱逐转调四边）/ `outbox bounded`（128 满 shed 不丢旧 + FIFO + 回补 + 超限拒）/ `outbox forward gate`（不可重放永拒 + tenant-relay shed 形）/ `cursor window`（头单源 + 32 窗超界 shed + ack 截断）/ `first verdict`（鉴权拒/正常关/网络错三分）/ `link wiring`（复位消费 + outbox 记数 + cursor 组头 + 零残留）/ `auth audit kind`（kind 复用不断言新 kind）/ `enqueue gate`（三门内执行 + 零残留 + 满 shed 记数审计）/ `drain ack`（FIFO + 记窗 + ack + 回补）/ `liveness reap link`（零帧闲桩到期拆环重拨）/ `verdict wiring`（伪帧直驱三分 + 闩）/ U-T1 `response tap inbound seam`（响应准入无方法门 + shipped `RelayLinkDeliverInbound` 伪帧直驱（文本/二进制到达、关闭帧不交、缺席/异常消费者即 False）+ 缺席旧保活 + Stop 清槽）/ U-T1 `app code verdict`（-32000 记 route + 不复位 + 传输三分）/ U-T1 `response admitted`（64KiB 唯一拒因）/ U-T3 `hub transport effective single-source`（link 薄转调 config 单源）；gated ①本地配对不占新注册（toward-DoD 同形断言在 gated 用例内）。83 注册 = 77 通过 + 6 门控跳过（以上均为 2026-10-08 时点值；现行 92 注册见本节口径注记；=82 + H-T2d heartbeat honored 1；78 基线（含 N-T4b）+ 上列 4 件；实测以 `make test-server` 为准）。
>
> **M14-L3 增量（2026-10-05，server.agent/daemon 队列仲裁面；H-series 跟进 2026-10-07：`gate ticket guard` 票号守卫直驱 / `state fast path stale` 快路径 + stale 标记 / `queue tail frame` 释放尾位帧 / `gate patrol release` 巡检止血 / L2 同 home 重建断言 / kill 在飞取消标记与排队丢弃分支判定 / `presence title truncate 72`（`test_superset`）；`test_agent` 120→124，`test_superset` 11→12）**：`queue fields snapshot`（单快照 queue/cancel 加性字段）/ `queue fields plus queued cancel`（占门 + 排队位锁步 + cancel 摘除 + cancelled 跳过）/ `cross-server cancel interrupt`（共享门表广播打断对端 Rt + 两端 cancelled）/ `approval clear session`（注册表按会话清理直驱；会话 append-only 无在带删除调用，清理在 daemon 收尾释表，见 CONTRACT §9.4）/ `replay fallback fail-open`（非 rm 行位重跑 + 记数）/ `gate broadcast rendezvous`（登记/广播/注销）/ `gate hold timeout forced`（纯判定 + 强制放行）/ `kill reload same home`（WAL 回放 + 排队丢弃 + 去重仍成立）/ `list merge convergence`（磁盘 + 内存两行 + 首条单源）；daemon 侧 L3c 双端 cancelled 断言收紧 + L3q queue wire 断言。
>
> **M14-L4 指针（bench 三口径，门真相见 `scripts/bench-check.sh` THR 表 + `benchmarks/tui/bench_tui.lpr:96-103` t18b 常量；本节只指用例名，不复制语义；上表 42 规范数不变）**：`turn.Stats.snapshot` / `turn.Gate.acquire-release` / `turn.Retry.always-fail` / `turn.Feeder.live-read` / `turn.AsyncPending.snapshot` / `reactor.Pool.peak-workers` / `sched.ExecAdmit.mult` / tui 29 项 + t18b 三门（`Delta.append-10k` / `Render.viewport-200r` / `SessionExport.markdown-10k`）。新人按本指针 → `docs/tui/PERFORMANCE.md` §4.1/§4.1b → `benchmarks/*/*.lpr` 行号 2 跳可达。

> **M14-L5 指针（传输档/quic，语义单源见 CONTRACT §9.4 出站 link 行与 bridge §4.2；本节只指用例名，不复制语义；上表 42 规范数不变；实现态 test_http 83 注册 = 77 通过 + 6 门控跳过（2026-10-08 时点值；现行 93 注册（2026-10-17 合流树实跑 87 通过 + 6 跳过，见 round-835-merged-suites.log）见本节口径注记；=82 + H-T2d heartbeat honored 1；历史 78=72+6 为 N-T4b 时点值），计数以 `make test-server` 实测为准）**：`relay transport gate (L5)`（P0-2 已退役，现为 config `HubTransportEffective` 生效值直断） / `relay transport three-way (L-TB)`（P0-2 已退役，现为两向） / `quic facade available single-source (M14-L5-3)`（P0-2 已删除注册） / `relay quic baseline frozen (M14-L5-3)` / `relay quic effective matrix (M14-L5-3)` / `reentry quic facade (gated 3)`（`CODE888_TEST_QUIC_FACADE` 缺席 Skip）。新人按本指针 → CONTRACT §9.4 → `tests/server/test_http.lpr` 行号 2 跳可达。
> **X8 指针（2026-10-14，A-X8-1/A-X8-8 口径）**：A 分支重入三选一可量门（pool 锁开放评审 / 同路由复用命中差值 + `PoolHit` + entry-relative 门测 / bench 握手热点，见 bridge §6.11 X8 判据句）；到达刀重建 `RelayTransportGate(quic, QuicFacadeAvailable)` 纯面（`Gate(quic,False)` 启动拒 exit 3）；`/event` SSE 写端 B 冻结（2026-10-14 落定：单帧 `server.connected` 即 Close 保持，订阅循环 + 白名单过滤 + 心跳/onActivity 列后继待 X8-T10 帧上限反推后另刀；不在 `server.http` 内打补丁第二套）。
>
> **P0-2 出站移交注记（2026-10-09，link/dial 转参照行为）**：`relay.link`/`relay.dial` 留仓作**参照行为实现**（codelink 按它重写），daemon 不再启动；link 常驻断言保留（参照实现门）。传输门随出站同退役：`quic facade available single-source (M14-L5-3)` 注册删除，`relay transport gate (L5)` 退役为 config `HubTransportEffective` 生效值直断，`relay transport three-way (L-TB)` 退役为两向（schema 钳制 vs 生效落定），`reentry quic facade (gated 3)` 保留键隔离记数面；新增 `daemon never dials (P0-2)`（`CliServerDaemon` 进程内 3 断言 `=3`）。注册总数不变（-1/+1 相抵），通过/跳过数以 `make test-server` 实测为准。
### 覆盖对照（CONTRACT / ARCHITECTURE）

| 来源条款 | 覆盖用例 |
|----------|----------|
| CONTRACT §2 `ServerCommand` / `ServerEvent` | TC-COMPILE-002, TC-FUNC-003/004 |
| CONTRACT §3 `StartLspServer` | TC-FUNC-001/002/007/008, TC-INV-005 |
| CONTRACT §4 开发契约 / 不跨模块 | TC-COMPILE-003, TC-DEP-*, TC-INV-001/002 |
| ARCH §2 只翻译不执行 | TC-FUNC-005, TC-INV-001, TC-ERR-001 |
| ARCH §4 数据流 / 握手时序 | TC-FUNC-007/008, TC-EDGE-005 |
| ARCH §5 邻模块交界 | TC-FUNC-009, TC-DEP-001..003 |
| ARCH §6 生命周期状态 | TC-FUNC-007/008, TC-EDGE-006, TC-ERR-002 |
| ARCH §7 不变量 | TC-INV-001..005, TC-EDGE-007 |
| design-conventions VSCode/LSP | TC-FUNC-001/009, TC-INV-005 |
| **D24** stdio+daemon 契约；多 Session 池+sessionId；code888/* | TC-FUNC-001/002/007..009, TC-INV-*, TC-EDGE 多会话 |
| **D21/D23** load 不存在 / Cancel 不删树 | TC-ERR / TC-INV 相关 |
| 草案 §9 E4 多会话并发（server gate × sched 门组合） | TC-MS-001（test_agent：4 会话 × 2 turn 真并发；首 turn 并行进入 + 次 turn 等待 + 释放后完成 + 峰值≤8 + 排空零残留） |
| 草案 §10 C1 连接层固定池 | TC-MS-002/003（test_daemon：真实 Accept 循环多连接 + 上限注入边界面） |
| 草案 §10 C2 poller 就绪 Accept | TC-MS-004（test_daemon：突发 16 连接走 poller 路径全服务 + shutdown 排空） |
| 草案 §10 C3 accept 背压 | TC-MS-005/006（test_daemon：D37 占满 shed + MaxConns 超限关闭 + 注入边界） |
| 草案 §10 C4 按连接读写就绪 | TC-MS-007（test_daemon：8 空闲 + 4 活跃突发全服务 + worker 上界稳定 + 关停排空） |
| 草案 §10 C5 帧归属/顺序/生命周期 | TC-MS-008（test_daemon：同连接单次 write 拼包连发 8 帧，响应顺序=发送顺序）+ TC-MS-008a（test_agent：FreeDeferred 非阻塞 + 最后退出者释放） |
| 草案 §10 C6 turn 执行池分离 | TC-MS-009（test_daemon：两池各 2 + 慢 fake，turn 占满 turn 池时控制请求仍 <250ms） |

### 多会话并发门测（tests/server/test_agent.lpr，E4）

| 用例 | 断言 |
|------|------|
| TC-MS-001 combo | 同会话串行（server gate FIFO：次 turn 见首 turn 释放标志）+ 跨会话并行（4 首 turn 同时进入 provider）+ 全局峰值 ≤ agent 帽 8 + 结束排空零残留 |
| TC-MS-002 conn pool bounded | 真实 Accept 循环 + 固定上限池：3 连接并发 create 全完成；shutdown 后循环排空退出 |
| TC-MS-003 conn pool cap edges | 负值归零；显式上限可持；零恢复自适应 |
| TC-MS-004 accept burst 16 drained | 真实 Accept 循环（poller 就绪路径）+ 固定上限池：16 连接并发 create 全完成；shutdown 后循环排空退出 |
| TC-MS-005 accept sched shedding | D37 全局占满后新连接 shed（服务端关闭，客户端 EOF；计数 +1）；释放后恢复服务 |
| TC-MS-006 accept MaxConns cap | 上限 3（2 业务 + 1 关停位）下第 3 个业务连接超限关闭（计数 +1）；关全业务端后 shutdown 关停排空 |
| TC-MS-007 reactor idle+active | 8 空闲连接只建连不发请求（reactor 注册多 fd，零 worker 占用）+ 4 活跃并发 create 全完成；活跃期 `StartedWorkerCount` ≤上限 8 + `ConnReactorFrames` ≥4；关全连接后 shutdown 排空（响应经出站泵刷出） |
| TC-MS-008 同连接 FIFO 保序 | 单连接单次 write 拼包连发 8 帧（id 奇=session/create 走磁盘重、id 偶=未知方法 -32601 纯 CPU 快），drain FIFO 逐帧分发 → 收齐 8 个 result/error 且**到达 id 顺序 = 发送顺序 1..8**（修复前每帧一任务并发，未知方法先完成 → 乱序） |
| TC-MS-008a 延迟释放非阻塞 | `TAgentServer` 有在飞（`RetainInFlight`）时 `FreeDeferred` 立即返回且不释放；最后一个 `ReleaseInFlight` 触发实际析构（`AgentServerFreedCount` +1）——reactor 摘除连接绝不等在飞 turn（否则冻住 epoll 循环） |
| TC-MS-009 长 turn 不饿死读帧 + turn 埋点 | dispatch/turn 两池各设 2 + 慢 fake 400ms/turn；A/B 各异步发起慢 turn 占满 turn 池，此时 C 的 `session/create` 仍须 <250ms 返回（回退单池实测挂死——长 turn 占满唯一池，读帧排队致死锁）；turn 跑完后 `TurnStats` delta 断言提交/完成各 ≥2、延迟峰值 ≥400ms、队列深度归零（C7 埋点被记录） |
| TC-IDECAPS-001 IDE 能力声明镜像回执表（P2-1，P3-bpui2 起九 True 一 False） | `IdeCapsSupported` 九 True（run/plan/toolStream/question/checkpoint/background/changeSet/terminal/breakpoint 逐次确认闭环）一 False（cost 不支持）；回执表代码单源 |
| TC-BPUI1-001 breakpoint manage RPC（P3-bpui1） | 设/列/清/覆盖/缺参/未知会话/幂等清；key 服务端 `MakeApprovalKey` 精确回显；客户端禁重序列化 |
| TC-BPUI1-002 breakpoint shared+busy（P3-bpui1） | 跨连接共享表立见；占席时 set/clear 具名 busy（list 放行）；64 封顶 shed；同 Id 覆盖不触顶 |
| TC-BPUI2-001 breakpoint pending pure（P3-bpui2） | 在飞命中纯面：push 首赢 join/空参拒 + 首决/后到 superseded 附首决/poll 一次性消费/expire 幂等 + superseded/expired wire data 单源（码值逐字节冻结，retryable 恒 false） |
| TC-BPUI2-002 breakpoint per-hit confirm（P3-bpui2） | turn 命中阻塞→decide 首决批准→放行执行；批放行不写 store（重跑同 key 仍命中）；deny 即具名暂停（与 user denied 区分）；迟到/从未命中 expired；缺参/未知会话 -32602 |
| TC-BPUI2-003 breakpoint decide while gate held（P3-bpui2） | decide 不过 gate：A 端 turn 持门等决中，B 端跟随 decide 首决即放行；双决竞态后到 superseded 或已消费 expired 二者之一 |
| TC-BPUI2-004 breakpoint timeout expired（P3-bpui2） | 等待上限到即超时暂停 fail-closed 并摘除；迟到 decide 见 expired；断点仍在表，重跑同 key 仍命中重问（deny 本次阻断不断点失活） |

---

本文件作为 server 模块的 focused gate 测试规范。所有 P0 用例必须通过后方可进入下一阶段。
