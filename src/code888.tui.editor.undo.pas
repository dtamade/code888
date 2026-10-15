unit code888.tui.editor.undo;

{**
 * E-EDITOR E-T4 — 分组 undo 纯面：按变更 kind 分批 + 词边界断批 + 显式分组。
 *
 * 借 grok-build `UndoState{stack,redo,max_depth:100,last_kind,
 * last_cursor,last_insert_ws,group_depth}` 形（`textarea.rs`：按
 * Insert/Delete/Kill/Element/Replace 分批，word 边界 ws↔non-ws 断批，
 * `group_depth` 显式分组），经 Pascal 记录 + 过程重写，不搬运：
 * 快照为全文值语义（小文件编辑器规模；大文件由 FILE_MAX_BYTES 门挡在外），
 * 合并只发生在同 kind + 同 ws 类 + 分组关闭时。
 *
 * 纯面，无 IO 无锁；调用方每次编辑后 Push 全文快照，撤销时取回快照恢复。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.version;

type
  { 变更 kind（与 grok MutationKind 同义；Kill 归入 Delete，Element 归入 Replace） }
  TEditMutationKind = (emkInsert, emkDelete, emkReplace);

  TUndoEntry = record
    Text: string;
    CurByte: Integer;
    Kind: TEditMutationKind;
    EndsWs: Boolean; { 本次新增片段尾字符类（供下次合并判定） }
  end;

  { 撤销栈（值语义记录；调用方整体持有，const/var 透传零拷贝） }
  TUndoStack = record
    Entries: array of TUndoEntry;
    Count: Integer;
    Redo: array of TUndoEntry;
    RedoCount: Integer;
    GroupDepth: Integer;
  end;

procedure UndoInit(var S: TUndoStack);
function UndoDepth(const S: TUndoStack): Integer;
function UndoRedoDepth(const S: TUndoStack): Integer;
procedure UndoBeginGroup(var S: TUndoStack);
procedure UndoEndGroup(var S: TUndoStack);
{ 词字符判定（ASCII 字母数字下划线；与 syntax.IsWordCh 同口径） }
function UndoIsWordChar(C: AnsiChar): Boolean;
{ 入.push 快照：同 kind + 分组关闭 + 首尾同 ws 类即并入栈顶（深度不增），
  否则新条目；新 push 清 redo；超 CODE888_TUI_UNDO_MAX_DEPTH 丢最旧。
  AStartsWs = 本次新增片段首字符类，AEndsWs = 尾字符类。 }
procedure UndoPush(var S: TUndoStack; const AText: string; ACur: Integer;
  AKind: TEditMutationKind; AStartsWs, AEndsWs: Boolean);
{ 出栈到 redo，返回快照（空栈返回 False，内容不动） }
function UndoPop(var S: TUndoStack; out AText: string; out ACur: Integer): Boolean;
function UndoRedoPop(var S: TUndoStack; out AText: string; out ACur: Integer): Boolean;

implementation

procedure UndoInit(var S: TUndoStack);
begin
  S.Entries := nil;
  S.Count := 0;
  S.Redo := nil;
  S.RedoCount := 0;
  S.GroupDepth := 0;
end;

function UndoDepth(const S: TUndoStack): Integer;
begin
  Result := S.Count;
end;

function UndoRedoDepth(const S: TUndoStack): Integer;
begin
  Result := S.RedoCount;
end;

procedure UndoBeginGroup(var S: TUndoStack);
begin
  Inc(S.GroupDepth);
end;

procedure UndoEndGroup(var S: TUndoStack);
begin
  if S.GroupDepth > 0 then
    Dec(S.GroupDepth);
end;

function UndoIsWordChar(C: AnsiChar): Boolean;
begin
  Result := ((C >= 'a') and (C <= 'z')) or ((C >= 'A') and (C <= 'Z')) or
    ((C >= '0') and (C <= '9')) or (C = '_');
end;

procedure UndoDropOldest(var S: TUndoStack);
var
  I: Integer;
begin
  if S.Count <= 0 then
    Exit;
  for I := 1 to S.Count - 1 do
    S.Entries[I - 1] := S.Entries[I];
  Dec(S.Count);
  SetLength(S.Entries, S.Count);
end;

procedure UndoPush(var S: TUndoStack; const AText: string; ACur: Integer;
  AKind: TEditMutationKind; AStartsWs, AEndsWs: Boolean);
var
  LTop: Integer;
begin
  { 新编辑清 redo（标准语义；与 core IInputEditor 同形） }
  S.Redo := nil;
  S.RedoCount := 0;
  LTop := S.Count - 1;
  { 合并：同 kind + 分组关闭 + 首尾同 ws 类（ws 边界断批） }
  if (S.GroupDepth = 0) and (LTop >= 0) and
    (S.Entries[LTop].Kind = AKind) and
    (S.Entries[LTop].EndsWs = AStartsWs) then
  begin
    S.Entries[LTop].Text := AText;
    S.Entries[LTop].CurByte := ACur;
    S.Entries[LTop].EndsWs := AEndsWs;
    Exit;
  end;
  if S.Count = System.Length(S.Entries) then
    SetLength(S.Entries, S.Count + 8);
  S.Entries[S.Count].Text := AText;
  S.Entries[S.Count].CurByte := ACur;
  S.Entries[S.Count].Kind := AKind;
  S.Entries[S.Count].EndsWs := AEndsWs;
  Inc(S.Count);
  while S.Count > CODE888_TUI_UNDO_MAX_DEPTH do
    UndoDropOldest(S);
end;

function UndoPop(var S: TUndoStack; out AText: string; out ACur: Integer): Boolean;
begin
  if S.Count <= 0 then
  begin
    AText := '';
    ACur := 0;
    Exit(False);
  end;
  Dec(S.Count);
  if S.RedoCount = System.Length(S.Redo) then
    SetLength(S.Redo, S.RedoCount + 8);
  S.Redo[S.RedoCount] := S.Entries[S.Count];
  Inc(S.RedoCount);
  AText := S.Redo[S.RedoCount - 1].Text;
  ACur := S.Redo[S.RedoCount - 1].CurByte;
  SetLength(S.Entries, S.Count);
  Result := True;
end;

function UndoRedoPop(var S: TUndoStack; out AText: string; out ACur: Integer): Boolean;
begin
  if S.RedoCount <= 0 then
  begin
    AText := '';
    ACur := 0;
    Exit(False);
  end;
  Dec(S.RedoCount);
  if S.Count = System.Length(S.Entries) then
    SetLength(S.Entries, S.Count + 8);
  S.Entries[S.Count] := S.Redo[S.RedoCount];
  Inc(S.Count);
  AText := S.Entries[S.Count - 1].Text;
  ACur := S.Entries[S.Count - 1].CurByte;
  SetLength(S.Redo, S.RedoCount);
  Result := True;
end;

end.
