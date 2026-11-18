# 设计对照库（方法论强制）

> **产品目标：** code888 = **Pascal 界旗舰** AI coding agent。  
> **实现依赖：** 只有 **nextpas.core**（[`nextpas-core-bridge.md`](./nextpas-core-bridge.md)）。  
> **设计方法：** 关键决策必须 **多仓对照 → 比较 → 择优**（[`design-conventions.md`](./design-conventions.md) **§0.3**）。  
> 对照仓 **不是** `uses` 目标，**不是**构建依赖，**禁止**混用其家目录写 code888 数据。

---

## 1. 仓库角色

| 角色 | 路径 | 编译依赖？ | 设计对照？ |
|------|------|------------|------------|
| **实现底座** | `~/projects/nextPas/core` | **是** | — |
| **本仓库** | `~/projects/code888` | — | — |
| **对照 A** | `~/projects/codex` | **否** | **是** |
| **对照 B** | `~/projects/opencode` | **否** | **是** |
| **对照 C** | `~/projects/grok-build` | **否** | **是** |
| **对照 D** | `~/projects/deepseek-harness` | **否** | **是**（2026-11-09 加入） |
| **对照 E** | `~/projects/t3code` | **否** | **是**（2026-11-19 加入；多端/手机协同专用） |

五家对照默认**都要看**；若某主题某家明显无材料，文档写明「该仓 N/A + 理由」，不得默不作声只抄一家。

### 1.2 对照 E — t3code（第五家，2026-11-19，**多端/手机协同专用**）

- 落点：`~/projects/t3code`；形态：TS monorepo（`apps/{server,web,mobile,desktop}`）。
- 为什么单独列：它是唯一**把「手机协同」做成一等产品面**的对照仓（`apps/mobile`
  Expo/RN + 云端 relay + 推送/Live Activity）。本仓的 `codeServer888` 架构
  （引擎唯一 / 薄 hub / 直连优先）与它正面可比。

| 主题 | 真源位置 | 一句话 | 本仓裁决 |
|---|---|---|---|
| 事件溯源 + 投影 | `apps/server/src/orchestration-v2/ProjectionStore.ts`、`RunExecutionService.ts`；域事件 `turn-item.updated` / `turn-item.message.ordinal`（迁移 094） | 域事件 → 投影读模型，客户端只读投影 | **借鉴**：与 `events.jsonl` + `superset` 同族，但本仓真相单源在引擎，不需要独立投影库 |
| 轮次状态机 | `RunExecutionService.ts:94,123,180,190`：`completed/failed/cancelled/interrupted/rolled_back`；`OrchestratorMcpService.ts:171` 同集 | 状态枚举是**多值且分散**，settle 判据在 4+ 处重复 `status === 'interrupted' \\|\\| 'failed' \\|\\| 'cancelled'` | **拒绝**：本仓一个 `TAgentState` + `SessionModalSearchClose` 式单源判据；R-B81/R-B82 已把「取消留痕」收敛到一处 |
| 手机传输 | `apps/mobile/src/lib/connection.ts:14` `relayManaged?: true`；`runtime.ts:19` `relay.url ?? "http://relay.invalid"` | **relay 是缺省且托管**，连不上即整链路哑；无局域网直连档 | **拒绝**：本仓 `hub.enabled=false` 缺省、`hub.transport=wss` 可选、UDS/TCP 本地优先（`codeServer888.md` §5） |
| 中断/取消的部分输出 | `interrupted_turn.rs:9-12`（grok 对照）；t3code 侧靠 `status:"interrupted"` + settlement 迁移（`066_RepairClientSettlementTimestamps.ts:100-232`） | 用**迁移脚本**回头修历史 settlement，说明事件模型改动频繁 | **拒绝**：本仓用 payload 布尔（R-B82 方案 A）向后兼容，不靠迁移补历史 |
| 推送 / 离场可见 | `apps/mobile/src/features/showcase/showcaseAgentActivity.ts:90`（FCM map）、`SettingsNotificationsRouteSection`（Live Activity 需 T3 Connect） | **推送绑定自有云**（Connect），离线体验与云账号耦合 | **拒绝**：本仓 Web Push 自持 VAPID + 本地长轮询兜底，不要求云账号 |
| PWA/壳分层 | `apps/web` 与 `apps/mobile` **两套 UI** | 移动端重写了一套界面，行为易与 web 漂移 | **拒绝**：本仓「一份 UI（`/ui/chat`、`/ui/approve`）+ 原生壳只做推送/存储/保活」 |

**一句话结论**：t3code 的**领域事件 + 轮次状态**值得看，但它的**云绑定 + 双 UI +
迁移补历史**三条正是本仓要超越的靶子。超越判据见 `codeServer888.md` §6d。


### 1.1 对照 D — deepseek-harness（第四家，2026-11-09）

- 落点：`/projects/deepseek-harness`（= `~/projects/deepseek-harness`，两路径同一 inode）；
  HEAD `fcc0ad46`（2026-11-04，`dsh 0.2.2-rc.1`，developer preview）。
- 形态：pnpm monorepo / TypeScript，**379 个 package**、2 万文件；README 自称
  **everything-is-a-plugin**，内核是 vendored Cordis DI/事件总线（9 包 + V1–V27
  本地 patch，`vendor/README.md:15-53`）。是**第四种架构形态**，不属前三家任一。
- 主题锚点（关键设计对照时优先查这些面）：

| 主题 | 真源位置 | 一句话 |
|---|---|---|
| 可逆插件 / 能力缝 | `vendor/cordis/src/service.ts:11` `Service` + `context.ts:121` `isolate()` + `AGENTS.md:134`「Registrations are effects」；`packages/bundle/base/cordis.patch.yml:1-548` | 注册=可逆 effect、依赖=加载顺序、profile→bundle→patch 整树可替换，连 `AgentLoop extends Service` 都是插件 |
| 显式 turn 状态机 | `packages/core/agent-loop/src/agent.ts:53-61` `Phase` union（idle/maintenance/running，各带 AbortController）+ `:326-433` turn/start…turn/end 必落 | **推翻「三家都没做好显式 FSM」的旧结论**：它做得比 opencode `Outcome` 更完整 |
| 事件溯源硬不变量 | `packages/core/session/src/index.ts:1-7` append-only + `docs/architecture.md:124-132`「Model-visible ⟺ logged」+ `repair.ts:29-38` 崩溃补 tool/result + 不可变 `session.vN.jsonl[.zstd]` 世代 | 与 code888 五面 verify 同族，但把「模型可见即可重建」抬成架构级门 |
| 结构化失败 / 重试 | `packages/llm/llm/src/error.ts:13-51` `HarnessError.code` + `retry-policy.ts:14-54` 码表 + 独立 `dsh-llm-retry` 插件 | 错误是机器可路由的 code，不是 message 解析；重试策略不写进 loop |
| 工具流水线 / 沙箱 | `packages/core/tools/src/pipeline.ts` waterfall + `sandbox-local/src/profiles.ts:16-50` bwrap/Landlock/Seatbelt 三后端 | 与 codex 沙箱进程外、本仓 core 门面同族 |
| **性能预算门** | `benchmarks/AGENTS.md:1-18` + `support/scaling-report.ts:1-38` 机器缩放 + `machine-profiles.ts:30-48` 17 画像 + `vitest.bench.config.ts:10-11`「预算永不因失败放宽」 | **「预算即 CI 门 + 先记录后断言 + 机器无关缩放 + HTML 证据」**，与 code888「门即验收」形式互补（它评时延/内存，不是功能正确性） |
| 前端解耦 | `packages/api/gateway/src/stream-protocol.ts` WS mux + `packages/sdk/protocol/README.md` NDJSON-RPC over stdio；Web 卡片只从 `session/event` 派生 | 协议面单源，前端可换 |

完整勘探结论（9 维 + 三独门 + 可打点）见 [`ARCHITECTURE-BENCHMARK.md`](./ARCHITECTURE-BENCHMARK.md) §6。

**对照侧重（2026-08-17 用户裁决 + 2026-11-09 补充）**：性能与 UI 体验维度以
grok-build 为锚优先借鉴；**性能预算门的形式**另锚 deepseek-harness `benchmarks/`
（机器缩放/预算即门禁/失败不放宽），二者互补；其余维度仍四家择优。

**R-B1 补充（2026-11-10，真实使用驱动）**：四家「真 LLM 完成任务」是生产默认
路径；本仓此前全部验收走 fake/replay（绕过真 provider 适配器）。R-B1 用本地
mock LLM server 证明「真 HTTP + 真 SSE `tool_calls` + 真工具写盘」全链路，四
家对照的「真实使用完成度」分层盘点见
[`ARCHITECTURE-BENCHMARK.md`](./ARCHITECTURE-BENCHMARK.md) §7（L0 自证 / L1 真
wire / L2 真模型 / L3 反馈闭环）；门与契约见 `scripts/check_real_llm_wire.py`、
`docs/server/CONTRACT.md` §9.42。这是**对照结论的主题索引**，不重复盘点表。

---

## 2. 方法论（强制步骤）

对每个**关键设计**（见下节触发条件）：

```text
1. 界定问题（code888 要解决什么 / 不变量）
2. 在 codex · opencode · grok-build · deepseek-harness 定位对应子系统（先 README/docs，再 rg）
3. 列表比较：真源、生命周期、UX、错误/取消、可测性、与 core 可落地性
4. 择优（或折中/自创更优）→ 写入 CONTRACT / Dn / ARCH「对照结论」
5. 实现只走 nextpas.core + code888 语义
```

### 2.1 何时必须对照（触发）

- 新模块公开面或新 Phase 主路径定型  
- 修订已冻结 **Dn** / CONTRACT 主不变量  
- 会话落盘 / resume、TUI 信息架构、工具与权限、CLI 旗标、LSP/server、Provider 协议、worktree/isolation、配置与密钥  
- 用户或 ROADMAP 标明的「产品级」交互  
- **R-B6（2026-11-11，真 tmux 真人角度）**：工具失败/权限拒的「可见且可操作」对照
  —— opencode `permission.asked` 通知 + `! Waiting for permission`（storybook/session-tabs.tsx:289，
  toast 会消失且无具体动作）/ codex reasoning 折叠 + 状态栏 `Reasoning` 项（status_surfaces.rs:715）
  / grok-build Action→Effect 边界 / dsh `Phase` + 机器可路由 code。本仓落
  `ToolFailureActionText`（块内分类动作）+ `tree.Summary` 组头概览动作，真 tmux 门
  `scripts/realuse/check_failure_visibility.py` 证当轮可见；跨 turn 常驻（状态栏 banner）
  为下一轮靶子。单源见 `docs/plans/PLAN-realuse-longterm.md` §2，不重复盘点。


### 2.2 何时可弱化

- 纯拼写/注释、已对齐 CONTRACT 的机械实现  
- 严格内部重构且不改对外语义（仍建议扫一眼相关对照防漂移）  

### 2.3 输出物（最低）

在 **CONTRACT 或 ARCHITECTURE** 中具备其一：

- 短表：三列「codex / opencode / grok-build」+ 一列「code888 选择」  
- 或 3–8 句：借鉴点 · 拒绝点 · 旗舰理由 · 与 core 边界  

**禁止**把 Rust/TS 类型名、路径、包名原样当成 code888 公开 API。

### 2.4 G 轮冻结模板（2026-09-30，G0 落定；G17/G18/G22/G24/G27 必用此表）

| 维度 | codex | opencode | grok-build | code888 选择 |
|------|-------|----------|------------|--------------|
| 借鉴 | … | … | … | … |
| 拒绝 | …（理由） | …（理由） | …（理由） | … |
| 旗舰理由 | — | — | — | 为何此形态最优 + core 边界（缺口进反哺队列，不在仓内第二套） |

填表纪律：四家默认都要看（codex / opencode / grok-build / deepseek-harness），无材料写「N/A + 理由」；拒绝必须写理由；落点为对应模块 CONTRACT 节 + 本表引用。第四家主题索引见 §1.1。

---

## 3. 按主题：优先打开哪里

> 路径随上游演进；**打开前 `rg` / 读各仓 README**。下表为索引，不是永恒精确路径。

### 3.1 会话 / 持久化 / resume

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 入口 | `codex-rs/rollout/`、`docs/` session | `packages/core`、session/storage 相关 | `xai-grok-shell` Session Persistence；pager user-guide 17-sessions |
| 宜看 | JSONL rollout、resume、归档 | 会话模型、多会话、项目绑定 | 按 cwd 分桶、updates.jsonl、summary |

**code888（D19 已冻）：** `~/.code888/sessions/<workspace-key>/<id>/` + 权威 `events.jsonl`。改 D19 须再走 §2 全流程。

**恢复对照实证（2026-08-16，M7×D19）**——grok `xai-grok-subagent-resolution/src/resume.rs`（resume identity validation）：

- 校验 identity 字段 = `subagent_type` / `persona`（ResumeValidationError::TypeMismatch / PersonaMismatch）。
- **model 不校验**：`validate_resume_identity` 只查 type/persona；model override 由 caller **soft-ignore + pin 源值**——不是所有身份都是门。
- **persona 只在显式请求时校验**：`requested_persona = None` 恒合法（不请求 = 继承源）；`Some(x) ≠ 源` → 拒绝。无 persona 请求但源有 → 合法。
- **拒绝错误含 requested/source 双值**（grok error 文案：`Cannot resume with persona 'X': source used Y`）。
- 校验顺序：type 先于 persona。
- **code888 落地对照（2026-08-16，M7×D19 刀 7，cli `--profile`/`--sandbox`）**：硬校验面 = `sandbox_profile`+`sandbox_mode`（任一显式请求维度 drift → 退出 1，`error: exec context mismatch: requested <req> but session <id> recorded <rec>` 双值 + hint）；**仅显式请求校验**（omit 维度跟随会话记录，不校验——对齐 grok persona `requested_persona=None` 恒合法）；**语义归一化**（`''`≡`none`/`unspecified` 词面等价不误拒，防「补显式 none 被词面拒」摩擦）；拒绝不改写记录；无记录首显式请求=首创身份。否决点：codex/opencode 无执行上下文身份面（session 无 profile/sandbox 概念），无对照价值——本实现走 grok 线。
- → code888 刀 4 映射：`sandbox_profile`/`sandbox_mode` 双档位为执行上下文「身份」；记录进 meta；恢复时对比 config（隐式请求面）→ **告知不拒绝**（config 变更=用户全局意图，非 per-call 身份覆写）；**显式请求面**（cli `--profile`/`--sandbox` 刀 7 + server `profile`/`sandbox` 参数 B71）≠ 记录 → 拒绝（双值错误，触发面已兑现：`TestCliExecIdentityFlags` + B71 六用例）。

### 3.2 TUI / composer / slash

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 入口 | `codex-rs/tui`、`docs/tui-*.md` | TUI/CLI 包与 docs | `xai-grok-pager`（dispatch/scrollback/slash） |
| 宜看 | 流式、composer、审批 UX | 命令面、会话切换 | 三区、Action/Effect、slash 表 |

**code888：** CONTRACT 自有三区；呈现只 **core.tui**；附录 [`archive/tui/DESIGN-FROM-GROK.md`](./archive/tui/DESIGN-FROM-GROK.md) 不替代三家对照。

**grok-build UI / 性能借鉴面（2026-08-17 源码摸底，用户裁决锚点）**：

| 面 | grok-build 机制（实证） | code888 现状 | 差距 / 建议 |
|----|------------------------|--------------|-------------|
| 滚动输入流 | `input/mouse.rs`：滚动输入合并流——16ms 重绘 cadence 分帧推进（per-flush delta 上限=半视口/16ms）、同向流 80ms gap 合并、wheel/trackpad 启发式分类（`scroll_mode.rs`：auto/wheel/trackpad 三档设置） | **已覆盖（2026-08-17 刀 20）**：`TTuiScrollStream` 纯状态机（app.pas）+ `TuiAdvanceScroll` 时间驱动推进——16ms cadence 分帧、半视口/帧上限、同向 gap ≤ 80ms 合并、反向/gap 超限断流重开（未 flush 增量清零对齐 grok）、剩余 ≤ 1 cadence 落地保跟手；立即路径（scrollTop/Bottom/拖拽/动画禁用）断流；门测 8 项 | 无（wheel/trackpad 启发式分类暂不引入——终端触控板事件与滚轮同源，差异收益低） |
| OSC8 超链接 | `render/osc8.rs`（1829 行）：工具输出/路径渲染为终端可点击超链接（OSC 8 序列 + 点击路由） | **已覆盖（2026-08-17 刀 21 + 2026-08-20 刀 46）**：core 反哺 `TTuiLinkSpan` overlay + `TAnsiBackend` 输出包裹（`ESC]8;;url BEL` 开/关，id 透传，控制字符剔除）；code888 检测器 `code888.tui.link`（URL/绝对/~ 路径/root 相对路径存在性 gate）命中 cell 加下划线+Link 色（样式差异驱动 diff，与 grok per-cell link 层异曲同工）；点击激活由终端处理 OSC8；**hover 高亮（刀 46）**：mkMoved 命中 OSC 8 链接 span → `TuiScanLinksHover` 全量重写链接 cell（命中加粗/未命中剥粗 + 下划线 canonical idle）——grok 无应用侧链接 hover（OSC 8 交终端原生 hover 表现），采纳其「OSC 8 交终端、应用只画样式」分工，hover 强调为 code888 自增强（tmux E2E 实证 `^[[1;4m` 往复） | ❌ DEFERRED NO-GO（grok 的 app 级 link_opener/媒体路径匹配不做——终端点击已覆盖主路径；触发条件=明确需求出现） |
| 滚动条 | `render/scrollbar.rs`（521 行）：1 列轨道 + thumb + 轨道点击跳转（顶/底/居中） | **已覆盖**：core `IScrollbar` 数学 + S21 槽位/渲染/轨道点击/拖拽（theme Scrollbar/ScrollbarThumb 色） | 无 |
| 文本选择 | `appearance/text_selection.rs` + 鼠标拖选；`scrollback/text_selection.rs` `reconstruct_selection_text`（行自带 `block_line_idx` 绝对身份，成员判定按绝对行号遍历全集，**不依赖数组下标巧合**） | **已覆盖**：`code888.tui.selection`（SGR mouse 拖选 + SelectedText）；刀 49 导出契约对齐——`SelText` ALines = 相对行数组（ALines[0] ↔ Anchor.Y 行），相对下标遍历 + 绝对逻辑行判边界 | 无（细节差异可在需求驱动时对齐） |
| 内嵌终端输出 | `render/terminal_output.rs`（CR/erase/cursor 行模型） | **已覆盖**：core `nextpas.core.tui.ansi.parse` 反哺完成（2026-08-09 S3：CR 覆盖/erase/cursor/SGR 全参数/宽字形） | 无 |
| plan / todo 视图 | `xai-grok-pager-minimal/src/plan.rs`、`todo.rs`：agent 规划 + 待办清单视图 | **已覆盖（2026-08-17 刀 22）**：`todo`/`plan` 工具（会话内声明式，全量替换 + 内容上限校验）→ snapshot 派生（显式四态清单优先，未配对 tool_use 回退）→ `svPlan`/`svTodo` 子视图（Tab 循环 + `/todo` `/plan` 直达；glyph □▶✓✗ 锚 grok minimal） | 无（grok 的 plan 批准循环（approve/revise）与 todo 状态交互属行为层待需求驱动；todo 折行/优先级未做） |
| image / video overlay | `render/image_overlay.rs`、`video_overlay.rs`（kitty 图形序列；gboom 彩蛋同模式） | **已覆盖（2026-08-18 刀 23 + 2026-08-23 刀 54/55/56/57）**：core 反哺 `PlaceImageEncoded`（kitty f=100 原始字节直传、终端自解码、s/v=像素尺寸、不做 RGBA 缩放；non-kitty 协议跳过由调用方降级，锚 grok transmit-once/place-only + 完全可见才放置）；code888 消息流 `pkImage.ImageRef`（data URI，借 opencode attachment 模型）→ `sbImage` 占位块（fit 锚 grok `fit_image_to_cells`：cell 宽高比 0.5、宽 ≤ 40 列、高 ≤ 24 行，先宽后高）→ 像素/降级双渲染（`🖼 PNG WxH (size)` 元数据行）；**刀 54/55 半块像素降级**（ipHalfBlock 真彩路径——core 反哺 `PngDecodeRgba` 最小面 fail-closed 解码器 + code888 `TuiImageHalfBlockFromPng` 纯函数管线：解码→fit→最近邻缩放 ACols×(ARows*2)→alpha 预乘合黑→`TTuiHalfCell` 上下两像素打包，渲染层 ▀ U+2580 直写 cell fg=上/bg=下 RgbColor 真彩——grok/codex/opencode 三家均无像素级终端降级（grok non-kitty 直接 text fallback 放弃），code888 自增强；tmux 内 kitty 不可达场景图片像素可见性兑现）；**刀 56 出站 wire**（anthropic base64 image block + openai 多模态数组 image_url data URI 全串；mime 白名单 {png,jpeg,gif,webp} fail-closed 锚 grok 扩展名 allowlist；assistant 图片不出站 = vision 输入语义锚三家一致；顺带修复 env 装配真 provider 无 transport 缺口）；**刀 57 输入附件入口**（粘贴图片路径 → `[Image #N: path]` 占位符模型锚 grok prompt_images——形状/mime 纯函数族 + 存在性 fail-soft 钩子 + bridge 占位符→data URI 图文消息、孤儿占位符剥离）；**刀 58 剪贴板位图直粘**（锚 codex clipboard_paste.rs paste_image_as_png——clipimage 单元外部工具回退链 wl-paste→xclip png 先 jpeg、空失败静默不抛不重试 + GClipboardImageReader 门测注入点 + img 魔数 `TuiImageMimeOfBytes` + session.TryPasteClipboardImage 落盘占位符 + Ctrl+V 编辑分发前恒吞键防 'v' 漏入；pty E2E shim PNG 全链路出站 image_url 字节级往返）；**刀 60 局部放置 source-crop**（core 反哺 `TImagePlacement` SrcX/Y/W/H 源矩形四字段 + `AppendPlace` 条件发射 kitty x/y/w/h 键，merge `737c4f8ef`；code888 render 可见带整除映射 SrcY/SrcH 局部放置——部分可见带即时呈现，对 grok「完全可见才放置」保守策略自增强）；design 见 plans/tui-image-overlay.md | ❌ NO-GO 归档（video overlay 无媒体源 + JPEG 转换无编码器，见 plans/tui-image-overlay.md §11） |
| mermaid 渲染 | `appearance/render_mermaid.rs` | 无 | **已覆盖（2026-08-18 刀 24+25+26+27+28+29 + 2026-08-19 刀 30/31/32/34/35 + 2026-08-20 刀 36/37/38/39/44/45/46 + 2026-08-22 刀 51+52）**：`code888.tui.mermaid`（纯函数，禁 RTL）四图型（graph/flowchart + sequenceDiagram + stateDiagram + classDiagram + erDiagram）Unicode 盒绘 art（rank/barycenter 布局 + 掩码盒绘字型表 + 边标签 + note 框 + subgraph 组盒 + 区格盒，锚 grok `mermaid.rs` 裁剪）；class 继承/组合/聚合/注解/泛型/基数、er 别名/卡度/实体块/dotted、direction **四轨**（TD/BT/LR/RL：BT/RL 用 rank 处理序反转等效 grok 翻面、规避字符镜像）、**环反向边母线绕行**（TD 右母线 ◀ / LR 底母线 ▲）、**反向边多母线分层**（锚 grok lane_spans + assign_tracks 贪心区间染色：自环 span 按起点升序染色、区间不相交留 2 格间隙或同源/同目标共母线、BusSlot 槽位 → 多环分列不重叠 / 同源共干线；画布按层数扩边；顺带修复反向边画穿兄弟盒——InNodeBox 盒内格跳过）、**跨组·同组反向组合**（IsBackEdge 判定统一——绘制 Anchors 与染色共用单一判定源含组缘外扩，端头 ◀/▲ 组缘外 1 列不骑组框线；锚 grok 跨组边端点 = 组盒 Item::Group 语义）、**自环边**（`A --> A`：盒下 2 行绕行区 + 盒最窄 7 + 标签右扩，TD 盒下环 ┬╰─╯▲ / BT 盒上环 ┴╭─╮▼，dotted ╎╌——锚 grok route_self + extra_h/box_w.max(7)/self_label_w；**刀 51 LR/RL 在侧化**：LExtra 方向感知（行数→列数）+ 盒增高 H≥5 端点行距 2 + RL 右移垫宽防负列裁剪 + GroupRect 方向扩 + 侧环分支 `├─╮`/`◀`·`╭─┤`/`╰▶` 直线段掩码注册交叉合并 ┼——mermaid JS 侧环语义对齐，grok 统一盒下环为现款对照；**刀 52 组内带标签自环标签让位**：节点级 SelfLabExt 字段 + GroupRect 方向感知消费（TD/BT 右线移出标签尾列 / LR/RL 底线移到标签行下）——修复 LR/RL 盒下标签骑组框底线 + TD/BT 同族既有骑右线缺陷）、**嵌套 subgraph**（刀 36：Group{parent} + group_chain + 端点/scope 分歧锚 EdgeAnchorGroup/BackAnchorGroup——锚 grok 嵌套语义；GroupRect 递归并入子组框框套框、IsBackEdge 同位层算前向、TD/BT 行距+1 + 根组画布重基线使入组边头落空行）、**母线标签分层**（刀 31/32/35：层间距右邻层宽语义 + 同位错行/错列 + 相邻母线 ≥1 列净空）、**affordance 行**（刀 37：[Copy Source] 子集——锚 grok `xai-grok-pager scrollback/blocks/mermaid_content.rs` DiagramAffordance{row_offset,source} + mermaid-affordances.yaml；art 末行 `◇ mermaid   [Copy Source]` + 单击复制 fence 源码，TuiMermaidAffordHit 纯函数显示列判定，core TClipboard 通道；Open Image / Copy Image Path 需 PNG 引擎挂账）、**render_mermaid 设置**（刀 38：auto/on/off——锚 grok `render_mermaid.rs` RenderMermaid 枚举 + `mermaid_display`（off = SourceOnly 纯 art，auto/on = Affordances，终端能力不查询）；config 键 `render_mermaid`（cli schema 枚举校验）+ `/mermaid [auto|on|off]` + RawLines 投影源全块重投影）、**affordance 标签弱化**（刀 39：'◇ mermaid' 标签 → 主题 Dim、[Copy Source] 保持块基础色——锚 grok `mermaid_content.rs` AffordanceRow 标签 dim（gray_dim vs 按钮 gray 的前景对比）/ `media.rs` paint_diagram_affordances；走 token 染色管线：syntax `lgMermaidQuiet`（tkComment = 主题 Dim）+ `TuiIsMermaidAffordRow` + render Lang 授予）、卡度并入边标签、LR 列距按标签自适应；行宽按显示列（中文双宽对齐）、标签 24 列截断、整图超 100 列 → 源码落框 fallback；消息投影层 `ApplyMermaidFences`（```mermaid 闭合围栏 → art 行 + affordance 行 + `blhNoWrap` 不折行），blockrender `SubKindOf → 'mermaid'` 透传 hint；design 见 docs/plans/tui-mermaid.md + tui-mermaid-ext.md | 外层直连节点几何落入内层组包围盒 ~~聚类布局~~（✅ 2026-08-23 刀 59 收口，见已覆盖列）、PNG 渲染 + Open Image / Copy Image Path（❌ B72 NO-GO 归档，见 tui-mermaid-ext.md §8.1）、**hover 按钮高亮**（刀 44：mkMoved 事件处理 + affordance 按钮 BOLD+UNDERLINED——锚 grok `input/mouse.rs` last_mouse_pos 事件时算 hover 目标、changed 才重渲 + `paint_diagram_affordances` 按钮 hover 高亮；core 早已 tmMouseFull=DECSET 1003 全运动跟踪 + parser 已产 mkMoved，code888 侧零反哺；详情 ROADMAP §8 刀 44）、**鼠标视图行换算**（刀 45：tall TopPad=1 屏幕→视口坐标入口单点换算 + 滚动条槽位 rect 同系 + hover 纵向离开剥旧行记账——锚 grok `app/mouse.rs` 事件保持屏幕坐标、命中处按区域 rect `mouse.row - area.y` 换算；code888 单鼠标区域 → 入口单点换算等价更集中；收口刀 44 tall off-by-one 挂账；详情 ROADMAP §8 刀 45）、**链接 hover 高亮**（刀 46：mkMoved 命中 OSC 8 链接 span → `TuiScanLinksHover` scan 单写入者全量重写画 hover 样式（命中加粗/未命中剥粗 + 下划线 canonical idle）、`FLinkSpans` 注入 + `FHoverLinkIdx` 跨链接重渲——锚 grok osc8.rs 无应用侧链接 hover（OSC 8 交终端原生 hover 表现）采纳「OSC 8 交终端、应用只画样式」分工，hover 强调为 code888 自增强；tmux E2E 实证 `^[[1;4m` 往复/零重渲；详情 ROADMAP §8 刀 46）、**图上交互（节点点击/折叠）**（刀 47：**节点点击复制**（整盒含边框命中区 → Caption 载荷走刀 37 同剪贴板通道，latch + NodeCopyPayload）、**节点 hover 高亮**（CollectNodeHits 每盒每行 span + `ApplyNodeHoverHighlight` scan 单写入者全量重写 +Bold/-Bold 自愈、链接节点内优先，`FHoverNodeIdx` 重渲判定）、**整图折叠展开**（affordance label 区单击切换；折叠 = 内容指纹 key（fence 源串）存 `TTuiState.MermaidFoldKeys` → 摘要行 `◇ mermaid ▸ N 行` 重投影，不持久化 resume 全展开）——锚 grok mermaid_content.rs **无**节点级交互自锚；tmux E2E 实证 `^[[1m` 往复/折叠往返/点击无崩溃；详情 ROADMAP §8 刀 47）、**聚类重叠消解**（刀 59：嵌套 subgraph 外层直连节点不再几何落入内层组包围盒——mermaid.pas `ResolveClusterOverlaps` 组子树刚体平移后处理：外来节点盒/异组框与组框矩形相交 → 整簇沿平移轴推离（TD/BT 纵轴下移、LR/RL 横轴右移），最深组优先、迭代至不动点、画布按实际最大缘+根框边距重算；不动 barycenter 序零扰动既有几何——grok build_scope 设计期整簇定位的渲染期后处理近似；缺陷两形态（同 rank barycenter 夹逼交错 / 组因下游成员变宽列跨度侵占）探针实证 + 辨别四轮红 + pty E2E 屏面断言；详情 ROADMAP §8 刀 59） |
| 剪贴板 | `xai-grok-shared/src/clipboard.rs` + `xai-grok-pager/src/clipboard/`：`is_remote_session`（SSH_CONNECTION/SSH_TTY/SSH_CLIENT）→ OSC52（本地剪贴板属远端）；**tmux DCS passthrough 信封** `\x1bPtmux;\x1b\x1b]52;c;…\x07\x1b\\`（仅当 tmux 是**直接终端**才需——编辑器内 libvterm 渲染成可见垃圾；tmux ≥3.3a set-clipboard on 直通）；BEL 终止符；native 工具探针防挂（wl-copy/xclip/tmux load-buffer，wedged 超时保护） | **已覆盖（2026-08-20 刀 48 + 2026-08-22 刀 53）**：发布层 `LaunchTui` 注入 `TClipboard.Detect`（core 已含 TERM_PROGRAM/TERM 的 OSC52 判定（iTerm/kitty/alacritty/WezTerm/tmux/screen）+ wl-copy/xclip/xsel/pbcopy 探测——等效 grok remote-session 判定，SSH 场景经 tmux/screen TERM 自动落 OSC52）；config 键 `clipboard`（auto/osc52/external/off，cli schema 枚举校验坏值退出 3）；**统一复制出口** `CopyToClipboard`（选区释放/模态拷贝/导出/mermaid 源码/节点标签五路径收敛，单一 TClipboard 构造点）+ **载荷上限** `kOsc52MaxBytes=100000`（**锚 codex** `clipboard_copy.rs` OSC52_MAX_RAW_BYTES，仅 cmOSC52 限）+ `TuiClipboardEligible` 纯函数 + `FCopySink` 测试钩子（core 直写 fd1 不可测）；tmux E2E 实证 OSC52 真发射（节点 buffer 'A' / [Copy Source] fence 源码 / 纯文本拖选 'world' / `clipboard="off"` 静默）；**刀 53 DCS passthrough 信封落地**：core `Osc52Sequence` 纯函数（信封逐字节锚 grok：翻倍 ESC + 内层 BEL + ST）+ `TClipboard.TmuxPassthrough`（Detect 探 TMUX）+ code888 `TuiBuildClipboard` 构造单点镜像；tmux E2E pipe-pane 字节级实证外层收到内层 OSC52 载荷——**opencode** TUI 无剪贴板实现（web console navigator.clipboard）→ 拒 | ~~挂账：tmux DCS passthrough 信封~~（✅ 2026-08-22 刀 53 收口，见已覆盖列）；~~复制失败/超限反馈 UI~~（✅ 2026-08-21 刀 50：`TuiCopyHintText` 三态文案 + 状态行瞬态 hint——锚 grok `ClipboardDelivery` Confirmed/Unverified/Failed 与 `show_toast`（90 tick≈3s 新替旧）；差异：状态行前插段替代 overlay、2.0s 收紧；codex 仅 tracing 日志 → 拒）；~~mermaid art 块相邻行选区导出空文本~~（✅ 2026-08-21 刀 49 收口：根因 = `SelText` 以绝对逻辑行号索引相对行数组，选区首行 ≠ 0 时错位导出空；契约修正 + tmux E2E 读回 'fake-reply'） |
| 状态行 | `crates/codegen/xai-grok-status-line/`（2026-08-20 同步 19d42e3 新组件）+ `status_config.rs` + `status_wire.json` testdata：`[ui.status_line]` 用户配置（`type`=builtin/command/disabled 且 off/none/hidden 别名；`items` 段枚举 [cwd,model,context] 默认（`StatusLineItem` 六段 kebab-case）；`padding` ≤16/侧；`refresh_interval` 1s..86400s 钳制、**事件驱动默认**——仅需计时的段才排定时器；**宽容解析**——parse_problem/unknown_keys 记录不拒）+ agent→client wire `StatusLineContext`（schema_version=1）+ capability 协商（`x.ai/statusLine`） | **已覆盖（2026-08-20 刀 40）**：`status_line`/`status_line_items` config 键（cli schema 枚举校验，坏值退出 3）+ 段枚举 items（slState/slSession/slCwd/slWs/slBudget/slTimer；**timer 计时段借鉴 codex** `status_indicator_widget.rs` elapsed；**opencode** `dialog-status.tsx` 是对话框非持久状态行 → 拒）+ 默认段集 ≡ 刀 40 前全套输出逐字节零回归 + items 宽容解析（未知跳过，锚 grok lenient）+ **timer 事件驱动**（loop 快照沿沿 latch，无独立定时器，对齐 grok「仅计时段才要求 timer」）+ 段间单空格/空段跳过纯函数 | ~~挂账：command 状态行~~ **已覆盖（2026-08-27 刀 103）**：command 型外进程状态段——`code888.tui.statusproc`（TStatusCmdRunner 决策核注入式→生产持久线程槽 TChannel+TPlatformThreadRecord；StatusStripEscapes/StatusFirstLine 纯函数；StatusCmdExecute `/bin/sh -c` + NewProcessGroup 超时杀组 + 10s/64KiB 帽 + grok 退出码语义「有输出优先」+ GIT 加固 env + Dir(root)；活性=StatusMode=slmBuiltin 且 items 含 slCommand 才 launch，slmOff/无段隐藏≠烧进程；端锚间隔 + 失败 3 次门 + 首行裁剪 + 变更去重注入；config `status_line_command`/`status_line_refresh` 钳 1..86400 缺省 10s）+ TTuiStatusInfo/TTuiState/快照 CommandSeg + TStatusLineItem 第七值 canonical `command` + TuiStatusLineItems slCommand 分支（空跳过）；~~交互 toggle~~ **已覆盖（2026-08-26 刀 102）**：`/status` 运行时切换——无参 builtin↔off 翻转、`off/on/builtin` 显式、`state,ws` 段集宽容解析（TryParseStatusLineItem 单源化六名判定，全未知保持+提示名单）；运行时态迁入 TTuiState（reducer 唯一真源，刀 38 /mermaid 范式），反馈走 efStatusNote→SetCopyHint 前插段（K82 第三消费者复用）；旧「无参=RequestStatus 刷新」退役（快照推送自然承担）；**已覆盖（2026-08-28 刀 104）**：D2 `COLUMNS`/`LINES` 注入（`Viewport` 真源 `UpdateViewport`，>0 才 `EnvAdd`，launch+loop 双点同步）+ D4 事件驱动即刷（`turn_finished`/`tool_result` → `RequestRefresh` dirty bypass，下 tick 1 帧内刷新，busy 时 dirty 保留至空闲，`FNextDue:=Now+Interval` 防漂移）+ 复用层 `TSingleSlotRunner<string>` 单槽原语抽取（`TChannel`+`TPlatformThreadRecord`，`statusproc` 先迁 `hooks` 后续）+ 零分配 `StatusStripEscapes`/`StatusFirstLine`（单次 `SetLength`+`PChar`，`LF` 早退）；**已覆盖（2026-08-28 刀 105）**：单槽常驻 0 阻塞（100 pumps <5ms）+ bench 硬门槛 `tui.StatusStripEscapes.throughput`≈320MB/s>50MB/s + `tui.DiffInto.idle-zero` 190ns；**已覆盖（2026-08-28 刀 106）**：D1 stdin JSON（`BuildStatusPayload` schema_version=1+cwd+trigger poll/state，`StatusCmdExecute` stPiped 管道写，<4KB 不阻塞，fail-closed）+ D3 BASH_ENV/ENV 移除（`FilterEnv` 精确匹配后 `Env(过滤后)` 替换 + `EnvAdd` GIT/COLUMNS/LINES，零 core 反哺）+ runner trigger 分级（poll=interval/state=RequestRefresh）+ 辨别两轮红恢复；**已覆盖（2026-08-28 刀 108）**：padding 两侧留白 0..16（Clamp 0..16 纯函数 + Render LX0/LXMax 留白 + cli schema 0..16 + launch 钳制 + test_app/test_tui_session 位移断言 + 辨别两轮红恢复，锚 grok MAX_PADDING_PER_SIDE）—— ❌ NO-GO：`wire`/`capability` + D5 watchdog/D6 来源限制（单槽超时已覆盖；触发条件=多命令段/远程配置面，见 plans/status-command-draft.md §2） |
| 动画 cadence | 16ms 重绘 cadence（`GROK_SCROLL_CADENCE_MS` 可调）+ 80ms stream-gap | **已覆盖且更优**：事件驱动重渲 + 帧预算降级 + 空闲帧重放（空闲 CPU 0.07%，PERFORMANCE §4.2）；动画纯时间函数（motion.pas） | 无（性能维度已超，见 PERFORMANCE §1/§4.1 实测） |
| Theme 阈值 | grok 仅主题系统（5 套 hue + token）**无可复现阈值**；opencode/codex 无等价阈值矩阵 | **阈值自创于 WORKBENCH 明暗配比科学**：亮度差/对比度数值规范 → `ThemeValidate` 57 项完整矩阵（T02 薄余量 1.005-1.02 warn / T03 硬 1.03-1.10 / T04 语义 1.03/1.06/1.15 hard 其余 1.01-1.08 warn / T05 1.01-1.08 warn / T10 2000µs），硬门 3.00/7.00:1 保持 fail-closed，实测 56/56 收敛；见 `tui/WORKBENCH.md` §3.2/§3.4、`tui/DESIGN.md` §9、`tui/CONTRACT.md` §5 | 三仓借鉴主题分层、阈值自创（grok 无阈值可抄） |

### 3.3 工具 / 权限 / sandbox

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 入口 | `docs/sandbox.md`、`execpolicy` | tools/permission 相关包 | `xai-grok-tools*`、sandbox 档位 |
| 宜看 | 策略分层、审批 | 工具注册与权限 | 能力与隔离 |

**code888：** 裁决只看 `PermissionClass`（D6/D25）。

**permission profile 档位对照（D-Deep7，2026-08-15 实证）：**

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 档位集 | `SandboxMode::{ReadOnly,WorkspaceWrite,DangerFullAccess}` + 命名 `[permissions]` 自定义（编译为 `PermissionProfile`→CapabilitySet 进程级强制，execpolicy 独立决策层） | **无档位**：per-agent 规则集 `Rule{permission,pattern,action:allow/ask/deny}`，未匹配→ask | `ProfileName::{Workspace,Devbox,ReadOnly,Strict,Off,Custom}`（OS 沙箱，内核强制；与工具级批准 `xai-grok-workspace::permission` 分离） |
| 写白名单 | workspace 档 `writable_roots`（+ `ProjectRoots` 保护 `.codex` 元数据） | 无（`external_directory` 默认 ask 是唯一根外规则） | 无显式写白名单（读写以 mount 档位粒度为界） |
| 缺省 / 非法 | 有 trust 决策→WorkspaceWrite（Windows→ReadOnly）；profile 未定义 fail-closed，requirements 违禁回落 read_only | 未匹配即 ask（fail-safe 于人工） | 解析失败 warn→落 off（**fail-open 反例**）；custom 不存在则 Err |
| trusted 派生 | approval_policy 独立维度（untrusted 时 trusted 项目免确认）；档位采集自 trust_level | reply "always"→session allow 规则 | confining 档+`auto_allow_bash`→bash 免确认 |

**code888（D-Deep7 已落地，2026-08-15）：**
- 借鉴 codex：档位是编译/裁决目标而非展示名——`Decide` 内档位派生（只改裁决语义不加 IO）；workspace 档 `write_allowlist`（对照 `writable_roots`）；**非法配置 fail-closed 回落 read-only**（同 codex，grok-build 落 off 为反例否决）；元数据保护不因 full-access 豁免（对照 `ProjectRoots` 保护 `.codex`）。
- 借鉴 opencode 拒绝点：无档位纯规则集含 ask 交互兜底可行，但档位语义不可枚举审计，code888 取枚举档位 + 白名单内部规则。
- 自定：`ppUnspecified` 未启用档（0 值）保持历史行为——TOML 缺键不强制 read-only（避免存量配置全失效），显式非法值才降级；码段与 codex/grok-build 的 OS 沙箱分离（D29 已登记，排期 M8 完备后）。

**Exec git 命令风险门对照（D-Deep8，2026-08-20 实证，锚 codex #39524 + grok exec_risk.rs）：**

| | codex（3b45c2906 最新） | grok-build（19d42e3 最新） | code888（刀 41+42+43） |
|--|------------------------|--------------------------|------------------|
| git 安全分类 | **git 整类移出 known-safe**（`is_safe_command.rs`：`Some("git") => false`）——仓库配置能让只读 git 命令执行 helper（fsmonitor/filter/diff 驱动/alias=!），参数不足以建立信任；`unless-trusted` 策略下 git 一律要审批，除非显式执行策略规则 | 子命令级：`SAFE_GIT_SUBCOMMANDS` 21 只读动词（status/branch/log/diff/show/rev-parse/blame/grep/…）+ `GIT_QUERY_UNSAFE_OPTIONS` 危险选项表（`--filters`/`--textconv`/`--output`/`--ext-diff`/`--open-files-in-pager`，唯一缩写前缀 fail-closed）+ `git grep -O<cmd>` 特判 + 全局参数扫描（`-c`/`--config-env`/`--git-dir`/`--work-tree` 重定向 fail-closed；`-C`/`--no-pager`/`-P` 建模良性）+ **环境仓库配置扫描**（libgit2 读 `.git/config`/config.worktree/include/includeIf：core.fsmonitor/diff.*.textconv/alias.<safe>=!cmd 命中即风险） | **纯函数 `GitCommandRisk`/`GitCommandInfo`**（21 动词精确命中 + 危险选项表 + 缩写前缀 fail-closed + grep `-O` 特判 + 全局扫描）+ 上下文字段 `GitConfigStatus`（会话根）+ `GitTargetStatuses`（逐 `-C` 目标）；`grUnsafe` → 强制 need_confirm（即使 Trusted，锚 codex unless-trusted；`--allow exec` 显式授权 = codex 显式执行策略规则） |
| 环境仓库配置扫描 | 无（git 已整类移出，无需扫描粒度） | `local_repo_config_has_exec_risk`（libgit2 合并视图：discover 未命中 = clean、其他错误 = fail-closed risky、逐条 `local_git_config_entry_is_exec`：core.fsmonitor 非布尔 / diff.external / diff.<x>.command|textconv|external / alias.<safe verb>=!cmd） | **刀 42**：core.git `ConfigEntries` 反哺（k42 835fa3d28 + facade 再导出 k42b be9ba4153）+ 纯谓词 `GitConfigEntryIsExecRisk`（同 grok 键集；空值恒 False；fsmonitor 布尔字面量免风险；alias 只遮蔽 21 表动词；credential.helper 不纳入，与 grok 同集）+ `ScanGitRepoConfigStatus`（空根 unknown / 非 git clean / 异常 risky fail-closed）+ `SetPermissionContext` 钩子（会话根三入口自动扫描）；**刀 43**：`GitCommandInfo.CTarget` 词法链（顺序 chdir，绝对重置/相对拼接，静态操作数锚 grok `is_static_path_operand`）+ `PrepareDecisionContext` 单点（主/子代理循环共用）按命令填充 `GitTargetStatuses`（memo 上限 16；缺条 = gcsUnknown fail-closed） |
| 差异取舍 | codex 整类移除无子命令粒度（简单但把 status/diff/log 也误伤）；grok 粒度最细但环境扫描是 IO 面 | grok `-C` 建模良性依赖 ambient 扫描跟踪目标（cd/pushd 链 + 每段 git 有效 cwd）；code888 同语义但**无 shell 链解析**（命令链已整类拒绝，只 `-C` 本身） | 只读快路径（read-only 子命令 + 目标 gcsClean）保留，未扫描/未验证默认确认——两锚中间点，fail-closed 优先；`-C` 逐命令扫描对齐 grok `git_effective_cwd` |
| 挂账 | — | — | 无（D-Deep8 三刀闭环：命令分级 → 会话根扫描 → `-C` 逐命令扫描） |

### 3.4 Worktree / 多工作区

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 入口 | git/worktree utils | 项目/workspace 模型 | `xai-fast-worktree`、`.grok/worktrees` |

**code888：** D26 托管 `.code888/worktrees/`。2026-08-15 实证核验：三家均有跨进程 flock（codex `flock`/`File::try_lock`、opencode `util/flock.ts`+跨进程测试、grok fs2 多处），但均无 **worktree 池级锁**——code888 `.code888/worktrees/.lock` 池级锁为独有（原「三仓全缺」表述收窄为「三仓全缺 worktree 池级锁」）。

### 3.5 Headless / LSP / RPC

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 入口 | app-server、exec-server | server/httpapi 等 | agent stdio、ACP |

**code888：** D24 `code888/*`；实现后移按 ROADMAP。

### 3.6 配置 / 密钥

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 入口 | `docs/config.md`、`~/.codex` | 配置与 provider 包 | `~/.grok/config.toml`、auth |

**code888：** TOML（D9）+ env overlay（M9 S5/S6，2026-08-15 落地）；**不**写 `~/.grok` / `~/.codex` / opencode 家目录。

**env 配置对照（M9 S5/S6，2026-08-15 实证）：**

| | codex | opencode | grok-build | code888 |
|--|-------|----------|------------|---------|
| 通用 env → 配置键映射 | 无（env 仅 token/auth；配置全是 `~/.codex` 文件） | **无逐键映射**（有 `OPENCODE_CONFIG_CONTENT` 单键整包内容覆盖 + `OPENCODE_CONSOLE_TOKEN`；env 变量插值 `input.env ?? process.env` 属 `$VAR` 展开，非配置层） | 无（内部库读各自 env 项，非配置层） | **`CODE888_` + `__` 分段 → 点路径键**（core `LoadFromEnv`）；覆盖层链最顶层 |
| 来源溯源 | 无 | opencode debug 模式可显式配置来源显示（非逐键查询 API） | 无 | **`GetOrigin(key)`** → 'env'/层路径/'default' + `Origins` 层清单 |
| 覆盖优先级 | 无 env 层 | env content 覆盖文件 | — | **env > `--config` > 项目级 > 用户级 > 缺省**（契约钉死，GetOrigin 暴露冲突） |

**结论：** 三家均无「前缀 + `__` 分段 → 配置路径」的逐键 env overlay 层与来源查询；code888 的 env overlay +
`GetOrigin` 溯源是该粒度下的独有设计（opencode 的整包内容覆盖是近亲但非逐键映射、无来源查询）。密钥条款见
`config/CONTRACT` §2 + `plans/env-secrets-draft.md`（0600 / 不落盘 / 脱敏登记 core §6.4）。

### 3.7 域模型（`protocol`）与供应商（`provider`）

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 域模型 | `codex-rs/protocol/src/models.rs`（ResponseItem、ContentItem、MessagePhase）、`items.rs`（TurnItem、Reasoning） | `packages/llm/src/schema/messages.ts`、`schema/events.ts`（**Usage/Finish/全谱 Event**）、`protocols/*.ts` | `xai-grok-sampling-types`：`ChatContentBlock`、`ToolCallDelta`、`FinishReason`、`Usage` |
| 供应商/流 | `codex-api` | `protocols/openai-*.ts`、`anthropic-messages.ts`、`utils/tool-stream.ts` | shell stream + sampling-types chunk |
| 宜看 | 域/传输分离；**大类型取舍** | Event 谱、Usage 不变量、分文件映射 | ToolCallDelta **跨 chunk 拼装**注释 |

**code888 已充分吸收并文档化：**

- 流式解码（刀 61）：三家均在字节流上增量 eventsource 解码、事件逐个派发（codex/grok-build 走 `eventsource_stream`，opencode chunk 消费）——core `TSSEFeeder` 增量 feed 解码对齐，`ParseSSE` 委托同引擎
- 流式接线（刀 63+64）：三家无一家整包缓冲——双适配器出站对齐：`ILLMStreamTransport.OpenSSE` 活读 + mapper 单引擎整包/活流逐 delta 等价（openai include_usage 扣帧；anthropic usage 右偏合并先于 message_stop 无扣帧），`CODE888_OPENAI_STREAM=1` / `CODE888_CLAUDE_STREAM=1` 开启
- 流式渲染与出站活性（刀 65）：UI 锚 grok-build transcript 流式消息+'▌' 定稿替换（尾块投影、收束替换）；三家 HTTP 层均原生 pull 流（reqwest `bytes_stream` / go `io.Reader` / fetch ReadableStream），而 core H1 客户端为推模型（RoundTrip 阻塞期 ResponseBodyChunk 回调）→ code888 以进程内有界管道+分离线程适配成拉式 IReader（响应头到达即返回），H1 客户端 pull 化列 core 反哺候选
- 流式传输错误上浮（刀 69）：codex 传输错误分类 ApiError::Transport 上浮 + 流尝试有界重试（字节已流出站即不重发，防重复上屏）；grok-build / opencode 流错误事件呈现。code888 取「断连绝不静默定稿」共识——`ISSEErrorAware` 能力探测面（QueryInterface，无装饰 = 干净 EOF 零回归）+ 桥终端错误态（Finish 置消息先于封口无竞态）+ 双泵 EOF 分支 `SynthError('transport_error')` 收束；v1 诚实失败不做流中自动重试
- 活流头前自动重试（刀 70）：codex `stream_max_retries` 预算 + `is_retryable` 排除分类 + 指数退避（jitter ±10%、Retry-After 优先、cap 60s）+ notify_stream_error("Reconnecting N/M") 告知，ConnectionFailed 可无限重连；opencode 底座 Vercel AI SDK `maxRetries`（opencode 默认 0 决策交上层）+「no chunks sent yet 才重试」契约（408/409/429/≥500+连接错）；grok-build RetryPolicy 三分类（429+5xx Retryable / 401 AuthRefresh / 4xx Terminal）。code888 取三家交集——零字节交付铁律（AI SDK 契约）圈定安全域（发起失败/429·5xx），分类锚 grok-build server preset ∩ core HttpStatusIsRetryable，预算默认 2 锚 AI SDK、指数退避 cap 10s 去 jitter（单用户防惊群无价值）；落点 provider 层重开 OpenSSE=全新管道，规避 transport 原地重试的管道污染；头后中断维持 K69 诚实失败
- 异常处理舒适度（刀 71，用户裁决「体验舒适优先，不频繁 retrying 不停摆报错」——超越点）：三家共同短板——codex 屏上刷 "Reconnecting N/M" 行 + 内容消失双重惊扰、opencode 头后断连即死无恢复、grok-build 无流中断恢复语义。code888 三层递进静默优先：L1 provider 层头前静默恢复（K70，用户零感知）→ L2 runtime 层流中断整轮重启（RequestAndFoldResilient，只落 session 事件不上屏、桥挂起换装=旧草稿冻结新流首帧原子替换，观感连续零闪烁零消失零重复）→ L3 预算尽才 Failed 一次说清。确定性错误（protocol_malformed/4xx 终结态）绝不浪费重试即刻呈现。对照取弃：借 codex 整轮重发语义（弃其屏上刷行）、弃 opencode 头后即死、补 grok-build 缺失的恢复层；刀 72 把同一韧性补齐到子代理路径（run_agent 三态出口，S32 错误转 tool_result 语义保持）——三家均无子代理级流中断恢复
- 多段思考窗口逐段计时（刀 73）：grok-build ThinkingBlock 逐窗 collapsed 块（每思考窗独立 'Thought for Xs' 头行，elapsed_ms 逐窗测量）；codex ReasoningSummaryCell 每个 reasoning 块收束产出独立 history cell 与正文 cell 分离；opencode reasoning part 独立 collapsible section。三家共识=思考与正文交错时逐窗成块、时长逐窗可辨。code888 对照发现并修掉**两层压扁**：协议 ApplyStreamDelta kind 切换即冲刷（think/text 交错流不再被累积模型压扁成 2 parts）+ scrollback 投影 think↔text 切换分块（K68「混块恒展开」演进为纯思考块逐窗折叠，答案恒展开不吞正文语义不变）；弃 grok-build replay 服务端 elapsed 双源制（code888 只用本地墙钟，防伪值纪律一致：测不到的时长不显示）
- 头前 Retry-After 尊重（刀 74）：codex responses_retry.rs 重试决策 `err.retry_delay().unwrap_or_else(|| backoff(n))`——错误携带延迟优先、指数退避兜底（延迟源自错误消息正则解析）；opencode session/retry.ts `delay()` 头链 retry-after-ms→retry-after 秒→HTTP-date 全解析并统一 RETRY_MAX_DELAY 封顶；grok-build 采样错误类型携带 retry_after_secs（Retry-After 头秒数）。三家共识=服务端窗口提示优先于本地退避。code888 对照落地：非流式路径 M8 起已有同语义（ParseRetryAfterMs→ELLMError.RetryAfterMs→ProviderRetryDelayMs 提示优先）；本刀补齐活流路径且**零接口扩展**——初案 core 反哺（ResponseHeaders 推回调）因 intf→base 单向依赖无处安放回调类型而弃，改为 OpenSSE 非 200 确定性收敛（排空管道防有界管道死锁+限时等 feeder 收束）后经读侧 QueryInterface 探测面（ISSERetryHint，K69 同款）透出；纯函数 LLMStreamRetryDelayMs 与退避同帽收敛。取弃：弃 opencode 的 HTTP-date 解析（无 SysUtils 不臆造）；帽取 10s 与既有退避同源（codex 连接失败路径 60s——单用户 agent 静默等待舒适度取舍，>10s 窗口宁可烧预算不冻结 UI）
- 异常路径提示同帽收敛（刀 75）：opencode 对头派生延迟统一 RETRY_MAX_DELAY 封顶（delay() 内所有分支过 cap）；codex 携带延迟无显式帽但来源是错误消息正则「try again in Ns」天然小值——HTTP 头形式可巨大（Retry-After: 3600=一小时静默冻结）；grok-build 断路器 retry_after 属 breaker-open 时长语义、非 HTTP 头消费。code888 对照结论：M8 直通实现（Exit(E.RetryAfterMs) 无界）在头形式下违背舒适优先；收口为 LLMClampRetryHintMs 帽策略单一源（<0 通过/>10s 钳到 kLLMRetryCapMs），流路径延迟函数与 runtime 异常路径共用；各路径退避公式保持自治（流=指数 10s 帽、异常=M8 配置 initial·2^(n-1) 30s 配置顶）——帽统一、退避分治
- 状态写侧单源化（刀 76）：三家各有自洽状态词（grok-build 状态行相位词 'Thinking…'、codex turn 状态枚举、opencode session 状态），无跨仓统一先例——属仓内一致性议题。code888 收口原则可复用：**持久化面词汇为准统一写侧，读侧归一容忍永久保留**（UI 初始化并入 runtime 词表 'Idle'；TuiTurnActive LowerCase 归一不拆——旧档/回放两拼写均判）。辨别②实证归一必要性：移除后 runtime 词 'Idle' 本身被误判为活跃
- god-object 拆分·子代理登记簿（刀 77）：codex agent/control.rs 子代理簿记收敛为单一所有者结构（HashMap<ThreadId, AgentMetadata> 值语义条目，children_by_parent 按需扫描）；opencode session.ts 子会话 parentID 由持久化 store 持有、登记与发号分离；grok-build xai-workflow host.rs 宿主持 spawn 登记并构造注入依赖。三家共识=值语义条目 + 登记簿单一所有者 + 外部依赖注入。code888 对照落地：code888.runtime.subagent 新单元——TSubagentRegistry 纯簿记（值拷贝进出、无 IO 无线程），Id 源（session.NextId）/时钟（NowTs）method-of-object 构造注入使纯逻辑可确定性门测（Pascal 对应物即 Rust trait/closure 注入）；弃 opencode 持久化路线（子代理句柄是 M8 ④ 会话生命周期内存观测面，落盘属 session 事件流职责）
- god-object 拆分·编排簇（刀 78）：opencode tool/task.ts TaskTool 经窄端口 `ctx.extra.promptOps`（TaskPromptOps 两方法）重入宿主同一 prompt 循环开新 sessionID——子代理不复制第二套编排；codex core/tasks/mod.rs SessionTask trait "intentionally small"——任务实现收 Arc\<Session\>+TurnContext+CancellationToken 显式能力束；grok-build xai-grok-tools task/mod.rs ToolCallContext 类型化上下文按需取共享资源与 Cancellation。三家共识=消费方定义端口 + 宿主能力显式成束 + per-turn 可变成员调用期解引。code888 对照落地：code888.runtime.subagent 声明 ISubagentHost 端口接口（22 法七分组：推理/重试策略/取消/事件通知/会话资源/工具裁决审批/预算），三编排函数自由化逐行搬运；runtime implementation 区 TRuntimeSubagentHost 适配器持反向指针纯转发零逻辑（同单元 private 可见免暴露 setter 面）；弃 opencode 直接重入 prompt 循环（子代理独立消息上下文不入主 session，零行为变化约束下不可行）、弃 codex 具体类型传束（ObjFPC 无轻量 trait object，消费方定义接口更合适且避免反向依赖）；FTurnCancel/FConfirmCallback/session 绑定一律端口方法调用期解引绝不构造期快照（对齐 grok-build ctx.get 教训）；tools/protocol 层自由函数直用不进端口——端口只收宿主状态面
- god-object 拆分·hook payload builders（刀 79）：codex codex_hooks crate HookPayload 类型化定义、hook_runtime.rs 只组装 dispatch；grok-build xai-grok-hooks event.rs HookEventEnvelope 公共壳 + HookPayload untagged enum flattened 事件专属段——两家 payload 构造均归属 hooks 域单元、宿主只组装；opencode plugin.trigger 触发点内联对象字面量、契约由 plugin 类型定义承载。code888 对照落地：code888.hooks 新增 HookPayloadToolUse/HookPayloadToolResult/HookPayloadSessionId/HookPayloadBudgetExhausted 四纯函数单源——payload JSON 字段名是 hook 外部执行器跨进程解析的 wire 契约，具名单源构造点防漂移（辨别①′'tool' key 中和即四红：直测+集成断言+门档匹配两用例，实证契约消费面全景）；弃 opencode 内联字面量路线（无具名构造点，契约漂移无门测守）；FireHook 触发面留宿主（发号/时钟/registry 属触发编排非 payload 构造）
- god-object 拆分·输入队列簇（刀 80）：codex session/input_queue.rs 独立模块 629 行（InputQueue enqueue/drain/clear_pending/defer/accept 方法族分离、TurnInput 类型化条目、session 只持字段）；opencode 无持久化输入队列（每条消息一个 prompt 调用、abort 即弃）；grok-build upload_queue 属文件上传域非输入域锚点，checkpoint 思想与事件轨重建同构。code888 对照落地：code888.runtime.queue 新单元——TQueuedInput 类型 + TInputQueue 零依赖 FIFO 宰记容器 + RebuildQueuedInputs 纯函数（promoted 去重两遍扫描），session 事件写侧组装与 RunOneTurn 执行接线留宿主薄委托；借鉴 codex「队列独立成模块+排队取用分离」、拒 opencode 无队列模型（admit→promote 双阶段+进程重启恢复是 M8① 产品语义）、grok-build checkpoint 思想印证「恢复逻辑独立于队列容器」；纯逻辑面零注入即可全量单源化——比刀 78 的接口端口更轻的形态选择依据：耦合分析先问「厚的是簿记还是接线」，簿记厚则纯类+纯函数足够，无需端口仪式
- 全局可变注册表收敛·工具注册表（刀 81）：codex tools/registry.rs `pub struct ToolRegistry` 实例对象（from_tools 构造+register_trusted+entries/entries_mut 迭代面）；opencode tool/registry.ts Effect Context.Service "@opencode/ToolRegistry"——依赖注入服务非全局变量；grok-build xai-grok-tools registry/ 模块（register_tool_pack 批量注册+ToolConfig builder 防手拼漂移）。三家共识=注册表是显式类型所有者，无裸全局数组。code888 对照落地：code888.tools 裸数组 `GRegistry` + 八个散函数收敛为 TToolRegistry 所有者类 + GRegObj 默认单例（initialization/finalization 显式生命周期），八自由函数一行薄委托公开 API 零变化（消费方 runtime/server/tests 零改动）；装配期写/运行期只读线程语义保持（S5 并行执行读安全）；弃完整 DI 形态（ObjFPC 无框架，单例+委托为过渡形态、未来多实例工具集可平滑拆）；辨别②′FindSpec 读侧断链即 26 红实证 FindToolSpec 是运行期主路径咽喉——读侧契约的回归价值与写侧等同
- core 反哺·韧性原语下沉（刀 82）：grok-build `tokio::select!` 惯式（等待与取消竞速为一等原语）、codex `run_until_cancelled`（取消包裹等待库函数化）、opencode `Effect.sleep+interrupt`（可中断睡眠）——三家均以框架原语供给「取消感知等待」，调用方零手写样板。code888 对照落地：K69-K75 韧弧四处五步样板（nil 判定+已取消判定+非正延迟跳过+溢出守卫+WaitCancellation）收敛为 core `nextpas.core.agent.resilience.WaitCancelMs` 单点——比手写更安全（ms→ns 溢出回绕不可等待语义单点固化）；`StreamHasError`（枚举码指纹）/`ClampHintMs`（负哨兵透传+超帽收敛）同批下沉；protocol 字符串指纹域保持本地不换用（存档兼容不同构）；下沉判据确立——单消费者不预沉，双消费者或跨域复现才下沉
- 重试会话事件可视化（刀 83）：opencode session/processor.ts `status.set(sessionID, {type:"retry", attempt, message, action, next})`——retry 作为会话级 status 类型发布（非消息非滚动区块），TUI prompt 底部状态行承载、message >80 字符截断、session-ui 卡片 attempt+倒计时秒级 tick；codex 无通用 retry 呈现（仅 transcript save 失败特例）；grok-build 仓内无 TUI retry 呈现证据。code888 对照落地：「retry=status 投影」架构采纳——TRuntime.FRetryNote 过程态经 GetState 快照 RetryNote 字段投影 + TRetryNoteCallback 推送驱动镜像刷新（补齐 opencode status.set 的推送语义：code888 快照轮询模型里重试窗口零 delta 版本不会自推，推送是可见性关键）；状态行承载采纳且 CopyHint 保持最显著位；拒倒计时秒级 tick（每秒重渲违 M13 §4.1 性能纪律，静态 delay 足够）
- 会话重命名（刀 84）：opencode `dialog-session-rename.tsx` = DialogPrompt 文本子模态（预填当前题 value=session()?.title + confirm/cancel）、列表行内动作入口 `session.rename`；其 dialog-move-session 为跨项目目录迁移（依赖多项目 project directories 架构）；codex 无通用 rename 呈现（仅 fork_parent_title 派生）；grok-build 无会话 picker。code888 对照落地：DialogPrompt 形态采纳——picker 内 Ctrl+R 子模态 + core IInputEditor 单行复用 ReplaceContent 预填；域层单元级 RenameSession meta 原子改写（TryPeek→MetaToJSON 写回）；**拒 move**：opencode move=跨项目迁移，code888 单根模型无目标域且持久化布局牵动 M7×D19 恢复契约；取舍差异诚实记录——改名不动 UpdatedAt（修改标题≠新活动，时间分组不跳动），与 opencode update 刷新行为有意不同
- HTTP 重试语义谱系（刀 86）：opencode `session/retry.ts` retryAfterMs 全链（retry-after-ms→retry-after 秒→HTTP-date 统一 RETRY_MAX_DELAY 封顶）；codex `responses_retry.rs retry_delay()` 解析内聚错误对象（unwrap_or_else 退避兜底）；grok-build `RetryPolicy::server` is_retryable 谓词单点（状态判定与延迟策略分离）；core decorator 双纯函数（HttpStatusIsRetryable 429+5xx + TryParseHttpDateUnix IMF-fix 手工解析，K86 提升 export）；code888 provider（LLMStatusIsRetryable 委托 core 单源 + ParseRetryAfterValueMs ms 头优先+date 分支，帽在 K75 层）。择优落地：状态判定与日期解析满足双消费者判据下沉 core 单源；ms 头扩展与语义帽保留应用侧——core 60s 传输帽≠app 10s 语义帽不同构，分域不合并
- 会话元数据并发模型谱系（刀 87）：opencode 集中式 session 服务单进程单写者由构造保证（`handlers/session.ts` setTitle 单一出口）；codex 持久化迁 sqlite 状态库事务化串行（`codex-rs/state`，rollout 录制经存储层排队）；grok-build 共享任务态细粒度 Mutex 纪律（`xai-tool-types/task.rs`）；code888 TSession 内 RecursiveMutex 七入口串行化 + 锁内全字段读→整文件写的「末写者全量快照」语义（K87）。择优落地：拒绝外部化（全局调度器/sqlite 依赖）保持分层——把 codex「存储点串行化」思想缩编为会话对象内锁；辨别诚实记录：摘锁压测未抓红（快照语义终态自洽），确定性判别由桥层 busy 放行用例承担
- 重试呈现谱系（刀 88）：codex TUI 静态重试文案（attempt 计数，无倒计时）；opencode retry-status 静态投影（session 级 status，K83 已锚）；grok-build 无此面；code888 结构化 RetryRemainMs wire + UI 单调钟自持衰减 + 有界窗口 250ms cadence（复用流式 16ms TickInterval 机制）秒翻转沿驱动差分单行重渲——活倒数「等 3s→2s→1s」三家首例。择优落地：拒绝全局定时器与 UI 跨钟基对齐；窗长随快照投影、衰减所有权归 UI 单点（重试窗口无快照推送，构建时折算撑不过投递间隙）；延迟从文案内嵌升级结构化字段=wire 卫生演进（RetryNoteText 单点去尾，golden 同步更新）
- 多根/会话迁移谱系（刀 89）：opencode 最完整——项目身份=git 仓三级解析（`project.ts resolve` common dir 缓存→remote→root，无 git=ID.global）+ ProjectDirectories 登记表（list/get/contains/create/remove 挂 projectID）+ MoveSession 同项目跨目录（跨项目 DestinationProjectMismatch 拒；可选 git 变更 capture→apply→discard 三段式随迁，失败分型 Capture/Apply/ResetSource）；codex cwd 元数据软过滤（resume_picker All/Cwd 两态切换，键控在展示层无 move）；grok-build 无证据。code888 磁盘分桶天然多根就绪（sessions/<key>/<id>），立项对齐 opencode 项目粒度、config 显式登记先行——详 docs/plans/multi-root-migration.md
- 流式 thinking 展示（刀 66/67/68）：三家分野——grok-build thinking_delta 流入滚动区独立开放块（换类关闭）+ 'Thinking…' 状态相位（tracker 活动优先级）+ 定稿 ThinkingBlock 三态折叠（Collapsed='Thought for Xs' 头行、Truncated 默认、Expanded；时长 live 本地钟/replay 服务端 elapsed，防 0.0s 假值）；codex 不进 transcript，累积抽首个 `**粗体**` 作状态微光头、收束提交弱化斜体摘要体（无时长）；opencode 设置门控+首个 markdown 标题作节标题。code888 取 grok-build「流入尾区」形状+与定稿投影连续（同块 Title）；刀 67 续借两家：grok-build 状态相位（`TStreamPhase` + `TuiEffectiveStateText` 覆盖 '[Thinking]'）与 codex 头提取（`StreamThinkHeader` 首个闭合粗体、流式尾/定稿投影同规则收束无缝）；刀 68 落地 grok-build 折叠语义：TPart.DurationMs + runtime 秒表实测首段思考窗口，纯思考块折叠 'Thought for X.Xs'（混文本块恒展开不吞正文——对 grok collapsed-only 的择优修正），缺测回退 '… Thought' 同防伪值纪律
- 会话列表（刀 62）：opencode `dialog-session-list.tsx` 时间分组（Today/日期标签）+ 两段式删除确认（press again to confirm）+ rename/move 动作族——code888 兑现时间分组头与两段式删除（桥守卫绑定中会话）；rename/move 已兑现（K84/K85/K87 重命名 + K93 跨根迁移：`TestK84RenameSessionDisk`/`TestK84PickerRename`/`TestK92MoveSessionDomain` 全绿）

- protocol CONTRACT：StreamDelta 完备最小集、Usage、FinishReason、ToolResult 分 kind、公开 **Make/Validate/Codec** API、**§10 三仓取舍**、opencode 事件折叠表  
- provider：**mappings/openai-compat.md**、**mappings/anthropic-messages.md**  
- 总览：[`protocol/ARCHITECTURE.md`](./protocol/ARCHITECTURE.md) · [`provider/ARCHITECTURE.md`](./provider/ARCHITECTURE.md)

### 3.8 agent 循环 / steer / 输入队列

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 入口 | `codex-rs/` InputQueue、RolloutBudget | 事件溯源 steer/queue（`packages/core`） | shell turn 循环 |
| 宜看 | 输入队列 + 预算 rollout | steer 注入 + 事件重放 | 预算/取消语义 |

**code888（M8 ① 已落地 2026-08-14）：** runtime CONTRACT §3.1 admit→promote 双阶段 + steer；ARCHITECTURE §6.4 doom-loop/max-steps 收尾。

对照结论（借鉴 / 拒绝 / 理由）：

| 决策点 | 采纳 | 理由 |
|--------|------|------|
| admit/promote 显式分离 + 双事件落轨（`user_message_queued`/`user_message_promoted`） | 借鉴 opencode（PromptAdmitted/Prompted） | 入队即持久、可重放、可恢复；promote 才写模型可见 user message |
| 队首 promote、跑完（completion）才 pop | 借鉴 grok-build | 杜绝 displace 竞态；同步模型下等价「每次 promote 恰一条」 |
| 取消保留未 promote 输入 | 借鉴 opencode/grok-build（codex 丢弃） | 二比一；且事件轨持久+重启可恢复契约要求保留；codex 丢弃依赖 UI 草稿回退，code888 无此设施 |
| 恢复：queued 事件中未被 promoted 引用的重建队列 | 借鉴 opencode inbox `promoted_seq IS NULL` | 幂等、去重可靠 |
| SQLite 事务内投影一致性 | 拒绝（opencode） | Pascal 侧用「先落事件再构造 message」顺序，同步模型无并发窗口 |
| LWW/多 client 队列 UI 协议、send-now/interject | 拒绝（grok-build） | 单进程 runtime 属过度设施；steer 留 M8 后续刀 |
| RolloutBudget 硬停 | 拒绝（codex） | 预算刀（M8 ②）按 CONTRACT 用 budget_warning 前置，不硬断 |

**M8 ② 预算阈值提醒对照（2026-08-14 落地）：**

| 决策点 | 采纳 | 理由 |
|--------|------|------|
| 加权扣减 output×4+input×1 | 借鉴 codex RolloutBudget（output×sampling_weight + input×prefill_weight） | 贴近成本定价；code888 独有语义（opencode 分列原始数、grok-build 等权且按 agent 调用计数——2026-08-15 核验：host_service `spent=agents_used`，output 仅加 output_tokens，无 input 加权） |
| 剩余低于阈值发前置警告（每窗口一次） | 借鉴 codex `reminder_at_remaining_tokens`/reminder 每窗口一次 | 前置 budget_exhausted，不硬断；opencode 无预算裁决、grok-build 回合末硬停 BudgetLimited 均拒绝 |
| warning 事件携带 remaining/threshold | 参考 grok-build `BudgetState{spent,remaining}` 结构 | payload 形状 `{"remaining","threshold"}` |
| 请求级钳制/未知用量悲观耗尽 | 拒绝（grok-build） | 属子代理额度语义，留 M8 ④ 子代理控制面再评估 |
| maxOutput 预留缓冲 | 延缓（opencode COMPACTION_BUFFER） | 防「警告与耗尽瞬间穿越」需 provider 窗口预留语义，现无窗口概念

**M8 ③ doom-loop / max-steps 对照（2026-08-14 落地）：**

| 决策点 | 采纳 | 理由 |
|--------|------|------|
| 同 tool+同 input 连续重复达阈值判死循环 | 借鉴 opencode DOOM_LOOP | 语义一致；key 复用 `MakeApprovalKey`（tool:input_json） |
| 循环终止/继续交给用户（非无限重试） | 借鉴 opencode DOOM_LOOP 问询 | 复用 S10 `TConfirmCallback`（布尔决策）；无回调 fail-closed 终止（headless 安全） |
| 步数上限 → 强制纯文本总结收尾 | 借鉴 opencode MAX_STEPS_PROMPT | 一次性无工具推理输出总结，不再发起工具；落 `turn_finished` 事件 |
| workflow `PauseKind::NoProgress` | 参考（grok-build） | 循环/无进展信号一致；code888 以 turn 级事件表达 + 状态机合法收尾 |
| codex token_budget 固定步数 | 拒绝（codex，S11 已对照） | 预算已用加权实报实销，步数上限仅作兜底 |

**M8 ④ 子代理控制面对照（2026-08-14 落地）：**

| 决策点 | 采纳 | 理由 |
|--------|------|------|
| 薄句柄只含 id+元数据+状态快照 | 三仓一致采纳（codex SpawnAgentResult / opencode task Info / grok-build SubagentSnapshotStatus；2026-08-15 实证核验：codex 句柄实为 id+nickname，状态快照不入句柄） | `TSubagentHandle` 值语义；Id 唯一寻址，状态走查询 |
| 注册表只存元数据、不持执行体引用 | 借鉴 codex `Weak<ThreadManagerState>` 防环 + grok-build coordinator 持控制 token | `TSubagentHandle` 全值字段 = 天然弱注册表 |
| 取消/失败/完成状态分离建模 | 借鉴 grok-build `Cancelled/Failed/Completed` | `ssRunning/ssDone/ssFailed/ssCancelled` |
| 子代理错误透传 tool_result（不再吞成 cancelled） | 借鉴 grok-build completed{cancelled}/failed 区分 | M8 ④ 顺带修正 S32：`'run_agent: cancelled'` 精确匹配区分取消 vs 错误 |
| codex mailbox / InterAgentCommunication | 拒绝 | 同步模型无投递时机；留异步时代再评估 |
| opencode Effect fiber 取消 + 强引用 registry | 拒绝 | 依赖其运行时；同步循环借用不了 |
| grok-build actor channel 协议 / completed 缓存上限 | 裁剪 | 直接方法调用；会话生命周期累计（值语义无泄漏） |

### 3.9 daemon 鉴权 / UDS 控制面

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 入口 | app-server 凭据面 | server/httpapi 认证 | UDS 文件权限控制面 |
| 宜看 | 本机鉴权策略 | token 校验 | socket 权限 + 控制命令 |

**code888（M12 后置刀已落地，2026-08-15）：**
- 借鉴 codex：**本机文件权限即认证**（UDS socket 0600 + 父目录 0700，越权拒启）+ **常量时间比较**（`ConstantTimeStrEq` 双循环到 max len，长度差天然非零——防 timing side-channel）+ initialize 每连接 opt-out 语义（code888 = 白名单缺省全收，向后兼容）。
- 参考 opencode：**env 密码模式**（`OPENCODE_SERVER_PASSWORD` 预设，无自动生成/落盘；desktop sidecar 用 randomUUID 经 env 传递，**2026-08-15 实证核验修正**：原记「service start 32B 随机密码 + 0600 文件」不存在）→ code888 `ResolveServerToken`：env `CODE888_SERVER_PASSWORD` → `<home>/server.auth`（0600，组/他位越权拒启）→ 首启 `SecureRandomBytes` 32B hex secret 落盘；`code888/auth` 握手指纹对齐。「env 优先 + 文件持久化 secret + 首启自动生成」为 code888 自定（codex `--ws-token-file` 亦为文件承载 secret，但无自动生成）。
- 借鉴 grok-build：**UDS 文件权限控制面** → `code888 server daemon --uds <path>`（core `UnixListen` 反哺：bind 前 unlink + chmod 0600）+ `code888/control/ping|status|shutdown`。
- 拒绝/修正：codex 的「非回环拒绝」（其含义是未显式配置即拒）因首启自动生成使 token 永非空，改为「非回环放行 + 启动提示 token 位置」（与 opencode 全时密码语义一致，默认安全）；grok-build 的字节代理桥（无反向请求通道，不必要）。
- 自定：**停机机制**——阻塞 `accept` 无法被 close 唤醒（Linux 语义），`ServeAcceptLoop` 用非阻塞 `TryAccept` + `IEvent.WaitTimeout(50ms)` 节拍（shutdown `SetEvent` 立即唤醒）+ `GPool.Shutdown` 等存量连接自然结束（优雅关停）；订阅过滤用**专用递归锁 `FSubMut`**（hook 回调发生在 `FTableMut` 持锁上下文，共表锁 = 非递归互斥重入死锁）。

### 3.10 sandbox 档位

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 入口 | `docs/sandbox.md`、execpolicy | sandbox 相关包 | SandboxStartup 内核级隔离 |
| 宜看 | 档位分层 | 隔离实现 | bwrap/内核隔离 + Conflict 语义 |

**code888（D29 已登记）：** OS sandbox = nextpas.core.process 子进程包裹门面（bwrap 优先），排期 M8 runtime 完备后。**预研 draft（2026-08-16，[`plans/os-sandbox-draft.md`](./plans/os-sandbox-draft.md)）**：冻结门面边界（core `nextpas.core.process.sandbox`：纯数据 `TSandboxSpec` + 无 IO `BuildBwrapCommand` + `BwrapAvailable` 探测；不可用即拒 fail-closed，否决 grok 落 off；Proc=False 默认规避容器 mount proc 失败，对照 codex `run_bwrap_with_proc_fallback`），未开工。**已实现（2026-08-16）：** core 反哺两步（`1708e2364` 门面 + `671ff6fb6` 判空零值修复）+ code888 接线（`TToolContext.Sandbox`/`ToolExec` 包装/`tools.sandbox` 键/fail-closed 退出码 3），门测 test-tools 48 含 skip 语义，全量 13 门测绿（明细见 ROADMAP §8）。

### 3.11 hooks 事件面

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 入口 | 11 事件 + schema + matcher 分组 | hook 事件面（tool.execute.before/after 等） | 15 事件 + GateKind 三档 |
| 裁决 | ConfiguredHookMatcherGroup（matcher 分组键） | 订阅方自过滤（无内置 matcher） | GateKind::Observe/Tool/Stop 三分支 |
| 门结果 | —（外部钩子由目录管理） | 插件体系沙箱 | 门结果解析 fail-open |

**code888（M10 S4/S5 已落地，2026-08-15）：**
- 借鉴 codex：matcher 作为**注册态预编译**（小写归一，而非每事件重解析），gkTool 按 payload `tool` 字段匹配。
- 借鉴 grok-build：**GateKind 三档语义**（Observe 无裁决 / Tool 可 Block / Stop 终止 turn），Stop 触发即停、后续回调不再派发。
- 拒绝：opencode 无内置 matcher（订阅方各自过滤 → 无法统一门档/审计，否决）；grok-build 门结果 fail-open（门异常视为放行 → 与 permission deny-wins 冲突，否决；code888 门回调异常 fail-closed 视同 `hdBlock`）。
- 自定：Tool blocked 结果语义 = runtime 把该 tool_call 替换为 blocked 错误 tool_result、流程继续；Stop = turn_finished{hook_stop} 正常 Completing→Idle 收尾；S5 信任分层 = gkTool 需总开关+信任来源、gkStop 需信任来源、`''`（内部来源）始终信任，config 键 `hooks.tool_gate` / `hooks.trusted_sources`。

**code888（K105 竞技胜出，2026-08-28）：** 超时分级 `RegisterGateHook(ATimeoutSec=5)`/`RegisterStopGateHook 600` + `GATE_EXIT_CODE=2` 文案 `timed out after {ms}` + **fail-closed**（同步核超时/异常→hfrBlocked，非 grok-build fail-open）+ `Command.Timeout` 分级 kill_group + 单槽常驻线程 0 阻塞（`TSingleSlotRunner` Pump 仅置 dirty+TrySend，100 pumps <5ms，线程 Receive→Exec，FBusy/FDirty 单槽合并）+ bench 硬门槛 `tui.DiffInto.idle-zero` 190ns / `tui.StatusStripEscapes.throughput` 10.9µs≈320MB/s（>50MB/s）——对 grok 每帧逐 cell 空扫与 opencode 无单槽形成量化胜出。

### 3.12 git diff / revwalk（M5 首刀，2026-08-15）

### 3.13 超越点实证核验（2026-08-15）

> 方法：explore 子代理逐仓源码核验 ROADMAP §8 / 本文件声称的「三仓缺失/独有」点。
> 裁定三档：**成立**（对照真实）/ **收窄**（原表述过宽，修正后成立）/ **证伪**（code888 非独有，与对照仓同构或对照仓有等价物）。

| 声称（原文） | 裁定 | 证据要点 |
|---|---|---|
| M6：三仓均无显式状态机+事件总线+CancelOp 双向分离 | **收窄** | workspace 编排层（9 态+CanDispatch 转换表+命令/事件总线+CancelOp）三家确无；但 opencode 有 durable `EventV2` 总线（SQLite seq+replay）+ run 级状态机；grok 有 plan-mode/goal 状态机 + `xai-workflow` 可回放 Journal；codex session 层有 actor 循环 + `Op::Interrupt`/`Op::Shutdown` 分离 |
| M7 S2：跨进程 advisory lock 三仓全缺 | **收窄** | 三家均有跨进程 flock（codex `flock`/`File::try_lock`、opencode `util/flock.ts`+跨进程测试、grok fs2 多处），但均无 **worktree 池级锁** |
| M7 S13：主 active 不被子代理抢占（超越） | **证伪** | grok `WorktreeKind::Subagent` 同样独立 worktree 并行、不抢占主（snapshot/rehydrate 保存-恢复）；code888 与其同构 |
| M8 ②：code888 加权记价独有 | **成立** | opencode 分列原始数无裁决；grok 等权且按 agent 调用计数（`spent=agents_used`，output 仅加 output_tokens） |
| M8 ④：值语义弱注册表 | **成立** | codex `Weak<ThreadManagerState>` 防环、grok coordinator 控制 token 均确认 |
| M12 S13：gate 门闩对照（拒三家） | **成立** | codex exec-server -32010+30s TTL；opencode run-coordinator join+wake 合 1+SQLite durable；grok leader 软独占+断连顺位+4096 live 回放——全部实证 |
| M12 S14：并发模型对照 | **收窄** | exec-server 每连接串行属实；app-server 实为 processor+outbound 双循环+每连接 task，turn/start 立即返回、turn/interrupt 不被阻塞（原「cancel 被阻塞」仅对旧 stdio 读循环成立） |
| M12 后置刀：订阅 opt-out / UDS 0600 / 停机 | **成立** | codex `initialize opt_out_notification_methods` 确认；grok 无 UDS socket 0600、停机靠信号+取消 token（确认） |
| M13 S4：scrollback 视口化免渲染 | **收窄** | grok block+wrap cache + TermSink + off-screen 淘汰确认；opencode TUI 全量渲染（确认），但 Web 端有虚拟化时间线 + direct-mode block 模型 |
| M13 S6：渲染性能超目标 | **成立（有参照）** | grok 目标 `bench.md`：50-200µs/frame、500µs 异常线；code888 打字帧 2.08µs / 10 万行视口 153µs / 追加 3100 万 token/s（S6 关闸数据） |

**净结论**：原「三仓缺失/独有」类声称经核验多需收窄到具体机制层（池级锁、workspace 编排层、TUI 层）。code888 的真实独有点集中在：**workspace 编排层状态机 + 命令/事件总线 + CancelOp 组合、worktree 池级 flock、门回调 fail-closed（拒 grok fail-open）、FSubMut 专用递归锁、非阻塞 TryAccept+事件轮询停机、加权预算 output×4+input×1**；其余多数是「与最强实现同构或更彻底」，而非独家。

### 3.14 并发地基与工具调度（2026-09-25 预研草案 + 线程/池/连接探讨）

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 请求并发 | 异步任务派发 + 阻塞池隔离；并行开关随调用携带 | 调用点配额（文件 8、远端 4）+ 异步队列 | 统一异步运行时 + epoll；子代理准入 32 并发，超限排队，可配拒绝 |
| 工具调度 | 逐调用派发，无单一全局队列；关键区单许可锁 | 按路径单许可锁；无单一全局队列 | 分区限流：按路径 FIFO + 独占防饿死；媒体按批次按名限流；通知有界队列 |
| 线程 containment | task 模型，会话非线程 | Effect 纤程，会话非线程 | **漏**：每 session 一 8MB 栈 OS 线程（`ses-*`，`spawn.rs:2616`）；每 AgentView 一 `edit-hl` 线程（无 Drop 回收；2026-09-25 活体快照，现单全局 worker）；阻塞池 16/池闲置不退（`keep-alive = MAX`）；实测单进程 912 线程 / VmRSS 3GB |
| 资源池 | — | — | 两层 MCP 池（agent 级常驻 + session 级复用，代际切换）；MvpAgent 单例复用跨 WebSocket 重连 |
| 连接 accept | 双循环（processor + outbound，`OutboundControlEvent` 协调，不共享可变状态） | 平台托底（`node:http` + Effect `listenEffect`，无手写 accept 循环） | 单循环 `tokio::select!` 四路（cancel + accept + 事件 + 响应），每连接独立 task |
| io_uring | 数据路径无采用证据 | 无对应项 | 仅沙箱拒绝列表，无数据路径采用 |

**code888 选择**：请求侧高级 IO 队列模型（固定 worker + 有界队列 + 反压双模）；
工具侧全局调度器加分资源通道（全局准入 + 文件/进程/网络/媒体独立通道 +
同路径互斥）；门在建池前（排队者不占线程，team 用完即释，无 per-view 线程）；
五池复用（执行线程/连接/内存块/文档对象/上下文，草案 §8）；
连接层四层流水线（poller 就绪 + 协议解析 + D37 门 + 固定 worker，草案 §10；
缝合点：`NativeSocketHandle` + `platform_poller_*` readiness + 批量 `TryAccept`（单轮 64），
core 零反哺；`TPoller.AsyncAccept` 完成回调为候选，C2 取 readiness 一侧）。
拒绝单一全局 FIFO、thread-per-agent、thread-per-session、per-view 常驻线程、
无界池、v1 io_uring、手写 epoll。详见
[`plans/concurrency-scheduling-draft.md`](./plans/concurrency-scheduling-draft.md)。
实现只走 `nextpas.core.*` facade（`io.poller`/`net.async.*`/`mem.blockpool`/
`http.pool` 现货），缺口走 worktree 反哺。

### 3.15 turn 执行层线程成本（2026-09-27 实测轮；C9 / 真实出站基准）

问题：N 个并发 turn 下，**执行侧**占多少 OS 线程；**出站 feeder 侧**占多少。
两��必须分开记账。三家对照全部重新取证（子代理 70 次调用，路径逐条核实）：

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| turn 是什么 | `tokio::spawn` 的 **task**（`core/src/tasks/mod.rs:388`，宿主 `Session::start_task` `:285`） | **Effect fiber**（`Effect.forkIn`，`src/effect/runner.ts:83-90`） | **每 session 一个 OS 线程** `ses-{prefix}`，8 MiB 栈（`spawn.rs:2616-2624`） |
| 执行侧线程随 N 增长 | 否（worker 数 = tokio 默认 = 核数；**代码里没有** `.worker_threads(n)`，唯一多线程 builder 在 `arg0/src/lib.rs:290-294`） | 否（单 JS 线程 + fiber，零 OS 线程） | **是**（每 session 一线程，且每线程再套一个 `new_current_thread` runtime，`spawn.rs:40-42`） |
| 出站 HTTP | 全异步 `reqwest`（`http-client/src/client_builder.rs:277`；`reqwest::blocking` 只在 otel/代理旁路） | 平台 fetch + fiber 挂起 | 异步，但每 session runtime 挂 **16 宽 blocking 池**且 `thread_keep_alive = Duration::MAX`（`xai-tty-utils/src/runtime.rs:32,35,50-54`）——**永不归还 OS** |
| 字节流→帧流 | 1600 容量有界 mpsc（`codex-api/src/sse/responses.rs:70`，裸字面量无常量名） | `Transport<Body,Prepared,Frame>`（`packages/llm/src/route/transport/index.ts:15-22`）+ `Framing<Frame>`（`route/framing.ts:19-22`，`sse` 实现 `:24`）——**显式两段分离** | 走自己的 hub SDK |
| 取消 | 每 turn `CancellationToken`（`tasks/mod.rs:305,369`）+ `AbortOnDropHandle`（`:17,428`）+ 兜底 `handle.abort()`（`:922`，100 ms 宽限 `GRACEFULL_INTERRUPTION_TIMEOUT_MS:67`） | `AbortController` 挂 `Effect.acquireRelease`（`session/llm.ts:361-366`） | `biased select!` cancel 优先 |
| LLM 全局并发门 | **无**（`Semaphore` 在 LLM 路径零出现） | **无**（LLM 层 unbounded；`concurrency:"unbounded"` 那处是上下文加载） | 子代理准入 32 |
| 会话互斥 | — | 每 session 一个 `Runner`（`session/run-state.ts:57-68`） | — |

**code888 的选择**：
- **借 codex**「turn = 可取消的独立执行单元，取消靠对象生命周期传导」——
  turn 与连接彻底解耦，连接层零常驻线程（C4 已落地，实测 8 空闲连接零 worker 占用）。
- **借 opencode** 的 `Framing` 字节流→帧流**两段分离**：本仓已有同形分界
  （`provider.http` 的 `TSSEBridge` 只搬运字节，`provider.sse` 只切帧），
  这正是 feeder 层能独立计数的结构前提——把两层读数混成一个数会丢掉这个分界。
- **借 codex 的有界通道**语义：SSE 帧背压有界（本仓已由管道容量承担），
  拒无界堆积。
- **拒绝 grok-build 的每 session OS 线程**（含其 16 宽 blocking 池 +
  `keep_alive = Duration::MAX` 永不归还）：线程成本**按构造**随 session 数线性增长。
- **拒绝**为省 feeder 线程而把 feeder 读数并进 turn 读数——那会掩盖真实成本。

**订正一处旧记录**：早前记的「grok-build 912 线程 = `17 × N_sessions + 25`」
中，**公式本身无法从源码复现**（取证只枚举出约 10 类 per-session 线程，
`+25` 的常数来源找不到）。可从源码确证的是**结构事实**：每 session 独占一个
8 MiB OS 线程 + 一个 `new_current_thread` runtime（其 blocking 池上限 16、
`keep_alive = Duration::MAX`）+ 约 10 类 per-session 辅助线程
（`fsnotify-watcher` / `index-manager` / `envrc-load` / `fuzzy-daemon` 等，见
`docs/plans/concurrency-scheduling-draft.md` §9.1 清单）。**结论方向不变**
（线程成本随 session 线性增长），但**数字口径按此订正**，引用时不再写死 17/25。

**code888 实测对照**（本机 44 核，真实出站 HTTP，`make bench-turn-real`）：

| N | turn 执行侧（`PoolStarted`） | 出站 feeder 侧（`FeederLive`） | 进程峰值 OS 线程 |
|---|------|------|------|
| 128 | 44 | 44 | 137 |
| 256 | 44 | 44 | 137 |

turn 执行侧**与 N 无关**（恒为 CPU 核数），即已达成「不随并发线性增长」；
但 44 这个值同时**限死了并发上限**（feeder 侧被 turn 池耦合在 44），
彻底解耦需要 turn 侧进一步异步化（见 `docs/nextpas-core-bridge.md` §6.8）。

### 3.16 turn 提交准入（2026-09-27，C10 实证轮）

问题：N 个并发 turn 提交时，**提交点**要不要准入；超限是排队还是拒绝；
拒绝长什么样（wire 码、data、可重试）。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 提交准入 | 逐调用直接派发，无单一全局门（`code-mode-runtime` 的 service contract：调用即派发；洪泛下全部进入执行队列） | 调用点配额：文件指令 8、远端拉取 4（`packages/opencode` 调用点常量，超限走异步队列等） | **三层信号量**（`xai-computer-hub-sdk/admission.rs`）：session(16) → connection(256) → global(1024) 固定序获取，防「占着全局等局部」的死锁；单共享 deadline 横跨三层（总等待 ≤ `wait_timeout`，不是 3 倍）；**有界等待**（默认 3s）+ 超时**具名拒绝**（`-32016` "tool_busy"，data 带 `{"code":"tool_busy","retryable":true}`）；**过载 wire 形状单源**（`overloaded_response` 同时供准入超时与 demux 队列满两条路，永不漂移） |
| 拒绝形态 | 无全局拒绝（各调用点自管） | 队列等（无具名 shed 码） | `-32016` + `retryable:true` + 3s 有界等（拒绝即错误响应，不静默丢） |

**code888 选择（C10）**：借 grok **三层中的两层思想**（全局优先 + 分通道上限 +
有界等待 + 具名可重试拒绝），借 opencode **分通道上限**（scTurn 8/136 独立 lane），
**拒** codex 无全局门（洪泛下全进池队列，无界堆积）。
形态差异三处：① grok 是三层信号量（session/conn/global），code888 是
**全局 + 通道两层**（`SchedDecide` 判定序：同路径 → 全局 → 通道），turn 无
session 层——同 session 串行已由 `TSessionGateTable` 承担，不在 D37 重做；
② grok 的等待是「占着信号量等」，code888 的 `Enter` 是「只占队列位不等运行位」，
排队者**不占执行线程**（D37 纪律，`LockedAdmittable` 只看运行位）；
③ grok 拒绝码 -32016 系其 tool 协议私有段，code888 取 **-32002**
（server 扩展段，-32001 鉴权前例；S13 记 codex exec-server 用 -32010 拒活跃
连接——本码另取，不照抄），data 同形 `{"code":"turn_shed","retryable":true}`。
超时 30s（grok 3s 同形放大：C9 TIER_B 档排空约 3.4s，30s 是 8 倍余量，
远小于档 deadline 60s）。

**K79 实证轮后注（2026-09-28）**：C10 原门测在 `dispatch=8` 下 shed 恒 0——
drain worker 占着 `Enter` 等门，dispatch 池先满，门排队恒 ≤8，shed 不可达。
这是接线错位不是门错：FIFO 排队者只该占等位（K79 后 `TryEnter`/`Enter`
快径：运行位空闲即占，不被跨通道排队拖住），而门又必须看到真并发才有意义，
故洪泛门测 dispatch 放宽到 `TIER_C=160`（F1 后已收回 8：等位队列接管排队，
shed 不再依赖上游宽度；K79 前旧粗 FIFO 把跨通道排队计入，
turn 排队时 meta 新到者被迫排队，C9 实测 accept shed 110+ 风暴——同根同修）。
另修真缺：异步终态帧 `Enqueue` 后无 `wake`（`TurnTaskProc` 帧的 wake 只覆盖
首段，终态帧滞留 OutSink、计数终态但客户端永收不到），`DaemonTurnDone`
补 `WakeAcceptPoller` 后 C10 160 进/容量 136/shed 区间 1..24 全绿（F3 对齐
洪泛后连读三轮 136/24；顺序发送下曾随负载漂 16~24）。

### 3.17 出站送达记账（2026-09-28，C11 冻结轮）

问题：响应帧 `Enqueue` 入队后，送达如何记账；入队失败 / 写不下 / 连接摘除
三条丢帧路径如何处理；泵挂起如何重刷与可观测。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 入队失败 | Request 满降级 overload 再 `try_send`，overload 满 warn 丢；非 Request 满转阻塞 `send`（`app-server-transport/src/transport/mod.rs:229-256`） | `dropping+offer=false→fail(SubscriberOverflow)` 慢者自爆不连累快者；实例路径 `unbounded+offerUnsafe` 永不丢（反例，`packages/core/src/event.ts:152-164`） | `admit_pending` identity 去重拒收；`RemoteSync` 512 满→紧急 flush→丢最老 64（`xai-grok-shell/src/remote/sync.rs:6-28`） |
| 写不下挂起 | 泵 `recv` 阻塞；`try_notify` 以 `try_reserve`+保留容量守卫直接 `false`；ws ping-control 满直接断连 | 生产者永不背压（`PubSub.unbounded`+dropping 队列），慢端以 fail 可观测而非挂起泵 | broadcast 满不挂生产者，慢端自收 `Lagged(n)` 跳过并 warning+metric 继续 |
| 摘除后收尾 | 任一 task 结束即 cancel+abort 对端并统一发 `ConnectionClosed`；rpc reader 按序 drain pending 全 `Closed`+terminate（`exec-server/src/rpc.rs:596-626`） | `addFinalizer(unsubscribe+Queue.shutdown)`，layer 终结 shutdown 全 PubSub，`takeUntil(disposed)` | `Closed` 断循环；`RemoteSync Drop` 丢 pending（JSONL 为准）；`transition` 按 cause 分 fallbacks/completions |
| 泵触发点 | `writer_rx/writer_control_rx/disconnect` 三路 select；stdio `write_all`，ws `send(text)` | `fromQueue/fromPubSub` 拉动+`Sse.encode`；heartbeat 10/15s；客户端 for-await+指数退避重连 | `output_rx/notif_rx.recv` 拉动；`watch` 防 lost-wakeup；`sweep_stale` 年龄门限后台回收孤儿 |
| 送达计数器 | `write_complete_tx` 写成功才 ack，无成功即无确认；无统一送达计数 | 无逐帧 ack，以 durable `seq+commit` 原子提交+replay 抑 stale 为准；可观测=OverflowError+heartbeat | `finish_delivery` commit 成功才 Delivered；`ClipboardDelivery` 三态+telemetry；`EventLag(n)` 把丢数 wire 化 |

**code888 选择（C11）**：借 codex `write_complete_tx`（帧自带确认钩子，泵
socket 写成功才记 delivered——正对 K79“计数终态但客户端永收不到”），借
opencode `dropping+fail-fast`（慢端自爆具名溢出，不阻塞泵与生产者——挂起
必须转为可观测失败+重刷），借 grok `commit` 门控 + 三态 + `Lagged(n)`
（提交成功才翻 Delivered，三条丢路径分别计数）。
**拒** codex overload 满 warn 丢弃无计数（C11 要求三条丢帧路径各有计数器），
拒 opencode `unbounded+offerUnsafe`（无界队列违背出站有界背压），拒 grok
`Drop` 丢 pending 用于终态帧（摘除后必须进 completions/fallbacks 记账，
终态帧不可跳过，必须可重刷）。

### 3.18 非阻塞准入：等门不等占线程（2026-09-28，F1 冻结轮）

问题：准入等待时执行线程在干什么；drain worker 占着 `Enter` 等门如何解开。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 等门形态 | 计数器 + `try_acquire`，满直接 shed 不停车；或挂 `oneshot.recv()` 的 tokio task，线程让给 executor（`exec-server/src/rpc_server_requests.rs:22,77-99`；`code-mode/src/grpc_session/callbacks.rs:41-68`） | 调用线程写完 inbox / 置 `pendingWake` 标志即走；排队的是 DB 行 + Effect fiber；drain 完成后链式起 successor（`session/run-coordinator.ts:81-92`；`session.ts:368-382`） | 三把 `tokio::Semaphore` 按固定序拿，`timeout_at(deadline, acquire_owned())` 挂起 task；内存 `VecDeque + oneshot` 停车，子任务完成事件触发 `start_queued_within_capacity`（`admission.rs:163-203`；`task/coordinator/queue.rs:16-80`） |
| 唤醒路径 | `complete()` 回调投递 + `select!{ closed / send / response }` 超时 shed | drain 成功且 `pendingWake` 时起 successor；慢订阅 `fail(SubscriberOverflow)` 自爆 | 完成事件驱动重审准入；`QUEUED_REAP_INTERVAL=1s` 只回收取消 token，不轮询容量 |
| 超时 | `call_timeout` 具名 shed（`PendingRequestLimitExceeded`） | 无显式超时（durable 可回放） | 单共享 deadline（默认 3s）→ `Overloaded::Timeout` → `-32016 tool_busy` |

**code888 选择（F1）**：grok-build 式**事件唤醒**——drain worker 只做
`TryEnter` 即返，把排队态搬进 daemon 侧有界队列（`VecDeque` + deadline），
`Leave`（= 子任务完成事件）触发重试准入。线程池现实下这是唯一不保留线程
又不加轮询的形状。
**拒** codex 纯回调重投（把重试推给调用方，洪泛拒绝率高，需调用侧退避——
daemon 客户端无退避语义）；**拒** opencode durable inbox（多一层存储与提升
语义，延迟高于纯内存队列，turn 排队不需要回放）。
落到实现：`AgentHandlerDaemon` turn 分支 `TryEnter` 命中即交；`sdQueue` 则
进 daemon 侧有界等位队列（不占任何 worker，超限/超时具名 `-32002` shed）；
`DaemonTurnDone` 的 `Leave` 后顺手重试等位（完成事件驱动，无轮询线程）。

### 3.19 单 reactor 拆分门限：先量后拆（2026-09-28，F2 冻结轮）

问题：单 reactor 线程身兼读帧、分发、出站泵三职，拿什么数字决定拆不拆。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 量什么 | 通道满（128/256/1024/1600）+ 字节预算（16MiB）；满即 shed/截断关流 | 每订阅者有界容量 + `SubscriberOverflowError` 实例；慢端自爆 | 三层在途（16/256/1024）+ 3s deadline + `inflight{scope}` gauge / `admission_wait_seconds` 直方图 / `queued_ms+queue_depth` |
| 满了怎么办 | 数一到就拆动作（等 vs 拒 vs 关），不拆 loop | 数一到就切慢端，不拆泵 | 数不到线不拆执行形态，只调参；sweep 只扫墓，容量由完成事件驱动 |

**code888 选择（F2）**：取 grok 形——日常只看仪表调参，数不到线不动执行
形态。量纲 5 个：`sweep 次数/均摊连接数`（拆分总开关，最优先）、读侧
`B/s + 每唤醒摊帧数`、分发 `drain 提交数 + 在飞峰值 + Inbox 深度聚合`、
泵 `进入次数 + partial 数 + 挂可写峰值`、端到端 `dispatch_to_first_flush_ms`。
**拒** codex 式“数一到就拆动作”（F2 是测量刀，不做动作）、**拒** opencode
durable 回放（turn 排队不需要回放语义）。
落到实现：`ReactorSweepAll` 加 `GSweepCount/GSweepConnTotal`；
`ReactorOnReadable` 加读字节与唤醒数；提交点加 drain 提交与在飞峰值；
`ReactorPumpConn` 加进入数、partial 数、挂可写峰值采样；
`benchmarks/reactor/bench_reactor.lpr` 输出这组数，5 轮采样落盘再决策。

### 3.20 摘除与未分发帧：先跑完再收工（2026-09-28，F4 冻结轮）

问题：连接摘除时，已入队尚未分发的帧如何处理；关停帧可否随摘除丢弃。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 摘除与未处理工作 | 过载 warn 后丢弃且无计数（§3.17 已拒：丢帧路径必须各有计数器） | Effect 链式 successor，drain 完成才起后继（§3.18） | 终态帧不可跳过，必须进 completions/fallbacks 记账（§3.17） |

**code888 选择（F4）**：摘除只关连接面（poller_remove + 出站关 + 连接关闭），已入队帧仍由在飞 drain 跑完再收工。`Server` 由提交时 `RetainInFlight` 保活，响应写已关出站记 `DropClosed`，handler 副作用（`control/shutdown` 置 `StopEvent`）照常生效。
**拒** 见 Detached 即停（关停帧随摘除丢失，accept 循环永不收束，bench 256 实测挂死）；**拒** 按帧类型特判（摘除后只跑关停帧——分发层不解释业务语义，Inbox 有界 64，浪费可忽略）。
落到实现：`ReactorDrainProc` 收工判据只看 Inbox 空否，不再看 `Detached`。


### 3.24 执行期异常与准入拒绝分家计数（2026-09-28，F8 冻结轮）

问题：-32603 执行期异常兜底与 -32002 准入 shed 是否共用一个计数。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 异常与过载计数 | 过载回错（`-32001 overloaded`）与执行失败分属不同错误码路径；`Lagged` 只标记传输健康 | 类型化拒绝（`Busy`/`SubscriberOverflowError`）与执行中断（`Cancelled`/`interrupted:true` 落盘）分开记录 | `tool_busy` 拒绝计数与执行失败计数分离（`tool_call_rejected_overloaded` 独立于执行错），残余损失另立计数器 |

**code888 选择（F8）**：`InternalErrorTurn` 独立于 `ShedTurn`——shed 是准入拒绝（预期内、可重试），-32603 是执行期异常（非预期、需清零）。门测等式不再需要 AvN 特判。
落到实现：agent 三处兜底记数，daemon 快照读；F6/F7 门测后续可直连本项断言。


### 3.25 泵丢帧有数可查（2026-09-28，F9 冻结轮）

问题：泵已出队但写不出去的帧，以及 shed 路在全局锁内调阻塞入队的风险。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 泵丢帧计数 | 过载回错与 `Lagged{skipped}` 健康标记分开；连过载回复都 `try_send`，写满 `warn!` 丢弃 | 类型化溢出错误（`SubscriberOverflowError{capacity}`），其余订阅者照常 | `notification_dropped_total` / 拒绝计数 / 残余损失计数器三层，`demux_inbox_depth`  gauge 可视 |
| 锁内阻塞 | 读循环永不 await 队列（100ms 不阻塞测试锁定）；in-process 一律 `try_send` | 发布者永不等待（`offer`/`dropping`），慢订阅者隔离失败 | 复用型读线程一律 `try_send`；执行侧 admission 才做有界等待 |

**code888 选择（F9）**：泵出队后写失败（对端已走/异常）按未写字节记 `PumpLostBytes`；等位 shed 改 `TryEnqueue`，满而丢的 shed 帧同口径记入——调用方正持 `TurnWaitMu` 全局锁，一个慢连接不再拖住全部准入。
落到实现：`OutStatPumpLost` + 泵两处写失败点 + `TurnWaitShedLocked` 非阻塞化。


### 3.26 慢连接出站断开不断生产者（2026-09-28，F10 冻结轮）

问题：出站 Sink 满时阻塞生产者 worker，8 个慢连接占满 turn 池致吞吐归零。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 生产者侧 | 可断开连接 `try_send` 永不阻塞（`transport.rs:137-175`）；不可断开（stdio）才等待；Request 满快速失败 `-32001` | 全链路非阻塞 offer；`allBounded` 每订阅者 dropping 队列，溢出只 fail 肇事者（`event.ts:110-164`，测试锁定不影响快流） | 全路径 `try_send`，满返 `BackpressureError`（正常 250ms 有界等，析构零等待；`connection.rs:1090-1118`）；慢端不断开，靠 priority 心跳旁路 + 丢帧计数 |
| 慢端处置 | 广播踢慢连接（`broadcast_does_not_block_on_slow_connection`）；定向等；control 独立通道 | 慢流以 `SubscriberOverflowError` 结束（连接终止），快流无感 | 不踢慢 TCP（Pause/Resume 重放），local IPC 满 warn 丢；服务端 fan-out 满推 `Evicted` 帧 |
| 计数 | 仅 warn 日志，无数字计数器（拒） | 类型化错误无计数（半拒：类型化借鉴，计数补上） | 拒绝/丢弃/残余损失三层计数（借鉴） |

**code888 选择（F10）**：出站生产者一律 `TryEnqueue`，满则记 `SlowDropBytes` 即返；泵当次零送达且 Sink 仍满则断开慢连接（sweep 内、有 detach 权；先泵后判，瞬时堆积不误伤）。不断开不断重试的定向等待在这里不适用——daemon 路没有不可断开的本地消费者（测试直连走旧阻塞路）。
**拒** 静默丢 turn 响应（不断不断、只计数——客户端会永远等；断开给 EOF，session 落盘可重连续跑）；**拒** 无计数 warn 了事（codex 式；SLO 无从定界）。
落到实现：`TConnSink.IsFull` + `SetConnMaxOutCap` 注入 + 生产者 5 处非阻塞化 + 泵零进展满则断。

### 3.27 关停收尾阶段机（2026-09-28，冻结轮）

问题：收尾顺序只活在 `ServeAcceptLoop` finally 注释里（等位排空→dispatch 池→turn 池→摘除→续跑池→门表），F6/F7/K74 各修过一次顺序回归。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 阶段形态 | 无阶段枚举，三层嵌套 inline 顺序（daemon pid 后端 + app-server 主循环 + 单会话 teardown）；关停状态仅两布尔（已请求/已强制） | 无阶段机，顺序隐含在 Effect Scope 嵌套与 finalizer 注册顺序里；`stop(close?)` 两档 + cached 单飞 | 无阶段枚举，两条触发路径收敛到 `two_phase_drain`（工具静默→producers→queue）；单调 `AtomicU8` 生命周期（None/Draining/ShuttingDown）只进不退 |
| 幂等 | daemon `stop` 对缺失 pidfile 直接成功；信号二次仅升级强制；`ShutdownComplete` 多 waiter 安全 | `process.once` + `cached` 单飞；身份双检（entry 指针前后比对） | `compare_exchange(0→now)` first-wins 戳；终态不可降级（回归测试锁定）；`take` 语义二次即 no-op |
| 排空/丢弃 | 优雅等运行中 turn 归零（唯一放行条件），各段 5s/10s/30s 有界；强制只 abort 跳过全部排空；三分报告（完成/提交失败/超时），仅移除完成项 | 1s graceful 超时后丢弃；WS 逐路 1s 超时吞错；中断丢已合并 follow-up；逐项 5s 预算出错继续 | 预算按比例切（grace/3，剩余/2，余下全给 flush）；outcome 按最早爆掉的阶段单分类 + `lost_items` 计数；阶段边界重写 marker |
| 可观测 | drain 三数日志 + 结构化退出事件（原因/残留数/是否强制）+ `ShutdownComplete` 水位线 | 每阶段结构化日志 + SSE `disposed` 事件 + health/ready 分离 | Prometheus 五指标 + preStop marker 每阶段重写 + 状态 payload |

**code888 选择**：daemon 显式阶段枚举 + 单一推进函数（`Running→Draining→DispatchDone→TurnDone→Detached→AsyncDone→GatesFreed→Done`，单调只进，重复调用返回终态），现有 6 步语义与等待原样搬运（本刀不动预算）；只读快照供 diag/门测。
**借** grok 单调终态不可降级 + first-wins 语义；codex 运行中 turn 归零放行 + 三分报告 + `ShutdownComplete` 水位线思想；opencode 两档 stop + cached 单飞 + 逆序逐项预算（预算本刀只冻结、另刀落地）。
**拒** 三家的“顺序即代码”（codex 三处分叉、opencode Scope 隐序、grok 函数调用序）——这正是 F6/F7/K74 的 bug 类；**拒** opencode 无序 `allSettled` 照抄（本机 6 步有严格偏序）；**拒** 45s/60s/70s 量级直接套用（跨进程 pidfile 场景，本机池收尾秒级有界另行定）。
落到实现：`TDaemonShutdownPhase` + `AdvanceShutdown` + `DaemonShutdownPhase` 快照（server 单模块，不碰 core）。

### 3.28 读缓冲压实 + 可写兴趣摘除（2026-09-28，冻结轮）

问题：reactor 每连接读缓冲 `Buf` 只追加不压实（`Pos` 前进，已消费前缀永不释放，长连接内存无界涨）；出站泵只挂可写兴趣从不摘（`ArmWritable(False)` 零调用，注释写“刷空即撤”但落空路径没有）——core poller 在 Linux 是水平触发，无兴趣即忙醒，曾经 partial 过的长连接让 `poller_wait(-1)` 永不阻塞。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 兴趣管理 | app 层无手写 interest（`app-server/Cargo.toml` 走 tokio；读写就绪由 tokio/mio 代管） | node:http server，interest 由 libuv 代管；只做 force/graceful 两档关 | 无手写 interest；drain 状态机只管工作量，不管 fd 兴趣 |

**code888 选择**：自卷 reactor 必须自己实现水平触发纪律——有积压才挂可写（partial 即挂，保持），刷空（余量空 + 出站空）即摘；读侧消费前缀超 4KB 即压实（`Copy` 余量 + `Pos:=1`，均摊 O(1)）。三家无业务语义可借（运行时包办），只借纪律本身；**拒** 照抄 tokio/mio 的边沿触发假设（core Linux 分支无 `EPOLLET`，按水平触发写）。
落到实现：`ReactorPumpConn` 落空路径 `ArmWritable(False)` + `ReactorOnReadable` 帧循环后压实 + `ReactorBenchStats.BufCompacted/WatchDisarmed` 双计数（server 单模块，不碰 core）。

### 3.29 解码失败帧有数可查（2026-09-28，F11 冻结轮）

问题：`ReactorRunFrame` 见 `DecodeJsonRpcMessage` 不通过即 `Exit`，无计数——成帧正确但 JSON-RPC 非法的垃圾可无限灌入，只烧 reactor CPU，无任何可观测与背压口径。F8/F9/F10/C11 把“每种丢弃都有计数”补齐之后，这是入站侧最后一个无名黑洞。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 解码失败归宿 | transport `forward_incoming_message`（`transport/mod.rs:202-217`）：`from_str` 失败只 `error!` 打一行日志，连接不断、**无计数器**；`-32600` 只用于请求形状错（`error_code.rs:3` + `bespoke_event_handling/command_exec` 各 `invalid_request`），传输解码层本身不计数 | HTTP API 边界 `schema-error` 中间件回类型化 `InvalidRequestError`（`errors.ts:3-4`）；WS `closeAll discard:true`，关闭路径无计数 | `ClientError::ProtocolError`（`error.rs:92`：malformed JSON 即协议错）；`reject_inbox_full`（`demux.rs:448-478`）三计数（`inbox_full_notification_dropped/request_rejected/reject_send_failed`）+ 畸形 id 仍尽力回 `overloaded_response`，请求永不静默丢 |

**code888 选择（F11）**：解码失败按帧记 `DecodeFail`（`TReactorBench` 快照口径，与 F2/BUF 同源），连接不断——借 codex“不断连接”的形状（垃圾断连接等于给任何客户端一把杀会话的刀，且单帧解码成本低）；**拒** codex 日志了事无计数（SLO 无从定界，本系列一直在补的正是这个）；**拒** opencode 逐坏帧回类型化错误（解码失败时无可用 id，响应无处可路由，回垃圾等于放大垃圾）；借 grok“每种丢弃都有计量、请求永不静默丢”的纪律（计量借，demux 机器不搬）。
本刀只做计数与单调上报（`ReactorBenchStats.DecodeFail` 差值口径：`>= BAD_N` 且 `<= Frames` 差值，不改变摘除时机关停语义。
落到实现：`ReactorRunFrame` 解码失败分支 `Inc(GF2DecodeFail)` + 快照字段（server 单模块，不碰 core）。

### 3.30 等位 shed 满丢归生产者桶（2026-09-28，F12 冻结轮）

问题：`TurnWaitShedLocked` 把 shed 错帧往连接 Sink 做 `TryEnqueue`，满而丢时按字节记了 `PumpLost`——桶错了。`PumpLost` 是泵已出队但写失败（对端已走），`SlowDrop` 才是生产者遇满丢弃；shed 错帧的生产者就是等位排空自己（持 `TurnWaitMu` 全局锁的调用方），与 `ConnWrite`、agent turn 响应 3 处、事件 1 处同属生产者侧。错桶让慢端诊断失真：泵 healthy、生产者却在丢。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 满丢归桶 | Request 满 `try_send` 回 `-32001 overloaded`，连过载回复满都只 `warn` 丢弃**无计数**；非 Request 满转阻塞 `send`（`transport/mod.rs:229-256`） | `dropping` + `offer` 失败即 `SubscriberOverflowError{capacity}`，慢者自爆、快者无感（`event.ts:152-164`）；实例 SSE 路 `unbounded+offerUnsafe` 永不丢是反例 | 全路径 `try_send` 满返 `BackpressureError` + `inbox_full_request_rejected / reject_send_failed / notification_dropped` 三计数 + `demux_inbox_depth` gauge（`demux.rs:448-478`；`metrics.rs:251-277`）；`reject_inbox_full` 里请求与通知分桶，畸形 id 仍尽力回 `overloaded_response` |

**code888 选择（F12）**：等位 shed 满丢改记 `SlowDropBytes`，`PumpLost` 保持只数泵出队后写失败。借 grok“请求与通知分桶、每种丢弃各有计数器”的纪律（桶借，demux 机器不搬）；借 opencode“慢者自爆、快者无感”的 fail-fast 形状（F10 已落：生产者 `TryEnqueue` 即返，泵零进展满则断慢端）；**拒** codex 过载回复满 `warn` 了事无计数（SLO 无从定界，本系列一直在补的正是这个）；**拒** 把 shed 满丢记入 `PumpLost`（泵本轮根本没碰这帧，记进去等于把生产者背压伪装成泵故障）。
本刀只换计数桶，不碰摘除判决与排空顺序，不改关停语义。
落到实现：`TurnWaitShedLocked` 满丢分支 `OutStatPumpLost` 改 `OutStatSlowDrop`（server 单模块，不碰 core）。

### 3.31 注入 root 前缀加分隔符边界（2026-09-28，H1 冻结轮）

问题：`BuildInjectedText` 磁盘回退的 root 归属判定用纯字符串前缀比对——`Root=/tmp/root` 时 `/tmp/root-evil/pwn.txt` 同样通过，`FileExists` 一过即拼入 prompt。同胞目录越界是确定的注入面，不是概率竞态。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 边界判定 | `apply_patch` 越界写直接拒收（`patch rejected: writing outside of the project`）+ 落地断言文件未动（`apply_patch_cli.rs:842,860,870-878`）；补丁引擎另有 `follow_symlinks` 开关，默认跟随、调用方可关（`apply-patch/src/lib.rs:72-84,480`；`no_follow.rs:13-56`） | `contains(parent, child)` 用 `relative()` 判定（空串或非 `..` 开头即命中），项目边界取 `directory` 或 `worktree` 双 root，`worktree === "/"` 时跳过后者防全盘误命中（`fs-util.ts:270-272`；`instance-context.ts:18-23`） | 同一语义做双层 API：宽松版越界原样返回，严格版越界返 `NotRelative` 错误（`xai-grok-paths/src/lib.rs:35-43,229-238`） |

**code888 选择（H1）**：前缀命中后追加分隔符边界——剩余首字节须为 `/`（Root 自身相等即文件本身亦可）；**拒** opencode 裸 `relative` 判定（判定前必须先 `resolve`/`realpath`，该文件 `:246-253` 才做，裸判可被 `..` 绕过——本刀先收分隔符边界，`..`/symlink 归一另刀）；借 codex“拒收 + 落地断言”形状（门测断言越界文件零注入 + 合法文件正常注入）；借 opencode 双 root 思想但本刀不动（会话单 root 已够用）；**拒** grok 宽松版落执行层（本函数即执行层，只留严格版）。
本刀只收紧判定分支，不改注入拼装、预算、截断，不改关停语义。
落到实现：`BuildInjectedText` 前缀分支加 `Rest 首字节 = PathDelim` 条件（server 单模块，不碰 core）。

### 3.32 出站 Sink 默认容量单源（2026-09-28，H2 冻结轮）

问题：出站 Sink 默认容量 256 以字面量散在两处装配点——直连路 `ServeAgentConnection` 直写 `TConnSink.Create(256)`，reactor 路 `ReactorAttachConn` 另写一遍 `if GConnMaxOutCap > 0 ... else 256`。改默认要改两处，漏一处即两条路行为分叉；门测默认分支必须建真连接，绕不开 socket。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 容量单源 | 通道分层设 cap：内部通道 128，WebSocket 出站 32K（附编译期断言大于内部值），服务端 RPC 并发 256 信号量（`transport/mod.rs:25`；`websocket.rs:48`；`rpc_server_requests.rs:22,60`） | SSE 客户端缓冲超 1MiB 即报 `MalformedResponse` 熔断，无全局并发上限（仅做服务端限流头透传） | 三级准入（全局 1024 / 会话 16 / 连接 256）+ 会话收件箱 64 + 整帧 16MiB 上限 + 增量 16KiB 默认（`admission.rs:32-36`；`server.rs:102-107`） |

**code888 选择（H2）**：`kDefaultOutCap = 256` 具名常量 + `NewOutSinkCap` 纯函数（`GConnMaxOutCap > 0` 即注入值，否则默认），两条装配路同调一源。借 codex“分层 cap + 编译期不变式”的骨架思想（单源即不变式，不搬断言机器）；借 grok 三级准入数字的收敛方向（连接级 256 即本常量值，不另取）；**拒** opencode 无全局并发上限（直连路必须有界，F10 慢端门测即证）。
本刀只收敛字面量，默认行为零变化，不改关停语义。
落到实现：daemon 段加常量 + 纯函数，两装配点改调（server 单模块，不碰 core）。

### 3.33 帧分隔符只认 CRLF（2026-09-28，H5 冻结轮）

问题：`TryReadFrame` 注释写头结束接受 `"\r\n\r\n"（或 "\n\n"）`，实现只扫 `#13#10#13#10`——纯 LF 帧既不成功也不致命，表现为永久等更多数据。名实不符，且零门测覆盖。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 分隔符容忍 | stdio NDJSON 行帧按行切分天然容忍 `\n`/`\r\n`，写恒 `\n`；超 8MB 直接关传输（`stdio.rs:46-50`；`rmcp-client/local_stdio_transport.rs:27,93-101,118`） | 生产分帧委托 `vscode-jsonrpc`，测试桩编码恒 `\r\n\r\n`、解码只找 `\r\n\r\n`、缺头默认长度 0（`fake-lsp-server.js:22-39`） | MCP 行帧按 `\n` 切分剥 `\r`、坏行记事件后继续；LSP 客户端委托 `async_lsp`，编码恒 `\r\n\r\n`（`servers.rs:2502-2543`；`lsp/tests/mock_servers.rs:15-36`） |

**code888 选择（H5）**：LSP 路只认 `\r\n\r\n`，不认 `\n\n`——改注释钉住现状，不补实现。借 codex 8MB 硬边界思想（已有 `RPC_MAX_FRAME_HEADER` 防御性致命，不另取）；借 grok 坏行有数可查的纪律（F11 `DecodeFail` 同源）；**拒** opencode 测试桩缺头默认长度 0（静默吞帧；本路缺/非法/超长一律致命）；**拒** 补 `\n\n` 实现（写端 `FramePayload`、读端扫描、`+4` 步长三处一致锁定 CRLF，新增容忍等于扩大走私面：`\n\n`/`\r\n\n`/`\n\r\n` 混合判定与双步长，零调用方需要）。
本刀只改注释一句 + 钉住现状的门测，不改线缆行为，不改关停语义。
落到实现：注释删“或 `\n\n`”并明示纯 LF 按等待、`EOF` 丢弃 + `TestFrameCrlfOnlyPinned`（函数级）+ `TestLfFrameEofNoResponse`（循环级，内存 IO）（server 单模块，不碰 core）。

### 3.34 连接余量字节记账归连接自有锁（2026-09-28，H-A 冻结轮）

问题：`TConnSink.FPendingBytes` 在生产者线程 `Inc`（`TryEnqueue`/`Enqueue`），writer/pump 线程 `Dec`（`RecvFrame`/`RecvFrameTimeout`），读（`PendingBytes`）裸读 + 负值钳零。C11 注释称“锁由通道内部保证”，但通道锁不覆盖该字段——多核 read-modify-write 丢更新，钳零把下溢藏成 0，摘除孤儿记账（`DetachLostBytes`）随负载漂。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 记账锁归属 | 记账无中央锁，连接态用 `tokio::sync::Mutex` 持有，关停水位用 `watch` 发布 `running_turn_count`（`app-server/src/lib.rs:236-283`；`connection_rpc_gate.rs:27-50`） | 记账无显式锁，状态收敛进 `Effect Scope`，发布用无界 `PubSub`，慢端用有界 `dropping` 隔离（`event.ts:110-114,152-164,175-201`） | 记账无中央互斥，计数是 `LazyLock` 注册的 `Prometheus` 原子增减，准入持有 `OwnedSemaphorePermit` 即记账（`metrics.rs:457-466,481-486`；`admission.rs:32-61`） |

**code888 选择（H-A）**：`TConnSink` 自有 `INativeMutex`（`nextpas.core.sync`，构造期建），两 `Inc`、两 `Dec`、读同锁；全局七桶仍归 `GDelivMu`（连接余量是连接态，不进全局桶；泵热路径不与出站记账同锁，锁粒度不倒退）。借 codex“连接态自持锁”形状；借 grok“记账原子化”方向（Pascal 侧用 mutex 达到同等互斥，不搬 Prometheus）；**拒** opencode 无界 `PubSub`（余量是精确记账不是事件流，丢不得）；**拒** 合为一把全局大锁（与 §3.17 分桶纪律冲突）。
本刀纯加固：默认行为零变化，不改关停语义，不改线缆行为。
落到实现：conn 段加 `FMu` + 四处记账与读同锁 + 并发守恒门测（server 单模块，不碰 core）。
排队：H-B（core `SubmitDirect` 关后静默丢弃——`TThreadPool.SubmitDirect` 关后直接 `Exit`，无抛错无回值：调用方堆 `Args` 泄漏 + `RetainInFlight`/门席位/`D^.Active` 泄漏；借 codex 关后提交直接丢弃 + grok 请求永不静默丢：按关停阶段机走 shed 有数，不碰 core）与 H-C（池 `Shutdown` 只 `FreeNode` 不执行排队任务：等位排空先于池关、turn 池先于摘除、续跑池最后——三家一致“共享表活到在飞归零之后”）同表证据已齐，按 H-A → H-B → H-C 出刀。

### 3.35 关停排队有界排空 + 丢弃有数（2026-09-28，H-C 冻结轮）

问题：core `TThreadPool.Shutdown` 先 join 已启动 worker（执行中跑完），再把队列里未派发的任务逐个 `FreeNode` 丢弃、不执行（`core/src/nextpas.core.thread.pool.pas:365-405` 实证）。server 三个池（dispatch 连接帧 / turn / 续跑 async）在关停时刻队列里可能残留任务：drain 帧永不到 handler（`turn/run、cancel、control/shutdown` 无响应，`DrainSubmitted` 对不上 `DrainDone`）、turn 意图消失（`Submitted-Completed` 虚高、门席位与在飞泄漏）、续跑泵任务丢失（挂流 turn 永不收尾）。H-B 只挡住了“关后新提交”，关停时刻“已在队列里”的任务仍静默消失。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 排队任务去向 | 静默丢弃：关门后排队 future 永不被 poll（`connection_rpc_gate.rs:29-37`），测试实证“等运行中、跳过已排队”；只有 `queued` Gauge，无 shed 计数（`request_serialization.rs:22`） | 中断落库为可见错误：`Effect.onInterrupt` 置工具 part `error:"Cancelled"`（`session/prompt.ts:360-377`）、pending question 全 fail（`question/index.ts:73-80`） | 有界排空 + shed 有数：上传队列 `drain(deadline)` 取走 drain_state、timeout 等 worker，返 `pending` 计数并 abort（`queue.rs:1240-1285`）；过载一律 `-32016 tool_busy{retryable:true}` + `Timeout/Shutdown` 分流计数（`admission.rs:51-61,95-203`）；worker 收 shutdown 后 `rx.close` 并把剩余 item 全部 dispatch 再 join（`queue.rs:1640-1691`） |

**code888 选择（H-C）**：grok 形“有界等 + 丢弃计数”，落在 server 侧、不碰 core——每个池 `Shutdown` 之前先 `WaitAllTimeout` 有界排空（总 deadline 循环，补偿 core 单次等待超时语义），超时剩余走 `Shutdown` 丢弃，丢弃数 = 关停后 `Submitted-Completed` 差值（dispatch 域补 `DrainDone` 计数器，turn 域复用既有 `Submitted/Completed`）。借 grok `drain(deadline)` 返 pending 形状与 `-32016` 分流思想（本路丢弃进独立桶，不混进 `ShedTurn`——那是准入拒绝口径）；借 codex“等运行中”（`Shutdown` 的 join 本就等执行中）；**拒** codex 静默丢弃（正是本刀要消灭的语义）；**拒** opencode 中断落库（turn 结果落库是 session 层语义，server 关停路只计数不写库）；**拒** 逐任务 shed 响应（core 无排队枚举 API——`IThreadPool` 只暴露提交/等待/计数，`FQueue` 私有，`SubmitBatch` 中途截断且不可观测；见 core 勘探。配 shed 响应等于在 server 侧重建一套任务注册表，锁与生命周期双风险，不值）。
core 反哺候选（本刀不动）：`SubmitCounted: Boolean` 复用 `TryPublishNode` 返回值 + `Shutdown` 排空分支累加持锁 `FDropped` 供读取。
落到实现：`WaitPoolDrainBounded` helper + 三池 Shutdown 前各一段有界等 + `DrainDone`/`ShutdownDrop*` 计数（server 单模块，不碰 core）。

### 3.36 摘除孤儿余量全记（2026-09-28，H-D 冻结轮）

问题：摘除分支有在飞 turn 时只报读侧 `Pending` 字符串长度，漏掉出站 `Sink.PendingBytes`——有在飞恰是最常见的摘除形状（客户端在 turn 中掉线），余量字节系统性漏记，`Enqueued = Flushed + DropClosed + PumpLost + SlowDrop + DetachLost` 对不上（H-A 把余量读数做准了，本刀把上报做全）。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 连接生命周期记账 | 每个连接经原子计数分配 `ConnectionId` 并以 `ConnectionOpened`/`ConnectionClosed` 事件配对记账（`transport/mod.rs:172-199`） | SSE 订阅以 `connected` 开头、`ensuring(disconnected)` 收尾打点，无连接表（`handlers/event.ts:68-75`） | `session.bind` 即 `register_session_inbox` + `ensure_session` 建账，解绑即 `unregister` + `remove_session` 销账（`server.rs:1036-1040`） |
| 关停丢弃去向 | 限时 `drain` JoinSet，超时 `abort_all` 后再 `drain`（`remote_control/websocket.rs:880-900`） | `closeAll` 置 `closing`、清表后逐 socket 1s 超时强制关（`websocket-tracker.ts:31-43`） | `Timeout → -32016 tool_busy` 可重试，`Shutdown` 静默弃（`server.rs:2319-2327`，Timeout/Shutdown 分流） |

**code888 选择（H-D）**：有在飞分支同样上报 `Sink.PendingBytes`（两分支同一表达式：`Length(Pending) + Sink.PendingBytes`；`Sink` 非 nil 即读，H-A 锁内读线程安全）。借 codex Opened/Closed 配对思想（建账与销账同一口径，不分有无在飞）；借 grok Timeout/Shutdown 分流（本路只补计数，不改变摘除时序与帧去向）；**拒** opencode 无表打点（余量是精确字节账，事件打点对不上等式）；**拒** 顺手改摘除时序（泵刷→记账→关 Sink 顺序不动，只改上报表达式一行）。
本刀纯计数修正：不改关停语义，不改线缆行为，不改泵/摘除时序。
落到实现：摘除分支删 `InFlight>0` 特判，两分支同一上报表达式 + `TestDetachOrphanCountsSinkRemainder` 差值门测（server 单模块，不碰 core）。
排队：泵面关后提交门（`TPoolPump.Submit` 无 `TurnSubmitAllowed` 判定，`daemon.pas:309-314`；`runtime.turn.pas:1142-1145` 同形）与阻塞 `Enqueue` 架空有界排空（`conn.pas:233-259` 满阻塞 vs H-C 2s 预算）证据已齐，按 H-D → 泵面门 → 阻塞生产者出刀。

### 3.37 泵面关后提交门（2026-09-29，H-E 冻结轮）

问题：H-B 给三处同步提交点加了 `TurnSubmitAllowed` 门，但异步泵面无门——`TPoolPump.Submit` 直调 `FPool.SubmitDirect`（`daemon.pas:314-318`，`FPool = GAsyncPool`），`StartTurnMachine` 入口在 `RetainInFlight + New(Ctx)` 之前无许可判定（`agent.pas:2239-2246`）。关停期泵提交命中已 `Shutdown` 的池即静默丢弃：泵调用方票据（续跑票/`ArmResume`/owner 票/门席位/在飞/堆 `PTurnCtx`）永不归还，无计数无响应。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 关停期提交语义 | 关停窗口先查取消，拒收直接配对释放占位并返回、绝不派生（`handler.rs:431-434`）；线程关停 `submit_failed` 仅记 warn（`thread_processor.rs:1240-1250`） | 关停不是丢弃：`cancel` 对运行中中断并 `fail`，排队中一并 `fail`（`effect/runner.ts:171-200`）；实例析构全量取消（`run-state.ts:39-44`） | 准入 `Shutdown` 静默 return，`Timeout` 走 `-32016 tool_busy` 回包（`server.rs:2319-2326`）；teardown 窗口派发预取消而非丢弃，`cancel_all` 返回取消数（`cancel.rs:46-68,113-128`） |
| 计数配对归还 | turn 计数 RAII 配对：预留失败不占数，失败路径靠析构归还（`registry.rs:96-109,385-400`）；执行门同理（`execution.rs:23-28,84-88`） | 中断统一转 `Cancelled` 失败，计数只在回空闲时删除（`runner.ts:58-80`） | 许可凭 `AdmitGuard` 析构反序释放并递减在飞表（`admission.rs:106-120`）；关停期直接得 `Overloaded::Shutdown`，调用方拿不到 guard、无需归还（`server.rs:2319-2326`） |

**code888 选择（H-E）**：双守卫、同 H-B 形状——`StartTurnMachine` 入口 `TurnSubmitAllowed` 不过即 `Exit(False)`（落在 `Retain + New` 之前，`False` 走既有同步回落/错误分支，gate 由 `HandleTurnRun finally` 归还）；`TPoolPump.Submit` 内同门判定，不允许即记 `PumpRefused` 返（签名不动，泵调用方票据仍由其自有 `finally` 归还；丢弃有数即不再静默）。泵门阈值取 `phase < psAsyncDone`（续跑池最后才关，`DetachAll` 之前在飞 turn 仍需泵续跑；与 turn 门的 `psDispatchDone` 区分）。借 opencode/grok-build 显式失败语义（拒收可配对）；借 codex/grok-build 拒收不占数（门不过即不持有任何票据）；**拒** codex `submit_failed` 仅 warn（正是本刀要消灭的语义）；**拒** 改 `ILLMPumpSubmit.Submit` 签名为布尔（涟漪进 provider/request/runtime 三单元，破单模块；调用方配对走既有 `finally` 足够）；**拒** 动 `runtime.turn.pas:1142-1145` 直调点（runtime 反向 `uses` server 倒置分层，列反哺候选：给 `TTurnMachine` 注入 `Allowed` 谓词）。
阻塞生产者方向证伪：现存阻塞 `Enqueue` 直接调用点为零（F9/F10/F12 已全转 `TryEnqueue + SlowDrop`，仅门测直驱保留），H-E 不选；死码退役（删 `Enqueue` + 同步三处陈旧注释）另立 `F13` 小项，零行为变化。
落到实现：`PumpSubmitAllowed` + `StartTurnMachine` 入口守卫 + `TPoolPump.Submit` 内守卫 + `PumpRefused` 计数（server 单模块，不碰 core/provider/runtime）。

### 3.38 阻塞 Enqueue 死码退役（2026-09-29，F13 冻结轮）

问题：`TConnSink.Enqueue`（`conn.pas:233`，core `IChannel.Send` 阻塞语义）产品调用点为零——F9/F10/F12 已全转 `TryEnqueue + SlowDrop`，仅 `tests/server/test_daemon.lpr:840` 门测直驱保留；三处注释仍称阻塞路保留（`conn.pas:35-37`“6 个调用点”、`conn.pas:56-58`“出站与旧直连路保留阻塞”、`daemon.pas:867-868`“Handle 同步响应走 FSink.Enqueue”），名实不符。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 热路径入队语义 | 后台任务 `try_send` 非阻塞（`tui/src/app/background_requests.rs`、`thread_routing.rs`），阻塞 `mpsc::channel` 只留测试/运行时装配 | runner 中断语义 `fail` 而非阻塞等待（`effect/runner.ts:171-200`，见 §3.37） | `try_send` 非阻塞投递（`xai-computer-hub-sdk/src/connection.rs`、`demux.rs` 等），满即返不钉线程 |

**code888 选择（F13）**：删 `IConnSink.Enqueue` + `TConnSink.Enqueue` 声明与实现，三处注释同步改 `TryEnqueue` 口径，门测直驱改 `TryEnqueue`（空槽下同成功，零行为变化）。本刀非关键设计——非阻塞语义已由 F5（§3.21）冻结，本节只冻结删除范围；**拒** 保留兼容别名（留着即有人调回来，阻塞互锁会复活）；**拒** 顺手改历史注释（F9/F10 行“旧 Enqueue 阻塞”是沿革如实记录，只改三处现在时断言）。
落到实现：`conn.pas` 接口/声明/实现三删 + 三处注释 + `test_daemon.lpr:840` 一改（server 单模块，不碰 core/provider/runtime/TUI）。

### 3.39 关停丢弃数落盘（2026-09-29，H-F 冻结轮）

问题：H-C 留了三个“只排空不计数”的尾巴——三处 `WaitPoolDrainBounded` 返回值直接丢弃（`daemon.pas:1908/1913/1929`），`ShutdownDropCount` 全仓零调用（只有声明 `:197` + 定义 `:720` + 注释 `:191`），注释写“丢弃数 = 差值，由调用方快照配对”但调用方从未配对。后果：关停期排队任务被 `Shutdown` 丢弃后，`TurnStats.QueueDepth`（`Submitted-Completed`）永久残留，多段 daemon 先后起停时旧差值污染新段；续跑池连可配对的计数器都没有（只有 `AsyncPending/Started` 瞬时值）。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 关停丢弃记账 | 关停报告逐线程枚举 `submit_failed`（`core/src/thread_manager.rs:206,1184`，`app-server/src/request_processors/thread_processor.rs:1245`），丢弃有名单不静默 | 排队中任务一并 `fail`（`effect/runner.ts`，见 §3.37），无声消失不存在 | 被取消的 turn 仍计数（`acp_session_impl/cancel.rs:126`“a cancelled turn still counts” + `report_cancelled_turn:179`） |

**code888 选择（H-F）**：三池丢弃各落一数——turn 池前后 `Submitted/Completed` 快照经既有 `ShutdownDropCount` 纯算记 `TurnDropped`，dispatch 池前后 `DrainSubmitted/DrainDone` 同形记 `DrainDropped`，续跑池无提交/完成计数故直接记 `Wait` 返回余量为 `AsyncDropped`（三者阈值同源：预算耗尽仍未排空即丢弃）。借 codex 逐项枚举（差值有归属不静默）；借 grok 被取消仍计数（丢弃是终态计数）；**拒** 逐任务 shed 响应（H-C 已拒：core 无排队枚举，理由沿用）；**拒** 续跑泵任务提交/完成全生命周期计数（完成点散在各续跑段，改动面进 runtime，本刀 server 单模块装不下；残留余量口径已够关停对账）。
落到实现：三计数 + 三快照字段 + 收尾三处接线 + 边缘门测 + 空载关停零丢弃断言（server 单模块，零行为变化，只加计数；不碰 core/provider/runtime/TUI）。

### 3.40 回退 writer 泵损落桶（2026-09-29，H-G 冻结轮）

问题：同一事件“已出队但对端已走”，reactor 泵按整帧记 `PumpLost`（`daemon.pas:2356/2363` 两分支），旧 `RunConnWriter`（`:1120-1141`，直连/回退路 `GConn.Write`）异常即 `Break` 不记。差额 `Enqueued-Flushed` 在回退路无桶可归，C11 送达闭环只覆盖健康 reactor 路。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 出站写失败归属 | 音频帧满/关走 `try_send` 分桶（`realtime_conversation.rs:746-754`：`Full` 记 warn 丢弃、`Closed` 回错），原因分桶不混 | 发布失败走 `Scope.close` 错误分支（`server.ts:128`），静默吞帧不存在 | `send` 失败 `expect` 即崩（`replay_events.rs:146`），无“写失败不记账”的中间态 |

**code888 选择（H-G）**：`RunConnWriter` 异常分支按整帧记 `PumpLost`（与 reactor 泵 `W 未定按整帧记` 同口径；成功分支 `Flushed` 已在 `:1130`）。借 codex 原因分桶（写失败有去处）；借 F9 口径（已出队未送达即泵损）；**拒** 区分异常种类（socket 死因在收尾中止/半开对端间无可操作差异，多一桶即多一处配对负担）；**拒** 顺手改 `CloseConnWriter` 时序（B11 有界收尾已绿，不动）。
落到实现：异常分支加一笔 `OutStatPumpLost` + 死连接直调门测（server 单模块，零行为变化，只补桶；不碰 core/provider/runtime/TUI）。

### 3.41 关后迟到入队分桶（2026-09-29，H-H 冻结轮）

问题：关后迟到入队被记两遍——`TConnSink.TryEnqueue` 内部 `csrClosed` 分支已记 `DropClosed`（`conn.pas:212-219`）并返 `False`，6 处出站调用方见 `False` 即记 `SlowDrop`（`daemon.pas:914-919/1000-1002`、`agent.pas:2222/2591/2609/2691`）。一帧同时进两个“从未入队”桶；摘除越频繁字节账越脏。`D^.Inbox` 系 core 直调，不在此列。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 关闭与满分桶 | `Full` 与 `Closed` 分两 `Err` 臂文案隔离（`code-mode-host/src/peer.rs:404-419`） | 无界队列以构造消灭满桶 + 关闭走类型化哨兵（`pty.ts:225-252`，有界前提不同不照搬） | `try_send` 三向匹配遥测分桶（`leader/server.rs:1976-2003`：满记 `channel_full`、关记 `channel_closed`） |

**code888 选择（H-H）**：调用点失败后查 `IsClosed` 再分桶（`conn.pas` 新增 `OutStatSlowDropUnlessClosed`：已关即跳过，`DropClosed` 已在内部记；未关才记 `SlowDrop`）。借三家关闭/满分桶；**拒** 三态返回值（动 `IConnSink` 签名 + 6 处 + 测试替身，为纯统计口径不值）；**拒** `DropClosed` 移出 `TryEnqueue`（推翻 F5/C11 单点计数，未来调用点漏记更隐蔽）。诚实边界：失败后查仍有 TOCTOU 窗口（满后恰好关即两边都不记），不变量从“恰记一次”退为“至多记一次”，只影响可观测计数。收尾钩子异常路径经行号实证无 `raise` 原文，本轮不出刀（备忘，不占编号）。
落到实现：一 helper + 6 处同形调用 + 开关双态门测（server 单模块，零行为变化，只正桶；不碰 core/provider/runtime/TUI）。

### 3.42 传输半包与坏帧头有数可查（2026-09-30，H-I 冻结轮）

问题：`TransportReadFrame`（`transport.pas:75-99`）两处静默——头到体半截逢 EOF 即 `AEOF` 返回、`Buffer` 残片丢弃，`RunJsonRpcLoop`（`:143-145`）一律 `Break` 无响应无计数，请求凭空消失；坏帧头（`AFatal`）掐断整条循环，已缓冲在它后面的合法帧一并作废（队头毒化，一个坏字节杀整条 pipeline）。另无读 deadline，大 `Content-Length` 慢滴可无限 park 读线程。既有 `TestBadFrameStops`/`TestLfFrameEofNoResponse` 把静默冻成预期行为。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 半截帧逢 EOF | 仅帧边界 EOF 算干净结束（`code-mode-protocol/src/host/codec.rs:106-115`，首字节 0 才 `Ok(None)`）；已入任一 header 字节后截断经 `read_exact` 冒泡 `UnexpectedEof`（`:114` 头、`:126-127` 体），测试 `codec_tests.rs:88-110` 钉 `truncated header` 为错；读错经 `?` 终止输入循环并有序关闭（`code-mode-host/src/lib.rs:192-213`，`236-241` 断开），错误向上传播（`:251`） | provider 流截断进公开错误通道（`packages/llm/src/route/transport/http.ts:130-148`，`ProviderShared.eventError "Failed to read … stream"`；`test/lib/http.ts:66-77` 中途 abort；`openai-chat.test.ts:628-635` 钉该文案）；Bedrock 二进制不完整帧留缓冲等更多、解码失败才报错（`protocols/bedrock-event-stream.ts:38-52`）；LSP 侧自研循环为零、委托 `vscode-jsonrpc`（`opencode/src/lsp/client.ts:131-135`），测试桩半包留 `rest` 永不投递（`test/fixture/lsp/fake-lsp-server.js:29-41`，替身行为非契约） | 头 `UnexpectedEof` 归一化 `ConnectionClosed`、体裸 `read_exact` 冒泡 `Io(UnexpectedEof)`（`leader/protocol.rs:21-41`）；读错分两路：`ConnectionClosed` 记 info、`Protocol error` 记 warn 后均 `Break` 拆链（`leader/server.rs:2513-2550`；客户端 `leader/client.rs:450-458` 同形）；干净 EOF 仅测零字节读（`protocol.rs:637-646`），半截无用例 |
| 坏帧头 | 长度缺失/超限/声明与实载不符三类全判 `InvalidData`（`codec.rs:52-90`），流式超限/非法 JSON 同判（`:117-123`，测试 `:112-135`）；无重同步——长度前缀错位后无可信边界，整连接失败而非逐帧跳过；行协议（`\n` 自同步）坏一行才可恢复继续（`app-server-transport/src/transport/mod.rs:202-217`，`error!` 后 `true` 继续） | per-stream 失败不拆整环：坏事件使该流以 `LLMError` 失败并带原帧（`route/client.ts:230-240,280-286`，`openai-chat.test.ts:620-625` 钉 `Invalid … stream event`）；WS 二进制/提前关 per-stream `invalidate`（`plugin/openai/ws.ts:182-194,220-239,274-279`）；HTTP 畸形按 `400` 具名返回（`middleware/schema-error.ts:16,37`）；LSP 测试桩坏头按长度 0 处理后 `JSON.parse` 丢弃（`fake-lsp-server.js:32-34`，替身行为非契约） | 稳态畸形全 fatal 拆链：`MessageTooLarge`（`protocol.rs:34-37`，64MiB，`uds_proxy.rs:269-281` 镜像）/`InvalidJson`（`:59-66`）进 `warn + Break`（`server.rs:2412-2422,2535-2550`；客户端 `:414-449` 对称，`Error{code,message}` 仅 warn 不拆链）；仅注册阶段有单消息回包（首包非 Register 错码 1、重复错码 2 并 `Continue`）；半截头靠外层注册超时胜出（`client.rs:581-608` 注 `must not hang forever`）；hub-sdk 多路复用才有单 session 满回 `-32016 tool_busy` 不拆链（`demux.rs:380-397,555-592`，读线程永不阻塞） |
| 读 deadline | 帧读本身无 deadline（`codec.rs:100-132` 裸 `read_exact`）；仅生命周期约束（`SHUTDOWN_TIMEOUT 5s`、`BULK_PAIRING_TIMEOUT 10s`，`lib.rs:61-63,129-137`）+ 尺寸上限（64MB，`:12`；WS `max_frame/message_size`，`transport.rs:305-342`）；慢滴灌防护在 HTTP 请求级 timeout（30s，`server_api.rs:220-244`，半包体按超时可重试）+ WS 心跳 pong deadline（60s，`remote_control/websocket.rs:75-78,1104-1114`）+ 空闲扫描（30s，`client_tracker.rs:28,1134-1149`） | LSP/Content-Length 无 per-byte deadline（`lsp/client.ts:16-18,211-254`，仅请求级 `INITIALIZE 45s`/`DIAGNOSTIC 3s/5s/10s`）；通用 `Promise.race` 请求级竞速（`util/timeout.ts:1-11`）；WS 有连接/空闲 deadline（`ws-pool.ts:28-29,33-38`，connect 15s、idle 5min、max age 55min；`ws.ts:92-99,174-179` connect 杀 + `resetIdleTimeout` 逐消息重装，测试钉 `idle timeout …` 文案） | Leader IPC 稳态无 per-read deadline（`REGISTRATION_TIMEOUT 30s` 仅包首包 `run_client_session:2367-2388`，超时回错码 3；`REGISTRATION_RESPONSE 10s` 仅客户端 `331-341`；稳态服务端 `2475-2488` 与客户端 `410-413` 裸 `read_message` 在 `select!` 里等）；fake `PartialFrame{bytes:2}` stall 靠注册超时胜出（`test_support.rs:40-57,125-140`）；hub-sdk 有 WS liveness deadline（默认 `min(4×ping,120s)`，`connection.rs:441-447,466-474`，仅 RTT 证明重装 `2238-2261`，到期记 `liveness_deadline_expired` 进重连 `2284-2290`），leader IPC 仅 `KEEPALIVE 30s` 发 Ping 无杀语义（`server.rs:24`） |
| 计数遥测 | code-mode 路零专用计数器（`InvalidData/UnexpectedEof` 仅 `warn!` + `anyhow context` 字符串，`lib.rs:199,207`）；app-server 路同为日志无指标（`mod.rs:214`、`websocket.rs:190,375`、`segment.rs:68-206` 各 `warn!/error!`）；otel 计数器仅业务级（`API_CALL/SSE_EVENT/WEBSOCKET_*`，`runtime_metrics.rs:1-18`）；接近计数的是有界驱逐而非指标（分片组装上限 128 + 按 `last_chunk_seen_at` 驱逐，`segment.rs:23,262-273`；在飞 256/活跃 128/出站 128 + `peer.rs:401-420` 满即断开） | `llm/src` 与 `lsp` 内 `Metric/Counter/Histogram` 零命中；协议未知事件仅 `logWarning`（`anthropic-messages.ts:535`、`bedrock-converse.ts:401`）；唯一失败计数是内存池 `streamFailures` 重试预算（`ws-pool.ts:22,113-119,162-168`，超限切 HTTP 回退），不导出遥测不分截断/畸形；错误靠 `LLMError{module,method,reason}` 类型上报（`shared.ts:90-100,256-262`） | 先前冻结 `server.rs:1976-2032` 三路遥测（`Ok(true)` trace、`channel_full` warn、`channel_closed` warn，均 `warn!/trace! + unified_log`，无 Prometheus 计数器，无 truncated/malformed 项）；hub-sdk 才有计数器（`metrics.rs:60-298` + `connection.rs:282-301`：`reconnects_by_cause`、`disconnect_detail_class{unexpected_eof/timeout…}` 六标签、`liveness_deadline_expired`、`inbox_full_request_rejected/notification_dropped/tool_call_rejected_overloaded(-32016)` 等），仍无 `truncated/malformed_frame` 项；超限直接拆链/拒收不计量（leader 64MiB、`capabilities.rs:37-44` 16MiB 硬顶、`error_wire.rs:48-50`） |

**code888 选择（H-I）**：本刀只补计数、语义钉住不动——`transport.pas` 新增 `TransportReadStats{TruncatedFrames, MalformedFrames}`（`Mutex` 守护快照，`ConnDeliveryStats` 同形）：EOF 时缓冲残留非空（头到体半截）记 `TruncatedFrames` +1，`TryReadFrame` 判 `AFatal` 记 `MalformedFrames` +1；`RunJsonRpcLoop` 的 `Break` 语义、坏帧丢弃后续缓冲行为、`TestBadFrameStops`/`TestLfFrameEofNoResponse` 断言一律不动。借 codex“仅帧边界 EOF 算干净、截断即具名错误”的划分（计数即具名，不再无声）；借 opencode 类型化流错误与 Bedrock“不完整留缓冲、完整才解”的游标纪律（本刀计数，已有留缓冲语义不动）；借 grok `channel_full/channel_closed` 分路遥测与 hub-sdk 单 session 满不拆链的思想（分桶不混，稳态不断链语义不动）。**拒** 跳过坏头继续解析后续缓冲帧（长度前缀无自同步边界，codex 二进制帧同理；行协议 `\n` 自同步才可恢复，`mod.rs:202-217` 不可移植）；**拒** 本刀加读 deadline（帧读计时需时钟注入 + 循环签名改动，另起一刀；三家稳态帧读同样无 per-read deadline，防护在请求级 timeout/心跳/空闲扫描，本刀不动）；**拒** opencode `Queue.unbounded + CloseEvent` 哨兵（有界 `IChannel` 前提不同，H-H 已拒，沿用）；**拒** 以“三家无计数器”为由不做计数（Pascal 服务端需可告警指标，这是三家的缺口而非优点）。
落到实现：transport 新增两计数 + 两 `OutStat` + 快照函数 + `test_transport` 2 门测（半包 EOF 与坏帧头各一，内存 IO 直驱、entry-relative 差值、单线程确定性；红态缺符号编译失败）；`TestBadFrameStops` 等既有语义断言逐字保留（server 单模块，零行为变化，只补桶；不碰 core/provider/runtime/TUI）。

### 3.43 传输读 deadline 防 slow-drip（2026-09-30，H-J 冻结轮）

问题：`TransportReadFrame` 循环无时间界——对端头到体半截后以 1 字节/分钟慢滴，`ReadFn` 恒有返回，`AEOF` 永不到，读线程被永久 park；`RunJsonRpcLoop` 的 stdio（`facade.pas:46` 阻塞 console 读）与 TCP（`daemon.pas:890` 阻塞 socket 读）两条产品路共用同一循环，一处 park 即占一条线程。H-I 只补了 EOF/坏头计数，慢滴无计数无超时。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 帧读 deadline | 帧读本身无 deadline（`code-mode-protocol/src/host/codec.rs:100-132` 裸 `read_exact`；host `transport.rs` 全文件 `timeout/deadline` 零命中；exec-server stdio `connection.rs:313-319` 裸 `read_line`、WS `501-540` 裸 `next()`）；超时只在请求/连接粒度（`server_api.rs:212-231` 30s 整请求 `.timeout()`；`route_aware_client_pool.rs:253-261,535-549,583-589` 整执行 `timeout_at` 转 `Timeout` 错） | LSP/Content-Length 无 per-byte deadline（`lsp/client.ts:13-18` 请求级 `INITIALIZE 45s`/`DIAGNOSTIC 3s/5s/10s`/`REQUEST 3s`；握手/诊断 `211-253/293-301/333-339/501-527` 全 `withTimeout(promise, ms)` 请求级竞速）；通用 helper 即 `Promise.race`（`util/timeout.ts:1-11`）；MCP `DEFAULT_TIMEOUT=30_000`（`mcp/index.ts:38`，`connectTimeout` 同值，`catalog.ts:53-67` 工具调用 `timeout + resetTimeoutOnProgress`） | Leader IPC 稳态无 per-read deadline（`leader/server.rs:2366-2388` 30s 只包首包注册读，稳态 `2460-2489` 裸 `read_message` 在 `select!` 里等；客户端 `331-341` 10s 只等 `Registered`、`375-400` 120s 只等 `LeaderReady`；`protocol.rs:21-41` 裸 `read_exact` 无内部超时，`client.rs:580-608` 注半截头“靠注册超时胜出”）；fake `PartialFrame{bytes:2}` stall 同样靠注册超时（`test_support.rs:40-57,125-140`） |
| slow-drip 防护 | 无最小字节率、无 progress 重置：WS `Text` 帧只反序列化（`websocket.rs:1157-1174`，失败 `warn + continue`）；仅 `Pong` 重设 `pong_deadline`（`1167-1172`），`Ping/Frame` 直接 `continue`（`1174`），慢 drip 分片/文本永不触发 pong 超时；分片重组只有尺寸界（`segment.rs:20-23` 150KB/100MB/1024片/128组装）无时间界，`last_chunk_seen_at` 只做 LRU 淘汰（`261-270`）不做 stale sweep；Noise 解码 `message_framing.rs:84-93` 先验长度 fail-fast 但声明合法后慢 drip 可无限等待 | 按 chunk/消息重 arm：SSE `wrapSSE`（`provider/provider.ts:37-70`）每 `pull` 建 timer、读到一 chunk 即 `clearTimeout`、下次 `pull` 重建；WS `resetIdleTimeout`（`ws.ts:174-179`）成功收发即 `clearTimeout + 重建`（重装点 `250-251/311-316`）；MCP SDK `resetTimeoutOnProgress:true`（`catalog.ts:60-64`，progress 到达重置计时）。无一例外都是“成功收到才重装”，空转不续命 | hub-sdk 有 RTT-only 重装（`connection.rs:2247-2261` 仅 `AppPong/Message::Pong` 调 `record_inbound + rearm_liveness`；`AppPing` 回 pong 但不重装、`Data` 单向不重装、`Message::Ping/Frame` 忽略；`203-209` 注 hub→client 方向调 `record_inbound` 会误清零检测量）；`rearm_liveness` 用 `checked_add` 饱和（`1441-1447`，溢出到 30 年）；leader 路径无等价物（`demux.rs` 全文 `timeout/deadline` 零命中，超时全在 `connection.rs` reader phase）；relay WS 反例为任意入站即重装（`relay.rs:493` 60s 读存活，弱于 hub-sdk） |
| 空闲/心跳 kill | 心跳 `PING 10s/PONG 60s`（`websocket.rs:75-86`，另 `CONNECT 30s/SHUTDOWN 5s`）；reader `select!` 中 `pong_deadline = sleep(60s)` 到期 `return Err(TimedOut)`（`1102-1115`），外层任一 worker 结束即 `cancel + join(5s)`、超时 `abort_all`（`858-897`）；空闲驱逐 `IDLE 10min/SWEEP 30s`（`client_tracker.rs:27-28`，判定 `436-438`，`close_expired_clients 292-308` 发 `ConnectionClosed`）；exec-server pong 看门狗同 60s（`websocket_pong_watchdog.rs:8-9`，`ping_sent` 设 deadline、`received_pong` 清零，过期耗尽 32 帧宽限即 `send_disconnected`，`harness.rs:67,301-327`） | WS 池 `CONNECT 15s/IDLE 5min/MAX-AGE 55min`（`ws-pool.ts:26-28`，`pruneTimer = min(idle,60s)`，`prune 170-178` 逐出闲置，`socket 226-240` 超龄重建）；连接超时 `terminate + reject("WebSocket connect timed out")`（`ws.ts:92-111`）；provider 流 `chunk/header/total` 三层（`provider.ts:1799-1816` 组装 `AbortSignal.any`，默认各 `300_000`，schema `core/.../provider.ts:101-124`，`false` 可禁）；SSE 服务端心跳 `: heartbeat`（`server/.../event.ts:37-39`）；客户端丢弃空/`[DONE]` 保活（`llm/.../shared.ts:234-248`，`framing.ts:10-13`） | hub-sdk WS 存活默认 `min(4×ping,120s)`（`connection.rs:441-447`，120s 上限“仍低于 hub ~150s 空闲”；`server.rs:315-322` 同值；`status_config.rs:13-17/232-234`）；到期记 `liveness_deadline_expired` 进重连（`2285-2290`，close reason `liveness_deadline`，`2069-2074` 发 `Close{1001}`）；测试钉一窗口后恰杀（`connection_tests.rs:3123-3148`）、pong 保活（`3151-3198`）、hub 单向 ping 到期仍杀（`3217-3285`）；leader 30s KEEPALIVE 只发 ping 无杀（`client.rs:469,485-490` 发、`409-460` 读侧 `Pong` 仅 trace；服务端 `2528-2529` 应答无计时，不可照搬）；MCP 轮询式 liveness（`liveness.rs:91-132`，状态轮询非同步帧读，不适用） |
| 计数遥测 | 帧级零专用计数器（`InvalidData/UnexpectedEof` 仅 `warn! + context`；otel 仅业务级 `API_CALL/SSE_EVENT/WEBSOCKET_*`；有界驱逐 `peer.rs:401-420` 满即断开）；超时常量 `SHUTDOWN 5s`（`lib.rs:61`）、`BULK_PAIRING 10s`（`:63`，注册 `129-138`）、`REMOTE_CONTROL_*_TIMEOUT 30s`（`enroll.rs:20`、`server_api.rs:24`、`clients.rs:25-26`）、64MB 同 ceiling 四处（`codec.rs:12`、`connection.rs:38`、`message_framing.rs:9`、gRPC 两处） | `llm/src`/`lsp` 内 `Metric/Counter/Histogram` 零命中；协议未知事件仅 `logWarning`；唯一失败计数是 WS 池 `streamFailures` 重试预算（`ws-pool.ts:22,113-119,162-168` 超限切 HTTP），错误靠 `LLMError{module,method,reason}` 类型上报；MCP 文档“默认 5000”与代码 `30_000` 现存漂移（`core/.../mcp.ts:20-22,56-58` vs `mcp/index.ts:38`，替身行为非契约） | 无 truncated/malformed 帧计数器（hub-sdk `metrics.rs:60-298` 有 `reconnects_by_cause`、`disconnect_detail_class` 六标签、`liveness_deadline_expired`、`inbox_full_request_rejected/notification_dropped/tool_call_rejected_overloaded`，仍无帧级两项；超限直接拆链不计量：leader 64MiB、service 16MiB 硬顶 `capabilities.rs:37-44`、`error_wire.rs:48-50`）；零值钳位回默认（`connection.rs:409-413,441-447`，测试 `3081-3120` 钉 `min(4×ping,120s)` 映射） |

**code888 选择（H-J）**：循环内双 deadline、无新线程无 timer——`transport.pas` 新增 `TTransportReadProgress{FrameBytes, LastByteAtMs}`（调用方持有随 `Buffer/FramePos` 原样回传）+ `kTransportFrameTimeoutMs/kTransportIdleTimeoutMs` 双具名常量（`GetTickCount64` ms 时钟，`nextpas.core.time` facade）：帧 deadline 从首字节到达起算、**仅完整帧到达才重装**（慢滴 1 字节/分钟永不到完整帧，必到期；对照 hub-sdk RTT-only 与 opencode 按 chunk 重 arm——此处“完整帧”即 progress 证据，空转/碎字节不续命）；idle deadline 从连接建立起算、**任何字节到达即重装**（空连接占线程亦到期；到期走 H-I 同路：记 `Truncated`（残留非空）不断链外行为——`RunJsonRpcLoop` 照常 `Break`，无响应，干净 EOF 仍静默不记）。借 codex pong-deadline 做 `select` 一臂 + 仅有效进展重装（`Instant` 换 ms 状态机塞进现有循环）；借 opencode 分层命名（connect/header/chunk/idle/max-age 分离：本刀只取 frame/idle 两层，connect 握手另刀）与“成功收到才重装”；借 grok `min(4×ping,120s)` 公式思想（双层取严：帧内慢滴走 frame 层，帧间空转走 idle 层）+ `checked_add` 饱和（`Deadline = min(Start+Timeout, High(Int64))` 防溢出）+ kill 走正常重连语义（本路即 `Break` 结束循环，调用方既有关停流程）。**拒** tokio `select!/sleep/prune-setInterval/Promise.race/AbortSignal` 整套（线程/timer 模型不可移植，H-J 用内联 ms 比较代替）；**拒** 任意字节重装 frame 层（grok relay 反例：1 字节/分钟可永久续命；codex `Ping/Frame => continue` 同理不续 pong）；**拒** 心跳保活帧（`: heartbeat`/WS Ping 会破坏 `Content-Length` 成帧，code888 不得发送；空 keep-alive 不得重装，对照 opencode 丢弃空/`[DONE]`）；**拒** 超时回 `-32700/-32603`（对端已半死，回包大概率写不出去；且 H-I 已钉无响应语义，改则推翻两处既有断言）；**拒** 本刀碰 connect/握手层（codex `CONNECT 30s`、grok 注册 30s/10s/120s 另刀；stdio 无握手，TCP 握手在 listener 侧）。
落到实现：transport 新增 progress 记录 + 双常量 + 两 `OutStat` 复用（到期记 `Truncated`，不新增桶）+ `TransportReadFrame` 循环内 ms 比较（`N>0` 刷新对应时钟，超时即 `AEOF=True` 退出，调用方 `Break` 语义不动）+ `test_transport` 2 门测（frame 层慢滴到期、idle 层空转到期；内存 IO 直驱 + 注入时钟/可控 `ReadFn` 滴灌、entry-relative 差值、单线程确定性；红态缺符号编译失败）；既有 11 个断言逐字保留（server 单模块，零行为变化除超时关环路——此前无限 park，现到期结束；不碰 core/provider/runtime/TUI）。


### 3.44 reactor 读侧首字节 deadline（2026-09-30，H-K 冻结轮）

问题：reactor 读路径（`ReactorOnReadable` → 非阻塞 `TryRead` 抽空 → `TryReadFrame` 循环成帧）只认“有字节”，不认“等了多久”——对端建连后一字节不发（或头到体半截后停发），连接永久在挂：`PumpIdle` 不置位（泵根本没跑）、`IsFull` 为假（Sink 空）、sweep 的 F10 复核双条件永不成立，慢滴读侧是 sweep 视野盲区。H-J 只守了阻塞循环（stdio/直连 TCP），reactor 非阻塞路无 deadline。`ReactorSweepAll` 由事件/唤醒驱动（`RunAcceptPollerLoop:1822-1825` 批后统一扫），静默连接无事件即无复核；`ACCEPT_WAIT_SLICE_MS=200ms` 只保关停活性，不保读侧进度。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 读侧无进展驱逐 | 空闲驱逐 `IDLE 10min/SWEEP 30s`（`client_tracker.rs:27-28`，判定 `436-438`，`close_expired_clients 292-308` 发 `ConnectionClosed`；reader 30s tick 驱动 `websocket.rs:1102-1103,1134-1149`）；`last_activity_at` 在 `ClientMessage`（`148,190`）与 `Ping`（`220-223`）刷新——**字节进展不刷新**，纯读侧慢滴同样漏网（对照 H-J 冻结：`Ping/Frame => continue 1174` 不续 pong） | WS 池 `prune` 逐出闲置（`ws-pool.ts:170-178`，`now-lastUsedAt<idleTimeout` 跳过；`lastUsedAt` 更新点 `72,83,107,115,123,146` 全是业务动作）；`socket 226-240` 超龄重建（`maxConnectionAge`）；`resetIdleTimeout` 按消息重装（`ws.ts:174-179,250-251,311-316`）——三者全是“业务/消息”时钟，无“首字节/帧进展”时钟 | `close_expired_clients` 只清 client（`segment.rs` 语义：分片 `last_chunk_seen_at` 只做 LRU 淘汰 `261-270`，不做 stale sweep；部分组装仅连接关闭时 `invalidate_stream`，`websocket.rs:1116-1132`）；hub-sdk `min(4×ping,120s)` 存活只认 RTT 证明（`connection.rs:2247-2261`），单向数据不重装——读侧静默连接靠对端 pong 证明，己方无字节时钟 |

**code888 选择（H-K）**：`TReactorConn` 加两时钟（`FirstByteAtMs/LastByteAtMs: QWord`，`GetTickCount64`，`nextpas.core.time` facade；`Attach` 置建立时刻，`OnReadable` 首字节/任一字节刷新——对照 H-J 同形、opencode 按消息重装）：sweep 加第三复核臂——`Now - FirstByte > kReactorFirstFrameTimeoutMs` 且**零完整帧产出**（`GReactorFrames` 无本连接贡献即 `Buf` 从未成帧；已成过帧的走正常路，不误伤长连接）即摘除（`ReactorDetachConn` 既有语义：刷出站 + 记账 + 关连接；干净摘除不算孤儿，走 H-D 同表达式）；帧内慢滴（有首字节、无完整帧、持续有碎字节）走 H-J 同口径：`Now - LastByte > frame 窗口` 即摘除（碎字节不续 frame 层，只续 idle 义——此处复用单窗口：`LastByte` 刷新但 `FirstByte` 不动，frame 窗口从首字节算，慢滴必到期）。借 codex 空闲驱逐 + 发 `ConnectionClosed`（此处即 `Detach` + 孤儿记账）；借 opencode `prune`/超龄重建（sweep 复核即 prune，无新 timer）；借 grok RTT-only（仅完整帧/字节进展重装对应层，空转不续命）。**拒** 新 timer/线程（sweep 即既有复核点，`SweepCount` 可观测何时复核过）；**拒** 字节率（bytes/sec 需除法与窗口平均，一刀只取“有无 + 超时”二值判定）；**拒** 首包注册超时另立名目（本路无注册语义，首帧即注册，同一窗口）；**拒** 摘除前回错（对端半死写不出去，H-J 同理已拒）。
落到实现：daemon `TReactorConn` 加两 `QWord` + attach/onreadable 两处刷新 + sweep 第三臂 + `kReactorFirstFrameTimeoutMs` 单具名常量（frame/idle 同窗，单位 ms）+ `test_daemon` 1 门测（reactor 首帧超时摘除：建连后只发半截头、推进 sweep、连接摘除 + 孤儿记账配对；entry-relative 差值；红态缺符号编译失败）；`SweepCount` 即复核可观测（sweep 未跑则不断言摘除——复核点本身可观测，门测只直调复核函数）。（server 单模块；不碰 core/provider/runtime/TUI）。

### 3.45 hub 中继 / 远端接入（M14 R3，2026-09-30，对照见 R3 spec）

R3 spec 已做三仓对照（借/拒结论见 `superpowers/specs/2026-09-30-r3-hub-relay-design.md` §2）：借 codex 出站隧道穿透（443 出站常驻，心跳退避；P0-2 起该形态转由 `codelink888` 持有，本仓 daemon 只接回环，见 `r3-hub-relay-plan.md` P0-2 节），借 opencode 分租户配额（容量 64 + refill 32/s），借 grok-build 单 dispatch 语义；拒厚 hub 存会话（hub 只做注册/票据/路由/限流/审计，不存第二真相源；P0-2 后 hub 定稿纯反代，出站归属采 opencode 无常驻拨号姿态，daemon 侧无拨号）。codeServer888 §8 三仓短表（codex 双进程 / opencode 同仓 server+cli / grok-build leader 独立进程，借布局不抄 API）与本节同源；hub 专项实证行本期不新增（L5 起点见 `.worktrees/unblock-outbound-wss:feat/outbound-wss-resident` 在册分支，动前先读；P0-2 后该分支为参照实现，不再作为 daemon 出站起点）。

### 3.46 L5 本地最佳形态对照附录（R-series，2026-10-04）

* 存活语义：grok `min(4×ping,120s)` + RTT-only 重装（`connection.rs:441-447,2247-2261`）为唯一完整形态，codex pong-deadline 杀链次之，opencode 心跳直接丢弃；code888 落 `RelayLivenessExpired` 纯函数（同公式，时钟回拨永假），杀链列后继。
* 退避合成：grok 退避表 + 全 jitter + flap 复位（`connection.rs:74-90,2553-2600`），codex 共享退避 + 30s cap（`backoff.rs:10-18`，`websocket.rs:1334-1342`），opencode Retry-After 优先（`retry.ts:46-78`）；code888 落 `RelayReconnectDelayMs`（backoff + 散射 + hint 取严 + 60s cap + 300s 钳制）。
* 过载 wire：grok `overloaded_response` 单源（`admission.rs:48-60`）；codex 两处手写（漂移反例）；code888 落 `RelayShedData` 单源。
* 续传游标：codex per-stream cursor + ack 修剪（`protocol.rs:116-143`）为后继方向；code888 现 `events.jsonl` 行位 + `isReplay` 去重保持，游标升级列后继。
* 本地闭环为 code888 独有：三家无租户/帧级可告警计数，code888 以 64 键表 + 256 环 + 送达快照行收敛。

---

## 4. 关键设计检查清单（提交/定型前）

改或新写关键主题的 CONTRACT / ARCH / Phase 计划时：

- [ ] 是否打开过 **codex** 对应区域？  
- [ ] 是否打开过 **opencode** 对应区域？  
- [ ] 是否打开过 **grok-build** 对应区域？  
- [ ] 是否有**短对照**（表或段落）说明三家差异与 code888 选择？  
- [ ] 是否写清**拒绝**项（避免暗中抄错）？  
- [ ] 是否避免异语言 API 泄漏进公开 CONTRACT？  
- [ ] 实现路径是否仍只经 **nextpas.core**？  
- [ ] 若改 Dn：是否同步 design-conventions §7 + ROADMAP（若影响排期）？  

---

## 5. 与其它权威的关系

| 文档 | 关系 |
|------|------|
| [design-conventions.md](./design-conventions.md) **§0** | 旗舰定位 + core 底座 + **本方法论** |
| [nextpas-core-bridge.md](./nextpas-core-bridge.md) | **唯一实现依赖** |
| [plans/ROADMAP.md](./plans/ROADMAP.md) | 实现排期 |
| [AGENTS.md](../AGENTS.md) | AI/人开工纪律 |
| 各 CONTRACT | 公开 API 只认 code888；对照结论可附 ARCH |

### 3.21 入站有界与读侧永不阻塞（2026-09-28，F5 冻结轮）

问题：单 reactor 读帧入每连接有界 Inbox 时，满了阻塞调用方还是返回失败；读侧永不阻塞如何写成可测契约。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 队列定界 | 命令与运行时队列有界 128（`app-server-transport/src/transport/mod.rs:22-24`，`CHANNEL_CAPACITY`；in-process 复用同值 `app-server/src/in_process.rs:106`），本地消费队列刻意无界（死锁修复 e9996ec62a→79ea57715636） | 核心事件总线无界（`PubSub.unbounded`，`packages/core/src/event.ts:175,188`；SSE/PTY/LLM 全线 `Queue.unbounded`），有界只在慢订阅边界（SSE `allBounded 256`，WS 入站 128） | 全显式定界：session inbox 64（`demux.rs` 同量级）、upload 256、心跳旁路 16、donate pump 8+8（`demux.rs/server.rs/admission.rs/metrics.rs/queue.rs/donate_pump.rs/connection.rs`） |
| 满时行为 | Request 满则 `try_send` 立刻回 `-32001 Server overloaded`，连过载回复也 `try_send`（`transport/mod.rs:218-258`，100ms 不阻塞测试锁定）；非 Request 允许阻塞等排空 | 发布者永不等待：`allBounded` 用 `dropping + offer`，溢出只终结慢订阅流（`SubscriberOverflowError{capacity}`，`event.ts:110-114,152-163`），其余订阅者照常；WS/SSE 入队全 `offerUnsafe` | 复用型读线程一律 `try_send`，满返 `InboxFull/ProgressFull`：Request 合成可重试 `-32016 tool_busy` 尽力回送，无 id 通知只计数丢弃（`demux.rs route_session/route_progress/reject_inbox_full`，单测锁定满时不阻塞）；执行侧 admission 才做有界等待（3s 超时转拒绝） |
| 计数 | 过载回错 + `Lagged{skipped}` 健康标记（仅测试构造，生产通知丢弃记 `warn!`） | 类型化溢出错误，无全局丢弃计数；durable 事件可按 seq 重放恢复 | `hub_inbox_full_request_rejected_total / notification_dropped_total / tool_call_rejected_overloaded` + 残余损失计数 + `demux_inbox_depth` gauge |

**code888 选择（F5）**：grok 式 demux 形状——reactor 只做非阻塞 `TryEnqueue`，满即按既有语义 shed 该连接并记 `GShedInbox`（分支真正可达），等待只留在 reactor 之外的 drain 与工作任务。借 codex 的分级思想（Request 回可重试错、通知计数丢弃）记入执行侧，后续刀再展开。
**拒** opencode 核心无界默认值（内存风险留给订阅端，reactor 单线程下阻塞即全局停顿）；**拒** codex 非 Request 无限等待（单 reactor 下任何等待都是全局停顿）。
落到实现：`TConnSink.TryEnqueue`（core `TrySend` 非阻塞，满或关回 False）+ `ReactorOnReadable` 改调它；`Enqueue`（阻塞）保留给出站与旧直连路。

### 3.22 有界等待的关停排空（2026-09-28，F6 冻结轮）

问题：关停时有界等位队列里的 turn 意图如何收尾；排空函数无人调用时等位者去向。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 关停排空 | 超时后 abort（`SHUTDOWN_TIMEOUT 5s`，in-process 45s/35s；`app-server-client/README.md:60-65`），排空函数与调用点配对 | 无调用的排空即整体遗弃（本刀 code888 实测：128 等位只回 EOF） | shed 走完成事件驱动重试准入（`start_queued_within_capacity`，`task/coordinator/queue.rs:16-80`），关停是完成事件的最后一放 |

**code888 选择（F6）**：排空先于池 Shutdown——等位者人手一帧 `-32002`（与 C10 同形），迟到帧进各自 Sink（已摘则 `DropClosed`），计数吻合；运行中 turn 由池 Shutdown 自然收尾。
**拒** 靠 Shutdown 自然收尾覆盖等位者（core `Shutdown` 只 `FreeNode` 不执行排队任务，等位意图是数据不是任务，收尾覆盖不到）。
落到实现：`ServeAcceptLoop` 收尾 `TurnWaitDrainAll('shutdown')` 置池 Shutdown 之前。


### 3.23 共享表活到在飞归零之后（2026-09-28，F7 冻结轮）

问题：关停拆解时共享会话表、池关闭、在飞任务三者的先后顺序。

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 释放顺序 | 先等在飞 turn 归零（watch 运行计数，未归零不进 Finish；第二信号才强制），再停 acceptor、最后释连接表与线程表（`app-server/src/lib.rs:236-283,1180-1197`；单连接 gate 先 close 拒新再 wait 在飞，`connection_rpc_gate.rs:27-50`） | 先中断在飞（Fiber interrupt + background cancel），再清运行表，最后删缓存条目（`instance-store.ts:94-108`；finalizer 先 cancel 后 clear） | SIGTERM 先两阶段排空在飞（分预算、可超时降级），不断连不动表；会话拆解对摘出 Arc 做 teardown（`workspace_server.rs:544-582`；`handle.rs:2700-2708`） |
| 在飞归零保证 | TaskTracker wait + 有界超时 abort + 失败化代替裸释放 | forkIn(scope) 兜底中断漏网 Fiber，表随 Scope 失效后重建 | drain marker 永不提前归零；新会话在 draining 下直接拒绝 |

**code888 选择（F7）**：收尾门表释放移到全部池关闭与摘除之后——门表是手工内存管理下的共享表，在飞 turn 收尾仍碰它，先释后等即 use-after-free。
**拒** grok 式 unmap-first 字面照搬（Rust Arc 让摘出条目在在飞引用下合法存续，Pascal 无等价续命手段）。
落到实现：`ServeAcceptLoop` 收尾末尾释门表；ConnGate 是接口持有（在飞引用续命），原位保留。

### 3.32 确定性重放：模型流录制 → 零网络折叠校验（R906，2026-11-05）

> 触发：目标是做出三仓都没有的产品能力。先审计「会话持久化的崩溃一致性 + 确定性重放」，再只选「确定性重放」一刀（崩溃 torture 另行立项）。
> 方法：三个只读 explore 子代理逐仓核验；每条给路径 + 符号 + 反证，不接受「没看到 = 没有」。

| 能力 | codex | opencode | grok-build | code888（R906） |
|---|---|---|---|---|
| 持久化形态 | append-only JSONL（`rollout/`），每 turn `write_all` + `flush` | SQLite WAL，单事件事务 + 投影同事务 | `updates.jsonl`/`chat_history.jsonl` + workflow `journal.jsonl` | `events.jsonl` 逐行 CRC + 旁车索引；`.replay/` 两行信封 |
| 崩溃保证 | 进程级；**无 fsync**；半截行补 `\n` 后读取侧跳过 | 已终态 turn 不丢；`synchronous=NORMAL`，断电可能丢最近提交 | 会话 turn 有结束 barrier；`TurnCompleted` 在响应后 fire-and-forget | 原子写（临时文件+rename）；记录 CRC；坏档 fail-closed |
| 完整性校验 | **无 checksum**（仅 ordinal 单调） | 无 session 行 checksum | 会话行无 checksum；journal 有 req_hash（请求，不是结果） | **CRC32 覆盖体 + hcrc32 覆盖头**（v2）；头/体/截断分档拒载 |
| 恢复语义 | 重建上下文 → **重新请求模型** | 重建上下文 → **重新请求模型**（provider 会重复请求） | 重建上下文 → **重新请求模型**；workflow 只回放 host-call 结果 | 可重建上下文；**另可零网络重放已录模型流** |
| 产品级确定性重放 | **无**（仅 `debug trace-reduce` 离线归约） | **无**（`http-recorder` cassette 仅测试） | **无**（`conversation_replay` 仅测试脚本；workflow journal JSON 等值） | **有**：`session replay <id> [--list] [--turn] [--verify]` |
| 重放粒度 | 诊断 trace 归约 | 测试用 HTTP/WS cassette | host-call 结果（不含 token 流/工具内部） | **原始 `TStreamDelta` 全序列 + 思考时长 + 折叠后消息 JSON** |
| 校验强度 | 不适用 | 测试断言 | `serde_json::Value` 等值 | **逐字节**（`mismatch at byte …`） |
| 工具副作用 | at-least-once | 不自动重放；模型可能重试 | at-least-once（先执行后 journal） | 明确不重放（`--verify` 只证流→消息折叠） |
| 崩溃注入测试 | 无 SIGKILL/断电/ENOSPC | 无 mid-turn SIGKILL/半写/磁盘满 | 无 SIGKILL；有 torn-line/StorageFull 注入 | **R911 三写点确定性 SIGKILL 矩阵**（`after_user`/`after_assistant`/`before_done`），见 §3.33 |

**borrow / reject 决议**：
- **借** grok workflow journal 的「dense seq + 原子追加 + fail-closed 不一致」纪律 → code888 用 `seq` 文件名 + CRC + `WriteAtomic`，但**不借用其「只记结果」的窄口径**。
- **借** codex 的「先交付再落盘」观测面边界 → 记录器失败绝不反噬 turn（本仓 `DoAfterInfer` 内吞异常）。
- **借** opencode 的「单事件原子提交」教训 → 每条记录整体原子替换，不写半条流；超限写显式截断标记。
- **拒** opencode/codex 的「恢复 = 重新请求模型」作为唯一路径 → 那会重复计费/重复生成，且不能证明两次结果相同。
- **拒** grok 的「JSON 等值即重放成功」→ 字节级差异（键序、数字格式、转义）会漏检；code888 用 `MessageToJSON` 逐字节比对。
- **不声称**：不重放工具副作用，不保证 exactly-once；这是下一刀（崩溃矩阵/工具 intent-commit）的边界。

**证据落点**：
- 实现：`src/code888.session.flightrec.pas`、`src/code888.runtime.turn.pas`（`DoAfterInfer`）、`src/code888.cli.sessionops.pas`（`CliSessionReplay`）。
- 门测：`tests/session/test_session.lpr`（R906 六条）、`tests/phase1/test_phase1.lpr`（`ParseReplayOptions`）。
- 端到端：`scripts/check_server_e2e.py` 场景 B 的 daemon fake-provider turn 后 `session replay --verify`。
- 真机负控：体字节翻转 → `crc_mismatch`（退出 2）；仅改 `expected` 并重算 CRC → `mismatch at byte 183`（退出 1）。
- 审计原始结论见本轮 `progress.md` R906 与三仓路径（codex `rollout/src/recorder.rs`、opencode `packages/core/src/session/*`、grok `xai-workflow/src/journal.rs`）。

### 3.33 真实 SIGKILL 崩溃矩阵（R911，2026-11-05）

> 触发：§3.32 表把「崩溃注入测试」列为三仓共同缺口（codex 无 SIGKILL/断电/ENOSPC；opencode 无 mid-turn SIGKILL/半写/磁盘满；grok 无 SIGKILL，只有手工 torn-line / StorageFull）。R911 把这项从「另立」变成常跑门。

| 维度 | 三仓现状 | code888 R911 |
|---|---|---|
| turn 进行中杀进程 | 三仓均无测试（审计反证见 R906 三份子代理报告） | `after_user` / `after_assistant` / `before_done` 三写点，外部 `os.kill(SIGKILL)` |
| 时点确定性 | 不适用 | **就绪文件**，不用墙钟猜：env 选阶段 → 到达写点写 ready → 外部见 ready 才杀 → 删除 ready |
| 崩溃后 oracle | 不适用 | 产品命令（非内部夹具）：`session verify`（R910）/`session recover`（T-32）/`session replay --all`（R907） |
| 断言 | 不适用 | verify 零 error；未收尾 intent 可见；飞行记录数与阶段一致（`after_user`=0，其余=1） |
| 门位置 | 无 | `FULL=1 make check-crash-matrix`（进 `test-full-inner`） |
| 负控 | 不适用 | 禁用注入探针 → ready 永不出现 → 矩阵 RC=1（旧行为必须变红） |

**borrow / reject**：
- **借** grok 手工 torn-line 的「显式构造字节」思路，但**拒**只构造字节——那测不到「进程在写点被杀」的时序。
- **借** opencode SQLite 单事务的「已提交不丢」目标，但**拒**把数据库当唯一 oracle：本仓以产品命令对五面同时体检。
- **不声称**：不覆盖断电 / ENOSPC / 磁盘 fsync 失败（三仓同样没有，另立后继）；不重放工具副作用；`before_done` 窗口只证明「事件齐 + intent 未收尾」诚实可见，不声称 exactly-once。
- **R912 修订**：R910 初版 `session verify` 仍经 `LoadSession` 自愈 `events.idx`（读一眼会删坏索引），已改为 `LoadSessionReadOnly` 全路径零写；完整性体检现在名副其实。

**证据落点**：`scripts/check_crash_matrix.py`、`src/code888.runtime.journal.pas`（`RunJournalCrashProbe`）、`src/code888.runtime.turn.pas`（三处调用）、`Makefile`（`check-crash-matrix`）、`docs/testing.md`。

### 3.34 完整性体检 → 显式修复（R913，2026-11-05）

> 触发：§3.32 审计表「坏行处理」列——codex 读侧跳过坏行、只在尾部补换行（不截断）；opencode 损坏只报 decode error、无 integrity check/repair；grok 会话行无 checksum/序号、坏行只跳过（且其 workflow journal 的 StorageFull 隔离只针对 workflow 行，不修会话真源）。三仓都没有「产品级、默认零写、显式批准才修」的会话修复命令。

| 维度 | codex | opencode | grok-build | code888 R913 |
|---|---|---|---|---|
| 坏行可见 | 跳过（无 checksum/序号） | decode error，无体检面 | 跳过（无 checksum/序号） | `session verify`（R910）逐行具名：中段=error、尾 torn=warn |
| 修复动作 | 无产品命令（尾部只补换行，不截断半写） | 无 repair | 无 repair（StorageFull 隔离非会话修复） | `session verify --repair-plan`（dry-run）/`--apply`（显式写） |
| 默认副作用 | 读侧可能自愈 | 无 | 无 | **默认零写**（R912 已封口），`--repair-plan` 亦零写；仅 `--apply` 写 |
| 可修范围 | 不适用 | 不适用 | 不适用 | 只两类可证明安全：无尾换行的半写尾行（备份后原子写回完整前缀）、坏/stale 派生 `events.idx`（备份后删除，下次装载重建） |
| 拒修（fail-closed） | 不适用 | 不适用 | 不适用 | 中段坏行 / 完整但非法尾行 / 真源缺失 / 前缀不可解析 / 备份已存在 / 写失败 → 具名 `refuse repair` 且退出 2 |
| 可回滚性 | 不适用 | 不适用 | 不适用 | 先写 `<file>.corrupt` 原子备份再改；备份已存在即拒覆盖，不擅自丢弃用户证据 |

**borrow / reject**：
- **借** codex 「尾部补换行」的保守意图（不重写历史），但**拒**「补换行」本身——那会把半写坏行固化成一条完整但非法的事件；code888 是**截断**半写字节，写回可解析前缀。
- **借** opencode 派生缓存可重建的思路，但**拒**静默重建：坏 `events.idx` 只在 `--apply` 下删除，且先备份。
- **借** grok StorageFull 隔离的「保留坏档供人查」教训，但**拒**只隔离不修：给出显式、可逆、默认不写的产品动作。
- **拒** 自动修 meta 漂移 / journal 坏行 / 飞行记录坏头 / 中段事件坏行：要么需用户决策，要么不可从事件真源安全重建（这三仓同样没有，且猜修会造数据）。

**证据落点**：`src/code888.session.integrity.pas`（`SessionIntegrityRepair` / `PlanTornTail` / `PlanIndex` / `EventSourceHasUnrepairable`）、`src/code888.cli.parse.pas`（`ParseVerifyOptions`）、`src/code888.cli.sessionops.pas`（`IntegrityRepairJson` / `PrintRepairPlain` / CLI 拒修守卫）、`tests/session/test_session.lpr`、`tests/phase1/test_phase1.lpr`、`docs/cli/CONTRACT.md`。

### 3.35 工具 intent-commit 台账（R914，2026-11-05）

> 触发：§3.32 把「工具副作用 exactly-once」列为下一刀边界。本轮三个只读子代理逐仓核验「工具执行前是否落持久化意图、崩溃恢复是否保证副作用不重复」，结论一致：**三仓都没有产品级 per-tool-call intent-commit**。

| 维度 | codex | opencode | grok-build | code888 R914 |
|---|---|---|---|---|
| 执行前持久 intent | 无（`RolloutItem` 无 intent/commit 变体；`ExecCommandBegin` 等被 `policy.rs:160` 明列 "Transient, non-durable"） | **有**：`Tool.Called` durable event 单事务投影后才 fork（`step.ts:104` / `bus.ts:284`） | 无：workflow journal 是「执行后 result 日志」（`engine.rs:332` `record` 在 `blocking_recv()` 之后） | `<PersistDir>/.run/toolcalls.jsonl`，`intent` 行 **fsync 后才 dispatch** |
| 幂等键 | 无（`SeenIds` 是 best-effort 元数据，不拦截执行） | `(sessionID, assistantMessageID, call.id, input)` 但 `call_id` 列无 UNIQUE | `seq+kind+req_hash`，**无 tool_call_id** | `(session, turn, call_id, params_hash)` 纯哈希单源 |
| 崩溃恢复语义 | 空输入重驱动模型（`turn_input.rs:293`），不重放工具 | running→`aborted` 让 LLM 续跑（`llm.ts:409`）；`restart.ts:53` 明说 **at-least-once** | 注入「未执行」合成结果（`conversation.rs:2053`）；文档 `04-slash-commands.md:325` 明说 **"resume is not exactly-once"** | in-flight intent **显式暴露待人工对账**；不自动重跑、不谎报未执行 |
| 明确否认 | `otel/README.md:152` "without an exactly-once guarantee"；`exec-server/README.md:49` "does not persist execution state" | `file-mutation.ts:134` TODO：「`Tool.Called` 与 durable settlement 之间没有 crash recovery / idempotency」 | 同上文档 | 不声称 exactly-once 副作用，只声称意图可判定 |
| 现成相邻零件 | `SeenIds::from_history`（resume 重建已见 id）、`persist()/flush()` barrier | turn 级 write-ahead claim + `maxAttempts` 防 crash-loop | `request_hash(kind, canonical_json(payload))`、`Committed/NotCommitted` 二分、`ReplayBudget`、CAS-on-base-hash 幂等发布 | 借哈希与二分、拒其「执行后记录」冒充 intent |

**borrow / reject**：
- **借** opencode 「durable intent 先提交、再 fork 副作用」的硬时序（`step.ts:104` + `bus.commitDurableEvent` 单事务）；但**拒**它的 `running→aborted` 恢复语义——`restart.ts:53` 自认 at-least-once，`file-mutation.ts:134` 的 TODO 承认窗口无幂等；把「意图已落库」等同于「副作用已提交」，会在崩溃后把「已产生副作用但无成功结果」的调用重新交给模型 → 重复写文件/重复执行命令。
- **借** grok `request_hash(kind, canonical_json(payload))`（`journal.rs:355`）作为 `params_hash` 口径、`Committed/NotCommitted` 二分、torn-line 隔离；但**拒**「执行后写 result 日志」冒充 intent（`engine.rs:332`），也**拒**「崩溃恢复注入合成『未执行』结果」——那是把「未知」谎报为「确定未执行」。
- **借** codex 「从历史重建已见 id」的思路（`SeenIds::from_history`）作为恢复时对账凭证；但**拒** `persist_rollout_items` 失败仅 `error!` 不阻断（`session/mod.rs:4551`）的 best-effort 纪律——code888 的 intent 必须 fsync 成功才 dispatch。
- **不声称**：工具副作用（写文件 / 执行命令 / 网络调用）本身无法被 code888 原子化或回滚，故 **不承诺 exactly-once**。三态 `intent`（已落盘、副作用状态未知）→ `commit`（工具结果已进事件轨，可判定）/ 崩溃后残留 in-flight = **未决**，进入显式待对账态；台账不自动重放工具、不由模型静默续跑。这是把「未知」诚实暴露并给出可判定凭证，而非消除未知。

**证据落点（R914）**：`src/code888.runtime.tooljournal.pas`、`src/code888.runtime.turn.pas`（`DoTools` intent/commit 接线）、`src/code888.cli.sessionops.pas`（第六面）、`tests/runtime/test_journal.lpr`、`scripts/check_crash_matrix.py`、各 CONTRACT。
- **R915 修订**：R914 初版把 seq 做成 turn 局部计数，跨 turn 断裂导致健康会话假红（真机两 turn → `damage=20`）；已改为 `ToolLedgerMaxSeq` 从会话级台账续写，并补跨 turn 门测。这正说明「审计严格 seq」必须配「写入侧同源续写」，否则严格性会反噬正确性。
- **R916 修订**：`session recover --retry` 是用户显式批准的重跑（同族于 grok `turn_resumed` / 本仓 `ClaimResume` 的「显式动作留痕」）。初版遗留问题：重跑用新 turn id，旧 turn 的 in-flight intent 永久残留、verify 永远挂 warn，无法区分「未处理」与「已重试但仍未知」。R916 加 `supersede` 行（显式人工动作、不猜副作用），审计把 superseded 从 active 未决移到单独计数；verify 对 active in-flight 报 warn、对 superseded 报 info「已由显式重跑取代，副作用状态仍未知」。**借** grok `ClaimResume` 的留痕思路，**拒**其「注入未执行合成结果」——supersede 绝不把未决断言为已提交或确定未执行。
- **R917 修订**：完整性报告的 `counts` 与 `findings[]` 必须单源。R914/R916 的 CLI 手写行 + 手工 `Inc(WarnCount)` 曾让 json 出现 `warnings=1` 但零 warn finding（opencode 审计点名的读模型/事件源不一致同族）。收敛到 `IntegrityAddFinding` 单一入口，并把逐条 `unresolved_call` 也放进 findings；崩溃矩阵四阶段加 `len(warn findings) == counts.warnings` 断言 + 负控。

### 3.36 可重试错误分类单源（R918，2026-11-06）

> 触发：非 session 轴巡检发现 `code888.runtime.retry.ErrorRetryable` 实现违反自身 `docs/runtime/CONTRACT.md` S14，且与仓内另外三处口径分裂。三个只读子代理逐仓核验「可重试错误分类」，结论一致：**三仓都是单一纯类型谓词，`Retry-After` 只作等待时长，终端 4xx 永不因文本/hint 被重试**。

| 维度 | codex | opencode | grok-build | code888 R918 前（缺陷） | R918 后 |
|---|---|---|---|---|---|
| 判据 | `TransportError` 枚举 + 429/5xx 白名单（`codex-client/src/retry.rs:16-41`） | `AIErrorReason._tag` switch + 穷尽 `never`（`packages/ai/src/provider-error.ts:87-122`，`Timeout→false`） | `SamplingError` 枚举 + `RetryPolicy::should_retry(u16)`（`xai-grok-sampling-types/src/error.rs:410-425`、`xai-circuit-breaker/src/retry_policy.rs:52`） | 类型 OR `RetryAfterMs>=0` OR message 含 `timeout`/`timed out`（`runtime.retry.pas:179-186`） | 纯类型 `lecRateLimited | lecTransport` |
| message 文本嗅探 | 无（主路径；rmcp 前缀解析也收敛到 status 白名单） | 无（正则只服务 context-overflow） | 无（重试路径）；相邻 `message_looks_overloaded` 被注释「Never reachable from a 4xx … whatever the message text」显式门控 | **有**：401 body 写 `upstream timed out` 即被静默重试 2 次 | 删净 |
| `Retry-After` 充分条件 | 否（`http-client/src/transport_limit_tests.rs:242-293` 401+RA:7 不重试；`retry.rs:103` 先 `should_retry` 再 `retry_after()`） | 否（`packages/core/src/model-retry.ts:11-20` 仅 delay 下限，15min 封顶） | 否（`error.rs:434-441` 独立 accessor） | **是**（`RetryAfterMs>=0` 即判可重试） | 否，只在 `RetryDelayMs` 决定等多久 |
| 终端 4xx + 关键字 | 401/400 不重试 | 类型化 Timeout/Authentication/InvalidRequest 全 false | `xai-grok-sampler/src/events.rs:475-491` 400+`context window exceeded` → `!is_retryable` | 401+`timed out` **被重试** | 不重试 |

**四方口径分裂（R918 前）**：`ErrorRetryable`（文本+嗅探+hint） / `BuildPolicy.RetryOn = [aecRateLimited,aecTransport,aecTimeout,aecServer]`（纯类型） / `provider.LLMStatusIsRetryable`（纯类型，委托 core `HttpStatusIsRetryable`） / `agentbridge`→core `IsRetryable`（纯类型）。`agentbridge` 把 `lecOther` 映射 `aecInvalidRequest`（core 判不可重试），而 `runtime.retry` 对同一 `lecOther`+"timed out" 判可重试——**同一错误两条路结论相反**。CONTRACT S14 白纸黑字「只重试瞬态 `lecRateLimited`/`lecTransport`；`lecContextOverflow`、认证、协议坏帧、取消一律不重试」。

**borrow / reject**：
- **借** opencode `_tag` switch + `exhaustive: never` 的类型化穷尽、codex「先 `should_retry` 再取 `retry_after()`」的解耦、grok「4xx 不可达文本分类器」的显式门控注释。
- **拒**「白名单 OR header OR 消息文本」多源 OR（codex 401+RA 反例、grok 400+关键字反例正是本缺陷形态）；**拒**把 `Retry-After`/hint 当可重试充分条件（`docs/remediation.md:189`「`Retry-After` 优先」应落实为**等待时长优先**）；**拒**任何文本嗅探外溢进可重试判定（opencode 正则/grok `Other` 遗留都严格限定在输入阶梯/容量分流）。
- **不声称**：本仓 `TLLMErrorCode` 只有 6 码（无 `lecTimeout`/`lecServer`），CONTRACT 的二元口径与 `BuildPolicy.RetryOn` 的 core 四元不矛盾（后者是 agent 码域）；不引入 typed header override（三仓有，但本仓无必要性证据，维持最简纯类型）。

**证据落点**：`src/code888.runtime.retry.pas`（`ErrorRetryable`）、`tests/runtime/test_retry.lpr`（+2 负控断言，今必红后转绿）、`docs/runtime/CONTRACT.md` S14。生产可达：`runtime.request.pas:488-522` `ShouldRetry` → `ErrorRetryable`；`provider.pas:884` 把 HTTP 响应体原文拼进 message，正是 401 body 含 `timed out` 的入口。

### 3.37 体读中断属传输错误、绝不静默空成功（R919，2026-11-06）

> 触发：非 session 轴巡检候选 2。本仓流式 `OpenSSE` 已有 K69 收口（体读失败落终端错误文面），但非流式 `THttpLLMTransport.RoundTrip` 的 bare `except Result.Body := ''` 把传输中断吞成「HTTP 200 + 空 body」，下游 `Parse*NonStream('')` → `lecProtocolMalformed`（谎报协议坏帧且丢瞬态重试）。三个只读子代理逐仓核验「HTTP 响应体读取中途失败」的处理，结论一致。

| 维度 | codex | opencode | grok-build | code888 R919 前 | R919 后 |
|---|---|---|---|---|---|
| 体读失败分类 | `bytes()/text()/json()` 全 `?`/`map_err(HttpError::from)` 上抛传输错误（`http-client/src/response.rs:43-83`）；`exec-server/tests/http_client.rs:757-762` 门测「terminal error instead of hanging」 | `client.ts:2686-2694` `response.text()` catch → `ClientError("Transport")`，`JSON.parse`/`text===""` 才 `MalformedResponse`；`fetch.ts:99-104` 读失败 `controller.error(cause)` 非 `close()` | `error.rs:750-765` `is_retryable_reqwest` 的 `is_body()/is_request()` → `true`；`flow.rs:435-446` `is_decode()` 先摘 decode，其余 body-phase → `TransportInterrupted` | bare except 吞成空 body → `lecProtocolMalformed`（终端、不重试） | `Status>=500` + `HttpFallbackCopyText` 文面 → `lecTransport`（可重试） |
| 干净 EOF 空 body | 合法成功（`cloud-config/src/service_tests.rs:760`） | `text===""` → MalformedResponse（与读失败二分） | `is_decode()` 例外 | 与读失败混淆 | 保持：只有读异常才置 500，正常空 body 仍是 200 |
| 反模式 | `core-plugins/src/remote_legacy.rs:153` `unwrap_or_default()`（legacy，后续 decode 仍报错但语义已丢） | 无 | 无 | **bare except**（与 legacy 同型） | 删净 |

**borrow / reject**：
- **借** opencode 的 `Transport`/`MalformedResponse` 严格二分（按「错误发生在读字节阶段还是解析阶段」判定）、grok 的 `is_decode()` 例外（不把真 decode 误报成 transport）、codex 的干净 EOF 边界与终端错误门测。
- **拒** bare except / `unwrap_or_default()` 静默空成功（丢失传输语义、原文指纹、可重试性）；**拒**一刀切降级为协议解析错误，也**拒**反向把真 decode 包装成 transport。R919 只对体读中断落传输文面，解析路径 `lecProtocolMalformed` 维持不变。
- **不扩面**：审计一度指认 `anthropic.pas:720` 同类谎报，实证不成立——那行是 `ParseAnthropicNonStream` 解析失败分支，且 `Resp.Status <> 200` 的 `RaiseStatusError` 在其前；修复后 Status=500 先归 `lecTransport`。本刀只动 `code888.provider.http.pas` 单文件。

**证据落点**：`src/code888.provider.http.pas`（`RoundTrip` 体读 except 三腿复用 K69 文面单源）、`tests/provider/test_provider.lpr`（`TestRoundTripBodyReadFailureSurfacesError`：非 200 / >=500 / 带 cause / `MapHttpStatusToLLMError` 归 `lecTransport`）、`docs/provider/CONTRACT.md` K69 口径扩写。实现级负控：改回 bare except → 245/1/0，还原 → 246/0/0。

### 3.38 畸形 JSON-RPC 响应帧 fail-closed（R920，2026-11-06）

> 触发：非 session 轴巡检候选 3。`DecodeJsonRpcMessage` 的 result 兜底分支只校验 `id`，不要求 `result` 成员存在——`{"jsonrpc":"2.0","id":1}`（既无 method、无 error、无 result）被判 `Ok=True, Kind=rkResult, Result=''`，`ClientClassify` → `cakResult`：完整但畸形的响应帧被报成成功结果。

| 维度 | JSON-RPC 2.0 spec | 本仓编码器 | 本仓旧解码器 | R920 后 |
|---|---|---|---|---|
| Response 成员 | **MUST** 含 `result` 或 `error`；成功时 `result` REQUIRED | `rkResult` 恒写 `result`（`RawJsonValid` 假 → `B.Null`），即合法空结果 = `result:null` | 兜底分支 `if V.IsValid then …; Ok:=True` → result 缺席也算成功 | 要求 `result` 成员存在，缺席 → `-32600 response without result` |
| 坏帧可见性 | 客户端应识别非法响应 | — | `cakResult + ResultJson=''` | `cakBadFrame` |
| 既有 fail-closed 传统 | — | S2 严格校验（缺 jsonrpc / 非对象 / error 缺 code/message / result+error 并存 / 非法 id）已钉；R904 坏帧回包单源、F11 解码失败计数 | 唯独漏「result 缺席」一格 | 补齐，与 S2 同族 |

**为何无需逐仓异构对照**：这是 spec 的 MUST 条款 + 本仓编解码对称性缺陷，三家（codex/opencode/grok）各自用标准 JSON-RPC 库，天然要求 response 含 result/error；本仓已有 R904（坏帧回包单源）与 F11（解码失败有数可查）的 fail-closed 传统，R920 是其自然延伸，不是新的产品级设计抉择，故以 spec + 仓内对称性 + 既有对照段为据，不另起三仓子代理。**borrow**：沿用 S2/R904 的「严格校验 + 具名错误码」纪律。**拒**：把「无 result」宽容当成功（会让被截断/畸形帧静默变成功结果，与 R919「绝不静默空成功」同族）；也**拒**过度收紧——合法空结果 `result:null` 必须继续接受（门测正控钉住，与编码器 `B.Null` 对称）。

**证据落点**：`src/code888.server.rpc.pas`（result 分支补 `V.IsValid` 门）、`tests/server/test_rpc.lpr`（`TestRejectInvalid` +2：`response without result rejected` / `result:null` 正控；`TestK67ClientClassify` +1：畸形帧 → `cakBadFrame`）、`docs/server/CONTRACT.md` S2/R920 行。实现级负控：改回旧兜底 → 23/2/0，还原 → 25/0/0；6 个 `DecodeJsonRpcMessage` 生产调用点（transport/udsrpc/tcprpc/http/daemon/client）零改动，行为自动收紧。

### 3.41 CLI json 输出单文档 + ok/退出码同源（R921，2026-11-06）

> 触发：R904–R920 多轮改动后的**集成一致性审查**（非逐仓缺口）。`session verify --format json --repair-plan/--apply` 在 R913 加修复信封、R917 单源化体检报告之后，变成串行两次 `WriteLn` 输出两个 JSON 对象；本仓所有其它 `--format json` 子命令及 `check_crash_matrix.py` 均按单文档消费。

| 维度 | 三仓 CLI 通例 | code888 R921 前（缺陷） | R921 后 |
|---|---|---|---|
| `--format json` stdout | codex/opencode/grok 的结构化输出均为**单个**可解析文档（JSON / JSONL 明确分域，不混流）；单次调用不拼接两个顶层对象 | 修复模式先打印体检报告再打印修复信封 → `json.load` 报 `Extra data` | 修复模式**只输出修复信封一个文档**；非修复模式仍是单个完整报告；plain 保留报告 + 修复行 |
| `ok` 语义 | 状态字段与进程退出码同源（成功 0 / 失败非 0） | 修复信封 `ok:=(AErr='')`、报告 `ok:=ErrorCount=0`、退出码按 `R.Ok/R2.Ok` —— **三套判据**；apply 成功但复跑体检不 ok 时信封 `ok=true` 却退出 2 | 单一 `RepairOk` 同时驱动信封 `ok` 与退出码 |
| 失败可见 | 拒修带具名原因 + 非 0 | 双文档中第一个 `ok=false`、第二个 `ok=true`，消费者难判 | 拒修单文档 `ok=false` + rc=2 + 具名 `error` |

**为何无需逐仓异构对照**：这是本仓多轮叠加后的**输出拓扑回归**，不是新的产品级设计抉择——「一个 `--format json` 调用 = 一个 stdout 文档」「状态字段与退出码同源」是 CLI 契约通例，三仓均遵守（本仓其它 json 子命令亦遵守，故 `check_crash_matrix.py` 用 `json.loads(r.stdout)` 直接消费）。以仓内一致性 + 既有 fail-closed 传统为据。**borrow**：沿用 R917 的「单源」纪律，把它从「报告内部 counts/findings」扩到「报告面 vs 修复面的输出拓扑 + ok/退出码」。**拒**：把两个语义不同的 JSON 文档拼在同一个 stdout（即便各自合法也破坏单文档消费）；**拒**任何「ok 字段与 rc 各算各的」。

**证据落点**：`src/code888.cli.sessionops.pas`（`CliSessionVerify` 报告输出 gate + `RepairOk` 单源 + `IntegrityRepairJson` 的 `AOk` 参数）、`scripts/check_cli_contract.py`（`probe_verify_repair_json`）、`docs/cli/CONTRACT.md` / `docs/server/CONTRACT.md` R921 行。负控：改回双写 → 3/58 红（`Extra data`）；拒修分支 `AOk` 改 True → `R921 拒修 ok=false — ok=True` 1/76 红；均逐字节还原转绿。

**登记 → 已由 R922 闭环**：R921 真机发现的「flightrec 坏头（非真源 error）+ 可修 torn tail」时 CLI 守卫 `R.ErrorCount>0` 谎报 `event source has unrepairable findings` 过度拒修、且 `--apply` 后 `R2 := SessionIntegrityCheck(...)` 漏掉 CLI 追加的 journal/tool_ledger findings，已在 R922 修复（见 §3.44）。证据 `~/.cache/gotmp/opencode/r921-r2` / `r922-final-a` / `r922-final-b`。

### 3.44 修复资格单源 + 六面复跑同源（R922，2026-11-06）

> 触发：R921 真机登记的独立缺陷（R913 的双重守卫 + R914/R916/R917 把 CLI 追加面计入 `R.ErrorCount` 后语义漂移）。这是本仓多轮叠加的**职责边界回归**，与 R921 的输出拓扑正交、同属「单源」纪律。

| 维度 | 三仓通例（审计口径） | code888 R922 前（缺陷） | R922 后 |
|---|---|---|---|
| 修复资格判定 | 只针对要动的数据面本身，不因旁车/观测面 error 拒绝对真源的安全修复（codex 尾部补换行、opencode 派生缓存重建、grok 坏行隔离均各管各面） | CLI `if R.ErrorCount > 0` 把 flightrec 坏头 / journal 坏行 / tool_ledger 未决等**非真源** error 一律写成死理由 `event source has unrepairable findings` → 过度拒修且谎报 | CLI 守卫改用 owner 层 `EventSourceHasUnrepairable`（R913 自己的逐行 fail-closed 单源），只拒真源真不可修，理由附具体行号；其它失败由 `SessionIntegrityRepair` 的 `AErr` 如实回传 |
| 复跑完整性 | 报告面与决策面同源（同一套检查，不在两条路径各算一次） | `--apply` 后 `R2 := SessionIntegrityCheck(...)` 只跑四面，漏 CLI 追加的 journal/tool_ledger → 可谎报 `ok=true rc=0` | `BuildVerifyReport` 六面单源，前置体检与 apply 后 `R2` 共用 |
| 动作成功 vs 会话健康 | 区分「本次动作」与「整体状态」，不互相冒充 | 拒修时 `actions=[]` 但称 event source 坏；修复后又可能称整体健康 | `applied/actions[].applied` 表动作，`ok` + rc 表六面整体健康；场景 A `applied=true` + `torn_tail applied=true` 但 `ok=false rc=2`（flightrec 仍坏） |

**borrow / reject**：
- **借** R913 owner 层 `EventSourceHasUnrepairable` 的 fail-closed 逐行判定（本就存在于 `SessionIntegrityRepair` 内部），把它提升为 CLI 唯一的资格判定；**拒** R913 当初「CLI 再叠一层 `R.ErrorCount>0`」的双守卫——两处判定随轮次演进必然漂移，且第二处只能用写死理由。
- **借** R917 `IntegrityAddFinding` 的「counts 与 findings 同源」，把它从「一次报告内部」扩到「前置报告与复跑报告共用同一装配过程」；**拒**任何「复跑用简化路径」的捷径。
- **不声称**：不自动修 flightrec 坏头 / journal 坏行 / tool_ledger 未决（R913 明确不碰这些面）；放宽守卫只意味着「不因它们而拒绝一个不碰它们的 torn-tail 修复」，它们仍使 `ok=false rc=2`，六面诚实性不打折。

**证据落点**：`src/code888.session.integrity.pas`（公开 `EventSourceHasUnrepairable`）、`src/code888.cli.sessionops.pas`（`BuildVerifyReport` 六面单源 + 守卫收敛）、`scripts/check_cli_contract.py`（`probe_verify_repair_scope` 场景 A/B）。负控：完整改回旧守卫+旧理由 → 5/89 红；`R2` 改回裸 `SessionIntegrityCheck` → `ok=True rc=0` 1/89 红；逐字节还原均 89/89 绿。真源真坏（中段坏行）仍具名拒修 `unrepairable event line 3; refuse repair` 退出 2，R913/R921 契约兼容。

### 3.46 配置类型门零 fail-open（R923，2026-11-06）

> 触发：新一轮非 session 轴审计候选 1。`TConfig.Validate` 的五个 `TConfigValueKind` 中 `cvInt/cvFloat/cvBool` 各用 `TryGet*` 报 `expected int/number/bool`、`cvStr` 做枚举/正则，**唯独 `cvStrArray` 是空语句** `:1456`。7 个安全键因此 fail-open。

| 维度 | 仓内既有单源 | R923 前（缺陷） | R923 后 |
|---|---|---|---|
| 五 kind 类型校验 | `TryGetInt/Float/Bool` + `cvStr` 枚举/正则；错误形状 `<key>: expected …; got "…"`（`ActualSuffix` 脱敏单源） | `cvStrArray` 空分支，标量/数字/布尔配到数组键零错误 | 同口径 `expected array` + 同一 `ActualSuffix` |
| 数组键表示 | core flatten 把数组扁平为 `key.0` 下标键，`Has(key)=False`（C19 注）；显式空数组与缺席同形 | 产品命令 `--config bad.toml` **exit 0** 静默放行（真机取证 `tools.exec_allowlist = "not-an-array"` / `hooks.trusted_sources = 42`） | **exit 3** + `error: config: tools.exec_allowlist: expected array; got "not-an-array"` |
| 合法数组 | 非空数组 / 空数组 / 缺席都按「缺失」段放过 | — | 逐字不变（门测 3 正控钉住） |

**为何无需逐仓异构对照**：这是仓内 `Validate` 五个 kind 的**对称性缺口 + C19 已记录语义**，不是新的产品级设计抉择；`docs/config/CONTRACT.md` §6 的错误形状与 D3「数组键 env 注入仍经 `Validate` 类型门（坏值退出码 3）」早已书面承诺，本刀只是让实现兑现既有契约。**borrow**：沿用 `cvInt/cvBool` 的 `TryGet`/`ActualSuffix` 单源形状。**拒**：把「数组元素类型」也纳入校验（注释自称 `GetStrArray 已处理`，本刀只补「值必须是数组」这一层，不扩面）；**拒**误伤 C19 空数组/缺席语义。

**证据落点**：`src/code888.config.pas`（`cvStrArray` 分支）、`tests/config/test_config.lpr`（`TestStrArrayTypeMismatch` 5 形状）、`scripts/check_cli_contract.py`（`probe_config_strarray_type` 5 产品命令用例）、`docs/config/CONTRACT.md` §6/S4。负控：改回空分支 → 单元 70/1/0 + 契约 6/99 红，逐字节还原 → 71/0/0 + 99/99 绿。

### 3.47 坏工具参数可恢复 + 录制器不自伤（R924，2026-11-06）

> 触发：R923 后的非 session 轴审计候选 2（`ValidateToolInput` 坏 schema 放行、runtime 坏参数静默 `{}`）。真机取证比审计更深：坏参数根本到不了 runtime——`FoldStreamDeltas` 先在 `tool_use_end` 用 `ValidateToolCall` 拒绝，主 turn 直接抛 `ERuntimeError: FoldStreamDeltas failed: ToolCall.Input invalid JSON`（`test_phase1` 旧行为实测）。

| 维度 | 三仓真源行为 | code888 R924 前 | R924 后 |
|---|---|---|---|
| 模型参数坏 JSON | **codex**：`parse_arguments` 返回 `FunctionCallError::RespondToModel("failed to parse function arguments: …")`（`codex-rs/core/src/tools/handlers/mod.rs:86-93`），`stream_events_utils.rs:400` 把它写成 function call output 回灌 transcript 并置 `needs_follow_up=true`；**opencode**：`INPUT_FAILURES`（`publish-llm-event.ts:42-57`）把 `tool.input-json` / `tool.input-incomplete` 作为工具失败事件，明确「call was not executed. Reissue …」，`:358-367` 在 flush 时统一失败；**grok**：`arguments: serde_json::Value`（`xai-tool-protocol/src/frames.rs:30`）在帧边界即要求合法 JSON，工具侧 `from_model_json` 失败映射 `ToolError::invalid_arguments`（`xai-grok-tools/src/registry/types.rs:1635-1636`） | fold 硬失败 → 整轮 abort；runtime 的 `{}` 回退不可达 | fold 容忍：`Input={}` + `InputError=arguments are not valid JSON`；runtime 在权限/审批门前回 `tool_input_invalid` 工具错误；turn 继续，模型可重发 |
| 静默空参数执行 | 三家均无：要么工具错误，要么帧解码拒绝 | runtime 解析失败静默换 `{}`（对无 required 的 Exec/PlanExit 会进 Invoke） | 空原文=无参数（`{}`）；非空坏 JSON=具名错误；`PrepareToolInput` 单源，主 turn + subagent 共用 |
| 坏 schema | code888 注册门 `ValidateToolSpec` 已拒 | `ValidateToolInput` 三处 `Exit` 放行（与注册门口径相反） | `tool_schema_invalid`（不可解析 / 根不是 object） |
| 录制/传输边界 | — | `StreamDeltaToJSON` 把坏 `tool_input` 用 `RawJson` 直写，飞行记录 body 变非法 JSON（真机 `session replay --all` 报 `bad_payload`） | 坏原文走 `tool_input_raw` 字符串键；读侧还原；合法值旧形状逐字节兼容 |

**为何选类型化 `InputError` 而不是保留 abort / 静默 `{}` / 保留 marker 键**：
- **拒 abort**：codex/opencode/grok 都把「模型参数坏」当工具级可恢复错误；abort 让用户丢掉整轮且模型无法自我纠正（截断/手误是常见事件，opencode 还区分 `stop reason: length`）。**借**三家的「不执行 + 回灌可读错误 + 让模型重发」。
- **拒静默 `{}`**：会以空参数进 Invoke（无 required 的 Exec/PlanExit 尤其危险），且把「JSON 坏」谎报成 `missing required`。**拒**任何降级执行。
- **拒 marker 键**：即便合法 JSON，也会把内部错误编码进模型可见的 tool_use input，污染上下文；类型化字段只进会话事件，provider 请求只读 `Input`（已规范化 `{}`）。
- **拒持久化坏原文**：`RawJson` 会让 events/录制帧非法；`tool_input_raw` 字符串键是唯一让「录制可回放 + 会话合法 + fold 可重现 InputError」三者同时成立的编码。
- **不声称** exactly-once 或自动重发：只保证「本次不执行、错误可见、会话/录制不损坏」。

**证据落点**：`src/code888.protocol.types.pas`（`InputError` + `TOOL_INPUT_INVALID_JSON_REASON`）、`src/code888.protocol.codec.pas`（`input_error` 编解码 + `tool_input_raw`）、`src/code888.protocol.fold.pas`（坏参数转 InputError）、`src/code888.tools.validate.pas`（`PrepareToolInput` / `tool_schema_invalid`）、`src/code888.runtime.turn.pas` / `runtime.subagent.pas`（权限门前拦截 + 单一参数入口）。门测：`R924 fold bad tool input recoverable`、`R924 tool input error codec`、`R924 stream delta bad input JSON safe`、`R924 validate input bad schema`、`R924 prepare tool input`、`R924 runtime malformed tool input`、`R924 malformed input skips approval`。负控：fold 退回硬失败 → 协议 1 红 + phase1 2 红；bad schema 退回放行 → tools 1 红；去掉审批前拦截 → phase1 `malformed input skips approval` 1 红；逐字节还原全绿。

### 3.48 截断工具调用可恢复（R925，2026-11-06）

> 触发：R924 同轴的第四种坏模型输出——流在 `tool_use_end` 前结束（长参数撞输出上限 / 干净断开），`message_end` 时仍有 open tool。真机 replay 夹具旧行为 `EXIT=1` + `error: turn failed: FoldStreamDeltas failed: ApplyStreamDelta: message_end with open tool_use`，整轮丢失且模型收不到任何工具错误。OpenAI 侧 `FlushOpenToolBuckets` 会补 `tool_use_end`（其不完全 args 由 R924 坏 JSON 路径兜底），Anthropic 侧 `Finish` 不 flush → 必现。

| 维度 | 三仓真源行为 | code888 R925 前 | R925 后 |
|---|---|---|---|
| 参数在 end 前截断 | **opencode**：`INPUT_FAILURES.length` / `.incomplete`（`publish-llm-event.ts:42-57`）明确「not executed … break large payloads … reissue」；`:398-403` `failIncompleteTools` 把未调用工具统一失败；**codex**：不完整 args 落到 `parse_arguments` 失败 → `RespondToModel("failed to parse function arguments: …")`，transcript 回灌且 `needs_follow_up=true`（`stream_events_utils.rs:400`）；**grok**：`arguments: serde_json::Value` 在帧边界要求完整 JSON（`xai-tool-protocol/src/frames.rs:30`），不完整帧在解码层 fail-closed | fold 硬失败 `message_end with open tool_use` → `ERuntimeError` 终止整轮 | fold 合成 `tsPending` part：`Input={}` + `InputError`；`frLength` 专门文面「break large payloads into smaller calls」；runtime 权限门前回 `tool_input_invalid`，turn 继续 |
| 取消/错误终态 | 取消是终态，不伪装成可重试工具错误 | 硬失败 | 仍硬失败（`frCancelled`/`frError`）；仅正常/截断/未知 finish 走可恢复 |
| 会话/录制合法性 | 三家均不持久化半截原始 args | 无 message 可持久化（fold 失败） | `Input={}` 合法 JSON；`expected` 含 `input_error`，`replay --all` 逐字节对账 |
| 权限/审批 | 未执行调用不进入执行门 | 无可执行调用 | `InputError` 在权限/审批/断点前拦截（零人工确认） |

**为何选「合成可恢复调用」而不是其它**：
- **拒静默丢弃 open tool**：会留下无 tool_result 的 dangling tool_use，下一轮 provider 请求结构不完整；opencode 明确把未调用工具统一失败（`failIncompleteTools`）。
- **拒持久化半截 args**：不是合法 JSON，会让 events / 录制 / provider 请求全部不可用（R924 已证 `RawJson` 自伤）；`{}` + `InputError` 是唯一同时满足「会话合法 + 录制可回放 + 模型可纠正」的形态。
- **拒整轮重发**：截断往往发生在长参数上，重发会再次撞上限并浪费 token；opencode/codex 都选择回灌工具错误让模型拆分调用。**借**其「不执行 + 具名 incomplete/length 文面 + 让模型重发」。
- **拒把 cancel/error 也合成**：取消/终止不是模型可纠正的截断，合成会掩盖真实终态；保留硬失败。

**证据落点**：`src/code888.protocol.fold.pas`（`ApplyMessageEnd` 合成 + `frCancelled/frError` 硬门 + `ApplyToolUseStart`/`SyncOpenToolMirror` 清 `InputError`）、`src/code888.protocol.types.pas`（`TOOL_INPUT_INCOMPLETE_REASON` / `TOOL_INPUT_LENGTH_REASON`）、`tests/protocol`（fold 两腿）、`tests/phase1`（runtime 截断腿）。负控：退回硬失败 → 协议 1 红 + phase1 1 红；逐字节还原 80/0/0 + 231/0/0。真机：EXIT=0、events 含 length 文面、`replay --all ok turns=2`、`verify ok=True errors=0 warnings=0`。

### 3.49 飞行记录 body 深检（R926，2026-11-06）

> 触发：`session verify` 的飞行记录面只消费 `FlightRecList`（头），不读 body；真机把录制 body 改成非法 JSON 后 verify 报 `headers_ok` / `ok=true`，而 `session replay --all` 报 `crc_mismatch` / RC=2。五面体检对「头健康、body 坏」假阴性。

| 维度 | 三仓真源行为 | code888 R926 前 | R926 后 |
|---|---|---|---|
| 已持久化记录不可解码 | **codex**：`decode_rollout_line` 对 malformed 行返回 `Err`（`codex-rs/rollout/src/tests.rs:105-108`），resume/load 不得静默当健康；**opencode**：`Session.MessageDecodeError`「Failed to decode message … in session …」（`packages/core/src/session/error.ts:41`）；**grok**：JSONL chat history 跳过不可解析行时具名 warn + 保留 `*.corrupt`（`xai-grok-shell/src/session/storage/jsonl/mod.rs:1075-1095`），并有 `x.ai/session/repair` 损坏历史修复面 | `FlightRecList` 只读头；body CRC/JSON/delta 坏 → `headers_ok` 假阴性 | `FlightRecProbe` 逐条验头 + body CRC + payload/deltas；坏 → error `bad_payload`（detail 具名），verify 退出 2 |
| 崩溃半写 vs 数据损坏 | grok 区分「torn/interleaved append」与坏内容；codex/opencode 对可解码记录有严格 decode | truncated 已是 warn（R911） | 保持 truncated warn（SIGKILL 预期）；body 损坏才 error（与 R909 坏头同级），不误报崩溃半写 |
| 单源 | — | `FlightRecLoad` 有 CRC/ParsePayload，但 verify 不用 | `FlightRecList`（列表）+ `FlightRecProbe`（深检）+ `FlightRecLoad`（载入）共用 `ParseHead`/`CrcHex`/`ParsePayload`，无第二套解析 |

**borrow / reject**：
- **借** codex/opencode 的「不可解码的持久化记录必须显式报错」与 grok 的「torn 与损坏区分处理」：`truncated` 是崩溃预期（warn），body CRC/JSON/delta 损坏是 error。
- **拒**把 body 损坏也降为 warn（会让 `session verify` 继续对 `session replay` 必失败的录制说「健康」）；**拒**在 verify 里新写一套 JSON 解析（复用 `ParsePayload` 单源）。
- **不声称** 自动修复录制 body：R913 明确不自动修 flightrec；verify 只报错，用户可删派生录制或靠 replay/重录。

**证据落点**：`src/code888.session.flightrec.pas`（`FlightRecProbe`）、`src/code888.session.integrity.pas`（`CheckFlightRec` 逐条 probe + `headers_ok` 条件）、`tests/session/test_session.lpr`（`R926 flightrec body integrity`）、`docs/cli/CONTRACT.md` verify 行。负控：移除 probe 调用 → 门测 1 红，还原绿。真机：坏 body verify EXIT=2 + `bad_payload detail=…crc_mismatch`；健康仍 ok；crash matrix RC=0。

### 3.50 内容过滤必须显式失败（R927，2026-11-06）

> 触发：真机 replay 夹具 `message_end(finish_reason=content_filter)` + 一段文本 →
> `analyze` **EXIT=0**、被过滤文本照常打印、状态 `Idle`；带 `ReadFile` 调用时还进入
> 审批/执行轨。Responses 流式把 `response.incomplete` 一律当 `frLength`，
> Anthropic `refusal` 落到 `frUnknown`，两者都与非流 core 解码口径不一致。

| 维度 | 三仓真源行为 | code888 R927 前 | R927 后 |
|---|---|---|---|
| 内容过滤终态 | **opencode**：`publish-llm-event.ts:578-580` 在 `finish=content-filter` 时 `failAssistant(contentFilterError("Provider blocked the response", …))`，SessionError 类型 `provider.content-filter`（`session/to-session-error.ts:100-106`）；**codex**：`content_filter` 作为 incomplete 原因发具名 stream error（`core/tests/suite/client.rs:3760`），并有 `CONTENT_FILTER_GUIDANCE`（`prompts/src/model_messages.rs:57`）与专门重试分支（`responses_retry.rs:68`）；**grok**：`StopReason::ContentFilter` 独立枚举（`xai-grok-sampling-types/src/types.rs:482`），Responses 侧明确「moderation cut maps to ContentFilter, never Length: must not be salvaged/continued by LengthPolicy」（`xai-grok-sampler/src/stream/responses.rs:657-659,1007-1012`），Anthropic `Refusal → ContentFilter`（`stream/messages.rs:424`） | 主 turn 静默成功（EXIT=0/Idle），被过滤正文落会话并执行其中工具调用；Responses 流 `incomplete` 一律 `frLength`；Anthropic `refusal → frUnknown` | 主 turn 记录前抛 `ERuntimeError`（`provider blocked the response (content_filter)`）、状态 `Failed`、正文/工具零落盘零执行；subagent 同判据 → `soFoldError`；Responses 解析 `incomplete_details.reason`（content_filter→frContentFilter，max_output_tokens→frLength）+ `refusal.delta` 累积升级；Anthropic `refusal→frContentFilter` |
| 压缩摘要 | **opencode**：`session/compaction.ts:815-816` 对 `content-filter` 返回 `unusable(contentFilterError("Compaction summary was blocked by the provider", …))`，不采用残文 | `CompactSummarizeOpts` 直接拼接文本；`CompactFinishWithText` 直接记录 assistant | 两处同判据：摘要 False（不写回）、收尾 SetState(Failed)+False（不记录） |
| 流式/非流一致 | 三仓都是同一终态词汇 | Responses/Anthropic 流式与非流 core 解码分叉（非流 core 已正确） | 流式 mapper 对齐 core 非流口径；判据单源 `StreamDeltasContentFiltered` |
| 取消竞态 | 取消是终态 | — | 取消优先：CancelPending 时不谎报内容过滤 |

**borrow / reject**：
- **借** opencode 的「具名失败、消息不再当成功」、codex 的「明确 guidance + 不当作可续写长度」、grok 的「ContentFilter ≠ Length，禁止 LengthPolicy 续写」。三家一致：审核截断不是正常完成。
- **拒** code888 旧行为（静默 `Idle`）：会把被过滤内容当答案交付，还会执行过滤响应里的工具调用。
- **拒**把 `content_filter` 降成 `frLength`：R925 的截断文面会建议「拆小 payload 重发」，正好诱导绕过过滤（grok 注释点名此风险）。
- **不声称**自动重试/改写：内容过滤是策略终态；只保证失败可见、内容不落盘、工具不执行。
- **保留** `frUnknown` 的既有语义：Anthropic `pause_turn` 等未知值不在本轮扩大范围（避免把可续写状态误判失败）。

**证据落点**：`src/code888.protocol.types.pas`（`TURN_CONTENT_FILTER_*` + `StreamDeltasContentFiltered`）、`src/code888.runtime.turn.pas`（记录/执行前失败）、`src/code888.runtime.subagent.pas`（soFoldError）、`src/code888.runtime.compact.pas`（摘要/收尾过滤）、`src/code888.provider.responses.pas`（refusal.delta + incomplete reason）、`src/code888.provider.anthropic.pas`（refusal）。门测：`R927 responses stream filters`、`R927 anthropic refusal stream`、`R927 content filter fails turn`、`R927 k78 content filter`、`R927 compact summary content filter`。负控：runtime 两处退回静默 → 2 红；provider 两处退回 → 2 红；压缩两处退回 → 1 红；逐字节还原全绿。真机：EXIT=1 + 具名错误 + Failed + 零 assistant/零 tool_result；`session verify` 干净。

### 3.51 飞行记录语义对账（R928，2026-11-06）

> 触发：R926 的 `FlightRecProbe` 验了头 + body CRC + JSON + deltas 解析，但不折叠、不比对 `expected`。真机构造「CRC 自洽、body 合法、expected 写错」的录制后，`session verify` 仍 `ok=true`/`headers_ok`，而 `session replay --all` 报 `mismatch at byte 8`——完整性命令对「语法可解析但语义不可回放」的录制假阴性。

| 维度 | 三仓真源行为 | code888 R928 前 | R928 后 |
|---|---|---|---|
| 持久化记录可解码 | **codex**：`decode_rollout_line` 走类型化解码，payload 语义不合法即 `Err`（`rollout/src/tests.rs:105-108`）；**opencode**：`decodeMessageRow` 对每行做 schema 解码（`session/history.ts:207`），不是只看 JSON；**grok**：JSONL 历史按类型反序列化，不可解析行具名 warn + `*.corrupt`（`session/storage/jsonl/mod.rs:1075-1095`） | body 解析通过即判健康；expected/fold 不验 | probe 折叠 deltas 并与 expected 逐字节对账，失败原因与 replay 同词（`fold_failed:*` / `expected_mismatch at byte N`） |
| verify 与 replay 判据 | 一套解码/校验 | `FlightRecVerify` 有 fold/expected，`FlightRecProbe` 没有——同一录制两个结论 | probe 复用 `FoldStreamDeltas`/`MessageToJSON`/`FirstDiff`，verify 与 replay 同判据 |
| 健康/损坏边界 | 语法损坏与语义损坏都不可当健康 | R926 只收语法/CRC | 语法/CRC（R926）+ 语义 expected（R928）双层；truncated 仍 warn |

**borrow / reject**：
- **借**三家「持久化记录必须按类型/语义解码成功才算可载入」：JSON 可解析只是必要非充分。
- **拒**在 verify 里新写一套 fold/比较：直接复用 `FlightRecVerify` 已在用的 `FoldStreamDeltas` + `MessageToJSON` + `FirstDiff`，一套判据两个入口。
- **不声称**自动修复语义不一致录制：verify 只报错退出 2；用户可删派生录制或重录（R913 明确不自动改 flightrec）。

**证据落点**：`src/code888.session.flightrec.pas`（`FlightRecProbe` 语义对账）、`src/code888.session.integrity.pas`（沿用 `flightrec bad_payload` error）、`tests/session/test_session.lpr`（`R928 flightrec expected mismatch`）。负控：移除语义对账 → 门测 1 红，还原绿。真机：verify EXIT=2 + `expected_mismatch at byte 8`，replay 同 `mismatch at byte 8`。

### 3.52 长度截断必须具名失败（R929，2026-11-06）

> 触发：真机 replay 夹具 `text_delta` + `message_end(finish_reason=length)` → `analyze`
> **EXIT=0**、状态 `Preparing/Inferring/Completing/Idle`、stderr 空、`session verify`
> 干净——用户看到半截答案且无任何截断信号。R927 修了内容过滤，长度截断仍被当正常完成。

| 维度 | 三仓真源行为 | code888 R929 前 | R929 后 |
|---|---|---|---|
| text-only `length` 终态 | **codex**：`response.incomplete` 且 reason 不是 `interrupted` 时，除 `content_filter` 外的原因（含 `max_output_tokens`）一律 `ApiError::Stream("Incomplete response returned, reason: …")`（`codex-rs/codex-api/src/sse/responses.rs:427-435`）；**opencode**：`record.finish.finish === "length"` → `Outcome.OutputLimit`（`session/runner/step.ts:280`），续写两次后 `StepFailedError` type `output-limit`（`session/runner/llm.ts:336-365`）；**grok**：`LengthPolicy` 默认 `CompleteToolCalls`，text-only `Length` → `LengthVerdict::Fail`（`MaxTokensTruncation`）（`xai-grok-sampling-types/src/conversation.rs:561-615`） | 静默成功（EXIT=0/Idle），半截正文照常当答案 | 部分正文保留入会话（空响应不留空 assistant），状态 `Failed`，抛 `ERuntimeError(TURN_TRUNCATED_TEXT)`；CLI 退出 1 |
| 带工具调用的 `length` | **grok**：完整参数的工具调用可 salvage（`CompleteToolCalls`），不完整参数 → Fail（`conversation.rs:600-615`）；**codex** 在流层直接报错（不执行） | R925 已把不完整参数合成为可重试工具错误；完整调用照常执行但终态无信号 | 完整/不完整工具调用路径保持 R925（不收回既有恢复能力）；text-only 才走 R929 失败，避免误杀可恢复工具轮 |
| 压缩摘要 | **opencode**：`case "length"` → `unusable({type:"compaction.failed", message:"Compaction summary reached the output token limit"})`（`session/compaction.ts:810-814`） | `CompactSummarizeOpts` 直接拼接文本；`CompactFinishWithText` 直接记录 | 两处同判据 → False / Failed，不把半截摘要写回上下文 |
| 判据单源 | 三家均有一个终态判定点 | 无长度谓词；`StreamDeltasContentFiltered` 自带倒扫 | `StreamDeltasFinalFinish` 单源（最后一次 `message_end`，无则 `frUnknown`）；`StreamDeltasContentFiltered` / `StreamDeltasTruncated` 为具名谓词 |

**borrow / reject**：
- **借** codex 的「任何非 interrupted 的 incomplete 原因都具名失败」、grok 的「text-only Length 默认 Fail、完整工具调用可 salvage」、opencode 的「named output-limit + 压缩摘要长度截断不可用」。
- **拒** code888 旧行为（静默 Idle）：它把被截断的答案交付给用户，且 `session verify`/`replay` 都看不出问题。
- **本轮不借** opencode 的自动续写（synthetic prompt 续写两次）：这是独立的 UX/预算策略，涉及 turn-loop 合成消息与续写上限；先保证不静默成功，续写另行评估（codex 也不续写，grok 默认 Fail）。
- **保留** R925 的不完整工具参数恢复（比 grok 更宽容：合成可重试工具错误让模型拆小重发）；R929 只关闭「无工具调用的静默截断」，不改变 R925 契约。

**证据落点**：`src/code888.protocol.types.pas`（`TURN_TRUNCATED_*` + `StreamDeltasFinalFinish/Truncated`）、`src/code888.runtime.turn.pas`（部分正文保留 + Failed + 具名错误）、`src/code888.runtime.subagent.pas`（text-only → `soFoldError`）、`src/code888.runtime.compact.pas`（摘要/收尾长度截断不可用）。门测：`R929 stream finish classification`、`R929 length truncated text fails turn`、`R929 k78 truncated text`、`R929 compact summary length truncation`、`R929 summarize length truncation`。负控：runtime 主 turn / subagent / compact 三处分别移除判据 → 对应门测红；逐字节还原全绿。真机：text-only length → verify `ok=true`、`replay --all ok turns=1`、analyze EXIT=1 + 具名错误 + Failed + 部分正文保留。

### 3.53 派生录制必须与真源对账（R930，2026-11-06）

> 触发：R926/R928 已验录制自洽（头/body CRC/JSON/deltas/expected），但自洽 ≠ 该会话事实。真机把录制 deltas 与 expected 一起改成另一段自洽正文（重算 bytes/crc32/hcrc32）后，`session verify` 仍 `ok=true` + `headers_ok`，而 `session replay --all --against-session` 报 `durable_mismatch at byte 171`（EXIT=1）。录制是事件真源的派生旁车，却没有与真源对账。

| 维度 | 三仓真源行为 | code888 R930 前 | R930 后 |
|---|---|---|---|
| 权威真源 vs 派生面 | **codex**：rollout 行是唯一真源，`decode_rollout_line` 按类型解码、坏 payload 即 Err（`codex-rs/rollout/src/tests.rs:105-108`）；**opencode**：事件行是唯一真源，projector 把派生投影逐条对账并从真源修剪 stale parts（`packages/core/src/session/projector.ts:302-303` 删除 `existing.slice(content.length)` 的陈旧 ordinal）；**grok**：JSONL chat history 是唯一真源，不可解析行具名 warn + 保留 `*.corrupt`（`session/storage/jsonl/mod.rs:1075-1095`） | `.replay` 录制自成一档：只验自洽，不碰 events 真源；同 id 内容不同也报健康 | 真源重放后把同 id 折叠 JSON 交给录制 probe，逐字节对账；自洽但不同 = **error** `durable_mismatch`；录制不在当前消息窗 = **warn** `not_in_track` |
| 派生残留语义 | **opencode** 投影由真源修剪；**codex/grok** 无独立旁车，不存在 stale 第三态 | 无区分：任何录制都当独立可验对象 | rewind/compaction 后录制仍在 ring 中是合法派生残留 → warn，不失败；同 id 内容不同才是数据说谎 → error（退出 2） |
| 与严格回放入口分工 | 三家均以真源解码失败为硬错 | `replay --against-session` 已严格（not_in_track 也 exit 1），verify 不知道 | verify 做「健康体检 + 残留告警」，`--against-session` 保持严格 CI 门；两者共享 `MessageToJSON` + 首差字节口径 |

**borrow / reject**：
- **借** codex/grok 的「唯一真源 + 解码失败即不可信」、opencode 的「派生投影对账并按真源修剪 stale 行」：录制只能作为真源的派生旁车，不能自证健康。
- **拒** 把 `not_in_track` 直接判 error：rewind/compaction 会合法留下旧录制（派生 ring），判 error 会让正常回滚后的 verify 永远红；warn 可见且不改变 `ok`，严格 CI 走 `replay --against-session`。
- **拒** verify 自动删除/重写 stale 录制：R913 明确飞行记录不自动改写；本刀只报告。也拒用 `R.ErrorCount>0` 推断真源可修（R922 已单源 `EventSourceHasUnrepairable`）。
- **不声称** 三家有同款体检命令：这里是「按真源对账派生缓存」原则的跨仓对齐，不是照搬某个 API。

**证据落点**：`src/code888.session.flightrec.pas`（`FlightRecProbe` 可选 `ACompareJson` 与 `durable_mismatch at byte N`）、`src/code888.session.integrity.pas`（真源 id→JSON、`durable_mismatch` error / `not_in_track` warn、`headers_ok` 抑制）、`tests/session/test_session.lpr`（`R930 durable mismatch` / `R930 not in track`，R926 健康腿改生产折叠同形）。负控：不传真源 → durable 红；关 not_in_track 判据 → orphan 红；还原绿。真机：自洽改文 → verify EXIT=2 + `durable_mismatch at byte 171`，`replay --all` 仍 ok、`--against-session` 同字节失败；orphan → verify EXIT=0 + warn `not_in_track`，`--against-session` exit 1。

### 3.54 FetchUrl 的 SSRF 后验与重定向接管（R931，2026-11-06）

> 触发（真机）：`FetchDnsPostcheckAllows` 有定义、有纯测试，但 `ToolFetchUrl` 生产路从未调用；
> 公网名解析到 10/8/127/169.254 仍会交给传输面。`TCoreHttpFetchTransport.Get` 还用
> `HttpGetString` 自动跟随重定向，目标 host 不复核。补真机门测时又发现胖桥把
> `TToolContext` 当 `TNetCtx` 调（重载 `@` 绑定先声明的窄签名），生产入口的
> allowlist/profile 实际读成空值——不是 SSRF 绕过，而是所有受 allowlist 管理的 fetch
> 被误拒；门测长期只走窄签名，未覆盖生产胖桥。

| 维度 | 三仓真源行为 | code888 R931 前 | R931 后 |
|---|---|---|---|
| 解析后 SSRF | **grok**：`check_ssrf` 解析 host，任一非公网地址即拒；`allow_local` 只放显式回环主机，公名解出回环仍拒（`web_fetch/ssrf.rs:80-160`）；**opencode**：webfetch 每跳重跑权限 `check(next)`（`tool/plugin/webfetch.ts:88-102`）；**codex**：核心无 fetch 工具，私网目的策略在 exec sandbox/proxy 边界（`exec-server/process_sandbox.rs:132`、`runtime_options.rs:62-64`） | 纯函数在，生产路未接线；字面量内网可拒，具名公网名解析到内网不拒 | 工具入口在传输前解析并后验，字面量快拒、解析失败/空结果/任一非公网 IP 一律拒，传输零调用；无 `allow_local` 通路，显式回环也拒 |
| 重定向 | **grok**：禁用自动跟随，手工循环，同 host 才继续，每跳先 `check_ssrf`；跨 host 返回 `CrossHostRedirect`（`web_fetch/client.rs:358-440`）；**opencode**：`redirect: "manual"` 手工循环，每跳先跑权限 `check(next)`，最多 10 跳（`webfetch.ts:75-105`） | core HTTP 自动跟随，目标 host 不经门/解析后验；allowlist/SSRF 实际只保护首跳 | `WithMaxRedirects(10)` + `WithRedirectPolicy`：精确同 host、拒绝 https→http 降级、每跳重跑 DNS 后验；跨 host/降级/预算耗尽一律 `rdStop`，3xx 由 `HttpEnsureSuccess` 具名失败 |
| 入口类型安全 | 三仓均为单一入口签名，无重载互转 | `RegisterFatBridge(TOOL_FETCHURL, TToolInvoke(@ToolFetchUrl))` 在重载间误绑，`TToolContext` 内存按 `TNetCtx` 读，裁决面为空 | `AssembleFetchToolCtx` 显式 `NetCtxFromToolCtx` 后调用 `ToolFetchUrl(TNetCtx)`；胖桥只存适配器 |
| 失败语义 | grok/opencode 均具名拒绝 | SSRF 后验缺席时请求照发；胖桥空 allowlist 报误导性的 `empty allowlist` | 拒绝具名（`non-public address` / `could not be resolved` / 3xx 状态失败），传输零调用可断言 |

**borrow / reject**：
- **借** grok 的「同 host 手工重定向 + 每跳 SSRF」与 opencode 的「`redirect: manual` + 每跳权限复核」；本仓取两者交集且更严：跨 host 不自动跟随（opencode 会复核后跨 host 跟随，grok 返回跨 host 结果，code888 直接 3xx 失败，交调用方重新发起新请求）。
- **借** grok 的「`allow_local` 只放显式回环、公名解出回环仍拒」形状，但**本轮不接 `allow_local` 配置**：没有显式产品配置前一律 fail-closed，避免模型输入翻转本地访问。
- **拒** 把代理/CDN 重定向当透明跟随：allowlist 是 host 级策略，自动跨 host 会把请求带到未授权主机。
- **拒** 在本单元自写 DNS/套接字（core facade 单源）；解析用 `nextpas.core.net.NetResolveAll`。
- **明确边界**：DNS 后验与真实连接各解析一次，是部分 TOCTOU 缓解，不声称 pin IP 连接；与 grok 文档自述一致。

**证据落点**：`src/code888.tools.fetch.pas`（`SetFetchResolver` / `DefaultFetchResolve` / `FetchHostDnsAllows` / `FetchRedirectPolicy` / 传输重定向接线）、`src/code888.tools.assemble.pas`（`AssembleFetchToolCtx`）、`tests/tools/test_tools.lpr`（R931 三门 + R753 文面单源）。负控：移除入口后验 → DNS 腿红；移除策略后验 → 重定向 DNS 腿红；恢复重载直转 → 胖桥腿红；逐字节还原绿。真机：`https://10.0.0.5/secret` 在 workspace allowlist 命中后仍以 `endpoint resolves to a non-public address (SSRF guard)` 拒绝，工具结果具名、`session verify ok=true`。

### 3.55 策略判定必须与传输共用 URL 解析语义（R932，2026-11-06）

> 触发：code888 的 permission 用一手写 `NetEndpointFromInput` 判 allowlist，而传输面
> 用 `nextpas.core.http.base.TUrl.Parse` 构造请求。两者对 userinfo/端口的顺序不同：
> `https://allowed.com:443@evil.com/` 被策略判成 host=`allowed.com`，传输按 RFC 3986
> 把 `allowed.com:443` 当 userinfo 连到 `evil.com`——allowlist 与 R931 DNS 后验同时被
> 借道。反向还有 `https://user:123@allowed.com/` 把 host 判成 `user`（合法 URL 被误拒），
> 以及 `https://[2001:db8::1]/` 的冒号被当端口分隔（IPv6 整体不可用）。

| 维度 | 三仓真源行为 | code888 R932 前 | R932 后 |
|---|---|---|---|
| 策略与传输的 URL 解析 | **opencode**：`new URL(input.url)` 做 http(s) 断言与权限 `permission.assert`，重定向也用 `new URL(location, url)` 后再 `check(next)`——策略与 `HttpClientRequest` 共用 WHATWG `URL`（`tool/plugin/webfetch.ts:141-175`、`:88-102`）；**grok**：`url::Url::parse` 解析后取 `host_str()` 做 SSRF/同 host（`web_fetch/client.rs:297`、`:333`、`:447`），reqwest 用同一 `Url`；**codex**：API 侧统一 `url::Url::parse`（`codex-api/src/endpoint/models.rs:57`），没有策略侧自写 authority 拆分 | 策略手写 `NetEndpointFromInput`，传输用 core `TUrl.Parse`：userinfo/端口顺序不同 → 解析差异可把请求带到 allowlist 外主机 | `NetEndpointFromInput` 按 RFC 3986 重写：显式 scheme、authority 到首个 `/? #`、最后 `@` 剥 userinfo、再拆 host:port、IPv6 方括号、端口 0..65535；与 core 解析逐步同形 |
| 漂移防护 | 三家共享一个解析器，结构上无漂移 | 两套解析器，无对账 | 门测 `R932 parser matches transport` 对 `TUrl.Parse` 逐 URL 对账 host/scheme/port；任一侧漂移即红（permission 不 `uses` core.http，模块边界保持不变） |
| IPv6 条目 | 三家按标准 URL 语义处理 `[addr]` | `[2001:db8::1]` 被拆成 host=`[`，条目永不命中 | `[addr]` / `[addr]:port` / 裸 `addr`（仅 host）三形支持 |

**borrow / reject**：
- **借** opencode/grok/codex 的「策略与传输共用同一 URL 解析器/同一 host 取值」原则。
- **拒** 为修此洞让 permission `uses nextpas.core.http*`：permission 是纯策略单元，`check-modules` 的出站白名单也不允许；改为 RFC 等价纯实现 + 与 core 解析的 parity 门测，既保持依赖方向又把漂移变成红灯。
- **拒** 继续用「先拆端口再剥 userinfo」的启发式：userinfo 可含数字端口，任何基于字符形状的拆法都会与 RFC 解析分叉。
- **不声称** 这是完整的 URL 规范化（IDN/百分号解码不在本轮）；策略只看同一解析器给出的 host，未规范化导致的拒绝是 over-block，不放行。

**证据落点**：`src/code888.workspace.permission.pas`（`NetUrlTextFromInput` / RFC 3986 `NetEndpointFromInput` / IPv6-aware `NetEndpointMatchesEntry`）、`tests/workspace/permission/test_permission.lpr`（`R932 net authority parser` + `R932 parser matches transport`）。负控：首 `@` 拆分 → 两腿红；关闭 IPv6 条目分支 → authority 腿红；端口 0 呈现漂移 → parity 腿红；逐字节还原绿。真机形态：allowlist `allowed.com` 下 `https://allowed.com:443@evil.com/x` 现由 `FetchUrlAllowed` 直接拒绝（策略即传输同一 host）。

### 3.56 外发脱敏的模式覆盖与测试临时目录唯一性（R933/R934，2026-11-07）

> 触发一（R933）：`shared.redact` 只认「密钥键名 + 值」、Bearer、PEM。工具结果/
> 提示词里裸出现的 `sk-proj-...`、`xai-...`、`AKIA...`、`ghp_...`、`glpat-...`、
> `xoxb-...`、`AIza...`、裸 `eyJ...` JWT，以及 `https://user:pass@host` /
> `?access_token=...` 会原样进入 `session export` 分享文档。
> 触发二（R934，全量门真阻塞）：`test_session` 全量报 `ckpt fts missing rebuilds`
> `expected 1 / actual 2`（再跑 `actual 3`）。查现场：`GetTempDir` 下 8301 个
> `code888-ck*` 残留，每个 tag 恰好 292 个同批目录；两个碰撞目录的
> `checkpoints.json` 有 2 / 3 个 `release notes`。根因是 `CkTempHome` 等
> 170+ 处 `IntToStr(Random(1000000))` 命名临时 HOME，残留目录从不清理。
> **R941 复核修正**：R934 当时把根因归为「`Randomize` 秒级种子导致同秒多进程序列相同」，
> 该归因不准确——实测 5 次连跑 `test_checkpoint_wire` 每次 5 个新目录零同名，
> 且 `fts-miss` 323 个旧格式目录名后缀 323 个唯一、零重复。真因是**随机空间只有
> 100 万 + 残留目录从不清理**：累计运行次数上升后按生日悖论迟早复用同名
> （1000 次采样碰撞概率 39%、2000 次 86%），同一目录在不同时间点累积状态
> （实测两目录各有 2/3 个 checkpoint，其中一个两次相隔 13 小时）。R934 的
> PID+tick+seq 修复方向正确、flaky 确实消除，但归因措辞以此为准。

| 维度 | 三仓真源行为 | code888 修复前 | 修复后 |
|---|---|---|---|
| 脱敏模式覆盖 | **grok** `xai-grok-secrets/sanitizer.rs`：10 组 `LazyLock<Regex>`（vendor `sk[-_]`/`xai-` 20+、AWS `AKIA`/`ASIA`+16、GitHub `gh[opusr]_`/`github_pat_` 20+、GitLab/Slack 10+、Google `AIza`+35、PEM、Bearer、裸 JWT 三段、URL、secret-assignment 8+），`SENSITIVE_QUERY_PARAMS` 16 键，`redact_urls_in` 用 `url::Url::parse` 整段改写，`\b` 锚防 `task-`/`disk-`/`risk-` 误杀 | 仅 secret 键 + Bearer + PEM；裸 token / JWT / URL 凭据全漏 | R933 对齐 10 组等价阈值 + 词边界 + URL 整段优先（userinfo 标、敏感查询参数标值、benign 保留、恒保 JSON 合法）；secret-assignment 版本后缀归一是本仓超集 |
| URL 脱敏形态 | **grok** `URL_REGEX=https?://[^\s"'<>(){}\[\],;`]+` 排除尾标点，`redact_url` 改 userinfo/password + 敏感 query；**opencode** `session/transfer.ts` 不做文本扫描，按 part 字段 `redact(kind,id,value)` 打标 `[redacted:kind:id]`；**codex** `attachment-store` 仅 Debug `fmt` 层 `<redacted>` | 行级扫描把 `&` 当值一部分的风险（旧 secret 键面）；URL 完全不处理 | URL 优先整段处理并跳段，避免通用 key 扫描跨 `&` 吞值；保留 host/path/片段/benign query |
| 测试临时目录 | **codex** `tempfile::TempDir::new()`（`user_shell_cmd.rs:50`、`tool_lifecycle.rs:512`）；**grok** `tempfile::tempdir()`（`web_fetch/overflow.rs:335+`）；**opencode** 用 `mkdtemp`/唯一 id 的临时 fixture——每次运行唯一新目录，不会跨进程复用同名残留 | `Random(1000000)` 百万空间 + 残留不清理，累计按生日悖论复用同名 → checkpoint 累积、全量 flaky（R941 修正归因） | R934 单源 `TempHomeSuffix()`：PID + `GetTickCount64` + 进程内单调 `GTempSeq`，三因子唯一；`R934 temp home unique per call` 门测钉住（两次调用路径不同 + 携带 PID + fresh HOME） |

**borrow / reject**：
- **借** grok 的模式阈值、`\b` 词边界、敏感查询参数名单、URL 整段改写顺序；**本仓实现不用正则引擎**（core 无正则 facade 供本单元），用等长扫描 + 词边界纯函数，阈值逐一对齐，词边界与长度门由 `prefix lookalikes kept` 负控钉死。
- **借** opencode/grok/codex 的「每次运行唯一临时目录」原则；**拒** 继续用 `Random` 命名 + 依赖 `Randomize` 时间种子。
- **拒** 把脱敏做成 part-schema 耦合（opencode 形态）：本仓行级文本脱敏不跟踪 part 类型，保持 `events.jsonl` 任意内容都能兜底。
- **拒** 让 `shared.redact` `uses` core.http 或 core.regex：保持纯策略/纯文本边界与 `check-modules` 出站白名单不变。
- **不声称** 覆盖所有厂商前缀（如 Stripe `sk_live_` 已被 `sk_`+20 覆盖，但新厂商需按 grok 表增量登记）；也不声称拦截 URL 路径中的密钥（仅 userinfo + 敏感 query），路径泄露需调用方另行约束。

**证据落点**：`src/code888.shared.redact.pas`（`TryVendorTokenAt` / `TryRedactUrlAt` / `RedactQuery` / URL 优先跳段 / vendor 扫描接线）、`tests/session/test_session.lpr`（`R933 redact vendor keys and urls`、`R933 export redacts vendor+url`、`R934 temp home unique per call` + 122 处临时 HOME 命名收敛）。R933 负控：关 vendor 扫描 → openai 腿红；关 URL 块 → url password 腿红；删词边界 → `prefix lookalikes kept` 红；跳过 `RedactQuery` → `access_token gone` 红；关 vendor 扫描 → export 端到端腿 `vendor key absent` 红；逐字节还原绿。R934 失败优先：旧命名 + guard → `path carries pid` 红；负控去 PID / 去单调计数分别红；逐字节还原绿；`fts-miss` 腿连续 5 次 + 全量连续 3 次 **251/0/0**，旧格式 292 个残留目录不再被复用。

### 3.57 URL 脱敏的 IPv6 authority 边界（R935，2026-11-07）

> 触发：R933 让 `SanitizeText` 对 URL 整段优先处理，但 `UrlEndAt` 把 `[`/`]`
> 一律当 URL 终止符（沿用 grok `URL_REGEX` 的边界）。对 IPv6 字面量 URL
> `https://[2001:db8::1]/x?state=...` 会在 `[` 处截断到只剩 `https://`，
> 回退通用 secret 键扫描。实测 `IsSensitiveQueryKey`（17 键）与 `IsSecretKey`
> （24 词干）的差集 10 键——`state` / `code` / `id_token` / `assertion` /
> `auth` / `key` / `session_id` / `subject_token` / `code_verifier` /
> `requested_token`——只在 URL 专用名单里，通用扫描不认，因此原样进导出文档。
> 门测 `R935 redact ipv6 url query` 首红 `ipv6 url state gone`。

| 维度 | 三仓真源行为 | code888 R935 前 | R935 后 |
|---|---|---|---|
| URL 匹配边界 | **grok** `sanitizer.rs:73` `URL_REGEX = https?://[^\s"'<>(){}\[\],;`]+` 明确排除 `[`/`]`，IPv6 字面量在 `[` 处截断；其 `redact_url` 再用 `url::Url::parse` 结构化清空 userinfo/fragment + 按名单标值——**结构化解析本身支持 IPv6，切断发生在正则层** | `UrlEndAt` 同样把 `[`/`]` 当边界，且无二次结构化解析，截断后直接回退 | `UrlEndAt` 对 authority 段内的方括号感知：`://` **之后**到首个 `/ ? #` 之前，`[` 开启、配对 `]` 关闭；段外方括号仍是边界；畸形未闭合（遇空白/引号/反斜杠）退出方括号模式 fail-closed，不吞 JSON 结构。`TryRedactUrlAt` 已能解析 `[addr]` authority（R932 同形），无需第二套解析 |
| 结构化 URL 脱敏 | **codex** `sanitized_websocket_url`（`tui/status/remote_connection.rs:162`）用 `Url::parse` 清空 userinfo/query/fragment；`SanitizedGitUrl`（`protocol/src/sanitized_git_url.rs:57+`）**显式处理 IPv6 方括号**（注释："gix mistakes an IPv6 address's first colon for the SCP path separator when a username comes before the bracketed host"，用 `strip_prefix('[')` + `split_once("]:")` 重建 `ssh://user@[host]/`）——结构化解析天然认 `[addr]` | 无结构化层，纯文本扫描 | 保持纯文本单源（不 `uses` core.http），但把 authority 方括号语义补齐到与结构化解析同形；这是**超越 grok 正则边界**的一刀 |
| 按 part 打标 | **opencode** `session/transfer.ts:208-216` `redact(kind,id,value)` 对整个字段打标，不做 URL 文本扫描，无此边界 | 行级文本脱敏，不跟踪 part 类型 | 不变（拒 part-schema 耦合，保持 `events.jsonl` 任意内容兜底） |

**borrow / reject**：
- **借** codex 结构化解析的「IPv6 方括号属 authority」语义与 grok 的模式覆盖；**修** grok 正则把 `[]` 无差别排除导致的 IPv6 截断。
- **拒** 为补此洞引入 `core.http` 的 `TUrl.Parse`（`shared.redact` 是纯文本底座，`check-modules` 出站白名单不放行）；改为单源 `UrlEndAt` 内的 authority 方括号状态机，与 `TryRedactUrlAt` 已有 `[addr]` 解析同形。
- **拒** 把 `[`/`]` 全局从边界集合移除：Markdown 链接（方括号标题 + 圆括号目标）、JSON 数组、孤立尾括号必须仍是终止符；只有 authority 段内的配对方括号才豁免。
- **不声称** 覆盖 URL 路径内密钥或百分号编码键值；本轮只保证 authority/userinfo/query 三段与结构化解析同形。

**证据落点**：`src/code888.shared.redact.pas`（`UrlEndAt` authority 方括号状态机：从 `SchemeEnd+1` 起扫、配对 `]`、畸形退出）、`tests/session/test_session.lpr`（`R935 redact ipv6 url query`：4 个差集键 + userinfo + JSON 行形 + 普通 URL/Markdown 正控 + 畸形未闭合不吞 JSON 结构）。负控：① 关方括号感知 → `ipv6 url state gone` 红；② authority 扫描退回 `AStart`（`://` 斜杠误关 authority）→ 同腿红；③ 去掉畸形 fail-closed 分支 → `malformed ipv6 keeps JSON valid` 红；逐字节还原绿。实现首版因 authority 起点含 `://` 自身斜杠失效（探针 `DBGURL J=13 raw=[https://]`），修正起点后 `J` 吃到完整 URL、`N=2`、`state`/`code` 标而 `user=bob`/IPv6 host/fragment 保留。

### 3.58 状态行命令输出/错误面的到货消毒必须双面（R936，2026-11-07）

> 触发：审计 `tui.statusproc` 的 `SanitizeText` 消费面，发现 K107 只覆盖
> `FinishRun(AText, AErr)` 的 `AText`：`FPendText := SanitizeText(AText, N)`
> 但 `FPendErr := AErr` 原样落地；`AbsorbLocked` 首败时把
> `'cmd_err=' + FPendErr` 直接画到 `FDisplay`（TUI 状态行，会进终端/截图/
> 日志采集）。生产 `StatusCmdExecute` 的 `AErr` 多为固定文本
> （`StatusExitText`/`StatusTimedOutText`），但注入式 `LExec` 与公开执行面
> 可传任意含凭据的 stderr/`E`。门测 `R936 finish run redacts error` 首红
> `stderr url credentials redacted`。

| 维度 | 三仓真源行为 | code888 R936 前 | R936 后 |
|---|---|---|---|
| 命令输出脱敏 | **grok** `xai-grok-pager/src/plugin_cmd.rs:771/786` 把 `out.stderr` 原样 `bail!("... {}", String::from_utf8_lossy(&out.stderr))` 进错误面，无消毒；其 `xai-grok-secrets/sanitizer.rs` 是导出/JSON 面，**未在命令输出面复用** | K107 只脱敏 `AText`（首行 stdout），错误面 `AErr` 不脱敏 | `FinishRun` 对 `AText` 与 `AErr` 双字段同门 `SanitizeText`；所有进入 `FDisplay` 的文本都过同一门 |
| 状态行形态 | **opencode** `packages/core/src` 无 statusline 命令输出文本扫描；**codex** `tui/src/status/tests.rs:188` 的 `sanitize_directory` 只替换**测试快照**里的目录路径，不是产品脱敏 | 输出面已有到货消毒（K107，比三仓严） | 保持行级文本脱敏不跟踪 part/字段语义，但把「到货」定义为两个字段，不赌上游干净 |
| 单源 | 三仓均无统一「外发命令输出消毒门」 | `shared.redact` 已是 `session.export` / `permission` / `statusproc` 三方单源，但 statusproc 只用了半个面 | 复用同一 `SanitizeText`，零新扫描器、零新依赖边、零新执行路径 |

**borrow / reject**：
- **借** 本仓 K107 的「入库前到货消毒」原则（三仓里更严的一面），把它补齐到错误字段；**拒** 学 grok 把 stderr 原样拼进错误面。
- **拒** 以「生产 `AErr` 目前只有固定文本」为由跳过：`FDisplay` 是外发面，`LExec` 注入点与 `StatusCmdExecute` 公开面都可能带用户数据，defense-in-depth 要求两个字段同门。
- **拒** 新增第二个脱敏函数或状态机：两次 `SanitizeText` 调用共用同一纯函数与同一标记，计数各独立但不参与判定。
- **不声称** 拦截 ANSI 转义注入（`StatusStripEscapes` 只作用于 `AText` 首行，错误面不在本轮范围）；本轮只保证凭据不因 `AErr` 泄露。

**证据落点**：`src/code888.tui.statusproc.pas`（`TStatusCmdRunner.FinishRun`）、`tests/tui/test_statusproc.lpr`（`R936 finish run redacts error`：首败落地 + `cmd_err=` 样式保留 + URL 凭据/secret 零出现 + marker）。负控：① 恢复 `FPendErr := AErr` → R936 腿红；② 移除 `AText` 脱敏 → 既有 K107 腿红（证明两半各自被钉住）；逐字节还原 `test_statusproc` **27/0/0**。

### 3.59 脱敏扫描的热路径预筛（R937，2026-11-08）

> 触发（实测，非推测）：R933 在 `SanitizeText` 主循环每个未跳过字符调用
> `TryVendorTokenAt`（内部无条件 `Copy(S,APos,11)` 分配 11 字节前缀），
> 每个 `IsWordChar` 词调用 `IsSecretKey(Copy(Slow,I,J-I))`（再分配词串 +
> `StripSecretVersionSuffix`）。落 `benchmarks/shared/bench_redact.lpr`
> （core.bench 单源、1.3MB 与活会话同形 JSON 语料）实测干净文本
> **149ms**、活会话 11MB 量级约 1.3s 纯扫描开销。R933/R935/R936 只验证
> 正确性，未量测它引入的分配放大。

| 维度 | 三仓真源行为 | code888 R937 前 | R937 后 |
|---|---|---|---|
| 预筛架构 | **grok** `sanitizer.rs:76-100` 用 `RegexSet MATCH_ANY.is_match(input)` 做**整串级**预筛：10 组模式无一可能命中即 `Cow::Borrowed(input)` 零分配返回；命中后才逐组 `replace_all`。先便宜排除、再做重活 | 逐字符扫描，无预筛；每个字符/词都分配临时串 | 三处**词首快门**：vendor 前缀首字母 `s/x/A/g/e`、secret-key 词干首字母 `a/c/p/r/s/t/x`、Bearer `b`；集合外直接短路。与 grok 的「先便宜排除」同思想，但粒度是单字符而非整串（本仓无正则引擎、且必须逐行做 JSON 安全替换） |
| 依赖纪律 | grok 依赖 `regex` crate（RegexSet 编译期缓存）；**codex** 与 **opencode** 均无文本脱敏热路径（前者只结构化 URL 脱敏、后者按 part 字段打标） | `shared.redact` 不 `uses` core.http/core.regex（模块边界），纯扫描 | 不变：零新依赖边、零新公开 API，快门只是主循环内的 `case`/`in` 判定 |
| 回归证据 | grok 以单测钉模式形状、无吞吐门 | 无 bench，只有正确性门测 | `make bench-redact` 落仓库（core.bench `BENCHSTAT` 出口 + 终态完整性门：干净语料零脱敏且逐字节相同）；关两处主快门 A/B：clean **149.6ms→421.5ms**、mixed **150.1ms→425.1ms**（2.8x）。`R937 vendor prefix gate equivalence` 用 12 条前缀 + 7 个词首 + 版本后缀 + Bearer 钉住结果等价：漏 `a` 红 `a initial key redacted`、漏 `e` 红 JWT `case 11`。 |

**borrow / reject**：
- **借** grok `MATCH_ANY` 的「先便宜排除、再做重活」原则；**拒** 引入 `regex` crate/整串 RegexSet——本单元是纯文本底座，`check-modules` 出站白名单不放行，且行级替换必须保持 JSON 合法，整串预筛无法替代逐字符推进。
- **拒** 为测试扩公开 API（导出首字母集合/函数）：改用**行为等价门测**（漏字母即红）+ **可复现 bench**（core.bench 单源，不手写计时器）双证据，接口面不变。
- **拒** 过度优化：Bearer `b` 快门 A/B 仅 ~4ms（噪声边缘，方向一致且零风险），如实标注收益而不夸大；`Lowercase(S)` 全量小写副本与 `B.AppendChar` 是固定成本，不在本轮动。
- **不声称** 这改变任何脱敏结果：R933/R935/R936 全部语料与既有 7 条 sanitize 腿逐字节等价，`test_session` 253/0/0、`test_statusproc` 27/0/0。

**证据落点**：`src/code888.shared.redact.pas`（三处词首快门）、`benchmarks/shared/bench_redact.lpr` + `Makefile` `bench-redact` 目标、`tests/session/test_session.lpr`（`R937 vendor prefix gate equivalence`）。负控：关 vendor+secret-key 快门 → bench 2.8x 退化；快门漏 `a`/漏 `e` → 门测分别红；逐字节还原绿。

### 3.60 「合法但不脱敏」的门测覆盖缺口（R940，2026-11-08）

> 触发（真机探针，非推测）：R935 让 `UrlEndAt` 对 authority 内的 IPv6
> 方括号感知，并给畸形未闭合 `InBracket` 加了 fail-closed 退出分支；但
> `R935 redact ipv6 url query` 对畸形 case 只断言 `TryJsonParse(Out, Doc)`
> **合法**，未断言秘密零出现。用 `r940probe` 实测当前实现其实脱敏正确
> （`https://[2001:db8::1?state=STE` → `state=[redacted]`、n=1、benign 保留），
> 但这是「实现碰巧更强、门测没钉住」——若未来有人把 fail-closed 改成
> 「保 JSON 结构但不脱敏」，原门测不会红。属**测试完整性**缺口，不是
> 生产漏洞；本刀只补门，不改生产代码。

| 维度 | 三仓真源行为 | code888 R940 前 | R940 后 |
|---|---|---|---|
| 畸形 URL 边界 | **grok** `sanitizer.rs:73` `URL_REGEX` 把 `[`/`]` 一律排除，畸形 `[` 在字符类处直接截断（不会吞并后续 JSON），随后 `url::Url::parse` 失败即原样返回；**codex** 结构化 `Url::parse` 对畸形输入返 `Err` 直接不脱敏；**opencode** 按 part 字段打标，无 URL 文本扫描 | `UrlEndAt` 已修（R935）且实现正确，但门测只钉「JSON 合法」这一面 | `R940 malformed ipv6 query redacted` **独立腿**钉住双面：`TryJsonParse` 合法 + `STE`/`CDE` 零出现 + marker + benign/尾文本保留；正控闭合方括号仍按 R935 |
| 负控粒度 | 三仓以单测钉模式形状，无「保结构但泄密」专用反例 | 畸形断言寄生在 R935 腿里，FPC 按断言顺序停，负控总先红在第一条正常 URL 腿，畸形断言从未被独立验证 | 拆成独立 `T.Test`；NC-A（从 URL 名单移除 `state`、保 JSON 只泄密）→ 红 `R940 malformed state gone`；NC-B（畸形分支改成吞并、破坏结构）→ 红 `R940 malformed keeps JSON valid`；逐字节还原绿 |

**borrow / reject**：
- **借** grok「畸形输入不吞并结构」的 fail-closed 形状（R935 已实现）；**拒** 把「保 JSON 合法」当脱敏成功的充分证据——合法但泄密是外发面最隐蔽的失败。
- **拒** 把断言继续寄生在 R935 腿里：框架按序停会让后置断言永不被负控覆盖，独立腿是「可回归」的前提。
- **不声称** 修了生产漏洞：`r940probe` 与 session 全量都证明当前 `SanitizeText` 行为正确，本刀只把既有正确行为钉成门。

**证据落点**：`tests/session/test_session.lpr`（`R940 malformed ipv6 query redacted`，新增独立腿 + 注册）；生产代码零改动。负控 NC-A / NC-B 各精确红一条、还原绿；`test_session` **254/0/0**（+1）。

### 3.61 测试临时目录收敛到 core 原子单源（R941，2026-11-08）

> 触发：R934 只修了 `tests/session/test_session.lpr`，全仓静态扫描发现
> **9 个测试文件仍有 42 处** `IntToStr(Random(1000000))` /
> `IntToStr(Integer(GetTickCount64 mod 1000000))` 命名的临时 HOME
> （`tests/phase1`、`tests/runtime`、`tests/tui` 各文件 + `test_session.lpr`
> 漏网的 `FRDir`）。`code888-ckwire-*` 已有 355 个残留目录。
> 同轮复核还**修正了 R934 的错误归因**：实测 5 次连跑
> `test_checkpoint_wire` 每次 5 个新目录零同名、`fts-miss` 323 个旧格式目录
> 后缀 323 个唯一零重复，故非「`Randomize` 秒级种子同秒多进程序列相同」；
> 真因是百万随机空间 + 残留不清理，累计按生日悖论复用（1000 次 39%、
> 2000 次 86%），同一目录在不同时间点累积状态（实测两目录各 2/3 个
> checkpoint，其中一对相隔 13 小时）。R934 修复方向正确，文档归因以此为准。

| 维度 | 三仓真源行为 | code888 R941 前 | R941 后 |
|---|---|---|---|
| 临时目录创建 | **codex** `tempfile::TempDir::new()`（`user_shell_cmd.rs:50`）、**grok** `tempfile::tempdir()`（`web_fetch/overflow.rs:335/369`）、**opencode** `mkdtemp`/唯一 id 临时 fixture——OS 熵随机名 + 原子创建、每次唯一 | 手写 `PathJoin2(GetTempDir, tag + Random(1000000))`：百万空间、非原子、残留不清理；R934 仅 `test_session.lpr` 换成手工 PID+tick+seq | 全仓收敛到 core `nextpas.core.fs.TempDir('', '<tag>-')` 单源：`TempUniqueToken` = `platform_random_bytes(8)` → 16 hex（64 bit OS 熵，随机源失败 fail-closed），`FsTempDir` 用 `platform_file_mkdir` **O_EXCL 原子创建 + 32 次重采样**；本仓 `test_terminal`/`test_worktree`/`test_git` 早有此惯例 |
| 架构 | 三仓各用语言/库单源，不在测试内复制命名逻辑 | 每文件自拼路径 + 各自 `Randomize`，R934 又引入第二个手工 helper（`TempHomeSuffix`） | 42 处替换成同一个 core facade 调用；`scripts/check-test-tempdir.sh` 静态门（剥注释后逐行点名）接 `test-inner` + `check` 依赖链，杜绝复发；`TempHomeSuffix()` 保留（已被 R934 门测钉住且非随机，不动） |
| 归因纪律 | — | R934 文档写「秒级种子」 | 用真机统计否证旧归因并改文档，不把未经证实的因果写进台账 |

**borrow / reject**：
- **借** codex/grok `tempfile` 的「OS 熵 + 原子创建」语义，用 core 已有的 `TempDir` 落地（不新造 helper、不引新依赖边）。
- **拒** 把 R934 的手工 `TempHomeSuffix()` 复制到其余 9 个文件（每个 program 各一份 = 第二套实现）；**拒** 继续用 `Random`/`GetTickCount64 mod` 之类有限空间命名。
- **拒** 为「统一」去改已被 R934 门测钉住的 `TempHomeSuffix()`：它带 PID+tick+seq，非随机、等价安全，改它属游离重构；静态门的禁形只针对 `Random(` / `GetTickCount64 mod`，不误伤它。
- **不声称** 修了生产漏洞：这纯是测试隔离基础设施；`TempDir` 会先创建目录，原代码后续的 `MkdirAll` / `if Exists then RemoveAll` 幂等无害（逐个编译 + 全量跑通已证）。

**范围边界**：静态门只禁两类「跨运行随机 HOME 根」；全仓另有 67 处 `IntToStr(GetTickCount64 mod <N>)`（无 `Integer()` 包装）是 `CfgBase()`/`TestTmpRoot()` 固定基目录下的子目录，影响面不同，登记为 R942 按真机证据另刀裁决，不在本轮虚报覆盖。主复合门 POST 首轮 `POST_RC=2` 曾疑似残留串扰，真机否证（1252 个 daemon 残留零重名、`test_daemon` 单跑 85/0/0、POST 隔离重跑 RC=0/14 套件），属既有负载 flaky、与 R941 无关。

**证据落点**：`scripts/check-test-tempdir.sh`（新门，注释写明边界）+ `Makefile`（`check-test-tempdir` 目标 + `test-inner`/`check` 依赖 + `.PHONY`）、9 个 `tests/**/*.lpr`（42 处替换）。失败优先：新门实现前 **RED_RC=1** 点名 8 文件；替换后 `GATE_RC=0`、两类禁形残留 0。负控：恢复一行 `Random(1000000)` → 门精确点名文件+行红，还原绿。8 个受影响二进制全部编译通过（`BUILD_RC=0`），`test_session` **254/0/0**、`test_phase1` **235/0/0**、`test_checkpoint_wire` **7/0/0**、`test_journal` **19/0/0**、`test_loop` **128/0/0**、`test_tui_session` **240/0/0**、`roster_probe`/`fork_picker_probe` 编译通过。

### 3.62 MCP tools/list 的非对象 inputSchema 必须 fail-closed（R942，2026-11-08，跨仓反哺）

> 触发（登记多轮、本轮核真源码后落地）：core `nextpas.core.agent.tools.mcp.pas`
> `ParseToolsList` 只在 `V.IsObject` 时赋 `InputSchemaJson`，其余形态
> （串/数组/null/数/布尔）静默留空——而 `TMcpToolDef.InputSchemaJson` 的空
> 语义恰是「无 schema 约束」。code888 `tools.mcp.wire.pas:409` 只透传
> `LDefs[I]`，区分在到达任何策略层之前就丢失：一个本该受限的远端工具会被
> 当作无约束注册（fail-open）。

| 维度 | 三仓真源行为 | 修复前 | R942 后 |
|---|---|---|---|
| 远端 schema 类型门 | **codex** `codex-rs/tui/src/dynamic_tools_mcp.rs:279` `serde_json::from_value::<JsonObject>(function.input_schema).map_err(\|e\| McpError::internal_error(...))?` → 非对象即具名 Err；**opencode** `packages/core/src/tool/mcp.ts:54` `inputSchema ?? {type:"object",properties:{}}` + `aisdk.ts:683` `as JSONSchema7` 强转（不校验）；**grok** `crates/codegen/xai-grok-mcp/src/servers.rs:4487-4497` `to_value` 后 `as_object_mut()` 补 type/properties、非对象 `unwrap_or_else` 退化成 `type:object`（静默归一） | core 静默留空，`wire` 无法区分「远端没给」/「远端给坏」 | `V.IsValid and (not V.IsObject)` → `EAgentError(aecProtocol, 'mcp: tool inputSchema not an object')`，与同函数 `name` 缺失 / `entry not an object` 同形；字段缺席仍为空 = 无约束 |
| 跨仓纪律 | 三仓均为单仓内改；本仓 bridge §2.4「core 有问题就开 worktree 反哺、修好合回 main」 | 此前笼统登记为「外部阻塞」，未核查 | 从干净 main rev `e2cdddcdaa` 开 `task/mcp-schema-20261108` 独立 worktree（不碰 main 的他人在途脏文件）；失败优先/负控/focused/hygiene 后提交 `4af146ddfa`；消费 worktree 只 cherry-pick 该刀为 `85a6344e69`（整仓快进会因 main 在途 `e2cdddcdaa` 引入 FPC `git.native.repo.pas:149` 内部编译错，已实测并规避） |

**borrow / reject**：
- **借** codex 的「非对象 → 具名协议错误」形状，并与本函数既有协议门（缺 name / 非对象 entry）保持一致。
- **拒** opencode 的空对象兜底与 `as` 强转、**拒** grok 的静默归一：发现期的远端协议违约必须可诊断，不能悄悄变成「无约束」。
- **拒** 在 core main 本体（有他人在途改动）直接改；**拒** 把整个 main 快进带进消费检出（实测引入不兼容编译器错误），只 cherry-pick 本刀。
- **不声称** 合回 core main：任务分支 `4af146ddfa` 待 `landing/<task>-20261108` + `make landing-check` + `--ff-only`；消费检出 `85a6344e69` 是等价 cherry-pick，landing 后按正常跟随刷新。

**证据落点（R943 修正）**：core 任务分支 `4af146ddfa`（`ParseToolsList` + `TMcpToolDef` 注释 + `test_transcend` 门测 mode 4/5/6/7）**仍在任务分支、未 landing 回 core main**；当时把消费 worktree cherry-pick 到 `85a6344e69` 并写成「消费链落地」，但那是 detached HEAD 上的**本地游离状态，不随 code888 提交分发**，别人 clone 本仓拿不到。R943 已把消费 worktree 复位到 `e995e31284`（`check-core` PASS、dirty 0），本节此前「消费链落地」「code888 全绿」只描述当时本地验证环境，**不构成 code888 产品交付**。真正落在 code888 仓库里的修复是 §3.63 的 `SetToolDir` 类型门。core 侧 focused 证据仍有效：`test_transcend` 42/0/0、`test_mcp_transport` 10/0/0、`hygiene` PASS；失败优先旧实现红 41/1/0、负控恢复旧实现再红、还原绿。

### 3.63 坏 schema 必须在本仓入口拒收，而不是等 core 反哺（R943，2026-11-08）

> 触发（用户质疑"那些改动跟你什么关系"后核查）：R942 把代码改在 core
> 任务分支 + 本地 cherry-pick 的消费检出，code888 仓库 `ce2d2555` 只有
> 3 个文档文件、`src/` 零改动——**修复根本不随本仓分发**。回到本仓链路
> 实查：`tools.mcp.assemble.McpSchemaOrEmpty` 把空/坏 `InputSchemaJson`
> 一律静默退化成 `'{}'`（无约束对象）并照常注册；`TMcpStore.SetToolDir`
> 是坏值落库前的最后入口，旧实现只校验 `McpCheckName`，不校验 schema
> 类型。因此**无论 core 修不修**，只要 `InputSchemaJson` 拿到非空坏值，
> code888 都会把远端协议违约伪装成「工具本无参数约束」。

| 维度 | 三仓真源行为 | code888 R943 前 | R943 后 |
|---|---|---|---|
| 工具目录入口校验 | **codex** `dynamic_tools_mcp.rs:279` `from_value::<JsonObject>` 非对象即具名 Err（发现期拒）；**opencode** `mcp.ts:54` 空对象兜底；**grok** `servers.rs:4487` 静默归一 | `SetToolDir` 只校验 Name；`McpSchemaOrEmpty` 对非空非对象静默 `Exit('{}')`、零告警 | `SetToolDir` 加 `McpToolSchemaValid`：空串（远端未给）或合法 JSON 对象才收，其余 **False 拒整批、不部分落库**；与 `McpCheckName` 失败同形。`McpSchemaOrEmpty` 的 `{}` 兜底仍保留给合法的「字段缺席」 |
| 依赖方向 | 三仓均在各自进程内校验 | R942 试图靠 core 反哺 + detached cherry-pick（游离、不分发） | **零 core 依赖**：修复在 code888 `src/code888.tools.mcp.store.pas`，随本仓提交走；core 任务分支 `4af146ddfa` 保留为独立反哺证据，待 landing 窗口，二者不互相冒充 |

**borrow / reject**：
- **借** codex「非对象即拒」的 fail-closed 形状，落在**本仓自己的入口**（`SetToolDir`），与 R942 的 core 修复互补而非替代。
- **拒** 把本地 worktree 状态当产品交付；**拒** 把「远端没给 schema（空串）」也判违规（那是合法无约束，由 `McpSchemaOrEmpty` 兜底）。
- **拒** 部分落库：坏值出现即整批 False，避免同批里一半工具注册、一半静默无约束。
- **不声称** 修了 core 已静默丢弃的信息：老 core 把非对象 schema 压成空串时，本仓看到的是「字段缺席」，与真实缺席不可区分——这一层仍依赖 core landing（`4af146ddfa`）才能彻底解决；R943 保证的是**任何进入 `SetToolDir` 的非空坏值都不可能落库并被静默注册**。

**证据落点**：`src/code888.tools.mcp.store.pas`（`McpToolSchemaValid` + `SetToolDir` 门）、`tests/tools/test_tools.lpr`（`R943 set tool dir rejects bad schema`：对象/空串正控 + 串/数组/null/坏 JSON 四腿拒 + 拒后旧目录不覆写）。失败优先首红 `string schema refused`；负控① 类型门恒真 ② 只认非空不校验类型 → 均红；逐字节还原绿。`test_tools` **394/0/0**、`ttest_entries=3548`。core 任务分支与消费检出状态见 §3.62 修正注记。

## 6. 修订

- 对照仓搬迁：更新 §1 路径与 §3 索引。  
- 新增强制对照主题：扩 §3，不在 14 模块复制长文。  
- opencode 目录随 monorepo 变化：以该仓 README / `packages/*` 为准重扫。  
- 2026-08-14：新增 §3.8 agent 循环/steer 对照深化（M8 四刀：输入队列 admit/promote、预算加权提醒、doom-loop/max-steps 收尾、子代理控制面）。  
- 2026-08-15：新增 §3.9 daemon 鉴权 / UDS 控制面（M12 后置刀）+ §3.11 hooks 门面（M10 S4/S5）对照深化。  
- 2026-08-15：§3.12 git diff/revwalk 对照（M5 首刀）+ **实证核验修正**——① opencode 无 `service start` 32B 密码落盘（§3.9 改 env 预设模式 + code888 自定组合）；② codex 为 gix + `git apply` CLI 而非 git2 纯库级（§3.12），句柄不含状态快照（§3.8④），MessagePhase 归属 models.rs（§3.7）；③ grok-build 实有完整 diff/hunk 面（`xai-grok-workspace` GitDiff RPC + `xai-hunk-tracker`，§3.12 hunk 行解析改列借鉴）。
- 2026-08-15：**超越点实证核验（§3.13）**——explore 子代理逐仓核验「三仓缺失/独有」声称：M7 S2 跨进程锁「三仓全缺」收窄为「无 worktree 池级锁」（三仓均有 flock）；M7 S13 主/子分离「超越」证伪（grok `WorktreeKind::Subagent` 同构）；M6「三仓均无状态机+事件总线」收窄为「workspace 编排层三家无对应物」（opencode durable EventV2、grok 可回放 Journal、codex actor+Op 分离）；M12 S14「cancel 被阻塞」收窄（app-server 双循环并发）；该批修正：§3.4 worktree 池级锁注记、§3.8② grok 预算「等权且按 agent 调用计数」、§3.12 codex「库级无 revwalk（CLI 级有 git log -n/rev-list）」。
- 2026-08-15：**config env overlay 对照落地（§3.6，M9 S5/S6）**——实证：opencode 仅 `OPENCODE_CONFIG_CONTENT` 单键整包覆盖 + `$VAR` 插值（非逐键配置层）、codex/grok-build 无 env 配置层；code888 `CODE888_`+`__` 逐键映射 env overlay + `GetOrigin` 来源查询为该粒度独有（core `LoadFromEnv` 反哺 `8da14a304`）。
- 2026-08-15：**permission profile 对照落地（§3.3，M4 D-Deep7）**——explore 子代理逐仓实证：codex 三档 `SandboxMode`（ReadOnly/WorkspaceWrite/DangerFullAccess）+ `writable_roots` 写白名单 + 非法 fail-closed 回落 read_only；opencode 无档位（per-agent 规则集，未匹配 ask）；grok-build OS 沙箱六档（解析失败落 off 为 fail-open 反例）。code888 取枚举档位纯数据 + `write_allowlist`（对照 writable_roots）+ `ppUnspecified` 未启用兼容（TOML 缺键不降档，显式非法才 fail-closed 降 read-only）。
- 2026-09-25：**并发地基与工具调度对照落地（§3.14）**——实证见各仓路径表；code888 取高级 IO 队列模型 + 全局调度器加分资源通道，拒单一全局 FIFO 与 v1 io_uring；详见 `plans/concurrency-scheduling-draft.md`。
- 2026-09-25：**线程/池/连接探讨落盘（§3.14 增补）**——grok-build 912 线程实证（`ses-*` 8MB 栈每会话一线程 + `edit-hl` 每视图一线程无回收 + 阻塞池 16/池闲置不退）；借其两层 MCP 池与 MvpAgent 单例复用思想；code888 取门在建池前 + 五池复用 + 连接层四层流水线，拒 thread-per-session/per-view 常驻/无界池；详见草案 §8–§10。
- 2026-09-25：**poller 缝合详勘（§3.14/草案 §10.1–10.3）**——三仓 accept 对照（codex 双循环读写分离 / opencode 平台托底无手写循环 / grok select! 四路复用；实证路径见表）；core 缝合点全现货（`NativeSocketHandle` 取 fd + 批量 `TryAccept` + `MaxConns` accept 侧准入 + observer 钩子，零反哺）；C2 落地取 `platform_poller_*` readiness 一侧（`TPoller.AsyncAccept` 候选未取；`enable_wake` + `Pointer(1)` 唤醒标记 + EINTR 重试 + 单轮 64 上限 + 失败回退旧轮询）。
- 2026-09-24：**tri-baseline 实读基线落地（[`plans/grok-build-baseline.md`](./plans/grok-build-baseline.md)）**——八主题子系统路径取证 + 三仓 rev pin + 布局/隔离/发布/测试四基线 + 不确定清零；后续关键设计引用该基线节号，不重复举证。

---

**一句话：**  
**旗舰产品**靠 **对照三家择优** 做设计；**Pascal 实现**只长在 **nextpas.core** 上。
- 2026-10-08：**M14-L5-① hub 转发缝对照（U-T6）**——codex `app-server-transport/.../remote_control/`（pairing 码 + bearer + `PING 10s/PONG 60s` + 有界缓冲 + cursor 续订头；唯一真 QUIC 为 `tcp-tunnel` MASQUE 窄域代理，非 app 默认路径，拒直引）；grok-build `xai-computer-hub-sdk`（池复用 + 逐会话重放 + settle + 全抖动 + priority 心跳旁路 + 无帧判死 + 分层 cap + 单源 shed + 带内刷新）+ `remote/sync.rs`（有界 pending，`Drop` 丢 pending 本地 JSONL 为准）+ `bot_relay/README`（`seq` 非 dedupe 键）；opencode 明确无 hub（单实例 sync + mdns，`pairing|hub relay|tenant|audit` 零命中；`event.ts` 有界 dropping 可借，无界路径为反例拒）。code888 取：出站穿透 + cursor 续传 + 有界 shed + 双循环读写分离思想（U-T1 缝）+ 接受才复位 + 全抖动 env 可调 + priority 旁路 + 应用 ping/pong 分离 + 无帧判死 + 单源 wire（U-T6 逐项决议，本章三项余下列后继）；租户桶 + 90d 审计三仓均无，为本仓自创超越项。实现不 `uses` 对照仓。
