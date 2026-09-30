# Subagents 数据源（S32 首项）— 计划

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 状态：**DONE（2026-08-11）**。登记：ROADMAP M13 S32+ 首项。
> 背景：S15 子代理面板渲染已就绪（状态点/名称/耗时），但数据源诚实留空——runtime 无 subagent 概念。

## 1. 需求

- LLM 通过工具调用启动子代理（独立任务上下文），子代理运行可见（主会话流 + 右栏面板）
- TUI 右栏 Subagents 面板从快照派生：Id / 任务名 / 状态（Running/Done/Failed）/ 耗时

## 2. 三家对照（关键设计 · 强制）

| 仓 | 实现 | 借鉴 / 拒绝 |
|----|------|-------------|
| `~/projects/codex` | subagent 在 server 侧管理（LLM 无可见 subagent 工具），任务概览与主流分离 | 拒绝：LLM 不可驱动子代理，与「agent 工具」语义不符 |
| `~/projects/opencode` | `task` 工具：LLM 可见，独立上下文 + 独立消息流，TUI 子面板呈现 | **借鉴**：LLM 可见 `run_agent` 工具 + 独立子上下文 + 面板派生可见 |
| `~/projects/grok-build` | 无 subagent 概念 | 拒绝 |

**关键决策**：

- **D1 工具名/形状**：`run_agent`（input `{"prompt": "…"}`），LLM 可见（teVisible），说明「启动子代理执行独立任务」。
- **D2 执行模型**：runtime 内嵌套 turn——独立消息上下文（[user(prompt)] + 工具循环），**共享** provider/工具集/取消源/流观察者（子代理内容天然流式进主会话，codex 主从分离被拒）；**不碰主状态机**（子代理期间主 turn 停留 asExecuting）。
- **D3 可见工具**：子代理可见工具 = 主可见工具剔除 `run_agent`（禁止孙代递归，深度 1 层；文档写明取舍）。
- **D4 错误/取消**：子代理失败 → tool_result{ok:false, error}；FTurnCancel 传播（取消打断子代理轮次）。
- **D5 面板派生**：纯函数 `TuiSideFromSnapshot` 扩展——收集 `run_agent` tool_use，按「同消息后 / 全局扫描」配对 tool_result（同 TuiTodoFromSnapshot 模式）：未配对 → Running，配对 ok → Done，失败 → Failed；耗时用消息序号换算相对秒（消息无时间戳字段，展示级近似；文档写明）。
- **D6 预算**：子代理不做 token 预算检查（主 turn 预算管全局出口）；工具轮次上限与主 turn 同限（防失控）。

### 2.1 控制面修订（2026-08-14 对照登记 · M8 子代理控制面后移候选）

> 对照：codex `AgentControl` / `ThreadManagerState` 弱引用（主/子不互相强持）。
> **不动既有 DONE 语义**（S32+ 面板/派生已 DONE）；下列为 M8 ④ 子代理控制面候选，落地须另行 §0.3 对照后显式修订。

- **run_agent 由「函数调用式嵌套」→「薄控制句柄 + Weak 注册表」**：
  - spawn 返回**控制句柄**（id + Weak 引用；主 turn 不持有子代理生命周期所有权）
  - **事件轨做持久注册表**（子代理生命周期事件 `subagent_start/stop` 落 session 事件轨，重启可重建面板状态）
  - interrupt / status 订阅经句柄（主体语义仍在 runtime；tui 只读呈现）
  - 共享预算 / 取消源不变（D4 / D6 语义保持）

## 3. 模块改动

- `code888.tools`：`TOOL_RUN_AGENT = 'run_agent'` + `RegisterToolCap`（schema {prompt}，group agent）。
- `code888.runtime`：
  - `RunSubagentText(const APrompt: string; out AOut: string; out AOk: Boolean)`（私有）
  - `SubagentCompletion`（Lite：直接传消息清单，无 compaction；provider 错误 → 失败返回）
  - 工具循环 `run_agent` 特判（串行路径；并行任务收集排除该工具）
- `code888.tui.session`：`TuiSideFromSnapshot` 派生 Subagents。

## 4. 测试

- `test_app`（或 session）：派生纯函数——含 run_agent 的 tool_use/tool_result 快照 → 状态/配对断言
- `test_phase1`：多步 fake provider（首步返 run_agent tool_use，次步返子代理最终文本）→ 嵌套 turn 结果 = 子代理文本
- 全量 31+ 套件绿；ROADMAP S32 登记
