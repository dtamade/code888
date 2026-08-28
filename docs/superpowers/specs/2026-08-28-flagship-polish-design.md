# 旗舰抛光·零挂账硬化设计（K109）

> 日期 2026-08-28 · 前置 K108 · 目标：状态行域收官后全仓硬化，以五维（性能/高级感/复用度/稳定性/完整性）可量化收口
> 对照：codex / opencode / grok-build 全量 DONE 后的硬化共识；本设计不新增用户面功能

## 1. 背景与问题

M1-M13 全 DONE，K103-K108 状态行域（command/零分配/单槽常驻0阻塞/hooks分级/stdin JSON+BASH_ENV/padding 16）已全清，增量队列为空。剩余两类挂账：
- 有意不做：D5 watchdog / D6 来源限制（单槽超时已覆盖 vs 多命令段/远程配置触发，不实现）
- 临时债务：`nextPas/.worktrees/core-db` 覆盖 `NEXTPAS_CORE`（K60 遗留），`make test` 默认 core 在无 `build/bin/code888` 时 doctor 1 failed（119 passed 1 failed），靠 `NEXTPAS_CORE=db` 绕过

需一次“抛光”把复用度/性能闸/稳定性/完整性四维硬收口，零新域、零新依赖。

## 2. 对照择优

- grok-build / codex / opencode 均无共享单槽原语双域复用先例；code888 K104 已抽 `TSingleSlotRunner<T>` 并在 K105 量化胜出（100 pumps <5ms、Strip 320MB/s >50MB/s、idle-zero 190ns），复用到 hooks 满足 K82 双消费者下沉判据（第二消费者）
- grok-build bench.md 50-200µs/frame、500µs 异常线；code888 PERFORMANCE §4.1 已超（打字帧 2.08µs/视口 153µs），但阈分散未单点可机器守护，违 next-plans §0.1
- 三家均无 worktree 临时依赖残留；AGENTS.md §7 要求“最后清理新开的 worktree”

## 3. 设计分段

### §1 复用度收敛 — TSingleSlotRunner 双域复用

- `code888.hooks.executor.THookExecutorImpl` 内 `FRunner: TSingleSlotRunner<THookJob>`（THookJob 含 gate/stop 判别 + payload），`Fire/InvokeGate` 仅投递，执行由 Runner 常驻线程承载
- Gate 5s / Stop 600s 超时分级与 fail-closed→hfrBlocked 语义不变，`Shutdown` 委托 Runner
- 公开 API 零变化（`SetExternalExecutor` 注入点不变）
- 验收：`test_hooks` 新增 1 用例“单槽去重（100 Fire 仅 N 次执行）” + 复用 `test_runner` 既有用例；34 项全绿基线；辨别 2 轮红恢复

### §2 性能闸收紧

- `scripts/bench-check.sh` 新增第三阈 `tui.Buffer.SetString.full ≤500µs`（现 258µs，留 2× 余量），超线 fail
- `benchmarks/tui/bench_tui.lpr` 保持 11 项不变（YAGNI），仅阈收口
- 验收：`make bench-check` 2→3 阈全 PASS；阈中和改大→1 红恢复验证

### §3 稳定性清理

- 清理：`git worktree remove --force .worktrees/core-db` + 分支删除，`NEXTPAS_CORE` 回默认值 `$(abspath ../nextPas/core)`，`make test` 默认路径 120 passed 0 failed 为验收（已在 `make code888` 后实证）
- 加固：`Makefile` `test-phase1: code888` 增前置依赖，确保 doctor `build binary` 恒在；仅一行依赖
- 不做：core 本体新特性不回退，默认 core 已含 K97/K60 合 main

### §4 完整性归档

- `reference-codebases.md` 状态行域 K108 字面已补，本刀仅补 `docs/plans/next-plans.md` §7 状态行条目 K108 后缀与 ROADMAP §8 对齐
- `docs/README.md`/`handover.md` 不复制数字（design-conventions §6.3），仅 ROADMAP §8 为权威
- 新 spec 即本文档，含四段 + 对照 + 验收四表，单独 commit

## 4. 非目标

- 不新增用户面功能/配置键/CLI 旗标
- 不新增 bench 场景（YAGNI）
- 不引入第二套 HttpClient / FPC RTL（bridge §4.1 底线）
- D5/D6 维持挂账不实现

## 5. 验收总表

| 维 | 门槛 |
|---|------|
| 性能 | `make bench-check` 3 阈全 PASS（idle-zero ≤10µs / Strip ≥50MB/s / SetString ≤500µs） |
| 复用度 | hooks 迁单槽后 `test_hooks` 35 项 + `test_runner` 2 项全绿 |
| 稳定性 | `make test` 默认 core 120 passed 0 failed + `git worktree list` 零残留 + `make check-modules 63` + `make docs-check` 全绿 |
| 完整性 | ROADMAP §8 / reference-codebases / next-plans 三处字面一致 + spec 归档 |
| 高级感 | 代码高级感：单槽原语双域复用零重复线程模型 |

## 6. 风险与回滚

- 线程模型切换风险由 2 轮辨别覆盖；阈收紧风险由“改大→1 红”覆盖；worktree 清理可 `git worktree add` 重建
- 任一门测红即回滚单段，不跨段摊改动
