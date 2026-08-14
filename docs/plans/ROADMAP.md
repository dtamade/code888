# code888 开发路线图（权威 · 前向）

> **这是「现在做什么、做到哪、下一刀」的唯一进度权威。**
> 决策（API/不变量）仍以 **CONTRACT + [`design-conventions.md`](../design-conventions.md) §0/§7** 为准。
> 定型**历史**见 [`discussion-roadmap.md`](./discussion-roadmap.md)（档案，不指导开工）。

---

## 0. 当前站位

```text
开发方式：★ 按模块（module-first）— 一模块一边界、一门测、可独立演进
产品里程碑：Phase 表（§2）= 若干「模块增量」的验收打包，不是跨模块撒代码

现在（代码骨架）：
  protocol / session / provider（D28 双协议+多轮 tool wire）/ runtime / cli — P1+P2 竖切已通
  workspace/permission — DONE（D25 前置裁决；六次深化）
  workspace/git — DONE（core.git 只读门面）
  workspace 父 — DONE（编排层：Command/Event 总线 + 状态机 + 逻辑根）
  config — DONE（S1-S4）；server — DONE（S1-S14）；hooks — 增量（S1-S3）
  tui — S1 主题切片已实现（含 WCAG；门测绿），产品面仍 QUEUED（见 §1.3 M13）

下一刀（模块）：
  ① protocol — DONE
  ② session — DONE
  ③ provider — DONE（D28；含多轮 tool 出站原生 wire）
  ④ workspace/permission — DONE
  ⑤ workspace/git — DONE
  ⑥ workspace 父 — DONE（编排层）
  ⑦ worktree ← **DONE**（lifecycle 实际 IO；core.git `IGitWorktreeExt` 对接；`git_worktree_is_locked` binding 签名修复已反哺 core；S1-S38 全部完成：IWorktreeLifecycle + IWorktreeRegistry + IWorktreeLifecycleExt 三接口面；GC/liveness/auto_gc/per-kind-TTL/refresh/prune/ENOSPC/adopt/snapshot/three-way/原子化/异常修复/空 except 治理/macOS fallback/fail-closed HEAD 校验/silent except 补日志；49 门测绿）
  ⑧ tools ← **DONE**（S1-S10：IsPathSafe 修复 / ListToolSpecs / 工具闭环 / 输出截断 / 并行调度 / ToolExposure / 进度流式 / ToolCapabilities / 流式输出通道 / 审批流程）
```

| 原则 | 落地 |
|------|------|
| **旗舰产品** | Pascal 界一流 agent（[`../design-conventions.md`](../design-conventions.md) §0.1 · [`../../AGENTS.md`](../../AGENTS.md)） |
| **按模块开发** | 一次主攻 **一个** registry 模块；先 CONTRACT 再实现再 `tests/<module>`（§1） |
| **实现底座** | **只** `nextpas.core.*`；**禁止 FPC RTL**（无 `Classes.TStream`/`SysUtils`…；流用 **`nextpas.core.io.IStream`**） |
| **设计方法** | 关键决策对照 **codex · opencode · grok-build** 择优 |
| 测试 / 基准 | **只** `nextpas.core.test` / `nextpas.core.bench` |
| 协议 | **自写**适配器，无厂商 SDK |

---

## 1. 按模块开发（主节奏 · 强制）

### 1.1 为什么

- **边界清晰**：依赖只朝内（registry），方便扩展与重构
- **可测**：每模块自己的 focused-gate / `make test-<module>`
- **可替换**：Fake → 真 Provider 只动 `provider`，不拆 runtime
- **避免**：为赶 Phase 在 14 个目录同时铺半成品

### 1.2 单模块闭环（Definition of Done）

对每个主攻模块：

1. 读 **CONTRACT** + registry 允许依赖 +（若关键设计）三仓对照短表
2. 实现 **只**落在该模块 unit（及已批准的 core facade）
3. **`tests/<module>/`** 用 `nextpas.core.test`；对应该模块 focused-gate **子集**绿
4. 不偷偷改邻模块业务；交界只经已文档化 API
5. 需要邻模块时：先完成/稳定其公开面，或显式用接口/桩
6. 提交：`feat(<module>): …`；更新本文件 §1.3 状态

### 1.3 模块实现顺序（依赖朝内）

| 序 | 模块 | 状态 | 本模块目标（一句话） | 产品里程碑 |
|----|------|------|----------------------|------------|
| **M1** | `protocol` | **DONE** | D20 旗舰收口：类型+纯函数 API+编解码+门测绿；零 IO；禁双轨 tools | 地基 |
| **M2** | `session` | **DONE** | D19 旗舰：Sync、Compact 链 fold、meta/title、OpenOrCreate、CLI `-r/-c/-s`、Cancel Event | ≈ phase1x |
| **M3** | `provider` | **DONE（D28）** | Fake/Replay + 双协议 + HTTP 包装 + idle/Cancel + 入站 tool_use + **多轮 tool 出站原生 wire**；无公网默认 CI | ≈ phase2 |
| **M4** | `workspace/permission` | **DONE**（深化） | Decide 只看 class；Exec 命令主名 / Net host / 空 path deny；公开 helpers；**35** 门测 | tools 前置 |
| **M5** | `workspace/git` | **DONE（Status）/ Diff·Log 占位（非 DONE）** | Status 经 core.git 完整落地；**Diff 与多提交 Log 依赖 core.git 未绑定的 diff/revwalk facade → 显式占位桩**（Diff 空 hunks、Log 仅 HEAD 1 条）。**不标整模块 DONE**；core.git 补 facade 后收口 | tools 前置 |
| **M6** | `workspace`（父编排层） | **DONE** | Command/Event 总线 + 状态机 + 逻辑根 + IWorktreeLifecycle 注入 + CancelOp 双向分离（D15/D16） | phase4 编排骨架 |
| **M7** | `workspace/worktree` + `tools` | **DONE**（worktree S1-S38）/ **DONE**（tools S1-S10） | worktree lifecycle 实际 IO（`IGitWorktreeExt` 对接；托管目录 `.code888/worktrees/`；materializer linked/copy/cow/auto；碰撞解析；L1 commits / L2 patch / L3 dirty / L3 three-way 关）+ S1-S38 强化 + tools 深化 S1-S10（IsPathSafe 修复 / ListToolSpecs / 工具闭环 / 输出截断 / 并行调度 / ToolExposure / 进度流式 / ToolCapabilities / 流式输出通道 / 审批流程） | ≈ phase3+4 |
| **M8** | `runtime` | 增量 | 状态机变「编排完备」：接 session/provider/tools/permission | 随 M2–M7 长 |
| **M9** | `config` | **DONE（S1-S4：+值校验 schema）** | TOML 加载/分层 merge/热重载/自动发现/schema 校验（`code888.config`） | 贯穿 |
| **M10** | `hooks` | **增量（S1-S3 DONE）** | 最小事件扩展点：注册表 + 顺序调度 + 异常隔离 + 触发点接线（runtime 五触发点：session_start/end、budget_exhausted、tool_use/result；`THookType` 六枚举） | ≈ phase5 |
| **M11** | `cli` | 增量（--config + analyze 真跑 + --tools 装配 DONE） | 旗标/子命令变「真分发」 | 随 session/runtime |
| **M12** | `server` | **DONE（S1-S14：+非阻塞控制面）** | LSP/JSON-RPC 池 | D24 |
| **M13** | `tui` | 增量（S1 主题切片 DONE；**S2 渲染管线压测 DONE——打字帧 2.08µs/62× 超 grok-build，全屏 67.5µs/2.1× 超**（`docs/tui/PERFORMANCE.md` §4）；**S3 ANSI 解析反哺 core DONE——`nextpas.core.tui.ansi.parse`（终端语义模拟，30 测试绿）**；**S4 虚拟 scrollback 视图模型 DONE——`code888.tui.scrollback`（块投影 + wrap 前缀和缓存，10 万行视口帧 153µs = 60fps 余量 100×，7 门测绿）**；**S5 流式增量渲染 DONE——`code888.tui.render`（行缓存稳定前缀零重写，流式帧 30.7µs，追加吞吐 3100 万 token/s，6 门测绿）**；**S6 基准验收 DONE——§4 全指标落 bench 关闸（ANSI 解析 12-19MB/s 达标；反哺修 ansi.parse O(n²)——core `1a73814d`）**；**S7 app 层 Dispatch 核心 DONE——`code888.tui.app`（三区布局纯函数 + slash 解析 + 纯函数 reducer/Effects，8 门测绿）**；**S8-S10 会话渲染闭环 DONE——`code888.tui.session` 三区合成 + IRuntimePort 依赖反转 + Hint 轨 + slash 弹出层 + 新布局引擎 `code888.tui.layout`（断点矩阵全尺寸扫描测试）**；**S11 右栏面板栈 DONE（Budget/Context/Tools + 面板开关双通道）**；**S12 消息折叠 + sticky headers DONE**；**S13 文本选择 DONE（三态状态机 + 会话鼠标 + 反色渲染）**；**S14 块渲染器注册表 DONE（`code888.tui.blockrender` 七内置渲染器 + 行特征染色）**；**S15 子代理面板 DONE（NowSeconds 时钟注入）**；**S16 动画 DONE（`code888.tui.motion` 纯函数 + 状态行动画/新内容指示 + 预算治理）**；**S17 代码高亮 DONE（`code888.tui.syntax` 轻量引擎 + 围栏状态机 + SyntaxPalette 极性安全）**；**S18 slash 高级感 DONE（分组/图标/fuzzy 高亮/Tab 补全，`code888.tui.slash`）**；**S19 工作台容器 DONE（`ff0a5b2` 前序：Workbench 动态高 rect + composer 迁 core IInputEditor + 配色层级）**；**S20 子视图 DONE（`ff0a5b2`：切换条 + todo/subagents 子视图 + slash 内嵌不遮消息，门测 20/20）**；**S21 统一滚动 DONE（滚动控制器全委托 core IScrollbar，门测 6+23 绿）**；**S22 响应树 DONE（`code888.tui.tree` 派生索引纯函数 + 树级折叠视口截断 + 对话模态（拷贝/导出/折叠/关闭），test_tree 7/7 + session 28/28，13 套件全绿）**；**S23 真终端事件循环 + 会话集成 DONE（`code888.tui.runtimeport` 快照镜像桥：池任务 turn + 流式 delta→镜像 + 线程安全 swap（TSession P8 共享引用零拷贝）+ RequestCancel 线程安全取消；`code888.tui.loop` 接 evMouse 全语义 + OnTick 镜像轮询 + NowSeconds；`code888.tui.launch` 装配点 + cli `tui` 子命令；test_loop 6/6，14 套件全绿；EVENTLOOP.md 三仓对照：codex broadcast/watch 快照 / grok pager 分离 / opencode 协程链 → 采纳镜像+线程池）**；**S24 会话 picker DONE（`/resume` 无参 → efListSessions → 桥 ListRecent（最近 32 会话只读磁盘）→ SetRecentPicker 注入 → 弹层 ↑↓/Enter/Esc；Enter 恢复选中会话（efResumeSession+id）；渲染 ASCII 标题规避 CJK 断言；test_loop 7/7 + test_session 29/29，30 套件全绿）**；**S25 provider 配置装配 + 右栏真实数据 DONE（`code888.provider.assemble` env 驱动：ANTHROPIC_API_KEY/OPENAI_API_KEY 注册真实 provider + key 注入 + base URL 覆写，缺省 fake 兜底；TLLMProvider 接口补 APIKey 读回；bridge 装配切 ResolveConfiguredProvider；loop.OnTick 镜像→状态条（State/SessionId/Root/BudgetPct）；test_provider +1，全量 30 套件绿）；**S26 picker 过滤 + Context 副栏真实数据 DONE（picker 输入字符实时过滤会话列表（Backspace 删尾、无匹配可 Esc），Enter 恢复 filtered 目标；右栏 Context 由镜像派生 RecentTools（tool_use 去重取最近 8 个，纯函数可测）；test_session +2，全量 30 套件绿）；**S27 Todo 待办真实数据 + 真终端冒烟 DONE（TuiTodoFromSnapshot 按「有无配对 tool_result」派生进行中 tool（历史消息 Status 恒 tsPending 不可信），UpdateTodo 独立注入；python pty 真 TTY 冒烟三修：TuiMapKey 命中置 Handled（此前非编辑键整体丢弃，slash 从未生效）、taEnter 在 SlashMode/tmSlashMenu 真正执行已选命令（SlashPush 统一执行点，原 stub 只 Push efStatusRefresh）、/quit 退出闭环验证；Subagents 无 runtime 数据源诚实留空）；test_session +1，全量 30 套件绿）**；**S28 中间协议层 INTEROP 契约 DONE（docs/protocol/INTEROP.md：进程内结构体流 = 类型即协议，JSON 只在两个线上边界（上游 SSE / 落盘）；边界宪法 7 条；错误映射链 sdkError → ELLMError.lec*；三仓对照：opencode MessagePart 最佳参照，Pascal 侧纯函数校验等价 Schema；教训存档：隐式边界=门测死角）；**S29 TUI×provider 端到端闭环冒烟 DONE（`scripts/smoke_tui.py` + Makefile `smoke-tui`：PTY（ioctl 设 winsize，0x0 会渲染空屏）+ fake provider 零网络，验证 输入 → efRunRequest → bridge turn → 流式 delta → 镜像 → scrollback 回显 fake-reply → 状态条 Idle → /quit 干净退出；顺带清残留调试日志）；**S30 会话恢复内容级验证 DONE（TestResume 升级为内容级断言——恢复镜像必须含原始用户文本与 fake 回显，test_loop 7/7；smoke_tui.py 双轮闭环：round1 对话落盘 → round2 /resume+picker+↓ 恢复历史渲染 fake-reply；修复 taEnter slash 提交后未清 composer（导致 /resume 残留并粘连后续输入）；记录 core ESC 序列单段写入解析缺陷（[B 需拆段注入）；发现产品缺陷：/resume picker 会把当前空会话排第 0 位、恢复它无意义——待处理）；**S31 picker 默认选中非空会话 DONE（空会话（新开 msgs=0）排首但 Enter 自动跳到最近有历史的会话；全空列表回退 0；test_tui_session +3 断言，31/31 绿；smoke 双轮回归通过）**；S33 composer 自动补全 DONE（用户临时需求：`/`命令/路径/最近会话三源候选面板——`code888.tui.complete` 纯函数层（token 切分 ckCommand/ckPath/ckSession + 三源融合排序 + Tab 覆盖 token 保留目录基），5 门测绿；session 状态机（↑↓/Tab/Esc 面板优先，slash 互斥，Enter 静默清)，loop 效果 `efNeedDirList` → 桥 `ListDir`（FsReadDir 单层 ≤500、隐藏剔除、会话根内防 '..' 逃逸）注入；修复 S27 回归（picker 键被 TuiMapKey 截走）与打字侧补全刷新缺失（taTypeChar/Backspace/方向键补 ApplyAction 直达路径）；smoke 轮 3 路径补全闭环；test_session +2，全量 31 套件绿）；S33b /optimize 提示词优化 DONE（slash 表加 '/optimize'（✦·sgRun）→ 效果 `efOptimizePrompt` → 桥异步单回合 ChatCompletion（固定系统提示，provider completion 一回合，独立防重入，结果版本队列）→ loop 轮询 → 回填 composer（core 反哺 `IInputEditor.ReplaceContent`（单 undo 操作，`6e6c9f082` worktree landing）：一次 Ctrl+Z 恢复原文；TuiMapKey 对 Ctrl+字母组合让位 core HandleKey（此前 Ctrl+Z 被当字符插入）；失败保留原文+hint；空参数提示「优化先输入内容」；标题态 ■ 优化中/hint）；修复斜杠命令 Enter 只提 SlashFilter 丢参数（菜单态/直输态整行提交）；test_slash/test_app/test_session +3（+undo 断言），全量 31 套件绿；smoke 轮 4 回填 + 轮 4b 一步 Undo 闭环）；**S32 subagents 数据源 DONE（runtime `run_agent` 工具（三家对照：opencode task 借鉴 / codex 主从分离拒绝）——嵌套 turn：独立消息上下文 [user(prompt)] + 工具循环，共享 provider/工具集/取消源/流观察者（子代理增量流式可见），不碰主状态机；子代理可见工具剔除 run_agent（深度 1）；错误/取消 → tool_result{ok:false}；tools 注册（stub 兜底防静默）+ runtime 特判（串行路径；并行能力声明自动排除）；`code888.tui.session` TuiSubagentsFromSnapshot 派生（run_agent 配对 tool_result → running/done/failed + prompt 首行名 + 消息序相对秒）；测试 test_phase1 嵌套端到端（主 tool→子代理→主收尾 3 调用 + 子代理视野剔除断言）+ test_session 派生纯函数 4 断言；全量 31 套件绿；smoke 5 轮回归通过）；**S32+ 键盘流录制测试 DONE（字节→core 词法→TuiMapKey→状态机矩阵（core test seam 无 PTY）：单段 CSI 完整序列实证通过（S30 记录的「拆段注入」证伪——单段解析本无缺陷）；SS3 F1-F4/Home/End 基线 + 分块写入/Ctrl 字节/UTF-8/删除定位/Ctrl+Z 让位；发现并修 TuiMapKey Ctrl+C/M 判定与 core 字节映射不一致（core 产 Ch='c'+kmCtrl 而 TuiMapKey 判 Ch=3→ 真实链路 Ctrl+C 全盘失效；改为双来源兼容 + TuiMapKey 端到端断言）；**发现 core 真缺陷：ParseSS3 缺箭头 A/B/C/D——应用模式（全屏 TUI）下方向键发 SS3 而解析侧 prInvalid 全失效（documented docs/plans/tui-keyboards.md，修复待 worktree 反哺）**；test_session +2 模块，全量 31 套件绿；smoke 5 轮回归通过）；**S34 内置提示词补全 DONE（用户突发需求：输入意图词「行」「重构」即联想完整任务提示，多国语言；`code888.promptlib` 纯函数词库 v1（en/zh/ja × 8 意图）+ 语言检测（CJK/假名扫码点）+ 前缀优先于子串匹配；complete 第四源 csPrompt（ckSession 分支并入，1 字即触发、无命中零噪音，会话候选仍 3 字阈值）；采纳复用 ReplaceContent 单 undo；三家对照：opencode prompt queue（暂存形态拒）/codex roles（命令形态拒）→ 联想式内置提示库为差异化设计；测试 test_promptlib 4 + test_complete 1 +test_session 端到端（打字→面板→Tab→Enter 闭环）；全量 32 套件绿；smoke 回归通过）**；S32+ 收尾 DONE：SS3 箭头反哺已合 core `0b56c523c`（ParseSS3 补 A-D）；ESC 半序列分块缺陷**已反哺合入 main**（`b07452ecc`→cherry-pick `54c565691` worktree 流程，kEscSequenceWaitMs 250ms，core 125 断言绿；默认 core 主干 smoke 全量绿——含轮 5 分块注入与 SS3 单段）；SS3 箭头测试待他人 paste 提交并入（tui-keyboards.md 记录）；smoke 扩至 8 轮（+轮5 SS3 方向键、轮6 S34 提示词补全真实链路：行→面板→Tab→Enter→回显任务提示+fake-reply）；S34 质量版（语言判定假名优先/词库净化/en 2 字阈值/词库缓存）；**S35 恢复列表剔除空会话（S30 遗留缺陷收尾：ListRecent 过滤 msgs=0——启动新建空会话无恢复价值；picker 与补全会话候选一致受益）**；**S36 /new 真实现（slash 表功能审计：/new 原仅 efStatusRefresh 假实现——补 efNewSession 全链路 + test_app/test_loop 断言 + smoke 轮 7；其余命令审计：/status/panels/cancel/quit/resume/optimize/continue 均已真实现，/compact /help 保留提示语义待后续；**S37 slash 真实现收尾（/continue 重发最后 user 消息——原 efRunRequest('') 空 payload 无效果；/help 打开命令菜单——保留 '/' + slash 菜单态；/compact 一键折叠全部——清 FoldExpanded；SlashPush 加 out 参数保持菜单语义；test_app 三命令断言 + test_loop 端到端，全量 32 套件绿）**；**S38 键位审计（普通模式 ↑↓ 滚动——原无键盘映射静默丢弃；slash 菜单 ↑↓ 导航 + Enter 空 filter 执行选中——原菜单分支无键盘入口；taSlashCommand 后 editor 未同步清空致 '//quit' 无法解析、退出失效——PTY 实测抓出；test_session +2，smoke 轮 7.5/7.8，修复版 core 全量绿）**；**S38+ 终端粘贴集成（core 反哺 PasteText——6770fc1f0 worktree 流程：IInputEditor 抽 DoPaste、外部粘贴入口 +3 测试 37/37；code888 消费：launch 请求 DECSET 2004、loop 接 evPaste → PasteToComposer（单 undo/行裁剪/面板静默关）、test_session +1、smoke 轮 7.9 PTY 整包注入闭环；全量 32 套件 + smoke 9 轮全绿）**；**S38+2 编辑器词删除闭环（TInputEditor Ctrl+Backspace/Delete 词删除——core `228a06369` 反哺 worktree：复用既有词边界、选区优先/单 undo/接口对称，test +5 42/42；code888 抓出两遗留缺口：kcDelete 无分支静默丢弃、kcBackspace 无条件映射截走 Ctrl——改让位 ApplyEvent（modal/picker 独占分支先挡无误删）；又抓 core 真缺陷：^H(0x08) 并入 127 丢失 Ctrl 修饰——真实终端 Ctrl+Backspace 词删除不可达——core `ce5fef8c8` 反哺修复 +1 测试；smoke 轮 8.0（\x7f 删字符 + 0x08 删词闭环）；全量 32 套件 + smoke 11 轮全绿）**；**S38+3 键位审计第二刀（Home/End 编辑态行首/尾——core 早支持但 session 无条件排除截走，改让位；Ctrl+Home/End 保留全局滚顶/滚底；Ctrl+←/→ 词移动、Ctrl+Delete 前向删词、Shift+← 选区删验证固锁；smoke +3 轮真实字节闭环；全量 32 套件 + smoke 14 轮绿）**）**；**S39 响应树导航 + 失败定位 DONE（`taScrollToRow` 绝对定位原语——smFixed + Offset 钳制下界（负 → 顶）；模态动作动态化——失败 tool 子树加「定位 ✗」（`ModalActCount`），经 `FirstFailedTool`（tree 静态派生首失败 tool）+ `BlockStartRow`（scrollback 块首行）关模态 + 绝对跳转；Alt+↑/↓ 根级导航——`BlockIndexAtRow0` 定位当前根 → 前/后一根顶（边界不回绕）；TuiMapKey 修饰键让位修正（与 S38 同源：无修饰 Home/End → editor 行首/尾、Ctrl → 全局滚顶/滚底；kcLeft/Right 带 Ctrl/Shift → editor 词移动/选区；**loop 快速路径 kcUp/kcDown 遇 kmAlt 让位——此前 Alt+↑/↓ 被无条件映射 taScrollBy 截走、根导航不可达，smoke 8.4 真字节抓出**）；test_tree 8/8 + test_app 12 + test_session 45 全绿（TDD 红→绿）；smoke 轮 8.4a/b 重写为 6 消息长会话真字节闭环（顺带修 smoke phase 非递增 → 同批连发时序 bug + `run_tui` 递增防线）；**S39+ 补全崩溃修复（路径补全列不存在的目录抛 ENotFoundError 未捕获穿透主循环直接崩 TUI——真机 'c' + '/' 即崩；桥 `ListDir` 窄捕获 ENotFound/EPermission → 空候选 fail-soft；`run_tui` 增崩溃检测（非零退出 = FAIL）；smoke 轮 8.5 真字节回归）**；全量 32 套件 + smoke 全轮绿）；**S35b 提示词双向匹配（smoke 轮 6 扩 zh/en/ja 三语言抓出：匹配仅支持输入⊆关键词，'重构一下'/'説明して' 永不命中——改双向：关键词含输入或输入含关键词，前缀优先；ja 汉字+假名助词 PTY 实证采纳闭环）；bench-tui 编译修复（S12 折叠参数后性能关闸静默失效，恢复 + S12 后基线 40µs 注记）**）；**S40 多行 composer ↑↓ 编辑器光标优先 DONE（S38 快速路径遗留收尾：loop 快速路径无修饰 kcUp/kcDown 也被无条件映射 taScrollBy——多行 composer 在真终端按 ↑ 滚消息而非移光标；TuiMapKey 让位 ↑↓ 全家族 → ApplyEvent 语境分支（空 composer → taScrollBy 滚动，S38 语义保留；Alt → 根级导航；有内容 → core IInputEditor 光标移动）；TDD：test_session 断言翻转 + 新 TestMultilineComposerUpDown，46 全绿；smoke 轮 8.6a 真字节闭环（粘贴 3 行 → 普通 ↑ → 键入 X → Enter → X 落第 2 行，判负断言防滚落第 3 行）+ 轮 8.6b（6 消息后空 composer ↑×20 视口仍上行，S38 滚动语义防回归）；全量 32 套件 + smoke 全轮绿）**）；**S41 折叠持久化 DONE（未决 3 定案：FoldTree 落会话文件 `ui.json`——三仓对照：借 codex 持久化模块纪律/容错姿势、grok 懒读+fail-soft 回退空、scrollback『pinned keep mode』语义；拒 codex 全局 config 写回/opencode ephemeral 折叠/grok 全局布尔策略；`code888.tui.foldpersist` 纯函数（往返+容错+去重+512 上限+>1MiB 拒）+ tree `FilterExistingRootIds`（陈旧根剔除/隐式根同配）+ session `FoldTreeIds`（拷贝）/`RestoreFoldIds`（替换语义，修 /new 跨会话残留折叠）+ 桥 `SaveUiFoldState`/`TakeFoldIds`（NewBound 读一次缓存、WriteAtomic 原子写、失败静默）+ loop `MaybeRestoreFold`/`SyncFoldPersist`（restore 先于同 tick sync 防脏写、diff 指纹只写变更、efQuit 前落盘）；TDD：test_foldpersist 9（抓出 UInt32 下溢 4B 循环 + for 后循环变量未定义两个真 bug）+ test_tree 9 + test_session 48 + test_loop 11（真桥落盘/还原/坏文件空恢复//new 隔离），33 套件全绿；smoke 轮 8.7a/b（SGR 鼠标注入基建：core 解析 CSI < b;x;y M/m——树级折叠原仅鼠标入口 → 点击根块→模态→fold→Esc，重启 /resume 摘要「❯」免鼠标还原）；边界如实记录：崩溃窗口（变更→下一 tick/退出前被杀则丢）、并发全量覆盖（弱于 events append-only）、grok 描述修正（启动预读非零阻塞））**；**S42 子树统计 DONE（TREE.md §3.3 首行划除；TSubtreeStats 单遍聚合收敛 Summary 原三遍扫描 + FormatTokensCompact（整数 half-up 就近舍入、大写 K/M/B/T、999,999→'1000K' 预期进位、2 位小数 LDec<10 左补零）+ Summary 增强（AMaxWidth 预算、N=Nodes−1、零值段省略、截首行段保统计尾缀）+ 模态统计脚注『N 响应 · K 工具（F 失败）· M tok · B 块』（LBoxH=LSub+4）；BlockCount=子树内非空块数（span 求和、倒置区间计 0、FullSnap=4）；token 口径=总量（TokensUsed=Input+Output）；配置口：三仓对照 codex helpers.rs/status + grok 聚合组头 + opencode 零值省略；拒 codex f64 舍入/opencode 事件链聚合/token 分侧细分；Finals 预留字段（消费方不展示）；dispatch/键盘映射/scrollback 核心不动、渲染路径按需扩展；TDD：test_tree 13（新增 4 组：TokensUsed 总量/SubtreeStats/Summary 增强/FormatTokensCompact，抓出 &&修复&& 前导零真缺陷 1005→'1.01K'）+ test_session 50（模态脚注双场景数值断言 + 窄窗摘要预算），33 套件全绿；smoke 全轮（8.7a/b 仍仅断『❯』不受影响））**；**S43 子树搜索 DONE（TREE.md §3.3 子树搜索行划除；tree.pas `SearchText` 构建期 parts 拼装整条消息全文（part 间 #10 不截断、pkToolUse 只拼 Name/pkImage 跳过）+ 纯函数 `TuiSearchTree`（匹配面=SearchText 全文+仅 rkTool 并入 ToolName；逐码位 Unicode simple lowercase（core text.unicode.UTF8ToLower，ß 不折 ss、不 NFC/NFD、非法 UTF-8→U+FFFD）后连续子串 Pos，零评分零排序——S26 Pos 纯子串先例同构、S18 fuzzy 反例；ARoot<0 恒 0 命中、-1 冻结为全局语义文档占位须新独立入口；容量写保护返回总数）；app.pas kModalAct 重编号（Search=2/Fold=3/Close=4/JumpFail=5/Count=6）+ TTuiState 三字段（ModalSearch/Sel/Open）+ taModalAction kModalActSearch 分支；session.pas 模态独占分支前置搜索子分支（kcChar/Backspace/↑↓/Enter/Esc 两段）+ `ModalSearchJump`（单键原子：复位搜索态→taModalClose→taScrollToRow，与 S39 定位同构；零命中/空查询 Enter no-op）+ RenderModal 搜索态（框高 4+max(1,min(命中,8)) 上限 12 底部锚定、0 命中空态占位、命中循环断行守卫、动作栏 [jump][close]）；kActionNames 六项；TDD：test_tree 17（新增 4 组：SearchText 构建/全文命中/边界/Unicode 折叠）+ test_session 53（新增 3 组：SearchJump 闭环与 no-op 边界/边界渲染/Esc 两段/搜索框高三场景 + 2 处索引断言翻转：ModalSel 2→3/5 项→6 项等），33 套件全绿；smoke 8.7a 注入 ↓↓→↓↓↓（fold 新索引 3）+ 新轮 8.8（SGR 开模态→搜索→零命中 no-op→跳转落根块、覆盖层不残留）全轮绿）**；**S44 对话对比 DONE（TREE.md §3.3 对话对比行划除；app.pas kModalActDiff=6 追尾追加、kModalActCount=6→7（7−[无失败]−[RootCount<2] 值域 {7,6,5} 尾部连续隐藏：无失败双根 count=6 locate@5 可见 no-op、diff 仅 count=7 可达）、TTuiState 四字段 ModalDiffOpen/Result/Sel/ResSel + taModalAction 分支开对比子模态（dispatch 清搜索态后 `RebuildDiffCandidates` 为 ModalDiffSel 唯一真源）；tree.pas 纯函数 `TuiDiffSubtree`（对比面=子树内 rkTool 序列 (ToolName, Ok) 精确相等，公共前后缀剥离+中缀 LCS DP Int32 全表 O(nm) 逆序回溯按左序、n·m>1e6 降级『左删+右增』零虚假 =、容量写保护、越界/负根全零——与 S43 全文搜索刻意正交：对比=结构语义/搜索=文本语义）；session.pas 对比子模态两阶段（picker：候选=RootIndex 剔除当前根、初始选中上一根、↑↓ 不回绕、Enter 一次计算进 result、Esc 回动作栏复位四字段+两缓存；result：统计『N 步·K 同·L 删·M 增』零值省略恒显 N 步、步骤行 =/−/+ ▸ ToolName(·✗)(·tok) 截 LBoxW−2、无差异/双空 'no differences' 空态不逐行 '='、[jump] dim 且 Enter no-op、Enter 选中步=单键原子『复位对比态→taModalClose→taScrollToRow』、Esc 两段 result→picker→动作栏）；动作栏 kActionNames 七项+未选中尾空格 2→1 保 7 项=54B=LBoxW−2 恰不截断；TDD：test_tree 21（新增 4 组：双根对齐/边界/case 敏感（Bash vs bash Kept=0 反衬 S43 折叠）/降级 1001×1001）+ test_session 57（新增 4 组：ModalActCount 值域/全流程 ↓×6→picker→result→原子跳+Esc 两段/渲染数值/边界【无差异、双空、单根防御·0 候选 'no targets'】+ 3 处断言翻转【双根无失败 5→6、kActionNames 索引、locate/diff 布局】——无失败双根 diff 仅直调可达，D2 定案语义），33 套件全绿；smoke 全轮（8.7a/8.8 动作栏前缀索引未动故零改动））**） | 三区+slash；呈现只 core.tui（`code888.tui.theme` + WCAG 已落地并挂门测） | ≈ phase6 |

**状态：** DONE · **NEXT** · QUEUED · 增量（已有骨架，按依赖加厚，不单独「从零开分支乱改」）

**runtime / cli** 标「增量」：P1 已有空壳；**禁止**在未完成 M2/M3 前把 runtime 写成大泥球。每次只加「调用已稳定模块 API」的薄编排。

### 1.4 与 Phase 的关系

```text
Phase  = 产品验收打包（用户能感到的能力）
模块序 = 工程主节奏（怎么写代码才可维护）

Phase 关闭 ⟺ 相关模块行达到约定状态 + 集成门测绿
```

| Phase（产品） | 主要模块增量 |
|---------------|--------------|
| 0 文档 | 全模块 CONTRACT（已 DONE） |
| 1 空壳 | protocol 最小 + session 内存 + provider.fake + runtime/cli 薄壳（已 DONE） |
| 1.x 落盘 | **M2 session** 为主；cli `-r` 薄增量 |
| 2 Provider | **M3 provider** 为主；runtime 只换 Provider |
| 3 Tools | M4 permission + M5 git + **M6 tools**；runtime 接工具环 |
| 4 Worktree | **M7** |
| 5 hooks | **M10**（+ permission 加固） |
| 6 TUI | **M13** |
| 7 反哺 | core gap，穿插 |

详文 `phase1x.md` / `phase2.md` 仍然有效 = **该里程碑的验收清单**；日常开工按 **§1.3 当前 NEXT 模块**。

---

## 2. 产品 Phase 总表（验收视角）

| Phase | 状态 | 一句话 DoD | 详文 |
|-------|------|------------|------|
| **0** 文档契约 | **DONE** | 四件套 + D1–D28 | [phase0.md](./phase0.md) |
| **1** 空壳 | **DONE** | version/help + Fake Turn | [phase1.md](./phase1.md) |
| **1.x** 落盘 | **DONE** | events.jsonl + `-r/-c/-s` + compact fold | [phase1x.md](./phase1x.md)（主模块 **M2**） |
| **2** Provider | **DONE（D28）** | mock 双协议经 transport；18 门测；真 HTTP 包装可选 | [phase2.md](./phase2.md)（主模块 **M3**） |
| **3** Tools | **增量** | M4 permission + M6 workspace + **tools S1-S10** DONE；M5 git **Status DONE / Diff·Log 显式占位**（core.git diff/revwalk facade 缺口，反哺后收口，见 §1.3 M5） | 见 §1.3 M4–M7 |
| **4** Worktree | **DONE** | M7 worktree S1-S38：Apply L1 commits + L2 patch + three-way 全落地；49 门测 | 见 §1.3 M7 |
| **5** hooks | **增量** | M10 S1-S3（注册表 + 触发点接线）+ permission 六轮深化 | 见 §1.3 M10 |
| **6** TUI | **QUEUED（S1 主题切片 DONE）** | D27 三区+slash；呈现只 core.tui | 见 §1.3 M13 |
| **7** 反哺 | LATER | core gap 收口，穿插 | — |

---

## 3. 顺序纪律

1. **主节奏 = 模块序 §1.3**（M1 → M2 → …）；不跳过未稳定的底层去堆 Surface。
2. **一次一个主模块**；邻模块只读其公开 API 或测试桩。
3. Phase 用于验收与对外叙事；**不**用 Phase 当借口跨 5 个目录同时半成品。
4. 禁止未改本文件就开 TUI 全产品 / 真公网默认 CI / 14 模块空 shell。
5. API 冲突：先 CONTRACT / §7，再改本路线图，再实现。

---

## 4. 推荐下一刀（现在）

```text
M1 DONE -> M2 DONE -> M3 provider DONE（D28）-> M4 permission DONE -> M5 git DONE -> M6 workspace 父编排层 DONE -> M7 worktree lifecycle DONE -> M7 tools S1-S10 DONE -> M8 runtime 增量 S11-S16 DONE -> M10 hooks S1-S3 DONE -> **M9 config S1-S4 DONE（分层/发现/热重载/schema 校验）** -> **M12 server S1-S14 DONE（多客户端 + 并发 + 非阻塞控制面）** -> **下一刀 M13 tui** 或 M11 cli 深化
```

| 步 | 模块 | 做什么 | 成功标准 |
|----|------|--------|----------|
| **1** | **protocol** | ✅ 类型+Make/Validate/Codec/派生；`make test-protocol` | 36 测绿（P0/P1+mock 全回合）；无 IO；无 Message.tools；Role 闭集 |
| **2** | **session** | ✅ RecordMessage/bind/hidden/delete/ListRecent/fold；`make test-session` | 36 测绿；无 SysUtils |
| **3** | **cli**（薄） | `-r`/`-c`/`-s` 接到 session | 退出码 D23 0/1/2 |
| **4** | **provider** | ✅ tool/usage/Options + tool_choice + stop/BaseURL + **sampling extras + Retry-After**；`make test-provider` | **59** 测绿；无公网 |
| **5** | **permission** | ✅ 策略表 + Exec 命令主名 + Net host + 空 path + helpers；`make test-permission` | **35** 测绿；无 IO |

---

## 5. 专题索引

| 文档 | 挂靠 | 用途 |
|------|------|------|
| [vendor-protocols.md](./vendor-protocols.md) | M3 / Phase 2 | 适配器登记 |
| [core-http-gap.md](./core-http-gap.md) | M3 / 7 | SSE 客户端 |
| [core-tui-gap.md](./core-tui-gap.md) | M13 / 7 | TUI |
| [env-secrets-draft.md](./env-secrets-draft.md) | M3/M9 | 密钥 |
| [../module-registry.md](../module-registry.md) | 全程 | 允许依赖 |
| [discussion-roadmap.md](./discussion-roadmap.md) | 档案 | 定型史 |

---

## 6. 工程公约

```text
make code888
make test-phase1              # 集成回归（P1 子集）
make test-protocol            # M1 DONE：focused-gate + mock 全回合
make test-session
…
```

- 每模块测试目录：`tests/<module>/`（与 `docs/<module>/tests/focused-gate.md` 对齐）。
- `NEXTPAS_CORE` 覆盖 sibling core。
- 通用缺口 → **反哺 core**。

---

## 7. 文档维护

| 变更 | 改哪里 |
|------|--------|
| 当前主攻模块 / 模块状态 | **本文件 §0 + §1.3** |
| 产品 Phase 验收状态 | §2 + phaseN.md |
| 新 Dn | design-conventions §7 + CONTRACT |
| 模块允许依赖 | module-registry + bridge |

**权威：** 工程节奏 **§1 模块** ＞ 产品 **§2 Phase** 叙事；API 仍以 CONTRACT 为准。

---

## 8. 修订

- 2026-07-30：初版 Phase 叙事。
- 2026-07-30：改为 **module-first**；Phase 降为验收打包；下一刀 M1 protocol。
- 2026-07-31：protocol 文档旗舰收口（CONTRACT 公开 API/校验/编解码/稳定 Event kind；gate 与契约对齐）。
- 2026-07-31：M1 protocol **实现 DONE**（`make test-protocol` 全绿含 P0/P1 EDGE + mock 全回合；TOwnedJson + core.json；Role 闭枚举）。
- 2026-08-01：M4 workspace/permission **实现 DONE**（CONTRACT 吸收 `PermissionContext`/`need_confirm`；unit `code888.workspace.permission`；策略表 + Exec/Net 白名单 + 路径根内检查；`make test-permission` 20 测绿；全量 172 测绿）。
- 2026-08-01：M4 permission **深化** — Exec 白名单改匹配命令主名（不看 Spec.Name）；Net 改 host 精确/子域（拒查询串子串）；空 path deny；CallInput JSON 字段提取；公开 CheckPath/Exec/Net helpers；RegisterStrategy 同 class 覆盖；门测 **35** 绿。
- 2026-08-01：M4 permission **二次深化** — 移除冗余有 bug 的 `PathTraversalProtected`（编译错误+逻辑无效；`CheckPath` 前缀检查已覆盖 `..` 逃逸）；JSON 提取改用 `nextpas.core.json`（删手写 `ExtractJsonStringField`）；Exec 命令链 fail-closed（`&&`/`||`/`;`/`|`/`$()`/反引号/`>` → deny）；deny 规则优先于 allow（`ExecDenylist`/`NetDenylist`）；门测 **44** 绿；全量 **196** 绿。
- 2026-08-01：M4 permission **三次深化** — 受保护元数据路径（D-Deep4）：Write 拒 `.git`/`.code888`（含嵌套），Read 不受限；对照 codex `forbidden_agent_metadata_write`；门测 **50** 绿；全量 **202** 绿。
- 2026-08-01：M4 permission **四次深化** — Net endpoint scheme/host/port 三元组（D-Deep5，对照 codex HostApprovalKey）；deny 条目支持 host/host:port/scheme://host[:port] 精确匹配（对照 grok allow/deny 异构匹配）；NetHostFromInput 委托 endpoint（向后兼容）；门测 **56** 绿；全量 **208** 绿。
- 2026-08-01：M4 permission **五次深化** — 符号链接双拼写防护（D-Deep6）：`CanonicalRoot` 字段 + `CheckPath` 三参数重载（lexical+canonical 双前缀检查）；permission 不自调 IO（canonical 由上层 workspace 填充）；对照 codex `normalized_and_canonical_candidates`（比 codex 更分层干净）；门测 **60** 绿；全量 **212** 绿。
- 2026-08-02：M5 workspace/git **实现 DONE** - unit `code888.workspace.git`；OpenRepository/Status(index+workdir 双视角)/Log(HEAD)/Diff(空，core gap)/Close/Closed EGitError；只 uses nextpas.core.git；反哺候选记录（core.git 缺 diff facade + revwalk）；门测 **19** 绿；全量 **231** 绿。
- 2026-08-02：M6 workspace 父编排层 **实现 DONE** - unit `code888.workspace`；TWorktreeState 状态机（9 态）+ TWorkspaceOp（9 op）×CanDispatch 转换表（fail-closed）；Command/Event 总线（FIFO 可回放，失败含 op+error+recovery）；TWorkspace 编排器（Attach/Trust/CreateWorktree/BindWorktree/Apply/RemoveWorktree/RefreshStatus/CancelOp/SyncDirty）；逻辑根唯一所有权（Agent 不 chdir）；CancelOp 双向分离（D16：不杀 Agent / 不丢树）；IWorktreeLifecycle 接口注入（nil=stub OpFailed）；TAttachFunc 回调注入（nil=stub）；L3 dirty 默认关（D26）；三仓对照超越点：codex/grok/opencode 均无显式状态机+事件总线+CancelOp 双向分离；门测 **45** 绿；全量 **276** 绿。
- 2026-08-02：M7 worktree lifecycle **实现 DONE** - unit `code888.workspace.worktree`；`TWorktreeLifecycle` 实现 `IWorktreeLifecycle`，对接 core `IGitWorktreeExt`；托管目录 `.code888/worktrees/<id>/`（D14，仓库内非家目录）；materializer 策略（linked 优先，copy/cow 降级 linked，auto=linked）；碰撞解析（name→name-2→name-3，对照 grok label 碰撞）；CreateWorktree/RemoveWorktree/Apply（L1 commits via `CommitOnHead` / L2 patch 诚实未实现 / L3 dirty 关 D26）；fail-closed 清理半成品（capture-first）；**反哺 core.git**：修复 `git_worktree_is_locked` binding 签名（libgit2 1.9 双参数 `git_buf* reason`，原 binding 单参数导致连续 `AddWorktree` AV）；门测 **14** 绿（含实际 git worktree create/remove/L1 commit + 父编排层集成）；全量 **290** 绿。
- 2026-08-02：**反哺 core.git DONE** - nextPas core 仓库 commit `f563f1a`：`IGitWorktree` + `IGitWorktreeExt` facade（AddWorktree/LookupWorktree/ListWorktrees/PruneWorktree/CommitOnHead）；binding 补 git_worktree_* 全套 + git_repository_head_unborn + git_commit_free/git_tree_free；backend 加 RawHandle 访问器；门测 14 绿（含 AddWorktree 实际创建 linked worktree + CommitOnHead 实际提交）；worktree lifecycle IO 阻塞解除。
- 2026-08-02：M7 worktree **强化批次 A**（S1-S3/S5-S6）DONE - S1 路径遍历+symlink 逃逸防护（`IsPathInManagedBase`）；S2 跨进程 advisory lock（`.code888/worktrees/.lock` flock，三仓全缺）；S3 结构化错误 `TWorktreeOpFailed`+`TWorktreeRecovery`+`TFileConflict`；S5 Remove 三级降级；S6 碰撞解析增强（name→name-20→uuid8）；门测 worktree 22 + workspace 47 绿。
- 2026-08-02：M7 worktree **强化批次 B**（S4/S7-S10）DONE - S4 持久化层 `TWorktreeStore`（`.code888/worktrees.json` JSON + RebuildFromDisk 兜底）；S7 CancelToken + post-materialize cancel 检测（grok 风格）；S8 事件流序列化（`SerializeEvent`/`DeserializeEvent`）；S9 GC（`CollectGarbage` 按 last_accessed+kind 过期 + `ScanOrphans` orphan 扫描）；S10 结构化日志（JSONL `.code888/worktrees.log`）；**性能修复**：`ParseJson` UInt32 空数组下溢导致 91.5s→12ms；门测 worktree 25 + workspace 47 绿；全量 **303** 绿。S11/S12/S13 诚实占位（需反哺 core.git diff / core.fs CoW / 池化模型）。
- 2026-08-02：M7 worktree **S12 copy materializer** DONE - `MaterializeCopy` 用 `git clone --local`（独立 .git，hardlink 优化），对照 grok CreationMode::Standalone；超越：用 git 自带 --local hardlink，无需 core.fs CoW syscall；copy 隔离性测试（copy 提交不影响主仓库 HEAD）+ remove copy worktree 测试；门测 worktree **27** 绿；全量 **305** 绿。S12 cow 仍占位（需 core.fs btrfs/APFS CoW syscall）。
- 2026-08-02：M7 worktree **S12 cow materializer** DONE - `MaterializeCow` 递归 CopyTree 主仓库（排除 `.code888`），CoW 优先回退普通复制；**反哺 core.fs**：`platform_fs_clone_file`（Linux FICLONE ioctl / macOS clonefile / 回退 copy_file）+ `FsCloneFile`/`FsCopyTree` + facade `CloneFile`/`CopyTree`（nextPas commit `817e01d`）；对照 btrfs/APFS CoW；超越：跨平台 CoW 抽象，无平台分支；测试 CloneFile/CopyTree facade + cow materializer + cow isolation；门测 worktree **31** 绿；全量 **309** 绿。
- 2026-08-02：M7 worktree **S11 L2 patch** DONE - `Apply(amPatch)` 用 `git diff <base_ref> HEAD` 生成 patch，存 `.code888/patches/<name>.patch`；对照 codex apply_patch（文本 patch 提取/应用）；超越：patch 在仓库内自包含，不依赖家目录；用 git CLI（与 copy/cow/remove 兜底一致）；错误处理（无 active→recAttachFirst / diff 失败→recVerifyRef / 空 patch→recNone）；日志 APPLY_L2_PATCH 事件；门测 worktree **31** 绿；全量 **309** 绿。
- 2026-08-02：M7 worktree **S13 池化** DONE - `CreateSubagentWorktree` + `ListWorktrees` + `FindWorktree`；主 active 机制保留，子代理 worktree 并行存在（WtKind=wkSubagent），不抢占主 active（保存-恢复模式），GC 按 kind 过期（S9 CollectGarbage 已支持 kinds[] 过滤）；对照 grok WorktreeKind::Subagent；超越：主/子代理分离，主 active 不被子代理抢占；测试 subagent pool（主+多子代理并行）+ subagent GC by kind；门测 worktree **33** 绿；全量 **311** 绿。**M7 worktree S1-S13 全部完成**。
- 2026-08-02：M7 worktree **S14-S23 深化项全部完成** - 10 个深化项一次性推进：
  - S14 GC liveness guard：CreatorPid + IsProcessAlive + /proc/*/cwd 扫描；反哺 nextPas core commit 3fc357c99；fail-closed
  - S15 auto_gc + 双 throttle：MaybeAutoGc + meta KV stamp；GC Err 不 stamp
  - S16 per-kind TTL：CollectGarbageEx + TKindMaxAge + wkManual（never expire）
  - S17 接口面 + 日志对称 + version 校验：IWorktreeRegistry + WORKTREE_STORE_SCHEMA_VERSION + 全 op 日志对称
  - S18 启动对账 refresh：RefreshOnBoot + TRefreshResult
  - S19 stale git worktree prune：PruneStaleGitWorktrees，集成到 RefreshOnBoot
  - S20 ENOSPC 处理：recNoSpace + IsEnospcError + DiskFreeBytes
  - S21 池化 adopt：AdoptOrphan（幂等 + 安全检查）
  - S22 Snapshot/Rehydrate：SnapshotWorktree + RehydrateFromSnapshot（HEAD ref 校验）
  - S23 Apply 三方合并：amThreeWay mode（git merge-file --diff3 框架）
  - 门测 worktree 46 绿；全量 324 绿。M7 worktree S1-S23 全部完成。

- 2026-08-03：M7 worktree **S24-S30 第二轮打磨完成** - 审查发现 7 项深化补完：
  - **S24 三方合并补完**（修复 S23 占位失真）— `DoThreeWayMerge`：逐文件 `git show <base>/<HEAD>` 取 base/theirs，`git merge-file --diff3` 合并；冲突填 `TFileConflict` + `recResolveConflicts`（`b899212`）
  - **S25 Save/LogEvent/SetMeta 原子化** — `WriteAtomic`（tmp+rename）+ `StringToBytes`；LogEvent flock 序列化（`9468076`）
  - **S26 Upsert/Delete 返值检查** — 6 处丢失返值修正：清理路径 WARN 不阻塞；核心路径返失败（`47cb48b`）
  - **S27 ResolveName 异常反逻辑** — 原 except 直接 Exit（所有异常误判为"未注册"）→ `EGitError.ErrorCode <> -3 raise`（`d0d199f`）
  - **S28 Apply/SnapshotWorktree 加锁** — 防 Remove/GC 并发竞争（`ebc27de`）
  - **S29 空 except 块治理** — 12+ 空 except 加 DEBUG/WARN 日志（`a232216`）
  - **S30 接口面扩展 II** — `IWorktreeLifecycleExt`（10 方法）+ TWorktreeLifecycle 实现三接口面（`fa572e1`）
  - S31 进度事件 deferred（父模块 TWorkspace 职责）
  - 门测 worktree **48** 绿。
    S24-S30 序列对照三家工具：grok 单 trait 全方法集 vs code888 三层接口分层（核心/管理/扩展）；codex SaveWriteAtomic 同；opencode flock 同。
- 2026-08-03：M7 **S32 文档纠偏完成** - CONTRACT §5f S23 占位失真修正 + ARCHITECTURE ApplyMode 补 amThreeWay + focused-gate 实现增量覆盖矩阵追加。
- 2026-08-03：M7 worktree **S1-S33 全部完成** + worktree 子模块收尾。M7 worktree 部分逻辑闭环，剩余仅 tools 子模块。
- 2026-08-03：M7 worktree **S34-S35 第三轮审查打磨** 完成：
  - **S34 HEAD ref 校验 fail-closed 链式修复** — 审查发现 SnapshotWorktree + RehydrateFromSnapshot 链式 fail-open bug：snapshot git 失败写空 HeadRef → rehydrate 看到空 HeadRef 静默跳过校验（`311b50b`）。修复：三处 fail-closed（snapshot 取不到 HEAD 失败；snapshot 空 head_ref 失败；rehydrate git 取不到 HEAD 失败）。新增门测 `snapshot rehydrate empty head fail-closed (S34)`：构造 legacy 空 head_ref snapshot 验证 rehydrate fail-closed。
  - **S35 silent except 补 LogEvent** — store.pas 4 处 + worktree.pas AcquireLock 处 silent except 加 LogEvent 记 message（WARN/DEBUG 不阻塞主流程，便于调试）（`05e7356`）。补 store.pas uses nextpas.core.exception。
  - 门测 worktree 49 绿。**S1-S35 全部完成**：worktree 子模块彻底闭环，三处真 bug 已修复（S27/S33/S34），silent except 治理完成。
- 2026-08-03：M7 worktree **S37-S38 第四轮审查** 完成：
  - **S37 Dispatch 状态回滚防状态机卡死** — 审查发现 lifecycle 异常穿透时 FState 卡在 transient 状态（`f9f992f`）。修复：try-except 包裹 case 块，OldState 回滚 + Fail 记录。新增 workspace 门测 `dispatch state rollback on raise (S37)`。
  - **S38 TWorkspaceSnapshot 加 PendingWt 字段** — 可观测性增强：Snapshot 原不含 pending 字段，caller 看到 wsCreatingWT 但无知创建中 worktree（`84a2f23`）。补 BindWorktree 路径清空 pending。新增门测 `snapshot pending wt (S38)`。
  - 门测 workspace 49 + worktree 49 = 98 绿。**S1-S38 全部完成**：4 处真 bug 已修复（S27/S33/S34/S37），silent except 治理完成，可观测性增强，全量 328 绿。
- 2026-08-04：M7 tools **S10 审批流程 DONE** — `TApprovalStore` + `TConfirmCallback`（protocol 层）+ `MakeApprovalKey`/`ApprovalStoreHas`/`ApprovalStorePut`/`EmptyApprovalStore`；runtime 加 `FApprovalStore`/`FConfirmCallback` 字段 + `SetApprovalStore`/`SetConfirmCallback`/`GetApprovalStore`；工具循环 `Decide` 后插审批门（四分支：缓存 approved/denied + 回调 + 无回调）；permission `StrategyRead` 对未信任设 `NeedConfirm = not Ctx.Trusted`；确认原因由运行时生成（permission policy / tool capability）；protocol 门测 48 绿（+4 S10 store/key）+ permission 门测 60 绿（+NeedConfirm 断言）+ phase1 门测 27 绿（+4 runtime 集成：approved/denied/cached/callback-fail）；对照 codex ApprovalStore（code888 用运行时内存+完整输入键，不哈希不跨会话——更保守）。
- 2026-08-06：M12 server **S14 非阻塞控制面 DONE** — 长 turn 进行中连接读循环不阻塞；turn/cancel 立即并发打断、state/get 稳定读。读写分离：每连接处理器读 socket + 派发，响应/事件入连接出站队列（复用 core `IChannel`，`TConnSink`/`PFrame` 薄封装）→ 独立 writer 线程写 socket（grok `io::split` 式）；turn/run 异步（daemon handler 提交池任务 `RunTurnAsync`，ADeferred 防 loop 兜底 -32601）；gate 语义：turn 过 gate（串行）、state/get 过 gate（稳定读）、cancel 不过 gate（并发打断）。**M8 runtime 小改动**：`RequestCancel`（线程安全：打断 `ICancellationSource` token + 原子置 asCancelled，不写 FSession）+ `CancelPending`（turn 任务自身线程落 cancelled 事件，规避跨线程磁盘写）；`Rt.Cancel` 复用 `CancelPending`。三仓对照：codex 服务端纯串行（cancel 被阻塞，拒）/ opencode Fiber.interrupt 真打断（借）/ grok 读写分离 + channel 单写者（借）；threadvar GDaemonConn 退役 → `FSink` 显式回投；GPool nil（cli/测试）回退同步直写。mutation（cancel 过 gate 串行 → 非阻塞门测挂死红）；门测 test_agent +1 → **29** 绿；全量 **489**。性能：20 并发客户端 ×6 请求 0.42s 全完成零错误（跨 session 全并行，gate 逐 session 无全局锁）。
- 2026-08-06：M12 server **S13 同 session 跨连接串行 DONE** — 新单元 `code888.server.gate`：per-session 排号制 ticket 门闩（TSessionGate{Mut,Cond,Next,Grant} 堆分配防数组移动悬垂 + TSessionGateTable 懒建条目/自旋锁短临界）；严格 FIFO 无 owner 状态、condvar 阻塞零空转、无竞争快路径 ~100ns；create/turn 过门闩（finally 异常安全）+ turn 锁内 reload 判定（`CountEventLinesOnDisk > LoadedEvents` → ReloadEntry 重建入口：旧 Rt/Sess/Hooks Free → OpenOrCreateSession → BindEntry）——后到连接看到先到结果；daemon/cli stdio 共享 Gates 表。三仓对照：codex exec-server 活跃连接拒绝 -32010 + 30s TTL 恢复（tokio Mutex map）/ opencode v2 run-coordinator join 排队合并（Deferred.await done + wake 合并 1 位 + SQLite durable）/ grok leader 软独占（session_driver 只约束 driver-only 反向请求 + 断连顺位转移 + live 缓冲回放）；**拒**拒绝式（客户端无重试恢复）、**拒** join 合并（请求-响应模型无合并语义）、**拒** driver 独占（无反向请求通道）、**拒**广播（S12 事件只回本连接）；性能动机：跨 session 并行、无锁读路径（state/get 不入闩）。mutation 双验证（去 acquire/release → 红；去 reload 判定 → 红）；门测 test_agent +1 → **28** 绿（双服务器 + IThreadPool(2) 真并发 + TBlockProvider 阻塞同步）、test_daemon +1 → **7** 绿；全量 **488**。调试记：① 服务端行为全部正确——真并发冒烟 50% 失败根因 = **测试客户端无跨调用缓冲**（粘帧时丢弃 rest：reload 方收 session_end+session_start+turn 响应 3 帧粘包丢帧超时，非 reload 方 1 帧即过 → A/B 随机成败）；修复 Python BufferedFrameReader → **8/8 并发全绿**；② TryReadFrame 剥帧头（DecodeJsonRpcMessage 不能直接吃带 Content-Length 头帧）；③ TBlockProvider class 引用 + SetProviderOverride 接口引用 = 双重释放 AV → 接口引用不手动 Free；④ clean 全量重编后 build/lib 出现坏 ppu → 编译器读 ppu 内部 AV（`nextpas.core.test.config.pas` 编译崩）——`rm -rf build/lib` 重编恢复（FPC 3.3.1 增量状态偶发）。
- 2026-08-06：M12 server **S12 多客户端并发 DONE** — GDaemonConn/GAgentNotifier 全局 var → threadvar（每 worker 线程独立连接句柄+通知器，天然隔离并发连接）；RunAgentDaemon 改 Accept 循环 + 每连接 Pool.SubmitDirect（ThreadPool(0)，record 堆分配避免栈覆盖）；program 入口补 nextpas.core.thread.init。三仓对照：codex actor 单事件循环+每连接 task / opencode RunCoordinator 按 key 串行 / grok leader 单事件循环+每连接 handler（皆 async 事件驱动）→ 选 thread-per-connection + threadvar（Pascal 原生，比查表路由更简）；拒请求 id 命名空间重写（每连接独立 loop）、拒 driver 独占（留 S13）。mutation（GDaemonConn 全局化 → 并发门测挂死红）；门测 test_daemon +3 → **33** 绿；全量 **283**。调试记：池 worker 复用时 threadvar 残留——任务入口重置覆盖；SubmitDirect AData 须存活到任务完成（栈地址循环覆盖 bug → 堆分配）。
- 2026-08-06：M12 server **S11 TCP daemon DONE** — `code888.server.daemon`：`ServeAgentConnection`（单连接独立 TAgentServer + 全局连接句柄适配 TJsonRpcIo + RunJsonRpcLoop，进程单连接对齐 GAgentNotifier）+ `RunAgentDaemon`（TcpListen → Accept 循环 → 服务 → 关闭）；cli `server daemon [--addr] [--port]`（缺省 port=0）；对端断开/Server.Free 的 session_end 写失败静默（ENetworkError）；对照 codex/opencode 无 socket server 落地（拒绝 opencode HTTP+session 复合体）；mutation（去 RunJsonRpcLoop → 3 门测红）；门测 `tests/server/test_daemon.lpr` +3 → **30** 绿；全量 **483**。调试记：SetLength 扩展区未初始化垃圾误导 TryReadFrame 帧长判断致客户端永久等待——测试缓冲须精确收缩（服务端 Chunk+Move 无此问题）。
- 2026-08-05：M12 server **S10 注入截断 + 总预算 DONE** — 单文件 32 KB 截断（标记对齐 tools）+ 次 turn 128 KB 总预算（原始大小计，超限跳过）；文档表与磁盘回退统一组装点；对照 opencode 预算管理（借）+ tools S4 截断格式（借）；mutation（截断恒等化 → 红）；门测 +2 → **27** 绿；全量 **480**。调试记：多帧输入必须逐帧 FramePayload（整串打包 = 非法 JSON 拼接 → 诊断文档）；测试断言前确认 RunJsonRpcLoop 调用未在重构中丢失。
- 2026-08-05：M12 server **S9 files 磁盘回退 DONE** — 未打开文档 file:// 解析 → session root 内才 ReadFileText（越界/缺失跳过）；文档表优先；双引号经 JSON 转义还原；对照 codex @file 磁盘读（借）/ opencode root 校验（借）；mutation（去回退 → 红）；门测 +3 → **25** 绿；全量 **478**。调试记：core TJsonValue 为裸指针 record——Default 后 FIdx=0 不等于 JSON_NODE_NONE($FFFFFFFF) 被当节点 0 → nil FDoc 崩溃；且 JsonParse 临时文档悬垂——统一 TmpDoc 持有。
- 2026-08-05：M12 server **S8 文档注入 turn DONE** — turn/run 可选 files:[uri]；S7 文档表内容组装 <file> 块拼入 prompt（runtime 零改动薄编排）；未打开跳过；响应加 injected；对照 opencode @file 引用 server 层注入（借）；mutation（去拼接 → 红）；门测 +3 → **22** 绿；全量 **475**。调试记：固定 home 的 session 持久化使 mutation 误绿（历史跨运行累积）——测试隔离 home 后才现真红。
- 2026-08-05：M12 server **S7 LSP textDocument 文档注册表 DONE** — server 级 FOpenDocs（didOpen 全量注册 / didChange contentChanges 末项全量替换 / didClose 移除；坏 uri 静默忽略）；capabilities 声明 textDocumentSync；code888/documents 查询；对照 opencode LSP document 状态（借注册表+capabilities），拒绝语法语义（无解析器需求）；mutation（去 didOpen 注册 → 2 门测红）；门测 +4 → **19** 绿；全量 **472**。调试记：通知分支在 P 赋值前（需自解析 params）；LSP didChange 的 contentChanges 与 textDocument 平级。
- 2026-08-05：M12 server **S6 turn/cancel + state 字段 DONE** — 共享校验区并入 cancel（-32602 对齐 turn/run）；`Rt.Cancel`（M8 S14 语义：写 session_state 事件 + asCancelled）→ null 幂等；`state/get` 增补 state 字段（D24/VSCode 回显）；对照 codex agent SDK abort（借校验+幂等）/ opencode lifecycle state（借状态回显）；单线程模型取消 = 标记+事件（并发打断 runtime 已有）；mutation（去 cancel → state 门测红）；门测 +3 → **15** 绿；全量 **468**。
- 2026-08-05：M12 server **S5 工具装配 + 工具事件 DONE** — `SetToolsEnabled`（默认关；开 → `RegisterPhase3Tools` + `ListToolSpecs` + `DefaultPermissionContext`）+ `SetProviderOverride`（测试注入；nil=fake 兜底）+ 默认审批 `DefaultServerConfirm`（只读自动放行；S10 后非 Trusted read 需确认）；tool_use/tool_result 事件经 S4 hooks 自动推送（零新代码）；对照 codex/opencode 内置集（借开关装配点）；mutation（禁用装配 → 工具事件门测红）；门测 +2 → **12** 绿；全量 **465**。调试记：脚本 provider 第二步 message_end 后不可再挂 delta（ApplyStreamDelta build already terminal）；测试帧扫描按含 assistant 的最后一个 rkResult 而非固定帧数。
- 2026-08-05：M12 server **S4 code888/event 事件推送 DONE** — `TAgentServer` 加写端 + `EmitEvent`；每 session 一个 `THookRegistry` 全类型注册，回调经全局 `GAgentNotifier`（Handle 入口接管/退出恢复；多实例不串扰）；session_start 先于 create 响应、session_end 随退出推送；cli 传 stdout 写端；对照 codex EventMsg 总线（借事件带会话路由）/ opencode 通知先于响应（借同写顺序）；mutation（禁用事件写 → 门测红）；端到端三帧验证；门测 +2 → **10** 绿。调试记：测试输入漏包 FramePayload → 帧解析空转（教训：内存传输测试统一经 `FramePayload` 包装）。
- 2026-08-05：M12 server **S3 session 池 + code888/* 方法 DONE（agent 能力接入 LSP）** — `TAgentServer`：每 session 独立 TRuntime（隔离，ARCH 写死）；`session/create`（幂等/自动 id）、`turn/run`（-32602 校验/-32603 内部错/响应 `{assistant}`）、`state/get`（计数）；transport handler 加 `AUserData` 透传（Pascal 无闭包，最小侵入）；cli `--stdio` 换 AgentServer；对照 codex agent SDK 多 session（借每 session 独立视图）/ opencode sessionId 显式路由（借）；mutation（去未知 session 检查 → 红）；端到端一连接 create→turn→state 全通；门测 **8** 绿。
- 2026-08-05：M12 server **S2 stdio 传输 + 消息循环 DONE** — `code888.server.transport`：`TJsonRpcIo` 函数指针注入（测试内存/产品 `platform_console_*`）+ `RunJsonRpcLoop` 零 LSP 语义（decode 失败 → -32700 尽力取 id；handler 无响应的 request → -32601；坏帧/EOF/AStop → 终止；跨帧缓冲修复多帧输入不丢）；cli `server lsp --stdio` 真接线（initialize → 空 capabilities、shutdown/exit → 停），无旗标 → 1；对照 codex agent SDK stdio 读循环（借）/ opencode 传输与 handler 分离（借，语义不进循环）；mutation 双点（去 -32700 分支/去 -32601 兜底）均红；端到端 printf 帧验证 initialize/nope/shutdown；门测 **7** 绿。
- 2026-08-05：M12 server **S1 JSON-RPC 消息层 DONE** — `code888.server.rpc`：四类消息编解码（id string/int、params/result/data 原始 JSON）+ LSP Content-Length 帧（增量 feed、半帧等待、多帧一次吐、坏头/非数字/超长 → 连接级 fatal、8 MiB 防御）；严格校验（缺 jsonrpc/非对象/error 缺 code/message/双 result+error/非法 id → -32600；无 id method = notification 按规范）；对照 codex agent SDK stdio 帧（借 LSP 规范）/ opencode server 增量解析（借）；mutation（去 error 完整性 → 拒绝测试红）；新门测 `tests/server/test_rpc.lpr` **9** 绿 + Makefile `test-server` 并入全量。
- 2026-08-05：M11 S2 cli **analyze --tools 装配 DONE** — `--tools` 布尔旗标任意位置提取（不进 prompt）→ `RegisterPhase3Tools`（幂等，6 内置工具）+ `SetTools(ListToolSpecs)` + `SetPermissionContext(DefaultPermissionContext)`（M4 默认）；exec 保持 Phase 3 拒绝桩（安全默认，显式 enable 留后续刀）；对照 codex exec/read/write/list 内置集（借）/ opencode run 默认携带工具（借）；mutation（注释 exec 注册 → tools 门测红）；tools 门测 +1 断言（幂等）→ **33**、phase1 +1 冒烟 → **55** 绿。
- 2026-08-05：M11 cli **analyze 真跑 DONE（M1-M11 首次产品闭环）** — `code888 analyze <prompt…>`：Rest 拼接 prompt（空 → 1）→ `OpenOrCreateSession(Home, cwd, 'cli-analyze')` 复用 → provider 注册表解析（空表 `EnsureFakeRegistered` 兜底，零网络、无公网 CI）→ `RunTurnText`（`SetTools([])` 纯对话，工具注入留后续）→ 打印末条 assistant 文本 → 0；`ERuntimeError` → 1；对照 codex `exec` / opencode `run` 一次性非交互执行（借）；mutation（禁用 RunTurnText → 消息落盘测试红）；phase1 +2、改 1（analyze stub 2 → 真跑 0）→ **55** 绿。
- 2026-08-06：M9 config **S4 值校验 DONE** — `TConfigSchema`（`TConfigRule`：Key/Kind/Required/Min/Max/Enum/Pattern）+ `TConfig.Validate(ASchema, AStrict)`：已存在值校验类型（`TryGet*`）、范围（Min/Max）、枚举、必填缺失、可选正则（core `RegexIsMatch`）、`AStrict` 未知键；缺失非必填不报错（§4 不变量 3 保持）；复用 core `GetKeys`/`Has`/`TryGet*`。cli `--config` 加载后跑 `BuildCliConfigSchema`（agent.max_rounds/token·tool_budget/compaction_budget/retry_*），坏值/越界 → `error: config: <key>: <reason>` + 退出码 3。三仓对照：opencode Effect Schema 严格 decode（借「错即报 + 未知键报错」）/ codex 双层 Constrained + 严格模式未知键（借「显式违规报错 vs 隐式默认」+ strict 可选）/ grok 全软失败（拒：值合法但越界应能报错）；**拒** serde/Effect 重依赖（code888 动态 Getter，core `TryGet*` 足够）。mutation（去枚举校验 → 枚举门测红）；config 门测 +8 → **17** 绿；全量 **497**。调试记：FPC `for` 循环变量在循环后**未定义**（不能靠 `J > High` 判 no-match）——枚举匹配改用 `while` 循环保证 `J = High+1`。
- 2026-08-05：M9 config **S3 自动发现 DONE** — `DiscoverConfigLayers` 纯函数（存在/缺失/顺序/坏文件仍列出）+ cli 自动组合 用户级 `<Code888Home>/config.toml` → 项目级 `<cwd>/.code888/config.toml` → 显式 `--config`（最高优先），坏层 → 退出码 3；对照 codex `~/.codex/config.toml` + 仓库级自动合并（借）/ opencode 全局+项目发现（借）；mutation（删 Exists 过滤 → 门测红）；config 门测 +1 → **9**、phase1 +1 → **54** 绿。
- 2026-08-05：runtime **ApplyConfig DONE（M8/M9 集成）** — `TRuntime.ApplyConfig(cfg)`：TOML 键 → 编排 setter（max_rounds/token·tool_budget/compaction_budget/retry_*，缺失键不改）；对照 codex config→agent 参数映射（借）；mutation（删 max_rounds 映射 → 门测红）；phase1 +2 → **53** 绿；config 从「校验壳」升级为「行为驱动」。
- 2026-08-05：M11 cli **--config 接线 DONE** — `--config <path>` 任意位置提取（重复/缺值 → 1）+ TOML 加载校验（失败 → `error: config: …` + **退出码 3**，成功静默）；config 第一个产品消费者；对照 opencode 显式 --config 旗标（借）/ codex 自动发现（拒，留 M9 S3）；mutation（去捕获 → 异常逃逸测试红）；phase1 +1 → **51** 绿。
- 2026-08-05：M9 config **S2 分层 merge DONE** — `TConfig.Create(const ALayers: array of string)` 重载（≥1 层，后层覆盖前层，core `MergeFrom`；任一层失败 → `EConfigError`）+ 热重载重建全层（`Rebuild`，底层值保留）；对照 codex default→global→local→project 顺序覆盖语义（借）；mutation（删 MergeFrom → 层测试全红）；config 门测 +4 → **8** 绿。
- 2026-08-05：M9 config **S1 TOML facade DONE** — `code888.config.TConfig`：TOML 加载（core `cfToml`，失败 → `EConfigError`）+ 强类型 Getter（点路径嵌套 + 缺省值）+ `ToJson` + `Watch`/`CheckReload` 热重载（成功重载才回调，坏 TOML 捕获保持旧配置）；对照 codex config.ts（借文件加载+热重载；拒本刀做分层 merge）/ opencode（借强类型读取；拒 JSON 格式，契约锁 TOML）；mutation（default 失效/坏重载抛错 → 门测变红）；config 门测 +4；Makefile 新增 `test-config` 并入全量。
- 2026-08-05：M10 hooks **S3 WorkspaceEvent 接线 DONE** — `TWorkspace.SetHookRegistry` + `Emit` 单点触发（10 种事件全经此入口，零遗漏）；kind=事件名、payload=序列化事件、Session=nil；nil=关闭（默认零行为变化）；对照 codex EventMsg 统一事件总线（借"全部变更经总线"）；mutation（禁用触发 → 测试红）验证；workspace 门测 +1 → **50** 绿。
- 2026-08-05：M10 hooks **S2 触发点接线 DONE** — `SetHookRegistry`（注入，nil=关闭，默认零行为变化）+ `FireHook` 统一入口（自增事件 id + protocol TEvent）；五触发点：BindSession→`session_start`、Destroy→`session_end`、预算触顶→`budget_exhausted`、工具执行前→`tool_use`（严格早于执行体）、完成后→`tool_result`（串行+并行两路径，JsonBuilder 载荷）；仅实际执行工具触发（deny 不触发）；对照 opencode 事件命名与载荷（tool 含 name/input/result）/ codex 阶段点语义 / grok 状态点 emit；mutation 三处（删 Pre/删 Budget/删 SessionEnd）全捕获；phase1 +4 → **50** 绿。
- 2026-08-05：M10 hooks **S1 注册表 DONE** — `code888.hooks`：六值 `THookType` + `THookContext`（`Event: TEvent` 经 protocol 通道 + 只读 `Session`）+ `RegisterHook`/`DeregisterHook`（单调 HookId）/`Fire`（同步注册序 + 快照重入 + 异常隔离）+ `CountFor`；对照 codex command hooks（借旁路可观测，拒跨进程 JSON）/ opencode plugin hooks（借阶段事件语义，拒 veto）/ grok event 管道（借异常隔离，拒 actor 队列）；mutation 验证（异常 break / 注销 no-op / 倒序 → 门测全红）；hooks 门测 +19 断言；Makefile 新增 `test-hooks` 并入全量门测。
- 2026-08-05：M8 runtime **S16 assistant 流观察者 DONE** — `TAssistantStreamCallback` + `SetAssistantStreamCallback` + `DrainCompletionObserved`：拉取流时按到达顺序回调每个 delta（nil=关闭），同时收集数组完整喂 `FoldStreamDeltas`（Fold/预算/重试/压缩语义零变化）；三处 LLM 调用全部观察（首次推理、re-infer、压缩摘要）；对齐 tools OnStream 模式（S9）；对照 codex EventMsg 流 / opencode stream events / grok sampler events；mutation 验证（禁用回调 → 3 个观察者测试全红）；测试 +3；phase1 门测 **46** 绿。
- 2026-08-05：M8 runtime **S15 上下文压缩 DONE** — `SetCompactionBudget`（默认 1）+ `CompactionSucceed`：`lecContextOverflow` 触发同一 Provider 摘要调用（`mrSystem` 压缩指令 + 全历史，无工具；OpenAI system role / Anthropic system 块已支持），空摘要或异常 → Failed + 原错误；摘要以 `mrSystem` 记录 + `session.Compact(12)` 截断（尾部窗口保 tool_use/tool_result 配对）；`BuildMessages` 共用组装（主路径与压缩重试不漂移）；预算内重试，耗尽 → Failed + 抛出；对照 codex compact.rs / opencode compaction.ts / grok threshold（借摘要替换历史 + 尾部窗口 + 有界预算；拒 remote compaction / prefire 两遍压缩 / 百分比阈值）；mutation 验证（禁用压缩分支 → 3 个压缩测试全红）；S14 context overflow 测试显式 `SetCompactionBudget(0)` 保持「重试层不重试」语义；测试 +4；phase1 门测 **43** 绿。
- 2026-08-05：M8 runtime **S14 Provider 有界重试 DONE** — `SetProviderRetryPolicy` + `RequestCompletion`（首次推理与 re-infer 共用）+ `ProviderErrorRetryable`（只重试 lecRateLimited/lecTransport，context overflow/认证/协议坏帧不重试）+ `ProviderRetryDelayMs`（RetryAfterMs 优先，否则 initial*2^(attempt-1) 封顶）+ `AppendRetryEvent`（JsonBuilder 构造 session_state payload：state/retry_attempt/retry_max/error_code/delay_ms/reason）+ `FTurnCancel` 取消令牌（退避等待可被 Cancel 打断，不再调用 provider，状态 Cancelled）；对照 codex responses_retry / opencode session-retry / grok sampler-retry；超越：唯一共享入口杜绝两处错误处理漂移 + 取消令牌而非真 sleep；mutation 验证（禁用 transport 重试 → re-infer 测试红）；测试 +8（429/transport/context-overflow/rety-after 事件/退避封顶/退避取消/re-infer/耗尽）；phase1 门测 **39** 绿。
- 2026-08-05：M8 runtime **S11-S13 DONE** — S11 `SetBudgetLimits`/`DeductBudget` 预算执行：每轮推理后扣 tokensUsed、工具轮后扣调用数，超限或耗尽即停（`FBudgetHit` 标志 + `BudgetIsExhausted` 双检查，循环内 re-infer 后也扣）；S12 Provider `ECore` 异常 → `Failed` + `session_state(failed)` Event 后原样重抛（`EBudgetExhausted` 除外）；S13 `MaxToolRounds` 步数上限：剩余 tool_calls 以 `step limit reached: N rounds` 回填错误不再 re-infer；对照 codex token_budget / opencode maxSteps；超越：预算用 provider usage 实报实销（fake deltas 带 HasUsage）而非固定步数；测试用 `TRepeatProvider`/`TErrorProvider`（每轮同批 tool_use + usage 10/2）；调试排障：`BudgetDeduct` 超限 raise 不扣减导致 `BudgetIsExhausted` 恒 False（引入 FBudgetHit）+ re-infer 后漏扣（CallCount 6→2）+ 测试空 LogicalRoot 触发 S10 needs-confirm 拦截（补 tmpdir+Trusted）；runtime CONTRACT 增补预算/错误/步数契约；phase1 门测 **31** 绿；全量 **384** 绿。
- 2026-08-07：**审计 P2 文档同步批次 DONE** — GitDiff/Log 占位显式化，消除「占位+DONE 并存」：M5 行改「**DONE（Status）/ Diff·Log 占位（非 DONE）**」（core.git 未绑定 diff/revwalk facade，反哺后收口）；Phase 3 行同步；D25 改「GitDiff 显式占位（非必达）」；tools CONTRACT §4.1 GitDiff 行「3 必达」→「占位（非必达）」；design-conventions §9 Phase 表、discussion-roadmap D25 档案、tools focused-gate D25 引用同步。纯文档，无逻辑变更。
- 2026-08-07：**审计 P3 文档同步批次 DONE** — 消除文档×代码漂移：① ROADMAP §0/§1.3/§2 状态校准（config/server DONE、tui 增量、hooks 六枚举五触发点、worktree S1-S38、Phase 3 增量/4 DONE/5 增量/6 QUEUED+S1、M5 GitDiff 诚实占位备注）；② design-conventions §9 Phase 表 + D22 冻结文本同步；③ cli help 文本（analyze 真跑 / server lsp / daemon）与退出码表 + cli CONTRACT 枚举真值（会话旗标占枚举值）+ §4 真跑行；④ version.pas `CODE888_PHASE='phase3'`；⑤ TUI 三套→五套（theme.pas 注释 + DESIGN.md）；⑥ provider CONTRACT（ILLMCompletion.LastError 删除、ChatCompletion 两参）；⑦ protocol CONTRACT 补 S6/S8/S10 符号（TToolExposure/TToolCapabilities/MakeToolSpecEx/Cap/DefaultToolCapabilities/ApprovalStore/TConfirmCallback）；⑧ server CONTRACT（`session/load` 未实现标注、`server daemon` 独立子命令、RunLspStdioServer/RunAgentDaemon 真实入口、未实现清单诚实化）；⑨ registry 补 worktree 的 core.process 依赖登记；⑩ session CONTRACT `TSession = class`、tools CONTRACT TToolInvoke 真签名、worktree CONTRACT apply_mode 补 three_way、workspace CONTRACT 事件表补 StatusChanged、config CONTRACT 命名（nextpas.core.config）。纯文档 + 3 处 cli/version/theme 注释文本；无逻辑变更。
- 2026-08-08：**P8 性能批次 DONE** — 一组跨模块「预分配/免拷贝/免重复解析」性能优化 + **审查发现并修复 2 处 P8 引入 bug**：
  - `perf(session)` SnapshotOf 轻量视图：直接共享消息数组免逐条深拷贝（O(n·m) → O(1)）；安全依据 = FMessages 元素从不在位改写（所有写入前必有 SetLength COW 复制），门测全绿
  - `refactor(provider)` tool args 碎片用 core `IStringBuilder` 累积，消除逐 chunk 字符串拼接 O(n²)（anthropic partial_json / openai arguments 双路径）
  - `refactor(server)` P8d 解码文档复用：`TJsonRpcMessage.ParamsDoc` 携带解码期文档，handler/Encode 免二次解析；手工构造消息（ParamsDoc=nil）走原兜底；test_agent 手工改写 Method/Params 后显式清 `ParamsDoc := nil`
  - `refactor(runtime)` 工具可见性过滤两遍法 + ExecTasks 预分配上限（=tool_calls 数，TaskIdx 顺序写）取代逐条 SetLength 扩容
  - `refactor(workspace)` GC/对账数组预分配上限 + 就地紧凑（读游标 I + 写游标 J 取代 while+Move+SetLength 的 O(n²) 搬迁）；DoThreeWayMerge 冲突数组预分配
  - `refactor(cli)` BuildCliConfigSchema 两遍法（Keys 一次 SetLength）
  - `feat(tui)` 主题三套→五套（+catppuccin-mocha/tokyo-night）+ `TTuiPopupTheme` 弹窗专属 8 token（M13 S1 增量，DESIGN.md §9 同步）
  - **审查修复**：① runtime `VisibleTools` 局部变量未初始化（FPC 无 `{$INITLOCAL}`，垃圾值 → `SetLength` 异常/超大分配，间歇性）→ 计数前显式清零；② worktree `DoThreeWayMerge` 冲突数组按 `#10` 计数，文件列表末尾无换行时上限偏小 1 → 冲突越界写（实测当前 git 输出带尾部 `\n` 未触发，属防御修复）→ 预分配 `LineCount + 1`
  - 仓库卫生：`.playwright-mcp/`（工具缓存）入 .gitignore；TUI 预览 PNG 移入 `docs/tui/preview/`
  - 全量门测 **503** 绿
- 2026-08-08：**P9 质量批次 DONE** — 两轮全仓审查（悬垂引用/并发竞争/样板收敛/契约一致性）+ 反哺 core 候选收集：
  - `fix(session)` LoadSession 缺根名/EnsureTrack 坏目录悬垂引用（TOwnedJson 悬垂 IJsonDocument）→ 持有文档根/复制子树；`FixupSessionRoot` 单点化
  - `refactor(session)` 工作区 key 三处拼接收敛单点（模块约定）→ 反哺 core 候选（`nextpas.core.path`）
  - `refactor(server)` SSE 读 body 复用 `ReadAllBody` + provider `ReadAllBody` 手写循环 → `IStringBuilder` 累积消 O(n²)
  - `refactor(permission)` `TrimSpaces` 手写副本 → core Trim（语义超集更安全）
  - `fix(agent)` **表锁**：处理线程（create/cancel/state/didOpen，gate 外）× 池任务线程（turn，gate 内 ReloadEntry）共享 `FEntries`/`FOpenDocs` 数据竞争（SetLength 扩容 vs 遍历、Rt class 引用替换 vs 读取 → 悬垂）→ `FTableMut` + FindUnlocked/Find 拆分 + cancel 锁内 RequestCancel + `GetOpenDocText` 锁内重读；gate→table 锁序单向无环
  - `refactor(cli)` `-r/-c/-s` 会话旗标三分支收敛 `SetSessionMode`
  - `fix(protocol)` ToolResultToBuilder 与 PartToBuilder error 发射条件不一致 → 统一（Ok=true+Error 非空不再丢）；TryMessage/Event/StreamDelta/ToolSpec FromJSON 4 处样板收敛 `TryParseRootObject`（ADoc out 交还调用方防悬垂）；空 id 重复 tool_use_start 绕过拒绝 → 显式扫描；capabilities 死分支 if/else；Make*Part 重复 Kind；ParseToolResultFields 冗余二次判断；回归测试 ×2
  - 审查清理：config/hooks/tools 的 except 均有意注释；protocol 8 项发现修复 6 项（EmptyOwnedJsonObject 契约内保留、JsonObjOrEmpty 低价值跳过）
  - 全量门测 **507** 绿（16 目标全绿）
- 2026-08-09：**反哺 core + Exec 真执行 DONE**：
  - **反哺 core（nextPas core `8bac11718`）**：`nextpas.core.http.sse.ParseSSE` 客户端读解析（规范对齐：空行分帧/多行 data `\n` 拼接/每行去一前导空格/event·id·retry 字段/comment 忽略/无 event 默认 message/EOF 残余帧发射/空 data 帧丢弃）；写端→读端真实往返 + 边界测试（core `test_http_sse` 15→21 绿）；`code888.provider.sse` 降为薄包装（-70 行）；`core-http-gap.md` P0 项关闭
  - **path 收敛**：`EncodeWorkspaceKey` 手写 22 行 percent 编码 → core `UrlEncode`（RFC 3986；旧实现多编码 `~`→%7E，真实输入 GetCwd/绝对路径不含 `~`，行为零变化；`_default` 兜底保留）
  - **M11 cli/tools Exec 桩 → 真执行**：命令提取 command/cmd、命令链 fail-closed 防御（工具层兜底）、首 token 主名校验 + `TryLookPath`、分词（空白 + 单/双引号组，**绝不经 sh**）、`RunIn`（cwd=LogicalRoot、64 MiB 上限 core 兜底）、超时/非零退出 → error result（stderr 优先）、S9 流式整块回投；白名单仍为配置语境（`DefaultPermissionContext` 空 = 全拒，安全默认）；门测 6 个 exec 场景（链拒绝/缺命令/找不到/未闭合引号/成功/退出码）→ tools **38** 绿
  - 调试记：FPC 局部 record 不自动清零（无 `{$INITLOCAL}`）——测试 `Ctx.OnStream` 垃圾指针误过 `Assigned` 调回调 AV；runtime 本就全字段初始化，测试统一 `Default(TToolContext)`
  - 全量门测 **513** 绿（16 目标全绿）
- 2026-08-09：**文档体系强化 DONE**（对照 codex/opencode/grok-build：三家均无独立 wiki 系统，事实源都在仓库 markdown；opencode 有 glossary 目录 → 借鉴）：
  - **修漂移**：docs/README.md phase1x「NEXT」→「DONE」、phase2 补 D28 状态（文档地图过期点清零）
  - **新增 `docs/glossary.md` 术语表**：D1–D28 决策编号（索引 + 一句话，权威 = design-conventions §7 冻结表）/ M1–M13 模块编号（权威 = ROADMAP §1.3）/ S 编号语义（worktree S1-S38、tools S1-S10、server S1-S14、config S1-S4、hooks S1-S3）/ 架构缩写（workspace-key、events.jsonl、gate、sink、threadvar、focused-gate、NeedConfirm…）
  - **新增 `docs/user-guide.md` 用户手册**：构建 / 命令表（version/help/analyze/server lsp/daemon + 旗标 -r -c -s --config --tools --stdio）/ 退出码 0-3 / 概念速览（会话、workspace-key、fake provider、工具默认关）/ 快速上手 / 安全默认（Exec 白名单空=全拒）
  - **architecture/overview.md 补 Mermaid 依赖图**（两层五平面图式化）
  - **docs/README.md MOC 升级**：先读顺序加入口文档 + superpowers 档案区（specs=设计动机、plans=落地步骤，**非权威**）+ 术语/用户入口表
- 2026-08-09：**M13 S4 虚拟 scrollback 视图模型 DONE** — `code888.tui.scrollback`（S3 ansi.parse 消费方）：
  - 块投影 `TScrollbackModel.ProjectSnapshot`：user→sbUser / assistant 文本·thinking→sbAgent（ToolUse parts 拆独立 sbToolCall 块）/ system→sbSystem / tool→sbToolResult（Text 走 ansi.parse，失败→sbError 染 Error 色）
  - 虚拟化核心：逻辑行按显示宽度 wrap（grapheme 不拆半）+ **行数前缀和缓存** `RowOffsets`（构建 O(N)、视口定位二分 O(log N)、流式追加 O(1)；resize 重算全量）
  - `ViewportLines(Row0, Height, …)` 只产出视口内行；`AppendLines` 流式增量维护 TotalRows（同消息合并块）
  - 对照 grok scrollback block+wrap cache（借结构；拒其 app 层 TermSink 循环 + off-screen 淘汰——code888 视口化天然免渲染，淘汰省显存但不是本切片验收项）
  - 门测 7 绿（投影种类/工具调用拆块/wrap 行数/空历史/10 万行视口恒等/ANSI \r 折叠/流式追加）；bench `tui.Scrollback.viewport-100k` **153µs/帧**（60fps 验收线余量 100×，PERFORMANCE.md §4.1）
  - 调试记：初版视口定位每帧块内线性扫 10 万行 → 99ms/帧，前缀和二分后 153µs/帧（**定位必须 O(log N) 或 O(1)，不能每帧重扫**）；SplitIntoLines 固定 4096 中间数组越界（AV）+ 10 万次拼接 O(n²)——改 2× 容量增长 + 段式构建
- 2026-08-09：**M13 S5 流式增量渲染 DONE** — `code888.tui.render`（S4 消费方，对齐 codex streaming stable-prefix 思路）：
  - `TScrollbackRenderer`：上一帧行缓存（文本 + 块样式）比较，稳定前缀命中零重写；变化行 SetString 自然标 dirty → 下游 DiffInto 单行输出（打字帧 2µs 链路复用）
  - `TRenderTheme` 六块样式表 + `DefaultRenderTheme(TTuiTheme)`（Error 走主题 Err 色）；滚动/换行宽重排自动全量重写（缓存比较自然失效）
  - bench：`tui.Render.stream-append` **30.7µs/帧**（追加 1 行 + 增量渲染，32.5K fps）；`tui.Scrollback.append-throughput` **207 万行/s ≈ 3100 万 token/s**（验收线 10 万 token/s 的 300×，PERFORMANCE.md §4.1/§4.2 关闭）
  - 门测 6 绿（首帧全写/流式前缀仅末行 dirty/滚动全重写/块样式 Error 色/wrap 重排/空模型零写）；全量 526 绿
- 2026-08-09：**M13 S6 基准验收 DONE — 渲染/解析管线性能关闸**（超 grok-build 目标达成）：
  - §4.1 全指标落 `nextpas.core.bench`：打字帧 2.08µs（62×）/全屏 67.5µs（2.1×）/10 万行视口 153µs/流式帧 30.7µs/追加吞吐 3100 万 token/s/ANSI 解析 12-19MB/s
  - **验收逼出真实瓶颈**：ANSI 解析初始 5MB/s 且 O(n²)（200k 行掉到 1.7MB/s）→ 反哺修 core `nextpas.core.tui.ansi.parse`（`1a73814d`）：Rows/输出数组翻倍增长消除逐行 realloc O(n²) + ASCII 批量快速路径（PutAsciiRun 一次 RowGrow 扩到位，避开逐字符 GraphemeNext）→ 10 万行 570→150ms、5→19MB/s
  - 空闲 CPU 指标诚实标注「待 TUI 事件循环集成后补交」（S6 关闸范围 = 渲染/解析管线，不虚报）
  - 调试记：bench 超 5 分钟超时暴露解析 O(n²)（bench 即压力表）；FPC 动态数组 SetLength(+1) 逐元素 = O(n²) realloc 陷阱；GraphemeNext 无 ASCII 快速路径（逐字符 UTF-8 解码代价高）
- 2026-08-09：**M13 S8-S10 会话渲染闭环 DONE** — `code888.tui.session`（IRuntimePort 依赖反转 + 三区合成 + Hint 轨 + slash 弹出层）+ `code888.tui.layout`（三档宽 × 三档高断点矩阵，全尺寸扫描属性测试 W∈[20,300]×H∈[5,60] 不重叠）
- 2026-08-09：**M13 S11-S12 右栏面板 + 折叠 DONE** — 面板栈（Budget/Context/Tools 整块隐藏）+ 消息折叠（单块截断/组级 ▸ N more/Expanded 集合，TotalRows 不变）+ sticky headers
- 2026-08-09：**M13 S13 文本选择 DONE** — 三态状态机（flash/hold/wordSelect）+ 会话鼠标（双击词/三击行/拖选，释放复制注入）+ 视口行↔逻辑行映射 + 反色分段渲染
- 2026-08-09：**M13 S14 块渲染器注册表 DONE** — `code888.tui.blockrender`（(Kind,SubKind) 分发 + 七内置渲染器 + TBlockLineHint 行特征 + diff/文件块染色）
- 2026-08-09：**M13 S15 子代理面板 DONE** — NowSeconds 渲染时钟（AppLoop OnTick 对接点）+ 状态点（●running/○done/✗failed）+ 耗时右对齐
- 2026-08-09：**M13 S16 动画 DONE** — `code888.tui.motion` 纯函数（帧推进/缓动/色板缓存/预算 kMotionMaxRows=8）+ 状态行动画（spinner/shimmer band/呼吸光标）+ 新内容指示（▼ N new）+ AnimationsEnabled 可关
- 2026-08-09：**M13 S17 代码高亮 DONE** — `code888.tui.syntax` 轻量引擎（围栏/工具名检测 + 行级 token）+ renderer 围栏状态机 + SyntaxPalette 主题字段（极性安全对比度 ≥3.0 挂 ThemeValidate）
