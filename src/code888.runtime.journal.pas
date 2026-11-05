unit code888.runtime.journal;
{**
 * T-32 运行层意图日志（turn 级崩溃续跑）。
 *
 * 与 `events.jsonl` 分职：事件轨记会话内容（真源），本单元只记「运行意图」
 * ——turn 已准入、尚未收尾。进程被 kill -9 后，未收尾的 intent 即为可恢复
 * 线索；恢复动作只在用户显式确认下执行（默认只提示，不自动重放）。
 *
 * 形状：会话目录下 `.run/journal.jsonl`，追加式 JSONL，一行一条：
 *   turn_intent / turn_done / turn_failed / turn_abandoned / turn_resumed
 * 幂等键：`Fnv1a64HexStr(session + #10 + turn + #10 + prompt)`；同一 turn 的
 * `turn_resumed` 只允许落一条（ClaimResume 先扫描再追加）。
 *
 * 耐久口径：每行一次 Write（进程崩溃 kill -9 后仍在页缓存内，可被恢复扫描
 * 读到）；每 `kRunJournalSyncEvery` 条合并一次 Sync（掉电兜底）。journal 是
 * 恢复提示，不是账本——终态缺失只会让 turn 显示为未完成，由用户选择。
 *
 * 旧会话没有该文件 = 无未完成工作（扫描零副作用）。文件惰性创建：首个
 * intent 落盘时才建目录/文件；旧档零迁移。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.sync,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  nextpas.core.text.conv,
  nextpas.core.checksum.fnv64,
  nextpas.core.time;

const
  kRunJournalDir = '.run';
  kRunJournalFileName = 'journal.jsonl';
  kRunJournalVersion = 1;
  { 每 32 条合并一次 fsync；intent 的 Write 已足以跨进程崩溃恢复。 }
  kRunJournalSyncEvery = 32;
  { prompt 落盘上限：超出截断并置 prompt_cut，resume 拒绝截断项（诚实不猜）。 }
  kRunJournalPromptMax = 65536;
  { 门测/演练钩子：intent 落盘后休眠 N ms（0=关；生产默认不设）。 }
  kRunJournalHoldEnv = 'CODE888_RUN_JOURNAL_HOLD_MS';
  { R911：确定性崩溃注入探针（默认关；两项同时设置才生效）。
    CODE888_CRASH_STAGE = 目标阶段名；CODE888_CRASH_READY_FILE = 就绪文件。
    到达该阶段时写就绪文件并停住，外部见文件即可 SIGKILL；删除就绪文件
    即放行（有上限兜底，避免遗留进程永久挂住）。生产不设 env ⇒ 立即返回。 }
  kCrashProbeStageEnv = 'CODE888_CRASH_STAGE';
  kCrashProbeReadyEnv = 'CODE888_CRASH_READY_FILE';
  kCrashProbeMaxWaitMs = 30000;

  kRunJournalKindIntent = 'turn_intent';
  kRunJournalKindDone = 'turn_done';
  kRunJournalKindFailed = 'turn_failed';
  kRunJournalKindAbandoned = 'turn_abandoned';
  kRunJournalKindResumed = 'turn_resumed';

type
  { 未收尾 turn（扫描结果）。Latest = 其 intent 是 journal 最后一条记录；
    非 Latest 说明会话在崩溃后继续推进过，续跑须先 rewind。 }
  TRunJournalUnfinished = record
    Turn: string;
    Key: string;
    Prompt: string;
    Messages: Integer;
    Seq: Int64;
    PromptCut: Boolean;
    Latest: Boolean;
  end;

  TRunJournalUnfinishedArray = array of TRunJournalUnfinished;

  { 单会话运行意图日志。线程内互斥 + 文件排他锁（跨进程串行化 seq/claim）。 }
  TRunJournal = class
  private
    FSessionId: string;
    FPersistDir: string;
    FDir: string;
    FPath: string;
    FMu: INativeMutex;
    FFile: IFile;
    FPrepared: Boolean;
    FLoaded: Boolean;
    FLoadedSize: Int64;
    FSeq: Int64;
    FSinceSync: Integer;
    FLastTerminalId: string;
    function EnsureFileLocked: Boolean;
    procedure CloseLocked;
    function CurrentMaxSeqLocked: Int64;
    function AppendLocked(const AKind, ATurn, AKey, APrompt, AState: string;
      AMessages: Integer; APromptCut: Boolean): Boolean;
    procedure LockFile;
    procedure UnlockFile;
  public
    constructor Create(const ASessionId, APersistDir: string);
    destructor Destroy; override;
    { 落一条 turn_intent；失败返回 False 且 ATurnId=''（journal 永不挡 turn）。 }
    function BeginTurn(const APrompt: string; AMessages: Integer;
      out ATurnId: string): Boolean;
    { 终态：AErr='' → turn_done，否则 turn_failed。按 turn id 幂等。 }
    procedure FinishTurn(const ATurnId, AErr: string);
    { 显式放弃：仅未收尾 turn 可落；二次调用 False（零重复事件）。 }
    function Abandon(const ATurnId: string): Boolean;
    { 显式续跑认领：落 turn_resumed（同 key 只一次）；返回原 intent 键。 }
    function ClaimResume(const ATurnId: string; out AKey: string): Boolean;
    function ScanUnfinished: TRunJournalUnfinishedArray;
    { 立即落盘（claim 后交给子进程续跑前调用）。 }
    procedure Flush;
    property Path: string read FPath;
  end;

{ 会话目录 → journal 路径；PersistDir 空返回 ''。 }
function RunJournalPath(const APersistDir: string): string;
{ 幂等键（单源）：session + #10 + turn + #10 + prompt。 }
function RunJournalKeyOf(const ASessionId, ATurnId,
  APrompt: string): string;
{ 与 workflow journal 同语义：kind + #10 + value 的 fnv64 十六进制。 }
function RunJournalHashOf(const AKind, AValue: string): string;
{ 文件内最大 seq（坏行跳过；无文件=0）。 }
function RunJournalMaxSeq(const APath: string): Int64;
{ R911：确定性崩溃注入探针。AStage 与 env CODE888_CRASH_STAGE 一致时，写
  CODE888_CRASH_READY_FILE（内容=阶段名）并等文件消失（最多
  kCrashProbeMaxWaitMs）；env 未设 / 阶段不符 = 立即返回零开销。
  只用于演练与门测：正常路径不会写任何文件，也不改变 turn 状态。 }
procedure RunJournalCrashProbe(const AStage: string);
{ 只读扫描（CLI `-c` 提示 / `session recover` 列表）；无文件即空。 }
function RunJournalScan(const ASessionId, APersistDir: string)
  : TRunJournalUnfinishedArray;

{ R910：完整性审计（只读，不修）。RunJournalScan 对坏行/哈希失效一律静默
  跳过——恢复列表需要 fail-soft，但完整性体检必须把它们报出来。 }
type
  TRunJournalAudit = record
    Exists: Boolean;
    Lines: Integer;
    Valid: Integer;
    BadJson: Integer;
    BadHash: Integer;
    BadVersion: Integer;
    BadSeq: Integer;
    ForeignSession: Integer;
    Unfinished: Integer;
  end;

function RunJournalAudit(const ASessionId, APersistDir: string;
  out AAudit: TRunJournalAudit): Boolean;

implementation

function RunJournalPath(const APersistDir: string): string;
begin
  if APersistDir = '' then
    Exit('');
  Result := PathJoin2(PathJoin2(APersistDir, kRunJournalDir),
    kRunJournalFileName);
end;

function RunJournalKeyOf(const ASessionId, ATurnId,
  APrompt: string): string;
begin
  Result := Fnv1a64HexStr(ASessionId + #10 + ATurnId + #10 + APrompt);
end;

function RunJournalHashOf(const AKind, AValue: string): string;
begin
  Result := Fnv1a64HexStr(AKind + #10 + AValue);
end;

function JsonFieldStr(const ARoot: TJsonValue; const AKey: string): string;
var
  V: TJsonValue;
begin
  Result := '';
  V := ARoot.Get(AKey);
  if V.IsValid and V.IsStr then
    Result := V.AsStr.ToString;
end;

function JsonFieldInt(const ARoot: TJsonValue; const AKey: string): Int64;
var
  V: TJsonValue;
begin
  Result := 0;
  V := ARoot.Get(AKey);
  if V.IsValid then
    Result := V.AsInt;
end;

function JsonFieldBool(const ARoot: TJsonValue; const AKey: string): Boolean;
var
  V: TJsonValue;
begin
  Result := False;
  V := ARoot.Get(AKey);
  if V.IsValid and V.IsBool then
    Result := V.AsBool;
end;

type
  TScanEntry = record
    Turn: string;
    Key: string;
    Prompt: string;
    Messages: Integer;
    Seq: Int64;
    PromptCut: Boolean;
    Retired: Boolean;
  end;

procedure RunJournalCrashProbe(const AStage: string);
var
  Want, Ready, Waited: string;
  N: Integer;
begin
  Want := Trim(GetEnv(kCrashProbeStageEnv));
  if (Want = '') or (Want <> AStage) then
    Exit;
  Ready := Trim(GetEnv(kCrashProbeReadyEnv));
  if Ready = '' then
    Exit;
  try
    WriteFileText(Ready, AStage);
  except
    on E: TObject do
      Exit;
  end;
  { 外部见就绪文件即可 SIGKILL；若选择放行，删除文件后进程继续。
    上限兜底：无外部动作时 30s 后自动继续，绝不永久挂住。 }
  N := 0;
  while (N < kCrashProbeMaxWaitMs) and Exists(Ready) do
  begin
    MsSleep(10);
    Inc(N, 10);
  end;
end;

function RunJournalMaxSeq(const APath: string): Int64;
var
  Text, Line: string;
  I, P: Integer;
  Doc: IJsonDocument;
  V: TJsonValue;
  Seq: Int64;
begin
  Result := 0;
  if (APath = '') or (not FileExists(APath)) then
    Exit;
  try
    Text := ReadFileText(APath);
  except
    Exit;
  end;
  I := 1;
  while I <= Length(Text) do
  begin
    P := I;
    while (P <= Length(Text)) and (Text[P] <> #10) do
      Inc(P);
    Line := Trim(Copy(Text, I, P - I));
    I := P + 1;
    if Line = '' then
      Continue;
    Doc := JsonParse(Line);
    if Doc.HasError then
      Continue;
    V := Doc.Root.Get('seq');
    if V.IsValid then
    begin
      Seq := V.AsInt;
      if Seq > Result then
        Result := Seq;
    end;
  end;
end;

function RunJournalScan(const ASessionId, APersistDir: string)
  : TRunJournalUnfinishedArray;
var
  Path, Text, Line, Kind, Turn, Session, Hash, ExpHash, State: string;
  I, N, K: Integer;
  Entries: array of TScanEntry;
  Doc: IJsonDocument;
  Root: TJsonValue;
  MaxSeq, Seq, Messages: Int64;
  Cut: Boolean;
  P: Integer;

  procedure Retire(const ATurn: string);
  var
    J: Integer;
  begin
    for J := 0 to High(Entries) do
      if Entries[J].Turn = ATurn then
        Entries[J].Retired := True;
  end;

begin
  Result := nil;
  Path := RunJournalPath(APersistDir);
  if (Path = '') or (not FileExists(Path)) then
    Exit;
  try
    Text := ReadFileText(Path);
  except
    Exit;
  end;
  SetLength(Entries, 0);
  MaxSeq := 0;
  N := 0;
  I := 1;
  while I <= Length(Text) do
  begin
    P := I;
    while (P <= Length(Text)) and (Text[P] <> #10) do
      Inc(P);
    Line := Trim(Copy(Text, I, P - I));
    I := P + 1;
    if Line = '' then
      Continue;
    Doc := JsonParse(Line);
    if Doc.HasError then
      Continue;                    { torn/坏行：跳过，不猜 }
    Root := Doc.Root;
    Kind := JsonFieldStr(Root, 'kind');
    Turn := JsonFieldStr(Root, 'turn');
    Session := JsonFieldStr(Root, 'session');
    Hash := JsonFieldStr(Root, 'hash');
    Seq := JsonFieldInt(Root, 'seq');
    if (Kind = '') or (Turn = '') or (Session <> ASessionId) then
      Continue;
    if Kind = kRunJournalKindIntent then
    begin
      ExpHash := RunJournalHashOf(Kind, Session + #10 + Turn + #10 +
        JsonFieldStr(Root, 'prompt'));
      if Hash <> ExpHash then
        Continue;                  { 校验不过：不入账 }
      if Seq > MaxSeq then
        MaxSeq := Seq;
      Messages := JsonFieldInt(Root, 'messages');
      Cut := JsonFieldBool(Root, 'prompt_cut');
      K := Length(Entries);
      SetLength(Entries, K + 1);
      Entries[K].Turn := Turn;
      Entries[K].Key := JsonFieldStr(Root, 'key');
      Entries[K].Prompt := JsonFieldStr(Root, 'prompt');
      Entries[K].Messages := Integer(Messages);
      Entries[K].Seq := Seq;
      Entries[K].PromptCut := Cut;
      Entries[K].Retired := False;
    end
    else if (Kind = kRunJournalKindDone) or
      (Kind = kRunJournalKindFailed) or
      (Kind = kRunJournalKindAbandoned) or
      (Kind = kRunJournalKindResumed) then
    begin
      State := JsonFieldStr(Root, 'state');
      ExpHash := RunJournalHashOf(Kind, Session + #10 + Turn + #10 + State);
      if Hash <> ExpHash then
        Continue;
      if Seq > MaxSeq then
        MaxSeq := Seq;
      Retire(Turn);
    end;
  end;
  for K := 0 to High(Entries) do
    if not Entries[K].Retired then
    begin
      N := Length(Result);
      SetLength(Result, N + 1);
      Result[N].Turn := Entries[K].Turn;
      Result[N].Key := Entries[K].Key;
      Result[N].Prompt := Entries[K].Prompt;
      Result[N].Messages := Entries[K].Messages;
      Result[N].Seq := Entries[K].Seq;
      Result[N].PromptCut := Entries[K].PromptCut;
      Result[N].Latest := Entries[K].Seq = MaxSeq;
    end;
end;


{ R910：逐行审计（与 RunJournalScan 同解析口径，但不静默吞坏行）。
  BadSeq = 非正、重复或空洞；ForeignSession = 属于别的会话（合法但本会话不关心）。 }
function RunJournalAudit(const ASessionId, APersistDir: string;
  out AAudit: TRunJournalAudit): Boolean;
var
  Path, Text, Line, Kind, Turn, Session, Hash, ExpHash, State: string;
  I, P: Integer;
  Doc: IJsonDocument;
  Root: TJsonValue;
  Seq, PrevSeq: Int64;
  Seen: array of Int64;
  J: Integer;
  Dup: Boolean;
  Unfinished: TRunJournalUnfinishedArray;
begin
  AAudit := Default(TRunJournalAudit);
  Path := RunJournalPath(APersistDir);
  Result := FileExists(Path);
  AAudit.Exists := Result;
  if not Result then
    Exit;
  try
    Text := ReadFileText(Path);
  except
    Result := False;
    Exit;
  end;
  PrevSeq := 0;
  I := 1;
  while I <= Length(Text) do
  begin
    P := I;
    while (P <= Length(Text)) and (Text[P] <> #10) do
      Inc(P);
    Line := Trim(Copy(Text, I, P - I));
    I := P + 1;
    if Line = '' then
      Continue;
    Inc(AAudit.Lines);
    Doc := JsonParse(Line);
    if Doc.HasError then
    begin
      Inc(AAudit.BadJson);
      Continue;
    end;
    Root := Doc.Root;
    if JsonFieldInt(Root, 'v') <> kRunJournalVersion then
    begin
      Inc(AAudit.BadVersion);
      Continue;
    end;
    Session := JsonFieldStr(Root, 'session');
    if Session <> ASessionId then
    begin
      Inc(AAudit.ForeignSession);
      Continue;
    end;
    Kind := JsonFieldStr(Root, 'kind');
    Turn := JsonFieldStr(Root, 'turn');
    Hash := JsonFieldStr(Root, 'hash');
    State := JsonFieldStr(Root, 'state');
    if Kind = kRunJournalKindIntent then
      ExpHash := RunJournalHashOf(Kind, Session + #10 + Turn + #10 +
        JsonFieldStr(Root, 'prompt'))
    else
      ExpHash := RunJournalHashOf(Kind, Session + #10 + Turn + #10 + State);
    if Hash <> ExpHash then
    begin
      Inc(AAudit.BadHash);
      Continue;
    end;
    Seq := JsonFieldInt(Root, 'seq');
    Dup := False;
    for J := 0 to High(Seen) do
      if Seen[J] = Seq then
      begin
        Dup := True;
        Break;
      end;
    if (Seq <= 0) or Dup or (Seq <> PrevSeq + 1) then
    begin
      Inc(AAudit.BadSeq);
      Continue;
    end;
    SetLength(Seen, Length(Seen) + 1);
    Seen[High(Seen)] := Seq;
    PrevSeq := Seq;
    if (Kind <> '') and (Turn <> '') then
      Inc(AAudit.Valid);
  end;
  Unfinished := RunJournalScan(ASessionId, APersistDir);
  AAudit.Unfinished := Length(Unfinished);
end;


{ TRunJournal }

constructor TRunJournal.Create(const ASessionId, APersistDir: string);
begin
  inherited Create;
  FSessionId := ASessionId;
  FPersistDir := APersistDir;
  FDir := '';
  if APersistDir <> '' then
    FDir := PathJoin2(APersistDir, kRunJournalDir);
  FPath := RunJournalPath(APersistDir);
  FMu := Mutex;
  FFile := nil;
  FPrepared := False;
  FLoaded := False;
  FLoadedSize := -1;
  FSeq := 0;
  FSinceSync := 0;
  FLastTerminalId := '';
end;

destructor TRunJournal.Destroy;
begin
  FMu.Acquire;
  try
    CloseLocked;
  finally
    FMu.Release;
  end;
  FMu := nil;
  inherited Destroy;
end;

procedure TRunJournal.CloseLocked;
begin
  if FFile = nil then
    Exit;
  try
    FFile.Sync;
  except
  end;
  try
    FFile.Close;
  except
  end;
  FFile := nil;
end;

function TRunJournal.EnsureFileLocked: Boolean;
begin
  Result := False;
  if FPath = '' then
    Exit;
  try
    if not FPrepared then
    begin
      MkdirAll(FDir);
      FPrepared := True;
    end;
    if FFile = nil then
      FFile := Open(FPath, [fmWrite, fmAppend, fmCreate]);
    Result := FFile <> nil;
  except
    FFile := nil;
    Result := False;
  end;
end;

function TRunJournal.CurrentMaxSeqLocked: Int64;
var
  Sz: Int64;
begin
  Sz := 0;
  if FileExists(FPath) then
  begin
    try
      Sz := FileSize(FPath);
    except
      Sz := -1;
    end;
  end;
  if (not FLoaded) or (Sz <> FLoadedSize) then
  begin
    FSeq := RunJournalMaxSeq(FPath);
    FLoadedSize := Sz;
    FLoaded := True;
  end;
  Result := FSeq;
end;

procedure TRunJournal.LockFile;
begin
  if FFile = nil then
    Exit;
  try
    FFile.Lock(flkExclusive);
  except
    { 锁不可用即退化：单写者假设下语义不变 }
  end;
end;

procedure TRunJournal.UnlockFile;
begin
  if FFile = nil then
    Exit;
  try
    FFile.Unlock;
  except
  end;
end;

function TRunJournal.AppendLocked(const AKind, ATurn, AKey, APrompt,
  AState: string; AMessages: Integer; APromptCut: Boolean): Boolean;
var
  B: IJsonBuilder;
  Line, HashValue: string;
  Total, Written: SizeUInt;
begin
  Result := False;
  if not EnsureFileLocked then
    Exit;
  if AKind = kRunJournalKindIntent then
    HashValue := APrompt
  else
    HashValue := AState;
  try
    B := JsonBuilder(256);
    B.BeginObject;
    B.Key('v'); B.Int(kRunJournalVersion);
    B.Key('seq'); B.Int(FSeq);
    B.Key('kind'); B.Str(AKind);
    B.Key('turn'); B.Str(ATurn);
    B.Key('key'); B.Str(AKey);
    B.Key('session'); B.Str(FSessionId);
    B.Key('prompt'); B.Str(APrompt);
    B.Key('state'); B.Str(AState);
    B.Key('messages'); B.Int(AMessages);
    B.Key('prompt_cut'); B.Bool(APromptCut);
    B.Key('hash'); B.Str(RunJournalHashOf(AKind,
      FSessionId + #10 + ATurn + #10 + HashValue));
    B.EndObject;
    Line := B.ToString + #10;
    Total := 0;
    while Total < SizeUInt(Length(Line)) do
    begin
      Written := FFile.Write(Line[Total + 1], SizeUInt(Length(Line)) - Total);
      if Written = 0 then
        Exit;
      Inc(Total, Written);
    end;
    Inc(FSinceSync);
    if FSinceSync >= kRunJournalSyncEvery then
    begin
      FFile.Sync;
      FSinceSync := 0;
    end;
    { 本进程刚写过：记下新尺寸，下一次 seq 读取免全文件重扫；
      他进程追加会改尺寸，届时自动重扫（跨进程 seq 不重号）。 }
    try
      FLoadedSize := FileSize(FPath);
    except
      FLoadedSize := -1;
    end;
    FLoaded := True;
    Result := True;
  except
    Result := False;
  end;
end;

function TRunJournal.BeginTurn(const APrompt: string; AMessages: Integer;
  out ATurnId: string): Boolean;
var
  Cut, HoldText: string;
  HoldMs, E: Integer;
begin
  Result := False;
  ATurnId := '';
  if (FSessionId = '') or (FPath = '') then
    Exit;
  Cut := APrompt;
  if Length(Cut) > kRunJournalPromptMax then
    Cut := Copy(Cut, 1, kRunJournalPromptMax);
  FMu.Acquire;
  try
    if not EnsureFileLocked then
      Exit;
    LockFile;
    try
      FSeq := CurrentMaxSeqLocked;
      Inc(FSeq);
      ATurnId := 't' + IntToStr(FSeq);
      Result := AppendLocked(kRunJournalKindIntent, ATurnId,
        RunJournalKeyOf(FSessionId, ATurnId, APrompt), Cut, '',
        AMessages, Length(APrompt) > kRunJournalPromptMax);
    finally
      UnlockFile;
    end;
  finally
    FMu.Release;
  end;
  if not Result then
    ATurnId := '';
  { 演练钩子：intent 已 Write（kill -9 可恢复）后停住，供外部击杀。 }
  HoldText := Trim(GetEnv(kRunJournalHoldEnv));
  if Result and (HoldText <> '') then
  begin
    Val(HoldText, HoldMs, E);
    if (E = 0) and (HoldMs > 0) then
      MsSleep(UInt64(HoldMs));
  end;
end;

procedure TRunJournal.FinishTurn(const ATurnId, AErr: string);
var
  Kind, State: string;
begin
  if (ATurnId = '') or (FPath = '') then
    Exit;
  { 同进程重复终态（StopNow 已有 First 守卫，此处再兜一层）：不追加。 }
  if ATurnId = FLastTerminalId then
    Exit;
  if AErr = '' then
  begin
    Kind := kRunJournalKindDone;
    State := 'done';
  end
  else
  begin
    Kind := kRunJournalKindFailed;
    State := 'failed';
  end;
  FMu.Acquire;
  try
    if not EnsureFileLocked then
      Exit;
    LockFile;
    try
      FSeq := CurrentMaxSeqLocked;
      Inc(FSeq);
      if AppendLocked(Kind, ATurnId, '', '', State, 0, False) then
        FLastTerminalId := ATurnId;
    finally
      UnlockFile;
    end;
  finally
    FMu.Release;
  end;
end;

function TRunJournal.Abandon(const ATurnId: string): Boolean;
var
  L: TRunJournalUnfinishedArray;
  I: Integer;
  Found: Boolean;
begin
  Result := False;
  if (ATurnId = '') or (FPath = '') then
    Exit;
  FMu.Acquire;
  try
    if not EnsureFileLocked then
      Exit;
    LockFile;
    try
      L := RunJournalScan(FSessionId, FPersistDir);
      Found := False;
      for I := 0 to High(L) do
        if L[I].Turn = ATurnId then
        begin
          Found := True;
          Break;
        end;
      if not Found then
        Exit;
      FSeq := CurrentMaxSeqLocked;
      Inc(FSeq);
      Result := AppendLocked(kRunJournalKindAbandoned, ATurnId, '', '',
        'abandoned', 0, False);
    finally
      UnlockFile;
    end;
  finally
    FMu.Release;
  end;
end;

function TRunJournal.ClaimResume(const ATurnId: string;
  out AKey: string): Boolean;
var
  L: TRunJournalUnfinishedArray;
  I: Integer;
begin
  Result := False;
  AKey := '';
  if (ATurnId = '') or (FPath = '') then
    Exit;
  FMu.Acquire;
  try
    if not EnsureFileLocked then
      Exit;
    LockFile;
    try
      L := RunJournalScan(FSessionId, FPersistDir);
      for I := 0 to High(L) do
        if L[I].Turn = ATurnId then
        begin
          AKey := L[I].Key;
          FSeq := CurrentMaxSeqLocked;
          Inc(FSeq);
          Result := AppendLocked(kRunJournalKindResumed, ATurnId,
            L[I].Key, '', 'resumed', 0, False);
          Exit;
        end;
    finally
      UnlockFile;
    end;
  finally
    FMu.Release;
  end;
end;

function TRunJournal.ScanUnfinished: TRunJournalUnfinishedArray;
begin
  if FPath = '' then
    Exit(nil);
  Result := RunJournalScan(FSessionId, FPersistDir);
end;

procedure TRunJournal.Flush;
begin
  FMu.Acquire;
  try
    if FFile <> nil then
    begin
      try
        FFile.Sync;
      except
      end;
      FSinceSync := 0;
    end;
  finally
    FMu.Release;
  end;
end;

end.
