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
  { 剪贴板通道装配（值语义；发布层注入 Detect）。
    Method = 释放通道（默认 cmNone）；TmuxPassthrough = tmux DCS 信封开关
    （ApplyClipboard 镜像 core Detect.TmuxPassthrough）。 }
  TSessionClipboardCfg = record
    Method: TClipboardMethod;
    TmuxPassthrough: Boolean;
  end;
  { 复制结果瞬态 hint 装配（值语义；状态行前插段）。
    Hint = 反馈文本（'' = 无）；UntilSec = 过期时刻（写入时钟 + 时长单源；
    loop AdvanceCopyHint 过期翻转驱动重渲）。 }
  TSessionCopyHint = record
    Hint: string;
    UntilSec: Double;
  end;

{ 通道装配初值（cmNone 静默；与会话构造旧初值一致）。 }
procedure SessionClipboardCfgInit(var ACfg: TSessionClipboardCfg);
{ 设置注入（一次 Detect 取全量；零拷贝 out 语义内聚此处；无资源持有，
  Detect 异常直接透传）。 }
procedure SessionClipboardCfgApply(var ACfg: TSessionClipboardCfg;
  const ASetting: TClipboardSetting);
{ hint 装配初值（无 hint）。 }
procedure SessionCopyHintInit(var AHint: TSessionCopyHint);
{ hint 写入（新替旧；过期时刻 = 写入时钟 + 时长单源）。 }
procedure SessionCopyHintWrite(var AHint: TSessionCopyHint;
  const AText: string; ANowSec: Double);
{ hint 过期翻转（恰到期清空并返回 True 一次；判定复用 state 面）。 }
function SessionCopyHintAdvance(var AHint: TSessionCopyHint;
  ANowSec: Double): Boolean;

{ ── T4.3 统一剪贴板路由（纯判据单源，与 TuiCopyDecide 同层） ──
  读侧三路：系统外部命令链优先 → core 内建 FClipboard 兜底 → 都不可得。
  三仓裁决（CONTRACT §72/§115）：OSC52 读零命中，不实现 OSC52 读；
  「写侧三通道 + 读侧 external 链 + 内建兜底」。本层零 IO：文本与
  「可得性」由编排层传入，纯函数只做选择与路由。 }
type
  TuiClipboardReadKind = (rkSystem, rkInternal, rkEmpty);
  { 粘贴焦点（调用方把 TEditorBarKind 投影到此，避免纯层反向依赖 findbar） }
  TuiClipboardPasteFocus = (cpfBody, cpfFindBar, cpfGotoBar);
  TuiClipboardPasteTarget = (cptField, cptReplaceSelection, cptInsertCaret);

{ 读路径决策：系统可得且文本非空 → rkSystem；否则内建可得且非空 →
  rkInternal；否则 rkEmpty。AText = 选中路的文本（rkEmpty 时为空）。
  ASysAvailable/AInternalAvailable 由编排层按能力探测注入。 }
function TuiClipboardReadDecide(const ASysText, AInternalText: string;
  ASysAvailable, AInternalAvailable: Boolean;
  out AText: string): TuiClipboardReadKind;

{ 焦点路由：栏开 → 写当前字段；正文有选区 → 替换选区；正文无选区 →
  插 caret。纯枚举，无副作用（执行面在 TEditorPageCtl.PasteText）。 }
function TuiClipboardPasteRoute(AFocus: TuiClipboardPasteFocus;
  AHasSelection: Boolean): TuiClipboardPasteTarget;

{ 读 + 取最终文本一步式（宿主唯一调用面）：内部转发 ReadDecide，
  rkEmpty → False + 空文本，不抛不静默（调用方可据此落 hint）。 }
function TuiClipboardPasteText(const ASysText, AInternalText: string;
  ASysAvailable, AInternalAvailable: Boolean;
  out AText: string): TuiClipboardReadKind;

{ 刀 48：载荷是否可复制（纯函数）——cmNone 恒不可；cmOSC52 受上限
  （锚 codex OSC52_MAX_RAW_BYTES；超限拒绝防淹没终端）；cmExternal 不限。 }
function TuiClipboardEligible(AMethod: TClipboardMethod; const AText: string): Boolean;
{ 刀 50：复制结果反馈文案（纯函数）——grok ClipboardDelivery 三态本地化：
  eligible+delivered+cmOSC52 → '已复制 N 字节 · 请验证粘贴'（OSC52 发射后
  终端支持未知 = Unverified 语义）；eligible+delivered 其余 → '✓ 已复制
  N 字节'；eligible+未 delivered → '复制失败'；不合格且非 cmNone → 超上限
  取消（唯一不合格原因）；空载荷（单击清选区交互噪声）与 cmNone（显式
  off / 探测失败）→ '' 静默。N = Length(AText) 字节数。 }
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

procedure SessionClipboardCfgInit(var ACfg: TSessionClipboardCfg);
begin
  ACfg.Method := cmNone;
  ACfg.TmuxPassthrough := False;
end;

procedure SessionClipboardCfgApply(var ACfg: TSessionClipboardCfg;
  const ASetting: TClipboardSetting);
begin
  TuiResolveClipboardSetting(ASetting, ACfg.Method, ACfg.TmuxPassthrough);
end;

procedure SessionCopyHintInit(var AHint: TSessionCopyHint);
begin
  AHint.Hint := '';
  AHint.UntilSec := 0;
end;

procedure SessionCopyHintWrite(var AHint: TSessionCopyHint;
  const AText: string; ANowSec: Double);
begin
  AHint.Hint := AText;
  AHint.UntilSec := TuiCopyHintUntil(ANowSec);
end;

function SessionCopyHintAdvance(var AHint: TSessionCopyHint;
  ANowSec: Double): Boolean;
begin
  Result := SessionHintExpired(AHint.Hint, ANowSec, AHint.UntilSec);
  if Result then
    AHint.Hint := '';
end;


{ ── T4.3 统一剪贴板路由（纯函数实现） ── }

function TuiClipboardReadDecide(const ASysText, AInternalText: string;
  ASysAvailable, AInternalAvailable: Boolean;
  out AText: string): TuiClipboardReadKind;
begin
  AText := '';
  if ASysAvailable and (ASysText <> '') then
  begin
    AText := ASysText;
    Exit(rkSystem);
  end;
  if AInternalAvailable and (AInternalText <> '') then
  begin
    AText := AInternalText;
    Exit(rkInternal);
  end;
  Result := rkEmpty;
end;

function TuiClipboardPasteRoute(AFocus: TuiClipboardPasteFocus;
  AHasSelection: Boolean): TuiClipboardPasteTarget;
begin
  case AFocus of
    cpfFindBar, cpfGotoBar:
      Result := cptField;               { 栏开：只写当前字段，正文零变化 }
  else
    if AHasSelection then
      Result := cptReplaceSelection
    else
      Result := cptInsertCaret;
  end;
end;

function TuiClipboardPasteText(const ASysText, AInternalText: string;
  ASysAvailable, AInternalAvailable: Boolean;
  out AText: string): TuiClipboardReadKind;
begin
  Result := TuiClipboardReadDecide(ASysText, AInternalText,
    ASysAvailable, AInternalAvailable, AText);
end;

end.
