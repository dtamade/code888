unit code888.tools.errors;

{**
 * tools.errors — 工具错误结果构造单源（tool 名 + LogicalRoot + 输入片段；detail 面向模型可行动）。
 */}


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

{ L6 OOM 具名文面单源（生产 tools.exec + 判定 turn 同字；改文面必同步两处门测）。
  形如 'out of memory (limit 512MB): …'；判定认包含（MakeErrResultCtx 与
  MakeToolResultError 只加前后缀不删原文，见 MakeToolErr），不解析数字。 }
const
  OOM_ERROR_PREFIX = 'out of memory (limit ';

  { P2-117 输入形叶常量唯一文本环（`input must be an object` 十七腿；
    tools.* 输入守卫同词消费，门测同词钉住）。 }
  kToolInputMustBeObject = 'input must be an object';

  { P2-120 空根叶常量唯一文本环（`empty logical root` 三腿；
    search/lsp/patch 空根守卫同词消费，门测同词钉住）。 }
  kToolEmptyLogicalRoot = 'empty logical root';

{ L6：是否为 OOM 具名失败（纯函数） }
function IsOomToolError(const AError: string): Boolean;
{ P2-117 输入形文面单源（叶常量唯一文本环 + 纯函数，十七腿同词消费，
  门测同词钉住）。 }
function ToolInputMustBeObjectText: string; inline;
{ P2-120 空根文面单源（叶常量唯一文本环 + 纯函数，三腿同词消费，
  门测同词钉住）。 }
function ToolEmptyLogicalRootText: string; inline;

implementation

uses
  nextpas.core.json.value;

function ToolInputSnippet(const AInput: TJsonValue; AMax: Integer): string;
var
  S: string;
begin
  { B104：错误文面构造永不抛异常（B17 同哲学：落 tool_result，不杀 turn）。
    Default(TJsonValue) 的 FIdx=0 而 NONE=$FFFFFFFF，IsValid 误报 True，
    后续 JsonStringify 解空 doc 即 AV——此处收拢为 ''，不动 core。
    注：AV 是 SysUtils 系异类异常，core 系 Exception 接不住，故 TObject
    全接（B17 在 ToolExec 同款写法）。 }
  try
    if not AInput.IsValid then Exit('');
    { TJsonValue 是视图，ToString 仅在需要时分配；截断复用同一串 }
    S := JsonStringify(AInput);
  except
    on E: TObject do
      Exit('');
  end;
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

function IsOomToolError(const AError: string): Boolean;
begin
  Result := Pos(OOM_ERROR_PREFIX, AError) > 0;
end;

{ P2-117 输入形文面纯函数（叶常量唯一文本环） }
function ToolInputMustBeObjectText: string; inline;
begin
  Result := kToolInputMustBeObject;
end;

{ P2-120 空根文面纯函数（叶常量唯一文本环） }
function ToolEmptyLogicalRootText: string; inline;
begin
  Result := kToolEmptyLogicalRoot;
end;

end.
