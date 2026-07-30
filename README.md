# code888

**在 [nextpas.core](../nextPas/core) 之上的 agent 运行时**（Pascal / nextpas 范式）。

```text
code888.*  = agent 语义 + 自写 LLM 协议适配
     ↓
nextpas.core.* = 唯一底层能力（http / git / tui / toml / fs / json / …）
```

## 当前站位

| | |
|--|--|
| **现在** | Phase **1** DONE（空壳：version / Fake 空转 / `make test-phase1`） |
| **下一刀** | Phase **1.x** 会话落盘（`events.jsonl` + CLI `-r`） |
| **再往后** | Phase **2** mock 双协议流式 → 3 tools → … |
| **权威路线图** | [`docs/plans/ROADMAP.md`](docs/plans/ROADMAP.md) |

## 先读

| 文档 | 用途 |
|------|------|
| [`docs/plans/ROADMAP.md`](docs/plans/ROADMAP.md) | **开发路线图（下一刀）** |
| [`docs/design-conventions.md`](docs/design-conventions.md) | §0 公理 + 决策 D1–D28 |
| [`docs/nextpas-core-bridge.md`](docs/nextpas-core-bridge.md) | 如何 uses core、反哺 |
| [`docs/module-registry.md`](docs/module-registry.md) | 模块 × core facade |
| [`docs/plans/phase1x.md`](docs/plans/phase1x.md) | 当前 NEXT 详文 |
| [`docs/plans/phase2.md`](docs/plans/phase2.md) | 其后 Provider 计划 |
| [`docs/README.md`](docs/README.md) | 文档全图 |

`grok-build` / `codex` 仅可选产品灵感，**不是依赖**。

## 构建 / 测试 / 基准

```text
make code888          # build/bin/code888
make test-phase1      # nextpas.core.test
make bench-phase1     # nextpas.core.bench（可选；BENCH_MIN_MS=1000 加长）
make version
```

- unit path 默认 sibling `../nextPas/core/src`（覆盖：`NEXTPAS_CORE=/path/to/nextPas/core`）  
- **测试只认** `nextpas.core.test`；**基准只认** `nextpas.core.bench`  
- **禁止** code888 直链 libgit2 / 平台 HTTP / 厂商 SDK / 第二套 test·bench 框架  
