unit code888.tui.blockrender;

{**
 * M13 S14a — 块渲染器体系（VIEWS.md §2）：注册表分发 + 内置渲染器。
 *
 * 渲染器 = 块数据 → 逻辑行流（纯函数，无 IO、无状态）。行流带行特征
 * （TBlockLineHint）供 S5 渲染层做行级样式选择（diff 染色/弱化/头行）。
 * 注册表按 (Kind, SubKind) 分发，SubKind = bskAny 匹配任意块；未命中 → 默认。
 * 折叠/sticky 作用于行流之上，不感知渲染器（VIEWS.md §2.1）。
 *
 * t05：SubKind 枚举化 + 注册表对象化（显式注入 + 可注销）。
 * 默认单例仅供存量路径；新代码优先显式 TBlockRegistry + DispatchBlockIn。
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

  { t05：块子类型枚举（bskAny 仅注册表通配，SubKindOf 永不返回） }
  TBlockSubKind = (bskText, bskTool, bskThinking, bskDiff, bskMermaid,
    bskImage, bskAny);

  { 分发结果（SubKind 见 VIEWS.md §2.2 表） }
  TBlockDispatch = record
    SubKind: TBlockSubKind;
    Renderer: TBlockRenderProc;
  end;

  TBlockRendererEntry = record
    Kind: TScrollbackKind;
    SubKind: TBlockSubKind;
    Proc: TBlockRenderProc;
  end;

  { 显式注册表：装配期写 / 运行期读；TUI 单线程，非线程安全 }
  TBlockRegistry = class
  strict private
    FEntries: array of TBlockRendererEntry;
  public
    procedure Register(AKind: TScrollbackKind; ASubKind: TBlockSubKind;
      ARenderer: TBlockRenderProc);
    function Unregister(AKind: TScrollbackKind;
      ASubKind: TBlockSubKind): Boolean;
    function Dispatch(const AB: TScrollbackBlock): TBlockDispatch;
    procedure Clear;
    function Count: Integer;
  end;

{ 显式生命周期（多实例隔离；nil 安全） }
function CreateBlockRegistry: TBlockRegistry;
procedure FreeBlockRegistry(var AReg: TBlockRegistry);

{ SubKind 判定（VIEWS.md §2.3；纯内容特征，不进模型） }
function SubKindOf(const AB: TScrollbackBlock): TBlockSubKind;

{ 枚举转串（调试/日志用；bskAny ↔ ''） }
function BlockSubKindToStr(ASubKind: TBlockSubKind): string;

{ 显式注入分发（AReg = nil → 内置默认，不触默认单例） }
function DispatchBlockIn(const AReg: TBlockRegistry;
  const AB: TScrollbackBlock): TBlockDispatch;

{ 默认单例委托（存量路径；新代码优先显式 TBlockRegistry + DispatchBlockIn）。
  G12 去向：书面保留 + 删版号（单例 + 下三委托 + 串重载同版号族）。
  保留理由：唯一生产调用方 render.pas:380 经 DispatchBlock 直连单例，
  render 族属 G11/G13 范围本刀禁碰，迁显式注入转 G13/G14；
  门测已迁 DispatchBlockIn（COMPAT 锁除外）。T4 去向删除，
  REMOVAL_IN 0.2.0（见 docs/tui/view-ruling.md COMPAT 删版号节）。 }
procedure RegisterBlockRenderer(AKind: TScrollbackKind;
  ASubKind: TBlockSubKind; ARenderer: TBlockRenderProc); overload;
  deprecated 'use explicit TBlockRegistry.Register + DispatchBlockIn (REMOVAL_IN 0.2.0)';
function UnregisterBlockRenderer(AKind: TScrollbackKind;
  ASubKind: TBlockSubKind): Boolean;
  deprecated 'use explicit TBlockRegistry.Unregister (REMOVAL_IN 0.2.0)';
{ 分发：块 → (SubKind, 渲染器)；未命中 → 内置默认 }
function DispatchBlock(const AB: TScrollbackBlock): TBlockDispatch;
  deprecated 'use DispatchBlockIn with explicit registry (REMOVAL_IN 0.2.0)';

{ COMPAT 一版：旧串注册转发，T4 去向删除，REMOVAL_IN 0.2.0
  （见 docs/tui/view-ruling.md COMPAT 删版号节） }
procedure RegisterBlockRenderer(AKind: TScrollbackKind;
  const ASubKind: string; ARenderer: TBlockRenderProc); overload; deprecated 'use enum RegisterBlockRenderer with TBlockSubKind (REMOVAL_IN 0.2.0)';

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

{ U7b：未知 tool 通用占位文本（含 tool 名回显，纯串不炸） }
function BlockFallbackText(const AToolName: string): string;
{ U7b：VTE 子集可视文本（去 CSI/SGR + 光标移动忽略 + \r 行首覆盖，纯串处理） }
function BlockVteVisible(const AText: string): string;

implementation

uses
  nextpas.core.text.conv,
  code888.tui.scrollback.viewport;

var
  GDefault: TBlockRegistry = nil;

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

{ diff 特征判定单源 viewport.HasDiffMarkers（本单元仅转发，不自研第二实现；
  T3 A4 边界冻结：投影（消息→块）与视口（块→行）装饰判据以 viewport 为单源，
  本转发保留一版 + deprecated 删版号，见 docs/tui/view-ruling.md） }
function HasDiffMarkers(const AB: TScrollbackBlock): Boolean; deprecated 'use viewport.HasDiffMarkers (REMOVAL_IN 0.2.0)';
begin
  Result := code888.tui.scrollback.viewport.HasDiffMarkers(AB);
end;

function CreateBlockRegistry: TBlockRegistry;
begin
  Result := TBlockRegistry.Create;
end;

procedure FreeBlockRegistry(var AReg: TBlockRegistry);
begin
  if AReg = nil then
    Exit;
  AReg.Free;
  AReg := nil;
end;

function SubKindOf(const AB: TScrollbackBlock): TBlockSubKind;
begin
  case AB.Kind of
    sbToolCall:
      { D5：调用行统一 tool（首行弱化即摘要；合成头行与投影摘要重复，
        死分支直接移除，渲染器过程保留供显式注册）。 }
      Exit(bskTool);
    sbAgent:
      if AB.IsThink or (AB.Title = 'thinking') then
        Exit(bskThinking)
      else if HasMermaidFence(AB) then
        Exit(bskMermaid)
      else
        Exit(bskText);
    sbToolResult:
      if code888.tui.scrollback.viewport.HasDiffMarkers(AB) then
        Exit(bskDiff)
      else
        Exit(bskTool);
    sbImage:
      Exit(bskImage);
    sbUser, sbSystem, sbError:
      Exit(bskText);
  end;
end;

function BlockSubKindToStr(ASubKind: TBlockSubKind): string;
begin
  case ASubKind of
    bskText: Result := 'text';
    bskTool: Result := 'tool';
    bskThinking: Result := 'thinking';
    bskDiff: Result := 'diff';
    bskMermaid: Result := 'mermaid';
    bskImage: Result := 'image';
    bskAny: Result := '';
  end;
end;

{ 旧串 → 枚举（仅 COMPAT 转发用；未知串收敛通配以保持可达） }
function CompatStrToSubKind(const ASubKind: string): TBlockSubKind;
begin
  if ASubKind = '' then
    Exit(bskAny);
  if ASubKind = 'text' then
    Exit(bskText);
  if ASubKind = 'tool' then
    Exit(bskTool);
  if ASubKind = 'thinking' then
    Exit(bskThinking);
  if ASubKind = 'diff' then
    Exit(bskDiff);
  if ASubKind = 'mermaid' then
    Exit(bskMermaid);
  if ASubKind = 'image' then
    Exit(bskImage);
  Result := bskAny;
end;

procedure TBlockRegistry.Register(AKind: TScrollbackKind;
  ASubKind: TBlockSubKind; ARenderer: TBlockRenderProc);
var
  L: TBlockRendererEntry;
begin
  if not Assigned(ARenderer) then
    Exit;
  L.Kind := AKind;
  L.SubKind := ASubKind;
  L.Proc := ARenderer;
  SetLength(FEntries, System.Length(FEntries) + 1);
  FEntries[High(FEntries)] := L;
end;

function TBlockRegistry.Unregister(AKind: TScrollbackKind;
  ASubKind: TBlockSubKind): Boolean;
var
  I, J: Integer;
begin
  if Self = nil then
    Exit(False);
  for I := System.Length(FEntries) - 1 downto 0 do
    if (FEntries[I].Kind = AKind) and (FEntries[I].SubKind = ASubKind) then
    begin
      for J := I to System.Length(FEntries) - 2 do
        FEntries[J] := FEntries[J + 1];
      SetLength(FEntries, System.Length(FEntries) - 1);
      Exit(True);
    end;
  Result := False;
end;

procedure TBlockRegistry.Clear;
begin
  if Self = nil then
    Exit;
  SetLength(FEntries, 0);
end;

function TBlockRegistry.Count: Integer;
begin
  if Self = nil then
    Exit(0);
  Result := System.Length(FEntries);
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
var
  I: Integer;
begin
  Result := nil;
  { 空行坏元数据只产占位行，不碰 Lines[0] }
  if (AB.ToolName <> '') and (System.Length(AB.Lines) = 0) then
  begin
    SetLength(Result, 1);
    Result[0].Text := BlockFallbackText(AB.ToolName);
    Result[0].Hint := blhDim;
    Exit;
  end;
  { sbToolCall 首行 '▶ name' 头弱化；D5 结果块摘要行（Lines[0]，ToolName
    非空）同律弱化；结果行默认（S5 按 Kind Soft） }
  SetLength(Result, System.Length(AB.Lines));
  for I := 0 to System.Length(AB.Lines) - 1 do
  begin
    Result[I].Text := BlockVteVisible(AB.Lines[I].Chars);
    Result[I].Hint := blhNormal;
  end;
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

{ file 系：头行 '✎ write' / '✎ edit' / '▸ read'（Header 强调） }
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

{ sbImage：占位空行流（渲染层按终端协议填充：像素=空格占位（循环末半块 ▀
  直写；kitty 原生直传待 core P5 回接），降级=元数据文本首行 + 空格） }
function RenderImageBlock(const AB: TScrollbackBlock): TBlockRenderLineArray;
begin
  Result := LinesAsFlow(AB);
end;

{ 内置默认映射（注册表优先） }
function BuiltinDispatch(const AB: TScrollbackBlock): TBlockDispatch;
begin
  Result.SubKind := SubKindOf(AB);
  case Result.SubKind of
    bskThinking: Result.Renderer := @RenderThinkingBlock;
    bskTool: Result.Renderer := @RenderToolBlock;
    bskMermaid: Result.Renderer := @RenderMermaidBlock;
    bskDiff: Result.Renderer := @RenderDiffBlock;
    bskImage: Result.Renderer := @RenderImageBlock;
    bskText, bskAny:
      Result.Renderer := @RenderTextBlock;
  end;
end;

function TBlockRegistry.Dispatch(const AB: TScrollbackBlock): TBlockDispatch;
var
  LSub: TBlockSubKind;
  I: Integer;
begin
  LSub := SubKindOf(AB);
  for I := System.Length(FEntries) - 1 downto 0 do
    if (FEntries[I].Kind = AB.Kind) and
      ((FEntries[I].SubKind = LSub) or
      (FEntries[I].SubKind = bskAny)) then
    begin
      Result.SubKind := LSub;
      Result.Renderer := FEntries[I].Proc;
      Exit;
    end;
  Result := BuiltinDispatch(AB);
end;

function DispatchBlockIn(const AReg: TBlockRegistry;
  const AB: TScrollbackBlock): TBlockDispatch;
begin
  if AReg <> nil then
    Result := AReg.Dispatch(AB)
  else
    Result := BuiltinDispatch(AB);
end;

procedure RegisterBlockRenderer(AKind: TScrollbackKind;
  ASubKind: TBlockSubKind; ARenderer: TBlockRenderProc);
begin
  if GDefault = nil then
    GDefault := TBlockRegistry.Create;
  GDefault.Register(AKind, ASubKind, ARenderer);
end;

function UnregisterBlockRenderer(AKind: TScrollbackKind;
  ASubKind: TBlockSubKind): Boolean;
begin
  if GDefault = nil then
    Exit(False);
  Result := GDefault.Unregister(AKind, ASubKind);
end;

function DispatchBlock(const AB: TScrollbackBlock): TBlockDispatch;
begin
  Result := DispatchBlockIn(GDefault, AB);
end;

procedure RegisterBlockRenderer(AKind: TScrollbackKind;
  const ASubKind: string; ARenderer: TBlockRenderProc);
begin
  RegisterBlockRenderer(AKind, CompatStrToSubKind(ASubKind), ARenderer);
end;

{ U7b 未知 tool 通用 fallback：坏元数据不炸整会话，只产占位行文本。
  Kind 级 fallback 已有 BuiltinDispatch 全覆盖（DispatchBlockIn 复用），
  此处只补 tool 名级回显，不造第二 Kind 分发。 }
function BlockFallbackText(const AToolName: string): string;
begin
  if AToolName = '' then
    Result := '◇ unknown tool · 原文已保留'
  else
    Result := '◇ ' + AToolName + ' · 未知工具原文直显';
end;

{ U7b VTE 子集：CSI 全去（SGR/光标移动同形）+ BEL 丢弃 + \r 行首覆盖。
  完整终端仿真缺面走 core 反哺注记，此处只做命令输出可读子集。 }
function BlockVteVisible(const AText: string): string;
var
  NoCsi: string;
  I, J, K, O, Start: Integer;
  Chunk, Seg, Buf: string;
begin
  NoCsi := '';
  I := 1;
  while I <= System.Length(AText) do
  begin
    if AText[I] = #27 then
    begin
      if (I + 1 <= System.Length(AText)) and (AText[I + 1] = '[') then
      begin
        J := I + 2;
        while (J <= System.Length(AText)) and
          not (AText[J] in ['A'..'Z', 'a'..'z']) do
          Inc(J);
        if J <= System.Length(AText) then
          I := J + 1
        else
          I := J;
        Continue;
      end;
      if I + 1 <= System.Length(AText) then
        I := I + 2
      else
        Inc(I);
      Continue;
    end;
    if AText[I] = #7 then
    begin
      Inc(I);
      Continue;
    end;
    NoCsi := NoCsi + AText[I];
    Inc(I);
  end;
  Result := '';
  Start := 1;
  for I := 1 to System.Length(NoCsi) + 1 do
    if (I > System.Length(NoCsi)) or (NoCsi[I] = #10) then
    begin
      Chunk := System.Copy(NoCsi, Start, I - Start);
      Start := I + 1;
      if (System.Length(Chunk) > 0) and
        (Chunk[System.Length(Chunk)] = #13) then
        System.Delete(Chunk, System.Length(Chunk), 1);
      Buf := '';
      K := 1;
      O := 1;
      while O <= System.Length(Chunk) + 1 do
        if (O > System.Length(Chunk)) or (Chunk[O] = #13) then
        begin
          Seg := System.Copy(Chunk, K, O - K);
          K := O + 1;
          for J := 1 to System.Length(Seg) do
            if J <= System.Length(Buf) then
              Buf[J] := Seg[J]
            else
              Buf := Buf + Seg[J];
          O := O + 1;
        end
        else
          Inc(O);
      if Result <> '' then
        Result := Result + #10;
      Result := Result + Buf;
    end;
end;

initialization
  GDefault := TBlockRegistry.Create;

finalization
  GDefault.Free;
  GDefault := nil;

end.
