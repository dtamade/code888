# 三轴推进计划（草稿 · 待确认）

> **硬标准**：模块化 · 非常灵活 · 性能非常高（design-conventions §0.1）。
> **当前站位**：M1–M13 主链完成（全量 739 绿 / 13 目标 / 33 套件）；无 NEXT 模块；
> 已有模块化守护 `make check-modules`；剩余增量队列见 [ROADMAP §4](./ROADMAP.md#4-推荐下一刀现在)。
> 本文件是推进路线草稿，确认后以 ROADMAP §4 为权威开工。

## 0. 三轴守护补完（先让三条标准可机器守护）

| 刀 | 内容 | 服务 | 验收 |
|----|------|------|------|
| 0.1 | **`make bench-check` 性能回归门**：解析 bench 输出 + 阈值断言（打字帧 <5µs、10 万行视口 <500µs、ANSI 解析 ≥12MB/s 等，阈值取 PERFORMANCE.md 验收线余量），超线 fail | 性能 | ✅ DONE（2026-08-15：scripts/bench-check.sh + Makefile 目标；首跑 tui 9 项/phase1 3 项全 PASS——打字帧 2.0µs、视口 150µs、追加吞吐 40K ops/s） |
| 0.2 | **bench 场景扩面**：补 session compact/恢复、permission 裁决、config 热重载、server 并发基准 | 性能 | 性能覆盖核心路径，数字进 PERFORMANCE.md |

## 1. M13 tui 收口（Phase 6 → DONE）——性能验收打包

- ✅ **DONE（2026-08-15）**：DoD 逐条核对过（三区+slash+picker+子树搜索+对话对比）、tui 升 `DONE`（五词规范）
- 验收达成：test-tui 19 套件 187 绿 + 真 TTY 冒烟 smoke_tui.py 28 轮 + bench-check 关闸 + §8 登记
- 挂账：空闲 CPU 事件驱动待 app 事件循环集成后补测（PERFORMANCE.md §4.2，不阻塞收口）

## 2. M10 外部执行器实现落地——灵活旗舰

- ✅ **DONE（2026-08-15）**：module-registry 审查过（调度单元=core.thread 同步原语，拒 core.async/core.event）→ `code888.hooks.executor.THookExecutorImpl`（专用消费者线程 FIFO + gate 有界等待 fail-closed + Shutdown 排空）→ `SetExternalExecutor` 接线进 `Fire`（同步核冻结）→ 门测 6 项 EXEC-*（test_hooks 24→30，全量 739 绿）
- 验收：全量绿 + 异步化不破坏现有同步语义（未设置时行为与现状完全一致）

## 3. M5 git 更深语义——能力 + 性能

- diff 参数化（`--unified=N` / 路径过滤）、blame（性能敏感，补 bench）
- 验收：test-git 扩绿 + bench 登记

## 贯穿纪律

每刀：`make check-modules` + 门测 + `make docs-check` + ROADMAP §8 登记 + 小步 commit。

## 推荐开工序

1. **0.1 性能回归门**（最快、低风险、与模块化守护对称——「性能非常高」可守护）
2. **1 tui 收口**（✅ DONE 2026-08-15）
3. **2 外部执行器**（✅ DONE 2026-08-15）
4. **3 git 深化**（能力增强）
