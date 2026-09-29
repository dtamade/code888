{**
 * tui.session.escarm — Esc 双击 arm + 草稿 stash 纯决策（t13w）。
 *
 * 本单元零状态、零副作用：arm/stash 记录由持有者（TuiSession）自持，
 * 本单元只回答「给定输入与记录，该做什么」。时间一律由调用方以 Double
 * 秒传入（会话时钟 `FClock.NowSec`），本单元不读钟——reducer 纯、keyroute
 * 借钟，判据才能单测。
 *
 * 对照 grok-build（借 arm+TTL+stash 义；拒其落盘/多条）：
 * `app_view.rs:435-440` ArmPending{action,shortcut,label,ttl} +
 * `463-471` PendingAction{action,shortcut,label,expires_at} +
 * `474-478` TTL 800ms（`esc_double_press_ttl()`，`GROK_ESC_DOUBLE_PRESS_MS`
 * 覆盖，钳 1..60000）+ `prompt.rs:784-791` idle 非空才 arm +
 * `2332-2350` 同键未过期则发射、他键清、tick 过期清 +
 * `prompt_stash.rs:10-25` StashCause{Chord,ClearedDraft} + 单槽覆盖 +
 * `61-81` stash 全文 + `clear_history()` 断 undo。
 * 拒绝：codex「Esc 永不清、无 arm」（`chat_composer.rs:3439-3501`）——本仓
 * Esc 是逐层后退键，清 composer 这一档保留；opencode 落盘 50 条 stash/history
 *（`stash.tsx:15`/`history.tsx:30`）——本仓内存单槽（持久化另起一刀）。
 *}

{$mode objfpc}{$H+}

unit code888.tui.session.escarm;

interface

const
  { arm 有效期（秒）。与 grok `ESC_DOUBLE_PRESS_TTL` 同值 800ms：
    turn 结束 grace（若将来加）必须大于它，见 grok `prompt.rs:733-736`
    `ESC_CANCEL_REWIND_GRACE = 1000ms` 的注记。 }
  kEscArmTTL: Double = 0.8;

type
  { arm + stash 记录（值语义；持有者自持，帧间不进 reducer）。Stash 只存
    全文（光标不存——召回落末尾；图片占位符是文本的一部分，随文进出）。 }
  TSessionEscArm = record
    Armed: Boolean;     { 第一按 Esc 已标记，待第二按确认 }
    ArmedAt: Double;    { 标记时刻（秒，与持有者时钟同源） }
    Stash: string;      { 槽内草稿全文 }
    HasStash: Boolean;  { 槽非空 }
  end;

  { Esc 在 arm 段的唯一动作。eaoPass = 不归本段（落回 taEscape 阶梯）；
    eaoArm = 第一按（只标记，不删字，零 effect）；eaoFire = 第二按
    （确认，调用方先 stash 再清，同样零 effect——清走编辑器直写）。 }
  TSessionEscArmOp = (eaoPass, eaoArm, eaoFire);

  { Ctrl+S 的 stash 开关的唯一动作。stoNoop = 空按（吞键防编辑器插字符）；
    stoStash = 有字→进槽并清空；stoPop = 无字有槽→召回并清槽。 }
  TSessionStashOp = (stoNoop, stoStash, stoPop);

{ 记录初值（未标记、无槽）。 }
procedure SessionEscArmInit(var AArm: TSessionEscArm);
{ 仅解标记（槽保留——arm 过期/他键/取回都不丢槽，槽只被覆盖与取出清）。 }
procedure SessionEscArmDisarm(var AArm: TSessionEscArm);
{ 标记是否过期（未标记恒 False；临界用 >，等于 TTL 仍算有效）。 }
function SessionEscArmExpired(ANow, AArmedAt: Double): Boolean;
{ 标记是否有效（已标记且未过期）。 }
function SessionEscArmActive(const AArm: TSessionEscArm;
  ANow: Double): Boolean;
{ Esc 判据（AComposerTarget = 本按若落回阶梯是否命中 etComposer，即
  空闲 + 草稿非空；调用方按 reducer 同源算出，不在本单元重复）。
  非目标 ⇒ Pass；已有效标记 ⇒ Fire；其余（含过期）⇒ Arm。 }
function SessionEscArmEscOp(AComposerTarget: Boolean;
  const AArm: TSessionEscArm; ANow: Double): TSessionEscArmOp;
{ 草稿进槽（覆盖旧槽；空串也进——调用方保证非空才调，空进槽无意义但无害）。 }
procedure SessionEscArmPutStash(var AArm: TSessionEscArm;
  const AText: string);
{ 草稿取回（有槽 ⇒ 出槽 + 清槽 + 顺带解标记；无槽 ⇒ False）。 }
function SessionEscArmTakeStash(var AArm: TSessionEscArm;
  out AText: string): Boolean;
{ Ctrl+S 开关判据（AHasText = 编辑器真值非空；AHasStash = 槽非空）。
  有字 ⇒ Stash；无字有槽 ⇒ Pop；其余 ⇒ Noop（吞键）。 }
function SessionStashOp(AHasText, AHasStash: Boolean): TSessionStashOp;
{ arm 提示行（armed 才有文；按宽截断，0 宽回空串，与 HintText 同口径）。
  渲染面：hint 带宽 = whole `ALayout.Hint.Width`（200 列级），确认串 28 列级
  恒能完整落下；探针 `RowAsString` 整行读回同一串。
  `kHintNoClip`：整串直取哨兵（调用方随后按显示列 `ClipToWidth` 自行收敛；
  宽传布局矩形宽会触发本函数的字节截断，中文串拦腰即断——t13x 门测 70 列
  窄屏即现形，故此处只给串、不收敛）。 }
const
  kHintNoClip = 1000000;
function SessionEscArmHintText(AWidth: Integer): string;
{ 召回提示行（composer 空且有槽才有文；同上口径）。 }
function SessionStashRecallHintText(AWidth: Integer): string;

implementation

procedure SessionEscArmInit(var AArm: TSessionEscArm);
begin
  AArm.Armed := False;
  AArm.ArmedAt := 0;
  AArm.Stash := '';
  AArm.HasStash := False;
end;

procedure SessionEscArmDisarm(var AArm: TSessionEscArm);
begin
  AArm.Armed := False;
end;

function SessionEscArmExpired(ANow, AArmedAt: Double): Boolean;
begin
  Result := (ANow - AArmedAt) > kEscArmTTL;
end;

function SessionEscArmActive(const AArm: TSessionEscArm;
  ANow: Double): Boolean;
begin
  Result := AArm.Armed and not SessionEscArmExpired(ANow, AArm.ArmedAt);
end;

function SessionEscArmEscOp(AComposerTarget: Boolean;
  const AArm: TSessionEscArm; ANow: Double): TSessionEscArmOp;
begin
  if not AComposerTarget then
    Exit(eaoPass);
  if SessionEscArmActive(AArm, ANow) then
    Exit(eaoFire);
  Result := eaoArm;
end;

procedure SessionEscArmPutStash(var AArm: TSessionEscArm;
  const AText: string);
begin
  AArm.Stash := AText;
  AArm.HasStash := True;
end;

function SessionEscArmTakeStash(var AArm: TSessionEscArm;
  out AText: string): Boolean;
begin
  if not AArm.HasStash then
  begin
    AText := '';
    Exit(False);
  end;
  AText := AArm.Stash;
  AArm.Stash := '';
  AArm.HasStash := False;
  AArm.Armed := False;
  Result := True;
end;

function SessionStashOp(AHasText, AHasStash: Boolean): TSessionStashOp;
begin
  if AHasText then
    Exit(stoStash);
  if AHasStash then
    Exit(stoPop);
  Result := stoNoop;
end;

function SessionEscArmHintText(AWidth: Integer): string;
begin
  Result := '再按一次 Esc 清空 · Ctrl+S 召回';
  if AWidth <= 0 then
    Exit('');
  if System.Length(Result) > AWidth then
    Result := System.Copy(Result, 1, AWidth);
end;

function SessionStashRecallHintText(AWidth: Integer): string;
begin
  Result := 'Ctrl+S 召回草稿';
  if AWidth <= 0 then
    Exit('');
  if System.Length(Result) > AWidth then
    Result := System.Copy(Result, 1, AWidth);
end;

end.
