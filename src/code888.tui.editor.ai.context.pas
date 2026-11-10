unit code888.tui.editor.ai.context;

{**
 * T7.2 L1 — 选区 ask-agent 的上下文打包（纯函数单源，零 IO / 零 provider）。
 *
 * 这是 code888 相对 nvim 的差异化：编辑器与 agent 同处一个会话，选中的
 * 代码可以直接作为 turn 输入，无需插件、外部进程或剪贴板中转。本单元只
 * 负责把「文件 / 语言 / 范围 / 选区文本 / 动作」打成结构化文本，由 UI 走
 * 既有 efRunRequest 通道送入同一个会话；不直连 provider、不做网络。
 *
 * 纪律：
 *   · 空选区 / 超限 / 非法动作一律拒绝（返回 False，UI 给明确提示）；
 *   · 选区文本经 fence 包裹：含 ``` 时降级为 ~~~，若同时含 ~~~ 则把
 *     其内部所有 ~~~ 打断为 "~~ ~"，避免提前闭合；不静默丢内容；
 *   · 所有动作字面量单源，命令面板与打包共用，避免漂移；
 *   · 结果长度有帽，防止把 1MiB 选区塞进 turn 撑爆上下文预算。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.text.replace;

const
  { 动作名（命令面板 / 打包 / 分派共用同一批字面量）。 }
  kEditorAiExplain = '/editor.aiExplain';
  kEditorAiTest = '/editor.aiTest';
  kEditorAiRewrite = '/editor.aiRewrite';

  { T7.3：诊断解释/修复动作（命令面板 / loop 分派共用同一批字面量）。 }
  kEditorAiDiagExplain = '/editor.aiDiagExplain';
  kEditorAiDiagFix = '/editor.aiDiagFix';

  { 选区文本帽：256 KiB（与补全窗口同量级，防止撑爆 turn 上下文）。 }
  kEditorAiMaxSelectionBytes = 256 * 1024;
  { 打包结果帽：文本 + 模板开销。 }
  kEditorAiMaxResultBytes = kEditorAiMaxSelectionBytes + 4096;

type
  TEditorAiAction = (eaaNone, eaaExplain, eaaTest, eaaRewrite);

  TEditorAiContext = record
    Path: string;
    Lang: string;
    StartLine: Integer;      { 0-based，与 core LineOfByte 同口径 }
    EndLine: Integer;
    SelectedText: string;
    Action: TEditorAiAction;
  end;

  { T7.3：一条诊断的扁平上下文（调用方从 TEditorProblem 填，避免本纯叶
    依赖 editor.problems 造成逆层）。AFix=True = 请求修复补丁（agent 回复
    经 T7.1 L3 自动进审阅）；False = 只要解释文本。 }
  TEditorAiDiagContext = record
    Path: string;
    Lang: string;
    Line: Integer;           { LSP 0-based }
    Character: Integer;
    Severity: string;        { error/warning/information/hint }
    Source: string;
    Code: string;
    Message: string;
    LineText: string;        { 诊断所在源码行（可空） }
    Fix: Boolean;
  end;

{ 命令名 → 动作；未知 = eaaNone。 }
function EditorAiActionOf(const AName: string): TEditorAiAction;
{ 动作 → 标题/指令行文（单源）。 }
function EditorAiActionTitle(AAction: TEditorAiAction): string;
function EditorAiActionInstruction(AAction: TEditorAiAction): string;

{ 打包：返回是否成功（空选区 / 超限 / 非法动作 = False 且 AResult=''）。 }
function EditorAiBuildContext(const ACtx: TEditorAiContext;
  out AResult: string): Boolean;

{ T7.3：诊断 → agent 请求（解释文本 / 修复 patch）。空消息 / 空路径 /
  超帽一律拒绝（False + AResult=''），不静默发空 turn；诊断文本与源码行
  均经 EditorAiFence 防 ``` 注入，与选区上下文同一单源。 }
function EditorAiBuildDiagContext(const ACtx: TEditorAiDiagContext;
  out AResult: string): Boolean;

{ 独立可读：把选区文本安全 fence 化（防 ``` 冲突、去尾换行）。 }
function EditorAiFence(const AText: string): string;

{ T7.1 L1：从 agent 回复里抽出第一个 fenced 代码块（```diff / ```patch /
  ``` 或 ~~~ 三形；去 fence 行与尾换行）。`EditorAiActionInstruction` 已要求
  「以补丁或完整代码块返回」，此函数就是该契约的消费端：agent 文本 →
  patch 文本 → `editor.ai.patch.EditorAiProposalParse` → 审阅 → 应用。
  无代码块 / 空块 / 未闭合 → False 且 AResult=''（fail-soft，不把解释性
  文字误当补丁）。零 IO、零分配放大。 }
function EditorAiExtractPatch(const AAgentText: string;
  out AResult: string): Boolean;

implementation

function EditorAiActionOf(const AName: string): TEditorAiAction;
begin
  if AName = kEditorAiExplain then
    Exit(eaaExplain);
  if AName = kEditorAiTest then
    Exit(eaaTest);
  if AName = kEditorAiRewrite then
    Exit(eaaRewrite);
  Result := eaaNone;
end;

function EditorAiActionTitle(AAction: TEditorAiAction): string;
begin
  case AAction of
    eaaExplain: Result := '解释选中代码';
    eaaTest: Result := '为选中代码生成测试';
    eaaRewrite: Result := '改写选中代码';
  else
    Result := '';
  end;
end;

function EditorAiActionInstruction(AAction: TEditorAiAction): string;
begin
  case AAction of
    eaaExplain: Result := '请解释下面这段代码的作用、关键分支与潜在问题。';
    eaaTest: Result := '请为下面这段代码生成覆盖主要分支的单元测试，' +
      '说明每个用例的意图。';
    eaaRewrite: Result := '请给出下面这段代码的改写版本（更清晰、' +
      '保持行为不变），以补丁或完整代码块返回，并说明改动理由。';
  else
    Result := '';
  end;
end;

function EditorAiFence(const AText: string): string;
begin
  { 选区内若含 ``` fence，降级为 ~~~ 避免提前闭合；两者都含时把选区内
    所有 ~~~ 打断为 "~~ ~"（ReplaceSinglePattern = 全部非重叠替换、不回扫），
    不静默丢内容。 }
  if System.Pos('```', AText) = 0 then
    Exit('```' + #10 + AText + #10 + '```');
  Result := '~~~' + #10 + AText + #10 + '~~~';
  if System.Pos('~~~', AText) <> 0 then
    Result := '~~~' + #10 +
      ReplaceSinglePattern(AText, '~~~', '~~ ~') + #10 + '~~~';
end;

function EditorAiBuildDiagContext(const ACtx: TEditorAiDiagContext;
  out AResult: string): Boolean;
begin
  AResult := '';
  Result := False;
  if (ACtx.Path = '') or (Trim(ACtx.Message) = '') then
    Exit;
  if (System.Length(ACtx.Message) > kEditorAiMaxSelectionBytes) or
     (System.Length(ACtx.LineText) > kEditorAiMaxSelectionBytes) then
    Exit;
  if ACtx.Fix then
    AResult := '[编辑器诊断 · 请求修复]'#10
  else
    AResult := '[编辑器诊断 · 请求解释]'#10;
  AResult := AResult +
    '文件: ' + ACtx.Path + #10 +
    '语言: ' + ACtx.Lang + #10 +
    '位置: 第 ' + IntToStr(ACtx.Line + 1) + ' 行 第 ' +
      IntToStr(ACtx.Character + 1) + ' 列'#10 +
    '严重度: ' + ACtx.Severity + #10;
  if ACtx.Source <> '' then
    AResult := AResult + '来源: ' + ACtx.Source + #10;
  if ACtx.Code <> '' then
    AResult := AResult + '代码: ' + ACtx.Code + #10;
  AResult := AResult + #10 + '诊断信息:'#10 +
    EditorAiFence(ACtx.Message) + #10;
  if ACtx.LineText <> '' then
    AResult := AResult + #10 + '相关源码行:'#10 +
      EditorAiFence(ACtx.LineText) + #10;
  if ACtx.Fix then
    AResult := AResult + #10 +
      '请给出修复方案，并以 ```diff 代码块返回可用于当前文件的 unified patch' +
      '（含 --- / +++ / @@ 头）；若无把握修复，只回解释文字不要编造补丁。';
  if System.Length(AResult) > kEditorAiMaxResultBytes then
  begin
    AResult := '';
    Exit;
  end;
  Result := True;
end;

function EditorAiExtractPatch(const AAgentText: string;
  out AResult: string): Boolean;
var
  LLines: TStringArray;
  LBodyLines: TStringArray;
  LI, LFenceLen, LStart, LN, LLineLen, LBodyCount, LTotal, LPos, LB: Integer;
  LLine, LFence: string;
  LInBlock: Boolean;
begin
  AResult := '';
  Result := False;
  if AAgentText = '' then
    Exit;
  { 与 core 的 TStringArray 口径一致：按 LF 切行，容忍 CRLF（去尾 CR）。
    两遍线性（先数 LF 一次预分配 + Copy 切片），取代旧的逐字符
    `LAcc := LAcc + ch` 累加（每行可能重分配，长 agent 回复 O(n^2)）。
    零新依赖：不引 tools.patch（其依赖面含 fs/json，会压重 L0 纯叶），
    也不用 core SplitString（它跳过空段，与 patch 文本保真冲突）。 }
  LN := 1;
  for LI := 1 to System.Length(AAgentText) do
    if AAgentText[LI] = #10 then
      Inc(LN);
  LLines := nil;
  System.SetLength(LLines, LN);
  LStart := 1;
  LN := 0;
  for LI := 1 to System.Length(AAgentText) + 1 do
    if (LI > System.Length(AAgentText)) or (AAgentText[LI] = #10) then
    begin
      LLine := System.Copy(AAgentText, LStart, LI - LStart);
      if (LLine <> '') and (LLine[System.Length(LLine)] = #13) then
        System.SetLength(LLine, System.Length(LLine) - 1);
      LLines[LN] := LLine;
      Inc(LN);
      LStart := LI + 1;
    end;
  LInBlock := False;
  LFence := '';
  LBodyLines := nil;
  LBodyCount := 0;
  LI := 0;
  while LI <= System.High(LLines) do
  begin
    LLine := LLines[LI];
    Inc(LI);
    if not LInBlock then
    begin
      if (System.Length(LLine) >= 3) and
        ((System.Copy(LLine, 1, 3) = '```') or
         (System.Copy(LLine, 1, 3) = '~~~')) then
      begin
        LFence := System.Copy(LLine, 1, 3);
        LInBlock := True;
        LBodyCount := 0;
      end;
      Continue;
    end;
    { 闭合行：行首恰好是同形 fence（可带尾空白），不认混形。 }
    LFenceLen := System.Length(LLine);
    while (LFenceLen > 0) and (LLine[LFenceLen] = ' ') do
      Dec(LFenceLen);
    if (LFenceLen = 3) and (System.Copy(LLine, 1, 3) = LFence) then
    begin
      { 块内每个内容行都带自己的 LF（含最后一行）；闭合行本身不贡献内容。
        逐行 Copy 到预分配结果串，零 `+` 累加、零逐行重分配。 }
      LTotal := 0;
      for LB := 0 to LBodyCount - 1 do
        Inc(LTotal, System.Length(LBodyLines[LB]) + 1);
      System.SetLength(AResult, LTotal);
      LPos := 1;
      for LB := 0 to LBodyCount - 1 do
      begin
        LLineLen := System.Length(LBodyLines[LB]);
        if LLineLen > 0 then
          System.Move(LBodyLines[LB][1], AResult[LPos], LLineLen);
        Inc(LPos, LLineLen);
        AResult[LPos] := #10;
        Inc(LPos);
      end;
      Result := AResult <> '';
      Exit;   { 只取第一个完整代码块，不拼后续解释文字 }
    end;
    if LBodyCount >= System.Length(LBodyLines) then
      System.SetLength(LBodyLines, LBodyCount * 2 + 8);
    LBodyLines[LBodyCount] := LLine;
    Inc(LBodyCount);
  end;
  { 未闭合 / 空块：fail-soft，AResult 保持 ''。 }
end;

function EditorAiBuildContext(const ACtx: TEditorAiContext;
  out AResult: string): Boolean;
var
  LFence, LInstr, LTitle: string;
begin
  AResult := '';
  Result := False;
  { 非法动作 / 空路径 / 空选区 / 超限：明确拒绝，不静默发空 turn。 }
  if ACtx.Action = eaaNone then
    Exit;
  if (ACtx.Path = '') or (ACtx.SelectedText = '') then
    Exit;
  if System.Length(ACtx.SelectedText) > kEditorAiMaxSelectionBytes then
    Exit;
  if (ACtx.StartLine < 0) or (ACtx.EndLine < ACtx.StartLine) then
    Exit;
  LInstr := EditorAiActionInstruction(ACtx.Action);
  LTitle := EditorAiActionTitle(ACtx.Action);
  if (LInstr = '') or (LTitle = '') then
    Exit;
  LFence := EditorAiFence(ACtx.SelectedText);
  AResult := '[编辑器选区上下文]' + #10 +
    '文件: ' + ACtx.Path + #10 +
    '语言: ' + ACtx.Lang + #10 +
    '范围: 第 ' + IntToStr(ACtx.StartLine + 1) + ' 行 - 第 ' +
      IntToStr(ACtx.EndLine + 1) + ' 行' + #10 +
    '动作: ' + LTitle + #10 + #10 +
    LInstr + #10 + #10 + LFence;
  if System.Length(AResult) > kEditorAiMaxResultBytes then
  begin
    AResult := '';
    Exit;
  end;
  Result := True;
end;

end.
