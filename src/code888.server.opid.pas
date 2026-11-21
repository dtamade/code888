{ code888.server.opid — MC1.4 K2 操作幂等：事件日志推导（纯面）

 * D19 事件真源：幂等态不另建 receipt 存储，由会话日志两种事件推导——
 *   operation_accepted (operationId, injected, ide_injected)
 *     真接受后追加（gate + TryBeginOperation + 非 cancel-skip + 身份应用
 *     之后、执行之前；两条执行路同序）。准入前拒绝（shed/忙/cancel-skip/
 *     参数错）不录——可重试，无持久痕迹。
 *   operation_done (operationId, ok, response | code+message)
 *     终态追加（成功体原样；失败体 code/message，data 恒空与 turn failed
 *     同形）。起机器失败属准入后终态，录 done-error（接受即可能有副作用，
 *     重放错误比重跑安全）。
 * 重试判定序（调用方保证）：在飞登记（K2b）→ 本面日志扫描：
 *   done 命中 → 精确重放原终态；
 *   仅 accepted → 消息窗推导终态（崩溃中断：进程死亡在飞条目随之消失，
 *     日志是唯一真相）；
 *   皆无 → 正常执行。
 * 时序不变量：accepted 严格先于本 turn 的 user 消息与 done（同步/异步两路
 * 均在执行前追加）；done 追加先于在飞条目摘除（K2b），故「条目缺席 ⇒ done
 * 已在日志或从未接受」，杜绝扫日志未见 done 与原操作完成的双跑竞态。
 * 保留窗语义：事件修剪/压实后旧操作痕迹随之消失 → 重试落回正常执行
 * （诚实降级，与 deepseek 保留窗同形；幂等覆盖重连/重试窗，非永久）。
 * 本单元无 IO、不持会话引用：调用方喂事件行（内存 EventToJSON 或磁盘
 * events.jsonl 行，同形），可独立门测。
 * 禁止 uses FPC SysUtils。
 }
unit code888.server.opid;

{$I nextpas.core.settings.inc}

interface

const
  EK_OPERATION_ACCEPTED = 'operation_accepted';
  EK_OPERATION_DONE = 'operation_done';

type
  TOperationScanHit = (oshNone, oshAccepted, oshDone);
  TOperationScanResult = record
    Hit: TOperationScanHit;
    { oshDone：Ok=True → ResponseJson 为原 TurnResult 体（RawSlice 原样）；
      Ok=False → Code/Message 为原错误（data 恒空）。 }
    Ok: Boolean;
    ResponseJson: string;
    Code: Integer;
    Message: string;
    { oshAccepted：accepted 注入计数 + 消息窗推导终态（窗内末条 assistant
      首个 text part；空 = 中断前无 assistant 输出，诚实重放已持久者）。 }
    Injected, IdeInjected: Integer;
    Assistant: string;
  end;

function OperationAcceptedPayload(const AOperationId: string;
  AInjected, AIdeInjected: Integer): string;
function OperationDonePayload(const AOperationId: string;
  const AResponseJson: string): string;
function OperationDoneErrorPayload(const AOperationId: string;
  ACode: Integer; const AMessage: string): string;

{ 单遍扫描（O(n)，候选行才解析）：done 优先（终态之后无相关事件）；
  accepted 取首个（同键不应二次接受）；消息窗 = accepted 后首条 user 起、
  至下一条 user 前，窗内末条 assistant 为推导终态。坏行跳过不抛。 }
function ScanOperationEvents(const ALines: array of string;
  const AOperationId: string): TOperationScanResult;

{ 重放响应体：原 TurnResult 三字段 + additive deduped:true（旧消费者忽略
  新键，ide_injected 先例）。体形冻结于 server CONTRACT TurnResult；
  坏体防御为空字段（done 体出自本单元构造器，正常不坏）。 }
function ReplayTurnResult(const AResponseJson: string): string;

implementation

uses
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  code888.protocol;

function OperationAcceptedPayload(const AOperationId: string;
  AInjected, AIdeInjected: Integer): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(96);
  B.BeginObject;
  B.Key('operationId'); B.Str(AOperationId);
  B.Key('injected'); B.Int(AInjected);
  B.Key('ide_injected'); B.Int(AIdeInjected);
  B.EndObject;
  Result := B.ToString;
end;

function OperationDonePayload(const AOperationId: string;
  const AResponseJson: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('operationId'); B.Str(AOperationId);
  B.Key('ok'); B.Bool(True);
  B.Key('response');
  if AResponseJson = '' then
    B.RawJson('{}')
  else
    B.RawJson(AResponseJson);
  B.EndObject;
  Result := B.ToString;
end;

function OperationDoneErrorPayload(const AOperationId: string;
  ACode: Integer; const AMessage: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('operationId'); B.Str(AOperationId);
  B.Key('ok'); B.Bool(False);
  B.Key('code'); B.Int(ACode);
  B.Key('message'); B.Str(AMessage);
  B.EndObject;
  Result := B.ToString;
end;

function ScanOperationEvents(const ALines: array of string;
  const AOperationId: string): TOperationScanResult;
var
  I: Integer;
  Line, Kind, Role: string;
  Doc: IJsonDocument;
  Root, Pay, V, Part: TJsonValue;
  Accepted, WindowOpen, IsOpLine: Boolean;
begin
  Result := Default(TOperationScanResult);
  if AOperationId = '' then
    Exit;
  Accepted := False;
  WindowOpen := False;
  for I := 0 to High(ALines) do
  begin
    Line := ALines[I];
    { 廉价预筛：operation 事件行恒解析；message 行仅在 accepted 后才可能
      相关（窗推导）。误命中（payload 文本撞串）由 kind 精确判别兜底。 }
    IsOpLine := (Pos('"operation_accepted"', Line) > 0) or
      (Pos('"operation_done"', Line) > 0);
    if not IsOpLine then
    begin
      if not Accepted then
        Continue;
      if Pos('"message_appended"', Line) = 0 then
        Continue;
    end;
    Doc := JsonParse(Line);
    Root := Doc.Root;
    if not (Root.IsValid and Root.IsObject) then
      Continue;
    Kind := Root.ObjectGet('kind').AsStr.ToString;
    Pay := Root.ObjectGet('payload');
    if Kind = EK_OPERATION_ACCEPTED then
    begin
      if Accepted then
        Continue;
      V := Pay.ObjectGet('operationId');
      if V.IsValid and (V.AsStr.ToString = AOperationId) then
      begin
        Accepted := True;
        Result.Hit := oshAccepted;
        Result.Injected := Pay.ObjectGet('injected').AsInt;
        Result.IdeInjected := Pay.ObjectGet('ide_injected').AsInt;
      end;
    end
    else if Kind = EK_OPERATION_DONE then
    begin
      V := Pay.ObjectGet('operationId');
      if V.IsValid and (V.AsStr.ToString = AOperationId) then
      begin
        Result.Hit := oshDone;
        Result.Ok := Pay.ObjectGet('ok').AsBool;
        if Result.Ok then
          Result.ResponseJson := Pay.ObjectGet('response').RawSlice.ToString
        else
        begin
          Result.Code := Pay.ObjectGet('code').AsInt;
          Result.Message := Pay.ObjectGet('message').AsStr.ToString;
        end;
        Exit;
      end;
    end
    else if (Kind = EK_MESSAGE_APPENDED) and Accepted then
    begin
      Role := Pay.ObjectGet('role').AsStr.ToString;
      if Role = 'user' then
      begin
        if WindowOpen then
          Break; { 下一 turn 已开始，本操作消息窗冻结 }
        WindowOpen := True;
      end
      else if (Role = 'assistant') and WindowOpen then
      begin
        Part := Pay.ObjectGet('parts').ArrayFirst;
        while Part.IsValid do
        begin
          V := Part.ObjectGet('text');
          if V.IsValid and (V.Kind = jnkString) then
          begin
            Result.Assistant := V.AsStr.ToString;
            Break;
          end;
          Part := Part.ArrayNext;
        end;
      end;
    end;
  end;
end;

function ReplayTurnResult(const AResponseJson: string): string;
var
  Doc: IJsonDocument;
  Root: TJsonValue;
  B: IJsonBuilder;
begin
  Root := Default(TJsonValue);
  if AResponseJson <> '' then
  begin
    Doc := JsonParse(AResponseJson);
    Root := Doc.Root;
  end;
  B := JsonBuilder(96);
  B.BeginObject;
  B.Key('assistant');
  B.Str(Root.ObjectGet('assistant').AsStr.ToString);
  B.Key('injected');
  B.Int(Root.ObjectGet('injected').AsInt);
  B.Key('ide_injected');
  B.Int(Root.ObjectGet('ide_injected').AsInt);
  B.Key('deduped');
  B.Bool(True);
  B.EndObject;
  Result := B.ToString;
end;

end.