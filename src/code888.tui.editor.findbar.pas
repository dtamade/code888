unit code888.tui.editor.findbar;

{**
 * T4.1 — 查找栏纯模型（零 IO、零命中扫描、零第二套光标/选区状态机）。
 *
 * 状态所有权：栏三型（查找/替换/跳转）+ 双字段文本 + 光标/选区 + 历史 +
 * Regex/Case/WholeWord 标志 + 错误 note，全部收敛到本 record。
 *
 * 高复用（全局规则 §8 / AGENTS#3 三仓对照，见 remediation T4.1 卡顶部）：
 * 单行编辑内核 100% 复用 core `nextpas.core.tui.widget.lineedit.TLineEdit`
 * （底层 `TInputState` 已是唯一 owner：←→/Home/End/Ctrl+←→ 跳词、
 * Ctrl+Backspace·Delete 删词、Shift 扩展、鼠标锚定/拖选/双击词/三击全选、
 * 剪贴板以 WantPaste/WantCopy 出参上报）。本单元**不重写**其中任何一项。
 *
 * 单源门禁（check-duplication.sh）：命中集扫描/栏文格式/行号解析只能留在
 * `code888.tui.editor.find`；本单元不格式化 `▸`/`W`/计数，不判词边界，
 * 不扫正文，只产标志与字段文本。
 *
 * 依赖：core `TLineEdit` / `TKeyEvent` / `TMouseEventKind`；零 code888 上层
 * 依赖、零 FPC RTL。
 *}

{$mode objfpc}{$H+}{$modeswitch advancedrecords}

interface

uses
  nextpas.core.tui.event,
  nextpas.core.tui.widget.lineedit;

{ 单行栏粘贴净化（T4.1 单源；自 `session.editor` 下沉）：CR/LF 归一为
  单个空格，连续换行折叠，保证栏永远是单行。纯函数、零 IO。 }
function EditorBarPasteSanitize(const AText: string): string;

{ 跳转栏只收 ASCII 数字，至多 AMax 位（线性预分配；AMax<=0 返回空）。
  `TFindBarModel.ApplyPaste` 与本函数同一实现，不再内联第二份。 }
function EditorBarPasteDigits(const AText: string; AMax: Integer): string;

type
  { 栏型（唯一声明下沉本纯层；session.editor 以类型别名导出保持既有
    `TEditorBarKind` 公共 API）。成员序 append-only：ebkNone = 0。 }
  TEditorBarKind = (ebkNone, ebkFind, ebkReplace, ebkGoto);

  { 标志：fbRegex 正则 / fbExplicitCase 显式区分大小写（覆盖 smart-case）/
    fbWholeWord 整词。宿主把 fb* 映射到 editor.find.TEditorFindFlag。 }
  TFindBarFlag = (fbRegex, fbExplicitCase, fbWholeWord, fbUnicodeFold);
  TFindBarFlags = set of TFindBarFlag;

  { 栏键处理结果（宿主按位执行副作用）。 }
  TFindBarKeyResult = record
    Changed: Boolean;       { 当前字段文本变动 }
    Research: Boolean;      { 查询字段变动 → 重扫命中集 }
    UndoRedo: Boolean;      { Ctrl+Z/Y：宿主转发编辑面撤销/重做 }
    WantPaste: Boolean;     { Ctrl+V：宿主取系统剪贴板 → ApplyPaste }
    WantCopy: Boolean;      { Ctrl+C：宿主取 SelectedText/QueryText 写剪贴板 }
    CloseBar: Boolean;      { Esc }
    Commit: Boolean;        { Enter }
    ReplaceAll: Boolean;    { Ctrl+Enter（替换栏） }
  end;

  { 历史（0 = 最新；Cursor = -1 表示「当前草稿」）。 }
  TFindBarHistory = record
    Items: array of string;
    Cursor: Integer;
    Draft: string;
    InHistory: Boolean;
  end;

  TFindBarModel = record
  private
    FKind: TEditorBarKind;
    FField: Integer;        { 0 = 查询/行号；1 = 替换文 }
    FQuery: TLineEdit;
    FReplace: TLineEdit;
    FGoto: TLineEdit;
    FFlags: TFindBarFlags;
    FHistory: TFindBarHistory;
    FNote: string;
    function ActiveIndex: Integer;
    procedure EditKey(const AEv: TKeyEvent;
      out AConsumed, AWantPaste, AWantCopy: Boolean);
    function CurText: string;
    procedure SetCurText(const S: string);
    procedure HistoryPush(const S: string);
    function HistoryStep(AStep: Integer; out ANewText: string): Boolean;
    procedure LeaveHistory;
  public
    procedure Init;
    procedure Open(AKind: TEditorBarKind; const APreQuery: string);
    procedure Close;

    function Kind: TEditorBarKind;
    function Field: Integer;
    function QueryText: string;
    function ReplaceText: string;
    function GotoText: string;
    function NoteText: string;
    procedure SetNote(const S: string);
    procedure ClearNote;
    function Flags: TFindBarFlags;
    function WholeWord: Boolean;
    function Regex: Boolean;
    function ExplicitCase: Boolean;
    function UnicodeFold: Boolean;
    procedure ToggleWholeWord;
    procedure ToggleRegex;
    procedure ToggleCase;
    procedure ToggleUnicodeFold;

    { 栏开时键路入口。元键（Esc/Enter/Tab/Alt+W/R/M/Ctrl+Z/Y/U/A +
      Up/Down 历史 + goto 数字）在本层处理；其余编辑键全权委托
      TLineEdit.HandleKey。返回 TFindBarKeyResult，宿主执行副作用。 }
    function HandleKey(const AEv: TKeyEvent): TFindBarKeyResult;
    function HandleMouse(ARelX, AWidth, ANowMs: Integer;
      AKind: TMouseEventKind): Boolean;
    procedure ApplyPaste(const S: string);
    function SelectedText: string;
    function HasSelection: Boolean;
    function SelVisibleCols(AMaxWidth: Integer;
      out AFrom, ATo: Integer): Boolean;
    { Ctrl+A 字段全选：只经公开的 HandleKey（Home + Shift+End）达成，
      不碰 core TLineEdit 的 private FState、不自写选区状态机。 }
    procedure SelectAllBar;
  end;

{ 历史纯函数（独立门测用）：环形追加 + 步进（AStep>0 往旧、<0 往新/-1 草稿）。 }
procedure FindBarHistoryPush(var H: TFindBarHistory; const S: string;
  ACap: Integer);
function FindBarHistoryStep(var H: TFindBarHistory; AStep: Integer;
  out ANewText: string): Boolean;

implementation

{ ── 历史（纯函数） ── }

procedure FindBarHistoryPush(var H: TFindBarHistory; const S: string;
  ACap: Integer);
var
  LN, LI: Integer;
begin
  if (S = '') or (ACap <= 0) then
    Exit;
  LN := System.Length(H.Items);
  if (LN > 0) and (H.Items[0] = S) then
    Exit;                              { 去重：连按 Enter 不灌满历史 }
  if LN >= ACap then
  begin
    for LI := LN - 1 downto 1 do
      H.Items[LI] := H.Items[LI - 1];
    H.Items[0] := S;
  end
  else
  begin
    System.SetLength(H.Items, LN + 1);
    for LI := LN downto 1 do
      H.Items[LI] := H.Items[LI - 1];
    H.Items[0] := S;
  end;
  H.Cursor := -1;
  H.InHistory := False;
  H.Draft := '';
end;

function FindBarHistoryStep(var H: TFindBarHistory; AStep: Integer;
  out ANewText: string): Boolean;
var
  LN, LNew: Integer;
begin
  ANewText := '';
  LN := System.Length(H.Items);
  if (LN = 0) or (AStep = 0) then
    Exit(False);
  if not H.InHistory then
  begin
    if AStep < 0 then
      Exit(False);                     { 草稿态 Down 无历史可下 }
    H.InHistory := True;
    H.Cursor := -1;
  end;
  LNew := H.Cursor + AStep;
  if LNew < -1 then
    LNew := -1;
  if LNew >= LN then
    LNew := LN - 1;
  if LNew = H.Cursor then
    Exit(False);
  H.Cursor := LNew;
  if LNew < 0 then
  begin
    H.InHistory := False;              { Down 越过最新 → 回草稿 }
    ANewText := H.Draft;
  end
  else
    ANewText := H.Items[LNew];
  Result := True;
end;

{ ── TFindBarModel 私有 ── }

function TFindBarModel.ActiveIndex: Integer;
begin
  if FKind = ebkGoto then
    Result := 2
  else if (FKind = ebkReplace) and (FField = 1) then
    Result := 1
  else
    Result := 0;
end;

procedure TFindBarModel.EditKey(const AEv: TKeyEvent;
  out AConsumed, AWantPaste, AWantCopy: Boolean);
begin
  AWantPaste := False;
  AWantCopy := False;
  case ActiveIndex of
    1: AConsumed := FReplace.HandleKey(AEv, AWantPaste, AWantCopy);
    2: AConsumed := FGoto.HandleKey(AEv, AWantPaste, AWantCopy);
  else
    AConsumed := FQuery.HandleKey(AEv, AWantPaste, AWantCopy);
  end;
end;

function TFindBarModel.CurText: string;
begin
  case ActiveIndex of
    1: Result := FReplace.Text;
    2: Result := FGoto.Text;
  else
    Result := FQuery.Text;
  end;
end;

procedure TFindBarModel.SetCurText(const S: string);
begin
  case ActiveIndex of
    1: FReplace.SetText(S);
    2: FGoto.SetText(S);
  else
    FQuery.SetText(S);
  end;
end;

procedure TFindBarModel.HistoryPush(const S: string);
begin
  FindBarHistoryPush(FHistory, S, 64);
end;

function TFindBarModel.HistoryStep(AStep: Integer;
  out ANewText: string): Boolean;
begin
  Result := FindBarHistoryStep(FHistory, AStep, ANewText);
end;

procedure TFindBarModel.LeaveHistory;
begin
  FHistory.InHistory := False;
  FHistory.Cursor := -1;
end;

{ ── 生命周期 / 读口 ── }

procedure TFindBarModel.Init;
begin
  FKind := ebkNone;
  FField := 0;
  FQuery.Init('');
  FReplace.Init('');
  FGoto.Init('');
  FFlags := [];
  FHistory.Items := nil;
  FHistory.Cursor := -1;
  FHistory.Draft := '';
  FHistory.InHistory := False;
  FNote := '';
end;

procedure TFindBarModel.Open(AKind: TEditorBarKind; const APreQuery: string);
begin
  FKind := AKind;
  FField := 0;
  FNote := '';
  FQuery.Init(APreQuery);
  FReplace.Init('');
  FGoto.Init('');
  { 标志跨开栏保留（Alt+W/R/M 是会话级偏好，不是单次查询态） }
end;

procedure TFindBarModel.Close;
begin
  FKind := ebkNone;
  FField := 0;
  FNote := '';
  FQuery.AutoStop;
  FReplace.AutoStop;
  FGoto.AutoStop;
end;

function TFindBarModel.Kind: TEditorBarKind;
begin
  Result := FKind;
end;

function TFindBarModel.Field: Integer;
begin
  Result := FField;
end;

function TFindBarModel.QueryText: string;
begin
  Result := FQuery.Text;
end;

function TFindBarModel.ReplaceText: string;
begin
  Result := FReplace.Text;
end;

function TFindBarModel.GotoText: string;
begin
  Result := FGoto.Text;
end;

function TFindBarModel.NoteText: string;
begin
  Result := FNote;
end;

procedure TFindBarModel.SetNote(const S: string);
begin
  FNote := S;
end;

procedure TFindBarModel.ClearNote;
begin
  FNote := '';
end;

function TFindBarModel.Flags: TFindBarFlags;
begin
  Result := FFlags;
end;

function TFindBarModel.WholeWord: Boolean;
begin
  Result := fbWholeWord in FFlags;
end;

function TFindBarModel.Regex: Boolean;
begin
  Result := fbRegex in FFlags;
end;

function TFindBarModel.ExplicitCase: Boolean;
begin
  Result := fbExplicitCase in FFlags;
end;

procedure TFindBarModel.ToggleWholeWord;
begin
  if fbWholeWord in FFlags then
    Exclude(FFlags, fbWholeWord)
  else
    Include(FFlags, fbWholeWord);
end;

procedure TFindBarModel.ToggleRegex;
begin
  if fbRegex in FFlags then
    Exclude(FFlags, fbRegex)
  else
    Include(FFlags, fbRegex);
end;

procedure TFindBarModel.ToggleCase;
begin
  if fbExplicitCase in FFlags then
    Exclude(FFlags, fbExplicitCase)
  else
    Include(FFlags, fbExplicitCase);
end;

function TFindBarModel.UnicodeFold: Boolean;
begin
  Result := fbUnicodeFold in FFlags;
end;

procedure TFindBarModel.ToggleUnicodeFold;
begin
  if fbUnicodeFold in FFlags then
    Exclude(FFlags, fbUnicodeFold)
  else
    Include(FFlags, fbUnicodeFold);
end;

{ ── 键路 ── }

function TFindBarModel.HandleKey(const AEv: TKeyEvent): TFindBarKeyResult;
var
  LCtrl, LAlt, LConsumed, LWantPaste, LWantCopy: Boolean;
  LCh: LongWord;
  LOldText, LNewText: string;
  LStep: Integer;
begin
  Result.Changed := False;
  Result.Research := False;
  Result.UndoRedo := False;
  Result.WantPaste := False;
  Result.WantCopy := False;
  Result.CloseBar := False;
  Result.Commit := False;
  Result.ReplaceAll := False;
  if FKind = ebkNone then
    Exit;
  LCtrl := kmCtrl in AEv.Modifiers;
  LAlt := kmAlt in AEv.Modifiers;

  { ① 元键 }
  if AEv.Code = kcEsc then
  begin
    Result.CloseBar := True;
    Exit;
  end;
  if AEv.Code = kcEnter then
  begin
    if LCtrl and (FKind = ebkReplace) then
      Result.ReplaceAll := True
    else
    begin
      Result.Commit := True;
      HistoryPush(FQuery.Text);
    end;
    Exit;
  end;
  if (AEv.Code = kcTab) or (AEv.Code = kcBackTab) then
  begin
    if FKind = ebkReplace then
      FField := 1 - FField;
    Exit;
  end;

  { ② Alt 标志键（Alt 不产生可打印字符，不与正文/Ctrl+F/H/G 冲突） }
  if LAlt and (AEv.Code = kcChar) then
  begin
    LCh := AEv.Ch;
    if (LCh = Ord('w')) or (LCh = Ord('W')) then
    begin
      ToggleWholeWord;
      Result.Research := True;
    end
    else if (LCh = Ord('r')) or (LCh = Ord('R')) then
    begin
      ToggleRegex;
      Result.Research := True;
    end
    else if (LCh = Ord('m')) or (LCh = Ord('M')) then
    begin
      ToggleCase;
      Result.Research := True;
    end
    else if (LCh = Ord('f')) or (LCh = Ord('F')) then
    begin
      ToggleUnicodeFold;
      Result.Research := True;
    end;
    Exit;                              { 其余 Alt 组合不落字段（防串键） }
  end;

  { ③ Ctrl 元键 }
  if LCtrl then
  begin
    if AEv.Code = kcChar then
    begin
      LCh := AEv.Ch;
      if (LCh = Ord('z')) or (LCh = Ord('Z')) or
         (LCh = Ord('y')) or (LCh = Ord('Y')) then
      begin
        Result.UndoRedo := True;       { 宿主 FEd.KeyOp 撤销/重做 }
        Exit;
      end;
      if (LCh = Ord('u')) or (LCh = Ord('U')) then
      begin
        LOldText := CurText;
        SetCurText('');
        LeaveHistory;
        Result.Changed := LOldText <> '';
        Result.Research := Result.Changed and (ActiveIndex = 0);
        Exit;
      end;
      if (LCh = Ord('a')) or (LCh = Ord('A')) then
      begin
        SelectAllBar;                  { 字段全选，不改文本 }
        Exit;
      end;
    end;
    { Ctrl+V/C 出参；Ctrl+方向/Home/End/删词交内核。
      与 ⑥ 普通编辑段共用同一判据：只有**文本真变**才 Changed/Research；
      Ctrl+方向/Home/End 是纯光标移动，旧写法无条件置 True 会让宿主
      ResearchFind() 对 1MiB 整篇重扫。 }
    LOldText := CurText;
    EditKey(AEv, LConsumed, LWantPaste, LWantCopy);
    Result.WantPaste := LWantPaste;
    Result.WantCopy := LWantCopy;
    if not LConsumed then
      Exit;
    if LWantPaste or LWantCopy then
      Exit;
    LNewText := CurText;
    Result.Changed := LNewText <> LOldText;
    Result.Research := Result.Changed and (ActiveIndex = 0);
    if Result.Changed then
    begin
      FNote := '';
      LeaveHistory;
    end;
    Exit;
  end;

  { ④ 历史：Up 往旧、Down 往新/回草稿 }
  if (AEv.Code = kcUp) or (AEv.Code = kcDown) then
  begin
    if FKind = ebkGoto then
      Exit;
    if (not FHistory.InHistory) and (AEv.Code = kcUp) then
      FHistory.Draft := CurText;
    if AEv.Code = kcUp then
      LStep := 1                       { 往旧 }
    else
      LStep := -1;                    { 往新 / 越过最新回草稿 }
    if HistoryStep(LStep, LNewText) then
    begin
      SetCurText(LNewText);
      Result.Changed := True;
      Result.Research := ActiveIndex = 0;
    end;
    Exit;
  end;

  { ⑤ goto 段只收 ASCII 数字（8 位帽由宿主 Paste 过滤，键路同样收口） }
  if FKind = ebkGoto then
  begin
    if (AEv.Code = kcChar) and (AEv.Ch >= Ord('0')) and
       (AEv.Ch <= Ord('9')) then
    begin
      if System.Length(FGoto.Text) < 8 then
      begin
        EditKey(AEv, LConsumed, LWantPaste, LWantCopy);
        Result.Changed := True;
      end;
    end
    else if (AEv.Code = kcBackspace) or (AEv.Code = kcDelete) then
    begin
      EditKey(AEv, LConsumed, LWantPaste, LWantCopy);
      Result.Changed := True;
    end;
    Exit;
  end;

  { ⑥ 其余编辑键：全权委托 TLineEdit.HandleKey }
  LOldText := CurText;
  EditKey(AEv, LConsumed, LWantPaste, LWantCopy);
  Result.WantPaste := LWantPaste;
  Result.WantCopy := LWantCopy;
  if not LConsumed then
    Exit;                              { F 键等交还宿主 }
  LNewText := CurText;
  Result.Changed := LNewText <> LOldText;
  Result.Research := Result.Changed and (ActiveIndex = 0);
  if Result.Changed then
  begin
    FNote := '';                       { 编辑即清错误 note（显式态收敛） }
    LeaveHistory;
  end;
end;

function TFindBarModel.HandleMouse(ARelX, AWidth, ANowMs: Integer;
  AKind: TMouseEventKind): Boolean;
begin
  if FKind = ebkNone then
    Exit(False);
  case ActiveIndex of
    1: Result := FReplace.HandleMouse(ARelX, AWidth, ANowMs, AKind);
    2: Result := FGoto.HandleMouse(ARelX, AWidth, ANowMs, AKind);
  else
    Result := FQuery.HandleMouse(ARelX, AWidth, ANowMs, AKind);
  end;
end;

function EditorBarPasteSanitize(const AText: string): string;
var
  I, J, LN: Integer;
  LPrevSpace: Boolean;
begin
  LN := System.Length(AText);
  System.SetLength(Result, LN);
  J := 0;
  LPrevSpace := False;
  for I := 1 to LN do
  begin
    if (AText[I] = #10) or (AText[I] = #13) then
    begin
      if (J > 0) and (not LPrevSpace) then
      begin
        Inc(J);
        Result[J] := ' ';
        LPrevSpace := True;
      end;
    end
    else
    begin
      Inc(J);
      Result[J] := AText[I];
      LPrevSpace := False;
    end;
  end;
  System.SetLength(Result, J);
end;

function EditorBarPasteDigits(const AText: string; AMax: Integer): string;
var
  I, J: Integer;
begin
  Result := '';
  if AMax <= 0 then
    Exit;
  System.SetLength(Result, AMax);
  J := 0;
  for I := 1 to System.Length(AText) do
    if (AText[I] >= '0') and (AText[I] <= '9') then
    begin
      Inc(J);
      Result[J] := AText[I];
      if J >= AMax then
        Break;
    end;
  System.SetLength(Result, J);
end;

procedure TFindBarModel.ApplyPaste(const S: string);
var
  LText: string;
begin
  if (FKind = ebkNone) or (S = '') then
    Exit;
  LText := S;
  if FKind = ebkGoto then
  begin
    { goto 段：只留 ASCII 数字 + 总长 8 位帽；复用本单元公开单源
      `EditorBarPasteDigits`（线性装配，不再内联第二份）。 }
    LText := EditorBarPasteDigits(LText, 8 - System.Length(FGoto.Text));
    if LText = '' then
      Exit;
  end;
  case ActiveIndex of
    1: FReplace.ApplyPaste(LText);
    2: FGoto.ApplyPaste(LText);
  else
    FQuery.ApplyPaste(LText);
  end;
  FNote := '';
end;

function TFindBarModel.SelectedText: string;
begin
  if FKind = ebkNone then
    Exit('');
  case ActiveIndex of
    1: Result := FReplace.SelectedText;
    2: Result := FGoto.SelectedText;
  else
    Result := FQuery.SelectedText;
  end;
end;

function TFindBarModel.HasSelection: Boolean;
begin
  if FKind = ebkNone then
    Exit(False);
  case ActiveIndex of
    1: Result := FReplace.HasSelection;
    2: Result := FGoto.HasSelection;
  else
    Result := FQuery.HasSelection;
  end;
end;

function TFindBarModel.SelVisibleCols(AMaxWidth: Integer;
  out AFrom, ATo: Integer): Boolean;
begin
  AFrom := 0;
  ATo := 0;
  if FKind = ebkNone then
    Exit(False);
  case ActiveIndex of
    1: Result := FReplace.SelVisibleCols(AMaxWidth, AFrom, ATo);
    2: Result := FGoto.SelVisibleCols(AMaxWidth, AFrom, ATo);
  else
    Result := FQuery.SelVisibleCols(AMaxWidth, AFrom, ATo);
  end;
end;

procedure TFindBarModel.SelectAllBar;
var
  LHome, LEnd: TKeyEvent;
  LConsumed, LWantPaste, LWantCopy: Boolean;
begin
  if FKind = ebkNone then
    Exit;
  { Home 收拢选区并把光标置 0；Shift+End 以当前光标为锚把头移到尾 → 全选。
    只经公开的 TLineEdit.HandleKey，不碰 private FState。 }
  LHome.Code := kcHome;
  LHome.Ch := 0;
  LHome.F := 0;
  LHome.Modifiers := [];
  LEnd.Code := kcEnd;
  LEnd.Ch := 0;
  LEnd.F := 0;
  LEnd.Modifiers := [kmShift];
  EditKey(LHome, LConsumed, LWantPaste, LWantCopy);
  EditKey(LEnd, LConsumed, LWantPaste, LWantCopy);
end;

end.
