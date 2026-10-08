# R3 多租户 Hub 中继 — 实现 Plan（A 修订版）

> 旧口径冻结备查：本文件 L0–L4 口径冻结于 2026-10-01，现行排期以 `codeServer888.md` §12（L0–L6）与 ROADMAP §4 为准；R3-spec 最小闭环 DONE 不等价 codeServer888 L3–L5（差集见 codeServer888 §12 L3）。

日期：2026-09-30
上游：`docs/superpowers/specs/2026-09-30-r3-hub-relay-design.md`（冻结七节）+ ROADMAP Phase 8/M14 R3（单源）
原则：一次一模块（`resume` → `relay` → `web` → hub 侧），core 缺口只走 worktree 反哺，IO 只走 poller/reactor，TDD 红绿，门测 + live e2e 双收敛

## DAG 分层（同层可并行，跨层串行）

### L0 CONTRACT 冻结（docs only，可并行三路）

- L0a hub CONTRACT 增量：ALPN（`h2,http/1.1`）/双 listener（TCP 443 + UDP 443 后继）、`Origin:null` 拒、WebTransport 回退预算（`streamFailures` 3 次）、按租户分桶参数（容量 64 + refill 32/s）、审计落 hub DB + 保留期 90d、PWA 线序方法映射（`hub.pair.claim` → `hub.device.bind` → `session/create` → `turn/run` → `code888/event approve`，schema r3v1）、票据三件（TTL 600s、每次路由查撤销表、轮换双窗口 300s）、配对码（TTL 300s，一次性）
  - 验收：`make docs-check` 绿；术语与 R3 spec 一致；无实现改动
- L0b server CONTRACT 增量：`(tenant,sessionId)` 路由键改造链点名（`code888.session` cursor 索引面；`code888.server.agent/gate` 路由键 + 去重 + 串行 + 三分码）、cursor 索引面、去重归属、`-32602` 三分 `data.code: absent/forbidden/readonly`、跟随门先于查找、设备票据校验面（TTL 600s + 每次路由查撤销 + 轮换窗口 300s）
  - 验收：`make docs-check` 绿；与 server ARCH §5/§7 无冲突（hub 不存真相源）
- L0c registry + bridge 登记：`resume`/`relay` 新面只登记公开 facade，不登记实现细节
  - 验收：`make check-modules` PASS

并行度：3（纯 docs，零代码交叉）

### L1a `resume` 刀（`code888.session` 单模块，串行）

- 实现：`events.jsonl` cursor 索引（append-only 不变）
- 门测：索引命中/缺席；变异去索引即红
- 验收：`make test-session` 全绿；`make check-modules` PASS

### L1b `resume` 刀（`code888.server` 单模块，串行，依赖 L1a）

- 实现：`isReplay` 去重 + `TSessionGateTable` 串行保持 + `-32602` 三分（`absent/forbidden/readonly`）+ 跟随门先于查找
- 门测：`tests/server/test_resume.lpr`（或既有套件扩面）：续传去重、跨连接串行、三分码、跟随门顺序
- TDD：先红（断言新码/新面）→ 绿 → 回归
- 验收：`make test-server` 全绿；`make check-modules` PASS；负例（去去重即红）

> SUPERSEDED by P0-2（2026-10-09）：本节出站自持口径退役，出站 WSS 持有主体移交 codelink888，daemon 只接回环不再拨号；下文冻结备查，不改。
### L2 `relay` 刀（`code888.server` 单模块，串行，依赖 L1b）

- 实现：开发机出站 WSS 常驻（1s 指数到 60s + jitter，15s 心跳；空闲驱逐窗内有心跳即续命）+ 租户绑定（透传票据校验：TTL 600s + 每次路由查撤销 + 轮换双窗口 300s；存储面归 L3b-hub hub DB，本刀只验透传票据）
- 禁止：出站 client 直写 RTL、QUIC-UDP 直连（QUIC 列后继，不进本刀）
- 门测：`tests/server/test_relay.lpr`（或扩面）：签发轮换撤销一轮、过期票据拒绝、越租拒绝、双窗口 300s 不断链、断线重连退避、心跳续命语义
- 验收：`make test-server` 全绿；`make check-modules` + `make check-core-pin` PASS；live 前置（本地回环 WSS 直通一轮）

### L3a `web` PWA 线序（`code888.server.web` 单模块，依赖 L1b/L2，串行首发）

- 实现：配对认领（配对码 TTL 300s 一次性）→ 票据绑定（TTL 600s）→ 会话 → 审批（tool confirm 面）；补 `server.web` 最小壳（icons、`sw.js`、审批两钮之外的线序）；schema r3v1 只加字段
- 门测：配对认领一轮、PWA 安装启动、弱网重连（能用文件工具断言的先断言，真机/PWA 安装留 live）
- 验收：`make test-server` 全绿；`make docs-check` 绿

### L3b-hub 按租户限流审计（`codehub888` 单模块，依赖 L2，与 L3a 并行）

- 实现：按租户分桶（容量 64 + refill 32/s）+ 超限 `-32002` 带 `retryable:true` + 审计落 hub DB 四类 + 保留 90d
- 门测：洪泛按租户隔离（2 租户 × 128 并发，A 超限时 B 成功率 100%）
- 验收：门测绿；保留期有数

### L3b-server 可观测接线（`code888.server` 单模块，依赖 L3b-hub，串行在 L3b-hub 后）

- 实现：按租户送达等式（每租户 `Enqueued = Flushed + DropClosed + PumpLost + SlowDrop + DetachLost`）+ 租户级 `TurnStats`/`PoolPending` 暴露 + SHUT 阶段机顺序
- 门测：送达等式按租户成立
- 验收：门测绿；等式可算

L3 顺序：L3a 与 L3b-hub 可并行（不同仓零交叉）；L3b-server 串行在 L3b-hub 后；若单人执行则 L3a → L3b-hub → L3b-server

> SUPERSEDED by P0-2（2026-10-09）：本节出站收敛口径退役，出站 WSS 持有主体移交 codelink888，daemon 只接回环不再拨号；下文冻结备查，不改。
### L4 门禁收敛（串行，依赖 L3a/L3b-server）

- 回归：`make test-server` 全绿 + `make check-modules` + `make check-core-pin` + `make docs-check` 全绿
- live e2e（真 daemon + curl，具体参数）：`CODE888_SERVER_PASSWORD="$E2E_TOKEN" build/bin/code888 server daemon --port 18923` 后台起；`curl -s localhost:18923/healthz` 期望 200 `{"status":"ok"}`；`curl -s localhost:18923/readyz` 期望 200；`curl -s -X POST localhost:18923/rpc` 无鉴权期望 `-32001`（fail-closed）；LSP+HTTP 共存由 `test_http`/`test_daemon` 绿覆盖；出站 WSS 经 hub 回连一轮（问答 + 审批）+ 断线重连续传去重按 L2 门测执行
- 见证（非门）：`make bench-quic`（负载窗 8 streams x 16384B，3 次重跑，pin 值记录）；外网失败记阻塞，不豁免
- 验收：四门全绿 + live 一轮绿；散落计划合回 ROADMAP；`git commit feat(server): …`（本轮文件先行，未提交清单见卫生节）

### P0-2 出站移交（codelink 适配轨，2026-10-09）

- 出站主体变更注记：旧 L2/L5“daemon 出站 WSS 常驻”口径退役，出站 WSS 持有主体移交 codelink888（hub 团队，dev 机侧，只转译不执行）；daemon 只接回环、不再拨号；本文件 L0–L4 口径行保持冻结备查，不改。
- 7 条接缝（书面定，hub 侧无感）：
  1. Start/Stop 归属：归 codelink；daemon 双入口删除 `RelayLinkStart/Stop`（`try ServeAcceptLoop finally RelayLinkStop` → 直调）。
  2. 配置供给：CLI 见出站请求即 fail-closed `exit 3`（`--hub-url/--hub-ticket/--tenant` 任一非空或 `hub.enabled=true`，文案指 codelink）；daemon 双入口签名保留 `AHubUrl/AHubTicket/ATenant`（facade 与测试稳定）。
  3. 门退役：出站传输门（`RelayTransportGate` exit 3）随出站同退役（daemon 不再拨号，门不可达）——`RelayTransportGate`/`QuicFacadeAvailable`/`RelayTransportEffective` 整段删除（含 R-T5 死赋值留档注记；生效逻辑归 config `HubTransportEffective` 单源）。
  4. 桶切分：`relay.stats/audit` 归属不变（link 自带桶随其测试，daemon 本地桶不动）。
  5. 租户交接：`ResolveRelayOutbound` → `GDaemonStatTenant` 保留（本地去重统计租户不变）。
  6. 转发缝冻结：`RelayLinkEnqueue/SetCursor/DeliverInbound/NoteAppCode` 等显式冻结为本地未接线（今日 daemon 零调用），IPC 化归 P1；只写文档不动代码。
  7. 可观测键口径：`LinkStatTransport` 经 config `HubTransportEffective` 单源（link 侧不再自备生效函数）；`relay.dial` 整文件可抬走，link 随行。
- 门测：新增 `daemon never dials`（`CliServerDaemon(['--hub-url', ...])` 进程内断言 `=3`，3 断言）；link 常驻断言保留（参照实现门）。
- 验收：`make test-server` + `test-config` 全绿；`make docs-check` 绿；单分支原子 commit，回滚整体 revert。

## 验证命令（收尾逐条贴证据）

```sh
make test-server
make test-session
make check-modules
make check-core-pin
make docs-check
make bench-quic
PORT=18923 E2E_TOKEN=test-token-1 CODE888_SERVER_PASSWORD="$E2E_TOKEN" build/bin/code888 server daemon --port "$PORT" &
curl -s "http://127.0.0.1:$PORT/healthz"; echo
curl -s "http://127.0.0.1:$PORT/readyz"; echo
curl -s -X POST "http://127.0.0.1:$PORT/rpc" -H 'Content-Type: application/json' -d '{"jsonrpc":"2.0","id":1,"method":"code888/control/ping","params":{}}'; echo
```

通过条件：数量（通过/失败/跳过）逐条列；失败零容忍；弱负载绿洗视为未验证（pin + 负载窗 + 重跑次数必带）

## 回滚与卫生

- 一次性草稿放 `/tmp`，不进仓；探针放 `probes/`，e2e 放 `e2e/`，单测放 `tests/`，基准放 `benchmarks/`
- 提交前 `git status` 清单明确；本 plan 范围：R3 spec、R3 plan、ROADMAP M14/R3 三处、hub CONTRACT §2-§5 首版数值（分两仓提交）
