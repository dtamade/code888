unit code888.server.client;

{**
 * server/client — 类型化 SDK 最小封装（K6.7，server 单模块；wire 不变）。
 *
 * 手拼 JSON-RPC 的类型化替代：请求构造（code888/auth、session/create、
 * turn/run、turn/cancel、state/get 单快照形 + 列表形、control/status）+
 * 应答分类（result/error kind + code）。
 * 编解码一律经 `server.rpc` 单源（不自研第二 codec）；方法名/参数形以
 * `server.schema` 快照为准（漂移由 test_agent 钉住）；spawn-CLI 明确拒绝
 * （见 Plan K6.7：只做库封装，不做进程拉起）。
 * 参数键与服务端同形（`sessionId` camelCase；L2 E2E 前 snake_case
 * `session_id` 发出即 -32602，见 test_rpc 钉住）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.server.rpc;

type
  TClientAnswerKind = (cakResult, cakError, cakBadFrame);

  TClientAnswer = record
    Kind: TClientAnswerKind;
    ResultJson: string;   { cakResult：result 原文 }
    ErrorCode: Integer;   { cakError：code }
    ErrorMessage: string; { cakError：message }
  end;

{ 类型化请求构造（id 调用方给；params 经 JSON 构造非拼串） }
function ClientAuth(const AId, AToken: string): string;
function ClientSessionCreate(const AId: string): string;
{ R219：带 id/root 的会话创建（daemon 首轮 RPC 用；同连接 create→turn）。 }
function ClientSessionCreateIn(const ARpcId, ASessionId, ARoot: string): string;
{ P2-28 会话预载查询形（id!；磁盘有即载入本连接，无即 -32602；
  纯 load 语义，见 server.agent HandleSessionLoad）。 }
function ClientSessionLoad(const AId, ASessionId: string): string;
function ClientTurnRun(const AId, ASessionId, AText: string): string;
function ClientTurnCancel(const AId, ASessionId: string): string;
function ClientStateGet(const AId, ASessionId: string): string;
{ L2：state/get 列表形（无 sessionId 即 sessions 数组；server §3.2） }
function ClientStateList(const AId: string): string;
{ L2：control/status 快照形（无 params；version/authed/sessions/subscribed） }
function ClientControlStatus(const AId: string): string;
{ L2-2：session/export 导出形（sessionId! + sanitize? + destination?；
  destination 透传 'file'/'link'，非法值由 daemon 判 -32602） }
function ClientSessionExport(const AId, ASessionId: string;
  ASanitize: Boolean; const ADest: string): string;
{ L2-4：permission/rules 查询形（无参；daemon 生效档位） }
function ClientPermissionRules(const AId: string): string;
{ P2-8 jobs 只读面查询形（sessionId!；daemon 在表快照只读；
  结果 `JobsList` 行 id/state/beat/recorded，见 server CONTRACT §9.6） }
function ClientJobsList(const AId, ASessionId: string): string;
{ P2-24 断点只读面查询形（sessionId!；daemon 在表快照只读；
  结果 `BreakpointList` 行 id/enabled/key，见 server CONTRACT §9.5） }
function ClientBreakpointList(const AId, ASessionId: string): string;
{ P2-25 断点写穿查询形（sessionId! + id! + tool! + input?/enabled?；
  结果 `Ack`，见 server CONTRACT §9.5；与 CLI `BpParamsJson` 同键，
  行文由 server 回执 Ack 判定，不解析行） }
function ClientBreakpointSet(const AId, ASessionId, ABpId, ATool,
  AInput: string; AWithEnabled, AEnabled: Boolean): string;
function ClientBreakpointClear(const AId, ASessionId, ABpId: string): string;

{ 应答分类（坏帧即 cakBadFrame，不抛） }
function ClientClassify(const AResponseJson: string): TClientAnswer;

implementation

uses
  nextpas.core.json.builder;

function EncodeReq(const AId, AMethod, AParams: string): string;
begin
  Result := EncodeJsonRpcMessage(MakeJsonRpcRequest(AId, AMethod, AParams));
end;

function ClientAuth(const AId, AToken: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('token');
  B.Str(AToken);
  B.EndObject;
  Result := EncodeReq(AId, 'code888/auth', B.ToString);
end;

function ClientSessionCreate(const AId: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.EndObject;
  Result := EncodeReq(AId, 'code888/session/create', B.ToString);
end;

function ClientSessionCreateIn(const ARpcId, ASessionId, ARoot: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  if ASessionId <> '' then
  begin
    B.Key('id'); B.Str(ASessionId);
  end;
  if ARoot <> '' then
  begin
    B.Key('root'); B.Str(ARoot);
  end;
  B.EndObject;
  Result := EncodeReq(ARpcId, 'code888/session/create', B.ToString);
end;

{ P2-28：session/load 预载实现（见上注；与 ClientStateGet 同键形，
  方法不同：load 走幂等载入分支，state/get 走只读分支）。 }
function ClientSessionLoad(const AId, ASessionId: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('id');
  B.Str(ASessionId);
  B.EndObject;
  Result := EncodeReq(AId, 'code888/session/load', B.ToString);
end;

function ClientTurnRun(const AId, ASessionId, AText: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('sessionId');
  B.Str(ASessionId);
  B.Key('text');
  B.Str(AText);
  B.EndObject;
  Result := EncodeReq(AId, 'code888/turn/run', B.ToString);
end;

function ClientTurnCancel(const AId, ASessionId: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('sessionId');
  B.Str(ASessionId);
  B.EndObject;
  Result := EncodeReq(AId, 'code888/turn/cancel', B.ToString);
end;

function ClientStateGet(const AId, ASessionId: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('sessionId');
  B.Str(ASessionId);
  B.EndObject;
  Result := EncodeReq(AId, 'code888/state/get', B.ToString);
end;

function ClientStateList(const AId: string): string;
begin
  Result := EncodeReq(AId, 'code888/state/get', '{}');
end;

function ClientControlStatus(const AId: string): string;
begin
  { status 无 params（schema 登记空参；handler 忽略 params） }
  Result := EncodeReq(AId, 'code888/control/status', '');
end;

{ L2-4：permission/rules 无 params（schema 登记空参；handler 忽略 params） }
function ClientPermissionRules(const AId: string): string;
begin
  Result := EncodeReq(AId, 'code888/permission/rules', '');
end;

{ P2-13：jobs/list 查询形（sessionId!；与 ClientStateGet 同形）。 }
function ClientJobsList(const AId, ASessionId: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('sessionId');
  B.Str(ASessionId);
  B.EndObject;
  Result := EncodeReq(AId, 'code888/jobs/list', B.ToString);
end;

{ P2-24：breakpoint/list 通道查询形（见上注；与 ClientJobsList 同形）。 }
function ClientBreakpointList(const AId, ASessionId: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('sessionId');
  B.Str(ASessionId);
  B.EndObject;
  Result := EncodeReq(AId, 'code888/breakpoint/list', B.ToString);
end;

{ P2-25：breakpoint set/clear 写穿查询形（见上注；与 CLI `BpParamsJson`
  同键：缺席键不送，input 空即名键由服务端 `BreakpointServerKeyOf`
  单源生成；enabled 缺席即缺省 true 由服务端补）。 }
function ClientBreakpointSet(const AId, ASessionId, ABpId, ATool,
  AInput: string; AWithEnabled, AEnabled: Boolean): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('sessionId');
  B.Str(ASessionId);
  B.Key('id');
  B.Str(ABpId);
  B.Key('tool');
  B.Str(ATool);
  if AInput <> '' then
  begin
    B.Key('input');
    B.Str(AInput);
  end;
  if AWithEnabled then
  begin
    B.Key('enabled');
    B.Bool(AEnabled);
  end;
  B.EndObject;
  Result := EncodeReq(AId, 'code888/breakpoint/set', B.ToString);
end;

function ClientBreakpointClear(const AId, ASessionId, ABpId: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('sessionId');
  B.Str(ASessionId);
  B.Key('id');
  B.Str(ABpId);
  B.EndObject;
  Result := EncodeReq(AId, 'code888/breakpoint/clear', B.ToString);
end;

function ClientSessionExport(const AId, ASessionId: string;
  ASanitize: Boolean; const ADest: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('sessionId');
  B.Str(ASessionId);
  B.Key('sanitize');
  B.Bool(ASanitize);
  B.Key('destination');
  B.Str(ADest);
  B.EndObject;
  Result := EncodeReq(AId, 'code888/session/export', B.ToString);
end;

function ClientClassify(const AResponseJson: string): TClientAnswer;
var
  D: TJsonRpcDecodeResult;
begin
  Result.Kind := cakBadFrame;
  Result.ResultJson := '';
  Result.ErrorCode := 0;
  Result.ErrorMessage := '';
  D := DecodeJsonRpcMessage(AResponseJson);
  if not D.Ok then
    Exit;
  case D.Msg.Kind of
    rkResult:
    begin
      Result.Kind := cakResult;
      Result.ResultJson := D.Msg.Result;
    end;
    rkError:
    begin
      Result.Kind := cakError;
      Result.ErrorCode := D.Msg.Error.Code;
      Result.ErrorMessage := D.Msg.Error.Message;
    end;
  end;
end;

end.
