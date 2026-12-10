# focused-gate.md

> code888/tools — 单元门测试（Phase 0）

## 目标

验证工具能力封装、`ToolSpec` 声明、注册/查找、`Invoke` 绑定、`PermissionClass` 裁决协作、以及 `WorkspaceCommand` 委托等语义。确保 tools 正确实现「能力优先、Exec 为 fallback」（见 [CONTRACT.md](../CONTRACT.md)、[ARCHITECTURE.md](../ARCHITECTURE.md)）。

本门确保：

- `Tool` / `ToolContext` / `ToolSpec` 可编译且字段与契约一致
- 每个工具必须声明 `PermissionClass`；裁决**不看工具名**
- Invoke 经 `ToolContext.logical_root` 隔离物理路径
- tools **不**直接 chdir / 不直接管理 worktree 生命周期

## 前置条件

- 编译工具链可用（FPC / 项目约定编译器）
- 依赖模块（protocol、workspace、workspace/permission）桩可用；runtime 以调用方桩出现
- 测试环境隔离：不依赖真实 git 仓库；文件桩可注入
- 已阅读 `CONTRACT.md` §2–§4 与 `ARCHITECTURE.md` §7

---

## 1. 编译测试

**TC-COMPILE-001**：tools 模块独立编译

| 输入 | 预期 |
|------|------|
| 编译 `code888.tools.*`（或等价 unit） | 编译成功，无错误 |

**TC-COMPILE-002**：`Tool` / `ToolSpec` 类型完整性

| 输入 | 预期 |
|------|------|
| 检查 `Tool` 记录 | 含 `name`、`spec: ToolSpec`、`Invoke` 字段（CONTRACT §2） |

**TC-COMPILE-003**：`ToolContext` 类型完整性

| 输入 | 预期 |
|------|------|
| 检查 `ToolContext` 记录 | 含 `logical_root`、`permission`（CONTRACT §2） |

**TC-COMPILE-004**：`ToolSpec` 四字段

| 输入 | 预期 |
|------|------|
| 检查 `ToolSpec` | 含 `name`、`input`（JSONSchema）、`class`（PermissionClass）、`sideeffect` |

**TC-COMPILE-005**：无上层反向 uses

| 输入 | 预期 |
|------|------|
| 静态检查 `uses` | 不出现 `code888.cli` / `code888.tui` / `code888.server` 作为 tools 实现依赖 |

---

## 2. 核心功能测试

### 2.1 ToolSpec 声明

**TC-FUNC-001**：ReadFile ToolSpec

| 输入 | 预期 |
|------|------|
| `ToolSpec{name: "ReadFile", input: path schema, class: Read, sideeffect: None}` | 合法声明；`class = Read` |

**TC-FUNC-002**：GitStatus ToolSpec

| 输入 | 预期 |
|------|------|
| `ToolSpec{name: "GitStatus", class: Read, …}` | 合法声明；语义只读 |

**TC-FUNC-003**：Workspace 类命令工具声明

| 输入 | 预期 |
|------|------|
| `ToolSpec{name: "WorktreeCreate" 或 "WorkspaceCommand", class: Meta 或约定 class}` | 合法；执行路径须委托 WorkspaceCommand（见 INV） |

**TC-DOMAIN-001**：缺 `PermissionClass` 的 Spec 非法

| 输入 | 预期 |
|------|------|
| 构造未声明 `class` 的 ToolSpec | 注册/校验失败或编译期不可表示；门测判非法 |

**TC-DOMAIN-002**：PermissionClass 全集可绑定

| 输入 | 预期 |
|------|------|
| 分别为 Pure / Read / Write / Exec / Net / Meta 声明工具 | 六类均可出现在 ToolSpec.class |

### 2.2 注册与查找

**TC-FUNC-004**：注册 ReadFile

| 输入 | 预期 |
|------|------|
| `RegisterTool("ReadFile", spec, Invoke)` | 成功（true / 无错误） |

**TC-FUNC-005**：按名查找

| 输入 | 预期 |
|------|------|
| `FindTool("ReadFile")` | 返回已注册 Tool 实例 |

**TC-FUNC-006**：未知工具

| 输入 | 预期 |
|------|------|
| `FindTool("Unknown")` | 返回 nil / 未找到语义 |

### 2.3 Invoke

**TC-FUNC-007**：ReadFile Invoke

| 输入 | 预期 |
|------|------|
| `tool.Invoke(ctx, {path: "src/main.pas"})`，ctx.logical_root 有效 | 返回 `ToolResult`；成功时 `ok=True` 且 output 有内容（桩） |

**TC-FUNC-008**：GitStatus Invoke

| 输入 | 预期 |
|------|------|
| `tool.Invoke(ctx, {})` | 返回结构化状态结果（非原始 shell 文本作为唯一形态） |

**TC-FUNC-009**：Workspace 命令工具 Invoke

| 输入 | 预期 |
|------|------|
| `tool.Invoke(ctx, {op: CreateWorktree, …})` | 发出/委托 `WorkspaceCommand`；返回结果或可观测事件语义，不直接 libgit2 |

### 2.4 与 Permission 协作

**TC-FUNC-010**：Read 类可自动放行路径

| 输入 | 预期 |
|------|------|
| 对 `class=Read` 的工具请求裁决（桩） | 默认允许 Invoke 进入执行（策略可配置，门测记录「可放行」语义） |

**TC-FUNC-011**：Write 类需更严策略

| 输入 | 预期 |
|------|------|
| 对 `class=Write` 请求裁决 | 默认更严（需确认 / deny），不得无条件等同 Pure |

**TC-DOMAIN-003**：裁决键仅为 PermissionClass

| 输入 | 预期 |
|------|------|
| 两工具不同 name、相同 class | 裁决结果一致（不因 name 字符串分支主路径） |

---

## 3. 边界测试

**TC-EDGE-001**：空 name 的 ToolSpec

| 输入 | 预期 |
|------|------|
| `ToolSpec{name: ""}` | 注册/校验失败；不进入可调用表 |

**TC-EDGE-002**：缺失 required 输入字段

| 输入 | 预期 |
|------|------|
| ReadFile Invoke 缺少 `path` | 返回失败 `ToolResult`（ok=False）或校验错误，不崩溃 |

**TC-EDGE-003**：非法 / 未知 PermissionClass 值

| 输入 | 预期 |
|------|------|
| 注入未定义 class | 拒绝注册或类型不可表示 |

**TC-EDGE-004**：同名工具重复注册

| 输入 | 预期 |
|------|------|
| 连续 `RegisterTool("ReadFile", …)` 两次 | 覆盖或显式错误（实现选定一种）；表中至多一条有效；不产生双重 Invoke |

**TC-EDGE-005**：logical_root 必须非空语义

| 输入 | 预期 |
|------|------|
| `ctx.logical_root` 为空调用需路径的工具 | 失败或拒绝；不得静默落到进程 cwd 作为业务根 |

**TC-EDGE-006**：Pure 类可并行提示

| 输入 | 预期 |
|------|------|
| `class=Pure` | 调度元数据允许并行（与 D6 / protocol 一致）；门测校验 class→并行映射表 |

**TC-EDGE-007**：Meta 类串行

| 输入 | 预期 |
|------|------|
| `class=Meta` | 映射为串行策略，不可与 Write 混为「自由并行」 |

**TC-EDGE-008**：Exec 为受控例外

| 输入 | 预期 |
|------|------|
| `class=Exec` 的 Shell 类工具 | 默认不自动放行；须白名单/显式策略（CONTRACT §3.3） |

---

## 4. 错误处理测试

**TC-ERR-001**：权限拒绝 → PermissionDenied 形态

| 输入 | 预期 |
|------|------|
| 裁决 deny 后仍尝试 Invoke 或由 runtime 短路 | 返回 PermissionDenied / `ToolResult.ok=False`，可回传 LLM 为 tool_result |

**TC-ERR-002**：Exec 工具被拒绝

| 输入 | 预期 |
|------|------|
| 未白名单的 ShellCommand Invoke | 拒绝执行；不产生真实进程副作用 |

**TC-ERR-003**：Invoke 失败含阶段信息

| 输入 | 预期 |
|------|------|
| 执行中抛错 / 返回错误 | `ToolResult.error` 含阶段（如 `Executing`），与 protocol 错误契约对齐 |

**TC-ERR-004**：缺少 logical_root 的明确失败

| 输入 | 预期 |
|------|------|
| ctx 无有效逻辑根 | 明确失败（错误码/异常/ok=False），不读写任意物理路径 |

**TC-ERR-005**：未知工具调用

| 输入 | 预期 |
|------|------|
| runtime 桩对未注册名 Invoke | 查找失败；不执行默认 Exec fallback 作为静默主路径 |

---

## 5. 不变量测试

**TC-INV-001**：工具必须声明 PermissionClass

| 验证方式 | 预期 |
|----------|------|
| 注册表抽检 | 表中每一 Tool 的 `spec.class` 已定义（CONTRACT §3.1） |

**TC-INV-002**：裁决不看工具名

| 输入 | 预期 |
|------|------|
| 同 class 不同 name / 同 name 不同 class（若允许覆盖） | 主路径分支键为 class；禁止 `if name = 'ReadFile'` 式权限特例作为唯一策略 |

**TC-INV-003**：Exec = 受控例外，非主模型

| 验证方式 | 预期 |
|----------|------|
| 工具目录审查 | 语义工具（GitStatus / ReadFile / Worktree*）为主；Exec/Shell 为 fallback 且受控 |

**TC-INV-004**：逻辑根隔离

| 验证方式 | 预期 |
|----------|------|
| Invoke 路径解析 | 业务路径相对 `ToolContext.logical_root`；不 chdir 到物理树 |

**TC-INV-005**：Workspace 变更经命令

| 验证方式 | 预期 |
|----------|------|
| WorktreeCreate/Apply 类工具 | 只发 `WorkspaceCommand`；不直接管理 worktree 生命周期 API |

**TC-INV-006**：tools 不感知 hooks 编排

| 验证方式 | 预期 |
|----------|------|
| 代码/架构审查 | PreToolUse/PostToolUse 由 runtime/hooks 编排；tools 单元无强制 hooks 回调依赖 |

---

## 6. 依赖约束测试

**TC-DEP-001**：禁止直接 chdir

| 验证方式 | 预期 |
|----------|------|
| 代码审查 | tools 实现无 chdir 作为工具副作用主路径 |

**TC-DEP-002**：禁止直接管理 worktree 生命周期

| 验证方式 | 预期 |
|----------|------|
| 代码审查 | 无绕过 workspace 的 create/remove worktree 调用 |

**TC-DEP-003**：类型依赖 protocol

| 验证方式 | 预期 |
|----------|------|
| uses / 类型来源 | `ToolSpec` / `ToolResult` / `PermissionClass` 与 protocol 一致，不平行定义第二套 |

**TC-DEP-004**：允许依赖方向

| 验证方式 | 预期 |
|----------|------|
| module-registry | 允许 protocol + workspace；Fetch 等 **实现内** `core.http`；禁止反向依赖 runtime/session/cli 实现业务；**禁止**直链 libgit2 / chdir |

**TC-DEP-005**：通用能力反哺边界

| 验证方式 | 预期 |
|----------|------|
| 设计抽检 | 纯 fs/git 查询若无 agent 语义，应落在 `nextpas.core`；tools 只保留语义封装 |

---

## 测试矩阵

| 测试类别 | 用例 ID 前缀 | 用例数 | 优先级 |
|----------|--------------|--------|--------|
| 编译测试 | TC-COMPILE | 5 | P0 |
| 核心功能 / 领域 | TC-FUNC / TC-DOMAIN | 14 | P0 |
| 边界测试 | TC-EDGE | 8 | P1 |
| 错误处理 | TC-ERR | 5 | P0 |
| 不变量 | TC-INV | 6 | P0 |
| 依赖约束 | TC-DEP | 5 | P1 |
| 路径锁 | TC-FLOCK | 7 | P0 |
| **合计** | — | **50** | — |

> **R712 终端未知会话文案单源（2026-10-15）**：`test_tools` 277→278（+1 `terminal unknown-session single-source`：纯面全串钉住 + 真路含入落面等值；首版裸等值红转含入绿；wire 零变）。
>
> **R716 终端未知 op 文案单源（2026-10-15）**：`test_tools` 278→279（+1 `terminal unknown-op single-source`：纯面全串钉住 + 真路含入落面等值；首跑 PTY 双 flake 红，隔离重跑转绿；wire 零变）。
>
> **R718 空 content 文案单源（2026-10-15）**：`test_tools` 279→280（+1 `empty content single-source`：纯面全串钉住 + 双真路含入落面等值；首跑即绿；wire 零变）。
>
> **R719 越根文案单源（2026-10-15）**：`test_tools` 280→281（+1 `outside-root single-source`：纯面全串钉住 + read/write 双真路含入落面等值；首版缺 uses 红转绿；wire 零变）。
>
> **R772 error-quad reason 三叶单源（2026-10-16）**：`test_k8` reason 直钉（全串 + 叶消费 + 纯函数消费；wire 零变）。
>
> **R773 behavior-version/mcp reason 双叶单源（2026-10-16）**：`test_k8` reason 直钉（全串 + 叶消费 + 纯函数消费；wire 零变）。
>
> **R774 terminal-state 六叶单源（2026-10-16）**：`test_tools` +1 `terminal-state single-source`（六常量全串钉住 + 纯函数消费叶；wire 零变）。
>
> **R775 terminal missing-field 前缀单源（2026-10-16）**：`test_tools` +1 `terminal missing-field single-source`（前缀全串 + 纯面全串钉住；wire 零变）。
>
> **R776 terminal session-exists 前缀单源（2026-10-16）**：`test_tools` +1 `terminal session-exists single-source`（前缀全串 + 纯面全串钉住；wire 零变）。
>
> **R777 terminal create-guard 双叶单源（2026-10-16）**：`test_tools` +1 `terminal create-guard single-source`（双常量全串 + 双纯面消费叶钉住；wire 零变）。
>
> **R778 terminal op-failed 四叶单源（2026-10-16）**：`test_tools` +1 `terminal op-failed single-source`（四常量全串 + 四纯面钉住；wire 零变）。
>
> **R779 terminal op-names 六叶单源（2026-10-16）**：`test_tools` +1 `terminal op-names single-source`（六常量全串钉住；wire 零变）。
>
> **R780 terminal json-keys 七叶单源（2026-10-16）**：`test_tools` +1 `terminal json-keys single-source`（七常量全串钉住；wire 零变）。
>
> **R781 terminal err 四叶单源（2026-10-16）**：`test_tools` +1 `terminal err single-source`（四常量全串 + 四纯面消费叶钉住；wire 零变）。
>
> **R782 terminal input-keys 十叶单源（2026-10-16）**：`test_tools` +1 `terminal input-keys single-source`（十常量全串钉住；wire 零变）。
>
> **R783 exec error 六叶单源（2026-10-16）**：`test_tools` +1 `exec error single-source`（六常量全串 + 五纯面钉住；wire 零变）。
>
> **R784 exec cmd-validation 五叶单源（2026-10-16）**：`test_tools` +1 `exec cmd-validation single-source`（常量全串 + 纯面钉住；wire 零变）。
>
> **R785 exec reviewer-denied 四叶单源（2026-10-16）**：`test_tools` +1 `exec reviewer-denied single-source`（四常量全串 + 四纯面钉住；wire 零变）。
>
> **R786 exec denied-limit 前缀单源（2026-10-16）**：`test_tools` +1 `exec denied-limit single-source`（前缀全串 + 纯面钉住；wire 零变）。
>
> **R787 exec oom-exit 双叶单源（2026-10-16）**：`test_tools` +1 `exec oom-exit single-source`（三常量全串 + 双纯面钉住；wire 零变）。
>
> **R788 exec output-limited 双叶单源（2026-10-16）**：`test_tools` +1 `exec output-limited single-source`（双常量全串 + 纯面钉住；wire 零变）。
>
> **R789 exec limit-base 五叶单源（2026-10-16）**：`test_tools` +1 `exec limit-base single-source`（五常量全串钉住；wire 零变）。
>
> **R790 exec in-keys 双叶单源（2026-10-16）**：`test_tools` +1 `exec in-keys single-source`（双常量全串钉住；wire 零变）。
>
> **R791 exec cls-names 四叶单源（2026-10-16）**：`test_tools` +1 `exec cls-names single-source`（四常量全串钉住；wire 零变）。
>
> **R792 exec which-keys 四叶单源（2026-10-16）**：`test_tools` +1 `exec which-keys single-source`（四常量全串钉住；wire 零变）。
>
> **R793 exec overflow-names 三叶单源（2026-10-16）**：`test_tools` +1 `exec overflow-names single-source`（三常量全串钉住；wire 零变）。
>
> **R794 exec probe-names 双叶单源（2026-10-16）**：`test_tools` +1 `exec probe-names single-source`（双常量全串钉住；wire 零变）。
>
> **R795 exec verdict-approve 单叶单源（2026-10-16）**：`test_tools` +1 `exec verdict-approve single-source`（单常量全串钉住；wire 零变）。
>
> **R796 exec risk-rm 双叶单源（2026-10-16）**：`test_tools` +1 `exec risk-rm single-source`（双常量全串钉住；wire 零变）。
>
> **R797 exec risk-rmroot 双叶单源（2026-10-16）**：`test_tools` +1 `exec risk-rmroot single-source`（双常量全串钉住；wire 零变）。
>
> **R798 exec risk-disk 三叶单源（2026-10-16）**：`test_tools` +1 `exec risk-disk single-source`（三常量全串钉住；wire 零变）。
>
> **R799 exec risk-fork 单叶单源（2026-10-16）**：`test_tools` +1 `exec risk-fork single-source`（单常量全串钉住；wire 零变）。
>
> **R800 exec risk-power 三叶单源（2026-10-16）**：`test_tools` +1 `exec risk-power single-source`（三常量全串钉住；wire 零变）。
>
> **R801 exec risk-dropdb 单叶单源（2026-10-16）**：`test_tools` +1 `exec risk-dropdb single-source`（单常量全串钉住；wire 零变）。
>
> **R802 exec risk-del 双叶单源（2026-10-16）**：`test_tools` +1 `exec risk-del single-source`（双常量全串钉住；wire 零变）。
>
> **R803 exec risk-winfmt 双叶单源（2026-10-16）**：`test_tools` +1 `exec risk-winfmt single-source`（双常量全串钉住；wire 零变）。
>
> **R804 exec risk-invoke 三叶单源（2026-10-16）**：`test_tools` +1 `exec risk-invoke single-source`（三常量全串钉住；wire 零变）。
>
> **R805 terminal cursor-sep 单叶单源（2026-10-16）**：`test_tools` +1 `terminal cursor-sep single-source`（单常量全串钉住；wire 零变）。
>
> **R806 exec limit-default 四叶单源（2026-10-16）**：`test_tools` +1 `exec limit-default single-source`（四常量全串钉住；wire 零变）。
>
> **R807 exec limit-tail 单叶单源（2026-10-16）**：`test_tools` +1 `exec limit-tail single-source`（单常量全串钉住；wire 零变）。
>
> **R808 exec sandbox-unavailable 双叶单源（2026-10-16）**：`test_tools` +1 `exec sandbox-unavailable single-source`（双常量全串钉住；wire 零变）。
>
> **R809 exec offloaded-hint 三叶单源（2026-10-16）**：`test_tools` +1 `exec offloaded-hint single-source`（三常量全串 + 纯面钉住；wire 零变）。
>
> **R810 exec landlock-flag 单叶单源（2026-10-16）**：`test_tools` +1 `exec landlock-flag single-source`（单常量全串钉住；wire 零变）。
>
> **R811 exec landlock-ro 双叶单源（2026-10-16）**：`test_tools` +1 `exec landlock-ro single-source`（双常量全串钉住；wire 零变）。
>
> **R812 terminal tool-name 单叶钉住（2026-10-16）**：`test_tools` +1 `terminal tool-name single-source`（单常量全串钉住；src 零改）。
>
> **R813 exec cls-sep-len 双叶单源（2026-10-16）**：`test_tools` +1 `exec cls-sep-len single-source`（双常量全串钉住；wire 零变）。
>
> **R814 terminal caps 五叶钉住（2026-10-16）**：`test_tools` +1 `terminal caps single-source`（五常量全串钉住；src 零改）。
>
> **R815 fs binary-refused 单叶单源（2026-10-16）**：`test_tools` +1 `fs binary-refused single-source`（单常量全串 + 纯面全串 + 页路/全读路双真路含入落面钉住；failing-first 红转绿；wire 零变）。
>
> **R816 fs missing-field 单叶单源（2026-10-16）**：`test_tools` +1 `fs missing-field single-source`（单常量全串 + 纯面双全串 + read path/write path/write content 三真路含入落面钉住；failing-first 红转绿；wire 零变）。
>
> **R817 flock reason-texts 单源（2026-10-16）**：`test_tools` +1 `flock reason-texts single-source`（三常量全串 + 双纯面全串 + empty path 两入口/table full 两入口真路等值钉住；waiters full 真路成本高故纯面钉住；failing-first 红转绿；wire 零变）。
>
> **R818 fetch loopback-literal 单源（2026-10-16）**：`test_tools` +1 `fetch loopback-literal single-source`（三常量全串 + 显式门/解析后验门两腿三字面量真路正负钉住；SSRF 双门防漂移；failing-first 红转绿；wire 零变）。
>
> **R819 git no-repo 单源（2026-10-16）**：`test_tools` +1 `git no-repo single-source`（单常量全串 + 纯面全串 + status/diff 两入口真路含入落面钉住；failing-first 红转绿；wire 零变）。
>
> **R820 lsp jsonrpc-version 单源（2026-10-16）**：`test_tools` +1 `lsp jsonrpc-version single-source`（单常量全串 + request/notify 两入口真路成帧含入钉住；首覆 LspBuildRequest/LspBuildNotify；failing-first 红转绿；wire 零变）。
>
> **口径注记**：合计 50 = 本门测**规范用例数**（设计态）；实现态执行 = `tests/tools/test_tools.lpr` + `test_k8.lpr`（2026-10-17 合流树 `grep -c T.Test(` 复验：381 / 7；2026-10-17 合流树实跑 `build/bin/test_tools` 381/0/0 + `build/bin/test_k8` 7/0/0，见 round-835-merged-suites.log；2026-10-15 `grep -c T.Test(` 复验：281 / 7；2026-10-15 实跑 `build/bin/test_tools` 281/0/0 + `build/bin/test_k8` 7/0/0，见 round-719-full.log；R704 integer-vs-real +1，R709 阈值文面单源/整界 +1，R712 终端未知会话文面单源 +1，R716 终端未知 op 文面单源 +1，R718 空 content 文面单源 +1，R719 越根文面单源 +1；275 为 R692 值；P2-134..159 单源收敛腿与 K8 金额换算腿均在注册段内，明细以注册段为准；实测以 `make test-tools` 为准）。两者不混算。

### 覆盖对照（CONTRACT / ARCHITECTURE）

| 来源条款 | 覆盖用例 |
|----------|----------|
| CONTRACT §2 `Tool` / `ToolContext` | TC-COMPILE-002..004, TC-FUNC-007, TC-EDGE-005 |
| CONTRACT §2 开发示例 ReadFile | TC-FUNC-001/004/007 |
| CONTRACT §3.1 必须声明 PermissionClass | TC-DOMAIN-001, TC-INV-001, TC-COMPILE-004 |
| CONTRACT §3.2 裁决不看工具名 | TC-DOMAIN-003, TC-INV-002, TC-FUNC-010/011 |
| CONTRACT §3.3 Exec 受控例外 | TC-EDGE-008, TC-ERR-002, TC-INV-003 |
| ARCHITECTURE §2 语义封装 / 注册表 | TC-FUNC-001..006, TC-FUNC-008/009 |
| ARCHITECTURE §4 Invoke 数据流 | TC-FUNC-007..011, TC-ERR-001..005 |
| ARCHITECTURE §5 邻模块 / 禁止直接 workspace 操作 | TC-INV-005, TC-DEP-001..004 |
| ARCHITECTURE §7.2 权限与 D6 并行 | TC-EDGE-006/007, TC-DOMAIN-002 |
| ARCHITECTURE §7.3 逻辑根隔离 | TC-INV-004, TC-EDGE-005, TC-ERR-004 |
| protocol ToolResult 阶段错误 | TC-ERR-003 |
| design-conventions 能力优先 | TC-INV-003, TC-DEP-005 |
| **D25** 目录名与 class；Phase3 必达集（GitDiff 显式占位） | TC-FUNC/DOMAIN 与 ReadFile/Git*/Write/Exec |
| **D6** Read 并行；Write/Exec/Net/Meta 串行 | TC-EDGE-006/007, TC-DOMAIN-002 |
| **D2** Exec 受控例外 | TC-INV-003, TC-EDGE-008 |
| CONTRACT §6.1 E3 路径锁 | TC-FLOCK-001..007（test_tools：模式/读共享/写独占/写优先/取消超时/规范化/清槽复用；2026-10-17 合流树实跑 381/0/0（`grep -c T.Test(` 381 对齐）+ `test_k8` 7/0/0，见 round-835-merged-suites.log；324 为 W2 MCP 闭环时点实测值，275 为 R56 时点值，241 为 E3 落地时点值） |

### 路径锁门测（tests/tools/test_tools.lpr，E3）

| 用例 | 断言 |
|------|------|
| TC-FLOCK-001 mode | WriteFile/ApplyPatch 独占，其余共享 |
| TC-FLOCK-002 read shared | 双读同持；写排队；异路径互不干扰 |
| TC-FLOCK-003 write exclusive | 写持有时读排队；释放后读可持 |
| TC-FLOCK-004 write priority | 写等待期间新读不兼容；排空后写持有 |
| TC-FLOCK-005 cancel timeout | 已取消/60ms 超时具名拒绝 |
| TC-FLOCK-006 normalize | 尾斜杠与空白规范化（+ T3：`a/../b`、`./x` 归一） |
| TC-FLOCK-007 slot reuse (D2-T9) | release 清槽后建表复用空槽：50 次同路径 + 20 次双路径交替后条目数不增长、无等待者残留 |

### 跨平台门测（tests/tools/test_tools.lpr，T3–T8，2026-10-01）

| 用例 | 断言 |
|------|------|
| TC-OS-001 fuzzy dot backslash（`T.Test('T3 fuzzy dot backslash', @TestFuzzyDotBackslash)`） | `/.` 与 `\.` 均判忽略；普通路径保留 |
| TC-OS-002 line ending leaf（`T.Test('T4 line ending leaf', @TestLineEndingLeaf)`） | detect（crlf/lf/cr/none，含 cr 写回/空串/混合首签）→ normalize → convert back 矩阵 |
| TC-OS-003 patch eol preserve（`T.Test('T4 patch eol preserve', @TestPatchEolPreserve)`） | CRLF/LF/无尾换行/空串 Split+Join 往返保持 |
| TC-OS-004 exec shell and risk（`T.Test('T5 exec shell and risk', @TestExecShellAndRisk)`） | shell 启动表（bash/zsh/sh/powershell/pwsh/cmd/未知+归一）与命令体透传；POSIX 高危保持 + Windows 高危集命中；良性放行 |
| TC-OS-005 lsp uri and exe（`T.Test('T6 lsp uri and exe', @TestLspUriAndExe)`） | 空格/`#`/`%`/`?` 转义 + Windows 路径归一；相对/绝对归一 URI；空名空命中 |
| TC-OS-006 fetch zone parked（`T.Test('T7 fetch zone parked', @TestFetchZoneParked)`） | 含 `%` 主机/IP 永不放行；私网字面量永拒；显式回环放行回归 |
| TC-OS-007 patch devnull（`T.Test('T8 patch devnull', @TestPatchDevNull)`） | `/dev/null`、`dev/null`、`NUL`（大小写不敏感）同判空设备；后缀/空串反例 |
| TC-OS-008 write preserves exec（`T.Test('T8 write preserves exec', @TestWritePreservesExecBit)`） | 覆盖写保留可执行位（core Stat 门面；新建走默认） |

### 变更集对象门测（tests/tools/test_tools.lpr，M-P2L1，2026-10-10）

| 用例 | 断言 |
|------|------|
| TC-CS-001 changeset build splits（`T.Test('M-P2L1 changeset build splits', @TestChangeSetBuildSplits)`） | 双文件 patch 拆 2 条目（Path/未批/pending=2）；片段可回喂解析器；非法 patch 即 False 无半集 |
| TC-CS-002 changeset approve all（`T.Test('M-P2L1 changeset approve all', @TestChangeSetApproveAll)`） | 整批后 pending=0 全 Approved；原值不动（不可变） |
| TC-CS-003 changeset approve one（`T.Test('M-P2L1 changeset approve one', @TestChangeSetApproveOne)`） | 逐文件批后 pending=1（首条保持）；未知 Path 一律不批 fail-closed |
| TC-CS-004 changeset apply gate（P2-2） | 未批/部分批/空集一律拒绝（具名 pending/empty，文件零触碰）；全批重入应用双文件齐落；dry 全批只验不写 |
| TC-COST-001 usage to billing bridge（P2-3a） | in/out 腿 verbatim（含 reasoning 不扣）；cache 读写和；calls=0；负腿钳 0 |
| TC-COST-002 cost report scalar（P2-3a） | billing 回显 + 金额经 `BillingToMicroCents` 单源；零报告零金额 |
| TC-TERM-001 terminal cursor codec（P2-3b） | wire `session:epoch:offset` 往返；饱和推进；空/无冒号/空会话/负 epoch/非数字偏移一律拒 |
| TC-TERM-002 terminal replay window（P2-3b） | 下界/中段活；低于 RetainedFrom 过期回下界；超上界钳头不判过期 |
| TC-TERM-003 terminal state machine（P2-3b） | 三终态粘滞；starting→running/failed；running→终态；非法迁移 False 状态不动 |
| TC-TERM-004 terminal size gate（P2-3b） | 80×24 过；0/负/超 1024 双向拒；1024 边界过 |
| TC-TERM-005 wire session echo roundtrip（P2-3b-wire） | 真 PTY echo 标记回放；新游标不过期；自退 tsExited 码 0；字节留存 |
| TC-TERM-006 wire session cat write read（P2-3b-wire） | 主端写 cat 回显；Kill 后终态（tsKilled/tsExited）码非零 |
| TC-TERM-007 wire session refuses bad create（P2-3b-wire） | 零列/空 id 拒建（EProcessError） |
| TC-TERM-008 tool refuses no sandbox（P2-3b-tool） | 空沙箱规格 create 拒建（具名 no sandbox spec，不降级裸 shell） |
| TC-TERM-009 tool create read kill（P2-3b-tool） | 工具入口 create→read 回放标记（expired=false）→snapshot 自退→kill→表归零→读旧 id 拒 + 未知 op 拒 |
| TC-TERM-010 tool bad ops（P2-3b-tool） | 重复 id 拒建；kill 清理后表归零无泄漏；窄/胖双绑定 + 注册表 20 |
| TC-MCP-WIRE-001 empty store no tools | 空库 `RegisterMcpToolsTo` 即 True 且零注册（Loopback，无真网） |
| TC-MCP-WIRE-002 unready fail-closed | 未 `McpIsReady` 即不可调用（具名，不抛） |
| TC-MCP-WIRE-003 disabled gate holds | `McpDisable/Enable/IsDisabled` 登记往返（Loopback） |
| TC-MCP-WIRE-004 gateway truncates error | 网关 stub 经 `McpIsDisabled` 前门 + `TruncateToolResult`（阶段前缀） |
| TC-MCP-WIRE-005 loopback no net | 内存 bearer 头仅内存；空即空头，无真网（Loopback） |
| TC-MCP-WIRE-006 gateway calls wire | 网关经 `McpWireCallTool` 真传输：Loopback connect+ready 后调用成功 Ok（`call` 工具名由注册 qualified 名派生处回填，`args`/`arguments` 透传，`{}` 缺省；失败具名 fail-closed） |
| TC-MCP-WIRE gateway disabled refuses | 禁用后直调网关即 False + disabled 具名（执行层门） |
| TC-MCP-WIRE gateway empty args refuses | 空参直调即 False + requires 具名 |
| TC-MCP-WIRE clamp timeout values | 0/负→缺省 30s，超帽→120s，域内直通 |
| TC-MCP-WIRE cancel preflight refuses | 预取消 list/call 即 False + cancelled 具名 |
| TC-MCP-WIRE args frame guard | 超 8MB 入参即 False + frame guard 具名 |
| TC-MCP-ASM-001 registers gateway | 快照→`server__call` 可见；caps 保守（confirm 真/serial/非只读/非流式） |
| TC-MCP-ASM-002 disabled skips | disabled→跳过注册（未注册即不可见） |
| TC-MCP-ASM-003 lane derive | `Url非空→pcNet/tlNet` 否则 `pcExec/tlExec`（`DeclareMcpLanes` 单源） |
| TC-MCP-ASM-004 generation claims once | 同代际二次认领去重（仅拆装变化 server） |
| TC-MCP-BRIDGE-001 fail-closed holds | 无 handler/空 key 即取消（旧两态保持绿） |
| TC-MCP-BRIDGE-002 handler echo | 单键回显（单题单选语义） |
| TC-MCP-BRIDGE-003 no provider holds | 无 provider 空答 fail-closed（Question 桥，复用 approval） |
| TC-MCP-OAUTH-001 pure can step | `McpOAuthCan/Step` 纯函数迁移（无传输） |
| TC-MCP-OAUTH-002 known flow | 已知服务器 Begin→Code→TokenOk→Ready（Loopback） |
| TC-MCP-OAUTH-003 unknown refused | 未知服务器一律 False/Idle（不抛） |
| TC-MCP-OAUTH-004 refresh reset | Failed→Refresh→Reset→Idle（Loopback） |
| TC-MCP-OAUTH-005 memory header | 内存头仅内存；空 token 即空头（不落盘/日志） |
| TC-MCP-LIVE-001 cooldown | fake 时刻注入；cooldown 内真、过期假 |
| TC-MCP-LIVE-002 lease expiry | 超 lease 惰清后恒假（fake clock） |
| TC-MCP-LIVE-003 init handshake | 空集不 Complete；有集才 Ready（fake） |
| TC-MCP-LIVE-004 tick nil skip | `OpsMcpTick(nil)` 即跳过（runtime tick 1 用例同断言） |
| TC-MCP-LIVE-005 retry single-source | `RetryWait` 留 `shared.tokens`（nil/非正吸收，fake） |
| TC-MCP liveness pollonce counts ready | Ready 计 1，backoff 跳过计 0（fake 时刻） |
| TC-MCP-SHAPE-001 dunder rejected | `__` 歧义/空段即 `''`（限定名冻结） |
| TC-MCP-SHAPE-002 split malformed | 非恰一 `__`/空段即 False（不抛） |
| TC-MCP-SHAPE-003 diff three tables | Added/Removed/Changed 三名表（同名比 command/url） |
| TC-MCP-SHAPE-004 diff bad snapshot | 非法/无名/重名即 False（不抛） |
| TC-MCP-SHAPE-005 icon empty true | 空集即真（配额 pin 走 version 单源） |
| TC-MCP-SHAPE-006 icon over limit | 超数/超单图即 False + 具名理由（Loopback） |
| TC-MCP-SHAPE-007 disabled roundtrip keeps | Export/Import 往返保持；失败保持原登记 |
| TC-MCP-SHAPE-008 taxonomy prefix | `SetMeta` 写入 `mcp/<server>`（`GetMeta` 可查） |
| TC-MCP-ISO-001 dual stores isolated | 双 `TMcpStore` 同名注册互不可见（per-session 隔离） |
| TC-MCP dual isolation registries | 双注册表同名装配互不可见（装配层隔离） |
| TC-MCP-BRIDGE-004 install hit | 安装桥 + provider 作答即 `Value=Key` 非取消（默认未安装） |
| TC-MCP-BRIDGE-005 refuse cancelled | provider 误答即取消空值（fail-closed） |
| TC-MCP-BRIDGE-006 installed no-provider holds | 已安装桥无 provider 仍取消（不抛） |
| TC-MCP-LIVE-006 close broadcasts | `McpCloseAndBroadcast` 置 failed + `ToolListChanged` 经 hooks 既有扇出 |
| TC-MCP-SHAPE-009 raw display check | Raw 严格/Display 漂白；准入四错（empty/dunder/charset/toolong） |
| TC-MCP-SHAPE-010 stash forget disabled file | stash/forget 级联；disabled 文件往返 + `0600` 位 |
| TC-MCP-ASM-005 lane skips disabled | lane 声明跳过 disabled（未知名 `SetToolLane` False 作判据） |
| TC-MCP-USER-001 config parse | 空串/`[]` 零配置；合法六字段解析；未知字段/坏 name/transport/缺 command/坏 allowlist 即 False + 索引具名；上限 64 |
| TC-MCP-USER-002 apply fail-fast | 非法 JSON 即 False 且零 server 注册（不拉起进程） |
| TC-MCP-USER-003 start list call | fake stdio：3 工具入目录；`server__tool` 调用回传；业务 isError 具名且连接保持；启动 <500ms |
| TC-MCP-USER-004 allowlist disabled | 白名单只注册命中工具；未命中不可调用；disabled 执行拒绝且列表面回落占位 |
| TC-MCP-USER-005 failure isolation | 坏 server + 好 server：好 server 可用；坏 server 网关具名 not ready（不抛、不拖垮） |
| TC-MCP-USER-006 crash recovery | 子进程崩溃后 tick+61s 重连成功并可再调用（fake clock + real retry） |
| TC-MCP-USER-007 empty config zero cost | 未配置即解析零分配、零工具、无进程；装配 True |
| TC-MCP-USER-008 CLI/TUI surface | `mcp list|status --format plain|json` 与 `/mcps [list\|status]` 读同一 store 快照；CLI 配置非法退出 3（手工证据 + `/mcps` 单测） |
| TC-MCP-OAUTH-006 transport fake | fake HTTP 全程：URL/state → 交换落盘 `0600` → 拒绝进 failed → 刷新 → 驱逐 Idle |
| TC-MCP OAuth refresh denied holds ready | 刷新被拒即 False + Ready 保持（不对称钉死） |
| TC-MCP OAuth persist failure fails closed | 落盘失败即 False + 回 Idle（成功含持久化） |

> **R752 lsp 前缀文案单源（2026-10-15）**：`test_tools` +1 `lsp-texts single-source`（三纯面全串钉住；wire 零变）。
>
> **R753 获取错误文案单源（2026-10-15）**：`test_tools` +1 `fetch-error-texts single-source`（五纯面全串钉住；wire 零变）。

---

本文件作为 tools 模块的 focused gate 测试规范。所有 P0 用例必须通过后方可进入下一阶段。


## I01a-d2 执行文件事实

`test_tools --filter="file facts"` 直接调用生产 ToolWriteFile / ToolApplyPatch：新建与两次覆盖的 call-owned 前后像；空文本/CRLF/UTF-8 BOM/UTF-16 前像；二进制、坏 UTF-8、大文件、不可读前像；逐项 create/update/delete、部分失败、dry-run、总预算与数量 omitted、无效呈现发布。写-only 权限夹具在当前用户仍可读时具名 skip（特权用户/平台语义）；常规 Linux 用户实跑零跳过。

`test_phase1 --filter="runtime tool permission denied"` 从真实 runtime 入口确认拒绝结果没有 FileChanges 且未落文件。负控中和 tools.filechanges 的两处 OldText 赋值，连续调用/patch 生命周期/部分失败/原始换行必须点名失败。完整模块回归 `make test-tools`。


## I01a-d4 全部实际补丁目标（tools）

`test_tools --filter="R22 patch targets"` 直接驱动生产PatchTargetPaths/ChangeSetBuild/ToolApplyPatch。六门覆盖缺目标拒绝、混合create/update/delete/重复且实际磁盘与FileChanges对照、纯删除、后项错误零输出、32文件/1MiB解析器预算及路径拼写保留。别名归一留runtime，重复操作仍保留执行顺序。

两条负控分别只保留首目标、提取循环跳过delete，必须点名失败；逐字节恢复后 `make test-tools` 与直接真实工具消费者 `test_phase1` 回归。新接口不新增IO/权限读取；配置与会话格式无迁移。
