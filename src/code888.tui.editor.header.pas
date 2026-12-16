unit code888.tui.editor.header;

{**
 * T3.2 L8 — 页头缓存（状态自持、零绘制）。
 *
 * `TEditorPageCtl.Render` 每帧都要决定页头文本是否需要重算。此前这段决策
 * 由页面持 12 个 `FHead*` 投影字段完成，与绘制代码交织在一起。本单元把
 * 那组字段连同重算判据一起收拢为 `TEditorHeaderCache`：页面在 Render 里
 * 组装一次输入记录、取回字符串，再按脏标记选样式绘制。
 *
 * 契约：
 *   · 缓存键覆盖每一条会影响页头文本的输入：路径、脏标记、光标行、行数、
 *     宽度、外部变更、只读、多光标数、wrap、水平列区间在场、水平偏移、
 *     breadcrumb。任一变化即重算，否则复用上帧文本。
 *   · 多缓冲（Count > 1）时页头是标签条，**每帧按宽度重算**——标签条反映
 *     其它缓冲区的脏状态，任一缓冲区变化都应立即体现，不适合按本页输入缓存。
 *   · 尾注（只读/外部变更/多光标）的拼接顺序与分隔符是页头文本的一部分，
 *     由本单元统一生成，避免页面与缓存各拼一套。
 *   · 本单元不触碰 TBuffer、不读主题、不做 IO；绘制职责仍在页面。
 *
 * 范式沿用 T3.2 既有几刀（findbar.ui / completion.ui）：状态自持 + 页面门面
 * 转发，零 context 层、零热路径分配变化。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  code888.tui.editor.doc,
  code888.tui.editor.document;

const
  {** 页头尾注分隔符（页头文本的一部分，单源）。 }
  kEditorHeaderNoteSep = ' · ';
  {** 外部变更尾注本体（与页面原先的 kEditorExternalNote 同文）。 }
  kEditorHeaderExternalNote = '外部已变更 F5 重载/合并';

type
  {** 一帧的页头输入。页面在 Render 里填一次，缓存按它决定复用或重算。 }
  TEditorHeaderInput = record
    Path: string;             { 当前文件路径（多缓冲时只作标签条兜底） }
    DirtyFlag: TFileDirtyFlag;
    DirtyMark: string;
    CursorRow: Integer;
    LineCount: Integer;
    Width: Integer;
    ReadOnly: Boolean;        { 只读尾注是否在场 }
    ExternalChanged: Boolean; { 外部变更尾注是否在场 }
    MultiActive: Boolean;     { 多光标帧快照是否生效 }
    MultiCount: Integer;      { 多光标数（MultiActive 时进尾注） }
    Wrap: Boolean;
    Scroll: Boolean;          { 水平列区间是否在场 }
    ColOff: Integer;
    ColFrom, ColTo: Integer;  { 列区间（在场时使用） }
    Crumb: string;            { 本帧 breadcrumb，进缓存键 }
    TabStrip: string;         { 多缓冲时的标签条文本（由页面按缓冲状态生成） }
  end;

  TEditorHeaderCache = class
  private
    FCache, FPath, FCrumb: string;
    FCursorRow, FLineCount, FWidth: Integer;
    FDirty: TFileDirtyFlag;
    FExt, FReadOnly, FWrap, FScroll: Boolean;
    FMulti: Integer;
    FColOff: Integer;
    FTabs: Boolean;
  public
    constructor Create;
    {** 按一帧输入返回页头文本；输入与本帧相同则复用上帧结果。 }
    function Text(const AInput: TEditorHeaderInput): string;
    {** 尾注拼接（只读 → 外部变更 → 多光标，以 kEditorHeaderNoteSep 连接）。 }
    class function Note(const AInput: TEditorHeaderInput): string; static;
  end;

implementation

uses
  nextpas.core.text.conv,
  code888.tui.editor.view;

constructor TEditorHeaderCache.Create;
begin
  inherited Create;
  FCache := '';
  FPath := '';
  FCursorRow := -1;
  FLineCount := -1;
  FWidth := -1;
  FExt := False;
  FReadOnly := False;
  FWrap := False;
  FScroll := False;
  FColOff := 0;
  FCrumb := '';
  FMulti := 0;
  FTabs := False;
  FDirty := fdsClean;
end;

class function TEditorHeaderCache.Note(const AInput: TEditorHeaderInput): string;
begin
  Result := '';
  if AInput.Path = '' then
    Exit;                                  { 未开文件不拼尾注 }
  if AInput.ReadOnly then
    Result := EditorReadOnlyHeaderNote;
  if AInput.ExternalChanged then
  begin
    if Result <> '' then
      Result := Result + kEditorHeaderNoteSep;
    Result := Result + kEditorHeaderExternalNote;
  end;
  if AInput.MultiActive then
  begin
    if Result <> '' then
      Result := Result + kEditorHeaderNoteSep;
    Result := Result + IntToStr(AInput.MultiCount) + ' 光标';
  end;
end;

function TEditorHeaderCache.Text(const AInput: TEditorHeaderInput): string;
begin
  { 多缓冲：标签条每帧重算，不复用上一帧文本。 }
  if AInput.TabStrip <> '' then
  begin
    FTabs := True;
    FCache := AInput.TabStrip;
    Result := FCache;
    Exit;
  end;
  FTabs := False;
  if (FPath <> AInput.Path) or (FDirty <> AInput.DirtyFlag) or
    (FCursorRow <> AInput.CursorRow) or (FLineCount <> AInput.LineCount) or
    (FWidth <> AInput.Width) or (FExt <> AInput.ExternalChanged) or
    (FReadOnly <> AInput.ReadOnly) or (FMulti <> AInput.MultiCount) or
    (FWrap <> AInput.Wrap) or (FScroll <> AInput.Scroll) or
    (FColOff <> AInput.ColOff) or (FCrumb <> AInput.Crumb) then
  begin
    FPath := AInput.Path;
    FDirty := AInput.DirtyFlag;
    FCursorRow := AInput.CursorRow;
    FLineCount := AInput.LineCount;
    FWidth := AInput.Width;
    FExt := AInput.ExternalChanged;
    FReadOnly := AInput.ReadOnly;
    FMulti := AInput.MultiCount;
    FWrap := AInput.Wrap;
    FScroll := AInput.Scroll;
    FColOff := AInput.ColOff;
    FCrumb := AInput.Crumb;
    FCache := EditorHeaderText(AInput.Path, AInput.DirtyMark, AInput.CursorRow,
      AInput.LineCount, AInput.Width, Note(AInput), AInput.ColFrom, AInput.ColTo) +
      AInput.Crumb;
  end;
  Result := FCache;
end;

end.
