# tools CONTRACT.md

> code888/tools — 语义能力契约（Phase 0，S9 深化后）
> 决策 **D2 / D6 / D25**；权限只认 class 见 [`../workspace/permission/CONTRACT.md`](../workspace/permission/CONTRACT.md)。

## 1. 模块职责

注册并实现 **语义工具**（能力优先，D2）：读文件、观察 git、写文件、受控 Exec 等。  
经 `ToolSpec.PermissionClass` 交 runtime → permission 裁决；经 workspace 访问 git/逻辑根，**禁止**工具内 chdir 或直链 libgit2。

## 2. 公开类型

```pascal
type ToolEntry = record
  Name: string
  Spec: TToolSpec          // 见 protocol：name, input schema, class, sideeffect, exposure, capabilities
  Invoke: TToolInvoke      // function(ACtx: TToolContext; AInput: TJsonValue; out AResult: TToolResult): Boolean
end;

{ 实现签名：Boolean 成功标志 + out TToolResult（非函数返回 TToolResult） }
type TToolInvoke = function(const ACtx: TToolContext;
  const AInput: TJsonValue; out AResult: TToolResult): Boolean;

type TToolContext = record  // deprecated：仅别名转发，下一轮删除；新代码用 TExecCtx/TNetCtx 窄切片
  LogicalRoot: string       // 逻辑根；工具内路径相对此
  GitRepo: IToolGitRepository // 已打开的仓库句柄；nil=未附着
  OnProgress: TToolProgressCallback  // S7: 进度回调；nil=无进度
  OnStream: TToolStreamCallback      // S9: 流式输出回调；nil=无流式
  ExecTimeoutMs: Int64      // S12: Exec 超时毫秒；<=0=内建默认走 RunInTimeout，无无界执行
  Sandbox: TSandboxSpec     // 执行沙箱规格
  Cancel: ICancellationToken // turn 取消令牌；nil=无取消源，走旧 RunInTimeout 语义；非 nil 经 TCommand 取消即 Kill
  ReviewHighRisk: Boolean   // Wave 4 刀 14 (D35)：高风险复核门；False=门禁关，默认开（tools.review_high_risk 可配关）
  OnReviewCommand: TCommandReviewFunc // D35 复核通道；nil=无通道，门禁开且高风险时 nil 即 fail-closed 拒绝
  NetAllowlist: TStringArray // K3 联网裁决面；空表=全 deny，无复核面即拒，无测试后门
  NetDenylist: TStringArray  // K3 联网裁决面
  NetProfile: TPermissionProfile // K3 联网档位底线
  FetchTimeoutMs: Int64     // K3：<=0=未配走内置缺省（显式输入>上下文配置>内置缺省）
  FetchMaxBytes: Int64      // K3：<=0=未配走内置缺省
end;

{ P1-B2 胖 context 拆窄：Exec 切片归属执行/文件域，Net 切片归属联网域。
  旧 TToolContext 本轮仅 deprecated 转发；调用方经本组迁移。
  缺省：NetAllowlist 空表即全 deny（与 FetchUrlAllowed 三道闸同语义）；
  FetchTimeoutMs/FetchMaxBytes <=0 即未配走内置缺省；
  Cancel=nil 即无取消源（Exec 走 RunInTimeout，fetch 同步 Get 以超时为取消语义）。
  直调无复核面（NetAllowlist/NetDenylist/NetProfile 未盖章）即 fail-closed 拒绝；
  生产经 runtime InjectToolContextPerTool 从同一裁决面盖章。 }
type TExecCtx = record  // 执行/文件域窄记录：LogicalRoot/GitRepo/OnProgress/OnStream/ExecTimeoutMs/Sandbox/Cancel/ReviewHighRisk/OnReviewCommand
  LogicalRoot: string;
  GitRepo: IToolGitRepository;
  OnProgress: TToolProgressCallback;
  OnStream: TToolStreamCallback;
  ExecTimeoutMs: Int64;
  Sandbox: TSandboxSpec;
  Cancel: ICancellationToken;
  ReviewHighRisk: Boolean;
  OnReviewCommand: TCommandReviewFunc;
end;

type TNetCtx = record  // 联网域窄记录：LogicalRoot/Cancel/NetAllowlist/NetDenylist/NetProfile/FetchTimeoutMs/FetchMaxBytes
  LogicalRoot: string;
  Cancel: ICancellationToken;
  NetAllowlist: TStringArray;
  NetDenylist: TStringArray;
  NetProfile: TPermissionProfile;
  FetchTimeoutMs: Int64;
  FetchMaxBytes: Int64;
end;

// 窄切片转换（单源零拷贝，纯 record 装配不抛，无异常路径）：
// ExecCtxFromToolCtx / NetCtxFromToolCtx / ToolCtxFromSlices（后者 LogicalRoot/Cancel 以 Exec 侧为准，裁决面取 Net 侧）。
// 窄签名新代码优先：TExecToolInvoke / TNetToolInvoke；注册表 TToolInvoke 保持旧签名一轮。
// 窄 emit 与旧语义同：EmitExecProgress / EmitExecStream（nil 安全 no-op）。

type TToolProgress = record
  Kind: TToolProgressKind   // tpStarted / tpProgress / tpCompleted
  ToolName: string
  Message: string
  Percent: Integer          // 0..100；-1=unknown
end;

type TToolStreamItem = record
  // S9: 流式输出块（对照 grok ToolStreamItem）
  Kind: TToolStreamKind     // tskText / tskFile / tskProgress / tskTerminal
  Text: string              // tskText
  FileData: string          // tskFile: base64
  FileMime: string          // tskFile: MIME
  FileName: string          // tskFile: 可选文件名
  ProgressMsg: string       // tskProgress
  ProgressPct: Integer      // tskProgress: 0..100；-1=unknown
  TerminalOk: Boolean       // tskTerminal
  TerminalError: string     // tskTerminal
end;

type TToolExposure = enum { teDirect, teDeferred, teHidden }
  // S6: 工具暴露度（对照 codex ToolExposure）
  // Direct: 初始工具列表可见
  // Deferred: 注册但不初始暴露，可搜索发现
  // Hidden: 不暴露给 LLM，仅内部调度

type TToolCapabilities = record
  Parallel: Boolean         // 可并行执行
  Idempotent: Boolean       // 幂等，安全重试
  NeedsConfirm: Boolean     // 执行前需用户确认
  Timeout: Integer          // 超时毫秒；0=默认
  Streamable: Boolean       // 支持进度流式
  IsReadOnly: Boolean       // 只读，不改变外部状态
end;
```

`TToolSpec` / `TToolResult` / `TPermissionClass` 以 **protocol** 为类型权威；permission 模块只做 `Decide(spec)`。

## 3. 注册表 API

```pascal
// 注册工具（覆盖同 name；返回 False 表示 spec 校验失败）
function RegisterTool(Name, Description, InputSchema, Class, SideEffect, Invoke): Boolean;
// S8: 注册工具带 Capabilities
function RegisterToolCap(Name, Description, InputSchema, Class, SideEffect, Invoke, Capabilities): Boolean;

// 查找工具；未注册返回 nil
function FindTool(Name): TToolInvoke;

// 查找工具 spec；未注册返回 False
function FindToolSpec(Name; out Spec): Boolean;
// S8: 查找工具 Capabilities；未注册返回 False
function FindToolCapabilities(Name; out Cap): Boolean;

// 列出所有已注册工具名
function ListTools: TStringArray;
// S2: 列出所有已注册工具 spec（供 runtime.SetTools 注入）
function ListToolSpecs: TToolSpecArray;

// 清空注册表（测试用）
procedure ClearTools;

// S9: 发出流式输出块；OnStream=nil 时静默 no-op
procedure EmitStreamChunk(const ACtx: TToolContext; const AItem: TToolStreamItem);
```

## 4. 工具目录（S8 深化后）

### 4.1 总表

| name | PermissionClass | Capabilities | Phase | 说明 |
|------|-----------------|-------------|-------|------|
| **ReadFile** | Read | Parallel+Idempotent+ReadOnly | **3 必达** | 读逻辑根下文件；input: path + 可选 offset/limit。B12 有界读 + 二进制拒收：`FileSize` 预检，≤ 输出帽（2000行/50KB）全读；超大只读前 MAX-64 字节 + 同格式 marker（省略数 = 精确 size-kept；64B 预留恒大于 marker 上限，下游 §5 不再二次裁字节）；含 NUL 即具名拒收（opencode BinaryFileError 之义；UTF-16 亦拒，本工具只做 UTF-8）。B16 行分页（opencode ReadTool 主锚）：offset 1 起首行（缺省 1；<1 具名失败）、limit 最大行数（缺省直读到尾；<1/非整数具名失败，null 视同缺失）；无参数走 B12 原路逐字节等价，任一参数具名走行窗路（IFile 64KB 分块流式，常驻 ≤ chunk + 页帽；LF 分行 CR 保留无损；无 LF 尾行非空计一行）；窗脚注三态——超 50KB 页帽截断 `(Output capped at 51200 bytes. Showing lines A-B. Use offset=N to continue.)`（总数未知）、limit 耗尽且有余 `(Showing lines A-B of M. Use offset=N to continue.)`、余下全纳 `(End of file - total M lines)`；offset 越界具名失败并报总数（空文件 + offset=1 返空串）；NUL 只嗅 served 页；行内容无行号前缀（偏离 opencode——原文可复制，位置由脚注锚定）；codex 模型面无分页（辅证默认路不变）、grok 字节区间拒于模型面。三仓：opencode ReadTool 主锚（50KB/2000行/分页/二进制拒）/ codex tool_output 预算为辅 |
| **ListDir** | Read | Parallel+Idempotent+ReadOnly | **3 建议** | 列目录；可与 ReadFile 同批 |
| **GitStatus** | Read | Parallel+Idempotent+ReadOnly | **3 必达** | 经 workspace/git 语义，不直链 git2 |
| **GitDiff** | Read | Parallel+Idempotent+ReadOnly | **3 必达** | 经 workspace/git 语义，不直链 git2；真 hunks（M5 首刀收口，core merge `5f41c2e7c`；旧“空 hunks 占位”行已过期，B13 订正） |
| **Grep** | Read | Parallel+Idempotent+ReadOnly | **Wave 1 刀 2** | 递归 literal 检索；点目录/二进制/超大跳过；文件数/结果数双帽 + 截断 marker；文件过滤走 core glob（禁第二套）；`rel:行: 文本` 行协议 |
| **Glob** | Read | Parallel+Idempotent+ReadOnly | **Wave 1 刀 2** | 递归 glob（`**` 跨层，core.fs.glob `FsGlob` 委托）；点段统一过滤；结果帽 + marker |
| **Question** | Meta | NeedsConfirm 经 policy（静态 False，同 Plan 范式） | **Wave 1 刀 3** | 单轮多问题（header/options/单多选，8 题/12 选项帽）；严格校验 + 规范答案 JSON；作答经 `TQuestionProvider` 注入（TUI 模态），无 provider headless 拒绝并记入结果 |
| **ApplyPatch** | Write | 串行（Write） | **Wave 1 刀 4** | unified diff 解析 + 应用 + dry_run；精确匹配无 fuzz；新建/修改/删除；逐文件 IsPathSafe；32 文件/1MB 补丁帽；纯核 Parse/ApplyToLines 无 IO 直测 |
| **Lsp** | Read | Parallel+Idempotent+ReadOnly | **Wave 3 刀 11** | 单工具 + operation 枚举（symbols/workspace_symbols/definition/references/callers/callees）；stdio JSON-RPC 直连语言服务器（Content-Length 成帧；didOpen 先行）；5 主流内置 + 候选回退（40+ 全表后移）；50 项帽 + marker |
| **LspDiagnostics** | Read | Parallel+Idempotent+ReadOnly | **Wave 3 刀 11** | `textDocument/diagnostic` 拉取（3.17；不支持具名失败）→ `<diagnostics path>` 回注块（干净 `(clean)`）；didOpen 全文 1MB 帽 |
| **WriteFile** | Write | 全部 false | **3 必达** | 写逻辑根下文件；策略串行（D6） |
| **plan_exit** | Meta | 静态 NeedsConfirm=True | **Wave 4 刀 14** | plan 完工问询切 build（批准=切 build 标记；拒绝/无通道由裁决层 fail-closed；审计沿 plan 轨名区分；plan 只读模式放行） |
| **skill** | Read | Parallel+Idempotent+ReadOnly | **Wave 4 刀 15** | 按需加载：`{name}` → SKILL.md 正文（项目 `.code888/skills` + 全局，项目优先去重；名大小写不敏感；64KB 帽；缺失/超限具名失败） |
| **Exec** | Exec | NeedsConfirm+Streamable | **3 必达（桩可）** | **受控例外 / fallback**（D2），非主模型；须白名单；**Wave 4 刀 14 (D35)**：高风险命令（rm -rf 系/mkfs/dd 落盘/fork 炸弹/关机重启/drop database）先过第二模型复核（`ReviewHighRisk` 门 + `OnReviewCommand` 通道；无通道/故障/ verdict 不过一律 fail-closed；verdict 保守 `APPROVE` 开头；`tools.review_high_risk` 可配关，默认开） |
| **FetchUrl** | Net | 串行（Net） | **K3** | 取 URL 文本；input `{url, max_bytes?, timeout_ms?}`；裁决经 `StrategyNet` pcNet 三道闸（deny 先行→allowlist→档位底线，空表即拒，`full-access` 显式放行除外；与工具入口门复用同一 `FetchUrlAllowed`，双门同语义）+ 工具入口门二次复核（defense in depth：复核面 `NetAllowlist/NetDenylist/NetProfile` 由 `TToolContext` 携带，生产经 `InjectToolContextPerTool` 从同一裁决面盖章，直调无复核面即拒，无测试后门）；超时/字节按“显式输入 > 上下文配置 > 内置缺省”解析；传输经 `nextpas.core.http` 实现内（唯一收敛 `code888.tools.fetch`）；截断复用 S4 输出帽，取消经 `TToolContext.Cancel`；失败 fail-closed 具名错误。三仓：借 opencode fetch 单工具形，拒云 relay/self-host 前缀等服务端形态。 |
| WorktreeCreate / Apply 等 | Meta 或专用 | 待定 | **后移** | 优先走 WorkspaceCommand，不一定暴露为 LLM Tool |

### 4.2 不变量（目录级）

1. 每个工具 **必须** 声明 `PermissionClass`；注册表拒绝缺 class 的 spec。
2. Runtime **Decide 只看 class，不看 name**（D6 / permission）。
2a. ws-tools 能力接口收敛（wstools-explicit-cap）：`workspace*`/`tools*` 同属
`layer()`=2，同层互用默认合法，但跨域互引禁令优先——`ws→tools` 一律红；
`tools→ws` 仅 `→workspace.permission` 中性类型例外（纯数据 + 纯函数裁决，
无 IO），其余一律红。禁令先于同层判定（脚本先判 `wstools_denied()` 再落
`layer()` 朝内）。值面经 runtime 门面注入：`InjectToolContextPerTool` 从
`TPermissionContext` + fetch 配置帽盖章进 `TToolContext`/`TNetCtx`（空表即拒），
tools 不直调 permission `Decide`；git 句柄经同一门面注入 `GitRepo`
（`IToolGitRepository` 端口类型归 tools 拥有，workspace 经适配供给）。
明细与反例见 [`../plans/ws-tools-allowlist.md`](../plans/ws-tools-allowlist.md) §2–§4。
3. **Exec = 受控例外**，不是默认能力模型；Phase 3 允许 **桩**（固定拒绝或回显），但须走完整 Invoke + 裁决路径。
4. 并行调度基于 `Capabilities.Parallel`（S8），而非 `PermissionClass`（S8 替代了旧 PermissionClassAllowsParallel + 硬编码 git 黑名单）。
5. Git* **只**调 workspace 门面，不 `uses` libgit2。
6. FetchUrl **不**经 code888 公开 HttpClient；实现内 `nextpas.core.http`（D18），唯一收敛 `code888.tools.fetch`（K3）。
7. 逻辑根外路径 → 拒绝（S1 前缀边界修复：`IsPathSafe` 用 `PathStartsWithRoot` 式检查，防 `/repo-evil` 匹配 `/repo`）。

### 4.3 与 WorkspaceCommand

创建/绑定/apply worktree 等 **生命周期** 以 `WorkspaceCommand` 为主路径；是否再包一层 Tool 给模型，**后移**决策。D25 最小集 **不含** Worktree* Tool 必达项。

## 5. 输出截断（S4，对照 opencode ToolOutputStore）

```pascal
const
  MAX_TOOL_OUTPUT_LINES = 2000;
  MAX_TOOL_OUTPUT_BYTES = 51200;  // 50 KB

procedure TruncateToolResult(var AResult: TToolResult);
```

- `trbText`：行数 + 字节双重截断。先截行，再截字节，各加 marker。行数按 POSIX（末尾换行不另计一行；恰帽全量无 marker，帽+1 如实标记）。双帽同触发时字节省略数以**原文**字节计（行 marker 字节不计入；单帽路径公式退化一致）。
- `trbJson`：字节截断后降级为 `trbText`（JSON 截断后不合法）。
- `trbError`：不截断（错误信息完整保留）。

## 6. 并行调度（S5）

基于 `Capabilities.Parallel`：
- 默认 `False`（串行）
- 只读工具（ReadFile/ListDir/GitStatus/GitDiff/Grep/Glob）= `True`
- 写工具（WriteFile/Exec）= `False`

当前实现：`ThreadPool(N)` + `SubmitDirect(@ExecTasks[I], @ToolExecTaskProc)` + `WaitAll` + `Shutdown`。

libgit2 非线程安全——通过 `Capabilities.Parallel=False` 自然禁止 GitStatus/GitDiff 并行（S8 替代了旧的硬编码黑名单）。

> 并发调度（D37 冻结 + E1/E2/E3 执行接线）：
> 详见 [`../plans/concurrency-scheduling-draft.md`](../plans/concurrency-scheduling-draft.md)
> 与 [`../runtime/CONTRACT.md`](../runtime/CONTRACT.md) §3.8。
> S5/S8 语义不变；`Capabilities.Parallel` 为通道准入的输入信号之一；
> 通道映射见 `code888.runtime.sched.SchedChannelOf`。

### 6.1 文件 lane 路径锁（E3 冻结）

> 实现单元 `code888.tools.flock`（tools-impl 叶，仅 base 中性类型 + core facade；
> 无 IO、无线程创建）。turn 接线见 runtime CONTRACT §3.8 E3 段。

- **同路径串行**：同规范路径同时只一个持有者；不同路径互不干扰。
- **读共享写独占**：无写等待/持有时多读并发；写持有者等在途读排空。
- **写优先防饿死**：写等待期间新读不兼容，只能排队（grok-build file_operation_lock
  同形；其独占为写互斥，本单元读共享写独占更进一步）。
- **有界**：路径表 1024 条目帽 + 同路径 64 等待者帽；超帽具名拒绝，不无界增长。
- **取消/超时**：具名退出无计数残留（`path lock cancelled/timeout: <path>`）。
- **锁模式**（`PathLockModeOf`）：WriteFile/ApplyPatch 独占，其余共享（名判定稳于 schema）。
- **路径提取**（`PathExtractKindOf/Single/PatchFirst`）：单路径工具取 `path`；
  ApplyPatch 取首个 `+++` 目标（多目标只锁首个，余量由串行 turn 覆盖，便当版冻结）；
  无路径工具返回空（不锁，只走通道位）。
- **进程共享默认表**（`SharedPathLockTable`）：跨会话同路径互斥须全局；
  测试自建实例隔离。空条目（无持有无等待）回收，防表无界增长。
- 门测：`tests/tools/test_tools.lpr` **E3 六项**
 （模式 + 读共享 + 写独占 + 写优先 + 取消/超时 + 规范化）。

## 7. 进度流式（S7，对照 grok ToolStream）

```pascal
type TToolProgressKind = (tpStarted, tpProgress, tpCompleted);
type TToolProgress = record
  Kind: TToolProgressKind;
  ToolName: string;
  Message: string;
  Percent: Integer;  // 0..100；-1 = unknown
end;
type TToolProgressCallback = procedure(const AProgress: TToolProgress);
```

`TToolContext.OnProgress` 字段（nil=无进度）。`EmitToolProgress` 辅助函数（nil 安全 no-op）。

当前工具不主动 emit 进度（快速工具无需进度），但基础设施已就绪，供 Exec 流式输出使用。

## 8. 流式输出通道（S9，对照 grok ToolStreamItem）

```pascal
type TToolStreamKind = (tskText, tskFile, tskProgress, tskTerminal);
type TToolStreamItem = record
  Kind: TToolStreamKind
  Text: string
  FileData: string        // base64
  FileMime: string
  FileName: string
  ProgressMsg: string
  ProgressPct: Integer    // 0..100；-1=unknown
  TerminalOk: Boolean
  TerminalError: string
end;
type TToolStreamCallback = procedure(const AItem: TToolStreamItem);
```

- `TToolContext.OnStream` 字段（nil=无流式）
- `EmitStreamChunk` 辅助函数（nil 安全 no-op）
- 流式工具在 Invoke 执行期间通过 `OnStream` 回调发出中间块
- 最终 `TToolResult` 作为 terminal 结果返回
- 对照 grok `ToolStreamItem`：grok 用 `Pin<Box<dyn Stream>>` 异步流，code888 用同步回调——更轻量、无异步框架依赖
- `tskFile` 变体直接支持 base64 文件输出（等价于 grok `ContentBlock::Image`）

## 9. 审批流程（S10，对照 codex ApprovalStore）

```pascal
type TApprovalEntry = record
  Key: string;         { <tool_name>:<raw_input_json> }
  Approved: Boolean;
end;
type TApprovalStore = record
  Entries: array of TApprovalEntry;
end;
type TConfirmCallback = function(const AToolName, AReason: string;
  out AApproved: Boolean): Boolean;

function MakeApprovalKey(const AToolName, AInputJson: string): string;
function ApprovalStoreHas(const Store; const AKey; out AApproved): Boolean;
function ApprovalStorePut(var Store; const AKey; AApproved): Boolean;
function EmptyApprovalStore: TApprovalStore;
```

Runtime 编排（`code888.runtime`）：
- `Decision.NeedConfirm or Spec.Capabilities.NeedsConfirm` → 查缓存
- 缓存命中 approved → 跳过确认直接执行
- 缓存命中 denied → 返回 `user denied: <tool>` 错误（不执行）
- 缓存未命中 + 回调存在 → 调回调，结果写回缓存
- 缓存未命中 + 无回调 → 返回 `needs confirm: <tool>` 错误
- 回调返 False（自身失败）→ 返回 `confirm callback failed` 错误（不写缓存）

确认原因（`AReason` 实参）：
- 权限策略触发：`'permission policy requires confirmation'`
- 工具能力触发：`'tool capability requires confirmation'`

键语义：`<tool_name>:<raw_input_json>` 精确匹配（不哈希、不归一化）。调用方需用同一 JSON 文本两次才能命中缓存。

生命周期：`TApprovalStore` 绑定单个 `TRuntime` 实例，**不跨会话持久化**。上层可通过 `SetApprovalStore` 注入预填缓存（如加载历史决策）。

> **批量批准语义（2026-08-14 对照登记，P2）**：多文件写场景（对照 codex `apply_patch`）——同一工具调用内多文件 key 组，**全批 approved 才跳过确认**；任一文件 denied → 整批拒绝。跨会话持久化仅登记为「显式修订决策候选」：现「运行时内存不跨会话」为**有意保守默认，不改**（S10 冻结语义）。

对照：
- codex `ApprovalStore`：跨会话 JSON 持久化，键含命令主名
- code888：运行时内存，键含工具名 + 完整输入，更保守（未归一化 → 语义安全）

## 10. 不变量（模块）

1. 工具必须声明 `PermissionClass`
2. Runtime 裁决时不看工具名（S8 后并行调度改看 `Capabilities.Parallel`，但 Decide 仍只看 class）
3. Exec = 受控例外，不是主模型
4. 改前读本 CONTRACT
5. 路径安全：`IsPathSafe` 用归一化 + 精确前缀边界（S1 修复前缀匹配 bug）
6. 每个工具可在 `RegisterToolCap` 指定能力声明（S8）
7. 审批缓存键 = `<tool_name>:<raw_input_json>`（S10）；不哈希、不归一化

### 10.1 调用侧输入 schema 校验（S11，2026-08-15 落地）

- `ValidateToolInput(spec, input): string`——按注册 schema 校验**调用侧**输入，返回错误描述，空=通过
- 支持子集：顶层 `type=object`、`properties{field:type}`、`required[]`；未知字段放行（对既有调用宽松）；`null` 放行
- 纯 core.json 解析（无 IO）；对照 opencode `Tool.make` decode——**非法 → ToolFailure 不入 Invoke**
- runtime 接线：Decide/审批通过后、Invoke 前（主 + subagent 两分支），错误落 `esExecuting`，消息前缀 `tool_input_invalid`

### 10.2 per-tool 参数化（S12，2026-08-15 落地）

- `TToolContext.ExecTimeoutMs`：Exec 单次执行超时（毫秒；<=0=内建默认 `CODE888_TOOL_EXEC_DEFAULT_TIMEOUT_MS`=120000·2min，旧“0=core 默认”无实现——core `RunIn` 本无超时；B17 归一后恒走 `RunInTimeout`，无无界执行）→ `ToolExec` 用 `RunInTimeout`；超帽（`CODE888_TOOL_EXEC_MAX_TIMEOUT_MS`=3600000，与 cli schema 上限同源）钳回帽内。取值锚：codex 10s 默认过期偏短（构建/测试跑不够）不取，opencode 2min 可配默认主锚；显式配置仍优先。三仓：codex `DEFAULT_EXEC_COMMAND_TIMEOUT_MS` / opencode `bashDefaultTimeoutMs ?? 2min` / grok 全门分级超时——三家皆恒有界，无无限执行。
- config 键（cli schema 校验）：`tools.exec_timeout_ms`（0..3600000）、`tools.exec_allowlist`（Exec 命令主名）、`tools.net_allowed_domains`（Net 域名，FetchUrl 复用，空=全 deny）、`tools.fetch_timeout_ms`（0..120000，K3）、`tools.fetch_max_bytes`（0..1048576，K3）
- 异常收拢（B17）：`ToolExec` 除 `EProcessError` 具名分支外加 `TObject` 兜底（B10 先例，`CurrentExceptionMessage` 取因）——spawn 块与 `OnStream` 投递皆在保护内；异类异常落 `tool_result`（`exec failed: foreign: …`）而非杀 turn（daemon 池 worker 无 except、`TurnTaskProc` 仅 finally，逃逸=丢 worker + 客户端悬挂）
- 接线：`runtime.ApplyConfig` 读 `tools.exec_timeout_ms` → 每轮工具调用注入 `FToolCtx.ExecTimeoutMs`；`tools.fetch_timeout_ms/max_bytes` → `TRuntimeEnv.FetchTimeoutMs/FetchMaxBytes`（0=未配；钳制由工具侧 `ResolveFetch*` 执行，显式输入优先）→ `InjectToolContextPerTool` 盖章进 `FToolCtx.FetchTimeoutMs/FetchMaxBytes`；联网裁决面（`FPermCtx.NetAllowlist/NetDenylist/Profile`）同点盖章进 `FToolCtx`（FetchUrl 入口门复用同一面二次复核）；cli `analyze --tools` 组装点把两个白名单键读入 `PermissionContext.ExecAllowlist/NetAllowlist`（空=全 deny 不变）
- 白名单**不**进工具层（工具无此语境；对照 code888 工具/权限分离，见 permission CONTRACT）

## 10.3 LSP 感知（Wave 3 刀 11，对照 opencode lsp 工具）

- **形状**：单 `Lsp` 工具 + operation 枚举（借 opencode 形）+ 独立
  `LspDiagnostics`（opencode 无 diagnostics 工具面——本仓超越：显式
  `<diagnostics>` 回注块）。hover/implementation 后移（非本刀请求面）。
- **传输**：stdio JSON-RPC（`ILspTransport` 端口；实传子进程管道，
  `Content-Length` 成帧，64MB 帧帽；通知/服务器端请求跳过，上限 100）。
  请求同步阻塞读（服务器活着必回包；退出即 EOF 失败；**无超时**——
  悬挂服务器卡 turn，调用方配可信服务器）。
- **会话**：`TLspManager` 按语言+根懒起（initialize + initialized 握手；
  文档操作先 didOpen 全文，1MB 帽；`Shutdown` 杀树）。候选回退
  （首个 PATH 可达；测试 factory 注入跳过探测）。默认全局懒单例
  （`ResetDefaultLspManager` 测试复位）。
- **服务器表**：内置 5（python[pylsp→pyright]/typescript/rust-analyzer/
  gopls/clangd；40+ 全表后移）+ `TryParseLspServers` JSON 配置
  （tools 内自校验：name/command/languages 必需，fallbacks 可选；
  不碰 config 模块）。
- **诊断**：`textDocument/diagnostic` 拉取（3.17；不支持具名失败）；
  块恒带包装，干净体 `(clean)`；severity 1/2/3/4 → error/warning/info/hint。
- 门测：`tests/tools/test_tools.lpr` **+15**（成帧×3/词表/映射/符号/
  位置/调用/诊断拉取+块/空块/默认表/配置往返 + fake 传输 symbols/
  definition/diagnostics）。

## 10.4 Plan 闭环（Wave 4 刀 14，对照 opencode plan mode + codex Guardian）

- **plan 只读模式**：`run_agent mode:"plan"`（JSON 键，未知回落；`TSubagentRunOpts.PlanMode`
  直设同效；team 成员各自输入自带）→ 纯门 `PlanModeAllowsTool`（新单元
  `code888.tools.planmode`）：只读工具 + plan/todo/question/plan_exit 放行；
  `WriteFile` 仅 `plans/` 下放行；Exec/ApplyPatch/run_agent 嵌套一律拒绝
  （裁决后、确认前执行，预批准不豁免）。
- **plan_exit**：见 §4.1（问询语义由静态 NeedsConfirm 兑现）。
- **D35**：见 Exec 行（对照 Guardian 设防义；拒其本地策略表——复核走第二模型）。
- 门测：`test_tools` **+9**（判定矩阵/verdict/无通道/拒绝/故障/批准执行/门禁关/
  plan_exit 调用/只读门矩阵）+ `test-runtime/test_plan` **5**（缺省关/写拒/
  对照行/只读行/键形）。

## 10.5 Skills（Wave 4 刀 15，对照 opencode skill + codex skills）

- **发现**：新单元 `code888.tools.skill`（`DiscoverSkills` 项目 `.code888/skills`
  + 全局（`CODE888_HOME` 否则 `HOME`）双源；同名项目优先去重；名大小写
  不敏感；`ParseSkillFile` frontmatter 纯解析，name 必需）。
- **加载**：`skill` 工具（§4.1；头注名/源/描述 + 正文）。
- **分级**：`run_agent tier:"explore"`（`mode:"explore"` 同效；
  `TSubagentRunOpts.ExploreTier`；team 成员输入自带）→ `ExploreAllowsTool`
  纯门（只读工具行，plan/todo 落笔与 plans/ 例外一律拒，比 plan 更严）。
  persona 目录管理面后移（非目标）。
- **promptlib 扩展**：`TuiPromptSkillCandidates`（名/描述双向子串，前缀优先；
  无 IO，发现快照由调用方注入；Text=技能名，Detail=`skill · 描述`）。
- 门测：`test_tools` **+8**（解析×2/发现×2/调用×2/注册/分级门）+
  `test-runtime/test_plan` **+2**（分级拒写/分级只读行）+
  `test_promptlib` **+2**（候选/截帽）。

## 11. 错误契约- `ToolResult.error` 含阶段（与 protocol 一致）
- 权限拒绝：permission 侧 `PermissionDenied`（含工具名 + class）；tools 可不 Invoke
- 非法输入 fail-closed（B104）：`Default(TJsonValue)` 的 `IsValid` 误报（core `NONE=$FFFFFFFF`），`IsObject`/`JsonStringify` 直解空 doc 即 AV——`ToolExec` 守卫与 `ToolInputSnippet` 以 `TObject` 收拢，落干净错误结果（`input must be an object`）而非杀 turn；core 侧根因（`Kind` 未判 NONE）未动，有 IO/解析层（turn/subagent）先行消毒故生产路径行为不变
- Exec 非白名单：拒绝且可测
- 输出超过 50KB / 2000 行：截断带 marker（S4）

## 12. 开发契约

- 新增工具：先改本目录表（D25），再实现
- 补丁不跨模块塞 git/http 第二栈
- 通用能力反哺 core
- 关键设计须三仓对照（codex / opencode / grok-build）择优

## 13. 相关文档

| 文档 | 说明 |
|------|------|
| [README.md](README.md) / [ARCHITECTURE.md](ARCHITECTURE.md) | 导航 |
| [../protocol/CONTRACT.md](../protocol/CONTRACT.md) | ToolSpec / Part |
| [../workspace/permission/CONTRACT.md](../workspace/permission/CONTRACT.md) | Decide |
| [../workspace/git/CONTRACT.md](../workspace/git/CONTRACT.md) | Status/Diff |
| [../design-conventions.md](../design-conventions.md) | D2 / D6 / **D25** |
| [../plans/discussion-roadmap.md](../plans/discussion-roadmap.md) | 轮次 |

---

本文件作为 tools 层稳定契约。S1-S10 深化结论已纳入。