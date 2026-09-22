unit code888.session.core;
{**
 * session.core — L2 核心会话（消息轨/Budget/绑定/持久/Event重放）。
 * 单职责：纯数据层，零 git 迁移逻辑，零项目聚合。
 * 目标拆分：原 code888.session 单文件三合一 → core / migration / project
 * 本单元承载 §1；migration/project 另单元寄宿。
 * IO 只经 nextpas.core.fs；字符串/环境经 nextpas.core.*。
 * 禁止 uses FPC SysUtils / Classes。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.encoding,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.value,
  nextpas.core.platform.env,
  nextpas.core.sync,
  nextpas.core.text.builder,
  nextpas.core.text.conv,
  nextpas.core.text.view,
  nextpas.core.time,
  code888.protocol,
  code888.version;

type
  TSessionLife = (
    slIdle,
    slActive,
    slSuspended,
    slCompacting,
    slTerminated
  );

  ESessionError = class(ECore);
  EBudgetExhausted = class(ESessionError)
  private
    FRemainingTokens: Int64;
    FRemainingTools: Int64;
  public
    constructor CreateEx(const AMsg: string; ATokens, ATools: Int64);
    property RemainingTokens: Int64 read FRemainingTokens;
    property RemainingTools: Int64 read FRemainingTools;
  end;
  ESessionOpFailed = class(ESessionError)
  private
    FRecovery: string;
  public
    constructor CreateEx(const AMsg, ARecovery: string);
    property RecoveryHint: string read FRecovery;
  end;
  ESessionNotFound = class(ESessionError);
  ESessionCorrupt = class(ESessionError)
  private
    FLineNo: Integer;
  public
    constructor CreateAtLine(const AMsg: string; ALineNo: Integer);
    property LineNo: Integer read FLineNo;
  end;

  TSessionBudget = record
    TokensLimit: Int64;
    ToolsLimit: Int64;
    TokensUsed: Int64;
    ToolsUsed: Int64;
    TokensReserved: Int64;
    ToolsReserved: Int64;
  end;

  TSessionMeta = record
    Id: string;
    WorkspaceKey: string;
    Root: string;
    Title: string;
    EventCount: Integer;
    MessageCount: Integer;
    UpdatedAt: string;
    Hidden: Boolean;
    BoundWorktreeId: string;
    SandboxProfile: string;
    SandboxMode: string;
    ProviderName: string;
    ParentSessionId: string;
    ProjectId: string;
  end;

  TSessionMetaArray = array of TSessionMeta;

  TSessionSnapshot = record
    Id: string;
    Messages: array of TMessage;
    Budget: TSessionBudget;
    State: string;
    Root: string;
    MessageCount: Integer;
    EventCount: Integer;
    Life: TSessionLife;
    BoundWorktreeId: string;
    RetryNote: string;
    RetryRemainMs: Int64;
  end;

  TSession = class
  private
    { 身份/展示 }
    FId: string;
    FRoot: string;
    FWorkspaceKey: string;
    FTitle: string;
    { 消息轨 }
    FMessages: array of TMessage;
    { Event 轨 + 重放游标（增量缓存：已消费物理行/字节） }
    FEvents: array of TEvent;
    FLoadedLines: Integer;
    FLoadedSize: Int64;
    { Budget }
    FBudget: TSessionBudget;
    { 生命周期 }
    FLife: TSessionLife;
    { 工作树绑定/执行上下文/归属 }
    FBoundWorktreeId: string;
    FSandboxProfile: string;
    FSandboxMode: string;
    FProviderName: string;
    FParentSessionId: string;
    FProjectId: string;
    { 持久 }
    FPersistDir: string;
    FPersist: Boolean;
    FEventFile: IFile;
    FSyncPending: Integer;
    { 杂项 }
    FSeq: Integer;
    FHidden: Boolean;
    FMu: INativeMutex;
    { 消息轨 }
    function CloneMessage(const M: TMessage): TMessage;
    procedure SetTitleValue(const ATitle: string);
    procedure SetHiddenValue(AHidden: Boolean);
    { 持久 }
    function EventsPath: string;
    function MetaPath: string;
    procedure EnsurePersistDir;
    procedure EnsureEventFile;
    function PersistEventLine(const Ev: TEvent): Int64;
    procedure RequireWritable(const Op: string);
    function NowTs: string;
    { Wave 3 刀 10：keep-后缀折叠（compact/rollback 共用；Load 重放用） }
    procedure FoldKeepLast(AKeep: Integer);
    { Wave 3 刀 10：keep-前缀折叠（回滚丢尾；marker 按 drop_messages 折） }
    procedure FoldKeepFirst(AKeep: Integer);
    { 工作树绑定 }
    procedure EmitWorkspaceChanged(const AOp, AWorktreeId: string);
  public
    constructor Create(const AId: string; const ARoot: string = '');
    destructor Destroy; override;

    property Id: string read FId;
    property Root: string read FRoot write FRoot;
    property WorkspaceKey: string read FWorkspaceKey write FWorkspaceKey;
    property Title: string read FTitle write SetTitleValue;
    property ProjectId: string read FProjectId;
    procedure SetProjectId(const AProjectId: string);
    procedure RecordMoved(const AFromKey, ADstRoot: string; AWithChanges: Boolean = False);
    property Hidden: Boolean read FHidden write SetHiddenValue;
    property PersistDir: string read FPersistDir;
    property PersistEnabled: Boolean read FPersist;
    property Life: TSessionLife read FLife;
    property BoundWorktreeId: string read FBoundWorktreeId;
    property ParentSessionId: string read FParentSessionId write FParentSessionId;
    property SandboxProfile: string read FSandboxProfile;
    property SandboxMode: string read FSandboxMode;
    property ProviderName: string read FProviderName;
    property Budget: TSessionBudget read FBudget;

    procedure EnablePersist(const AHome, AWorkspaceKey: string);
    procedure DisablePersist;
    procedure FlushPersist;

    { 消息轨 }
    procedure AppendMessage(const Msg: TMessage);
    procedure AppendEvent(const Ev: TEvent);
    procedure RecordMessage(const Msg: TMessage; const ASource: string = 'session');
    function MessageCount: Integer;
    function EventCount: Integer;
    function GetMessage(Index: Integer): TMessage;
    function GetEvent(Index: Integer): TEvent;
    function SnapshotOf(const StateName: string): TSessionSnapshot;
    function NextId(const Prefix: string): string;

    { Budget }
    procedure InitBudget(ATokensLimit, AToolsLimit: Int64);
    function BudgetRemainingTokens: Int64;
    function BudgetRemainingTools: Int64;
    function BudgetIsExhausted: Boolean;
    procedure BudgetReserve(ATokens, ATools: Int64);
    procedure BudgetCommitReserved;
    procedure BudgetAtomicRelease;
    procedure BudgetDeduct(ATokens, ATools: Int64);

    { 工作树绑定 }
    procedure BindWorktree(const AWorktreeId: string);
    procedure UnbindWorktree;
    procedure RecordExecContext(const AProfile, AMode: string);
    procedure RecordProvider(const AName: string);

    { 生命周期/重放/持久 }
    procedure Compact(AKeepLast: Integer);
    { Wave 3 刀 10：回滚截断——丢尾部 ACount 条消息（turn 边界由调用方
      定），追加 EK_CHECKPOINT_ROLLED_BACK marker（Load 经 kept fold，
      不改写 jsonl）；ACount<=0 无操作；返回截断后保留数 }
    function DropRolledBack(ACount: Integer; const ACheckpointId,
      ALabel: string; AFSRestored, AGitRestored: Boolean): Integer;
    procedure Terminate;
    function LoadEventsFromDisk: Integer;
    procedure RebuildMessagesFromEvents;
    procedure ApplyLifeFromEvents;
    procedure ApplyBindFromEvents;
    procedure SaveMeta;
  end;

function Code888Home: string;
function EncodeWorkspaceKey(const LogicalRoot: string): string;
function SessionPersistPath(const AHome, AWorkspaceKey, ASessionId: string): string;
function SessionLifeToStr(L: TSessionLife): string;

function IsValidSessionId(const AId: string): Boolean;
procedure RequireValidSessionId(const AId, ACtx: string);

function LoadSession(const AHome, AWorkspaceKey, ASessionId: string): TSession;
function ForkSession(const AHome, ASourceId, ABeforeMessageId: string): TSession;
function LoadSessionById(const AHome, ASessionId: string): TSession;
function ListSessions(const AHome, AWorkspaceKey: string; AIncludeHidden: Boolean = False): TSessionMetaArray;
function ListSessionsRecent(const AHome, AWorkspaceKey: string; ALimit: Integer; AIncludeHidden: Boolean = False): TSessionMetaArray;
procedure SortSessionsByUpdatedDesc(var Arr: TSessionMetaArray);
function FindRecentSessionId(const AHome, AWorkspaceKey: string): string;
function CreatePersistedSession(const AHome, ARoot, AId: string): TSession;
function SessionExists(const AHome, AWorkspaceKey, ASessionId: string): Boolean;
function OpenOrCreateSession(const AHome, ARoot, ASessionId: string): TSession;
function NewSessionId: string;
function DeleteSession(const AHome, AWorkspaceKey, ASessionId: string): Boolean;
function EmptySessionBudget: TSessionBudget;
{ Budget 纯规则（B102 起公开以便门测直驱，实现零改动；TSession 方法仅委托） }
function BudgetTokensRemainingOf(const B: TSessionBudget): Int64;
function BudgetToolsRemainingOf(const B: TSessionBudget): Int64;
procedure CheckBudgetFit(const B: TSessionBudget; ATokens, ATools: Int64);
function MetaToJSON(const M: TSessionMeta): string;
function TryMetaFromJSON(const Json: string; out M: TSessionMeta; out Err: string): Boolean;
function TryPeekSessionMeta(const AHome, AWorkspaceKey, ASessionId: string; out M: TSessionMeta; out Err: string): Boolean;
function RenameSession(const AHome, AWorkspaceKey, ASessionId, ANewTitle: string): Boolean;
function CountEventLinesOnDisk(const AHome, AWorkspaceKey, ASessionId: string): Integer;
function DiskHasMoreEvents(const AHome, AWorkspaceKey, ASessionId: string; ALoaded: Integer): Boolean;

implementation

const
  EventSyncBatch = CODE888_EVENT_SYNC_BATCH;

{ Budget 纯规则：无 TSession 状态，TSession 方法仅委托，保持 Budget 职责内聚 }
function BudgetTokensRemainingOf(const B: TSessionBudget): Int64; inline;
begin
  if B.TokensLimit <= 0 then
    Exit(High(Int64) div 4);
  Result := B.TokensLimit - B.TokensUsed - B.TokensReserved;
  if Result < 0 then
    Result := 0;
end;

function BudgetToolsRemainingOf(const B: TSessionBudget): Int64; inline;
begin
  if B.ToolsLimit <= 0 then
    Exit(High(Int64) div 4);
  Result := B.ToolsLimit - B.ToolsUsed - B.ToolsReserved;
  if Result < 0 then
    Result := 0;
end;

procedure CheckBudgetFit(const B: TSessionBudget; ATokens, ATools: Int64);
var
  RT, RL: Int64;
begin
  RT := BudgetTokensRemainingOf(B);
  RL := BudgetToolsRemainingOf(B);
  if (B.TokensLimit > 0) and (ATokens > RT) then
    raise EBudgetExhausted.CreateEx('BudgetExhausted: tokens', RT, RL);
  if (B.ToolsLimit > 0) and (ATools > RL) then
    raise EBudgetExhausted.CreateEx('BudgetExhausted: tools', RT, RL);
end;

{ 空行判定零拷贝：view 切片无 Trim 拷贝分配，复用 text.view 单源 }
function IsBlankEventLine(const S: string): Boolean; inline;
begin
  Result := TStringView.FromStr(S).Trim.IsEmpty;
end;

constructor EBudgetExhausted.CreateEx(const AMsg: string; ATokens, ATools: Int64);
begin
  inherited Create(AMsg);
  FRemainingTokens := ATokens;
  FRemainingTools := ATools;
end;

constructor ESessionOpFailed.CreateEx(const AMsg, ARecovery: string);
begin
  inherited Create(AMsg);
  FRecovery := ARecovery;
end;

constructor ESessionCorrupt.CreateAtLine(const AMsg: string; ALineNo: Integer);
begin
  inherited Create(AMsg + ' (line ' + IntToStr(ALineNo) + ')');
  FLineNo := ALineNo;
end;

function EmptySessionBudget: TSessionBudget;
begin
  Result.TokensLimit := 0;
  Result.ToolsLimit := 0;
  Result.TokensUsed := 0;
  Result.ToolsUsed := 0;
  Result.TokensReserved := 0;
  Result.ToolsReserved := 0;
end;

function SessionLifeToStr(L: TSessionLife): string;
begin
  case L of
    slIdle: Result := 'Idle';
    slActive: Result := 'Active';
    slSuspended: Result := 'Suspended';
    slCompacting: Result := 'Compacting';
    slTerminated: Result := 'Terminated';
  end;
end;

function Code888Home: string;
var
  Env: string;
begin
  Env := string(platform_env_get_str('CODE888_HOME'));
  if Env <> '' then
    Exit(Env);
  Result := string(platform_env_get_str('HOME'));
  if Result = '' then
    Result := '/tmp';
  Result := PathJoin2(Result, '.code888');
end;

function EncodeWorkspaceKey(const LogicalRoot: string): string;
begin
  if LogicalRoot = '' then
    Result := '_default'
  else
    Result := UrlEncode(LogicalRoot);
end;

function SessionPersistPath(const AHome, AWorkspaceKey, ASessionId: string): string;
begin
  Result := PathJoin([AHome, 'sessions', AWorkspaceKey, ASessionId]);
end;

function TSession.NowTs: string;
begin
  Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

function TSession.CloneMessage(const M: TMessage): TMessage;
var
  I: Integer;
begin
  Result.Id := M.Id;
  Result.Role := M.Role;
  Result.Phase := M.Phase;
  Result.Budget := M.Budget;
  SetLength(Result.Parts, Length(M.Parts));
  for I := 0 to High(M.Parts) do
    Result.Parts[I] := M.Parts[I];
end;

function IsValidSessionId(const AId: string): Boolean;
var
  I: Integer;
  C: Char;
begin
  if AId = '' then
    Exit(False);
  if (AId = '.') or (AId = '..') then
    Exit(False);
  if Pos('..', AId) > 0 then
    Exit(False);
  for I := 1 to Length(AId) do
  begin
    C := AId[I];
    if C in ['/', '\', #0..#31] then
      Exit(False);
  end;
  Result := True;
end;

procedure RequireValidSessionId(const AId, ACtx: string);
begin
  if not IsValidSessionId(AId) then
    raise EInvalidArgument.Create(ACtx + ': invalid session id');
end;

constructor TSession.Create(const AId: string; const ARoot: string);
begin
  inherited Create;
  RequireValidSessionId(AId, 'Session.Create');
  FId := AId;
  FRoot := ARoot;
  FWorkspaceKey := EncodeWorkspaceKey(ARoot);
  FTitle := '';
  FPersistDir := '';
  FPersist := False;
  FBudget := EmptySessionBudget;
  FLife := slIdle;
  FBoundWorktreeId := '';
  FSeq := 0;
  FHidden := False;
  FEventFile := nil;
  FSyncPending := 0;
  FLoadedLines := 0;
  FLoadedSize := 0;
  FMu := RecursiveMutex;
  SetLength(FMessages, 0);
  SetLength(FEvents, 0);
end;

destructor TSession.Destroy;
begin
  try
    FlushPersist;
  except
    on E: ECore do
      ;
    on E: ENextPasError do
      ;
  end;
  FEventFile := nil;
  SetLength(FMessages, 0);
  SetLength(FEvents, 0);
  inherited Destroy;
end;

function TSession.EventsPath: string;
begin
  Result := PathJoin2(FPersistDir, 'events.jsonl');
end;

function TSession.MetaPath: string;
begin
  Result := PathJoin2(FPersistDir, 'meta.json');
end;

procedure TSession.EnsurePersistDir;
begin
  if FPersistDir = '' then
    Exit;
  MkdirAll(FPersistDir);
end;

procedure TSession.EnsureEventFile;
begin
  if (not FPersist) or (FPersistDir = '') then
    Exit;
  if FEventFile = nil then
    FEventFile := Open(EventsPath, [fmWrite, fmAppend, fmCreate]);
end;

procedure TSession.EnablePersist(const AHome, AWorkspaceKey: string);
begin
  if AWorkspaceKey <> '' then
    FWorkspaceKey := AWorkspaceKey
  else if FWorkspaceKey = '' then
    FWorkspaceKey := EncodeWorkspaceKey(FRoot);
  FPersistDir := SessionPersistPath(AHome, FWorkspaceKey, FId);
  FPersist := True;
  EnsurePersistDir;
end;

procedure TSession.DisablePersist;
begin
  FMu.Acquire;
  try
    try
      try
        if FPersist then
          FlushPersist;
      finally
        FPersist := False;
        FEventFile := nil;
        FSyncPending := 0;
      end;
    except
      on E: ESessionOpFailed do
        raise;
      on E: ECore do
        raise ESessionOpFailed.CreateEx(
          'SessionOpFailed: disable persist sync: ' + E.Message,
          'Check disk space, permissions, and CODE888_HOME path');
      on E: ENextPasError do
        raise ESessionOpFailed.CreateEx(
          'SessionOpFailed: disable persist sync: ' + E.Message,
          'Check disk space, permissions, and CODE888_HOME path');
      on E: TObject do
        raise ESessionOpFailed.CreateEx(
          'SessionOpFailed: disable persist sync foreign: ' + CurrentExceptionMessage,
          'Check disk space, permissions, and CODE888_HOME path');
    end;
  finally
    FMu.Release;
  end;
end;

procedure TSession.RequireWritable(const Op: string);
begin
  if FLife = slTerminated then
    raise ESessionOpFailed.CreateEx(
      'SessionOpFailed: ' + Op + ' on terminated session',
      'Create a new session or LoadSession resume; do not write terminated id');
  if FLife = slCompacting then
    raise ESessionOpFailed.CreateEx(
      'SessionOpFailed: ' + Op + ' during compact',
      'Wait for Compact to finish');
end;

function TSession.PersistEventLine(const Ev: TEvent): Int64;
var
  Bytes: TBytes;
  L: Integer;
  S: string;
begin
  Result := 0;
  if not FPersist then
    Exit;
  try
    S := EventToJSON(Ev) + #10;
    EnsureEventFile;
    if FEventFile = nil then
      Exit;
    L := Length(S);
    SetLength(Bytes, L);
    if L > 0 then
      Move(S[1], Bytes[0], L);
    if L > 0 then
      FEventFile.Write(Bytes[0], SizeUInt(L));
    Inc(FSyncPending);
    if FSyncPending >= EventSyncBatch then
    begin
      FEventFile.Sync;
      FSyncPending := 0;
    end;
    Result := L;
  except
    on E: ESessionOpFailed do
      raise;
    on E: ECore do
      raise ESessionOpFailed.CreateEx(
        'SessionOpFailed: append events.jsonl: ' + E.Message,
        'Check disk space, permissions, and CODE888_HOME path');
    on E: ENextPasError do
      raise ESessionOpFailed.CreateEx(
        'SessionOpFailed: append events.jsonl: ' + E.Message,
        'Check disk space, permissions, and CODE888_HOME path');
    on E: TObject do
      raise ESessionOpFailed.CreateEx(
        'SessionOpFailed: append events.jsonl foreign: ' + CurrentExceptionMessage,
        'Check disk space, permissions, and CODE888_HOME path');
  end;
end;

procedure TSession.FlushPersist;
begin
  if not FPersist then
    Exit;
  FMu.Acquire;
  try
    if FEventFile <> nil then
    begin
      if FSyncPending > 0 then
      begin
        FEventFile.Sync;
        FSyncPending := 0;
      end;
    end;
    SaveMeta;
  finally
    FMu.Release;
  end;
end;

procedure TSession.AppendMessage(const Msg: TMessage);
var
  N: Integer;
  T: string;
  I, L: Integer;
begin
  RequireWritable('AppendMessage');
  N := Length(FMessages);
  SetLength(FMessages, N + 1);
  FMessages[N] := CloneMessage(Msg);
  if (FTitle = '') and (Msg.Role = mrUser) and (Length(Msg.Parts) > 0) then
  begin
    T := '';
    for I := 0 to High(Msg.Parts) do
      if Msg.Parts[I].Kind = pkText then
      begin
        T := Msg.Parts[I].Text;
        Break;
      end;
    if T <> '' then
    begin
      L := Length(T);
      if L > 72 then
        T := Copy(T, 1, 72);
      FTitle := T;
    end;
  end;
  if FLife = slIdle then
    FLife := slActive;
end;

procedure TSession.AppendEvent(const Ev: TEvent);
var
  N: Integer;
  Written: Int64;
begin
  FMu.Acquire;
  try
    RequireWritable('AppendEvent');
    N := Length(FEvents);
    SetLength(FEvents, N + 1);
    FEvents[N] := Ev;
    Written := PersistEventLine(Ev);
    if (FPersist) and (Written > 0) then
    begin
      Inc(FLoadedLines);
      Inc(FLoadedSize, Written);
    end;
    if FPersist then
      SaveMeta;
    if FLife = slIdle then
      FLife := slActive;
  finally
    FMu.Release;
  end;
end;

procedure TSession.RecordMessage(const Msg: TMessage; const ASource: string);
var
  Src: string;
  Ev: TEvent;
begin
  RequireWritable('RecordMessage');
  if ASource = '' then
    Src := 'session'
  else
    Src := ASource;
  AppendMessage(Msg);
  Ev := MakeMessageAppendedEvent(NextId('ev'), NowTs, Src, Msg);
  AppendEvent(Ev);
end;

procedure TSession.SetTitleValue(const ATitle: string);
begin
  FMu.Acquire;
  try
    RequireWritable('set title');
    if FTitle = ATitle then
      Exit;
    FTitle := ATitle;
    if FPersist then
      SaveMeta;
  finally
    FMu.Release;
  end;
end;

procedure TSession.SetProjectId(const AProjectId: string);
begin
  FMu.Acquire;
  try
    if FProjectId = AProjectId then
      Exit;
    FProjectId := AProjectId;
    if FPersist then
      SaveMeta;
  finally
    FMu.Release;
  end;
end;

procedure TSession.RecordMoved(const AFromKey, ADstRoot: string; AWithChanges: Boolean);
var
  Ev: TEvent;
  B: IJsonBuilder;
begin
  RequireWritable('RecordMoved');
  B := JsonBuilder(160);
  B.BeginObject;
  B.Key('from_key'); B.Str(AFromKey);
  B.Key('to_key'); B.Str(FWorkspaceKey);
  B.Key('root'); B.Str(ADstRoot);
  if AWithChanges then
  begin
    B.Key('changes');
    B.Bool(True);
  end;
  B.EndObject;
  Ev := MakeEvent(NextId('ev'), NowTs, 'session', EK_SESSION_MOVED, B.ToString);
  AppendEvent(Ev);
end;

procedure TSession.SetHiddenValue(AHidden: Boolean);
begin
  FMu.Acquire;
  try
    if FHidden = AHidden then
      Exit;
    FHidden := AHidden;
    if FPersist then
      SaveMeta;
  finally
    FMu.Release;
  end;
end;

procedure TSession.RecordExecContext(const AProfile, AMode: string);
begin
  FMu.Acquire;
  try
    if (FSandboxProfile = AProfile) and (FSandboxMode = AMode) then
      Exit;
    FSandboxProfile := AProfile;
    FSandboxMode := AMode;
    if FPersist then
      SaveMeta;
  finally
    FMu.Release;
  end;
end;

{ B188: provider 记录（knife-7 RecordExecContext 同形：变化才落盘，
  平时早退；非持久会话静默；旧 meta 缺键读回 ''=未记录） }
procedure TSession.RecordProvider(const AName: string);
begin
  FMu.Acquire;
  try
    if FProviderName = AName then
      Exit;
    FProviderName := AName;
    if FPersist then
      SaveMeta;
  finally
    FMu.Release;
  end;
end;

procedure TSession.EmitWorkspaceChanged(const AOp, AWorktreeId: string);
var
  Ev: TEvent;
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('op'); B.Str(AOp);
  B.Key('worktree_id'); B.Str(AWorktreeId);
  B.EndObject;
  Ev := MakeEvent(NextId('ev'), NowTs, 'session', EK_WORKSPACE_CHANGED, B.ToString);
  try
    AppendEvent(Ev);
  except
    on E: ESessionOpFailed do
      ;
  end;
end;

function TSession.MessageCount: Integer;
begin
  Result := Length(FMessages);
end;

function TSession.EventCount: Integer;
begin
  Result := Length(FEvents);
end;

function TSession.GetMessage(Index: Integer): TMessage;
var
  N: Integer;
begin
  N := Length(FMessages);
  if (Index < 0) or (Index >= N) then
    raise ESessionOpFailed.CreateEx(
      'SessionOpFailed: GetMessage index ' + IntToStr(Index) +
      ' out of range (0..' + IntToStr(N - 1) + ')',
      'Check MessageCount before GetMessage; valid range 0..MessageCount-1');
  Result := CloneMessage(FMessages[Index]);
end;

function TSession.GetEvent(Index: Integer): TEvent;
var
  N: Integer;
begin
  N := Length(FEvents);
  if (Index < 0) or (Index >= N) then
    raise ESessionOpFailed.CreateEx(
      'SessionOpFailed: GetEvent index ' + IntToStr(Index) +
      ' out of range (0..' + IntToStr(N - 1) + ')',
      'Check EventCount before GetEvent; valid range 0..EventCount-1');
  Result := FEvents[Index];
end;

function TSession.SnapshotOf(const StateName: string): TSessionSnapshot;
begin
  Result.Id := FId;
  Result.Root := FRoot;
  Result.State := StateName;
  Result.Life := FLife;
  Result.BoundWorktreeId := FBoundWorktreeId;
  Result.Budget := FBudget;
  Result.MessageCount := Length(FMessages);
  Result.EventCount := Length(FEvents);
  Result.Messages := FMessages;
end;

function TSession.NextId(const Prefix: string): string;
begin
  Inc(FSeq);
  Result := Prefix + '-' + FId + '-' + IntToStr(FSeq);
end;

procedure TSession.InitBudget(ATokensLimit, AToolsLimit: Int64);
begin
  if (ATokensLimit < 0) or (AToolsLimit < 0) then
    raise EInvalidArgument.Create('InitBudget: negative limits rejected');
  FBudget := EmptySessionBudget;
  FBudget.TokensLimit := ATokensLimit;
  FBudget.ToolsLimit := AToolsLimit;
end;

function TSession.BudgetRemainingTokens: Int64;
begin
  Result := BudgetTokensRemainingOf(FBudget);
end;

function TSession.BudgetRemainingTools: Int64;
begin
  Result := BudgetToolsRemainingOf(FBudget);
end;

function TSession.BudgetIsExhausted: Boolean;
begin
  if (FBudget.TokensLimit > 0) and (BudgetRemainingTokens <= 0) then
    Exit(True);
  if (FBudget.ToolsLimit > 0) and (BudgetRemainingTools <= 0) then
    Exit(True);
  Result := False;
end;

procedure TSession.BudgetReserve(ATokens, ATools: Int64);
begin
  if (ATokens < 0) or (ATools < 0) then
    raise EInvalidArgument.Create('BudgetReserve: negative');
  CheckBudgetFit(FBudget, ATokens, ATools);
  Inc(FBudget.TokensReserved, ATokens);
  Inc(FBudget.ToolsReserved, ATools);
end;

procedure TSession.BudgetCommitReserved;
var
  Ev: TEvent;
  B: IJsonBuilder;
  Had: Boolean;
begin
  Had := (FBudget.TokensReserved > 0) or (FBudget.ToolsReserved > 0);
  Inc(FBudget.TokensUsed, FBudget.TokensReserved);
  Inc(FBudget.ToolsUsed, FBudget.ToolsReserved);
  FBudget.TokensReserved := 0;
  FBudget.ToolsReserved := 0;
  if Had and (FLife <> slTerminated) and (FLife <> slCompacting) then
  begin
    B := JsonBuilder(96);
    B.BeginObject;
    B.Key('tokens_used'); B.Int(FBudget.TokensUsed);
    B.Key('tools_used'); B.Int(FBudget.ToolsUsed);
    B.Key('tokens_remaining'); B.Int(BudgetRemainingTokens);
    B.Key('tools_remaining'); B.Int(BudgetRemainingTools);
    B.EndObject;
    Ev := MakeEvent(NextId('ev'), NowTs, 'session', EK_BUDGET_UPDATED, B.ToString);
    try
      AppendEvent(Ev);
    except
      on E: ESessionOpFailed do
        ;
    end;
  end;
end;

procedure TSession.BudgetAtomicRelease;
begin
  FBudget.TokensReserved := 0;
  FBudget.ToolsReserved := 0;
end;

procedure TSession.BudgetDeduct(ATokens, ATools: Int64);
begin
  if (ATokens < 0) or (ATools < 0) then
    raise EInvalidArgument.Create('BudgetDeduct: negative');
  CheckBudgetFit(FBudget, ATokens, ATools);
  Inc(FBudget.TokensUsed, ATokens);
  Inc(FBudget.ToolsUsed, ATools);
end;

procedure TSession.BindWorktree(const AWorktreeId: string);
begin
  RequireWritable('BindWorktree');
  if AWorktreeId = '' then
    raise EInvalidArgument.Create('BindWorktree: empty id');
  if Pos('"', AWorktreeId) > 0 then
    raise EInvalidArgument.Create('BindWorktree: id must not contain quote');
  if (FBoundWorktreeId <> '') and (FBoundWorktreeId <> AWorktreeId) then
    raise ESessionOpFailed.CreateEx(
      'SessionOpFailed: already bound to ' + FBoundWorktreeId,
      'UnbindWorktree first, then BindWorktree');
  FBoundWorktreeId := AWorktreeId;
  if FLife = slSuspended then
    FLife := slActive
  else if FLife = slIdle then
    FLife := slActive;
  EmitWorkspaceChanged('bind', AWorktreeId);
end;

procedure TSession.UnbindWorktree;
begin
  if FBoundWorktreeId = '' then
    Exit;
  if FLife = slTerminated then
    Exit;
  FBoundWorktreeId := '';
  if FLife = slActive then
    FLife := slSuspended;
  if FLife <> slCompacting then
    EmitWorkspaceChanged('unbind', '');
end;

procedure TSession.FoldKeepLast(AKeep: Integer);
var
  N, Start, J, K: Integer;
  KeptMsgs: array of TMessage;
begin
  N := Length(FMessages);
  if AKeep < 0 then
    AKeep := 0;
  if AKeep >= N then
    Exit;
  if AKeep = 0 then
  begin
    SetLength(FMessages, 0);
    Exit;
  end;
  Start := N - AKeep;
  SetLength(KeptMsgs, AKeep);
  K := 0;
  for J := Start to N - 1 do
  begin
    KeptMsgs[K] := CloneMessage(FMessages[J]);
    Inc(K);
  end;
  SetLength(FMessages, 0);
  FMessages := KeptMsgs;
end;

procedure TSession.FoldKeepFirst(AKeep: Integer);
var
  N: Integer;
  KeptMsgs: array of TMessage;
  I: Integer;
begin
  N := Length(FMessages);
  if AKeep < 0 then
    AKeep := 0;
  if AKeep >= N then
    Exit;
  SetLength(KeptMsgs, AKeep);
  for I := 0 to AKeep - 1 do
    KeptMsgs[I] := CloneMessage(FMessages[I]);
  SetLength(FMessages, 0);
  FMessages := KeptMsgs;
end;

function TSession.DropRolledBack(ACount: Integer; const ACheckpointId,
  ALabel: string; AFSRestored, AGitRestored: Boolean): Integer;
var
  N, Dropped: Integer;
  Ev: TEvent;
  B: IJsonBuilder;
begin
  RequireWritable('DropRolledBack');
  N := Length(FMessages);
  if ACount <= 0 then
    Exit(N);
  Dropped := ACount;
  if Dropped > N then
    Dropped := N;
  FoldKeepFirst(N - Dropped);
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('checkpoint_id'); B.Str(ACheckpointId);
  B.Key('label'); B.Str(ALabel);
  B.Key('drop_messages'); B.Int(Dropped);
  B.Key('kept'); B.Int(Length(FMessages));
  B.Key('fs_restored'); B.Bool(AFSRestored);
  B.Key('git_restored'); B.Bool(AGitRestored);
  B.EndObject;
  Ev := MakeEvent(NextId('ev'), NowTs, 'session',
    EK_CHECKPOINT_ROLLED_BACK, B.ToString);
  AppendEvent(Ev);
  Result := Length(FMessages);
end;

procedure TSession.Compact(AKeepLast: Integer);
var
  N, Start, I, K: Integer;
  Ev: TEvent;
  B: IJsonBuilder;
  NewMsgs: array of TMessage;
begin
  RequireWritable('Compact');
  if AKeepLast < 0 then
    raise EInvalidArgument.Create('Compact: negative keep');
  FLife := slCompacting;
  try
    N := Length(FMessages);
    if (AKeepLast = 0) or (N = 0) then
      SetLength(NewMsgs, 0)
    else
    begin
      if AKeepLast >= N then
        Start := 0
      else
        Start := N - AKeepLast;
      SetLength(NewMsgs, N - Start);
      K := 0;
      for I := Start to N - 1 do
      begin
        NewMsgs[K] := CloneMessage(FMessages[I]);
        Inc(K);
      end;
    end;
    SetLength(FMessages, 0);
    FMessages := NewMsgs;
    B := JsonBuilder(64);
    B.BeginObject;
    B.Key('kept'); B.Int(Length(FMessages));
    B.Key('dropped_hint'); B.Int(N - Length(FMessages));
    B.EndObject;
    Ev := MakeEvent(NextId('ev'), NowTs, 'session', EK_META_COMPACTED, B.ToString);
    FLife := slActive;
    AppendEvent(Ev);
  except
    FLife := slActive;
    raise;
  end;
end;

procedure TSession.Terminate;
var
  Ev: TEvent;
  B: IJsonBuilder;
  Prev: TSessionLife;
begin
  FMu.Acquire;
  try
    if FLife = slTerminated then
      Exit;
    Prev := FLife;
    if Prev = slCompacting then
      FLife := slActive;
    B := JsonBuilder(64);
    B.BeginObject;
    B.Key('state'); B.Str('Terminated');
    B.Key('reason'); B.Str('session_terminate');
    B.EndObject;
    Ev := MakeSessionStateEvent(NextId('ev'), NowTs, 'session', B.ToString);
    try
      AppendEvent(Ev);
    except
      on E: ESessionOpFailed do
        ;
    end;
    FLife := slTerminated;
    if FPersist then
      SaveMeta;
  finally
    FMu.Release;
  end;
end;

procedure TSession.ApplyLifeFromEvents;
var
  I: Integer;
  Ev: TEvent;
  Pay: string;
begin
  if Length(FMessages) = 0 then
    FLife := slIdle
  else
    FLife := slActive;
  for I := 0 to High(FEvents) do
  begin
    Ev := FEvents[I];
    if Ev.Kind <> EK_SESSION_STATE then
      Continue;
    Pay := string(Ev.Payload);
    if Pos('Terminated', Pay) > 0 then
      FLife := slTerminated;
  end;
end;

procedure TSession.ApplyBindFromEvents;
var
  I: Integer;
  Ev: TEvent;
  Doc: IJsonDocument;
  PayRoot: TJsonValue;
  Op, Wid: string;
begin
  FBoundWorktreeId := '';
  for I := 0 to High(FEvents) do
  begin
    Ev := FEvents[I];
    if Ev.Kind <> EK_WORKSPACE_CHANGED then
      Continue;
    Doc := JsonParse(string(Ev.Payload));
    if Doc.HasError then
      Continue;
    PayRoot := Doc.Root;
    if not PayRoot.IsObject then
      Continue;
    Op := string(PayRoot.ObjectGet('op').AsStr.ToString);
    Wid := string(PayRoot.ObjectGet('worktree_id').AsStr.ToString);
    if Op = 'bind' then
    begin
      FBoundWorktreeId := Wid;
      if (FLife <> slTerminated) and (FLife <> slCompacting) then
        FLife := slActive;
    end
    else if Op = 'unbind' then
    begin
      FBoundWorktreeId := '';
      if FLife <> slTerminated then
        FLife := slSuspended;
    end;
  end;
end;

function TSession.LoadEventsFromDisk: Integer;
var
  Lines: TStringArray;
  I, N, LineNo, Cap, StartIdx, EntryN: Integer;
  Ev: TEvent;
  Err: string;
  Sz: Int64;
  RD: IFile;
  P: string;
  WasShrunk: Boolean;
begin
  Result := 0;
  if (not FPersist) or (FPersistDir = '') then
    Exit;
  P := EventsPath;
  if not Exists(P) then
    Exit;
  RD := Open(P, [fmRead]);
  try
    Sz := RD.Size;
  finally
    RD := nil;
  end;
  if Sz = FLoadedSize then
    Exit;
  WasShrunk := Sz < FLoadedSize;
  Lines := ReadFileLines(P);
  if WasShrunk or (FLoadedLines > Length(Lines)) then
  begin
    SetLength(FEvents, 0);
    FLoadedLines := 0;
    FLoadedSize := 0;
  end;
  StartIdx := FLoadedLines;
  if StartIdx > High(Lines) then
  begin
    FLoadedLines := Length(Lines);
    FLoadedSize := Sz;
    Exit;
  end;
  N := Length(FEvents);
  EntryN := N;
  Cap := N;
  try
    for I := StartIdx to High(Lines) do
    begin
      LineNo := I + 1;
      if IsBlankEventLine(Lines[I]) then
        Continue;
      if not TryEventFromJSON(Lines[I], Ev, Err) then
        raise ESessionCorrupt.CreateAtLine(
          'SessionCorrupt: bad event JSON: ' + Err, LineNo);
      if N = Cap then
      begin
        if Cap = 0 then
          Cap := 8
        else
          Cap := Cap * 2;
        SetLength(FEvents, Cap);
      end;
      FEvents[N] := Ev;
      Inc(N);
      Inc(Result);
    end;
  except
    SetLength(FEvents, EntryN);
    raise;
  end;
  if Cap <> N then
    SetLength(FEvents, N);
  FLoadedLines := Length(Lines);
  FLoadedSize := Sz;
  if FSeq < Length(FEvents) then
    FSeq := Length(FEvents);
end;

procedure TSession.RebuildMessagesFromEvents;
var
  I, N, Keep, Dropped: Integer;
  Ev: TEvent;
  M: TMessage;
  Err: string;
  Doc: IJsonDocument;
  PayRoot: TJsonValue;
begin
  SetLength(FMessages, 0);
  N := 0;
  for I := 0 to High(FEvents) do
  begin
    Ev := FEvents[I];
    if Ev.Kind = EK_MESSAGE_APPENDED then
    begin
      if not TryMessageFromJSON(string(Ev.Payload), M, Err) then
        raise ESessionCorrupt.Create('SessionCorrupt: message payload: ' + Err);
      SetLength(FMessages, N + 1);
      FMessages[N] := CloneMessage(M);
      Inc(N);
    end
    else if (Ev.Kind = EK_META_COMPACTED) or
      (Ev.Kind = EK_CHECKPOINT_ROLLED_BACK) then
    begin
      { compact 按 kept 留后缀；回滚按 drop_messages 丢尾部（留前缀）。
        双键并存：旧 marker 仅 kept 仍可读（回滚恒双写）。 }
      Keep := 0;
      Dropped := 0;
      Doc := JsonParse(string(Ev.Payload));
      if not Doc.HasError then
      begin
        PayRoot := Doc.Root;
        if PayRoot.IsObject then
        begin
          if PayRoot.ObjectHas('kept') then
            Keep := Integer(PayRoot.ObjectGet('kept').AsInt);
          if PayRoot.ObjectHas('drop_messages') then
            Dropped := Integer(PayRoot.ObjectGet('drop_messages').AsInt);
        end;
      end;
      if Ev.Kind = EK_CHECKPOINT_ROLLED_BACK then
      begin
        if Dropped < 0 then
          Dropped := 0;
        if Dropped > N then
          Dropped := N;
        FoldKeepFirst(N - Dropped);
      end
      else
        FoldKeepLast(Keep);
      N := Length(FMessages);
    end;
  end;
end;

procedure TSession.SaveMeta;
var
  M: TSessionMeta;
begin
  if not FPersist then
    Exit;
  FMu.Acquire;
  try
    EnsurePersistDir;
    M.Id := FId;
    M.WorkspaceKey := FWorkspaceKey;
    M.Root := FRoot;
    M.Title := FTitle;
    M.EventCount := Length(FEvents);
    M.MessageCount := Length(FMessages);
    M.UpdatedAt := NowTs;
    M.Hidden := FHidden;
    M.BoundWorktreeId := FBoundWorktreeId;
    M.SandboxProfile := FSandboxProfile;
    M.SandboxMode := FSandboxMode;
    M.ProviderName := FProviderName;
    M.ParentSessionId := FParentSessionId;
    M.ProjectId := FProjectId;
    try
      { K1 原子化：WriteAtomic 经临时文件 + rename，崩溃不断半写；
        与 worktree.store S25 / runtimeport.cells 同范式 }
      WriteAtomic(MetaPath, StringToUTF8Bytes(MetaToJSON(M)), PermDefault);
    except
      on E: ECore do
        raise ESessionOpFailed.CreateEx(
          'SessionOpFailed: save meta.json: ' + E.Message,
          'Check disk permissions under session directory');
      on E: ENextPasError do
        raise ESessionOpFailed.CreateEx(
          'SessionOpFailed: save meta.json: ' + E.Message,
          'Check disk permissions under session directory');
    end;
  finally
    FMu.Release;
  end;
end;

function ViewToStr(const V: TStringView): string;
begin
  Result := V.ToString;
end;

function MetaToJSON(const M: TSessionMeta): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('id'); B.Str(M.Id);
  B.Key('workspace_key'); B.Str(M.WorkspaceKey);
  B.Key('root'); B.Str(M.Root);
  B.Key('title'); B.Str(M.Title);
  B.Key('event_count'); B.Int(M.EventCount);
  B.Key('message_count'); B.Int(M.MessageCount);
  B.Key('updated_at'); B.Str(M.UpdatedAt);
  B.Key('hidden'); B.Bool(M.Hidden);
  B.Key('bound_worktree_id'); B.Str(M.BoundWorktreeId);
  B.Key('sandbox_profile'); B.Str(M.SandboxProfile);
  B.Key('sandbox_mode'); B.Str(M.SandboxMode);
  B.Key('provider_name'); B.Str(M.ProviderName);
  B.Key('parent_session_id'); B.Str(M.ParentSessionId);
  B.Key('project_id'); B.Str(M.ProjectId);
  B.EndObject;
  Result := B.ToString;
end;

function TryMetaFromJSON(const Json: string; out M: TSessionMeta; out Err: string): Boolean;
var
  Doc: IJsonDocument;
  Root: TJsonValue;
begin
  M.Id := '';
  M.WorkspaceKey := '';
  M.Root := '';
  M.Title := '';
  M.EventCount := 0;
  M.MessageCount := 0;
  M.UpdatedAt := '';
  M.Hidden := False;
  M.BoundWorktreeId := '';
  M.ParentSessionId := '';
  M.ProjectId := '';
  Doc := JsonParse(Json);
  if Doc.HasError then
  begin
    Err := 'meta json parse error';
    Exit(False);
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    Err := 'meta root not object';
    Exit(False);
  end;
  M.Id := ViewToStr(Root.ObjectGet('id').AsStr);
  M.WorkspaceKey := ViewToStr(Root.ObjectGet('workspace_key').AsStr);
  M.Root := ViewToStr(Root.ObjectGet('root').AsStr);
  M.Title := ViewToStr(Root.ObjectGet('title').AsStr);
  M.EventCount := Integer(Root.ObjectGet('event_count').AsInt);
  M.MessageCount := Integer(Root.ObjectGet('message_count').AsInt);
  M.UpdatedAt := ViewToStr(Root.ObjectGet('updated_at').AsStr);
  if Root.ObjectHas('hidden') then
    M.Hidden := Root.ObjectGet('hidden').AsBool
  else
    M.Hidden := False;
  if Root.ObjectHas('bound_worktree_id') then
    M.BoundWorktreeId := ViewToStr(Root.ObjectGet('bound_worktree_id').AsStr)
  else
    M.BoundWorktreeId := '';
  if Root.ObjectHas('sandbox_profile') then
    M.SandboxProfile := ViewToStr(Root.ObjectGet('sandbox_profile').AsStr)
  else
    M.SandboxProfile := '';
  if Root.ObjectHas('sandbox_mode') then
    M.SandboxMode := ViewToStr(Root.ObjectGet('sandbox_mode').AsStr)
  else
    M.SandboxMode := '';
  if Root.ObjectHas('provider_name') then
    M.ProviderName := ViewToStr(Root.ObjectGet('provider_name').AsStr)
  else
    M.ProviderName := '';
  if Root.ObjectHas('parent_session_id') then
    M.ParentSessionId := ViewToStr(Root.ObjectGet('parent_session_id').AsStr)
  else
    M.ParentSessionId := '';
  if Root.ObjectHas('project_id') then
    M.ProjectId := ViewToStr(Root.ObjectGet('project_id').AsStr)
  else
    M.ProjectId := '';
  Err := '';
  Result := True;
end;

procedure SortSessionsByUpdatedDesc(var Arr: TSessionMetaArray);
var
  N, I: Integer;
  Idx: array of Integer;
  TmpArr: TSessionMetaArray;
  procedure QuickSortIdx(L, R: Integer);
  var
    Lo, Hi: Integer;
    Pivot: string;
    Swp: Integer;
  begin
    Lo := L;
    Hi := R;
    Pivot := Arr[Idx[(L + R) div 2]].UpdatedAt;
    repeat
      while Arr[Idx[Lo]].UpdatedAt > Pivot do
        Inc(Lo);
      while Arr[Idx[Hi]].UpdatedAt < Pivot do
        Dec(Hi);
      if Lo <= Hi then
      begin
        Swp := Idx[Lo];
        Idx[Lo] := Idx[Hi];
        Idx[Hi] := Swp;
        Inc(Lo);
        Dec(Hi);
      end;
    until Lo > Hi;
    if L < Hi then
      QuickSortIdx(L, Hi);
    if Lo < R then
      QuickSortIdx(Lo, R);
  end;
begin
  N := System.Length(Arr);
  if N < 2 then
    Exit;
  SetLength(Idx, N);
  for I := 0 to N - 1 do
    Idx[I] := I;
  QuickSortIdx(0, N - 1);
  SetLength(TmpArr, N);
  for I := 0 to N - 1 do
    TmpArr[I] := Arr[Idx[I]];
  Arr := TmpArr;
end;

function LoadSession(const AHome, AWorkspaceKey, ASessionId: string): TSession;
var
  Dir, MetaP, EventsP, MetaText, Err: string;
  Loaded: TSession;
  Meta: TSessionMeta;
begin
  RequireValidSessionId(ASessionId, 'LoadSession');
  Dir := SessionPersistPath(AHome, AWorkspaceKey, ASessionId);
  MetaP := PathJoin2(Dir, 'meta.json');
  EventsP := PathJoin2(Dir, 'events.jsonl');
  if not Exists(Dir) then
    raise ESessionNotFound.Create('SessionNotFound: ' + ASessionId);
  if (not Exists(MetaP)) and (not Exists(EventsP)) then
    raise ESessionNotFound.Create('SessionNotFound: no meta/events for ' + ASessionId);
  Loaded := TSession.Create(ASessionId, '');
  Meta := Default(TSessionMeta);
  try
    Loaded.FWorkspaceKey := AWorkspaceKey;
    Loaded.EnablePersist(AHome, AWorkspaceKey);
    if Exists(MetaP) then
    begin
      MetaText := ReadFileText(MetaP);
      if TryMetaFromJSON(MetaText, Meta, Err) then
      begin
        Loaded.FRoot := Meta.Root;
        Loaded.FTitle := Meta.Title;
        Loaded.FProjectId := Meta.ProjectId;
        Loaded.FHidden := Meta.Hidden;
        if Meta.WorkspaceKey <> '' then
          Loaded.FWorkspaceKey := Meta.WorkspaceKey;
      end;
    end;
    SetLength(Loaded.FEvents, 0);
    Loaded.LoadEventsFromDisk;
    Loaded.FSeq := Length(Loaded.FEvents);
    Loaded.RebuildMessagesFromEvents;
    Loaded.ApplyLifeFromEvents;
    Loaded.ApplyBindFromEvents;
    if (Loaded.FBoundWorktreeId = '') and (Meta.BoundWorktreeId <> '') then
      Loaded.FBoundWorktreeId := Meta.BoundWorktreeId;
    Loaded.FSandboxProfile := Meta.SandboxProfile;
    Loaded.FSandboxMode := Meta.SandboxMode;
    Loaded.FProviderName := Meta.ProviderName;
    Loaded.FParentSessionId := Meta.ParentSessionId;
  except
    Loaded.Free;
    raise;
  end;
  Result := Loaded;
end;

function ListSessions(const AHome, AWorkspaceKey: string; AIncludeHidden: Boolean): TSessionMetaArray;
var
  Base: string;
  Entries: TDirEntryArray;
  I, N: Integer;
  Child, MetaP, MetaText, Err: string;
  M: TSessionMeta;
begin
  Result := nil;
  Base := PathJoin([AHome, 'sessions', AWorkspaceKey]);
  if not IsDir(Base) then
    Exit;
  Entries := ReadDir(Base);
  N := 0;
  for I := 0 to High(Entries) do
  begin
    if not Entries[I].IsDir then
      Continue;
    if (Entries[I].Name = '.') or (Entries[I].Name = '..') then
      Continue;
    Child := PathJoin2(Base, Entries[I].Name);
    MetaP := PathJoin2(Child, 'meta.json');
    M.Id := Entries[I].Name;
    M.WorkspaceKey := AWorkspaceKey;
    M.Root := '';
    M.Title := '';
    M.EventCount := 0;
    M.MessageCount := 0;
    M.UpdatedAt := '';
    M.Hidden := False;
    if Exists(MetaP) then
    begin
      MetaText := ReadFileText(MetaP);
      if TryMetaFromJSON(MetaText, M, Err) then
      begin
        if M.Id = '' then
          M.Id := Entries[I].Name;
        if M.WorkspaceKey = '' then
          M.WorkspaceKey := AWorkspaceKey;
      end
      else
        M.Id := Entries[I].Name;
    end;
    if (not AIncludeHidden) and M.Hidden then
      Continue;
    SetLength(Result, N + 1);
    Result[N] := M;
    Inc(N);
  end;
  if N > 1 then
    SortSessionsByUpdatedDesc(Result);
end;

function ListSessionsRecent(const AHome, AWorkspaceKey: string; ALimit: Integer; AIncludeHidden: Boolean): TSessionMetaArray;
var
  All: TSessionMetaArray;
  N, I: Integer;
begin
  All := ListSessions(AHome, AWorkspaceKey, AIncludeHidden);
  if (ALimit <= 0) or (ALimit >= Length(All)) then
    Exit(All);
  N := ALimit;
  SetLength(Result, N);
  for I := 0 to N - 1 do
    Result[I] := All[I];
end;

function FindRecentSessionId(const AHome, AWorkspaceKey: string): string;
var
  List: TSessionMetaArray;
begin
  List := ListSessionsRecent(AHome, AWorkspaceKey, 1);
  if Length(List) = 0 then
    Result := ''
  else
    Result := List[0].Id;
end;

function LoadSessionById(const AHome, ASessionId: string): TSession;
var
  Root: string;
  Entries: TDirEntryArray;
  I: Integer;
  Candidate, MetaP, MetaText, Err: string;
  BestWKey, BestUpdated: string;
  M: TSessionMeta;
  Found: Boolean;
begin
  RequireValidSessionId(ASessionId, 'LoadSessionById');
  Root := PathJoin2(AHome, 'sessions');
  if not IsDir(Root) then
    raise ESessionNotFound.Create('SessionNotFound: ' + ASessionId);
  BestWKey := '';
  BestUpdated := '';
  Found := False;
  Entries := ReadDir(Root);
  for I := 0 to High(Entries) do
  begin
    if not Entries[I].IsDir then
      Continue;
    if (Entries[I].Name = '.') or (Entries[I].Name = '..') then
      Continue;
    Candidate := PathJoin([AHome, 'sessions', Entries[I].Name, ASessionId]);
    if not IsDir(Candidate) then
      Continue;
    Found := True;
    MetaP := PathJoin2(Candidate, 'meta.json');
    M.UpdatedAt := '';
    if Exists(MetaP) then
    begin
      MetaText := ReadFileText(MetaP);
      if not TryMetaFromJSON(MetaText, M, Err) then
        M.UpdatedAt := '';
    end;
    if (BestWKey = '') or (M.UpdatedAt > BestUpdated) then
    begin
      BestWKey := Entries[I].Name;
      BestUpdated := M.UpdatedAt;
    end;
  end;
  if not Found then
    raise ESessionNotFound.Create('SessionNotFound: ' + ASessionId);
  Result := LoadSession(AHome, BestWKey, ASessionId);
end;

function ForkSession(const AHome, ASourceId, ABeforeMessageId: string): TSession;
var
  Src: TSession;
  Lines: TStringArray;
  I, Keep: Integer;
  Ev: TEvent;
  Err: string;
  Doc: IJsonDocument;
  Body: string;
  EventsP: string;
  NewId: string;
  Forked: TSession;
begin
  Src := LoadSessionById(AHome, ASourceId);
  try
    EventsP := PathJoin2(SessionPersistPath(AHome, Src.WorkspaceKey, ASourceId), 'events.jsonl');
    if not Exists(EventsP) then
      raise ESessionOpFailed.Create('SessionOpFailed: fork source ' + ASourceId + ' has no events');
    try
      Lines := ReadFileLines(EventsP);
    except
      on E: ECore do
        raise ESessionOpFailed.Create('SessionOpFailed: fork read: ' + E.Message);
      on E: ENextPasError do
        raise ESessionOpFailed.Create('SessionOpFailed: fork read: ' + E.Message);
    end;
    Keep := 0;
    for I := 0 to High(Lines) do
    begin
      if Trim(Lines[I]) = '' then
        Continue;
      if not TryEventFromJSON(Lines[I], Ev, Err) then
        raise ESessionCorrupt.CreateAtLine('SessionCorrupt: bad event JSON: ' + Err, I + 1);
      if Ev.Kind = EK_MESSAGE_APPENDED then
      begin
        Doc := JsonParse(string(Ev.Payload));
        if (not Doc.HasError) and (Doc.Root.ObjectGet('id').AsStr.ToString = ABeforeMessageId) then
          Keep := I + 1;
      end;
    end;
    if Keep = 0 then
      raise ESessionOpFailed.Create('SessionOpFailed: fork point ' + ABeforeMessageId + ' not found in ' + ASourceId);
    Body := '';
    for I := 0 to Keep - 1 do
      Body := Body + Trim(Lines[I]) + #10;
    NewId := NewSessionId;
    Forked := TSession.Create(NewId, Src.Root);
    Forked.EnablePersist(AHome, Src.WorkspaceKey);
    try
      { K1 原子化：fork 全量拷贝同样经 WriteAtomic，半写不污染目标会话 }
      WriteAtomic(PathJoin2(Forked.PersistDir, 'events.jsonl'),
        StringToUTF8Bytes(Body), PermDefault);
      Forked.SaveMeta;
    finally
      Forked.Free;
    end;
    Result := LoadSessionById(AHome, NewId);
    Result.ParentSessionId := ASourceId;
    Result.Title := Src.Title + ' (fork)';
    Result.SaveMeta;
  finally
    Src.Free;
  end;
end;

function CreatePersistedSession(const AHome, ARoot, AId: string): TSession;
begin
  RequireValidSessionId(AId, 'CreatePersistedSession');
  Result := TSession.Create(AId, ARoot);
  Result.EnablePersist(AHome, EncodeWorkspaceKey(ARoot));
  Result.SaveMeta;
end;

function SessionExists(const AHome, AWorkspaceKey, ASessionId: string): Boolean;
var
  Dir, MetaP, EventsP: string;
begin
  if (ASessionId = '') or (AWorkspaceKey = '') then
    Exit(False);
  Dir := SessionPersistPath(AHome, AWorkspaceKey, ASessionId);
  if not IsDir(Dir) then
    Exit(False);
  MetaP := PathJoin2(Dir, 'meta.json');
  EventsP := PathJoin2(Dir, 'events.jsonl');
  Result := Exists(MetaP) or Exists(EventsP);
end;

function OpenOrCreateSession(const AHome, ARoot, ASessionId: string): TSession;
var
  WKey: string;
  Id: string;
begin
  Id := ASessionId;
  if Id = '' then
    Id := NewSessionId
  else
    RequireValidSessionId(Id, 'OpenOrCreateSession');
  WKey := EncodeWorkspaceKey(ARoot);
  if SessionExists(AHome, WKey, Id) then
    Result := LoadSession(AHome, WKey, Id)
  else
    Result := CreatePersistedSession(AHome, ARoot, Id);
end;

function NewSessionId: string;
var
  Ts: string;
  Tick: UInt64;
begin
  Ts := FormatDateTime('%Y%m%dT%H%M%S', DateTimeNow);
  Tick := GetTickCount64 mod 1000000;
  Result := 's-' + Ts + '-' + IntToStr(Tick);
end;

function TryPeekSessionMeta(const AHome, AWorkspaceKey, ASessionId: string; out M: TSessionMeta; out Err: string): Boolean;
var
  MetaP, MetaText: string;
begin
  M.Id := '';
  M.WorkspaceKey := '';
  M.Root := '';
  M.Title := '';
  M.EventCount := 0;
  M.MessageCount := 0;
  M.UpdatedAt := '';
  M.Hidden := False;
  Err := '';
  if not IsValidSessionId(ASessionId) then
  begin
    Err := 'invalid session id';
    Exit(False);
  end;
  MetaP := PathJoin2(SessionPersistPath(AHome, AWorkspaceKey, ASessionId), 'meta.json');
  if not Exists(MetaP) then
  begin
    Err := 'meta.json missing';
    Exit(False);
  end;
  MetaText := ReadFileText(MetaP);
  if not TryMetaFromJSON(MetaText, M, Err) then
    Exit(False);
  if M.Id = '' then
    M.Id := ASessionId;
  if M.WorkspaceKey = '' then
    M.WorkspaceKey := AWorkspaceKey;
  Result := True;
end;

function DeleteSession(const AHome, AWorkspaceKey, ASessionId: string): Boolean;
var
  Dir: string;
begin
  Result := False;
  if not IsValidSessionId(ASessionId) then
    Exit;
  if AWorkspaceKey = '' then
    Exit;
  Dir := SessionPersistPath(AHome, AWorkspaceKey, ASessionId);
  if not IsDir(Dir) then
    Exit;
  try
    RemoveAll(Dir);
  except
    on E: ECore do
      Exit(False);
    on E: ENextPasError do
      Exit(False);
  end;
  Result := not IsDir(Dir);
end;

function RenameSession(const AHome, AWorkspaceKey, ASessionId, ANewTitle: string): Boolean;
var
  M: TSessionMeta;
  Err: string;
begin
  Result := False;
  if (ANewTitle = '') or (AWorkspaceKey = '') then
    Exit;
  if not IsValidSessionId(ASessionId) then
    Exit;
  if not TryPeekSessionMeta(AHome, AWorkspaceKey, ASessionId, M, Err) then
    Exit;
  if M.Title = ANewTitle then
    Exit(True);
  M.Title := ANewTitle;
  try
    { K1 原子化：重命名改标题同样经 WriteAtomic，与 SaveMeta 同保证 }
    WriteAtomic(PathJoin2(SessionPersistPath(AHome, AWorkspaceKey, ASessionId), 'meta.json'),
      StringToUTF8Bytes(MetaToJSON(M)), PermDefault);
  except
    on E: ECore do
      Exit(False);
    on E: ENextPasError do
      Exit(False);
  end;
  Result := True;
end;

function CountEventLinesOnDisk(const AHome, AWorkspaceKey, ASessionId: string): Integer;
var
  Path: string;
  Lines: TStringArray;
  I: Integer;
begin
  Result := 0;
  if not IsValidSessionId(ASessionId) then
    Exit;
  Path := PathJoin2(SessionPersistPath(AHome, AWorkspaceKey, ASessionId), 'events.jsonl');
  if not Exists(Path) then
    Exit;
  Lines := ReadFileLines(Path);
  for I := 0 to High(Lines) do
    if Trim(Lines[I]) <> '' then
      Inc(Result);
end;

function DiskHasMoreEvents(const AHome, AWorkspaceKey, ASessionId: string; ALoaded: Integer): Boolean;
var
  MetaP, MetaText, Err: string;
  M: TSessionMeta;
begin
  Result := False;
  if not IsValidSessionId(ASessionId) then
    Exit;
  MetaP := PathJoin2(SessionPersistPath(AHome, AWorkspaceKey, ASessionId), 'meta.json');
  if Exists(MetaP) then
  begin
    MetaText := ReadFileText(MetaP);
    if TryMetaFromJSON(MetaText, M, Err) then
    begin
      Result := M.EventCount > ALoaded;
      Exit;
    end;
  end;
  Result := CountEventLinesOnDisk(AHome, AWorkspaceKey, ASessionId) > ALoaded;
end;

end.
