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
  nextpas.core.bytes.ops,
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
  { P2-157 skill/agent装配文本叶常量唯一文本环（九件；LoadSkillBody 四腿 + LoadAgentBody 五腿共九腿同词消费，门测同词钉住） }
  kSkillFileMissingPrefix = 'skill file missing: ';
  kSkillReadFailedPrefix = 'skill read failed: ';
  kSkillTooLargePrefix = 'skill too large: ';
  kSkillParseFailedPrefix = 'skill parse failed: ';
  kUnknownAgentPrefix = 'unknown agent: ';
  kAgentFileMissingPrefix = 'agent file missing: ';
  kAgentReadFailedPrefix = 'agent read failed: ';
  kAgentTooLargePrefix = 'agent too large: ';
  kAgentParseFailedPrefix = 'agent parse failed: ';
  { P2-158 skill调用文本叶常量唯一文本环（三件；ToolSkill 缺名/空名/未知三腿同词消费，门测同词钉住） }
  kSkillNameMissingText = 'missing required field: name';
  kSkillNameEmptyText = 'name must not be empty';
  kUnknownSkillPrefix = 'unknown skill: ';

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

{ ── K6.5：Agent 可移植定义 + checksum 缓存 ───────────────────────────
  同一 Agent 跑 TUI 与 headless 一致：定义为纯数据（SKILL.md 兼容
  frontmatter 形 + 可选 model/tools 键，拒照搬外部 API），两宿主经同一
  `FindSkill/LoadAgentBody` 装配；正文 checksum（FNV-64 hex，委托 core
  单源）缓存命中零重解析；marketplace 明确后继。 }
type
  TAgentDef = record
    Name: string;
    Description: string;
    Model: string;           { 空=宿主缺省 }
    Tools: TStringArray;     { 空=宿主缺省 }
    Body: string;            { 正文（含头注一行，由调用方按需取） }
    Checksum: string;        { 正文 FNV-64 hex（缓存键） }
  end;

{ Agent 文件解析（纯函数：frontmatter name 必需 + 可选 model/tools；
  tools 为逗号分隔表；坏形=False） }
function ParseAgentFile(const AText: string; out ADef: TAgentDef): Boolean;
{ Agent 装配（Find + 正文 + checksum 一次；缓存命中零重解析；
  False + 具名 AErr；调用方 TUI/headless 共用） }
function LoadAgentBody(const ASkills: array of TSkillMeta; const AName: string;
  out ADef: TAgentDef; out AErr: string): Boolean;
{ 缓存探针（门测用：命中次数/解析次数） }
function AgentCacheHits: Integer;
function AgentCacheParses: Integer;
procedure AgentCacheClear;
{ P2-157 skill/agent装配文本纯函数（叶常量九件唯一文本环；LoadSkillBody 四腿 + LoadAgentBody 五腿同词消费，门测同词钉住） }
function SkillFileMissingText(const AName: string): string; inline;
function SkillReadFailedText(const AName: string): string; inline;
function SkillTooLargeText(const AName: string): string; inline;
function SkillParseFailedText(const AName: string): string; inline;
function UnknownAgentText(const AName64: string): string; inline;
function AgentFileMissingText(const AName: string): string; inline;
function AgentReadFailedText(const AName: string): string; inline;
function AgentTooLargeText(const AName: string): string; inline;
function AgentParseFailedText(const AName: string): string; inline;
{ P2-158 skill调用文本纯函数（叶常量三件唯一文本环；ToolSkill 缺名/空名/未知三腿同词消费，门测同词钉住） }
function SkillNameMissingText: string; inline;
function SkillNameEmptyText: string; inline;
function UnknownSkillText(const AName64: string): string; inline;

{ skill 工具：{name} → 正文（头注名/源/描述一行 + 空行 + 正文） }
function ToolSkill(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;

implementation

uses
  nextpas.core.exception,
  nextpas.core.checksum.fnv64,
  code888.tools.errors;

function SkillSourceToStr(ASource: TSkillSource): string;
begin
  case ASource of
    ssProject: Result := 'project';
    ssGlobal: Result := 'global';
  end;
end;

{ P2-157 skill/agent装配文本纯函数（叶常量唯一文本环） }
function SkillFileMissingText(const AName: string): string; inline;
begin
  Result := kSkillFileMissingPrefix + AName;
end;

function SkillReadFailedText(const AName: string): string; inline;
begin
  Result := kSkillReadFailedPrefix + AName;
end;

function SkillTooLargeText(const AName: string): string; inline;
begin
  Result := kSkillTooLargePrefix + AName;
end;

function SkillParseFailedText(const AName: string): string; inline;
begin
  Result := kSkillParseFailedPrefix + AName;
end;

function UnknownAgentText(const AName64: string): string; inline;
begin
  Result := kUnknownAgentPrefix + AName64;
end;

function AgentFileMissingText(const AName: string): string; inline;
begin
  Result := kAgentFileMissingPrefix + AName;
end;

function AgentReadFailedText(const AName: string): string; inline;
begin
  Result := kAgentReadFailedPrefix + AName;
end;

function AgentTooLargeText(const AName: string): string; inline;
begin
  Result := kAgentTooLargePrefix + AName;
end;

function AgentParseFailedText(const AName: string): string; inline;
begin
  Result := kAgentParseFailedPrefix + AName;
end;

{ P2-158 skill调用文本纯函数（叶常量唯一文本环） }
function SkillNameMissingText: string; inline;
begin
  Result := kSkillNameMissingText;
end;

function SkillNameEmptyText: string; inline;
begin
  Result := kSkillNameEmptyText;
end;

function UnknownSkillText(const AName64: string): string; inline;
begin
  Result := kUnknownSkillPrefix + AName64;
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
  { T8 全局回退链（经 platform.env 单源）：CODE888_HOME → HOME → USERPROFILE →
    APPDATA；全空返回 ''（调用方具名可诊断，不静默，见 DiscoverSkills）。 }
  Result := string(platform_env_get_str('CODE888_HOME'));
  if Result = '' then
    Result := string(platform_env_get_str('HOME'));
  if Result = '' then
    Result := string(platform_env_get_str('USERPROFILE'));
  if Result = '' then
    Result := string(platform_env_get_str('APPDATA'));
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
    LText := BytesToUTF8(LBytes);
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
      AErr := SkillFileMissingText(AMeta.Name);
      Exit;
    end;
    LBytes := ReadFile(PathJoin(AMeta.Dir, SKILL_FILE));
  except
    on E: Exception do
    begin
      AErr := SkillReadFailedText(AMeta.Name);
      Exit;
    end;
  end;
  if Length(LBytes) > kSkillMaxFileBytes then
  begin
    AErr := SkillTooLargeText(AMeta.Name);
    Exit;
  end;
  if not ParseSkillFile(BytesToUTF8(LBytes), LName, LDesc, ABody) then
  begin
    AErr := SkillParseFailedText(AMeta.Name);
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
    AResult := MakeErrResultCtx(TOOL_SKILL, ACtx.LogicalRoot, AInput, ToolInputMustBeObjectText);
    Exit(False);
  end;
  NV := AInput.ObjectGet('name');
  if (not NV.IsValid) or (NV.Kind <> jnkString) then
  begin
    AResult := MakeErrResultCtx(TOOL_SKILL, ACtx.LogicalRoot, AInput, SkillNameMissingText);
    Exit(False);
  end;
  LName := NV.AsStr.ToString;
  if Trim(LName) = '' then
  begin
    AResult := MakeErrResultCtx(TOOL_SKILL, ACtx.LogicalRoot, AInput, SkillNameEmptyText);
    Exit(False);
  end;
  LSkills := DiscoverSkills(ACtx.LogicalRoot, SkillGlobalBase);
  if not FindSkill(LSkills, LName, LMeta) then
  begin
    AResult := MakeErrResultCtx(TOOL_SKILL, ACtx.LogicalRoot, AInput, UnknownSkillText(Copy(LName, 1, 64)));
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

{ ── K6.5 实现 ───────────────────────────────────────────────────────── }

var
  GAgentCacheKeys: TStringArray = nil;   { Dir + # + Checksum }
  GAgentCacheDefs: array of TAgentDef = nil;
  GAgentHits: Integer = 0;
  GAgentParses: Integer = 0;

function AgentCacheHits: Integer;
begin
  Result := GAgentHits;
end;

function AgentCacheParses: Integer;
begin
  Result := GAgentParses;
end;

procedure AgentCacheClear;
begin
  SetLength(GAgentCacheKeys, 0);
  SetLength(GAgentCacheDefs, 0);
  GAgentHits := 0;
  GAgentParses := 0;
end;

function ParseAgentFile(const AText: string; out ADef: TAgentDef): Boolean;
var
  LPos: Integer;
  LLine, LKey, LValue: string;
  LName, LDesc, LModel, LTools: string;
  LBody: string;
  I: Integer;
  LCur: string;
begin
  Result := False;
  ADef.Name := '';
  ADef.Description := '';
  ADef.Model := '';
  ADef.Tools := nil;
  ADef.Body := '';
  ADef.Checksum := '';
  LName := '';
  LDesc := '';
  LModel := '';
  LTools := '';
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
        LName := LValue
      else if LKey = 'description' then
        LDesc := LValue
      else if LKey = 'model' then
        LModel := LValue
      else if LKey = 'tools' then
        LTools := LValue;
    end;
  end;
  if LName = '' then
    Exit;
  LBody := Copy(AText, LPos, MaxInt);
  while (LBody <> '') and ((LBody[1] = #10) or (LBody[1] = #13)) do
    Delete(LBody, 1, 1);
  ADef.Name := LName;
  ADef.Description := LDesc;
  ADef.Model := LModel;
  if Trim(LTools) <> '' then
  begin
    LCur := '';
    for I := 1 to Length(LTools) + 1 do
    begin
      if (I > Length(LTools)) or (LTools[I] = ',') then
      begin
        if Trim(LCur) <> '' then
        begin
          SetLength(ADef.Tools, Length(ADef.Tools) + 1);
          ADef.Tools[High(ADef.Tools)] := Trim(LCur);
        end;
        LCur := '';
      end
      else
        LCur := LCur + LTools[I];
    end;
  end;
  ADef.Body := LBody;
  ADef.Checksum := Fnv1a64HexStr(AText);
  Inc(GAgentParses);
  Result := True;
end;

function LoadAgentBody(const ASkills: array of TSkillMeta; const AName: string;
  out ADef: TAgentDef; out AErr: string): Boolean;
var
  LMeta: TSkillMeta;
  LBytes: TBytes;
  LText, LKey: string;
  I: Integer;
begin
  Result := False;
  ADef.Name := '';
  AErr := '';
  if not FindSkill(ASkills, AName, LMeta) then
  begin
    AErr := UnknownAgentText(Copy(AName, 1, 64));
    Exit;
  end;
  try
    if not FileExists(PathJoin(LMeta.Dir, SKILL_FILE)) then
    begin
      AErr := AgentFileMissingText(LMeta.Name);
      Exit;
    end;
    LBytes := ReadFile(PathJoin(LMeta.Dir, SKILL_FILE));
  except
    on E: Exception do
    begin
      AErr := AgentReadFailedText(LMeta.Name);
      Exit;
    end;
  end;
  if Length(LBytes) > kSkillMaxFileBytes then
  begin
    AErr := AgentTooLargeText(LMeta.Name);
    Exit;
  end;
  LText := BytesToUTF8(LBytes);
  { checksum 缓存：同文件同内容命中零重解析 }
  LKey := LMeta.Dir + '#' + Fnv1a64HexStr(LText);
  for I := 0 to High(GAgentCacheKeys) do
    if GAgentCacheKeys[I] = LKey then
    begin
      ADef := GAgentCacheDefs[I];
      Inc(GAgentHits);
      Exit(True);
    end;
  if not ParseAgentFile(LText, ADef) then
  begin
    AErr := AgentParseFailedText(LMeta.Name);
    Exit;
  end;
  if Length(GAgentCacheKeys) >= kSkillMaxCount then
  begin
    SetLength(GAgentCacheKeys, 0);
    SetLength(GAgentCacheDefs, 0);
  end;
  SetLength(GAgentCacheKeys, Length(GAgentCacheKeys) + 1);
  GAgentCacheKeys[High(GAgentCacheKeys)] := LKey;
  SetLength(GAgentCacheDefs, Length(GAgentCacheDefs) + 1);
  GAgentCacheDefs[High(GAgentCacheDefs)] := ADef;
  Result := True;
end;

end.
