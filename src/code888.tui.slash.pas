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

{ 全命令表（顺序与 TTuiCommand 枚举一致；渲染用） }
function TuiSlashCommands: TuiCommandMetaArray;

{ 分组名（标题行） }
function TuiSlashGroupName(AGroup: TuiSlashGroup): string;

{ fuzzy 匹配：filter 为空 = 全匹配；AHits 为命中字符的字节偏移（相对 Name，
  相对索引按 ASCII；Name 均为 ASCII 命令名）。返回是否匹配。 }
function TuiSlashMatch(const AFilter: string; const AName: string;
  out AHits: array of Integer): Boolean;

{ Tab 补全：把选中命令名写入 filter（无命中返回原 filter） }
function TuiSlashTabComplete(const AFilter: string; const ASelect: string): string;

implementation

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
  Add('/new', sgSession, '＋', '新会话');
  Add('/continue', sgRun, '▶', '继续');
  Add('/optimize', sgRun, '✦', '优化提示词');
  Add('/cancel', sgRun, '✕', '取消');
  Add('/review', sgRun, '☰', '复核变更');
  Add('/panels', sgView, '⊞', '面板开关');
  Add('/status', sgView, '⚙', '状态');
  Add('/todo', sgView, '☑', '待办视图');
  Add('/plan', sgView, '▤', '计划视图');
  Add('/mermaid', sgView, '◇', 'mermaid渲染');
  Add('/compact', sgSettings, '☰', '紧凑');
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
  LFilter := System.LowerCase(AFilter);
  LName := System.LowerCase(AName);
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

end.
