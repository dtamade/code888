unit code888.tools.memory;

{**
 * tools/memory — 跨会话记忆最小闭环（K6.2，tools 单模块；默认关）。
 * 注：本单元与执行内存帽（`tools.exec_mem_limit_mb` / `ExecRun` /
 * `ICommand.MemoryLimitBytes`）无关——命名 `memory` 指会话记忆，非进程内存帽。
 *
 * 最小链：observation→chunk→index→search→carryover（对标 consolidation
 * 思想，不做 watcher 常驻）；决策可解释落轨（`EK_MEMORY_RECALLED` 事件，
 * 沿 D34 决策事件模式：chunk_ids + reason）。
 *
 * 默认关：未 `MemSetEnabled(True)` 时 Remember/Search/Carryover 全空操作
 * （零行为变更，零回归）。存储路径版本化：`<base>/v1/chunks.json`
 * （整库 JSON/mill 毫秒级小库；大库 bench 列后继）。
 *
 * 分层：本单元可用 session（tools=2 → session=1 朝内）；session 不反向
 * 依赖本单元——落轨经公开 `TSession.AppendEvent` + 本单元纯构造
 * `MemDecisionEvent`，payload 经 core.json 组装（tools.search 同面）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  code888.protocol;

const
  kMemoryStoreVersion = 'v1';
  kMemoryStoreFile = 'chunks.json';
  kMemoryMaxChunkChars = 500;   { 单 chunk 字符帽（超长观察切段） }
  kMemoryMaxChunks = 1000;      { 库容量帽（超量丢最旧，O(1) 均摊） }
  kMemoryMaxCarryChars = 2000;  { carryover 文本帽（防提示词淹没） }

type
  TMemChunk = record
    Id: string;              { 'mem-<seq>'（库内稳定） }
    Text: string;
  end;
  TMemChunkArray = array of TMemChunk;

  { carryover 决策（可解释：命中 id + 理由 + 拼装文本） }
  TMemDecision = record
    ChunkIds: TStringArray;
    Reason: string;
    Text: string;            { 新会话上下文块（空=无可带） }
  end;

{ 总开关（默认关；关时 Remember/Search/Carryover 全空操作） }
procedure MemSetEnabled(AOn: Boolean);
function MemEnabled: Boolean;

{ 观察切段（纯函数：按空行/长度切 ≤500 字段；空输入=nil） }
function MemChunkText(const AText: string): TStringArray;
{ 写入（关即 False；开则入库 + Id 回填；超帽丢最旧） }
function MemRemember(var AStore: TMemChunkArray; const AText: string): Boolean;
{ 检索（关/空库=nil；大小写不敏感包含；位置早 + 段短者前；AMax<=0 即 10） }
function MemSearch(const AStore: array of TMemChunk; const AQuery: string;
  AMax: Integer): TMemChunkArray;
{ carryover 决策（关/零命中即空决策；命中拼 `## 上下文记忆` 块 + 截帽） }
function MemCarryover(const AStore: array of TMemChunk; const AQuery: string;
  AMax: Integer): TMemDecision;
{ 决策事件（纯构造：EK_MEMORY_RECALLED + {chunk_ids, reason}；D34 模式） }
function MemDecisionEvent(const AId, ATs: string;
  const ADecision: TMemDecision): TEvent;

{ 版本化持久（<base>/v1/chunks.json；base 空即 False；坏文件 False 不抛） }
function MemSave(const ABase: string;
  const AStore: array of TMemChunk): Boolean;
function MemLoad(const ABase: string;
  out AStore: TMemChunkArray): Boolean;

implementation

uses
  nextpas.core.exception,
  nextpas.core.json.builder,
  nextpas.core.text.conv,
  nextpas.core.fs,
  nextpas.core.path;

var
  GEnabled: Boolean = False;
  GSeq: Integer = 0;

procedure MemSetEnabled(AOn: Boolean);
begin
  GEnabled := AOn;
end;

function MemEnabled: Boolean;
begin
  Result := GEnabled;
end;

function MemChunkText(const AText: string): TStringArray;
var
  LCur: string;
  I, LStart: Integer;

  procedure Flush;
  var
    S: string;
  begin
    S := Trim(LCur);
    if S = '' then
      Exit;
    while Length(S) > kMemoryMaxChunkChars do
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Copy(S, 1, kMemoryMaxChunkChars);
      Delete(S, 1, kMemoryMaxChunkChars);
    end;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := S;
    LCur := '';
  end;

begin
  Result := nil;
  LCur := '';
  LStart := 1;
  I := 1;
  while I <= Length(AText) do
  begin
    if (AText[I] = #10) and (I + 1 <= Length(AText)) and (AText[I + 1] = #10) then
    begin
      LCur := LCur + Copy(AText, LStart, I - LStart);
      Flush;
      Inc(I, 2);
      LStart := I;
      Continue;
    end;
    Inc(I);
  end;
  LCur := LCur + Copy(AText, LStart, MaxInt);
  Flush;
end;

function MemRemember(var AStore: TMemChunkArray; const AText: string): Boolean;
var
  LParts: TStringArray;
  I, N: Integer;
begin
  Result := False;
  if not GEnabled then
    Exit;
  LParts := MemChunkText(AText);
  if Length(LParts) = 0 then
    Exit;
  for I := 0 to High(LParts) do
  begin
    Inc(GSeq);
    N := Length(AStore);
    SetLength(AStore, N + 1);
    AStore[N].Id := 'mem-' + IntToStr(GSeq);
    AStore[N].Text := LParts[I];
  end;
  while Length(AStore) > kMemoryMaxChunks do
    Delete(AStore, 0, 1);
  Result := True;
end;

function MemScoreChunk(const AText, ANeedle: string): Integer;
var
  P: Integer;
begin
  P := Pos(ANeedle, LowerCase(AText));
  if P <= 0 then
    Exit(-1);
  Result := P * 4 + Length(AText);
end;

function MemSearch(const AStore: array of TMemChunk; const AQuery: string;
  AMax: Integer): TMemChunkArray;
var
  LNeedle: string;
  LIdx: array of Integer;
  LScores: array of Integer;
  I, J, N, LCount: Integer;
  LTmp: Integer;
  LTmpScore: Integer;
begin
  Result := nil;
  if not GEnabled then
    Exit;
  if AMax <= 0 then
    AMax := 10;
  LNeedle := LowerCase(Trim(AQuery));
  if LNeedle = '' then
    Exit;
  N := Length(AStore);
  SetLength(LIdx, N);
  SetLength(LScores, N);
  LCount := 0;
  for I := 0 to N - 1 do
  begin
    J := MemScoreChunk(AStore[I].Text, LNeedle);
    if J < 0 then
      Continue;
    LIdx[LCount] := I;
    LScores[LCount] := J;
    Inc(LCount);
  end;
  for I := 1 to LCount - 1 do
  begin
    LTmp := LIdx[I];
    LTmpScore := LScores[I];
    J := I - 1;
    while (J >= 0) and (LScores[J] > LTmpScore) do
    begin
      LIdx[J + 1] := LIdx[J];
      LScores[J + 1] := LScores[J];
      Dec(J);
    end;
    LIdx[J + 1] := LTmp;
    LScores[J + 1] := LTmpScore;
  end;
  if LCount > AMax then
    LCount := AMax;
  SetLength(Result, LCount);
  for I := 0 to LCount - 1 do
    Result[I] := AStore[LIdx[I]];
end;

function MemCarryover(const AStore: array of TMemChunk; const AQuery: string;
  AMax: Integer): TMemDecision;
var
  LHits: TMemChunkArray;
  I: Integer;
  S: string;
begin
  Result.ChunkIds := nil;
  Result.Reason := '';
  Result.Text := '';
  if not GEnabled then
    Exit;
  if AMax <= 0 then
    AMax := 10;
  LHits := MemSearch(AStore, AQuery, AMax);
  if Length(LHits) = 0 then
    Exit;
  SetLength(Result.ChunkIds, Length(LHits));
  S := '## 上下文记忆' + #10;
  for I := 0 to High(LHits) do
  begin
    Result.ChunkIds[I] := LHits[I].Id;
    S := S + '- ' + LHits[I].Text + #10;
    if Length(S) > kMemoryMaxCarryChars then
      Break;
  end;
  if Length(S) > kMemoryMaxCarryChars then
    S := Copy(S, 1, kMemoryMaxCarryChars) + '…';
  Result.Reason := 'recall:' + Trim(AQuery) + ' hits=' +
    IntToStr(Length(Result.ChunkIds));
  Result.Text := S;
end;

function MemDecisionEvent(const AId, ATs: string;
  const ADecision: TMemDecision): TEvent;
var
  B: IJsonBuilder;
  I: Integer;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('chunk_ids');
  B.BeginArray;
  for I := 0 to High(ADecision.ChunkIds) do
    B.Str(ADecision.ChunkIds[I]);
  B.EndArray;
  B.Key('reason');
  B.Str(ADecision.Reason);
  B.EndObject;
  Result := MakeEvent(AId, ATs, 'tools', EK_MEMORY_RECALLED, B.ToString);
end;

function MemStorePath(const ABase: string): string;
begin
  Result := PathJoin(PathJoin(ABase, kMemoryStoreVersion), kMemoryStoreFile);
end;

function MemSave(const ABase: string;
  const AStore: array of TMemChunk): Boolean;
var
  B: IJsonBuilder;
  I: Integer;
  LDir: string;
begin
  Result := False;
  if ABase = '' then
    Exit;
  LDir := PathJoin(ABase, kMemoryStoreVersion);
  try
    MkdirAll(LDir, PermDirDefault);
  except
    on E: Exception do
      Exit;
  end;
  B := JsonBuilder(1024);
  B.BeginArray;
  for I := 0 to High(AStore) do
  begin
    B.BeginObject;
    B.Key('id');
    B.Str(AStore[I].Id);
    B.Key('text');
    B.Str(AStore[I].Text);
    B.EndObject;
  end;
  B.EndArray;
  try
    WriteFileText(MemStorePath(ABase), B.ToString);
  except
    on E: Exception do
      Exit;
  end;
  Result := True;
end;

function MemLoad(const ABase: string;
  out AStore: TMemChunkArray): Boolean;
var
  Doc: IJsonDocument;
  Root, Item, V: TJsonValue;
  I: Integer;
  S: string;
begin
  Result := False;
  AStore := nil;
  if ABase = '' then
    Exit;
  try
    if not FileExists(MemStorePath(ABase)) then
    begin
      Result := True;
      Exit;
    end;
    S := ReadFileText(MemStorePath(ABase));
  except
    on E: Exception do
      Exit;
  end;
  if not TryJsonParse(S, Doc) or (Doc = nil) or Doc.HasError then
    Exit;
  Root := Doc.Root;
  if not Root.IsArray then
    Exit;
  SetLength(AStore, Root.ArrayLen);
  for I := 0 to Root.ArrayLen - 1 do
  begin
    Item := Root.ArrayGet(I);
    V := Item.ObjectGet('id');
    if V.IsValid and V.IsStr then
      AStore[I].Id := V.AsStr.ToString
    else
      AStore[I].Id := '';
    V := Item.ObjectGet('text');
    if V.IsValid and V.IsStr then
      AStore[I].Text := V.AsStr.ToString
    else
      AStore[I].Text := '';
  end;
  Result := True;
end;

end.
