unit code888.tui.session.clipboard;

{**
 * 复制策略单源（session 纯侧剥离）。
 * 载荷上限/反馈文案/record 构造/复制编排决策由此唯一承载；
 * session 仅持锁执行（测试钩子调用 / core 真发射 / hint 落账），
 * 不新增复制语义。上限单源 CODE888_TUI_OSC52_MAX_BYTES，
 * hint 时长单源 CODE888_TUI_COPY_HINT_SEC。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.clipboard,
  code888.tui.app.status;

type
  { 复制出口决策（CopyToClipboard 分支单源；持有者据此执行唯一副作用，
    facet 自身不触钩子不碰 fd，纯决策零副作用）。 }
  TuiCopyEmitKind = (ckeReject, ckeSink, ckeCore);

function TuiClipboardEligible(AMethod: TClipboardMethod; const AText: string): Boolean;
function TuiCopyHintText(const AMethod: TClipboardMethod; const AText: string;
  const AEligible, ADelivered: Boolean): string;
function TuiBuildClipboard(AMethod: TClipboardMethod;
  ATmuxPassthrough: Boolean): TClipboard;
{ 实例设置解析单源（session.ApplyClipboard 唯一调用）：一次 Detect 取全量，
  显式 osc52 在 tmux 内同样需要 DCS 信封（开关独立于 setting 选择，刀 53）；
  零拷贝（out 参数，无堆分配），无资源持有，Detect 异常直接透传。 }
procedure TuiResolveClipboardSetting(const ASetting: TClipboardSetting;
  out AMethod: TClipboardMethod; out ATmuxPassthrough: Boolean);
{ 复制出口决策（eligibility + 钩子有无 → 三分支；reject/sink 分支附带
  落账 hint，core 分支 hint 空待真发射结果回填。持有者不得自造分支）。 }
function TuiCopyDecide(AMethod: TClipboardMethod; const AText: string;
  AHasSink: Boolean; out AHint: string): TuiCopyEmitKind;
{ core 真发射结果回填 hint（Delivered 映射三态反馈；与 Decide 的 sink
  hint 同文案单源 TuiCopyHintText）。 }
function TuiCopyHintDelivered(AMethod: TClipboardMethod; const AText: string;
  ADelivered: Boolean): string;
{ hint 过期时刻（写入时刻 + 时长单源；持有者整体赋回 Until 字段）。 }
function TuiCopyHintUntil(ANowSec: Double): Double;
{ hint 过期翻转（恰到期清空并返回 True 一次；判定单源复用 session.state
  SessionHintExpired，语义同 grok show_toast 新替旧）。 }
function TuiCopyHintAdvance(var AHint: string; ANowSec,
  AUntil: Double): Boolean;

implementation

uses
  nextpas.core.base,
  code888.tui.session.state,
  code888.version;

function TuiClipboardEligible(AMethod: TClipboardMethod; const AText: string): Boolean;
begin
  case AMethod of
    cmOSC52: Result := (AText <> '') and (Length(AText) <= CODE888_TUI_OSC52_MAX_BYTES);
    cmExternal: Result := AText <> '';
    else Result := False;
  end;
end;

function TuiCopyHintText(const AMethod: TClipboardMethod; const AText: string;
  const AEligible, ADelivered: Boolean): string;
begin
  if AText = '' then
    Exit('');
  if not AEligible then
  begin
    if AMethod = cmNone then
      Exit('');
    Exit('已取消：超 ' + IntToStr(CODE888_TUI_OSC52_MAX_BYTES) + ' 字节上限');
  end;
  if not ADelivered then
    Exit('复制失败');
  if AMethod = cmOSC52 then
    Result := '已复制 ' + IntToStr(System.Length(AText)) +
      ' 字节 · 请验证粘贴'
  else
    Result := '✓ 已复制 ' + IntToStr(System.Length(AText)) + ' 字节';
end;

function TuiBuildClipboard(AMethod: TClipboardMethod;
  ATmuxPassthrough: Boolean): TClipboard;
begin
  Result := Default(TClipboard);
  Result.Method := AMethod;
  Result.TmuxPassthrough := ATmuxPassthrough;
end;

procedure TuiResolveClipboardSetting(const ASetting: TClipboardSetting;
  out AMethod: TClipboardMethod; out ATmuxPassthrough: Boolean);
var
  LDetect: TClipboard;
begin
  LDetect := TClipboard.Detect;
  case ASetting of
    csOsc52: AMethod := cmOSC52;
    csExternal: AMethod := cmExternal;
    csOff: AMethod := cmNone;
    else AMethod := LDetect.Method;
  end;
  ATmuxPassthrough := LDetect.TmuxPassthrough;
end;

function TuiCopyDecide(AMethod: TClipboardMethod; const AText: string;
  AHasSink: Boolean; out AHint: string): TuiCopyEmitKind;
begin
  if not TuiClipboardEligible(AMethod, AText) then
  begin
    AHint := TuiCopyHintText(AMethod, AText, False, False);
    Exit(ckeReject);
  end;
  if AHasSink then
  begin
    AHint := TuiCopyHintText(AMethod, AText, True, True);
    Exit(ckeSink);
  end;
  AHint := '';
  Result := ckeCore;
end;

function TuiCopyHintDelivered(AMethod: TClipboardMethod; const AText: string;
  ADelivered: Boolean): string;
begin
  Result := TuiCopyHintText(AMethod, AText, True, ADelivered);
end;

function TuiCopyHintUntil(ANowSec: Double): Double;
begin
  Result := ANowSec + CODE888_TUI_COPY_HINT_SEC;
end;

function TuiCopyHintAdvance(var AHint: string; ANowSec,
  AUntil: Double): Boolean;
begin
  Result := SessionHintExpired(AHint, ANowSec, AUntil);
  if Result then
    AHint := '';
end;

end.
