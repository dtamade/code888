unit code888.runtime.queue;
{**
 * M8 ① 输入队列簇（刀 80 自 code888.runtime 抽出——god-object 拆分第三片后收官片）。
 * 纯数据面：TQueuedInput 条目 + TInputQueue 零依赖 FIFO 簿记容器 +
 * RebuildQueuedInputs 纯函数（事件轨 promoted 去重重建）。
 * session 事件写侧组装与 RunOneTurn 执行接线留宿主 runtime——本单元零注入、
 * 全部可确定性门测（对照 codex session/input_queue.rs 独立模块形状；
 * opencode 无持久化输入队列不取；grok-build upload_queue 属文件域非锚）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  code888.protocol;

type
  { M8 ①: 输入队列项——admit 只入队落轨，promote 才对模型可见 }
  TQueuedInput = record
    QueueId: string;
    Text: string;
    Msg: TMessage;
    IsMessage: Boolean;
  end;

  TQueuedItems = array of TQueuedInput;

  { admit→promote 双阶段输入队列容器（值语义条目；FIFO；零 IO 零线程） }
  TInputQueue = class
  private
    FItems: array of TQueuedInput;
  public
    function Count: Integer;
    procedure Enqueue(const AItem: TQueuedInput);
    { 队首 shift 取出（赋值式——托管字段引用计数安全）；空=False }
    function DequeueHead(out AItem: TQueuedInput): Boolean;
    { 幂等清空（重复 restore 不叠加由调用方配合 Rebuild 使用） }
    procedure Clear;
  end;

{ 从事件轨重建未消费队列：第一遍收集 EK_USER_MESSAGE_PROMOTED 的
  queue_id（恢复去重），第二遍按事件序重建未被 promote 的
  EK_USER_MESSAGE_QUEUED 条目；msg 通道经 TryMessageFromJSON 重建完整
  Message（失败静默跳过=原 RestoreQueuedInputs 语义），text 通道直取。
  纯函数无状态——同输入重跑幂等 }
function RebuildQueuedInputs(const AEvents: array of TEvent): TQueuedItems;

implementation

function TInputQueue.Count: Integer;
begin
  Result := Length(FItems);
end;

procedure TInputQueue.Enqueue(const AItem: TQueuedInput);
var
  N: Integer;
begin
  N := Length(FItems);
  SetLength(FItems, N + 1);
  FItems[N] := AItem;
end;

function TInputQueue.DequeueHead(out AItem: TQueuedInput): Boolean;
var
  N, I: Integer;
begin
  AItem := Default(TQueuedInput);
  N := Length(FItems);
  if N = 0 then
    Exit(False);
  AItem := FItems[0];
  { 队首 shift（赋值式——托管字段引用计数安全） }
  for I := 0 to N - 2 do
    FItems[I] := FItems[I + 1];
  SetLength(FItems, N - 1);
  Result := True;
end;

procedure TInputQueue.Clear;
begin
  SetLength(FItems, 0);
end;

function RebuildQueuedInputs(const AEvents: array of TEvent): TQueuedItems;
var
  I, P: Integer;
  Doc: IJsonDocument;
  Root: TJsonValue;
  Id: string;
  Err: string;
  Promoted: array of string;
  Found: Boolean;
  Item: TQueuedInput;
begin
  SetLength(Result, 0);
  SetLength(Promoted, 0);
  { 第一遍：收集已 promote 的 queue_id（恢复去重） }
  for I := 0 to High(AEvents) do
  begin
    if AEvents[I].Kind <> EK_USER_MESSAGE_PROMOTED then
      Continue;
    if TryJsonParse(string(AEvents[I].Payload), Doc) and Assigned(Doc) then
    begin
      Root := Doc.Root;
      if Root.ObjectHas('id') then
      begin
        P := Length(Promoted);
        SetLength(Promoted, P + 1);
        Promoted[P] := Root.ObjectGet('id').AsStr.ToString;
      end;
    end;
  end;
  { 第二遍：queued 中未被 promote 的按事件序重建 }
  for I := 0 to High(AEvents) do
  begin
    if AEvents[I].Kind <> EK_USER_MESSAGE_QUEUED then
      Continue;
    if not (TryJsonParse(string(AEvents[I].Payload), Doc) and Assigned(Doc)) then
      Continue;
    Root := Doc.Root;
    Id := Root.ObjectGet('id').AsStr.ToString;
    Found := False;
    for P := 0 to High(Promoted) do
      if Promoted[P] = Id then
      begin
        Found := True;
        Break;
      end;
    if Found then
      Continue;
    Item := Default(TQueuedInput);
    Item.QueueId := Id;
    if Root.ObjectHas('msg') then
    begin
      { message 通道：从事件 payload 重建完整 Message }
      if TryMessageFromJSON(Root.ObjectGet('msg').AsStr.ToString, Item.Msg, Err) then
        Item.IsMessage := True
      else
        Continue;
    end
    else
      Item.Text := Root.ObjectGet('text').AsStr.ToString;
    P := Length(Result);
    SetLength(Result, P + 1);
    Result[P] := Item;
  end;
end;

end.
