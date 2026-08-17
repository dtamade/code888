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
begin
  SetLength(Result, 12);
  Result[0].Name := '/resume';  Result[0].Group := sgSession;  Result[0].Icon := '↻';  Result[0].Desc := '续跑会话';
  Result[1].Name := '/new';     Result[1].Group := sgSession;  Result[1].Icon := '＋';  Result[1].Desc := '新会话';
  Result[2].Name := '/continue';Result[2].Group := sgRun;      Result[2].Icon := '▶';  Result[2].Desc := '继续';
  Result[3].Name := '/optimize';Result[3].Group := sgRun;      Result[3].Icon := '✦';  Result[3].Desc := '优化提示词';
  Result[4].Name := '/cancel';  Result[4].Group := sgRun;      Result[4].Icon := '✕';  Result[4].Desc := '取消';
  Result[5].Name := '/panels';  Result[5].Group := sgView;     Result[5].Icon := '⊞';  Result[5].Desc := '面板开关';
  Result[6].Name := '/status';  Result[6].Group := sgView;     Result[6].Icon := '⚙';  Result[6].Desc := '状态';
  Result[7].Name := '/todo';    Result[7].Group := sgView;     Result[7].Icon := '☑';  Result[7].Desc := '待办视图';
  Result[8].Name := '/plan';    Result[8].Group := sgView;     Result[8].Icon := '▤';  Result[8].Desc := '计划视图';
  Result[9].Name := '/compact'; Result[9].Group := sgSettings; Result[9].Icon := '☰';  Result[9].Desc := '紧凑';
  Result[10].Name := '/help';   Result[10].Group := sgSettings; Result[10].Icon := '?';   Result[10].Desc := '帮助';
  Result[11].Name := '/quit';   Result[11].Group := sgSettings; Result[11].Icon := '✕';  Result[11].Desc := '退出';
end;

function TuiSlashGroupName(AGroup: TuiSlashGroup): string;
begin
  case AGroup of
    sgSession: Result := '会话';
    sgRun: Result := '运行';
    sgView: Result := '视图';
    sgSettings: Result := '设置';
    else Result := '';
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
