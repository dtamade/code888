unit code888.tui.filepane;

{**
 * FM Wave 1 文件窗纯面（feature 域纯单元，零 IO）。
 * 排序/分组/隐藏/世代栅栏/预览封顶/变更聚合/可视拍平/根指纹/
 * 行区间/占位均为纯函数；const 参数零拷贝，无资源持有。
 * ckFile 与文件页同调此面（FM-C/FM-16 同源）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.text.compare,
  nextpas.core.tui.base,
  nextpas.core.tui.event,
  nextpas.core.tui.widget.file_tree,
  nextpas.core.checksum.fnv64,
  code888.tui.port,
  code888.version;

type
  { 右栏页签（CONTRACT §31 文件面单源；默认 tabFiles；Context 页原样
    承载既有四面板 Budget/Context/Tools/Subagents，窄屏整栏隐藏）。 }
  TSideTab = (tabFiles, tabChanges, tabTodos, tabContext);
  { 文件下标映射（指向元数组；值语义整体赋回）。 }
  TFileIndexArray = array of Integer;
  { 变更聚合输出（值语义；调用方整体取走渲染）。
    WorkCount = 工作区（未暂存）文件数；StagedCount = 暂存区文件数；
    Lines = 每文件行（RIGHT-TABS §3.2 行语言）。 }
  TChangeGroupSummary = record
    WorkCount: Integer;
    StagedCount: Integer;
    Lines: TStringArray;
  end;

{ 右栏页签纯面（FM-A；默认 tabFiles；标题/计数单源；窄屏隐藏由布局判据，
  本面只产文本，不碰 rect）。 }
function SideTabDefault: TSideTab;
function SideTabTitle(ATab: TSideTab): string;
function SideTabHeader(AActive: TSideTab; AFileN, AChangeN, ATodoDone,
  ATodoTotal: Integer; AWidth: Integer): string;
{ FM-B 文件树装配：模型行 → core TFileTreeState（条目直挂深度 0，
  根节点不建——桥数据已是根相对名，根行只浪费可视行；行渲染
  （折叠 glyph/滚动/选中底）归 core IFileTree.RenderStateful；
  显示名整形（目录尾 '/' + 当前行 ' ●' + 空名 ' ?'）归本面，
  与 FtSortEntries 同序：目录在前。
  ASel = 元数组下标（调用方 FSel 语义）；越界收敛首行；ACollapsed =
  折叠目录原名集（展开旗进节点，core 画 [+]/[-]）。 }
procedure FilePaneFileTreeState(const ARootName: string;
  const ANames: array of string; const AIsDir: array of Boolean;
  const ACollapsed: array of string; ASel: Integer;
  out AState: TFileTreeState);
{ 目录优先文件随后排序（FM-C；下标映射输出；目录组内与文件组内各按
  CompareText 序数不分大小写；隐藏项由调用方先滤，不在本函数内；
  长短失配取短 fail-soft）。 }
function TuiFileSortDirsFirst(const ANames: array of string;
  const AIsDir: array of Boolean): TFileIndexArray;
{ 按顶层目录分组（FM-C；同顶层目录同组，按首现序编号；bare 文件名
  自成一组；前导 '/' 剥除后取首段）。 }
function TuiFileGroupTop(const APaths: array of string): TFileIndexArray;
{ 隐藏过滤（FM-C；basename 前导点默认滤掉；AShowHidden=True 全留；
  空名不可显亦滤；返回下标映射）。 }
function TuiFileHiddenVisible(const ANames: array of string;
  AShowHidden: Boolean): TFileIndexArray;
{ 世代栅栏（FM-D；AGen < ACurGen 即旧包丢弃 True，否则 False；
  借 grok min_generation 思想，global-search 同形）。 }
function FileGlobGenerationFence(AGen, ACurGen: Int64): Boolean;
{ 文本预览封顶（FM-G；前 MaxRows 行 + 超限截断行 '… truncated'；
  单行超 MaxBytes 按字节截断；含 NUL 字节回占位 '<binary>'；
  空回空数组；缺省走 version 配额单源）。 }
function TuiFilePreviewRows(const ALines: array of string;
  AMaxRows: Integer = CODE888_TUI_FILE_PREVIEW_MAX_ROWS;
  AMaxBytes: Integer = CODE888_TUI_FILE_PREVIEW_MAX_BYTES): TStringArray;
{ 变更聚合（FM-H；行文本 'M path +A -D'，未知状态收敛 '?'；
  加减负数钳 0，数组失配取短 fail-soft，不抛。
  暂存约定：'A' 新增经 add 入暂存计 Staged，其余计 Work；
  数据源经桥内 DiffQuery 只读面，见 RIGHT-TABS §3.2 y22）。 }
function TuiChangeGroups(const APaths: array of string;
  const AStatus: array of Char; const AAdd, ADel: array of Integer
  ): TChangeGroupSummary;
{ 可视窗拍平（FM-F；ATotal = 调用方按展开集拍平后的全量行数；
  输出 VFirst/VCount，与 ScrollbackClipRange 求交语义逐分支一致；
  零/负视口或完全越界回空。filepane uses 白名单约束下内联实现，
  不引 view 单元，见 FM-N）。 }
procedure TuiFileFlattenVisible(ATotal, ATop, AVisRows: Integer;
  out VFirst, VCount: Integer);
{ 根指纹（FM-F；根 mtime + 展开集 FNV-1a 64，命中即零重排；
  进程内比较用，不落盘跨版本）。 }
function FileRootFingerprint(ARootMTime: Int64;
  const AExpanded: array of Integer): QWord;
{ `@file#起止` 行区间（FM-O；'#' 后 'N-M'/'N,'/单个 N；
  越界钳制到 [1,MaxLines]（Int64 域内先钳后落 Integer，无溢出回绕；
  显式 0 亦钳为 1）；逆序交换；空/非法/无 '#' 回 (0,0) 表无区间；
  '#' 取末个，文件名含 '#' 不误杀）。 }
procedure TuiFileRangeParse(const ARef: string; AMaxLines: Integer;
  out AFrom, ATo: Integer);
{ 行区间钳制（FM-O；双零回 (0,0) 表无区间；单侧为 0 缺省取另一侧单行，
  负值按越界钳界；逆序交换后钳入 [1,MaxLines]；MaxLines <= 0 回 (0,0)）。 }
procedure TuiFileRangeClamp(var AFrom, ATo: Integer; AMaxLines: Integer);
{ 文件窗键路决策（FM-I；纯决策零副作用；`Ctrl+F` 不在此出现——仍归左树，
  文件窗过滤走 `/` 显式激活。fpoPass = 域外落后续键路；fpoIgnore = 空表
  吞键零 effect；其余为唯一执行动作：折叠/展开、移动（钳制不回绕）、
  首尾、激活（E2-T1：目录行折叠展开，文件行开编辑页）、过滤激活）。 }
type
  TFilePaneKeyOp = (fpoPass, fpoIgnore, fpoUp, fpoDown, fpoHome, fpoEnd,
    fpoCollapse, fpoExpand, fpoActivate, fpoFilter);

function FilePaneKeyOp(AActive: Boolean; const AEv: TKeyEvent;
  ASel, ACount: Integer): TFilePaneKeyOp;
{ 占位（FM-J；空目录 'empty directory'；整页失败 'listing unavailable'）。 }
function FileEmptyPlaceholder: string;
function FileErrorPlaceholder: string;
{ 单行失败行尾 ' ?' 后缀。 }
function FileFailedSuffix(const ARow: string): string;
{ 焦点行状态文本化后缀（FM-K；纯文本可读：颜色之外另有文字；
  折叠 glyph 归 core IFileTree（[+]/[-]），本面只产尾缀：
  目录尾 '/'、当前行 ' ●'、已知变更态 ' · M/A/D'；折叠即时切换零动效，
  本面不产动效。装配显示名的唯一整形点，见 FilePaneFileTreeState）。 }
function FileFocusSuffix(const AName: string; AIsDir, AExpanded,
  AIsCurrent: Boolean; AStatus: Char): string;

{ 文件窗帮助行（FM-I；标题 + 移动/首尾/折叠/预览/过滤/切页 6 行；
  导航键是树同类结构键（固定，不进 keybinds 重绑表——与左树键同例；
  可重绑四动作见 KeybindHelpRows），Ctrl+F 注明归左树。
  调用方设置浮层消费，见 nodemodal RenderOverlay）。 }
function FilePaneHelpRows: TStringArray;

{ `@file` 区间尾切分（FM-O；末 '#' 后全数字/横/逗即区间后缀
  （尾 '#' 空后缀视为输入进行态）；文件名含 '#'（如 we#ird）不受影响；
  基空（如 '@#3'）不剥。True=剥出（ABase/ASpec），False=回原串。） }
function TuiFileRangeTail(const AToken: string;
  out ABase, ASpec: string): Boolean;

{ `@file` 过滤基（FM-O；供补全匹配：区间后缀剥除后匹配，
  无区间回原串）。 }
function TuiFileFilterBase(const AFilter: string): string;

{ 文件窗切页键（FM-I；Alt+PgDn=+1 下一页，Alt+PgUp=-1 上一页；
  其余 0。裸/ctrl 翻页仍归滚动，本面不抢）。 }
function FilePaneTabCycleOp(const AEv: TKeyEvent): Integer;

type
  { 过滤串编辑决策（FM-I；过滤模式内：裸可显示字符追加/退格删尾/
    Enter 提交留串/ Esc 清串退出；修饰键与导航键穿透下层继续判；
    非模式一律 ffoPass）。 }
  TFilePaneFilterOp = (ffoPass, ffoAppend, ffoBackspace, ffoCommit, ffoClear);

function FilePaneFilterOp(AFiltering: Boolean;
  const AEv: TKeyEvent): TFilePaneFilterOp;

type
  { 右栏命中面（FM-I；fphPad=栏内空白（聚焦但不动），fphNone=栏外）。 }
  TFilePaneHitKind = (fphNone, fphTab, fphRow, fphPad);
  TFilePaneHit = record
    Kind: TFilePaneHitKind;
    Tab: Integer;   { fphTab 有效：页签序号 }
    Row: Integer;   { fphRow 有效：绝对行（含窗首 Top 偏移） }
  end;

{ 右栏命中（FM-I；纯几何：首行为页签头（等分切页），其下为可视行窗；
  ARows=窗内行数（已拍平），ATop=窗首绝对行，AVisRows=窗高；
  越界/空矩形回 fphNone）。 }
function FilePaneHitTest(const ARect: TRect; AX, AY: Integer;
  ATabCount, ARows, ATop, AVisRows: Integer): TFilePaneHit;

type
  { 文件窗鼠标决策（FM-I；fpmNone=栏内消费无动作——调用方一律消费，
    栏外由命中 fphNone 区分，见 FilePaneHitTest）。 }
  TFilePaneMouseOp = (fpmNone, fpmSelect, fpmTab, fpmWheelUp, fpmWheelDown);

{ 文件窗鼠标决策（FM-I；单击行选中/点头切页/滚轮±3 行；
  带内移动吞键防消息面误 hover；非左键/Up/Drag 栏内消费无动作；
  栏外（fphNone）一律 fpmNone，调用方不消费）。 }
function FilePaneMouseOp(const AHit: TFilePaneHit; AKind: TMouseEventKind;
  AButton: TMouseButton): TFilePaneMouseOp;

{ 变更 hunks 聚合（FM-H；按 FileNew（空回 FileOld）分组：
  FileOld=''→新增 'A'，FileNew=''→删除 'D'，其余修改 'M'；
  加减数扫 Lines 首字 +/-（跳过 +++/--- 文件头）；
  同文件多 hunk 累加；空名文件跳过；输出复用 TuiChangeGroups 行语言）。 }
function TuiChangeSummaryFromHunks(
  const AHunks: TWorkspaceDiffHunkArray): TChangeGroupSummary;

implementation

function SideTabDefault: TSideTab;
begin
  Result := tabFiles;
end;

function SideTabTitle(ATab: TSideTab): string;
begin
  case ATab of
    tabFiles: Result := '文件';
    tabChanges: Result := '变更';
    tabTodos: Result := '待办';
  else
    Result := '信息';
  end;
end;

function SideTabHeader(AActive: TSideTab; AFileN, AChangeN, ATodoDone,
  ATodoTotal: Integer; AWidth: Integer): string;
var
  L: string;

  function TabCell(ATab: TSideTab; const ALabel: string): string;
  begin
    if ATab = AActive then
      Result := '[' + ALabel + ']'
    else
      Result := ' ' + ALabel + ' ';
  end;

begin
  L := TabCell(tabFiles, SideTabTitle(tabFiles)) +
    TabCell(tabChanges, SideTabTitle(tabChanges) + ' ' + IntToStr(AChangeN)) +
    TabCell(tabTodos, SideTabTitle(tabTodos) + ' ' + IntToStr(ATodoDone) +
      '/' + IntToStr(ATodoTotal)) +
    TabCell(tabContext, SideTabTitle(tabContext));
  if (AWidth > 0) and (System.Length(L) > AWidth) then
    L := System.Copy(L, 1, AWidth);
  Result := L;
end;

function TuiFileSortDirsFirst(const ANames: array of string;
  const AIsDir: array of Boolean): TFileIndexArray;
var
  N, I, J, Tmp: Integer;

  { 目录恒前；同组按 CompareText 序数（不分大小写）；相等保原序。 }
  function DirFirstLess(A, B: Integer): Boolean;
  begin
    if AIsDir[A] <> AIsDir[B] then
      Exit(AIsDir[A] and not AIsDir[B]);
    Result := CompareText(ANames[A], ANames[B]) < 0;
  end;

begin
  Result := nil;
  N := System.Length(ANames);
  if System.Length(AIsDir) < N then
    N := System.Length(AIsDir);
  System.SetLength(Result, N);
  for I := 0 to N - 1 do
    Result[I] := I;
  for I := 1 to N - 1 do
  begin
    Tmp := Result[I];
    J := I - 1;
    while (J >= 0) and DirFirstLess(Tmp, Result[J]) do
    begin
      Result[J + 1] := Result[J];
      Dec(J);
    end;
    Result[J + 1] := Tmp;
  end;
end;

function TuiFileGroupTop(const APaths: array of string): TFileIndexArray;
var
  Keys: array of string;
  I, K, LStart, LSlash, G: Integer;
  LPath, LTop: string;
begin
  Result := nil;
  Keys := nil;
  System.SetLength(Result, System.Length(APaths));
  for I := 0 to System.Length(APaths) - 1 do
  begin
    LPath := APaths[I];
    LStart := 1;
    while (LStart <= System.Length(LPath)) and (LPath[LStart] = '/') do
      Inc(LStart);
    LSlash := 0;
    for K := LStart to System.Length(LPath) do
      if LPath[K] = '/' then
      begin
        LSlash := K;
        Break;
      end;
    if LSlash = 0 then
    begin
      { bare 文件名自成一组。 }
      Result[I] := System.Length(Keys);
      System.SetLength(Keys, System.Length(Keys) + 1);
      Continue;
    end;
    LTop := System.Copy(LPath, LStart, LSlash - LStart);
    G := -1;
    for K := 0 to System.Length(Keys) - 1 do
      if Keys[K] = LTop then
      begin
        G := K;
        Break;
      end;
    if G < 0 then
    begin
      G := System.Length(Keys);
      System.SetLength(Keys, G + 1);
      Keys[G] := LTop;
    end;
    Result[I] := G;
  end;
end;

function TuiFileHiddenVisible(const ANames: array of string;
  AShowHidden: Boolean): TFileIndexArray;
var
  I, LN: Integer;

  { basename 前导点或空名即隐藏。 }
  function IsHidden(const AName: string): Boolean;
  var
    J, S: Integer;
    LBase: string;
  begin
    S := 0;
    for J := System.Length(AName) downto 1 do
      if AName[J] = '/' then
      begin
        S := J;
        Break;
      end;
    LBase := System.Copy(AName, S + 1, System.Length(AName) - S);
    Result := (LBase = '') or (LBase[1] = '.');
  end;

begin
  Result := nil;
  if AShowHidden then
  begin
    System.SetLength(Result, System.Length(ANames));
    for I := 0 to System.Length(ANames) - 1 do
      Result[I] := I;
    Exit;
  end;
  LN := 0;
  for I := 0 to System.Length(ANames) - 1 do
    if not IsHidden(ANames[I]) then
      Inc(LN);
  System.SetLength(Result, LN);
  LN := 0;
  for I := 0 to System.Length(ANames) - 1 do
    if not IsHidden(ANames[I]) then
    begin
      Result[LN] := I;
      Inc(LN);
    end;
end;

function FileGlobGenerationFence(AGen, ACurGen: Int64): Boolean;
begin
  Result := AGen < ACurGen;
end;

function TuiFilePreviewRows(const ALines: array of string;
  AMaxRows: Integer = CODE888_TUI_FILE_PREVIEW_MAX_ROWS;
  AMaxBytes: Integer = CODE888_TUI_FILE_PREVIEW_MAX_BYTES): TStringArray;
var
  N, Take, I: Integer;
  L: string;
begin
  Result := nil;
  N := System.Length(ALines);
  if N = 0 then
    Exit;
  if AMaxRows < 0 then
    AMaxRows := 0;
  Take := N;
  if Take > AMaxRows then
    Take := AMaxRows;
  { 二进制：已取前缀含 NUL 即整面占位。 }
  for I := 0 to Take - 1 do
    if System.Pos(#0, ALines[I]) > 0 then
    begin
      System.SetLength(Result, 1);
      Result[0] := '<binary>';
      Exit;
    end;
  if N > Take then
    System.SetLength(Result, Take + 1)
  else
    System.SetLength(Result, Take);
  for I := 0 to Take - 1 do
  begin
    L := ALines[I];
    if (AMaxBytes >= 0) and (System.Length(L) > AMaxBytes) then
      L := System.Copy(L, 1, AMaxBytes);
    Result[I] := L;
  end;
  if N > Take then
    Result[Take] := '… truncated';
end;

function TuiChangeGroups(const APaths: array of string;
  const AStatus: array of Char; const AAdd, ADel: array of Integer
  ): TChangeGroupSummary;
var
  N, I, LAdd, LDel: Integer;
  C, LLetter: Char;
begin
  Result.WorkCount := 0;
  Result.StagedCount := 0;
  Result.Lines := nil;
  N := System.Length(APaths);
  if System.Length(AStatus) < N then
    N := System.Length(AStatus);
  if System.Length(AAdd) < N then
    N := System.Length(AAdd);
  if System.Length(ADel) < N then
    N := System.Length(ADel);
  System.SetLength(Result.Lines, N);
  for I := 0 to N - 1 do
  begin
    C := System.UpCase(AStatus[I]);
    if (C = 'M') or (C = 'A') or (C = 'D') then
      LLetter := C
    else
      LLetter := '?';
    LAdd := AAdd[I];
    if LAdd < 0 then
      LAdd := 0;
    LDel := ADel[I];
    if LDel < 0 then
      LDel := 0;
    Result.Lines[I] := LLetter + ' ' + APaths[I] +
      ' +' + IntToStr(LAdd) + ' -' + IntToStr(LDel);
    if C = 'A' then
      Inc(Result.StagedCount)
    else
      Inc(Result.WorkCount);
  end;
end;

procedure TuiFileFlattenVisible(ATotal, ATop, AVisRows: Integer;
  out VFirst, VCount: Integer);
var
  LLo, LHi: Int64;
begin
  VFirst := 0;
  VCount := 0;
  if (ATotal <= 0) or (AVisRows <= 0) then
    Exit;
  if ATop >= ATotal then
    Exit;
  LLo := Int64(ATop);
  if LLo < 0 then
    LLo := 0;
  LHi := Int64(ATop) + Int64(AVisRows);
  if LHi > Int64(ATotal) then
    LHi := Int64(ATotal);
  if LHi <= LLo then
    Exit;
  VFirst := Integer(LLo);
  VCount := Integer(LHi - LLo);
end;

function FileRootFingerprint(ARootMTime: Int64;
  const AExpanded: array of Integer): QWord;
var
  I: Integer;
begin
  Result := Fnv1a64Update(FNV1A64_OFFSET, @ARootMTime, SizeOf(ARootMTime));
  for I := 0 to System.Length(AExpanded) - 1 do
    Result := Fnv1a64Update(Result, @AExpanded[I], SizeOf(AExpanded[I]));
end;

{ 全数字非空串判定（行区间解析前检）。 }
function RangeAllDigits(const S: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if S = '' then
    Exit;
  for I := 1 to System.Length(S) do
    if (S[I] < '0') or (S[I] > '9') then
      Exit;
  Result := True;
end;

{ 十进制串转整数（已过 AllDigits，防溢出钳 Int64 上限附近）。 }
function RangeToInt(const S: string): Int64;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to System.Length(S) do
  begin
    if Result > (High(Int64) - 9) div 10 then
    begin
      Result := High(Int64);
      Exit;
    end;
    Result := Result * 10 + (Ord(S[I]) - Ord('0'));
  end;
end;

procedure TuiFileRangeParse(const ARef: string; AMaxLines: Integer;
  out AFrom, ATo: Integer);
var
  I, Hash, Dash: Integer;
  LSpec, LLeft, LRight: string;
  F, T: Int64;

  { Int64 域内钳入 [1,AMaxLines] 后落 Integer（无溢出回绕）。 }
  procedure PinRange;
  begin
    if F > T then
    begin
      T := F + T;
      F := T - F;
      T := T - F;
    end;
    if F < 1 then
      F := 1;
    if F > AMaxLines then
      F := AMaxLines;
    if T < 1 then
      T := 1;
    if T > AMaxLines then
      T := AMaxLines;
    AFrom := Integer(F);
    ATo := Integer(T);
  end;

begin
  AFrom := 0;
  ATo := 0;
  if AMaxLines <= 0 then
    Exit;
  Hash := 0;
  for I := System.Length(ARef) downto 1 do
    if ARef[I] = '#' then
    begin
      Hash := I;
      Break;
    end;
  if Hash = 0 then
    Exit;
  LSpec := System.Copy(ARef, Hash + 1, System.Length(ARef) - Hash);
  if LSpec = '' then
    Exit;
  Dash := System.Pos('-', LSpec);
  if Dash > 0 then
  begin
    { 'N-M'：双侧全数字且仅一横。 }
    LLeft := System.Copy(LSpec, 1, Dash - 1);
    LRight := System.Copy(LSpec, Dash + 1, System.Length(LSpec) - Dash);
    if not RangeAllDigits(LLeft) or not RangeAllDigits(LRight) then
      Exit;
    if System.Pos('-', LRight) > 0 then
      Exit;
    F := RangeToInt(LLeft);
    T := RangeToInt(LRight);
  end
  else if (System.Length(LSpec) > 1) and
    (LSpec[System.Length(LSpec)] = ',') then
  begin
    { 'N,'：N 至末行。 }
    LLeft := System.Copy(LSpec, 1, System.Length(LSpec) - 1);
    if not RangeAllDigits(LLeft) then
      Exit;
    F := RangeToInt(LLeft);
    T := AMaxLines;
  end
  else
  begin
    { 单个 N：单行。 }
    if not RangeAllDigits(LSpec) then
      Exit;
    F := RangeToInt(LSpec);
    T := F;
  end;
  PinRange;
end;

procedure TuiFileRangeClamp(var AFrom, ATo: Integer; AMaxLines: Integer);
var
  T: Integer;
begin
  if AMaxLines <= 0 then
  begin
    AFrom := 0;
    ATo := 0;
    Exit;
  end;
  { 仅精确 0 表缺省（取另一侧单行）；负值是越界，走下钳界。 }
  if (AFrom = 0) and (ATo = 0) then
    Exit;
  if AFrom = 0 then
    AFrom := ATo;
  if ATo = 0 then
    ATo := AFrom;
  if ATo < AFrom then
  begin
    T := AFrom;
    AFrom := ATo;
    ATo := T;
  end;
  if AFrom < 1 then
    AFrom := 1;
  if AFrom > AMaxLines then
    AFrom := AMaxLines;
  if ATo < 1 then
    ATo := 1;
  if ATo > AMaxLines then
    ATo := AMaxLines;
end;

function FileEmptyPlaceholder: string;
begin
  Result := 'empty directory';
end;

function FileErrorPlaceholder: string;
begin
  Result := 'listing unavailable';
end;

function FileFailedSuffix(const ARow: string): string;
begin
  Result := ARow + ' ?';
end;

procedure FilePaneFileTreeState(const ARootName: string;
  const ANames: array of string; const AIsDir: array of Boolean;
  const ACollapsed: array of string; ASel: Integer;
  out AState: TFileTreeState);
var
  Order: TFileIndexArray;
  N, LI, LIdx, LCur, LSelPos, CI: Integer;
  LRaw, LName: string;
  LIsDir, LCollapsed: Boolean;
begin
  { ARootName 由页签头/面包屑承载（桥数据已是根相对名）；此处不建根节点。 }
  if ARootName <> '' then ;
  AState := TFileTreeState.Empty;
  N := System.Length(ANames);
  if System.Length(AIsDir) < N then
    N := System.Length(AIsDir);
  if N <= 0 then
    Exit;
  LCur := ASel;
  if LCur < 0 then
    LCur := 0;
  if LCur > N - 1 then
    LCur := N - 1;
  Order := TuiFileSortDirsFirst(ANames, AIsDir);
  LSelPos := -1;
  for LI := 0 to System.Length(Order) - 1 do
  begin
    if (Order[LI] < 0) or (Order[LI] >= N) then
      Continue;
    if Order[LI] = LCur then
      LSelPos := System.Length(AState.Nodes);
    LRaw := ANames[Order[LI]];
    LIsDir := AIsDir[Order[LI]];
    if LRaw = '' then
    begin
      { 空名损坏行：失败行展示，不抛（FM-J 行级 fail-soft）。 }
      LIdx := AState.AddNode(' ?', False, 0);
      AState.Nodes[LIdx].Expanded := False;
      Continue;
    end;
    LCollapsed := False;
    if LIsDir then
      for CI := 0 to System.Length(ACollapsed) - 1 do
        if ACollapsed[CI] = LRaw then
        begin
          LCollapsed := True;
          Break;
        end;
    LName := FileFocusSuffix(LRaw, LIsDir, not LCollapsed,
      Order[LI] = LCur, #0);
    LIdx := AState.AddNode(AnsiString(LName), LIsDir, 0);
    AState.Nodes[LIdx].Expanded := LIsDir and not LCollapsed;
  end;
  if LSelPos < 0 then
    LSelPos := 0;
  if LSelPos > System.Length(AState.Nodes) - 1 then
    LSelPos := System.Length(AState.Nodes) - 1;
  AState.Selected := LSelPos;
  AState.ScrollY := 0;
end;

function FilePaneKeyOp(AActive: Boolean; const AEv: TKeyEvent;
  ASel, ACount: Integer): TFilePaneKeyOp;
begin
  { 域外：文件窗不可见/修饰键（Ctrl/Alt 让位编辑器与全局）一律穿透。
    `Ctrl+F` 不在此分支出现——左树搜索独占（CONTRACT §31 键路表）。 }
  if not AActive then
    Exit(fpoPass);
  if (kmCtrl in AEv.Modifiers) or (kmAlt in AEv.Modifiers) then
    Exit(fpoPass);
  if (ACount <= 0) and (AEv.Code in [kcUp, kcDown, kcHome, kcEnd,
    kcLeft, kcRight, kcEnter]) then
    Exit(fpoIgnore);
  case AEv.Code of
    kcUp:
      if ASel > 0 then Exit(fpoUp) else Exit(fpoIgnore);
    kcDown:
      if (ACount > 0) and (ASel < ACount - 1) then Exit(fpoDown) else Exit(fpoIgnore);
    kcHome: Exit(fpoHome);
    kcEnd: Exit(fpoEnd);
    kcLeft: Exit(fpoCollapse);
    kcRight: Exit(fpoExpand);
    kcEnter: Exit(fpoActivate);
    kcChar:
      if AEv.Ch = Ord('/') then
        Exit(fpoFilter)
      else
        Exit(fpoPass);
  else
    Exit(fpoPass);
  end;
end;

function FileFocusSuffix(const AName: string; AIsDir, AExpanded,
  AIsCurrent: Boolean; AStatus: Char): string;
var
  C: Char;
begin
  { 折叠 glyph（[+]/[-]）归 core IFileTree.RenderStateful（节点 Expanded 旗），
    本面不产——AExpanded 仅文档位（调用方按折叠态传，渲染侧消费）。 }
  if AExpanded then ;
  Result := AName;
  if AIsDir then
    Result := Result + '/';
  if AIsCurrent then
    Result := Result + ' ●';
  C := UpCase(AStatus);
  if (C = 'M') or (C = 'A') or (C = 'D') then
    Result := Result + ' · ' + C;
end;

function FilePaneHelpRows: TStringArray;
begin
  Result := nil;
  System.SetLength(Result, 7);
  Result[0] := '文件窗 (file pane)';
  Result[1] := '↑/↓ 移动 · Home/End 首尾';
  Result[2] := '←/→ 折叠/展开目录';
  Result[3] := 'Enter 打开文件（目录行折叠/展开）';
  Result[4] := '/ 过滤（输入/退格，Enter 留串，Esc 清串退出）';
  Result[5] := 'Alt+PgUp/PgDn 切页并聚焦';
  Result[6] := 'Ctrl+F 仍归左树搜索（文件窗不抢）';
end;

function TuiFileRangeTail(const AToken: string;
  out ABase, ASpec: string): Boolean;
var
  I, Hash: Integer;
  LSpec, LBase: string;
begin
  ABase := AToken;
  ASpec := '';
  Result := False;
  Hash := 0;
  for I := System.Length(AToken) downto 1 do
    if AToken[I] = '#' then
    begin
      Hash := I;
      Break;
    end;
  if Hash = 0 then
    Exit;
  LSpec := System.Copy(AToken, Hash + 1, System.Length(AToken) - Hash);
  for I := 1 to System.Length(LSpec) do
    if not (((LSpec[I] >= '0') and (LSpec[I] <= '9')) or
      (LSpec[I] = '-') or (LSpec[I] = ',')) then
      Exit;
  LBase := System.Copy(AToken, 1, Hash - 1);
  { 基空（'@#3'）不剥：ABase 已回原串，ASpec 留空，返回 False。 }
  if (LBase = '') or (LBase = '@') then
    Exit;
  ABase := LBase;
  ASpec := LSpec;
  Result := True;
end;

function TuiFileFilterBase(const AFilter: string): string;
var
  LBase, LSpec: string;
begin
  if TuiFileRangeTail(AFilter, LBase, LSpec) then
    Result := LBase
  else
    Result := AFilter;
end;

function FilePaneTabCycleOp(const AEv: TKeyEvent): Integer;
begin
  Result := 0;
  if AEv.Modifiers <> [kmAlt] then
    Exit;
  if AEv.Code = kcPageDown then
    Exit(1);
  if AEv.Code = kcPageUp then
    Exit(-1);
end;

function FilePaneFilterOp(AFiltering: Boolean;
  const AEv: TKeyEvent): TFilePaneFilterOp;
begin
  Result := ffoPass;
  if not AFiltering then
    Exit;
  if AEv.Modifiers <> [] then
    Exit;
  case AEv.Code of
    kcEnter: Exit(ffoCommit);
    kcEsc: Exit(ffoClear);
    kcBackspace: Exit(ffoBackspace);
    kcChar:
      if (AEv.Ch >= 32) and (AEv.Ch <> 127) then
        Exit(ffoAppend);
  end;
end;

function FilePaneHitTest(const ARect: TRect; AX, AY: Integer;
  ATabCount, ARows, ATop, AVisRows: Integer): TFilePaneHit;
var
  LZone: Integer;
begin
  Result.Kind := fphNone;
  Result.Tab := -1;
  Result.Row := -1;
  if (ARect.Width <= 0) or (ARect.Height <= 0) then
    Exit;
  if (AX < ARect.X) or (AX >= ARect.X + ARect.Width) then
    Exit;
  if (AY < ARect.Y) or (AY >= ARect.Y + ARect.Height) then
    Exit;
  if AY = ARect.Y then
  begin
    if ATabCount <= 0 then
      Exit;
    LZone := ((AX - ARect.X) * ATabCount) div ARect.Width;
    if LZone >= ATabCount then
      LZone := ATabCount - 1;
    Result.Kind := fphTab;
    Result.Tab := LZone;
    Exit;
  end;
  if (AVisRows <= 0) or (ARows <= 0) then
  begin
    Result.Kind := fphPad;
    Exit;
  end;
  LZone := AY - (ARect.Y + 1);
  if (LZone < 0) or (LZone >= AVisRows) or (LZone >= ARows) then
  begin
    Result.Kind := fphPad;
    Exit;
  end;
  Result.Kind := fphRow;
  Result.Row := ATop + LZone;
end;

function FilePaneMouseOp(const AHit: TFilePaneHit; AKind: TMouseEventKind;
  AButton: TMouseButton): TFilePaneMouseOp;
begin
  Result := fpmNone;
  if AHit.Kind = fphNone then
    Exit;
  case AKind of
    mkScrollUp: Exit(fpmWheelUp);
    mkScrollDown: Exit(fpmWheelDown);
    mkDown:
      if AButton = mbLeft then
        case AHit.Kind of
          fphRow: Exit(fpmSelect);
          fphTab: Exit(fpmTab);
        end;
  end;
end;

function TuiChangeSummaryFromHunks(
  const AHunks: TWorkspaceDiffHunkArray): TChangeGroupSummary;
var
  Paths: array of string;
  Status: array of Char;
  Adds, Dels: array of Integer;
  HI, FI, LI: Integer;
  LFile: string;
  LStatus: Char;
  LAdd, LDel: Integer;
  LLine: string;
begin
  Result.WorkCount := 0;
  Result.StagedCount := 0;
  Result.Lines := nil;
  Paths := nil;
  Status := nil;
  Adds := nil;
  Dels := nil;
  for HI := 0 to System.Length(AHunks) - 1 do
  begin
    if AHunks[HI].FileNew <> '' then
      LFile := AHunks[HI].FileNew
    else
      LFile := AHunks[HI].FileOld;
    if LFile = '' then
      Continue;
    if AHunks[HI].FileOld = '' then
      LStatus := 'A'
    else if AHunks[HI].FileNew = '' then
      LStatus := 'D'
    else
      LStatus := 'M';
    LAdd := 0;
    LDel := 0;
    for LI := 0 to System.Length(AHunks[HI].Lines) - 1 do
    begin
      LLine := AHunks[HI].Lines[LI];
      if (System.Length(LLine) > 0) and (LLine[1] = '+') then
      begin
        if System.Copy(LLine, 1, 3) = '+++' then
          Continue;
        Inc(LAdd);
      end
      else if (System.Length(LLine) > 0) and (LLine[1] = '-') then
      begin
        if System.Copy(LLine, 1, 3) = '---' then
          Continue;
        Inc(LDel);
      end;
    end;
    FI := -1;
    for LI := 0 to System.Length(Paths) - 1 do
      if Paths[LI] = LFile then
      begin
        FI := LI;
        Break;
      end;
    if FI < 0 then
    begin
      FI := System.Length(Paths);
      System.SetLength(Paths, FI + 1);
      System.SetLength(Status, FI + 1);
      System.SetLength(Adds, FI + 1);
      System.SetLength(Dels, FI + 1);
      Paths[FI] := LFile;
      Status[FI] := LStatus;
      Adds[FI] := LAdd;
      Dels[FI] := LDel;
    end
    else
    begin
      Adds[FI] := Adds[FI] + LAdd;
      Dels[FI] := Dels[FI] + LDel;
    end;
  end;
  Result := TuiChangeGroups(Paths, Status, Adds, Dels);
end;

end.
