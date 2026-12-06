unit code888.tui.editor.decor;

{**
 * editor.decor — 行装饰面：变更标记、括号匹配缓存、查找/替换/跳转状态。
 *
 * 纯消费层：内容与撤销语义仍归下层（buffer/command）；本层只持派生状态，
 * 内容改动经基类 `NoteEdited` 统一入口回灌（`ChangedApplySpan`），
 * 基线重置（打开/保存成功/只读外编）经 `OnBaselineReset` 清标记。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.tui.port,
  code888.tui.syntax,
  code888.tui.editor.document,
  code888.tui.editor.find,
  code888.tui.editor.command,
  code888.tui.editor.pair,
  code888.tui.editor.buffers,
  nextpas.core.text.buffer,
  nextpas.core.tui.widget.input_editor;

type
  { 行装饰面（继承链：document → wrap → view → command → mouse → pair → decor）。 }
  TEditorDecorBase = class(TEditorPairBase)
  protected
    FFindOn: Boolean;
    FFindQuery: string;
    FFindFlags: TEditorFindFlags;
    FFindHits: TEditorFindHits;
    FFindCur: Integer;
    FFindTruncated: Boolean;
    FFindSpanApplies: Int64;               { T2.6 编辑走 span 增量的次数 }
    FFindFullRefreshes: Int64;             { T2.6 全量 FindRefresh 的次数 }
    FChanged: array of Byte;
    FChangedLen: Integer;
    FBracketCaret: Integer;
    FBracketGen: Int64;
    FBracketValid: Boolean;
    FBracketOpenRow, FBracketOpenOfs: Integer;
    FBracketCloseRow, FBracketCloseOfs: Integer;

    procedure AfterOpen; override;
    procedure AfterClose; override;
    procedure AfterEdit(const ASpan: TEditorEditSpan); override;
    procedure OnBaselineReset; override;
    procedure AddMemoryBytes(var ABytes: Int64); override;

    procedure ChangedEnsure(ACount: Integer);
    procedure ChangedReset;
    procedure ChangedApplySpan(const ASpan: TEditorEditSpan);
    procedure BracketCacheReset;
    procedure FindRefresh(APreferOffset: Integer);
    procedure FindApplySpan(const ASpan: TEditorEditSpan);
  public
    { T5.3：每文件视图态（caret/anchor/top/seg/wrap/coloff/folds）搬入注册表。 }
    function CaptureViewState: TEditorBufferViewState;
    procedure ApplyViewState(const AState: TEditorBufferViewState);
    function Changed(ARow: Integer): Boolean;
    function BracketMatchAtCaret(out AOpenRow, AOpenOfs, ACloseRow,
      ACloseOfs: Integer): Boolean;

    function FindBegin(const AQuery: string; AWholeWord: Boolean): Integer;
    { T4.1：flags 装配版（正则/Unicode fold/显式大小写/整词）。旧 2 参
      签名保留（门测与既有调用零改），内部委托 EditorFindFlagsOf 同口径。 }
    function FindBeginEx(const AQuery: string;
      AFlags: TEditorFindFlags): Integer;
    function FindStep(ADelta: Integer): Boolean;
    function ReplaceCurrent(const AWithText: string): Boolean;
    function ReplaceAllOccurrences(const AWithText: string;
      out ATruncated: Boolean): Integer;
    function GotoLine(ALine: Integer): Boolean;
    procedure FindClose;
    function FindActive: Boolean;
    function FindQuery: string;
    function FindHitCount: Integer;
    function FindCursor: Integer;
    function FindHitPtr: PEditorFindHit;
    function FindHitTruncated: Boolean;
    { T2.6 诊断口：编辑后增量应用次数 / 全量刷新次数（find 开时编辑应只增前者）。 }
    procedure FindCacheStats(out ASpanApplies, AFullRefreshes: Int64);
  end;

implementation

function TEditorDecorBase.CaptureViewState: TEditorBufferViewState;
var
  LStart, LEnd: Integer;
begin
  Result := Default(TEditorBufferViewState);
  Result.CaretByte := FEditor.CaretByte;
  FEditor.SelectionSpan(LStart, LEnd);
  if LEnd > LStart then
    Result.AnchorByte := LStart
  else
    Result.AnchorByte := -1;
  Result.TopRow := FTopRow;
  Result.TopSeg := FTopSeg;
  Result.Wrap := FWrap;
  Result.ColOff := FColOff;
  Result.FoldRows := Fold.CollapsedStartRows;
end;

procedure TEditorDecorBase.ApplyViewState(const AState: TEditorBufferViewState);
begin
  if FWrap <> AState.Wrap then
    SetWrap(AState.Wrap);
  FColOff := AState.ColOff;
  FTopRow := AState.TopRow;
  FTopSeg := AState.TopSeg;
  FPagePinned := False;
  FWantCol := -1;
  FWantCaret := -1;
  FEditor.MoveTo(AState.CaretByte);
  if AState.AnchorByte >= 0 then
    SelectToByte(AState.AnchorByte, AState.CaretByte);
  Fold.RestoreCollapsed(AState.FoldRows);
  ClampTopVisual(FWrapCols);
end;

const
  { E3-T8 括号配对扫描上限（字节距离）：异常不配对的大文件不把渲染拖进
    反复 O(全文) 扫描（超限按不配处理，行为确定）。 }
  kEditorBracketScanMax = 262144;

  { 变更标记数组初始容量（行数再大也按几何增长，逐键不重分配）。 }
  kEditorChangedInitCap = 64;

{ E3-T8 括号族（纯字节面）：1=() 2=[] 3={}；0 = 非括号。
  AIsOpen 只在命中括号时有效。 }
function EditorBracketKind(ACh: AnsiChar; out AIsOpen: Boolean): Integer;
begin
  AIsOpen := True;
  case ACh of
    '(': Result := 1;
    ')': begin Result := 1; AIsOpen := False; end;
    '[': Result := 2;
    ']': begin Result := 2; AIsOpen := False; end;
    '{': Result := 3;
    '}': begin Result := 3; AIsOpen := False; end;
  else
    Result := 0;
  end;
end;

function EditorBracketChar(AKind: Integer; AOpen: Boolean): AnsiChar;
begin
  case AKind of
    1: if AOpen then Result := '(' else Result := ')';
    2: if AOpen then Result := '[' else Result := ']';
    3: if AOpen then Result := '{' else Result := '}';
  else
    Result := #0;
  end;
end;


procedure TEditorDecorBase.AfterOpen;
begin
  inherited AfterOpen;
  ChangedReset;
  BracketCacheReset;
end;

procedure TEditorDecorBase.AfterClose;
begin
  inherited AfterClose;
  FChangedLen := 0;
  System.SetLength(FChanged, 0);
  BracketCacheReset;
  FFindOn := False;
  FFindQuery := '';
  FFindFlags := [];
  FFindHits := nil;
  FFindCur := -1;
  FFindTruncated := False;
end;

procedure TEditorDecorBase.AfterEdit(const ASpan: TEditorEditSpan);
begin
  inherited AfterEdit(ASpan);
  ChangedApplySpan(ASpan);               { ⑤ 变更标记随跨度增量维护 }
  { ⑥ 查找命中随内容增量维护：只重扫编辑点附近窗口，其余命中平移/保留。 }
  if FFindOn then
    FindApplySpan(ASpan);
end;

procedure TEditorDecorBase.OnBaselineReset;
begin
  inherited OnBaselineReset;
  ChangedReset;
end;

procedure TEditorDecorBase.AddMemoryBytes(var ABytes: Int64);
begin
  inherited AddMemoryBytes(ABytes);
  Inc(ABytes, System.Length(FFindHits) * SizeOf(TEditorFindHit));
  Inc(ABytes, System.Length(FChanged) * SizeOf(Byte));
end;

procedure TEditorDecorBase.ChangedEnsure(ACount: Integer);
var
  LCap, LNew: Integer;
begin
  LCap := System.Length(FChanged);
  if LCap >= ACount then
    Exit;
  LNew := LCap;
  if LNew < kEditorChangedInitCap then
    LNew := kEditorChangedInitCap;
  while LNew < ACount do
    LNew := LNew * 2;
  System.SetLength(FChanged, LNew);
end;
procedure TEditorDecorBase.ChangedReset;
var
  LCount: Integer;
begin
  LCount := LineCount;
  ChangedEnsure(LCount);
  FChangedLen := LCount;
  if LCount > 0 then
    FillChar(FChanged[0], LCount, 0);
end;
procedure TEditorDecorBase.ChangedApplySpan(const ASpan: TEditorEditSpan);
var
  LDelta, LOldLen, LNewLen, LBase, LRemoved, LInserted: Integer;
  LCopyFrom, LCopyCount, LI: Integer;
begin
  LOldLen := FChangedLen;
  LDelta := ASpan.InsertedLines - ASpan.RemovedLines;
  LNewLen := LOldLen + LDelta;
  if LNewLen <> LineCount then
  begin
    ChangedReset;
    Exit;
  end;
  LBase := ASpan.Row;
  if LBase < 0 then
    LBase := 0;
  if LBase > LOldLen then
    LBase := LOldLen;
  LRemoved := ASpan.RemovedLines;
  LInserted := ASpan.InsertedLines;
  if LRemoved < 0 then
    LRemoved := 0;
  if LInserted < 0 then
    LInserted := 0;
  LCopyFrom := LBase + LRemoved;
  if LCopyFrom > LOldLen then
    LCopyFrom := LOldLen;
  LCopyCount := LOldLen - LCopyFrom;
  ChangedEnsure(LNewLen);
  { 尾段先落位（两个方向同一处），再写接合区间——反向 Move 会把源起点
    搬到 LBase，先标后搬会把纯删除的接合行标记覆盖回干净。 }
  if (LDelta <> 0) and (LCopyCount > 0) then
    System.Move(FChanged[LCopyFrom], FChanged[LCopyFrom + LDelta], LCopyCount);
  if LInserted > 0 then
  begin
    for LI := 0 to LInserted - 1 do
      if (LBase + LI >= 0) and (LBase + LI < LNewLen) then
        FChanged[LBase + LI] := 1;
  end
  else if (LBase >= 0) and (LBase < LNewLen) then
    FChanged[LBase] := 1;
  FChangedLen := LNewLen;
end;
function TEditorDecorBase.Changed(ARow: Integer): Boolean;
begin
  Result := (ARow >= 0) and (ARow < FChangedLen) and (FChanged[ARow] <> 0);
end;
procedure TEditorDecorBase.BracketCacheReset;
begin
  FBracketValid := False;
  FBracketCaret := -1;
  FBracketGen := -1;
  FBracketOpenRow := 0;
  FBracketOpenOfs := 0;
  FBracketCloseRow := 0;
  FBracketCloseOfs := 0;
end;
function TEditorDecorBase.BracketMatchAtCaret(out AOpenRow, AOpenOfs, ACloseRow,
  ACloseOfs: Integer): Boolean;
var
  LCaret, LGen, LLen, LPos, LStep, LDepth, LI, LFoundByte: Integer;
  LKind: Integer;
  LIsOpen, LFound: Boolean;
  LOpenCh, LCloseCh: AnsiChar;
  LByte: AnsiChar;
  LProbe: string;
  LView: TBufferLineView;
  LRow, LRel, LBodyLen, LDist: Integer;
  LP: PAnsiChar;

  { 同一深度规则供双向扫描复用（与旧字节面逐值语义一致）。 }
  procedure Consider(ACh: AnsiChar);
  begin
    if ACh = LOpenCh then
    begin
      if not LIsOpen then
      begin
        if LDepth = 0 then
          LFound := True
        else
          Dec(LDepth);
      end
      else
        Inc(LDepth);
    end
    else if ACh = LCloseCh then
    begin
      if LIsOpen then
      begin
        if LDepth = 0 then
          LFound := True
        else
          Dec(LDepth);
      end
      else
        Inc(LDepth);
    end;
  end;

begin
  AOpenRow := 0;
  AOpenOfs := 0;
  ACloseRow := 0;
  ACloseOfs := 0;
  Result := False;
  if (FEditor = nil) or (not FOpen) then
    Exit;
  LCaret := FEditor.CaretByte;
  LGen := FTokRevision;
  if (FBracketCaret = LCaret) and (FBracketGen = LGen) then
  begin
    if FBracketValid then
    begin
      AOpenRow := FBracketOpenRow;
      AOpenOfs := FBracketOpenOfs;
      ACloseRow := FBracketCloseRow;
      ACloseOfs := FBracketCloseOfs;
      Result := True;
    end;
    Exit;
  end;
  FBracketCaret := LCaret;
  FBracketGen := LGen;
  FBracketValid := False;
  LLen := Integer(FEditor.ByteLen);
  { caret 相邻字节：先右后左（光标停在左括号之后即视为该括号配对）。 }
  LPos := -1;
  LKind := 0;
  LIsOpen := True;
  if (LCaret >= 0) and (LCaret < LLen) then
  begin
    LProbe := FEditor.TextSlice(LCaret, 1);
    if LProbe <> '' then
    begin
      LKind := EditorBracketKind(LProbe[1], LIsOpen);
      if LKind <> 0 then
        LPos := LCaret;
    end;
  end;
  if (LPos < 0) and (LCaret > 0) and (LCaret <= LLen) then
  begin
    LProbe := FEditor.TextSlice(LCaret - 1, 1);
    if LProbe <> '' then
    begin
      LKind := EditorBracketKind(LProbe[1], LIsOpen);
      if LKind <> 0 then
        LPos := LCaret - 1;
    end;
  end;
  if LPos < 0 then
    Exit;                                { 相邻字节无括号：不配（缓存已置） }
  LOpenCh := EditorBracketChar(LKind, True);
  LCloseCh := EditorBracketChar(LKind, False);
  if LIsOpen then
    LStep := 1
  else
    LStep := -1;
  LDepth := 0;
  LFound := False;
  LFoundByte := -1;
  LDist := 0;
  LRow := FEditor.LineOfByte(LPos);
  LRel := LPos - Integer(FEditor.LineStart(LRow));
  if LStep > 0 then
  begin
    LI := LRel + 1;
    while (LRow < FEditor.LineCount) and (not LFound) do
    begin
      LView := FEditor.LineView(LRow);
      LBodyLen := Integer(LView.Text.Len);
      LP := LView.Text.Data;
      while LI < LBodyLen do
      begin
        Inc(LDist);
        if LDist > kEditorBracketScanMax then
          Break;
        LByte := LP[LI];
        Consider(LByte);
        if LFound then
        begin
          LFoundByte := Integer(FEditor.LineStart(LRow)) + LI;
          Break;
        end;
        Inc(LI);
      end;
      if LFound or (LDist > kEditorBracketScanMax) then
        Break;
      Inc(LRow);
      if LRow >= FEditor.LineCount then
        Break;
      Inc(LDist);                        { 行间 LF：旧字节面同样计入距离 }
      if LDist > kEditorBracketScanMax then
        Break;
      LI := 0;
    end;
  end
  else
  begin
    LI := LRel - 1;
    while (LRow >= 0) and (not LFound) do
    begin
      LView := FEditor.LineView(LRow);
      LBodyLen := Integer(LView.Text.Len);
      LP := LView.Text.Data;
      while LI >= 0 do
      begin
        Inc(LDist);
        if LDist > kEditorBracketScanMax then
          Break;
        LByte := LP[LI];
        Consider(LByte);
        if LFound then
        begin
          LFoundByte := Integer(FEditor.LineStart(LRow)) + LI;
          Break;
        end;
        Dec(LI);
      end;
      if LFound or (LDist > kEditorBracketScanMax) then
        Break;
      Dec(LRow);
      if LRow < 0 then
        Break;
      Inc(LDist);                        { 行间 LF：旧字节面同样计入距离 }
      if LDist > kEditorBracketScanMax then
        Break;
      LView := FEditor.LineView(LRow);
      LI := Integer(LView.Text.Len) - 1;
    end;
  end;
  if not LFound then
    Exit;
  if LIsOpen then
  begin
    FBracketOpenRow := FEditor.LineOfByte(LPos);
    FBracketCloseRow := FEditor.LineOfByte(LFoundByte);
  end
  else
  begin
    FBracketOpenRow := FEditor.LineOfByte(LFoundByte);
    FBracketCloseRow := FEditor.LineOfByte(LPos);
  end;
  FBracketOpenOfs := Integer(FEditor.LineStart(FBracketOpenRow));
  FBracketCloseOfs := Integer(FEditor.LineStart(FBracketCloseRow));
  if LIsOpen then
  begin
    FBracketOpenOfs := LPos - FBracketOpenOfs;
    FBracketCloseOfs := LFoundByte - FBracketCloseOfs;
  end
  else
  begin
    FBracketOpenOfs := LFoundByte - FBracketOpenOfs;
    FBracketCloseOfs := LPos - FBracketCloseOfs;
  end;
  FBracketValid := True;
  AOpenRow := FBracketOpenRow;
  AOpenOfs := FBracketOpenOfs;
  ACloseRow := FBracketCloseRow;
  ACloseOfs := FBracketCloseOfs;
  Result := True;
end;
procedure TEditorDecorBase.FindRefresh(APreferOffset: Integer);
var
  LN: Integer;
  LText: string;
begin
  Inc(FFindFullRefreshes);
  FFindHits := nil;
  FFindCur := -1;
  if FEditor = nil then
    Exit;
  { 查找是命令级路径：一次所有权快照喂匹配器（逐键打字不经过这里，除非
    查找栏开着且正在编辑；T2.6 再换增量索引）。 }
  LText := FEditor.Content;
  FFindHits := EditorFindAllEx(LText, FFindQuery, FFindFlags, FFindTruncated);
  LN := System.Length(FFindHits);
  if LN = 0 then
    FFindCur := -1
  else
  begin
    FFindCur := EditorFindFirstIntersect(FFindHits, APreferOffset);
    if FFindCur >= LN then
      FFindCur := 0;                     { 越过末命中 → 环绕回首命中 }
  end;
end;

procedure TEditorDecorBase.FindApplySpan(const ASpan: TEditorEditSpan);
var
  LStart, LRemoved, LInserted, LQueryLen, LWinStart, LWinEnd, LN: Integer;
  LWin: string;
  LNewHits: TEditorFindHits;
  LTruncated: Boolean;
begin
  if (FEditor = nil) or (not FFindOn) then
    Exit;
  { T4.1：regex / Unicode fold 命中长度可变，EditorFindApplySpan 的固定
    |AQuery| 窗口不再成立 → fail-closed 回退全量 FindRefresh（与截断/空查询
    同一臂），绝不交付损坏的命中集。 }
  if FFindTruncated or (FFindQuery = '') or
     (effRegex in FFindFlags) or (effUnicodeFold in FFindFlags) then
  begin
    FindRefresh(FEditor.CaretByte);
    Exit;
  end;
  LStart := Integer(ASpan.Offset);
  if LStart < 0 then
    LStart := 0
  else if Int64(LStart) > FEditor.ByteLen then
    LStart := Integer(FEditor.ByteLen);
  LRemoved := Integer(ASpan.Removed);
  if LRemoved < 0 then
    LRemoved := 0;
  LInserted := Integer(ASpan.Inserted);
  if LInserted < 0 then
    LInserted := 0;
  LQueryLen := System.Length(FFindQuery);
  { 匹配切片：重扫窗口 [edit-Q, edit_end+Q] 两侧再各留 Q+1 字节上下文，
    保证整词边界判定不把切片端点当文首/文末。 }
  LWinStart := LStart - (2 * LQueryLen) - 1;
  if LWinStart < 0 then
    LWinStart := 0;
  LWinEnd := LStart + LInserted + (2 * LQueryLen) + 1;
  if Int64(LWinEnd) > FEditor.ByteLen then
    LWinEnd := Integer(FEditor.ByteLen);
  if LWinEnd < LWinStart then
    LWinEnd := LWinStart;
  LWin := FEditor.TextSlice(LWinStart, LWinEnd - LWinStart);
  if not EditorFindApplySpan(FFindHits, LWin, FFindQuery, FFindFlags,
    LWinStart, Integer(FEditor.ByteLen), LStart, LRemoved, LInserted,
    LNewHits, LTruncated) then
  begin
    FindRefresh(FEditor.CaretByte);
    Exit;
  end;
  FFindHits := LNewHits;
  FFindTruncated := LTruncated;
  Inc(FFindSpanApplies);
  LN := System.Length(FFindHits);
  if LN = 0 then
    FFindCur := -1
  else
  begin
    FFindCur := EditorFindFirstIntersect(FFindHits, FEditor.CaretByte);
    if FFindCur >= LN then
      FFindCur := 0;
  end;
end;

function TEditorDecorBase.FindBegin(const AQuery: string; AWholeWord: Boolean): Integer;
begin
  Result := FindBeginEx(AQuery, EditorFindFlagsOf(AQuery, AWholeWord));
end;

function TEditorDecorBase.FindBeginEx(const AQuery: string;
  AFlags: TEditorFindFlags): Integer;
var
  LPrefer: Integer;
begin
  FFindOn := True;
  FFindQuery := AQuery;
  FFindFlags := AFlags;
  LPrefer := 0;
  if FEditor <> nil then
    LPrefer := FEditor.CaretByte;
  FindRefresh(LPrefer);
  Result := System.Length(FFindHits);
end;
function TEditorDecorBase.FindStep(ADelta: Integer): Boolean;
var
  LN, LIdx: Integer;
begin
  Result := False;
  if (FEditor = nil) or (not FFindOn) then
    Exit;
  LN := System.Length(FFindHits);
  if LN = 0 then
    Exit;
  LIdx := FFindCur;
  if LIdx < 0 then
  begin
    if ADelta < 0 then
      LIdx := LN - 1
    else
      LIdx := 0;
  end
  else
  begin
    LIdx := LIdx + ADelta;
    if LIdx < 0 then
      LIdx := LN - 1
    else if LIdx >= LN then
      LIdx := 0;
  end;
  FFindCur := LIdx;
  { 只动光标（清选区、不进撤销栈；core MoveTo 契约）。关注点落在命中起点，
    渲染层按命中集反色当前命中。 }
  FEditor.MoveTo(FFindHits[LIdx].Start);
  Result := True;
end;
function TEditorDecorBase.ReplaceCurrent(const AWithText: string): Boolean;
var
  LHit: TEditorFindHit;
  LNew, LContent: string;
  LLen, LWithLen, LNewCaret: Integer;
begin
  Result := False;
  if (FEditor = nil) or (not FFindOn) or (FFindCur < 0) or
    (FFindCur >= System.Length(FFindHits)) then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;
    Exit;
  end;
  LHit := FFindHits[FFindCur];
  LContent := FEditor.Content;
  LLen := System.Length(LContent);
  { 防御：命中区间越界（外部写回/陈旧缓存）→ 按现文重算并放弃本次替换。 }
  if (LHit.Start < 0) or (LHit.Len <= 0) or (LHit.Start + LHit.Len > LLen) then
  begin
    FindRefresh(FEditor.CaretByte);
    Exit;
  end;
  LWithLen := System.Length(AWithText);
  System.SetLength(LNew, LLen - LHit.Len + LWithLen);
  if LHit.Start > 0 then
    System.Move(LContent[1], LNew[1], LHit.Start);
  if LWithLen > 0 then
    System.Move(AWithText[1], LNew[LHit.Start + 1], LWithLen);
  if LHit.Start + LHit.Len < LLen then
    System.Move(LContent[LHit.Start + LHit.Len + 1],
      LNew[LHit.Start + LWithLen + 1], LLen - LHit.Start - LHit.Len);
  LNewCaret := LHit.Start + LWithLen;
  { 单撤销步：整文替换漏斗（core 一次快照）；命中集由 NoteEdited ⑤ 按新文重算。 }
  FEditor.ReplaceContent(LNew, LNewCaret);
  FCloseArmed := False;
  NoteEdited;
  Result := True;
end;
function TEditorDecorBase.ReplaceAllOccurrences(const AWithText: string;
  out ATruncated: Boolean): Integer;
var
  LNew, LContent: string;
begin
  Result := 0;
  ATruncated := FFindTruncated;
  if ATruncated then
    Exit;
  if (FEditor = nil) or (not FFindOn) then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;
    Exit;
  end;
  { 命中集是当前 buffer 的命中（查找态不变量：FindBegin/NoteEdited 同步刷新）→
    直接按命中成文，不再重跑匹配器（W4 性能：批量替换 = 一次成文 +
    一次 ReplaceContent = 单撤销步，无逐命中重算）。 }
  if System.Length(FFindHits) = 0 then
    Exit;
  Result := System.Length(FFindHits);
  LContent := FEditor.Content;
  LNew := EditorReplaceHits(LContent, AWithText, FFindHits);
  FEditor.ReplaceContent(LNew, 0);
  FCloseArmed := False;
  NoteEdited;
end;
function TEditorDecorBase.GotoLine(ALine: Integer): Boolean;
var
  LCount: Integer;
begin
  Result := False;
  if FEditor = nil then
    Exit;
  LCount := FEditor.LineCount;
  if LCount <= 0 then
    Exit;
  if ALine < 1 then
    ALine := 1
  else if ALine > LCount then
    ALine := LCount;
  FEditor.MoveTo(Integer(FEditor.LineStart(ALine - 1)));
  Result := True;
end;
procedure TEditorDecorBase.FindClose;
begin
  FFindOn := False;
  FFindQuery := '';
  FFindFlags := [];
  FFindHits := nil;
  FFindCur := -1;
  FFindTruncated := False;
end;
function TEditorDecorBase.FindActive: Boolean;
begin
  Result := FFindOn;
end;
function TEditorDecorBase.FindQuery: string;
begin
  Result := FFindQuery;
end;
function TEditorDecorBase.FindHitCount: Integer;
begin
  Result := System.Length(FFindHits);
end;
function TEditorDecorBase.FindCursor: Integer;
begin
  Result := FFindCur;
end;
function TEditorDecorBase.FindHitPtr: PEditorFindHit;
begin
  if System.Length(FFindHits) = 0 then
    Result := nil
  else
    Result := @FFindHits[0];
end;
function TEditorDecorBase.FindHitTruncated: Boolean;
begin
  Result := FFindTruncated;
end;

procedure TEditorDecorBase.FindCacheStats(out ASpanApplies,
  AFullRefreshes: Int64);
begin
  ASpanApplies := FFindSpanApplies;
  AFullRefreshes := FFindFullRefreshes;
end;
end.
