unit code888.server.superset;

{**
 * server.superset — 超集行渲染纯函数（M12 S16：TSupersetRow/TChildSummary + BuildSupersetRow 首条 user 80ch 截断；tokenSummary 经 shared.tokens 单源）。
 */}

{$mode objfpc}{$H+}

interface

uses
  code888.version,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.text.utf8;

type
  TChildSummary = record
    AssistantLines: Integer;
    ToolCount: Integer;
    FailedCount: Integer;
    TokenSummary: string;
  end;

  TSupersetRow = record
    Id: string;
    DisplayTitle: string;
    ChildSummary: TChildSummary;
    LastActiveAt: Int64;
    WorkspaceKey: string;
    Status: string;
  end;

function Utf8Truncate(const S: string; AMaxChars: Integer): string;
function BuildSupersetRow(const ASessId, AFirstUserText: string; const AChild: TChildSummary; ALastActiveAt: Int64; const AWorkspaceKey, AStatus: string): TSupersetRow;
function SupersetRowToJson(const ARow: TSupersetRow): string;
function SessionChildSummary(const ASessId: string): TChildSummary;
{ L2：磁盘轻量 child（纯读 events.jsonl 行类计数；不持柄、不 reload、
  不建 server、不碰 Code888Home 全局。坏档/缺席即零值——列表行照出，
  计数诚实为 0）。 }
function SessionDiskChildSummary(const AHome, AWorkspaceKey, ASessId: string): TChildSummary;

{ L2：daemon state/get 列表结果 → CLI 输出（纯函数；缺 sessions 数组即 False）。
  Plain 行 = `id  status  display_title`（daemon 行无 wall-clock 更新时间与
  meta 计数，不冒充本地列；空列表返空串，与 SessionMetaToPlain 同口径）。
  JSON 信封 = `{"items":<sessions 原样>,"source":"daemon"}`（行形与本地
  meta 不同键，source 显式区分，见 cli CONTRACT）。 }
function DaemonListToPlain(const AResultJson: string; out AText, AErr: string): Boolean;
function DaemonListToJSON(const AResultJson: string; out AText, AErr: string): Boolean;
{ L2-3：本地会话快照两形（CliSessionState 本地兜底渲染；Idle 静态态，
  不建 runtime 不跑 turn）。
  JSON = 本地 meta 全键（MetaToJSON 原样，与 session list 本地形同键系）；
  Plain = `id <state> msgs=<message_count> events=<event_count>`（与远端
  DaemonSnapshotToPlain 同列序，state 列本地恒 Idle）。 }
function LocalSnapshotToJson(const ASessId, AWorkspaceKey: string): string;
function LocalSnapshotToPlain(const ASessId, AWorkspaceKey: string): string;
{ L2-3：daemon state/get 单快照 Doc → CLI plain 行（`id state msgs=N events=N`；
  键缺失即 False；state 值恒为 daemon 运行时态字符串，原样回显不转义）。 }
function DaemonSnapshotToPlain(const AResultJson, ASessionId: string;
  out AText, AErr: string): Boolean;
{ L2-4：daemon permission/rules 结果 `{"rules":行协议}` → 行协议原文；
  rules 键缺失/非串即 False（渲染失败 CLI 映退出码 2）。 }
function DaemonRulesToText(const AResultJson: string;
  out AText, AErr: string): Boolean;
{ P2-127 daemon 文面单源（DaemonListSessions 三腿 + DaemonSnapshotToPlain
  五腿 + DaemonRulesToText 三腿共十一处手写，改词须十一改；
  此处叶常量唯一文本环 + 纯函数，十一腿同词消费，门测同词钉住）。 }
function DaemonListNotJsonText: string; inline;
function DaemonListNotObjectText: string; inline;
function DaemonListMissingSessionsText: string; inline;
function DaemonSnapshotNotJsonText: string; inline;
function DaemonSnapshotNotObjectText: string; inline;
function DaemonSnapshotMissingStateText: string; inline;
function DaemonSnapshotMissingMessagesText: string; inline;
function DaemonSnapshotMissingEventsText: string; inline;
function DaemonRulesNotJsonText: string; inline;
function DaemonRulesNotObjectText: string; inline;
function DaemonRulesMissingRulesText: string; inline;

implementation

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.json.builder,
  nextpas.core.json.types,
  nextpas.core.text.conv,
  code888.protocol,
  code888.session,
  code888.shared.tokens;

const
  { P2-127 daemon 叶常量唯一文本环（list 三裸形 + snapshot 五裸形 +
    rules 三裸形；十一腿同词消费，门测同词钉住）。 }
  kDaemonListNotJsonText = 'daemon list: result is not JSON';
  kDaemonListNotObjectText = 'daemon list: result is not an object';
  kDaemonListMissingSessionsText = 'daemon list: missing sessions array';
  kDaemonSnapshotNotJsonText = 'daemon snapshot: result is not JSON';
  kDaemonSnapshotNotObjectText = 'daemon snapshot: result is not an object';
  kDaemonSnapshotMissingStateText = 'daemon snapshot: missing state';
  kDaemonSnapshotMissingMessagesText = 'daemon snapshot: missing messages';
  kDaemonSnapshotMissingEventsText = 'daemon snapshot: missing events';
  kDaemonRulesNotJsonText = 'daemon rules: result is not JSON';
  kDaemonRulesNotObjectText = 'daemon rules: result is not an object';
  kDaemonRulesMissingRulesText = 'daemon rules: missing rules';

{ P2-127 daemon 文面纯函数（叶常量唯一文本环） }
function DaemonListNotJsonText: string; inline;
begin
  Result := kDaemonListNotJsonText;
end;

function DaemonListNotObjectText: string; inline;
begin
  Result := kDaemonListNotObjectText;
end;

function DaemonListMissingSessionsText: string; inline;
begin
  Result := kDaemonListMissingSessionsText;
end;

function DaemonSnapshotNotJsonText: string; inline;
begin
  Result := kDaemonSnapshotNotJsonText;
end;

function DaemonSnapshotNotObjectText: string; inline;
begin
  Result := kDaemonSnapshotNotObjectText;
end;

function DaemonSnapshotMissingStateText: string; inline;
begin
  Result := kDaemonSnapshotMissingStateText;
end;

function DaemonSnapshotMissingMessagesText: string; inline;
begin
  Result := kDaemonSnapshotMissingMessagesText;
end;

function DaemonSnapshotMissingEventsText: string; inline;
begin
  Result := kDaemonSnapshotMissingEventsText;
end;

function DaemonRulesNotJsonText: string; inline;
begin
  Result := kDaemonRulesNotJsonText;
end;

function DaemonRulesNotObjectText: string; inline;
begin
  Result := kDaemonRulesNotObjectText;
end;

function DaemonRulesMissingRulesText: string; inline;
begin
  Result := kDaemonRulesMissingRulesText;
end;

function Utf8Truncate(const S: string; AMaxChars: Integer): string;
var
  LPos: SizeUInt;
  LCount: Integer;
  LDec: TUTF8DecodeResult;
  LBytes: SizeUInt;
begin
  if AMaxChars <= 0 then
    Exit('');
  LBytes := SizeUInt(Length(S));
  if LBytes = 0 then
    Exit('');
  if UTF8Length(S) <= SizeUInt(AMaxChars) then
    Exit(S);
  LPos := 0;
  LCount := 0;
  while (LPos < LBytes) and (LCount < AMaxChars) do
  begin
    LDec := UTF8Decode(PByte(PAnsiChar(S)) + LPos, LBytes - LPos);
    if LDec.ByteLen = 0 then
    begin
      Inc(LPos);
      Inc(LCount);
    end
    else
    begin
      Inc(LPos, LDec.ByteLen);
      Inc(LCount);
    end;
  end;
  Result := Copy(S, 1, Integer(LPos));
end;

function BuildSupersetRow(const ASessId, AFirstUserText: string; const AChild: TChildSummary; ALastActiveAt: Int64; const AWorkspaceKey, AStatus: string): TSupersetRow;
begin
  Result.Id := ASessId;
  Result.DisplayTitle := Utf8Truncate(AFirstUserText, CODE888_SERVER_PREVIEW_CHARS);
  if Result.DisplayTitle = '' then
    Result.DisplayTitle := ASessId;
  Result.ChildSummary := AChild;
  Result.LastActiveAt := ALastActiveAt;
  Result.WorkspaceKey := AWorkspaceKey;
  Result.Status := AStatus;
end;

function SupersetRowToJson(const ARow: TSupersetRow): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('id');
  B.Str(ARow.Id);
  B.Key('display_title');
  B.Str(ARow.DisplayTitle);
  B.Key('workspaceKey');
  B.Str(ARow.WorkspaceKey);
  B.Key('status');
  B.Str(ARow.Status);
  B.Key('lastActiveAt');
  B.Int(ARow.LastActiveAt);
  B.Key('childSummary');
  B.BeginObject;
  B.Key('assistantLines');
  B.Int(ARow.ChildSummary.AssistantLines);
  B.Key('toolCount');
  B.Int(ARow.ChildSummary.ToolCount);
  B.Key('failedCount');
  B.Int(ARow.ChildSummary.FailedCount);
  B.Key('tokenSummary');
  B.Str(ARow.ChildSummary.TokenSummary);
  B.EndObject;
  B.EndObject;
  Result := B.ToString;
end;

{ token 紧凑串单源见 code888.shared.tokens（本单元直调共享，无本地副本） }

function SessionChildSummary(const ASessId: string): TChildSummary;
var
  S: TSession;
  I, J, K: Integer;
  Total: Int64;
  Msg: TMessage;
  HasFailed: Boolean;
  LText: string;
  LLines: Integer;
begin
  Result.AssistantLines := 0;
  Result.ToolCount := 0;
  Result.FailedCount := 0;
  Result.TokenSummary := '0';
  if not IsValidSessionId(ASessId) then
    Exit;
  try
    S := LoadSessionById(Code888Home, ASessId);
  except
    on E: ESessionNotFound do Exit;
    on E: ESessionError do Exit;
    on E: ECore do Exit;
    on E: ENextPasError do Exit;
  end;
  try
    Total := 0;
    for I := 0 to S.MessageCount - 1 do
    begin
      Msg := S.GetMessage(I);
      Inc(Total, Msg.Budget.TokensUsed);
      if Msg.Role = mrAssistant then
      begin
        for J := 0 to High(Msg.Parts) do
          if Msg.Parts[J].Kind = pkText then
          begin
            LText := Msg.Parts[J].Text;
            if LText <> '' then
            begin
              LLines := 1;
              for K := 1 to Length(LText) do
                if LText[K] = #10 then Inc(LLines);
              Inc(Result.AssistantLines, LLines);
            end;
          end;
        if Length(Msg.Parts) = 0 then
          Inc(Result.AssistantLines);
      end
      else if Msg.Role = mrTool then
      begin
        Inc(Result.ToolCount);
        HasFailed := False;
        for J := 0 to High(Msg.Parts) do
          if (Msg.Parts[J].Kind = pkToolResult) and (not Msg.Parts[J].ToolResult.Ok) then
            HasFailed := True;
        if HasFailed then
          Inc(Result.FailedCount);
      end;
    end;
    Result.TokenSummary := code888.shared.tokens.FormatTokensCompact(Total);
  finally
    S.Free;
  end;
end;

function SessionDiskChildSummary(const AHome, AWorkspaceKey, ASessId: string): TChildSummary;
var
  M: TSessionMeta;
  Err: string;
begin
  { 缺省零值（Result 是 record：各字段显式清零，不依赖 Default 初始化口径） }
  Result.AssistantLines := 0;
  Result.ToolCount := 0;
  Result.FailedCount := 0;
  Result.TokenSummary := '0';
  if (Trim(AHome) = '') or (Trim(AWorkspaceKey) = '') then
    Exit;
  { meta 只读 peek：坏档/缺席即零值（列表行照出）；message_count 即
    assistant 行近似（W1 窗口口径下元信息诚实可用；tool/failed 细分需重放
    events，磁盘行不付此成本，恒 0 并由行 status 区分活跃态）。 }
  if not TryPeekSessionMeta(AHome, AWorkspaceKey, ASessId, M, Err) then
    Exit;
  if M.MessageCount > 0 then
    Result.AssistantLines := M.MessageCount
  else
    Result.AssistantLines := 0;
  Result.TokenSummary := '0';
end;

{ 行字串取值（缺键/非串返空；daemon 行恒带三键，容错只防坏帧） }
function DaemonRowStr(const ARow: TJsonValue; const AKey: string): string;
var
  V: TJsonValue;
begin
  Result := '';
  if not (ARow.IsValid and ARow.IsObject) then
    Exit;
  V := ARow.ObjectGet(AKey);
  if V.IsValid and (V.Kind = jnkString) then
    Result := V.AsStr.ToString;
end;

function DaemonListSessions(const AResultJson: string; out ASessions: TJsonValue;
  out ADoc: IJsonDocument; out AErr: string): Boolean;
var
  Root: TJsonValue;
begin
  Result := False;
  AErr := '';
  ADoc := JsonParse(AResultJson);
  if ADoc.HasError then
  begin
    AErr := DaemonListNotJsonText;
    Exit;
  end;
  Root := ADoc.Root;
  if not Root.IsObject then
  begin
    AErr := DaemonListNotObjectText;
    Exit;
  end;
  ASessions := Root.ObjectGet('sessions');
  if not (ASessions.IsValid and (ASessions.Kind = jnkArray)) then
  begin
    AErr := DaemonListMissingSessionsText;
    Exit;
  end;
  Result := True;
end;

function DaemonListToPlain(const AResultJson: string; out AText, AErr: string): Boolean;
var
  Sessions, Row: TJsonValue;
  Doc: IJsonDocument;
  I, N: Integer;
begin
  AText := '';
  { ADoc 持有文档到函数结束——TJsonValue 是借视图（rpc.pas P8d 同例） }
  if not DaemonListSessions(AResultJson, Sessions, Doc, AErr) then
    Exit(False);
  { ArrayLen 是 UInt32：先转 Integer 再下界循环（空数组直接跳过，无下溢） }
  N := Integer(Sessions.ArrayLen);
  for I := 0 to N - 1 do
  begin
    Row := Sessions.ArrayGet(UInt32(I));
    if I > 0 then
      AText := AText + #10;
    AText := AText + DaemonRowStr(Row, 'id') + '  ' +
      DaemonRowStr(Row, 'status') + '  ' + DaemonRowStr(Row, 'display_title');
  end;
  Result := True;
end;

function DaemonListToJSON(const AResultJson: string; out AText, AErr: string): Boolean;
var
  Sessions: TJsonValue;
  Doc: IJsonDocument;
begin
  AText := '';
  if not DaemonListSessions(AResultJson, Sessions, Doc, AErr) then
    Exit(False);
  AText := '{"items":' + JsonStringify(Sessions) + ',"source":"daemon"}';
  Result := True;
end;

function DaemonSnapInt(const ARoot: TJsonValue; const AKey: string;
  out AValue: Int64): Boolean;
var
  V: TJsonValue;
begin
  Result := False;
  AValue := 0;
  if not (ARoot.IsValid and ARoot.IsObject) then
    Exit;
  V := ARoot.ObjectGet(AKey);
  if not (V.IsValid and (V.Kind = jnkInt)) then
    Exit;
  AValue := V.AsInt;
  Result := True;
end;

function DaemonSnapshotToPlain(const AResultJson, ASessionId: string;
  out AText, AErr: string): Boolean;
var
  Doc: IJsonDocument;
  Root: TJsonValue;
  State: string;
  Msgs, Events: Int64;
begin
  AText := '';
  AErr := '';
  Doc := JsonParse(AResultJson);
  if Doc.HasError then
  begin
    AErr := DaemonSnapshotNotJsonText;
    Exit(False);
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    AErr := DaemonSnapshotNotObjectText;
    Exit(False);
  end;
  State := DaemonRowStr(Root, 'state');
  if State = '' then
  begin
    AErr := DaemonSnapshotMissingStateText;
    Exit(False);
  end;
  if not DaemonSnapInt(Root, 'messages', Msgs) then
  begin
    AErr := DaemonSnapshotMissingMessagesText;
    Exit(False);
  end;
  if not DaemonSnapInt(Root, 'events', Events) then
  begin
    AErr := DaemonSnapshotMissingEventsText;
    Exit(False);
  end;
  AText := ASessionId + ' ' + State + ' msgs=' + IntToStr(Msgs) +
    ' events=' + IntToStr(Events);
  Result := True;
end;

function DaemonRulesToText(const AResultJson: string;
  out AText, AErr: string): Boolean;
var
  Doc: IJsonDocument;
  Root, Rules: TJsonValue;
begin
  AText := '';
  AErr := '';
  Doc := JsonParse(AResultJson);
  if Doc.HasError then
  begin
    AErr := DaemonRulesNotJsonText;
    Exit(False);
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    AErr := DaemonRulesNotObjectText;
    Exit(False);
  end;
  Rules := Root.ObjectGet('rules');
  if not Rules.IsValid or (Rules.Kind <> jnkString) then
  begin
    AErr := DaemonRulesMissingRulesText;
    Exit(False);
  end;
  AText := Rules.AsStr.ToString;
  Result := True;
end;

{ R898：meta.json 是**可重建缓存**（session CONTRACT §119：权威 =
  events.jsonl 重放）。缓存缺失/损坏时绝不能报 0——那是谎报（实测：删掉
  meta.json 后 `session state` 说 msgs=0 events=0，而同一会话 `export` 仍能
  完整重放出 2 条消息）。此处回退真源重放取真实值；真源也坏才诚实报 0/0
  （快照面 fail-soft，不抛）。 }
function LocalSnapshotCounts(const ASessId, AWorkspaceKey: string;
  out AMsgs, AEvents: Integer): Boolean;
var
  M: TSessionMeta;
  Err: string;
  Sess: TSession;
begin
  Result := False;
  AMsgs := 0;
  AEvents := 0;
  if TryPeekSessionMeta(Code888Home, AWorkspaceKey, ASessId, M, Err) then
  begin
    AMsgs := M.MessageCount;
    AEvents := M.EventCount;
    Exit(True);
  end;
  { 缓存不可用 → 真源重放（与 export/rewind 同一条 LoadSession 路径）。 }
  Sess := nil;
  try
    Sess := LoadSession(Code888Home, AWorkspaceKey, ASessId);
    AMsgs := Sess.MessageCount;
    AEvents := Sess.EventCount;
    Result := True;
  except
    on E: ESessionError do
      ;                    { 真源也坏：诚实 0/0，不抛 }
    on E: ESessionNotFound do
      ;
  end;
  Sess.Free;
end;

{ 只读 peek（坏档/缺席即最小行，不抛——调用方先判存在性定退出码，
  渲染层不抢存在性判定）。R898：缓存不可用时用真源重放补齐计数，
  不输出「看起来像空会话」的 0/0。 }
function LocalSnapshotToJson(const ASessId, AWorkspaceKey: string): string;
var
  M: TSessionMeta;
  Err: string;
  LMsgs, LEvents: Integer;
begin
  if TryPeekSessionMeta(Code888Home, AWorkspaceKey, ASessId, M, Err) then
    Result := MetaToJSON(M)
  else
  begin
    M := Default(TSessionMeta);
    M.Id := ASessId;
    M.WorkspaceKey := AWorkspaceKey;
    { 真源可用 → 填真实计数；不可用则保持 0（诚实：确实读不到）。 }
    if LocalSnapshotCounts(ASessId, AWorkspaceKey, LMsgs, LEvents) then
    begin
      M.MessageCount := LMsgs;
      M.EventCount := LEvents;
    end;
    Result := MetaToJSON(M);
  end;
end;

{ R898：plain 行以**传入的 ASessId** 开头（旧实现缓存命中时用 M.Id，
  两者不同源会出现「查 A 显示 B」）；计数经 LocalSnapshotCounts 取，
  缓存坏即真源重放，绝不谎报 0/0。 }
function LocalSnapshotToPlain(const ASessId, AWorkspaceKey: string): string;
var
  LMsgs, LEvents: Integer;
begin
  if LocalSnapshotCounts(ASessId, AWorkspaceKey, LMsgs, LEvents) then
    Result := ASessId + ' Idle msgs=' + IntToStr(LMsgs) +
      ' events=' + IntToStr(LEvents)
  else
    Result := ASessId + ' Idle msgs=0 events=0';
end;

end.
