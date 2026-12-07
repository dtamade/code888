{ code888.errors — 统一错误目录（LR-45）

  一份稳定 code/scope/retryable/action/message 表，供 server JSON-RPC、
  CLI 展示与文档生成共用；纯数据 + 纯查找，零 IO、零分配（静态表）。
  历史 JSON-RPC 数值码保留（客户端可继续按 code 分流），新增 `data.code`
  字符串作为稳定语义键；未知 code 一律 fail-closed 到 internal 形状。

  约束：本单元不 uses 任何 code888.* 单元（避免错误面反向依赖业务面）。
}
unit code888.errors;

{$I nextpas.core.settings.inc}

interface

type
  TErrorInfo = record
    Code: string;          { 稳定字符串键（wire data.code） }
    Scope: string;         { transport/session/approval/tool/provider/config }
    Message: string;       { 默认用户可读句子 }
    Action: string;        { 建议动作（可空） }
    Retryable: Boolean;
    RpcCode: Integer;      { JSON-RPC 数值码（兼容旧客户端） }
    HttpStatus: Integer;   { HTTP 状态（/rpc 映射） }
  end;

function ErrorCount: Integer;
function ErrorAt(AIndex: Integer): TErrorInfo;
function TryErrorByCode(const ACode: string; out AInfo: TErrorInfo): Boolean;
{ JSON-RPC 数值码 → 目录中第一个同码条目；无则 internal。 }
function ErrorByRpcCode(ACode: Integer): TErrorInfo;
{ 稳定 JSON-RPC data 对象体：{"code":"...","retryable":true|false,"action":"..."} }
function ErrorDataJson(const AInfo: TErrorInfo): string;

implementation

uses
  nextpas.core.base,
  nextpas.core.text.conv;

const
  kErrors: array[0..21] of TErrorInfo = (
    (Code: 'unauthorized'; Scope: 'transport';
     Message: 'unauthorized: call code888/auth first';
     Action: 'send code888/auth with the server token';
     Retryable: False; RpcCode: -32001; HttpStatus: 401),
    (Code: 'invalid-params'; Scope: 'transport';
     Message: 'invalid params'; Action: 'check the method schema';
     Retryable: False; RpcCode: -32602; HttpStatus: 400),
    (Code: 'method-not-found'; Scope: 'transport';
     Message: 'method not found'; Action: 'run code888 server schema';
     Retryable: False; RpcCode: -32601; HttpStatus: 404),
    (Code: 'internal'; Scope: 'transport';
     Message: 'internal error'; Action: 'run code888 doctor and report';
     Retryable: True; RpcCode: -32603; HttpStatus: 500),
    (Code: 'server-busy'; Scope: 'transport';
     Message: 'server busy (retry)'; Action: 'retry with backoff';
     Retryable: True; RpcCode: -32002; HttpStatus: 503),
    (Code: 'rate-limited'; Scope: 'transport';
     Message: 'rate limited (retry)'; Action: 'retry with backoff';
     Retryable: True; RpcCode: -32002; HttpStatus: 429),
    (Code: 'approval-stale'; Scope: 'approval';
     Message: 'approval belongs to a stale turn generation';
     Action: 'refresh state/get and retry'; Retryable: False;
     RpcCode: -32602; HttpStatus: 409),
    (Code: 'approval-superseded'; Scope: 'approval';
     Message: 'approval already decided elsewhere';
     Action: 'refresh state/get'; Retryable: False;
     RpcCode: -32602; HttpStatus: 409),
    (Code: 'breakpoint-busy'; Scope: 'approval';
     Message: 'breakpoint busy'; Action: 'retry after the pending hit';
     Retryable: True; RpcCode: -32602; HttpStatus: 409),
    (Code: 'breakpoint-shed'; Scope: 'approval';
     Message: 'breakpoint shed (too many pending)'; Action: 'clear stale hits';
     Retryable: True; RpcCode: -32002; HttpStatus: 503),
    (Code: 'breakpoint-superseded'; Scope: 'approval';
     Message: 'breakpoint already decided elsewhere'; Action: 'refresh list';
     Retryable: False; RpcCode: -32602; HttpStatus: 409),
    (Code: 'breakpoint-expired'; Scope: 'approval';
     Message: 'breakpoint hit expired'; Action: 'retry the turn';
     Retryable: True; RpcCode: -32602; HttpStatus: 410),
    (Code: 'session-not-found'; Scope: 'session';
     Message: 'session not found'; Action: 'run code888 session list';
     Retryable: False; RpcCode: -32602; HttpStatus: 404),
    (Code: 'session-corrupt'; Scope: 'session';
     Message: 'session data is corrupt'; Action: 'run code888 session verify';
     Retryable: False; RpcCode: -32603; HttpStatus: 500),
    (Code: 'config-error'; Scope: 'config';
     Message: 'configuration error'; Action: 'run code888 config migrate';
     Retryable: False; RpcCode: -32603; HttpStatus: 500),
    (Code: 'provider-auth'; Scope: 'provider';
     Message: 'provider authentication failed'; Action: 'check the API key';
     Retryable: False; RpcCode: -32603; HttpStatus: 502),
    (Code: 'provider-rate-limited'; Scope: 'provider';
     Message: 'provider rate limited'; Action: 'retry with backoff';
     Retryable: True; RpcCode: -32603; HttpStatus: 429),
    (Code: 'provider-network'; Scope: 'provider';
     Message: 'provider network error'; Action: 'check connectivity and retry';
     Retryable: True; RpcCode: -32603; HttpStatus: 502),
    (Code: 'tool-denied'; Scope: 'tool';
     Message: 'tool denied by permission policy';
     Action: 'adjust permission rules or approve'; Retryable: False;
     RpcCode: -32602; HttpStatus: 403),
    (Code: 'path-denied'; Scope: 'tool';
     Message: 'path outside the allowed roots';
     Action: 'use a path under the session root'; Retryable: False;
     RpcCode: -32602; HttpStatus: 403),
    (Code: 'sandbox-denied'; Scope: 'tool';
     Message: 'sandbox policy denied the operation';
     Action: 'tighten or relax the sandbox profile explicitly'; Retryable: False;
     RpcCode: -32602; HttpStatus: 403),
    (Code: 'unsupported'; Scope: 'transport';
     Message: 'operation not supported by this build';
     Action: 'check docs/plans/RELEASE-0.2.0.md'; Retryable: False;
     RpcCode: -32603; HttpStatus: 501)
  );

function ErrorCount: Integer;
begin
  Result := Length(kErrors);
end;

function ErrorAt(AIndex: Integer): TErrorInfo;
begin
  if (AIndex < 0) or (AIndex > High(kErrors)) then
  begin
    Result := kErrors[3];   { internal }
    Exit;
  end;
  Result := kErrors[AIndex];
end;

function TryErrorByCode(const ACode: string; out AInfo: TErrorInfo): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(kErrors) do
    if kErrors[I].Code = ACode then
    begin
      AInfo := kErrors[I];
      Exit(True);
    end;
  AInfo := kErrors[3];
  Result := False;
end;

function ErrorByRpcCode(ACode: Integer): TErrorInfo;
var
  I: Integer;
begin
  for I := 0 to High(kErrors) do
    if kErrors[I].RpcCode = ACode then
      Exit(kErrors[I]);
  Result := kErrors[3];
end;

function BoolJson(AValue: Boolean): string;
begin
  if AValue then
    Result := 'true'
  else
    Result := 'false';
end;

function ErrorDataJson(const AInfo: TErrorInfo): string;
begin
  { 字段顺序固定，便于门测逐字节比对；字符串内容为目录常量（无引号/反斜杠）。 }
  Result := '{"code":"' + AInfo.Code + '","retryable":' + BoolJson(AInfo.Retryable) +
    ',"action":"' + AInfo.Action + '"}';
end;

end.
