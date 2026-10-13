unit code888.runtime.steer;

{**
 * runtime steer 簇（Wave 2 刀 5：CONTRACT §3.1 预研转实现，D31 落定）。
 * turn 中追问：stCurrent 并入当前 turn 上下文（下一轮次边界可见），
 * stNext 排队下一轮（admit 语义，调用方经 inbox 落轨）。
 * TSteerBox 为锁守卫有界 FIFO（TUI 线程提交 / turn 线程取用）；
 * 提交即落 steered 审计事件（意图 durable，D31），取用时消息本体
 * 经 RecordMessage 落盘；取消保留未取用（D31）；重启丢弃未取用
 * （steer 只对在途 turn 有意义，审计事件保留意图）。
 * 对照 codex TurnInputMode（借路由语义，拒 mailbox 跨会话）
 * + opencode 保留语义 + grok 取消三态（偏好面挂刀 8）。
 *}
{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.sync,
  code888.protocol,
  code888.session;

const
  { K2.3: 有界 cap 与 kJobMaxJobs 同值 8 系有意同量级（锁守卫跨线程盒 vs
    落轨淘汰表，语义不同不共享实现；分野见 TSteerBox/TInputQueue 头注）。 }
  kSteerMaxPending = 8;
  { P2-89：插话抢占错误文面单源（turn 批首/批间双分支手写同值多写，
    改词须双改；此处中断盒归属叶常量唯一文本环，双分支同词消费，
    门测同词钉住）。 }
  kSteerInterjectInterrupted = 'interrupted by user interject';

type
  { steer 目标：当前 turn 上下文 vs 下一轮队列 }
  TSteerTarget = (stCurrent, stNext);

  TSteerItem = record
    Id: string;
    Text: string;
    Target: TSteerTarget;
  end;

  { 锁守卫 steer 槽（单生产者多轮询假设下仍加锁：TUI 提交与 turn 取用
    分属不同线程；满时丢最旧并计数，DroppedPending 可观测）。
    K2.3 分野：本盒跨线程锁守卫 + 审计事件落轨；TInputQueue 单线程环形
    无锁 + inbox 落轨；jobs 落轨淘汰表。三者语义不同，不共享实现；
    cap 同值 8 系有意同量级，parity 由门测钉住。 }
  TSteerBox = class
  private
    FMu: INativeMutex;
    FItems: array of TSteerItem;
    FDropped: Integer;
    function LockedCount: Integer;
  public
    constructor Create;
    destructor Destroy; override;
    { 提交；满时丢最旧（计数+1）再入队；返回条目 id（调用方已发号） }
    procedure Submit(const AItem: TSteerItem);
    { 取出队首；空=False }
    function TakePending(out AItem: TSteerItem): Boolean;
    function HasPending: Boolean;
    function PendingCount: Integer;
    function DroppedCount: Integer;
    procedure Clear;
  end;

function SteerTargetToStr(ATarget: TSteerTarget): string;
function MakeSteerItem(const AId, AText: string;
  ATarget: TSteerTarget): TSteerItem;
{ 提交审计事件 {id, target, text}（意图落轨；消息本体取用时另行落盘） }
procedure AppendSteeredEvent(ASession: TSession; const AItem: TSteerItem;
  const ANowTs: string);
{ Wave 2 刀 8：插话审计事件（抢占意图落轨；本体取用时 RecordMessage 落盘） }
procedure AppendInterjectedEvent(ASession: TSession; const AItem: TSteerItem;
  const ANowTs: string);
{ 取用：队首出盒 + 构造 user 消息 + RecordMessage 落盘；空=False }
function DrainSteerToSession(ABox: TSteerBox; ASession: TSession;
  const ANowTs: string; out AMsg: TMessage): Boolean;

implementation

uses
  nextpas.core.exception;

function SteerTargetToStr(ATarget: TSteerTarget): string;
begin
  case ATarget of
    stCurrent: Result := 'current';
    stNext: Result := 'next';
  end;
end;

function MakeSteerItem(const AId, AText: string;
  ATarget: TSteerTarget): TSteerItem;
begin
  Result.Id := AId;
  Result.Text := AText;
  Result.Target := ATarget;
end;

constructor TSteerBox.Create;
begin
  inherited Create;
  FMu := Mutex;
  FItems := nil;
  FDropped := 0;
end;

destructor TSteerBox.Destroy;
begin
  FMu := nil;
  inherited Destroy;
end;

function TSteerBox.LockedCount: Integer;
begin
  Result := Length(FItems);
end;

procedure TSteerBox.Submit(const AItem: TSteerItem);
var
  I: Integer;
begin
  FMu.Acquire;
  try
    if Length(FItems) >= kSteerMaxPending then
    begin
      for I := 0 to High(FItems) - 1 do
        FItems[I] := FItems[I + 1];
      SetLength(FItems, High(FItems));
      Inc(FDropped);
    end;
    SetLength(FItems, Length(FItems) + 1);
    FItems[High(FItems)] := AItem;
  finally
    FMu.Release;
  end;
end;

function TSteerBox.TakePending(out AItem: TSteerItem): Boolean;
var
  I: Integer;
begin
  AItem := Default(TSteerItem);
  FMu.Acquire;
  try
    if Length(FItems) = 0 then
      Exit(False);
    AItem := FItems[0];
    for I := 0 to High(FItems) - 1 do
      FItems[I] := FItems[I + 1];
    SetLength(FItems, High(FItems));
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TSteerBox.HasPending: Boolean;
begin
  FMu.Acquire;
  try
    Result := Length(FItems) > 0;
  finally
    FMu.Release;
  end;
end;

function TSteerBox.PendingCount: Integer;
begin
  FMu.Acquire;
  try
    Result := LockedCount;
  finally
    FMu.Release;
  end;
end;

function TSteerBox.DroppedCount: Integer;
begin
  FMu.Acquire;
  try
    Result := FDropped;
  finally
    FMu.Release;
  end;
end;

procedure TSteerBox.Clear;
begin
  FMu.Acquire;
  try
    FItems := nil;
    FDropped := 0;
  finally
    FMu.Release;
  end;
end;

procedure AppendSteeredEvent(ASession: TSession; const AItem: TSteerItem;
  const ANowTs: string);
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('id'); B.Str(AItem.Id);
  B.Key('target'); B.Str(SteerTargetToStr(AItem.Target));
  B.Key('text'); B.Str(AItem.Text);
  B.EndObject;
  ASession.AppendEvent(MakeEvent(ASession.NextId('e'), ANowTs, 'runtime',
    EK_USER_MESSAGE_STEERED, TOwnedJson(B.ToString)));
end;

procedure AppendInterjectedEvent(ASession: TSession; const AItem: TSteerItem;
  const ANowTs: string);
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('id'); B.Str(AItem.Id);
  B.Key('target'); B.Str('interrupt');
  B.Key('text'); B.Str(AItem.Text);
  B.EndObject;
  ASession.AppendEvent(MakeEvent(ASession.NextId('e'), ANowTs, 'runtime',
    EK_USER_MESSAGE_INTERJECTED, TOwnedJson(B.ToString)));
end;

function DrainSteerToSession(ABox: TSteerBox; ASession: TSession;
  const ANowTs: string; out AMsg: TMessage): Boolean;
var
  Item: TSteerItem;
begin
  AMsg := Default(TMessage);
  if (ABox = nil) or (ASession = nil) then
    Exit(False);
  if not ABox.TakePending(Item) then
    Exit(False);
  AMsg := MakeTextMessage(ASession.NextId('msg'), mrUser, Item.Text);
  ASession.RecordMessage(AMsg, 'runtime');
  Result := True;
end;

end.
