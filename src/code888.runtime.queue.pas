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
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.collections.hashmap.swiss.str,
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

  { admit→promote 双阶段输入队列容器（值语义条目；FIFO；零 IO 零线程）
    环形缓冲：Enqueue/DequeueHead 均摊 O(1)，无逐元素 shift；Grow 时批量搬运 }
  TInputQueue = class
  private
    FItems: array of TQueuedInput;
    FHead: Integer;
    FCount: Integer;
    procedure Grow;
  public
    function Count: Integer;
    procedure Enqueue(const AItem: TQueuedInput);
    { 队首取出（环形 head 移动，无 O(n) 拷贝）；空=False }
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
  Result := FCount;
end;

procedure TInputQueue.Grow;
var
  OldCap, NewCap, I: Integer;
  NewItems: array of TQueuedInput;
begin
  OldCap := Length(FItems);
  NewCap := OldCap * 2;
  if NewCap < 4 then
    NewCap := 4;
  if NewCap < FCount + 1 then
    NewCap := FCount + 1;
  SetLength(NewItems, NewCap);
  if (FCount > 0) and (OldCap > 0) then
    for I := 0 to FCount - 1 do
      NewItems[I] := FItems[(FHead + I) mod OldCap];
  // 旧数组释放时自动 Finalize 重复引用；新数组持有唯一拷贝
  FItems := NewItems;
  FHead := 0;
end;

procedure TInputQueue.Enqueue(const AItem: TQueuedInput);
var
  Tail: Integer;
begin
  if FCount = Length(FItems) then
    Grow;
  Tail := (FHead + FCount) mod Length(FItems);
  FItems[Tail] := AItem;
  Inc(FCount);
end;

function TInputQueue.DequeueHead(out AItem: TQueuedInput): Boolean;
begin
  AItem := Default(TQueuedInput);
  if FCount = 0 then
    Exit(False);
  AItem := FItems[FHead];
  FItems[FHead] := Default(TQueuedInput);
  if Length(FItems) > 0 then
    FHead := (FHead + 1) mod Length(FItems)
  else
    FHead := 0;
  Dec(FCount);
  if FCount = 0 then
    FHead := 0;
  Result := True;
end;

procedure TInputQueue.Clear;
var
  I: Integer;
begin
  if FCount > 0 then
  begin
    for I := 0 to FCount - 1 do
      FItems[(FHead + I) mod Length(FItems)] := Default(TQueuedInput);
  end;
  FCount := 0;
  FHead := 0;
  SetLength(FItems, 0);
end;

function RebuildQueuedInputs(const AEvents: array of TEvent): TQueuedItems;
var
  I: Integer;
  Doc: IJsonDocument;
  Root, IdVal, MsgVal: TJsonValue;
  Id: string;
  Err: string;
  Item: TQueuedInput;
  PromotedSet: specialize TSwissTableStr<Byte>;
  SeenSet: specialize TSwissTableStr<Byte>;
  WriteIdx: Integer;
  Cap: Integer;
begin
  // 预分配结果容量避免逐次 SetLength 重分配
  Cap := Length(AEvents);
  Result := nil;
  if Cap > 0 then
    SetLength(Result, Cap);
  WriteIdx := 0;
  PromotedSet := specialize TSwissTableStr<Byte>.Create(Cap + 16);
  SeenSet := specialize TSwissTableStr<Byte>.Create(Cap + 16);
  try
    { 第一遍：收集已 promote 的 queue_id——哈希 O(1) 去重 }
    for I := 0 to High(AEvents) do
    begin
      if AEvents[I].Kind <> EK_USER_MESSAGE_PROMOTED then
        Continue;
      if not TryJsonParse(string(AEvents[I].Payload), Doc) or (Doc = nil) or Doc.HasError then
        Continue;
      Root := Doc.Root;
      if not Root.IsObject then
        Continue;
      IdVal := Root.ObjectGet('id');
      if not IdVal.IsValid or (IdVal.Kind <> jnkString) then
        Continue;
      Id := IdVal.AsStr.ToString;
      PromotedSet.Put(Id, 0);
    end;
    { 第二遍：queued 中未被 promote 的按事件序重建——单次 TryJsonParse/事件，哈希判重 }
    for I := 0 to High(AEvents) do
    begin
      if AEvents[I].Kind <> EK_USER_MESSAGE_QUEUED then
        Continue;
      if not TryJsonParse(string(AEvents[I].Payload), Doc) or (Doc = nil) or Doc.HasError then
        Continue;
      Root := Doc.Root;
      if not Root.IsObject then
        Continue;
      IdVal := Root.ObjectGet('id');
      if not IdVal.IsValid or (IdVal.Kind <> jnkString) then
        Continue;
      Id := IdVal.AsStr.ToString;
      if PromotedSet.ContainsKey(Id) then
        Continue;
      if SeenSet.ContainsKey(Id) then
        Continue;
      Item := Default(TQueuedInput);
      Item.QueueId := Id;
      if Root.ObjectHas('msg') then
      begin
        MsgVal := Root.ObjectGet('msg');
        if MsgVal.Kind = jnkString then
        begin
          if TryMessageFromJSON(MsgVal.AsStr.ToString, Item.Msg, Err) then
            Item.IsMessage := True
          else
            Continue;
        end
        else if MsgVal.IsObject then
        begin
          // 兼容 RawJson 存储：对象直接 stringify 后解析（单次拷贝）
          if TryMessageFromJSON(JsonStringify(MsgVal), Item.Msg, Err) then
            Item.IsMessage := True
          else
            Continue;
        end
        else
          Continue;
      end
      else
      begin
        IdVal := Root.ObjectGet('text');
        if IdVal.IsValid and (IdVal.Kind = jnkString) then
          Item.Text := IdVal.AsStr.ToString
        else
          Continue;
      end;
      SeenSet.Put(Id, 0);
      Result[WriteIdx] := Item;
      Inc(WriteIdx);
    end;
  finally
    SeenSet.Free;
    PromotedSet.Free;
  end;
  SetLength(Result, WriteIdx);
end;

end.
