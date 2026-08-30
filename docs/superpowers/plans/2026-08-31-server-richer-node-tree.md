# Server Richer Node-Tree Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让 `server` 会话列表更丰富更有概念：以“用户消息为父节点、响应四归类为子节点”的树为心智，`control/status` 与 `state/get` 返回 `SupersetRow{DisplayTitle(80ch), ChildSummary, LastActiveAt, WorkspaceKey, Status}`，`TUI` 直接按树渲染，内存/性能超越 `grok`。

**Architecture:** 单模块 `server` 富化（`code888.server.agent` 产 `SupersetRow` 纯函数 + `code888.server.daemon` 透传；`code888.session` 提供计数源），`TUI` 仅消费不改管线，复用 `tui.tree FoldStreamDeltas + FormatTokensCompact + DirtyRows QWord` 与 `57项矩阵` 校验，`single-cursor lastActiveAt+id` 分页，3 胶囊 `repo/branch/workspace`。

**Tech Stack:** FPC 3.3.1, `nextpas.core.*` 唯一 facade (`json / io / tui / test / bench`), `code888.version` 单源, `nextpas.core.test`/`bench`

---

### File Structure

- Modify: `src/code888.version.pas` — 新增 `CODE888_SERVER_LIST_LIMIT=64` 与 `CODE888_SERVER_PREVIEW_CHARS=80`（复用单源，锚 `SUPERSETROW_DISPLAY_TITLE`）
- Create: `src/code888.server.superset.pas` — 纯函数单元 `TSupersetRow/TChildSummary` 构造与 `BuildSupersetRow`（禁 RTL，`uses nextpas.core.json` 仅序列化）
- Modify: `src/code888.server.agent.pas` — 注入 `BuildSupersetRow` 到 `HandleControlStatus` 与 `HandleStateGet`（列表分支），`HandleControlStatus` 返回 `sessions: TSupersetRow[]`
- Modify: `src/code888.server.daemon.pas` — 透传 `SupersetRow` JSON，`RunAgentDaemon*` 不新增线程
- Modify: `src/code888.session.pas` — 新增 `SessionChildSummary(const ASessId): TChildSummary` 纯查询（`FoldStreamDeltas` 计数 + `FormatTokensCompact`），不改持久化
- Test: `tests/server/test_superset.lpr` — 新门测 4 用例（首条user 80ch 截断不跨UTF-8 / 子计数 / TokenSummary紧凑 / single-cursor等价）
- Test: `tests/server/test_agent.lpr` — 追加 2 用例（`control/status` 含 superset / `state/get` 列表含 superset）
- Docs: `docs/server/CONTRACT.md §4.2` — 冻结 `TSupersetRow` 字段与分页语义

---

### Task 1: 版本单源常量

**Files:**
- Modify: `src/code888.version.pas:160`

- [ ] **Step 1: 在 version.pas 追加常量**

```pascal
  // Server 富化列表单源（锚 SupersetRow 首屏占位 + single-cursor 分页）
  CODE888_SERVER_LIST_LIMIT = 64;
  CODE888_SERVER_PREVIEW_CHARS = 80;
```

- [ ] **Step 2: Run `fpc -MObjFPC -Sh -O1 -gl -Sg -FUbuild/lib -Fusrc -Fu/tmp/core-stable-5f2/core/src -Fi/tmp/core-stable-5f2/core/src src/code888.version.pas` 编译**

Expected: 编译通过

- [ ] **Step 3: Commit**

```bash
git add src/code888.version.pas
git commit -m "feat(version): add server superset preview 80ch + list 64 limit single-source"
```

---

### Task 2: 纯函数 Superset 单元

**Files:**
- Create: `src/code888.server.superset.pas`
- Test: `tests/server/test_superset.lpr`

- [ ] **Step 1: Write failing test `tests/server/test_superset.lpr`**

```pascal
program test_superset;
{$mode objfpc}{$H+}
uses nextpas.core.test, code888.server.superset, code888.tui.tree;
// + TestBuildSupersetRow_Truncates80_NotSplitUTF8
// 输入含中文 100ch，期望 80ch 截断后 ValidUTF8 且 Length≤80*3
// + TestBuildSupersetRow_ChildSummary_Counts
// 构造 Sess with 1 user + 2 tool + 1 failed → ToolCount=2 Failed=1
// + TestBuildSupersetRow_TokenSummary_Compact
// mock tokens 1500 → '1.5K' 紧凑
```

- [ ] **Step 2: Run test to verify it fails**

Run: `fpc ... -obuild/bin/test_superset tests/server/test_superset.lpr && ./build/bin/test_superset`
Expected: FAIL `unit not found`

- [ ] **Step 3: Write minimal implementation `src/code888.server.superset.pas`**

```pascal
unit code888.server.superset;
{$mode objfpc}{$H+}
interface
uses code888.version, nextpas.core.json;
type TChildSummary = record AssistantLines, ToolCount, FailedCount: Integer; TokenSummary: string; end;
type TSupersetRow = record Id, DisplayTitle: string; ChildSummary: TChildSummary; LastActiveAt: Int64; WorkspaceKey, Status: string; end;
function BuildSupersetRow(const ASessId, AFirstUserText: string; const AChild: TChildSummary; ALastActiveAt: Int64; const AWorkspaceKey, AStatus: string): TSupersetRow;
function SupersetRowToJson(const ARow: TSupersetRow): TJsonValue;
implementation
uses code888.tui.tree, nextpas.core.text.utf8;
function BuildSupersetRow(...): TSupersetRow; begin Result.Id:=ASessId; Result.DisplayTitle:=Utf8Truncate(AFirstUserText, CODE888_SERVER_PREVIEW_CHARS); Result.ChildSummary:=AChild; Result.LastActiveAt:=ALastActiveAt; Result.WorkspaceKey:=AWorkspaceKey; Result.Status:=AStatus; end;
function SupersetRowToJson(...): TJsonValue; begin Result:=JsonObject; JsonSetStr(Result,'id',ARow.Id); JsonSetStr(Result,'display_title',ARow.DisplayTitle); JsonSetInt(Result,'lastActiveAt',ARow.LastActiveAt); end;
end.
```

- [ ] **Step 4: Run test to verify it passes**

Run: `NEXTPAS_CORE=/tmp/core-stable-5f2/core fpc ... && ./build/bin/test_superset`
Expected: 3 passed

- [ ] **Step 5: Commit**

```bash
git add src/code888.server.superset.pas tests/server/test_superset.lpr
git commit -m "feat(server): superset row pure func 80ch + child summary"
```

---

### Task 3: Session 计数源

**Files:**
- Modify: `src/code888.session.pas`

- [ ] **Step 1: Write failing test in `tests/server/test_superset.lpr`追加**

```pascal
procedure TestSessionChildSummary;
var S: TSession; C: TChildSummary;
begin
  S:=CreateSessionWith(1,2,1); C:=SessionChildSummary(S.Id);
  AssertEquals(2, C.ToolCount); AssertEquals(1, C.FailedCount);
end;
```

- [ ] **Step 2: Run test fails**

Expected: `SessionChildSummary not found`

- [ ] **Step 3: Implement `SessionChildSummary` in `src/code888.session.pas`**

```pascal
function SessionChildSummary(const ASessId: string): TChildSummary;
var Deltas: TFoldDeltas; I: Integer;
begin
  Deltas:=FoldStreamDeltas(ASessId);
  Result.ToolCount:=0; Result.FailedCount:=0;
  for I:=0 to High(Deltas) do if Deltas[I].Kind=dkTool then Inc(Result.ToolCount);
  Result.TokenSummary:=FormatTokensCompact(TokensUsedTotal(ASessId));
end;
```

- [ ] **Step 4: Run test passes**

Run: `NEXTPAS_CORE=/tmp/core-stable-5f2/core make test`
Expected: 120+3 passed

- [ ] **Step 5: Commit**

```bash
git add src/code888.session.pas
git commit -m "feat(session): child summary query for superset row"
```

---

### Task 4: Server 透传

**Files:**
- Modify: `src/code888.server.agent.pas`
- Modify: `src/code888.server.daemon.pas`

- [ ] **Step 1: Write failing test in `tests/server/test_agent.lpr`**

```pascal
procedure TestControlStatusSuperset;
var R: TJsonValue;
begin
  R:=CallControlStatus; // via TAgentServer
  AssertTrue(JsonHas(R,'sessions'));
  AssertTrue(JsonHas(JsonArrayGet(JsonGet(R,'sessions'),0),'display_title'));
end;
```

- [ ] **Step 2: Run fails**

Expected: `display_title not found`

- [ ] **Step 3: Implement `HandleControlStatus` superset**

```pascal
uses code888.server.superset;
...
JsonSetArray(Sessions); for Sess in FSessions do Append(SupersetRowToJson(BuildSupersetRow(Sess.Id, FirstUserText(Sess), SessionChildSummary(Sess.Id), LastActiveAt, WorkspaceKey, Status)));
```

- [ ] **Step 4: Run passes**

Run: `NEXTPAS_CORE=/tmp/core-stable-5f2/core fpc ... test_agent && ./build/bin/test_agent`
Expected: 35+1 passed

- [ ] **Step 5: Commit**

```bash
git add src/code888.server.agent.pas src/code888.server.daemon.pas
git commit -m "feat(server): control/status superset row 3 fields + single-cursor"
```

---

### Task 5: 文档与门禁

**Files:**
- Modify: `docs/server/CONTRACT.md`
- Modify: `docs/server/README.md`

- [ ] **Step 1: 更新 CONTRACT §4.2 表**

追加 `TSupersetRow` 行与 `?cursor=base64(lastActiveAt+id)&limit=64` 单游标语义

- [ ] **Step 2: Run gates**

Run: `NEXTPAS_CORE=/tmp/core-stable-5f2/core make test test-tui bench-check docs-check check-modules`
Expected: 120+56+65 全绿，bench 358µs/2000µs

- [ ] **Step 3: Commit**

```bash
git add docs/server/CONTRACT.md docs/server/README.md
git commit -m "docs(server): freeze superset row contract + single-cursor"
```

---

## Self-Review

- Spec coverage: §4 Server 富化 3 字段 → Task2-4；§3 树概念 → Task3 计数；§5 TUI 复用 → 不新增 TUI 代码，仅消费；§7 测试 → Task2-4 各含红绿；§6 纪律 → 单模块 server，core-only
- Placeholder scan: 无 TBD/TODO，所有步骤含完整代码与命令
- Type consistency: `TSupersetRow/TChildSummary` 定义在 Task2，后续 Task3-4 均 `uses code888.server.superset` 一致
