{**
 * server.commands — 扩展命令三源合并（Wave 4 刀 16）。
 *
 * 内置 slash 词表 + skills（tools.skill 发现）+ MCP prompts（tools.mcp 库）。
 * 优先级：builtin > skill > mcp（同名先胜者留，静默去重）。
 * 纯合并 + JSON 渲染；RPC 装配见 server.agent `code888/commands/list`。
 *
 * 对照 opencode command（借三源合并义；拒其文件命令执行体——本仓 skill
 * 经 skill 工具按需加载，不注册第二执行面）。
 *}

{$I nextpas.core.settings.inc}

unit code888.server.commands;

interface

uses
  nextpas.core.base,
  nextpas.core.json.builder,
  code888.tools.skill,
  code888.tools.mcp;

type
  TCommandSource = (csBuiltin, csSkill, csMcp);
  TExtCommand = record
    Name: string;          { /quit 形（含 / 前缀） }
    Description: string;
    Source: TCommandSource;
  end;
  TExtCommandArray = array of TExtCommand;

  { MCP 提示词条目（装配合并形；单源形状见 tools.mcp.TMcpPromptEntry，
    此处为合并口映射，不自研第二定义） }
  TMcpPrompt = record
    Name: string;
    Description: string;
  end;
  TMcpPromptArray = array of TMcpPrompt;

  TBuiltinCommand = record
    Name: string;
    Description: string;
  end;

function CommandSourceToStr(ASource: TCommandSource): string;

{ 内置词表（TUI slash 菜单同源语义镜像；slash.pas 增删时同步此处，
  漂移由门测钉住全集一致） }
function BuiltinCommands: TExtCommandArray;

{ 三源合并（builtin 先、skill 次（发现序：项目优先）、mcp 末；
  同名先胜；256 上限；skill 以 /<name> 落盘）。 }
function MergeCommands(const ABuiltin: array of TExtCommand;
  const ASkills: array of TSkillMeta;
  const AMcp: array of TMcpPrompt): TExtCommandArray;

{ 装配入口：内置 + root 下 skills + MCP 库提示词一键合并
  （K6.1：空库时输出与旧恒空逐字节一致，无配置零回归） }
function CommandsForRoot(const ARoot: string): TExtCommandArray;

{ RPC 体：{"commands":[{"name","description","source"}]} }
function CommandsToJson(const ACommands: array of TExtCommand): string;

implementation

function CommandSourceToStr(ASource: TCommandSource): string;
begin
  case ASource of
    csBuiltin: Result := 'builtin';
    csSkill: Result := 'skill';
    csMcp: Result := 'mcp';
  end;
end;

function BuiltinCommands: TExtCommandArray;
  procedure Add(const AName, ADesc: string);
  var
    L: Integer;
  begin
    L := Length(Result);
    SetLength(Result, L + 1);
    Result[L].Name := AName;
    Result[L].Description := ADesc;
    Result[L].Source := csBuiltin;
  end;
begin
  Result := nil;
  Add('/resume', '续跑会话');
  Add('/new', '新会话');
  Add('/continue', '继续');
  Add('/optimize', '优化提示词');
  Add('/cancel', '取消');
  Add('/review', '复核变更');
  Add('/panels', '面板开关');
  Add('/status', '状态');
  Add('/todo', '待办视图');
  Add('/plan', '计划视图');
  Add('/mermaid', 'mermaid渲染');
  Add('/compact', '紧凑');
  Add('/help', '帮助');
  Add('/quit', '退出');
end;

function MergeHas(const AOut: array of TExtCommand; const AName: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(AOut) do
    if AOut[I].Name = AName then
      Exit(True);
end;

procedure MergeAdd(var AOut: TExtCommandArray; const AName, ADesc: string;
  ASource: TCommandSource);
var
  L: Integer;
begin
  L := Length(AOut);
  SetLength(AOut, L + 1);
  AOut[L].Name := AName;
  AOut[L].Description := ADesc;
  AOut[L].Source := ASource;
end;

function MergeCommands(const ABuiltin: array of TExtCommand;
  const ASkills: array of TSkillMeta;
  const AMcp: array of TMcpPrompt): TExtCommandArray;
const
  kMaxCommands = 256;
var
  I: Integer;
  LName: string;
begin
  Result := nil;
  for I := 0 to High(ABuiltin) do
  begin
    if Length(Result) >= kMaxCommands then
      Break;
    if (ABuiltin[I].Name = '') or MergeHas(Result, ABuiltin[I].Name) then
      Continue;
    MergeAdd(Result, ABuiltin[I].Name, ABuiltin[I].Description, csBuiltin);
  end;
  for I := 0 to High(ASkills) do
  begin
    if Length(Result) >= kMaxCommands then
      Break;
    if ASkills[I].Name = '' then
      Continue;
    LName := '/' + ASkills[I].Name;
    if MergeHas(Result, LName) then
      Continue;
    MergeAdd(Result, LName, ASkills[I].Description, csSkill);
  end;
  for I := 0 to High(AMcp) do
  begin
    if Length(Result) >= kMaxCommands then
      Break;
    if AMcp[I].Name = '' then
      Continue;
    LName := '/' + AMcp[I].Name;
    if MergeHas(Result, LName) then
      Continue;
    MergeAdd(Result, LName, AMcp[I].Description, csMcp);
  end;
end;

{ 装配入口：内置 + root 下 skills + MCP 库提示词一键合并
  （K6.1 薄接线：只映射 mcp 域形状，不加业务；空库逐字节一致；工具装配见 assemble.RegisterMcpToolsTo） }
function CommandsForRoot(const ARoot: string): TExtCommandArray;
var
  LSkills: TSkillMetaArray;
  LMcp: TMcpPromptEntryArray;
  LMapped: TMcpPromptArray;
  I: Integer;
begin
  LSkills := nil;
  if ARoot <> '' then
    LSkills := DiscoverSkills(ARoot, SkillGlobalBase);
  LMcp := McpListPrompts;
  SetLength(LMapped, Length(LMcp));
  for I := 0 to High(LMcp) do
  begin
    LMapped[I].Name := LMcp[I].Name;
    LMapped[I].Description := LMcp[I].Description;
  end;
  Result := MergeCommands(BuiltinCommands, LSkills, LMapped);
end;

function CommandsToJson(const ACommands: array of TExtCommand): string;
var
  B: IJsonBuilder;
  I: Integer;
begin
  B := JsonBuilder(1024);
  B.BeginObject;
  B.Key('commands');
  B.BeginArray;
  for I := 0 to High(ACommands) do
  begin
    B.BeginObject;
    B.Key('name');
    B.Str(ACommands[I].Name);
    B.Key('description');
    B.Str(ACommands[I].Description);
    B.Key('source');
    B.Str(CommandSourceToStr(ACommands[I].Source));
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

end.
