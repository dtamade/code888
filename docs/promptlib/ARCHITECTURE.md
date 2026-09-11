# promptlib ARCHITECTURE.md

> code888/promptlib — 位置、数据流与交界

## 1. 模块位置

```
nextpas.core.text.utf8   （唯一依赖：UTF-8 解码）
      ↑
code888.promptlib        （L2，纯函数 + 内置数据）
      ↑
code888.tui.complete     （第四源 csPrompt，单向消费）
```

`check-modules` layer 4 侧用、被用方向 tui→promptlib only。

## 2. 数据流

```
输入文本 → TuiPromptLangOf → lang
(filter, lang, max) → TuiPromptCandidates → TPromptCandidate[]（中性）
  → tui.complete 映射为 TCompletionEntry(csPrompt) → 面板呈现 → Tab 采纳替换
```

词库 `FPromptLibrary` 惰性构建一次后缓存；读侧无锁（引用计数数组，UI 单线程写）。

## 3. 邻层交界

| 邻模块 | 关系 | 约束 |
|--------|------|------|
| `tui.complete` | 消费候选为第四源 | promptlib 不知道 complete；映射在 tui 侧 |
| `tui.session` | 触发阈值（≥1 字）与采纳 | 复用 S33 替换基建 |
| core.text.utf8 | 解码/语言判定原语 | 不自研 UTF-8 |

## 4. 匹配语义说明

双向子串（输入可长于关键词，如“重构一下”含“重构”）；前缀双向优先。en 2 字符阈值防单字母噪音
（'a' 命中 'what'）；zh/ja 1 字意图词是核心场景故放行。详见设计文档 §1。

## 5. 变更流程

1. 改词库/语义 → 2. 同步模块门测（先红）→ 3. 跑消费侧三套件
  （test_promptlib/test_complete/test_session）→ 4. 全量门测 → 5. ROADMAP §8。
