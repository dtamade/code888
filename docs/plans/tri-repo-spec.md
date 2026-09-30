# code888 三仓对照修订规格书（tri-repo-compare 产出）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


## 总纲

code888 凭 Pascal 单语言 + nextpas.core 唯一 facade + 模块 registry + 门测纪律的独特组合，已在加权预算(output×4+input×1)、fail-closed 门档、Sync可失败持久化、池级 flock 与非阻塞控制面超越三家；本次精选 8 主题中经验证可信的增量深化为文档与代码方向修订，不开新模块、不违反 core-only、不与 ROADMAP 冲突，P0 控制在 5 条以内。

## 修订计划

### [P0] docs/cli/CONTRACT.md §2-§4

- 动作：新增 GlobalOpts 小节（cwd/leader_socket/format/allow/deny/resume/fork/worktree/sandbox/yolo 单点定义）+ --listen 统一传输枚举（stdio/uds/tcp）与互斥规则，替换 --addr/--port/--uds 碎片描述并冻结无子命令透传 TUI 语义。
- 依据：借 codex GlobalOpts 聚合 + opencode --listen 枚举统一；自创超越：Pascal 14 枚举全分发已领先，此为增量深化

### [P0] docs/runtime/CONTRACT.md §3.1

- 动作：补队列容量上限512与满队背压及 RestoreQueuedInputs 幂等契约，一句话明确有界语义与 cancel 保留未 promote 输入。
- 依据：借 opencode inbox promoted_seq IS NULL 重建 + grok-build 有界队列背压；超越点：code888 同步可测+事件轨持久化已领先

### [P0] docs/workspace/worktree/CONTRACT.md §5a + docs/workspace/worktree/ARCHITECTURE.md §6

- 动作：新增通用 linked worktree 识别不变量（解析 .git/worktrees/<name>/gitdir 与 commondir，任意 linked 视为托管外只读发现不自动托管），与 §5c 托管前缀区分并登记 IsPathInManagedBase 分层。
- 依据：借 codex gitdir/commondir 解析 + grok-build linked worktree 发现；超越：池级 flock 与仓库内注册表 GC 已独有

### [P0] docs/workspace/permission/CONTRACT.md §4.7 + docs/design-conventions.md §7 D29

- 动作：增 Custom 档扩展位预留（当前拒绝解析→read-only fail-closed）与 profile/D29 正交表，补 Network=false→--unshare-net 开关并标注子进程 seccomp/Landlock 细粒度为 Phase7 候选（否决 grok off fail-open）。
- 依据：借 grok Custom extends + codex SandboxMode 三档分离；超越：纯函数裁决+双拼写 canonical+Git只读风险门+D29 bwrap组装 fail-closed 已领先

### [P0] docs/server/README.md §2.3/§3.1/§3.3

- 动作：重写早期占位 StartLspServer(stdio)/server lsp --port --daemon 与建议布局 code888.server.main.pas，改为以 CONTRACT §6 RunLspStdioServer/RunAgentDaemon[Uds] 真实签名与独立 server daemon 子命令为准。
- 依据：借 codex app-server daemon 独立命令 + opencode HttpRouter 分离；修正文档与实现分歧，守门测纪律

### [P1] docs/runtime/ARCHITECTURE.md §6

- 动作：新增 SessionIo/SubmissionQueue 时序与 Safe Provider-Turn Boundary 闸门图，明确 promote 仅边界可见与共享终止等待。
- 依据：借 opencode steer 队列事件重放 + grok-build turn boundary；自创超越：加权预算与 fail-closed 同步编排已领先

### [P1] docs/runtime/CONTRACT.md §4.3

- 动作：新增 TurnEnvironmentSnapshot 快照类型与 materialize 权限物化规则，对齐多根 workspace-key 分桶。
- 依据：借 opencode ProjectDirectories 多根模型 + grok-build 环境快照；为 steer/抢占前置，不引入 core 外 IO

### [P1] docs/hooks/CONTRACT.md §3.1

- 动作：增“来源信任与发现”小节，明确当前仅 config 两键转发（hooks.tool_gate/trusted_sources），声明未来轻量 Provenance 三层（SystemManaged/User/Plugin）与文件发现挂账，不引入别名与 5 层全量。
- 依据：借 codex matcher 预编译 + grok-build GateKind 三档；自创超越：fail-closed 门档与单槽0阻塞已胜 grok

### [P1] docs/hooks/ARCHITECTURE.md §4 + §5

- 动作：补外部执行器双路径时序图（同步核门先行→observe 后行 vs 外部执行器 Post/InvokeGate FIFO+有界等待）与 K105 超时分级分支，补 10ms 固定窗口限流与 Shutdown 生命周期约束。
- 依据：自创超越 K105 单槽常驻+超时分级 0 阻塞 vs grok 每帧空扫；借 codex 同步门 wait

### [P1] docs/tools/CONTRACT.md §4.1/§10

- 动作：增 external_directory 显式行（与 permission CheckPath 双拼写联动，worktree 外路径需显式授权）+ 拒绝 file:// 动态插件发现的 D25 边界句。
- 依据：借 opencode external_directory.ts 热重载边界；守 D25 语义工具为主，不引入动态加载

### [P1] docs/tools/ARCHITECTURE.md §6

- 动作：增工具来源标记（builtin vs custom 插件来源字段，当前 custom=0，后续若开插件需走 TToolRegistry 多实例隔离）。
- 依据：借 grok ToolRegistryBuilder::finalize + codex register_trusted 隔离；当前多实例零成本预留

### [P1] docs/reference-codebases.md §3.11

- 动作：增 code888 现状行（6 事件/三档门 fail-closed/预编译 matcher/外部执行器 core.thread/10ms 限流/单源 Payload），保留与每家借/拒短表，补 K105 竞技胜出注记。
- 依据：自创超越：门档 fail-closed vs grok fail-open + 单槽 vs opencode 无分级

### [P1] docs/workspace/worktree/CONTRACT.md §5b-5d + docs/workspace/worktree/ARCHITECTURE.md §4.2

- 动作：新增统一 Reset 能力（fetch+reset --hard+clean -ffdx+submodule）与 SyncReport 脏同步报告（SourceDirtyState），复用 git CLI 路径与 Remove 三级降级。
- 依据：借 codex git reset/clean 统一语义 + grok WorktreeSync 脏文件同步

### [P1] docs/session/CONTRACT.md §6.2

- 动作：增 archived_sessions 归档分桶与 hidden vs archived 语义分层及 Delete vs Archive 决策表，补原子 tmp+rename 全链路说明。
- 依据：借 codex rollout 归档分桶 + grok archiving 语义；当前 Sync/compact 已领先，此为补齐

### [P1] docs/server/ARCHITECTURE.md §4.3/§5

- 动作：新增传输矩阵行 Off/WebSocket/InProcess(内存 fetch) 预留与依赖约束（允许 core net/http，不引入 Effect/Noise），补非 attach 内存直连虚线。
- 依据：借 codex Off/WebSocket + opencode InProcess fetch；守 core-only 不引入 JS 生态

### [P2] docs/hooks/README.md §2.1

- 动作：扩候选事件表为正式 ROADMAP 入口，新增 UserPromptSubmit/PreCompact/PostCompact/SubagentStart/SubagentStop/PermissionRequest/Stop 七项触发方与用途列，标注落地前必改 CONTRACT，不立即扩枚举。
- 依据：借 grok 15 事件 + opencode 20+ 事件面；partial 验证打折，仅作演进路线

### [P2] docs/session/CONTRACT.md §6.3

- 动作：增 LoadEventsSince/ApplyEventsSince 接口形状与 sequence 游标语义并标注 P2 转 P1 排期（对齐 SSE 增量重放与 REPLAY 窗口化限压）。
- 依据：借 opencode SSE cursor + grok cursor REPLAY；当前单一 events.jsonl 真源已领先，抽象为可选

### [P2] docs/config/README.md §2.0 + docs/plans/env-secrets-draft.md §4

- 动作：增变量替换白名单声明（拒绝 {file:}/$VAR 自由展开，仅 CODE888_ 映射入测）与脱敏/TOML 错误不泄密路径（core text.sanitizer + toml_error_detail 仅 line/col，增 TC-SANITIZE）。
- 依据：借 codex/opencode env 插值风险对照；超越：env overlay 逐键映射+GetOrigin 已独有

### [P2] docs/nextpas-core-bridge.md §6.4

- 动作：提升 keyring/secure-string 与 redact sanitizer 为 P1 并关联 config/auth 依赖，收紧落地前禁止 code888 平行实现口径，明确 via core 门面。
- 依据：借 grok OS keyring + opencode auth.json Scope 隔离；守 core 反哺 worktree 纪律

### [P2] docs/reference-codebases.md §3.5

- 动作：补全表头——codex Off/WebSocket、opencode HttpRouter/mDNS/InProcess fetch、grok StdioReplay/relay/headless reducer 三列，注 code888 已采（池式 daemon/订阅/UDS）与未采（WebSocket/ACP/OpenAPI）取舍。
- 依据：三家完整对照补齐，为后续 Surface 扩展提供决策锚点

