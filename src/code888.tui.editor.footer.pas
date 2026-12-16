unit code888.tui.editor.footer;

{**
 * T3.2 L10 — 页脚提示决策与缓存（状态自持、零绘制）。
 *
 * `TEditorPageCtl.Render` 末尾要按一串优先级决定页脚提示文本：面板/补全/
 * 只读/签名/撤销可用性/诊断/空闲，并做「文本 + 宽度」缓存以保持稳态帧零
 * 分配。此前这段与 3 个 `FFoot*` 字段留在页面里。
 *
 * 本单元把决策顺序与缓存收拢为 `TEditorFooterCache`：页面填一次输入、取回
 * 已截断的文本，再绘制。优先级顺序是本单元的唯一契约，不得在调用方重排。
 *
 * 输入里的 `SaveHint` 由页面维护（它绑内容世代，写入点在 SetNote 侧），
 * 本单元只按世代判定它是否仍然有效——这条规则与提示文案一起归入同一处，
 * 避免"世代校验"与"优先级"分散在两个文件。
 *
 * 不触碰 TBuffer、不读主题、不做 IO。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base;

const
  {** 页脚提示文案单源（原文与 session.editor 原常量逐字一致）。 }
  kEditorFooterIdleHint = 'Tab/Shift+Tab 缩进 · Ctrl+S 保存 · Esc 关闭';
  kEditorFooterUndoHint = 'Tab 缩进 · ↶ 撤销 · Ctrl+S 保存 · Esc 关闭';
  kEditorFooterReadOnlyHint = '只读面 · Ctrl+F 查找 · Esc 关闭';
  kEditorFooterProblemHint = 'F8 问题 · Alt+P 面板 · Esc 关闭';
  kEditorFooterCompleteHint = 'Tab/Enter 接受 · ↑↓ 选择 · Esc 关闭';
  kEditorFooterProblemsHint = 'Enter 跳转 · 1-4 筛选 · Esc 关闭';

type
  {** 一帧的页脚输入。`Signature` 为 LSP 优先、本地回退的签名文本。 }
  TEditorFooterInput = record
    Width: Integer;
    NoteText: string;         { 编辑器自身的行文（保存失败/归一/外部编辑…） }
    ProblemsOpen: Boolean;
    CompleteOpen: Boolean;
    ReadOnly: Boolean;
    SaveHint: string;         { 页面维护的保存成功行文 }
    SaveHintToken: Int64;     { 写入时的内容世代 }
    TokenRevision: Int64;     { 当前内容世代 }
    UndoBytes: Int64;         { >0 表示撤销可用 }
    DiagCount: Integer;
    Signature: string;
  end;

  {** 决策结果：调用方需要知道保存提示是否已失效，以便同步清空自己的字段。 }
  TEditorFooterResult = record
    Text: string;             { 已按宽度截断，可直接绘制 }
    ClearSaveHint: Boolean;   { 世代已变，页面应清空 SaveHint }
  end;

  TEditorFooterCache = class
  private
    FCache, FNote: string;
    FWidth: Integer;
  public
    constructor Create;
    {** 按优先级选文本并截断；输入未变时复用上帧结果。 }
    function Resolve(const AInput: TEditorFooterInput): TEditorFooterResult;
  end;

implementation

uses
  nextpas.core.text.conv,
  code888.tui.session.view.geom;

constructor TEditorFooterCache.Create;
begin
  inherited Create;
  FCache := '';
  FNote := '';
  FWidth := -1;
end;

function TEditorFooterCache.Resolve(
  const AInput: TEditorFooterInput): TEditorFooterResult;
var
  LNote: string;
begin
  Result.ClearSaveHint := False;
  { 面板/补全/只读优先于旧行文；其余按行文 → 保存成功 → 签名 → 撤销 →
    诊断 → 空闲的顺序，缺一即下移一层。 }
  LNote := AInput.NoteText;
  if AInput.ProblemsOpen then
    LNote := kEditorFooterProblemsHint
  else if LNote = '' then
  begin
    if (AInput.SaveHint <> '') and (AInput.SaveHintToken = AInput.TokenRevision) then
      LNote := AInput.SaveHint
    else
    begin
      Result.ClearSaveHint := True;      { 世代已变：保存行文自然失效 }
      if AInput.CompleteOpen then
        LNote := kEditorFooterCompleteHint
      else if AInput.ReadOnly then
        LNote := kEditorFooterReadOnlyHint
      else
      begin
        LNote := AInput.Signature;
        if LNote = '' then
        begin
          if AInput.UndoBytes > 0 then
            LNote := kEditorFooterUndoHint
          else if AInput.DiagCount > 0 then
            LNote := kEditorFooterProblemHint
          else
            LNote := kEditorFooterIdleHint;
        end;
      end;
    end;
  end;
  if (FNote <> LNote) or (FWidth <> AInput.Width) then
  begin
    FNote := LNote;
    FWidth := AInput.Width;
    FCache := ClipToWidth(LNote, AInput.Width);
  end;
  Result.Text := FCache;
end;

end.
