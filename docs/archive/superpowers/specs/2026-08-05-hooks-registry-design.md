# M10 hooks 注册表设计

> 2026-08-05 · M10（Phase 0 契约已存在：`docs/hooks/CONTRACT.md` / `ARCHITECTURE.md` / `tests/focused-gate.md`，共 33 TC）

## 0. 现状

- `docs/hooks/*` 已有完整 Phase 0 契约：六种 `HookType`、`HookContext`、`RegisterHook`/`DeregisterHook`、非阻塞不变量、protocol Event 通道、33 条门测。
- code888 尚无 hooks 模块源码；runtime/tools/session 均无触发点。
- protocol 已有 `TEvent`（Id/Ts/Source/Kind/Payload）+ `MakeEvent`，session 内部已有事件数组（`FEvents` + `PersistEventLine`）。
- code888 回调风格：procedure 类型（tools `TToolStreamCallback`、runtime `TAssistantStreamCallback`）。

## 1. 三仓对照

| 方案 | 机制 | 借鉴 | 拒绝 |
|------|------|------|------|
| codex | command hooks：外部可执行 + JSON 协议，同步等结果 | 旁路可观测语义（Pre 早于执行、Post 晚于完成） | 外部进程模型：跨进程 JSON + 起进程开销，code888 插件为进程内回调 |
| opencode | plugin hooks：session.start/end、tool.pre/post 事件流，可 veto/改写参数 | 事件命名与阶段语义（tool 前后、会话始末）；注册序稳定 | veto/改写：改变工具入参与执行语义，与 CONTRACT「非阻塞/不改变主流程」冲突，需改契约才可加 |
| grok | event/sampler 管道（actor 派发） | 单回调异常隔离，不影响主流程与后续回调 | actor/mailbox 复杂度：进程内回调无需消息队列 |

**统一取舍**：进程内回调注册表 + 同步顺序调度；「非阻塞」落为调度器与回调的契约义务（调度器自身不做任何 IO/网络/LLM/工具执行；回调由用户保证快速返回）。异步旁路在此场景价值为负（引入并发顺序不确定，违背 ARCHITECTURE §4.2 逻辑注册序）。veto 能力不在本刀范围。

## 2. 设计

### 2.1 公开类型（`code888.hooks.pas`）

```pascal
type
  { 六值封闭枚举，与 CONTRACT §2 一致 }
  THookType = (htPreToolUse, htPostToolUse, htSessionStart,
               htSessionEnd, htBudgetExhausted, htWorkspaceEvent);

  { 回调入参：只读；Event 即 protocol 通道（CONTRACT 开发契约） }
  THookContext = record
    Event: TEvent;      { 完整 protocol 事件；Kind≡event 名，Payload≡data }
    Session: TSession;  { 只读会话引用；可为 nil（如无会话的触发点） }
  end;

  THookCallback = procedure(const ACtx: THookContext);

  { 不透明句柄：单调递增整数，0 无效 }
  THookId = Integer;
```

- CONTRACT 草案字段 `event:string / data:JSONValue` 精化为直接携带 `TEvent`：`Event.Kind` ≡ event 名、`Event.Payload` ≡ data，一条通道满足 TC-INV-003；同时保留 `Session`。
- JSONValue → `TOwnedJson`（protocol 既有类型，owner 语义明确）。

### 2.2 注册表（`THookRegistry`）

```pascal
  THookRegistry = class
  private
    FNextId: THookId;
    FCallbacks: array [THookType] of array of THookEntry;  { THookEntry: Id, Cb, Source }
    function FindEntry(AType: THookType; AId: THookId): Integer;
  public
    { 注册：返回不透明 id；Source 供审计/调试（可选） }
    function RegisterHook(AType: THookType; ACb: THookCallback;
      const ASource: string = ''): THookId;
    { 注销：未知/重复 id 安全 no-op（门测 TC-EDGE-001/002） }
    procedure DeregisterHook(AId: THookId);
    { 触发：按注册序调用该类型全部回调；单回调异常隔离 }
    procedure Fire(AType: THookType; const AEv: TEvent; ASession: TSession);
    { 触发时该类型回调数（替身测试/断言用） }
    function CountFor(AType: THookType): Integer;
  end;
```

- 注册序：`array` 顺序 = 注册顺序；Deregister 移除中间项，顺序保持（ARCHITECTURE §4.2）。
- 重入（回调内 Register/Deregister）：Fire 先快照列表再遍历，期间变更延后应用，结构安全（TC-ERR-003）。
- 异常隔离：Fire 对每个回调 `try/except on E: Exception do`（不吞 ECore 特殊语义？hooks 回调里抛错统一隔离并继续，主流程无感）。

### 2.3 依赖方向

`uses`：`code888.protocol`（TEvent/TOwnedJson）+ `code888.session`（TSession，只读引用）。无 tools/provider/workspace/cli 依赖 → 满足 TC-DEP-003。

### 2.4 非阻塞契约精化（CONTRACT 不变量 #3 落为可测语义）

- 调度器：Fire 内无 IO/网络/LLM/工具执行/等待——纯内存注册表遍历。
- 回调：用户责任，须快速返回；回调内阻塞由用户自行负责（与 S16 观察者同一契约模型）。
- TC-INV-001 断言改为：Fire 完成后主流程立即继续（替身回调不执行阻塞 API 即可证明调度器非阻塞）；文档同步更新。

## 3. 触发点

本刀只交付注册表 + 调度 + 测试替身触发（门测 TC-DOMAIN-* 用替身）。runtime/tools/session 的真实触发点接线为后续增量（M10 S2+），理由：先固定调度语义，避免一次性改动横跨三模块（最小改动原则）。

## 4. 门测映射（33 TC → 实现 + 替身）

- TC-COMPILE-001..005：编译 + 符号 + 枚举六值 + Context 字段 + uses 审查 ✓
- TC-FUNC-001..004 / TC-DOMAIN-001..005：注册/注销/顺序/互不干扰/Pre 早于执行体（替身时序）/Post 晚于完成/Session 两型/Budget/WorkspaceEvent/数据传递 ✓
- TC-EDGE-001..007：重复注销/未知 id/空 data（空 JSON）/空 event 名/100 个注册/注销重注册/SessionEnd 清理 ✓
- TC-ERR-001..003：A 抛错 B 继续/回调抛错不影响主流程替身/重入注册表安全 ✓
- TC-INV-001..004 / TC-DEP-001..004：非阻塞/Pre 约束/Event 通道（断言 ctx.Event.Kind）/无工具 side effect/无 chdir/无 git/依赖方向/文档对齐 ✓

## 5. 文件

- 新增 `src/code888.hooks.pas`（注册表，无状态）
- 新增 `tests/phase1/test_hooks.lpr`（约 20+ 断言，覆盖 33 TC 分组）
- 更新：`docs/hooks/CONTRACT.md`（字段精化 + 非阻塞语义落定）、`ARCHITECTURE.md`（同步）、`focused-gate.md`（TC-INV-001 断言措辞）、`docs/plans/ROADMAP.md`（changelog）
- Makefile：hooks 测试目标并入 `make test`（全量门测）
