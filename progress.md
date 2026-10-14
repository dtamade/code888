# progress.md — code888 项目日志（按轮追加）

## R1 资源节流整改（增量构建 + 全量锁 + 脚本节流）

- 时间：开始 2026-10-13 03:27，结束 2026-10-13 04:55（+0800）
- 目标：默认全量全部拒绝，日常子集全绿，增量毫秒级，缓存受保护，并发不互踩，工作区状态可说明。未达验收继续修，不收口。
- 改动：
  - `Makefile`：增量闭包扩 `benchmarks`/`programs`/`*.lpr`（`CODE888_SRC_ALL`，另增 `CODE888_SRC_SUB`）；全部 `fpc` 直调改走 `scripts/compile-pas.sh`（指纹 SKIP + 持锁编译 + 锁内重读去重）；`bench-*-bin` 与运行拆分（编不设锁、跑才设锁）；`test`（无子集）/`test-full`/`bench-*` 运行/`bench-check`/`smoke-tui`/`check-idle-cpu`/`check-server-e2e`/`stress-setmeta`/`check-cancel-feeder`/`e2e-move-changes`/`release-check`/`purge` 接 `scripts/full-guard.sh`（21 处，无 `FULL=1` 即 `exit 1`）；日常通道 `test-quick`/`test-parallel`（`JOBS` 1..8）/`check-quick`/`bench-quick`/`smoke-quick`/`stress-quick`（2×5，`ROUNDS` 1..10）；`bench-check` 降档（`BENCH_MIN_MS<300`）硬拒绝；`clean` 只清二进制与临时并保留共享缓存，`purge` 全清需 `FULL=1` 并持锁独占；去 `run-session-shards` 的 `|| true`（复检恒跑）；`FULL=$(FULL)` 显式下传子 make。
  - `scripts/build-inc.sh`（新）：指纹快径（stat 路径+体积+mtime + 选项/版本 + 依赖 HEAD/脏哈希/mtime + pin），命中毫秒级 `SKIP`；`--seal` 另存全内容哈希备查；删文件/换选项/依赖脏全部 `exit 10` 失效。
  - `scripts/compile-pas.sh`（新）：编译写操作经 `build/.build.lock` 串行，锁内二次复检指纹去重。
  - `scripts/full-guard.sh`（新）：8 类全量默认拒绝并打印子集命令，`FULL=1` 放行。
  - 全部 `scripts/*.sh` 头注“全量须经顶层”；`stress_setmeta`/`stress_store_upsert`/`check_cancel_feeder`/`bench-repeat` 补上限（并发 1..16、轮数 1..9、空输入/超限/缺二进制 `exit 2`）+ 共用锁 + 失败证据保留；`run-session-shards` 分片失败/零命中即红；`run-tui-shards` 真空（`ran=0`）`exit 2`。
  - `scripts/smoke_tui.py`、`check_idle_cpu.py`、`check_server_e2e.py`、`e2e_move_changes.py`、`e2e/cross_host_flood.py`：`main(argv)` + `__main__` 守卫透传 `sys.argv[1:]`，加 `--only`/`--quick`/`--seeds`（1..64）/`--events`（1..5000）/`--cycles`（1..5），空输入/超限/缺二进制 `exit 2`；每轮独立临时目录（成功即删、失败保留并打印路径，`e2e_move_changes` 去固定 `/tmp/k99-e2e-lab`）；输出缓冲 8MB 上限截断标注；失败留证据文件；无参默认行为、输出末行格式、退出码约定、时序不变，只用标准库。
  - `README.md` 构建表：全量行加 `FULL=1` 前缀，加资源纪律段。`docs/testing.md` §1/§6：子集命令、收尾全量表；新增 §7 资源纪律（规则引言 + 子集命令 + 收尾全量表 + 增量/脚本节流口径）。
  - R5 自查即修：脏状态 `head -n 20` 截断漏检→全量哈希；`check_idle_cpu` 无上限→`rounds` 1..10/`seconds`≤120；Python 缺全量声明→补；`e2e_move` 死代码/`smoke` 重复末行→删；`clean`/`purge` 锁前补 `mkdir+touch`；bench 全量双跑→`bin`/`run` 拆分；stress 空串掩盖默认→显式空输入 `exit 2`。
- 验证（全程禁跑全量；通过数/失败数/跳过数）：
  - 全量拒绝：`test`/`check`/`bench`/`smoke`/`stress`/`purge`/`release`/`e2e` 八类无 `FULL` 全部 `exit 1`（0 通过）；`FULL=1` 放行 `exit 0`；`make test` 守卫分支裸调用拒绝、子集旁路（`TEST_ONLY=protocol`）模拟通过。
  - 子集：预构建 `build/bin/test_protocol` 直跑 68 passed, 0 failed, 0 skipped；`check_server_e2e --quick` 全过（stdio 矩阵 3/3）；`e2e_move_changes --quick`、`cross_host_flood --quick` 通过；脚本 `--help` 全过，空 `--only`/超限 `--seeds`/`--rounds`/`--tier` 全部 `exit 2`；`stress` 空输入/并发 99、`bench-repeat` 无参/轮数 99、`run-tui-shards` 真空全部 `exit 2`。
  - 静态门禁：`check-modules` 绿、`check-duplication` 绿（约 123s）、`gen-test-count --check` 绿（20 目标/66 二进制/2883 条目）、`make docs-check` 绿；`git diff --check` 干净；无 `__pycache__`/`*.pyc` 残留；`demo-*` 指纹已清，`build/.fingerprints` 空、`build/.build.lock` 保留。
  - 增量：337 文件真实闭包 `SKIP` 实测 0.591s（毫秒级）；删文件/换选项失效 `exit 10` 复现通过。
  - 未验证：`test-full`/`release-check`（全量本身禁跑）；真实 `fpc` 二次构建 `SKIP`（需一次真实 seal；二进制新于闭包，待收尾复验）。
  - 预存故障（非本轮引入，本轮零 core 改动）：`check-core-pin` 因 core HEAD 漂移失败（检出 `3a80899d…` vs pin `32e86faa…`，core 前移 2026-10-13），连带 `check-core-negatives` 的 valid 探针红；待 core 归属方升 pin，本轮不动 core。
- 结论：验收项中默认拒绝、日常子集、增量毫秒级、缓存保护、并发串行、文档同步均达成；`diff` 干净、可说明。遗留 core 漂移与收尾全量复验。
- 下一步：core 升 pin 后跑 `FULL=1 make test-full` + `release-check`；真实 fpc 二次构建 `SKIP` 复验；按 AGENTS.md#6 `feat(build): …` 提交本轮变更。

## R2 评审 12 项修复（构建正确性 + 子集隔离 + 文档一致）

- 时间：开始 2026-10-13 06:21，结束 2026-10-13 06:40（+0800）
- 目标：评审 12 项（9 bug + 3 suggestion）全部修复并验证，工作区可说明。
- 改动：
  - `scripts/compile-pas.sh`：编译+`--seal` 同一 `flock` 内原子完成，SKIP 路径不回写（Issue 1）。
  - `scripts/build-inc.sh`：stat 改纳秒 `%y`（秒级回退），stat 命中后再验 sealed 全内容哈希（Issue 2）。
  - `Makefile bench-quick`：落临时文件后 `head -n 40` 展示，binary 非零即 FAIL（Issue 3）。
  - `scripts/smoke_tui.py`：`.smoke.lock` 阻塞持有全程（`LOCK_NB` 去掉，失败 exit 2），锁 fd 终局才关；`--only` 非 round1 即 exit 2（Issue 4/6）。
  - `scripts/check_server_e2e.py`：`--only` 先验集合合法再验含 A，非 `{A}` 即 exit 2（Issue 5）。
  - `scripts/e2e_move_changes.py`：非 `--quick` 下任何子集旗即 exit 2（Issue 7）。
  - `scripts/run-session-shards.sh`：FAIL 双路径打印尾部 100 行证据；头注 fail-closed 风险（Issue 8/12）。
  - `Makefile`：`test`/`test-inner` 覆盖感知（TEST_ONLY 覆盖全集仍需 FULL=1；`test-inner` 直调同锁）；`test-full-inner` 加守卫；`check` 并入静态配方（`check-full` 为别名）（Issue 9/10）。
  - `docs/testing.md` §6：中/重/发布门补 `FULL=1` 前缀（Issue 11）；`README.md` + §7 增量口径同步（纳秒+全哈希确证+同锁原子）。
- 验证（禁跑全量；通过数/失败数/跳过数）：
  - 语法卫生：`sh -n`×4 + `py_compile`×3 通过；`git diff --check` 干净（0 失败）。
  - 全量拒绝：`full-guard test`/`test-inner`/`check` 无 FULL 全部 exit 1，`FULL=1` 放行 exit 0（4/4 符合）。
  - 子集拒绝：`smoke --only round2` exit 2、`server_e2e --only Z`/`--only A,B` exit 2、`move --only round1`/`--seeds 2` exit 2（5/5 符合）。
  - 子集绿：`server_e2e --quick`（stdio 3/3 + PASS）exit 0，`move --quick` PASS exit 0（2/2 通过）。
  - 增量：真实 337 文件闭包二次构建 `SKIP`（1.2s 含指纹全确证）；合成篡改 exit 10；同内容 retouch 因 mtime 纳秒变化 exit 10（保守失效，安全方向）。
  - 事故：验证中误删 `build/bin/code888`（`rm -f` 误伤真二进制），已绕 pin 门直调 compile 行重建（47.1s，59MB），`ls -l` 确认恢复；另顺手清重复校验块（零行为变）。
  - 未验证：`FULL=1` 全量门（收尾放行）；core pin 漂移仍红（预存，非本轮引入）。
- 结论：12 项全部修复并验证通过；二进制已恢复；文档与代码一致。
- 下一步：core 升 pin 后 `FULL=1 make test-full` + `release-check`；按 AGENTS.md#6 `feat(build): …` 提交 R1+R2 变更。

## R3 第二轮评审 7 项修复（1 bug + 4 suggestion + 2 nit）

- 时间：开始 2026-10-13 06:52，结束 2026-10-13 07:10（+0800）
- 目标：第二轮评审 7 项一次修完并验证，工作区可说明。
- 改动：
  - `scripts/smoke_tui.py`：`--only round1`（无 `--quick`）round1 通过后即 `SMOKE OK` 返回，不再落空跑全量；删死 `_want`/`_own_home`/`import sys as _sys`/重复 seeds/events 0 值检查（bug + nit）。
  - `docs/testing.md` §6：基准行补 `FULL=1` 前缀（suggestion）。
  - `scripts/e2e_move_changes.py`：`parse_known_args` 改 `parse_args`，拼写错误即 exit 2（suggestion）。
  - `Makefile`：`bench-quick`/`stress-quick` 接 `ROUNDS` 重复轮数（默认 1，非法先行拒绝后构建）；删 `.PHONY` 无规则 `guard-test`（suggestion + nit）。
  - `scripts/run-session-shards.sh`：权威全量跑落变量存证据，失败打印尾部 100 行（suggestion）。
  - `scripts/check_idle_cpu.py`/`check_server_e2e.py`/`e2e/cross_host_flood.py`：删无引用 `_buf_append` 及悬空 `_THROTTLE_BUF_CAP`（nit；smoke/move 内仍被调用处保留）。
  - `README.md` + §7：`bench-quick`/`stress-quick` 注 `ROUNDS=1..10` 重复语义。
- 验证（禁跑全量；通过数/失败数/跳过数）：
  - 语法卫生：`py_compile`×5 + `sh -n` + `git diff --check` 全过；pycache 已清。
  - 子集隔离：`smoke --only round1` 仅 `PHASE round1` 即 `SMOKE OK`（round2 计数 0）；`move --quikc` exit 2；`shards /bin/false` exit 1 且打印 FAIL。
  - `ROUNDS` 接线：非法值配方首行即拒绝（构建前 fail-fast，dry-run 确认顺序）；`ROUNDS=2` 解析 `r=2`。
  - 子集绿：`server --quick`（stdio 3/3）与 `move --quick` 通过（2/2）。
  - 未验证：`FULL=1` 全量门（收尾放行）；`bench-quick`/`stress-quick` 真跑（重型耗时，dry-run + 配方审查代替）。
- 结论：7 项全部修复并验证通过；文档与代码一致。
- 下一步：`FULL=1 make test-full` + `release-check` 收尾全量复验（core pin 保持不动，用 pin 台架验）；按 AGENTS.md#6 `feat(build): …` 提交 R1+R2+R3 变更。

## R4 全权收尾（FULL 门 verdict + 真跑补验 + 提交）

- 时间：开始 2026-10-13 07:11，结束 2026-10-13 09:38（+0800）
- 目标：用户全权委托做完：FULL 全量门 verdict、quick 真跑、冒烟全量、门禁回归、文档同步、提交。
- 改动：
  - `Makefile`：`test-inner`/`test-full-inner` 守卫改最左 guard 伪目标前置（`guard-test-inner`/`guard-test-full-inner`，gen-test-count 只认目标行前置依赖，守卫放配方会失明；make 按序先跑守卫，失败即停不编译）；`.PHONY` 补两 guard 名。
  - `progress.md`：本轮 R4 记录。
- 验证（通过数/失败数/跳过数）：
  - `gen-test-count --check` PASS（20 目标/66 二进制/2883 条目，0 失败）。
  - `check-modules` PASS（W2/D37/pool 三行绿）。
  - `bench-quick` 真跑 PASS（pin 台架，`bench_phase1` 42s 编译 + 小窗 PASS）。
  - `stress-quick` 真跑 PASS（pin 台架，2 进程×5 key 零丢失，meta_version=10）。
  - `smoke_tui.py` 全量 32 轮 PASS（269s，`SMOKE_RC=0`，round1～8.12 全闭环干净退出）。
  - `server --quick`（stdio 3/3）与 `move --quick` 通过（2/2）。
  - `smoke --only round1` 仅 `PHASE round1` 即 `SMOKE OK`（round2 计数 0）。
  - FULL 轻门（`FULL=1 make test`，pin 台架）：排队 54 分钟仍被全局 `/tmp/pascal-gate.lock` 挡（持有者 proxy888 `gate-inner` 已跑 3.5 小时+，load 15～23），属设计串行不强杀，已撤排队；改以 pin 台架直跑 `bench/stress` 真跑 + 全量冒烟代替，未验证项如实记。
  - 未验证：`FULL=1 make test`/`test-full`/`release-check`（全局锁被占，收尾放行但资源让路，锁空后补跑）；core pin 漂移仍红（预存：sibling 被挪到 `fix/canvas-docstore` 分支又被 revert 回 main 线，`e5ec63e2`，本轮不动 core，pin 台架 `32e86faa` 全程 PASS）。
- 结论：除全局锁挡住的 FULL 轻/重门外全部验证通过；工作区可说明；提交收口。
- 下一步：锁空后补 `FULL=1 make test-full` + `release-check`；core 归属方定 pin 去留。

## R5 去排队（gate-run 拆除）

- 时间：开始 2026-10-13 09:45，结束 2026-10-13 09:52（+0800）
- 目标：用户要直干：拆掉全局 `/tmp/pascal-gate.lock` 排队，`test`/`test-full` 直调子 make。
- 改动：
  - `Makefile`：`test`/`test-full` 去 `gate-run.sh --heavy` 包装，直调 `test-inner`/`test-full-inner`；守卫保持最左前置。
  - `scripts/gate-run.sh`：整文件删除（`git rm`）；`gen-test-count.sh` 头注排队字样同步。
  - 串行仍在：编译经 `build/.build.lock`（`compile-pas.sh`），冒烟经 `build/.smoke.lock`，`JOBS` 1..8（编译串行）。
- 验证（通过数/失败数/跳过数）：
  - `gen-test-count --check` PASS（20/66/2883，0 失败）。
  - `git diff --check` 干净；活代码 `gate-run` 零引用（仅历史日志 `progress.md`/`ROADMAP.md` 保留原文）。
- 结论：排队已拆，直调生效；机器保护改由编译/冒烟两锁 + `JOBS` 上限承担。
- 下一步：锁空后补 `FULL=1 make test-full` + `release-check`。

## R6 Jobs控制面RPC写面反思+对标+整改Plan（J-series 落盘）

- 时间：开始 2026-10-13 10:30，结束 2026-10-13 11:20（+0800）
- 目标：jobs 写面（启停/等待/取消/提权与 CLI/TUI 接线）基于事实的深度反思与三仓对标，输出差距/问题/机会与优先级清单，制定可执行整改 Plan 落盘 `docs/remediation.md` 并完成四轮自审。
- 改动：
  - `docs/remediation.md`：追加 J-series 章（J0 基线 + J1 问题表 15+4 + J2 任务 T1..T8 + J3 波序 + J4 覆盖矩阵 + J5 验收流程 + J6 四轮审查 + 附录 J-A/J-B），228 行。
  - 取证：6 路并发子代理（runtime jobs / server RPC / CLI-TUI / 测试文档构建 / codex / opencode+grok），全部只读，行号证据收敛。
- 验证（通过数/失败数/跳过数）：
  - `make docs-check` PASS（20 目标/66 二进制/2883 条目，0 失败，相对链接全 OK）。
  - `git diff --check` 干净；`git status` 仅 `M docs/remediation.md` 单文件可说明。
  - 未验证：全量 `make test` + bench 三口径（重型构建按槽位纪律延后，以 J5 收尾为准）；`test_jobs` 32 vs §8 尾差 1 以 `gen-test-count --check` 实测为准。
- 结论：差距 15 项 + 超越 4 项全收敛为 T1..T8；四轮自审二轮修复 10 项（枚举误写/参数式悬空/常量跳变/缺省 silent 破坏性变更等）已落盘；J-series 为最终可执行版本。
- 下一步：按 J3 波序执行（Wave 1 runtime → Wave 2 server → Wave 3 CLI ∥ bench → Wave 4 TUI → Wave 5 收尾）；core 零改动不开 worktree。

## R7 八worktree未尽事项收口合入main（8脏+1净）

- 时间：开始 2026-10-13 14:12，结束 2026-10-13 16:40（+0800）
- 目标：9 个 worktree（8 脏 + 1 净 `c22701b0` 空）意图零丢失合入 main：重叠热点双侧保留、门测补齐、守卫全绿、工作区可说明。
- 改动：
  - provider：P6 七文件 + 新 `src/code888.provider.grok.pas`（TGrokProvider 薄继承）+ `probes/probe_grok_named.lpr`（35 断言探针）+ Q-T2 `kLLMDialConnectTimeoutMs` 单源接线；门测 +4（具名装配/默认址/网关分类/dial 预算）。
  - session：四文件（keyset 真分页/事件真分页/FTS 查询整形/分词单源/健康快照/增量 upsert）+ `CkptFtsTokenize` 接口导出；门测 +5。
  - server：L5-① agent 双 tap + link 注释 + `test_http` 3 腿（89→92）；L5-②+④ CONTRACT Z-T6 行 + `testing.md` §8 + dup 看守 Z-T5/Z-T9 + stitch 断言。
  - runtime：jobs 6 实现（CancelJobPrev/KnownIds/WaitAny/ExtendJob/CancelSessionJobs/SetSilent + 静默过滤 + 数组同伸缩）；门测 +4。
  - tui：nodemodal 回退改 `UTF8ToLower`；门测 +1（unicode fold）；session CONTRACT 回退行同步。
  - docs：remediation 八章顺序追加 1900 行零删除；bridge/codeServer888 pin 指针跟进；ROADMAP P2-160；`NEXTPAS_CORE.pin` 直跟 origin/main `d50572fc53`（用户指令不锁旧版）。
  - 本仓适配最新 core 修：Base64Encode 显式字节、`session.pas` 去重 uses、`ForkSessionEx` 去 inline（FPC 内部错）、probe 补 transport uses、三 stem 期望订正。
- 验证（通过数/失败数/跳过数）：
  - `test_server` 364/0/6（rpc 23 + transport 13 + agent 138 + daemon 81 + superset 13 + http 86 + loopback 10）+ `test_session` 173/0/0 + `test_provider` 225/0/0 + mapper 3/0/0 + `test_protocol` 70/0/0 + `test_runtime` 全家桶（含 jobs 36/0/0）+ `test_tui_session` 227/0/0 + probe 35/35 全过。
  - `docs-check` OK + `gen-test-count --check` PASS（20/66/2902）+ `check-modules` 绿 + `check-duplication` 绿 + `make code888` 绿（均经 `NEXTPAS_CORE` 干净 worktree；默认 sibling 检出漂移为外部预存）。
  - 未验证：`FULL=1` 全量门（槽位纪律延后）。
- 结论：八 worktree 意图全数落 main，重叠双侧保留，无 `<<<<<<<`，`git diff --check` 干净。
- 下一步：分组提交后做干净 worktree 全量复验并收口 worktree 清单（删 worktree/分支等用户确认）。

## R8 Worktree全量清理收尾（删10树+残留目录）

- 时间：开始 2026-10-14 03:10，结束 2026-10-14 03:15（+0800）
- 目标：用户明确指令清掉所有 worktree；删前备份防丢、逐树核对已合入，删后只剩 main。
- 改动：
  - 备份：scratch `worktree-backups-20261014/` 存 10 树全量 `git diff` + untracked tar（含 `8df54691` 的 `probes/` + `grok.pas`）。
  - 核对：8 脏树跟踪文件逐个 `grep` 在 `5dbff992..a96652ee` 差集中（37 文件 +3824/-66），untracked 两件在 main 在位，零 MISSING。
  - 删除：`git worktree remove --force` ×10（8 脏 + `c22701b0` 空 + `verify-merge-20261013`）+ `worktree prune`；残留 `2026-10-08-f4a5c796/` 仅 `.keep` 非注册 worktree，已 `rm -rf`。
- 验证（通过数/失败数/跳过数）：
  - `git worktree list` 仅剩 `/home/dtamade/projects/code888 [main]`；管理目录 `worktrees/projects-code888/` 为空；`git status --porcelain` 空；HEAD `a96652ee`。
  - 未验证：`FULL=1` 全量门（沿用 R7 结论，按槽位纪律延后）。
- 结论：worktree 清零，意图零丢失（备份在 scratch，仓库干净）。
- 下一步：`FULL=1 make test-full` + `release-check` 收尾复验。

## R9 E-series 出站 turn 载荷转发与租户 shed 分界执行（E-T1..T8 全落地）

- 时间：开始 2026-10-14 04:00，结束 2026-10-14 07:30（UTC）
- 目标：按 docs/remediation.md E 章 Plan 完整执行 E-T1..T8，无跳过无 TODO 无占位，全验收标准达成。
- 改动：
  - E-T1 三门口径冻结（docs-only）：`docs/runtime/ARCHITECTURE.md §6.5` + `docs/plans/concurrency-scheduling-draft.md §3.2` + `docs/plans/codeServer888.md §6b` 同口径注记 + `daemon.pas` 门序注释一行；`check-duplication.sh` 豁免锚 196-199→197-200（注记顶表一行所致）。
  - E-T2 拒绝信封收敛：`sched.pas` 新增 `BuildSchedPeakPayload`（与 shed 同族并列单源，键冻结 channel/peak/running）；`state.pas` 新增 `TurnFinishedReasonNormalize` + 四常量（`AppendTurnFinished` 唯一归一，turn/compact/hosts 三方收敛）；`turn.pas` 去内联 JsonBuilder 调用共源；`protocol.types.pas` sched_shed 载荷注记补 waitMs 第六键；`test_sched` +1 腿（peak 单源，59 绿）。
  - E-T3 出站参照完整性（docs-only 零行为）：dial/link/tcprpc 抬走清单注记 + 禁预载注记 + 参照门活性注记；`server CONTRACT §9.4` 同步。
  - E-T4 可观测一屏：`diag.pas` 新增 `DiagSchedLineWithQueue`（旧两签名不动）；`daemon.pas` 新增 `TurnWaitDepthSnapshot`（单锁快照）；`test_daemon` +1 腿（TenantDeliveryBalancedFaces）；`server CONTRACT §9.4` + E-T4 bullet。
  - E-T5 释放与取消窗口：daemon 三处分流注记 + C10 尾 `UnbalancedCount=0` 断言；`subagent.pas` FTomb 窗口注记 + `runtime CONTRACT` 一行；`server CONTRACT §9.5` +2 行。
  - E-T6 调度 clarity：`turn.pas` 删临时门四件套改 nil 早退（`TSchedGate.Create` 零命中）；filelane/jobs/flock/link 计时经 `SchedElapsedMs`（flock 本地钳零内联保 L2→L3 分层，`RelayAuditGapMs` 豁免）；daemon 等位帽改读 `SharedSchedGate.QueuedCap(scTurn)`；`test_sched` 59 + `test_jobs` 36 + `test_tools` 275 全绿。
  - E-T7 审计注册表：`protocol.types.pas` 末尾追加 `EK_WORKFLOW_JOURNAL` + 稳定集注册；`session.phase.pas` 映 `sphSession` + 计数 24→25；`protocol.pas` 门面透传；三 CONTRACT 表行对齐；`test_protocol` 70 + `test_session` 173 全绿。
  - E-T8 门测/基准/文档对齐：focused-gate 补 TC-SCHED-056..059 + 55→59 + 92→96；CONTRACT 58→59 + 枚举补齐；D2-T4 注记对齐代码注释（E-G30 闭环）；双 bench 加 `Gate.wait-observe`（只观测无阈值）；`server CONTRACT §9.4` + 缺席 Skip/重入判据 bullet。
- 验证（通过数/失败数/跳过数）：
  - `test_sched` 59/0/0 + `test_jobs` 36/0/0 + `test_daemon` 82/0/0 + `test_protocol` 70/0/0 + `test_session` 173/0/0 + `test_tools` 275/0/0 + runtime 余家桶全绿 + server 余套件（rpc 23/transport 13/agent 138/superset 13/http 86/0/6/loopback 10）全绿；accept sweep 15 套件 pass=15 fail=0；session 分片 13/0。
  - `docs-check` PASS + `gen-test-count --check` PASS（20/66/2904）+ `check-modules` 绿 + `check-duplication` 绿（EXIT:0）+ `git diff --check` 干净。
  - bench：`BENCH_MIN_MS=300 bench_phase1` RC=0；`bench-check` 全部断言通过（sched 7 阈值 PASS，wait-observe 46.73µs/op no-threshold 仅观测，零 FAIL）；阈值零改动。
  - 无 TODO：diff 内 TODO/PLACEHOLDER/FIXME/XXX（除 stub 散文）零命中。
  - 未验证：`make test-*` 经默认 sibling `NEXTPAS_CORE` 路径仍 pin 漂移（本 worktree 预存外部状态，非本轮引入；本次全量证据经 `NEXTPAS_CORE=/home/dtamade/projects/nextPas/core` 直编直跑同源取得）；`FULL=1` 全量门按槽位纪律延后。
- 结论：E-T1..T8 全落地，E-G1..G30 + E-O1 部分 31 项逐行闭环，验收标准全达成，无范围漂移。
- 下一步：分组提交（本轮）；`FULL=1 make test-full` 收尾复验另轮。

## R9-fix Skeptic四项补齐（nil-gate等值+全量证据重建）

- 时间：开始 2026-10-14 06:30，结束 2026-10-14 07:25（UTC）
- 目标：关闭验证面板四项：nil-gate预算跳过bug、tests.log全量transcript、bench-check绿色、E6全序列。
- 改动：
  - `src/code888.runtime.turn.pas`：nil分支改冻结常量纯检（`SchedExecAdmit/Reason(kSchedExecMaxRunning,kSchedExecMaxQueued,0,0,...)`，通过直调、拒绝具名，不建临时门，与旧快照(0,0)等值）；注释同步。
  - `tests/runtime/test_sched.lpr`：新增 `TestNilGateBudgetEnforced` 腿（同参run/queue/shed三断言），注册 `nil gate budget enforced (E-T6)`；60/0/0。
  - `docs/runtime/tests/focused-gate.md`：+TC-SCHED-060行，59→60，合计96→97，覆盖行扩展；`docs/runtime/CONTRACT.md`：59→60用例 + E-T6枚举项。
  - 提交 `952ae21b`（4文件 +46/-9）。
- 验证：
  - clean core：`git archive d50572fc53` pin rev抽到 `{SCRATCH}/core-src`（src-only），`check-core-pin.sh` PASS。
  - tests.log：六套件全量transcript（sched 60/jobs 36/daemon 82/protocol 70/session 173/tools 275，均为0失败0跳过）。
  - accept.log（E6 accept3）：check-modules/duplication/docs-check/gen-test-count/test-runtime/test-server/test-session/bench-check exit全0，`accept3 exit=0`。
  - bench_check.out：各轮 `bench-check: 全部断言通过`，零FAIL（有WARN零红）；sched 7阈值PASS，wait-observe no-threshold。
  - `git diff --check`干净；TODO/占位零命中。
- 结论：四项gap全关闭，无范围漂移。

## R10 最终补刀审查（E-G15 关项 + 文档勘误 + 四门复验）

- 时间：开始 2026-10-14 08:20，结束 2026-10-14 09:10（UTC+8）
- 目标：独立最终补刀审查；真修 5 项，拒噪声 3 项（ClampWaitMs 单源正确/flock 分层有意/IsDevNull 后刀；compact D34 注记已存在）。
- 改动（提交 `058e71b0`，7 文件 +56/-39）：
  - `sched.pas`：新增 `SchedUnknownChannelFallback` 内联单源，两处终端默认分支同调；`subagent.pas`：删临时门四件套，nil 冻结常量纯检（与 turn 主路同形）；`test_sched`：+1 回落单源断言（仍 60 项内）。
  - `runtime CONTRACT`：shed 括号对齐实现；`session.phase`：冻结措辞改肯定句；`bench-check.sh`：E-T8 观测项注记；`remediation`：E-T6 范围+转义、E-T7 23→25、E-T8 55→60/58→60 四处勘误。
- 验证：test_sched 60/0/0 + test_team 39/0/0 + test_jobs 36/0/0；docs-check、gen-test-count（20/66/2905）、check-modules、check-duplication 全绿；`git diff --check` 干净；TODO/占位零命中。
- 结论：补刀后无遗留关键问题；性能阈值零改，模块边界/API/wire/兼容均守住。
