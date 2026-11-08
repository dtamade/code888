unit code888.tui.editor.lsp.hover.state;

{**
 * T3.2 L1/L2 — hover 浮层的状态模型。
 *
 * L1（R989）：从 6397 行 session.editor.pas 巨石里按状态所有权切出的
 *   首个内聚子系统；页控保留 LSP 请求编排与绘制，状态读写经本模型。
 * L2（R990）：六个共享标量（On/Pos/Version/Stale/Applied/Error）与
 *   「四类陈旧闸 + 三计数 + Close/Active」上提到
 *   `code888.tui.editor.lsp.overlay.state.TEditorLspOverlayState` 骨架，
 *   本类只留 hover 自己的内容记录（FHoverContent）与 payload 解析。
 *
 * 零虚函数（ApplyResult 是本类自己的方法，不走基类多态）、零页控引用、
 * 零 1MiB 热路径参与。字段单一所有者门会钉住共享标量不在两处重复。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  code888.tui.editor.lsp.requests,
  code888.tui.editor.lsp.hover,
  code888.tui.editor.lsp.overlay.state;

type
  TEditorHoverState = class(TEditorLspOverlayState)
  private
    FHoverContent: TEditorLspHover;     { 解析后的内容（绘制叶直接吃） }
    FTitle: string;                { 浮层标题（符号名或 'hover'） }
    procedure ResetHoverContent;
  public
    constructor Create;

    { 结果判定：错误/陈旧/畸形/空内容各自计数并返回 False。 }
    function ApplyResult(const AResult: TEditorLspResult;
      ACaretByte, ACurrentVersion: Int64): Boolean;

    function Content: TEditorLspHover;
    function Title: string;
    function LineCount: Integer;
    function Line(AIndex: Integer): string;
  protected
    procedure ClearContent; override;
  end;

implementation

constructor TEditorHoverState.Create;
begin
  inherited Create;
  FTitle := '';
  ResetHoverContent;             { 显式本类调用，不依赖构造期 virtual 语义 }
end;

procedure TEditorHoverState.ResetHoverContent;
begin
  FHoverContent.Lines := nil;
  FHoverContent.LineCount := 0;
  FHoverContent.Truncated := False;
  FHoverContent.HasRange := False;
  FHoverContent.StartLine := 0;
  FHoverContent.StartCharacter := 0;
  FHoverContent.EndLine := 0;
  FHoverContent.EndCharacter := 0;
end;

procedure TEditorHoverState.ClearContent;
begin
  ResetHoverContent;             { 骨架 Hide/Close 运行时走这里（virtual 派发） }
end;

function TEditorHoverState.ApplyResult(const AResult: TEditorLspResult;
  ACaretByte, ACurrentVersion: Int64): Boolean;
begin
  Result := False;
  if IsStale(AResult, ACaretByte, ACurrentVersion) then
    Exit;
  { 失败/空内容都不保留旧浮层（旧内容对应旧位置，留着是错的）。 }
  Hide;
  if not LspParseHover(AResult.PayloadJson, FHoverContent) then
    Exit;
  if not EditorLspHoverVisible(FHoverContent) then
    Exit;
  FTitle := 'hover';
  NoteApplied;
  Result := True;
end;

function TEditorHoverState.Content: TEditorLspHover;
begin
  Result := FHoverContent;
end;

function TEditorHoverState.Title: string;
begin
  Result := FTitle;
end;

function TEditorHoverState.LineCount: Integer;
begin
  if not Active then
    Exit(0);
  Result := FHoverContent.LineCount;
end;

function TEditorHoverState.Line(AIndex: Integer): string;
begin
  if (not Active) or (AIndex < 0) or (AIndex >= FHoverContent.LineCount) then
    Exit('');
  Result := FHoverContent.Lines[AIndex];
end;

end.
