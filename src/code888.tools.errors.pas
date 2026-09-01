unit code888.tools.errors;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.json,
  nextpas.core.json.types,
  code888.protocol,
  code888.tools.base;

{ 统一错误：带 tool 名 + LogicalRoot + 输入片段（前 120 字符），零拷贝复用输入视图 }
function ToolInputSnippet(const AInput: TJsonValue; AMax: Integer = 120): string;
function MakeToolErr(const ATool, ALogicalRoot, ASnippet, AMsg: string): string;
function MakeErrResultCtx(const ATool, ALogicalRoot: string; const AInput: TJsonValue; const AMsg: string): TToolResult;
function MakeErrResultSimple(const ATool, AMsg: string): TToolResult;

implementation

uses
  nextpas.core.json.value;

function ToolInputSnippet(const AInput: TJsonValue; AMax: Integer): string;
var
  S: string;
begin
  if not AInput.IsValid then Exit('');
  { TJsonValue 是视图，ToString 仅在需要时分配；截断复用同一串 }
  S := JsonStringify(AInput);
  if Length(S) > AMax then
    Result := Copy(S, 1, AMax) + '…'
  else
    Result := S;
end;

function MakeToolErr(const ATool, ALogicalRoot, ASnippet, AMsg: string): string;
begin
  Result := AMsg;
  if ATool <> '' then
    Result := '[' + ATool + '] ' + Result;
  if ALogicalRoot <> '' then
    Result := Result + ' (root=' + ALogicalRoot + ')';
  if ASnippet <> '' then
    Result := Result + ' input=' + ASnippet;
end;

function MakeErrResultCtx(const ATool, ALogicalRoot: string; const AInput: TJsonValue; const AMsg: string): TToolResult;
var
  Snip: string;
begin
  Snip := ToolInputSnippet(AInput);
  Result := MakeToolResultError('', esExecuting, MakeToolErr(ATool, ALogicalRoot, Snip, AMsg));
end;

function MakeErrResultSimple(const ATool, AMsg: string): TToolResult;
begin
  Result := MakeToolResultError('', esExecuting, MakeToolErr(ATool, '', '', AMsg));
end;

end.
