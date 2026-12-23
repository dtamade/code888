unit code888.tools.exec;

{**
 * tools.exec — Exec/取消令牌单源（取消令牌桥直达 TChild Kill + core.thread.intf TToolContext.Cancel；命令风险门见 permission）。
 */}


{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.async.cancellation,
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.platform.env,
  nextpas.core.fs,
  nextpas.core.platform.thread,
  nextpas.core.platform.process.base,
  nextpas.core.process,
  nextpas.core.process.base,
  nextpas.core.process.pty,
  nextpas.core.process.sandbox,
  nextpas.core.sync,
  nextpas.core.thread.intf,
  code888.protocol,
  code888.shared.shell,
  code888.tools.base,
  code888.workspace.permission;

function TokenizeCommandLine(const S: string): TStringArray;
{ 窄主路（P1-B2：Exec/文件域切片；const 引用零拷贝）。旧 TToolContext 重载仅
  deprecated 转发一轮（经 ExecCtxFromToolCtx），下一轮删除。 }
function ToolExec(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
function ToolExec(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
  deprecated 'use ToolExec(TExecCtx) narrow slice (via ExecCtxFromToolCtx)';

{ Wave 4 刀 14 (D35)：高风险命令判定（纯函数；小写子串匹配，v1 模式集：
  rm -rf 系 / mkfs / dd 落盘 / fork 炸弹 / 关机重启 / drop database）。
  命中即须第二模型复核，不过审不执行。 }
function ExecShellStartArgs(const AShell: string; const ACmd: string): TStringArray;
function IsHighRiskCommand(const ACmd: string): Boolean;

{ H3（2026-11-26 全仓审查）：Landlock 子进程 argv **布局纯构造**。
  内协议（父 programs/code888.lpr 子侧同源）：
    [0]=flag [1]=exe [2]=root [3]=roro [4]=nw [5..5+nw-1]=w
    [5+nw]=nr [6+nw..6+nw+nr-1]=r
  共需 **6+nw+nr** 个槽位。旧实现只分配 5+nw+nr ⇒ 末尾一次写越界（release
  无 {$R+} 静默覆盖相邻堆），且最后一个 RoBind 从未传给子进程 ⇒ 子侧
  `ParamCount < 6+nw+nr` 恒真、exit 125，Landlock 第二道防线等于不存在。
  抽成纯函数以便门测直接钉住布局（含父子索引一致性）。 }
function BuildLandlockSpecArgs(const ALogicalRoot: string;
  const ASpec: TSandboxSpec): TStringArray;

{ H4：Terminal 的 Path/Cwd 越根判定（core.path 原语；不跨 tools-impl 互引）。 }
function TerminalPathInRoot(const ALogicalRoot, APath: string): Boolean;

{ D35 复核 verdict 解析（纯函数；保守：去空白转大写后以 APPROVE 开头
  才算通过，其余一律拒绝，空串拒绝）。 }
function ParseReviewVerdict(const AText: string): Boolean;

{ F-E exec 输出上限熔断文面单源（`output limited at …` 字面唯一出处；
  调用方只分支 Out.OutputLimited，不自写字面）。 }
function ExecOutputLimitedHint(ABufferedBytes: Integer): string;
{ F-E exec 溢出落盘 hint 文面单源（`offloaded … full output at …` 字面唯一出处；
  调用方禁自拼）。 }
function ExecOffloadedHint(ATotalBytes: Integer; const AArtifactPath: string): string;
{ F-E exec 溢出落盘纯判定（可直测；无 IO）：超内联预算即 True。
  语义与 fetch FetchOverflowToArtifact 同（截断或超预算即分流）——exec 侧
  输出恒全量（上游无截断），故 AWasTruncated 恒 False，只比预算。 }
function ExecOverflowToArtifact(ABodyBytes, AInlineBudget: Integer): Boolean;
{ F-E exec 溢出落盘产物写（IO 叶内函数；经 core.fs 写逻辑根下
  `.code888/artifacts/`，名含长度 + 内容散列防碰撞；MkdirAll 建目录；
  失败返 '' 由调用方 fail-soft 落回原文）。
  路径展示用 '/' 形（与 Grep 行协议展示约定一致），写入用 PathJoin。 }
function WriteExecOverflowArtifact(const ALogicalRoot, AStdOut: string): string;
{ F-D Landlock 第二纵深声明（实现见 implementation；规格映射与自重入
  位见实现注记；父永不自限，失败返 False 由调用方落双拒因）。 }
function TryLandlockConfine(const ACtx: TExecCtx; const AExePath: string;
  const AArgs: TStringArray; out AOut: TProcessOutput;
  ATimeoutMs: Int64; AMemBytes: Int64; ACpuQuotaPct: Int32): Boolean;
function ResolveExecTimeoutMs(AConfiguredMs: Int64): Int64;

{ L6 codeServer888 §5b：执行上限裁决纯面（可直测；无 IO；判定委托 config
  纯面单源 ExecMemMbResolve/ExecCpuSResolve，不在两处各写阈值）。
  内存：ACtx.ExecMemLimitMb 经兆字节字节面 ExecMemLimitBytes 落 64..8192MB
  判定——0→512M 缺省；界外 AOk=False 由调用方启动拒（pre-spawn，子进程
  永不建）；界内 AMemMb。CPU：ACtx.ExecCpuLimitS 经 ExecCpuSResolve——
  0→60s 缺省；界外 AOk=False 由调用方与超时门合并为进程组杀；界内 ACpuS。
  内核 RLIMIT_AS/JobObjects 经 core 门面强制（`ICommand.MemoryLimitBytes`，
  pin ≥ L6 反哺版；超限内核杀子进程，引擎收 `OutOfMemory` 具名失败继续服务）。阈值与 config §5b 两键同值（整数兆 1024*1024，见 §5b 两键，
  不在两处各写一遍）。 }
function ResolveExecMemCpuLimits(const ACtx: TExecCtx; out AMemMb, ACpuS: Int64;
  out AMemOk, ACpuOk: Boolean): Boolean;
{ §5b 内存帽字节面（可直测；0→512M 缺省字节；界外返 0 由调用方拒）。 }
function ExecMemLimitBytes(AMemMb: Int64): Int64;
{ L6 T4（M5）：输出缓冲联动纯面（可直测；ExecRun 调用）——
  min(64MiB core 默认, memCap)；AMemBytes ≤ 0（不限）守 64MiB 默认。 }
function ExecMaxOutputFor(AMemBytes: Int64): Int64;
{ L6 T4（M3 CPU 冻结）：CPU 帽 = turn 级超时上限 min() 纯面（可直测；
  ToolExec 调用）——配置超时>0 且 CPU 界内且 cpu*1000 更严才收紧，
  其余守归一超时；与旧内联语义逐项一致。独立 CPU 配额书面 defer。
  F-G 单源 owner：阈值条件唯一出处，ApplyCpuTimeoutCap 只一行转发于此。 }
function ExecTimeoutCpuMin(AResolvedTimeoutMs, AConfiguredTimeoutMs,
  ACpuS: Int64): Int64;
{ E-series T-E4 + F-G：CPU 超时合并单源转发（env.pas 胖门预钳制经此收敛，
  调用方传原值即可；实现体内仅一行转发，条件不各写，见 check-duplication）。
  条件见 ExecTimeoutCpuMin：配置超时>0 且 5≤CpuS≤3600 且 cpu*1000 更严才收紧。 }
procedure ApplyCpuTimeoutCap(var ATimeoutMs: Int64;
  AConfiguredTimeoutMs, ACpuS: Int64);
{ E-series T-E4：执行上限拒绝文面单源（`want 64..8192MB / want 5..3600s
  / want 1..400pct` 字面全仓唯一出处；调用方只传 Which+Value+WithDefault，
  不自写字面）。
  Which='mem'/'cpu'/'quota'；WithDefault=True 追加 `, 0=default 512MB/60s/off`
  （daemon 门用），False 为 ToolExec 形（无缺省注）。 }
function ExecLimitDeniedReason(const AWhich: string; AValue: Int64;
  AWithDefault: Boolean = False): string;

{ turn 同步令牌→异步桥测试缝：供语义门测直构造待测桥；
  生产仍经 ExecRun 内部构造，行为一致。 }
function CreateTurnCancelAdapter(const ASrc: ICancellationToken): IAsyncCancellationToken;

{ P2-3b 终端会话/游标纯语义（IDE P3 终端对象形状，IO 等 core 受管 PTY 门面
  反哺；本层只定可单测的纯契约，spawn/pump/ring 全归门面，应用层不伪造
  第二套 PTY。游标 = 会话域绝对字节偏移（opencode attach 借 + codex 每流
  游标借；grok 无持久 PTY 面 N/A）；断线重连 = 同 cursor 重读，重放与
  存活判定全经下述纯函数，过期显式 `expired` 不静默跳过。
  沙箱姿态沿用现货：不可布防即创建拒绝（fail-closed，不降级裸 shell）；
  spawn/握手超时只用于建连，不做终端生命周期超时（长后台任务不杀）。 }
type
  { tsKilled = 调用方 Kill 树杀收尸；tsExited = 子进程自退（pump 收尸）。
    两者皆终态粘滞，Kill 后 pump 若先收尸则 Kill 侧补推进。 }
  TTerminalState = (tsStarting, tsRunning, tsExited, tsKilled, tsFailed);
  TTerminalCursor = record
    SessionId: string;
    Epoch: UInt64;
    Offset: UInt64; { PTY 原始字节绝对偏移 }
  end;
  TTerminalView = record
    State: TTerminalState;
    Epoch: UInt64;
    RetainedFrom: UInt64; { spool 下界（低于此即过期） }
    NextOffset: UInt64;   { 已落盘字节上界 }
    Cols: Integer;
    Rows: Integer;
    ExitCode: Integer;
  end;
{ P2-3b-tool 终端工具面（tools 单模块；五 op 一函数，多路分发）：
  op=create|write|read|resize|kill|snapshot；会话表驻本单元（id 键，
  上限 32，满即具名拒，Free 即删——泄漏即红）。
  create：尺寸门 + 空 id 拒 + 沙箱门（ACtx.Sandbox 空即 fail-closed 拒建，
  不降级裸 shell；与现货 Exec 沙箱姿态同源）+ Spawn；
  write：input base64？不——input 原样字节（JSON string UTF-8 直写主端，
  二进制经上层转义，工具面不做第二套编解码）；
  read：after+max_bytes 经重放窗（过期显式 error 字段，不静默跳）；
  输出一律 JSON 文（cursor/state/expired/data，data 为原文，
  tool 结果 Text 通道，问答面同形）。 }
const
  TOOL_TERMINAL = 'Terminal';
  kTermMaxSessions = 32;
  kTermSpoolCap = 1048576; { spool 上限 1MiB 环形 }
  { X8-T3 PTY 联动注记：终端 spool 上限不计入 exec 内存乘法准入
    （SchedExecAdmit 只看单 exec 配置帽；总量账本列后继，见 X8-G10/G11）。 }
  kExecCancelledText = 'cancelled';
  kExecFailedPrefix = 'exec failed: ';
  kExecFailedExternalPrefix = 'exec failed: external: ';
  kExecFailedForeignPrefix = 'exec failed: foreign: ';
  kExecTimedOutPrefix = 'timed out after ';
  kExecTimedOutSuffix = 'ms';
  kExecMissingCommandText = 'missing command';
  kExecDeniedPrefix = 'denied: ';
  kExecChainNotAllowedPrefix = 'denied: command chain not allowed: ';
  kExecInvalidCmdLinePrefix = 'invalid command line: ';
  kExecEmptyCommandNameText = 'empty command name';
  kExecCommandNotFoundPrefix = 'command not found: ';
  kExecReviewNeedsReviewerPrefix = 'denied: high-risk command needs reviewer, none bound (D35): ';
  kExecReviewUnavailablePrefix = 'denied: command reviewer unavailable (D35): ';
  kExecReviewFailedPrefix = 'denied: command reviewer failed (D35): ';
  kExecReviewRejectedPrefix = 'denied: command rejected by reviewer (D35): ';
  kExecInKeyCommand = 'command';
  kExecInKeyCmd = 'cmd';
  kExecClsAccessViolation = 'EAccessViolation';
  kExecClsExternal = 'EExternal';
  kExecClsExternalException = 'EExternalException';
  kExecClsExternalPrefix = 'EExternal';
  kExecWhichMem = 'mem';
  kExecWhichCpu = 'cpu';
  kExecWhichQuota = 'quota';
  kExecWhichOom = 'oom';
  kExecOverflowPrefix = 'exec-overflow-';
  kExecOverflowDir = '.code888/artifacts';
  kExecOverflowSuffix = '.txt';
  kExecProbeTrue = 'true';
  kExecProbeBwrap = 'bwrap';
  { H4：Terminal 越根文案（与 fs 的 path outside 同义；本单元独立常量避免互引）。 }
  kTermPathOutsidePrefix = 'path outside logical root: ';
  kExecVerdictApprove = 'APPROVE';
  { D35 风险模式：值单源在 workspace.permission，此处仅兼容别名。 }
  kExecRiskRmRf = code888.workspace.permission.kExecRiskRmRf;
  kExecRiskRmFr = code888.workspace.permission.kExecRiskRmFr;
  kExecRiskRmRoot = code888.workspace.permission.kExecRiskRmRoot;
  kExecRiskRmRecursive = code888.workspace.permission.kExecRiskRmRecursive;
  kExecRiskMkfs = code888.workspace.permission.kExecRiskMkfs;
  kExecRiskDd = code888.workspace.permission.kExecRiskDd;
  kExecRiskDdOf = code888.workspace.permission.kExecRiskDdOf;
  kExecRiskForkBomb = code888.workspace.permission.kExecRiskForkBomb;
  kExecRiskShutdown = code888.workspace.permission.kExecRiskShutdown;
  kExecRiskPoweroff = code888.workspace.permission.kExecRiskPoweroff;
  kExecRiskReboot = code888.workspace.permission.kExecRiskReboot;
  kExecRiskDropDb = code888.workspace.permission.kExecRiskDropDb;
  kExecRiskDelS = code888.workspace.permission.kExecRiskDelS;
  kExecRiskDelF = code888.workspace.permission.kExecRiskDelF;
  kExecRiskFormat = code888.workspace.permission.kExecRiskFormat;
  kExecRiskRemoveItem = code888.workspace.permission.kExecRiskRemoveItem;
  kExecRiskInvokeExpr = code888.workspace.permission.kExecRiskInvokeExpr;
  kExecRiskIex = code888.workspace.permission.kExecRiskIex;
  kExecRiskRdS = code888.workspace.permission.kExecRiskRdS;
  kExecOomMemSuffix = 'MB): ';
  kExecFailedExitPrefix = 'failed (exit ';
  kExecFailedExitInfix = '): ';
  kExecOutputLimitedPrefix = '...[exec output limited at ';
  kExecOutputLimitedSuffix = ' bytes: increase memory limit for larger buffer]';
  kExecOffloadedPrefix = '...[exec output offloaded: ';
  kExecOffloadedInfix = ' bytes, full output at ';
  kExecOffloadedSuffix = ']';
  kExecLandlockConfineFlag = '--landlock-confine-child';
  kExecLandlockRoOn = '1';
  kExecLandlockRoOff = '0';
  kExecLimitMemBase = 'tools.exec_mem_limit_mb out of range (want 64..8192MB';
  kExecLimitCpuBase = 'tools.exec_cpu_limit_s out of range (want 5..3600s';
  kExecLimitQuotaBase = 'tools.exec_cpu_quota_pct out of range (want 1..400pct';
  kExecLimitOomBase = 'tools.exec_oom_score_adj out of range (want -1000..1000';
  kExecLimitUnknownPrefix = 'tools.exec limit out of range: ';
  kExecLimitDefaultMem = ', 0=default 512MB';
  kExecLimitDefaultCpu = ', 0=default 60s';
  kExecLimitDefaultQuota = ', 0=off';
  kExecLimitDefaultOom = ', 0=inherit';
  kExecLimitTail = '): ';
  kExecSandboxConfineFailed = 'sandboxed: bwrap unavailable, landlock confine failed';
  kExecSandboxUnavailable = 'sandboxed: bwrap unavailable, landlock unavailable';
  kExecClsSep = ': ';
  kExecSnippetLen = 120;
function ExecMissingCommandText: string;
function ExecChainNotAllowedText(const ACmd: string): string;
function ExecInvalidCmdLineText(const ACmd: string): string;
function ExecEmptyCommandNameText: string;
function ExecCommandNotFoundText(const AName: string): string;
function ExecDeniedLimitText(const AWhich: string; AValue: Int64): string;
function ExecReviewNeedsReviewerText(const ACmd: string): string;
function ExecReviewUnavailableText(const ACmd: string): string;
function ExecReviewFailedText(const AErr: string): string;
function ExecReviewRejectedText(const ACmd: string): string;
function ExecOomText(AMemMb: Int64; const AErr: string): string;
function ExecFailedExitText(AExitCode: Integer; const AErr: string): string;
function ToolTerminal(const ACtx: TExecCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
{ 门测缝：表占用数（Free 即删不断言泄漏数，只断言可重建）。 }
function TerminalSessionCount: Integer;
function ExecCancelledText: string;
function ExecFailedText(const AErr: string): string;
function ExecFailedExternalText(const ACls, AErr: string): string;
function ExecFailedForeignText(const ACls, AErr: string): string;
function ExecTimedOutText(ATimeoutMs: Int64): string;
{ R712 终端未知会话文案单源（本单元 `'unknown session: '+Id` 一处手写；
  此处叶常量唯一文本环 + 纯函数，同词消费，门测同词钉住）。 }
const
  kTermUnknownSessionPrefix = 'unknown session: ';
function TerminalUnknownSessionText(const ASessId: string): string;
{ R716 终端未知 op 文案单源（本单元 `'unknown op (…)'` 两处手写：入口白名单拒一腿 +
  尾 unreachable 兜底一腿，改词须两改；此处叶常量唯一文本环 + 纯函数，
  两腿同词消费，门测同词钉住）。 }
const
  kTermUnknownOpPrefix = 'unknown op (create|write|read|resize|kill|snapshot): ';
  kTermStateStartingText = 'starting';
  kTermStateRunningText = 'running';
  kTermStateExitedText = 'exited';
  kTermStateKilledText = 'killed';
  kTermStateFailedText = 'failed';
  kTermStateUnknownText = 'unknown';
function TerminalUnknownOpText(const AOp: string): string;
const
  kTermMissingFieldPrefix = 'missing required field: ';
function TerminalMissingFieldText(const AField: string): string;
const
  kTermOpCreateText = 'create';
  kTermOpWriteText = 'write';
  kTermOpReadText = 'read';
  kTermOpResizeText = 'resize';
  kTermOpKillText = 'kill';
  kTermOpSnapshotText = 'snapshot';
  kTermSessionExistsPrefix = 'session already exists: ';
function TerminalSessionExistsText(const ASessId: string): string;
const
  kTermTableFullText = 'terminal table full (32)';
function TerminalTableFullText: string;
const
  kTermCreateRefusedText = 'terminal create refused: no sandbox spec (fail-closed)';
function TerminalCreateRefusedText: string;
const
  kTermCreateFailedPrefix = 'terminal create failed: ';
  kTermWriteFailedPrefix = 'terminal write failed: ';
  kTermReadFailedText = 'terminal read failed';
  kTermResizeFailedPrefix = 'terminal resize failed: ';
function TerminalCreateFailedText(const AErr: string): string;
function TerminalWriteFailedText(const AErr: string): string;
function TerminalReadFailedText: string;
function TerminalResizeFailedText(const AErr: string): string;
const
  kTermKeyId = 'id';
  kTermKeyCursor = 'cursor';
  kTermKeyState = 'state';
  kTermKeyWritten = 'written';
  kTermKeyExpired = 'expired';
  kTermKeyData = 'data';
  kTermKeyExitCode = 'exit_code';
const
  kTermInKeyOp = 'op';
  kTermCursorSep = ':';
  kTermInKeyId = 'id';
  kTermInKeyPath = 'path';
  kTermInKeyCwd = 'cwd';
  kTermInKeyCols = 'cols';
  kTermInKeyRows = 'rows';
  kTermInKeyArgs = 'args';
  kTermInKeyData = 'data';
  kTermInKeyAfter = 'after';
  kTermInKeyMaxBytes = 'max_bytes';
const
  kTermErrBadSizeText = 'terminal: bad size';
  kTermErrEmptySessionIdText = 'terminal: empty session id';
  kTermErrPumpFailedText = 'terminal: pump thread failed';
  kTermErrClosedText = 'terminal: closed';
function TerminalErrBadSizeText: string;
function TerminalErrEmptySessionIdText: string;
function TerminalErrPumpFailedText: string;
function TerminalErrClosedText: string;
const
  kTermMaxCols = 1024;
  kTermMaxRows = 1024;
  kTermMaxReadBytes = 1048576; { 单次重放上限 1MiB }
type
  TTerminalSession = class
  private
    FMu: INativeMutex;
    FPty: TPtyProcess;
    FId: string;
    FState: TTerminalState;
    FEpoch: UInt64;
    FSpool: TBytes; { 环形：FHead 起 FCount 字节有效 }
    FHead: Integer;
    FCount: Integer;
    FNextOffset: UInt64; { 绝对字节上界 }
    FExited: Boolean;
    FExitCode: Integer;
    FPump: TPlatformThreadHandle;
    FPumpArgs: Pointer;
    FPumpStop: Boolean;
    FCols: Integer;
    FRows: Integer;
    procedure LockSpoolAppend(const ABuf; ACount: Integer);
    procedure PumpLoop;
  public
    constructor Create(const AId, APath: string; const AArgs: array of string;
      const ACwd: string; ACols, ARows: Integer);
    destructor Destroy; override;
    { 主端写；回写入字节（错抛 EProcessError，门面语义直通）。 }
    function Write(const ABuf; ACount: Int64): Int64;
    { cursor 重放读：Start 经 TerminalReplayWindow；回字节 + Next cursor；
      Expired 即旧游标（数据从 RetainedFrom 起）；MaxBytes 钳 1MiB。 }
    function Read(After: UInt64; AMaxBytes: Int64; out AData: TBytes;
      out ANext: TTerminalCursor; out AExpired: Boolean): Boolean;
    procedure Resize(ACols, ARows: Integer);
    { 树杀 + 收尸 + 状态粘滞（Kill 即 tsKilled；已终态不动）。 }
    procedure Kill;
    function Snapshot: TTerminalView;
    property SessionId: string read FId;
  end;
function TerminalSessionCreate(const AId, APath: string;
  const AArgs: array of string; const ACwd: string;
  ACols, ARows: Integer): TTerminalSession;
{ 尺寸合法：1..1024 双向（非法即 False，调用方拒建）。 }
function TerminalSizeValid(ACols, ARows: Integer): Boolean;
{ 游标编解码（wire 形 `session:epoch:offset`；非法即 False 不抛）。 }
function TerminalCursorEncode(const ACursor: TTerminalCursor): string;
function TerminalCursorDecode(const S: string; out ACursor: TTerminalCursor): Boolean;
{ 推进 N 字节（饱和，上限 High(UInt64)；会话/epoch 不变）。 }
function TerminalCursorAdvance(const ACursor: TTerminalCursor;
  NBytes: UInt64): TTerminalCursor;
{ 重放窗判定：After < RetainedFrom 即过期（Start=RetainedFrom）；
  否则 Start=After, Expired=False；Count 钳 1MiB。 }
procedure TerminalReplayWindow(RetainedFrom, NextOffset, After: UInt64;
  out Start: UInt64; out Expired: Boolean);
{ 状态机：终态（Exited/Killed/Failed）粘滞；Starting→Running→终态；
  非法迁移即 False 状态不动（调用方落审计）。 }
function TerminalStateName(AState: TTerminalState): string;
function TerminalStateAdvance(var AState: TTerminalState;
  ANext: TTerminalState): Boolean;
function TerminalStateIsFinal(AState: TTerminalState): Boolean;

implementation

uses
  nextpas.core.exception,
  nextpas.core.json.builder,
  nextpas.core.text.conv,
  nextpas.core.text.utils,
  nextpas.core.path,
  nextpas.core.checksum.fnv64,
  nextpas.core.time.base,
  code888.config,
  code888.shared.jsonscalar,
  code888.tools.errors;

var
  { M13（2026-11-26 全仓审查）：**全局终端会话表必须有锁**。
    该表是进程级动态数组，而 daemon 的 turn 是**池任务并发执行**：create 追加
    （SetLength +1）与 kill 挪移缩容（SetLength -1）会同时重分配数组 ⇒
    丢条目、越界、乃至遍历到已释放数组。旧实现函数名带 `Locked` 却**没有任何
    锁**（名不副实），并发门测实测 **EAccessViolation 崩在 M13Worker**。
    锁纪律：所有 GTermSessions 访问都在 GTermTableMut 内；持锁期间**只做
    数组操作**，不调用会话方法（PTY 读写可能阻塞）。 }
  GTermSessions: array of TTerminalSession;
  GTermTableMut: IMutex = nil;

procedure TerminalTableEnsureLock;
begin
  if GTermTableMut = nil then
    GTermTableMut := Mutex;
end;

function TerminalSessionCount: Integer;
begin
  TerminalTableEnsureLock;
  GTermTableMut.Acquire;
  try
    Result := Length(GTermSessions);
  finally
    GTermTableMut.Release;
  end;
end;

function ExecCancelledText: string;
begin
  Result := kExecCancelledText;
end;
function ExecFailedText(const AErr: string): string;
begin
  Result := kExecFailedPrefix + AErr;
end;
function ExecFailedExternalText(const ACls, AErr: string): string;
begin
  Result := kExecFailedExternalPrefix + ACls + kExecClsSep + AErr;
end;
function ExecFailedForeignText(const ACls, AErr: string): string;
begin
  Result := kExecFailedForeignPrefix + ACls + kExecClsSep + AErr;
end;
function ExecTimedOutText(ATimeoutMs: Int64): string;
begin
  Result := kExecTimedOutPrefix + IntToStr(ATimeoutMs) + kExecTimedOutSuffix;
end;
function ExecMissingCommandText: string;
begin
  Result := kExecMissingCommandText;
end;
function ExecChainNotAllowedText(const ACmd: string): string;
begin
  Result := kExecChainNotAllowedPrefix + Copy(ACmd, 1, kExecSnippetLen);
end;
function ExecInvalidCmdLineText(const ACmd: string): string;
begin
  Result := kExecInvalidCmdLinePrefix + Copy(ACmd, 1, kExecSnippetLen);
end;
function ExecEmptyCommandNameText: string;
begin
  Result := kExecEmptyCommandNameText;
end;
function ExecCommandNotFoundText(const AName: string): string;
begin
  Result := kExecCommandNotFoundPrefix + AName;
end;
function ExecDeniedLimitText(const AWhich: string; AValue: Int64): string;
begin
  Result := kExecDeniedPrefix + ExecLimitDeniedReason(AWhich, AValue);
end;
function ExecReviewNeedsReviewerText(const ACmd: string): string;
begin
  Result := kExecReviewNeedsReviewerPrefix + Copy(ACmd, 1, kExecSnippetLen);
end;
function ExecReviewUnavailableText(const ACmd: string): string;
begin
  Result := kExecReviewUnavailablePrefix + Copy(ACmd, 1, kExecSnippetLen);
end;
function ExecReviewFailedText(const AErr: string): string;
begin
  Result := kExecReviewFailedPrefix + AErr;
end;
function ExecReviewRejectedText(const ACmd: string): string;
begin
  Result := kExecReviewRejectedPrefix + Copy(ACmd, 1, kExecSnippetLen);
end;
function ExecOomText(AMemMb: Int64; const AErr: string): string;
begin
  Result := OOM_ERROR_PREFIX + IntToStr(AMemMb) + kExecOomMemSuffix + Trim(AErr);
end;
function ExecFailedExitText(AExitCode: Integer; const AErr: string): string;
begin
  Result := kExecFailedExitPrefix + IntToStr(AExitCode) + kExecFailedExitInfix + Trim(AErr);
end;

{ R712 终端未知会话文案单源实现（与 kTermUnknownSessionPrefix 同词；改前缀即本腿红）。 }
function TerminalUnknownSessionText(const ASessId: string): string;
begin
  Result := kTermUnknownSessionPrefix + ASessId;
end;

function TerminalMissingFieldText(const AField: string): string;
begin
  Result := kTermMissingFieldPrefix + AField;
end;

function TerminalSessionExistsText(const ASessId: string): string;
begin
  Result := kTermSessionExistsPrefix + ASessId;
end;

function TerminalTableFullText: string;
begin
  Result := kTermTableFullText;
end;

function TerminalCreateRefusedText: string;
begin
  Result := kTermCreateRefusedText;
end;

function TerminalCreateFailedText(const AErr: string): string;
begin
  Result := kTermCreateFailedPrefix + AErr;
end;

function TerminalWriteFailedText(const AErr: string): string;
begin
  Result := kTermWriteFailedPrefix + AErr;
end;

function TerminalReadFailedText: string;
begin
  Result := kTermReadFailedText;
end;

function TerminalResizeFailedText(const AErr: string): string;
begin
  Result := kTermResizeFailedPrefix + AErr;
end;

function TerminalErrBadSizeText: string;
begin
  Result := kTermErrBadSizeText;
end;
function TerminalErrEmptySessionIdText: string;
begin
  Result := kTermErrEmptySessionIdText;
end;
function TerminalErrPumpFailedText: string;
begin
  Result := kTermErrPumpFailedText;
end;
function TerminalErrClosedText: string;
begin
  Result := kTermErrClosedText;
end;

{ R716 终端未知 op 文案单源实现（与 kTermUnknownOpPrefix 同词；改前缀即两腿同红）。 }
function TerminalUnknownOpText(const AOp: string): string;
begin
  Result := kTermUnknownOpPrefix + AOp;
end;

function ExecOutputLimitedHint(ABufferedBytes: Integer): string;
begin
  Result := kExecOutputLimitedPrefix + IntToStr(ABufferedBytes) +
    kExecOutputLimitedSuffix;
end;

function ExecOffloadedHint(ATotalBytes: Integer; const AArtifactPath: string): string;
begin
  Result := kExecOffloadedPrefix + IntToStr(ATotalBytes) +
    kExecOffloadedInfix + AArtifactPath + kExecOffloadedSuffix;
end;

{ F-E exec 溢出落盘纯判定实现（fetch FetchOverflowToArtifact 同语义：
  超预算即分流；exec 侧恒全量故无截断分支）。 }
function ExecOverflowToArtifact(ABodyBytes, AInlineBudget: Integer): Boolean;
begin
  if AInlineBudget <= 0 then
    AInlineBudget := MAX_TOOL_OUTPUT_BYTES;
  Result := ABodyBytes > AInlineBudget;
end;

{ F-E exec 溢出落盘产物写实现（IO 叶内函数；经 core.fs 写逻辑根下
  `.code888/artifacts/`，名含长度 + 内容散列防碰撞；IsPathSafe 先行；
  MkdirAll 建目录；失败返 '' 由调用方 fail-soft 落回原文）。展示路径用 '/' 形。
  散列复用 core.checksum.fnv64（与 skill 缓存键同源，不自写散列）。
  路径判定用 core.path PathWithinRoot + PathNormalize（与 fs.IsPathSafe 同原语，
  直接 uses core 面，不跨 tools-impl 互引——impl→impl 禁止，见 check-modules.sh）。 }
function WriteExecOverflowArtifact(const ALogicalRoot, AStdOut: string): string;
var
  LDir, LName, LFull, LRel: string;
begin
  Result := '';
  if (ALogicalRoot = '') or (AStdOut = '') then
    Exit;
  LRel := kExecOverflowDir + '/' + kExecOverflowPrefix + IntToStr(Length(AStdOut)) +
    '-' + Copy(Fnv1a64HexStr(AStdOut), 1, 16) + kExecOverflowSuffix;
  if not PathWithinRoot(PathNormalize(ALogicalRoot),
    PathNormalize(nextpas.core.path.PathJoin(ALogicalRoot, LRel))) then
    Exit;
  LDir := nextpas.core.path.PathJoin(ALogicalRoot, kExecOverflowDir);
  LName := kExecOverflowPrefix + IntToStr(Length(AStdOut)) +
    '-' + Copy(Fnv1a64HexStr(AStdOut), 1, 16) + kExecOverflowSuffix;
  LFull := nextpas.core.path.PathJoin(LDir, LName);
  try
    MkdirAll(LDir);
    WriteFileText(LFull, AStdOut);
  except
    on E: TObject do
      Exit('');
  end;
  Result := LRel;
end;

function TryLandlockConfine(const ACtx: TExecCtx; const AExePath: string;
  const AArgs: TStringArray; out AOut: TProcessOutput;
  ATimeoutMs: Int64; AMemBytes: Int64; ACpuQuotaPct: Int32): Boolean;
const
  { 预检探针上限：真宿主 restrict+exec true 为毫秒级；5s 在高负载下仍有
    数量级余量。超时只走向 fail-closed 拒绝（安全方向），不烧主超时。 }
  kLandlockProbeTimeoutMs = 5000;
  { 探针输出上限：true 无输出，64KiB 只为截断恶意/异常宿主的洪水。 }
  kLandlockProbeMaxOutput = 65536;
var
  LSpec: TSandboxSpec;
  LSelf: string;
  LSpecArgs: TStringArray;
  LChildArgs: TStringArray;
  LProbeExe: string;
  LProbeArgs: TStringArray;
  LProbeOut: TProcessOutput;
  I: Integer;
begin
  Result := False;
  AOut := Default(TProcessOutput);
  if not SandboxLandlockAvailable then
    Exit;
  if ACtx.LogicalRoot = '' then
    Exit;
  LSpec := ACtx.Sandbox;
  if IsEmptySandboxSpec(LSpec) then
    Exit;
  { 自重入：子进程先自限再 exec 真目标（见 programs/code888.lpr
    --landlock-confine-child 位；父永不自限）。
    自二进制经 nextpas.core.fs ParamStr(0)（core 门面，不碰 RTL）。 }
  LSelf := nextpas.core.fs.ParamStr(0);
  { F-D 规格透传（真布防修复）：子进程侧须以与 bwrap 臂同策略的完整规格
    执行 restrict（单源映射 LandlockSpecFromSandbox 经 SandboxLandlockRestrict；
    旧形只传逻辑根，子内手造 {Writable=[root]} 退化规格，逻辑根之外全拒绝，
    /bin/true 即 EPERM——Landlock 默认拒绝语义正确，宿主接线错误）。
    内协议（父子同提交，外部无调用方）：
      flag exe root roro nw w1..wn nr r1..rn [target-args...]
    计数十进制定宽，剩余 argv 即目标参数原样（路径可含任意非 NUL 字节，
    不做分隔符转义）。roro=ReadOnlyRoot（恒 '1'，见 DefaultSandboxSpec）。 }
  LSpecArgs := BuildLandlockSpecArgs(ACtx.LogicalRoot, LSpec);
  { F-D 确定性探针（K4 级联根因）：LSelf 必须实现 confine 协议才可信。
    仅真实 code888 宿主实现 --landlock-confine-child（programs/code888.lpr
    RunLandlockConfineChild）；其余宿主（门测二进制、嵌入方）会重执行自身
    并级联——实证：门测二进制忽略该位，全量套件重跑烧满 120s 默认超时。
    预检以无副作用目标（true）+ 短超时探测，失败即 fail-closed 落双拒因，
    不烧主超时、不执行用户命令。true 不可解析亦拒（无安全探针目标）。 }
  if not TryLookPath(kExecProbeTrue, LProbeExe) then
    Exit;
  { 探针 = 同规格前缀 + 真目标 true（无目标参数）。 }
  SetLength(LProbeArgs, Length(LSpecArgs));
  for I := 0 to High(LSpecArgs) do
    LProbeArgs[I] := LSpecArgs[I];
  LProbeArgs[1] := LProbeExe;
  try
    LProbeOut := Command(LSelf).Args(LProbeArgs).Dir(ACtx.LogicalRoot)
      .Timeout(TDuration.FromMilliseconds(kLandlockProbeTimeoutMs))
      .TimeoutGrace(TDuration.FromMilliseconds(1000))
      .MaxOutput(kLandlockProbeMaxOutput).MemoryLimitBytes(AMemBytes)
      .CpuQuotaPct(ACpuQuotaPct)
      .OomScoreAdj(ACtx.ExecOomScoreAdj)
      .NewProcessGroup(True).Output;
  except
    on E: TObject do
      Exit;
  end;
  { 协议形状：0 退出 + 无超时/取消/截断。125 = 子内 restrict 失败；
    非零/超时（含非协议宿主重跑套件）一律视为不可信。 }
  if LProbeOut.TimedOut or LProbeOut.Cancelled or LProbeOut.OutputLimited or
    (LProbeOut.ExitCode <> 0) then
    Exit;
  { 实跑 = 同规格前缀 + 真目标 + 目标参数原样。 }
  SetLength(LChildArgs, Length(LSpecArgs) + Length(AArgs));
  for I := 0 to High(LSpecArgs) do
    LChildArgs[I] := LSpecArgs[I];
  LChildArgs[1] := AExePath;
  for I := 0 to High(AArgs) do
    LChildArgs[Length(LSpecArgs) + I] := AArgs[I];
  try
    AOut := Command(LSelf).Args(LChildArgs).Dir(ACtx.LogicalRoot)
      .Timeout(TDuration.FromMilliseconds(ATimeoutMs))
      .TimeoutGrace(TDuration.FromMilliseconds(1000))
      .MaxOutput(ExecMaxOutputFor(AMemBytes)).MemoryLimitBytes(AMemBytes)
      .CpuQuotaPct(ACpuQuotaPct)
      .OomScoreAdj(ACtx.ExecOomScoreAdj)
      .NewProcessGroup(True).Output;
    Result := True;
  except
    on E: TObject do
      Result := False;
  end;
end;

{ F-D Landlock 第二纵深实现（规格透传：父传完整 TSandboxSpec 计数定宽 argv，
  子以 SandboxLandlockRestrict 单源映射执行 restrict，与 bwrap 臂同策略；
  自重入位见 programs/code888.lpr --landlock-confine-child；父永不自限，
  失败返 False 落双拒因）。注：仅此一处实现体，上方 interface 段为声明。 }

type
  { turn 同步取消令牌 → TChild 异步令牌桥（tools 私有；唯一消费者 TChild
    仅轮询 IsCancelled）。Cancel 置本地位（源令牌不可反向取消）；
    OnCancel 在已取消时即调，否则登记（源侧切换只经轮询可见，不另起
    观察线程）；子令牌共享源、本地位独立；Detach 无父链可摘（no-op）。 }
  TTurnCancelAdapter = class(TInterfacedObject, IAsyncCancellationToken)
  private
    FSrc: ICancellationToken;
    FLocal: Boolean;
    FCbs: array of TCancelCallback;
    FCtxs: array of Pointer;
  public
    constructor Create(const ASrc: ICancellationToken);
    procedure Cancel;
    function IsCancelled: Boolean;
    procedure OnCancel(ACallback: TCancelCallback; AContext: Pointer = nil);
    procedure RemoveOnCancel(ACallback: TCancelCallback; AContext: Pointer = nil);
    { core 反哺新增（加法不破契）：返回是否摘到；本适配器语义 =
      RemoveOnCancel 后有无匹配（Cancel 已清空即 False）。 }
    function TryRemoveOnCancel(ACallback: TCancelCallback;
      AContext: Pointer = nil): Boolean;
    function CreateChildToken: IAsyncCancellationToken;
    procedure DetachFromParent;
    function WaitForCancel(ATimeoutMs: UInt32 = 0): Boolean;
  end;

constructor TTurnCancelAdapter.Create(const ASrc: ICancellationToken);
begin
  inherited Create;
  FSrc := ASrc;
end;

procedure TTurnCancelAdapter.Cancel;
var
  I: Integer;
begin
  FLocal := True;
  for I := 0 to High(FCbs) do
    FCbs[I](FCtxs[I]);
  SetLength(FCbs, 0);
  SetLength(FCtxs, 0);
end;

function TTurnCancelAdapter.IsCancelled: Boolean;
begin
  Result := FLocal or ((FSrc <> nil) and FSrc.IsCancelled);
end;

procedure TTurnCancelAdapter.OnCancel(ACallback: TCancelCallback; AContext: Pointer);
begin
  if IsCancelled then
  begin
    ACallback(AContext);
    Exit;
  end;
  SetLength(FCbs, Length(FCbs) + 1);
  SetLength(FCtxs, Length(FCtxs) + 1);
  FCbs[High(FCbs)] := ACallback;
  FCtxs[High(FCtxs)] := AContext;
end;

procedure TTurnCancelAdapter.RemoveOnCancel(ACallback: TCancelCallback; AContext: Pointer);
var
  I, J: Integer;
begin
  for I := High(FCbs) downto 0 do
    if (FCbs[I] = ACallback) and (FCtxs[I] = AContext) then
    begin
      for J := I to High(FCbs) - 1 do
      begin
        FCbs[J] := FCbs[J + 1];
        FCtxs[J] := FCtxs[J + 1];
      end;
      SetLength(FCbs, Length(FCbs) - 1);
      SetLength(FCtxs, Length(FCtxs) - 1);
    end;
end;

function TTurnCancelAdapter.TryRemoveOnCancel(ACallback: TCancelCallback;
  AContext: Pointer): Boolean;
var
  LBefore: Integer;
begin
  LBefore := System.Length(FCbs);
  RemoveOnCancel(ACallback, AContext);
  Result := System.Length(FCbs) < LBefore;
end;

function TTurnCancelAdapter.CreateChildToken: IAsyncCancellationToken;
begin
  Result := TTurnCancelAdapter.Create(FSrc);
end;

procedure TTurnCancelAdapter.DetachFromParent;
begin
  { 无父侧注册表（子只共享源引用），摘链 no-op（幂等安全） }
end;

function TTurnCancelAdapter.WaitForCancel(ATimeoutMs: UInt32): Boolean;
begin
  if FLocal then
    Exit(True);
  if FSrc = nil then
    Exit(False);
  if IsCancelled then
    Exit(True);
  if ATimeoutMs = 0 then
  begin
    { 无限等待：单次源事件阻塞（取消即醒，ms 级；零轮询零新线程，
      复用源令牌内部事件；本地快路径已前查，返回后复查兜底） }
    if FSrc.WaitCancellation(High(Int64)) then
      Exit(True);
    Result := IsCancelled;
  end
  else
    Result := IsCancelled or FSrc.WaitCancellation(Int64(ATimeoutMs) * 1000000);
end;

function CreateTurnCancelAdapter(const ASrc: ICancellationToken): IAsyncCancellationToken;
begin
  Result := TTurnCancelAdapter.Create(ASrc);
end;

{ P2-3b-wire 实体：pump 回调经 args 回指（relay 同形）；spool 环形丢头；
  退出 sticky（首个 TryWait-True 即记终态码，后续 pump 见 EOF 即停）。 }
type
  PTerminalPumpArgs = ^TTerminalPumpArgs;
  TTerminalPumpArgs = record
    Session: TTerminalSession;
  end;

function TerminalPumpProc(AData: Pointer): Pointer; cdecl; forward;

function PtyLimitInt(const AName: string; const ADefault: Int64): Int64;
var
  S: string;
  V: Int64;
begin
  S := Trim(string(platform_env_get_str(AName)));
  V := StrToInt64Def(S, 0);
  if V > 0 then
    Result := V
  else
    Result := ADefault;
end;

function PtyPrlimitPath: string;
var
  P, D: string;
  Parts: TStringArray;
  I: Integer;
begin
  P := Trim(string(platform_env_get_str('CODE888_PRLIMIT')));
  if (P <> '') and FileExists(P) then
    Exit(P);
  Parts := SplitString(string(platform_env_get_str('PATH')), ':');
  for I := 0 to High(Parts) do
  begin
    D := Trim(Parts[I]);
    if D = '' then
      Continue;
    P := PathJoin2(D, 'prlimit');
    if FileExists(P) then
      Exit(P);
  end;
  Result := '';
end;

function BuildPtySpawnArgs(const APath: string; const AArgs: array of string;
  out AExec: string; out AOut: TStringArray): Boolean;
var
  P: string;
  I, N: Integer;
  Mem, Cpu: Int64;
begin
  AOut := nil;
  AExec := APath;
  P := PtyPrlimitPath;
  if P = '' then
    Exit(False);
  Mem := PtyLimitInt('CODE888_PTY_MEM_BYTES', Int64(512) * 1024 * 1024);
  Cpu := PtyLimitInt('CODE888_PTY_CPU_SEC', 3600);
  N := Length(AArgs);
  SetLength(AOut, N + 4);
  AOut[0] := '--as=' + IntToStr(Mem);
  AOut[1] := '--cpu=' + IntToStr(Cpu);
  AOut[2] := '--';
  AOut[3] := APath;
  for I := 0 to N - 1 do
    AOut[I + 4] := AArgs[I];
  AExec := P;
  Result := True;
end;

constructor TTerminalSession.Create(const AId, APath: string;
  const AArgs: array of string; const ACwd: string;
  ACols, ARows: Integer);
var
  LArgs: PTerminalPumpArgs;
  LExec: string;
  LCapped: TStringArray;
begin
  inherited Create;
  if not TerminalSizeValid(ACols, ARows) then
    raise EProcessError.Create(TerminalErrBadSizeText, -22);
  if AId = '' then
    raise EProcessError.Create(TerminalErrEmptySessionIdText, -22);
  FMu := Mutex;
  FPty := TPtyProcess.Create;
  FId := AId;
  FState := tsStarting;
  FEpoch := 0;
  SetLength(FSpool, kTermSpoolCap);
  FHead := 0;
  FCount := 0;
  FNextOffset := 0;
  FExited := False;
  FExitCode := 0;
  FPump := nil;
  FPumpArgs := nil;
  FPumpStop := False;
  FCols := ACols;
  FRows := ARows;
  try
    begin
      if BuildPtySpawnArgs(APath, AArgs, LExec, LCapped) then
        FPty.Spawn(LExec, LCapped, ACwd, ACols, ARows)
      else
        FPty.Spawn(APath, AArgs, ACwd, ACols, ARows);
    end;
  except
    FPty.Free;
    raise;
  end;
  TerminalStateAdvance(FState, tsRunning);
  New(LArgs);
  LArgs^.Session := Self;
  FPumpArgs := LArgs;
  if platform_thread_create(FPump, @TerminalPumpProc, LArgs) <> 0 then
  begin
    Dispose(LArgs);
    FPumpArgs := nil;
    FPty.Free;
    FPty := nil;
    FMu := nil;
    raise EProcessError.Create(TerminalErrPumpFailedText, -12);
  end;
end;

destructor TTerminalSession.Destroy;
var
  LDummy: Pointer;
  LRes: TPlatformProcessResult;
begin
  FPumpStop := True;
  try
    if Assigned(FPty) and FPty.TryWait(LRes) then
    begin
      FMu.Acquire;
      if not FExited then
      begin
        FExited := True;
        FExitCode := LRes.ExitCode;
        TerminalStateAdvance(FState, tsExited);
      end;
      FMu.Release;
    end;
  except
  end;
  if (FPump <> nil) then
  begin
    platform_thread_join(FPump, LDummy);
    FPump := nil;
  end;
  if FPumpArgs <> nil then
  begin
    Dispose(PTerminalPumpArgs(FPumpArgs));
    FPumpArgs := nil;
  end;
  try
    if Assigned(FPty) then
      FPty.KillTree;
  except
  end;
  try
    if Assigned(FPty) then
      FPty.Wait;
  except
  end;
  FPty.Free;
  FPty := nil;
  FMu := nil;
  inherited Destroy;
end;

procedure TTerminalSession.LockSpoolAppend(const ABuf; ACount: Integer);
var
  P: PByte;
  I, Tail: Integer;
begin
  if ACount <= 0 then
    Exit;
  FMu.Acquire;
  P := PByte(@ABuf);
  for I := 0 to ACount - 1 do
  begin
    if FCount >= kTermSpoolCap then
    begin
      { 满即丢头：head 前进，count 不动（RetainedFrom 隐式 = Next - Count） }
      FHead := (FHead + 1) mod kTermSpoolCap;
      Dec(FCount);
    end;
    Tail := (FHead + FCount) mod kTermSpoolCap;
    FSpool[Tail] := P[I];
    Inc(FCount);
    Inc(FNextOffset);
  end;
  FMu.Release;
end;

procedure TTerminalSession.PumpLoop;
var
  LBuf: array[0..4095] of Byte;
  LN: Int64;
  LExit: TPlatformProcessResult;
begin
  while not FPumpStop do
  begin
    try
      LN := FPty.PtyRead(LBuf, SizeOf(LBuf));
    except
      Break;
    end;
    if LN <= 0 then
      Break; { EOF/主端关 = 子进程已退；收尸记终态 }
    LockSpoolAppend(LBuf, Integer(LN));
  end;
  try
    if FPty.TryWait(LExit) then
    begin
      FMu.Acquire;
      if not FExited then
      begin
        FExited := True;
        FExitCode := LExit.ExitCode;
        TerminalStateAdvance(FState, tsExited);
      end;
      FMu.Release;
    end;
  except
  end;
end;

function TerminalPumpProc(AData: Pointer): Pointer; cdecl;
begin
  Result := nil;
  try
    PTerminalPumpArgs(AData)^.Session.PumpLoop;
  except
  end;
end;

function TTerminalSession.Write(const ABuf; ACount: Int64): Int64;
begin
  if not Assigned(FPty) then
    raise EProcessError.Create(TerminalErrClosedText, -22);
  Result := FPty.PtyWrite(ABuf, ACount);
end;

function TTerminalSession.Read(After: UInt64; AMaxBytes: Int64;
  out AData: TBytes; out ANext: TTerminalCursor; out AExpired: Boolean): Boolean;
var
  Start, RetainedFrom, Avail, Want, I: UInt64;
  N: Int64;
begin
  Result := False;
  AData := nil;
  ANext.SessionId := FId;
  ANext.Epoch := FEpoch;
  ANext.Offset := FNextOffset;
  FMu.Acquire;
  if FCount >= kTermSpoolCap then
    RetainedFrom := FNextOffset - UInt64(FCount)
  else if FNextOffset >= UInt64(FCount) then
    RetainedFrom := FNextOffset - UInt64(FCount)
  else
    RetainedFrom := 0;
  TerminalReplayWindow(RetainedFrom, FNextOffset, After, Start, AExpired);
  Avail := 0;
  if FNextOffset > Start then
    Avail := FNextOffset - Start;
  Want := Avail;
  if (AMaxBytes >= 0) and (Want > UInt64(AMaxBytes)) then
    Want := UInt64(AMaxBytes);
  if Want > UInt64(kTermMaxReadBytes) then
    Want := UInt64(kTermMaxReadBytes);
  N := Int64(Want);
  if N > 0 then
  begin
    SetLength(AData, N);
    for I := 0 to UInt64(N) - 1 do
      AData[I] := FSpool[(Integer((Start - RetainedFrom) + I) + FHead) mod kTermSpoolCap];
  end
  else
    AData := nil;
  ANext.Offset := Start + UInt64(N);
  FMu.Release;
  Result := True;
end;

procedure TTerminalSession.Resize(ACols, ARows: Integer);
begin
  if not TerminalSizeValid(ACols, ARows) then
    raise EProcessError.Create(TerminalErrBadSizeText, -22);
  FPty.Resize(ACols, ARows);
  FCols := ACols;
  FRows := ARows;
end;

procedure TTerminalSession.Kill;
var
  LExit: TPlatformProcessResult;
  LDummy: Pointer;
begin
  FPumpStop := True;
  try
    FPty.KillTree;
  except
    try
      FPty.Kill;
    except
    end;
  end;
  if FPump <> nil then
  begin
    platform_thread_join(FPump, LDummy);
    FPump := nil;
  end;
  try
    LExit := FPty.Wait;
    FMu.Acquire;
    if not FExited then
    begin
      FExited := True;
      FExitCode := LExit.ExitCode;
      TerminalStateAdvance(FState, tsExited);
    end;
    TerminalStateAdvance(FState, tsKilled);
    FMu.Release;
  except
  end;
end;

function TTerminalSession.Snapshot: TTerminalView;
begin
  FMu.Acquire;
  Result.State := FState;
  Result.Epoch := FEpoch;
  if FCount >= kTermSpoolCap then
    Result.RetainedFrom := FNextOffset - UInt64(FCount)
  else if FNextOffset >= UInt64(FCount) then
    Result.RetainedFrom := FNextOffset - UInt64(FCount)
  else
    Result.RetainedFrom := 0;
  Result.NextOffset := FNextOffset;
  Result.Cols := FCols;
  Result.Rows := FRows;
  Result.ExitCode := FExitCode;
  FMu.Release;
end;

function TerminalSessionCreate(const AId, APath: string;
  const AArgs: array of string; const ACwd: string;
  ACols, ARows: Integer): TTerminalSession;
begin
  Result := TTerminalSession.Create(AId, APath, AArgs, ACwd, ACols, ARows);
end;

function TerminalFindLocked(const AId: string): TTerminalSession;
var
  I: Integer;
begin
  { M13：名字里的 Locked 现在名副其实。 }
  TerminalTableEnsureLock;
  GTermTableMut.Acquire;
  try
    Result := nil;
    for I := 0 to High(GTermSessions) do
      if (GTermSessions[I] <> nil) and (GTermSessions[I].SessionId = AId) then
        Exit(GTermSessions[I]);
  finally
    GTermTableMut.Release;
  end;
end;

procedure TerminalDrop(S: TTerminalSession);
var
  I, J: Integer;
begin
  TerminalTableEnsureLock;
  GTermTableMut.Acquire;
  try
    for I := 0 to High(GTermSessions) do
      if GTermSessions[I] = S then
      begin
        for J := I to High(GTermSessions) - 1 do
          GTermSessions[J] := GTermSessions[J + 1];
        SetLength(GTermSessions, Length(GTermSessions) - 1);
        Exit;
      end;
  finally
    GTermTableMut.Release;
  end;
end;

function TerminalStateName(AState: TTerminalState): string;
begin
  case AState of
    tsStarting: Result := kTermStateStartingText;
    tsRunning: Result := kTermStateRunningText;
    tsExited: Result := kTermStateExitedText;
    tsKilled: Result := kTermStateKilledText;
    tsFailed: Result := kTermStateFailedText;
  else
    Result := kTermStateUnknownText;
  end;
end;

function ToolTerminal(const ACtx: TExecCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
var
  Op, Id, Path, Cwd, Data, ErrText: string;
  V: TJsonValue;
  Args: TStringArray;
  Arr: TJsonValue;
  I, Cols, Rows: Integer;
  After, MaxB: Int64;
  S: TTerminalSession;
  D: TBytes;
  N: TTerminalCursor;
  Exp: Boolean;
  B: IJsonBuilder;
  K: Integer;
  { H4：沙箱包装（bwrap / Landlock 双臂；与 Exec 臂同一套纯函数）。 }
  LBwrapPath, LWrapPath, LSelf, LSelfExe: string;
  LWrapArgs: TStringArray;
  { M13：表容量检查结果（锁内算出，锁外判）。 }
  LTableFull: Boolean;
begin
  Result := False;
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
      ToolInputMustBeObjectText);
    Exit(False);
  end;
  Op := JsonScalarStr(AInput, kTermInKeyOp, '');
  Id := JsonScalarStr(AInput, kTermInKeyId, '');
  if Op = kTermOpCreateText then
  begin
    if Id = '' then
    begin
      AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
        TerminalMissingFieldText(kTermInKeyId));
      Exit(False);
    end;
    if TerminalFindLocked(Id) <> nil then
    begin
      AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
        TerminalSessionExistsText(Id));
      Exit(False);
    end;
    TerminalTableEnsureLock;
    GTermTableMut.Acquire;
    try
      LTableFull := Length(GTermSessions) >= kTermMaxSessions;
    finally
      GTermTableMut.Release;
    end;
    if LTableFull then
    begin
      AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
        TerminalTableFullText());
      Exit(False);
    end;
    Path := JsonScalarStr(AInput, kTermInKeyPath, '');
    if Path = '' then
    begin
      AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
        TerminalMissingFieldText(kTermInKeyPath));
      Exit(False);
    end;
    if IsEmptySandboxSpec(ACtx.Sandbox) then
    begin
      AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
        TerminalCreateRefusedText());
      Exit(False);
    end;
    { H4（2026-11-26 全仓审查）：**路径必须校验**。
      旧实现 Path/Cwd 直传 PTY（无 IsPathSafe）⇒ 执行权限模型下可
      `path=/bin/bash`、`cwd=/`，绕过逻辑根约束。 }
    if not TerminalPathInRoot(ACtx.LogicalRoot, Path) then
    begin
      AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
        kTermPathOutsidePrefix + Path);
      Exit(False);
    end;
    Cwd := JsonScalarStr(AInput, kTermInKeyCwd, ACtx.LogicalRoot);
    if not TerminalPathInRoot(ACtx.LogicalRoot, Cwd) then
    begin
      AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
        kTermPathOutsidePrefix + Cwd);
      Exit(False);
    end;
    Cols := Integer(JsonScalarInt(AInput, kTermInKeyCols, 80));
    Rows := Integer(JsonScalarInt(AInput, kTermInKeyRows, 24));
    Args := nil;
    Arr := AInput.ObjectGet(kTermInKeyArgs);
    if Arr.IsValid and (Arr.Kind = jnkArray) then
    begin
      SetLength(Args, Arr.ArrayLen);
      for I := 0 to Arr.ArrayLen - 1 do
      begin
        V := Arr.ArrayGet(I);
        if V.IsValid and (V.Kind = jnkString) then
          Args[I] := V.AsStr.ToString
        else
          Args[I] := '';
      end;
    end;
    { H4 核心（2026-11-26 全仓审查）：**必须真正施加沙箱**。
      旧实现只判「沙箱规格非空」就放行，随后 `FPty.Spawn` 直接跑目标
      （path 可 /bin/bash、cwd 可 /），从不套 bwrap/Landlock ⇒ 执行权限模型
      下可完全绕过 IsHighRiskCommand 复核、链式拒绝与沙箱约束。
      现复用 Exec 臂的同一套纯函数（BuildBwrapCommand / BuildLandlockSpecArgs），
      双臂都不可用则 **fail-closed 拒绝创建**（与 Exec 同双拒因文案）。 }
    if TryLookPath(kExecProbeBwrap, LBwrapPath) then
    begin
      LWrapArgs := BuildBwrapCommand(ACtx.Sandbox, Path, Args);
      LWrapPath := LBwrapPath;
    end
    else if SandboxLandlockAvailable then
    begin
      { Landlock 臂：以宿主自身为 exe、走自注入子协议（与 Exec 臂同源）。 }
      LSelf := nextpas.core.fs.ParamStr(0);
      if not TryLookPath(LSelf, LSelfExe) then
      begin
        AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
          kExecSandboxConfineFailed);
        Exit(False);
      end;
      LWrapArgs := BuildLandlockSpecArgs(ACtx.LogicalRoot, ACtx.Sandbox);
      LWrapArgs[1] := Path;   { 占位槽：真目标 }
      SetLength(LWrapArgs, Length(LWrapArgs) + Length(Args));
      for I := 0 to High(Args) do
        LWrapArgs[Length(LWrapArgs) - Length(Args) + I] := Args[I];
      LWrapPath := LSelfExe;
    end
    else
    begin
      { 双拒因 fail-closed（与 Exec 同文案单源）。 }
      if SandboxLandlockAvailable then
        AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
          kExecSandboxConfineFailed)
      else
        AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
          kExecSandboxUnavailable);
      Exit(False);
    end;
    try
      S := TerminalSessionCreate(Id, LWrapPath, LWrapArgs, Cwd, Cols, Rows);
    except
      on E: Exception do
      begin
        AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
          TerminalCreateFailedText(E.Message));
        Exit(False);
      end;
    end;
    TerminalTableEnsureLock;
    GTermTableMut.Acquire;
    try
      SetLength(GTermSessions, Length(GTermSessions) + 1);
      GTermSessions[High(GTermSessions)] := S;
    finally
      GTermTableMut.Release;
    end;
    B := JsonBuilder(128);
    B.BeginObject;
    B.Key(kTermKeyId);
    B.Str(Id);
    N.SessionId := Id;
    N.Epoch := 0;
    N.Offset := 0;
    B.Key(kTermKeyCursor);
    B.Str(TerminalCursorEncode(N));
    B.Key(kTermKeyState);
    B.Str(kTermStateRunningText);
    B.EndObject;
    AResult := MakeToolResultOkText('', B.ToString);
    Result := True;
    Exit;
  end;
  if Id = '' then
  begin
    AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
      TerminalMissingFieldText(kTermInKeyId));
    Exit(False);
  end;
  if (Op <> kTermOpCreateText) and (Op <> kTermOpWriteText) and (Op <> kTermOpReadText) and
    (Op <> kTermOpResizeText) and (Op <> kTermOpKillText) and (Op <> kTermOpSnapshotText) then
  begin
    AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
      TerminalUnknownOpText(Op));
    Exit(False);
  end;
  S := TerminalFindLocked(Id);
  if S = nil then
  begin
    AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
      TerminalUnknownSessionText(Id));
    Exit(False);
  end;
  if Op = kTermOpWriteText then
  begin
    Data := JsonScalarStr(AInput, kTermInKeyData, '');
    if Data = '' then
    begin
      AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
        TerminalMissingFieldText(kTermInKeyData));
      Exit(False);
    end;
    try
      K := Integer(S.Write(Data[1], Length(Data)));
    except
      on E: Exception do
      begin
        AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
          TerminalWriteFailedText(E.Message));
        Exit(False);
      end;
    end;
    B := JsonBuilder(128);
    B.BeginObject;
    B.Key(kTermKeyId);
    B.Str(Id);
    B.Key(kTermKeyWritten);
    B.Int(K);
    B.Key(kTermKeyState);
    B.Str(TerminalStateName(S.Snapshot.State));
    B.EndObject;
    AResult := MakeToolResultOkText('', B.ToString);
    Result := True;
    Exit;
  end;
  if Op = kTermOpReadText then
  begin
    After := JsonScalarInt(AInput, kTermInKeyAfter, 0);
    if After < 0 then
      After := 0;
    MaxB := JsonScalarInt(AInput, kTermInKeyMaxBytes, kTermMaxReadBytes);
    if not S.Read(UInt64(After), MaxB, D, N, Exp) then
    begin
      AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
        TerminalReadFailedText());
      Exit(False);
    end;
    SetLength(Args, 0);
    B := JsonBuilder(Length(D) + 128);
    B.BeginObject;
    B.Key(kTermKeyId);
    B.Str(Id);
    B.Key(kTermKeyCursor);
    B.Str(TerminalCursorEncode(N));
    B.Key(kTermKeyExpired);
    B.Bool(Exp);
    B.Key(kTermKeyState);
    B.Str(TerminalStateName(S.Snapshot.State));
    B.Key(kTermKeyData);
    if Length(D) = 0 then
      B.Str('')
    else
    begin
      ErrText := '';
      SetLength(ErrText, Length(D));
      for K := 0 to High(D) do
        ErrText[K + 1] := AnsiChar(D[K]);
      B.Str(ErrText);
    end;
    B.EndObject;
    AResult := MakeToolResultOkText('', B.ToString);
    Result := True;
    Exit;
  end;
  if Op = kTermOpResizeText then
  begin
    Cols := Integer(JsonScalarInt(AInput, kTermInKeyCols, 0));
    Rows := Integer(JsonScalarInt(AInput, kTermInKeyRows, 0));
    try
      S.Resize(Cols, Rows);
    except
      on E: Exception do
      begin
        AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
          TerminalResizeFailedText(E.Message));
        Exit(False);
      end;
    end;
    B := JsonBuilder(64);
    B.BeginObject;
    B.Key(kTermKeyId);
    B.Str(Id);
    B.Key(kTermKeyState);
    B.Str(TerminalStateName(S.Snapshot.State));
    B.EndObject;
    AResult := MakeToolResultOkText('', B.ToString);
    Result := True;
    Exit;
  end;
  if (Op = kTermOpKillText) or (Op = kTermOpSnapshotText) then
  begin
    if Op = kTermOpKillText then
    begin
      S.Kill;
      TerminalDrop(S);
      S.Free;
      B := JsonBuilder(64);
      B.BeginObject;
      B.Key(kTermKeyId);
      B.Str(Id);
      B.Key(kTermKeyState);
      B.Str(kTermStateKilledText);
      B.EndObject;
      AResult := MakeToolResultOkText('', B.ToString);
      Result := True;
      Exit;
    end;
    B := JsonBuilder(128);
    B.BeginObject;
    B.Key(kTermKeyId);
    B.Str(Id);
    B.Key(kTermKeyState);
    B.Str(TerminalStateName(S.Snapshot.State));
    B.Key(kTermKeyCursor);
    N.SessionId := Id;
    N.Epoch := 0;
    N.Offset := S.Snapshot.NextOffset;
    B.Str(TerminalCursorEncode(N));
    B.Key(kTermKeyExitCode);
    B.Int(S.Snapshot.ExitCode);
    B.EndObject;
    AResult := MakeToolResultOkText('', B.ToString);
    Result := True;
    Exit;
  end;
  { 不可达：op 白名单已在入口拒（上）。 }
  AResult := MakeErrResultCtx(TOOL_TERMINAL, ACtx.LogicalRoot, AInput,
    TerminalUnknownOpText(Op));
  Result := False;
end;

{ P2-3b 纯语义实体（零 IO；饱和/粘滞/显式过期三习语与本单元钳制一致）。 }
function TerminalSizeValid(ACols, ARows: Integer): Boolean;
begin
  Result := (ACols >= 1) and (ACols <= kTermMaxCols) and
    (ARows >= 1) and (ARows <= kTermMaxRows);
end;

function TerminalCursorEncode(const ACursor: TTerminalCursor): string;
begin
  Result := ACursor.SessionId + kTermCursorSep + IntToStr(ACursor.Epoch) + kTermCursorSep +
    IntToStr(ACursor.Offset);
end;

function TerminalCursorDecode(const S: string; out ACursor: TTerminalCursor): Boolean;
var
  I, J: Integer;
  Ep, Off: Int64;
begin
  Result := False;
  ACursor := Default(TTerminalCursor);
  I := Pos(kTermCursorSep, S);
  if I <= 1 then
    Exit;
  J := I + 1;
  while (J <= Length(S)) and (S[J] <> kTermCursorSep) do
    Inc(J);
  if J > Length(S) then
    Exit;
  if not TryStrToInt64(Copy(S, I + 1, J - I - 1), Ep) or (Ep < 0) then
    Exit;
  if not TryStrToInt64(Copy(S, J + 1, MaxInt), Off) or (Off < 0) then
    Exit;
  ACursor.SessionId := Copy(S, 1, I - 1);
  ACursor.Epoch := UInt64(Ep);
  ACursor.Offset := UInt64(Off);
  Result := True;
end;

function TerminalCursorAdvance(const ACursor: TTerminalCursor;
  NBytes: UInt64): TTerminalCursor;
begin
  Result := ACursor;
  if NBytes > High(UInt64) - Result.Offset then
    Result.Offset := High(UInt64)
  else
    Result.Offset := Result.Offset + NBytes;
end;

procedure TerminalReplayWindow(RetainedFrom, NextOffset, After: UInt64;
  out Start: UInt64; out Expired: Boolean);
begin
  if After < RetainedFrom then
  begin
    Start := RetainedFrom;
    Expired := True;
    Exit;
  end;
  if After > NextOffset then
    Start := NextOffset
  else
    Start := After;
  Expired := False;
end;

function TerminalStateIsFinal(AState: TTerminalState): Boolean;
begin
  Result := AState in [tsExited, tsKilled, tsFailed];
end;

function TerminalStateAdvance(var AState: TTerminalState;
  ANext: TTerminalState): Boolean;
begin
  Result := False;
  if TerminalStateIsFinal(AState) then
    Exit; { 终态粘滞 }
  case AState of
    tsStarting:
      if not (ANext in [tsRunning, tsFailed]) then
        Exit;
    tsRunning:
      if not (ANext in [tsExited, tsKilled, tsFailed]) then
        Exit;
  end;
  AState := ANext;
  Result := True;
end;

{ Exec 执行单点（超时 + 可选取消 + 内存帽 + CPU 配额 + 进程组 + 宽限）：
  Cancel=nil 与非 nil 走同一 Command 链（与旧 RunInTimeout 逐项一致：
  Dir + Timeout + Output；RunInTimeout 本就是该链的薄包装）。
  L6：AMemBytes 经 MemoryLimitBytes 传 core（0=不布防）；双路径恒
  NewProcessGroup(True)——超时/取消击杀含孙进程（core group-means-group；
  未建组旧语义已无调用方）。M5：输出缓冲 min(64MiB, memCap)，0=不限守默认。
  E-series T-E9：ACpuQuotaPct 经 CpuQuotaPct 传 core（0=不布防继承；
  1..400 界内节流非杀；界外由调用方 pre-spawn 拒，永不到此）。
  M14-L6 F-C：超时臂恒带 TimeoutGrace(1000ms)（取 grok 1s，codex 50ms 只适
  交互取消；取消路径经 CancelToken 走 Wait 取消分支，不经 grace，grace=0
  语义由 core WaitGraceful 零宽限覆盖——用户意图立即生效，沿现行）。
  grace-drain（core 侧）：WaitGraceful 到期前等待期同步排空管道
  （DrainPipePair 1ms 切片，FMaxOutput 熔断直达收尸记 Limited）——大输出
  子进程写满 64KiB 管道缓冲即阻塞，无排空则到期前永不退出、到期恒判超时
  （F-E `seq 1 20000` 实证：108894B 于 65536B 冻结至到期 TERM；新 core 下
  毫秒级收尸全文）。秒级短命令在 TERM 送达前已收尸（TimedOut=False）；
  长命令走 TERM→等→KILL 整树（F-C 目标语义）。
  沙箱分支同链（bwrap 子进程同样被帽；RLIMIT_AS 经 exec 继承进真子进程）。 }
function ExecRun(const AExePath: string; const AArgs: TStringArray;
  const ACtx: TExecCtx; ATimeoutMs: Int64; AMemBytes: Int64;
  ACpuQuotaPct: Int32): TProcessOutput;
var
  LAdapter: IAsyncCancellationToken;
  LMaxOut: Int64;
begin
  LMaxOut := ExecMaxOutputFor(AMemBytes);
  if ACtx.Cancel = nil then
    Result := Command(AExePath).Args(AArgs).Dir(ACtx.LogicalRoot)
      .Timeout(TDuration.FromMilliseconds(ATimeoutMs))
      .TimeoutGrace(TDuration.FromMilliseconds(1000))
      .MaxOutput(LMaxOut).MemoryLimitBytes(AMemBytes)
      .CpuQuotaPct(ACpuQuotaPct)
      .OomScoreAdj(ACtx.ExecOomScoreAdj)
      .NewProcessGroup(True).Output
  else
  begin
    LAdapter := TTurnCancelAdapter.Create(ACtx.Cancel);
    Result := Command(AExePath).Args(AArgs).Dir(ACtx.LogicalRoot)
      .Timeout(TDuration.FromMilliseconds(ATimeoutMs))
      .TimeoutGrace(TDuration.FromMilliseconds(1000))
      .MaxOutput(LMaxOut).MemoryLimitBytes(AMemBytes)
      .CpuQuotaPct(ACpuQuotaPct)
      .OomScoreAdj(ACtx.ExecOomScoreAdj)
      .NewProcessGroup(True).CancelToken(LAdapter).Output;
  end;
end;

function ExecMaxOutputFor(AMemBytes: Int64): Int64;
begin
  Result := cProcessDefaultMaxOutput;
  if (AMemBytes > 0) and (AMemBytes < Result) then
    Result := AMemBytes;
end;

function ExecTimeoutCpuMin(AResolvedTimeoutMs, AConfiguredTimeoutMs,
  ACpuS: Int64): Int64;
begin
  { F-G 单源 owner：条件唯一出处（配置超时>0 且 5≤CpuS≤3600 且 cpu*1000 更严）。 }
  Result := AResolvedTimeoutMs;
  if (AConfiguredTimeoutMs > 0) and (ACpuS >= 5) and (ACpuS <= 3600) and
    (Int64(ACpuS) * 1000 < Result) then
    Result := Int64(ACpuS) * 1000;
end;

{ E-series T-E4 + F-G：CPU 合并单源转发实现（条件不各写，一行转发）。 }
procedure ApplyCpuTimeoutCap(var ATimeoutMs: Int64;
  AConfiguredTimeoutMs, ACpuS: Int64);
begin
  ATimeoutMs := ExecTimeoutCpuMin(ATimeoutMs, AConfiguredTimeoutMs, ACpuS);
end;

{ E-series T-E4：拒绝文面单源实现（字面唯一出处，调用方禁自写）。 }
function ExecLimitDeniedReason(const AWhich: string; AValue: Int64;
  AWithDefault: Boolean): string;
begin
  if AWhich = kExecWhichMem then
  begin
    Result := kExecLimitMemBase;
    if AWithDefault then
      Result := Result + kExecLimitDefaultMem;
    Result := Result + kExecLimitTail + IntToStr(AValue);
    Exit;
  end;
  if AWhich = kExecWhichCpu then
  begin
    Result := kExecLimitCpuBase;
    if AWithDefault then
      Result := Result + kExecLimitDefaultCpu;
    Result := Result + kExecLimitTail + IntToStr(AValue);
    Exit;
  end;
  { E-series T-E9：配额拒因入单源（daemon 门与 ToolExec 同字面；0=关合法只走
    界外分支，调用方先判定 Ok 再取文面）。 }
  if AWhich = kExecWhichQuota then
  begin
    Result := kExecLimitQuotaBase;
    if AWithDefault then
      Result := Result + kExecLimitDefaultQuota;
    Result := Result + kExecLimitTail + IntToStr(AValue);
    Exit;
  end;
  { F-B：OOM 分数拒因入单源（ToolExec pre-spawn 与 daemon 门同字面；
    0=继承合法只走界外分支）。 }
  if AWhich = kExecWhichOom then
  begin
    Result := kExecLimitOomBase;
    if AWithDefault then
      Result := Result + kExecLimitDefaultOom;
    Result := Result + kExecLimitTail + IntToStr(AValue);
    Exit;
  end;
  Result := kExecLimitUnknownPrefix + IntToStr(AValue);
end;

function ResolveExecMemCpuLimits(const ACtx: TExecCtx; out AMemMb, ACpuS: Int64;
  out AMemOk, ACpuOk: Boolean): Boolean;
begin
  { code888 侧只传数据（§12 L6：平台调用归 core）；判定走 config 纯面单源。 }
  AMemMb := ExecMemMbResolve(ACtx.ExecMemLimitMb, AMemOk);
  ACpuS := ExecCpuSResolve(ACtx.ExecCpuLimitS, ACpuOk);
  Result := AMemOk and ACpuOk;
end;

function ExecMemLimitBytes(AMemMb: Int64): Int64;
var
  Ok: Boolean;
  Eff: Int64;
begin
  { §5b 字节面：经 config 单源判定；界外返 0 由调用方 pre-spawn 拒。 }
  Eff := ExecMemMbResolve(AMemMb, Ok);
  if not Ok then
    Exit(0);
  Result := Eff * 1024 * 1024;
end;

{ H4：Terminal 的 Path/Cwd 越根判定（core.path 原语，与 fs.IsPathSafe 同源；
  不跨 tools-impl 互引——impl→impl 禁止，见 check-modules.sh）。 }
function TerminalPathInRoot(const ALogicalRoot, APath: string): Boolean;
var
  Root, P: string;
begin
  if (ALogicalRoot = '') or (APath = '') then
    Exit(False);
  Root := PathNormalize(ALogicalRoot);
  if PathIsAbsolute(APath) then
    P := PathNormalize(APath)
  else
    P := PathNormalize(PathJoinN([ALogicalRoot, APath]));
  Result := PathWithinRoot(Root, P);
end;

function BuildLandlockSpecArgs(const ALogicalRoot: string;
  const ASpec: TSandboxSpec): TStringArray;
var
  I: Integer;
begin
  { H3：槽位数必须是 6+nw+nr（flag/exe/root/roro/nw + w.. + nr + r..）。 }
  SetLength(Result, 6 + Length(ASpec.Writable) + Length(ASpec.RoBinds));
  Result[0] := kExecLandlockConfineFlag;
  Result[1] := '';   { 占位：探针/实跑各填真目标 }
  Result[2] := ALogicalRoot;
  if ASpec.ReadOnlyRoot then
    Result[3] := kExecLandlockRoOn
  else
    Result[3] := kExecLandlockRoOff;
  Result[4] := IntToStr(Length(ASpec.Writable));
  for I := 0 to High(ASpec.Writable) do
    Result[5 + I] := ASpec.Writable[I];
  Result[5 + Length(ASpec.Writable)] := IntToStr(Length(ASpec.RoBinds));
  for I := 0 to High(ASpec.RoBinds) do
    Result[6 + Length(ASpec.Writable) + I] := ASpec.RoBinds[I];
end;

function TokenizeCommandLine(const S: string): TStringArray;
var
  I, N: Integer;
  C: Char;
  InS, InD: Boolean;
  Cur: string;
  HasToken: Boolean;
  procedure Push;
  begin
    if not HasToken then Exit;
    SetLength(Result, N + 1);
    Result[N] := Cur;
    Inc(N);
    Cur := '';
    HasToken := False;
  end;
begin
  Result := nil; N := 0; InS := False; InD := False; Cur := ''; HasToken := False;
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if InS then
    begin
      if C = '''' then InS := False else begin Cur := Cur + C; HasToken := True; end;
      if not InS then HasToken := True; // 空单引号 '' 视为已启动 token
    end
    else if InD then
    begin
      if C = '"' then InD := False else begin Cur := Cur + C; HasToken := True; end;
      if not InD then HasToken := True; // 空双引号 "" 视为已启动 token
    end
    else
      case C of
        ' ', #9, #10, #13: Push;
        '''': begin InS := True; HasToken := True; end;
        '"': begin InD := True; HasToken := True; end;
      else begin Cur := Cur + C; HasToken := True; end;
      end;
  end;
  if InS or InD then begin Result := nil; Exit; end;
  Push;
end;

function ResolveExecTimeoutMs(AConfiguredMs: Int64): Int64;
begin
  if AConfiguredMs <= 0 then
    Result := CODE888_TOOL_EXEC_DEFAULT_TIMEOUT_MS
  else if AConfiguredMs > CODE888_TOOL_EXEC_MAX_TIMEOUT_MS then
    Result := CODE888_TOOL_EXEC_MAX_TIMEOUT_MS
  else
    Result := AConfiguredMs;
end;

function ExecShellStartArgs(const AShell: string; const ACmd: string): TStringArray;
begin
  { T5 shell 启动表委托 `shared.shell.ShellStartArgs` 单源（X1）：
    posix 系经 -c；powershell 经 -NoProfile -Command；cmd 经 /c；
    未知 shell 返回空数组（调用方 fail-closed）。绝不经 sh 隐式执行。 }
  Result := ShellStartArgs(AShell, ACmd);
end;

function IsHighRiskCommand(const ACmd: string): Boolean; inline;
begin
  { 单源下沉 workspace.permission（runtime/TUI 共用；本处仅兼容旧调用点）。 }
  Result := code888.workspace.permission.IsHighRiskCommand(ACmd);
end;

function ParseReviewVerdict(const AText: string): Boolean;
var
  L: string;
begin
  L := UpperCase(Trim(AText));
  Result := Copy(L, 1, Length(kExecVerdictApprove)) = kExecVerdictApprove;
end;

function ToolExec(const ACtx: TExecCtx; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
var
  CmdVal: TJsonValue;
  Cmd, ExePath, ErrOut: string;
  Tokens, Args, WrappedArgs: TStringArray;
  BwrapPath: string;
  I: Integer;
  LTimeoutMs: Int64;
  LMemMb, LCpuS: Int64;
  LMemOk, LCpuOk: Boolean;
  LMemBytes: Int64;
  { E-series T-E9：CPU 配额有效值（0=关不布防；界外 pre-spawn 拒，子进程永不建）。 }
  LQuotaPct: Int32;
  LQuotaRaw: Int64;
  LQuotaOk: Boolean;
  { F-B 子进程 OOM 分级有效值（0=继承不写；界外 pre-spawn 拒，子进程永不建）。 }
  LOomRaw: Int64;
  LOomOk: Boolean;
  { F-E：溢出产物路径（''=内联或写失败 fail-soft）。 }
  LArtifactPath: string;
  { F-E：落盘全文阈内联预算（MAX_TOOL_OUTPUT_BYTES=64KiB 单源常量；
    与 ExecRun 缓冲帽 LMaxOut 正交——缓冲帽防洪水（缺省 64MiB），
    落盘阈定会话内联上限；此处内联恒截预算字节，不随缓冲帽放大）。 }
  LInlineBudget: Integer;
  LReviewOk: Boolean;
  { R226：链放行时经壳执行的 argv（PosixShArgv 单源；空=单条直执） }
  LChainArgv: TStringArray;
  { R226b：链判定切段面（与权限层 TrySplitExecChain 同源）；仅 Count>1 为链 }
  LChainDummy: TStringArray;
  Out: TProcessOutput;
  Item: TToolStreamItem;
  InputIsObj: Boolean;
begin
  AResult := Default(TToolResult);
  Out := Default(TProcessOutput);
  Item := Default(TToolStreamItem);
  { B104：守卫自身 fail-closed——空 doc 上 IsObject 即 AV（Kind 直解引用），
    此处收拢为 False，走干净 'must be an object' 错误（snippet 通道已同期
    fail-closed），不杀 turn。 }
  try
    InputIsObj := AInput.IsObject;
  except
    on E: TObject do
      InputIsObj := False;
  end;
  if not InputIsObj then
  begin
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, ToolInputMustBeObjectText);
    Exit(False);
  end;
  Cmd := '';
  CmdVal := AInput.ObjectGet(kExecInKeyCommand);
  if CmdVal.IsValid and (CmdVal.Kind = jnkString) then Cmd := CmdVal.AsStr.ToString;
  if Cmd = '' then
  begin
    CmdVal := AInput.ObjectGet(kExecInKeyCmd);
    if CmdVal.IsValid and (CmdVal.Kind = jnkString) then Cmd := CmdVal.AsStr.ToString;
  end;
  if Cmd = '' then
  begin
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, ExecMissingCommandText);
    Exit(False);
  end;
  { L6 codeServer888 §5b：上限裁决走窄片 §5b 两键（pre-spawn 启动拒；
    内存界外子进程永不建；CPU 界外与超时门合并为进程组杀）。
    E-series T-E9：配额经 config 纯面有效化（0=关；界外 pre-spawn 拒，
    子进程永不建；界内透传 ExecRun → core CpuQuotaPct）。 }
  if not ResolveExecMemCpuLimits(ACtx, LMemMb, LCpuS, LMemOk, LCpuOk) then
  begin
    { E-series T-E4：拒因走单源（字面唯一出处，禁自写）。 }
    if not LMemOk then
      AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
        ExecDeniedLimitText(kExecWhichMem, ACtx.ExecMemLimitMb))
    else
      AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
        ExecDeniedLimitText(kExecWhichCpu, ACtx.ExecCpuLimitS));
    Exit(False);
  end;
  LQuotaRaw := ACtx.ExecCpuQuotaPct;
  LQuotaPct := Int32(ExecCpuQuotaPctResolve(LQuotaRaw, LQuotaOk));
  if not LQuotaOk then
  begin
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
      ExecDeniedLimitText(kExecWhichQuota, LQuotaRaw));
    Exit(False);
  end;
  { F-B：子进程 OOM 分级 pre-spawn 拒（0=继承合法；界外子进程永不建，
    拒因走单源 ExecLimitDeniedReason('oom')，与 daemon 门同字面）。 }
  LOomRaw := ACtx.ExecOomScoreAdj;
  LOomRaw := code888.tools.base.OomScoreAdjResolve(LOomRaw, LOomOk);
  if not LOomOk then
  begin
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
      ExecDeniedLimitText(kExecWhichOom, LOomRaw));
    Exit(False);
  end;
  { Wave 4 刀 14 (D35)：高风险命令第二模型复核（默认开，TOML 可配关；
    无通道/通道故障/ verdict 不过一律 fail-closed 拒绝，不执行）。 }
  if ACtx.ReviewHighRisk and IsHighRiskCommand(Cmd) then
  begin
    if not Assigned(ACtx.OnReviewCommand) then
    begin
      AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
        ExecReviewNeedsReviewerText(Cmd));
      Exit(False);
    end;
    LReviewOk := False;
    try
      if not ACtx.OnReviewCommand(Cmd, LReviewOk) then
      begin
        AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
          ExecReviewUnavailableText(Cmd));
        Exit(False);
      end;
    except
      on E: Exception do
      begin
        AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
          ExecReviewFailedText(E.Message));
        Exit(False);
      end;
    end;
    if not LReviewOk then
    begin
      AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
        ExecReviewRejectedText(Cmd));
      Exit(False);
    end;
  end;
  { R226：链放行（AllowExecChain=True 时）经壳 `-c` 跑整链——权限层已逐段
    裁决（denylist/git 风险），此处不再自拆段；壳 argv 单源 PosixShArgv
    （/bin/sh -c <整链>），ExePath/Args 即壳与参数，下游沙箱/超时/内存帽/
    取消通道与单条同链。只有放行位才走此路，缺省恒拒链（原文案不变）。 }
  LChainArgv := nil;
  { R226b：链判定与权限层同源（TrySplitExecChain 引号感知，含换行分隔）。
    朴素 HasCommandChain 对引号内 ; / 换行续接的真单条（如多行 python3 -c
    脚本）误报链——权限层已按单段/逐段裁决放行，执行层须同判，否则单条
    TokenizeCommandLine 切不开多行脚本又落回整链拒，模型多绕一轮（R226
    单测 data transform 复现）。多段（Count>1）才走壳整链；单段走单条路。 }
  if TrySplitExecChain(Cmd, LChainDummy) then
  begin
    if not ACtx.AllowExecChain then
    begin
      AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, ExecChainNotAllowedText(Cmd));
      Exit(False);
    end;
    LChainArgv := PosixShArgv(Cmd);
  end;
  if LChainArgv <> nil then
  begin
    ExePath := LChainArgv[0];
    SetLength(Args, Length(LChainArgv) - 1);
    for I := 1 to High(LChainArgv) do Args[I-1] := LChainArgv[I];
  end
  else
  begin
    Tokens := TokenizeCommandLine(Cmd);
    if Length(Tokens) = 0 then
    begin
      AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, ExecInvalidCmdLineText(Cmd));
      Exit(False);
    end;
    if ExecCommandPrincipal(Cmd) = '' then
    begin
      AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, ExecEmptyCommandNameText);
      Exit(False);
    end;
    if not TryLookPath(Tokens[0], ExePath) then
    begin
      AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, ExecCommandNotFoundText(Tokens[0]));
      Exit(False);
    end;
    SetLength(Args, Length(Tokens) - 1);
    for I := 1 to High(Tokens) do Args[I-1] := Tokens[I];
  end;
  { B17：超时恒有界（三仓一致：codex 10s 默认过期 / opencode 2min 默认；
    旧 0→无界 RunIn 与“0=core 默认”契约相悖，core RunIn 本无超时）。
    §5b CPU 帽并入超时门：ACtx.ExecCpuLimitS 界内 cap 与配置超时取严
    （进程组杀含孙进程，见 ExecRun 超时通道），超时错文面不变。 }
  LTimeoutMs := ResolveExecTimeoutMs(ACtx.ExecTimeoutMs);
  LTimeoutMs := ExecTimeoutCpuMin(LTimeoutMs, ACtx.ExecTimeoutMs, LCpuS);
  { L6：界内内存帽落字节面传 ExecRun（界外上游已拒，此处恒 >0）。 }
  LMemBytes := ExecMemLimitBytes(LMemMb);
  try
    if not IsEmptySandboxSpec(ACtx.Sandbox) then
    begin
      if TryLookPath(kExecProbeBwrap, BwrapPath) then
      begin
        WrappedArgs := BuildBwrapCommand(ACtx.Sandbox, ExePath, Args);
        Out := ExecRun(BwrapPath, WrappedArgs, ACtx, LTimeoutMs, LMemBytes,
          LQuotaPct);
      end
      else if SandboxLandlockAvailable and TryLandlockConfine(ACtx, ExePath, Args, Out,
        LTimeoutMs, LMemBytes, LQuotaPct) then
      begin
        { Landlock 第二纵深已在 TryLandlockConfine 内执行并回填 Out；
          此处无事可做（分支为承接形状，保持与 bwrap 臂对称）。 }
      end
      else
      begin
        { 双拒因：bwrap 缺席 + Landlock 不可用/布防失败 → fail-closed。
          mac/win 走后者（SandboxLandlockAvailable 恒 False）。 }
        if SandboxLandlockAvailable then
          AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
            kExecSandboxConfineFailed)
        else
          AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
            kExecSandboxUnavailable);
        Exit(False);
      end;
    end
    else
      Out := ExecRun(ExePath, Args, ACtx, LTimeoutMs, LMemBytes, LQuotaPct);
    if Assigned(ACtx.OnStream) and (Out.StdOut <> '') then
    begin
      Item.Kind := tskText; Item.Text := Out.StdOut;
      ACtx.OnStream(Item);
    end;
  except
    on E: EProcessError do
    begin
      { spawn 前拒收抛 EProcessError（core 原文带 cancelled）：令牌已取消即
        归一为取消错，与中途 Kill 的 Cancelled 映射一致 }
      if (ACtx.Cancel <> nil) and ACtx.Cancel.IsCancelled then
      begin
        AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, ExecCancelledText);
        Exit(False);
      end;
      AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, ExecFailedText(E.Message));
      Exit(False);
    end;
    { B17：异类异常收拢（B10 先例）：core 系之外逃逸会杀 turn（daemon 池 worker
      无 except，TurnTaskProc 仅 finally；TUI/CLI 亦无兜底）→ 落 tool_result，
      turn 存活。AV/外部错（EAccessViolation 等）经类名收拢为具名 external 面，
      不与 foreign（非 Exception 异类）混淆。on E: Exception 只认 core 系，
      故 TObject 全接。 }
    on E: Exception do
    begin
      if (E.ClassName = kExecClsAccessViolation) or (E.ClassName = kExecClsExternal) or
        (E.ClassName = kExecClsExternalException) or (Pos(kExecClsExternalPrefix, E.ClassName) = 1) then
        AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, ExecFailedExternalText(E.ClassName, E.Message))
      else
        AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, ExecFailedText(E.Message));
      Exit(False);
    end;
    { 非 Exception 异类（罕见；RTL 外部错亦可能走此臂）：类名具名前缀，
      AV 家系同样收拢为 external 面，不吞错文。 }
    on E: TObject do
    begin
      if (E.ClassName = kExecClsAccessViolation) or (Pos(kExecClsExternalPrefix, E.ClassName) = 1) then
        AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, ExecFailedExternalText(E.ClassName, CurrentExceptionMessage))
      else
        AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, ExecFailedForeignText(E.ClassName, CurrentExceptionMessage));
      Exit(False);
    end;
  end;
  if Out.Cancelled then
  begin
    { 取消优先于超时（同 ms 竞争时用户意图为准；对照 opencode abort 盖超时） }
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, ExecCancelledText);
    Exit(False);
  end;
  if Out.TimedOut then
  begin
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, ExecTimedOutText(LTimeoutMs));
    Exit(False);
  end;
  { L6 OOM 具名（T3；S0 修正：OutOfMemory 仅信号死亡置位，退出码路径
    无证据恒 False 走下部分支）——超时/取消已在上游判定；永不伪装
    超时/退出码。hook part 见 hooks 触发面。 }
  if Out.OutOfMemory then
  begin
    if Out.StdErr <> '' then ErrOut := Out.StdErr else ErrOut := Out.StdOut;
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput,
      ExecOomText(LMemMb, ErrOut));
    Exit(False);
  end;
  if Out.ExitCode <> 0 then
  begin
    if Out.StdErr <> '' then ErrOut := Out.StdErr else ErrOut := Out.StdOut;
    AResult := MakeErrResultCtx(TOOL_EXEC, ACtx.LogicalRoot, AInput, ExecFailedExitText(Out.ExitCode, ErrOut));
    Exit(False);
  end;
  { F-E 内联预算先赋值（OutputLimited 熔断臂与落盘臂共用；后置即熔断臂读栈垃圾）。 }
  LInlineBudget := MAX_TOOL_OUTPUT_BYTES;
  if Out.OutputLimited then
  begin
    { F-E 输出上限熔断（ExecMaxOutputFor 缓冲帽击穿：core 已 Kill 子进程，
      StdOut 恒帽内前缀；产物记帽内前缀 + 上限标记，不伪装全文。
      阈值面：LMaxOut=64MiB 量级（防洪水），F-E 落盘阈=64KiB（会话内联）；
      双阈正交——上限熔断不走 offloaded hint（hint 恒全文语义）。 }
    AResult := MakeToolResultOkText('', Copy(Out.StdOut, 1, LInlineBudget) +
      #10 + ExecOutputLimitedHint(Length(Out.StdOut)));
    Exit(True);
  end;
  { F-E exec 溢出落盘（ExecOverflowToArtifact 纯判定，fetch 同语义内聚在本单元：
    超 64KiB 内联预算即落全文产物；落轨仍记截断后——截断由调用方
    turn 路 TruncateToolResult 执行，会话不二次膨胀；产物清理沿 fetch TTL，
    不新建立制；内联路径零增）。内联预算恒 MAX_TOOL_OUTPUT_BYTES
    （与 ExecRun 缓冲帽正交，见 LInlineBudget 声明注；赋值见上熔断臂前）。 }
  if ExecOverflowToArtifact(Length(Out.StdOut), LInlineBudget) then
  begin
    LArtifactPath := WriteExecOverflowArtifact(ACtx.LogicalRoot, Out.StdOut);
    if LArtifactPath <> '' then
    begin
      AResult := MakeToolResultOkText('', Copy(Out.StdOut, 1, LInlineBudget) +
        #10 + ExecOffloadedHint(Length(Out.StdOut), LArtifactPath));
      Exit(True);
    end;
    { 产物写失败 fail-soft：落回原文（调用方截断仍生效，不丢输出）。 }
  end;
  AResult := MakeToolResultOkText('', Out.StdOut);
  Result := True;
end;

function ToolExec(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean; overload;
var
  LExec: TExecCtx;
begin
  { 旧入口一轮 deprecated 转发（零拷贝投影后走窄主路；语义恒等） }
  LExec := ExecCtxFromToolCtx(ACtx);
  Result := ToolExec(LExec, AInput, AResult);
end;

end.
