unit code888.tui.terminal.runtime;

{**
 * tui.terminal.runtime — P2-164 终端诊断的 **env → caps** 唯一装配点。
 *
 * 为什么单独一层：`tui.terminal` 是纯面（caps 由调用方注入，本单元不读 env），
 * `tui.terminal.fix` 是写入面。CLI（doctor --json）、TUI loop（/doctor）、
 * TUI launch（启动行）三处都要「读 env → 画像 → 判据」，若各写一遍就会复制
 * 同一组 env 名与 truecolor/kitty 映射。本单元把这层收口，三消费者共用。
 *
 * 环境读法单一来源 = core `DetectCapabilityProfileFromEnv`（COLORTERM/
 * TERM_PROGRAM/TERM/TERM_FEATURES/KITTY_WINDOW_ID 五路）；本单元只补
 * tmux/ssh 两个会话位（tmux 语义由 `TuiTermProbeOf` 判 TERM 前缀 + $TMUX，
 * 不复制）。
 *
 * 对照：grok `terminal/tmux_probe.rs`（env + tmux 选项探测分层，探测纯面
 * 不写状态）→ 借「探测与执行分离」；codex `cli/doctor.rs`（诊断只读）→
 * 借「零副作用」；opencode 无终端诊断面。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.os.env,
  nextpas.core.tui.capability,
  code888.tui.terminal;

{ 读 env → 终端画像 + tmux/ssh 会话位 → 全部可修 issue 集合（判据单源在
  `TuiTermDoctorIssues`）。纯读 env，无 fs、无终端查询、无状态写入。 }
function TuiDoctorScanEnv(out ACaps: TTermCaps; out ATmux,
  ASsh: Boolean): TuiTermDoctorIssueSet;

implementation

function TuiDoctorScanEnv(out ACaps: TTermCaps; out ATmux,
  ASsh: Boolean): TuiTermDoctorIssueSet;
var
  LProfile: TTuiTerminalCapabilityProfile;
  LProbe: TTermProbe;
  LTerm, LKitty, LTmuxEnv: string;
  LCount: Integer;
begin
  LProfile := DetectCapabilityProfileFromEnv;
  LTerm := GetEnv('TERM');
  LTmuxEnv := GetEnv('TMUX');
  if LProfile.Truecolor.Verified then
    LCount := 16777216
  else
    LCount := 0;
  { T4.8：core DetectCapabilityProfileFromEnv 对 env hint 置
    Detected=True / Verified=False（Verified 等异步 CSI ? u 查询应答），
    TryNegotiateKittyKeyboard 的门控也是 Requested and Detected。故 app
    侧画像必须跟 Detected，不能等 Verified——否则真 kitty 终端在应答到达前
    永远被判 legacy，扩展键表不可达、doctor JSON 也误报 keyboard:legacy。 }
  if LProfile.KittyKeyboard.Detected or LProfile.KittyKeyboard.Verified then
    LKitty := '1'
  else
    LKitty := '';
  LProbe := TuiTermProbeOf(LTerm, LCount, LKitty, LTmuxEnv);
  ACaps := TuiTermCapsOf(LProbe);
  { TERM 以 tmux 开头同样算 tmux（probe 单源判据），$TMUX 缺席也不漏判。 }
  ATmux := LProbe.Tmux;
  ASsh := (GetEnv('SSH_CONNECTION') <> '') or
    (GetEnv('SSH_CLIENT') <> '') or
    (GetEnv('SSH_TTY') <> '');
  Result := TuiTermDoctorIssues(ACaps, ATmux, ASsh);
end;

end.
