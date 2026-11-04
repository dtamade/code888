# codelink 三锚原文（M14 · R903 回执）

> 用途：回答 codehub888 `docs/proposals/codelink-v1-shim.md` §8.1 的
> **Q-C1 / Q-C2 / Q-C3** 三锚（该文对这三项标注 `外部原文待对齐`）。
> 本文件是**单源回执**：逐项给出路径 + 行号 + 语义 + 可复验命令。
> 状态：**DONE（文档回执）**；不新增代码、不改 wire、不调参。
> 生成：2026-11-05（R903）。行号以本仓 HEAD `69793a11` 为基线。

复验前置：

```bash
cd /home/dtamade/projects/code888
make check-codelink-anchors     # 符号级门（20 符号 + 6 结构 + 出站双面）
```

> **行号只是快照，符号才是契约**：本文件的行号会随任何上方插入而漂移，
> 因此常驻门 `scripts/check_codelink_anchors.py` **只锁符号与取值**（不锁行号）。
> 该门已并入 `test-full-inner`；改数值/判定即红——三条负控实测见 §末尾。
> 引用本文件时请以**符号**为准，行号仅供人工定位。

---

## Q-C1 本地回环 API 契约冻结（§14）

| 项 | 原文锚 |
|---|---|
| 契约节 | `docs/plans/codeServer888.md:326` → `## §14 回环冻结契约（codelink888 本地回环，P01）` |
| protocolVersion 单源 | `src/code888.server.schema.pas:23` → `kServerProtocolVersion = 1;` |
| hello 回帧发射点 | `src/code888.server.agent.pas:1707` → `B.Int(kServerProtocolVersion);` |
| 冻结门测 | `tests/server/test_loopback_freeze.lpr` |
| 门测入口 | `make test-server`（含 `test_loopback_freeze`） |

**语义（供 hub 侧直接对表）**

- 传输主选 **UDS**，**TCP 回环**回退，HTTP 同端口 `/rpc`；stdio 明确 out-of-scope。
- `code888/hello` **免鉴权**；参数 `{protocolVersion:int!, client?}`；
  结果 `{protocolVersion, serverVersion, methods}`。
- 服务端**恒报自身** `kServerProtocolVersion`（当前 `= 1`），不回声客户端版本、
  不做版本协商降级——版本不匹配由调用方判定，服务端不猜。
- `methods` 来源 = server schema 单源（`code888.server.schema`），非手写清单。

**复验**

```bash
sed -n '326p' docs/plans/codeServer888.md
sed -n '23p'  src/code888.server.schema.pas
sed -n '1707p' src/code888.server.agent.pas
./build/bin/test_loopback_freeze 2>&1 | tail -1
```

---

## Q-C2 回环 daemon 在位 + 出站 exit 3 语义

P0-2 之后本仓 daemon **只接回环、不再拨号**；任何出站请求一律 fail-closed。

| 项 | 原文锚 |
|---|---|
| 出站拒绝（显式旗标） | `src/code888.cli.serverops.pas:104` |
| 出站拒绝（config `hub.enabled=true`） | `src/code888.cli.serverops.pas:121` |
| 拒绝文案（两处同字面） | `error: server daemon: outbound relay moved to codelink (daemon is loopback-only; hub dial lives in codelink888)` |
| 退出码 | `Exit(3)`（两处） |
| 门测 | `tests/server/test_http.lpr:5284` → `T.Test('daemon never dials (P0-2)', @TestDaemonNeverDials)`；夹具注 `:646` |

**触发条件（三条任一成立即拒绝启动）**

1. `--hub-url <v>` 非空；
2. `--hub-ticket <v>` 非空；
3. `--tenant <v>` 非空；
4. 或 config `hub.enabled = true`（不问 `hub.url` 是否配齐）。

**语义要点**

- 拒绝发生在**监听之前**（启动门），不产生半开的 daemon。
- `hub.heartbeat_s` / `hub.backoff_s` 的时序校验门随出站一并退役（daemon 侧已无
  消费者）；两键仍在 schema 与 doctor 展示面（只读），不因退役而删键。
- `relay.link` / `relay.dial` **留仓作参照实现**，零逻辑改动、零装配点——
  这正是 Q-C3 的可抬走源。

**复验**

```bash
sed -n '100,124p' src/code888.cli.serverops.pas
sed -n '5284p' tests/server/test_http.lpr
./build/bin/test_http 2>&1 | grep -i 'daemon never dials'
# 真机（应 exit 3 且 stderr 含 outbound relay moved to codelink）
./build/bin/code888 server daemon --hub-url wss://example.invalid ; echo "rc=$?"
```

---

## Q-C3 出站参照实现（退避 / 心跳 / 租户绑定）

供 codelink888 抬走的口径：三个数、两条判定、一条回退链。

### 数值（口径冻结，改值须先改协作函）

| 语义 | 常量 | 值 | 锚 |
|---|---|---|---|
| 退避基数 | `kRelayBackoffBaseSec` | **1 s** | `src/code888.server.relay.pas:51` |
| 退避上限 | `kRelayBackoffMaxSec` | **60 s** | `src/code888.server.relay.pas:52` |
| 心跳周期缺省 | `kRelayHeartbeatSec` | **15 s** | `src/code888.server.relay.pas:53` |
| 抖动窗 | `kRelayJitterWindowMs` | **500 ms** | `src/code888.server.relay.pas:66` |
| 心跳合法域 | `kRelayHeartbeatMinSec` / `MaxSec` | **1 / 120 s** | `src/code888.server.relay.pas:61-62` |
| 存活上限 | `kRelayLivenessCapSec` | **120 s** | `src/code888.server.relay.pas:59` |

退避曲线：`min(Base shl Attempt, Max)` —— 即 1,2,4,8,16,32,60,60…（`RelayBackoffSecParam`
`src/code888.server.relay.pas:250`；无参包装 `:237`）。
抖动：确定性散射 `(Attempt * 2654435761 + 12345) mod 500` ms，**只错峰、不动上限**
（`RelayJitterMs` `src/code888.server.relay.pas:272`）。

### 心跳是「数据驱动」，不是定时盲 Ping

- `RelayPingDueParam` / `RelayLinkPingDueFor`（`src/code888.server.relay.link.pas:613-626`）：
  只有距上次活动超过 `HeartbeatSec` 才 Ping；静默持有不 Ping（诚实持有）。
- 存活到期 `RelayLivenessExpired`（`src/code888.server.relay.pas:280`）：
  截止 = `HeartbeatSec * 4 s`，`HeartbeatSec > 30` 时钳到 `120 s` 上限。
- 看守线程 5 s 切片检查（`kRelayWatchIntervalMs`），到期 **先 Cancel 后 Abort**
  （顺序不可反，见 `src/code888.server.relay.link.pas:346` 上下文注）。

### 生效值归一（越界走缺省，不静默钳到边界）

`RelayLinkNormalizeConfig`（`src/code888.server.relay.link.pas:586-600`）：

- `BackoffBaseSec` ∉ (0,300] → 1；`BackoffMaxSec` ∉ (0,300] → 60；
- `Base > Max` → `Base := Max`；
- `HeartbeatSec` ∉ [1,120] → 15。

### 租户绑定（fail-closed）

- 头名单源：`kRelayLinkTenantHeader = 'X-Code888-Tenant'`（`src/code888.server.relay.link.pas:78`），
  写点在 `:816`。
- 判定：`RelayTenantAllows(Issued, Route) := (Issued <> '') and (Issued = Route)`
  （`src/code888.server.relay.link.pas:627`）——**空租户即拒、越租即拒**，无通配。
- 回退链：**flag > env > 缺席**（`ResolveRelayOutboundWithEnv` 声明注
  `src/code888.server.relay.link.pas:70`；env 键 `CODE888_HUB__URL/TICKET/TENANT`
  `:73` 附近）；解析入口 `ResolveRelayOutbound` `:577`。
- 回环自检：`RelayDialLoopbackOk`（`src/code888.server.relay.dial.pas:107`）。

### 可抬走边界

`relay.link` + `relay.dial` 两单元可整体抬走（P0-2 裁决：出站主体归 codelink888）。
**抬走时不要带上** `relay.envelope` / `relay.stats` / `relay.audit` 中与本地 daemon
统计绑定的部分——那些仍服务本仓回环面。

**复验**

```bash
sed -n '51,66p'   src/code888.server.relay.pas
sed -n '237,290p' src/code888.server.relay.pas
sed -n '577,632p' src/code888.server.relay.link.pas
sed -n '107,115p' src/code888.server.relay.dial.pas
```

---

## 我方仍需 hub 落字的项（不臆造）

`codelink-v1-shim.md` §8.2 的 **Q-H1…Q-H5 五问在本仓无原文**（清单未收到）。
本仓不代 hub 补写，收到原文即逐项落字并排回帧。

| 项 | 状态 |
|---|---|
| Q-H1…Q-H5（hub 五问清单） | **BLOCKED** — 原文未到 |
| P1b staging 联调窗口（§8.3 W-1/W-2） | **BLOCKED** — 待 hub 约窗口 |
| 三锚（Q-C1/C2/C3） | **DONE**（本文件） |

---

## 常驻门（防静默漂移）

`scripts/check_codelink_anchors.py` + `make check-codelink-anchors`：

- 覆盖：Q-C3 七个数（1/60/15/500/1/120/120）+ 六条判定/归一化符号 +
  Q-C2 出站拒绝双面（≥2 处）+ Q-C1 `protocolVersion` 单源与两条门测在册。
- 不锁行号（漂移是常态），只锁**符号 + 取值**。
- 变更纪律：改退避/心跳/抖动/存活任一数值，须同时改协作函 +
  本文件 + 本门，否则门红。
- **负控实证**：① `kRelayHeartbeatSec` 15→10 → 红（报「心跳缺省 = 15s」）；
  ② `RelayTenantAllows` 改恒真 → 红（报「租户 fail-closed」）；两处还原后 PASS。

## 结论

- hub 侧 v1 开工门 `§8.1 三锚` 已由本文件落字，可直接对表。
- 本仓侧 M14 无新增可执行代码卡：P0-1/P0-2/P1 已 DONE，L1 八件全现货，
  P2 backlog 全 DONE；下一刀只剩 **hub 五问落字 + 联调窗口**（外部依赖）。
- 因此 M14 状态由「NEXT（有活）」改记为「**等外部输入**」，
  不以造本地功能填补空档。
