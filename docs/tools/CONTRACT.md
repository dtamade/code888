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
// 缺席文面单源（P2-111）：`converter: <kind> invoke is nil` 在三桥接 nil 守卫（exec/net/tool）手写收敛；
// 叶常量 `kConverterNilPrefix` / `kConverterNilSuffix` 唯一文本环 + 纯函数 `ConverterInvokeNilText`
// 三腿同词消费，门测 tools 纯面直测一腿钉住，改词即红；wire 零变。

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

// p1-registry-guard 具名守卫缺席文面单源（P2-112）：
// `tool registry unavailable: …` 在 RequireRegistry 默认空守卫 +
// 四 Require* 显式空守卫（空名裸形/具名双形）共九处手写收敛；
// 叶常量 `kToolRegistryUnavailablePrefix` / `kToolRegistryDefaultNilSuffix` /
// `kToolRegistryNilEmptySuffix` / `kToolRegistryNilSuffix` 唯一文本环 +
// 纯函数 `RegistryUnavailableDefaultText` / `RegistryUnavailableNilText`
// 九腿同词消费，门测 tools 纯面直测一腿钉住，改词即红；wire 零变。

// p1-registry-guard 实例侧具名守卫缺席文面单源（P2-113）：
// `invalid tool name: name is empty` 四腿 + `[<name>] unknown tool:
// not registered` 四腿 + `[<name>] <kind> invoke not registered:
// use converters bridge` 双腿共十处手写收敛；
// 叶常量 `kToolInvalidNameText` / `kToolUnknownSuffix` /
// `kToolBridgeSlotSuffix` 唯一文本环 +
// 纯函数 `ToolInvalidNameText` / `ToolUnknownText` / `ToolBridgeSlotText`
// 十腿同词消费，门测 tools 纯面直测一腿钉住，改词即红；wire 零变。

// 反问校验前缀单源（P2-114）：
// `question <i>` 十一腿 + `question <i> option <j>` 三腿共十四处手写收敛；
// 叶常量 `kQuestionErrPrefix` 唯一文本环 +
// 纯函数 `QuestionErrPrefixText` / `QuestionOptionPrefixText`
// 十四腿同词消费，门测 tools 纯面直测一腿钉住，改前缀即红；wire 零变。
// 纯函数非 inline：IntToStr 经实现区既有 text.conv 边，接口段不新增 uses。

// 补丁应用前缀单源（P2-115）：
// `hunk <i>` 在 ApplyPatchToLines 越界/空体/上下文/删除四腿手写收敛；
// 叶常量 `kPatchHunkPrefix` 唯一文本环 +
// 纯函数 `PatchHunkPrefixText`
// 四腿同词消费，门测 tools 纯面直测一腿钉住，改前缀即红；wire 零变。
// 纯函数非 inline：IntToStr 经实现区既有 text.conv 边，接口段不新增 uses。

// 反问空数组文面单源（P2-116）：
// `questions must be a non-empty array` 在非数组形 + 空数组形双腿手写收敛；
// 叶常量 `kQuestionEmptyArrayText` 唯一文本环 +
// 纯函数 `QuestionEmptyArrayText`
// 双腿同词消费，门测 tools 纯面直测一腿钉住，改词即红；wire 零变。
// 纯函数 inline：纯字面转调，同单元内零新依赖边。

// 输入形文面单源（P2-117）：
// `input must be an object` 在 tools.* 十单元输入守卫十七腿手写收敛
// （exec 双腿 + fetch 一腿 + fs 三腿 + lsp 双腿 + media 一腿 + meta 三腿 +
// patch 一腿 + question 一腿 + search 双腿 + skill 一腿）；
// 叶常量 `kToolInputMustBeObject` 唯一文本环（errors 叶）+
// 纯函数 `ToolInputMustBeObjectText`
// 十七腿同词消费（全经既有 errors 边，零新依赖边），门测 tools 纯面直测
// 一腿钉住，改词即红；wire 零变。

// 补丁解析文面单源（P2-118）：
// ParseUnifiedPatch 九腿手写收敛（文件帽/字节帽双带数形 + 无头对/双空/
// 裸 hunk 三裸形 + 坏头/坏体/野行三带行形 + 空集裸形）；
// 叶常量 `kPatchTooManyFilesPrefix` / `kPatchTooLargePrefix` /
// `kPatchSizeSuffix` / `kPatchBytesSuffix` / `kPatchNoHeaderPairText` /
// `kPatchBothDevNullText` / `kPatchHunkNoFileText` /
// `kPatchBadHunkHeaderPrefix` / `kPatchBadHunkBodyPrefix` /
// `kPatchUnexpectedLinePrefix` / `kPatchNoFilesText` 唯一文本环 +
// 纯函数 `PatchTooManyFilesText` / `PatchTooLargeText` /
// `PatchNoHeaderPairText` / `PatchBothDevNullText` / `PatchHunkNoFileText` /
// `PatchBadHunkHeaderText` / `PatchBadHunkBodyText` /
// `PatchUnexpectedLineText` / `PatchNoFilesText`
// 九腿同词消费（同单元内，零新依赖边），门测 tools 纯面直测一腿钉住，
// 改词即红；wire 零变。
// 纯函数非 inline：IntToStr 经实现区既有 text.conv 边，接口段不新增 uses。

// 反问残余双腿单源（P2-119）：
// `too many questions (max <n>)` 题数帽一腿 +
// `answer count must match question count` 答数对齐一腿共两处手写收敛；
// 叶常量 `kQuestionTooManyPrefix` / `kQuestionTooManySuffix` /
// `kQuestionAnswerCountText` 唯一文本环 +
// 纯函数 `QuestionTooManyText` / `QuestionAnswerCountText`
// 双腿同词消费（同单元内，零新依赖边），门测 tools 纯面直测一腿钉住，
// 改词即红；wire 零变。
// 题数帽非 inline：IntToStr 经实现区既有 text.conv 边；答数对齐 inline：纯字面转调。

// 反问校验后缀单源（P2-124）：
// ParseQuestions 题形七腿（非对象/空文本/空选项/选项超帽/标签重复 +
// 选项超帽带数一腿）+ 选项形三腿（不可用/非串非对象/空标签）+
// ValidateAnswers 三腿（空选/单选/非选项）+ 无通道/提供者失败双腿
// 共十五处手写收敛；
// 叶常量 `kQuestionMustBeObjectSuffix` / `kQuestionNeedsTextSuffix` /
// `kQuestionNeedsOptionsSuffix` / `kQuestionTooManyOptionsPrefix` /
// `kQuestionTooManyOptionsSuffix` / `kQuestionOptionNotUsableSuffix` /
// `kQuestionOptionMustBeStrSuffix` / `kQuestionOptionNeedsLabelSuffix` /
// `kQuestionDupLabelSuffix` / `kQuestionNoSelectionSuffix` /
// `kQuestionSingleSelectionSuffix` / `kQuestionNotOptionSuffix` /
// `kQuestionNoChannelPrefix` / `kQuestionNoChannelMiddle` /
// `kQuestionProviderFailedPrefix` / `kQuestionOptionInfix` 唯一文本环 +
// 纯函数 `QuestionMustBeObjectText` / `QuestionNeedsTextText` /
// `QuestionNeedsOptionsText` / `QuestionTooManyOptionsText` /
// `QuestionOptionNotUsableText` / `QuestionOptionMustBeStrText` /
// `QuestionOptionNeedsLabelText` / `QuestionDupLabelText` /
// `QuestionNoSelectionText` / `QuestionSingleSelectionText` /
// `QuestionNotOptionText` / `QuestionNoChannelText` /
// `QuestionProviderFailedText`（前缀嵌套转调，选项缀经 `kQuestionOptionInfix` 单源）
// 十五腿同词消费（同单元内，零新依赖边；带数形经实现区既有 text.conv 边），
// 门测 tools 纯面直测一腿钉住，改词即红；wire 零变。

// 空根文面单源（P2-120）：
// `empty logical root` 在 search/lsp/patch 空根守卫三腿手写收敛；
// 叶常量 `kToolEmptyLogicalRoot` 唯一文本环（errors 叶）+
// 纯函数 `ToolEmptyLogicalRootText`
// 三腿同词消费（全经既有 errors 边，零新依赖边），门测 tools 纯面直测
// 一腿钉住，改词即红；wire 零变。

// 装配目标后缀单源（P2-121）：
// ToolApplyPatch 读/删/写失败三对六腿手写收敛；
// 叶常量 `kPatchReadFailedPrefix` / `kPatchDeleteFailedPrefix` /
// `kPatchWriteFailedPrefix` 唯一文本环 +
// 纯函数 `PatchReadFailedText` / `PatchDeleteFailedText` /
// `PatchWriteFailedText`
// 六腿同词消费（同单元内，零新依赖边），门测 tools 纯面直测一腿钉住，
// 改词即红；wire 零变。

// 装配剩余单源（P2-122）：
// ToolApplyPatch 空串/无目标/越根/已存/缺失/超大/二进制拒/兜底八腿手写收敛；
// 叶常量 `kPatchEmptyStringText` / `kPatchNoTargetPathPrefix` /
// `kPatchNoTargetPathSuffix` / `kPatchOutsideRootPrefix` /
// `kPatchCreateExistsPrefix` / `kPatchTargetNotFoundPrefix` /
// `kPatchTargetTooLargePrefix` / `kPatchBinaryRefusedPrefix` /
// `kPatchApplyFailedPrefix` 唯一文本环 +
// 纯函数 `PatchEmptyStringText` / `PatchNoTargetPathText` /
// `PatchOutsideRootText` / `PatchCreateExistsText` /
// `PatchTargetNotFoundText` / `PatchTargetTooLargeText` /
// `PatchBinaryRefusedText` / `PatchApplyFailedText`
// 八腿同词消费（同单元内，零新依赖边；带数形经实现区既有 text.conv 边），
// 门测 tools 纯面直测一腿钉住，改词即红；wire 零变。

// 应用后缀单源（P2-123）：
// ApplyPatchToLines 越界/空体/上下文/删除四腿后缀 + ToolApplyPatch 目标错组合
// 一腿共五处手写收敛；
// 叶常量 `kPatchStartsOutsideSuffix` / `kPatchEmptyBodySuffix` /
// `kPatchContextMismatchPrefix` / `kPatchRemovalMismatchPrefix` /
// `kPatchTargetErrSep` 唯一文本环 +
// 纯函数 `PatchStartsOutsideText` / `PatchEmptyBodyLineText` /
// `PatchContextMismatchText` / `PatchRemovalMismatchText` /
// `PatchTargetErrText`（前四 = 前缀纯函数嵌套转调，目标错 = 分隔单源）
// 五腿同词消费（同单元内，零新依赖边；带数形经实现区既有 text.conv 边），
// 门测 tools 纯面直测一腿钉住（含真路删除失配腿等值），改词即红；wire 零变。

// S9: 发出流式输出块；OnStream=nil 时静默 no-op
procedure EmitStreamChunk(const ACtx: TToolContext; const AItem: TToolStreamItem);
```

## 4. 工具目录（S8 深化后）

### 4.1 总表

| name | PermissionClass | Capabilities | Phase | 说明 |
|------|-----------------|-------------|-------|------|
| **ReadFile** | Read | Parallel+Idempotent+ReadOnly | **3 必达** | 读逻辑根下文件；input: path + 可选 offset/limit。B12 有界读 + 二进制拒收：`FileSize` 预检，≤ 输出帽（2000行/64KiB）全读；超大只读前 MAX-64 字节 + 同格式 marker（省略数 = 精确 size-kept；64B 预留恒大于 marker 上限，下游 §5 不再二次裁字节）；含 NUL 即具名拒收（opencode BinaryFileError 之义；UTF-16 亦拒，本工具只做 UTF-8）。B16 行分页（opencode ReadTool 主锚）：offset 1 起首行（缺省 1；<1 具名失败）、limit 最大行数（缺省直读到尾；<1/非整数具名失败，null 视同缺失）；无参数走 B12 原路逐字节等价，任一参数具名走行窗路（IFile 64KB 分块流式，常驻 ≤ chunk + 页帽；LF 分行 CR 保留无损；无 LF 尾行非空计一行）；窗脚注三态——超 64KiB 页帽截断 `(Output capped at 65536 bytes. Showing lines A-B. Use offset=N to continue.)`（总数未知）、limit 耗尽且有余 `(Showing lines A-B of M. Use offset=N to continue.)`、余下全纳 `(End of file - total M lines)`；offset 越界具名失败并报总数（空文件 + offset=1 返空串）；NUL 只嗅 served 页；行内容无行号前缀（偏离 opencode——原文可复制，位置由脚注锚定）；codex 模型面无分页（辅证默认路不变）、grok 字节区间拒于模型面。三仓：opencode ReadTool 主锚（50KB/2000行/分页/二进制拒）/ codex tool_output 预算为辅 |
| **ListDir** | Read | Parallel+Idempotent+ReadOnly | **3 建议** | 列目录；可与 ReadFile 同批 |
| **GitStatus** | Read | Idempotent+ReadOnly（Parallel=False：libgit2 同句柄非线程安全） | **3 必达** | 经 workspace/git 语义，不直链 git2 |
| **GitDiff** | Read | Idempotent+ReadOnly（Parallel=False：libgit2 同句柄非线程安全） | **3 必达** | 经 workspace/git 语义，不直链 git2；真 hunks（M5 首刀收口，core merge `5f41c2e7c`；旧“空 hunks 占位”行已过期，B13 订正） |
| **Grep** | Read | Parallel+Idempotent+ReadOnly | **Wave 1 刀 2** | 递归 literal 检索；点目录/二进制/超大跳过；文件数/结果数双帽 + 截断 marker；文件过滤走 core glob（禁第二套）；`rel:行: 文本` 行协议 |
| **Glob** | Read | Parallel+Idempotent+ReadOnly | **Wave 1 刀 2** | 递归 glob（`**` 跨层，core.fs.glob `FsGlob` 委托）；点段统一过滤；结果帽 + marker |
| **Question** | Meta | NeedsConfirm 经 policy（静态 False，同 Plan 范式） | **Wave 1 刀 3** | 单轮多问题（header/options/单多选，8 题/12 选项帽）；严格校验 + 规范答案 JSON；作答经 `TQuestionProvider` 注入（TUI 模态），无 provider headless 拒绝并记入结果 |
| **ApplyPatch** | Write | 串行（Write） | **Wave 1 刀 4** | unified diff 解析 + 应用 + dry_run；精确匹配无 fuzz；新建/修改/删除；逐文件 IsPathSafe；32 文件/1MB 补丁帽；纯核 Parse/ApplyToLines 无 IO 直测；换行保留（`SplitPatchText` 记 AEOL，`JoinPatchLines` 按原文 AEOL 写回；CRLF 仓不再翻转；门测 `T4 patch eol preserve`） |
| **Lsp** | Read | Idempotent+ReadOnly（Parallel=False：服务器表无互斥） | **Wave 3 刀 11** | 单工具 + operation 枚举（symbols/workspace_symbols/definition/references/callers/callees）；stdio JSON-RPC 直连语言服务器（Content-Length 成帧；didOpen 先行）；5 主流内置 + 候选回退（40+ 全表后移）；50 项帽 + marker |
| **LspDiagnostics** | Read | Idempotent+ReadOnly（Parallel=False：服务器表无互斥） | **Wave 3 刀 11** | `textDocument/diagnostic` 拉取（3.17；不支持具名失败）→ `<diagnostics path>` 回注块（干净 `(clean)`）；didOpen 全文 1MB 帽 |
| **WriteFile** | Write | 全部 false | **3 必达** | 写逻辑根下文件；策略串行（D6） |
| **plan_exit** | Meta | 静态 NeedsConfirm=True | **Wave 4 刀 14** | plan 完工问询切 build（批准=切 build 标记；拒绝/无通道由裁决层 fail-closed；审计沿 plan 轨名区分；plan 只读模式放行） |
| **skill** | Read | Parallel+Idempotent+ReadOnly | **Wave 4 刀 15** | 按需加载：`{name}` → SKILL.md 正文（项目 `.code888/skills` + 全局，项目优先去重；全局基经 `SkillGlobalBase` 回退链 CODE888_HOME→HOME→USERPROFILE→APPDATA，全空具名可诊断；名大小写不敏感；64KB 帽；缺失/超限具名失败） |
| **Exec** | Exec | NeedsConfirm+Streamable | **3 必达（桩可）** | **受控例外 / fallback**（D2），非主模型；须白名单；**Wave 4 刀 14 (D35)**：高风险命令（rm -rf 系/mkfs/dd 落盘/fork 炸弹/关机重启/drop database + Windows 集 del /s·/f、format、rd /s、Remove-Item、Invoke-Expression/iex）先过第二模型复核（`ReviewHighRisk` 门 + `OnReviewCommand` 通道；无通道/故障/ verdict 不过一律 fail-closed；verdict 保守 `APPROVE` 开头；`tools.review_high_risk` 可配关，默认开）。**H5（2026-11-26 全仓审查，复核绕过）**：判定改为**先按 argv 结构判、再子串兜底**——`r''m -rf /` 这类引号拆分能绕过纯子串匹配（子串找不到 `rm -rf`，但 tokenize 后 argv=[rm][-rf][/]，实际执行 `rm -rf /`）。现 `IsHighRiskCommand` 先 tokenize（引号感知，允许 `sudo`/`env`/赋值前缀），按 argv[0] 程序名与其参数形态判定（`rm` + 递归且强制/根目标、`mkfs*`、`dd` + `of=`、`shutdown`/`poweroff`/`reboot`/`halt`/`init`、Windows `del|erase|rd` + `/s`、`format`、`remove-item`、`invoke-expression`/`iex`），子串兜底保留覆盖 shell 复合串。**已知取舍**：`echo "rm -rf"` 这类「仅回显高危字样」仍会被判高危（子串兜底所致，修复前既有、方向 fail-closed），精确区分需 shell 语法树，超出本刀范围；门测已钉住该现状。；shell 启动经 `ExecShellStartArgs` 纯表（posix→`-c`，powershell→`-NoProfile -Command`，cmd→`/c`，未知 fail-closed；绝不经 sh 隐式执行；裁决三档见 permission CONTRACT §4.7（read-only/workspace/full-access），冒烟与全量测试默认 workspace 档（codeServer888 §6b）） |
| **FetchUrl** | Net | 串行（Net） | **K3** | 取 URL 文本；input `{url, max_bytes?, timeout_ms?}`；裁决经 `StrategyNet` pcNet 三道闸（deny 先行→allowlist→档位底线，空表即拒，`full-access` 显式放行除外；与工具入口门复用同一 `FetchUrlAllowed`，双门同语义）+ 工具入口门二次复核（defense in depth：复核面 `NetAllowlist/NetDenylist/NetProfile` 由 `TToolContext` 携带，生产经 `InjectToolContextPerTool` 从同一裁决面盖章，直调无复核面即拒，无测试后门）；超时/字节按“显式输入 > 上下文配置 > 内置缺省”解析；传输经 `nextpas.core.http` 实现内（唯一收敛 `code888.tools.fetch`）；截断复用 S4 输出帽，取消经 `TToolContext.Cancel`；失败 fail-closed 具名错误。三仓：借 opencode fetch 单工具形，拒云 relay/self-host 前缀等服务端形态。**R931**：allowlist 通过后再做 DNS 解析后验（`FetchHostDnsAllows`，默认 core `NetResolveAll`，字面量内网快拒、解析失败 fail-closed；无 `allow_local` 通路，显式回环亦拒），拒绝发生在传输前；重定向由 `FetchRedirectPolicy` 接管——只跟随精确同 host、拒绝 https→http 降级、每跳重跑 DNS 后验，跨 host 返回 3xx 失败而不自动跟随；生产胖桥经 `AssembleFetchToolCtx` 显式投影，避免 `TToolContext`→`TNetCtx` 重载误绑。 |
| WorktreeCreate / Apply 等 | Meta 或专用 | 待定 | **后移** | 优先走 WorkspaceCommand，不一定暴露为 LLM Tool |

### 4.1a K12 close 纯谓词（2026-09-29 落地）

> 对照：grok-build `web_fetch/{domain,ssrf,cache,overflow}.rs`。code888 取纯判定形状；
> DNS 解析由传输面经 core 面完成，此处仅对已解析 IP 做后验；禁仓内自写 DNS/套接字。

- **域归一原子**：`FetchNormalizeDomain`——去空白/尾 `/`/尾 `.`/`www.` 前缀/小写；
  `FetchDomainsNormalizeAtomic`——两表同批归一，空条跳过，任一条归一成空即整批 False
  无部分（fail-closed）。`tools.search` 仅一行转发（`SearchNormalizeDomain`），不自建第二套。
- **SSRF 后验（H13 修复，2026-11-26）**：字面量快拒经 `NetHostIsLiteralIntranet`，
  该谓词**必须先解 IPv4-mapped IPv6**（`::ffff:a.b.c.d` → 取末 4 字节复用 IPv4
  判据）。修复前只判「全 0 环回 / fe80 / fc00 / ff / 2001:db8」，mapped 形态
  全部漏判 ⇒ `http://[::ffff:169.254.169.254]/` 可读云元数据、域名返回 AAAA
  `::ffff:10.x` 时 DNS 后验也放行。门：`TestNetLiteralIntranetV4MappedV6`
  （9 条 denied + 2 条 public 放行 + 5 条原生 v6 回归）。
- **SSRF 后验**：`FetchIsExplicitLocalHost`
  （localhost/127/8/`::1`，去括号/尾点/zone）；`FetchResolvedIsLoopback`（127/8/`::1`）。
  `FetchDnsPostcheckAllows(Host, ResolvedIPs, AllowLocal)`——字面量内网须 `AllowLocal 且显式`；
  名字须提供解析 IP（无 IP 即拒）；任一解析 IP 落内网则须 `AllowLocal 且显式主机且回环 IP`，
  私有/链路本地永不经此旗放行（公名解出私网仍拒，防 DNS 重绑定）。`tools.search`
  仅一行转发（`SearchWebGateAllows`）。
- **TTL 缓存**：`TFetchCache{Entries, TTLMs, MaxEntries}`，缺省 `TTL=60s/Max=32`；
  `FetchCacheShouldCache`——仅完整内联（`not Truncated and not Artifact`）可缓存；
  `Put` 截断/产物/空 URL 静默跳过，满逐出最旧（`InsertedMs` 最小），同 URL 刷新；
  `Get` 过期（`Now-Inserted ≥ TTL` 或时钟回归）即 miss。内存封顶 `MaxEntries`。
- **溢出分流**：`FetchOverflowToArtifact(Bytes, InlineBudget, WasTruncated)`——截断或
  `Bytes > InlineBudget`（缺省 `MAX_TOOL_OUTPUT_BYTES`）即落产物，否则内联。
- **测试**：无真网 CI（fake 传输）；`test-tools` 断言快拒/显式/缓存永不缓存/逐出/分流。

### 4.1b K13 图像五级门（2026-09-29 落地）

> 对照：grok-build `xai-grok-image`（嗅探 + allow-list + 全像素解码 + 16MP 上限 + 转码）。
> code888 经 `core.image.dispatch` 单源（`DetectImageFormat` + `ImageProbeInfo`），不碰像素。

- **阈值**：`L1 嗅探 magic；L2 allow-list=png,jpeg,gif,webp,bmp（QOI/TIFF 拒）；
  L3 头探；L4 max_pixels=16777216（16MP，`kImageMaxPixels = IMAGE_MAX_PIXELS` 别名单源）；
  L5 转码直通（PNG→PNG 校验，其余头探通过即收，不自研转码器）；
  网关 `prompt_chars=2000/count=1..4`。文面单源 `ImageGateThresholdsText`。
- **执行**：`ImageInspectBytes`——L1 未识别 `iivSniffFail`；L2 `ImageAllowListed` 否
  `iivFormatDenied`；L3 头探失败 `iivTruncated`；L4 `ImagePixelsExceedsCap` 真则
  非法维数 `iivTruncated` 否则 `iivTooLarge`（core 头探同阈值先拦，本门为纵深）；
  L5 通过 `iivOk`。任一红即 False + 具名。
- **固件**：`tests/tools/fixtures/image/`（`valid.png` 1×1 真图 / `truncated.png` 前 20B /
  `notimage.bin` 文本 / `denied.qoi` 魔数 / `large.bmp` 5000×5000 头（探针帽先拦，仍 fail-closed））。
  voice 管道仍后移（网关侧已拒）。

### 4.1c R931 SSRF DNS 后验接线 + 重定向每跳接管（2026-11-06）

> 触发（真机）：`FetchUrl` 的生产路径从未调用 `FetchDnsPostcheckAllows`——纯函数与纯测试都在，
> 但 `ToolFetchUrl` 拿到 URL 后直接交给传输面；公网名解析到 10/8/127/169.254 仍会被请求。
> 同时 `TCoreHttpFetchTransport.Get` 用 `HttpGetString` 自动跟随重定向，目标 host 不复核。
> 另发现生产胖桥把 `TToolContext` 当 `TNetCtx` 调（重载 `@` 绑定到先声明的窄签名），
> 裁决面读成空 allowlist / profile=0：不是放行绕过，而是所有受 allowlist 管理的 fetch
> 被误拒（门测只走窄签名，长期未暴露）。R931 一并收口。

- **入口 DNS 后验**：`ToolFetchUrl` 在 `FetchGateCheck` 之后、传输之前调用
  `FetchHostDnsAllows(Host, Err)`。字面量内网不解析直接拒（`NetHostIsLiteralIntranet`）；
  具名主机经解析器取 IP，再复用 `FetchDnsPostcheckAllows(..., False)` 单源。
  无解析结果、解析异常、任一 IP 落非公网 → 具名拒绝
  （`endpoint resolves to a non-public address (SSRF guard)` /
  `endpoint host could not be resolved (SSRF guard)`），传输零调用。
  当前**无 `allow_local` 配置通路**：`localhost`/127/8/`::1` 同样拒（fail-closed）；
  需要本地抓取时必须另行设计显式配置，不得由模型输入翻转。
  解析器经 `SetFetchResolver` 注入（生产不设置，默认 core `NetResolveAll`；测试桩
  只替换解析，不绕过门）。
- **重定向接管**：传输客户端改为 `WithMaxRedirects(10)` + `WithRedirectPolicy(@FetchRedirectPolicy)`。
  策略逐跳判定：① 预算耗尽 → `rdStop`；② 源/目标 URL 必须可解析为 http(s)；
  ③ host 精确相等（不剥 `www`、不按父域收敛）；④ 拒绝 https→http 降级（http→https 放行）；
  ⑤ 目标 host 每跳重跑 `FetchHostDnsAllows`（首跳后改指内网同样停）；
  否则 `rdStop`。跨 host 不自动跟随：客户端收到 3xx，由 `HttpEnsureSuccess` 具名失败
  （不是把请求带到未过 allowlist 的另一台主机）。策略全路径 `try/except → rdStop`，
  绝不向 core 抛异常（core 契约：抛异常中止为 `hekRedirect`）。
- **入口单源**：`code888.tools.assemble.AssembleFetchToolCtx` 显式
  `NetCtxFromToolCtx` 后调用 `ToolFetchUrl(TNetCtx)`；胖桥注册只存本适配器。
  禁止再对重载 `ToolFetchUrl` 直接做 `TToolInvoke(@...)` 强转——FPC 会绑定先声明
  的 `TNetCtx` 重载，造成记录布局误读。
- **host 语义单源（R932）**：DNS 后验/allowlist/重定向策略使用的 host 必须与传输面
  `TUrl.Parse` 解析出的 host 相同。permission 的 `NetEndpointFromInput` 已按 RFC 3986
  重写（显式 scheme、authority 到首个 `/? #`、最后 `@` 剥 userinfo、IPv6 方括号），
  并以 `R932 parser matches transport` 对 core 解析逐 URL 对账；否则
  `https://allowed.com:443@evil.com/` 这类 userinfo 形会借道 allowlist 与 DNS 后验。
- **边界**：DNS 后验与真实连接各自解析一次，属部分 TOCTOU 缓解（grok 明示同一限制）；
  不声称 pin IP 连接。重定向同 host 才跟随是有意收紧（grok 同形）；跨 host 由调用方
  另行发起新请求，届时重新走 allowlist + DNS 门。
- **证据**：门测 `R931 fetch dns postcheck blocks private`（私网解析/解析失败/字面量
  三腿均传输零调用 + 公网正控 + 胖桥携带 allowlist）、`R931 fetch redirect same-host only`
  （同 host/升级放行；跨 host/降级/预算/非 http 停）、`R931 fetch redirect dns recheck`
  （同 host 解析转私网或解析失败即停）；负控分别移除入口后验、策略后验、胖桥适配器 →
  对应腿红，逐字节还原绿。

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

### 4.4 T4 工具收敛裁决（remediation G5/G14，2026-10-01）

- **真源裁决**：`workspace.git`（`TGitStatusKind`/`TGitDiffHunk`/`GitStatusKindToStr`）为语义真源；
  `tools.base`（`TToolGitStatusKind`/`TToolGitDiffHunk`/`ToolGitStatusKindToStr`）为透明别名，书面保留，调用点零改。
  代码级一行转发不可行：`check-modules.sh` 的 `layer()` 下 workspace/tools 同层，
  但 `wstools_denied()` 禁 `tools→workspace`（仅 `→workspace.permission` 例外）且禁 `ws→tools`，
  `core_denied()` 另禁 `tools→core.git`；任一方向加 `uses` 即红。故保持平行别名：
  枚举序数与 8 状态串（`none/new/modified/deleted/renamed/typechange/conflicted/ignored`）须逐字同序，
  漂移由 `check-duplication.sh` 规则 11 守（新增平行枚举即红）+ `test_tools` 等价门测守。
- **缺能力裁决**（`IToolGitRepository` 本轮不增方法，不扩业务；JSON 形状不变）：

  | 能力 | 去向 | 理由 | 触发条件 |
  |------|------|------|----------|
  | `DiffEx`（路径过滤+unified） | 书面 defer | 须先有 workspace 句柄适配供给（现状 `FToolCtx.GitRepo` 恒 nil，`InjectToolContextPerTool` 不盖章 git 句柄）+ `ToolGitDiff` 输入 schema 扩展；本刀只做委托/转发 | 适配器落地 + 输入 schema 扩展时透传 `DiffEx` |
  | `Log` | 书面 defer | 非 Phase 3 最小集；无模型面输入/输出契约 | `GitLog` 工具立项时透传 `workspace.git.Log` |
  | `Blame` | 书面 defer | 同上 | `GitBlame` 工具立项时透传 |
  | `IsClean` | 书面 defer | 可由 `Status` 空派生，但无独立工具契约；语义以 `workspace.git.IsClean` 为准 | `GitStatus` 需干净谓词输出时透传 |
  | `Discover` | 书面 defer | 属装配/发现面，非工具执行面 | 工具需仓库发现时经 runtime 门面注入，不在工具内直调 |

- **JSON 冻结**：`GitStatus` 输出 `[{path,index,workdir}]`，`GitDiff` 输出 hunk 六字段
  （`old_start/old_count/new_start/new_count/header/lines`）；本刀零形状变更。
  process 侧重复（`RunIn` 超时等）归 T7，本刀只守 git 工具重复。

## 5. 输出截断（S4，对照 opencode ToolOutputStore）

```pascal
const
  MAX_TOOL_OUTPUT_LINES = 2000;
  MAX_TOOL_OUTPUT_BYTES = 65536;  // 64KiB（L6 codeServer888 §5b 修订刀；fetch 侧 K3 缺省同值）

procedure TruncateToolResult(var AResult: TToolResult);
```

- `trbText`：行数 + 字节双重截断。先截行，再截字节，各加 marker。行数按 POSIX（末尾换行不另计一行；恰帽全量无 marker，帽+1 如实标记）。双帽同触发时字节省略数以**原文**字节计（行 marker 字节不计入；单帽路径公式退化一致）。
- `trbJson`：字节截断后降级为 `trbText`（JSON 截断后不合法）。
- `trbError`：不截断（错误信息完整保留）。
- exec 溢出落盘（F-E）：`ToolExec` 成功臂超 64KiB 内联预算即全文落 `.code888/artifacts/exec-overflow-<bytes>-<fnv16>.txt` + 预览 hint（`...[exec output offloaded: N bytes, full output at <path>]`，判定 `ExecOverflowToArtifact` 纯面，产物写 `WriteExecOverflowArtifact` 经 core.fs，写失败 fail-soft 落回原文）；落轨仍记截断后（turn 路 `TruncateToolResult` 照常执行，会话不二次膨胀）。内联预算恒 `MAX_TOOL_OUTPUT_BYTES`（`LInlineBudget` 在熔断臂前先赋值，两臂共用；与进程侧缓冲帽正交——缓冲帽防洪水，落盘阈定会话内联上限）；缓冲帽击穿（`Out.OutputLimited`）走上限熔断臂（`ExecOutputLimitedHint` 单源文面 `...[exec output limited at N bytes: increase memory limit for larger buffer]`，记帽内前缀 + 上限标记，不伪装全文，不走 offloaded hint）。

> 三面划界（E-series T-E3 冻结）：进程侧 `ExecMaxOutputFor=min(64MiB, memCap)` 与模型面 `TruncateToolResult`（64KiB / 2000 行）与 fetch 侧 `FetchOverflowToArtifact`（截断或超 `InlineBudget` 即落产物，否则内联）各司其职，互不合并（fetch 合并书面 defer）。
>
> 进程侧边界表（冻结，门测 `TestExecMaxOutputCpuMin` 逐项钉住，`exec.pas` `ExecMaxOutputFor` 纯面）：
>
> | memCap（字节） | 输出帽 | 依据 |
> |---|---|---|
> | `≤ 0`（不限，含 0=不限） | 64MiB 默认 | `AMemBytes ≤ 0` 守默认分支 |
> | `0 < cap < 64MiB` | cap（收紧） | 小帽收紧输出缓冲，防先缓冲再下游裁 |
> | `≥ 64MiB` | 64MiB 默认 | 大帽不放大缓冲 |
>
> 模型面（`TruncateToolResult`）与上表正交：`trbError` 永不截断（含 OOM 具名错，故 `IsOomToolError` 判定不受 marker 污染）；`trbText/trbJson` 走 64KiB / 2000 行双帽。

## 6. 并行调度（S5）

基于 `Capabilities.Parallel`：
- 默认 `False`（串行；不可并行调用在批内各自独占一 wave，天然成为屏障）
- 只读且无共享可变状态的工具（ReadFile/ListDir/Grep/Glob/skill）= `True`
- 写工具（WriteFile/ApplyPatch/Exec/Terminal）= `False`
- 只读但不并行的例外：GitStatus/GitDiff（libgit2 同句柄非线程安全，S8 替代
  旧硬编码黑名单）、Lsp/LspDiagnostics（LSP 管理器服务器表无互斥）
- `run_agent`/`Question`/`Todo`/`Plan` 等走各自 lane/人工门，不进并行 wave

当前实现（T-22，2026-10-26）：`ExecuteBatch` 按能力 × 资源键 × 批内序分层，
wave 内并行、wave 间串行；worker 只执行 Invoke，权限/前置 hook/结果/事件/
调度审计在 turn 线程按批内序提交，`events.jsonl` 与批内声明序一致。详见
[`../runtime/CONTRACT.md`](../runtime/CONTRACT.md) §3.8「T-22 并行批 wave」。

libgit2 非线程安全——通过 `Capabilities.Parallel=False` 自然禁止 GitStatus/GitDiff 并行（S8 替代了旧的硬编码黑名单）。

> 并发调度（D37 冻结 + E1/E2/E3 执行接线 + D 章 T1 全通道）：
> 详见 [`../plans/concurrency-scheduling-draft.md`](../plans/concurrency-scheduling-draft.md)
> 与 [`../runtime/CONTRACT.md`](../runtime/CONTRACT.md) §3.8（含 §3.8.1 D 章接线）。
> S5/S8 语义不变；`Capabilities.Parallel` 为通道准入的输入信号之一；
> 通道映射见 `code888.runtime.sched.SchedChannelOf`（D 章 T1：注册表真身定通道，
> file 双门、exec/net/media/meta 单门，未知 fail-closed 落 file 桶）。

### 6.1 文件 lane 路径锁（E3；R23全目标接线）

> 实现单元 `code888.tools.flock`（tools-impl 叶，仅 base 中性类型 + core facade；
> 无 IO、无线程创建）。turn 接线见 runtime CONTRACT §3.8 E3 段。

- **同路径串行**：同规范路径同时只一个持有者；不同路径互不干扰。
- **读共享写独占**：无写等待/持有时多读并发；写持有者等在途读排空。
- **写优先防饿死**：写等待期间新读不兼容，只能排队（grok-build file_operation_lock
  同形；其独占为写互斥，本单元读共享写独占更进一步）。
- **有界**：路径表 1024 条目帽 + 同路径 64 等待者帽；超帽具名拒绝，不无界增长。
- **取消/超时**：具名退出无计数残留（`path lock cancelled/timeout: <path>`）。
- **锁模式**（`PathLockModeOf`）：WriteFile/ApplyPatch 独占，其余共享（名判定稳于 schema）。
- **路径提取**：runtime.FileLanePaths单源处理实际执行上下文LogicalRoot与全目标集合；
  ApplyPatch复用tools.patch.PatchTargetPaths，包含delete的OldPath；规范化/去重/字节序取全部锁。
  单目标取实际path；ListDir空path锁根，无路径工具只走通道位。旧PathExtractSingle/PatchFirst保留原工具兼容辅助语义，生产runtime已不调用它们。
- **进程共享默认表**（`SharedPathLockTable`）：跨会话同路径互斥须全局；
  测试自建实例隔离。空条目（无持有无等待）回收，防表无界增长。
- 门测：`tests/tools/test_tools.lpr` **E3 七项**
 （模式 + 读共享 + 写独占 + 写优先 + 取消/超时 + 规范化 + 清槽复用）。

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

always 沉淀（F-F，对照 opencode once/always + 命令前缀归一）：Exec 调用经 `ExecAlwaysKey` 派生 `exec:<prefix>` 前缀键（`ExecApprovalPrefix` 最长前缀胜：`docker compose` / `git push` 等两段式归一，单段取主名，链式/空即 '' 不沉淀）；用户显式 always 选择才 `ApprovalStorePutAlways` 记前缀键（4096 有界，满则 False fail-closed）；精确键优先（拒接恒胜，fail-closed），其次前缀键——前缀批准命中即免问直行（不经确认回调；前缀记拒绝即拒，防御性分支，沉淀路径只写 True）；拒绝/无前缀只记精确键；缺省行为不变，不静默升级。通道全链：TUI `a` 键（`ckoApproveAlways`）→ `SessionConfirmAnswerPayloadAlways='approve-always'` → `efAnswerConfirm` → `AnswerConfirmAlways`（批准 + `TConfirmBox.Always` 置位，B69 批准清空 feedback 保持）→ `AskConfirm`/`ConfirmAsk` `AAlways` 出参 → turn/subagent 批准臂 `ApprovalPutAlways` 写前缀键；拒绝/无前缀只记精确键。

生命周期：`TApprovalStore` 绑定单个 `TRuntime` 实例，**不跨会话持久化**。上层可通过 `SetApprovalStore` 注入预填缓存（如加载历史决策）。

> **批量批准语义（2026-08-14 对照登记，P2）**：多文件写场景（对照 codex `apply_patch`）——同一工具调用内多文件 key 组，**全批 approved 才跳过确认**；任一文件 denied → 整批拒绝。跨会话持久化仅登记为「显式修订决策候选」：现「运行时内存不跨会话」为**有意保守默认，不改**（S10 冻结语义）。

> **变更集对象（M-P2L1，L1 变更集缺口落地）**：`TChangeSet`（`code888.tools.patch` 纯函数层，`ToolApplyPatch` 执行路径零改动）——`ChangeSetBuild` 复用 `ParseUnifiedPatch` 单源拆条（非法即 False 无半集；条目 `{Path, PatchText, IsCreate, IsDelete, Approved=False}`；片段可回喂解析器）；`ChangeSetApproveAll` 整批 / `ChangeSetApproveOne(Path)` 逐文件（不可变返回，未知 Path 一律不批 fail-closed）；`ChangeSetPendingCount` 未批计数（空集=0，前端灰显/可落盘判定依据）。三仓对照：借 opencode 写类同许可面思想 + codex 变更累积形，拒 codex 历史投影域 + opencode 会话级 revert 粒度 + grok jj 直通（本仓 git 面只读门面）。caps 降级 plumbing（传输/caps 面）归 P2 执行语义整刀，本刀只给对象。

> **变更集落盘执行（P2-2）**：`ApplyApprovedChangeSet` 门控重入——空集/任一条未批即 fail-closed（具名 error，文件零触碰）；全批即拼多文件 patch 重入 `ToolApplyPatch`（解析 + 应用单源不变，32 文件/1MB 帽同口径）；`dry_run` 透传供预览确认。对照 opencode 许可判定前置于执行器之外（借）；拒批核位塞主路（现货行为不动）。执行接线后 `IdeCapsSupported.ChangeSet` 翻 True（见 server CONTRACT `IdeCaps`）。

> **花费上报纯面（P2-3a）**：`UsageToBilling`（`TTokenUsage`→`TToolBilling` 腿 verbatim 桥：in/out 原样，cache=读+写饱和加，calls=0，负腿钳 0）+ `BuildCostReport`（billing 回显 + `BillingToMicroCents` 单源金额标量）。对照：借 opencode 每消息 cost 标量 + grok saturating 累加，拒 codex 无上报构造 + grok total 派生重算（Total 腿不动，不造第二真相）+ 服务端计费（只上报显示）。

> **M13（2026-11-26 全仓审查，并发数据竞争）**：全局终端会话表 `GTermSessions`
> 必须**全程持锁**。它是进程级动态数组，而 daemon 的 turn 是**池任务并发执行**：
> `create` 追加（`SetLength` +1）与 `kill` 挪移缩容（`SetLength` -1）会同时
> 重分配数组 ⇒ 丢条目、越界、乃至遍历到已释放数组。旧实现 `TerminalFindLocked`
> **名字带 Locked 却没有任何锁**（名不副实）。
> 修法：新增 `GTermTableMut`（惰性 `Mutex`），五处访问（count / find / drop /
> 容量检查 / 追加）全部入锁；**持锁期间只做数组操作**，不调用会话方法（PTY
> 读写可能阻塞）。
> 门：`TestTerminalTableConcurrentAccess`（8 线程并发 create+kill，断言全部
> 完成且表归零；**修复前实测 EAccessViolation 崩在 worker**）。
> 负控：撤掉追加/缩容的锁 → **段错误 RC=139 + EAccessViolation** 重现。

> **M9（2026-11-26 全仓审查，内存无界）**：`fetch` 的 `max_bytes` 原先**只在
> 传输层之后裁剪** —— `TCoreHttpFetchTransport.Get` 用 `HttpGetString`（内部
> `Max=0` 即**不限读**），整包先进内存，之后才 `SetLength(Body, MaxB)`。
> `kFetchMaxBytesCap = 1MiB` 的注释写「防内存风暴」，实际对内存零约束：恶意/
> 误配 URL 返回数 GB 即整段驻留。
> 修法：`IFetchTransport.Get` 增加 `AMaxBytes` 参数，上限**下推到传输层**
> （改用 `Send` + `HttpReadResponseBodyStringMax(MaxB+1)`，逐条复刻
> `HttpGetString` 的 GET / `HttpEnsureSuccess` / 异常释放语义）；调用方仍按
> `MaxB` 裁剪并落 marker（对外语义不变）。
> 门：`TestFetchMaxBytesPushedToTransport`（fake 记录 `LastMaxBytes`，断言等于
> 有效 `max_bytes`；**负控下推 0 时精确红** `expected: 32 actual: 0`）。

> **H4（2026-11-26 全仓审查，沙箱完全绕过）**：Terminal 工具**必须真正施加沙箱**。
> 旧实现只判「沙箱规格非空」（`IsEmptySandboxSpec`）就放行，随后 `FPty.Spawn`
> 直接跑目标 —— `path` 可 `/bin/bash`、`cwd` 可 `/`，**从不套 bwrap/Landlock**，
> 也**不校验路径**（无 `IsPathSafe`）⇒ 执行权限模型下可完全绕过
> `IsHighRiskCommand` 复核、链式拒绝与沙箱约束。
> 现修：① `Path`/`Cwd` 必须落在逻辑根内（`TerminalPathInRoot`，core.path 原语，
> 不跨 tools-impl 互引）；② 复用 Exec 臂同一套纯函数施加沙箱
> （`BuildBwrapCommand` / `BuildLandlockSpecArgs` + Landlock 自注入子协议），
> 两臂都不可用则 **fail-closed 拒绝创建**（与 Exec 同双拒因文案单源）。
> **诚实边界**：内存/CPU 帽在 PTY 面**未布防**（core `TPtyProcess.Spawn` 无对应
> 参数），已作为待反哺 core 项记录，不假装布防；本刀做到的是「沙箱约束 +
> 路径校验 + fail-closed」。
> 门：`TestTerminalEnforcesSandbox`（越根 Path/Cwd 具名拒绝 + 根内正控）与
> `TestTerminalSandboxBlocksOutsideWrite`（**真机**：bwrap 可用时根内脚本尝试
> 写 `/tmp` 必须失败；bwrap 缺席则跳过并记录，不假装通过）。
> 负控：撤路径校验 → 精确红；撤沙箱包装 → **4 门同红**（含真机写越界门）。

> **终端会话/游标纯语义（P2-3b，code888 侧）**：`TTerminalCursor`（会话域绝对字节偏移 wire `session:epoch:offset`）+ 编解码/饱和推进 + `TerminalReplayWindow`（低于 RetainedFrom 即过期显式，不静默跳；超上界钳头）+ `TerminalStateAdvance`（终态粘滞，非法迁移 False 状态不动）+ `TerminalSizeValid`（1..1024 双向门）。对照：借 opencode attach→replay→live-tail + codex 每流游标重连，拒应用层 script/tmux 伪造第二套 PTY（spawn/pump/ring 全归 core 受管门面反哺，见 ROADMAP P2-3b-core）。沙箱姿态沿现货 fail-closed；建连超时只用于握手，不做生命周期超时。

> **终端会话接线（P2-3b-wire，tools/exec）**：`TTerminalSession`（尺寸门 + 空 id 拒建 + `TPtyProcess.Spawn` + 单 pump 线程/会话落 spool）+ `Write`（主端直写）+ `Read`（spool 重放，窗判定单源；零字节即空集不 AV）+ `Kill`（树杀 + Wait 收尸；pump/调用方谁先收尸谁记终态码，Kill 再补推进 tsKilled，终态粘滞）+ `Snapshot`（spool 下界/上界/尺寸/码）+ `Resize`。spool 1MiB 环形丢头，旧游标显式过期。锁＝`Mutex` Acquire/Release 显式（jobs 同习语；guard RAII 在 pump 线程跨帧析构时 EBUSY，禁），析构顺序＝收尸→join→释参→杀残→等→释 pty→释锁（锁最后释放，泄漏即红）。线程＝`platform_thread_create/join`（relay 同形）；异常路径 pump 起失败即释锁。门测 TC-TERM-005..007（真 PTY：echo 回放+自退码 0 / cat 写读+杀非零 / 坏尺寸空 id 拒建）。

> **终端工具面（P2-3b-tool，tools/exec+assemble）**：`Terminal`（`TOOL_TERMINAL`，pcExec/seProcess/ExecCap 需确认可流式；窄槽 + 胖桥 + tlExec 三处注册，与 Exec 同位）——op 白名单入口拒（未知 op 先于未知会话判定）/ create（id 非空 + 表 32 满拒 + path 必填 + **沙箱非空门**fail-closed + 尺寸错透传）/ write（data 必填，主端直写回 written）/ read（after/max_bytes 重放，cursor+expired+state+data）/ resize / kill（树杀收尸 + **Free 即删表**，泄漏即红）/ snapshot（state+cursor+exit_code）。输出 JSON 文（Text 通道，问答面同形；data 原文不转义第二套编解码）。门测 TC-TERM-008..010 + 注册表 20 + 窄/胖绑定。

> **终端未知会话文案单源（R712，2026-10-15）**：`ToolTerminal` 未知会话一处 `'unknown session: '+Id` 手写；立本单元 `kTermUnknownSessionPrefix` 叶常量唯一文本环 + `TerminalUnknownSessionText` 纯函数（同单元内，零新依赖边），同词消费 + 门测 tools 直测一腿（`test_tools` 277→278：纯面全串钉住 + 真路含入落面等值；首版裸等值红转含入绿，无 flake）；wire 零变 + 钉住腿（改前缀即红）；回归即门。

> **终端未知 op 文案单源（R716，2026-10-15）**：`ToolTerminal` 未知 op 两处 `'unknown op (…)'` 手写（入口白名单拒一腿 + 尾 unreachable 兜底一腿）；立本单元 `kTermUnknownOpPrefix` 叶常量唯一文本环 + `TerminalUnknownOpText` 纯函数（同单元内，零新依赖边），两腿同词消费 + 门测 tools 直测一腿（`test_tools` 278→279：纯面全串钉住 + 真路含入落面等值；首跑 PTY 双 flake 红，隔离重跑转绿）；wire 零变 + 钉住腿（改前缀即红）；回归即门。

> **空 content 文案单源（R718，2026-10-15）**：`ToolTodo` 索引腿一处 + `ToolPlan` 裸腿一处 `'content must not be empty'` 手写；立本单元 `kMetaContentEmptyText` 叶常量唯一文本环 + `MetaContentEmptyText` 纯函数（同单元内，零新依赖边），两腿同词消费 + 门测 tools 直测三腿（`test_tools` 279→280：纯面全串钉住 + 双真路含入落面等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。

> **越根文案单源（R719，2026-10-15）**：`tools.fs` 三处 `'path outside logical root: '+RelPath` 手写（read/list/write 三腿）；立本单元 `kFsOutsideRootPrefix` 叶常量唯一文本环 + `FsOutsideRootText` 纯函数（同单元内，零新依赖边），三腿同词消费 + 门测 tools 直测（`test_tools` 280→281：纯面全串钉住 + read/write 双真路含入落面等值；首版缺 uses 红转绿；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。

对照：
- codex `ApprovalStore`：跨会话 JSON 持久化，键含命令主名
- code888：运行时内存，键含工具名 + 完整输入，更保守（未归一化 → 语义安全）

## 10. 不变量（模块）

1. 工具必须声明 `PermissionClass`
2. Runtime 裁决时不看工具名（S8 后并行调度改看 `Capabilities.Parallel`，但 Decide 仍只看 class）
3. Exec = 受控例外，不是主模型
4. 改前读本 CONTRACT
5. 路径安全：`IsPathSafe` 用归一化 + 精确前缀边界（S1 修复前缀匹配 bug）
   + **canonical 校验覆盖「父目录不存在」路径（H2 修复，2026-11-26）**：旧实现
   只在 `Exists(DirPart)` 时做 realpath，攻击者先放 `root/link -> /tmp/outside`
   再写 `root/link/a/b/x.txt`（a/b 不存在）即可沿符号链接在根外建目录落盘
   （实测写出根外）。现从目标目录向上找**最近的存在（或符号链接）祖先**做
   realpath，再把未存在尾段拼回判 `PathWithinRoot`；尾段不含 `..`（词法检查
   已过）故拼接不逃逸。门：`TestIsPathSafeSymlinkEscapeMissingParent`
   （越界必拒 + 根内正控 + `ToolWriteFile` 端到端不落盘）。
   注：写门测时 `Outside` 必须是逻辑根的**真兄弟目录**——放成 `root/outside`
   仍在根内（越界不成立），而 `MakeTmpDir` 同毫秒两次调用会返回同一路径。
6. 每个工具可在 `RegisterToolCap` 指定能力声明（S8）
7. 审批缓存键 = `<tool_name>:<raw_input_json>`（S10）；不哈希、不归一化

### 10.1 调用侧输入 schema 校验（S11，2026-08-15 落地）

- `ValidateToolInput(spec, input): string`——按注册 schema 校验**调用侧**输入，返回错误描述，空=通过
  - **H1（2026-11-26 全仓审查，可用性）**：循环变量必须**有符号**。`ArrayLen`/
    `ObjectLen` 返回 `UInt32`；为 0 时 `0 - 1` 在 UInt32 上得 4294967295，而
    UInt32 循环变量不回绕 ⇒ 跑满 2^32 次纯 CPU 忙等。实测空 `properties` 的
    真实 schema（`TOOL_GITSTATUS` / `TOOL_PLAN_EXIT`）单次调用 **69–121 秒**；
    任意 MCP schema 带 `"required":[]` 同样命中。现改 `Int64` 并显式
    `if NItems > 0` 双保险。门：`TestValidateEmptyCollectionsFast`（空
    required / 空 properties / 两者皆空，各断言耗时 < 1s；红门实测 121472ms）。
- 支持子集：顶层 `type=object`、`properties{field:type}`、`required[]`；未知字段放行（对既有调用宽松）；`null` 放行；`integer` 拒小数、`number` 接受整数（R704）
- 纯 core.json 解析（无 IO）；对照 opencode `Tool.make` decode——**非法 → ToolFailure 不入 Invoke**
- runtime 接线：Decide/审批通过后、Invoke 前（主 + subagent 两分支），错误落 `esExecuting`，消息前缀 `tool_input_invalid`
- **R924 参数管线 fail-closed（2026-11-06）**：
  - `PrepareToolInput(spec, raw, foldError, out doc, out input)` 是主 turn + subagent 唯一入口：`raw` 空=无参数（`{}`）；非空但不是合法 JSON → `tool_input_invalid: arguments are not valid JSON`；`foldError` 非空（fold 已在流边界判定）→ 同文面直接失败。**绝不**静默替换成 `{}` 再进 Invoke。
  - `ValidateToolInput` 对坏 schema（不可解析 / 根不是 object）→ `tool_schema_invalid`，与 `ValidateToolSpec` 注册门口径一致；旧实现三处 `Exit` 放行属 fail-open，已删。
  - fold 边界：坏参数不再炸整轮（旧行为 `FoldStreamDeltas failed` 终止 turn），而是 `TToolCall.InputError` + `Input={}`；runtime 在权限/审批门之前拦下，不浪费人工确认（门测 `R924 malformed input skips approval`）。
  - 成功路径调用方必须让 `doc` 活到 Invoke 结束（`input` 是根视图）。
- **R925 截断调用可恢复（2026-11-06）**：`message_end` 时 `tool_use_end` 未到（长参数撞输出上限 / 干净断开）→ fold 为每个 open tool 合成 `tsPending` part（`Input={}` + `InputError`；`frLength` 用专门文面「break large payloads into smaller calls」），runtime 在权限/审批门前回 `tool_input_invalid`；`frCancelled`/`frError` 仍硬失败。旧行为 `FoldStreamDeltas failed: message_end with open tool_use` 终止整轮，已删。

### 10.2 per-tool 参数化（S12，2026-08-15 落地）

- `TToolContext.ExecTimeoutMs`：Exec 单次执行超时（毫秒；<=0=内建默认 `CODE888_TOOL_EXEC_DEFAULT_TIMEOUT_MS`=120000·2min，旧“0=core 默认”无实现——core `RunIn` 本无超时；B17 归一后恒走 `RunInTimeout`，无无界执行）→ `ToolExec` 用 `RunInTimeout`；超帽（`CODE888_TOOL_EXEC_MAX_TIMEOUT_MS`=3600000，与 cli schema 上限同源；上限 1h 理由：长编译/大仓 git/全量测试单 exec 可跑数十分钟，600s（opencode max）会被正常构建误伤，行为不变）钳回帽内。取值锚：codex 10s 默认过期偏短（构建/测试跑不够）不取，opencode 2min 可配默认主锚；显式配置仍优先。三仓：codex `DEFAULT_EXEC_COMMAND_TIMEOUT_MS` / opencode `bashDefaultTimeoutMs ?? 2min` / grok 全门分级超时——三家皆恒有界，无无限执行。
- 执行上限内核强制（L6 codeServer888 §5b，2026-10-04 落地）：`tools.exec_mem_limit_mb`（0→512M 缺省，显式值 64..8192，界外 pre-spawn 拒，子进程永不建）经 `TRuntimeEnv.BuildExecCtx` → 窄片 → `ToolExec` → `ExecRun` 落字节面 `ICommand.MemoryLimitBytes`（core.process 反哺，core 跟随最新 main，记录见 `NEXTPAS_CORE.rev`；Linux RLIMIT_AS/Windows Job Objects（core `supported` 判定：Linux/Android 与 Windows 真布防，其余平台 `False` 走裁决层 policy-only；macOS RLIMIT_AS 实测有效性未在本轮验证，以 core 门面为准）；0=不布防）。`ExecRun` 双路径恒 `NewProcessGroup(True)`——超时/取消击杀含孙进程（core group-means-group）。超限内核杀子进程 → `TProcessOutput.OutOfMemory`（S0 修正：仅布防下信号死亡置位——内核 OOM-killer/RLIMIT 突破/abort 类；退出码路径无耗尽证据恒走普通失败分支）→ 具名失败 `out of memory (limit NMB): …`（`tools.errors.OOM_ERROR_PREFIX` 单源，判定 `IsOomToolError` 认包含；`TimedOut/Cancelled` 之后、`ExitCode` 之前判定，永不伪装超时）+ post-tool 域 `oom_killed` hook part（主 turn 路 + 嵌套 subagent 路双触发，`HookPayloadOomKilled`，沿 `budget_exhausted` 纯构形；分发走 `htPostToolUse`，不新增 `THookType` 维度）。CPU 帽冻结语义：`CPU 帽 = turn 级超时上限 min()`（F-G 单源 owner `ExecTimeoutCpuMin` 纯面，`ApplyCpuTimeoutCap` 一行转发，条件唯一出处；配置超时>0 且 CPU 界内且 cpu×1000 更严才收紧；env 胖门经同一纯面收敛，见 check-duplication 规则 15）。独立 CPU 带宽配额（E-series T-E9 + M14-L6 F-A）：`tools.exec_cpu_quota_pct`（0=关；1..400 界内）经 `BuildExecCtx` 盖入窄片尾部 → `ToolExec` 经 `ExecCpuQuotaPctResolve` 有效化 + 界外 pre-spawn 拒（`ExecLimitDeniedReason('quota')` 单源）→ `ExecRun` 经 `ICommand.CpuQuotaPct` 传 core（Q1 内核 + F-A Linux cgroup v2 配额池真节流：16 槽 quota-affinity，池就绪翻转 `cpu_limit_supported`；Win Job CPU rate 真布防；余者 policy-only fail-closed；节流非杀，永不记 `OutOfMemory`）。子进程 OOM 分级（F-B）：`tools.exec_oom_score_adj`（0=继承不写；显式 -1000..1000 界内）经 `BuildExecCtx` 盖入窄片尾部 → `ToolExec` 经 base `OomScoreAdjResolve` 单源有效化 + 界外 pre-spawn 拒（`ExecLimitDeniedReason('oom')` 单源）→ `ExecRun` 经 `ICommand.OomScoreAdj` 传 core spawn_opts 子臂确定性写入（core reland + 链式面；0 不写继承）。引擎自保：启动链 `ApplyEngineOomProtection` 调一次（-200，fail-soft 不拒启，重入幂等）。输出联动：`ExecRun MaxOutput=min(64MiB, memCap)`（`ExecMaxOutputFor` 纯面；0=不限守 64MiB 默认；下游 64KiB `TruncateToolResult` 不变）。并发联动：RAM 乘法准入见 runtime CONTRACT §3.8（`(running+1)×mem ≤ RAM×60%`，超限排队再 shed）。超时杀 grace（M14-L6 F-C 落地）：`ExecRun` 双路径恒带 `TimeoutGrace(1000ms)`——到期先整树 TERM，宽限内干净退出即收尸，耗尽再整树 KILL；超时判定 TermKill 形（信号死亡 True，捕获者干净退出 False，永不伪装 OOM；门测 `exec timeout kills long run` 钉住超时字面 + 非 OOM）。沙箱（M14-L6 F-D 落地，D6 收尾硬化）：bwrap 优先 → Landlock 自重入 confine（`--landlock-confine-child`，父永不自限；内协议父传完整规格计数定宽 argv，子经 `SandboxLandlockRestrict` 单源映射 restrict，与 bwrap 臂同策略）→ 双拒因 fail-closed（`landlock confine failed` / `landlock unavailable`，mac/win 走后者；门测 `sandbox dual refusal wording` 钉住字面）。进入 confine 前 true-目标 5s 预检探针（LSelf 须实现 confine 协议，否则拒收——门测二进制等非宿主零 spawn 确定性拒绝；子异常一律收拢 exit 125）。doctor 第 6 行带内核态后缀（`kernel=rlimit` vs `kernel=policy-only` + `kernel=cpu:rlimit` vs `kernel=cpu:policy-only`）。
- config 键（cli schema 校验）：`tools.exec_timeout_ms`（0..3600000）、`tools.exec_allowlist`（Exec 命令主名）、`tools.write_allowlist`（workspace 档写路径前缀；空=根内全量）、`tools.net_allowed_domains`（Net 域名，FetchUrl 复用，空=全 deny）、`tools.fetch_timeout_ms`（0..120000，K3）、`tools.fetch_max_bytes`（0..1048576，K3）
- 异常收拢（B17）：`ToolExec` 除 `EProcessError` 具名分支外加 `TObject` 兜底（B10 先例，`CurrentExceptionMessage` 取因）——spawn 块与 `OnStream` 投递皆在保护内；异类异常落 `tool_result`（`exec failed: foreign: …`）而非杀 turn（daemon 池 worker 无 except、`TurnTaskProc` 仅 finally，逃逸=丢 worker + 客户端悬挂）
- 接线：`runtime.ApplyConfig` 读 `tools.exec_timeout_ms` → 每轮工具调用注入 `FToolCtx.ExecTimeoutMs`；`tools.fetch_timeout_ms/max_bytes` → `TRuntimeEnv.FetchTimeoutMs/FetchMaxBytes`（0=未配；钳制由工具侧 `ResolveFetch*` 执行，显式输入优先）→ `InjectToolContextPerTool` 盖章进 `FToolCtx.FetchTimeoutMs/FetchMaxBytes`；联网裁决面（`FPermCtx.NetAllowlist/NetDenylist/Profile`）同点盖章进 `FToolCtx`（FetchUrl 入口门复用同一面二次复核；R931 胖桥经 `AssembleFetchToolCtx` 显式投影到 `TNetCtx`，禁止重载 `@` 直转）；cli `analyze --tools` 组装点把两个白名单键读入 `PermissionContext.ExecAllowlist/NetAllowlist`（空=全 deny 不变）
- 白名单**不**进工具层（工具无此语境；对照 code888 工具/权限分离，见 permission CONTRACT）

> 队尾 defer（E-series T-E10 冻结，本轮不做；入队条件见右列）：
>
> | 队尾项 | 现状（正确形态） | 入队条件 |
> |---|---|---|
> | 超时杀 grace | 立即 Kill（含孙进程回收，`NewProcessGroup(True)`） | core 新终端 `Spawn+WaitGraceful`（`ICommand` 一次性终端无 grace 形，`WaitGraceful` 只在 `IChild` 句柄上；重组属 core 新终端） |
> | Landlock 沙箱 | 缺席 fail-closed（mac/win 无替代隔离面） | core 反哺队列尾部 |
> | macOS `RLIMIT_AS` 实测有效性 | 以 core 门面为准（未验证） | core 侧实测结论 |
> | fetch-overflow 与模型面截断合并 | 各司其职，互不合并（§5 三面划界） | 书面 defer（见 §5） |
>
> X8 冻结（2026-10-14，A-X8-4 口径）：`RLIMIT_AS/RSS` 硬帽永不立——cgroup `memory.max` + 输出封顶 + OOM 分数三件套代替（反哺队列 bridge §6.10 XQ1/XQ2）；总量账本（turn 级多 exec 总和/跨 turn 累积）列后继，本轮不做。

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
- **装配文本单源（P2-157）**：`LoadSkillBody` 缺失/读失败/超限/解析失败四腿 +
  `LoadAgentBody` 未知/缺失/读失败/超限/解析失败五腿共九处手写收敛；立 skill
  叶常量九前缀唯一文本环 + 九纯函数 `SkillFileMissingText` /
  `SkillReadFailedText` / `SkillTooLargeText` / `SkillParseFailedText` /
  `UnknownAgentText` / `AgentFileMissingText` / `AgentReadFailedText` /
  `AgentTooLargeText` / `AgentParseFailedText`（纯字面转调 inline，同单元内
  零新依赖边），九腿同词消费 + 门测 tools 纯面直测一腿（`test_tools`
  273→274：九纯函数确定 + 字面全串九钉住 + 真路七腿等值，读失败双腿为异常
  注入面仅字面钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。
- **调用文本单源（P2-158）**：`ToolSkill` 缺名/空名/未知三腿共三处手写收敛；
  立 skill 叶常量三件唯一文本环 + 三纯函数 `SkillNameMissingText` /
  `SkillNameEmptyText` / `UnknownSkillText`（纯字面转调 inline，同单元内
  零新依赖边），三腿同词消费 + 门测 tools 纯面直测一腿（`test_tools`
  274→275：三纯函数确定 + 字面全串三钉住 + 真路三腿含入落面，Res.Error 经
  MakeErrResultCtx 带调用上下文包装，断纯函数全串含入；首版裸等值红转绿，
  无 flake）；wire 零变 + 钉住腿（改词即红）；回归即门。

## 10.6 MCP 生产级（K3，对照 grok-build xai-grok-mcp servers/owned_clients/oauth/elicitation/tool_name/generation）

- **init 状态机**：`TMcpInitState`（NotStarted→Starting→Finished→Complete，
  非法迁移拒绝）+ handshake 集合（空集不 Complete）+ generation（每次 Begin
  加一，热更认领代际）。`McpIsReady` 仅 Complete 为真。
- **工具限定名**：`McpToolName`（`server__tool`，任一空/`__` 歧义即 `''`）+
  `McpSplitToolName`（恰一个 `__` 且两段非空，否则 malformed False）。
- **用户配置（T-24 单源）**：`mcp.servers` JSON 数组，项
  `{name,transport,command,args,env,allowlist}`；`McpParseServers` 空串/
  `[]` = 未配置，根必须数组，上限 64，未知字段 fail-fast；`name` 经
  `McpCheckName` 校验；`transport` 仅空/`stdio`；stdio 必填非空
  `command`；`args` 字符串数组；`env` 对象（键 `[A-Za-z_][A-Za-z0-9_]*`，
  值字符串，转排序 `K=V`）；`allowlist` 逐项 `McpToolName` 校验、空 =
  全部；错误文本含 `mcp.servers[<i>] (name="…"): …`。
  `McpApplyConfig` reconcile：未列出 server 关闭并移除；同 spawn + 已连接
  + ready 复用；单 server 失败只进 `TMcpRuntimeReport`（隔离），解析失败
  fail-fast（CLI 退出 3）。
- **启动装配（T-24）**：`McpStartServer` = `RegisterServer` → `InitReset`
  → `InitBegin` → `McpWireConnectEx`（args/env）→ handshake →
  `InitComplete` → `McpWireListToolInfos`（上限 1000）→ `SetToolDir` →
  alive；失败关连接 + dead + 退避。启动超时
  `kMcpStartupTimeoutMs = 3000`。
- **R943 工具目录 schema 类型门（本仓 fail-closed，不依赖 core 反哺）**：
  `TMcpStore.SetToolDir` 在 `McpCheckName` 之后对每条 `InputSchemaJson`
  过 `McpToolSchemaValid`——空串（远端未给 inputSchema，由
  `assemble.McpSchemaOrEmpty` 兜成 `{}`）或合法 JSON 对象才收；
  非空但非对象 / 坏 JSON 一律 **False 拒整批、不部分落库**（与名称门
  同形）。旧实现只校验 Name，坏值落库后被 `McpSchemaOrEmpty` 静默退化
  成无约束对象注册，把远端协议违约伪装成「工具本无参数约束」。
  门测 `R943 set tool dir rejects bad schema`（对象/空串正控 + 串/数组/
  null/坏 JSON 四腿拒 + 拒后旧目录不覆写）；负控类型门恒真或只认非空
  均红。
- **生命周期（T-24）**：`McpSupervise` = `McpPollOnce` + 对 dead/断线
  server 经 `TakeSpawnCandidate` 重连（60s cooldown + in-flight token）；
  由 server `Handle`、TUI `JobsTick`、CLI analyze 在回合前调用；wire 不持
  线程。
- **不可达退避**：`McpNoteUnreachable`/`McpCoolingDown`（时刻 ANowMs 注入；
  60s cooldown / 600s lease 走 version 单源；超 lease 惰性清理）。
- **OAuth 状态机（无传输）**：`TMcpOAuthState`
 （Idle/AuthPending/TokenPending/Ready/Failed）+ `TMcpOAuthEvent`
 （Begin/AuthCodeReceived/TokenGranted/TokenDenied/Refresh/Reset）。
  `McpOAuthCan`/`McpOAuthStep` 为纯函数；`McpOAuthBegin/GotCode/TokenOk/
  TokenFail/Refresh/Reset` 为已知服务器薄寄存（未知一律 False）。
  传输桥在 `tools.mcp.oauth`（经 core `oauth.pkce` + `HttpPostString`，
  `IHttpClient` 注入 fake 可测；成功才推进状态机：denied 即 failed）。
- **配置 diff（无重启）**：`McpDiffConfigs`（旧/新 JSON 数组快照串 →
  Added/Removed/Changed 三名表；同名比 command/url；快照非法/无名/重名即
  False）。调用方按名认领 handshake 代际，仅拆装变化 server。
- **图标配额**：`McpCheckIconQuota`（8 图/每图 64KB/总量 512KB，走 version
  单源；空集即真；超限 False + 具名理由）。
- **disabled_tools**：内存登记（`McpDisableTool`/`McpEnableTool`/
  `McpIsDisabled`/`McpListDisabled`，qualified 名，`McpClear` 同清）+
  JSON 往返（`McpEncodeDisabled`/`McpDecodeDisabled` 经 core.json，非法即
  False；`McpExportDisabled`/`McpImportDisabled`，失败保持原登记）。
- **提示词装配**：`server.commands.CommandsForRoot` 经 `McpListPrompts` 读
  tools.mcp 注册表（空/非空两态；同名 builtin 优先，见 test_agent 两门测）。
- **装配（T-24 逐工具面）**：`RegisterMcpToolsTo` 先按 `McpListServers`
  快照逐 server 注册兼容网关 `server__call`（schema 恒 `{}`，caps 保守），
  再经同一 store 补逐工具 `server__tool`（真实 `inputSchema` 透传，上限
  1000；`''`/`call`/disabled/不在 allowlist 即跳过）；class 保守二选一
  （`Url 非空→pcNet`，否则 `pcExec`）；网关 caps
  `Parallel=False/NeedsConfirm=True/IsReadOnly=False/Streamable=False`；
  exposure `teDirect`（`RegisterExecInvoke` 缺省，见 registry.pas:276）；
  `McpGatewayExec`/`McpToolExec` 真调 `McpWireCallTool`（`args`/`arguments`
  透传、`{}` 缺省；成功 `MakeToolResultOkJson` + `TruncateToolResult`，
  失败具名 fail-closed）+ `McpIsDisabled`/`ToolAllowed` 前门；lane 同 class
  派生（`DeclareMcpLanes` 单源；disabled/allowlist 与注册循环对称）。
  代际认领 `TToolRegistry.ClaimGeneration`（per-registry；网关键 = server，
  逐工具键 = server__defs；同 registry 同代去重、重连新代刷新，跨 registry
  隔离；工具目录为空时不认领，目录就绪后的同代首见仍注册）。Streamable
  HTTP 无实现，标 stdio-first。
- **OAuth 指针（传输桥，5-8 行冻结）**：状态机 `Idle/AuthPending/TokenPending/`
  `Ready/Failed` + 事件 `Begin/AuthCodeReceived/TokenGranted/TokenDenied/`
  `Refresh/Reset`；`McpOAuthCan/Step` 纯函数，薄寄存仅已知服务器推进；
  `McpOAuthAuthorizeUrl/ExchangeCode/RefreshToken` 经 core `oauth.pkce` +
  `HttpPostString`（`IHttpClient` 注入；`127.0.0.1:0/callback` + 随机 state +
  5min；pending-commit 单文件 `mcp-auth.json`（`BuildAuthJson` 绑定
  `server + token_url + access_token + refresh_token`，缺字段存空串不伪造；
  交换/刷新两路同源；落盘失败回 `Idle` 报 `persist failed`（成功含持久化）；refresh 互斥；force 驱逐；
  headless 报 `NeedsInteractiveLogin`）；内存 bearer 头（空即空头）；
  单文件凭据 `0600`（先 `Chmod` 后写，锁内全程）+ flock；token 永不进日志；headless 门 fail-closed。
- **wire 收口（T-24）**：`TDeferredNotifyMcpChannel` 把无 id 的
  `notifications/initialized` 挂起，随下一请求同帧前导写出（协议顺序不变，
  握手零等待；仅 stdio 行通道）；`McpWireCallTool` 区分业务 `isError`
  （`mcp tool error: …`，保留连接）与传输/解码失败
  （`mcp wire: transport failure: …`，关连接 + 退避）；错误文本上限
  `kMcpWireMaxErrorText = 2048`。
- **wire 异常文本可区分（T-24b，2026-11-24）**：`initialize` / `list` / `call`
  三处 `except` 一律经单源助手 `McpWireExceptText(AOp, E)` 渲染，形如
  `mcp wire: <op> failed [<类别>]: <原因>`——前缀稳定（既有消费者与日志按
  前缀分类）、类别取自 core 单源 `AgentErrorCodeName`
  （`transport`/`timeout`/`protocol`/`config`…；非 `EAgentError` 记
  `unhandled`，防御位）、原因透传异常 `Message`，整体受
  `kMcpWireMaxErrorText` 约束（与工具错误回喂同预算）。**行为不变**：失败
  仍是 fail-closed 返回 + 具名 `AErr`，关连接/退避仅由既有调用方
  （`McpStartServer`→`NoteStartFailure`、`McpWireCallTool` 传输分支）决定。
  动机：改造前三处把异常压成同一句通用文本，「子进程死」与「对端协议违约」
  在用户/模型可见面完全同形。门测
  `tests/tools/test_tools.lpr::TestMcpWireFailureTextObservable`（fixture
  `crash-list`→`[transport]`、`bad-list`→`[protocol]`、`crash-now`→
  initialize `[transport]`，并断言两类文本必须不同）。
- **CLI/TUI 只读面（T-24）**：CLI `mcp list|status`（`--format plain|json`，
  无位置参数；配置非法退出 3，单 server 失败仅 stderr）；TUI `/mcps
  [list|status]` 经 `IMcpStatusPort` 窄口读 store 快照（不触 wire）。
- **inputSchema 端到端 fail-closed（外部阻塞 ② 收口，2026-11-24）**：远端
  `tools/list` 的 `inputSchema` **缺席 = 合法「无约束」**（目录里保持空串），
  **在场但非对象 = 协议违约**：core `TMcpClient.ListTools` 抛
  `aecProtocol`（`mcp: tool inputSchema not an object`），wire 层经
  `McpWireExceptText` 报 `mcp wire: list failed [protocol]: …`，启动链
  `McpStartServer` 标 `mssDead` + 退避，且目录**零条目**——不会退化成
  无约束工具注册（fail-open）。门测
  `tests/tools/test_tools.lpr::TestMcpBadSchemaFailClosed`（fixture 模式
  `bad-schema`/`no-schema`/`schema-object` 三腿 + 负控：把坏值换成合法对象
  即红）。
- **实测（T-24，2026-10-21）**：`probes/mcp_startup.py` 3 组 × 7 轮中位——
  baseline `code888 version` 6.9/6.6/9.1 ms、空 `mcp list` 6.3/6.7/7.1 ms、
  配置单 fake server 后 `mcp list` 51.2/51.5/55.3 ms，装配增量
  **44.4/44.9/46.2 ms（门 ≤50 ms）**，空配置增量 −0.6…−2.0 ms（零成本）；
  `MCP-STARTUP: PASS`。夹具以 `python3 -S` 启动（stdlib-only，跳过 site 发现
  噪声；协议路径不变）。CLI 手工对照：`mcp list` 53 ms 列 3 工具，`mcp status`
  报 `state=alive ready=yes connected=yes tools=3`；缺 command 配置 exit 3。
  证据 `build/logs/mcp-startup-20261021.log` / `mcp-startup.json`（可重放）。
- **ask 指针（elicitation→Question 桥，5-8 行冻结）**：单题 `{Header:Server,`
  `Text:Prompt, Options:[{Caption:Key}]}` 单选；选中即 `Value=Key/` +
  `Cancelled=False`，拒绝/无 provider/校验失败即 `Cancelled=True`；
  桥宿主为 `tools.assemble`（reg 层；base 禁依赖 question impl）+
  `McpInstall/UninstallQuestionBridge`（默认不安装，fail-closed 保持；
  `question.GetQuestionProvider` 加性取数口）；零新模态，复用 `view.approval` +
  Question 模态；`keybinds` N/A 注记解除为“经 Question 桥”。
- **liveness 指针（存活/退避/超时，5-8 行冻结）**：`InFlight{token,started}`
  防双 spawn（仅已配置者候选）；`McpPollOnce(AStore,ANowMs)` 纯面（cooldown
  跳过 + lease 惰清，供 tick 驱动，不另起线程，500ms 语义冻结；代际认领
  在装配层 `TToolRegistry.ClaimGeneration`（per-registry，见上「装配」））；
  `onclose→failed + ToolListChanged` 经 hooks 既有扇出（不新增 `THookType`；
  `McpCloseAndBroadcast` 组装 wire 关闭 + `NoteClosed` + `htWorkspaceEvent`
  `ToolListChanged` 广播）；
  调用三件套（timeout 缺省 30s/上限 120s + progress 重设 deadline + Cancel）；
  退出 `core.process` 树杀；`RetryWait` 留 `shared.tokens` 单源。
- 门测：`tests/tools/test_tools.lpr` K3 组（init/命名/退避既有 + OAuth/diff/
  配额/disabled 本刀新增）+ `tests/version` 配额 pin + `tests/server/
  test_agent.lpr` 空/非空装配两态；T-24 用户闭环 7 例（config 解析/非法
  fail-fast/启动列举调用/allowlist+disabled/单 server 失败隔离/崩溃重连/空
  配置零成本；fake stdio server 真进程往返），`test_tools` 388 绿 +
  `test_agent` + `test_slash`/`test_app` `/mcps` 面。
- **X8-T6 Streamable wire 规格冻结（2026-10-14，docs-only；wire 零实现、零新 `uses`）**：`TStreamableChannel{probe POST, no-GET}`（探活不用 GET：合法永不结束 SSE 会挂发现）+ `Accept: application/json, text/event-stream` + `Mcp-Session-Id` 独立传输会话头（禁复用 agent `(tenant,sessionId)` 路由键充数，X8-G31）+ `Last-Event-ID` 重放/outbox/未 ack 窗（借 relay `TRelayOutbox128/Unacked32/cursor` 形，另立 MCP 语义，不直复用）+ GET 独立流端点订阅循环（复用 core `StartSSE/ISSEEventWriter` + 白名单过滤 + 15s 心跳/onActivity 双保活）+ 发现→握手→恢复分层（codex rmcp 同形）+ stdio 复用 `core.process` + `server.rpc` 帧（MCP 不写第三套成帧/组包）+ 失败表（404 会话过期仅恢复一次、401/403 透传不重试、瞬态 HTTP 与 JSON-RPC 分层重试）+ 中断三态（`ToolFailure`/中断/缺陷不可互吞，`abort→cancelAll` 双发 + `reader.cancel` 必 finally）；TC-DEP 冻结：MCP 单元直连 `http` 即红，`fetch` 白名单不扩；OAuth 保持纯函数（授权 URL/令牌 HTTP 列后继）。
- **X8-T8 B 回退冻结（2026-10-14，本轮不循环）**：`/event` 保持单帧 `server.connected` 即 Close（行为零变）；订阅循环 + 白名单过滤 + 心跳/onActivity 列后继（待 X8-T10 帧上限反推后另刀）；不在 `server.http` 内打补丁第二套 SSE。

## 10.7 跨平台（T3–T8，2026-10-01 落地）

> 平台差异经 `nextpas.core` 门面收敛，tools 侧零散 `IFDEF` 禁止新增（guard 见 T2）。
> 本章冻结本轮已落地的跨平台语义；未列事项以各工具行 + fail-closed 为准。

| 面 | 冻结语义 |
|----|----------|
| 路径比较 | `IsPathSafe` 词法经 `PathNormalize` + `PathWithinRoot`（兄弟前缀/退化根 fail-closed）；canonical 回退经 `PathJoin`（禁 `'/'` 手拼）；锁键经 `NormalizePath`（`PathNormalize` + `ToSlash` + 尾斜杠剥除；`a/../b`、`./x` 归一）；点段忽略含反斜杠形；遍历展示前缀归一斜杠形（`rel:行:文本` 展示协议刻意 `'/'`，与 Full 的 OS 分隔符分离） |
| 遍历 | `WalkDir` / `GlobWalkDir` 缺省跳过链接目录（防循环与 root 外逃逸；判定异常跳过，fail-closed） |
| 换行 | `DetectLineEnding` → `NormalizeToLF` → `ConvertBackToEOL` 单源（`tools.truncate` 纯叶，单次预分配线性）；补丁写回按原文 AEOL（crlf/lf/cr/none；新建文件走 LF）；门测 `T4 line ending leaf` + `T4 patch eol preserve` |
| 编码 | UTF-8 模型面；UTF-16 亦拒（有意语义，具名错误保持） |
| 执行 | shell 启动表见 Exec 行；Windows 高危集见 Exec 行；`TryLookPath` 经 core `pathresolve`（PATHEXT/盘符语义以 core 为准）；`bwrap` 缺席 fail-closed（mac/win 无替代隔离面，书面） |
| LSP | 可执行查找经 `LspFindExeWithSuffixes`（PATH 经 `platform_env_get_str` 与 skill 同源；Windows 后缀表由调用方传入）；URI 经 `FilePathToUri` 单源（空格/`%`/`#`/盘符转义；`rootUri` 经 `JsonQuote` 组包）；POSIX 行为零变 |
| 联网 | 字面量内网门以 `NetHostIsLiteralIntranet` 为准（10/8、172.16/12、192.168/16、回环、链路本地、未指定、组播、保留、CGNAT 全覆盖，无需 tools 侧第二表）；**R931** DNS 解析后验已接入生产路（具名主机解析后任一 IP 落内网即拒，解析失败亦拒，传输零调用；无 `allow_local` 通路，显式回环同样拒）；重定向只跟随精确同 host 且每跳重跑 DNS 后验，跨 host/降级一律不跟随；zone（含 `%`）主机与 IP 永不经 `allow_local` 放行；取消语义冻结（执行前已取消即拒；超时即取消） |
| 文件 | 覆盖保留原 mode（经 core `Stat` 门面；新建/读失败走默认；Windows 语义以 core 为准；门测 `T8 write preserves exec`）；空设备单源（`/dev/null`、`dev/null`、`NUL` 大小写不敏感；`patch.IsDevNull` 与兼容辅助 `flock.PatchFirstPath` 同义） |
| 全局发现 | 见 skill 行回退链 |

## 11. 错误契约- `ToolResult.error` 含阶段（与 protocol 一致）
- 权限拒绝：permission 侧 `PermissionDenied`（含工具名 + class）；tools 可不 Invoke
- 非法输入 fail-closed（B104）：`Default(TJsonValue)` 的 `IsValid` 误报（core `NONE=$FFFFFFFF`），`IsObject`/`JsonStringify` 直解空 doc 即 AV——`ToolExec` 守卫与 `ToolInputSnippet` 以 `TObject` 收拢，落干净错误结果（`input must be an object`）而非杀 turn；core 侧根因（`Kind` 未判 NONE）未动，有 IO/解析层（turn/subagent）先行消毒故生产路径行为不变
- Exec 非白名单：拒绝且可测
- 输出超过 64KiB / 2000 行：截断带 marker（S4；L6 codeServer888 §5b 修订刀）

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

## 14. K8 tool runtime contract pure slice（2026-09-29）

> 三层：typed-impl（`code888.tools.k8` 纯记录+纯函数） vs wire
> （protocol `TToolSpec`/`TToolResult`/`TToolStreamItem` 形状不变） vs routing
> （registry + `SchedChannelOf` 映射不变，只读消费）。`TToolContext` 只增不改。

- `[Progress,Terminal] 3-ctor`：`MakeStreamProgress` / `MakeStreamTerminalOk` /
  `MakeStreamTerminalErr`（`code888.tools.k8`）。
- `no-Terminal-is-protocol-error`：`CheckStreamHasTerminal` 为 False 即协议错误。
- `TypedExtensions` 开放注册：`RegisterTypedExtension` 同名覆盖 /
  `FindTypedExtension` / `ListTypedExtensionNames`。
- `merge_defaults`：`MergeCapabilitiesDefaults`（Timeout 0 取缺省，其余显式保留）。
- `ToolError{kind,detail,source,details}`：`MakeToolError` + `CheckErrorQuad`
  （Kind/Detail/Source 非空，Details 可空）。
- `billing 4-part`：`TToolBilling{InputTokens,OutputTokens,CacheTokens,ToolCalls}` +
  `ZeroBilling` / `AddBilling`。
- `billing 金额换算`（M-P2L1 L1 花费缺口，2026-10-10）：`BillingToMicroCents`
 （token→金额显示换算，纯整数毫厘无浮点；费率调用方注入/千 token 毫厘；
  负值钳 0，溢出钳 MaxInt64；hub L1 花费接金额面即消费此面；只换算显示，
  不做扣费真相）。
- `ToolCapabilities full set`：`CheckCapabilitiesDeclared`（Timeout>=0）。
- `BehaviorVersion unknown-hard-error`：`KnownBehaviorVersion=(1,0)`，
  他值 `CheckBehaviorVersion=False`。
- `ToolSearchIndex` 可换后端：`SetToolSearchBackend` / `SearchTools`（nil=无索引）。
- `MCP model_output never-empty`：`CheckMcpModelOutput`（空白亦拒）。
- 最小实现检查：error quad + capabilities decl + stream invariant 三函数；
  其余为纯类型/注册表扩展点，不碰 wire/routing。

### 14.1 迁移清单（tool x items）

| tool | items |
|------|-------|
| ReadFile | error quad：读失败经 `MakeToolError('io',detail,'ReadFile','')`；stream：大文件分块经 `MakeStreamProgress` + 终态 `MakeStreamTerminalOk` |
| ListDir | error quad：空根/越界具名；capabilities：ReadCap 全集声明不变 |
| GitStatus | error quad：无仓库具名；billing：只读调用计 `ToolCalls+1` |
| GitDiff | error quad：无仓库具名；stream：大 diff 进度块 + 终态 |
| WriteFile | error quad：空 path/越界/写失败具名（空 content 合法，写空文件）；BehaviorVersion：写路径走 `(1,0)` 门 |
| Exec | error quad：白名单/超时/复核具名；stream：输出块 + 终态必须有 Terminal |
| run_agent | error quad：prompt 缺失/预算具名；background 走 jobs D32 回注（语义不变） |
| todo | error quad：空表具名；merge_defaults：Timeout 取缺省 |
| plan | error quad：空内容具名；search：plan 检索经可换后端 |
| plan_exit | error quad：无通道 fail-closed；Terminal：问询终态必达 |
| Grep | error quad：空 pattern 具名；billing：命中计 Token 估算 |
| Glob | error quad：空 pattern 具名；search 后端可换（GlobFiles 直连除外） |
| Question | error quad：无 provider 具名；model_output：答案 JSON 非空门 |
| ApplyPatch | error quad：畸形补丁具名；BehaviorVersion 门 |
| Lsp | error quad：无服务器具名；stream：符号流进度 + 终态 |
| LspDiagnostics | error quad：不支持具名；model_output：诊断块非空（含 `(clean)`） |
| skill | error quad：缺失/超限具名；TypedExtensions：skill 名注册为扩展 |
| FetchUrl | error quad：deny/超时具名；billing：字节计入 OutputTokens |
| image_generate | error quad：无提供方 fail-closed；model_output：图像输出非空 |

### 14.2 全局垫片删除轮次（N2，2026-09-30）

> `code888.tools` 门面全局表（`Register/Find/List/Clear/RegisterPhase3Tools` 8 函数）与
> `registry` 旧全局（`Register*/Find*/List*/Clear/SetMeta/GetMeta/GetDefaultRegistry` 11 函数）与
> 胖 `TToolContext` 直调 19 函数，`REMOVAL_IN next-round`（`src/code888.tools.pas:50-119` 28 处）。
> 删除前提（任一未满足即保留）：① `runtime.subagent:1117,1169` 的 `FindToolSpec/FindTool` 经
> 实例 `RequireToolSpec/RequireToolInvoke` 改写；② `server.agent:2724` 同上；③ `runtime.ports:710`
> 与 `runtime.cluster:907` 的 `RegisterPhase3Tools` 经实例 `RegisterPhase3ToolsTo` 改写；
> ④ `tests/tools/test_tools.lpr` 全局用例经实例改写。删除后全局表初始化 `GDefault` 一并移除，
> 全量走 `CreateToolRegistry` 实例隔离。guard：`check-modules.sh` 拦截 `tools.pas` 新增
> `deprecated` 转发（只减不增）。

### 14.3 lsp.codec 纯叶拆分（2026-09-30）

> `code888.tools.lsp.codec`（tools-impl 叶）：成帧/组包/解析/格式化纯面下沉
> （`LspLanguageForFile/LspOperationFromStr-ToStr/LspFrameEncode-Decode/
> LspBuildRequest-Notify/ViewStr/LspParseResponse/UriToRel/LspParseSymbols-
> Locations-Calls-Diagnostics/LspSeverityToStr/FormatLspSymbols-Locations-
> Calls/FormatDiagnosticsBlock` + `TLspOperation/TLspSymbol/TLspLocation/
> TLspCall/TLspDiagnostic` + `kLspMaxItems` 单源）；`code888.tools.lsp` 仅
> 类型别名 + inline 薄转发，IO/传输/管理器/工具入口语义不动；`check-modules.sh`
> tools-impl 登记 `lsp.codec`（14 叶）。

## R752 lsp 前缀文案单源（2026-10-15；只增不改旧节）

> 范围：`tools.lsp.codec` LspParseResponse 六腿 `'lsp: …'` 手写（bad response json/response not object/id mismatch/message 直拼/unknown error/no result 各一腿，共享前缀），改词须六改。收敛：立本单元 `kLspPrefix` 叶常量唯一文本环 + `LspText`/`LspDetailText` 双纯函数（同单元内，零新依赖边；`tools.lsp` 门面 inline 薄转发），六腿同词消费 + 门测 tools 直测一腿（`test_tools` +1：三纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：tools 单模块（src 双文件 lsp.codec 叶 + lsp 门面转发 + tests 单文件 test_tools + CONTRACT R752 + focused-gate R752 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R753 获取错误文案单源（2026-10-15；只增不改旧节）

> 范围：`tools.fetch` FetchGateCheck 五腿手写（empty url/bad host/denied/read-only/not allowed 各一腿），改词须五改。收敛：立本单元五叶常量唯一文本环 + 五纯函数（同单元内，零新依赖边），五腿同词消费 + 门测 tools 直测一腿（`test_tools` +1：五纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：tools 单模块（src 单文件 fetch + tests 单文件 test_tools + CONTRACT R753 + focused-gate R753 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R772 error-quad reason 三叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.k8` CheckErrorQuad 三腿 reason 手写（kind/detail/source empty 各一腿），改词须三改。收敛：立本单元 `kToolErrorKindEmptyText`/`kToolErrorDetailEmptyText`/`kToolErrorSourceEmptyText` 三叶常量唯一文本环 + 三纯函数（同单元内，零新依赖边），三腿同词消费 + 门测 k8 直测钉住；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 k8 + tests 单文件 test_k8 + CONTRACT R772 + focused-gate R772 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_k8` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R773 behavior-version/mcp reason 双叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.k8` CheckBehaviorVersion/CheckMcpModelOutput 双腿 reason 手写（unknown behavior version / mcp model_output must not be empty 各一腿），改词须两改。收敛：立本单元 `kBehaviorVersionUnknownText`/`kMcpModelOutputEmptyText` 双叶常量唯一文本环 + 双纯函数（同单元内，零新依赖边），双腿同词消费 + 门测 k8 直测钉住；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 k8 + tests 单文件 test_k8 + CONTRACT R773 + focused-gate R773 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_k8` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R774 terminal-state 六叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` TerminalStateName 六腿状态名手写（starting/running/exited/killed/failed/unknown），改词须六改。收敛：立本单元 `kTermState*Text` 六叶常量唯一文本环，六腿同词消费 + 门测 tools 直测一腿（六常量全串钉住 + 纯函数消费叶）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R774 + focused-gate R774 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R775 terminal missing-field 前缀单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ToolTerminal 四腿 `'missing required field: …'` 手写（create 段 id/path 各一腿 + 通用段 id/data 各一腿），改词须四改。收敛：立本单元 `kTermMissingFieldPrefix` 叶常量唯一文本环 + `TerminalMissingFieldText(AField)` 纯函数（同单元内，零新依赖边），四腿同词消费 + 门测 tools 直测一腿（前缀全串 + 纯面全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R775 + focused-gate R775 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R776 terminal session-exists 前缀单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ToolTerminal 一腿 `'session already exists: '+Id` 手写（create 段重名拒）。收敛：立本单元 `kTermSessionExistsPrefix` 叶常量唯一文本环 + `TerminalSessionExistsText(ASessId)` 纯函数（同单元内，零新依赖边），同词消费 + 门测 tools 直测一腿（前缀全串 + 纯面全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R776 + focused-gate R776 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R777 terminal create-guard 双叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ToolTerminal create 段双腿手写（`terminal table full (32)` 表满拒 + `terminal create refused: no sandbox spec (fail-closed)` 无沙箱拒）。收敛：立本单元 `kTermTableFullText`/`kTermCreateRefusedText` 双叶常量唯一文本环 + 双纯函数（同单元内，零新依赖边），双腿同词消费 + 门测 tools 直测一腿（双常量全串 + 双纯面消费叶钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R777 + focused-gate R777 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R778 terminal op-failed 四叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ToolTerminal 四腿 op-failed 手写（create/write/resize failed 前缀 + read failed 整句），改词须四改。收敛：立本单元 `kTermCreateFailedPrefix`/`kTermWriteFailedPrefix`/`kTermReadFailedText`/`kTermResizeFailedPrefix` 四叶常量唯一文本环 + 四纯函数（同单元内，零新依赖边），四腿同词消费 + 门测 tools 直测一腿（四常量全串 + 四纯面钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R778 + focused-gate R778 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R779 terminal op-names 六叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ToolTerminal 六处 op 名手写（create/write/read/resize/kill/snapshot：分派比较 + 白名单拒），改名须多改。收敛：立本单元 `kTermOp*Text` 六叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（六常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R779 + focused-gate R779 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R780 terminal json-keys 七叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ToolTerminal JSON 键十九腿手写（id/cursor/state/written/expired/data/exit_code 七 distinct：B.Key 各腿）+ 两处状态值直拼（running/killed B.Str）。收敛：立本单元 `kTermKey*` 七叶常量唯一文本环，十九腿同词消费；状态值复用 R774 `kTermStateRunningText`/`kTermStateKilledText` 同词；门测 tools 直测一腿（七常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R780 + focused-gate R780 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R781 terminal err 四叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` 终端类五腿 EProcessError 手写（bad size 两腿 + empty session id/pump thread failed/closed 各一腿）。收敛：立本单元 `kTermErrBadSizeText`/`kTermErrEmptySessionIdText`/`kTermErrPumpFailedText`/`kTermErrClosedText` 四叶常量唯一文本环 + 四纯函数（同单元内，零新依赖边），五腿同词消费 + 门测 tools 直测一腿（四常量全串 + 四纯面消费叶钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R781 + focused-gate R781 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R782 terminal input-keys 十叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ToolTerminal 输入键十四腿手写（op/id/path/cwd/cols/rows/args/data/after/max_bytes 十 distinct：JsonScalarStr/Int/ObjectGet 各腿）。收敛：立本单元 `kTermInKey*` 十叶常量唯一文本环，十四腿同词消费；missing-field 纯函数入参亦同词；门测 tools 直测一腿（十常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R782 + focused-gate R782 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R783 exec error 六叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ToolExec 九腿错误面手写（cancelled 两腿 + exec failed 两腿 + external/foreign 各两腿 + timed out 一腿）。收敛：立本单元 `kExecCancelledText`/`kExecFailedPrefix`/`kExecFailedExternalPrefix`/`kExecFailedForeignPrefix`/`kExecTimedOutPrefix`/`kExecTimedOutSuffix` 六叶常量唯一文本环 + 五纯函数（同单元内，零新依赖边），九腿同词消费 + 门测 tools 直测一腿（六常量全串 + 五纯面钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R783 + focused-gate R783 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R784 exec cmd-validation 五叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ToolExec 命令校验五腿手写（missing command / chain not allowed / invalid command line / empty command name / command not found 各一腿）。收敛：立本单元五叶常量唯一文本环 + 五纯函数（同单元内，零新依赖边），五腿同词消费 + 门测 tools 直测一腿（常量全串 + 纯面钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R784 + focused-gate R784 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R785 exec reviewer-denied 四叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ToolExec 复核拒四腿手写（needs reviewer / reviewer unavailable / reviewer failed / rejected by reviewer 各一腿，共享 D35 后缀与 120 截断）。收敛：立本单元四叶常量唯一文本环 + 四纯函数（同单元内，零新依赖边），四腿同词消费 + 门测 tools 直测一腿（四常量全串 + 四纯面钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R785 + focused-gate R785 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R786 exec denied-limit 前缀单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ToolExec 限额拒四腿手写（mem/cpu/quota/oom 各一腿：`'denied: ' + ExecLimitDeniedReason(...)` 直拼）。收敛：复用本单元 `kExecDeniedPrefix` 叶常量（R784 已立，零新依赖边）+ `ExecDeniedLimitText(AWhich,AValue)` 纯函数，四腿同词消费 + 门测 tools 直测一腿（前缀全串 + 纯面钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R786 + focused-gate R786 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R787 exec oom-exit 双叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ToolExec 尾部分支双腿手写（OOM 具名组装 + exit 非零组装各一腿）。收敛：立本单元 `kExecOomMemSuffix`/`kExecFailedExitPrefix`/`kExecFailedExitInfix` 三叶常量唯一文本环 + `ExecOomText`/`ExecFailedExitText` 双纯函数（同单元内，零新依赖边；OOM 前缀复用 errors 单元 `OOM_ERROR_PREFIX` 跨单元常量），双腿同词消费 + 门测 tools 直测一腿（三常量全串 + 双纯面钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R787 + focused-gate R787 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R788 exec output-limited 双叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ExecOutputLimitedHint 双腿手写（`...[exec output limited at ` 前缀 + ` bytes: increase memory limit for larger buffer]` 后缀）。收敛：立本单元 `kExecOutputLimitedPrefix`/`kExecOutputLimitedSuffix` 双叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（双常量全串 + 纯面钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R788 + focused-gate R788 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R789 exec limit-base 五叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ExecLimitDeniedReason 五腿基座手写（mem/cpu/quota/oom 基座 + unknown 前缀各一腿）。收敛：立本单元 `kExecLimitMemBase`/`kExecLimitCpuBase`/`kExecLimitQuotaBase`/`kExecLimitOomBase`/`kExecLimitUnknownPrefix` 五叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（五常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R789 + focused-gate R789 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R790 exec in-keys 双叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ToolExec 命令输入键双腿手写（`ObjectGet('command')` / `ObjectGet('cmd')` 各一腿）。收敛：立本单元 `kExecInKeyCommand`/`kExecInKeyCmd` 双叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（双常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R790 + focused-gate R790 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R791 exec cls-names 四叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ToolExec 异常类名六腿手写（EAccessViolation 两腿 + EExternal/EExternalException 各一腿 + EExternal 前缀两腿）。收敛：立本单元 `kExecClsAccessViolation`/`kExecClsExternal`/`kExecClsExternalException`/`kExecClsExternalPrefix` 四叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（四常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R791 + focused-gate R791 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R792 exec which-keys 四叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ExecLimitDeniedReason 限额类别八腿手写（`'mem'`/`'cpu'`/`'quota'`/`'oom'` 分支判定四腿 + ToolExec `ExecDeniedLimitText` 调用四腿）。收敛：立本单元 `kExecWhichMem`/`kExecWhichCpu`/`kExecWhichQuota`/`kExecWhichOom` 四叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（四常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R792 + focused-gate R792 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R793 exec overflow-names 三叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` WriteExecOverflowArtifact 溢出产物命名六腿手写（LRel 前缀/目录/后缀三腿 + LDir 目录一腿 + LName 前缀/后缀两腿）。收敛：立本单元 `kExecOverflowPrefix`/`kExecOverflowDir`/`kExecOverflowSuffix` 三叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（三常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R793 + focused-gate R793 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R794 exec probe-names 双叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` 探针目标名两腿手写（landlock 预检 `TryLookPath('true')` 一腿 + bwrap 回退 `TryLookPath('bwrap')` 一腿）。收敛：立本单元 `kExecProbeTrue`/`kExecProbeBwrap` 双叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（双常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R794 + focused-gate R794 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R795 exec verdict-approve 单叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ParseReviewVerdict 复核 verdict 双腿手写（`Length('APPROVE')` 一腿 + `= 'APPROVE'` 一腿）。收敛：立本单元 `kExecVerdictApprove` 单叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（单常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R795 + focused-gate R795 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R796 exec risk-rm 双叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` IsHighRiskCommand rm 双腿手写（`Pos('rm -rf')` 一腿 + `Pos('rm -fr')` 一腿）。收敛：立本单元 `kExecRiskRmRf`/`kExecRiskRmFr` 双叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（双常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R796 + focused-gate R796 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R797 exec risk-rmroot 双叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` IsHighRiskCommand rm-root 双腿手写（`Pos('rm -r /')` 一腿 + `Pos('rm --recursive')` 一腿）。收敛：立本单元 `kExecRiskRmRoot`/`kExecRiskRmRecursive` 双叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（双常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R797 + focused-gate R797 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R798 exec risk-disk 三叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` IsHighRiskCommand 磁盘破坏三腿手写（`Pos('mkfs')` 一腿 + `Pos('dd ')`/`Pos('of=')` 组合一腿）。收敛：立本单元 `kExecRiskMkfs`/`kExecRiskDd`/`kExecRiskDdOf` 三叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（三常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R798 + focused-gate R798 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R799 exec risk-fork 单叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` IsHighRiskCommand fork 炸弹一腿手写（`Pos(':(){:|:&};:')`）。收敛：立本单元 `kExecRiskForkBomb` 单叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（单常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R799 + focused-gate R799 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R800 exec risk-power 三叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` IsHighRiskCommand 电源三腿手写（`Pos('shutdown')` 一腿 + `Pos('poweroff')` 一腿 + `Pos('reboot')` 一腿）。收敛：立本单元 `kExecRiskShutdown`/`kExecRiskPoweroff`/`kExecRiskReboot` 三叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（三常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R800 + focused-gate R800 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R801 exec risk-dropdb 单叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` IsHighRiskCommand 删库一腿手写（`Pos('drop database')`）。收敛：立本单元 `kExecRiskDropDb` 单叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（单常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R801 + focused-gate R801 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R802 exec risk-del 双叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` IsHighRiskCommand del 双腿手写（`Pos('del /s')` 一腿 + `Pos('del /f')` 一腿）。收敛：立本单元 `kExecRiskDelS`/`kExecRiskDelF` 双叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（双常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R802 + focused-gate R802 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R803 exec risk-winfmt 双叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` IsHighRiskCommand winfmt 双腿手写（`Pos('format ')` 一腿 + `Pos('remove-item')` 一腿）。收敛：立本单元 `kExecRiskFormat`/`kExecRiskRemoveItem` 双叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（双常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R803 + focused-gate R803 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R804 exec risk-invoke 三叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` IsHighRiskCommand invoke 三腿手写（`Pos('invoke-expression')` 一腿 + `Pos('iex ')` 一腿 + `Pos('rd /s')` 一腿）。收敛：立本单元 `kExecRiskInvokeExpr`/`kExecRiskIex`/`kExecRiskRdS` 三叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（三常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R804 + focused-gate R804 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R805 terminal cursor-sep 单叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` TerminalCursor 编解码冒号四腿手写（Encode 拼接两腿 + Decode `Pos`/`<>` 各一腿）。收敛：立本单元 `kTermCursorSep` 单叶常量唯一文本环，同词消费（Char/ShortString 同字面，经 Char 重载 `Pos`/`<>` 仍同词）+ 门测 tools 直测一腿（单常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R805 + focused-gate R805 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R806 exec limit-default 四叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ExecLimitDeniedReason 缺省后缀四腿手写（`, 0=default 512MB` / `, 0=default 60s` / `, 0=off` / `, 0=inherit` 各一腿）。收敛：立本单元 `kExecLimitDefaultMem`/`kExecLimitDefaultCpu`/`kExecLimitDefaultQuota`/`kExecLimitDefaultOom` 四叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（四常量全串钉住）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R806 + focused-gate R806 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R807 exec limit-tail 单叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ExecLimitDeniedReason 尾缀四腿手写（`')： '` + 值四处重复）。收敛：立本单元 `kExecLimitTail` 单叶常量唯一文本环，四腿同词消费 + 门测 tools 直测一腿（单常量全串钉住；failing-first 红转绿）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R807 + focused-gate R807 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R808 exec sandbox-unavailable 双叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` ToolExec 沙箱不可用双腿手写（landlock confine 失败一腿 + landlock 不可用一腿）。收敛：立本单元 `kExecSandboxConfineFailed`/`kExecSandboxUnavailable` 双叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（双常量全串钉住；failing-first 红转绿）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R808 + focused-gate R808 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R809 exec offloaded-hint 三叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` 溢出落盘 hint 行内组装三腿手写（`...[exec output offloaded: ` 前缀 + ` bytes, full output at ` 中缀 + `]` 后缀）。收敛：立本单元 `kExecOffloadedPrefix`/`kExecOffloadedInfix`/`kExecOffloadedSuffix` 三叶常量唯一文本环 + `ExecOffloadedHint` 纯函数，同词消费 + 门测 tools 直测一腿（三常量全串 + 纯面钉住；failing-first 红转绿）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R809 + focused-gate R809 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R810 exec landlock-flag 单叶单源（2026-10-16；只增不改旧节）

> **H3（2026-11-26 全仓审查，防线恒失效）**：Landlock 子进程 argv 槽位数曾少算 1
> （分配 `5+nw+nr`，实际按 `6+nw+nr` 写入）⇒ 末尾一次**越界写**（release 无
> `{$R+}`，静默覆盖相邻堆）+ 最后一个 RoBind 从未传给子进程 ⇒ 子侧
> `ParamCount < 6+nw+nr` 恒真、`exit 125`：**Landlock 第二道防线等于不存在**。
> 修法：抽纯函数 `BuildLandlockSpecArgs`（父子索引单源可测），长度改
> `6+nw+nr`。门：`TestLandlockSpecArgsLayout`（nw=0/nr=0 → 6 槽、nw=2/nr=1 →
> 9 槽、nw=0/nr=3 → 9 槽，逐槽断言含 `nr` 与最后一个 RoBind 的位置）。
> **负控改回旧长度即 RC=217 堆破坏崩溃**（崩溃栈精确落在该门）——越界写是真实的。
>
> 范围：`tools.exec` Landlock 自重入规格首位 flag 一腿手写（`LSpecArgs[0] := '--landlock-confine-child'`）。收敛：立本单元 `kExecLandlockConfineFlag` 单叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（单常量全串钉住；failing-first 红转绿）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R810 + focused-gate R810 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R811 exec landlock-ro 双叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` Landlock 自重入规格 ReadOnlyRoot 位双腿手写（`'1'`/`'0'` 各一腿）。收敛：立本单元 `kExecLandlockRoOn`/`kExecLandlockRoOff` 双叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（双常量全串钉住；failing-first 红转绿）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R811 + focused-gate R811 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R812 terminal tool-name 单叶钉住（2026-10-16；只增不改旧节）

> 范围：`tools.exec` 终端工具名 `TOOL_TERMINAL = 'Terminal'` 既有常量无门测钉住。收敛：门测 tools 直测一腿（单常量全串钉住；既有叶，首跑即绿，属钉住）；src 零改 + wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（tests 单文件 test_tools + CONTRACT R812 + focused-gate R812 注记；src/exec 零改；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R813 exec cls-sep-len 双叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.exec` 类名分隔与截断长七腿手写（外部/异类 `': '` 两腿 + `Copy(ACmd,1,120)` 五腿）。收敛：立本单元 `kExecClsSep`/`kExecSnippetLen` 双叶常量唯一文本环，同词消费 + 门测 tools 直测一腿（双常量全串钉住；failing-first 红转绿）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 exec + tests 单文件 test_tools + CONTRACT R813 + focused-gate R813 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R814 terminal caps 五叶钉住（2026-10-16；只增不改旧节）

> 范围：`tools.exec` 终端容量五叶（`kTermMaxSessions=32`/`kTermSpoolCap=1048576`/`kTermMaxCols=1024`/`kTermMaxRows=1024`/`kTermMaxReadBytes=1048576`）既有常量无门测钉住（会话表帽/环形上限/尺寸双向帽/单次重放上限）。收敛：门测 tools 直测一腿（五常量全串钉住；既有叶，首跑即绿，属钉住）；src 零改 + wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（tests 单文件 test_tools + CONTRACT R814 + focused-gate R814 注记；src/exec 零改；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿（324/0/0）+ check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R815 fs binary-refused 单叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.fs` 二进制拒收两腿手写（页路 + 全读路 `'binary file refused: '+RelPath` 各一腿），改词须两改。收敛：立本单元 `kFsBinaryRefusedPrefix` 单叶常量唯一文本环 + `FsBinaryRefusedText(ARelPath)` 纯函数（同单元内，零新依赖边），两腿同词消费 + 门测 tools 直测一腿（单常量全串 + 纯面全串 + 页路/全读路双真路含入落面钉住；failing-first 红转绿）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 fs + tests 单文件 test_tools + CONTRACT R815 + focused-gate R815 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿（325/0/0）+ check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R816 fs missing-field 单叶单源（2026-10-16；只增不改旧节）

> 范围：`tools.fs` 必填字段缺失三腿手写（read path + write path + write content `'missing required field: '+Field` 各一腿），改词须三改。收敛：立本单元 `kFsMissingFieldPrefix` 单叶常量唯一文本环 + `FsMissingFieldText(AField)` 纯函数（同单元内，零新依赖边），三腿同词消费 + 门测 tools 直测一腿（单常量全串 + 纯面双全串 + read path/write path/write content 三真路含入落面钉住；failing-first 红转绿）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 fs + tests 单文件 test_tools + CONTRACT R816 + focused-gate R816 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿（326/0/0）+ check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R817 flock 拒收文面单源（2026-10-16；只增不改旧节）

> 范围：`tools.flock` 拒收文面六腿手写（`'path lock: empty path'` 两腿 TryAcquire/Acquire + `'path lock table full: '+NPath` 两腿 + `'path lock waiters full: '+NPath` 两腿），改词须各两改。收敛：立本单元 `kFlockEmptyPathReason`/`kFlockTableFullPrefix`/`kFlockWaitersFullPrefix` 叶常量唯一文本环 + `FlockTableFullReason(APath)`/`FlockWaitersFullReason(APath)` 纯函数（同单元内，零新依赖边），六腿同词消费 + 门测 tools 直测一腿（三常量全串 + 双纯面全串 + empty path 两入口真路等值 + table full 两入口真路（灌满 1024 活条目）等值；waiters full 真路须 ≥64 阻塞线程并发，门测成本过高故纯面即钉住；failing-first 红转绿）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 flock + tests 单文件 test_tools + CONTRACT R817 + focused-gate R817 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿（327/0/0）+ check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R818 fetch 回环字面量单源（2026-10-16；只增不改旧节）

> 范围：`tools.fetch` 回环字面量六处手写（`'127.'`/`'::1'`/`'::ffff:127.0.0.1'` 两腿：SSRF 显式主机门 FetchIsExplicitLocalHost + 解析后验门 FetchResolvedIsLoopback），改词须两改，双门漂移即可能开洞。收敛：立本单元 `kFetchLoopbackV4Prefix`/`kFetchLoopbackV6`/`kFetchLoopbackV6Mapped` 三叶常量唯一文本环（同单元内，零新依赖边），两腿同词消费 + 门测 tools 直测一腿（三常量全串 + 显式门三字面量真路正负 + 解析后验门三字面量真路正负；failing-first 红转绿）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 fetch + tests 单文件 test_tools + CONTRACT R818 + focused-gate R818 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿（328/0/0）+ check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R819 git no-repo 文面单源（2026-10-16；只增不改旧节）

> 范围：`tools.git` no-repo 拒收文面两腿手写（`'no git repository attached (root=' + root + ')'`：ToolGitStatus + ToolGitDiff），改词须两改。收敛：立本单元 `kGitNoRepoPrefix` 叶常量唯一文本环 + `GitNoRepoText(ARoot)` 纯函数（同单元内，零新依赖边），两腿同词消费 + 门测 tools 直测（常量全串 + 纯面全串 + status/diff 两入口真路含入落面钉住；failing-first 红转绿）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 单文件 git + tests 单文件 test_tools + CONTRACT R819 + focused-gate R819 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿（329/0/0）+ check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## R820 lsp JSON-RPC 版本文面单源（2026-10-16；只增不改旧节）

> 范围：`tools.lsp.codec` JSON-RPC 版本文面两腿手写（`B.Str('2.0')`：LspBuildRequest + LspBuildNotify），改词须两改。收敛：立 codec 单元 `kLspJsonRpcVersion` 叶常量唯一文本环（同单元内，零新依赖边）+ lsp 薄转发别名（kLspPrefix 同款，门测经 lsp 面可见）两腿同词消费 + 门测 tools 直测（常量全串 + request/notify 两入口真路成帧含入钉住；两 builder 首覆；failing-first 红转绿）；wire 零变 + 钉住腿；回归即门。

- 落点：tools 单模块（src 双文件 codec 叶 + lsp 别名转发 + tests 单文件 test_tools + CONTRACT R820 + focused-gate R820 注记；server/runtime/cli/tui/protocol/session 零改动；core 零改动）。
- 门测：`test_tools` 全绿（330/0/0）+ check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## T-35 联网检索与模型侧读图边界（2026-10-27；决策型，只增不改旧节）

> 两项决策一并对账（G-19 + G-35）。结论：**本版均为明确非目标**，
> 零新增工具代码；已有能力按下述边界对外说明。

- **`web_search`（联网检索）= 非目标**。工具注册表不提供 `WebSearch`；
  联网只经 `FetchUrl`（http/https 取文本，`tools.net_allowed_domains`
  白名单 + denylist + 只读档位三道闸，空白名单 = 全部拒绝；超时/字节由
  `tools.fetch_timeout_ms` / `tools.fetch_max_bytes` 帽住）。理由：core
  无 provider-native 检索面、无搜索后端抽象；接入需新增搜索服务配置键与
  失败降级面，属跨 core 反哺的范围扩张，不在本版承诺。对照仓 codex
  （provider-native `web_search`）、opencode（服务端 `WebSearch` provider）、
  grok-build（`web_search` 工具）均有检索面，故本项作为**后续方向**记录，
  不以「已具备」对外表述。
- **模型侧读图 = 分两路**：
  - **已支持**：用户在 TUI 内粘贴/拖入图片（占位符 `[Image #N: path]`）→
    `TuiLoadImageRefUri` 读为 data URI → `MakeImagePart` → OpenAI/Anthropic
    适配器出站 image block（PNG/JPEG/GIF/WebP；SVG/非 base64 fail-closed）。
    CLI `--image` 由 T-36 补齐（同一协议面）。
  - **非目标**：不提供「模型读取任意本地图片文件」的工具；`ReadFile`
    保持文本语义。理由：会话内图像输入已有显式用户动作（粘贴/附件），
    再开任意路径读图会把二进制面暴露给模型且需要新的体积/解码门，
    收益不抵安全面。
- **证据口径**：`grep -rn 'web_search\|WebSearch' src tests scripts` 零命中；
  `docs/` 命中仅限本非目标说明、`docs/protocol/CONTRACT.md` 的
  `ResponseItem` 拒绝行与 `docs/remediation.md` 的计划卡。

---

### F02 工具调用流水线（2026-12-09）

> 纯单元 `code888.tools.pipeline`；执行顺序仍由 runtime.turn 持有，本单元不做 IO/执行。

- **统一词表**：`TToolInvocation`（call/tool/class/input）、`TToolDecision`（allow/ask/denial/source/rule/reason）、`TToolReceipt`（同一字段 + reviewer）。所有内置/MCP/插件工具共用。
- **拒绝分类**：`TToolDenialKind` = `fs-read/fs-write/net/capability/policy/interactive`；由 F01 裁决的 class + reason（越界/受保护/白名单/空 path）纯映射。
- **收据**：`runtime.turn.PrepareToolCall` 在权限裁决后追加 `tool_receipt` 事件（phase `tool`；call/tool/allow/ask/denial/source/rule/reason/reviewer），未知工具不进收据（不冒充已注册工具）。
- **reviewer（可选，默认关）**：`TReviewerState` 纯状态机——approve 清零、deny/timeout 累加、timeout 回退人工（Ask+interactive）、达阈值熔断（Open 后拒绝）；超时/重试由调用方时钟驱动，状态机不含 IO。
- **边界**：审批/沙箱/重试执行仍由现有 runtime/approval 实现；F02 只提供 typed 前置/收据/分类，不改执行语义。24 矩阵门测见 `test_permission`（6 class × allow/ask/deny + reviewer 六态）；1000 fuzz 非白名单字段由工具 schema 校验（F02 不另造解析器）。
- 门测：`test_permission` 147/0/0（含 F02 pipeline/reviewer）、`test_phase1` 244/0/0（真实 ReadFile 收据断言）。

本文件作为 tools 层稳定契约。S1-S10 深化结论已纳入。

## 15. 已应用文件变更事实（I01a-d2）

`ToolWriteFile` / `ToolApplyPatch` 在运行时已完成权限、pre-hook、schema 与 file-lane 准入后才调用。工具在 `IsPathSafe` 成功后捕获前像；每个实际成功写入/删除后，用执行栈内的原文和实际写入文本形成 `TToolResult.FileChanges`。结果正文与旧调用签名保持。

- owner = `tools.filechanges`，调用方 = fs/patch；扩展工具复用同一捕获/预算/发布接口。通用 IO 复用 core.fs + core.io.ReadAllLimited，UTF-8 用 core.text.utf8，schema/上限/编码复用 protocol.filechanges。
- patch 前像单独复用有界原字节捕获；core ReadFileText 供既有补丁应用语义使用（会剥 BOM/转码），显示快照保持原始 UTF-8 BOM，UTF-16/NUL 显式 unknown。
- 完整 UTF-8 无 NUL 且侧文本 ≤64KiB 才 known；超帽/二进制/读取失败整侧 unknown、文本空、truncated=true。缺席由 Lstat 的 ENotFoundError 确认，新建前像和删除后像 known 空。未知存在性按 update，保持保守。
- 发布最多64项、path≤4096B、decoded合计≤256KiB。总预算不足时整侧降为 unknown；路径无效/无剩余元数据预算/数量超帽记 omitted。没有已应用项时字段缺席。捕获/发布异常只影响呈现，保留既有执行结果。
- dry-run/路径拒绝/零应用失败无事实；批量部分成功后失败仍附已完成项。每次调用单独拥有快照，同文件多次修改不事后读最终磁盘归因。
- 当前锁边界沿§6.1与runtime CONTRACT §3.16：WriteFile单目标、ApplyPatch全部解析目标受runtime lane保护，含删除；词法相对/绝对/点段身份合一，符号链接/硬链接别名与外部进程写入仍无隔离保证。外部进程可改文件，本功能不宣称文件系统事务或全目录追踪。runtime 错误结果重建的保留与 ACP 投影在后续模块验收。

### 五仓取舍（2026-12-11）

| 对照 | 打开的源码 | 选择与理由 |
|---|---|---|
| grok-build | `crates/codegen/xai-grok-tools/src/types/output.rs::ApplyPatchFileResult`、`implementations/opencode/write/mod.rs::run` | 采用 result-owned old/new 与每次写入独立归因；UTF-8 采用严格校验以保留字节真实性。 |
| codex | `codex-rs/apply-patch/src/lib.rs::AppliedPatchChange` | 采用每次成功写后登记 applied delta；部分失败保留此前事实。 |
| opencode | `packages/cli/src/acp/permission.ts::withCompletedDiffs` | 采纳同文件多次改写不能用最终磁盘重建的限制；本层直接保留当次实际文本。 |
| deepseek-harness | `packages/core/tools/src/presentation.ts::DiffResultView` | 采用执行后显示事实与模型正文分离；复用 protocol owned 通道。 |
| t3code | `packages/provider-opencode/src/server/toolItems.ts` | 采用 provider-neutral 文件变更投影；工具保持独立于编辑器。 |

验证：真实新建→两次覆盖、patch create/update/delete/dry-run/后项失败/CRLF、二进制/坏UTF-8/侧与总量预算、失败与副本隔离；去掉旧像负控须点名连续调用归因失败。迁移：消费方可选读取 FileChanges；模型 wire 与配置/CLI 无变化。


## 16. 补丁实际目标集（I01a-d4 tools 切片）

`PatchTargetPaths(APatchText, out APaths, out AErr): Boolean` 为补丁领域的纯提取入口。复用 `ParseUnifiedPatch` 的语法、32文件/1MiB预算；每个delete取OldPath，create/update取NewPath，与实际ToolApplyPatch及ChangeSetBuild使用同一目标选择/空目标拒绝规则。成功按补丁首次出现顺序返回去重路径，保留解析器输出拼写；失败APaths为空、AErr具名且无部分集合。

- 归属tools.patch；调用者为补丁变更集与后继runtime多目标lane。通用解析/路径/IO仍用现有core facade；本接口零文件读取、不授权、不取锁。大小写/点段/相对绝对/根路径身份在runtime接线时统一，当前仅精确字符串去重。
- ChangeSetBuild对解析成功但缺失有效实际目标的输入返回False/空集合，避免生成可审批的空路径条目；ToolApplyPatch保留现有错误文面与部分应用语义。合法补丁无迁移，配置/CLI/会话格式不变。
- 路径安全继续在已授权执行入口IsPathSafe检查；纯提取允许路径安全由调用者后续裁决。多目标锁范围见§6.1与runtime CONTRACT §3.16，禁止工具内叠取runtime非重入锁。
- 门：混合create/update/delete与重复；解析器预算/错误后零集合；缺空目标；与真实ToolApplyPatch实际写盘、删除及FileChanges同值。负控退化为只取首目标/遗漏delete必须红。

五仓取舍（2026-12-11，只读打开）：codex b12ac84be9b5 `apply-patch/src/lib.rs::ApplyPatchAction`完整PathUri变更映射、逐hunk cwd解析，采用完整解析数据；opencode 83fffc8b53de `core/src/tool/plugin/patch.ts`79–87/296与`file-mutation.ts`110–127以全目标、共享host身份、去重排序包围实际变更，采用单源全目标/后继有序锁；grok-build 2bdd1d6a6369 `editor_infra/file_operation_lock.rs`取消授锁回滚采用，整域独占粒度不用于本仓无关路径；deepseek-harness fcc0ad462172 `fs/tool-fs/src/patch/plan.ts::planPatch`按session cwd/canonical targetKey保留全部操作，采用目标身份与操作顺序分层；t3code 65accaf23cc5 `provider-opencode/src/server/toolItems.ts`仅投影上游file_change，执行锁N/A，保留工具执行/显示边界。完整锁原子性不从解析或显示结构推断，后继用本仓真实双会话屏障验收。
