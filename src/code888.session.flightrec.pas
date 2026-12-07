unit code888.session.flightrec;
{**
 * session.flightrec — 会话飞行记录器（确定性重放的数据面，R906）。
 *
 * 记什么：每个 turn 的**模型流**（TStreamDelta 全序列）+ 折叠后的 assistant
 * 消息 JSON + 思考时长列表。落盘在 `<session>/.replay/`，环形保留最近
 * kFlightRecRing 条（默认 16），单条上限 kFlightRecMaxBytes（默认 2 MiB）。
 *
 * 为什么：事件轨只存「折叠后的消息」，无法回答「同一模型流再折一次是否
 * 得到同一条消息」。记录原始流后，`session replay --verify` 可零网络重放
 * 并逐字节比对——这是 codex/opencode/grok 均未提供的产品能力（三仓产品
 * 路径都是「重建上下文 + 重新请求模型」）。
 *
 * 形状（两行，头小体大：list 只读首行）：
 *   行 1（头）：v / seq / assistant / site / delta_count / bytes / crc32 /
 *               hcrc32 / truncated（可选 reason）
 *   行 2（体）：deltas 数组 / think_ms 数组 / expected（折叠后的消息 JSON）
 *
 * 纪律：
 *  - 原子写（core WriteAtomic：临时文件 + rename），崩溃不留半写；
 *  - crc32 覆盖行 2；hcrc32 覆盖行 1（v2，含全部头字段），任一失配即拒
 *    （load 返回 False + reason，不猜）；v1 记录不再接受（fail-closed）；
 *  - 超限/坏 delta 一律写截断标记或拒载，绝不静默丢帧；
 *  - 记录器是**观测面**：任何失败都不得影响 turn（调用方吞异常）。
 *  - 不做工具执行重放：`--verify` 只证明「流 → 消息」折叠确定，工具副作用
 *    不在本单元承诺内（见 replay 契约）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.protocol.types;

const
  kFlightRecDir = '.replay';
  { 环形保留条数（最近 kFlightRecRing 个 turn）。 }
  kFlightRecRing = 16;
  { 单条 payload 上限（字节）；超出写截断标记，不写半条流。 }
  kFlightRecMaxBytes = 2 * 1024 * 1024;
  kFlightRecVersion = 2; { v2：头部 CRC（hcrc32）；v1 不再接受 }

type
  TFlightRecInfo = record
    Seq: Int64;
    Assistant: string;
    Site: string;
    DeltaCount: Integer;
    Bytes: Int64;
    Truncated: Boolean;
    { R909：头损坏（坏 JSON / v1 / hcrc 失配）仍进入列表，带可读原因；
      否则 --all 会把「有损坏」静默说成「没有记录」。 }
    Corrupt: Boolean;
    Reason: string;
    Path: string;
  end;
  TFlightRecInfoArray = array of TFlightRecInfo;

  TFlightRecTurn = record
    Info: TFlightRecInfo;
    Deltas: array of TStreamDelta;
    ThinkMs: TInt64Array;
    Expected: string;
  end;

{ 记录一个 turn 的模型流。APersistDir 空 / assistant 空 / 零 delta → False
  （非错误，调用方静默）。返回 True = 已原子落盘且未截断。 }
function FlightRecRecord(const APersistDir, AAssistantId, ASite: string;
  const AExpectedJson: string; const ADeltas: array of TStreamDelta;
  const AThinkMsList: array of Int64): Boolean;

{ 列出已记录条目（按 seq 降序；只读首行）。目录缺席/空 → 空数组。 }
function FlightRecList(const APersistDir: string): TFlightRecInfoArray;

{ R926/R930：按路径做完整性探针（只读；与 FlightRecLoad 共用 ParseHead/
  CrcHex/ParsePayload 单源）。True=头 + body CRC + deltas 全部可解析且
  折叠结果等于录制 expected；ACompareJson 非空时还要求折叠结果等于该
  会话真源 JSON（session verify 的 durable 对账）。
  False 时 AReason：bad_header / truncated:<why> / crc_mismatch /
  bad_payload / bad_delta:<err> / fold_failed:<err> /
  expected_mismatch at byte N / durable_mismatch at byte N；
  AInfo 填头信息（含 Path）。 }
function FlightRecProbe(const APath: string; out AInfo: TFlightRecInfo;
  out AReason: string; const ACompareJson: string = ''): Boolean;

{ 按 assistant id 载入（assistant 空 = 最近一条）。失败给 AReason：
  absent / truncated:<why> / crc_mismatch / bad_header / bad_payload /
  bad_delta:<err>。 }
function FlightRecLoad(const APersistDir, AAssistantId: string;
  out ATurn: TFlightRecTurn; out AReason: string): Boolean;

{ 折叠重放并逐字节比对（零网络）。成功 = 记录中的模型流重新折叠后与
  记录时的 assistant 消息 JSON 完全一致。ACompareJson 非空时再与会话
  真源（events.jsonl 折叠出的同 id 消息）对账（R907）。 }
function FlightRecVerify(const APersistDir, AAssistantId: string;
  out ADetail: string; const ACompareJson: string = ''): Boolean;

{ 目录路径（空 persist dir → ''；调用方可先判空）。 }
function FlightRecDir(const APersistDir: string): string;

implementation

uses
  nextpas.core.bytes.ops,
  nextpas.core.checksum.crc32,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.text.conv,
  code888.protocol.codec,
  code888.protocol.fold;

const
  kSeqNameLen = 26; { 'r' + 20 位 + '.json' }

function FlightRecDir(const APersistDir: string): string;
begin
  if Trim(APersistDir) = '' then
    Exit('');
  Result := PathJoin2(APersistDir, kFlightRecDir);
end;

function SeqFileName(const ASeq: Int64): string;
var
  S: string;
begin
  S := IntToStr(ASeq);
  while Length(S) < 20 do
    S := '0' + S;
  Result := 'r' + S + '.json';
end;

function SeqOfName(const AName: string; out ASeq: Int64): Boolean;
begin
  Result := False;
  ASeq := -1;
  if (Length(AName) <> kSeqNameLen) or (AName[1] <> 'r') or
    (Copy(AName, 22, 5) <> '.json') then
    Exit;
  ASeq := StrToInt64Def(Copy(AName, 2, 20), -1);
  Result := ASeq >= 0;
end;

{ 扫描目录：返回下一个 seq，并给出当前最旧文件名（用于环形淘汰）。 }
function ScanSlots(const ADir: string; out ACount: Integer;
  out AOldest: string): Int64;
var
  E: TDirEntryArray;
  I: Integer;
  S: Int64;
begin
  Result := 1;
  ACount := 0;
  AOldest := '';
  if not DirectoryExists(ADir) then
    Exit;
  E := ReadDir(ADir);
  for I := 0 to High(E) do
  begin
    if E[I].IsDir then
      Continue;
    if not SeqOfName(E[I].Name, S) then
      Continue;
    Inc(ACount);
    if (AOldest = '') or (E[I].Name < AOldest) then
      AOldest := E[I].Name;
    if S >= Result then
      Result := S + 1;
  end;
end;

{ 环形裁剪：保留最近 kFlightRecRing 条（写前调用，最坏逐个删到阈值下）。 }
procedure TrimRing(const ADir: string);
var
  N: Integer;
  Oldest: string;
begin
  repeat
    ScanSlots(ADir, N, Oldest);
    if (N >= kFlightRecRing) and (Oldest <> '') then
      Remove(PathJoin2(ADir, Oldest))
    else
      Break;
  until False;
end;

function HeaderJson(const AVersion: Integer; const ASeq: Int64;
  const AAssistant, ASite: string;
  ADeltaCount: Integer; ABytes: Int64; const ACrc, AHcrc: string;
  ATruncated: Boolean; const AReason: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('v'); B.Int(AVersion);
  B.Key('seq'); B.Int(ASeq);
  B.Key('assistant'); B.Str(AAssistant);
  B.Key('site'); B.Str(ASite);
  B.Key('delta_count'); B.Int(ADeltaCount);
  B.Key('bytes'); B.Int(ABytes);
  B.Key('crc32'); B.Str(ACrc);
  B.Key('hcrc32'); B.Str(AHcrc);
  B.Key('truncated'); B.Bool(ATruncated);
  if AReason <> '' then
  begin
    B.Key('reason'); B.Str(AReason);
  end;
  B.EndObject;
  Result := B.ToString();
end;

function CrcHex(const APayload: string): string; forward;
function FirstDiff(const A, B: string): Integer; forward;

{ 头部 CRC 单源：用占位 hcrc 重建与落盘完全同形的头，CRC32 覆盖全部头字段
  （含 v/seq/assistant/site/delta_count/bytes/crc32/truncated/reason）。
  读侧用解析出的字段同法重建，任何字段被篡改都会失配。 }
function HeaderCrcOf(const AVersion: Integer; const ASeq: Int64;
  const AAssistant, ASite: string; ADeltaCount: Integer; ABytes: Int64;
  const ACrc: string; ATruncated: Boolean; const AReason: string): string;
var
  H: string;
begin
  H := HeaderJson(AVersion, ASeq, AAssistant, ASite, ADeltaCount, ABytes,
    ACrc, '00000000', ATruncated, AReason);
  Result := CrcHex(H);
end;

function PayloadJson(const AExpectedJson: string;
  const ADeltas: array of TStreamDelta;
  const AThinkMsList: array of Int64): string;
var
  B: IJsonBuilder;
  I: Integer;
begin
  B := JsonBuilder(1024);
  B.BeginObject;
  B.Key('deltas');
  B.BeginArray;
  for I := 0 to High(ADeltas) do
    B.RawJson(StreamDeltaToJSON(ADeltas[I]));
  B.EndArray;
  B.Key('think_ms');
  B.BeginArray;
  for I := 0 to High(AThinkMsList) do
    B.Int(AThinkMsList[I]);
  B.EndArray;
  B.Key('expected');
  B.Str(AExpectedJson);
  B.EndObject;
  Result := B.ToString();
end;

function CrcHex(const APayload: string): string;
begin
  if APayload = '' then
    Exit('00000000');
  Result := IntToHex(Crc32Of(APayload[1], SizeUInt(Length(APayload))), 8);
end;

function FlightRecRecord(const APersistDir, AAssistantId, ASite: string;
  const AExpectedJson: string; const ADeltas: array of TStreamDelta;
  const AThinkMsList: array of Int64): Boolean;
var
  Dir, Path, Hdr, Payload, Text: string;
  Seq: Int64;
  N: Integer;
  Oldest: string;
begin
  Result := False;
  Dir := FlightRecDir(APersistDir);
  if (Dir = '') or (Trim(AAssistantId) = '') or (Length(ADeltas) = 0) then
    Exit;
  try
    if not DirectoryExists(Dir) then
      MkdirAll(Dir, PermDirDefault);
    TrimRing(Dir);
    Seq := ScanSlots(Dir, N, Oldest);
    Path := PathJoin2(Dir, SeqFileName(Seq));
    Payload := PayloadJson(AExpectedJson, ADeltas, AThinkMsList);
    if Int64(Length(Payload)) > kFlightRecMaxBytes then
    begin
      { 超限：写可见的截断标记，不写半条流（replay 如实拒绝）。 }
      Hdr := HeaderJson(kFlightRecVersion, Seq, AAssistantId, ASite,
        Length(ADeltas), Int64(Length(Payload)), '',
        HeaderCrcOf(kFlightRecVersion, Seq, AAssistantId, ASite,
          Length(ADeltas), Int64(Length(Payload)), '', True, 'too_large'),
        True, 'too_large');
      WriteAtomic(Path, StringToBytes(Hdr + #10), PermDefault);
      Exit;
    end;
    Hdr := HeaderJson(kFlightRecVersion, Seq, AAssistantId, ASite,
      Length(ADeltas), Int64(Length(Payload)), CrcHex(Payload),
      HeaderCrcOf(kFlightRecVersion, Seq, AAssistantId, ASite,
        Length(ADeltas), Int64(Length(Payload)), CrcHex(Payload), False, ''),
      False, '');
    Text := Hdr + #10 + Payload;
    WriteAtomic(Path, StringToBytes(Text), PermDefault);
    Result := True;
  except
    on E: TObject do
      Result := False;
  end;
end;

type
  TFlightRecHead = record
    Seq: Int64;
    Assistant: string;
    Site: string;
    DeltaCount: Integer;
    Bytes: Int64;
    Crc: string;
    Hcrc: string;
    Truncated: Boolean;
    Reason: string;
    { 解析失败分类：bad_header / unsupported_version / header_crc_mismatch }
    FailReason: string;
  end;

function ParseHead(const AJson: string; out AHead: TFlightRecHead): Boolean;
var
  Doc: IJsonDocument;
  Root, V: TJsonValue;
begin
  Result := False;
  AHead := Default(TFlightRecHead);
  Doc := JsonParse(AJson);
  if Doc.HasError then
  begin
    AHead.FailReason := 'bad_header';
    Exit;
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    AHead.FailReason := 'bad_header';
    Exit;
  end;
  V := Root.ObjectGet('v');
  if not V.IsValid or (V.AsInt <> kFlightRecVersion) then
  begin
    AHead.FailReason := 'unsupported_version';
    Exit;
  end;
  V := Root.ObjectGet('seq');
  if V.IsValid then
    AHead.Seq := V.AsInt;
  V := Root.ObjectGet('assistant');
  if V.IsValid then
    AHead.Assistant := V.AsStr.ToString;
  V := Root.ObjectGet('site');
  if V.IsValid then
    AHead.Site := V.AsStr.ToString;
  V := Root.ObjectGet('delta_count');
  if V.IsValid then
    AHead.DeltaCount := V.AsInt;
  V := Root.ObjectGet('bytes');
  if V.IsValid then
    AHead.Bytes := V.AsInt;
  V := Root.ObjectGet('crc32');
  if V.IsValid then
    AHead.Crc := V.AsStr.ToString;
  V := Root.ObjectGet('hcrc32');
  if not V.IsValid then
  begin
    AHead.FailReason := 'bad_header';
    Exit;
  end;
  AHead.Hcrc := V.AsStr.ToString;
  V := Root.ObjectGet('truncated');
  if V.IsValid then
    AHead.Truncated := V.AsBool;
  V := Root.ObjectGet('reason');
  if V.IsValid then
    AHead.Reason := V.AsStr.ToString;
  if AHead.Hcrc <> HeaderCrcOf(kFlightRecVersion, AHead.Seq, AHead.Assistant,
    AHead.Site, AHead.DeltaCount, AHead.Bytes, AHead.Crc, AHead.Truncated,
    AHead.Reason) then
  begin
    AHead.FailReason := 'header_crc_mismatch';
    Exit;
  end;
  Result := True;
end;

{ 读文件并拆两行（首行头、余下 body）。 }
function ReadTwoLines(const APath: string; out AHead, ABody: string): Boolean;
var
  Text: string;
  P: Integer;
begin
  Result := False;
  AHead := '';
  ABody := '';
  try
    Text := ReadFileText(APath);
  except
    on E: TObject do
      Exit;
  end;
  P := Pos(#10, Text);
  if P = 0 then
  begin
    AHead := Text;
    Exit(True);
  end;
  AHead := Copy(Text, 1, P - 1);
  ABody := Copy(Text, P + 1, Length(Text) - P);
  Result := True;
end;

function FlightRecList(const APersistDir: string): TFlightRecInfoArray;
var
  Dir: string;
  E: TDirEntryArray;
  I, N: Integer;
  S: Int64;
  Head, Body: string;
  H: TFlightRecHead;
  Tmp: TFlightRecInfo;
begin
  Result := nil;
  Dir := FlightRecDir(APersistDir);
  if (Dir = '') or (not DirectoryExists(Dir)) then
    Exit;
  E := ReadDir(Dir);
  N := 0;
  SetLength(Result, Length(E));
  for I := 0 to High(E) do
  begin
    if E[I].IsDir or (not SeqOfName(E[I].Name, S)) then
      Continue;
    Tmp := Default(TFlightRecInfo);
    Tmp.Seq := S;
    Tmp.Path := PathJoin2(Dir, E[I].Name);
    if not ReadTwoLines(Tmp.Path, Head, Body) then
    begin
      Tmp.Corrupt := True;
      Tmp.Reason := 'bad_header';
      Result[N] := Tmp;
      Inc(N);
      Continue;
    end;
    if not ParseHead(Head, H) then
    begin
      { R909：坏头必须可见；否则 --all 会把「有损坏」说成「没有记录」。 }
      Tmp.Corrupt := True;
      Tmp.Seq := H.Seq;
      if H.Seq = 0 then
        Tmp.Seq := S;
      Tmp.Assistant := H.Assistant;
      Tmp.Reason := H.FailReason;
      Result[N] := Tmp;
      Inc(N);
      Continue;
    end;
    Tmp.Seq := H.Seq;
    Tmp.Assistant := H.Assistant;
    Tmp.Site := H.Site;
    Tmp.DeltaCount := H.DeltaCount;
    Tmp.Bytes := H.Bytes;
    Tmp.Truncated := H.Truncated;
    Tmp.Reason := H.Reason;
    Result[N] := Tmp;
    Inc(N);
  end;
  SetLength(Result, N);
  { 按 seq 降序（最近在前）；插入排序（≤16 条）。 }
  for I := 1 to High(Result) do
  begin
    Tmp := Result[I];
    N := I - 1;
    while (N >= 0) and (Result[N].Seq < Tmp.Seq) do
    begin
      Result[N + 1] := Result[N];
      Dec(N);
    end;
    Result[N + 1] := Tmp;
  end;
end;

function FindRecording(const ADir, AAssistantId: string;
  out APath: string): Boolean;
var
  E: TDirEntryArray;
  I, Best, BadMatch, Opaque, Healthy: Integer;
  S, BestSeq, BadSeq, OpaqueSeq: Int64;
  Head, Body: string;
  H: TFlightRecHead;
  HeadOk, ParseOk: Boolean;
begin
  Result := False;
  APath := '';
  Best := -1;
  BadMatch := -1;
  Opaque := -1;
  Healthy := 0;
  BestSeq := -1;
  BadSeq := -1;
  OpaqueSeq := -1;
  if not DirectoryExists(ADir) then
    Exit;
  E := ReadDir(ADir);
  for I := 0 to High(E) do
  begin
    if E[I].IsDir or (not SeqOfName(E[I].Name, S)) then
      Continue;
    HeadOk := ReadTwoLines(PathJoin2(ADir, E[I].Name), Head, Body);
    ParseOk := False;
    if HeadOk then
      ParseOk := ParseHead(Head, H);
    if ParseOk then
    begin
      Inc(Healthy);
      if ((AAssistantId = '') or (H.Assistant = AAssistantId)) and
        (H.Seq > BestSeq) then
      begin
        BestSeq := H.Seq;
        Best := I;
      end;
      Continue;
    end;
    { 头损坏：若 assistant 仍可辨认且与请求 id 匹配，优先保留候选；
      完全不可辨认的坏档只在「没有可读记录 / 查最近一条」时兜底。
      两种情况都让 Load 报损坏原因，绝不伪装成 absent。 }
    if (AAssistantId <> '') and HeadOk and (H.Assistant = AAssistantId) then
    begin
      if S > BadSeq then
      begin
        BadSeq := S;
        BadMatch := I;
      end;
    end
    else if ((AAssistantId = '') or (not HeadOk) or (H.Assistant = '')) and
      (S > OpaqueSeq) then
    begin
      OpaqueSeq := S;
      Opaque := I;
    end;
  end;
  if Best < 0 then
    Best := BadMatch;
  if (Best < 0) and ((AAssistantId = '') or (Healthy = 0)) then
    Best := Opaque;
  if Best >= 0 then
  begin
    APath := PathJoin2(ADir, E[Best].Name);
    Result := True;
  end;
end;

function ParsePayload(const APayload, AAssistantId: string;
  const AHead: TFlightRecHead; out ATurn: TFlightRecTurn;
  out AReason: string): Boolean;
var
  Doc: IJsonDocument;
  Root, V, E: TJsonValue;
  I: Integer;
  D: TStreamDelta;
  Err: string;
begin
  Result := False;
  ATurn := Default(TFlightRecTurn);
  Doc := JsonParse(APayload);
  if Doc.HasError then
  begin
    AReason := 'bad_payload';
    Exit;
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    AReason := 'bad_payload';
    Exit;
  end;
  V := Root.ObjectGet('deltas');
  if not V.IsValid or (V.Kind <> jnkArray) then
  begin
    AReason := 'bad_payload';
    Exit;
  end;
  SetLength(ATurn.Deltas, V.ArrayLen);
  for I := 0 to V.ArrayLen - 1 do
  begin
    E := V.ArrayGet(I);
    if not TryStreamDeltaFromJSON(JsonStringify(E), D, Err) then
    begin
      AReason := 'bad_delta:' + Err;
      Exit;
    end;
    ATurn.Deltas[I] := D;
  end;
  V := Root.ObjectGet('think_ms');
  if V.IsValid and (V.Kind = jnkArray) then
  begin
    SetLength(ATurn.ThinkMs, V.ArrayLen);
    for I := 0 to V.ArrayLen - 1 do
      ATurn.ThinkMs[I] := V.ArrayGet(I).AsInt;
  end;
  V := Root.ObjectGet('expected');
  if V.IsValid then
    ATurn.Expected := V.AsStr.ToString;
  ATurn.Info.Seq := AHead.Seq;
  ATurn.Info.Assistant := AHead.Assistant;
  ATurn.Info.Site := AHead.Site;
  ATurn.Info.DeltaCount := AHead.DeltaCount;
  ATurn.Info.Bytes := AHead.Bytes;
  ATurn.Info.Truncated := False;
  AReason := '';
  Result := True;
end;

function FlightRecProbe(const APath: string; out AInfo: TFlightRecInfo;
  out AReason: string; const ACompareJson: string): Boolean;
var
  Head, Body: string;
  H: TFlightRecHead;
  Turn: TFlightRecTurn;
  M: TMessage;
  Err, Actual: string;
begin
  AInfo := Default(TFlightRecInfo);
  AInfo.Path := APath;
  AReason := 'bad_header';
  Result := False;
  if not ReadTwoLines(APath, Head, Body) then
    Exit;
  if not ParseHead(Head, H) then
  begin
    AInfo.Corrupt := True;
    AInfo.Seq := H.Seq;
    AInfo.Assistant := H.Assistant;
    AInfo.Reason := H.FailReason;
    if H.FailReason <> '' then
      AReason := H.FailReason;
    Exit;
  end;
  AInfo.Seq := H.Seq;
  AInfo.Assistant := H.Assistant;
  AInfo.Site := H.Site;
  AInfo.DeltaCount := H.DeltaCount;
  AInfo.Bytes := H.Bytes;
  AInfo.Truncated := H.Truncated;
  AInfo.Reason := H.Reason;
  if H.Truncated then
  begin
    AReason := 'truncated:' + H.Reason;
    Exit;
  end;
  if CrcHex(Body) <> UpperCase(H.Crc) then
  begin
    AReason := 'crc_mismatch';
    Exit;
  end;
  if not ParsePayload(Body, H.Assistant, H, Turn, AReason) then
  begin
    if AReason = '' then
      AReason := 'bad_payload';
    Exit;
  end;
  { R928：body 可解析不等于可回放——与 FlightRecVerify/session replay 同判据：
    deltas 折叠结果必须等于录制里的 expected。旧实现只看 body 解析，写入方
    写错 expected / 录制被重写（CRC 自洽）时 verify 仍报 headers_ok。 }
  if not FoldStreamDeltas(Turn.Deltas, H.Assistant, M, Err, Turn.ThinkMs) then
  begin
    AReason := 'fold_failed:' + Err;
    Exit;
  end;
  { Cancelled turns legitimately carry cancelled:true in the recorded expected;
    the stream fold cannot infer it. Preserve the recorded flag before compare. }
  if Pos('"cancelled":true', Turn.Expected) > 0 then
    M.Cancelled := True
  else
    M.Cancelled := False;
  Actual := MessageToJSON(M);
  if Actual <> Turn.Expected then
  begin
    AReason := 'expected_mismatch at byte ' +
      IntToStr(FirstDiff(Turn.Expected, Actual)) +
      ' (expected ' + IntToStr(Length(Turn.Expected)) + 'B actual ' +
      IntToStr(Length(Actual)) + 'B)';
    Exit;
  end;
  { R930：录制自洽不等于该会话事实；与 replay --against-session 同判据
    对账调用方给的真源 JSON，首差字节同源。 }
  if (ACompareJson <> '') and (Actual <> ACompareJson) then
  begin
    AReason := 'durable_mismatch at byte ' +
      IntToStr(FirstDiff(ACompareJson, Actual));
    Exit;
  end;
  Result := True;
end;

function FlightRecLoad(const APersistDir, AAssistantId: string;
  out ATurn: TFlightRecTurn; out AReason: string): Boolean;
var
  Dir, Path, Head, Body: string;
  H: TFlightRecHead;
begin
  Result := False;
  ATurn := Default(TFlightRecTurn);
  AReason := 'absent';
  Dir := FlightRecDir(APersistDir);
  if Dir = '' then
    Exit;
  if not FindRecording(Dir, AAssistantId, Path) then
    Exit;
  if not ReadTwoLines(Path, Head, Body) then
    Exit;
  if not ParseHead(Head, H) then
  begin
    AReason := H.FailReason;
    if AReason = '' then
      AReason := 'bad_header';
    Exit;
  end;
  if H.Truncated then
  begin
    AReason := 'truncated:' + H.Reason;
    Exit;
  end;
  if CrcHex(Body) <> UpperCase(H.Crc) then
  begin
    AReason := 'crc_mismatch';
    Exit;
  end;
  Result := ParsePayload(Body, H.Assistant, H, ATurn, AReason);
  if Result then
    ATurn.Info.Path := Path;
end;

function FirstDiff(const A, B: string): Integer;
var
  I, N: Integer;
begin
  N := Length(A);
  if Length(B) < N then
    N := Length(B);
  for I := 1 to N do
    if A[I] <> B[I] then
      Exit(I);
  Result := N + 1;
end;

function FlightRecVerify(const APersistDir, AAssistantId: string;
  out ADetail: string; const ACompareJson: string): Boolean;
var
  T: TFlightRecTurn;
  Reason, Err, Actual: string;
  M: TMessage;
  I: Integer;
begin
  Result := False;
  ADetail := '';
  if not FlightRecLoad(APersistDir, AAssistantId, T, Reason) then
  begin
    ADetail := 'load_failed:' + Reason;
    Exit;
  end;
  if not FoldStreamDeltas(T.Deltas, T.Info.Assistant, M, Err, T.ThinkMs) then
  begin
    ADetail := 'fold_failed:' + Err;
    Exit;
  end;
  if Pos('"cancelled":true', T.Expected) > 0 then
    M.Cancelled := True
  else
    M.Cancelled := False;
  Actual := MessageToJSON(M);
  if Actual <> T.Expected then
  begin
    I := FirstDiff(T.Expected, Actual);
    ADetail := 'mismatch at byte ' + IntToStr(I) + ' (expected ' +
      IntToStr(Length(T.Expected)) + 'B actual ' + IntToStr(Length(Actual)) + 'B)';
    Exit;
  end;
  { R907：与会话真源对账（可选）。记录体折叠结果必须与 events.jsonl 折叠
    出的同 id 消息逐字节一致；否则记录虽然自洽，却已不是该会话的事实。 }
  if (ACompareJson <> '') and (Actual <> ACompareJson) then
  begin
    I := FirstDiff(ACompareJson, Actual);
    ADetail := 'durable_mismatch at byte ' + IntToStr(I) + ' (track ' +
      IntToStr(Length(ACompareJson)) + 'B folded ' + IntToStr(Length(Actual)) + 'B)';
    Exit;
  end;
  ADetail := 'ok turn=' + T.Info.Assistant + ' deltas=' +
    IntToStr(Length(T.Deltas));
  Result := True;
end;

end.
