unit code888.runtime.inbox;
{**
 * runtime inbox 簇（admit→promote 双阶段入队 + 事件轨持久）。
 * queue 纯容器保持无 session 依赖；本单元承接 session 事件写侧。
 * 值语义条目，环形出队零 O(n) 拷贝，JSON 组装单次分配。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.builder,
  code888.protocol,
  code888.session,
  code888.runtime.queue,
  code888.runtime.steer;

type
  { F04：安全交付边界（纯输入；由 turn 循环在批间/工具边界置位）。
    只允许「工具之间、非压缩、非取消、非移动中」交付；mid-tool 永不交付
    （避免把输入塞进尚未收尾的工具序列）。 }
  TInboxDeliveryState = record
    BetweenTools: Boolean;
    ToolInFlight: Boolean;
    Compacting: Boolean;
    Cancelling: Boolean;
    Moving: Boolean;
  end;

  TInboxKind = (iikInput, iikSteerCurrent, iikSteerNext);

function DefaultInboxDeliveryState: TInboxDeliveryState;
function InboxDeliveryAllowed(const AState: TInboxDeliveryState): Boolean;
function InboxKindOfSteer(ATarget: TSteerTarget): TInboxKind;
function InboxKindToStr(AKind: TInboxKind): string;

{ 入队文本并落 queued 事件；返回 queue_id（调用方已 RequireBound） }
function InboxAdmitText(AQueue: TInputQueue; ASession: TSession;
  const AUserText, ANowTs: string): string;
{ 入队消息并落 queued 事件；返回 queue_id }
function InboxAdmitMessage(AQueue: TInputQueue; ASession: TSession;
  const AUserMessage: TMessage; const ANowTs: string): string;
{ 队首 promote：出队 + 构造 user 消息 + 落 promoted 事件；空=False }
function InboxTryTakeHead(AQueue: TInputQueue; ASession: TSession;
  const ANowTs: string; out AMsg: TMessage; out AQueueId: string): Boolean;
{ 从事件轨幂等重建未消费队列 }
procedure InboxRestore(AQueue: TInputQueue; ASession: TSession);

implementation

function DefaultInboxDeliveryState: TInboxDeliveryState;
begin
  Result := Default(TInboxDeliveryState);
end;

function InboxDeliveryAllowed(const AState: TInboxDeliveryState): Boolean;
begin
  { 边界谓词：工具体之间才交付；压缩/取消/移动中不交付（不吞，保留队列）。 }
  Result := AState.BetweenTools and (not AState.ToolInFlight) and
    (not AState.Compacting) and (not AState.Cancelling) and
    (not AState.Moving);
end;

function InboxKindOfSteer(ATarget: TSteerTarget): TInboxKind;
begin
  case ATarget of
    stCurrent: Result := iikSteerCurrent;
    stNext: Result := iikSteerNext;
  end;
end;

function InboxKindToStr(AKind: TInboxKind): string;
begin
  case AKind of
    iikSteerCurrent: Result := 'steer-current';
    iikSteerNext: Result := 'steer-next';
    else Result := 'input';
  end;
end;

function InboxAdmitText(AQueue: TInputQueue; ASession: TSession;
  const AUserText, ANowTs: string): string;
var
  B: IJsonBuilder;
  Item: TQueuedInput;
begin
  Result := ASession.NextId('q');
  Item := Default(TQueuedInput);
  Item.QueueId := Result;
  Item.Text := AUserText;
  Item.IsMessage := False;
  AQueue.Enqueue(Item);
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('id'); B.Str(Result);
  B.Key('text'); B.Str(AUserText);
  B.EndObject;
  ASession.AppendEvent(MakeEvent(ASession.NextId('e'), ANowTs, 'runtime',
    EK_USER_MESSAGE_QUEUED, TOwnedJson(B.ToString)));
end;

function InboxAdmitMessage(AQueue: TInputQueue; ASession: TSession;
  const AUserMessage: TMessage; const ANowTs: string): string;
var
  B: IJsonBuilder;
  Item: TQueuedInput;
begin
  Result := ASession.NextId('q');
  Item := Default(TQueuedInput);
  Item.QueueId := Result;
  Item.Msg := AUserMessage;
  Item.IsMessage := True;
  AQueue.Enqueue(Item);
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('id'); B.Str(Result);
  B.Key('msg'); B.Str(MessageToJSON(AUserMessage));
  B.EndObject;
  ASession.AppendEvent(MakeEvent(ASession.NextId('e'), ANowTs, 'runtime',
    EK_USER_MESSAGE_QUEUED, TOwnedJson(B.ToString)));
end;

function InboxTryTakeHead(AQueue: TInputQueue; ASession: TSession;
  const ANowTs: string; out AMsg: TMessage; out AQueueId: string): Boolean;
var
  B: IJsonBuilder;
  Item: TQueuedInput;
begin
  AMsg := Default(TMessage);
  AQueueId := '';
  if not AQueue.DequeueHead(Item) then
    Exit(False);
  if Item.IsMessage then
    AMsg := Item.Msg
  else
    AMsg := MakeTextMessage(ASession.NextId('msg'), mrUser, Item.Text);
  AQueueId := Item.QueueId;
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('id'); B.Str(Item.QueueId);
  B.Key('msg_id'); B.Str(AMsg.Id);
  B.EndObject;
  ASession.AppendEvent(MakeEvent(ASession.NextId('e'), ANowTs, 'runtime',
    EK_USER_MESSAGE_PROMOTED, TOwnedJson(B.ToString)));
  Result := True;
end;

procedure InboxRestore(AQueue: TInputQueue; ASession: TSession);
var
  I: Integer;
  Evs: array of TEvent;
  Rebuilt: TQueuedItems;
begin
  AQueue.Clear;
  SetLength(Evs, ASession.EventCount);
  for I := 0 to ASession.EventCount - 1 do
    Evs[I] := ASession.GetEvent(I);
  Rebuilt := RebuildQueuedInputs(Evs);
  for I := 0 to High(Rebuilt) do
    AQueue.Enqueue(Rebuilt[I]);
end;

end.
