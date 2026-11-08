unit code888.tui.editor.lsp.hover.state;

{**
 * T3.2 L1 — hover 浮层的状态模型（TEditorProblems 同形范式）。
 *
 * 从 6397 行的 session.editor.pas 巨石里按**状态所有权**切出的第一个
 * 内聚子系统。页控只保留 LSP 请求编排（依赖 FCompLsp/FEd/FDocVersion）
 * 与浮层绘制（依赖 FCompCaretX/Y/FTheme/ABuf）——那两半本就跨子系统，
 * 不属于本模型；本类只持 hover 自己的状态与纯判定。
 *
 * 零间接层：模型不持有页控引用、不做 context 转发、不参与 1MiB 逐行
 * 热路径（hover 是驻留触发的浮层）。字段全部在本类内，结构门
 * check-editor-structure.py 的「字段单一所有者」会钉住 FHover* 不得在
 * 新旧两处各留一份。
 *
 * 三仓对照：codex 的 hover 态由 view 层自持、opencode 无内置编辑页 hover、
 * grok-build 的浮层状态与绘制分离；本仓沿用自己已验证的
 * TEditorProblems（T6.2）/ TFindBarModel（T4.1）「纯状态模型 + 页控持有
 * 实例 + 门面转发」范式，不引入新架构。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  code888.tui.editor.lsp.requests,
  code888.tui.editor.lsp.hover;

type
  { hover 浮层状态。构造即空；所有变更经本类方法，页控不直接写字段。 }
  TEditorHoverState = class
  private
    FOn: Boolean;                  { 浮层是否显示 }
    FContent: TEditorLspHover;     { 解析后的内容（绘制叶直接吃） }
    FPos: Int64;                   { 发起/显示时的 caret 字节 }
    FVersion: Int64;               { 发起时的文档版本 }
    FTitle: string;                { 浮层标题（符号名或 'hover'） }
    FStale: Integer;               { 陈旧丢弃计数（可观测） }
    FApplied: Integer;             { 成功显示次数 }
    FError: Integer;               { 错误/超时/取消次数 }
  public
    constructor Create;
    procedure Clear;               { 清空内容但保留计数（Close 语义） }

    { 请求发出成功后记下 pos/version；失败（LId=0）不记。 }
    procedure NoteRequested(APos, ADocVersion: Int64);

    { 结果判定：返回是否应显示浮层。ACaretByte/ACurrentVersion 由页控
      从 FEd/FDocVersion 传入（模型不持有编辑面，零跨层依赖）。
      错误/陈旧/畸形/空内容各自计数并返回 False。 }
    function ApplyResult(const AResult: TEditorLspResult;
      ACaretByte, ACurrentVersion: Int64): Boolean;

    procedure NoteError;           { 非成功 outcome / 请求失败 }
    procedure Close;               { 关浮层 + 清内容 + pos/version 复位 }

    function Active: Boolean;
    function Content: TEditorLspHover;
    function Title: string;
    function LineCount: Integer;
    function Line(AIndex: Integer): string;
    function StaleCount: Integer;
    function AppliedCount: Integer;
    function ErrorCount: Integer;
    function PendingPos: Int64;
    function PendingVersion: Int64;
  end;

implementation

constructor TEditorHoverState.Create;
begin
  inherited Create;
  FPos := -1;
  FVersion := -1;
  FTitle := '';
  FContent.Lines := nil;
  FContent.LineCount := 0;
  FContent.Truncated := False;
  FContent.HasRange := False;
end;

procedure TEditorHoverState.Clear;
begin
  FOn := False;
  FContent.Lines := nil;
  FContent.LineCount := 0;
  FContent.Truncated := False;
  FContent.HasRange := False;
  FContent.StartLine := 0;
  FContent.StartCharacter := 0;
  FContent.EndLine := 0;
  FContent.EndCharacter := 0;
end;

procedure TEditorHoverState.NoteRequested(APos, ADocVersion: Int64);
begin
  FPos := APos;
  FVersion := ADocVersion;
end;

procedure TEditorHoverState.NoteError;
begin
  Inc(FError);                     { 错误/超时/取消：不弹、不重试 }
end;

function TEditorHoverState.ApplyResult(const AResult: TEditorLspResult;
  ACaretByte, ACurrentVersion: Int64): Boolean;
begin
  Result := False;
  { 陈旧丢弃：caret 移走 / 文档变了 / 结果不是本次发起位置 → 作废。
    这是 hover 的核心正确性（光标早移走了还弹旧内容比不弹更糟）。 }
  if (AResult.Pos <> FPos) or (AResult.DocVersion <> FVersion) or
    (ACaretByte <> FPos) or (ACurrentVersion <> FVersion) then
  begin
    Inc(FStale);
    Exit;
  end;
  { 解析叶产出已归一/压缩/裁帽的行；失败（畸形 payload）或空内容都不弹，
    也不保留旧浮层（旧内容对应旧位置，留着是错的）。 }
  Clear;
  if not LspParseHover(AResult.PayloadJson, FContent) then
    Exit;
  if not EditorLspHoverVisible(FContent) then
    Exit;
  FOn := True;
  FTitle := 'hover';
  Inc(FApplied);
  Result := True;
end;

procedure TEditorHoverState.Close;
begin
  Clear;
  FPos := -1;
  FVersion := -1;
  FTitle := '';
end;

function TEditorHoverState.Active: Boolean;
begin
  Result := FOn;
end;

function TEditorHoverState.Content: TEditorLspHover;
begin
  Result := FContent;
end;

function TEditorHoverState.Title: string;
begin
  Result := FTitle;
end;

function TEditorHoverState.LineCount: Integer;
begin
  if not FOn then
    Exit(0);
  Result := FContent.LineCount;
end;

function TEditorHoverState.Line(AIndex: Integer): string;
begin
  if (not FOn) or (AIndex < 0) or (AIndex >= FContent.LineCount) then
    Exit('');
  Result := FContent.Lines[AIndex];
end;

function TEditorHoverState.StaleCount: Integer;
begin
  Result := FStale;
end;

function TEditorHoverState.AppliedCount: Integer;
begin
  Result := FApplied;
end;

function TEditorHoverState.ErrorCount: Integer;
begin
  Result := FError;
end;

function TEditorHoverState.PendingPos: Int64;
begin
  Result := FPos;
end;

function TEditorHoverState.PendingVersion: Int64;
begin
  Result := FVersion;
end;

end.
