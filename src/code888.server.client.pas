unit code888.server.client;

{**
 * server/client — 类型化 SDK 最小封装（K6.7，server 单模块；wire 不变）。
 *
 * 手拼 JSON-RPC 的类型化替代：请求构造（session/create、turn/run、
 * turn/cancel、state/get 四核心）+ 应答分类（result/error kind + code）。
 * 编解码一律经 `server.rpc` 单源（不自研第二 codec）；方法名/参数形以
 * `server.schema` 快照为准（漂移由 test_agent 钉住）；spawn-CLI 明确拒绝
 * （见 Plan K6.7：只做库封装，不做进程拉起）。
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
function ClientSessionCreate(const AId: string): string;
function ClientTurnRun(const AId, ASessionId, AText: string): string;
function ClientTurnCancel(const AId, ASessionId: string): string;
function ClientStateGet(const AId, ASessionId: string): string;

{ 应答分类（坏帧即 cakBadFrame，不抛） }
function ClientClassify(const AResponseJson: string): TClientAnswer;

implementation

uses
  nextpas.core.json.builder;

function EncodeReq(const AId, AMethod, AParams: string): string;
begin
  Result := EncodeJsonRpcMessage(MakeJsonRpcRequest(AId, AMethod, AParams));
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

function ClientTurnRun(const AId, ASessionId, AText: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('session_id');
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
  B.Key('session_id');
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
  B.Key('session_id');
  B.Str(ASessionId);
  B.EndObject;
  Result := EncodeReq(AId, 'code888/state/get', B.ToString);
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
