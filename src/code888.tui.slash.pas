unit code888.tui.slash;

{**
 * M13 S18 — slash 菜单高级感（UX.md §4）：命令元数据 + fuzzy 匹配 +
 * 分组排序 + Tab 补全。纯函数层（无 IO 可单测）。
 *}

{$mode objfpc}{$H+}

interface

type
  { 命令分组（渲染序 = 枚举序） }
  TuiSlashGroup = (sgSession, sgRun, sgView, sgSettings);

  { 命令元数据（UX §4.1：Name/Group/Icon/Desc） }
  TuiCommandMeta = record
    Name: string;               { 命令名（含 / 前缀） }
    Group: TuiSlashGroup;
    Icon: string;               { 图标列（视觉索引） }
    Desc: string;               { 描述（宽裕时右对齐） }
  end;
  TuiCommandMetaArray = array of TuiCommandMeta;
  TuiSlashGroupArray = array of TuiSlashGroup;

  { T11 — slash 注册表：第三方命令运行时注册面（默认关）。
    Entries 初值 = 25 内置命令（经 TuiSlashCommands 装载，T-24 增 /mcps，
    T-31 增 /workflow，P2-163 增 /doctor）；
    Open=False 默认关（第三方注册默认关；翻开 Open 的热更装配面本刀 defer，
    见 docs/tui/CONTRACT.md §20）。Entries 内 Name 唯一非空且具 / 前缀，
    由 SlashRegister 守门。 }
  TSlashRegistry = record
    Entries: TuiCommandMetaArray;
    Open: Boolean;
  end;

{ 全命令表（渲染序 = 分组序；**与 TTuiCommand 枚举是集合相等关系、不是顺序
  相等**——表按 sgSession/sgRun/sgView/sgSettings 分组展示，枚举按历史追加序。
  不变式「每个枚举成员在表里恰好一次」由 tests/tui/test_slash.lpr 钉住。） }
function TuiSlashCommands: TuiCommandMetaArray;

{ 分组名（标题行） }
function TuiSlashGroupName(AGroup: TuiSlashGroup): string;

{ fuzzy 匹配：filter 为空 = 全匹配；AHits 为命中字符的字节偏移（相对 Name，
  相对索引按 ASCII；Name 均为 ASCII 命令名）。返回是否匹配。 }
function TuiSlashMatch(const AFilter: string; const AName: string;
  out AHits: array of Integer): Boolean;

{ Tab 补全：把选中命令名写入 filter（无命中返回原 filter） }
function TuiSlashTabComplete(const AFilter: string; const ASelect: string): string;

{ 渲染行文本纯函数群（RenderSlashOverlay/Menu 两处共用；const 零拷贝；
  截断口径与旧内联 System.Copy 逐字节一致，不改行为）。
  GroupTitle = 组头行；Hint = 提示行；Empty = 空态行；Filter = filter 行
  （调用方不截断，与旧语义一致）；DescFits/DescClipped = 描述右对齐
  判定与裁剪（选中行不显描述）。 }
function TuiSlashGroupTitleText(AGroup: TuiSlashGroup; AWidth: Integer): string;
function TuiSlashHintText(AWidth: Integer): string;
function TuiSlashEmptyText(AWidth: Integer): string;
{ D2 未知命令友好行（TC-EDGE-003）：filter 为空沿旧空态行；非空则
  带出原文 + /help 指引（不上送，见 app tcUnknown 空分支）；宽零回 ''。 }
function TuiSlashUnknownText(const AFilter: string; AWidth: Integer): string;
function TuiSlashFilterText(const AFilter: string): string;
function TuiSlashDescFits(ALCol: Integer; const ADesc: string;
  AWidth: Integer; ASelected: Boolean): Boolean;
function TuiSlashDescClipped(const ADesc: string; ALCol,
  AWidth: Integer): string;

{ T11 注册表面（只增；既有 16 命令枚举/表/行为不变）。
  Register：重名/空名// 前缀缺失 → False 拒绝（表不变），成功 True；
  Unregister：内置 16 命令不可注销 → False，第三方命中摘除 True，无命中 False；
  Lookup：命中返回下标，未命中 -1。 }
function SlashRegistryInit: TSlashRegistry;
function SlashRegister(var AReg: TSlashRegistry;
  const AMeta: TuiCommandMeta): Boolean;
function SlashUnregister(var AReg: TSlashRegistry;
  const AName: string): Boolean;
function SlashLookup(const AReg: TSlashRegistry;
  const AName: string): Integer;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.text.width;

{ 截断口径单源（L3）：显示列收敛，中文不断半（与 session.view.geom ClipToWidth 同口径）。 }

function TuiSlashCommands: TuiCommandMetaArray;
{ B14：追加式构造——增删命令只加减一行 Add，无下标越界位（旧 SetLength(12)
  硬编码下标，顺序即展示序，门测钉住 12 项全字段）。 }
  procedure Add(const AName: string; AGroup: TuiSlashGroup;
    const AIcon, ADesc: string);
  var
    L: Integer;
  begin
    L := System.Length(Result);
    System.SetLength(Result, L + 1);
    Result[L].Name := AName;
    Result[L].Group := AGroup;
    Result[L].Icon := AIcon;
    Result[L].Desc := ADesc;
  end;
begin
  Result := nil;
  Add('/resume', sgSession, '↻', '续跑会话');
  { P2-166：/sessions（只读名册；与 /resume 抽屉共享快照面）。 }
  Add('/sessions', sgSession, '☷', '会话名册');
  Add('/new', sgSession, '＋', '新会话');
  { T-32：/rewind（保留前 n 个 user turn；sgSession 会话组，new 后；
    parity 门测自动覆盖枚举↔表一致）。 }
  Add('/rewind', sgSession, '↺', '回滚回合');
  Add('/continue', sgRun, '▶', '继续');
  Add('/optimize', sgRun, '✦', '优化提示词');
  Add('/cancel', sgRun, '✕', '取消');
  Add('/review', sgRun, '☰', '复核变更');
  { P3-bptui：/breakpoint（调用选择设点/list/clear；sgRun 执行控制组，
    review 后；parity 门测自动覆盖枚举↔表一致）。 }
  Add('/breakpoint', sgRun, '◉', '断点管理');
  { P2-10：/jobs（在表快照只读；sgRun 执行控制组，breakpoint 后；
    parity 门测自动覆盖枚举↔表一致）。 }
  Add('/jobs', sgRun, '◌', '后台任务');
  { R-B37：/permissions（本会话 always 授权驾驶舱；sgRun 执行控制组，
    jobs 后；parity 门测自动覆盖枚举↔表一致）。 }
  Add('/permissions', sgRun, '⚿', '授权驾驶舱');
  { T-24：/mcps（MCP server/工具只读快照；sgRun 执行控制组，jobs 后）。 }
  Add('/mcps', sgRun, '⬡', 'MCP 服务');
  { T-31：/workflow（规格列/运行状态/异步 run；sgRun 执行控制组，mcps 后）。 }
  Add('/workflow', sgRun, '⇉', '工作流');
  { R-B75：/palette（命令面板的通用入口；Ctrl+Shift+P 在普通终端不可送达）。 }
  Add('/palette', sgView, '⌗', '命令面板');
  Add('/panels', sgView, '⊞', '面板开关');
  Add('/status', sgView, '⚙', '状态');
  Add('/todo', sgView, '☑', '待办视图');
  Add('/plan', sgView, '▤', '计划视图');
  Add('/mermaid', sgView, '◇', 'mermaid渲染');
  Add('/compact', sgSettings, '☰', '紧凑');
  Add('/memo', sgSettings, '✎', '备忘录');
  Add('/animations', sgSettings, '✻', '动画开关');
  { T-23：/model（列出/切换模型与推理强度；sgSettings 设置组，
    animations 后；parity 门测自动覆盖枚举↔表一致）。 }
  Add('/model', sgSettings, '⌘', '模型与强度');
  { P2-165：/theme（列出/切换主题；裸词开实时预览 picker）。 }
  Add('/theme', sgSettings, '◐', '主题');
  { P2-163：/doctor（终端诊断 + tmux 修复预览；y/Enter 才写持久配置）。 }
  Add('/doctor', sgSettings, '⚕', '终端诊断');
  Add('/help', sgSettings, '?', '帮助');
  Add('/quit', sgSettings, '✕', '退出');
end;

function TuiSlashGroupName(AGroup: TuiSlashGroup): string;
begin
  { 全枚举覆盖无 else：新增组员即编译提示补齐 }
  case AGroup of
    sgSession: Result := '会话';
    sgRun: Result := '运行';
    sgView: Result := '视图';
    sgSettings: Result := '设置';
  end;
end;

function TuiSlashMatch(const AFilter: string; const AName: string;
  out AHits: array of Integer): Boolean;
var
  LFilter, LName: string;
  LI, LJ: Integer;
  LHC: Integer;
begin
  Result := False;
  { 折叠经 core.text.conv（ASCII-only、locale 无关）：命令名恒 ASCII，用户
    filter 可含非 ASCII——该字节原样保留，命中判定逐字节确定（旧 RTL 同口径，
    实测零差分见 probes/t7_system_fold_probe.lpr） }
  LFilter := LowerCase(AFilter);
  LName := LowerCase(AName);
  { 去 / 前缀参与匹配（/ 本身不算命中） }
  if (System.Length(LName) > 0) and (LName[1] = '/') then
    System.Delete(LName, 1, 1);
  if System.Length(LFilter) = 0 then
    Exit(True);
  LHC := 0;
  LJ := 1;
  for LI := 1 to System.Length(LFilter) do
  begin
    while (LJ <= System.Length(LName)) and (LName[LJ] <> LFilter[LI]) do
      Inc(LJ);
    if LJ > System.Length(LName) then
      Exit(False);
    if LHC < System.Length(AHits) then
      AHits[LHC] := LJ;   { 相对去 / 名；命令名 ASCII 单字节 }
    Inc(LHC);
    Inc(LJ);
  end;
  Result := True;
end;

function TuiSlashTabComplete(const AFilter: string; const ASelect: string): string;
begin
  if ASelect = '' then
    Result := AFilter
  else
    Result := ASelect;
end;

function TuiSlashGroupTitleText(AGroup: TuiSlashGroup; AWidth: Integer): string;
begin
  Result := '  ' + TuiSlashGroupName(AGroup);
  if AWidth <= 0 then
    Exit('');
  if Integer(StringDisplayWidth(Result)) > AWidth then
    Result := TruncateToWidth(Result, AWidth);
end;

function TuiSlashHintText(AWidth: Integer): string;
begin
  Result := '↑↓ 选择 · Tab 补全 · Enter 执行 · Esc 关闭';
  if AWidth <= 0 then
    Exit('');
  if Integer(StringDisplayWidth(Result)) > AWidth then
    Result := TruncateToWidth(Result, AWidth);
end;

function TuiSlashEmptyText(AWidth: Integer): string;
begin
  Result := 'no matching commands';
  if AWidth <= 0 then
    Exit('');
  if Integer(StringDisplayWidth(Result)) > AWidth then
    Result := TruncateToWidth(Result, AWidth);
end;

function TuiSlashFilterText(const AFilter: string): string;
begin
  Result := '/ ' + AFilter;
end;

function TuiSlashUnknownText(const AFilter: string; AWidth: Integer): string;
begin
  if AFilter = '' then
    Result := 'no matching commands'
  else
    Result := '未知命令：' + AFilter + '，试试 /help';
  if AWidth <= 0 then
    Exit('');
  if Integer(StringDisplayWidth(Result)) > AWidth then
    Result := TruncateToWidth(Result, AWidth);
end;

function TuiSlashDescFits(ALCol: Integer; const ADesc: string;
  AWidth: Integer; ASelected: Boolean): Boolean;
begin
  Result := (ALCol + 3 + System.Length(ADesc) < AWidth) and (not ASelected);
end;

function TuiSlashDescClipped(const ADesc: string; ALCol,
  AWidth: Integer): string;
begin
  Result := System.Copy(ADesc, 1, AWidth - ALCol - 2);
end;

{ T11 注册表实现（纯函数 + var 形参原地改表，无 IO；Open 门由热更装配面消费，
  本刀 defer，故 Register/Unregister 只守内容门，不判 Open）。 }

function SlashRegistryInit: TSlashRegistry;
begin
  Result.Entries := TuiSlashCommands;
  Result.Open := False;
end;

function SlashLookup(const AReg: TSlashRegistry;
  const AName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to System.Length(AReg.Entries) - 1 do
    if AReg.Entries[I].Name = AName then
      Exit(I);
  Result := -1;
end;

function SlashRegister(var AReg: TSlashRegistry;
  const AMeta: TuiCommandMeta): Boolean;
var
  L: Integer;
begin
  Result := False;
  if System.Length(AMeta.Name) = 0 then
    Exit;
  if AMeta.Name[1] <> '/' then
    Exit;
  if SlashLookup(AReg, AMeta.Name) >= 0 then
    Exit;
  L := System.Length(AReg.Entries);
  System.SetLength(AReg.Entries, L + 1);
  AReg.Entries[L] := AMeta;
  Result := True;
end;

function SlashUnregister(var AReg: TSlashRegistry;
  const AName: string): Boolean;
var
  C: TuiCommandMetaArray;
  I, J: Integer;
begin
  Result := False;
  { 内置 20 命令不可注销（按名比对 TuiSlashCommands 表） }
  C := TuiSlashCommands;
  for I := 0 to System.Length(C) - 1 do
    if C[I].Name = AName then
      Exit;
  J := SlashLookup(AReg, AName);
  if J < 0 then
    Exit;
  for I := J to System.Length(AReg.Entries) - 2 do
    AReg.Entries[I] := AReg.Entries[I + 1];
  System.SetLength(AReg.Entries, System.Length(AReg.Entries) - 1);
  Result := True;
end;

end.
