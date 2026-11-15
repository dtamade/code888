{ R-B51：项目层放宽规则的「用户已接受」持久化（纯编解码 + 薄 IO）。

  为什么需要：R-B50 把项目层 `permission.rules` 按「收紧/放宽」分级，
  `allow` 必须出现在用户已接受清单里才生效。清单若是纯内存，用户每次
  启动都要重新接受——等于没做。

  存储：`<home>/project-accepts.json`，形如

      {"version":1,"accept":[{"project":"/abs/.code888/config.toml","rule":"allow Exec \"npm publish\""}]}

  按 **项目路径 + 规则原文** 双键记账：同一个 workspace 里的不同仓库互不
  串味；项目改了规则行就自然失配 → 重新询问（不静默继承旧授权）。

  容错（沿 foldpersist 姿势）：坏 TOML / 根非表 → False + 空表；缺字段
  的条目跳过；上限 512 条截断保首（防坏文件膨胀）；解析前字节帽 1MiB。

  零 FPC RTL；只用 core.json（复用其 TOML 前端）+ core.fs/path。
}
unit code888.workspace.permission.accepts;

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  code888.workspace.permission;

type
  { 一条「已接受」记录。 }
  TProjectRuleAccept = record
    Project: string;   { 项目层 config.toml 的绝对路径 }
    Rule: string;      { 规则原文（PermRuleToStr 形） }
  end;
  TProjectRuleAcceptArray = array of TProjectRuleAccept;

const
  { 条目上限（防坏文件膨胀；超出截断保首）。 }
  kProjectAcceptMaxCount = 512;
  { 解析前字节帽。 }
  kProjectAcceptMaxBytes = 1048576;

{ 解析：坏输入 → False + 空表；合法但无条目 → True + 空表。 }
function ProjectAcceptsParse(const AText: string;
  out AItems: TProjectRuleAcceptArray): Boolean;
{ 序列化（稳定序 = 输入序；空表 → 合法空文件）。 }
function ProjectAcceptsRender(const AItems: TProjectRuleAcceptArray): string;
{ 查：该项目是否已接受这条规则（Project + Rule 精确）。 }
function ProjectAcceptsHas(const AItems: TProjectRuleAcceptArray;
  const AProject, ARule: string): Boolean;
{ 追加一条（已存在则 no-op）；返回是否真的新增。 }
function ProjectAcceptsAdd(var AItems: TProjectRuleAcceptArray;
  const AProject, ARule: string): Boolean;
{ R-B52：撤销一条（Project + Rule 精确）；返回是否真的删到。 }
function ProjectAcceptsRemove(var AItems: TProjectRuleAcceptArray;
  const AProject, ARule: string): Boolean;
{ R-B52：列出某项目已接受的规则原文（序即记录序；供 UI 展示与撤销索引）。 }
function ProjectAcceptsListFor(const AItems: TProjectRuleAcceptArray;
  const AProject: string): TStringArray;
{ 把该项目已接受的规则转成 TPermRule 清单——供
  BuildDefaultPermissionContext 的 AAcceptedProjectAllows 使用。
  无法解析的规则行跳过（fail-soft：坏记录不该阻塞启动）。 }
function ProjectAcceptsRulesFor(const AItems: TProjectRuleAcceptArray;
  const AProject: string): TPermRuleArray;

{ 文件路径（<home>/project-accepts.toml；home 空 → ''）。 }
function ProjectAcceptsPath(const AHome: string): string;
{ 读盘（缺文件/坏文件 → 空表 + False；调用方 fail-soft 继续启动）。 }
function ProjectAcceptsLoad(const AHome: string;
  out AItems: TProjectRuleAcceptArray): Boolean;
{ 写盘（core WriteAtomic：同目录临时 + rename；0600）。空表 = no-op。 }
function ProjectAcceptsSave(const AHome: string;
  const AItems: TProjectRuleAcceptArray): Boolean;

implementation

uses
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.fs.base,
  nextpas.core.path,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.json.builder,
  nextpas.core.text.conv;

{ 判断整段文本是否只含空行与 `#` 注释（用于把「无键文件」当空表）。 }
function ProjectAcceptsOnlyComments(const AText: string): Boolean;
var
  I, LStart: Integer;
  L, LT: string;
begin
  Result := True;
  LStart := 1;
  for I := 1 to System.Length(AText) + 1 do
    if (I > System.Length(AText)) or (AText[I] = #10) then
    begin
      L := System.Copy(AText, LStart, I - LStart);
      LStart := I + 1;
      LT := Trim(L);
      if (LT <> '') and (LT[1] <> '#') then
        Exit(False);
    end;
end;

function ProjectAcceptsPath(const AHome: string): string;
begin
  Result := '';
  if Trim(AHome) = '' then
    Exit;
  Result := PathJoinN([AHome, 'project-accepts.json']);
end;

function ProjectAcceptsParse(const AText: string;
  out AItems: TProjectRuleAcceptArray): Boolean;
var
  Doc: IJsonDocument;
  Root, Arr, It, PV, RV: TJsonValue;
  I, N: Integer;
  L: TProjectRuleAccept;
begin
  AItems := nil;
  Result := False;
  if System.Length(AText) > kProjectAcceptMaxBytes then
    Exit;
  if Trim(AText) = '' then
    Exit(True);   { 空文件 = 合法空表 }
  Doc := JsonParse(AText);
  if Doc.HasError then
  begin
    { 只有注释行的文件：core TOML 前端把「无键」判成解析错误，
      但语义上这就是空表。逐行确认每行都是空/注释才放行（不放过
      真正的坏语法）。 }
    if ProjectAcceptsOnlyComments(AText) then
      Exit(True);
    Exit;
  end;
  Root := Doc.Root;
  if not Root.IsObject then
    Exit;
  Arr := Root.ObjectGet('accept');
  if not (Arr.IsValid and (Arr.Kind = jnkArray)) then
    Exit(True);   { 合法文件、无条目 }
  N := 0;
  for I := 0 to Integer(Arr.ArrayLen) - 1 do
  begin
    if N >= kProjectAcceptMaxCount then
      Break;
    It := Arr.ArrayGet(I);
    if not It.IsObject then
      Continue;
    PV := It.ObjectGet('project');
    RV := It.ObjectGet('rule');
    if not (PV.IsValid and (PV.Kind = jnkString)) then
      Continue;
    if not (RV.IsValid and (RV.Kind = jnkString)) then
      Continue;
    L.Project := PV.AsStr.ToString;
    L.Rule := RV.AsStr.ToString;
    if (L.Project = '') or (L.Rule = '') then
      Continue;
    System.SetLength(AItems, N + 1);
    AItems[N] := L;
    Inc(N);
  end;
  Result := True;
end;

function ProjectAcceptsRender(const AItems: TProjectRuleAcceptArray): string;
var
  B: IJsonBuilder;
  I: Integer;
begin
  { 用 JSON 而不是 TOML：core 的 TOML 前端不支持 `[[table]]` 数组表
    （实测 JsonParse('[[accept]]...') 直接 HasError），而本文件是我们
    自己读写、无人工编辑需求，JSON 更稳。文件后缀随之改为 .json。 }
  B := JsonBuilder(1024);
  B.BeginObject;
  B.Key('version');
  B.Int(1);
  B.Key('accept');
  B.BeginArray;
  for I := 0 to High(AItems) do
  begin
    B.BeginObject;
    B.Key('project');
    B.Str(AItems[I].Project);
    B.Key('rule');
    B.Str(AItems[I].Rule);
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

function ProjectAcceptsLoad(const AHome: string;
  out AItems: TProjectRuleAcceptArray): Boolean;
var
  P: string;
begin
  AItems := nil;
  Result := False;
  P := ProjectAcceptsPath(AHome);
  if P = '' then
    Exit;
  try
    if not Exists(P) then
      Exit;
    Result := ProjectAcceptsParse(ReadFileText(P), AItems);
  except
    on E: Exception do
    begin
      AItems := nil;
      Result := False;
    end;
  end;
end;

function ProjectAcceptsSave(const AHome: string;
  const AItems: TProjectRuleAcceptArray): Boolean;
var
  P: string;
begin
  Result := False;
  P := ProjectAcceptsPath(AHome);
  if P = '' then
    Exit;
  { R-B52：空表必须**真的落盘**（写空 accept 数组），不能 no-op。R-B51 的
    「空表 no-op」在撤销全部时是错的：回执说撤了，磁盘却留着旧授权，
    重启后规则又生效——这是用户能直接撞上的安全缺陷。 }
  try
    WriteAtomic(P, TBytes(ProjectAcceptsRender(AItems)), $180);
    Result := True;
  except
    on E: Exception do
      Result := False;
  end;
end;

function ProjectAcceptsHas(const AItems: TProjectRuleAcceptArray;
  const AProject, ARule: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(AItems) do
    if (AItems[I].Project = AProject) and (AItems[I].Rule = ARule) then
      Exit(True);
end;

function ProjectAcceptsAdd(var AItems: TProjectRuleAcceptArray;
  const AProject, ARule: string): Boolean;
begin
  Result := False;
  if (AProject = '') or (ARule = '') then
    Exit;
  if ProjectAcceptsHas(AItems, AProject, ARule) then
    Exit;
  if System.Length(AItems) >= kProjectAcceptMaxCount then
    Exit;
  System.SetLength(AItems, System.Length(AItems) + 1);
  AItems[System.Length(AItems) - 1].Project := AProject;
  AItems[System.Length(AItems) - 1].Rule := ARule;
  Result := True;
end;

function ProjectAcceptsRemove(var AItems: TProjectRuleAcceptArray;
  const AProject, ARule: string): Boolean;
var
  I, K: Integer;
begin
  Result := False;
  for I := 0 to High(AItems) do
    if (AItems[I].Project = AProject) and (AItems[I].Rule = ARule) then
    begin
      { 手工左移后缩短：T7 公约禁非内建裸 System.Delete（存量冻结只减
        不增），本处是新增代码，故不引入新的裸调。 }
      for K := I to High(AItems) - 1 do
        AItems[K] := AItems[K + 1];
      if System.Length(AItems) > 0 then
        System.SetLength(AItems, System.Length(AItems) - 1);
      Exit(True);
    end;
end;

function ProjectAcceptsListFor(const AItems: TProjectRuleAcceptArray;
  const AProject: string): TStringArray;
var
  I, N: Integer;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(AItems) do
    if AItems[I].Project = AProject then
    begin
      System.SetLength(Result, N + 1);
      Result[N] := AItems[I].Rule;
      Inc(N);
    end;
end;


function ProjectAcceptsRulesFor(const AItems: TProjectRuleAcceptArray;
  const AProject: string): TPermRuleArray;
var
  I, N: Integer;
  R: TPermRule;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(AItems) do
    if AItems[I].Project = AProject then
      if TryParsePermRuleText(AItems[I].Rule, R) then
      begin
        System.SetLength(Result, N + 1);
        Result[N] := R;
        Inc(N);
      end;
end;

end.
