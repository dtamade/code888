# code888

**Pascal 界旗舰级 AI coding agent 运行时** — 长在 [nextpas.core](../nextPas/core) 上。

```text
code888.*     = agent 语义 + 自写 LLM 协议（旗舰产品）
     ↓ 只 uses facade
nextpas.core.* = 唯一底层能力
```

**原则（详见 [`AGENTS.md`](AGENTS.md) / design-conventions §0）：**

1. 旗舰标准，不做玩具壳  
2. 实现只认 **nextpas.core**（**禁止 FPC RTL**；流用 **`IStream`**，不用 `Classes.TStream`）  
3. 关键设计对照 **codex · opencode · grok-build** 择优  
4. **按模块开发**（一模块一边界一门测；Phase 只是验收打包）

## 当前站位

| | |
|--|--|
| **工程节奏** | **按模块**（ROADMAP §1） |
| **现在** | P1 空壳已通；主攻队列 **M1 protocol → M2 session → M3 provider** |
| **下一刀** | **`protocol` 模块收口**（纯数据 + 模块门测） |
| **权威路线图** | [`docs/plans/ROADMAP.md`](docs/plans/ROADMAP.md) |

## 先读

| 文档 | 用途 |
|------|------|
| [`AGENTS.md`](AGENTS.md) | **开工纪律 / 旗舰 + 对照方法论** |
| [`docs/plans/ROADMAP.md`](docs/plans/ROADMAP.md) | 开发路线图（下一刀） |
| [`docs/design-conventions.md`](docs/design-conventions.md) | §0 双公理 + D1–D28 |
| [`docs/reference-codebases.md`](docs/reference-codebases.md) | codex / opencode / grok-build 对照 |
| [`docs/nextpas-core-bridge.md`](docs/nextpas-core-bridge.md) | 如何 uses core、反哺 |
| [`docs/module-registry.md`](docs/module-registry.md) | 模块 × core facade |
| [`docs/plans/phase1x.md`](docs/plans/phase1x.md) | 当前 NEXT 详文 |
| [`docs/README.md`](docs/README.md) | 文档全图 |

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
