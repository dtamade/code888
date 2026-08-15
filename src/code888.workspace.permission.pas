unit code888.workspace.permission;

{**
 * workspace/permission — 权限裁决（D6/D25）
 * Decide 只看 PermissionClass；无 IO；无会话状态（纯函数倾向）。
 * 白名单内容匹配（Exec 命令主名 / Net 主机）是 class 策略内部规则，
 * 不作为裁决主分支；工具名仅出现在 reason 与审计。
 *}
{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.path,
  nextpas.core.json,
  nextpas.core.text.conv,
  code888.protocol;

type
  TPClassSet = set of TPermissionClass;

  { D-Deep7: 顶层权限档位（纯数据；TOML `permission.profile` 注入）。
    ppUnspecified（0 值，未启用）：保持旧语义——Trusted 原样、各策略照旧。
    显式档位主导 Ctx.Trusted：read-only→false（一切 need_confirm）；
    workspace/full-access→true（信任免除确认）。见 Decide 分支。 }
  TPermissionProfile = (ppUnspecified, ppReadOnly, ppWorkspace, ppFullAccess);

  TPermissionDecision = record
    Allowed: Boolean;
    Reason: string;
    NeedConfirm: Boolean;
  end;

  TPermissionContext = record
    LogicalRoot: string;
    CanonicalRoot: string;
    ExecAllowlist: TStringArray;
    NetAllowlist: TStringArray;
    ExecDenylist: TStringArray;
    NetDenylist: TStringArray;
    ProtectedMetadataNames: TStringArray;
    Trusted: Boolean;
    { D-Deep7: 显式权限档位；ppUnspecified=未启用（兼容旧行为） }
    Profile: TPermissionProfile;
    { D-Deep7: workspace 档写路径白名单（绝对路径前缀；空=根内全量）。
      对照 codex `writable_roots`。full-access 无视此表（根内全量）。 }
    WriteAllowlist: TStringArray;
    CallInput: string;
    { M11: class 级 override（cli --allow/--deny）。deny 优先（fail-closed）。 }
    AllowClasses: TPClassSet;
    DenyClasses: TPClassSet;
  end;

  TStrategyFunc = function(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;

  TStrategy = record
    Class_: TPermissionClass;
    Func: TStrategyFunc;
  end;

function Decide(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
function Decide(const Spec: TToolSpec): TPermissionDecision;
function DefaultPermissionContext: TPermissionContext;

{ D-Deep7: 解析 profile 词面——''/空 → ppUnspecified（未启用）；
  'read-only' / 'workspace' / 'full-access'（大小写不敏感）→ 对应档；
  其他 → ppReadOnly（fail-closed 降级，对照 codex 违禁回落 read_only） }
function ParsePermissionProfile(const S: string): TPermissionProfile;
function PermissionProfileToStr(const AProfile: TPermissionProfile): string;

{ 策略表驱动；默认六类已注册（Pure…Meta + 未知 deny）。
  同 class 再次 Register 覆盖，不重复追加。 }
procedure RegisterStrategy(const AClass: TPermissionClass;
  const AFunc: TStrategyFunc);

{ 可测 helpers（README 公开入口；Decide 内部复用） }
function CheckPath(const LogicalRoot, APath: string): Boolean;
function CheckPath(const LogicalRoot, CanonicalRoot, APath: string): Boolean;
{ 共享路径包含判断：APath 规范化后（斜杠化、去尾部分隔符）等于 ARoot
  或以 'ARoot/' 为前缀。纯字符串无 IO；tools / worktree 复用同一份前缀逻辑。 }
function PathStartsWithRoot(const ARoot, APath: string): Boolean;
function CheckExecAllowlist(const Command: string;
  const Allowlist: TStringArray): Boolean;
function CheckExecDenylist(const Command: string;
  const Denylist: TStringArray): Boolean;
function CheckNetAllowlist(const CallInput: string;
  const Allowlist: TStringArray): Boolean;
function CheckNetDenylist(const CallInput: string;
  const Denylist: TStringArray): Boolean;
function HasCommandChain(const Input: string): Boolean;
function IsProtectedMetadataPath(const APath: string;
  const ProtectedNames: TStringArray): Boolean;

{ 从 Exec 输入提取命令主名：首 token；含路径时取 base。空输入 → '' }
function ExecCommandPrincipal(const Input: string): string;
{ 从 CallInput（URL 或 JSON 文本）提取 host；失败 → '' }
function NetHostFromInput(const CallInput: string): string;
{ 从 CallInput 提取 scheme/host/port 三元组；失败 → Host='' }
type
  TNetEndpoint = record
    Scheme: string;
    Host: string;
    Port: string;
  end;
function NetEndpointFromInput(const CallInput: string): TNetEndpoint;
{ deny 条目匹配：支持 host / host:port / scheme://host[:port] }
function NetEndpointMatchesEntry(const Ep: TNetEndpoint; const Entry: string): Boolean;
{ 合并 CallInput / Spec.Input 得到 path 候选；空 schema 对象视为空 }
function PathCandidate(const Spec: TToolSpec; const Ctx: TPermissionContext): string;
{ 合并得到 Exec 命令行候选 }
function ExecInputCandidate(const Spec: TToolSpec; const Ctx: TPermissionContext): string;

implementation

var
  GStrategyTable: array of TStrategy;

{ ---- profile ---- }

function ParsePermissionProfile(const S: string): TPermissionProfile;
var
  L: string;
begin
  L := LowerCase(Trim(S));
  if L = '' then
    Result := ppUnspecified
  else if L = 'read-only' then
    Result := ppReadOnly
  else if L = 'workspace' then
    Result := ppWorkspace
  else if L = 'full-access' then
    Result := ppFullAccess
  else
    Result := ppReadOnly;  { fail-closed：非法值降级最严档 }
end;

function PermissionProfileToStr(const AProfile: TPermissionProfile): string;
begin
  case AProfile of
    ppUnspecified: Result := 'unspecified';
    ppReadOnly: Result := 'read-only';
    ppWorkspace: Result := 'workspace';
    ppFullAccess: Result := 'full-access';
  else
    Result := 'unknown';
  end;
end;

{ MakeToolSpec 空串会归一成空 JSON 对象；裁决侧视为无有效输入 }
function IsBlankPayload(const S: string): Boolean;
var
  T: string;
begin
  T := Trim(S);
  Result := (T = '') or (T = '{}') or (T = JSON_EMPTY_OBJECT);
end;

{ 从 JSON 文本安全提取字符串字段（经 nextpas.core.json；纯内存无 IO）。
  非 JSON / 字段缺失 / 值非字符串 → 返回 False。 }
function TryJsonStrField(const Json, Field: string; out Value: string): Boolean;
var
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  Result := False;
  Value := '';
  if (Json = '') or (Field = '') then
    Exit;
  if not TryJsonParse(Json, Doc) then
    Exit;
  if Doc.HasError then
    Exit;
  V := Doc.Root.ObjectGet(Field);
  if not V.IsValid or not V.IsStr then
    Exit;
  Value := string(V.AsStr.ToString);
  Result := True;
end;

{ JSON 对象是否含某字段（区分"字段为空"与"字段不存在"） }
function JsonHasField(const Json, Field: string): Boolean;
var
  Doc: IJsonDocument;
begin
  Result := False;
  if (Json = '') or (Field = '') then
    Exit;
  if not TryJsonParse(Json, Doc) then
    Exit;
  if Doc.HasError then
    Exit;
  Result := Doc.Root.ObjectHas(Field);
end;

function EffectivePayload(const Preferred, Fallback: string): string;
begin
  if not IsBlankPayload(Preferred) then
    Result := Trim(Preferred)
  else if not IsBlankPayload(Fallback) then
    Result := Trim(Fallback)
  else
    Result := '';
end;

function PathCandidate(const Spec: TToolSpec; const Ctx: TPermissionContext): string;
var
  Raw, Extracted: string;
begin
  Raw := EffectivePayload(Ctx.CallInput, string(Spec.Input));
  if Raw = '' then
    Exit('');
  { JSON 调用参数优先取 path 字段（经 core.json 解析） }
  if (Pos('{', Raw) = 1) then
  begin
    if TryJsonStrField(Raw, 'path', Extracted) and (Extracted <> '') then
      Exit(Extracted);
    { path 字段存在但值为空 → 空 path }
    if JsonHasField(Raw, 'path') then
      Exit('');
  end;
  Result := Raw;
end;

function ExecInputCandidate(const Spec: TToolSpec; const Ctx: TPermissionContext): string;
var
  Raw, Extracted: string;
begin
  { CallInput 权威（D-Deep2 与 PathCandidate 一致）；Spec.Input 仅 fallback：
    runtime 实参场景 Spec.Input 是 schema（非空），若优先会拿 schema 当命令。
    修复 2026-08-15：原实现 Spec.Input 优先，runtime Exec 裁决恒拿 schema 文本。 }
  Raw := EffectivePayload(Ctx.CallInput, string(Spec.Input));
  if Raw = '' then
    Exit('');
  if Pos('{', Raw) = 1 then
  begin
    if TryJsonStrField(Raw, 'command', Extracted) and (Extracted <> '') then
      Exit(Extracted);
    if TryJsonStrField(Raw, 'cmd', Extracted) and (Extracted <> '') then
      Exit(Extracted);
  end;
  Result := Raw;
end;

function Denied(const Spec: TToolSpec; const ClassStr, Detail: string): TPermissionDecision;
begin
  Result.Allowed := False;
  Result.NeedConfirm := False;
  Result.Reason := 'PermissionDenied tool=' + Spec.Name +
    ' class=' + ClassStr + ': ' + Detail;
end;

function AllowedOk: TPermissionDecision;
begin
  Result.Allowed := True;
  Result.NeedConfirm := False;
  Result.Reason := '';
end;

{ ---- path ---- }

{ 内部：单次前缀检查（normalized 或 canonical 拼写） }
function PathStartsWithRoot(const ARoot, APath: string): Boolean;
var
  R, P: string;
begin
  R := ExcludeTrailingPathDelimiter(PathToSlash(ARoot));
  P := PathToSlash(APath);
  Result := (P = R) or (Pos(R + '/', P) = 1);
end;

{ 双拼写检查：lexical(normalized) + canonical（若提供）。
  符号链接绕过防护（对照 codex normalized_and_canonical_candidates）：
  - CanonicalRoot 为空时退化为纯 lexical（permission 无 IO 不变量不变）
  - CanonicalRoot 由上层 workspace（有 IO）填充，permission 不自己调 realpath
  - 任一拼写出根 → deny（fail-closed） }
function CheckPath(const LogicalRoot, CanonicalRoot, APath: string): Boolean;
var
  R, P, Raw: string;
begin
  Raw := Trim(APath);
  if Raw = '' then
    Exit(False);
  R := PathNormalize(LogicalRoot);
  if R = '' then
  begin
    { 无根上下文：仅接受相对路径（纯字符串检查，无 IO） }
    Result := not PathIsAbsolute(Raw);
    Exit;
  end;
  { lexical 拼写 }
  if PathIsAbsolute(Raw) then
    P := PathNormalize(Raw)
  else
    P := PathNormalize(PathJoin(R, Raw));
  Result := PathStartsWithRoot(R, P);
  if not Result then
    Exit;
  { canonical 拼写（若上层提供 CanonicalRoot） }
  if CanonicalRoot <> '' then
  begin
    if PathIsAbsolute(Raw) then
      P := PathNormalize(Raw)
    else
      P := PathNormalize(PathJoin(PathNormalize(CanonicalRoot), Raw));
    Result := PathStartsWithRoot(PathNormalize(CanonicalRoot), P);
  end;
end;

{ 向后兼容重载：无 CanonicalRoot（纯 lexical） }
function CheckPath(const LogicalRoot, APath: string): Boolean;
begin
  Result := CheckPath(LogicalRoot, '', APath);
end;

{ 检查路径任一段是否命中受保护元数据名（.git/.code888 等）。
  用 '/' 分段逐段比较；纯字符串无 IO。
  示例：.git/config → .git 命中 → True
        sub/.git/hooks → .git 命中（嵌套也拒）→ True
        normal.txt → 不命中 → False }
function IsProtectedMetadataPath(const APath: string;
  const ProtectedNames: TStringArray): Boolean;
var
  SlashPath, Seg: string;
  I, J, Start, Stop: Integer;
begin
  Result := False;
  if (APath = '') or (Length(ProtectedNames) = 0) then
    Exit;
  SlashPath := PathToSlash(APath);
  Start := 1;
  while Start <= Length(SlashPath) do
  begin
    { 跳过连续 '/' }
    while (Start <= Length(SlashPath)) and (SlashPath[Start] = '/') do
      Inc(Start);
    if Start > Length(SlashPath) then
      Break;
    Stop := Start;
    while (Stop <= Length(SlashPath)) and (SlashPath[Stop] <> '/') do
      Inc(Stop);
    Seg := Copy(SlashPath, Start, Stop - Start);
    for J := 0 to High(ProtectedNames) do
      if Seg = ProtectedNames[J] then
        Exit(True);
    Start := Stop + 1;
  end;
end;

{ ---- Exec ---- }

{ 检测 shell 元字符链；fail-closed：有链即 deny（不拆解每段）。
  覆盖 &&、||、;、|、$()、反引号、重定向 > ——
  复杂命令统一拒，用户需拆成多次调用或显式批准。 }
function HasCommandChain(const Input: string): Boolean;
begin
  Result := (Pos('&&', Input) > 0) or (Pos('||', Input) > 0) or
    (Pos(';', Input) > 0) or (Pos('|', Input) > 0) or
    (Pos('$(', Input) > 0) or (Pos('`', Input) > 0) or
    (Pos('>', Input) > 0);
end;

function ExecCommandPrincipal(const Input: string): string;
var
  S: string;
  I: Integer;
begin
  S := Trim(Input);
  if S = '' then
    Exit('');
  { 首 token：空白分隔 }
  I := 1;
  while (I <= Length(S)) and not (S[I] in [' ', #9, #10, #13]) do
    Inc(I);
  S := Copy(S, 1, I - 1);
  { 含路径时取 base（/usr/bin/ls → ls） }
  if (Pos('/', S) > 0) or (Pos('\', S) > 0) then
    Result := PathBase(S)
  else
    Result := S;
end;

function CheckExecAllowlist(const Command: string;
  const Allowlist: TStringArray): Boolean;
var
  Cmd: string;
  I: Integer;
begin
  Cmd := Trim(Command);
  if Cmd = '' then
    Exit(False);
  for I := 0 to High(Allowlist) do
    if Cmd = Allowlist[I] then
      Exit(True);
  Result := False;
end;

{ deny 优先：命令主名在 denylist → True（拒绝）。nil/空数组 → False。 }
function CheckExecDenylist(const Command: string;
  const Denylist: TStringArray): Boolean;
var
  Cmd: string;
  I: Integer;
begin
  Cmd := Trim(Command);
  if Cmd = '' then
    Exit(False);
  for I := 0 to High(Denylist) do
    if Cmd = Denylist[I] then
      Exit(True);
  Result := False;
end;

{ ---- Net ---- }

{ 从 CallInput 提取 scheme/host/port 三元组。
  支持格式：scheme://host:port/path、host:port、JSON {"url":"..."}。
  解析失败 -> Host=''。
  对照 codex HostApprovalKey{host,protocol,port}。 }
function NetEndpointFromInput(const CallInput: string): TNetEndpoint;
var
  S, H, Sch: string;
  I, Start, Stop, Colon: Integer;
begin
  Result.Scheme := '';
  Result.Host := '';
  Result.Port := '';
  S := Trim(CallInput);
  if S = '' then
    Exit;
  { 优先找 scheme://host }
  I := Pos('://', S);
  if I > 0 then
  begin
    Sch := Copy(S, 1, I - 1);
    Result.Scheme := LowerCase(Sch);
    Start := I + 3;
  end
  else
  begin
    { 无 scheme：跳过常见 JSON 前缀到第一个字母/数字 }
    Start := 1;
    while (Start <= Length(S)) and not (S[Start] in ['A'..'Z', 'a'..'z', '0'..'9']) do
      Inc(Start);
  end;
  if Start > Length(S) then
    Exit;
  Stop := Start;
  while Stop <= Length(S) do
  begin
    if S[Stop] in ['/', ':', '?', '#', '"', '''', ' ', #9, #10, #13, '}', ','] then
      Break;
    Inc(Stop);
  end;
  H := Copy(S, Start, Stop - Start);
  { 去掉 userinfo user@host }
  I := Pos('@', H);
  if I > 0 then
    H := Copy(H, I + 1, MaxInt);
  { 提取 port：host 后紧跟 :port }
  if (Stop <= Length(S)) and (S[Stop] = ':') then
  begin
    I := Stop + 1;
    Stop := I;
    while (Stop <= Length(S)) and (S[Stop] in ['0'..'9']) do
      Inc(Stop);
    if Stop > I then
      Result.Port := Copy(S, I, Stop - I);
  end;
  Result.Host := LowerCase(H);
end;

function NetHostFromInput(const CallInput: string): string;
begin
  Result := NetEndpointFromInput(CallInput).Host;
end;

function HostMatchesAllowEntry(const Host, Entry: string): Boolean;
var
  E: string;
begin
  if (Host = '') or (Entry = '') then
    Exit(False);
  E := LowerCase(Entry);
  { 精确 或 子域后缀（api.example.com 对 example.com） }
  Result := (Host = E) or
    ((Length(Host) > Length(E) + 1) and
      (Copy(Host, Length(Host) - Length(E), Length(E) + 1) = '.' + E));
end;

{ deny 条目匹配：支持 host / host:port / scheme://host[:port]。
  - 条目含 scheme://：要求 scheme+host 都匹配
  - 条目含 :port（无 scheme）：要求 host+port 都匹配
  - 条目仅 host：host 精确或子域（宽松，与 allow 同语义）
  对照 grok allow/deny 异构匹配：deny 精确防 fail-open。 }
function NetEndpointMatchesEntry(const Ep: TNetEndpoint; const Entry: string): Boolean;
var
  E, EHost, EPort, EScheme: string;
  Colon, Slashes: Integer;
begin
  Result := False;
  if (Ep.Host = '') or (Entry = '') then
    Exit;
  E := Trim(Entry);
  { 解析条目 }
  EScheme := '';
  EHost := E;
  EPort := '';
  Slashes := Pos('://', E);
  if Slashes > 0 then
  begin
    EScheme := LowerCase(Copy(E, 1, Slashes - 1));
    EHost := Copy(E, Slashes + 3, MaxInt);
  end;
  Colon := Pos(':', EHost);
  if Colon > 0 then
  begin
    EPort := Copy(EHost, Colon + 1, MaxInt);
    EHost := Copy(EHost, 1, Colon - 1);
  end;
  EHost := LowerCase(EHost);
  { host 匹配（精确或子域） }
  if not HostMatchesAllowEntry(Ep.Host, EHost) then
    Exit;
  { scheme 匹配（条目有 scheme 则要求精确；条目无 scheme 则不限制） }
  if (EScheme <> '') and (Ep.Scheme <> EScheme) then
    Exit;
  { port 匹配（条目有 port 则要求精确；条目无 port 则不限制） }
  if (EPort <> '') and (Ep.Port <> EPort) then
    Exit;
  Result := True;
end;

function CheckNetAllowlist(const CallInput: string;
  const Allowlist: TStringArray): Boolean;
var
  Ep: TNetEndpoint;
  I: Integer;
begin
  Ep := NetEndpointFromInput(CallInput);
  if Ep.Host = '' then
    Exit(False);
  for I := 0 to High(Allowlist) do
    if NetEndpointMatchesEntry(Ep, Allowlist[I]) then
      Exit(True);
  Result := False;
end;

{ deny 优先：endpoint 在 denylist -> True（拒绝）。nil/空数组 -> False。 }
function CheckNetDenylist(const CallInput: string;
  const Denylist: TStringArray): Boolean;
var
  Ep: TNetEndpoint;
  I: Integer;
begin
  Ep := NetEndpointFromInput(CallInput);
  if Ep.Host = '' then
    Exit(False);
  for I := 0 to High(Denylist) do
    if NetEndpointMatchesEntry(Ep, Denylist[I]) then
      Exit(True);
  Result := False;
end;

{ ---- strategies ---- }

function StrategyPure(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
begin
  Result := AllowedOk;
end;

function StrategyRead(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
var
  P: string;
begin
  P := PathCandidate(Spec, Ctx);
  if P = '' then
    Result := Denied(Spec, 'Read', 'empty path')
  else if not CheckPath(Ctx.LogicalRoot, Ctx.CanonicalRoot, P) then
    Result := Denied(Spec, 'Read', 'path outside logical_root: ' + P)
  else
  begin
    Result := AllowedOk;
    Result.NeedConfirm := not Ctx.Trusted;
  end;
end;

function StrategyWrite(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
var
  P: string;
  I: Integer;
begin
  if not Ctx.Trusted then
  begin
    Result := Denied(Spec, 'Write', 'not trusted');
    Exit;
  end;
  P := PathCandidate(Spec, Ctx);
  if P = '' then
    Result := Denied(Spec, 'Write', 'empty path')
  else if not CheckPath(Ctx.LogicalRoot, Ctx.CanonicalRoot, P) then
    Result := Denied(Spec, 'Write', 'path outside logical_root: ' + P)
  else if IsProtectedMetadataPath(P, Ctx.ProtectedMetadataNames) then
    Result := Denied(Spec, 'Write', 'protected metadata path: ' + P)
  else if Length(Ctx.WriteAllowlist) > 0 then
  begin
    { D-Deep7: workspace 档写白名单（绝对路径前缀）。命中任一前缀即放行；
      空表=根内全量（未启用 / full-access 语义）。对照 codex writable_roots。 }
    for I := 0 to High(Ctx.WriteAllowlist) do
      if (Ctx.WriteAllowlist[I] <> '') and
         CheckPath(Ctx.WriteAllowlist[I], P) then
      begin
        Result := AllowedOk;
        Exit;
      end;
    Result := Denied(Spec, 'Write', 'path outside write_allowlist: ' + P);
  end
  else
    Result := AllowedOk;
end;

function StrategyExec(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
var
  Cmd, Source: string;
begin
  { 命令主名来自 Input/CallInput（D25 工具名恒为 Exec）。
    绝不把 Spec.Name 当白名单键——裁决不看工具名。 }
  Source := ExecInputCandidate(Spec, Ctx);
  { 命令链 fail-closed：含 &&/||/;/|/$()/`/ > → 拒（不拆解每段） }
  if HasCommandChain(Source) then
    Result := Denied(Spec, 'Exec', 'command chain not allowed: ' + Source)
  else
  begin
    Cmd := ExecCommandPrincipal(Source);
    if Cmd = '' then
      Result := Denied(Spec, 'Exec', 'empty command')
    else if CheckExecDenylist(Cmd, Ctx.ExecDenylist) then
      Result := Denied(Spec, 'Exec', 'command in denylist: ' + Cmd)
    else if not CheckExecAllowlist(Cmd, Ctx.ExecAllowlist) then
      Result := Denied(Spec, 'Exec', 'command not in allowlist: ' + Cmd)
    else
      Result := AllowedOk;
  end;
end;

function StrategyNet(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
var
  Source, UrlField, EpStr: string;
  Ep: TNetEndpoint;
begin
  Source := EffectivePayload(Ctx.CallInput, string(Spec.Input));
  if (Source <> '') and (Pos('{', Source) = 1) then
  begin
    if TryJsonStrField(Source, 'url', UrlField) and (UrlField <> '') then
      Source := UrlField;
  end;
  Ep := NetEndpointFromInput(Source);
  if Ep.Host = '' then
    Result := Denied(Spec, 'Net', 'empty or unparseable host')
  else
  begin
    EpStr := Ep.Host;
    if Ep.Port <> '' then
      EpStr := EpStr + ':' + Ep.Port;
    if Ep.Scheme <> '' then
      EpStr := Ep.Scheme + '://' + EpStr;
    if CheckNetDenylist(Source, Ctx.NetDenylist) then
      Result := Denied(Spec, 'Net', 'endpoint in denylist: ' + EpStr)
    else if not CheckNetAllowlist(Source, Ctx.NetAllowlist) then
      Result := Denied(Spec, 'Net', 'endpoint not in allowlist: ' + EpStr)
    else
      Result := AllowedOk;
  end;
end;

function StrategyMeta(const Spec: TToolSpec; const Ctx: TPermissionContext): TPermissionDecision;
begin
  Result.Allowed := True;
  Result.NeedConfirm := not Ctx.Trusted;
  Result.Reason := '';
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
var
  I: Integer;
begin
  for I := 0 to High(GStrategyTable) do
    if GStrategyTable[I].Class_ = AClass then
    begin
      GStrategyTable[I].Func := AFunc;
      Exit;
    end;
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
  { D-Deep7: profile 派生后的生效上下文（记录拷贝：profile 主导 Trusted） }
  C: TPermissionContext;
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

  C := Ctx;

  { M11: class 级 override（cli --allow/--deny）。deny 优先（fail-closed）。 }
  if Spec.Class_ in C.DenyClasses then
  begin
    Result.Reason := 'PermissionDenied tool=' + Spec.Name +
      ' class=' + PermissionClassToStr(Spec.Class_) + ': class denied by policy';
    Exit;
  end;
  if Spec.Class_ in C.AllowClasses then
  begin
    Result.Allowed := True;
    Result.NeedConfirm := not C.Trusted;
    Result.Reason := '';
    Exit;
  end;

  { D-Deep7: 顶层档位。ppUnspecified=未启用（不进入，旧语义）；
    显式档位主导 C.Trusted；read-only 对 Write/Exec/Net 整类拒绝（不查白名单）。
    位置在 M11 override 之后：用户显式 --allow 仍可放开整类拒绝。 }
  case C.Profile of
    ppReadOnly:
      begin
        C.Trusted := False;
        if Spec.Class_ in [pcWrite, pcExec, pcNet] then
        begin
          Result := Denied(Spec, PermissionClassToStr(Spec.Class_),
            'profile read-only');
          Exit;
        end;
      end;
    ppWorkspace, ppFullAccess:
      begin
        C.Trusted := True;
        { full-access: Write 放宽到根内全量——清写白名单；
          受保护元数据检查在 StrategyWrite 内,不豁免 }
        if C.Profile = ppFullAccess then
          C.WriteAllowlist := nil;
      end;
    ppUnspecified:
      ;
  end;

  S := GetStrategy(Spec.Class_);
  if S.Func = nil then
  begin
    Result.Reason := 'PermissionDenied tool=' + Spec.Name +
      ' class=' + PermissionClassToStr(Spec.Class_) + ': unknown class';
    Exit;
  end;

  Result := S.Func(Spec, C);
end;

function Decide(const Spec: TToolSpec): TPermissionDecision;
begin
  Result := Decide(Spec, DefaultPermissionContext);
end;

function DefaultPermissionContext: TPermissionContext;
begin
  Result.LogicalRoot := '';
  Result.CanonicalRoot := '';
  Result.ExecAllowlist := nil;
  Result.NetAllowlist := nil;
  Result.ExecDenylist := nil;
  Result.NetDenylist := nil;
  SetLength(Result.ProtectedMetadataNames, 2);
  Result.ProtectedMetadataNames[0] := '.git';
  Result.ProtectedMetadataNames[1] := '.code888';
  Result.Trusted := False;
  Result.Profile := ppUnspecified;
  Result.WriteAllowlist := nil;
  Result.CallInput := '';
  Result.AllowClasses := [];
  Result.DenyClasses := [];
end;

initialization
  InitDefaultStrategies;

end.
