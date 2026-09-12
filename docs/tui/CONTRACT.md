# tui CONTRACT.md

> code888/tui — TUI 界面契约（Phase 0 / Phase 6 目标面）  
> 决策 **D10 / D21 / D27**；实现只认 **`nextpas.core.tui` + runtime**。  
> 三区/slash 等产品骨架以本 CONTRACT 为准；[`DESIGN-FROM-GROK.md`](../archive/tui/DESIGN-FROM-GROK.md) 仅为可选 UX 附录（非依赖）。
## 1. 模块职责

提供终端用户界面：**高性能**会话渲染（含代码高亮/大缓冲）、输入与编辑器向能力、slash 命令、会话列表 picker、状态显示。

双路径（D27）：

| 路径 | 职责 | 禁止 |
|------|------|------|
| **Agent 路径** | 只经 **runtime**：`GetState` 渲染、`RunTurn*` / `Cancel` / 会话旗标语义；会话装配经 `session` 只读 + `workspace.restore` 只读恢复 + `workspace.git` 发现包装（`GitIsRepository`，状态条展示面） | 直接改 `Session.messages`；直连 workspace 写路径 / provider HTTP / git 写路径 |
| **呈现路径** | 只经 **`nextpas.core.tui`** 门面做布局、控件、代码视图、编辑缓冲、重绘（装配点 `tui.launch` 允许 `core.fs/path` 只读取 cwd/home/项目根输入 + `core.git` 类型经包装发现） | 自造第二套 TUI 框架；绕过 core 直操 termios 作为正式路径 |

**性能目标（产品意图，D27）**：代码块渲染、长会话滚动、编辑器向交互（光标/选区/多行编辑）须可接受；缺口优先 **增强 nextpas.core.tui 并反哺**，再在 code888.tui 做薄适配。

## 2. 公开类型

```pascal
type TuiEvent = (
  teKeyPress,
  teCommandInput,   // 含 slash 解析前的原始行
  teRenderState,
  teSessionPick,    // 会话列表选择
  teCancelRequest
);

type TuiCommand = record
  op   : string      // 如 turn.run | turn.cancel | session.new | session.load | slash.*
  args : JSONValue
end;
```

Slash 与 picker 的具体 op 名可在实现期表化；**必须**最终落到 runtime/session API，不在 TUI 内执行工具或 git。

## 3. 核心函数契约

```pascal
// 推荐：绑定 runtime，而非可变 Session
procedure RunTui(rt: /* Runtime 句柄或接口 */);
  // 事件循环：读输入 → TuiCommand → runtime
  // 渲染：GetState 深快照 + 可选流式局部刷新策略（见 §5）

procedure RenderSnapshot(const snapshot: SessionSnapshot);
  // 纯呈现；可调用 core.tui 的 code view / markdown / list
  // 不得写 Session / 不得发 HTTP
```

遗留签名 `RunTui(session: Session)` 若保留，语义为 **只读展示 + 外部已 Bind 的 runtime**；**禁止** TUI 在 Turn 中持有可写 Session 所有权（D21）。

## 4. Phase 6 产品面（D27 冻结 · code888 自有）

**信息架构**必须具备三带（产品决策，不依赖任何外部仓）：

1. **Scrollback** — 对话块流（User / Assistant / Thinking / Tool / System），可滚动  
2. **Status** — state / budget / session / 逻辑根  
3. **Composer** — 多行输入 + `/` slash 菜单  

Scrollback 区允许**右侧装饰扩展**（元信息面板：预算/上下文/最近工具）——
仅宽屏启用、`/panels` 可开关、**不承载对话语义、不改变消息流**
（设计：`LAYOUT.md` §4；与 CONTRACT §4 三带语义不冲突）。

可选 UX 展开（块类型、键位、parity 灵感）：[`DESIGN-FROM-GROK.md`](../archive/tui/DESIGN-FROM-GROK.md) — **非必读、非开工门槛**。

### 4.1 必达

| 能力 | 说明 | 实现落点 |
|------|------|----------|
| 三区布局 | Scrollback + Status + Composer | code888.tui 布局 + **core.tui** |
| 消息/块投影 | Snapshot → ScrollbackEntry；代码 **高性能** | core.tui 代码/列表视图 |
| 输入 / 编辑 | 多行；光标/选区尽量 **core.tui** | core.tui Input/Editor |
| 流式刷新 | 按需 GetState；**不**解析 SSE | runtime 快照 |
| **完整 slash** | help/new/resume/continue/quit/cancel/compact/status/panels/…（表可实现期扩展） | → `TuiCommand` → runtime/session |
| **会话 picker** | `ListSessions` + meta；`/resume` 打开 | session API |
| Dispatch 模型 | Action → 同步 UI 状态 + Effects；Effect 才调 runtime | 可单测、无 IO |
| **Esc 路由（D36）** | 写死顺序 modal > 运行中任务 > composer > 无操作；`ResolveEscapeTarget` 纯决策，confirm 门 Esc=拒绝在其分支先行消费不到路由；slash 菜单属可消解模态（Esc 关菜单保输入） | `code888.tui.escape` + app dispatch（对照 codex bottom_pane：借 modal-优先逐层义；拒其 Esc 直杀进程） |
| **/review 变更复核** | `efReviewOpen` → `OpenReviewDiff`（core `DiffWorkingTree('HEAD')` 文件分组）；unified overlay + y 接受 / s 会话接受（本会话免问）/ n 拒绝 / Esc 中止；关闭性决策对未接受 hunks 经 core `ApplyPatch(reverse)` 恢复（默认全接受=零恢复）；transcript 预览经 `LoadSessionById` 尾部行 | `code888.tui.review`（纯状态机）+ session 装配（对照 codex diff_render：借四键+hunk toggle+unified 义；拒其与执行审批同模态） |
| **全局键位 v1（Wave 4 刀 16）** | 四动作 cancel/subview_next/scroll_top/scroll_bottom；config `keybinds.<动作>`（未知动作/非法键值拒绝沿默认，空值=未设）；`TuiMapKeyBinds` 自定义优先、回落 `TuiMapKey`（默认表零漂移：ctrl+c/tab/ctrl+home/ctrl+end）；装配 launch→session（`SetKeybinds`，默认 `DefaultKeybinds`）→loop 快道 + `ApplyEvent` 尾双调用点 | `code888.tui.keybinds`（对照 opencode keybinds：借动作→键表义；拒 leader 序列——v1 只做单键 + ctrl/alt 组合） |
| 状态行 command 段 | `status_line_command` 外进程 `/bin/sh -c`（stdin JSON `schema_version=1+cwd+trigger poll/state` 管道写，`BASH_ENV/ENV` 过滤后 `Env` 替换 + `GIT_OPTIONAL_LOCKS=0`/`GIT_TERMINAL_PROMPT=0`/`COLUMNS/LINES`，`NewProcessGroup` 超时 10s `MaxOutput` 64KiB，首行裁剪 `StatusStripEscapes/FirstLine`，`slCommand` 活性门 + 端锚间隔 + 失败 3 门，D1/D2/D3/D4 已兑现（刀 104/106），D5/D6 + wire/capability NO-GO（见 status-command-draft §2）） | `code888.tui.statusproc` + `core.process` |

实现可分 **P6a→P6b→P6c**；**目标面以本表 + 本 CONTRACT 为准**。

### 4.2 明确后移（非 Phase 6 阻塞）

- Vim mode 全套（可配置预留）  
- `@` 文件引用、外部编辑器  
- 完整 IDE 级 LSP 内嵌编辑器  
- 图形 diff（可先纯文本 / core DiffView）  
- 插件/skills 动态 slash、计费等专有能力  
- 可选附录 DESIGN 中的「超越」项  

## 5. 性能与反哺（D27 核心）

1. **唯一 UI 工具包**：正式路径 `uses nextpas.core.tui`（及文档化的子 unit）。  
2. **硬性能目标**：渲染性能**必须超过 grok-build**（对照与方法、验收基准见 [PERFORMANCE.md](./PERFORMANCE.md)）——行级脏 diff、视口化 scrollback、流式增量渲染、帧预算降级四机制。Theme 阈值溯源见 `WORKBENCH.md` §3.2/§3.4 与 `reference-codebases.md` §3.2（grok 仅主题系统无阈值，阈值自创于 WORKBENCH 明暗配比科学）；57 项完整矩阵（T02 薄余量 1.01/1.005/1.02 warn / T03 硬 1.03-1.07/1.04-1.06 / T04 语义 Pri-Sec 1.03 Pri-Acc 1.06 其余 1.01-1.08 warn / T05 交互 1.01-1.08 warn / WCAG 3.00/7.00:1 hard / T10 2000µs，实测 56/56）与 `DESIGN.md` §9 / `PERFORMANCE.md` §4.1 一致，`ThemeValidate` 分级 + 1e-9 epsilon。  
3. **发现通用缺口**（虚拟列表、syntax highlight、editor buffer、增量重绘、IME…）：  
   - 先在 **nextPas/core** 设计/实现（读 core AGENTS + design-conventions）  
   - code888.tui **只保留 agent 语义粘合**（Snapshot → 视图模型、slash → TuiCommand）  
4. **禁止**在 code888 内复制一套通用 TUI/编辑器内核「以后再反哺」。  
5. 大代码块：优先 core 侧可测的渲染路径；门测可用假 Snapshot 压测行数（实现期）。

## 6. 不变量

1. TUI 必须使用 `nextpas.core.tui` 门面（D10 / D27）  
2. TUI **不得**直连 provider HTTP、自建 git 写路径、在 Turn 中持有可写 Session 所有权；仓库身份查询走 `workspace.git` 包装（D21）  
3. Agent 写路径只经 runtime（D21）  
4. 通用呈现/编辑能力缺口 **必须反哺** core.tui（D3 / D27）  
5. 改前读本 CONTRACT  

## 7. 错误与取消

- UI 取消 → `runtime.Cancel`（不删会话目录）  
- 渲染失败不得腐蚀 Session；可降级纯文本  
- picker load 失败：展示错误，退出码由 cli 包装时遵循 D23  

## 8. 开发契约

- 补丁不跨模块塞 agent 逻辑  
- 新增 slash：先改本 CONTRACT 或附属 slash 表，再实现  
- 反哺 PR 与 code888 粘合 PR **分开**（见 nextpas-core-bridge）  

## 9. 相关文档

| 文档 | 说明 |
|------|------|
| [README.md](README.md) / [ARCHITECTURE.md](ARCHITECTURE.md) | 导航与数据流 |
| [../runtime/CONTRACT.md](../runtime/CONTRACT.md) | D21 |
| [../session/CONTRACT.md](../session/CONTRACT.md) | D19 列表/快照 |
| [../cli/CONTRACT.md](../cli/CONTRACT.md) | 启动 tui 子命令（实现期） |
| [../nextpas-core-bridge.md](../nextpas-core-bridge.md) | 反哺 |
| [../reference-codebases.md](../reference-codebases.md) | 可选灵感附录（非依赖） |
| [../design-conventions.md](../design-conventions.md) | **§0 公理 + D27** |
| [DESIGN-FROM-GROK.md](../archive/tui/DESIGN-FROM-GROK.md) | 可选 UX 附录（非依赖） |
| [../plans/core-tui-gap.md](../plans/core-tui-gap.md) | core.tui 缺口与反哺 |

---

本文件作为 tui 层稳定契约。
