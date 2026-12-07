# tui/README.md

> **状态**：M13 **DONE（收口判定 2026-08-15）** · 编辑器逐层审计 **39 单元 + 3 装配层 100% 覆盖**（2026-11-11，台账 [`AUDIT-PROGRESS.md`](./AUDIT-PROGRESS.md)；63 卡站位见 [`STATUS.md`](./STATUS.md)） · 门测 `make test-tui` + 冒烟 `make smoke-tui` + 发布聚合 `make check-editor`（计数见 ROADMAP §8） · 权威 [`CONTRACT`](./CONTRACT.md) · 进度 [`../plans/ROADMAP.md`](../plans/ROADMAP.md) §1.3
>
> **文档地图（每主题一个现行结论）**：架构 [`DESIGN.md`](./DESIGN.md) · 性能 [`PERFORMANCE.md`](./PERFORMANCE.md) · 契约 [`CONTRACT.md`](./CONTRACT.md) · 审计/进度 [`AUDIT-PROGRESS.md`](./AUDIT-PROGRESS.md) + [`STATUS.md`](./STATUS.md) · 整改卡 [`remediation.md`](./remediation.md) · 可访问性/对比度 [`ACCESSIBILITY.md`](./ACCESSIBILITY.md) · 测试 [`../testing.md`](../testing.md)。过期计数一律以 `gen-test-count.sh --check` 实算为准，本页不复制数字。
>
> **编辑器能力矩阵（2026-11-11 现行）**：打开/保存/编码·EOL ✅ · 补全+参数提示 ✅ · 查找/替换/增量命中 ✅ · 诊断/问题面板 ✅ · LSP（hover/签名/引用/符号/语义/动作）✅ · 选区问 agent（T7.2）✅ · agent 补丁逐 hunk 审阅 + 单撤销（T7.1）✅ · 诊断解释/修复（T7.3）✅ · 崩溃恢复 swap（T8.2）✅ · 随机编辑对拍（T8.1）✅ · 故障注入矩阵（T8.3）✅ · 可访问性对比度门（T8.6）✅ · **多文件缓冲/多文件审阅/并发队列：DONE**（T5.3/T7.1/T7.4，2026-12-06/07 已合 main） · 编辑预测 ghost text：非 0.2.0 目标（T7.5 后置）。完整 63 卡状态见 [`STATUS.md`](./STATUS.md)。
> code888/tui — TUI 界面导航（Phase 6 目标面 + 编辑器深化）
> 决策 **D10 / D21 / D27**；契约 [CONTRACT.md](CONTRACT.md)；呈现只认 **`nextpas.core.tui`**。  
> **性能硬目标（超 grok-build）**：[PERFORMANCE.md](./PERFORMANCE.md)（对照 + 验收基准）。
## 1. 模块职责

tui 提供**终端用户界面**，位于五平面第 1 层（Surfaces）。**D27 双路径**：

| 路径 | 做什么 | 禁止 |
|------|--------|------|
| **Agent** | 经 **runtime**：`GetState` / `RunTurn*` / `Cancel` / 会话命令 | 写 `Session.messages`；直连 workspace/http |
| **呈现** | 经 **`nextpas.core.tui`**：布局、代码高亮、编辑缓冲、重绘 | 自造第二套 TUI 内核；散落 raw CSI 主路径 |

```
用户 (键盘 / 终端)
    ↓
tui ──TTuiEffect──► Runtime ──► Session / Tools / …
    └──Render（单入口）──► nextpas.core.tui（高性能呈现；缺口反哺 core）
```

**核心职责**：

- **高性能会话渲染**（含代码块）：只读 `SessionSnapshot`
- **输入 / 编辑器向能力**：多行、光标/选区尽量落在 core.tui
- **完整 slash + 会话 picker**（Phase 6 必达，D27）
- **状态栏**：AgentState、budget、session id、逻辑根摘要
- **流式刷新**：Inferring 期间按需 `GetState`；**不**解析 provider SSE

**明确不负责**：workspace/git、provider HTTP、工具执行、可写 Session 所有权。
## 2. 核心概念

### 2.1 TuiEvent

驱动界面循环的事件枚举（CONTRACT）：

```pascal
type TuiEvent = (
  teKeyPress,
  teCommandInput,   // 含 slash 原始行
  teRenderState,
  teSessionPick,    // 会话列表选择（D27）
  teCancelRequest
);
```

| 事件 | 典型来源 | 典型处理 |
|------|----------|----------|
| `KeyPress` | 终端输入 | 编辑缓冲区、快捷键 |
| `CommandInput` | 行确认 / 斜杠命令 | 解析为 `TTuiAction` → `TTuiEffect` |
| `RenderState` | runtime/session 变化 | `Render` 单入口重绘 |

### 2.2 TTuiAction / TTuiEffect

用户意图的结构化出口，经 `code888.tui.port` 窄口向 runtime 表达操作：输入 → `TTuiAction`（`ta*` 枚举）→ `TuiDispatchMsg`（`TTuiMsg` 强类型载荷）→ 同步 UI 状态 + `TTuiEffect` 数组（唯一可调 runtime 的出口）。tui **不**在本地解释 git/worktree 语义。

> 旧名对照（COMPAT，下一 Phase 移除）：`TuiCommand` ≈ `TTuiAction` + `TTuiMsg`；`RenderSnapshot` ≈ `Render` 单入口；`RunTui` ≈ `LaunchTui`（`code888.tui.facade` 唯一对外边界）。

### 2.3 SessionSnapshot（只读）

渲染数据来自 session 的 **immutable** 快照（经 runtime `GetState` 或 session `GetState`）：

- 含 id、messages、budget、state、逻辑根 `root`
- 调用方不得通过快照写回 session
- 快照不含物理 worktree 路径

### 2.4 nextpas.core.tui 门面

所有光标、颜色、布局、备用屏等能力必须走 core tui 门面：

- 便于反哺与多项目复用（设计信条 4、D10）
- 禁止在 `code888.tui` 内直接写 escape 序列散落逻辑（除非薄封装并计划反哺）

## 3. 公开入口（+ 类型速查）

> 唯一对外边界：`code888.tui.facade.LaunchTui`（窄面：主题 Id + `TConfig`）。下表为概念速查，`RunTui / RenderSnapshot` 为旧名（COMPAT，下一 Phase 移除；现行 = `LaunchTui / Render`）。

### 3.1 核心函数

| 函数 | 签名 | 说明 |
|------|------|------|
| 主循环 | `LaunchTui(AThemeId, ACfg): Integer` | 装配并阻塞直至用户退出 |
| 渲染 | `Render` 单入口（`TScrollbackRenderer`） | 将只读快照绘到终端 |

```pascal
function LaunchTui(const AThemeId: TTuiThemeId; const ACfg: TConfig): Integer;  // facade 唯一入口
procedure Render(AModel: TScrollbackModel; ...);  // 渲染单入口（缓存时序内聚）
```

### 3.2 公开类型速查

```pascal
type TTuiAction = enum {  // 输入动作单源见 code888.tui.port
  taEnter
  taCancel
  taQuit
}

type TTuiEffect = record  // 唯一 runtime 出口
  Kind: TTuiEffectKind    // efRunRequest / efCancelRun / efQuit ...
  Payload: string
end;
```

完整不变量见 **[CONTRACT.md](CONTRACT.md)**（必须使用 core.tui；不得直访 workspace）。架构见 **[ARCHITECTURE.md](ARCHITECTURE.md)**。

### 3.3 建议 unit 布局（现行；旧 `main` 名已并入 `launch` + `facade`）

```
src/
├── code888.tui.facade.pas    # LaunchTui 唯一对外边界
├── code888.tui.launch.pas    # 只读装配（+ launch.policy 权限策略）
├── code888.tui.render.pas    # Render 单入口
├── code888.tui.input.pas     # KeyPress 处理
├── code888.tui.port.pas      # TTuiAction 窄口（IRunPort/ISnapshotPort/IFoldPort/IWorkspacePort）
└── code888.tui.app.pas       # TTuiState + TuiDispatchMsg
```

## 4. 典型用法

### 4.1 启动 TUI

```pascal
uses
  code888.tui.facade,
  code888.config;

begin
  LaunchTui(ttGrokNight, cfg);  // 装配并阻塞至退出；cfg 移交 Launch 消费并释放
end;
```

### 4.2 渲染快照

快照经 `PollSnapshot` 轮询（`ISnapshotPort`）→ `TScrollbackRenderer.Render` 单入口绘制；调用方不直调旧 `RenderSnapshot` 名。

### 4.3 事件主循环（伪代码）

```pascal
while not ShouldQuit do
begin
  event := PollTuiEvent();
  case event of
    KeyPress:
      HandleKey(event.key);
    CommandInput:
      begin
        msg := TuiMsgFromLegacy(...);  // 或按 ta* 直构 TTuiMsg
        TuiDispatchMsg(state, msg, fx);  // 上送 TTuiEffect
      end;
    RenderState:
      Renderer.Render(...);  // 单入口重绘
  end;
end;
```

### 4.4 斜杠命令示意

```pascal
// 用户输入 "/cancel" → TTuiAction(taCancel) → TTuiEffect(efCancelRun)
// runtime.Cancel()；tui 只发 effect，不直接清 Budget
```

### 4.5 与 cli 的装配

```pascal
// cli 或程序入口选择交互模式时：
// code888 tui  （未来子命令）或默认交互
LaunchTui(ttGrokNight, cfg);
```

## 5. 依赖与边界

### 5.1 允许依赖

| 邻模块 | 方向 | 说明 |
|--------|------|------|
| `session` | → 只读 | `Session` / `SessionSnapshot`；`GetState` |
| `runtime` | → 命令 | 上送 `TuiCommand` 映射的 `RunTurn` / `Cancel` 等 |
| `protocol` | → 类型 | 渲染 `Message` / `Part` 时只读理解结构 |
| `nextpas.core.tui` | → **必须** | 终端原语唯一门面 |
| `cli` | ← 可选启动 | 解析后进入 TUI 模式 |

### 5.2 禁止

| 禁止项 | 原因 |
|--------|------|
| 直接访问 workspace | CONTRACT 不变量 3；逻辑根只来自快照 |
| 直接 provider / tools | 经 runtime |
| 修改 snapshot 写回 | 快照 immutable |
| 绕过 core.tui 画屏 | D10 / CONTRACT 不变量 1 |

### 5.3 依赖方向图

```
cli ──► tui ──TuiCommand──► runtime ──► session
         │                     │
         │◄── SessionSnapshot ─┘
         │
         └──► nextpas.core.tui
         └── (只读类型) protocol
```

module-registry：`tui` 允许依赖 `nextpas.core.tui`；实现阶段可只读 session/runtime 类型，**禁止** workspace。

## 6. 相关文档

| 文档 | 分类 | 用途 |
|------|------|------|
| [README.md](README.md) | 导航 | 模块入口、职责、依赖边界、本索引 |
| [CONTRACT.md](CONTRACT.md) | 契约 | **D27** 双路径、Phase6 面、反哺 |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 设计 | 位置、数据流、应用内子系统 |
| [DESIGN.md](DESIGN.md) | 设计 | 交互设计总纲（主题/状态机/Dispatch） |
| [LAYOUT.md](LAYOUT.md) | 设计 | 响应式布局/断点/面板/文本选择（宽·窄·竖屏） |
| [VIEWS.md](VIEWS.md) | 设计 | 视图系统：区域面板 + 块渲染器注册表 + 子代理面板 + 覆盖层 |
| [UX.md](UX.md) | 设计 | 体验层：动画系统 + 代码高亮 + slash 高级感 + 四层复用 |
| [WORKBENCH.md](WORKBENCH.md) | 设计 | 工作台面板：圆角容器 + 明暗配比 + 子视图切换条 + 多行输入 |
| [SCROLL.md](SCROLL.md) | 设计 | 统一滚动：键位全景 + 鼠标拖拽（core 数学）+ 自动隐藏 |
| [TREE.md](TREE.md) | 设计 | 消息响应树：派生索引/两级折叠/对话模态（拷贝/导出） |
| [EVENTLOOP.md](EVENTLOOP.md) | 设计 | 事件循环（真终端 + 会话集成，S23 已落地） |
| [PERFORMANCE.md](PERFORMANCE.md) | 设计 | 性能硬目标（对照 grok-build）+ 验收基准 |
| [SLICES.md](SLICES.md) | 台账 | M13 切片台账（S1–S44 按落点分组） |
| [tests/focused-gate.md](tests/focused-gate.md) | 门测 | 45 规范用例（含 **TC-D27-***） |
| [CLOSEOUT-M13.md](CLOSEOUT-M13.md) | 进程存档 | M13 收口报告（非权威；权威 = ROADMAP §1.3/§8） |
| [TREE.md](TREE.md) §3.5 | 可追溯 | S42/S43/S44 规格—评审—门测对应索引（原 SUBTREE-CLOSEOUT.md 已并入本节后删除，2026-09-28） |
| [../archive/tui/DESIGN-FROM-GROK.md](../archive/tui/DESIGN-FROM-GROK.md) | 历史 | 曾对照 grok-build 的 UX 附录（非依赖） |
| [../archive/tui/LAYOUT-REVIEW.md](../archive/tui/LAYOUT-REVIEW.md) | 历史 | LAYOUT v1 审查记录（P0 已并入 LAYOUT.md v2） |
| [../session/CONTRACT.md](../session/CONTRACT.md) | 外链 | Snapshot / ListSessions（picker） |
| [../runtime/CONTRACT.md](../runtime/CONTRACT.md) | 外链 | D21 GetState / RunTurn* / Cancel |
| [../cli/README.md](../cli/README.md) | 外链 | Surface 入口 |
| [../design-conventions.md](../design-conventions.md) | 外链 | **D10 / D27**、五平面 |
| [../nextpas-core-bridge.md](../nextpas-core-bridge.md) | 外链 | core.tui 反哺 |
| [../module-registry.md](../module-registry.md) | 外链 | tui → core.tui + runtime |
| [../architecture/overview.md](../architecture/overview.md) | 外链 | 总图 |

### 6.1 分类规则

- **导航/契约/设计/台账/门测**：模块活跃文档；状态行五词标注见 design-conventions §6.3。
- **进程存档**：收口/复盘记录，非权威（权威 = ROADMAP §1.3/§8 + CONTRACT/TREE）。
- **历史**：已归档至 `../archive/tui/`（git mv 保历史）；链接一律指归档位。
- **外链**：跨模块引用，指向各自权威落点。

### 6.2 M13 切片落地总表

> 进程台账详见 [SLICES.md](SLICES.md)；状态权威 = [`../plans/ROADMAP.md`](../plans/ROADMAP.md) §1.3/§8。

| 组 | 切片 | 落点文档 |
|----|------|----------|
| 主题/总纲 | S1、S7 | DESIGN.md |
| 渲染管线 | S2-S6 | PERFORMANCE.md §4 |
| 布局 | S8-S10 | LAYOUT.md |
| 视图系统 | S11-S15 | VIEWS.md · SCROLL.md |
| 体验层 | S16-S18 | UX.md |
| 工作台 | S19-S20 | WORKBENCH.md |
| 统一滚动 | S21 | SCROLL.md |
| 事件循环 | S23 | EVENTLOOP.md |
| 会话集成 | S24-S31 | ROADMAP §8 · EVENTLOOP.md |
| 键位/补全/编辑态 | S32-S38+3 | ROADMAP §8 · tui-keyboards.md |
| 响应树+对话模态 | S22、S39、S41-S44 | TREE.md · CLOSEOUT-M13.md |
| 编辑/杂项 | S40 | ROADMAP §8 |

### 6.3 开发指南

1. 改前读 `CONTRACT.md`（D27）  
2. 补丁只在 tui 内；agent 写路径只上送 runtime  
3. **通用**终端/编辑/代码视图能力 → **先反哺** `nextpas.core.tui`  
4. 按需重绘，避免忙等；尺寸变化走 core  
5. 新增 slash：先改 CONTRACT 表再实现  

### 6.4 设计决策索引

| ID | 决策 |
|----|------|
| D10 | TUI 底座 = nextpas.core.tui |
| D21 | Agent 写路径经 runtime；深快照 |
| **D27** | 双路径 + 强制反哺 + Phase6 slash/picker/代码渲染 |
| D7 | Event 为主；UI 按需 GetState |

### 6.5 Phase 索引

| Phase | 内容 |
|-------|------|
| 0 | 契约 + 文档 + gate（当前） |
| 6 | **D27** 完整 TUI 产品面落地 |

### 6.6 对标超越清单（U8 固化；明细以 CONTRACT §29 为准，不复述）

- 快捷键全量重绑（leader/帮助视图待 T4.5 重新设计，R882 T0.6 已撤下死 API）
- 主题 57 项 WCAG 对比度矩阵 + 吞吐阈
- 布局全尺寸不变量属性测试（W20–300×H5–60）
- 行级脏 diff / 视口化硬 bench + 空闲 CPU 门禁
- 单二进制零常驻开销

---

本文件作为 tui 层导航。公开 API 以 [CONTRACT.md](CONTRACT.md) 为准。
