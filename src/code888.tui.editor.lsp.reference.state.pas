unit code888.tui.editor.lsp.reference.state;

{**
 * T3.2 L3 — references 列表的状态模型（复用 overlay.state 骨架）。
 *
 * 与 Hover/Signature 的差异（实测，逐字保持既有行为，不「顺手改好」）：
 *   · 陈旧判据只有 2 项（结果版本 / 当前文档版本），**不校验 caret/pos**，
 *     因为引用列表是文档级结果 → 用骨架的 IsStaleVersionOnly 窄方法，
 *     不给 IsStale 加标志位，Hover/Signature 语义零影响。
 *   · 成功时只置 Active、不增 applied（既有 FRefApplied 字段本就不存在）
 *     → 用骨架 Activate 而非 NoteApplied。
 *   · 多 FRefRequested（请求在途标记）与 FRefRows（problem 面板行映射）、
 *     FRefSel/Top/Vis（列表选择；Top/Vis 实测只写不读，如实保留不删）。
 *   · payload 解析需要 ACurrentPath（FEd.PathText）→ 由页控传入，
 *     模型不持有编辑面，零跨层依赖。
 *
 * 页控保留：LSP 请求编排（FCompLsp/FEd/FDocVersion）、Cancel、
 * ReferenceText/Jump（依赖 FEd.PathText / NavGoTo / CompClose 等）、
 * 面板绘制（ABuf/FTheme/FDiagUri）。
 *
 * 零虚函数多态调用、零页控引用、不进 1MiB 逐行热路径。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  code888.tui.editor.diagnostics,       { edsInformation }
  code888.tui.editor.problems,          { TEditorProblemArray }
  code888.tui.editor.lsp.locations,
  code888.tui.editor.lsp.requests,
  code888.tui.editor.lsp.overlay.state;

type
  TEditorReferenceState = class(TEditorLspOverlayState)
  private
    FRefs: TEditorLspLocationSet;
    FRefRows: TEditorProblemArray;
    FRefSel, FRefTop, FRefVis: Integer;
    FRefRequested: Boolean;
    procedure ResetRefContent;
  public
    constructor Create;

    { 请求发出：记录 pos/version 与在途标记（LId=0 表示未发起）。 }
    procedure NoteRequested2(APos, ADocVersion: Int64; ARequested: Boolean);

    { 结果应用：错误/陈旧/畸形/空结果返回 False；成功则建 problem 行。 }
    function ApplyResult(const AResult: TEditorLspResult;
      ACurrentVersion: Int64; const ACurrentPath: string): Boolean;

    procedure NoteError2;               { 非成功 outcome }
    procedure Close2;                   { 关列表 + 清内容 + 复位（不含 Cancel） }

    function Requested: Boolean;
    function Locations: TEditorLspLocationSet;
    function Rows: TEditorProblemArray;
    function Count: Integer;
    function Selected: Integer;
    procedure MoveSelection(ADelta: Integer);
    function Item(AIndex: Integer): TEditorLspLocation;
    function TextOf(AIndex: Integer; const ACurrentPath: string): string;
  protected
    procedure ClearContent; override;
  end;

implementation

constructor TEditorReferenceState.Create;
begin
  inherited Create;
  ResetRefContent;
end;

procedure TEditorReferenceState.ResetRefContent;
begin
  FRefs.Items := nil;
  FRefs.Count := 0;
  FRefs.CurrentFileCount := 0;
  FRefs.Truncated := False;
  FRefRows := nil;
  FRefSel := 0;
  FRefTop := 0;
  FRefVis := 0;
  FRefRequested := False;
end;

procedure TEditorReferenceState.ClearContent;
begin
  ResetRefContent;
end;

procedure TEditorReferenceState.NoteRequested2(APos, ADocVersion: Int64;
  ARequested: Boolean);
begin
  NoteRequested(APos, ADocVersion);
  FRefRequested := ARequested;
end;

function TEditorReferenceState.ApplyResult(const AResult: TEditorLspResult;
  ACurrentVersion: Int64; const ACurrentPath: string): Boolean;
var
  LN: Integer;
begin
  Result := False;
  FRefRequested := False;
  if IsStaleVersionOnly(AResult, ACurrentVersion) then
    Exit;
  Hide;
  LspParseLocationsForJump(AResult.PayloadJson, ACurrentPath, FRefs);
  if not EditorLspLocationsVisible(FRefs) then
    Exit;                              { 空结果：不弹空列表 }
  { 复用问题面板绘制：location → problem 行（Severity 固定 information，
    Message 用「路径:行:列」显示文）。零侵入既有纯单元。 }
  System.SetLength(FRefRows, FRefs.Count);
  LN := 0;
  while LN < FRefs.Count do
  begin
    FRefRows[LN].Uri := FRefs.Items[LN].Uri;
    FRefRows[LN].Path := FRefs.Items[LN].Path;
    FRefRows[LN].Severity := edsInformation;
    FRefRows[LN].Line := FRefs.Items[LN].Line;
    FRefRows[LN].Character := FRefs.Items[LN].Character;
    FRefRows[LN].StartByte := 0;
    FRefRows[LN].EndByte := 0;
    FRefRows[LN].Message := EditorLspLocationText(FRefs.Items[LN],
      ACurrentPath);
    FRefRows[LN].Source := '';
    FRefRows[LN].Code := '';
    Inc(LN);
  end;
  FRefSel := 0;
  FRefTop := 0;
  Activate;                            { 只开列表，不增 applied（既有行为） }
  Result := True;
end;

procedure TEditorReferenceState.NoteError2;
begin
  FRefRequested := False;
  NoteError;
end;

procedure TEditorReferenceState.Close2;
begin
  Close;                               { 骨架：Hide→ClearContent + pos/version 复位 }
end;

function TEditorReferenceState.Requested: Boolean;
begin
  Result := FRefRequested;
end;

function TEditorReferenceState.Locations: TEditorLspLocationSet;
begin
  Result := FRefs;
end;

function TEditorReferenceState.Rows: TEditorProblemArray;
begin
  Result := FRefRows;
end;

function TEditorReferenceState.Count: Integer;
begin
  if not Active then
    Exit(0);
  Result := FRefs.Count;
end;

function TEditorReferenceState.Selected: Integer;
begin
  if not Active then
    Exit(-1);
  Result := FRefSel;
end;

procedure TEditorReferenceState.MoveSelection(ADelta: Integer);
begin
  if not Active then
    Exit;
  FRefSel := FRefSel + ADelta;
  if FRefSel < 0 then
    FRefSel := FRefs.Count - 1;
  if FRefSel >= FRefs.Count then
    FRefSel := 0;
end;

function TEditorReferenceState.Item(AIndex: Integer): TEditorLspLocation;
begin
  { 审计 L3#28：与 Line/Count/Selected 同口径 fail-soft。旧实现裸下标
    访问 FRefs.Items[AIndex]，虽当前页控两处调用都先查边界，但公共模型
    自身不该依赖调用方不越界（面板选择/渲染时序错位会读到野记录）。 }
  if (AIndex < 0) or (AIndex >= System.Length(FRefs.Items)) then
    Exit(Default(TEditorLspLocation));
  Result := FRefs.Items[AIndex];
end;

function TEditorReferenceState.TextOf(AIndex: Integer;
  const ACurrentPath: string): string;
begin
  if (AIndex < 0) or (AIndex >= System.Length(FRefs.Items)) then
    Exit('');
  Result := EditorLspLocationText(FRefs.Items[AIndex], ACurrentPath);
end;

end.
