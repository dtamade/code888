unit code888.tui.session.commands;

{**
 * T4.5 — 命令面板/帮助纯层（零 IO、零第二套注册表）。
 *
 * 单源（CONTRACT §81）：
 *   · 命令目录 = `code888.tui.slash.TuiSlashCommands` + `TSlashRegistry`
 *     （25+ 内置命令已具 Name/Group/Icon/Desc；`SlashRegister` 守门第三方）。
 *   · 过滤 = `TuiSlashMatch`（命令名 ASCII 子序列 fuzzy，忽略 '/'；空过滤
 *     全量）——不写第二套匹配器。
 *   · 跟随滚动 = `session.picker.TuiPickerFollowTop` 纯函数转发。
 *   · 帮助行 = 本单元同一目录 + `tui.keybinds` 键位表机械生成：帮助与键位
 *     一致由构造保证，不手写第二份。
 *   · 冲突行文 = `tui.keybinds.KeybindConflictText` 转发（codex keymap.rs
 *     模型：只报不拒）。
 *
 * 执行不在此层：面板 Enter 由装配层发 `TuiMsgSlashCommand(name)`，走既有
 * `SlashPush`（与 slash 菜单 Enter 同一 reducer 路径）。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.tui.slash,
  code888.tui.session.picker,
  code888.tui.keybinds;

type
  { 帮助/面板行文本（避免 RTL TStringArray；纯字符串数组）。 }
  TuiCommandRows = array of string;

{ 活动命令集（注册表 Entries = 内置 + 已注册第三方；`Open` 是热更策略位，
  不在此过滤——注册面本身由 `SlashRegister` 守门）。 }
function TuiCommandSet(const AReg: TSlashRegistry): TuiCommandMetaArray;

{ fuzzy 过滤：返回指向 ACmds 的下标数组（保持目录顺序）；空过滤 = 全量。 }
function TuiCommandFiltered(const ACmds: TuiCommandMetaArray;
  const AFilter: string): TSessionPickerIndexArray;

{ 跟随滚动（选中行保持在可见带内）：转发 session.picker 单源。 }
function TuiCommandFollowTop(ACurTop, ATotal, ASelRow: Integer): Integer;

{ 帮助行：第一段 = 键位（6 动作 + 键值/未绑定），第二段 = 命令目录
  （图标 + 名称 + 描述）。行文不做宽度裁剪（渲染层按显示宽单源裁剪）。 }
function TuiHelpRows(const ACmds: TuiCommandMetaArray;
  const AMap: TKeybindMap): TuiCommandRows;

{ 清空命令面板查询（打开时初值）。 }
function TuiCommandEmptyFilter: string;

{ 键位冲突行文（帮助/面板打开时状态行可用；无冲突 = ''）。 }
function TuiCommandConflictText(const AMap: TKeybindMap): string;

implementation

function TuiCommandSet(const AReg: TSlashRegistry): TuiCommandMetaArray;
begin
  Result := AReg.Entries;
end;

function TuiCommandFiltered(const ACmds: TuiCommandMetaArray;
  const AFilter: string): TSessionPickerIndexArray;
var
  LI, LN: Integer;
  LHits: array[0..63] of Integer;
begin
  Result := nil;
  if AFilter = '' then
  begin
    LN := System.Length(ACmds);
    System.SetLength(Result, LN);
    for LI := 0 to LN - 1 do
      Result[LI] := LI;
    Exit;
  end;
  LN := 0;
  for LI := 0 to System.Length(ACmds) - 1 do
    if TuiSlashMatch(AFilter, ACmds[LI].Name, LHits) then
    begin
      if LN >= System.Length(Result) then
        System.SetLength(Result, LN + 8);
      Result[LN] := LI;
      Inc(LN);
    end;
  System.SetLength(Result, LN);
end;

function TuiCommandFollowTop(ACurTop, ATotal, ASelRow: Integer): Integer;
begin
  Result := TuiPickerFollowTop(ACurTop, ATotal, ASelRow);
end;

function TuiCommandEmptyFilter: string;
begin
  Result := '';
end;

function TuiCommandConflictText(const AMap: TKeybindMap): string;
begin
  Result := KeybindConflictText(AMap);
end;

function TuiHelpRows(const ACmds: TuiCommandMetaArray;
  const AMap: TKeybindMap): TuiCommandRows;
var
  LI, LN: Integer;
  LKey, LConflict: string;

  procedure Add(const S: string);
  begin
    System.SetLength(Result, System.Length(Result) + 1);
    Result[System.Length(Result) - 1] := S;
  end;

  function PadRight(const S: string; AWidth: Integer): string;
  begin
    Result := S;
    while System.Length(Result) < AWidth do
      Result := Result + ' ';
  end;

  function KeybindRow(AAction: TKeybindAction): string;
  var
    LSpecText: string;
  begin
    LSpecText := KeybindSpecText(AMap.Cancel);   { 占位，下面按动作取 }
    case AAction of
      kbaCancel: LSpecText := KeybindSpecText(AMap.Cancel);
      kbaSubviewNext: LSpecText := KeybindSpecText(AMap.SubviewNext);
      kbaScrollTop: LSpecText := KeybindSpecText(AMap.ScrollTop);
      kbaScrollBottom: LSpecText := KeybindSpecText(AMap.ScrollBottom);
      kbaCommandPalette: LSpecText := KeybindSpecText(AMap.CommandPalette);
      kbaHelp: LSpecText := KeybindSpecText(AMap.Help);
    end;
    if LSpecText = '' then
      LSpecText := '（未绑定）';
    Result := '  ' + PadRight(KeybindActionName(AAction), 18) + LSpecText;
  end;

begin
  Result := nil;
  Add('键位');
  for LI := 0 to High(KeybindActionAll) do
    Add(KeybindRow(KeybindActionAll[LI]));
  { 冲突只报不拒：键位段尾部一行可操作提示（同一 AMap，与配置 Problem 同源）。 }
  LConflict := KeybindConflictText(AMap);
  if LConflict <> '' then
    Add('  冲突：' + LConflict);
  Add('');
  Add('命令');
  LN := System.Length(ACmds);
  for LI := 0 to LN - 1 do
  begin
    LKey := ACmds[LI].Name;
    if ACmds[LI].Icon <> '' then
      LKey := ACmds[LI].Icon + ' ' + LKey;
    if ACmds[LI].Desc <> '' then
      LKey := LKey + '  ' + ACmds[LI].Desc;
    Add('  ' + LKey);
  end;
end;

end.
