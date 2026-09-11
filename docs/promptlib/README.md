# promptlib/README.md

> **状态**：Truth source-contract · 门测 `make test-promptlib-contract`（消费侧 `test_promptlib` 另见 tui） · 权威 [`CONTRACT`](./CONTRACT.md) · 进度 [`../plans/ROADMAP.md`](../plans/ROADMAP.md) §1.3
> code888/promptlib — 内置提示词补全库（L2，M13 S34）

## 1. 模块职责

输入意图词（如「重构」「行」）→ 从内置多语言词库匹配任务提示模板 → 候选列表（补全面板呈现，Tab 采纳）。
纯函数 + 内置数据，无 IO。设计源见 [`../plans/prompt-library.md`](../plans/prompt-library.md)（三家对照结论：原创形态）。

## 2. 核心概念

- **语言判定**（`TuiPromptLangOf`）：扫输入第一处非 ASCII——假名→ja（优先，日语常含汉字）、CJK→zh、其余→en。
- **匹配**：关键词子串匹配，前缀命中优先；同级按词库声明序。en 至少 2 字符（单字母噪音），zh/ja 1 字即触发。
- **中性候选**（`TPromptCandidate`）：无 TUI 依赖，TUI 侧映射为 `TCompletionEntry`（`csPrompt`）。
- **词库规范**：8 意图 × 3 语言 = 24 条；每条完整可执行任务；keywords 3–6 个；en/zh 必配。

## 3. 公开入口

| 入口类别 | 名称 | 说明 | 文档 |
|----------|------|------|------|
| 类型 | `TPromptLang` / `TTuiPromptEntry` / `TPromptCandidate` | 语言/词库条目/中性候选 | [CONTRACT.md](CONTRACT.md) §2 |
| 函数 | `TuiPromptLangOf` / `TuiPromptCandidates` / `TuiPromptLibrary` | 判定/候选/词库只读 | [CONTRACT.md](CONTRACT.md) §2 |
| 原语 | `TuiPromptIsSubstr` / `TuiPromptIsPrefix` / `TuiPromptCharCount` | 匹配原语（B126 直测） | [CONTRACT.md](CONTRACT.md) §2 |

## 4. 典型用法

```pascal
uses code888.promptlib;
Lang := TuiPromptLangOf(Filter);            // plZh
Cands := TuiPromptCandidates(Filter, Lang, 8);
```

## 5. 依赖与边界

- 仅 `nextpas.core.text.utf8`；禁止依赖 `tui.complete`（方向 tui→promptlib）。
- 消费方：`tui.complete`（第四源 csPrompt）。词库惰性构建一次后缓存。
- 新增词条必读设计文档 §3 规范（完整任务 + 本语言意图词）。

## 6. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](CONTRACT.md) | 公开表面、不变量（改代码前必读） |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 位置、数据流、与 tui 交界 |
| [tests/focused-gate.md](tests/focused-gate.md) | 门测试与覆盖对照 |
| [../plans/prompt-library.md](../plans/prompt-library.md) | 产品语义、三家对照、词库表（设计权威） |
| [../module-registry.md](../module-registry.md) | promptlib 行：Truth source-contract |
---

本文件作为 promptlib 层导航。后续所有模块契约都必须与此对齐。
