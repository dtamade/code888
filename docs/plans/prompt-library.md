# 内置提示词补全（prompt library）— 设计文档

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 状态：**DONE（2026-08-11）**。登记：ROADMAP M13 S34。
> 动机（用户突发需求）：输入框键入单个意图词（如「行」「重构」）时，
> 从**内置提示词库**联想出完整任务提示，Tab/Enter 一条采纳——多国语言支持。

## 1. 产品语义

- 输入联想的对象是**任务提示模板**（非命令）：`重构这段代码…` / `Explain this…`
- 触发：词库关键词匹配（子串匹配；前缀加权）；**语言相关阈值**——zh/ja 1
  字意图词即可（「行」「コ」是核心场景），**en 至少 2 字符**（'a'/'t' 等
  单字母对 'what'/'test' 的子串命中噪音大）
- 语言判定近似：**假名优先**（含任意平/片假名 → ja；日语文本常带汉字）；
  纯汉字 → zh（「日本語」全汉字无法与中文区分，按 zh）；纯 emoji/拉丁 → en
- 采纳入画：候选 Text 替换当前输入词，单 undo 可回退（复用 S33 `ReplaceContent` 基建）
- 空态：无命中不弹面板（零噪音），无 `<3 字` 阈值限制（会话候选仍 3 字阈值）

## 2. 三家对照（关键设计 · 强制）

| 仓 | 相关能力 | 借鉴 / 拒绝 |
|----|----------|-------------|
| `~/projects/opencode` | `prompt_submit` / `prompt_stash` / `session_queued_prompts`（提示词暂存队列，批量提交） | 拒绝：是「存-提交」管理，非输入联想；未来可考虑 prompt queue 作为扩展 |
| `~/projects/codex` | slash 命令 + roles（预置系统提示角色） | 拒绝：命令+角色形态已由本仓 S33 slash 承担；提示库是文本联想互补面 |
| `~/projects/grok-build` | 无 | — |

**差异化结论**：三家均无「内置提示词库 + 关键词联想 + 多语言」形态——本设计为原创增量，
与 S33（命令/路径/会话三源）融合为**第四源提示词**（csPrompt），补全面板复用。

## 3. 架构

```
code888.promptlib（新，纯函数 + 内置数据）
  TTuiPromptEntry { Lang; Text; Keywords[]; Hint; Group }
  TuiPromptCandidates(AFilter, ALang, AMax) → 匹配+排序
  TuiPromptLangOf(AText) → CJK→zh / 假名→ja / 其余→en（扫码点，UTF-8 安全）

code888.tui.complete
  TCompletionSource + csPrompt；ckSession 分支并入提示词候选
  （提示词为全局内置库，无需注入——不扩 TuiCompletionBuild 签名）

code888.tui.session
  ComputeCompletion ckSession 分支：会话（≥3 字）→ 提示词（≥1 字）
  ApplyCompletionSelected 复用（csPrompt 走默认词替换）
```

- **语言**：`TuiPromptLangOf` 按输入文本第一处非 ASCII 文字一次性判定（CJK→zh；
  平/片假名→ja；其余→en）。多语言 = 词库按语言同意图多份条目；当前会话只呈现
  **当前语言**候选（不混语言）。
- **排序**：前缀命中 > 子串命中；同级按 Group 声明序（code → explain → refactor →
  debug → test → doc → review → summarize）；上限 8。
- **词库规范**（新增条目必读）：
  - 每条 = 一句完整任务（可执行），不变量：<素材引用> + <动作> + <产出形状>
  - Keywords 用该语言意图词（含近义），3-6 个/条
  - 语言不全不注册（en/zh 必配，ja 鼓励）
- **扩展（未来）**：用户自定义提示词目录（文件映射）复用同一匹配器——首版内置，
  接口已按 `TuiPromptCandidates(filter, lang, max)` 稳定。

## 4. 词库（v1：en/zh/ja × 8 意图）

| Group | en Text | zh Text | ja Text |
|-------|---------|---------|--------|
| code | Write code for: {意图}… | 编写代码：{意图}… | コードを書いて：{意图}… |
| explain | Explain what this code does… | 解释这段代码在做什么… | このコードを説明して… |
| refactor | Refactor this code, keep behavior… | 重构这段代码，保持行为不变… | このコードをリファクタして… |
| debug | Find why this fails and fix it… | 找出失败原因并修复… | 失敗原因を特定して修正… |
| test | Write tests covering edge cases… | 补测试覆盖边界情况… | エッジケースをカバーするテスト… |
| doc | Document usage and design… | 写文档说明用途与设计… | 使い方と設計をドキュメント化… |
| review | Review this code for defects… | 审查这段代码的问题… | このコードをレビューして… |
| summarize | Summarize this session… | 总结本次会话… | このセッションを要約して… |

## 5. 测试

- `test_promptlib`：语言检测（zh/ja/en 样例）/ 1 字触发（「行」→ refactor）/ 前缀优先排序 /
  子串命中 / 无命中空 / 上限 8 / 非当前语言不混入
- `test_complete`：ckSession 分支候选 = 会话 ∪ 提示词（命中才加）
- `test_session`：端到端——输入「重构」→ 面板弹出 → Tab 采纳 → editor 含提示全文 → Enter 发送

## 6. 验收

- test-promptlib / test-complete / test-session 全绿；全量 32 套件绿；smoke 6 轮回归
- ROADMAP S34 DONE 登记
