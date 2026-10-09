# R3 多租户 Hub 中继 — 最佳形态设计（A 修订版）

> P0-2 退役注记（2026-10-09）：本文件 L0–L4 口径冻结于 2026-10-01，现行排期以 `codeServer888.md` §12 与 ROADMAP §4 codelink 行为准；“开发机 daemon 出站常驻”口径退役为历史快照，出站 WSS 持有主体移交 `codelink888`（见 `r3-hub-relay-plan.md` P0-2 节），下文冻结备查，不改。

日期：2026-09-30
状态：已确认（A 修订版冻结，待落实现 plan）
范围：`code888` 内核 + `codehub888` 薄 hub 的 R3 最小闭环；首版 WSS 闭环，QUIC 列后继
单源：ROADMAP 为唯一北极星，本 spec 为 R3 阶段设计源，CONTRACT 为接口源

## 约束（冻结）

- 底座唯一：100% `nextpas.core.*` facade，禁 FPC RTL 作 app 路径，禁 `http.impl.*` 直引，缺口只走 worktree 反哺
- IO 模型：只走高级事件驱动 poller/reactor，零常驻线程，reactor 只读、分发、泵
- 单模块推进：一次一模块，薄装配接线，`relay/resume` 另刀
- 三仓对照：只借思想，不 `uses` 对照仓
- 首版验收：多租户最小闭环（注册、接入、路由、问答、审批一轮绿）

## §1 架构总览与模块边界

```text
手机 PWA / 外部 Web
  -> hub 443（TCP: HTTPS/WSS；UDP: WebTransport/QUIC 后继）
  -> (tenant, sessionId) 路由
  -> 开发机 daemon 出站常驻（WSS 首版，QUIC 后继）
  -> 内核 runtime 唯一执行入口
```

- 内核厚 agent 语义：`server.http/auth/follow/resume/web/relay` 六单元按序落地
  - R1/R2 已落地骨架：`http/auth/follow` + `web` 最小壳（同端口嗅探 + Bearer fail-closed + 跟随 + 三页骨架）
  - PWA 线序待 L3a：`web` 配对认领 → 票据绑定 → 会话 → 审批
  - 另刀：`resume`（L1a session 刀：cursor 索引；L1b server 刀：去重 + 三分码）→ `relay`（出站常驻 + 租户绑定）
- hub 薄路由管控（`codehub888`）：注册登录、API key 签发轮换撤销、设备票据、租户路由、按租户限流、审计；不碰 runtime/session/provider，不存第二真相源
- PWA 经 hub 配对认领回自己开发机，原生壳后继只换接入层

## §2 传输形态（首版 WSS，QUIC 后继）

- 首版：开发机出站 WSS 常驻到 hub；断线 1s 起指数退避到 60s，加工 jitter；15s 心跳；心跳续命语义：空闲驱逐窗内有心跳即续命，无心跳按 H-J/H-K 帧、idle、首帧超时驱逐（plan L2 门测钉死）
- hub 443 分两套 listener：TCP 443 终结 HTTPS/WSS（ALPN 协商 `h2,http/1.1`），UDP 443 终结 WebTransport/QUIC（H3，后继）；不是单 socket（hub CONTRACT §2 同口径）
- 浏览器：优先 WebTransport，`streamFailures` 预算（3 次）内回退 WSS；回退判定写进 hub CONTRACT
- 内核侧：单端口 TCP LSP + HTTP 首字节嗅探，LSP 走既有帧循环，HTTP 走 `ServeAcceptedHttpConn` + 前缀回放；三路转交复用 poller，不 inline 跑 turn
- QUIC 后继路径：core facade 反哺 → pin 升级 → worktree 流程 → `bench_quic` 见证；首版门不含 QUIC；外网见证失败不豁免为实现问题，记阻塞
- `Origin: null` 拒绝：内核已有，hub 补齐

三仓对照：codex 出站隧道穿透采用；opencode 分租户配额采用；grok-build 单 dispatch 语义采用；厚 hub 存会话弃用

## §3 鉴权与租户（fail-closed 闭环）

- 主键：`tenant` 字符串；API key 归属租户，支持签发、轮换（双 token 窗口 **300s**，新旧并存，窗口后旧 key 拒）、撤销（即时拒）
- 设备票据：TTL **600s**，绑定租户 + 设备；签发与每次业务路由时查撤销表，过期、撤销走 fail-closed
- 存储面：hub DB（签发/轮换/撤销/票据，审计保留期 **90d**）；内核只验透传票据，不存租户库
- 内核 `server.auth`：Bearer 单源（`Authorization` 头优先，`?auth_token` 兼容回退），常量时间比较，空白视为缺失
- 码：握手失败 `-32001`；缺席/越租/只读三分 `-32602`（`data.code` 区分），跟随门先于查找，避免 `unknown session` 掩盖只读语义

测试：签发轮换撤销一轮、过期票据拒绝、越租拒绝、双窗口轮换不断链

## §4 路由与续传

- 路由键：`(tenant, sessionId)`；改造链（文件级，plan L1a/L1b/L2 逐刀）：`code888.session` 做 `events.jsonl` cursor 索引（append-only 不变）；`code888.server.agent/gate` 做路由键 + `isReplay` 去重 + `TSessionGateTable` 串行 + `-32602` 三分（`data.code: absent/forbidden/readonly`），跟随门先于查找
- 续传：`cursor` 索引归内核（`events.jsonl` 需索引改造，append-only 不变），去重归内核（`isReplay`），hub 只透传不缓存 cursor
- 串行：同会话写串行由内核 `TSessionGateTable` 保证；hub 不合并请求
- 出站帧：内核有界 Inbox + 唯一 drain 保序，跨连接并发
- 错误：缺席/越租 `-32602`；超限 `-32002` 带 `retryable:true`

测试：单租户直通一轮（问答 + 审批）；断线重连续传去重；同会话跨连接串行

## §5 PWA 接入形态

- 首版 Web/PWA 优先：手机浏览器打开即用，可安装，免商店；三页最小闭环：配对认领页、会话页、审批页
- 配对：hub 签发短期配对码（TTL **300s**，一次性），手机输入或扫码认领到自己开发机，票据绑定租户 + 设备
- 线序：配对认领 → 票据绑定 → 会话 → 审批；审批走 tool confirm 面（非 `turn/cancel` 直调）；调用线序 + 方法映射：`hub.pair.claim` → `hub.device.bind` → `session/create` → `turn/run` → `code888/event approve`；schema 版本 `r3v1`，后继只加字段
- 兼容：schema 版本化 + 兼容承诺；现 `server.web` 最小壳（icons 空、`sw.js` noop）按线序补齐；原生壳后继复用 `/rpc//ws//event`

测试：配对认领一轮、PWA 安装启动、弱网重连

## §6 限流审计可观测

- 限流：按租户分桶（容量 **64** + refill **32/s**，hub CONTRACT §4 同值），超限 `-32002` + `retryable:true`；现全局/D37 门 + 单等位队列需按租户扩展
- 审计：落 hub DB，必记签发、撤销、接入、路由四类，含租户、设备、会话、结果；保留期 **90d**
- 送达：复用 `ConnDeliveryStats` 口径，按租户定义等式（每租户 `Enqueued = Flushed + DropClosed + PumpLost + SlowDrop + DetachLost`）；turn 侧 `TurnStats` + 池 `PoolPending` 按租户暴露
- 关停：SHUT 阶段机顺序固定（等位排空 → dispatch 池 → turn 池 → 摘除 → 续跑池 → 门表释放），丢弃数可查

## §7 测试门与落地顺序

首版门（多租户最小闭环）：

1. 注册、接入、路由、问答、审批一轮绿
2. 洪泛按租户限流带 `retryable:true`
3. `tests/server` 全绿 + 真 daemon live e2e（`/healthz//readyz//rpc` 鉴权两态 + LSP+HTTP 共存）
4. `bench_quic` 为见证（非首版门，`make bench-quic`，pin + 负载窗 8 streams x 16384B + 3 次重跑钉死，防弱负载绿洗）

落地顺序：

1. hub CONTRACT 增量冻结（含 ALPN/回退/分桶/审计落点/线序）
2. `resume` 刀（cursor 索引 + 去重 + 门测）
3. `relay` 刀（出站 WSS 常驻 + 租户绑定 + 门测）
4. 门测回归 + live e2e
5. ROADMAP 单源同步 + 提交；core 缺口走 worktree 反哺，合 main 后清 worktree

## 风险与后继

- QUIC 外网互通弱于本地回环：首版 WSS 保底，后继 facade + pin 解
- PWA 弱网保活弱于原生：归原生壳后继，不改边界
- 256 并发以上关停活性：单独收敛，不进首版门

## 自检（含开放参数清单，本轮已全部钉死）

- 已扫未决标记零残留；开放参数：轮换窗口 300s、票据 TTL 600s、配对码 TTL 300s 一次性、分桶 64 + 32/s、审计保留 90d、回退预算 streamFailures 3 次、schema r3v1、心跳续命语义见 §2；范围单 plan 可执行；术语与 CONTRACT 一致；错误码可验证；三仓对照有借/拒/理由
