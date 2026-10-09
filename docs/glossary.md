# code888 术语表

> **入口文档**：查编号（D/M/S）与缩写在这里，权威细节链接到源文档。
> **纪律**：本表只做「索引 + 一句话」，不复制权威内容；与源冲突时以源为准。
> **同步纪律**：D 新增 → design-conventions §7 + 本表 §1 同批更新；S 收口 → 当日同步 ROADMAP §8 + 本表 §3；M 一句话随 ROADMAP §1.3（规范见 design-conventions §6.3）。

## 1. 决策编号（D1–D37；D30 空号已注销）

权威：[`design-conventions.md`](./design-conventions.md) §7 决策表（**冻结**）。D = 定型的设计决策，代码与文档必须遵守。

| 编号 | 一句话 | 详见 |
|------|--------|------|
| D1 | Runtime = 显式状态机 | runtime CONTRACT |
| D2 | Tools = 语义能力为主 | tools CONTRACT |
| D3 | core 只收无 agent 概念的能力，可反哺 | nextpas-core-bridge |
| D4 | 硬标准：模块化、性能、易扩展、优雅 | design-conventions §0.1 |
| D5 | Parts 对齐主流（含 thinking/tool_*) | protocol CONTRACT |
| D6 | Pure/Read 并行；Write/Exec/Net/Meta 串行；裁决只看 PermissionClass | permission CONTRACT |
| D7 | Event 为主，快照为辅 | protocol CONTRACT |
| D8 | 命名域 code888.*，nextpas 范式 | design-conventions |
| D9 | 配置 = TOML | config CONTRACT |
| D10 | TUI = nextpas.core.tui | tui CONTRACT |
| D11 | Git 只经 nextpas.core.git（其内 libgit2） | nextpas-core-bridge |
| D12 | Subagent 默认 isolation = none | worktree CONTRACT |
| D13 | Apply = L1 commits 主 / L2 次 / L3 可选默认关 | worktree CONTRACT |
| D14 | Worktree 托管 = 项目内 `.code888/worktrees/` | worktree CONTRACT |
| D15 | Workspace 拥有 cwd；Agent 不 chdir | workspace CONTRACT |
| D16 | Cancel Agent ≠ 丢树；Cancel Workspace ≠ 丢 Agent | workspace CONTRACT |
| D17 | 文档契约先行 → 开发松弛 | design-conventions |
| D18 | 出站 = 语义通道；传输唯一 nextpas.core.http | nextpas-core-bridge §4.1 |
| D19 | 会话落盘 `$CODE888_HOME/sessions/<workspace-key>/<id>/`；权威 `events.jsonl` | session CONTRACT §6 |
| D20 | Protocol 域模型旗舰真源：Part 五类、Role 闭枚举、工具只在 parts、StreamDelta 完备最小集 | protocol CONTRACT |
| D21 | Runtime 持有 Session；`GetState`=不可变深快照；`Cancel`=停 in-flight+Event+SaveMeta | runtime CONTRACT |
| D22 | FakeProvider/ReplayProvider 为正式测试桩（禁默认真网） | provider CONTRACT |
| D23 | CLI 会话旗标 `-c/-r/-s` 互斥；version/help 忽略 | cli CONTRACT §6 |
| D24 | Server：stdio + daemon 均入契约；一进程多 Session 池 + `code888/*` 路由 | server CONTRACT |
| D25 | Tools：ReadFile/GitStatus/WriteFile/Exec 必达（Exec=受控例外+白名单） | tools + permission CONTRACT |
| D26 | worktree Apply L1+L2 必达；materializer 默认 auto（linked 优先）；L3 dirty 默认关 | worktree CONTRACT |
| D27 | TUI：Agent 只经 runtime；呈现只经 core.tui 并强制反哺 | tui CONTRACT |
| D28 | 真 Provider：core.http+json 上自写协议适配（无厂商 SDK） | provider CONTRACT + vendor-protocols |
| D29 | OS sandbox：core.process 子进程包裹门面（bwrap 优先） | design-conventions §7 + bridge |
| D30 | 空号（注销：§7 决策表 D29 直跳 D31，无 D30 决策；本行书面注销以闭合编号） | — |
| D31 | steer 语义：admit→promote 双阶段，promote 后模型可见；取消保留未消费输入 | runtime CONTRACT §3.1 |
| D32 | 后台任务归属：后台结果必须回注事件轨（内存态结果不算完成） | runtime CONTRACT |
| D33 | 权限规则层：M11 override → 静态+learned pattern 规则（last-match-wins）→ 档位底线 → class 策略；allow 不得放宽 read-only 档；审计可导出 | workspace/permission CONTRACT §4.9 |
| D34 | 压缩可解释：每次压缩落决策事件（保留了哪几 turns、为什么） | runtime CONTRACT |
| D35 | review 门槛：高风险命令默认第二模型复核，可配关 | tools CONTRACT |
| D36 | Esc 路由：modal > 运行中任务 > composer，写死顺序 | tui CONTRACT |
| D37 | 调度策略：全局准入 + 分资源通道；超限排队，队列满拒绝（fail-closed 具名） | runtime CONTRACT §3.8 |

## 2. 模块编号（M1–M14）

权威：[`plans/ROADMAP.md`](./plans/ROADMAP.md) §1.3（状态、依赖、里程碑）。M = 模块（registry 单元），开发主节奏按 M 序。

| 编号 | 模块 | 一句话 |
|------|------|--------|
| M1 | protocol | 类型 + 纯函数 API + 编解码（D20） |
| M2 | session | 落盘/恢复/压缩/`-r -c -s`（D19） |
| M3 | provider | Fake/Replay + 双协议 + HTTP 包装（D28） |
| M4 | workspace/permission | 裁决只看 class；Exec/Net 白名单 |
| M5 | workspace/git | core.git 只读门面（Status/Diff/Log 落地；首刀收口 2026-08-15） |
| M6 | workspace | 编排层：Command/Event 总线 + 状态机（D15/D16） |
| M7 | worktree + tools | lifecycle 实际 IO + 语义工具集（D13/D14/D25/D26） |
| M8 | runtime | 状态机编排完备（D1/D21） |
| M9 | config | TOML 加载/分层/热重载/schema 校验（D9） |
| M10 | hooks | 事件扩展点（S1-S5：注册表 + 触发点 + matcher 三档门 + 信任分层；外部执行器预留） |
| M11 | cli | 旗标/子命令分发 + 会话旗标 + analyze 真跑/--tools/Exec 真执行（D23） |
| M12 | server | JSON-RPC/LSP 池 + 并发 + 鉴权/订阅/UDS/schema（D24） |
| M13 | tui | 三区 + slash + picker + 子树搜索 + 对话对比（D10/D27，S1–S44 全 DONE；收口判定 2026-08-15） |
| M14 | server 远程接入 | 本机唯一引擎 + 可选公网薄 hub（R1/R2 DONE，codeServer888 L0–L6 NEXT；见 `plans/codeServer888.md`） |

## 3. 深化编号（S）

S = 模块内「深化项」计数（某模块的 S1、S2…独立编号），推进记录见 [`plans/ROADMAP.md`](./plans/ROADMAP.md) §8 修订与各模块 ARCHITECTURE。已用编号：

- worktree：S1–S38（lifecycle 强化全闭环）
- tools：S1–S10（IsPathSafe → 审批流程）
- server：S1–S15（JSON-RPC 消息层 → 非阻塞控制面 → 后置刀四件）
- config：S1–S4（TOML facade → 值校验 schema）
- hooks：S1–S5（注册表 → WorkspaceEvent 接线 → S4 matcher 三档门 → S5 信任分层）
- tui：S1–S44（含 S44 对话对比；含 S32+/S33b/S35b/S38+/S38+2/S38+3/S39+ 后缀；切片节奏见 ROADMAP §8 与 tui/TREE.md §3.3）
- runtime：S11–S16（预算/重试/压缩/观察者）
- cli：S2（analyze --tools 装配）；analyze 真跑/--config 无独立 S 编号
- protocol：S10（审批缓存 ApprovalStore）
- K 系列：跨模块整改刀编号（一事一刀；见 ROADMAP §8 修订流水与各模块 CONTRACT）
- C 系列：server 并发与送达门编号（C9 线程上界 / C10 提交准入 / C11 送达记账；见 server CONTRACT）
- T 系列：TUI 对标整改编号（T0–T14，Wave 0–7；随迁 T1/T6 另见 session-migration CONTRACT）
- N 系列：稳定性与 bench 门编号（N5/N7/N10–N11；见 remediation N 章与 tui PERFORMANCE）
- U 系列：TUI 第二轮编号（U0–U8；见 ROADMAP §8 与 tui 相关 ruling）

## 4. 架构缩写

| 缩写 | 全称 / 含义 |
|------|-------------|
| workspace-key | 会话分桶键 = Workspace 逻辑根的 percent 编码（session CONTRACT §6） |
| events.jsonl | 会话事件权威日志（一行一 Event，D19/D20） |
| session_state | 状态事件 kind（runtime 取消/失败/重试语义经 Event 落盘） |
| StreamDelta | 流式增量最小集（text/thinking/tool_use_*/message_end） |
| FinishReason | 回合结束原因（stop/tool_calls/context_overflow/…） |
| gate | 跨连接 per-session 门闩（同 session 串行，server S13） |
| sink | 连接出站队列（daemon 异步回投，server S14） |
| threadvar | 每 worker 线程独立全局（多连接隔离，server S12） |
| facade | nextpas.core 公开面（code888 只 uses facade） |
| focused-gate | 模块门测子集（tests/<module>/ + 文档） |
| DoD | Definition of Done（模块闭环验收，ROADMAP §1.2） |
| LSP / JSON-RPC | 语言服务器协议 / 消息协议（server） |
| SSE | Server-Sent Events（provider 流式响应；core 读端 ParseSSE） |
| TOML | 配置格式（D9） |
| WCAG | 无障碍标准（TUI 主题门测） |
| daemon / stdio | server 两种传输：TCP 池 / 标准输入输出 |
| NeedConfirm | 工具审批门（权限策略 → 确认回调） |
| ApprovalStore | 审批缓存（工具级，protocol S10） |
| P0–P9 | 质量/性能批次（ROADMAP §8 修订记录） |
| MOC | Map of Content（本仓库文档索引入口 = 本 README 地图） |
| codeServer888 | 本机唯一常驻引擎（M14；见 `plans/codeServer888.md` §0） |
| codehub888 | 公网薄 hub（纯反代，只运字节；注册/票据/路由/限流/审计；见 `plans/codeServer888.md` §0） |
| codelink888 | 开发机侧转译适配器（hub 团队写，只转译不执行；持有出站 WSS 常驻，本仓 daemon 只接回环；见 `plans/r3-hub-relay-plan.md` P0-2 节） |
| version | 纯常量单源（见 `version/CONTRACT.md`） |
| shared | 纯函数底座（tokens/jsonscalar/shell/text；见 `shared/CONTRACT.md`） |
| promptlib | 内置提示词库（见 `promptlib/CONTRACT.md`） |
