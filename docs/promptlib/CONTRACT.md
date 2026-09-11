# promptlib CONTRACT.md

> code888/promptlib — 内置提示词补全库契约（L2，M13 S34）
> 设计权威 [`../plans/prompt-library.md`](../plans/prompt-library.md)；Truth **source-contract**。

## 1. 模块职责

纯函数 + 内置数据：语言判定、候选匹配、词库只读。无 IO，无状态（除词库惰性缓存）。

## 2. 公开表面

```pascal
type TPromptLang = (plEn, plZh, plJa);
type TPromptCandidate = record Text, Detail: string; end;
type TTuiPromptEntry = record
  Lang: TPromptLang; Text, Hint, Group: string; Keywords: array of string;
end;
function TuiPromptLangOf(const AFilter: string): TPromptLang;
function TuiPromptCandidates(const AFilter: string; ALang: TPromptLang;
  AMax: Integer): TPromptCandidateArray;
function TuiPromptLibrary: TTuiPromptEntryArray;
function TuiPromptIsSubstr / TuiPromptIsPrefix / TuiPromptCharCount ...
```

## 3. 不变量

1. **词库形状**：24 条 = 8 意图 × 3 语言；组声明序 code→…→summarize；每组 en/zh 必配。
2. **条目规格**：keywords 3–6 个；Text/Hint 非空；每条完整可执行任务。
3. **匹配语义**：前缀优先于子串；同桶词库声明序；结果数 ≤ AMax；仅当前语言。
4. **阈值**：空过滤无候选；en 需 ≥2 字符；zh/ja 1 字可触发。
5. **中性**：候选记录无 TUI 类型；纯函数（同输入同输出；缓存不可观察）。
6. **鲁棒**：畸形 UTF-8 尾部停止扫描不崩溃；空/纯 ASCII → en。

## 4. 错误契约

无。本模块不抛异常（无输入校验失败面：坏输入全部映射为 en/空候选）。

## 5. 变更政策

- 加词条：守 §3.1–§3.2 + 设计文档 §3 规范，同步加 pin（先红后绿）。
- 改匹配语义：先改门测再改实现；消费侧 `tests/tui/test_promptlib` 同步跑。
- 删词条前全仓 grep 零引用（消费侧 pin 可能钉住特定提示）。

## 6. 升格记录

- 2026-09-11：四件套补齐 + `make test-promptlib-contract` 6/6 绿 → Truth 由待定升格为
  source-contract；附带补齐 6 词条 keywords 至 3 个（门测首跑红暴露与 §3 规范分叉，已修源码）。
