unit code888.tools.converters;

{**
 * tools.converters — 旧签名桥接单源（tools-base 中性叶）。
 * 窄签名（TExecToolInvoke/TNetToolInvoke）与旧 TToolContext 签名互转；
 * 注册表旧签名保持一轮，窄注册（toolctx 阶段 RegisterExecInvoke/
 * RegisterNetInvoke 存 base TToolEntry 窄槽）经本单元调用时桥接，
 * 不在各 Tool* 内散落适配。
 * 零拷贝：const 入参引用 + 引用计数直接赋值（经 base 转换，无 Copy）。
 * 资源异常路径完整：nil 调用 fail-closed 具名错误结果；调用异常透传，
 * 本层无堆分配需释放。分层：仅依赖 base/errors + protocol/core；
 * 禁引 reg/impl/facade 与 workspace.*。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.json,
  code888.protocol,
  code888.tools.base;

{ 窄 Exec 经旧胖上下文调用（旧注册表/门面直调窄实现时桥接） }
function ExecInvokeThroughToolCtx(const AExec: TExecToolInvoke;
  const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
{ 窄 Net 经旧胖上下文调用 }
function NetInvokeThroughToolCtx(const ANet: TNetToolInvoke;
  const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
{ 旧签名经窄切片对调用（窄调用方复用旧实现时桥接；
  LogicalRoot/Cancel 以 AExec 为准，裁决面取 ANet，见 ToolCtxFromSlices） }
function ToolInvokeThroughSlices(const ATool: TToolInvoke;
  const AExec: TExecCtx; const ANet: TNetCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
{ P2-111 缺席文面单源（`converter: <kind> invoke is nil` 在三桥接 nil 守卫手写，
  改词须三改；此处叶常量唯一文本环 + 纯函数，三腿同词消费，门测同词钉住）。 }
function ConverterInvokeNilText(const AKind: string): string; inline;

implementation

uses
  code888.tools.errors;

const
  { P2-111 缺席前缀叶常量唯一文本环（`converter: ` + `<kind> invoke is nil`；
    三桥接 nil 守卫同词消费，门测同词钉住）。 }
  kConverterNilPrefix = 'converter: ';
  kConverterNilSuffix = ' invoke is nil';

{ P2-111 缺席文面纯函数（叶常量唯一文本环） }
function ConverterInvokeNilText(const AKind: string): string; inline;
begin
  Result := kConverterNilPrefix + AKind + kConverterNilSuffix;
end;

function ExecInvokeThroughToolCtx(const AExec: TExecToolInvoke;
  const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
var
  LExec: TExecCtx;
begin
  if not Assigned(AExec) then
  begin
    AResult := MakeErrResultCtx('', ACtx.LogicalRoot, AInput,
      ConverterInvokeNilText('exec'));
    Exit(False);
  end;
  LExec := ExecCtxFromToolCtx(ACtx);
  Result := AExec(LExec, AInput, AResult);
end;

function NetInvokeThroughToolCtx(const ANet: TNetToolInvoke;
  const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
var
  LNet: TNetCtx;
begin
  if not Assigned(ANet) then
  begin
    AResult := MakeErrResultCtx('', ACtx.LogicalRoot, AInput,
      ConverterInvokeNilText('net'));
    Exit(False);
  end;
  LNet := NetCtxFromToolCtx(ACtx);
  Result := ANet(LNet, AInput, AResult);
end;

function ToolInvokeThroughSlices(const ATool: TToolInvoke;
  const AExec: TExecCtx; const ANet: TNetCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
var
  LCtx: TToolContext;
begin
  if not Assigned(ATool) then
  begin
    AResult := MakeErrResultCtx('', AExec.LogicalRoot, AInput,
      ConverterInvokeNilText('tool'));
    Exit(False);
  end;
  LCtx := ToolCtxFromSlices(AExec, ANet);
  Result := ATool(LCtx, AInput, AResult);
end;

end.
