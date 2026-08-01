unit code888.workspace.permission;

{**
 * workspace/permission — 权限裁决（D6/D25）
 * Decide 只看 PermissionClass；无 IO；无会话状态（纯函数倾向）。
 * 白名单内容匹配（Exec 命令名 / Net 域名）是 class 策略内部规则，
 * 不作为裁决主分支；工具名仅出现在 reason 与审计。
 *}
{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.path,
  code888.protocol;

type
  TPermissionDecision = record
    Allowed: Boolean;
    Reason: string;
    NeedConfirm: Boolean;
  end;

  TPermissionContext = record
    LogicalRoot: string;
    ExecAllowlist: TStringArray;
    NetAllowlist: TStringArray;
    Trusted: Boolean;
    CallInput: string;
  end;

  TStrategyFunc = function(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;

  TStrategy = record
    Class_: TPermissionClass;
    Func: TStrategyFunc;
  end;

function Decide(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
function Decide(const Spec: TToolSpec): TPermissionDecision;
function DefaultPermissionContext: TPermissionContext;

{ 策略表驱动；默认六类已注册（Pure…Meta + 未知 deny） }
procedure RegisterStrategy(const AClass: TPermissionClass;
  const AFunc: TStrategyFunc);

implementation

var
  GStrategyTable: array of TStrategy;

function StrategyPure(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
begin
  Result.Allowed := True;
end;

function PathWithinRoot(const Root, APath: string): Boolean;
var
  R, P: string;
begin
  R := PathNormalize(Root);
  if R = '' then
  begin
    { 无根上下文：仅接受相对路径（纯字符串检查，无 IO） }
    Result := not PathIsAbsolute(APath);
    Exit;
  end;
  if PathIsAbsolute(APath) then
    P := PathNormalize(APath)
  else
    P := PathNormalize(PathJoin(R, APath));
  R := ExcludeTrailingPathDelimiter(PathToSlash(R));
  P := PathToSlash(P);
  Result := (P = R) or (Pos(R + '/', P) = 1);
end;

function Denied(const Spec: TToolSpec; const ClassStr, Detail: string): TPermissionDecision;
begin
  Result.Allowed := False;
  Result.NeedConfirm := False;
  Result.Reason := 'PermissionDenied tool=' + Spec.Name +
    ' class=' + ClassStr + ': ' + Detail;
end;

function StrategyRead(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
begin
  if not PathWithinRoot(Ctx.LogicalRoot, Spec.Input) then
    Result := Denied(Spec, 'Read', 'path outside logical_root: ' + Spec.Input)
  else
    Result.Allowed := True;
end;

function StrategyWrite(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
begin
  if not Ctx.Trusted then
    Result := Denied(Spec, 'Write', 'not trusted')
  else if not PathWithinRoot(Ctx.LogicalRoot, Spec.Input) then
    Result := Denied(Spec, 'Write', 'path outside logical_root: ' + Spec.Input)
  else
    Result.Allowed := True;
end;

function IsInAllowlist(const Value: string; const Allowlist: TStringArray): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Allowlist) do
    if Value = Allowlist[I] then
      Exit(True);
  Result := False;
end;

function StrategyExec(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
begin
  if not IsInAllowlist(Spec.Name, Ctx.ExecAllowlist) then
    Result := Denied(Spec, 'Exec', 'command not in allowlist')
  else
    Result.Allowed := True;
end;

function StrategyNet(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
var
  I: Integer;
begin
  { 白名单子串匹配 call_input（含 URL）；空输入或未命中 → deny }
  for I := 0 to High(Ctx.NetAllowlist) do
    if (Ctx.CallInput <> '') and (Pos(Ctx.NetAllowlist[I], Ctx.CallInput) > 0) then
    begin
      Result.Allowed := True;
      Exit;
    end;
  Result := Denied(Spec, 'Net', 'domain not in allowlist');
end;

function StrategyMeta(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
begin
  Result.Allowed := True;
  Result.NeedConfirm := not Ctx.Trusted;
end;

procedure InitDefaultStrategies;
begin
  RegisterStrategy(pcPure, @StrategyPure);
  RegisterStrategy(pcRead, @StrategyRead);
  RegisterStrategy(pcWrite, @StrategyWrite);
  RegisterStrategy(pcExec, @StrategyExec);
  RegisterStrategy(pcNet, @StrategyNet);
  RegisterStrategy(pcMeta, @StrategyMeta);
end;

procedure RegisterStrategy(const AClass: TPermissionClass;
  const AFunc: TStrategyFunc);
begin
  SetLength(GStrategyTable, Length(GStrategyTable) + 1);
  GStrategyTable[High(GStrategyTable)].Class_ := AClass;
  GStrategyTable[High(GStrategyTable)].Func := AFunc;
end;

function GetStrategy(const AClass: TPermissionClass): TStrategy;
var
  I: Integer;
begin
  for I := 0 to High(GStrategyTable) do
    if GStrategyTable[I].Class_ = AClass then
      Exit(GStrategyTable[I]);
  Result.Class_ := AClass;
  Result.Func := nil;
end;

function Decide(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
var
  S: TStrategy;
  Bad: Boolean;
begin
  Result.Allowed := False;
  Result.NeedConfirm := False;
  Result.Reason := '';

  { 枚举越界（未知 class）→ deny }
  Bad := (Ord(Spec.Class_) < Ord(Low(TPermissionClass))) or
    (Ord(Spec.Class_) > Ord(High(TPermissionClass)));
  if Bad then
  begin
    Result.Reason := 'PermissionDenied tool=' + Spec.Name +
      ' class=Unknown: unknown class value';
    Exit;
  end;

  S := GetStrategy(Spec.Class_);
  if S.Func = nil then
  begin
    Result.Reason := 'PermissionDenied tool=' + Spec.Name +
      ' class=' + PermissionClassToStr(Spec.Class_) + ': unknown class';
    Exit;
  end;

  Result := S.Func(Spec, Ctx);
end;

function Decide(const Spec: TToolSpec): TPermissionDecision;
begin
  Result := Decide(Spec, DefaultPermissionContext);
end;

function DefaultPermissionContext: TPermissionContext;
begin
  Result.LogicalRoot := '';
  Result.ExecAllowlist := nil;
  Result.NetAllowlist := nil;
  Result.Trusted := False;
  Result.CallInput := '';
end;
initialization
  InitDefaultStrategies;

end.
