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
  code888.tui.keybinds,
  code888.tui.editor.options,          { R998：外观开关字面量单源 }
  code888.tui.editor.ai.context,  { T7.2：动作字面量单源 }
  code888.tui.editor.ai.patch,    { T7.1 L2：补丁命令字面量单源 }
  code888.tui.editor.blame,       { T7.4 L2：blame 命令字面量单源 }
  code888.tui.editor.diskdiff;    { T7.4 L3：冲突 diff 命令字面量单源 }

type
  { 帮助/面板行文本（避免 RTL TStringArray；纯字符串数组）。 }
  TuiCommandRows = array of string;

{ 活动命令集（注册表 Entries = 内置 + 已注册第三方；`Open` 是热更策略位，
  不在此过滤——注册面本身由 `SlashRegister` 守门）。 }
function TuiCommandSet(const AReg: TSlashRegistry): TuiCommandMetaArray;

{ T6.3 B2：编辑器 LSP 命令的元数据（3 项）。**不是第二套注册表**——它们经
  `SlashRegister` 注入既有 `TSlashRegistry`，与内置 slash 命令共用同一目录、
  同一过滤、同一帮助行生成。名字带 `/editor.` 前缀以便 keyroute 与 agent
  slash 命令区分（执行不走 TuiCommandParse/SlashPush）。 }
function TuiEditorLspCommands: TuiCommandMetaArray;

{ 名字 → 编辑器 LSP 命令识别（返回 True = 应由 efEditorLspCommand 派发）。
  纯判定单源：keyroute 与门测共用，不各写一份前缀比较。 }
function TuiIsEditorLspCommand(const AName: string): Boolean;

{ 命令名 → 派发种类（keyroute Enter 与门测共用同一判据，避免「门测绿但
  装配路径走错」）。teSlash = 走既有 SlashPush；teEditorLsp = 走
  efEditorLspCommand；teNone = 未知/空。 }
type
  TTuiCommandDispatch = (tcdNone, tcdSlash, tcdEditorLsp);
function TuiCommandDispatchOf(const AName: string): TTuiCommandDispatch;

{ 装配级单源：把编辑器命令注册进既有 registry 并返回活动目录。
  `session.pas` 构造时调它（而非自己写注册循环），门测也调它——这样
  「注册是否真的发生」可被门测观察，不会出现纯函数绿但装配路径没接。 }
function TuiCommandCatalogueWithEditor(var AReg: TSlashRegistry):
  TuiCommandMetaArray;

{ 命令面板 Enter 的派发决定（keyroute 与门测共用）。
  AName = 选中项名字；返回 (dispatch, Payload)。tcdEditorLsp 时 Payload=名字。 }
procedure TuiCommandEnterDispatch(const AName: string;
  out ADispatch: TTuiCommandDispatch; out APayload: string);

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


const
  { 编辑器 LSP 命令名（与 keyroute 前缀判定、loop 分派共用同一批字面量）。 }
  kEditorCmdCodeAction = '/editor.codeAction';
  kEditorCmdFormat = '/editor.format';
  kEditorCmdTrim = '/editor.trimTrailing';
  kEditorCmdLspToggle = '/editor.lspToggle';
  kEditorCmdSemanticsToggle = '/editor.semanticsToggle';
  kEditorCmdRecoverApply = '/editor.recoverApply';
  kEditorCmdRecoverDiscard = '/editor.recoverDiscard';
  { T7.2 L1：选区 ask-agent（差异化：编辑器与 agent 同会话）。 }
  kEditorCmdAiExplain = kEditorAiExplain;
  kEditorCmdAiTest = kEditorAiTest;
  kEditorCmdAiRewrite = kEditorAiRewrite;
  { T7.1 L2：从剪贴板读 agent 回复里的补丁 → 逐 hunk 审阅 → 单撤销步应用。
    字面量单源在 editor.ai.patch（L1 纯叶），commands 与 loop 共用。 }
  kEditorCmdAiPatch = code888.tui.editor.ai.patch.kEditorCmdAiPatch;
  { T7.4 L2：当前行 blame（异步，结果显示在状态行 hint）。 }
  kEditorCmdBlame = code888.tui.editor.blame.kEditorCmdBlame;
  { T7.4 L3：磁盘 vs 缓冲区 diff（复用 T7.1 审阅面板逐 hunk 采用）。 }
  kEditorCmdDiskDiff = code888.tui.editor.diskdiff.kEditorCmdDiskDiff;
  { T7.4 L3b：安全合并（无重叠自动采用磁盘，冲突留给用户）。 }
  kEditorCmdMergeDisk = code888.tui.editor.diskdiff.kEditorCmdMergeDisk;
  { T7.3：对问题面板当前选中的诊断请求解释 / 修复（修复 patch 经 T7.1 审阅）。 }
  kEditorCmdAiDiagExplain = code888.tui.editor.ai.context.kEditorAiDiagExplain;
  kEditorCmdAiDiagFix = code888.tui.editor.ai.context.kEditorAiDiagFix;
  { R998：外观运行时开关（字面量单源在 editor.options）。 }
  kEditorCmdToggleEol = code888.tui.editor.options.kEditorCmdToggleEol;
  kEditorCmdToggleCursorLine =
    code888.tui.editor.options.kEditorCmdToggleCursorLine;
  kEditorCmdToggleLineNumbers =
    code888.tui.editor.options.kEditorCmdToggleLineNumbers;
  kEditorCmdCycleColorColumn =
    code888.tui.editor.options.kEditorCmdCycleColorColumn;

function TuiEditorLspCommands: TuiCommandMetaArray;
begin
  Result := nil;
  System.SetLength(Result, 20);
  { 顺序即「输 LSP 后 Enter 的默认动作」：两个开关是其它 LSP 功能的前置
    动作，必须排在最前。R992 首版把它们排在末尾，导致用户输入文档里的
    「LSP」后按 Enter 执行的是 /editor.codeAction 而非开关（真 PTY 实测）。
    keyroute 用 FCommands[LIdx[LSel]]，LSel 默认 0 → 目录序即默认动作。 }
  Result[0].Name := kEditorCmdLspToggle;
  Result[0].Group := sgView;
  Result[0].Icon := '⚙';
  Result[0].Desc := 'LSP 开关（默认关；开启后按文件语言启动 server）';
  Result[1].Name := kEditorCmdSemanticsToggle;
  Result[1].Group := sgView;
  Result[1].Icon := '◈';
  Result[1].Desc := '语义高亮 / inlay 虚拟文本开关（需先开 LSP）';
  Result[2].Name := kEditorCmdCodeAction;
  Result[2].Group := sgView;
  Result[2].Icon := '✦';
  Result[2].Desc := 'LSP 代码操作';
  Result[3].Name := kEditorCmdFormat;
  Result[3].Group := sgView;
  Result[3].Icon := '≡';
  Result[3].Desc := 'LSP 格式化';
  Result[4].Name := kEditorCmdTrim;
  Result[4].Group := sgView;
  Result[4].Icon := '⌫';
  Result[4].Desc := '去尾空格（选区/全文件）';
  Result[5].Name := kEditorCmdRecoverApply;
  Result[5].Group := sgView;
  Result[5].Icon := '⟲';
  Result[5].Desc := '恢复上次未保存的编辑（写到 .recovered 副本）';
  Result[6].Name := kEditorCmdRecoverDiscard;
  Result[6].Group := sgView;
  Result[6].Icon := '⊘';
  Result[6].Desc := '丢弃上次未保存编辑的恢复记录';
  Result[7].Name := kEditorCmdAiExplain;
  Result[7].Group := sgView;
  Result[7].Icon := '?';
  Result[7].Desc := '问 agent · 解释选中代码（需先选中）';
  Result[8].Name := kEditorCmdAiTest;
  Result[8].Group := sgView;
  Result[8].Icon := '✓';
  Result[8].Desc := '问 agent · 为选中代码生成测试';
  Result[9].Name := kEditorCmdAiRewrite;
  Result[9].Group := sgView;
  Result[9].Icon := '✎';
  Result[9].Desc := '问 agent · 改写选中代码';
  Result[10].Name := kEditorCmdToggleEol;
  Result[10].Group := sgView;
  Result[10].Icon := '↵';
  Result[10].Desc := '外观 · 行尾标记 ↵ 开/关';
  Result[11].Name := kEditorCmdToggleCursorLine;
  Result[11].Group := sgView;
  Result[11].Icon := '━';
  Result[11].Desc := '外观 · 当前行高亮 开/关';
  Result[12].Name := kEditorCmdToggleLineNumbers;
  Result[12].Group := sgView;
  Result[12].Icon := '#';
  Result[12].Desc := '外观 · 行号 开/关';
  Result[13].Name := kEditorCmdCycleColorColumn;
  Result[13].Group := sgView;
  Result[13].Icon := '┆';
  Result[13].Desc := '外观 · 列参考线 0/80/100/120';
  Result[14].Name := kEditorCmdAiPatch;
  Result[14].Group := sgView;
  Result[14].Icon := '⎘';
  Result[14].Desc := '审阅补丁 · 从 agent 回复/剪贴板读 diff，逐 hunk 接受/拒绝';
  Result[15].Name := kEditorCmdAiDiagExplain;
  Result[15].Group := sgView;
  Result[15].Icon := '?';
  Result[15].Desc := '解释诊断 · 把问题面板当前诊断交给 agent';
  Result[16].Name := kEditorCmdAiDiagFix;
  Result[16].Group := sgView;
  Result[16].Icon := '✚';
  Result[16].Desc := '修复诊断 · 让 agent 给补丁，自动进逐 hunk 审阅';
  Result[17].Name := kEditorCmdBlame;
  Result[17].Group := sgView;
  Result[17].Icon := '◎';
  Result[17].Desc := 'Blame · 当前行归属（异步读取 git，状态行显示）';
  Result[18].Name := kEditorCmdDiskDiff;
  Result[18].Group := sgView;
  Result[18].Icon := '⇄';
  Result[18].Desc := '冲突 diff · 磁盘 vs 缓冲区，逐 hunk 采用磁盘';
  Result[19].Name := kEditorCmdMergeDisk;
  Result[19].Group := sgView;
  Result[19].Icon := '⇉';
  Result[19].Desc := '安全合并 · 无重叠自动采用磁盘，冲突留给你';
end;

function TuiIsEditorLspCommand(const AName: string): Boolean;
begin
  Result := (AName = kEditorCmdCodeAction) or
    (AName = kEditorCmdFormat) or
    (AName = kEditorCmdTrim) or
    (AName = kEditorCmdLspToggle) or
    (AName = kEditorCmdSemanticsToggle) or
    (AName = kEditorCmdRecoverApply) or
    (AName = kEditorCmdRecoverDiscard) or
    (AName = kEditorCmdAiExplain) or
    (AName = kEditorCmdAiTest) or
    (AName = kEditorCmdAiRewrite) or
    (AName = kEditorCmdAiPatch) or
    (AName = kEditorCmdAiDiagExplain) or
    (AName = kEditorCmdAiDiagFix) or
    (AName = kEditorCmdToggleEol) or
    (AName = kEditorCmdToggleCursorLine) or
    (AName = kEditorCmdToggleLineNumbers) or
    (AName = kEditorCmdCycleColorColumn) or
    (AName = kEditorCmdBlame) or
    (AName = kEditorCmdDiskDiff) or
    (AName = kEditorCmdMergeDisk);
end;

function TuiCommandCatalogueWithEditor(var AReg: TSlashRegistry):
  TuiCommandMetaArray;
var
  LItems: TuiCommandMetaArray;
  LI: Integer;
begin
  LItems := TuiEditorLspCommands;
  for LI := 0 to System.Length(LItems) - 1 do
    SlashRegister(AReg, LItems[LI]);
  Result := TuiCommandSet(AReg);
end;

procedure TuiCommandEnterDispatch(const AName: string;
  out ADispatch: TTuiCommandDispatch; out APayload: string);
begin
  ADispatch := TuiCommandDispatchOf(AName);
  if ADispatch = tcdEditorLsp then
    APayload := AName
  else
    APayload := '';
end;

function TuiCommandDispatchOf(const AName: string): TTuiCommandDispatch;
begin
  if AName = '' then
    Exit(tcdNone);
  if TuiIsEditorLspCommand(AName) then
    Exit(tcdEditorLsp);
  if (System.Length(AName) > 0) and (AName[1] = '/') then
    Exit(tcdSlash);
  Result := tcdNone;
end;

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
    { Name 优先；未命中再匹配中文描述——用户按「开关」「语义」「LSP」
      等可发现词过滤即可找到编辑器动作，不必记 /editor.* 内部名。 }
    if TuiSlashMatch(AFilter, ACmds[LI].Name, LHits) or
      ((ACmds[LI].Desc <> '') and
        TuiSlashMatch(AFilter, ACmds[LI].Desc, LHits)) then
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
