# version/README.md

> **状态**：Truth source-contract · 门测 `make test-version` · 权威 [`CONTRACT`](./CONTRACT.md) · 进度 [`../plans/ROADMAP.md`](../plans/ROADMAP.md) §1.3
> code888/version — 纯常量单源（L2）

## 1. 模块职责

version 是全仓**魔法数字的唯一出处**：产品标识、区间钳制、容量上限、渲染预算等 150+ 常量全部在此声明，各消费方只 `uses` 不重定义。目标是改一个数字只改一处，漂移由门测当场抓获。

## 2. 常量家族

| 家族 | 前缀 | 说明 |
|------|------|------|
| 身份 | `CODE888_NAME/VERSION/PHASE` + `Code888VersionLine` | 产品名、版本、阶段；版本行唯一组装点 |
| 区间钳制 | `CODE888_INTERVAL_*` | runner/launch/cli/statusproc 共用 1..86400 秒，缺省 10s |
| 状态行 | `CODE888_STATUS_*` | 两侧留白、外进程执行上限、输出帽、失败绘制门限 |
| 容量 | `CODE888_*_MAX_BYTES/_MAX_COUNT/_BATCH` | patch 10MB、fold 1MiB、帧头 8MiB、事件攒批 64 等 |
| 工具/注入 | `CODE888_TOOL_*/TODO/PLAN/INJECT_*` | 工具输出 2000 行/64KiB（L6 codeServer888 §5b 修订刀已对齐）、exec 默认 2min 上限 1h、todo 64、plan 8192 字 |
| 韧性 | `CODE888_LLM_RETRY_CAP_MS`、`CODE888_SSE_*` | 重试 10s 帽、SSE 错误体 1MiB/5s 收敛、idle 120s 看门狗 |
| 渲染 | `CODE888_MERMAID_*/MOTION_*/LAYOUT_*/SCROLL_*/TICK_*/TOKENS_D*` | mermaid/动效/布局/滚动节拍/token 千分位 |
| 文件面 | `CODE888_TUI_FILE_PREVIEW_MAX_ROWS/_MAX_BYTES/_FLATTEN_MAX` | 文本预览 32 行/单行 32KiB/拍平 100K（FM-G/FM-F，filepane 配额单源） |
| 阈值 | `CODE888_PROVIDER_*/HOOKS_*/THEME_*` | 默认模型、hooks 容量/门限、主题对比度与细粒度双轨 |
| 调度 | `CODE888_TURN_POOL_CAP` | turn 池容量护栏单源（= sched TurnCaps.MaxRunning = daemon turn 池 workers，D 章 T2） |
| 服务端 | `CODE888_SERVER_*` | 列表 64、预览 80 字、writer 排空 5s |
| 字形 | `CODE888_TUI_MERMAID_FRAME_*`、`CODE888_TUI_MODAL_ACT_COUNT` | mermaid 框线、模态动作数 |

## 3. 公开入口

| 入口类别 | 名称 | 说明 | 文档 |
|----------|------|------|------|
| 常量 | `CODE888_*` | 全部大写常量，见上表 | [CONTRACT.md](CONTRACT.md) §2 |
| 函数 | `Code888VersionLine` | 版本行组装（唯一可执行体） | [CONTRACT.md](CONTRACT.md) §2 |

完整不变量与 pin 政策见 **[CONTRACT.md](CONTRACT.md)**。位置与消费关系见 **[ARCHITECTURE.md](ARCHITECTURE.md)**。

## 4. 典型用法

```pascal
uses code888.version;
if N > CODE888_TODO_MAX_ITEMS then ...;
WriteLn(Code888VersionLine);
```

## 5. 依赖与边界

- **零依赖**：无 code888 / 无 core / 无 IO（`check-modules` layer 1；纯编译期常量）。
- 消费方（cli/runtime/hooks/tui/server/provider/tools）只读引用，禁止本地重定义同义常量。
- 新增常量：先补 `tests/version` pin，再加消费方引用。

## 6. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](CONTRACT.md) | 公开表面、不变量、pin 政策（改代码前必读） |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 模块位置、消费关系、单源理由 |
| [tests/focused-gate.md](tests/focused-gate.md) | 编译/pin/不变量门与覆盖对照 |
| [../design-conventions.md](../design-conventions.md) | 文档契约 §6、决策表 §7 |
| [../module-registry.md](../module-registry.md) | version 行：Truth source-contract、零依赖登记 |
| [../plans/ROADMAP.md](../plans/ROADMAP.md) | 进度权威；§8 门测计数 |
---

本文件作为 version 层导航。后续所有模块契约都必须与此对齐。
