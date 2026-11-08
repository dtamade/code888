unit code888.runtime.tooljournal;
{**
 * runtime.tooljournal — per-tool-call intent-commit 台账（R914）。
 *
 * 为什么：三仓审计（docs/reference-codebases.md §3.35）一致确认
 * codex/opencode/grok-build 都没有「工具执行前落持久意图、崩溃后可判定
 * 副作用是否已提交」的产品面：
 *  - codex：rollout 只重建历史，ExecCommandBegin 等被明列 transient 不落盘；
 *    恢复 = 空输入重驱动模型（otel/README.md 明说无 exactly-once 保证）。
 *  - opencode：Tool.Called durable event 先落库再 fork（这点值得借），但
 *    恢复把 running→aborted 让 LLM 续跑，restart.ts 自认 at-least-once。
 *  - grok-build：workflow journal 是「执行后 result 日志」，文档明说
 *    "resume is not exactly-once"，崩溃恢复注入「未执行」合成结果。
 *
 * 本单元提供的不是「exactly-once 副作用」——工具写文件/执行命令/网络调用
 * 无法被 code888 原子化或回滚，任何声称消除未知的语义都是谎报。本单元提供
 * 的是**可判定的凭证**：
 *   ① intent：执行前，把 (session, turn, call_id, tool, params_hash) fsync
 *      落盘；**落盘失败即不 dispatch**（拒 codex persist 失败不阻断）。
 *   ② commit：工具结果已进事件轨后，按 (turn, call_id) 落一条终态。
 *   ③ 崩溃后残留「有 intent 无 commit」= in-flight 未决，由审计显式报出，
 *      交人工对账；不自动重放、不由模型静默续跑、不注入「未执行」合成结果。
 *
 * 格式：<PersistDir>/.run/toolcalls.jsonl，一行一条 JSON，追加式、严格 seq：
 *   intent: v,seq,kind="intent",session,turn,call,tool,params_hash,hash
 *   commit: v,seq,kind="commit",session,turn,call,state,hash
 * hash 单源 ToolLedgerHashOf(kind, session, turn, call, value)：
 *   intent 的 value = tool + #10 + params_hash；commit 的 value = state。
 * params_hash 单源 ToolParamsHash(tool, input_json)。
 * 坏行/坏 hash/坏 seq/版本不符/跨会话污染/重复由 ToolLedgerAudit 具名计数，
 * 不静默跳过。所有写禁用 FPC RTL，只经 nextpas.core.* facade。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.fs;

const
  kToolLedgerDir = '.run';
  kToolLedgerFileName = 'toolcalls.jsonl';
  kToolLedgerVersion = 1;
  kToolLedgerKindIntent = 'intent';
  kToolLedgerKindCommit = 'commit';
  kToolLedgerKindSupersede = 'supersede';

type
  { 只读审计结果。InFlight = 有 intent 无 commit（崩溃后未决，须人工对账）；
    Committed = 有 intent 且有 commit；OrphanCommit = commit 无 intent（坏档）。 }
  TToolLedgerAudit = record
    Exists: Boolean;
    Lines: Integer;
    Valid: Integer;
    IntentCount: Integer;
    CommitCount: Integer;
    Committed: Integer;
    InFlight: Integer;
    { R916：已被 session recover --retry 显式重跑取代的旧未决项。
      不再计入 active InFlight（避免永久挂 warn），但单独计数并在报告里
      明示「副作用状态仍未知」——不谎报已提交、不确定未执行。 }
    Superseded: Integer;
    OrphanCommit: Integer;
    BadJson: Integer;
    BadHash: Integer;
    BadVersion: Integer;
    BadSeq: Integer;
    ForeignSession: Integer;
    { 保留字段：严格 seq 已保证每行唯一，同 (turn,call) 重复是合法多轮，
      故恒 0；存在仅为报告形状稳定，不参与 damage。 }
    Duplicate: Integer;
  end;

  TToolLedgerEntry = record
    Kind: string;
    Session: string;
    Turn: string;
    CallId: string;
    Tool: string;
    ParamsHash: string;
    State: string;
    Seq: Int64;
    LineNo: Integer;
  end;
  TToolLedgerEntryArray = array of TToolLedgerEntry;

{ 台账路径（PersistDir 空返回 ''）。 }
function ToolLedgerPath(const APersistDir: string): string;
{ R915：只读扫描当前最大 seq（坏行跳过；无文件/无有效行 = 0）。
  跨 turn 续写用：新 turn 的 TTurnMachine 实例 seq 不能从 0 重来，
  否则严格 seq 审计会把整个新 turn 判成 BadSeq（健康会话假红）。 }
function ToolLedgerMaxSeq(const ASession, APersistDir: string): Int64;
{ hash 单源：kind + #10 + session + #10 + turn + #10 + call + #10 + value。 }
function ToolLedgerHashOf(const AKind, ASession, ATurn, ACall,
  AValue: string): string;
{ params_hash 单源：工具名 + #10 + 参数 JSON 文本的 fnv64。 }
function ToolParamsHash(const ATool, AInputJson: string): string;

{ 执行前落 intent。**返回 False 必须不 dispatch**：MkdirAll → Open append
  → Write 整行 → Sync（fsync）后才返回 True；任何异常返回 False。
  ASeq 由调用方按工具批内序号给（1..N），审计校验严格递增。 }
function ToolLedgerIntent(const APersistDir, ASession, ATurn, ACall,
  ATool, AInputJson: string; ASeq: Int64): Boolean;
{ 工具结果已进事件轨后落 commit。落盘失败不影响 turn 结果（结果已在真源），
  但会留下 in-flight 项由下次体检报出。 }
function ToolLedgerCommit(const APersistDir, ASession, ATurn, ACall,
  AState: string; ASeq: Int64): Boolean;
{ R916：显式重跑留痕。session recover --retry 在 spawn 前，对该 turn 的
  每个 in-flight intent 落一条 supersede（reason 记明来源）。这不是 commit，
  绝不把「未决」断言为已提交，只表明「用户已显式批准重跑」。 }
function ToolLedgerSupersede(const APersistDir, ASession, ATurn, ACall,
  AReason: string; ASeq: Int64): Boolean;
{ 只读逐行审计（坏行/坏 hash/坏 seq/版本不符/跨会话/重复具名计数；
  intent/commit 按 (turn,call) 配对）。 }
function ToolLedgerAudit(const ASession, APersistDir: string;
  out AAudit: TToolLedgerAudit): Boolean;
{ 列出 in-flight 未决项（供 CLI / 报告使用；只含可解析且未配对的 intent）。 }
function ToolLedgerInFlight(const ASession, APersistDir: string;
  out AEntries: TToolLedgerEntryArray): Integer;

implementation

uses
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  nextpas.core.text.ascii,
  nextpas.core.checksum.fnv64;

function ToolLedgerPath(const APersistDir: string): string;
begin
  if APersistDir = '' then
    Exit('');
  Result := PathJoin2(PathJoin2(APersistDir, kToolLedgerDir),
    kToolLedgerFileName);
end;

function ToolLedgerMaxSeq(const ASession, APersistDir: string): Int64;
var
  P, Text, Line: string;
  I, P2: Integer;
  Doc: IJsonDocument;
  V: TJsonValue;
  S: Int64;
begin
  Result := 0;
  P := ToolLedgerPath(APersistDir);
  if (P = '') or (not FileExists(P)) then
    Exit;
  try
    Text := ReadFileText(P);
  except
    Exit;
  end;
  I := 1;
  while I <= Length(Text) do
  begin
    P2 := I;
    while (P2 <= Length(Text)) and (Text[P2] <> #10) do
      Inc(P2);
    Line := Trim(Copy(Text, I, P2 - I));
    I := P2 + 1;
    if Line = '' then
      Continue;
    Doc := JsonParse(Line);
    if Doc.HasError then
      Continue;
    V := Doc.Root.Get('session');
    if (not V.IsValid) or (V.AsStr.ToString <> ASession) then
      Continue;
    V := Doc.Root.Get('seq');
    if not V.IsValid then
      Continue;
    S := V.AsInt;
    if S > Result then
      Result := S;
  end;
end;

function ToolLedgerHashOf(const AKind, ASession, ATurn, ACall,
  AValue: string): string;
begin
  Result := Fnv1a64HexStr(AKind + #10 + ASession + #10 + ATurn + #10 +
    ACall + #10 + AValue);
end;

function ToolParamsHash(const ATool, AInputJson: string): string;
begin
  Result := Fnv1a64HexStr(ATool + #10 + AInputJson);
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

function AppendLineSync(const ADir, APath, ALine: string): Boolean;
var
  F: IFile;
  Total, Written: SizeUInt;
begin
  Result := False;
  try
    MkdirAll(ADir);
  except
    Exit;
  end;
  try
    F := Open(APath, [fmWrite, fmAppend, fmCreate]);
  except
    Exit;
  end;
  if F = nil then
    Exit;
  try
    F.Lock(flkExclusive);
    try
      Total := 0;
      while Total < SizeUInt(Length(ALine)) do
      begin
        Written := F.Write(ALine[Total + 1], SizeUInt(Length(ALine)) - Total);
        if Written = 0 then
          Exit;
        Inc(Total, Written);
      end;
      F.Sync;   { R914 硬门：intent 必须 fsync 后才 dispatch }
    finally
      F.Unlock;
    end;
    Result := True;
  except
    Result := False;
  end;
end;

function ToolLedgerIntent(const APersistDir, ASession, ATurn, ACall,
  ATool, AInputJson: string; ASeq: Int64): Boolean;
var
  P, PH, Value: string;
  B: IJsonBuilder;
begin
  Result := False;
  if (APersistDir = '') or (ACall = '') or (ATurn = '') then
    Exit;
  P := ToolLedgerPath(APersistDir);
  PH := ToolParamsHash(ATool, AInputJson);
  Value := ATool + #10 + PH;
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('v'); B.Int(kToolLedgerVersion);
  B.Key('seq'); B.Int(ASeq);
  B.Key('kind'); B.Str(kToolLedgerKindIntent);
  B.Key('session'); B.Str(ASession);
  B.Key('turn'); B.Str(ATurn);
  B.Key('call'); B.Str(ACall);
  B.Key('tool'); B.Str(ATool);
  B.Key('params_hash'); B.Str(PH);
  B.Key('hash'); B.Str(ToolLedgerHashOf(kToolLedgerKindIntent, ASession,
    ATurn, ACall, Value));
  B.EndObject;
  Result := AppendLineSync(PathJoin2(APersistDir, kToolLedgerDir), P,
    B.ToString + #10);
end;

function ToolLedgerCommit(const APersistDir, ASession, ATurn, ACall,
  AState: string; ASeq: Int64): Boolean;
var
  P: string;
  B: IJsonBuilder;
begin
  Result := False;
  if (APersistDir = '') or (ACall = '') or (ATurn = '') then
    Exit;
  P := ToolLedgerPath(APersistDir);
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('v'); B.Int(kToolLedgerVersion);
  B.Key('seq'); B.Int(ASeq);
  B.Key('kind'); B.Str(kToolLedgerKindCommit);
  B.Key('session'); B.Str(ASession);
  B.Key('turn'); B.Str(ATurn);
  B.Key('call'); B.Str(ACall);
  B.Key('state'); B.Str(AState);
  B.Key('hash'); B.Str(ToolLedgerHashOf(kToolLedgerKindCommit, ASession,
    ATurn, ACall, AState));
  B.EndObject;
  Result := AppendLineSync(PathJoin2(APersistDir, kToolLedgerDir), P,
    B.ToString + #10);
end;

function ToolLedgerSupersede(const APersistDir, ASession, ATurn, ACall,
  AReason: string; ASeq: Int64): Boolean;
var
  P: string;
  B: IJsonBuilder;
begin
  Result := False;
  if (APersistDir = '') or (ACall = '') or (ATurn = '') then
    Exit;
  P := ToolLedgerPath(APersistDir);
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('v'); B.Int(kToolLedgerVersion);
  B.Key('seq'); B.Int(ASeq);
  B.Key('kind'); B.Str(kToolLedgerKindSupersede);
  B.Key('session'); B.Str(ASession);
  B.Key('turn'); B.Str(ATurn);
  B.Key('call'); B.Str(ACall);
  B.Key('state'); B.Str(AReason);
  B.Key('hash'); B.Str(ToolLedgerHashOf(kToolLedgerKindSupersede,
    ASession, ATurn, ACall, AReason));
  B.EndObject;
  Result := AppendLineSync(PathJoin2(APersistDir, kToolLedgerDir), P,
    B.ToString + #10);
end;

{ 解析一行 → 有效则填 E 并 True；坏行/坏 hash/坏版本/跨会话/坏 seq/重复
  各自在 AAudit 里具名计数（不静默跳过）。 }
function ParseLedgerLine(const ALine, ASession: string; ALineNo: Integer;
  var AAudit: TToolLedgerAudit; var APrevSeq: Int64;
  out E: TToolLedgerEntry): Boolean;
var
  Doc: IJsonDocument;
  Root: TJsonValue;
  Value, Exp: string;
begin
  Result := False;
  E := Default(TToolLedgerEntry);
  Doc := JsonParse(ALine);
  if Doc.HasError then
  begin
    Inc(AAudit.BadJson);
    Exit;
  end;
  Root := Doc.Root;
  if JsonFieldInt(Root, 'v') <> kToolLedgerVersion then
  begin
    Inc(AAudit.BadVersion);
    Exit;
  end;
  E.Session := JsonFieldStr(Root, 'session');
  if E.Session <> ASession then
  begin
    Inc(AAudit.ForeignSession);
    Exit;
  end;
  E.Kind := JsonFieldStr(Root, 'kind');
  E.Turn := JsonFieldStr(Root, 'turn');
  E.CallId := JsonFieldStr(Root, 'call');
  E.Tool := JsonFieldStr(Root, 'tool');
  E.ParamsHash := JsonFieldStr(Root, 'params_hash');
  E.State := JsonFieldStr(Root, 'state');
  if E.Kind = kToolLedgerKindIntent then
    Value := E.Tool + #10 + E.ParamsHash
  else if (E.Kind = kToolLedgerKindCommit) or
    (E.Kind = kToolLedgerKindSupersede) then
    Value := E.State
  else
  begin
    Inc(AAudit.BadJson);   { 未知 kind 视作坏行 }
    Exit;
  end;
  Exp := ToolLedgerHashOf(E.Kind, E.Session, E.Turn, E.CallId, Value);
  if JsonFieldStr(Root, 'hash') <> Exp then
  begin
    Inc(AAudit.BadHash);
    Exit;
  end;
  E.Seq := JsonFieldInt(Root, 'seq');
  if (E.Seq <= 0) or (E.Seq <> APrevSeq + 1) then
  begin
    Inc(AAudit.BadSeq);
    Exit;
  end;
  APrevSeq := E.Seq;
  { 严格 seq 已保证每行唯一；同一 (turn,call) 重复出现是**合法的多轮工具
    调用**（模型每轮重发同名 call_id），不当作坏档。配对见 ToolLedgerAudit。 }
  E.LineNo := ALineNo;
  Inc(AAudit.Valid);
  Result := True;
end;

function ToolLedgerAudit(const ASession, APersistDir: string;
  out AAudit: TToolLedgerAudit): Boolean;
var
  P, Text, Line: string;
  I, P2: Integer;
  PrevSeq: Int64;
  E: TToolLedgerEntry;
  Intents, Commits, Supersedes: TToolLedgerEntryArray;
  UsedCommit, UsedSupersede: array of Boolean;
  IntentN, CommitN, SupersedeN, J: Integer;
  Found: Boolean;
begin
  AAudit := Default(TToolLedgerAudit);
  P := ToolLedgerPath(APersistDir);
  Result := FileExists(P);
  AAudit.Exists := Result;
  if not Result then
    Exit;
  try
    Text := ReadFileText(P);
  except
    Result := False;
    Exit;
  end;
  Intents := nil;
  Commits := nil;
  Supersedes := nil;
  IntentN := 0;
  CommitN := 0;
  SupersedeN := 0;
  PrevSeq := 0;
  I := 1;
  while I <= Length(Text) do
  begin
    P2 := I;
    while (P2 <= Length(Text)) and (Text[P2] <> #10) do
      Inc(P2);
    Line := Trim(Copy(Text, I, P2 - I));
    I := P2 + 1;
    if Line = '' then
      Continue;
    Inc(AAudit.Lines);
    if not ParseLedgerLine(Line, ASession, AAudit.Lines, AAudit,
      PrevSeq, E) then
      Continue;
    if E.Kind = kToolLedgerKindIntent then
    begin
      SetLength(Intents, IntentN + 1);
      Intents[IntentN] := E;
      Inc(IntentN);
      Inc(AAudit.IntentCount);
    end
    else if E.Kind = kToolLedgerKindSupersede then
    begin
      SetLength(Supersedes, SupersedeN + 1);
      Supersedes[SupersedeN] := E;
      Inc(SupersedeN);
    end
    else
    begin
      SetLength(Commits, CommitN + 1);
      Commits[CommitN] := E;
      Inc(CommitN);
      Inc(AAudit.CommitCount);
    end;
  end;
  { 配对优先级：commit（结果已进真源）> supersede（用户显式重跑取代）
     > in-flight（active 未决）。每类凭证一一抵消，不重复消费。
     R916：被 supersede 的 intent 不再计入 InFlight，避免 `recover --retry`
     后永久挂 warn；但仍单独计数，报告明示「副作用状态仍未知」。 }
  SetLength(UsedCommit, CommitN);
  SetLength(UsedSupersede, SupersedeN);
  for I := 0 to IntentN - 1 do
  begin
    Found := False;
    for J := 0 to CommitN - 1 do
      if (not UsedCommit[J]) and (Commits[J].Turn = Intents[I].Turn) and
        (Commits[J].CallId = Intents[I].CallId) then
      begin
        UsedCommit[J] := True;
        Found := True;
        Break;
      end;
    if Found then
    begin
      Inc(AAudit.Committed);
      Continue;
    end;
    for J := 0 to SupersedeN - 1 do
      if (not UsedSupersede[J]) and (Supersedes[J].Turn = Intents[I].Turn) and
        (Supersedes[J].CallId = Intents[I].CallId) then
      begin
        UsedSupersede[J] := True;
        Found := True;
        Break;
      end;
    if Found then
      Inc(AAudit.Superseded)
    else
      Inc(AAudit.InFlight);
  end;
  for J := 0 to CommitN - 1 do
    if not UsedCommit[J] then
      Inc(AAudit.OrphanCommit);
  for J := 0 to SupersedeN - 1 do
    if not UsedSupersede[J] then
      Inc(AAudit.OrphanCommit);
end;

function ToolLedgerInFlight(const ASession, APersistDir: string;
  out AEntries: TToolLedgerEntryArray): Integer;
var
  A: TToolLedgerAudit;
  P, Text, Line: string;
  I, P2, N, J: Integer;
  PrevSeq: Int64;
  E: TToolLedgerEntry;
  Intents, Commits, Supersedes: TToolLedgerEntryArray;
  UsedCommit, UsedSupersede: array of Boolean;
  IntentN, CommitN, SupersedeN: Integer;
  Found: Boolean;
begin
  AEntries := nil;
  Result := 0;
  ToolLedgerAudit(ASession, APersistDir, A);
  if not A.Exists then
    Exit;
  P := ToolLedgerPath(APersistDir);
  try
    Text := ReadFileText(P);
  except
    Exit;
  end;
  Intents := nil;
  Commits := nil;
  Supersedes := nil;
  IntentN := 0;
  CommitN := 0;
  SupersedeN := 0;
  PrevSeq := 0;
  I := 1;
  while I <= Length(Text) do
  begin
    P2 := I;
    while (P2 <= Length(Text)) and (Text[P2] <> #10) do
      Inc(P2);
    Line := Trim(Copy(Text, I, P2 - I));
    I := P2 + 1;
    if Line = '' then
      Continue;
    if not ParseLedgerLine(Line, ASession, 0, A, PrevSeq, E) then
      Continue;
    if E.Kind = kToolLedgerKindIntent then
    begin
      SetLength(Intents, IntentN + 1);
      Intents[IntentN] := E;
      Inc(IntentN);
    end
    else if E.Kind = kToolLedgerKindSupersede then
    begin
      SetLength(Supersedes, SupersedeN + 1);
      Supersedes[SupersedeN] := E;
      Inc(SupersedeN);
    end
    else
    begin
      SetLength(Commits, CommitN + 1);
      Commits[CommitN] := E;
      Inc(CommitN);
    end;
  end;
  N := 0;
  SetLength(UsedCommit, CommitN);
  SetLength(UsedSupersede, SupersedeN);
  for I := 0 to IntentN - 1 do
  begin
    Found := False;
    for J := 0 to CommitN - 1 do
      if (not UsedCommit[J]) and (Commits[J].Turn = Intents[I].Turn) and
        (Commits[J].CallId = Intents[I].CallId) then
      begin
        UsedCommit[J] := True;
        Found := True;
        Break;
      end;
    if Found then
      Continue;
    { R916：已被显式重跑取代的 intent 不是 active 未决，不列出。 }
    for J := 0 to SupersedeN - 1 do
      if (not UsedSupersede[J]) and (Supersedes[J].Turn = Intents[I].Turn) and
        (Supersedes[J].CallId = Intents[I].CallId) then
      begin
        UsedSupersede[J] := True;
        Found := True;
        Break;
      end;
    if not Found then
    begin
      SetLength(AEntries, N + 1);
      AEntries[N] := Intents[I];
      Inc(N);
    end;
  end;
  Result := N;
end;

end.
