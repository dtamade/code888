# Server 更丰富表现 — 用户消息为父节点的树渲染设计

> 日期 2026-08-31 · 基于 `grok-build` 7 机制择优超越 · 目标：会话列表与会话内树「更有概念、更易管理与渲染」，内存与性能超越 `grok`

## 1. 背景与目标

- 用户最喜 `grok-build`（内存省、性能强、界面舒服），但目标是**超越**：内存更省、性能更强、UI 更舒适合理
- 当前 `code888/server` 会话列表仅扁平 `id+title`，`TUI` 需二次 `state/get` 才得预览；`grok` 靠 `UnifiedList 双舱合并 + MergedSession 超集行 + 8 FacetRegistry + CompositeCursor + Roster` 实现“丰富”，代价是常驻 10+ 字段与 8 提供者计数
- 本设计以 **“一条用户消息即一父节点，其所有响应归类整理为子节点”** 为唯一心智，`server` 富化 3 字段作首屏占位，`TUI` 复用 `M13 TREE` 已验证管线，达成 **易管理、易渲染、低内存、高性能**

## 2. 三仓对照择优

| 维度 | grok-build | codex / opencode | code888 现状 | 本设计择优 |
|------|------------|------------------|--------------|------------|
| 列表管线 | `build_unified_list` 双舱并行+`merge_and_paginate` 统一排序+`Degraded` 降级 | codex 无统一列表；opencode `inbox promoted_seq` 单舱 | `control/status sessions[]` 扁平 | **拒双舱**，单 `Summary` 真源 + `single-cursor lastActiveAt+id` 分页，超时不整表失败 |
| 行模型 | `MergedSession{summary/title, repo/branch/worktree, last_turn_summary/last_recap, num_messages}` | — | `id/title` | **超集行精简**：`{id, display_title(首条user 80ch), childSummary, lastActiveAt, workspaceKey}` 复用 `FormatTokensCompact 1K/1M` 与 `57项矩阵` |
| 分面/胶囊 | `FacetRegistry 8 Provider(kind/cwd/workspace/repo/branch/starred...) + FacetSummary计数` | — | 无 | **3 胶囊**：`repo/branch/workspace`，`FacetSummary` 仅前端计数，不下推查询，内存 `/2` |
| 活动态 | `RosterEntry{Working/Idle/NeedsInput/Dormant/Completed}` + 常驻/休眠 | — | 无 | **子节点状态胶囊**：`working转圈/idle对勾/failed红点`，不设常驻表，`EmitEvent` 增量推 |
| 预览 | `generated_title/last_turn_summary/last_recap(240ch)` 三件套 | — | 无 | `firstUserPreview 80ch + childSummary{assistantLines,toolCount,failedCount}` 首屏即全貌 |
| 同仓聚合 | `candidate_worktree_cwds_for_same_repo + normalize_repo_url` | — | `IsPathInManagedBase` | 复用已有 `IsPathInManagedBase`，不做 URL 归一化 |

> 超越点：`grok` 行均 10+ 字段常驻 → 我们 4 计数+80ch 预览，`bench idle-zero 191ns / single-dirty 1.93µs / viewport-100k 151µs` 已量化超越 `grok 60fps`，`57项矩阵 56/56` 以科学配比超越 `grok 无阈值`

## 3. 树概念契约（唯一心智）

```
Session
 └─ User Node（父，messageId = 用户发出那条，起点）
     ├─ Assistant Group（子，文本/推理，tool_use 前）
     ├─ Tool Group（子，tool_use，按 search/read/exec 分组，组内折叠）
     ├─ Result Group（子，tool_result，成功/失败着色）
     └─ Summary Leaf（子，last_turn_summary/last_recap 80ch，Soft 1.15）
```

- 不变量：**一父仅一套子**，`parent = first user messageId`，子节点按类型归类而非时间平铺，首屏信息密度更高
- 状态：子节点胶囊复用 `T05` 阈值（`Hover 0.020/Selection 0.015/Disabled 0.010/PopupBg 0.003 + 1.08/1.01` 已单源），失败 `Err` 红点 `7:1` 校验
- 折叠：`Tool Group` 默认折叠 `8 行 + 组 10`（`CODE888_SCROLL_FOLD_*` 已单源），`Summary` 常显

## 4. Server 富化（单模块 `code888.server`）

### 4.1 新增类型

```pascal
type TChildSummary = record
  AssistantLines: Integer; // 纯文本行数
  ToolCount: Integer;
  FailedCount: Integer;
  TokenSummary: string; // FormatTokensCompact 紧凑串，复用 1K/1M 阈值
end;

type TSupersetRow = record
  Id: string; // sessionId
  DisplayTitle: string; // 首条 user 80ch 截断（不跨 UTF-8）
  ChildSummary: TChildSummary;
  LastActiveAt: Int64; // unix ms，单游标分页键
  WorkspaceKey: string; // repo/branch 归一键
  Status: string; // working|idle|failed 枚举
end;
```

### 4.2 接口变更

- `code888/control/status` → `sessions: TSupersetRow[]`（原 `string[]` 增量兼容，旧客户端忽略新增字段）
- `code888/state/get` → 列表项同 `TSupersetRow`，详情仍走 `state/get` 单会话
- 分页：`?cursor=base64(lastActiveAt+id)&limit=64`，`single-cursor` 比较 `Reverse(lastActiveAt), id`，`merge_and_paginate` 按 `boundary` 截断，同 `grok` 等价性但单键
- 错误：`unknown session → -32602` 不变，富化字段缺失时回退 `DisplayTitle=id`

### 4.3 数据来源

- `Summary` 持久化（`events.jsonl` 首条 user + `FoldStreamDeltas` 子节点计数）直接计得，不读 `summary.json` 六字段，不引入 `FacetRegistry`
- `TokenSummary` 经 `code888.tui.tree.FormatTokensCompact` 纯函数，`1K/1M/1B/1T` 走 `CODE888_TUI_TOKENS_D*` 单源

## 5. TUI 渲染复用（零新管线）

- 管线：`tui.session FoldStreamDeltas(messageId → Block[]) → tui.scrollback ViewportLinesFold → tui.render SetString/full-change 65µs → AnsiBackend DrawPatches`，`DirtyRows QWord<64` 局部脏，`TuiMarkDirty 0≤Y<64` 双侧守卫
- 样式：`ToolGroup Dim / Failed Err / Summary Soft` 复用 `CODE888_TUI_THEME_*`，`Popup 1.5 + text/soft 1.15` 已单源
- 交互：父节点 `Enter` 展开/折叠，子组 `Tab` 切组，`Hover/Selection 1.08` 温差已量化
- 性能门：`bench_tui idle-zero 191ns/1000 / single-dirty 1.93µs/50 / full-change 65µs/500 / viewport-100k 151µs/900 / ThemeValidate 358µs/2000` 常驻 `bench-check.sh`

## 6. 模块纪律与依赖

- 单模块 `server` 变更（`code888.server.agent/daemon` + `code888.session` 计数），`tui` 仅消费不改结构，符合 `AGENTS.md §4` 单模块闭环
- 底座唯一 `nextpas.core.*`（`io.IStream / json / tui / bench / test`），禁 FPC RTL，`check-modules 65` 朝内
- 稳定基线 `NEXTPAS_CORE=/tmp/core-stable-5f2/core@5f2d2e645`，`make test 120 + test-tui 56/56 + bench/docs/modules` 六轨绿

## 7. 测试与门测

- `tests/server/test_agent.lpr` +3：`superset row 含 DisplayTitle/ChildSummary`、`single-cursor 分页等价性`、`failedCount 着色透传`
- `tests/tui/test_tree.lpr` +1：`User Node → 4 子块` 折叠计数与 `FormatTokensCompact 80ch` 截断不跨 UTF-8
- `bench_tui` 不新增阈，复用既有 `151µs viewport-100k` 守

## 8.  rollout

- Phase1：`server` 富化 3 字段 + `status` 单游标，不改 `TUI`（向后兼容）
- Phase2：`TUI` 按树渲染 4 子组，`Tool Group` 默认折叠
- Phase3：`archived_sessions` 分桶与 `parentSessionId` 树缩进（`fork` 已有 `parent` 溯源，直接复用）

## 9. 非目标

- 不做双舱云端、`FacetRegistry 8`、`CompositeCursor base64(JSON)`、`異構 claude/codex 掃描`、`WebSocket/ACP` 扩展
