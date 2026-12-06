unit code888.tui.editor;

{**
 * editor — 编辑页公共门面（T3.1 拆分后的唯一消费入口）。
 *
 * 实现按层拆在 document/wrap/view/mouse/command/pair/decor 七个单元；
 * 本单元只做三件事：
 *   1. `TEditorFile` 门面类（继承 decor，补键路 `KeyOp`）；
 *   2. 旧公共符号别名（类型/文案/枚举值），保证消费者只 `uses` 本单元；
 *   3. 纯函数转发（单源仍在各层，本层不复制实现）。
 *
 * 继承链：document（文档/脏态/高亮）→ wrap（软换行几何）→ view（滚动/
 * 视口）→ command（编辑语义）→ mouse（视觉寻址）→ pair（自动配对）→
 * decor（变更标记/括号/查找）→ 本门面。基类不反向依赖上层；跨层扩展
 * 只经虚钩子。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.version,
  code888.tui.port,
  code888.tui.syntax,
  code888.tui.editor.doc,
  code888.tui.editor.document,
  code888.tui.editor.wrap,
  code888.tui.editor.view,
  code888.tui.editor.command,
  code888.tui.editor.mouse,
  code888.tui.editor.pair,
  code888.tui.editor.decor,
  code888.tui.editor.lsp,
  code888.tui.editor.multictl,
  code888.tui.editor.fold,
  code888.tui.editor.foldkeys,
  code888.tui.selection,
  nextpas.core.text.selection,
  nextpas.core.text.utf8,
  nextpas.core.tui.event,
  nextpas.core.tui.widget.input_editor;

const
  { 只读文案（单源 = editor.document）。 }
  EditorReadOnlyHeaderNote = code888.tui.editor.document.EditorReadOnlyHeaderNote;
  EditorReadOnlyEditNote = code888.tui.editor.document.EditorReadOnlyEditNote;
  { T4.8：键位表枚举字面量（唯一声明 editor.doc，门面 const 转发），
    使 `uses code888.tui.editor` 的门测/调用方可写 ektFallback/ektExtended。 }
  ektFallback = code888.tui.editor.doc.ektFallback;
  ektExtended = code888.tui.editor.doc.ektExtended;
  { T5.2：折叠标记取值（唯一声明 editor.fold，const 转发）。 }
  fmNone = code888.tui.editor.fold.fmNone;
  fmOpen = code888.tui.editor.fold.fmOpen;
  fmCollapsed = code888.tui.editor.fold.fmCollapsed;

  { 续行标记（单源 = editor.wrap）。 }
  EditorWrapMarker = code888.tui.editor.wrap.EditorWrapMarker;

  { 打开裁决取值（单源 = editor.document）。 }
  eovOk = code888.tui.editor.document.eovOk;
  eovOverCap = code888.tui.editor.document.eovOverCap;
  eovReadOnlyOverCap = code888.tui.editor.document.eovReadOnlyOverCap;
  eovBinary = code888.tui.editor.document.eovBinary;
  eovBadEncoding = code888.tui.editor.document.eovBadEncoding;
  eovIoError = code888.tui.editor.document.eovIoError;

  { 键路决策取值（单源 = editor.command）。 }
  ekoPass = code888.tui.editor.command.ekoPass;
  ekoConsumed = code888.tui.editor.command.ekoConsumed;
  ekoNeedOpen = code888.tui.editor.command.ekoNeedOpen;
  ekoNeedSave = code888.tui.editor.command.ekoNeedSave;
  ekoNeedExternal = code888.tui.editor.command.ekoNeedExternal;
  ekoClose = code888.tui.editor.command.ekoClose;

  { 行命令取值（T4.8：枚举唯一声明下沉 editor.doc，故从该单元转发）。 }
  edcNone = code888.tui.editor.doc.edcNone;
  edcDuplicateLine = code888.tui.editor.doc.edcDuplicateLine;
  edcMoveLineUp = code888.tui.editor.doc.edcMoveLineUp;
  edcMoveLineDown = code888.tui.editor.doc.edcMoveLineDown;
  edcDeleteLine = code888.tui.editor.doc.edcDeleteLine;
  edcDeleteToLineEnd = code888.tui.editor.doc.edcDeleteToLineEnd;
  edcJoinLine = code888.tui.editor.doc.edcJoinLine;
  edcToggleCase = code888.tui.editor.doc.edcToggleCase;
  edcToggleComment = code888.tui.editor.doc.edcToggleComment;

  { 自动配对取值（单源 = editor.pair）。 }
  epkNone = code888.tui.editor.pair.epkNone;
  epkPair = code888.tui.editor.pair.epkPair;
  epkWrap = code888.tui.editor.pair.epkWrap;
  epkSkip = code888.tui.editor.pair.epkSkip;

type
  { 各层公共类型别名（单源在各层；本层不复制记录/枚举定义）。 }
  TEditorOpenVerdict = code888.tui.editor.document.TEditorOpenVerdict;
  TEditorVisualRow = code888.tui.editor.wrap.TEditorVisualRow;
  TEditorWrapEntry = code888.tui.editor.wrap.TEditorWrapEntry;
  TEditorKeyOp = code888.tui.editor.command.TEditorKeyOp;
  TEditorCommand = code888.tui.editor.command.TEditorCommand;
  TEditorPairKind = code888.tui.editor.pair.TEditorPairKind;
  TEditorPairPlan = code888.tui.editor.pair.TEditorPairPlan;
  PHighlightQueue = code888.tui.editor.document.PHighlightQueue;
  { T4.8：键位表类型唯一声明在 editor.doc，门面别名导出（session/loop
    经既有 `uses code888.tui.editor` 即可见，不新增依赖边）。 }
  TEditorKeyTable = code888.tui.editor.doc.TEditorKeyTable;
  { T6.2 L4：编辑事件回调（AfterEdit 单写点转发，零状态、零分配；
    回调只拿 core 的字节跨度，端口增量构造在页控/装配层）。 }
  { T6.2 L4：core 编辑跨度经门面别名导出（session/loop 不新增 core 依赖边）。 }
  TEditorEditSpan = nextpas.core.tui.widget.input_editor.TEditorEditSpan;
  TEditorEditNotify = procedure(const ASpan: TEditorEditSpan) of object;
  { T5.1：多光标应用控制器单源在 editor.multictl（本层只别名导出）。 }
  TEditorMulti = code888.tui.editor.multictl.TEditorMultiCtl;
  { T5.2：折叠标记枚举（单源 = editor.fold）。 }
  TFoldMark = code888.tui.editor.fold.TFoldMark;

  { 打开的文件（继承链门面；公共 API 与 T3.1 前逐字一致）。 }
  TEditorFile = class(TEditorDecorBase)
  private
    FKeyTable: TEditorKeyTable;          { T4.8：终端能力锁存（缺省回退） }
    FOnEdit: TEditorEditNotify;          { T6.2 L4：nil = 未装配，零开销 }
    FMultiCtl: TEditorMultiCtl;          { T5.1：多光标/多选区应用控制器 }
    FZPrefix: Boolean;                   { T5.2：z 前缀（za/zc/zo/zR） }
    procedure AfterEdit(const ASpan: TEditorEditSpan); override;
    function MultiHooks: TEditorMultiHooks;
    procedure MultiClearCloseArmed;
    function MultiEditKey(const AEv: TKeyEvent): Boolean;
    function MultiNavKey(const AEv: TKeyEvent): Boolean;
  public
    constructor Create; override;
    destructor Destroy; override;
    function KeyOp(const AEv: TKeyEvent): TEditorKeyOp;
    { T5.1：多光标面（薄包装；计划/状态在 editor.multi）。 }
    property Multi: TEditorMulti read FMultiCtl;
    function MultiActive: Boolean;
    function MultiCount: Integer;
    function MultiSelections: TTextSelectionSet;
    function MultiSelectNext: Boolean;
    function MultiAddCaretAtByte(AByte: Int64): Boolean;
    function MultiAddLineCaret(ADelta: Integer): Boolean;
    function MultiCollapse: Boolean;
    function MultiInsert(const AText: string): Boolean;
    function MultiDelete(AForward: Boolean): Boolean;
    function MultiPaste(const AText: string): Boolean;
    function MultiCut: Boolean;
    function MultiSelectedText: string;
    function MultiUndo: Boolean;
    function MultiRedo: Boolean;
    { T5.2 折叠键（KeyOp 的 z 前缀走同一入口）。 }
    { T6.2 L4：编辑钩子注入（装配点一次；nil 即关）。 }
    procedure SetEditNotify(AHook: TEditorEditNotify);
    function EditNotify: TEditorEditNotify;
    { E4：高亮行帽下调值（启动期写一次；负值按 0 收口）。 }
    procedure SetHighlightMaxLines(AValue: Integer);
    { T4.8：终端能力键位表（loop.OnInit 启动注入一次；字段在门面层，
      避免给最底层 TEditorFileBase 加常规方法触碰结构门上限） }
    procedure SetKeyTable(ATable: TEditorKeyTable);
    function KeyTable: TEditorKeyTable;
  end;

{ 行命令键表（单源 = editor.command）。 }
function EditorCommandOf(const AEv: TKeyEvent): TEditorCommand;
{ T4.8 按终端键位表选表（ektFallback / ektExtended）。 }
function EditorCommandOfEx(const AEv: TKeyEvent;
  ATable: TEditorKeyTable): TEditorCommand;
function EditorToggleCaseText(const AText: string): string;
function EditorOpenVerdictOf(AStatus: TuiFileReadStatus; AByteLen, ACap: Int64;
  AHasNul, AValidUtf8: Boolean): TEditorOpenVerdict;
function EditorTextNormalize(const AText: string; out AOut: string): Boolean;
function EditorHeaderText(const APath: string; const AMark: string;
  ACursorRow, ALineCount, AWidth: Integer;
  const AExtNote: string = ''; AColFrom: Integer = 0;
  AColTo: Integer = 0): string;
function EditorPageTop(ACursorRow, ATopRow, AVisibleRows: Integer): Integer;
function IndentKindOfLang(ALang: TLangId): TEditorIndentKind;
function EditorPairTrigger(ACh: AnsiChar): Boolean; inline;
function EditorAutoPairPlan(ACh: AnsiChar; const ASelected: string;
  AInLiteral: Boolean; ANext: AnsiChar): TEditorPairPlan;
function EditorBackspacePair(ALeft, ARight: AnsiChar): Boolean; inline;
function EditorLineInLiteral(const ALinePrefix: string): Boolean;

implementation

const
  { Esc 首按（脏 ∧ 未 arm）提示行；二次 Esc 才关（零 effect，会话只回显 note）。 }
  kDiscardHintText = '未保存改动 · 再按一次 Esc 丢弃关闭';

{ Ctrl+字母比对（大小写等价：'a' 与 'A' 同判；非字母不命中）。 }
function CtrlLetterIs(ACh: LongWord; ALower: Char): Boolean;
begin
  Result := (ACh = Ord(ALower)) or (ACh = Ord(ALower) - 32);
end;

constructor TEditorFile.Create;
begin
  inherited Create;
  FKeyTable := ektFallback;            { 安全缺省：legacy/tmux 全套回退键可达 }
  FOnEdit := nil;                      { T6.2 L4：未装配即零开销 }
  FMultiCtl := TEditorMultiCtl.Create;
  FZPrefix := False;
end;

destructor TEditorFile.Destroy;
begin
  FMultiCtl.Free;
  inherited Destroy;
end;

procedure TEditorFile.AfterEdit(const ASpan: TEditorEditSpan);
begin
  inherited AfterEdit(ASpan);          { 变更标记/查找命中增量单源不动 }
  if Assigned(FOnEdit) then
    FOnEdit(ASpan);
end;

procedure TEditorFile.SetEditNotify(AHook: TEditorEditNotify);
begin
  FOnEdit := AHook;
end;

function TEditorFile.EditNotify: TEditorEditNotify;
begin
  Result := FOnEdit;
end;

function TEditorFile.MultiHooks: TEditorMultiHooks;
begin
  Result.Editor := FEditor;
  Result.NoteEdited := @NoteEdited;
  Result.SetNote := @SetNote;
  Result.CloseArmedClear := @MultiClearCloseArmed;
  Result.SelectToByte := @SelectToByte;
  Result.ReadOnly := FReadOnly;
  Result.IsOpen := FOpen;
end;

procedure TEditorFile.MultiClearCloseArmed;
begin
  FCloseArmed := False;
end;

function TEditorFile.MultiActive: Boolean;
begin
  Result := FMultiCtl.Active;
end;

function TEditorFile.MultiCount: Integer;
begin
  Result := FMultiCtl.Count;
end;

function TEditorFile.MultiSelections: TTextSelectionSet;
begin
  Result := FMultiCtl.AsSet;
end;

function TEditorFile.MultiSelectNext: Boolean;
begin
  Result := FMultiCtl.SelectNext(MultiHooks);
end;

function TEditorFile.MultiAddCaretAtByte(AByte: Int64): Boolean;
begin
  Result := FMultiCtl.AddCaretAtByte(MultiHooks, AByte);
end;

function TEditorFile.MultiAddLineCaret(ADelta: Integer): Boolean;
begin
  Result := FMultiCtl.AddLineCaret(MultiHooks, ADelta);
end;

function TEditorFile.MultiCollapse: Boolean;
begin
  Result := FMultiCtl.Collapse(MultiHooks);
end;

function TEditorFile.MultiInsert(const AText: string): Boolean;
begin
  Result := FMultiCtl.Insert(MultiHooks, AText);
end;

function TEditorFile.MultiDelete(AForward: Boolean): Boolean;
begin
  Result := FMultiCtl.Delete(MultiHooks, AForward);
end;

function TEditorFile.MultiPaste(const AText: string): Boolean;
begin
  Result := FMultiCtl.Paste(MultiHooks, AText);
end;

function TEditorFile.MultiCut: Boolean;
begin
  Result := FMultiCtl.Cut(MultiHooks);
end;

function TEditorFile.MultiSelectedText: string;
begin
  Result := FMultiCtl.SelectedText(MultiHooks);
end;

function TEditorFile.MultiUndo: Boolean;
begin
  Result := FMultiCtl.Undo(MultiHooks);
end;

function TEditorFile.MultiRedo: Boolean;
begin
  Result := FMultiCtl.Redo(MultiHooks);
end;

function TEditorFile.MultiEditKey(const AEv: TKeyEvent): Boolean;
var
  LText: string;
begin
  Result := True;
  case AEv.Code of
    kcBackspace:
      begin
        MultiDelete(False);
        Exit;
      end;
    kcDelete:
      begin
        MultiDelete(True);
        Exit;
      end;
    kcEnter:
      begin
        MultiInsert(#10);
        Exit;
      end;
    kcTab:
      begin
        if (kmCtrl in AEv.Modifiers) or (kmAlt in AEv.Modifiers) then
          Exit(False);
        MultiInsert(#9);
        Exit;
      end;
  end;
  if AEv.Code <> kcChar then
    Exit(False);
  if kmAlt in AEv.Modifiers then
    Exit(False);
  if kmCtrl in AEv.Modifiers then
  begin
    if kmShift in AEv.Modifiers then
    begin
      if CtrlLetterIs(AEv.Ch, 'z') then
      begin
        MultiRedo;
        Exit;
      end;
      Exit(False);
    end;
    if CtrlLetterIs(AEv.Ch, 'z') then
    begin
      MultiUndo;
      Exit;
    end;
    if CtrlLetterIs(AEv.Ch, 'y') then
    begin
      MultiRedo;
      Exit;
    end;
    if CtrlLetterIs(AEv.Ch, 'x') then
    begin
      MultiCut;
      Exit;
    end;
    Exit(False);
  end;
  LText := UTF8EncodeToStr(AEv.Ch);
  if LText = '' then
    Exit(False);
  MultiInsert(LText);
end;

function TEditorFile.MultiNavKey(const AEv: TKeyEvent): Boolean;
begin
  case AEv.Code of
    kcLeft, kcRight, kcUp, kcDown, kcHome, kcEnd, kcPageUp, kcPageDown,
    kcInsert:
      Exit(True);
  end;
  if AEv.Code = kcChar then
    if (kmCtrl in AEv.Modifiers) or (kmAlt in AEv.Modifiers) then
      Exit(not ((not (kmShift in AEv.Modifiers)) and
        (CtrlLetterIs(AEv.Ch, 's') or CtrlLetterIs(AEv.Ch, 'e'))));
  Result := False;
end;

function TEditorFile.KeyOp(const AEv: TKeyEvent): TEditorKeyOp;
var
  LPage: Integer;
  LCaret, LLineStart, LByte, LCol: Integer;
begin
  if not FOpen then
    Exit(ekoPass);                       { 无编辑面在场：不吞键，会话自决 }
  { T5.2 z 前缀（za/zc/zo/zR）与折叠态上下移动；键语义单源在
    editor.foldkeys，本层只落光标/视图缓存。 }
  if EditorFoldKey(AEv, Fold, FEditor, FZPrefix) then
    Exit(ekoConsumed);
  if (Fold.Count > 0) and (FEditor <> nil) and
    (Fold.VisibleRowCount(FEditor.LineCount) < FEditor.LineCount) and
    ((AEv.Code = kcUp) or (AEv.Code = kcDown)) and
    (AEv.Modifiers = []) then
    if EditorFoldMoveVert(Fold, FEditor, AEv.Code = kcUp, LByte, LCol) then
    begin
      FEditor.MoveTo(LByte);
      FPagePinned := False;
      FWantCol := LCol;
      FWantCaret := -1;
      Exit(ekoConsumed);
    end;
{ T5.1 多光标层：Esc 先收拢；Ctrl+D / Ctrl+Alt+↑↓ 两种状态都可用；
    编辑键按选区集合批量执行；导航/命令键先收拢再走既有单光标路径。 }
  if MultiActive then
    if AEv.Code = kcEsc then
    begin
      MultiCollapse;
      Exit(ekoConsumed);
    end;
  if (AEv.Code = kcChar) and (kmCtrl in AEv.Modifiers) and
    (not (kmAlt in AEv.Modifiers)) and (not (kmShift in AEv.Modifiers)) and
    CtrlLetterIs(AEv.Ch, 'd') then
  begin
    MultiSelectNext;
    Exit(ekoConsumed);
  end;
  if ((AEv.Code = kcUp) or (AEv.Code = kcDown)) and
    (kmCtrl in AEv.Modifiers) and (kmAlt in AEv.Modifiers) then
  begin
    if AEv.Code = kcUp then
      MultiAddLineCaret(-1)
    else
      MultiAddLineCaret(1);
    Exit(ekoConsumed);
  end;
  if MultiActive then
  begin
    if MultiEditKey(AEv) then
      Exit(ekoConsumed);
    if MultiNavKey(AEv) then
      MultiCollapse;
  end;
  if AEv.Code = kcEsc then
  begin
    if Unsaved and not FCloseArmed then
    begin
      FCloseArmed := True;               { 首按：只 arm + 丢弃提示（零 effect） }
      FNote := kDiscardHintText;
      Exit(ekoConsumed);
    end;
    Exit(ekoClose);                      { 干净 ∨ 已 arm：会话回树页 }
  end;
  FCloseArmed := False;                  { 非 Esc 键解除臂（继续操作即撤确认） }
  FPagePinned := False;                  { 任意键解除滚轮驻留（页顶恢复跟随） }
  { E3-T6 显示态键（只读面同样放行：纯视图动作，不碰 buffer）：
    Alt+Z 切换软换行；Alt+Left/Right 水平滚动（wrap 关）；
    wrap 开时 Up/Down/PgUp/PgDn 按视觉行移动（Shift = 扩选）。 }
  if (AEv.Code = kcChar) and (kmAlt in AEv.Modifiers) and
    (not (kmCtrl in AEv.Modifiers)) and CtrlLetterIs(AEv.Ch, 'z') then
  begin
    ToggleWrap;
    Exit(ekoConsumed);
  end;
  if ((AEv.Code = kcLeft) or (AEv.Code = kcRight)) and
    (kmAlt in AEv.Modifiers) and (not (kmCtrl in AEv.Modifiers)) then
  begin
    if AEv.Code = kcLeft then
      ScrollColumns(-CODE888_TUI_EDITOR_HSCROLL_STEP, FWrapCols)
    else
      ScrollColumns(CODE888_TUI_EDITOR_HSCROLL_STEP, FWrapCols);
    Exit(ekoConsumed);
  end;
  if FWrap and (not (kmAlt in AEv.Modifiers)) and
    (not (kmCtrl in AEv.Modifiers)) then
  begin
    case AEv.Code of
      kcUp:
        begin
          VisualMove(-1, kmShift in AEv.Modifiers);
          Exit(ekoConsumed);
        end;
      kcDown:
        begin
          VisualMove(1, kmShift in AEv.Modifiers);
          Exit(ekoConsumed);
        end;
      kcPageUp, kcPageDown:
        begin
          LPage := FVisRows - 1;
          if LPage < 1 then
            LPage := 1;
          if AEv.Code = kcPageUp then
            VisualMove(-LPage, kmShift in AEv.Modifiers)
          else
            VisualMove(LPage, kmShift in AEv.Modifiers);
          Exit(ekoConsumed);
        end;
    else
      begin end;
    end;
  end;
  { E5-T3 文档级移动：Ctrl+Home/End（Shift = 从当前锚扩选到文首/文末）。
    core 的 Home/End 只认行端（Ctrl 修饰被忽略），故在委派前拦截；只读面
    同样放行（纯浏览/选区动作，不碰 buffer）。 }
  if ((AEv.Code = kcHome) or (AEv.Code = kcEnd)) and
    (kmCtrl in AEv.Modifiers) and (not (kmAlt in AEv.Modifiers)) then
  begin
    FPagePinned := False;
    FWantCol := -1;
    FWantCaret := -1;
    if kmShift in AEv.Modifiers then
    begin
      if AEv.Code = kcHome then
        SelectToByte(SelAnchorByte, 0)
      else
        SelectToByte(SelAnchorByte, Integer(FEditor.ByteLen));
    end
    else if AEv.Code = kcHome then
      FEditor.MoveTo(0)
    else
      FEditor.MoveTo(Integer(FEditor.ByteLen));
    Exit(ekoConsumed);
  end;
  FWantCol := -1;                        { 非垂直视觉移动：解除期望列 }
  FWantCaret := -1;
  { E3-T6 只读降级：只放行浏览/选区/复制键；编辑/保存/撤销/行命令一律
    fail-closed 并落统一行文（不静默吞键，也不落 buffer）。 }
  if FReadOnly then
  begin
    case AEv.Code of
      kcLeft, kcRight, kcUp, kcDown, kcHome, kcEnd, kcPageUp, kcPageDown:
        if kmAlt in AEv.Modifiers then
          FNote := EditorReadOnlyEditNote   { Alt+方向/Home/End = 行命令位 }
        else
          FEditor.HandleKey(AEv);           { 移动/选区扩展：只读可用 }
      kcChar:
        if kmCtrl in AEv.Modifiers then
        begin
          if CtrlLetterIs(AEv.Ch, 'a') or CtrlLetterIs(AEv.Ch, 'c') then
            FEditor.HandleKey(AEv)          { 全选/复制：纯读委派 }
          else
            FNote := EditorReadOnlyEditNote;
        end
        else if not (kmAlt in AEv.Modifiers) then
          FNote := EditorReadOnlyEditNote;  { 可打印字符：拒写 }
    else
      FNote := EditorReadOnlyEditNote;       { Enter/Tab/Backspace/Delete 等 }
    end;
    Exit(ekoConsumed);
  end;
  { E3-T5 行命令组先于通用键路：命中即单撤销步完成并吞键。 }
  case EditorCommandOfEx(AEv, FKeyTable) of
    edcDuplicateLine:
      begin
        DuplicateLine;
        Exit(ekoConsumed);
      end;
    edcMoveLineUp:
      begin
        MoveLineUp;
        Exit(ekoConsumed);
      end;
    edcMoveLineDown:
      begin
        MoveLineDown;
        Exit(ekoConsumed);
      end;
    edcDeleteLine:
      begin
        DeleteLine;
        Exit(ekoConsumed);
      end;
    edcDeleteToLineEnd:
      begin
        DeleteToLineEnd;
        Exit(ekoConsumed);
      end;
    edcJoinLine:
      begin
        JoinWithNext;
        Exit(ekoConsumed);
      end;
    edcToggleCase:
      begin
        ToggleCaseSelection;
        Exit(ekoConsumed);
      end;
    edcToggleComment:
      begin
        ToggleComment;
        Exit(ekoConsumed);
      end;
  else
    begin end;
  end;
  case AEv.Code of
    kcChar:
      if kmCtrl in AEv.Modifiers then
      begin
        { R882 T0.5：Shift 参与判定。Ctrl+Shift+Z 显式重做（core 也认
          Shift，但这里把键表语义钉在 app 侧，避免「忽略 Shift 当 undo」的
          漂移）；Ctrl+W 删前一词、Ctrl+U 删到行首，均单撤销步。 }
        if (kmShift in AEv.Modifiers) and CtrlLetterIs(AEv.Ch, 'z') then
        begin
          FEditor.Redo;
          NoteEdited;
          Exit(ekoConsumed);
        end;
        if (not (kmShift in AEv.Modifiers)) and CtrlLetterIs(AEv.Ch, 'w') then
        begin
          FEditor.DeleteWordBackward;
          NoteEdited;
          Exit(ekoConsumed);
        end;
        if (not (kmShift in AEv.Modifiers)) and CtrlLetterIs(AEv.Ch, 'u') then
        begin
          LCaret := FEditor.CaretByte;
          LLineStart := LineStartByte(RowOfByte(LCaret));
          if LCaret > LLineStart then
            EditRange(LLineStart, LCaret, '', LLineStart);
          Exit(ekoConsumed);
        end;
        { Ctrl+S / Ctrl+E 先于 buffer 拦截（E1.5 两 effect）；其余 Ctrl+字母只认
          core 认领的 A/C/X/V/Z/Y/D，未认领的一律不委派（core 会把字母
          InsertChar 进 buffer，E1.6） }
        if CtrlLetterIs(AEv.Ch, 's') then
          Exit(ekoNeedSave)
        else if CtrlLetterIs(AEv.Ch, 'e') then
          Exit(ekoNeedExternal)
        else if CtrlLetterIs(AEv.Ch, 'a') or CtrlLetterIs(AEv.Ch, 'c') then
          FEditor.HandleKey(AEv)         { 全选/复制：纯读委派，不置脏 }
        else if CtrlLetterIs(AEv.Ch, 'x') or CtrlLetterIs(AEv.Ch, 'v') or
          CtrlLetterIs(AEv.Ch, 'z') or CtrlLetterIs(AEv.Ch, 'y') or
          CtrlLetterIs(AEv.Ch, 'd') then
          DelegateEdit(AEv);             { 剪/贴/撤/重/删行：委派 + 变更落账 }
      end
      else if not (kmAlt in AEv.Modifiers) then
      begin
        { E6-A：触发字符先走配对决策；非触发字符不付出行前缀拷贝成本。 }
        if (AEv.Ch <= 127) and EditorPairTrigger(AnsiChar(AEv.Ch)) and
          AutoPairAtCaret(AEv.Ch) then
          { consumed }
        else
          DelegateEdit(AEv);             { 可打印字符（无 Ctrl/Alt）委派 }
      end
      else
        begin end;                       { Alt+字符：不委派（吞键） }
    kcEnter:
      EnterWithIndent;                   { 继承前导 + 块增量，单撤销步 }
    kcTab:
      if (kmCtrl in AEv.Modifiers) or (kmAlt in AEv.Modifiers) then
        begin end                        { 修饰组合不插空白：吞键 }
      else if kmShift in AEv.Modifiers then
        OutdentLine                      { Shift+Tab 与 kcBackTab 同义 }
      else
        InsertTab;
    kcBackTab:
      OutdentLine;
    kcBackspace:
      if (kmCtrl in AEv.Modifiers) or (kmAlt in AEv.Modifiers) then
        DelegateEdit(AEv)                { 词删/修饰语义保持 core 原路 }
      else if BackspacePairAtCaret then
        { consumed }                     { E6-A 空对一次删两字节 }
      else
        DelegateEdit(AEv);
    kcDelete:
      DelegateEdit(AEv);                 { 删除键委派 core 键路由 }
    kcLeft, kcRight, kcUp, kcDown, kcHome, kcEnd, kcPageUp, kcPageDown:
      FEditor.HandleKey(AEv);            { 移动/选区/词移：不改内容 }
  else
    begin end;                           { kcInsert/kcF 等：吞键不委派 }
  end;
  Result := ekoConsumed;                 { 编辑页吃掉其余键（含 Alt+PgUp/Dn 切页） }
end;

procedure TEditorFile.SetHighlightMaxLines(AValue: Integer);
begin
  if AValue < 0 then
    AValue := 0;
  FHighlightMaxLines := AValue;
end;

procedure TEditorFile.SetKeyTable(ATable: TEditorKeyTable);
begin
  FKeyTable := ATable;
end;

function TEditorFile.KeyTable: TEditorKeyTable;
begin
  Result := FKeyTable;
end;

function EditorCommandOf(const AEv: TKeyEvent): TEditorCommand;
begin
  Result := code888.tui.editor.command.EditorCommandOf(AEv);
end;

function EditorCommandOfEx(const AEv: TKeyEvent;
  ATable: TEditorKeyTable): TEditorCommand;
begin
  Result := code888.tui.editor.command.EditorCommandOfEx(AEv, ATable);
end;

function EditorToggleCaseText(const AText: string): string;
begin
  Result := code888.tui.editor.command.EditorToggleCaseText(AText);
end;

function EditorOpenVerdictOf(AStatus: TuiFileReadStatus; AByteLen, ACap: Int64;
  AHasNul, AValidUtf8: Boolean): TEditorOpenVerdict;
begin
  Result := code888.tui.editor.document.EditorOpenVerdictOf(AStatus, AByteLen,
    ACap, AHasNul, AValidUtf8);
end;

function EditorTextNormalize(const AText: string; out AOut: string): Boolean;
begin
  Result := code888.tui.editor.document.EditorTextNormalize(AText, AOut);
end;

function EditorHeaderText(const APath: string; const AMark: string;
  ACursorRow, ALineCount, AWidth: Integer; const AExtNote: string;
  AColFrom, AColTo: Integer): string;
begin
  Result := code888.tui.editor.view.EditorHeaderText(APath, AMark, ACursorRow,
    ALineCount, AWidth, AExtNote, AColFrom, AColTo);
end;

function EditorPageTop(ACursorRow, ATopRow, AVisibleRows: Integer): Integer;
begin
  Result := code888.tui.editor.view.EditorPageTop(ACursorRow, ATopRow,
    AVisibleRows);
end;

function IndentKindOfLang(ALang: TLangId): TEditorIndentKind;
begin
  Result := code888.tui.editor.command.IndentKindOfLang(ALang);
end;

function EditorPairTrigger(ACh: AnsiChar): Boolean;
begin
  Result := code888.tui.editor.pair.EditorPairTrigger(ACh);
end;

function EditorAutoPairPlan(ACh: AnsiChar; const ASelected: string;
  AInLiteral: Boolean; ANext: AnsiChar): TEditorPairPlan;
begin
  Result := code888.tui.editor.pair.EditorAutoPairPlan(ACh, ASelected,
    AInLiteral, ANext);
end;

function EditorBackspacePair(ALeft, ARight: AnsiChar): Boolean;
begin
  Result := code888.tui.editor.pair.EditorBackspacePair(ALeft, ARight);
end;

function EditorLineInLiteral(const ALinePrefix: string): Boolean;
begin
  Result := code888.tui.editor.pair.EditorLineInLiteral(ALinePrefix);
end;

end.
