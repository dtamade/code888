unit code888.server.diag;

{**
 * server/diag — 诊断与崩溃最小面（K6.6，server+cli 消费；otel 明确不做）。
 *
 * 最小件：崩溃转储纯构造 + 版本化落盘（`<base>/crashes/<id>.txt`，
 * 永不进会话目录；base 空/不可写即 fail-closed False）+ 诊断快照
 * （版本行 + 各模块错误码清单查询口）。
 * 正常路径零开销（纯函数，无后台线程/采样）。
 * 对照 crash-handler 最小思想（借转储义；拒常驻监控）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.version;

const
  kDiagCrashDir = 'crashes';
  kDiagCrashCap = 65536;      { 转储文本帽（超帽截断标记） }

{ 崩溃转储文本（纯函数：版本行 + 时间 + 类名 + 消息；超帽截断标记） }
function CrashDumpText(const AClassName, AMessage, ATs: string): string;
{ 转储路径（base 空即 ''；id 含路径分隔符即 ''，防穿越） }
function CrashDumpPath(const ABase, AId: string): string;
{ 落盘（False=base 非法/不可写，不抛；True 即路径有效） }
function CrashDumpWrite(const ABase, AId, AText: string): Boolean;
{ 诊断快照（版本行 + 已登记模块错误码面清单；纯文本，多行） }
function DiagSnapshot: string;

implementation

uses
  nextpas.core.exception,
  nextpas.core.text.conv,
  nextpas.core.fs,
  nextpas.core.path;

function CrashDumpText(const AClassName, AMessage, ATs: string): string;
var
  S: string;
begin
  S := Code888VersionLine + #10 +
    'ts=' + ATs + #10 +
    'class=' + AClassName + #10 +
    'message=' + AMessage + #10;
  if Length(S) > kDiagCrashCap then
    S := Copy(S, 1, kDiagCrashCap) + '...[truncated]';
  Result := S;
end;

function CrashDumpPath(const ABase, AId: string): string;
begin
  Result := '';
  if (ABase = '') or (AId = '') then
    Exit;
  if (Pos('/', AId) > 0) or (Pos('\', AId) > 0) or (Pos('..', AId) > 0) then
    Exit;
  Result := PathJoin(PathJoin(ABase, kDiagCrashDir), AId + '.txt');
end;

function CrashDumpWrite(const ABase, AId, AText: string): Boolean;
var
  LPath: string;
begin
  Result := False;
  LPath := CrashDumpPath(ABase, AId);
  if LPath = '' then
    Exit;
  try
    MkdirAll(PathJoin(ABase, kDiagCrashDir), PermDirDefault);
  except
    on E: Exception do
      Exit;
  end;
  try
    WriteFileText(LPath, AText);
  except
    on E: Exception do
      Exit;
  end;
  Result := True;
end;

function DiagSnapshot: string;
begin
  { 错误码可查面：各模块 LastError/分类码入口清单（wire 不变，只汇清单） }
  Result := Code888VersionLine + #10 +
    'errors: tui=TRuntimeBridge.LastErrorCode/Text' + #10 +
    'errors: tools=TToolResult.Error(阶段前缀)' + #10 +
    'errors: runtime=ESessionOpFailed/ERuntimeError(具名)' + #10 +
    'errors: server=JSON-RPC error object(code/message)' + #10 +
    'crashdir: <base>/crashes/<id>.txt' + #10 +
    'otel: not implemented (K6.6 documents, no agent)';
end;

end.
