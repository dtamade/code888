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
  code888.tui.scrollback.types;

type
  { 渲染器产出的逻辑行（未 wrap；wrap 由视口映射层完成） }
  TBlockRenderLine = record
    Text: string;
    Hint: TBlockLineHint;
  end;
  TBlockRenderLineArray = array of TBlockRenderLine;

  { 块渲染器：块 → 逻辑行流（纯函数，无 IO、无状态） }
  TBlockRenderProc = function(const AB: TScrollbackBlock): TBlockRenderLineArray;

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
function RenderTextBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;
function RenderThinkingBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;
function RenderToolBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;
function RenderDiffBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;
function RenderFileWriteBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;
function RenderFileEditBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;
function RenderFileReadBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;
function RenderImageBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;
{ mermaid 围栏块：透传模型行 + 保留 blhNoWrap hint }
function RenderMermaidBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;

implementation

uses
  nextpas.core.text.conv,
  code888.tui.scrollback.viewport;

type
  TBlockRendererEntry = record
    Kind: TScrollbackKind;
    SubKind: string;
    Proc: TBlockRenderProc;
  end;

var
  GRegistry: array of TBlockRendererEntry;

{ mermaid 围栏特征：任一行（去空白）以 ```mermaid 开头（VIEWS.md §2.3） }
function HasMermaidFence(const AB: TScrollbackBlock): Boolean;
const
  kOpenFence = '```mermaid';
var
  I: Integer;
  LLn: string;
begin
  for I := 0 to System.Length(AB.Lines) - 1 do
  begin
    LLn := Trim(AB.Lines[I].Chars);
    if System.Copy(LLn, 1, System.Length(kOpenFence)) = kOpenFence then
      Exit(True);
  end;
  Result := False;
end;

{ diff 特征判定单源 viewport.HasDiffMarkers（本单元仅 types，不自研第二实现） }
function HasDiffMarkers(const AB: TScrollbackBlock): Boolean;
begin
  Result := code888.tui.scrollback.viewport.HasDiffMarkers(AB);
end;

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

function SubKindOf(const AB: TScrollbackBlock): string;
begin
  case AB.Kind of
    sbToolCall:
      { D5：调用行统一 'tool'（'▶ Name' 首行弱化即摘要；file_* 合成头行
        与投影摘要重复——死分支（小写 write/edit/read，真名从未命中）
        直接移除，渲染器过程保留供显式注册）。 }
      Exit('tool');
    sbAgent:
      if AB.IsThink or (AB.Title = 'thinking') then
        Exit('thinking')
      else if HasMermaidFence(AB) then
        Exit('mermaid')
      else
        Exit('text');
    sbToolResult:
      if HasDiffMarkers(AB) then
        Exit('diff')
      else
        Exit('tool');
    sbImage:
      Exit('image');
    sbUser, sbSystem, sbError:
      Exit('text');
  end;
end;

{ 块逻辑行 → 行流（全 blhNormal） }
function LinesAsFlow(const AB: TScrollbackBlock): TBlockRenderLineArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, System.Length(AB.Lines));
  for I := 0 to System.Length(AB.Lines) - 1 do
  begin
    Result[I].Text := AB.Lines[I].Chars;
    Result[I].Hint := blhNormal;
  end;
end;

function RenderTextBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;
begin
  Result := LinesAsFlow(AB);
end;

function RenderThinkingBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;
var
  I: Integer;
begin
  { 首行 ··· 标记（Note）；内容弱化 }
  Result := nil;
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

function RenderToolBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;
begin
  { sbToolCall 首行 '▶ name' 头弱化；D5 结果块摘要行（Lines[0]，ToolName
    非空）同律弱化；结果行默认（S5 按 Kind Soft） }
  Result := LinesAsFlow(AB);
  if (System.Length(Result) > 0) and ((AB.Kind = sbToolCall) or
    ((AB.Kind = sbToolResult) and (AB.ToolName <> ''))) then
    Result[0].Hint := blhDim;
end;

function RenderDiffBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;
var
  I: Integer;
  LLine: string;
begin
  { 逐行特征染色（'▶ diff' 头行由渲染层合成行提供，S17 高亮切片） }
  Result := nil;
  SetLength(Result, System.Length(AB.Lines));
  for I := 0 to System.Length(AB.Lines) - 1 do
  begin
    LLine := AB.Lines[I].Chars;
    Result[I].Text := LLine;
    if System.Copy(LLine, 1, 2) = '@@' then
      Result[I].Hint := blhDiffInfo
    else if System.Copy(LLine, 1, 1) = '+' then
      Result[I].Hint := blhDiffAdd
    else if System.Copy(LLine, 1, 1) = '-' then
      Result[I].Hint := blhDiffDel
    else
      Result[I].Hint := blhNormal;
  end;
  { D5：GitDiff 物化首行是摘要（ToolName 非空）→ 弱化，其余按标记染色 }
  if (AB.ToolName <> '') and (System.Length(Result) > 0) then
    Result[0].Hint := blhDim;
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
  Result := nil;
  SetLength(Result, System.Length(AB.Lines) + 1);
  Result[0].Text := LHead;
  Result[0].Hint := blhHeader;
  for I := 0 to System.Length(AB.Lines) - 1 do
  begin
    Result[I + 1].Text := AB.Lines[I].Chars;
    Result[I + 1].Hint := blhDim;
  end;
end;

function RenderFileWriteBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;
begin
  Result := RenderFileHeaderBlock(AB, 'write');
end;

function RenderFileEditBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;
begin
  Result := RenderFileHeaderBlock(AB, 'edit');
end;

function RenderFileReadBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;
begin
  Result := RenderFileHeaderBlock(AB, 'read');
end;

{ mermaid 块：围栏区间已在消息投影（ApplyMermaidFences）渲染为 art 行。
  此处透传 + 保留模型行 hint（blhNoWrap → 视口行不折行、特殊样式）。 }
function RenderMermaidBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, System.Length(AB.Lines));
  for I := 0 to System.Length(AB.Lines) - 1 do
  begin
    Result[I].Text := AB.Lines[I].Chars;
    if (I < System.Length(AB.LineHints)) and
      (AB.LineHints[I] = blhNoWrap) then
      Result[I].Hint := blhNoWrap
    else
      Result[I].Hint := blhNormal;
  end;
end;

{ sbImage：占位空行流（渲染层按终端协议填充：像素=空格+PlaceImageEncoded，
  降级=元数据文本首行 + 空格） }
function RenderImageBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;
begin
  Result := LinesAsFlow(AB);
end;

{ 内置默认映射（注册表优先） }
function BuiltinDispatch(const AB: TScrollbackBlock): TBlockDispatch;
begin
  Result.SubKind := SubKindOf(AB);
  case Result.SubKind of
    'thinking': Result.Renderer := @RenderThinkingBlock;
    'tool': Result.Renderer := @RenderToolBlock;
    'mermaid': Result.Renderer := @RenderMermaidBlock;
    'diff': Result.Renderer := @RenderDiffBlock;
    'file_write': Result.Renderer := @RenderFileWriteBlock;
    'file_edit': Result.Renderer := @RenderFileEditBlock;
    'file_read': Result.Renderer := @RenderFileReadBlock;
    'image': Result.Renderer := @RenderImageBlock;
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
