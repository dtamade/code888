{ code888.server.eventstream — 事件流协议编解码（P2-161 W4）。

  append-only 扩展（旧客户端忽略新字段/新方法）：
    - 方法 `code888/event/stream`：请求 params
        {sessionId!, cursor?, max?}
      result
        {cursor, reset, heartbeat, tsMs, snapshot?, events:[...]}
      events 行 {seq, kind, payload?, isReplay}
    - 事件原文 `code888/event` 帧不增字段（旧路径零变）；stream 是独立读面。

  cursor 语义：
    - 每 session 单调 seq（server.eventhub 分配）；
    - 请求 cursor=0 → 首帧快照（reset=false，cursor=快照边界）；
    - 请求 cursor>0 且仍在 256 环内 → 回放 cursor 之后的事件（isReplay=true）；
    - cursor 过期/大于服务端 seq → reset=true + 快照（调用方清 dedupe）。

  `isReplay` 只用于 stream 回放帧；`turn/run` 既有 replay 语义
  （ResumeReplayShouldDedup）不动，两套命名空间互不读取。

  纯面：本单元零 IO、零线程，server/TUI 共用同一编解码（不自研第二 codec）。

  禁止 uses FPC RTL。 }
unit code888.server.eventstream;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.text,
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.json.builder;

const
  kEventStreamMethod = 'code888/event/stream';
  kEventStreamDefaultMax = 64;
  kEventStreamMaxMax = 256;

type
  TEventStreamEvent = record
    Seq: Int64;
    Kind: string;
    Payload: string;
    IsReplay: Boolean;
  end;

  TEventStreamEvents = array of TEventStreamEvent;

  { MC2：hub 代际（daemon 重启判别；旧端忽略，新端请求回送）。 }
  TEventStreamReply = record
    Cursor: Int64;
    Reset: Boolean;
    Heartbeat: Boolean;
    TsMs: Int64;
    Epoch: string;
    HasSnapshot: Boolean;
    { MC2：快照与边界 cursor 是否精确一致（发布屏障 seqlock 收敛）。 }
    SnapshotExact: Boolean;
    Snapshot: string;
    Events: TEventStreamEvents;
  end;

{ 请求 params 构造（cursor 恒送；max<=0 不送，服务端取默认）。
  Ex 版带 hub epoch（空=旧客户端语义，服务端不做代际判别）。 }
function EventStreamParamsJsonEx(const ASessionId: string; ACursor: Int64;
  AMax: Integer; const AEpoch: string): string;
function EventStreamParamsJson(const ASessionId: string; ACursor: Int64;
  AMax: Integer): string;

{ 请求 params 解析：sessionId 必需；cursor 缺省 0；max 缺省/越界收敛到
  [1, kEventStreamMaxMax]；epoch 缺省空。坏 JSON/根非对象/缺 sessionId → False。 }
function ParseEventStreamParamsEx(const AJson: string; out ASessionId: string;
  out ACursor: Int64; out AMax: Integer; out AEpoch: string): Boolean;
function ParseEventStreamParams(const AJson: string; out ASessionId: string;
  out ACursor: Int64; out AMax: Integer): Boolean;

{ result 编码（snapshot 为 raw JSON 原文；payload 非空即 raw JSON）。 }
function EncodeEventStreamReply(const AReply: TEventStreamReply): string;

{ result 解析：cursor 必需 int；其余键容错缺省。坏行/缺 cursor → False。 }
function ParseEventStreamReply(const AJson: string; out AReply: TEventStreamReply): Boolean;

implementation

function EventStreamParamsJsonEx(const ASessionId: string; ACursor: Int64;
  AMax: Integer; const AEpoch: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('sessionId');
  B.Str(ASessionId);
  B.Key('cursor');
  B.Int(ACursor);
  if AMax > 0 then
  begin
    B.Key('max');
    B.Int(AMax);
  end;
  if AEpoch <> '' then
  begin
    B.Key('epoch');
    B.Str(AEpoch);
  end;
  B.EndObject;
  Result := B.ToString;
end;

function EventStreamParamsJson(const ASessionId: string; ACursor: Int64;
  AMax: Integer): string;
begin
  Result := EventStreamParamsJsonEx(ASessionId, ACursor, AMax, '');
end;

function ParseEventStreamParamsEx(const AJson: string; out ASessionId: string;
  out ACursor: Int64; out AMax: Integer; out AEpoch: string): Boolean;
var
  Doc: IJsonDocument;
  Root, V: TJsonValue;
  LMax: Int64;
begin
  ASessionId := '';
  ACursor := 0;
  AMax := kEventStreamDefaultMax;
  AEpoch := '';
  Result := False;
  if Trim(AJson) = '' then
    Exit;
  Doc := JsonParse(AJson);
  if Doc.HasError then
    Exit;
  Root := Doc.Root;
  if not Root.IsObject then
    Exit;
  V := Root.ObjectGet('sessionId');
  if (not V.IsValid) or (V.Kind <> jnkString) then
    Exit;
  ASessionId := V.AsStr.ToString;
  if ASessionId = '' then
    Exit;
  V := Root.ObjectGet('cursor');
  if V.IsValid and V.IsInt then
    ACursor := V.AsInt;
  V := Root.ObjectGet('max');
  if V.IsValid and V.IsInt then
  begin
    LMax := V.AsInt;
    if LMax < 1 then
      AMax := 1
    else if LMax > kEventStreamMaxMax then
      AMax := kEventStreamMaxMax
    else
      AMax := Integer(LMax);
  end;
  V := Root.ObjectGet('epoch');
  if V.IsValid and (V.Kind = jnkString) then
    AEpoch := V.AsStr.ToString;
  Result := True;
end;

function ParseEventStreamParams(const AJson: string; out ASessionId: string;
  out ACursor: Int64; out AMax: Integer): Boolean;
var
  LEpoch: string;
begin
  Result := ParseEventStreamParamsEx(AJson, ASessionId, ACursor, AMax, LEpoch);
end;

function EncodeEventStreamReply(const AReply: TEventStreamReply): string;
var
  B: IJsonBuilder;
  I: Integer;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('cursor');
  B.Int(AReply.Cursor);
  B.Key('reset');
  B.Bool(AReply.Reset);
  B.Key('heartbeat');
  B.Bool(AReply.Heartbeat);
  B.Key('tsMs');
  B.Int(AReply.TsMs);
  if AReply.Epoch <> '' then
  begin
    B.Key('epoch');
    B.Str(AReply.Epoch);
  end;
  if AReply.HasSnapshot then
  begin
    B.Key('snapshot');
    B.RawJson(AReply.Snapshot);
    B.Key('snapshotExact');
    B.Bool(AReply.SnapshotExact);
  end;
  B.Key('events');
  B.BeginArray;
  for I := 0 to High(AReply.Events) do
  begin
    B.BeginObject;
    B.Key('seq');
    B.Int(AReply.Events[I].Seq);
    B.Key('kind');
    B.Str(AReply.Events[I].Kind);
    if AReply.Events[I].Payload <> '' then
    begin
      B.Key('payload');
      B.RawJson(AReply.Events[I].Payload);
    end;
    B.Key('isReplay');
    B.Bool(AReply.Events[I].IsReplay);
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

function ParseEventStreamReply(const AJson: string;
  out AReply: TEventStreamReply): Boolean;
var
  Doc: IJsonDocument;
  Root, V, E, EV: TJsonValue;
  I, N: Integer;
  LS: TStringView;
begin
  AReply := Default(TEventStreamReply);
  Result := False;
  if Trim(AJson) = '' then
    Exit;
  Doc := JsonParse(AJson);
  if Doc.HasError then
    Exit;
  Root := Doc.Root;
  if not Root.IsObject then
    Exit;
  V := Root.ObjectGet('cursor');
  if (not V.IsValid) or (not V.IsInt) then
    Exit;
  AReply.Cursor := V.AsInt;
  V := Root.ObjectGet('reset');
  if V.IsValid and V.IsBool then
    AReply.Reset := V.AsBool;
  V := Root.ObjectGet('heartbeat');
  if V.IsValid and V.IsBool then
    AReply.Heartbeat := V.AsBool;
  V := Root.ObjectGet('tsMs');
  if V.IsValid and V.IsInt then
    AReply.TsMs := V.AsInt;
  V := Root.ObjectGet('epoch');
  if V.IsValid and (V.Kind = jnkString) then
    AReply.Epoch := V.AsStr.ToString;
  V := Root.ObjectGet('snapshotExact');
  if V.IsValid and V.IsBool then
    AReply.SnapshotExact := V.AsBool;
  V := Root.ObjectGet('snapshot');
  if V.IsValid then
  begin
    LS := V.RawSlice;
    if Length(LS.ToString) > 0 then
    begin
      AReply.HasSnapshot := True;
      AReply.Snapshot := LS.ToString;
    end;
  end;
  V := Root.ObjectGet('events');
  if V.IsValid and V.IsArray then
  begin
    N := Integer(V.ArrayLen);
    SetLength(AReply.Events, N);
    I := 0;
    E := V.ArrayFirst;
    while E.IsValid and (I < N) do
    begin
      EV := E.ObjectGet('seq');
      if (not EV.IsValid) or (not EV.IsInt) then
        Exit;
      AReply.Events[I].Seq := EV.AsInt;
      EV := E.ObjectGet('kind');
      if (not EV.IsValid) or (EV.Kind <> jnkString) then
        Exit;
      AReply.Events[I].Kind := EV.AsStr.ToString;
      EV := E.ObjectGet('payload');
      if EV.IsValid then
        AReply.Events[I].Payload := EV.RawSlice.ToString;
      EV := E.ObjectGet('isReplay');
      if EV.IsValid and EV.IsBool then
        AReply.Events[I].IsReplay := EV.AsBool;
      Inc(I);
      E := E.ArrayNext;
    end;
    if I <> N then
      Exit;
  end;
  Result := True;
end;

end.
