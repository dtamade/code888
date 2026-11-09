unit code888.tui.editor.lsp.signature.state;

{**
 * T3.2 L2 — signatureHelp 浮层的状态模型（复用 overlay.state 骨架）。
 *
 * 无虚 Apply 的组合：共享标量/陈旧闸由骨架提供，本类只持
 * FSigContent（TEditorLspSignatureHelp）与 payload 解析/可见性/文本组装。
 * 唯一的 `ClearContent` 虚钩子只用于 Close 时清内容，主路径零多态。
 * 页控保留 LSP 请求编排、浮层绘制与**本地回退 SignatureHint**（依赖
 * FEd，属跨子系统，不进模型）。
 *
 * 零页控引用、不进 1MiB 逐行热路径。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv,    { IntToStr（禁 RTL） }
  code888.tui.editor.lsp.requests,
  code888.tui.editor.lsp.hover,
  code888.tui.editor.lsp.overlay.state;

type
  TEditorSignatureState = class(TEditorLspOverlayState)
  private
    FSigContent: TEditorLspSignatureHelp;
    procedure ResetSignatureContent;
  public
    constructor Create;

    function ApplyResult(const AResult: TEditorLspResult;
      ACaretByte, ACurrentVersion: Int64): Boolean;

    function Content: TEditorLspSignatureHelp;
    { LSP 结果可见且有内容时返回组装好的单行文本；否则返回 ''，
      由页控回退到本地 SignatureHint（模型不碰 FEd）。 }
    function LspText: string;
  protected
    procedure ClearContent; override;
  end;

implementation

constructor TEditorSignatureState.Create;
begin
  inherited Create;
  ResetSignatureContent;
end;

procedure TEditorSignatureState.ResetSignatureContent;
begin
  FSigContent.Signatures := nil;
  FSigContent.Count := 0;
  FSigContent.ActiveSignature := 0;
  FSigContent.ActiveParameter := -1;
  FSigContent.Truncated := False;
end;

procedure TEditorSignatureState.ClearContent;
begin
  ResetSignatureContent;
end;

function TEditorSignatureState.ApplyResult(const AResult: TEditorLspResult;
  ACaretByte, ACurrentVersion: Int64): Boolean;
begin
  Result := False;
  if IsStale(AResult, ACaretByte, ACurrentVersion) then
    Exit;
  Hide;
  if not LspParseSignatureHelp(AResult.PayloadJson, FSigContent) then
    Exit;
  if not EditorLspSignatureVisible(FSigContent) then
    Exit;
  NoteApplied;
  Result := True;
end;

function TEditorSignatureState.Content: TEditorLspSignatureHelp;
begin
  Result := FSigContent;
end;

function TEditorSignatureState.LspText: string;
var
  LSig: TEditorLspSignature;
begin
  Result := '';
  if (not Active) or (FSigContent.Count = 0) then
    Exit;
  LSig := EditorLspActiveSignature(FSigContent);
  Result := LSig.LabelText;
  if Result = '' then
    Result := LSig.Documentation;
  { 页脚单行没有浮层富渲染，但「第几个参数」是 signatureHelp 的核心信息，
    用与本地 EditorSignatureFormat 同形的 · i/n 尾巴保留（叶已收口
    ActiveParameter，这里不重算上下文）。 }
  if (Result <> '') and (FSigContent.ActiveParameter >= 0) and
    (FSigContent.ActiveParameter < System.Length(LSig.Parameters)) then
    Result := Result + ' · ' + IntToStr(FSigContent.ActiveParameter + 1) + '/' +
      IntToStr(System.Length(LSig.Parameters));
end;

end.
