unit code888.tui.editor.blame;

{**
 * editor/blame — 单行 blame 的展示格式化纯函数（T7.4 L2）。
 *
 * 只吃字符串：归属取数在 `workspace.git.BlameLine`（libgit2，慢，必须走
 * 异步 worker），本单元不依赖 git/IO，纯矩阵可测。命令字面量也收在这里，
 * 与 `editor.ai.patch` 的命令常量同形。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

const
  { 命令面板入口（session.commands 与 loop 分派共用单源）。 }
  kEditorCmdBlame = '/editor.blame';
  { 状态行提示最大显示列（超出按显示宽省略；CJK 不撕）。 }
  kEditorBlameMaxCols = 96;

{ 40-hex → 前 7 位（git 短 sha 惯例）；空/短串原样返回。 }
function EditorBlameShortId(const ACommitId: string): string;

{ core `AuthorString`（"Name <email> time"）→ 只留 Name；无 '<' 时取原串
  （调用方已按显示宽截断）。 }
function EditorBlameAuthorName(const AAuthor: string): string;

{ 状态行提示：`L<line> · <sha7> · <author> · <summary>`，按显示宽省略。
  line<=0 / 空字段 fail-soft（"unknown"/"无摘要"）。 }
function EditorBlameHint(ALine: Integer; const ACommitId, AAuthor,
  ASummary: string): string;

implementation

uses
  code888.shared.textfit;

function EditorBlameShortId(const ACommitId: string): string;
begin
  if System.Length(ACommitId) <= 7 then
    Result := ACommitId
  else
    Result := System.Copy(ACommitId, 1, 7);
end;

function EditorBlameAuthorName(const AAuthor: string): string;
var
  P: Integer;
begin
  P := Pos(' <', AAuthor);
  if P > 1 then
    Result := System.Copy(AAuthor, 1, P - 1)
  else
    Result := AAuthor;
end;

function EditorBlameHint(ALine: Integer; const ACommitId, AAuthor,
  ASummary: string): string;
var
  LLine, LSha, LAuthor, LSummary: string;
begin
  if ALine > 0 then
    LLine := IntToStr(ALine)
  else
    LLine := '?';
  LSha := EditorBlameShortId(ACommitId);
  if LSha = '' then
    LSha := 'unknown';
  LAuthor := EditorBlameAuthorName(AAuthor);
  if LAuthor = '' then
    LAuthor := 'unknown';
  LSummary := ASummary;
  if LSummary = '' then
    LSummary := '无摘要';
  Result := TuiEllipsize(
    'L' + LLine + ' · ' + LSha + ' · ' + LAuthor + ' · ' + LSummary,
    kEditorBlameMaxCols);
end;

end.
