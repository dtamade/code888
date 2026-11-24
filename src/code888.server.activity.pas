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
  nextpas.core.sync,
  nextpas.core.sync.intf,
  nextpas.core.json.builder,
  code888.runtime.activity;

const
  kActivityGetMethod = 'code888/activity/get';
  kActivityStreamMethod = 'code888/activity/stream';
  kActivityStreamDefaultMax = 64;
  kActivityStreamMaxMax = 256;
  { 每连接活动 inbox 有界（事件条数 + 字节）；溢出丢最老并置 reset。 }
  kActivityInboxMaxEvents = 256;
  kActivityInboxMaxBytes = 64 * 1024;

type
  TActivityPushProc = procedure(const ASessionId: string;
    const AEvents: TActivityEvents) of object;

  { MC3：每订阅独立有界 inbox（IActivitySink）。OnActivity 在 runtime
    生产者线程调用，只做锁内追加，不阻塞、不回调外部；慢端溢出丢最老并
    置 FDropped，下一次 Drain 让客户端 reset+快照重同步。 }
  TActivityInbox = class(TInterfacedObject, IActivitySink)
  private
    FMut: INativeMutex;
    FEvents: TActivityEvents;
    FBytes: Integer;
    FTurnId: string;
    FLastSeq: Int64;
    FDropped: Boolean;
    FSessionId: string;
    FPushEnabled: Boolean;
    FOnPush: TActivityPushProc;
  public
    constructor Create;
    procedure Clear;
    { 订阅首帧：以快照 Seq 为基线清空（其后事件 seq > 基线才投递）。 }
    procedure ResetTo(ACursor: Int64);
    procedure OnActivity(const AEvents: TActivityEvents);
    { MC3 主动推送：ack 响应入队后 EnablePush；OnActivity 锁外回调。 }
    procedure EnablePush;
    property SessionId: string read FSessionId write FSessionId;
    property OnPush: TActivityPushProc read FOnPush write FOnPush;
    { 取 ACursor 之后最多 AMax 条；ACursor=0 只回边界。FDropped 或缺口
      时 AReset=True（调用方取快照）。返回本 inbox 当前尾 seq。 }
    function Drain(ACursor: Int64; AMax: Integer;
      out AEvents: TActivityEvents; out AReset: Boolean): Int64;
    property TurnId: string read FTurnId;
  end;

  TActivityStreamReply = record
    Cursor: Int64;
    Reset: Boolean;
    Ack: Boolean;
    Heartbeat: Boolean;
    SubscriptionId: Int64;
    HasSnapshot: Boolean;
    Snapshot: string;
    Events: TActivityEvents;
  end;

function ActivityBlockKindToStr(const K: TActivityBlockKind): string;
function ActivityEventKindToStr(const K: TActivityEventKind): string;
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

function ActivityEventKindToStr(const K: TActivityEventKind): string;
begin
  case K of
    aekBegin: Result := 'begin';
    aekAttempt: Result := 'attempt';
    aekBlockBegin: Result := 'block-begin';
    aekBlockAppend: Result := 'block-append';
    aekBlockEnd: Result := 'block-end';
    aekEnd: Result := 'end';
  else
    Result := 'begin';
  end;
end;

constructor TActivityInbox.Create;
begin
  inherited Create;
  FMut := Mutex;
  FEvents := nil;
  FBytes := 0;
  FTurnId := '';
  FLastSeq := 0;
  FDropped := False;
  FSessionId := '';
  FPushEnabled := False;
  FOnPush := nil;
end;

procedure TActivityInbox.Clear;
begin
  FMut.Acquire;
  try
    FEvents := nil;
    FBytes := 0;
    FTurnId := '';
    FLastSeq := 0;
    FDropped := False;
  finally
    FMut.Release;
  end;
end;

procedure TActivityInbox.ResetTo(ACursor: Int64);
begin
  FMut.Acquire;
  try
    FEvents := nil;
    FBytes := 0;
    FTurnId := '';
    FLastSeq := ACursor;
    FDropped := False;
  finally
    FMut.Release;
  end;
end;

procedure TActivityInbox.OnActivity(const AEvents: TActivityEvents);
var
  I, J, N: Integer;
  PushCb: TActivityPushProc;
  PushSession: string;
  PushEvents: TActivityEvents;
begin
  if Length(AEvents) = 0 then
    Exit;
  PushCb := nil;
  PushSession := '';
  PushEvents := nil;
  FMut.Acquire;
  try
    { 新 turn：清旧 turn 事件（客户端以快照重锚）。 }
    if (AEvents[0].TurnId <> '') and (AEvents[0].TurnId <> FTurnId) then
    begin
      FEvents := nil;
      FBytes := 0;
      FTurnId := AEvents[0].TurnId;
      FLastSeq := 0;
      FDropped := False;
    end;
    { 一次扩容 + 顺序写（旧实现逐条 SetLength 是 O(n²)）。 }
    N := Length(FEvents);
    SetLength(FEvents, N + Length(AEvents));
    for I := 0 to High(AEvents) do
    begin
      FEvents[N + I] := AEvents[I];
      Inc(FBytes, Length(AEvents[I].Text) + Length(AEvents[I].ToolName) +
        Length(AEvents[I].ToolInput));
      FLastSeq := AEvents[I].Seq;
    end;
    { 溢出：先算丢弃条数（条数/字节双帽），再一次 Copy 保留窗口。 }
    J := 0;
    while ((Length(FEvents) - J) > kActivityInboxMaxEvents) or
      (FBytes > kActivityInboxMaxBytes) do
    begin
      Inc(FBytes, -(Length(FEvents[J].Text) + Length(FEvents[J].ToolName) +
        Length(FEvents[J].ToolInput)));
      Inc(J);
      FDropped := True;
    end;
    if J > 0 then
      FEvents := Copy(FEvents, J, Length(FEvents) - J);
    if FPushEnabled and Assigned(FOnPush) then
    begin
      PushCb := FOnPush;
      PushSession := FSessionId;
      PushEvents := AEvents;
    end;
  finally
    FMut.Release;
  end;
  if Assigned(PushCb) then
    PushCb(PushSession, PushEvents);
end;

procedure TActivityInbox.EnablePush;
begin
  FMut.Acquire;
  try
    FPushEnabled := True;
  finally
    FMut.Release;
  end;
end;

function TActivityInbox.Drain(ACursor: Int64; AMax: Integer;
  out AEvents: TActivityEvents; out AReset: Boolean): Int64;
var
  I, N: Integer;
begin
  AEvents := nil;
  AReset := False;
  FMut.Acquire;
  try
    Result := FLastSeq;
    if AMax <= 0 then
      AMax := kActivityStreamDefaultMax;
    if ACursor <= 0 then
      Exit;
    { 缺口：最老事件的 seq > cursor+1（丢过事件）或 cursor 超前。 }
    if (Length(FEvents) > 0) and
      (FEvents[0].Seq > ACursor + 1) then
      AReset := True
    else if ACursor > FLastSeq then
      AReset := True
    else if FDropped then
      AReset := True;
    if AReset then
      Exit;
    N := 0;
    for I := 0 to High(FEvents) do
      if FEvents[I].Seq > ACursor then
      begin
        SetLength(AEvents, N + 1);
        AEvents[N] := FEvents[I];
        Inc(N);
        if N >= AMax then
          Break;
      end;
    if Length(AEvents) > 0 then
      Result := AEvents[High(AEvents)].Seq
    else
      Result := ACursor;
  finally
    FMut.Release;
  end;
end;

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
  I: Integer;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('cursor'); B.Int(AReply.Cursor);
  B.Key('reset'); B.Bool(AReply.Reset);
  B.Key('ack'); B.Bool(AReply.Ack);
  B.Key('heartbeat'); B.Bool(AReply.Heartbeat);
  if AReply.SubscriptionId > 0 then
  begin
    B.Key('subscriptionId'); B.Int(AReply.SubscriptionId);
  end;
  if AReply.HasSnapshot then
  begin
    B.Key('snapshot');
    B.RawJson(AReply.Snapshot);
  end;
  B.Key('events');
  B.BeginArray;
  for I := 0 to High(AReply.Events) do
  begin
    B.BeginObject;
    B.Key('seq'); B.Int(AReply.Events[I].Seq);
    B.Key('turnId'); B.Str(AReply.Events[I].TurnId);
    B.Key('attempt'); B.Int(AReply.Events[I].Attempt);
    B.Key('kind'); B.Str(ActivityEventKindToStr(AReply.Events[I].Kind));
    B.Key('blockId'); B.Str(AReply.Events[I].BlockId);
    B.Key('blockKind'); B.Str(ActivityBlockKindToStr(AReply.Events[I].BlockKind));
    if AReply.Events[I].Text <> '' then
    begin
      B.Key('text'); B.Str(AReply.Events[I].Text);
    end;
    if AReply.Events[I].ToolName <> '' then
    begin
      B.Key('toolName'); B.Str(AReply.Events[I].ToolName);
    end;
    if AReply.Events[I].ToolInput <> '' then
    begin
      B.Key('toolInput'); B.Str(AReply.Events[I].ToolInput);
    end;
    B.Key('state'); B.Str(AReply.Events[I].State);
    B.Key('cancelled'); B.Bool(AReply.Events[I].Cancelled);
    B.Key('truncated'); B.Bool(AReply.Events[I].Truncated);
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

end.
