{ code888.server.activity — MC3 活动视图服务端投影（第一版：拉取面）。

  与 event/stream 的分工：
    - event/stream 走持久事实（events.jsonl 镜像环，落盘后才可见）；
    - activity/* 走引擎内存活动视图（生成中即可见，带 turn/attempt/block
      身份与 live Seq），不是持久事实，不替代 WAL。

  本版实现 **pull**：
    - `code888/activity/get`：当前活动快照（无 turn 时 turnId='' / closed=true）；
    - `code888/activity/stream`：cursor=0 首帧 ack+快照；cursor=当前 Seq 心跳；
      落后/超前一律回完整快照（reset=true 表示替换视图），不做增量环。
      增量事件环、订阅 ACK 后唯一判别事件、慢端独立 inbox 与合批属后续切片。
  快照与 cursor 都取自 runtime 活动状态（同一 Seq），天然一致；无发布屏障
  竞态（活动状态锁内深拷贝）。 }

unit code888.server.activity;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json.builder,
  code888.runtime.activity;

const
  kActivityGetMethod = 'code888/activity/get';
  kActivityStreamMethod = 'code888/activity/stream';
  kActivityStreamDefaultMax = 64;
  kActivityStreamMaxMax = 256;

type
  TActivityStreamReply = record
    Cursor: Int64;
    Reset: Boolean;
    Ack: Boolean;
    Heartbeat: Boolean;
    HasSnapshot: Boolean;
    Snapshot: string;
  end;

function ActivityBlockKindToStr(const K: TActivityBlockKind): string;
{ 快照 JSON（raw；blocks 按运行时顺序）。 }
function ActivitySnapshotToJson(const S: TActivitySnapshot): string;
{ stream params：sessionId 必需；cursor 缺省 0；max 缺省/越界钳 [1,256]。 }
function ParseActivityStreamParams(const AJson: string; out ASessionId: string;
  out ACursor: Int64; out AMax: Integer): Boolean;
function EncodeActivityStreamReply(const AReply: TActivityStreamReply): string;

implementation

uses
  nextpas.core.text,
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.json.value;

function ActivityBlockKindToStr(const K: TActivityBlockKind): string;
begin
  case K of
    abkText: Result := 'text';
    abkThinking: Result := 'thinking';
    abkTool: Result := 'tool';
  else
    Result := 'text';
  end;
end;

function ActivitySnapshotToJson(const S: TActivitySnapshot): string;
var
  B: IJsonBuilder;
  I: Integer;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('turnId'); B.Str(S.TurnId);
  B.Key('attempt'); B.Int(S.Attempt);
  B.Key('seq'); B.Int(S.Seq);
  B.Key('state'); B.Str(S.State);
  B.Key('closed'); B.Bool(S.Closed);
  B.Key('cancelled'); B.Bool(S.Cancelled);
  B.Key('truncated'); B.Bool(S.Truncated);
  B.Key('blocks');
  B.BeginArray;
  for I := 0 to High(S.Blocks) do
  begin
    B.BeginObject;
    B.Key('id'); B.Str(S.Blocks[I].Id);
    B.Key('kind'); B.Str(ActivityBlockKindToStr(S.Blocks[I].Kind));
    B.Key('text'); B.Str(S.Blocks[I].Text);
    B.Key('toolName'); B.Str(S.Blocks[I].ToolName);
    B.Key('toolInput'); B.Str(S.Blocks[I].ToolInput);
    B.Key('closed'); B.Bool(S.Blocks[I].Closed);
    B.Key('truncated'); B.Bool(S.Blocks[I].Truncated);
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

function ParseActivityStreamParams(const AJson: string; out ASessionId: string;
  out ACursor: Int64; out AMax: Integer): Boolean;
var
  Doc: IJsonDocument;
  Root, V: TJsonValue;
  LMax: Int64;
begin
  ASessionId := '';
  ACursor := 0;
  AMax := kActivityStreamDefaultMax;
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
    else if LMax > kActivityStreamMaxMax then
      AMax := kActivityStreamMaxMax
    else
      AMax := Integer(LMax);
  end;
  Result := True;
end;

function EncodeActivityStreamReply(const AReply: TActivityStreamReply): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('cursor'); B.Int(AReply.Cursor);
  B.Key('reset'); B.Bool(AReply.Reset);
  B.Key('ack'); B.Bool(AReply.Ack);
  B.Key('heartbeat'); B.Bool(AReply.Heartbeat);
  if AReply.HasSnapshot then
  begin
    B.Key('snapshot');
    B.RawJson(AReply.Snapshot);
  end;
  B.Key('events');
  B.BeginArray;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

end.
