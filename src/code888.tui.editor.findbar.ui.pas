unit code888.tui.editor.findbar.ui;

{**
 * T3.2 — 查找/替换/跳转栏控制器（状态所有权从 `session.editor` 下沉）。
 *
 * `TFindBarModel`（纯模型，T4.1）拥有栏型/字段/历史/标志；本单元持有
 * 模型实例 + 栏 note + 最近帧净宽，并把「模型键结果 → 编辑面副作用」
 * 的编排收在一处：打开/关闭/重搜/提交/全部替换/粘贴/鼠标命中。
 *
 * 页面只留门面转发（公共 API 不变）与跨子系统副作用（系统剪贴板读写、
 * 关闭补全弹层），因此 `session.editor` 少一组字段/方法，模型仍是唯一
 * 状态源。零 IO、零第二套行编辑/查找算法。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.tui.event,
  code888.tui.editor,
  code888.tui.editor.findbar,
  code888.tui.editor.find;

const
  kEditorBarNoHit = '无命中';
  kEditorBarNoClipText = '剪贴板无文本 · 系统读取不可用';
  kEditorBarBadLine = '行号无效';
  kEditorBarTooManyHits = '命中达上限，请缩小范围';

type
  { 页面当前活动编辑面（缓冲切换后自动取新指针）。 }
  TEditorFindBarEditorFn = function: TEditorFile of object;
  { 栏打开时页面收掉补全弹层（栏与弹层互斥）。 }
  TEditorFindBarNotify = procedure of object;

  TEditorFindBarCtl = class
  private
    FEditorFn: TEditorFindBarEditorFn;
    FOnOpen: TEditorFindBarNotify;
    FModel: TFindBarModel;
    FBarNote: string;
    FWidth: Integer;
    function Ed: TEditorFile;
    procedure ResearchFind;
    procedure BarChanged(AResearch: Boolean);
    procedure BarCommit;
    procedure BarReplaceAll;
  public
    constructor Create(AEditor: TEditorFindBarEditorFn;
      AOnOpen: TEditorFindBarNotify);
    procedure Reset;
    procedure Open(AKind: TEditorBarKind);
    procedure Close(AClearFind: Boolean);
    function Kind: TEditorBarKind;
    function Field: Integer;
    function Text: string;
    function Shortcut(const AEv: TKeyEvent): Boolean;
    { 栏开时键路；AWantPaste/AWantCopy 交页面做系统剪贴板 IO。 }
    function Key(const AEv: TKeyEvent; out AWantPaste,
      AWantCopy: Boolean): Boolean;
    procedure PasteText(const AText: string);
    procedure SetNote(const AText: string);
    function SelectedText: string;
    function Mouse(ARelX, AWidth, ANowMs: Integer;
      AKind: TMouseEventKind): Boolean;
    procedure SetWidth(AWidth: Integer);
    function Width: Integer;
  end;

implementation

uses
  nextpas.core.text.conv;

constructor TEditorFindBarCtl.Create(AEditor: TEditorFindBarEditorFn;
  AOnOpen: TEditorFindBarNotify);
begin
  inherited Create;
  FEditorFn := AEditor;
  FOnOpen := AOnOpen;
  FModel.Init;
  FBarNote := '';
  FWidth := 0;
end;

function TEditorFindBarCtl.Ed: TEditorFile;
begin
  if FEditorFn = nil then
    Result := nil
  else
    Result := FEditorFn();
end;

procedure TEditorFindBarCtl.Reset;
begin
  FModel.Init;
  FBarNote := '';
  FWidth := 0;
end;

function TEditorFindBarCtl.Kind: TEditorBarKind;
begin
  Result := FModel.Kind;
end;

function TEditorFindBarCtl.Field: Integer;
begin
  Result := FModel.Field;
end;

procedure TEditorFindBarCtl.SetWidth(AWidth: Integer);
begin
  FWidth := AWidth;
end;

function TEditorFindBarCtl.Width: Integer;
begin
  Result := FWidth;
end;

function TEditorFindBarCtl.Text: string;
var
  LS: TEditorFindBarState;
  LEd: TEditorFile;
begin
  if FModel.NoteText <> '' then
    Exit(FModel.NoteText);
  if FBarNote <> '' then
    Exit(FBarNote);
  if FModel.Kind = ebkGoto then
    Exit('▸:' + FModel.GotoText);
  if FModel.Kind = ebkNone then
    Exit('');
  LEd := Ed;
  LS := Default(TEditorFindBarState);
  LS.Query := FModel.QueryText;
  LS.Replace := FModel.ReplaceText;
  if LEd <> nil then
  begin
    LS.Hits := LEd.FindHitCount;
    LS.Cur := LEd.FindCursor;
    LS.Truncated := LEd.FindHitTruncated;
  end;
  LS.Field := FModel.Field;
  LS.ReplaceMode := FModel.Kind = ebkReplace;
  LS.WholeWord := FModel.WholeWord;
  LS.Regex := FModel.Regex;
  LS.ExplicitCase := FModel.ExplicitCase;
  LS.UnicodeFold := FModel.UnicodeFold;
  LS.Width := FWidth;
  Result := EditorFindBarText(LS);
end;

procedure TEditorFindBarCtl.Open(AKind: TEditorBarKind);
var
  LEd: TEditorFile;
  LSel, LPre: string;
begin
  if FOnOpen <> nil then
    FOnOpen();
  FBarNote := '';
  LEd := Ed;
  LPre := '';
  if LEd <> nil then
  begin
    LPre := LEd.FindQuery;
    if (AKind <> ebkGoto) and (LPre = '') and (LEd.Editor <> nil) and
      LEd.Editor.HasSelection then
    begin
      LSel := LEd.Editor.SelectedText;
      if (LSel <> '') and (System.Pos(#10, LSel) = 0) then
        LPre := LSel;
    end;
  end;
  FModel.Open(AKind, LPre);
  if AKind <> ebkGoto then
    ResearchFind;
end;

procedure TEditorFindBarCtl.Close(AClearFind: Boolean);
var
  LEd: TEditorFile;
begin
  LEd := Ed;
  if AClearFind and (LEd <> nil) then
    LEd.FindClose;
  FModel.Close;
  FBarNote := '';
end;

procedure TEditorFindBarCtl.ResearchFind;
var
  LEd: TEditorFile;
  LFlags: TEditorFindFlags;
  LErr: string;
begin
  LEd := Ed;
  if LEd = nil then
    Exit;
  LFlags := EditorFindFlagsOfEx(FModel.QueryText, FModel.WholeWord,
    FModel.Regex, FModel.UnicodeFold, FModel.ExplicitCase);
  if not EditorFindTryCompile(FModel.QueryText, LFlags, LErr) then
  begin
    LEd.FindClose;
    FModel.SetNote('非法正则：' + LErr);
    Exit;
  end;
  FModel.ClearNote;
  LEd.FindBeginEx(FModel.QueryText, LFlags);
end;

procedure TEditorFindBarCtl.BarChanged(AResearch: Boolean);
begin
  FBarNote := '';
  if AResearch and (FModel.Kind <> ebkGoto) then
    ResearchFind;
end;

procedure TEditorFindBarCtl.BarCommit;
var
  LEd: TEditorFile;
  LLine: Integer;
begin
  LEd := Ed;
  if LEd = nil then
    Exit;
  case FModel.Kind of
    ebkFind:
      begin
        if FModel.QueryText = '' then
          LEd.FindClose
        else
          LEd.FindStep(0);               { 光标落到当前命中 }
        FModel.Close;                    { 命中保留：F3 / Ctrl+N/P 继续循环 }
      end;
    ebkReplace:
      if not LEd.ReplaceCurrent(FModel.ReplaceText) then
        FBarNote := kEditorBarNoHit;
    ebkGoto:
      if not EditorJumpLineOf(FModel.GotoText, LLine) then
        FBarNote := kEditorBarBadLine
      else
      begin
        LEd.GotoLine(LLine);
        FModel.Close;
      end;
  else
    begin end;
  end;
end;

procedure TEditorFindBarCtl.BarReplaceAll;
var
  LEd: TEditorFile;
  LN: Integer;
  LTruncated: Boolean;
begin
  LEd := Ed;
  if LEd = nil then
    Exit;
  LN := LEd.ReplaceAllOccurrences(FModel.ReplaceText, LTruncated);
  if LTruncated then
    FBarNote := kEditorBarTooManyHits
  else if LN <= 0 then
    FBarNote := kEditorBarNoHit
  else
    FBarNote := IntToStr(LN) + ' 处已替换';
end;

function TEditorFindBarCtl.Shortcut(const AEv: TKeyEvent): Boolean;
begin
  Result := False;
  if (not (kmCtrl in AEv.Modifiers)) or (AEv.Code <> kcChar) then
    Exit;
  case AEv.Ch of
    Ord('f'), Ord('F'):
      begin
        Open(ebkFind);
        Result := True;
      end;
    Ord('h'), Ord('H'):
      begin
        Open(ebkReplace);
        Result := True;
      end;
    Ord('g'), Ord('G'):
      begin
        Open(ebkGoto);
        Result := True;
      end;
  else
    begin end;
  end;
end;

function TEditorFindBarCtl.Key(const AEv: TKeyEvent;
  out AWantPaste, AWantCopy: Boolean): Boolean;
var
  R: TFindBarKeyResult;
  LEd: TEditorFile;
begin
  AWantPaste := False;
  AWantCopy := False;
  Result := False;
  if FModel.Kind = ebkNone then
    Exit;
  Result := True;
  LEd := Ed;
  R := FModel.HandleKey(AEv);
  if R.UndoRedo then
  begin
    if LEd <> nil then
      LEd.KeyOp(AEv);
    BarChanged(False);
    Exit;
  end;
  if R.WantPaste then
  begin
    AWantPaste := True;
    Exit;
  end;
  if R.WantCopy then
  begin
    AWantCopy := True;
    Exit;
  end;
  if R.CloseBar then
  begin
    Close(True);
    Exit;
  end;
  if R.Commit then
  begin
    BarCommit;
    Exit;
  end;
  if R.ReplaceAll then
  begin
    BarReplaceAll;
    Exit;
  end;
  if R.Research then
    ResearchFind
  else if R.Changed then
    BarChanged(False);
end;

procedure TEditorFindBarCtl.PasteText(const AText: string);
var
  LText: string;
  LResearch: Boolean;
begin
  if (FModel.Kind = ebkNone) or (AText = '') then
    Exit;
  if FModel.Kind = ebkGoto then
    LText := AText
  else
    LText := EditorBarPasteSanitize(AText);
  if LText = '' then
    Exit;
  FModel.ApplyPaste(LText);
  FModel.ClearNote;
  LResearch := (FModel.Kind <> ebkGoto) and (FModel.Field = 0);
  BarChanged(LResearch);
end;

procedure TEditorFindBarCtl.SetNote(const AText: string);
begin
  FModel.SetNote(AText);
end;

function TEditorFindBarCtl.SelectedText: string;
begin
  Result := FModel.SelectedText;
end;

function TEditorFindBarCtl.Mouse(ARelX, AWidth, ANowMs: Integer;
  AKind: TMouseEventKind): Boolean;
begin
  Result := FModel.HandleMouse(ARelX, AWidth, ANowMs, AKind);
end;

end.
