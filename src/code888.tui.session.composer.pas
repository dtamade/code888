unit code888.tui.session.composer;

{**
 * 输入框渲染单源（session 瘦身：RenderComposer 整体下沉）。
 *
 * 光标反转 cell + 越界省略；工作台/裸行两态几何由调用方传入
 * （TRect 值语义零拷贝）；editor/主题/buffer 皆调用方实例，
 * 本单元只做纯编排，不持有会话状态。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.text.utf8,
  nextpas.core.tui.widget.input_editor,
  code888.tui.dirty,
  code888.tui.theme,
  code888.tui.layout;

type
  TSessionTheme = code888.tui.theme.TTuiTheme;


{ 输入框渲染（AEditorArea = 输入区；ACursorArea = 光标合法区；
  Ansi 明写双分支几何由调用方传入；脏行标记经 TuiMarkDirtyFull 全高度记账
  （T2 C1：cursor 行 ≥64 时旧 QWord 口漏标；core MarkRowDirty 私有，
  外部直写走本口 ASet 显式记账，与 IsRowDirty 同口径）。 }
procedure SessionComposerRender(AEditor: IInputEditor;
  ABuf: TBuffer; const AEditorArea, ACursorArea: TRect;
  const ATheme: TSessionTheme; var ASet: TTuiDirtySet);
{ 逐码点插入（多串直达；覆盖写调用方先 Clear；与 DispatchMsgToEditor/
  taSlashTab 旧内联循环逐字节一致）。 }
procedure SessionComposerInsertText(AEditor: IInputEditor; const AText: string);
{ 发送后同步（镜像空 → editor 同步清空；与 ApplyMsg taEnter/
  taSlashCommand 旧内联逐字节一致；静默清面板留调用方）。 }
procedure SessionComposerClearIfEmpty(AEditor: IInputEditor;
  const AInputText: string);
{ slash 回填（dispatch 只管镜像；editor 清空后回填 '/'+filter；
  与 ApplyMsg taSlashTab 旧内联逐字节一致；Sync 留调用方）。 }
procedure SessionComposerRefillSlash(AEditor: IInputEditor;
  const AFilter: string);
{ 退格一删（DeleteBackward 直达；Sync/补全刷新留调用方；
  与 DispatchMsgToEditor taBackspace 旧内联一致）。 }
procedure SessionComposerDeleteBackward(AEditor: IInputEditor);
{ 光标一移（ADir<0 左 else 右；Sync/补全刷新留调用方；
  与 DispatchMsgToEditor taComposerMove 旧内联一致）。 }
procedure SessionComposerMove(AEditor: IInputEditor; ADir: Integer);
{ 整文替换（单 undo：一次撤销回补全前；caret 在补全尾 = 文本尾；
  与 ApplyCompletionSelected/SetOptimizeResult 旧内联逐字节一致）。 }
procedure SessionComposerReplaceAll(AEditor: IInputEditor;
  const ANew: string);

implementation

procedure SessionComposerRender(AEditor: IInputEditor;
  ABuf: TBuffer; const AEditorArea, ACursorArea: TRect;
  const ATheme: TSessionTheme; var ASet: TTuiDirtySet);
var
  LCur: TPosition;
  LCell: TCell;
begin
  AEditor.Render(AEditorArea, ABuf);
  LCur := AEditor.CursorScreenPos(AEditorArea);
  if (LCur.X < ACursorArea.Right) and (LCur.Y < ACursorArea.Bottom) then
  begin
    if LCur.X < ABuf.Width then
    begin
      LCell := ABuf.CellAt(LCur.X, LCur.Y)^;
      LCell.Fg := ATheme.Text;
      LCell.Bg := ATheme.Primary;
      ABuf.CellAt(LCur.X, LCur.Y)^ := LCell;
      TuiMarkDirtyFull(ABuf, ASet, LCur.Y);
    end;
  end;
end;

procedure SessionComposerInsertText(AEditor: IInputEditor; const AText: string);
var
  LI: Integer;
begin
  LI := 0;
  while LI < UTF8Length(AText) do
  begin
    AEditor.InsertChar(UTF8CodePointAt(AText, LI));
    Inc(LI);
  end;
end;

procedure SessionComposerClearIfEmpty(AEditor: IInputEditor;
  const AInputText: string);
begin
  if AInputText = '' then
    AEditor.Clear;
end;

procedure SessionComposerRefillSlash(AEditor: IInputEditor;
  const AFilter: string);
begin
  AEditor.Clear;
  SessionComposerInsertText(AEditor, '/' + AFilter);
end;

procedure SessionComposerDeleteBackward(AEditor: IInputEditor);
begin
  AEditor.DeleteBackward;
end;

procedure SessionComposerMove(AEditor: IInputEditor; ADir: Integer);
begin
  if ADir < 0 then
    AEditor.MoveLeft
  else
    AEditor.MoveRight;
end;

procedure SessionComposerReplaceAll(AEditor: IInputEditor;
  const ANew: string);
begin
  AEditor.ReplaceContent(ANew, UTF8Length(ANew));
end;

end.
