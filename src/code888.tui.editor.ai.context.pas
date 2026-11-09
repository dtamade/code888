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

{ 命令名 → 动作；未知 = eaaNone。 }
function EditorAiActionOf(const AName: string): TEditorAiAction;
{ 动作 → 标题/指令行文（单源）。 }
function EditorAiActionTitle(AAction: TEditorAiAction): string;
function EditorAiActionInstruction(AAction: TEditorAiAction): string;

{ 打包：返回是否成功（空选区 / 超限 / 非法动作 = False 且 AResult=''）。 }
function EditorAiBuildContext(const ACtx: TEditorAiContext;
  out AResult: string): Boolean;

{ 独立可读：把选区文本安全 fence 化（防 ``` 冲突、去尾换行）。 }
function EditorAiFence(const AText: string): string;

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
