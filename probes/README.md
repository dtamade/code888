# probes/ — 一次性探针与测量脚本

约定：

- 本目录放一次性/专用的探针与测量脚本（`.lpr` 真机探针、`.sh` 压测/时序探针）。
- **CPU 负载一律用 `./spin-load.sh`，禁止手写 `for i in $(seq 1 N); do yes >/dev/null & done`。**
  裸 `yes` 循环在控制 shell 被后台化/杀掉时不会执行结尾的 `kill`，残渣会持续吃满整机
  （2026-10-17 曾累积 510 个 `yes`，loadavg 556，拖垮隔壁 codehub888 的 A/B 探针）。

```sh
probes/spin-load.sh 60 600                    # 60 个 spinner，最多扛 600s 后自动全退
probes/spin-load.sh 380 3600 -- build/bin/test_session   # 负载下跑命令，退出码透传
probes/spin-load.sh --reap                    # 精确回收带 spinload-yes 标记的残渣
```

安全保证：每个 spinner 包在 `timeout DURATION` 里（父进程被 `kill -9` 也会到时自灭）、
trap 覆盖 EXIT/INT/TERM/HUP、标记 `spinload-yes` 精确回收不误伤。

## TUI 退出/卡死探针（R837 收编）

```sh
probes/spin-load.sh 60 600 -- python3 probes/tui_round81_exitprobe.py 12 mainload
```

`tui_round81_exitprobe.py`（原 R836 诊断期 `/tmp/r81repro.py`，内容一致收编）：按 smoke round8.1
相位表（hello / home-X / end-! / Enter / `/quit`）对 `build/bin/code888 tui` 跑 N 轮，逐轮打印
`exited rc/lat/rd/td`；未退出时快照 `/proc` + eu-stack 再探 `/quit`、Ctrl+C，仍需 kill 则记 `HUNG`
并留 `/tmp/<tag>reproN.raw|diag`，末行 `RESULT: ok/N clean exits`。加压一律经 `spin-load.sh`。

## CLI 启动路径探针（G-36 入库）

```sh
python3 probes/cli_startup.py --rounds 5 [--grok /path/to/grok] [--json build/logs/cli-startup.json]
```

`code888 --version` 的进程启动 + 版本路径墙钟（默认 1 次预热丢弃 + N 轮采样，
报 first/median/min/max）；热文件系统缓存口径（冷启需 root `drop_caches`，未验证）。
环境剔除 provider/API-key 变量；每轮 rc=0 才计样本。退出码 0 = 采样完成，
1 = 二进制缺失/任一轮非零，2 = 参数错误。

## T-14 TUI 首帧/加载交互门禁（G-09/G-33/G-36）

```sh
FULL=1 make tui-load-gate            # 三档 × 5 轮 + N=4 资源档；产物落 build/logs/
python3 probes/tui_load_gate.py --rounds 1 --sizes 12 --negative   # 负向红证（必须 exit 0）
```

`tui_load_gate.py`（真 PTY，`smoke_tui.render_screen` 解析屏面）三档会话
（empty 首启 / 12 事件 / 63,000 事件）× N 轮，测首帧、加载完成、加载期键入回显、
峰值 RSS、线程数、inotify 实例；三档跑完再并发起 4 个前端（63k，各独占 HOME 副本）
测 G-33 资源档：单进程线程 <64、4 进程线程总和 <64、inotify 单进程 ≤4 且总和 ≤4
（监视实例不随会话数线性增长）。

- 夹具：`build/bin/gen_session_fixture`（`--seed 20261019 --profile default`），
  默认落 `/tmp`（tmpfs）——夹具是探针脚手架，隔离磁盘 fsync 抖动；`--fixtures DIR`
  可复用，`--keep` 保留工作目录。
- 门：首帧 ≤90 ms；加载 ≤100 ms（empty/12，S2 先行线）/ ≤250 ms（63k，S1）；
  回显 ≤16 ms；RSS ≤32 MB；线程 <64；watch ≤4。`scripts/bench-check.sh` 双层门
  （`tui.LoadGate.*` 表值 = 目标 ×2.5 ⇒ 有效 FAIL = 目标，WARN = 目标 ×0.625）。
- 负向：`--negative` 用 SIGSTOP/SIGCONT 冻结进程（首帧前 300 ms、首帧后 120 ms），
  不改产品代码；门禁必须判红（exit 0 = 已验证有牙）。实测 309.8/467.7/125.1 ms，
  3 项 FAIL。
- 证据：`build/logs/tui-load-gate-20261021.log`（PASS 原文）、`tui-load-bench.txt`
  （9 行 bench 输入）、`tui-load-gate.json`（逐轮明细）、`tui-load-negative.txt`。

## MCP 启动装配探针（T-24 入库）

```sh
python3 probes/mcp_startup.py --runs 7 [--json build/logs/mcp-startup.json]
```

对 `tests/tools/fixtures/mcp-fake-server/server.py`（入库 fake stdio server，3 工具；
探针以 `python3 -S` 启动，跳过 site 发现以免共享机负载噪声主导装配门）起一次性 HOME 配置，
量 `code888 version` 冷启基线、空 `mcp list`、配置后 `mcp list` 三段墙钟（默认 1 次预热丢弃 + N 轮取中位），
并断言 `mcp list` 输出含 `probe__echo/add/boom`、`mcp status --format json` 含 `"state":"alive"`。
门：装配增量（配置中位 − 基线中位）≤50 ms；空配置增量 ≤5 ms（MCP 未配置零成本）。
配置与日志全落临时目录，不碰用户 HOME；末行 `MCP-STARTUP: PASS|FAIL`，
退出码 0 = 全断言通过，1 = 门失败/断言失败，2 = 参数错误。

## 协作视图探针（T-61 收编）

```sh
probes/worktrees_probe.sh            # 缺省目标＝本仓；也可传 repo-root
```

验证 `scripts/worktrees.sh` 的契约：在一次性 fixture 仓（主仓 + 分支 worktree + detached worktree +
未跟踪文件）上逐项断言 `repo/wt/wip/sum` 记录形状与 `-uno` 过滤，再验边界（显式缺仓 rc=1、
非法 `--max-wip`/未知 flag rc=2、`--help` rc=0）、截断与 `--all`、真实仓的**只读性**
（跑前后 `git status --porcelain` 逐字节一致）与耗时（≤2 s），末行 `RESULT: pass=N fail=M`。

## core 检出解析探针（T-01/T-02 收编）

```sh
probes/core-resolve-probe.sh         # 缺省目标＝本仓；也可传 repo-root
```

验证 `scripts/core-resolve.sh` 的解析顺序（候选参数 → 显式 `NEXTPAS_CORE` → 专用 main 血缘检出 →
sibling → 纵深回退）、判据（纯存在性，与 Makefile `$(wildcard)` 同序）、输出契约（stdout 恰一行
绝对路径且已规范化）与只读性；并在真实仓上断言 **`make -n check-core` 展开的 `$(NEXTPAS_CORE)`
与解析器输出逐字节相同**（脚本侧与构建侧单一语义）。fixture 用假 app 树逐级加候选检出验证
「专用检出胜 sibling」与「缺 `src` 不算命中」，末行 `RESULT: pass=N fail=M`。


## 会话 id 唯一性探针（RB59 收编）

```sh
compile() {  # $1=输出名 $2=探针 .lpr
  sh scripts/compile-pas.sh "$1" "/tmp/$1" "$2" -MObjFPC -Sh -O1 -gl \
    -FUbuild/lib -FE/tmp -Fusrc -Fu../nextPas/core/src -Fi../nextPas/core/src
}
compile rb59_sid  probes/rb59_session_id_collision.lpr
compile rb59_fork probes/rb59_fork_collision.lpr
compile rb59_memo probes/rb59_memo_id_collision.lpr
/tmp/rb59_sid      # 正文 total= / collisions= / adjacent_duplicates= / sample=
/tmp/rb59_fork     # 正文 children_expected=2 children_actual=<n>
/tmp/rb59_memo     # 正文 total= / collisions= / adjacent_duplicates= / sample=
```

`rb59_session_id_collision.lpr`：紧邻调用 `NewSessionId` 200 次并两两比对，量化同毫秒碰撞率。
用途是给「同毫秒两次 fork 互相覆盖」提供可复现的量化依据——旧实现
`'s-' + 秒级ISO + '-' + (GetTickCount64 mod 1000000)` 实测 `collisions=199/200`，
改 core 单调 UUIDv7 后为 `collisions=0`。**判据：`collisions` 必须为 0**，否则 id 唯一性保证已破。

`rb59_fork_collision.lpr`：在临时 HOME 上造一个两消息源会话，紧邻两次 `ForkSession`（分别切
`m1`/`m2`），再用 `ListForkChildren` 数子会话，打印
`children_expected=2 children_actual=<n>`。**判据：`children_actual` 必须为 2**——
旧实现下该数常见 1（第二个 fork 静默覆盖第一个，无任何报错），因为它只靠 `MkdirAll`
建目录、已存在即静默通过，`NewSessionId` 的唯一性是唯一防线。

`rb59_memo_id_collision.lpr`：紧邻调用 `MemoIdNew` 200 次并两两比对。备忘录条目按 id
落文件（`MemoStoreSaveJson` → `WriteAtomic`），同 id 即**覆盖前一条**。旧实现
`'m-' + 秒级ISO + '-' + <tick6>`（tick 由调用方传 `GetTickCount64 mod 1000000`）
实测 `collisions=199/200`；新实现无参、取 core 单调 UUIDv7，`collisions=0`。
**判据：`collisions` 必须为 0**。
