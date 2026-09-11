unit code888.tui.session.clipboard;

{**
 * 复制策略单源（session 纯侧剥离）。
 * 载荷上限/反馈文案/record 构造由此唯一承载；session 仅薄转发保 API。
 * 上限单源 CODE888_TUI_OSC52_MAX_BYTES。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.clipboard,
  code888.tui.app.status;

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

implementation

uses
  nextpas.core.base,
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

end.
