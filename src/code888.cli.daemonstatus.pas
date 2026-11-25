unit code888.cli.daemonstatus;

{**
 * cli/daemonstatus — `code888 daemon status` 的**纯渲染层**（零 IO、零锁）。
 *
 * 为什么独立成单元：daemon 状态既给用户看（plain）也给脚本/监控看（json），
 * 两式必须**同源**——否则迟早漂移成两套判据。本单元只吃「已拿到的探测结果」，
 * 拨号/鉴权/超时归调用方（cli.serverops），门测因此无需真 socket。
 *
 * 五仓对照（关键设计）：
 *  - t3code `client-runtime/src/connection/diagnosis.ts`：失败要**命名**到
 *    「哪一跳坏了」+ 结构化 facts —— 借「具名原因 + 键值对」，拒其多跳网络
 *    拓扑（本仓 daemon 单跳）。
 *  - opencode `client/src/service-probe.ts`：探测区分 ready/failed/waiting，
 *    且把 404 视为协议不兼容而非旧版本 —— 借其状态词表与「超时≠不可达」。
 *  - deepseek-harness `mcp/mcp-client/src/status.ts`：状态与清理结果分开报
 *    —— 借「状态/结果分离」，拒其 Fiber 生命周期模型。
 *  - codex / grok-build：无可对照的 daemon 状态文本面（N/A）。
 *
 * 退出码语义（与 session list/state 同族）：0 可达且正常；2 不可达/远端错误；
 * 1 用法错误（调用方处理，本单元不涉及）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

const
  { 探测结论单源（plain/json 同词消费）。 }
  kDaemonStatusReachable = 'reachable';
  kDaemonStatusUnreachable = 'unreachable';
  kDaemonStatusError = 'error';

type
  { 一次状态探测的结果（调用方填；本单元只读）。 }
  TDaemonStatusProbe = record
    State: string;        { 'reachable' / 'unreachable' / 'error' }
    Target: string;       { 探测目标（UDS 路径或 host:port） }
    ResultJson: string;   { daemon control/status result 原文（可达时） }
    Failure: string;      { 具名失败原因（不可达/鉴权/协议），空=无 }
    ErrorCode: Integer;   { 远端硬错码；0=无 }
    ElapsedMs: Int64;     { 探测耗时；-1=未知（不输出假值） }
  end;

{ daemon status 的 sessions 是完整列表（可能上百条）：plain 只报条数，
  json 另给 sessionsCount 便于脚本免解析数组。 }
function DaemonStatusSessionsCount(const AResultJson: string): Int64;

{ 状态行单源：`daemon: state=<state> target=<target> ...`。 }
function DaemonStatusLine(const AProbe: TDaemonStatusProbe): string;

{ JSON 单源：探测元信息 + 可达时内嵌 daemon status 原文（不重编字段）。 }
function DaemonStatusJson(const AProbe: TDaemonStatusProbe): string;

{ 从 daemon status 结果取整数字段（缺席/坏值 → -1，绝不编造 0）。 }
function DaemonStatusIntField(const AResultJson, AField: string): Int64;

{ 从 notify 子对象取整数字段（缺席 → -1）。 }
function DaemonStatusNotifyInt(const AResultJson, AField: string): Int64;

{ 从 notify 子对象取 state 字符串（缺席 → ''）。 }
function DaemonStatusNotifyState(const AResultJson: string): string;

{ doctor 行投影（纯）：把一次探测结果折成诊断行三元组。
  **Severe 恒 False**：daemon 是可选件（本地路径可独立工作），不可达不得
  把 `doctor` 退出码抬成 4——只报不拦，与既有 doctor 行一致。 }
type
  TDaemonDoctorRow = record
    Ok: Boolean;
    Detail: string;
  end;

function DoctorRowFromProbe(const AProbe: TDaemonStatusProbe): TDaemonDoctorRow;

{ 人类可读摘要行（plain 第二行起；不可达/错误给下一步动作提示）。 }
function DaemonStatusDetailLines(const AProbe: TDaemonStatusProbe): TStringArray;

implementation

uses
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  nextpas.core.text.conv;

function DaemonStatusIntField(const AResultJson, AField: string): Int64;
var
  D: IJsonDocument;
  V: TJsonValue;
begin
  Result := -1;
  if (AResultJson = '') or (AField = '') then
    Exit;
  D := JsonParse(AResultJson);
  if D.HasError or (not D.Root.IsObject) then
    Exit;
  V := D.Root.Get(AField);
  if V.IsValid and (V.Kind = jnkInt) then
    Result := V.AsInt;
end;

{ core 纪律：TJsonValue 是 ADoc 的**借用视图**，必须在 D 的作用域内用完——
  曾因抽 helper 返回视图而 AV（跨函数返回即悬空）。故两处均内联解析。 }
function DaemonStatusNotifyInt(const AResultJson, AField: string): Int64;
var
  D: IJsonDocument;
  N, V: TJsonValue;
begin
  Result := -1;
  if (AResultJson = '') or (AField = '') then
    Exit;
  D := JsonParse(AResultJson);
  if D.HasError or (not D.Root.IsObject) then
    Exit;
  N := D.Root.Get('notify');
  if not (N.IsValid and N.IsObject) then
    Exit;
  V := N.Get(AField);
  if V.IsValid and (V.Kind = jnkInt) then
    Result := V.AsInt;
end;

function DaemonStatusNotifyState(const AResultJson: string): string;
var
  D: IJsonDocument;
  N, V: TJsonValue;
begin
  Result := '';
  if AResultJson = '' then
    Exit;
  D := JsonParse(AResultJson);
  if D.HasError or (not D.Root.IsObject) then
    Exit;
  N := D.Root.Get('notify');
  if not (N.IsValid and N.IsObject) then
    Exit;
  V := N.Get('state');
  if V.IsValid and (V.Kind = jnkString) then
    Result := V.AsStr.ToString;
end;

function DaemonStatusSessionsCount(const AResultJson: string): Int64;
var
  D: IJsonDocument;
  V: TJsonValue;
begin
  Result := -1;
  if AResultJson = '' then
    Exit;
  D := JsonParse(AResultJson);
  if D.HasError or (not D.Root.IsObject) then
    Exit;
  V := D.Root.Get('sessions');
  if V.IsValid and V.IsArray then
    Result := V.ArrayLen;
end;

function DaemonStatusLine(const AProbe: TDaemonStatusProbe): string;
begin
  Result := 'daemon: state=' + AProbe.State;
  if AProbe.Target <> '' then
    Result := Result + ' target=' + AProbe.Target;
  if AProbe.ElapsedMs >= 0 then
    Result := Result + ' elapsed_ms=' + IntToStr(AProbe.ElapsedMs);
  if AProbe.State = kDaemonStatusError then
  begin
    if AProbe.ErrorCode <> 0 then
      Result := Result + ' code=' + IntToStr(AProbe.ErrorCode);
    if AProbe.Failure <> '' then
      Result := Result + ' reason=' + AProbe.Failure;
  end
  else if (AProbe.State = kDaemonStatusUnreachable) and (AProbe.Failure <> '') then
    Result := Result + ' reason=' + AProbe.Failure;
end;

function DaemonStatusJson(const AProbe: TDaemonStatusProbe): string;
var
  B: IJsonBuilder;
  D: IJsonDocument;
begin
  B := JsonBuilder(512);
  B.BeginObject;
  B.Key('state');
  B.Str(AProbe.State);
  B.Key('target');
  B.Str(AProbe.Target);
  B.Key('elapsedMs');
  B.Int(AProbe.ElapsedMs);
  B.Key('failure');
  B.Str(AProbe.Failure);
  B.Key('errorCode');
  B.Int(AProbe.ErrorCode);
  { 可达时把 daemon status 原样内嵌（不重编字段，避免两套形状）；
    不可达/错误给 null，脚本据 state 判空。 }
  B.Key('sessionsCount');
  B.Int(DaemonStatusSessionsCount(AProbe.ResultJson));
  B.Key('status');
  if (AProbe.State = kDaemonStatusReachable) and (AProbe.ResultJson <> '') then
  begin
    D := JsonParse(AProbe.ResultJson);
    if (not D.HasError) and D.Root.IsValid then
      B.RawJson(AProbe.ResultJson)
    else
      B.Null;
  end
  else
    B.Null;
  B.EndObject;
  Result := B.ToString;
end;

function DoctorRowFromProbe(const AProbe: TDaemonStatusProbe): TDaemonDoctorRow;
var
  LNotify: string;
begin
  Result.Ok := AProbe.State = kDaemonStatusReachable;
  if AProbe.State = kDaemonStatusReachable then
  begin
    LNotify := DaemonStatusNotifyState(AProbe.ResultJson);
    Result.Detail := 'running at ' + AProbe.Target;
    if LNotify <> '' then
      Result.Detail := Result.Detail + ' (notify state=' + LNotify + ')';
  end
  else if AProbe.State = kDaemonStatusUnreachable then
    Result.Detail := 'not running at ' + AProbe.Target +
      ' (optional; start with `code888 server daemon`)'
  else
    Result.Detail := 'answered but rejected the call: ' + AProbe.Failure;
end;

function DaemonStatusDetailLines(const AProbe: TDaemonStatusProbe): TStringArray;
var
  Sessions, Sent, Suppressed, Failed, Pending, Dropped, Exhausted: Int64;
  NState: string;
begin
  Result := nil;
  if AProbe.State = kDaemonStatusUnreachable then
  begin
    SetLength(Result, 1);
    Result[0] := 'hint: start it with `code888 server daemon`, or check `code888 doctor`';
    Exit;
  end;
  if AProbe.State = kDaemonStatusError then
  begin
    SetLength(Result, 1);
    Result[0] := 'hint: the daemon answered but rejected the call (see reason/code above)';
    Exit;
  end;
  Sent := DaemonStatusNotifyInt(AProbe.ResultJson, 'sent');
  Suppressed := DaemonStatusNotifyInt(AProbe.ResultJson, 'suppressed');
  Failed := DaemonStatusNotifyInt(AProbe.ResultJson, 'failed');
  Pending := DaemonStatusNotifyInt(AProbe.ResultJson, 'pending');
  Dropped := DaemonStatusNotifyInt(AProbe.ResultJson, 'pending_dropped');
  Exhausted := DaemonStatusNotifyInt(AProbe.ResultJson, 'retry_exhausted');
  NState := DaemonStatusNotifyState(AProbe.ResultJson);
  SetLength(Result, 4);
  Sessions := DaemonStatusSessionsCount(AProbe.ResultJson);
  if Sessions >= 0 then
    Result[0] := 'sessions: ' + IntToStr(Sessions) + ' known'
  else
    Result[0] := 'sessions: unavailable';
  if NState <> '' then
    Result[1] := 'notify: state=' + NState
  else
    Result[1] := 'notify: state=n/a (daemon has no notify channel)';
  if Sent >= 0 then
    Result[2] := 'notify: sent=' + IntToStr(Sent) + ' suppressed=' +
      IntToStr(Suppressed) + ' failed=' + IntToStr(Failed)
  else
    Result[2] := 'notify: counters unavailable';
  if Pending >= 0 then
    Result[3] := 'notify: pending=' + IntToStr(Pending) + ' dropped=' +
      IntToStr(Dropped) + ' exhausted=' + IntToStr(Exhausted)
  else
    Result[3] := 'notify: retry queue unavailable';
end;

end.
