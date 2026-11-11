unit code888.tui.statusproc;

{**
 * K103 — command 型状态行执行器：外进程短命拉起，stdout 首行作状态段文本。
 *
 * 三家对照与裁决见 docs/plans/status-command-draft.md：
 *  · cadence 锚 grok-build——interval 从运行结束起算（end-anchored）、
 *    到点重挂、在飞跳过（欠账合并为单次）
 *  · 失败计门锚 grok POLL_FAILURES_TO_PAINT=3：连续失败保持 last-good，
 *    第 3 次才画错误；无任何确认内容时首败即画；成功清 streak
 *  · 退出码语义锚 grok——有输出优先于退出码（`printf ok; exit 3`→ok）
 *  · 超时 10s + 输出上限 64KiB 锚 grok COMMAND_TIMEOUT/MAX_COMMAND_OUTPUT
 *  · 载体 core ICommand：/bin/sh -c + NewProcessGroup(True)（超时 kill_group
 *    全组击杀，含 sh 孙进程）+ Dir(root) + GIT 加固 env
 *  · 决策核注入式（SetRunProc 换假启动）确定性门测；生产=持久消费者线程
 *    （hooks.executor 同款 TChannel + TPlatformThreadRecord 单槽）
 *  · K106 D1 stdin JSON（schema_version=1 + cwd + trigger state/refresh_interval，管道写）
 *    + D3 BASH_ENV/ENV 移除（Env 过滤后替换，零 core 反哺）
 *  · G18 脚本契约面（字段表冻结 + 缺字段省略 + 计时/事件触发词 + 失败保留判据；
 *    超时 10s/64KiB/消毒复用既有执行器面，leaf 两层与 15 内置行为不变）
 *}

interface

uses
  nextpas.core.base,
  nextpas.core.sync,
  nextpas.core.thread.channel,
  nextpas.core.platform.thread,
  nextpas.core.process,
  nextpas.core.process.base,
  code888.version;

const
  { 锚 grok command.rs COMMAND_TIMEOUT=10s / MAX_COMMAND_OUTPUT_BYTES=64KiB / POLL_FAILURES_TO_PAINT=3
    单源：code888.version 权威，本地别名保持调用点零改 }
  kStatusCmdTimeoutMs = CODE888_STATUS_CMD_TIMEOUT_MS;
  kStatusCmdMaxBytes = CODE888_STATUS_CMD_MAX_BYTES;
  kStatusFailPaintAfter = CODE888_STATUS_CMD_FAIL_PAINT_AFTER;

  { P2-128 执行叶常量唯一文本环（超时/信号/退码前缀/失败四裸形；
    StatusCmdExecute 六腿同词消费，门测同词钉住）。 }
  kStatusTimedOutText = 'timed out';
  kStatusKilledBySignalText = 'killed by signal';
  kStatusExitPrefix = 'exit ';
  kStatusFailedText = 'failed';

  { R836 有界收尾：Destroy 对 worker 的 join 上限。worker 阻塞在唤醒槽或
    刚跑完时毫秒级收敛；在飞命令（最长 kStatusCmdTimeoutMs=10s）超限即有界
    让渡——对象不释放（worker 仍在用 FMu/FWake/Self）、句柄分离由内核在退出
    时回收、记因打印 StdErr，进程退出即整体回收。改此值即门测红（文案同源）。 }
  kStatusDetachJoinMs = 500;

type
  { 启动钩子——生产=SpawnRealRun（线程槽）；测试注入假启动后手动 FinishRun。
    ACmd 为配置原文；shell 组合在执行层做，注入面只看命令串。 }
  TRunProc = procedure(const ACmd: string) of object;

  { R836 worker 侧执行注入（生产=StatusCmdExecute 真进程）；门测用可控阻塞
    制造「在飞命令」验证有界收尾，不依赖外部进程时序。 }
  TStatusExecProc = procedure(const ACmd, ARoot: string;
    out AText, AErr: string; ACols, ARows: Integer;
    const APayload: string) of object;

  TStatusCmdRunner = class
  private
    FMu: INativeMutex;
    FWake: specialize TChannel<Integer>;
    FThread: TPlatformThreadRecord;
    FThreadUp: Boolean;
    FStop: Boolean;
    FCmd: string;
    FRoot: string;
    FIntervalSec: Integer;
    FNextDueSec: Double;
    FInFlight: Boolean;
    FFailStreak: Integer;
    FDisplay: string;
    FDirty: Boolean;
    FRefreshPending: Boolean;
    FPendText: string;
    FPendErr: string;
    FPendDone: Boolean;
    FWorkerCmd: string;
    FWorkerRoot: string;
    FWorkerCols: Integer;
    FWorkerRows: Integer;
    FWorkerPayload: string;
    FCols: Integer;
    FRows: Integer;
    FRunProc: TRunProc;
    FExecProc: TStatusExecProc;
    FDetached: Boolean;
    procedure AbsorbLocked(const ANowSec: Double);
    procedure SpawnRealRun;
  public
    constructor Create;
    destructor Destroy; override;
    { 配置命令与会话根（子进程 cwd）；AIntervalSec 钳 1..86400（锚 grok） }
    procedure Configure(const ACmd, ARoot: string; AIntervalSec: Integer);
    procedure UpdateViewport(ACols, ARows: Integer);
    { 注入启动钩子（不调 = 生产线程路径） }
    procedure SetRunProc(AProc: TRunProc);
    { R836 注入 worker 侧执行（不调 = 生产 StatusCmdExecute 真进程）；门测专用 }
    procedure SetExecProc(AProc: TStatusExecProc);
    { 有界收尾（Destroy 唯一调用点，门测直驱同源）：置停 + 限时等 worker。
      True=已收敛（对象可正常释放）；False=限时内未收敛，对象已置 Detached
      并有界让渡（此后 Destroy 为 no-op，内存随进程退出回收）。 }
    function Shutdown(ATimeoutMs: Int64): Boolean;
    { 有界让渡标记（Shutdown 返回 False 后恒 True） }
    function Detached: Boolean;
    { loop tick 泵：吸收完成结果 + 到期见闲发起。AActive=False（slmOff 或
      items 无 slCommand）时不发起——隐藏≠继续烧进程 }
    procedure Pump(const ANowSec: Double; AActive: Boolean);
    procedure RequestRefresh;
    { 运行完成交付（worker 线程 / 测试注入调用）；''/'' = 空输出成功 }
    procedure FinishRun(const AText, AErr: string);
    { 投影取用：显示串有变化时 True 并清脏标记（同值去重不重渲） }
    function ConsumeDisplay(out AText: string): Boolean;
  end;

{ 纯函数：剥 ANSI 转义序列（CSI/OSC/单字符 ESC），其余字节原样保留。
  段粒度只需丢转义——ParseAnsiLines 是整块终端仿真（erase/cursor/SGR 态），
  单行段场景过重；多行命令块视图出现时再切 core 解析器。 }
function StatusStripEscapes(const AValue: string): string;

{ 纯函数：首个非空白行（纯空白行跳过；全空白 → ''）。外进程多行输出在
  单行段形态下取首行，其余丢弃——对 grok 保 5 行的有意偏离（立项 §0）。 }
function StatusFirstLine(const AValue: string): string;

{ D1 stdin JSON 载荷（schema_version=1 + cwd + trigger=state/refresh_interval，session_id 可选）。
  字段空时不序列化，保持与 grok 同 schema_version；纯函数可测。
  旧 'poll' 字面仍透传（构建器不校验触发词），生产计时跑见 StatusTriggerForRun。 }
function BuildStatusPayload(const ACwd, ATrigger: string): string; overload;
function BuildStatusPayload(const ACwd, ASessionId, ATrigger: string): string; overload;

{ D3 env hygiene：过滤 BASH_ENV / ENV（case-sensitive精确匹配），其余原样透传。
  用于 Spawn 前的 EnvironmentVariables 过滤后 Env 替换。 }
function FilterEnv(const AEnv: TStringArray): TStringArray;

const
  { G18 脚本契约冻结：grok StatusLineContext 蛇形名，兼容 Claude 式字段名；
    缺失即省略，永不伪造（见 CONTRACT §37 字段表）。 }
  kStatusScriptSchemaVersion = 1;
  kStatusTriggerState = 'state';
  kStatusTriggerRefresh = 'refresh_interval';
  kStatusFieldSchemaVersion = 'schema_version';
  kStatusFieldCwd = 'cwd';
  kStatusFieldSessionId = 'session_id';
  kStatusFieldSessionName = 'session_name';
  kStatusFieldPromptId = 'prompt_id';
  kStatusFieldTranscriptPath = 'transcript_path';
  kStatusFieldModel = 'model';
  kStatusFieldWorkspace = 'workspace';
  kStatusFieldVersion = 'version';
  kStatusFieldCost = 'cost';
  kStatusFieldContextWindow = 'context_window';
  kStatusFieldEffort = 'effort';
  kStatusFieldWorktree = 'worktree';
  kStatusFieldTurn = 'turn';
  kStatusFieldTrigger = 'trigger';

type
  { G18 stdin JSON 组装入参：空串=缺失即省略；cwd 恒发（grok 必需）。
    数值型 cost/context 数仓内无诚实源，本刀只冻名不发数（defer，见 §37）。 }
  TStatusScriptCtx = record
    Cwd: string;
    SessionId: string;
    SessionName: string;
    PromptId: string;
    TranscriptPath: string;
    Trigger: string;
    Version: string;
    ModelId: string;
    ModelDisplay: string;
    CurrentDir: string;
    RepoRoot: string;
    Branch: string;
  end;

{ G18 扩展载荷：嵌套 model/workspace 仅当子字段非空才出现；空字段一律省略 }
function BuildStatusScriptPayload(const ACtx: TStatusScriptCtx): string;

{ G18 触发词：计时跑=refresh_interval，事件跑=state（Pump 两分支唯一源） }
function StatusTriggerForRun(AIsTimer: Boolean): string;

{ G18 refresh_interval 钳 1..86400（与 launch 装配同单源；缺省 10s 见 version） }
function ClampStatusRefreshSec(AValue: Integer): Integer;

{ G18 失败保留判据：有展示且 streak<3 即保留（与 AbsorbLocked 同源，见 §37） }
function StatusShouldKeepLast(AHasDisplay: Boolean; AFailStreak: Integer): Boolean;
{ P2-128 执行文面单源（StatusCmdExecute 空输出失败四形 + 异常双腿共六处手写，
  改词须六改；此处叶常量唯一文本环 + 纯函数，六腿同词消费，门测同词钉住）。
  非 inline 带码形经实现区既有 text.conv 边，接口段不新增 uses。 }
function StatusTimedOutText: string; inline;
function StatusKilledBySignalText: string; inline;
function StatusExitText(Acode: Integer): string;
function StatusFailedText: string; inline;

{ R836 有界让渡单源文案（Shutdown/Destroy 超时唯一消费点；数字由
  kStatusDetachJoinMs 经 IntToStr 格式，常量与文案永不漂移；门测全串钉住）。 }
function StatusDetachNoteText: string;

type
  { T11 — status leaf 契约：Raw（serde 层装配入参）→ Resolved（纯文本结果）两层书面化。
  四散面（app.status 拼装 / statusproc 执行 / session.statusbar 装配 /
  session.view.status 绘制）收敛于此：装配侧产 Raw，渲染侧消费 Resolved 文本并
  经当前主题取色（ThemeStyleFocus/Dim）；Resolved 不带颜色字段——statusproc 现无
  core tui.style 依赖，加 TStyle 字段属重载，故只定文本 + AnimOn 透传。
  StatusResolve 与 session.view.status.SessionViewStatusBodyText 同语义（R-B13：
  按显示列整字素裁剪 + '…' 省略标记，截断预留动画 7 列 + 动画开时缀 ' ' + Spin）；
  同源内联于此而不用 uses 引入 view.status——feature→session.* 为
  check-modules tui_denied 红线（且 leaf 调 view 属分层倒置），两处共用
  core.nextpas.text.width 算法源，语义漂移由 test_statusproc + test_session
  双门夹住。其余三单元（app.status / session.statusbar / view.status）
  指向本契约，逻辑不动（范围限定：本刀只动此二单元）。 }
  TStatusRaw = record
    Text: string;
    Spin: string;
    AnimOn: Boolean;
  end;
  TStatusResolved = record
    Body: string;
    AnimOn: Boolean;
  end;

{ 纯函数：Raw→Resolved（截断 + 动画后缀；与 SessionViewStatusBodyText 同源，见上注释） }
function StatusResolve(const ARaw: TStatusRaw; AAvail: Integer): TStatusResolved;

{ 生产执行一发：/bin/sh -c + 进程组 + 超时/上限钳制；grok 退出码语义——
  有展示文本则 AErr 空，空输出且失败才报 'exit N'/'timed out'/'failed'。
  APayload 非空时 stdin 管道写入 JSON（D1），空则 stNull；BASH_ENV/ENV 已过滤（D3）。
  恒返回 True（失败进 AErr 文案）；Result 预留给未来同步化接口。 }
function StatusCmdExecute(const ACmd, ARootDir: string;
  out AText, AErr: string; ACols: Integer = 0; ARows: Integer = 0;
  const APayload: string = ''): Boolean;

implementation

uses
  nextpas.core.time.base,
  nextpas.core.errors,
  nextpas.core.os.env,
  nextpas.core.json.builder,
  nextpas.core.io.intf,
  nextpas.core.process.child,
  nextpas.core.text.conv,
  nextpas.core.text.width,
  code888.shared.redact;

function StatusWorkerBody(AArg: Pointer): Pointer; cdecl; forward;

function StatusStripEscapes(const AValue: string): string;
var
  i, j, n: Integer;
  c: Char;
  dst: PChar;
begin
  n := Length(AValue);
  if n = 0 then
    Exit('');
  SetLength(Result, n);
  dst := PChar(Result);
  j := 0;
  i := 1;
  while i <= n do
  begin
    c := AValue[i];
    if (c = #27) and (i < n) then
    begin
      case AValue[i + 1] of
        '[': { CSI: params/intermediates until $40..$7E terminator }
          begin
            Inc(i, 2);
            while (i <= n) and not (Byte(AValue[i]) in [$40..$7E]) do
              Inc(i);
            if i <= n then
              Inc(i);
            Continue;
          end;
        ']': { OSC: BEL or ESC \ terminator }
          begin
            Inc(i, 2);
            while i <= n do
              if AValue[i] = #7 then
              begin
                Inc(i);
                Break;
              end
              else if (AValue[i] = #27) and (i < n) and (AValue[i + 1] = '\') then
              begin
                Inc(i, 2);
                Break;
              end
              else
                Inc(i);
            Continue;
          end;
      else { single-char ESC sequence }
        Inc(i, 2);
        Continue;
      end;
    end;
    dst[j] := c;
    Inc(j);
    Inc(i);
  end;
  SetLength(Result, j);
end;

function StatusFirstLine(const AValue: string): string;
var
  i, s, e, n: Integer;
begin
  n := Length(AValue);
  i := 1;
  while i <= n do
  begin
    s := i;
    while (i <= n) and (AValue[i] <> #10) do
      Inc(i);
    e := i - 1;
    while (e >= s) and (AValue[e] in [#13, ' ', #9]) do
      Dec(e);
    if e >= s then
    begin
      Result := Copy(AValue, s, e - s + 1);
      Exit;
    end;
    if i <= n then
      Inc(i);
  end;
  Result := '';
end;

function BuildStatusPayload(const ACwd, ASessionId, ATrigger: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('schema_version'); B.Int(1);
  B.Key('cwd'); B.Str(ACwd);
  if ASessionId <> '' then
  begin
    B.Key('session_id'); B.Str(ASessionId);
  end;
  if ATrigger <> '' then
  begin
    B.Key('trigger'); B.Str(ATrigger);
  end;
  B.EndObject;
  Result := B.ToString;
end;

function BuildStatusPayload(const ACwd, ATrigger: string): string;
begin
  Result := BuildStatusPayload(ACwd, '', ATrigger);
end;

function FilterEnv(const AEnv: TStringArray): TStringArray;
var
  I, P, N: Integer;
  K: string;
begin
  Result := nil;
  SetLength(Result, 0);
  N := 0;
  for I := 0 to High(AEnv) do
  begin
    P := Pos('=', AEnv[I]);
    if P > 1 then
      K := Copy(AEnv[I], 1, P - 1)
    else
      K := AEnv[I];
    if (K = 'BASH_ENV') or (K = 'ENV') then
      Continue;
    SetLength(Result, N + 1);
    Result[N] := AEnv[I];
    Inc(N);
  end;
end;

function BuildStatusScriptPayload(const ACtx: TStatusScriptCtx): string;
var
  B: IJsonBuilder;
  HasModel, HasWs: Boolean;
begin
  HasModel := (ACtx.ModelId <> '') or (ACtx.ModelDisplay <> '');
  HasWs := (ACtx.CurrentDir <> '') or (ACtx.RepoRoot <> '') or (ACtx.Branch <> '');
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key(kStatusFieldSchemaVersion); B.Int(kStatusScriptSchemaVersion);
  B.Key(kStatusFieldCwd); B.Str(ACtx.Cwd);
  if ACtx.SessionId <> '' then
  begin
    B.Key(kStatusFieldSessionId); B.Str(ACtx.SessionId);
  end;
  if ACtx.SessionName <> '' then
  begin
    B.Key(kStatusFieldSessionName); B.Str(ACtx.SessionName);
  end;
  if ACtx.PromptId <> '' then
  begin
    B.Key(kStatusFieldPromptId); B.Str(ACtx.PromptId);
  end;
  if ACtx.TranscriptPath <> '' then
  begin
    B.Key(kStatusFieldTranscriptPath); B.Str(ACtx.TranscriptPath);
  end;
  if HasModel then
  begin
    B.Key(kStatusFieldModel); B.BeginObject;
    if ACtx.ModelId <> '' then
    begin
      B.Key('id'); B.Str(ACtx.ModelId);
    end;
    if ACtx.ModelDisplay <> '' then
    begin
      B.Key('display_name'); B.Str(ACtx.ModelDisplay);
    end;
    B.EndObject;
  end;
  if HasWs then
  begin
    B.Key(kStatusFieldWorkspace); B.BeginObject;
    if ACtx.CurrentDir <> '' then
    begin
      B.Key('current_dir'); B.Str(ACtx.CurrentDir);
    end;
    if ACtx.RepoRoot <> '' then
    begin
      B.Key('repo_root'); B.Str(ACtx.RepoRoot);
    end;
    if ACtx.Branch <> '' then
    begin
      B.Key('branch'); B.Str(ACtx.Branch);
    end;
    B.EndObject;
  end;
  if ACtx.Version <> '' then
  begin
    B.Key(kStatusFieldVersion); B.Str(ACtx.Version);
  end;
  if ACtx.Trigger <> '' then
  begin
    B.Key(kStatusFieldTrigger); B.Str(ACtx.Trigger);
  end;
  B.EndObject;
  Result := B.ToString;
end;

function StatusTriggerForRun(AIsTimer: Boolean): string;
begin
  if AIsTimer then
    Result := kStatusTriggerRefresh
  else
    Result := kStatusTriggerState;
end;

function ClampStatusRefreshSec(AValue: Integer): Integer;
begin
  if AValue < CODE888_INTERVAL_MIN_SEC then
    Result := CODE888_INTERVAL_MIN_SEC
  else if AValue > CODE888_INTERVAL_MAX_SEC then
    Result := CODE888_INTERVAL_MAX_SEC
  else
    Result := AValue;
end;

function StatusShouldKeepLast(AHasDisplay: Boolean; AFailStreak: Integer): Boolean;
begin
  Result := AHasDisplay and (AFailStreak < kStatusFailPaintAfter);
end;

{ P2-128 执行文面纯函数（叶常量唯一文本环） }
function StatusTimedOutText: string; inline;
begin
  Result := kStatusTimedOutText;
end;

function StatusKilledBySignalText: string; inline;
begin
  Result := kStatusKilledBySignalText;
end;

function StatusExitText(Acode: Integer): string;
begin
  Result := kStatusExitPrefix + IntToStr(Acode);
end;

function StatusFailedText: string; inline;
begin
  Result := kStatusFailedText;
end;

function StatusDetachNoteText: string;
begin
  Result := 'status_detach_timeout_' + IntToStr(kStatusDetachJoinMs) + 'ms: ' +
    'status command worker did not exit in ' + IntToStr(kStatusDetachJoinMs) +
    'ms, detached (reclaimed at exit)';
end;

function StatusResolve(const ARaw: TStatusRaw; AAvail: Integer): TStatusResolved;
var
  LBody: string;
  LKeepCols: Integer;
begin
  { R-B13：与 session.view.status.SessionViewStatusBodyText 同语义——按
    【显示列】整字素裁剪 + '…' 省略标记（复用 core TruncateToWidth 单源），
    预留动画 7 列 + 动画开时缀 ' ' + Spin；空态透传（'' → ''）。
    statusproc(feature 域) 不反指 session 域（TUI-SUB-DEP 硬门），故只共用
    core 算法源、不薄转发；两处语义由 test_statusproc + test_session 双门夹住。 }
  LBody := ARaw.Text;
  LKeepCols := AAvail - 7;
  if LKeepCols < 0 then
    LKeepCols := 0;
  if Integer(StringDisplayWidth(LBody)) > LKeepCols then
  begin
    if LKeepCols = 0 then
      LBody := ''
    else
      LBody := TruncateToWidth(LBody, LKeepCols - 1) + '…';
  end;
  if ARaw.AnimOn then
    LBody := LBody + ' ' + ARaw.Spin;
  Result.Body := LBody;
  Result.AnimOn := ARaw.AnimOn;
end;

function StatusCmdExecute(const ACmd, ARootDir: string;
  out AText, AErr: string; ACols: Integer; ARows: Integer;
  const APayload: string): Boolean;
var
  Out_: TProcessOutput;
  LCmd: ICommand;
  LChild: IChild;
  LStdin: IWriter;
  LFiltered: TStringArray;
  LBytes: TBytes;
begin
  Result := True;
  AText := '';
  AErr := '';
  try
    LFiltered := FilterEnv(EnvironmentVariables);
    LCmd := Command('/bin/sh')
      .Arg('-c')
      .Arg(ACmd)
      .Env(LFiltered)
      .EnvAdd('GIT_OPTIONAL_LOCKS', '0')
      .EnvAdd('GIT_TERMINAL_PROMPT', '0')
      .NewProcessGroup(True)
      .Timeout(TDuration.FromMilliseconds(kStatusCmdTimeoutMs))
      .MaxOutput(kStatusCmdMaxBytes);
    if ACols > 0 then
      LCmd := LCmd.EnvAdd('COLUMNS', IntToStr(ACols));
    if ARows > 0 then
      LCmd := LCmd.EnvAdd('LINES', IntToStr(ARows));
    if ARootDir <> '' then
      LCmd := LCmd.Dir(ARootDir);
    if APayload <> '' then
    begin
      LCmd := LCmd.Stdin(stPiped).Stdout(stPiped).Stderr(stNull);
      LChild := LCmd.Spawn;
      LStdin := LChild.TakeStdin;
      if LStdin <> nil then
      try
        SetLength(LBytes, Length(APayload));
        if Length(APayload) > 0 then
          Move(APayload[1], LBytes[0], Length(APayload));
        if Length(LBytes) > 0 then
          LStdin.Write(LBytes[0], Length(LBytes));
      except
        { fail-closed：写失败不崩，下游仍等待输出 }
      end;
      LStdin := nil;
      Out_ := LChild.WaitWithOutput;
    end
    else
    begin
      LCmd := LCmd.Stdin(stNull).Stdout(stPiped).Stderr(stNull);
      LChild := LCmd.Spawn;
      Out_ := LChild.WaitWithOutput;
    end;
    AText := StatusFirstLine(StatusStripEscapes(Out_.StdOut));
    if AText <> '' then
      Exit;
    if Out_.TimedOut or Out_.Cancelled then
      AErr := StatusTimedOutText
    else if Out_.Status = psSignaled then
      AErr := StatusKilledBySignalText
    else if Out_.ExitCode <> 0 then
      AErr := StatusExitText(Out_.ExitCode);
  except
    on PE: EProcessError do
    begin
      if PE.TimedOut then
        AErr := StatusTimedOutText
      else
        AErr := StatusFailedText;
    end;
    on ECore: Exception do
      AErr := StatusFailedText;
  end;
end;

procedure TStatusCmdRunner.AbsorbLocked(const ANowSec: Double);
begin
  FPendDone := False;
  if FPendErr <> '' then
  begin
    Inc(FFailStreak);
    if not StatusShouldKeepLast(FDisplay <> '', FFailStreak) then
    begin
      FDisplay := 'cmd_err=' + FPendErr;
      FDirty := True;
    end;
  end
  else
  begin
    FFailStreak := 0;
    if FPendText <> FDisplay then
    begin
      FDisplay := FPendText;
      FDirty := True;
    end;
  end;
  FNextDueSec := ANowSec + FIntervalSec;
  FInFlight := False;
end;

constructor TStatusCmdRunner.Create;
begin
  inherited Create;
  FMu := RecursiveMutex;
  FWake := specialize TChannel<Integer>.Create(4);
  FIntervalSec := CODE888_INTERVAL_DEFAULT_SEC;
  FNextDueSec := 0;
end;

destructor TStatusCmdRunner.Destroy;
begin
  { 有界让渡后为 no-op：worker 可能仍在收尾，绝不释放其仍在引用的对象 }
  if FDetached then
    Exit;
  if not Shutdown(kStatusDetachJoinMs) then
    Exit;
  inherited Destroy;
end;

function TStatusCmdRunner.Shutdown(ATimeoutMs: Int64): Boolean;
var
  LRet: Pointer;
begin
  if FDetached then
    Exit(False);
  FMu.Acquire;
  try
    FStop := True;
  finally
    FMu.Release;
  end;
  if not FThreadUp then
    Exit(True);
  { 唤醒槽补发 token：worker 阻塞在 Receive 时立刻醒来看见 FStop 退出；
    在飞时 token 排队，本轮收尾后走同一路径退出（线程不滞留）。 }
  FWake.TrySend(1);
  Result := platform_thread_timedjoin(FThread.Handle, ATimeoutMs, LRet) = 0;
  if Result then
  begin
    { 已 join：句柄已回收（同 core platform_thread_wait 口径），线程不再存活 }
    FThread.Handle := nil;
    FThreadUp := False;
    Exit;
  end;
  { 限时内未收敛（在飞命令最长 kStatusCmdTimeoutMs）：对象不释放——worker
    仍在用 FMu/FWake/Self；句柄分离，线程退出时由内核回收。记因打印供
    终端/CI 观测（与 bridge destroy 记因同风格，见 runtimeport）。 }
  FDetached := True;
  platform_thread_detach(FThread.Handle);
  FThread.Handle := nil;
  WriteLn(StdErr, StatusDetachNoteText);
end;

function TStatusCmdRunner.Detached: Boolean;
begin
  Result := FDetached;
end;

procedure TStatusCmdRunner.Configure(const ACmd, ARoot: string;
  AIntervalSec: Integer);
begin
  AIntervalSec := ClampStatusRefreshSec(AIntervalSec);
  FMu.Acquire;
  try
    FCmd := ACmd;
    FRoot := ARoot;
    FIntervalSec := AIntervalSec;
  finally
    FMu.Release;
  end;
end;

procedure TStatusCmdRunner.UpdateViewport(ACols, ARows: Integer);
begin
  FMu.Acquire;
  try
    FCols := ACols;
    FRows := ARows;
  finally
    FMu.Release;
  end;
end;

procedure TStatusCmdRunner.SetRunProc(AProc: TRunProc);
begin
  FMu.Acquire;
  try
    FRunProc := AProc;
  finally
    FMu.Release;
  end;
end;

procedure TStatusCmdRunner.SetExecProc(AProc: TStatusExecProc);
begin
  FMu.Acquire;
  try
    FExecProc := AProc;
  finally
    FMu.Release;
  end;
end;

procedure TStatusCmdRunner.RequestRefresh;
begin
  FMu.Acquire;
  try
    FRefreshPending := True;
  finally
    FMu.Release;
  end;
end;

procedure TStatusCmdRunner.Pump(const ANowSec: Double; AActive: Boolean);
var
  DoRefresh: Boolean;
  NeedRun: Boolean;
  LTrigger: string;
  LPayload: string;
begin
  NeedRun := False;
  FMu.Acquire;
  try
    if FPendDone then
      AbsorbLocked(ANowSec);
    if (not AActive) or FInFlight or (FCmd = '') then
      Exit;
    DoRefresh := FRefreshPending;
    if DoRefresh then
    begin
      FRefreshPending := False;
      FInFlight := True;
      FWorkerCmd := FCmd;
      FWorkerRoot := FRoot;
      FWorkerCols := FCols;
      FWorkerRows := FRows;
      LTrigger := StatusTriggerForRun(False);
      LPayload := BuildStatusPayload(FRoot, LTrigger);
      FWorkerPayload := LPayload;
      NeedRun := True;
    end
    else if ANowSec >= FNextDueSec then
    begin
      FInFlight := True;
      FWorkerCmd := FCmd;
      FWorkerRoot := FRoot;
      FWorkerCols := FCols;
      FWorkerRows := FRows;
      LTrigger := StatusTriggerForRun(True);
      LPayload := BuildStatusPayload(FRoot, LTrigger);
      FWorkerPayload := LPayload;
      NeedRun := True;
    end;
  finally
    FMu.Release;
  end;
  if NeedRun then
  begin
    if FRunProc <> nil then
      FRunProc(FWorkerCmd)
    else
      SpawnRealRun;
    if DoRefresh then
      FNextDueSec := ANowSec + FIntervalSec;
  end;
end;

procedure TStatusCmdRunner.SpawnRealRun;
begin
  if not FThreadUp then
  begin
    if FThread.Spawn(@StatusWorkerBody, Self) = 0 then
    begin
      FThreadUp := True;
      FWake.TrySend(1);
    end
    else
    begin
      FInFlight := False;
      FinishRun('', 'failed');
    end;
  end
  else
    FWake.TrySend(1);
end;

procedure TStatusCmdRunner.FinishRun(const AText, AErr: string);
var
  N: Integer;
begin
  FMu.Acquire;
  try
    { K107 / R936：到货消毒——AText 与 AErr 两个落地 FDisplay 的字段都过
      shared.redact.SanitizeText（secret 键/Bearer/PEM/裸 token/URL 凭据 →
      '[redacted]' 系；干净文本零拷贝无损）。旧实现只脱敏 AText，AErr 原样
      落 FPendErr → AbsorbLocked 画成 'cmd_err=' + 原文；statusline 命令的
      stderr/注入式 LExec 的错误串常含 URL 凭据与 token，属同一外发面，
      必须由同一门兜底，不赌上游一定干净。两次独立计数不参与判定。 }
    FPendText := SanitizeText(AText, N);
    FPendErr := SanitizeText(AErr, N);
    FPendDone := True;
  finally
    FMu.Release;
  end;
end;

function TStatusCmdRunner.ConsumeDisplay(out AText: string): Boolean;
begin
  FMu.Acquire;
  try
    Result := FDirty;
    if FDirty then
    begin
      AText := FDisplay;
      FDirty := False;
    end
    else
      AText := '';
  finally
    FMu.Release;
  end;
end;

function StatusWorkerBody(AArg: Pointer): Pointer; cdecl;
var
  R: TStatusCmdRunner absolute AArg;
  Tok: Integer;
  T, E: string;
  LCmd, LRoot, LPayload: string;
  LCols, LRows: Integer;
  LExec: TStatusExecProc;
  Stop: Boolean;
begin
  Result := nil;
  while R.FWake.Receive(Tok) do
  begin
    R.FMu.Acquire;
    try
      Stop := R.FStop;
      LCmd := R.FWorkerCmd;
      LRoot := R.FWorkerRoot;
      LCols := R.FWorkerCols;
      LRows := R.FWorkerRows;
      LPayload := R.FWorkerPayload;
      LExec := R.FExecProc;
    finally
      R.FMu.Release;
    end;
    if Stop then
      Break;
    T := '';
    E := '';
    if LExec <> nil then
    begin
      LExec(LCmd, LRoot, T, E, LCols, LRows, LPayload);
      R.FinishRun(T, E);
    end
    else if StatusCmdExecute(LCmd, LRoot, T, E, LCols, LRows, LPayload) then
      R.FinishRun(T, E)
    else
      R.FinishRun('', 'failed');
  end;
end;

end.
