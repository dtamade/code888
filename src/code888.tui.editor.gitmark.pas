unit code888.tui.editor.gitmark;

{**
 * editor/gitmark — git 工作区 diff → 逐行 gutter 标记的纯逻辑单源（T7.4 L1）。
 *
 * 输入是 `git diff -U0` 语义的 hunk 行号（1-based、新侧），输出按 0-based
 * 行索引的标记位图。纯函数/纯状态：零 IO、零 git 依赖，便于矩阵门测；
 * 真正的 diff 由 `workspace.git.DiffWorkingTree` 提供（TUI 不直连 git）。
 *
 * 语义（与 `git diff -U0` 实测对齐）：
 * - `NewCount = 0`（纯删除）：标记删除点**后一行**（`NewStart + 1`，1-based）；
 *   EOF 处删除（位置越界）回退标记最后一行；空文件无可标记行。
 * - `OldCount = 0`（纯新增）：`NewStart .. NewStart+NewCount-1` 全是新增。
 * - 两侧都有：整段记为「修改」（hunk 粒度；git 不给出逐行配对，不伪造）。
 * - 删除标记不覆盖同行的新增/修改标记（增改优先）。
 *}

{$I nextpas.core.settings.inc}

interface

type
  { gutter 标记种类；顺序即优先级（None < Added < Modified < Deleted 的
    写入保护只针对 Deleted）。 }
  TEditorGitMark = (egmNone, egmAdded, egmModified, egmDeleted);

  { 单个 hunk 的新旧侧行号（1-based；来自 git diff 头 `@@ -a,b +c,d @@`）。 }
  TEditorGitHunk = record
    OldStart: Integer;
    OldCount: Integer;
    NewStart: Integer;
    NewCount: Integer;
  end;
  TEditorGitHunkArray = array of TEditorGitHunk;

  { 逐行标记位图。行数在 BuildFrom 时固定；越界查询 fail-soft 返回 None。 }
  TEditorGitMarks = class
  private
    FData: array of Byte;
    FCount: Integer;
    FMarked: Integer;
    procedure Put(ARow: Integer; AMark: TEditorGitMark);
  public
    procedure Clear;
    { 按 hunk 覆盖重建；ARowCount 为当前文档行数（0 = 清空）。重复调用
      只保留最后一次结果（不增量合并，避免跨版本脏标记）。 }
    procedure BuildFrom(const AHunks: TEditorGitHunkArray; ARowCount: Integer);
    function MarkAt(ARow: Integer): TEditorGitMark;
    function MarkedRows: Integer;
  end;

{ 标记 → gutter 单列字形（ASCII，宽度恒 1）。 }
function EditorGitMarkSign(AMark: TEditorGitMark): AnsiChar;

implementation

procedure TEditorGitMarks.Clear;
begin
  FData := nil;
  FCount := 0;
  FMarked := 0;
end;

procedure TEditorGitMarks.Put(ARow: Integer; AMark: TEditorGitMark);
begin
  if (ARow < 0) or (ARow >= FCount) or (AMark = egmNone) then
    Exit;
  { 删除标记是「这个位置上方有删除」的提示，不能盖掉同行真实的新增/修改。 }
  if (FData[ARow] <> 0) and (AMark = egmDeleted) then
    Exit;
  if FData[ARow] = 0 then
    Inc(FMarked);
  FData[ARow] := Ord(AMark);
end;

procedure TEditorGitMarks.BuildFrom(const AHunks: TEditorGitHunkArray;
  ARowCount: Integer);
var
  I, LRow, LLast: Integer;
begin
  Clear;
  if ARowCount <= 0 then
    Exit;
  FCount := ARowCount;
  System.SetLength(FData, ARowCount);
  for I := 0 to System.High(AHunks) do
  begin
    if AHunks[I].NewCount > 0 then
    begin
      if AHunks[I].OldCount = 0 then
      begin
        for LRow := 0 to AHunks[I].NewCount - 1 do
          Put(AHunks[I].NewStart - 1 + LRow, egmAdded);
      end
      else
        for LRow := 0 to AHunks[I].NewCount - 1 do
          Put(AHunks[I].NewStart - 1 + LRow, egmModified);
    end
    else
    begin
      { 纯删除：标记删除点后一行；EOF 回退到最后一行。 }
      LRow := AHunks[I].NewStart;      { 1-based 位置 → 0-based 行 = NewStart }
      if LRow >= FCount then
        LRow := FCount - 1;
      Put(LRow, egmDeleted);
    end;
  end;
  if FMarked = 0 then
    Clear;
end;

function TEditorGitMarks.MarkAt(ARow: Integer): TEditorGitMark;
begin
  if (ARow < 0) or (ARow >= FCount) then
    Exit(egmNone);
  Result := TEditorGitMark(FData[ARow]);
end;

function TEditorGitMarks.MarkedRows: Integer;
begin
  Result := FMarked;
end;

function EditorGitMarkSign(AMark: TEditorGitMark): AnsiChar;
begin
  case AMark of
    egmAdded: Result := '+';
    egmModified: Result := '~';
    egmDeleted: Result := '_';
  else
    Result := ' ';
  end;
end;

end.
