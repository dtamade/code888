{**
 * tools.skill — Skills 磁盘发现 + 按需加载（Wave 4 刀 15）。
 *
 * 约定（opencode skill / codex skills 对照后自定）：
 * 项目级 `<root>/.code888/skills/<name>/SKILL.md` +
 * 全局级 `<base>/.code888/skills/<name>/SKILL.md`
 * （base = CODE888_HOME，否则 HOME；沿 session 家目录口径）。
 * 文件形：`---` frontmatter（name 必需，description 可选）+ 正文。
 * 同名项目优先（去重）；名匹配大小写不敏感。
 *
 * `skill` 工具按需加载正文回模型（读两次：发现索引 + 正文；
 * 64KB 帽；缺失/超限具名失败）。分级只读由 planmode 侧
 * ExploreAllowsTool + runtime tier 键兑现，本单元只管发现与加载。
 *
 * 对照 opencode skill（借目录形 + 按需加载义；拒其全局与项目同权重——
 * 本仓项目优先）+ codex skills（借 SKILL.md frontmatter 形）。
 *}

{$I nextpas.core.settings.inc}

unit code888.tools.skill;

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.text.conv,
  nextpas.core.platform.env,
  code888.protocol,
  code888.tools.base;

const
  TOOL_SKILL = 'skill';
  SKILL_FILE = 'SKILL.md';
  SKILL_PROJECT_SUB = '.code888/skills';
  SKILL_GLOBAL_SUB = '.code888/skills';
  kSkillMaxFileBytes = 65536;
  kSkillMaxCount = 64;

type
  TSkillSource = (ssProject, ssGlobal);
  TSkillMeta = record
    Name: string;
    Description: string;
    Dir: string;             { skill 目录（含 SKILL.md） }
    Source: TSkillSource;
  end;
  TSkillMetaArray = array of TSkillMeta;

function SkillSourceToStr(ASource: TSkillSource): string;

{ SKILL.md 解析（纯函数）：frontmatter name 必需（缺失/坏形=False），
  description 缺省空，正文为闭合 `---` 之后全文（去首空行）。 }
function ParseSkillFile(const AText: string; out AName, ADescription,
  ABody: string): Boolean;

{ 全局技能基（CODE888_HOME 优先，否则 HOME；皆空=''，调用方跳过全局） }
function SkillGlobalBase: string;

{ 双源发现（项目优先同名去重；任一根空/不存在即跳过；64 上限） }
function DiscoverSkills(const AProjectRoot, AGlobalBase: string): TSkillMetaArray;

{ 名查（大小写不敏感；首个命中） }
function FindSkill(const ASkills: array of TSkillMeta; const AName: string;
  out AMeta: TSkillMeta): Boolean;

{ 正文加载（Dir/SKILL.md；缺失/超限 False + 具名 AErr） }
function LoadSkillBody(const AMeta: TSkillMeta; out ABody, AErr: string): Boolean;

{ skill 工具：{name} → 正文（头注名/源/描述一行 + 空行 + 正文） }
function ToolSkill(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;

implementation

uses
  nextpas.core.exception,
  code888.tools.errors;

function SkillSourceToStr(ASource: TSkillSource): string;
begin
  case ASource of
    ssProject: Result := 'project';
    ssGlobal: Result := 'global';
  end;
end;

function SkillNextLine(const S: string; var APos: Integer): string;
var
  LStart: Integer;
begin
  Result := '';
  if APos > Length(S) then
    Exit;
  LStart := APos;
  while (APos <= Length(S)) and (S[APos] <> #10) do
    Inc(APos);
  Result := Copy(S, LStart, APos - LStart);
  if (Result <> '') and (Result[Length(Result)] = #13) then
    Delete(Result, Length(Result), 1);
  if APos <= Length(S) then
    Inc(APos);
end;

function SplitKeyValue(const ALine: string; out AKey, AValue: string): Boolean;
var
  P: Integer;
begin
  Result := False;
  P := Pos(':', ALine);
  if P <= 1 then
    Exit;
  AKey := LowerCase(Trim(Copy(ALine, 1, P - 1)));
  AValue := Trim(Copy(ALine, P + 1, MaxInt));
  Result := AKey <> '';
end;

function ParseSkillFile(const AText: string; out AName, ADescription,
  ABody: string): Boolean;
var
  LPos: Integer;
  LLine, LKey, LValue: string;
begin
  Result := False;
  AName := '';
  ADescription := '';
  ABody := '';
  LPos := 1;
  if Trim(SkillNextLine(AText, LPos)) <> '---' then
    Exit;
  while LPos <= Length(AText) do
  begin
    LLine := SkillNextLine(AText, LPos);
    if Trim(LLine) = '---' then
      Break;
    if SplitKeyValue(LLine, LKey, LValue) then
    begin
      if LKey = 'name' then
        AName := LValue
      else if LKey = 'description' then
        ADescription := LValue;
    end;
  end;
  if AName = '' then
    Exit;
  ABody := Copy(AText, LPos, MaxInt);
  while (ABody <> '') and ((ABody[1] = #10) or (ABody[1] = #13)) do
    Delete(ABody, 1, 1);
  Result := True;
end;

function SkillGlobalBase: string;
begin
  Result := string(platform_env_get_str('CODE888_HOME'));
  if Result = '' then
    Result := string(platform_env_get_str('HOME'));
end;

procedure DiscoverInto(const ARoot: string; ASource: TSkillSource;
  var AOut: TSkillMetaArray);
var
  Dirs: TDirEntryArray;
  I: Integer;
  LSkillFile, LText: string;
  LBytes: TBytes;
  LName, LDesc, LBody: string;
  LMeta: TSkillMeta;
  J: Integer;
  LDup: Boolean;
begin
  if (ARoot = '') or (Length(AOut) >= kSkillMaxCount) then
    Exit;
  try
    Dirs := ReadDir(ARoot);
  except
    on E: Exception do
      Exit;
  end;
  for I := 0 to High(Dirs) do
  begin
    if Length(AOut) >= kSkillMaxCount then
      Break;
    if not Dirs[I].IsDir then
      Continue;
    if (Dirs[I].Name = '') or (Dirs[I].Name[1] = '.') then
      Continue;
    LSkillFile := PathJoin(ARoot, Dirs[I].Name);
    LSkillFile := PathJoin(LSkillFile, SKILL_FILE);
    try
      if not FileExists(LSkillFile) then
        Continue;
      LBytes := ReadFile(LSkillFile);
    except
      on E: Exception do
        Continue;
    end;
    if Length(LBytes) > kSkillMaxFileBytes then
      Continue;
    LText := UTF8BytesToString(LBytes);
    if not ParseSkillFile(LText, LName, LDesc, LBody) then
      Continue;
    LDup := False;
    for J := 0 to High(AOut) do
      if LowerCase(AOut[J].Name) = LowerCase(LName) then
      begin
        LDup := True;
        Break;
      end;
    if LDup then
      Continue;
    LMeta.Name := LName;
    LMeta.Description := LDesc;
    LMeta.Dir := PathJoin(ARoot, Dirs[I].Name);
    LMeta.Source := ASource;
    SetLength(AOut, Length(AOut) + 1);
    AOut[High(AOut)] := LMeta;
  end;
end;

function DiscoverSkills(const AProjectRoot, AGlobalBase: string): TSkillMetaArray;
begin
  Result := nil;
  if AProjectRoot <> '' then
    DiscoverInto(PathJoin(AProjectRoot, SKILL_PROJECT_SUB), ssProject, Result);
  if AGlobalBase <> '' then
    DiscoverInto(PathJoin(AGlobalBase, SKILL_GLOBAL_SUB), ssGlobal, Result);
end;

function FindSkill(const ASkills: array of TSkillMeta; const AName: string;
  out AMeta: TSkillMeta): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(ASkills) do
    if LowerCase(ASkills[I].Name) = LowerCase(AName) then
    begin
      AMeta := ASkills[I];
      Exit(True);
    end;
end;

function LoadSkillBody(const AMeta: TSkillMeta; out ABody, AErr: string): Boolean;
var
  LBytes: TBytes;
  LName, LDesc: string;
begin
  Result := False;
  ABody := '';
  AErr := '';
  try
    if not FileExists(PathJoin(AMeta.Dir, SKILL_FILE)) then
    begin
      AErr := 'skill file missing: ' + AMeta.Name;
      Exit;
    end;
    LBytes := ReadFile(PathJoin(AMeta.Dir, SKILL_FILE));
  except
    on E: Exception do
    begin
      AErr := 'skill read failed: ' + AMeta.Name;
      Exit;
    end;
  end;
  if Length(LBytes) > kSkillMaxFileBytes then
  begin
    AErr := 'skill too large: ' + AMeta.Name;
    Exit;
  end;
  if not ParseSkillFile(UTF8BytesToString(LBytes), LName, LDesc, ABody) then
  begin
    AErr := 'skill parse failed: ' + AMeta.Name;
    Exit;
  end;
  Result := True;
end;

function ToolSkill(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
var
  NV: TJsonValue;
  LName: string;
  LSkills: TSkillMetaArray;
  LMeta: TSkillMeta;
  LBody, LErr: string;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResultCtx(TOOL_SKILL, ACtx.LogicalRoot, AInput, 'input must be an object');
    Exit(False);
  end;
  NV := AInput.ObjectGet('name');
  if (not NV.IsValid) or (NV.Kind <> jnkString) then
  begin
    AResult := MakeErrResultCtx(TOOL_SKILL, ACtx.LogicalRoot, AInput, 'missing required field: name');
    Exit(False);
  end;
  LName := NV.AsStr.ToString;
  if Trim(LName) = '' then
  begin
    AResult := MakeErrResultCtx(TOOL_SKILL, ACtx.LogicalRoot, AInput, 'name must not be empty');
    Exit(False);
  end;
  LSkills := DiscoverSkills(ACtx.LogicalRoot, SkillGlobalBase);
  if not FindSkill(LSkills, LName, LMeta) then
  begin
    AResult := MakeErrResultCtx(TOOL_SKILL, ACtx.LogicalRoot, AInput, 'unknown skill: ' + Copy(LName, 1, 64));
    Exit(False);
  end;
  if not LoadSkillBody(LMeta, LBody, LErr) then
  begin
    AResult := MakeErrResultCtx(TOOL_SKILL, ACtx.LogicalRoot, AInput, LErr);
    Exit(False);
  end;
  AResult := MakeToolResultOkText('',
    '# ' + LMeta.Name + ' (' + SkillSourceToStr(LMeta.Source) + ')'#10 +
    LMeta.Description + #10#10 + LBody);
  Result := True;
end;

end.
