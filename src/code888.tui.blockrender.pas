unit code888.tui.blockrender;

{**
 * M13 S14a — 块渲染器体系（VIEWS.md §2）：注册表分发 + 内置渲染器。
 *
 * 渲染器 = 块数据 → 逻辑行流（纯函数，无 IO、无状态）。行流带行特征
 * （TBlockLineHint）供 S5 渲染层做行级样式选择（diff 染色/弱化/头行）。
 * 注册表按 (Kind, SubKind) 分发，SubKind = '' 匹配任意块；未命中 → 默认。
 * 折叠/sticky 作用于行流之上，不感知渲染器（VIEWS.md §2.1）。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.tui.theme,
  code888.tui.scrollback;

type
  { 渲染行特征（行级样式选择；S5 渲染时按 Hint 覆盖块默认样式） }
  TBlockLineHint = (
    blhNormal,    { 默认（按块 Kind 样式） }
    blhDim,       { 弱化（tool 头 / thinking 内容） }
    blhHeader,    { 强调头（file_* 头行） }
    blhDiffAdd,   { diff 新增行 }
    blhDiffDel,   { diff 删除行 }
    blhDiffInfo,  { diff @@ 信息行 }
    blhNote);     { 注释说明（thinking 标记） }

  { 渲染器产出的逻辑行（未 wrap；wrap 由视口映射层完成） }
  TBlockRenderLine = record
    Text: string;
    Hint: TBlockLineHint;
  end;
  TBlockRenderLineArray = array of TBlockRenderLine;

  { 块渲染器：块 → 逻辑行流（纯函数，无 IO、无状态） }
  TBlockRenderProc = function(const AB: TScrollbackBlock;
    const ATheme: TTuiTheme): TBlockRenderLineArray;

  { 分发结果（SubKind 见 VIEWS.md §2.2 表） }
  TBlockDispatch = record
    SubKind: string;
    Renderer: TBlockRenderProc;
  end;

{ 注册表：按 (Kind, SubKind) 分发；ASubKind = '' 匹配该 Kind 任意块 }
procedure RegisterBlockRenderer(AKind: TScrollbackKind;
  const ASubKind: string; ARenderer: TBlockRenderProc);

{ 分发：块 → (SubKind, 渲染器)；未命中 → 内置默认 }
function DispatchBlock(const AB: TScrollbackBlock): TBlockDispatch;

{ SubKind 判定（VIEWS.md §2.3；纯内容特征，不进模型） }
function SubKindOf(const AB: TScrollbackBlock): string;

{ 内置渲染器（注册即用；注册表未命中时由 DispatchBlock 兜底） }
function RenderTextBlock(const AB: TScrollbackBlock;
  const ATheme: TTuiTheme): TBlockRenderLineArray;
function RenderThinkingBlock(const AB: TScrollbackBlock;
  const ATheme: TTuiTheme): TBlockRenderLineArray;
function RenderToolBlock(const AB: TScrollbackBlock;
  const ATheme: TTuiTheme): TBlockRenderLineArray;
function RenderDiffBlock(const AB: TScrollbackBlock;
  const ATheme: TTuiTheme): TBlockRenderLineArray;
function RenderFileWriteBlock(const AB: TScrollbackBlock;
  const ATheme: TTuiTheme): TBlockRenderLineArray;
function RenderFileEditBlock(const AB: TScrollbackBlock;
  const ATheme: TTuiTheme): TBlockRenderLineArray;
function RenderFileReadBlock(const AB: TScrollbackBlock;
  const ATheme: TTuiTheme): TBlockRenderLineArray;

implementation

uses
  nextpas.core.text.conv;

type
  TBlockRendererEntry = record
    Kind: TScrollbackKind;
    SubKind: string;
    Proc: TBlockRenderProc;
  end;

var
  GRegistry: array of TBlockRendererEntry;

procedure RegisterBlockRenderer(AKind: TScrollbackKind;
  const ASubKind: string; ARenderer: TBlockRenderProc);
var
  L: TBlockRendererEntry;
begin
  L.Kind := AKind;
  L.SubKind := ASubKind;
  L.Proc := ARenderer;
  SetLength(GRegistry, System.Length(GRegistry) + 1);
  GRegistry[High(GRegistry)] := L;
end;

{ diff 特征：任一逻辑行以 --- / +++ / @@ 开头（VIEWS.md §2.3） }
function HasDiffMarkers(const AB: TScrollbackBlock): Boolean;
var
  I: Integer;
  LLine: string;
begin
  for I := 0 to System.Length(AB.Lines) - 1 do
  begin
    LLine := AB.Lines[I].Chars;
    if (System.Copy(LLine, 1, 3) = '---') or
      (System.Copy(LLine, 1, 3) = '+++') or
      (System.Copy(LLine, 1, 2) = '@@') then
      Exit(True);
  end;
  Result := False;
end;

function SubKindOf(const AB: TScrollbackBlock): string;
begin
  case AB.Kind of
    sbToolCall:
      if AB.Title = 'write' then
        Exit('file_write')
      else if AB.Title = 'edit' then
        Exit('file_edit')
      else if AB.Title = 'read' then
        Exit('file_read')
      else
        Exit('tool');
    sbAgent:
      if AB.Title = 'thinking' then
        Exit('thinking')
      else
        Exit('text');
    sbToolResult:
      if HasDiffMarkers(AB) then
        Exit('diff')
      else
        Exit('tool');
    sbUser, sbSystem, sbError:
      Exit('text');
    else
      Exit('text');
  end;
end;

{ 块逻辑行 → 行流（全 blhNormal） }
function LinesAsFlow(const AB: TScrollbackBlock): TBlockRenderLineArray;
var
  I: Integer;
begin
  SetLength(Result, System.Length(AB.Lines));
  for I := 0 to System.Length(AB.Lines) - 1 do
  begin
    Result[I].Text := AB.Lines[I].Chars;
    Result[I].Hint := blhNormal;
  end;
end;

function RenderTextBlock(const AB: TScrollbackBlock;
  const ATheme: TTuiTheme): TBlockRenderLineArray;
begin
  Result := LinesAsFlow(AB);
end;

function RenderThinkingBlock(const AB: TScrollbackBlock;
  const ATheme: TTuiTheme): TBlockRenderLineArray;
var
  I: Integer;
begin
  { 首行 ··· 标记（Note）；内容弱化 }
  SetLength(Result, System.Length(AB.Lines));
  for I := 0 to System.Length(AB.Lines) - 1 do
  begin
    Result[I].Text := AB.Lines[I].Chars;
    if I = 0 then
      Result[I].Hint := blhNote
    else
      Result[I].Hint := blhDim;
  end;
  if System.Length(Result) > 0 then
    if System.Copy(Result[0].Text, 1, 3) <> '···' then
      Result[0].Text := '··· ' + Result[0].Text;
end;

function RenderToolBlock(const AB: TScrollbackBlock;
  const ATheme: TTuiTheme): TBlockRenderLineArray;
var
  I: Integer;
begin
  { sbToolCall 首行 '▶ name' 头弱化；结果行默认（S5 按 Kind Soft） }
  Result := LinesAsFlow(AB);
  if (AB.Kind = sbToolCall) and (System.Length(Result) > 0) then
    Result[0].Hint := blhDim;
end;

function RenderDiffBlock(const AB: TScrollbackBlock;
  const ATheme: TTuiTheme): TBlockRenderLineArray;
var
  I: Integer;
  LLine: string;
begin
  { 头行 '▶ diff'（Dim）+ 逐行特征染色 }
  SetLength(Result, System.Length(AB.Lines) + 1);
  Result[0].Text := '▶ diff';
  Result[0].Hint := blhDim;
  for I := 0 to System.Length(AB.Lines) - 1 do
  begin
    LLine := AB.Lines[I].Chars;
    Result[I + 1].Text := LLine;
    if System.Copy(LLine, 1, 2) = '@@' then
      Result[I + 1].Hint := blhDiffInfo
    else if System.Copy(LLine, 1, 1) = '+' then
      Result[I + 1].Hint := blhDiffAdd
    else if System.Copy(LLine, 1, 1) = '-' then
      Result[I + 1].Hint := blhDiffDel
    else
      Result[I + 1].Hint := blhNormal;
  end;
end;

{ file_*：头行 '✎ write' / '✎ edit' / '▸ read'（Header 强调） }
function RenderFileHeaderBlock(const AB: TScrollbackBlock;
  const AKind: string): TBlockRenderLineArray;
var
  I: Integer;
  LHead: string;
begin
  if AKind = 'read' then
    LHead := '▸ read'
  else
    LHead := '✎ ' + AB.Title;
  SetLength(Result, System.Length(AB.Lines) + 1);
  Result[0].Text := LHead;
  Result[0].Hint := blhHeader;
  for I := 0 to System.Length(AB.Lines) - 1 do
  begin
    Result[I + 1].Text := AB.Lines[I].Chars;
    Result[I + 1].Hint := blhDim;
  end;
end;

function RenderFileWriteBlock(const AB: TScrollbackBlock;
  const ATheme: TTuiTheme): TBlockRenderLineArray;
begin
  Result := RenderFileHeaderBlock(AB, 'write');
end;

function RenderFileEditBlock(const AB: TScrollbackBlock;
  const ATheme: TTuiTheme): TBlockRenderLineArray;
begin
  Result := RenderFileHeaderBlock(AB, 'edit');
end;

function RenderFileReadBlock(const AB: TScrollbackBlock;
  const ATheme: TTuiTheme): TBlockRenderLineArray;
begin
  Result := RenderFileHeaderBlock(AB, 'read');
end;

{ 内置默认映射（注册表优先） }
function BuiltinDispatch(const AB: TScrollbackBlock): TBlockDispatch;
begin
  Result.SubKind := SubKindOf(AB);
  case Result.SubKind of
    'thinking': Result.Renderer := @RenderThinkingBlock;
    'tool': Result.Renderer := @RenderToolBlock;
    'diff': Result.Renderer := @RenderDiffBlock;
    'file_write': Result.Renderer := @RenderFileWriteBlock;
    'file_edit': Result.Renderer := @RenderFileEditBlock;
    'file_read': Result.Renderer := @RenderFileReadBlock;
    else
      Result.Renderer := @RenderTextBlock;
  end;
end;

function DispatchBlock(const AB: TScrollbackBlock): TBlockDispatch;
var
  LSub: string;
  I: Integer;
begin
  LSub := SubKindOf(AB);
  { 精确 (Kind, SubKind) 优先，其次 (Kind, '')，最后内置默认 }
  for I := System.Length(GRegistry) - 1 downto 0 do
    if (GRegistry[I].Kind = AB.Kind) and
      ((GRegistry[I].SubKind = LSub) or (GRegistry[I].SubKind = '')) then
    begin
      Result.SubKind := LSub;
      Result.Renderer := GRegistry[I].Proc;
      Exit;
    end;
  Result := BuiltinDispatch(AB);
end;

end.
