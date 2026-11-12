{ 刀 8（S45j）—— 确认框纯绘制面：标题 / 理由 / 输入 / 反馈 / 动作 / 拒绝
  六件 + 整框。

  持有什么：**什么都不持**。拒因与工具元信息都是形参。
  不持什么：拒因解析（单源在 `session.state`）、键路判据（`session.input`）。

  纯度：文案与行几何在本单元；答应的产出走 `session.input` 的纯面。
}
unit code888.tui.session.view.confirm;

interface

uses
  code888.protocol.types,
  code888.tui.port,
  code888.tui.session.view.geom,
  code888.tui.session.view.modal,
  code888.tui.theme,
  nextpas.core.tui.buffer;

{ 确认框标题纯函数（doom-loop 展示名映射 + 前缀；截断由调用方按盒宽做）。
  P3-bptui：断点命中展示为 ' 确认 · 断点 <id>'（协议值不变，只改展示）。 }
function SessionViewConfirmTitle(const ATool: string): string;

{ 确认框理由行纯函数（原文直出；截断口径仍由调用方 ClipToWidth 单点执行）。 }
function SessionViewConfirmReasonText(const AReason: string): string;

{ 确认框理由输入行纯函数（'> ' + 理由 + 光标；截断仍由调用方单点执行）。 }
function SessionViewConfirmInputText(const AFeedback: string): string;

function SessionViewConfirmActionRow: string;
{ P3-bptui：断点命中动作行纯函数（'放行一次/阻断本次'二选项，无 [a]；
  与键路吞 a/桥拒 Always 同判据；行数与常规行一致，几何零变）。 }
function SessionViewConfirmBpActionRow: string;

procedure SessionViewConfirmRows(ABuf: TBuffer; AX, AY, AContentW: Integer;
  const ATool, AReason, AFeedback: string; AFeedbackMode: Boolean;
  const ATheme: TTuiTheme);

implementation

function SessionViewConfirmTitle(const ATool: string): string;
begin
  if ATool = '__doom_loop__' then
    Result := ' 确认 · doom-loop'
  else if IsBreakpointHitTool(ATool) then
    Result := ' 确认 · 断点 ' + BreakpointHitIdOf(ATool)
  else
    Result := ' 确认 · ' + ATool;
end;

function SessionViewConfirmReasonText(const AReason: string): string;
begin
  Result := AReason;
end;

function SessionViewConfirmInputText(const AFeedback: string): string;
begin
  Result := '> ' + AFeedback + '_';
end;

function SessionViewConfirmActionRow: string;
begin
  Result := ' [y] 批准   [a] 总是允许   [n] 拒绝(附理由) ';
end;

function SessionViewConfirmBpActionRow: string;
begin
  Result := ' [y] 放行一次   [n] 阻断本次 ';
end;

procedure SessionViewConfirmRows(ABuf: TBuffer; AX, AY, AContentW: Integer;
  const ATool, AReason, AFeedback: string; AFeedbackMode: Boolean;
  const ATheme: TTuiTheme);
var
  LRow: Integer;
begin
  LRow := AY;
  SessionViewModalPopupRow(ABuf, AX, LRow,
    SessionViewConfirmReasonText(AReason), AContentW, False, True, ATheme);
  Inc(LRow);
  if AFeedbackMode then
  begin
    { 拒绝理由行；'Enter=提交拒绝 Esc=直接拒绝' 由 modal footer 单源画，
      旧实现在内容区又画一遍导致同一提示出现两次。 }
    SessionViewModalPopupRow(ABuf, AX, LRow,
      SessionViewConfirmInputText(AFeedback), AContentW, True, False, ATheme);
    Exit;
  end;
  if IsBreakpointHitTool(ATool) then
    SessionViewModalPopupRow(ABuf, AX, LRow,
      SessionViewConfirmBpActionRow, AContentW, True, False, ATheme)
  else
    SessionViewModalPopupRow(ABuf, AX, LRow,
      SessionViewConfirmActionRow, AContentW, True, False, ATheme);
  { R-B30：不再画第二份 'Enter=批准 Esc=拒绝'——footer 已有；断点场景
    旧行还会显示错误的批准/拒绝词义（footer 是放行一次/阻断本次）。 }
end;

end.
