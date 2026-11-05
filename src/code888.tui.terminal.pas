unit code888.tui.terminal;

{**
 * tui.terminal — 真终端进出 guard（TTuiTerminalGuard：Enter/Leave 配对，退出必复原）
 * + K14 光标谁画谁清（TTerminalCursor：Draw 属主 + Clear 仅属主可清）。
 * 对照 codex terminal_palette（借三档思想，本单元只管光标归属）+
 * grok terminal_default（借极性安全思想，光标色经主题 OSC12，不硬编码）。
 */}


{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.text.builder,
  nextpas.core.tui.ansi,
  nextpas.core.tui.terminal,
  code888.tui.theme;

type
  TTuiTerminalGuard = object
    FEntered: Boolean;
    { Leave 时归档的恢复序列（RestoreSeq 进生产调用；发射由 core 负责）。 }
    FRestore: string;
    constructor Init;
    procedure Enter;
    procedure Leave;
    function RestoreText: string;
    destructor Done;
  end;

  { 光标归属（谁画谁清：Draw 登记属主并点亮，Clear 仅属主可灭；
    非属主 Clear 即 False，不扰动他人光标） }
  TTerminalCursor = object
    FOwner: string;
    FVisible: Boolean;
    constructor Init;
    { 画（登记属主；空属主拒收即 False） }
    function Draw(const AOwner: string): Boolean;
    { 清（仅属主可清；成功即 True 并灭） }
    function Clear(const AOwner: string): Boolean;
    function Owner: string;
    function Visible: Boolean;
  end;

  { T7 终端能力探测（纯函数，无 IO；环境串由调用方经 nextpas.core.os.env
    注入，本单元不读环境）。对照 codex terminal_palette（借三档思想；
    拒 supports_color 运行时探测——纯函数注入）+ grok terminal_default
    （借极性安全思想）+ tmux 真彩透传（tmux 内颜色不降档，见 TuiTermCapsOf）。 }
  TTermProbe = record
    Term: string;        { $TERM 原样（匹配大小写不敏感） }
    ColorCount: Integer; { colors 能力值（已钳 ≥0） }
    Kitty: Boolean;      { KittyEnv 非空 }
    Tmux: Boolean;       { TmuxEnv 非空或 TERM 以 tmux 开头 }
    TrueColor: Boolean;  { ColorCount≥16777216 或 TERM 含 24bit/truecolor }
  end;

  TTermKeyboard = (tkLegacy, tkKitty);
  TTermOsc = (toFull, toLimited);

  { 失败降级矩阵（结构化；键/真彩/OSC 各自降级，见 CONTRACT §18） }
  TTermCaps = record
    Colors: TTermColorLevel; { 经 TuiTermColorLevel（复用 ThemeColorLevelForTerm） }
    Keyboard: TTermKeyboard; { Kitty?tkKitty:tkLegacy }
    Osc: TTermOsc;           { Tmux?toLimited:toFull（tmux 下 OSC52/11 透传受限） }
  end;

  { G19 扩展探针（DA2/XTVERSION/键协议启发式；纯函数无 IO，环境串由调用方
    经 nextpas.core.os.env 注入，本单元不读环境；默认关→显式开：
    Init 即关，Enable 才解析；完整 DA2 状态机/XTGETTCAP 由 core TTerminal
    持有，本层只做子串判据，见附录草稿 docs/tui/terminal-ruling.md） }
  TTermKeyProto = (tkpLegacy, tkpKitty, tkpModifyOther);
  TTermExtProbe = record
    DA2: string;
    XtVersion: string;
    KeyHint: string;
    Enabled: Boolean;
  end;

  { G19 公共降级表（纯文本；只产文本不改渲染，调用方按需展示） }
  TTermDegrade = record
    Key: string;
    Color: string;
    Osc: string;
  end;

  { T4.8 键位表选择（能力 → 扩展/回退两套表的唯一判据）：
    - ktExtended：kitty CSI-u 或 xterm modifyOtherKeys 可区分 Shift/Ctrl 组合，
      `Ctrl+Shift+D/K/J/U` 别名可达，走扩展表；
    - ktFallback：legacy SS3（含 tmux 下 xterm-256color/screen-256color），
      `Ctrl+Shift+字母` 被压成同一控制字节（core input ParseSingleByte 无
      Shift 区分），扩展键**不可达**，必须全套走 Alt 回退表。
    纯值、无 IO；调用方（`TuiAppLoop.OnInit`）启动锁存一次，逐键只读布尔，
    不进 typing 热路径。 }
  TTermKeyTable = (ktFallback, ktExtended);

function TuiTermProbeOf(const ATermEnv: string; AColorCount: Integer;
  const AKittyEnv, ATmuxEnv: string): TTermProbe;
function TuiTermColorLevel(const AProbe: TTermProbe): TTermColorLevel;
function TuiTermCapsOf(const AProbe: TTermProbe): TTermCaps;
function TuiTermExtProbeInit: TTermExtProbe;
function TuiTermExtProbeEnable(const ABase: TTermExtProbe;
  const ADA2, AXtVersion, AKeyHint: string): TTermExtProbe;
function TuiTermKeyProtoOf(const AExt: TTermExtProbe): TTermKeyProto;
function TuiTermCapsKeyProto(const ABase: TTermCaps;
  const AExt: TTermExtProbe): TTermKeyProto;
function TuiTermDegradeOf(const ACaps: TTermCaps;
  const AExt: TTermExtProbe): TTermDegrade;
{ T4.8：能力画像 + 扩展探针 → 键位表。K14 保持：base kitty 恒扩展；
  legacy base 仅在扩展探针显式启用且判出 kitty/modifyOther 时升级为扩展，
  否则回退。tmux（Osc=toLimited）强制回退——tmux 会吞/重写 CSI u，
  外层 kitty 的扩展键也无法可靠穿透到 pane（RK9 兜底，宁可全走回退也不
  让扩展键「看似可用实则不可达」）。 }
function TuiTermKeyTableOf(const ACaps: TTermCaps;
  const AExt: TTermExtProbe): TTermKeyTable;
{ T4.8 兼容矩阵行（纯文本；terminals.sh 的 terminals.txt 与 doctor 共用同一
  判据，避免脚本另写一套）：`TERM | key_proto | table | ext_keys | fallback_keys`。 }
function TuiTermKeyMatrixRow(const ATerm: string; const ACaps: TTermCaps;
  const AExt: TTermExtProbe): string;

type
  { U6 终端 doctor 诊断面（T7 探测矩阵的报告层；对照 grok diagnostics
    分级一则）。fix 本刀零执行：dry-run 语义，见 TuiTermDoctorFixable。 }
  TuiTermDoctorIssue = (tdiNone, tdiTmuxNoDCS, tdiTrueColorClamp,
    tdiMouseMode, tdiOsc52Blocked);
  { P2-163：全部可修问题的集合（诊断单源；Diagnose 仍回优先级最高的一个）。 }
  TuiTermDoctorIssueSet = set of TuiTermDoctorIssue;

{ 分级诊断（结合 T7 既有 Caps 字段 + tmux/SSH 环境位；纯函数无 IO）。
  优先级：tmux 下 DCS 缺失 > SSH 下 OSC52 受限 > 颜色钳制 >
  tmux 下传统键鼠协议；直连全能力即 tdiNone。 }
function TuiTermDoctorDiagnose(const ACaps: TTermCaps; ATmux,
  ASsh: Boolean): TuiTermDoctorIssue;
{ P2-163：全部可修问题（各判据独立，可同时成立；Diagnose 取优先级最高者，
  判据单源——不在 Diagnose 里复写条件）。 }
function TuiTermDoctorIssues(const ACaps: TTermCaps; ATmux,
  ASsh: Boolean): TuiTermDoctorIssueSet;
{ fix 可否：仅 4  concrete issue 各对等一项 tmux 持久配置，其余 false。
  tdiNone 必 false = 不碰 live server 契约；写文件执行面见 ROADMAP P2-163，须作者确认。 }
function TuiTermDoctorFixable(AIssue: TuiTermDoctorIssue): Boolean;
{ 各 issue 对等的 tmux 持久配置命令文本（dry-run 文本，不写文件；
  tdiNone 回空数组；执行面见 ROADMAP P2-163，须作者确认）。 }
function TuiTermDoctorFixCommands(AIssue: TuiTermDoctorIssue): TStringArray;
{ G19 doctor 分级 + JSON 机读面（纯函数；doctor --json 终端面，cli 装配口径见
  ROADMAP P2-164）。 Severity：none=0 ok；clamp/mouse=1 warn；tmux/osc52=2 fail。 }
function TuiTermDoctorSeverity(AIssue: TuiTermDoctorIssue): Integer;
{ issue 稳定英文键（JSON 与行文共用）。 }
function TuiTermDoctorIssueName(AIssue: TuiTermDoctorIssue): string;
{ 优先级最高 issue（判据单源；Diagnose 与启动行共用）。 }
function TuiTermDoctorTopIssue(
  const AIssues: TuiTermDoctorIssueSet): TuiTermDoctorIssue;
{ 单 issue 分级行（warn:/fail: + 键 + hint；none 回空串）。 }
function TuiTermDoctorIssueLine(AIssue: TuiTermDoctorIssue): string;
{ 分级行文（ok:/warn:/fail: 前缀 + 键 + hint；none 回 ok 全能力行）。 }
function TuiTermDoctorRowText(const ACaps: TTermCaps; ATmux,
  ASsh: Boolean): string;
{ P2-164 启动行文：按**已过滤的待办集合**取最高优先级 issue → 分级行 +
  ` (fix: /doctor)`；空集 → ''。写 stderr 的单行建议（零待办零输出）。 }
function TuiTermDoctorStartupTextFor(
  const AIssues: TuiTermDoctorIssueSet): string;
{ JSON 机读串（issue/severity/fixable/tmux/ssh/colors/keyboard/key_proto/osc/
  commands；转义覆盖引号/反斜杠/控制字符；纯串无 IO）。 }
function TuiTermDoctorToJson(const ACaps: TTermCaps; ATmux,
  ASsh: Boolean): string;
{ tmux 修复建议文本（每 issue 一行；none 回空串；执行须确认）。 }
function TuiTermDoctorTmuxHint(AIssue: TuiTermDoctorIssue): string;
{ ssh-wrap 修复建议文本（非 SSH 回空串；执行须确认）。 }
function TuiTermDoctorSshWrapHint(ASsh: Boolean): string;
{ fix 预览文本（命令 + 确认句；dry-run 只回文本不写文件；none 回无动作行）。 }
function TuiTermDoctorFixPreview(AIssue: TuiTermDoctorIssue): string;
{ 异常退出恢复序列（预计算；ShowCursor + LeaveAltScreen + ResetAttrs，
  经 core.tui.ansi 组装，无裸 ESC；对照 grok crash-handler 信号安全一则，
  本刀只产序列与归档语义，不做常驻监控）。 }
function TuiTermRestoreSeq: string;

implementation

constructor TTuiTerminalGuard.Init;
begin
  FEntered := False;
  FRestore := '';
end;

procedure TTuiTerminalGuard.Enter;
begin
  if FEntered then
    Exit;
  FEntered := True;
end;

procedure TTuiTerminalGuard.Leave;
begin
  if not FEntered then
    Exit;
  FRestore := TuiTermRestoreSeq;
  FEntered := False;
end;

function TTuiTerminalGuard.RestoreText: string;
begin
  Result := FRestore;
end;

destructor TTuiTerminalGuard.Done;
begin
  if FEntered then
    Leave;
end;

constructor TTerminalCursor.Init;
begin
  FOwner := '';
  FVisible := False;
end;

function TTerminalCursor.Draw(const AOwner: string): Boolean;
begin
  Result := False;
  if AOwner = '' then
    Exit;
  FOwner := AOwner;
  FVisible := True;
  Result := True;
end;

function TTerminalCursor.Clear(const AOwner: string): Boolean;
begin
  Result := False;
  if not FVisible then
    Exit;
  if FOwner <> AOwner then
    Exit;
  FVisible := False;
  FOwner := '';
  Result := True;
end;

function TTerminalCursor.Owner: string;
begin
  Result := FOwner;
end;

function TTerminalCursor.Visible: Boolean;
begin
  Result := FVisible;
end;

{ ── T7 探测/降级（ASCII 小写手写，不用 SysUtils LowerCase，禁 RTL） ── }

function TermLower(const S: string): string; inline;
var
  I: Integer;
begin
  Result := S;
  for I := 1 to Length(Result) do
    if (Result[I] >= 'A') and (Result[I] <= 'Z') then
      Result[I] := Chr(Ord(Result[I]) + 32);
end;

function TuiTermProbeOf(const ATermEnv: string; AColorCount: Integer;
  const AKittyEnv, ATmuxEnv: string): TTermProbe;
var
  L: string;
begin
  Result.Term := ATermEnv;
  if AColorCount < 0 then
    Result.ColorCount := 0
  else
    Result.ColorCount := AColorCount;
  Result.Kitty := AKittyEnv <> '';
  L := TermLower(ATermEnv);
  Result.Tmux := (ATmuxEnv <> '') or
    ((Length(L) >= 4) and (Copy(L, 1, 4) = 'tmux'));
  Result.TrueColor := (Result.ColorCount >= 16777216) or
    (Pos('24bit', L) > 0) or (Pos('truecolor', L) > 0);
end;

function TuiTermColorLevel(const AProbe: TTermProbe): TTermColorLevel;
begin
  { Probe.TrueColor 短路；其余复用 ThemeColorLevelForTerm 单行为源
    （其 direct 分支仍可上探真彩，见 theme 源码；tmux/kitty 不影响颜色档——
    tmux 支持真彩透传不降档，kitty 只影响键盘面）。 }
  if AProbe.TrueColor then
    Exit(tclTrueColor);
  Result := ThemeColorLevelForTerm(AProbe.Term, AProbe.ColorCount);
end;

function TuiTermCapsOf(const AProbe: TTermProbe): TTermCaps;
begin
  Result.Colors := TuiTermColorLevel(AProbe);
  if AProbe.Kitty then
    Result.Keyboard := tkKitty
  else
    Result.Keyboard := tkLegacy;
  if AProbe.Tmux then
    Result.Osc := toLimited
  else
    Result.Osc := toFull;
end;

{ ── G19 扩展探针/降级表（纯面；默认关→显式开；K14 语义保持） ── }

function TuiTermExtProbeInit: TTermExtProbe;
begin
  Result.DA2 := '';
  Result.XtVersion := '';
  Result.KeyHint := '';
  Result.Enabled := False;
end;

function TuiTermExtProbeEnable(const ABase: TTermExtProbe;
  const ADA2, AXtVersion, AKeyHint: string): TTermExtProbe;
begin
  Result := ABase;
  Result.DA2 := ADA2;
  Result.XtVersion := AXtVersion;
  Result.KeyHint := AKeyHint;
  Result.Enabled := True;
end;

function TuiTermKeyProtoOf(const AExt: TTermExtProbe): TTermKeyProto;
var
  L: string;
begin
  Result := tkpLegacy;
  if not AExt.Enabled then
    Exit;
  L := TermLower(AExt.DA2 + ' ' + AExt.XtVersion + ' ' + AExt.KeyHint);
  if (Pos('kitty', L) > 0) or (Pos('csi-u', L) > 0) or (Pos('csi u', L) > 0) then
    Exit(tkpKitty);
  if Pos('modifyother', L) > 0 then
    Exit(tkpModifyOther);
end;

function TuiTermCapsKeyProto(const ABase: TTermCaps;
  const AExt: TTermExtProbe): TTermKeyProto;
begin
  { K14 保持：既有 Kitty 恒为 kitty，不因扩展关而回退。 }
  if ABase.Keyboard = tkKitty then
    Exit(tkpKitty);
  Result := TuiTermKeyProtoOf(AExt);
end;

function TuiTermDegradeOf(const ACaps: TTermCaps;
  const AExt: TTermExtProbe): TTermDegrade;
var
  K: TTermKeyProto;
begin
  K := TuiTermCapsKeyProto(ACaps, AExt);
  case K of
    tkpKitty: Result.Key := 'full kitty CSI-u';
    tkpModifyOther: Result.Key := 'xterm modifyOtherKeys subset';
    else Result.Key := 'legacy SS3';
  end;
  case ACaps.Colors of
    tclTrueColor: Result.Color := 'full truecolor';
    tclAnsi256: Result.Color := '256 indexed (quantize)';
    else Result.Color := '16 indexed (quantize+polarity-safe)';
  end;
  if ACaps.Osc = toFull then
    Result.Osc := 'full OSC52/11'
  else
    Result.Osc := 'limited (tmux DCS passthrough required)';
end;

{ ── T4.8 能力 → 键位表（纯面；判据单源，terminals.sh 与 loop 共用） ── }

function TuiTermKeyTableOf(const ACaps: TTermCaps;
  const AExt: TTermExtProbe): TTermKeyTable;
var
  K: TTermKeyProto;
begin
  { tmux 下扩展 CSI u 不可靠穿透（RK9）：无条件全走回退表。 }
  if ACaps.Osc = toLimited then
    Exit(ktFallback);
  K := TuiTermCapsKeyProto(ACaps, AExt);
  if (K = tkpKitty) or (K = tkpModifyOther) then
    Result := ktExtended
  else
    Result := ktFallback;
end;

function TuiTermKeyMatrixRow(const ATerm: string; const ACaps: TTermCaps;
  const AExt: TTermExtProbe): string;
var
  K: TTermKeyProto;
  LTable: TTermKeyTable;
  LProto, LTableStr, LExt, LFb: string;
begin
  K := TuiTermCapsKeyProto(ACaps, AExt);
  case K of
    tkpKitty: LProto := 'kitty-csi-u';
    tkpModifyOther: LProto := 'xterm-modifyOtherKeys';
    else LProto := 'legacy-SS3';
  end;
  LTable := TuiTermKeyTableOf(ACaps, AExt);
  if LTable = ktExtended then
  begin
    LTableStr := 'extended';
    LExt := 'yes';
  end
  else
  begin
    LTableStr := 'fallback';
    LExt := 'no';
  end;
  LFb := 'yes';                          { 回退键（Alt 组合）任何终端都可达 }
  Result := ATerm + ' | ' + LProto + ' | ' + LTableStr + ' | ' +
    LExt + ' | ' + LFb;
end;

{ ── U6 doctor/恢复（纯面；fix 执行面本刀零实现） ── }

function TuiTermDoctorIssues(const ACaps: TTermCaps; ATmux,
  ASsh: Boolean): TuiTermDoctorIssueSet;
begin
  Result := [];
  if ATmux and (ACaps.Osc = toLimited) then
    Include(Result, tdiTmuxNoDCS);
  if ASsh and (ACaps.Osc = toLimited) then
    Include(Result, tdiOsc52Blocked);
  { 256 档可用不报；仅 16/未知视为需持久配置提级。 }
  if (ACaps.Colors = tclAnsi16) or (ACaps.Colors = tclUnknown) then
    Include(Result, tdiTrueColorClamp);
  if ATmux and (ACaps.Keyboard = tkLegacy) then
    Include(Result, tdiMouseMode);
end;

function TuiTermDoctorTopIssue(
  const AIssues: TuiTermDoctorIssueSet): TuiTermDoctorIssue;
const
  kPriority: array[0..3] of TuiTermDoctorIssue =
    (tdiTmuxNoDCS, tdiOsc52Blocked, tdiTrueColorClamp, tdiMouseMode);
var
  I: Integer;
begin
  for I := 0 to 3 do
    if kPriority[I] in AIssues then
      Exit(kPriority[I]);
  Result := tdiNone;
end;

function TuiTermDoctorDiagnose(const ACaps: TTermCaps; ATmux,
  ASsh: Boolean): TuiTermDoctorIssue;
begin
  Result := TuiTermDoctorTopIssue(TuiTermDoctorIssues(ACaps, ATmux, ASsh));
end;

function TuiTermDoctorFixable(AIssue: TuiTermDoctorIssue): Boolean;
begin
  { 4 issue ↔ 4 项 tmux 持久配置（allow-passthrough / terminal-overrides
    真彩 / mouse on / set-clipboard）；执行面见 ROADMAP P2-163。 }
  Result := AIssue <> tdiNone;
end;

function TuiTermDoctorFixCommands(AIssue: TuiTermDoctorIssue): TStringArray;
begin
  Result := nil;
  case AIssue of
    tdiTmuxNoDCS:
      begin
        SetLength(Result, 1);
        Result[0] := 'set-option -g allow-passthrough on';
      end;
    tdiTrueColorClamp:
      begin
        SetLength(Result, 1);
        Result[0] := 'set-option -ga terminal-overrides ",*:Tc"';
      end;
    tdiMouseMode:
      begin
        SetLength(Result, 1);
        Result[0] := 'set-option -g mouse on';
      end;
    tdiOsc52Blocked:
      begin
        SetLength(Result, 1);
        Result[0] := 'set-option -g set-clipboard on';
      end;
    tdiNone: ;
  end;
end;

{ ── G19 doctor 分级/JSON/hint/preview（纯面；dry-run 只回文本不写文件） ── }

function TuiTermDoctorSeverity(AIssue: TuiTermDoctorIssue): Integer;
begin
  case AIssue of
    tdiTmuxNoDCS, tdiOsc52Blocked: Result := 2;
    tdiTrueColorClamp, tdiMouseMode: Result := 1;
    else Result := 0;
  end;
end;

function TuiTermDoctorIssueName(AIssue: TuiTermDoctorIssue): string;
begin
  case AIssue of
    tdiTmuxNoDCS: Result := 'tmux-no-dcs';
    tdiTrueColorClamp: Result := 'truecolor-clamp';
    tdiMouseMode: Result := 'mouse-mode';
    tdiOsc52Blocked: Result := 'osc52-blocked';
    else Result := 'none';
  end;
end;

function TuiTermDoctorTmuxHint(AIssue: TuiTermDoctorIssue): string;
begin
  case AIssue of
    tdiTmuxNoDCS: Result := 'tmux: set-option -g allow-passthrough on';
    tdiTrueColorClamp: Result := 'tmux: set-option -ga terminal-overrides ",*:Tc"';
    tdiMouseMode: Result := 'tmux: set-option -g mouse on';
    tdiOsc52Blocked: Result := 'tmux: set-option -g set-clipboard on';
    else Result := '';
  end;
end;

function TuiTermDoctorSshWrapHint(ASsh: Boolean): string;
begin
  if not ASsh then
    Exit('');
  Result := 'ssh: multiplexed peer may strip OSC52; verify tmux set-clipboard ' +
    'on both ends, prefer direct connection for clipboard test';
end;

function TuiTermDoctorIssueLine(AIssue: TuiTermDoctorIssue): string;
var
  H: string;
begin
  if AIssue = tdiNone then
    Exit('');
  H := TuiTermDoctorTmuxHint(AIssue);
  case TuiTermDoctorSeverity(AIssue) of
    1:
      begin
        Result := 'warn: ' + TuiTermDoctorIssueName(AIssue);
        if H <> '' then
          Result := Result + ' — ' + H;
      end;
    else
      begin
        Result := 'fail: ' + TuiTermDoctorIssueName(AIssue);
        if H <> '' then
          Result := Result + ' — ' + H;
      end;
  end;
end;

function TuiTermDoctorRowText(const ACaps: TTermCaps; ATmux,
  ASsh: Boolean): string;
var
  Iss: TuiTermDoctorIssue;
begin
  Iss := TuiTermDoctorDiagnose(ACaps, ATmux, ASsh);
  if Iss = tdiNone then
    Exit('ok: terminal full caps');
  Result := TuiTermDoctorIssueLine(Iss);
end;

{ P2-164：启动行（有 pending issue 才非空；零值零噪音）。 }
function TuiTermDoctorStartupTextFor(
  const AIssues: TuiTermDoctorIssueSet): string;
var
  LIssue: TuiTermDoctorIssue;
begin
  LIssue := TuiTermDoctorTopIssue(AIssues);
  if LIssue = tdiNone then
    Exit('');
  Result := TuiTermDoctorIssueLine(LIssue) + ' (fix: /doctor)';
end;

{ JSON 转义（引号/反斜杠/控制字符；命令文本含引号如 ",*:Tc"） }
procedure TermJsonAppendStr(var B: TBufStringBuilder; const S: string);
var
  I: Integer;
  C: Char;
begin
  B.AppendChar('"');
  for I := 1 to Length(S) do
  begin
    C := S[I];
    case C of
      '"': B.AppendStr('\"');
      '\': B.AppendStr('\\');
      #8: B.AppendStr('\b');
      #9: B.AppendStr('\t');
      #10: B.AppendStr('\n');
      #12: B.AppendStr('\f');
      #13: B.AppendStr('\r');
      else
        if Ord(C) < 32 then
        begin
          B.AppendStr('\u00');
          B.AppendHex(UInt64(Ord(C)), 2);
        end
        else
          B.AppendChar(C);
    end;
  end;
  B.AppendChar('"');
end;

function TuiTermDoctorToJson(const ACaps: TTermCaps; ATmux,
  ASsh: Boolean): string;
var
  B: TBufStringBuilder;
  Iss: TuiTermDoctorIssue;
  Cmds: TStringArray;
  I: Integer;
begin
  Iss := TuiTermDoctorDiagnose(ACaps, ATmux, ASsh);
  Cmds := TuiTermDoctorFixCommands(Iss);
  B.Init(256);
  try
    B.AppendStr('{"issue":');
    TermJsonAppendStr(B, TuiTermDoctorIssueName(Iss));
    B.AppendStr(',"severity":');
    B.AppendInt(TuiTermDoctorSeverity(Iss));
    B.AppendStr(',"fixable":');
    if TuiTermDoctorFixable(Iss) then
      B.AppendStr('true')
    else
      B.AppendStr('false');
    B.AppendStr(',"tmux":');
    if ATmux then
      B.AppendStr('true')
    else
      B.AppendStr('false');
    B.AppendStr(',"ssh":');
    if ASsh then
      B.AppendStr('true')
    else
      B.AppendStr('false');
    B.AppendStr(',"colors":');
    case ACaps.Colors of
      tclTrueColor: TermJsonAppendStr(B, 'truecolor');
      tclAnsi256: TermJsonAppendStr(B, '256');
      tclAnsi16: TermJsonAppendStr(B, '16');
      else TermJsonAppendStr(B, 'unknown');
    end;
    B.AppendStr(',"keyboard":');
    if ACaps.Keyboard = tkKitty then
      TermJsonAppendStr(B, 'kitty')
    else
      TermJsonAppendStr(B, 'legacy');
    B.AppendStr(',"key_proto":');
    if ACaps.Keyboard = tkKitty then
      TermJsonAppendStr(B, 'kitty')
    else
      TermJsonAppendStr(B, 'legacy');
    B.AppendStr(',"osc":');
    if ACaps.Osc = toFull then
      TermJsonAppendStr(B, 'full')
    else
      TermJsonAppendStr(B, 'limited');
    B.AppendStr(',"commands":[');
    for I := 0 to High(Cmds) do
    begin
      if I > 0 then
        B.AppendChar(',');
      TermJsonAppendStr(B, Cmds[I]);
    end;
    B.AppendStr(']}');
    Result := B.ToString;
  finally
    B.Done;
  end;
end;

function TuiTermDoctorFixPreview(AIssue: TuiTermDoctorIssue): string;
var
  H: string;
begin
  if AIssue = tdiNone then
    Exit('no action: direct full caps (nothing to persist)');
  H := TuiTermDoctorTmuxHint(AIssue);
  Result := H + #10 +
    '写持久配置（~/.tmux.conf 等）须作者确认后执行，本函数只回文本、不写任何文件。';
end;

function TuiTermRestoreSeq: string;
var
  B: TBufStringBuilder;
begin
  { 预计算一次，下次启动前重放归档；record 配对 Init/Done（core 同式）。 }
  B.Init(32);
  try
    AnsiShowCursor(B);
    AnsiLeaveAltScreen(B);
    AnsiSgrReset(B);
    Result := B.ToString;
  finally
    B.Done;
  end;
end;

end.
