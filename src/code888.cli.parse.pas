unit code888.cli.parse;
{**
 * CLI 解析单源：会话旗标收敛 + 端口/daemon/worktree/回环/外域旗标纯判定。
 * 纯函数无 IO（daemon 本体阻塞不可 e2e，直测此层）；零拷贝：const 入参 + out 回填。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.workspace.core,
  code888.cli.base;

function SetSessionMode(const AMode: TCliSessionMode; const AValue: string;
  const AHasValue: Boolean; var ACurMode: TCliSessionMode; var ASessId: string): Boolean;
function StrToUInt16Safe(const S: string): UInt16;
function ParseServerDaemonOptions(const ARest: array of string; out AAddr: string;
  out APort: UInt16; out AUds: string; out AHasTcp: Boolean;
  out AErr: string): Boolean;
{ R3 L2 出站 link：--hub-url/--hub-ticket/--tenant 纯解析（缺席即不出站）。
  只认三旗标，其余一律跳过（daemon 主解析仍 fail-closed 未知项）。 }
function ParseRelayOutboundOptions(const ARest: array of string; out AHubUrl,
  AHubTicket, ATenant, AErr: string): Boolean;
function IsAnalyzeForeignFlag(const A: string): Boolean;
function ParseWorktreeMaterializer(const S: string; out M: string): Boolean;
function ParseWorktreeApplyMode(const S: string; out M: TApplyMode): Boolean;
function IsLoopbackAddress(const AAddr: string): Boolean;
{ M14-L5-② TCP 跨主机局域网绑定分类纯面（对标 opencode 显式开 LAN 语义）：
  lbEmpty 空串（调用方 fail-closed，归非回环分支拒启或提示）；
  lbLoopback 回环（IsLoopbackAddress 同口径）；
  lbWildcard 通配（'0.0.0.0' / '::'，LAN 可达形态）；
  lbLan 其余非空（LAN/公网字面量与主机名，不解析 DNS）。
  LanDialHost：同机可拨 host——通配/空回 127.0.0.1，其余原值 Trim。
  LanBindIsNonLoopback：serverops 非回环分支单源（= not IsLoopbackAddress
  逐字同义，空串亦非回环，行为零变）。 }
type
  TLanBindClass = (lbEmpty, lbLoopback, lbWildcard, lbLan);
function LanBindClass(const AAddr: string): TLanBindClass;
function LanDialHost(const ABind: string): string;
function LanBindIsNonLoopback(const AAddr: string): Boolean;
function ParseCliCommand(const Args: array of string; out Cmd: TCliCommand;
  out Rest: TCliStringArray; out SessMode: TCliSessionMode;
  out SessId: string): Integer;
{ Wave 4 刀 18：export 旗标纯解析（--session 必需；脱敏默认开，
  --raw 显式关；--sanitize 显式开（幂等）；--out 落盘；--share-link
  走分享门；互斥/未知一律 False + AErr）。 }
function ParseExportOptions(const ARest: array of string; out ASession,
  AOut: string; out ASanitize, AShareLink: Boolean;
  out AErr: string): Boolean;
{ L2-3：state 旗标纯解析（--session 必需；重复/空值/未知一律 False + AErr，
  与 ParseExportOptions 同 strict 族）。
  M14-L5-② T-X2：--addr/--port 远端加性（缺席即本地态 AHasTcp=False；
  在场即 TCP 远端，调用方走 server.tcprpc 显式远端语义，不回退本地）。 }
function ParseStateOptions(const ARest: array of string; out ASession: string;
  out AErr: string): Boolean;
{ R913：session verify 修复旗标纯解析。--repair-plan 与 --apply 互斥；
  两者皆缺 = 普通只读体检。其余旗标仍交 ParseStateOptions。 }
function ParseVerifyOptions(const ARest: array of string; out ASession: string;
  out APlan, AApply: Boolean; out AErr: string): Boolean;
function ParseStateOptionsTcp(const ARest: array of string; out ASession: string;
  out AAddr: string; out APort: UInt16; out AHasTcp: Boolean;
  out AErr: string): Boolean;
{ T-32：rewind 旗标纯解析（--session 必需 + --to <n> 必需；n≥0）。
  --to 语义 = 保留前 n 个 user turn（0 = 丢弃全部 turn）；与
  TCheckpointManager.RollbackTurns 的「丢末尾 N」由调用方换算。
  重复/空值/非整数/越界/未知一律 False + AErr。 }
function ParseRewindOptions(const ARest: array of string; out ASession: string;
  out AToTurn: Integer; out AErr: string): Boolean;
{ T-32：recover 旗标纯解析（--session 必需；--retry <turn> 与
  --abandon <turn> 互斥且至多一个；两者皆缺 = 列表模式。turn 接受 tN 或
  N，归一为 tN；重复/空值/非法/未知一律 False + AErr）。 }
function ParseRecoverOptions(const ARest: array of string;
  out ASession, AAction, ATurn: string; out AErr: string): Boolean;
{ R906/R907：replay 旗标纯解析（--session 必需；--list 与 --verify 互斥且
  皆缺 = verify 最近一条；--turn <assistantId> 仅 verify 用；--all 校验
  全部记录（与 --turn/--list 互斥）；--against-session 追加与 events
  真源对账（仅 verify 用）；位置参数首个非旗标词也接受为 session id。
  重复/空值/未知一律 False + AErr）。 }
function ParseReplayOptions(const ARest: array of string;
  out ASession, ATurn: string; out AList, AVerify, AAll, AAgainst: Boolean;
  out AErr: string): Boolean;
{ M14-L5-② T-X2：远端端点纯解析（只认 --addr/--port；空 Rest 即本地态
  AHasTcp=False；未知项一律 False + AErr；--uds 禁止，互斥由调用方判）。 }
function ParseTcpEndpointOptions(const ARest: array of string;
  out AAddr: string; out APort: UInt16; out AHasTcp: Boolean;
  out AErr: string): Boolean;
{ P2-15 tui 跟随链路覆盖纯解析（空 Rest 即缺省；与 ParseTcpEndpointOptions
  同 strict 族）+ P2-30 TCP 臂（`--addr/--port` 须双给，复用远端端点同语义
  同文案；`--uds` 与 TCP 臂互斥 fail-closed）。 }
function ParseTuiOptions(const ARest: array of string; out AUds, AAddr: string;
  out APort: UInt16; out AHasTcp: Boolean; out AErr: string): Boolean;
{ P3-bpcli：断点旗标纯解析（子命令定必需集：set=session/id/tool/input
  [+disabled]，clear=session/id，list=session，decide=session/id+approve^deny；
  --addr/--port 四式通用须成对；重复/空值/未知/互斥一律 False + AErr，
  与 ParseStateOptionsTcp 同 strict 族）。 }
function ParseBreakpointOptions(const ASub: string; const ARest: array of string;
  out ASession, AId, ATool, AInput: string; out ADisabled: Boolean;
  out AApprove: Integer; out AAddr: string; out APort: UInt16;
  out AHasTcp: Boolean; out AErr: string): Boolean;
{ P3-bpcli：argv 断点命令预判（纯；RunCli 全局 --deny<cls> 与 decide --deny
  开关同形歧义的消解单源：跳过已知全局值旗及其值、裸开关、--allow/--deny
  对，首个命令候选词为 breakpoint 即 True；analyze prompt 含断点词不误判，
  因首候选词为 analyze 即 False；未知横杠词即 False，不猜）。 }
function ArgsHaveBreakpointCommand(const Args: array of string): Boolean;
{ P2-134 重复旗标前缀单源（SkipRelayFlag + TakeRelayValue + breakpoint
  TakeValue/TakeSwitch 共四处手写，改词须四改；此处叶常量唯一文本环 +
  纯函数，四腿同词消费，门测同词钉住）。 }
function CliDuplicateText(const AFlag: string): string; inline;
{ P2-135 取值后缀单源（SkipRelayFlag + TakeRelayValue + breakpoint
  TakeValue 共六处手写，改词须六改；此处叶常量双后缀唯一文本环 +
  双纯函数，六腿同词消费，门测同词钉住）。 }
function CliRequiresValueText(const AFlag: string): string; inline;
function CliRequiresNonEmptyText(const AFlag: string): string; inline;
{ P2-136 未知项前缀单源（daemon unknown option 一腿 + breakpoint
  unknown subcommand/flag 双腿共三处手写，改词须三改；此处叶常量三前缀
  唯一文本环 + 三纯函数，三腿同词消费，门测同词钉住）。 }
function CliUnknownOptionText(const AOpt: string): string; inline;
function CliUnknownBpSubcommandText(const ASub: string): string; inline;
function CliUnknownBpFlagText(const AOpt: string): string; inline;
{ P2-137 互斥文面单源（ParseServerDaemonOptions + ParseTuiOptions
  双腿共两处手写，改词须两改；此处叶常量唯一文本环 + 纯函数，
  双腿同词消费，门测同词钉住）。 }
function CliUdsTcpMutexText: string; inline;
{ P2-138 成对文面单源（ParseTcpEndpointOptions + ParseTuiOptions +
  ParseStateOptionsTcp + ParseBreakpointOptions 共四处手写，改词须四改；
  此处叶常量唯一文本环 + 纯函数，四腿同词消费，门测同词钉住）。 }
function CliTcpPairText: string; inline;
{ P2-139 端口非法单源（ParseTcpEndpointOptions + ParseTuiOptions +
  ParseStateOptionsTcp + ParseBreakpointOptions 共四处手写，改词须四改；
  daemon `'--port invalid'` 裸形分属它文不动；此处叶常量唯一文本环 +
  纯函数，四腿同词消费，门测同词钉住）。 }
function CliPortInvalidText: string; inline;
{ P2-140 未知端点前缀单源（ParseTcpEndpointOptions unknown tcp 一腿 +
  ParseTuiOptions unknown tui 一腿共两处手写，改词须两改；
  此处叶常量双前缀唯一文本环 + 双纯函数，双腿同词消费，
  门测同词钉住）。 }
function CliUnknownTcpFlagText(const AOpt: string): string; inline;
function CliUnknownTuiFlagText(const AOpt: string): string; inline;
{ P2-141 未知导出/状态前缀单源（ParseExportOptions unknown export 一腿 +
  ParseStateOptionsTcp unknown state 一腿共两处手写，改词须两改；
  此处叶常量双前缀唯一文本环 + 双纯函数，双腿同词消费，
  门测同词钉住）。 }
function CliUnknownExportFlagText(const AOpt: string): string; inline;
function CliUnknownStateFlagText(const AOpt: string): string; inline;
{ T-32 rewind 文本单源（未知旗标 / --to 缺失 / --to 非负整数三件；
  ParseRewindOptions 单腿消费，门测同词钉住）。 }
function CliUnknownRewindFlagText(const AOpt: string): string; inline;
function CliRewindToRequiredText: string; inline;
function CliRewindToInvalidText(const AValue: string): string; inline;
{ P2-142 uds 路径后缀单源（ParseServerDaemonOptions 缺值/空值双腿 +
  ParseTuiOptions 缺值/空值双腿共四处手写，改词须四改；
  此处叶常量双后缀唯一文本环 + 双纯函数，四腿同词消费，
  门测同词钉住）。 }
function CliUdsRequiresPathText: string; inline;
function CliUdsRequiresNonEmptyPathText: string; inline;
{ P2-145 会话必需单源（ParseExportOptions + ParseStateOptionsTcp +
  ParseBreakpointOptions 共三处手写，改词须三改；
  此处叶常量唯一文本环 + 纯函数，三腿同词消费，
  门测同词钉住）。 }
function CliSessionRequiredText: string; inline;
{ P2-146 断点必需双腿单源（ParseBreakpointOptions `--id is required` 一腿 +
  `--tool is required` 一腿共两处手写，改词须两改；
  此处叶常量双件唯一文本环 + 双纯函数，双腿同词消费，
  门测同词钉住）。 }
function CliIdRequiredText: string; inline;
function CliToolRequiredText: string; inline;
{ P2-147 互斥对双腿单源（ParseExportOptions `--sanitize and --raw are mutually exclusive` 一腿 +
  ParseBreakpointOptions `--approve and --deny are mutually exclusive` 一腿共两处手写，改词须两改；
  此处叶常量双件唯一文本环 + 双纯函数，双腿同词消费，
  门测同词钉住）。 }
function CliSanitizeRawMutexText: string; inline;
function CliApproveDenyMutexText: string; inline;
{ P2-148 域内有效性五腿单源（ParseBreakpointOptions decide/set 域内五处手写，
  改词须五改；此处叶常量五件唯一文本环 + 五纯函数，五腿同词消费，
  门测同词钉住）。 }
function CliApproveDenyOnlyDecideText: string; inline;
function CliToolSetDecideOnlyText: string; inline;
function CliIdSetClearDecideOnlyText: string; inline;
function CliToolSetOnlyText: string; inline;
function CliApproveOrDenyRequiredText: string; inline;
{ P2-149 daemon 裸端口非法单源（ParseServerDaemonOptions daemon 裸形一处手写，
  改词须一改；P2-139 `'--port invalid (want 1..65535)'` 分属它文不动；
  此处叶常量唯一文本环 + 纯函数，一腿同词消费，门测同词钉住）。 }
function CliDaemonPortInvalidText: string; inline;

implementation

uses
  nextpas.core.text.conv;

const
  { P2-134 重复旗标叶常量唯一文本环（前缀单件；
    SkipRelayFlag + TakeRelayValue + breakpoint TakeValue/TakeSwitch
    四腿同词消费，门测同词钉住）。 }
  kCliDuplicatePrefix = 'duplicate ';

{ P2-134 重复旗标纯函数（叶常量唯一文本环） }
function CliDuplicateText(const AFlag: string): string; inline;
begin
  Result := kCliDuplicatePrefix + AFlag;
end;

  { P2-135 取值后缀叶常量唯一文本环（双后缀；
    SkipRelayFlag + TakeRelayValue + breakpoint TakeValue 六腿同词消费，
    门测同词钉住）。 }
const
  kCliRequiresValueSuffix = ' requires a value';
  kCliRequiresNonEmptySuffix = ' requires a non-empty value';

{ P2-135 取值后缀纯函数（叶常量唯一文本环） }
function CliRequiresValueText(const AFlag: string): string; inline;
begin
  Result := AFlag + kCliRequiresValueSuffix;
end;

function CliRequiresNonEmptyText(const AFlag: string): string; inline;
begin
  Result := AFlag + kCliRequiresNonEmptySuffix;
end;

  { P2-136 未知项叶常量唯一文本环（三前缀；
    daemon unknown option 一腿 + breakpoint subcommand/flag 双腿同词消费，
    门测同词钉住）。 }
const
  kCliUnknownOptionPrefix = 'unknown option: ';
  kCliUnknownBpSubcommandPrefix = 'unknown breakpoint subcommand: ';
  kCliUnknownBpFlagPrefix = 'unknown breakpoint flag: ';

{ P2-136 未知项纯函数（叶常量唯一文本环） }
function CliUnknownOptionText(const AOpt: string): string; inline;
begin
  Result := kCliUnknownOptionPrefix + AOpt;
end;

function CliUnknownBpSubcommandText(const ASub: string): string; inline;
begin
  Result := kCliUnknownBpSubcommandPrefix + ASub;
end;

function CliUnknownBpFlagText(const AOpt: string): string; inline;
begin
  Result := kCliUnknownBpFlagPrefix + AOpt;
end;

  { P2-137 互斥叶常量唯一文本环（单件；
    ParseServerDaemonOptions + ParseTuiOptions 双腿同词消费，
    门测同词钉住）。 }
const
  kCliUdsTcpMutexText = '--uds cannot be combined with --addr/--port';

{ P2-137 互斥纯函数（叶常量唯一文本环） }
function CliUdsTcpMutexText: string; inline;
begin
  Result := kCliUdsTcpMutexText;
end;

  { P2-138 成对叶常量唯一文本环（单件；
    TcpEndpoint + Tui + StateTcp + Breakpoint 四腿同词消费，
    门测同词钉住）。 }
const
  kCliTcpPairText = '--addr and --port must be given together';

{ P2-138 成对纯函数（叶常量唯一文本环） }
function CliTcpPairText: string; inline;
begin
  Result := kCliTcpPairText;
end;

  { P2-139 端口非法叶常量唯一文本环（单件；
    TcpEndpoint + Tui + StateTcp + Breakpoint 四腿同词消费，
    门测同词钉住）。 }
const
  kCliPortInvalidText = '--port invalid (want 1..65535)';

{ P2-139 端口非法纯函数（叶常量唯一文本环） }
function CliPortInvalidText: string; inline;
begin
  Result := kCliPortInvalidText;
end;

  { P2-140 未知端点叶常量唯一文本环（双前缀；
    TcpEndpoint unknown tcp 一腿 + Tui unknown tui 一腿同词消费，
    门测同词钉住）。 }
const
  kCliUnknownTcpFlagPrefix = 'unknown tcp flag: ';
  kCliUnknownTuiFlagPrefix = 'unknown tui flag: ';

{ P2-140 未知端点纯函数（叶常量唯一文本环） }
function CliUnknownTcpFlagText(const AOpt: string): string; inline;
begin
  Result := kCliUnknownTcpFlagPrefix + AOpt;
end;

function CliUnknownTuiFlagText(const AOpt: string): string; inline;
begin
  Result := kCliUnknownTuiFlagPrefix + AOpt;
end;

  { P2-141 未知导出/状态叶常量唯一文本环（双前缀；
    Export unknown export 一腿 + StateTcp unknown state 一腿同词消费，
    门测同词钉住）。 }
const
  kCliUnknownExportFlagPrefix = 'unknown export flag: ';
  kCliUnknownStateFlagPrefix = 'unknown state flag: ';

{ P2-141 未知导出/状态纯函数（叶常量唯一文本环） }
function CliUnknownExportFlagText(const AOpt: string): string; inline;
begin
  Result := kCliUnknownExportFlagPrefix + AOpt;
end;

function CliUnknownStateFlagText(const AOpt: string): string; inline;
begin
  Result := kCliUnknownStateFlagPrefix + AOpt;
end;

  { T-32 rewind 叶常量唯一文本环（未知旗标前缀 + --to 缺失/非法双件；
    ParseRewindOptions 单腿同词消费，门测同词钉住）。 }
const
  kCliUnknownRewindFlagPrefix = 'unknown rewind flag: ';
  kCliRewindToRequiredText = 'session rewind requires --to <n>';
  kCliRewindToInvalidPrefix = '--to must be a non-negative integer: ';

{ T-32 rewind 纯函数（叶常量唯一文本环） }
function CliUnknownRewindFlagText(const AOpt: string): string; inline;
begin
  Result := kCliUnknownRewindFlagPrefix + AOpt;
end;

function CliRewindToRequiredText: string; inline;
begin
  Result := kCliRewindToRequiredText;
end;

function CliRewindToInvalidText(const AValue: string): string; inline;
begin
  Result := kCliRewindToInvalidPrefix + AValue;
end;

  { T-32 recover 叶常量唯一文本环（未知旗标前缀 + 互斥 + turn 非法；
    ParseRecoverOptions 单腿同词消费，门测同词钉住）。 }
const
  kCliUnknownRecoverFlagPrefix = 'unknown recover flag: ';
  kCliRecoverMutexText = '--retry and --abandon are mutually exclusive';
  kCliRecoverTurnInvalidPrefix = 'turn id must be tN or N: ';

{ T-32 recover 纯函数（叶常量唯一文本环） }
function CliUnknownRecoverFlagText(const AOpt: string): string; inline;
begin
  Result := kCliUnknownRecoverFlagPrefix + AOpt;
end;

function CliRecoverMutexText: string; inline;
begin
  Result := kCliRecoverMutexText;
end;

function CliRecoverTurnInvalidText(const AValue: string): string; inline;
begin
  Result := kCliRecoverTurnInvalidPrefix + AValue;
end;

  { P2-142 uds 路径叶常量唯一文本环（双后缀；
    Daemon 缺值/空值双腿 + Tui 缺值/空值双腿同词消费，
    门测同词钉住）。 }
const
  kCliUdsRequiresPathText = '--uds requires a path';
  kCliUdsRequiresNonEmptyPathText = '--uds requires a non-empty path';

{ P2-142 uds 路径纯函数（叶常量唯一文本环） }
function CliUdsRequiresPathText: string; inline;
begin
  Result := kCliUdsRequiresPathText;
end;

function CliUdsRequiresNonEmptyPathText: string; inline;
begin
  Result := kCliUdsRequiresNonEmptyPathText;
end;

  { P2-145 会话必需叶常量唯一文本环（单件；
    Export + StateTcp + Breakpoint 三腿同词消费，
    门测同词钉住）。 }
const
  kCliSessionRequiredText = '--session is required';

{ P2-145 会话必需纯函数（叶常量唯一文本环） }
function CliSessionRequiredText: string; inline;
begin
  Result := kCliSessionRequiredText;
end;

  { P2-146 断点必需叶常量唯一文本环（双件；
    `--id is required` 一腿 + `--tool is required` 一腿同词消费，
    门测同词钉住）。 }
const
  kCliIdRequiredText = '--id is required';
  kCliToolRequiredText = '--tool is required';

{ P2-146 断点必需纯函数（叶常量唯一文本环） }
function CliIdRequiredText: string; inline;
begin
  Result := kCliIdRequiredText;
end;

function CliToolRequiredText: string; inline;
begin
  Result := kCliToolRequiredText;
end;

  { P2-147 互斥对叶常量唯一文本环（双件；
    Export sanitize/raw 一腿 + Breakpoint approve/deny 一腿同词消费，
    门测同词钉住）。 }
const
  kCliSanitizeRawMutexText = '--sanitize and --raw are mutually exclusive';
  kCliApproveDenyMutexText = '--approve and --deny are mutually exclusive';

{ P2-147 互斥对纯函数（叶常量唯一文本环） }
function CliSanitizeRawMutexText: string; inline;
begin
  Result := kCliSanitizeRawMutexText;
end;

function CliApproveDenyMutexText: string; inline;
begin
  Result := kCliApproveDenyMutexText;
end;

  { P2-148 域内有效性叶常量唯一文本环（五件；
    decide/set 域内五腿同词消费，门测同词钉住）。 }
const
  kCliApproveDenyOnlyDecideText = '--approve/--deny is only valid with decide';
  kCliToolSetDecideOnlyText = '--tool/--input/--disabled/--approve/--deny is only valid with set/decide';
  kCliIdSetClearDecideOnlyText = '--id is only valid with set/clear/decide';
  kCliToolSetOnlyText = '--tool/--input/--disabled is only valid with set';
  kCliApproveOrDenyRequiredText = '--approve or --deny is required';

{ P2-148 域内有效性纯函数（叶常量唯一文本环） }
function CliApproveDenyOnlyDecideText: string; inline;
begin
  Result := kCliApproveDenyOnlyDecideText;
end;

function CliToolSetDecideOnlyText: string; inline;
begin
  Result := kCliToolSetDecideOnlyText;
end;

function CliIdSetClearDecideOnlyText: string; inline;
begin
  Result := kCliIdSetClearDecideOnlyText;
end;

function CliToolSetOnlyText: string; inline;
begin
  Result := kCliToolSetOnlyText;
end;

function CliApproveOrDenyRequiredText: string; inline;
begin
  Result := kCliApproveOrDenyRequiredText;
end;

  { P2-149 daemon 裸端口非法叶常量唯一文本环（单件；
    ParseServerDaemonOptions daemon 裸形一腿同词消费，
    门测同词钉住）。 }
const
  kCliDaemonPortInvalidText = '--port invalid';

{ P2-149 daemon 裸端口非法纯函数（叶常量唯一文本环） }
function CliDaemonPortInvalidText: string; inline;
begin
  Result := kCliDaemonPortInvalidText;
end;

function SetSessionMode(const AMode: TCliSessionMode; const AValue: string;
  const AHasValue: Boolean; var ACurMode: TCliSessionMode; var ASessId: string): Boolean;
begin
  Result := False;
  if ACurMode <> csmNone then
    Exit;
  if AHasValue then
  begin
    if AValue = '' then
      Exit;
    ASessId := AValue;
  end;
  ACurMode := AMode;
  Result := True;
end;

function StrToUInt16Safe(const S: string): UInt16;
var
  I, V: Integer;
begin
  Result := 0;
  if S = '' then
    Exit;
  V := 0;
  for I := 1 to Length(S) do
  begin
    if (S[I] < '0') or (S[I] > '9') then
      Exit;
    V := V * 10 + (Ord(S[I]) - Ord('0'));
    if V > 65535 then
      Exit;
  end;
  Result := UInt16(V);
end;

function ParseServerDaemonOptions(const ARest: array of string; out AAddr: string;
  out APort: UInt16; out AUds: string; out AHasTcp: Boolean;
  out AErr: string): Boolean;
var
  I, J: Integer;
  AddrSeen, PortSeen, UdsSeen, ZeroOK: Boolean;
  { R3 L2 出站三旗标：本解析只做形状校验（去重/非空/吞值），值归
    ParseRelayOutboundOptions authoritative 解析（serverops 双调同源）。 }
  HubSeen: array[0..2] of Boolean;

  function SkipRelayFlag(const AFlag: string; AIdx: Integer): Boolean;
  begin
    Result := False;
    if HubSeen[AIdx] then
    begin
      AErr := CliDuplicateText(AFlag);
      Exit;
    end;
    if I >= High(ARest) then
    begin
      AErr := CliRequiresValueText(AFlag);
      Exit;
    end;
    Inc(I);
    if ARest[I] = '' then
    begin
      AErr := CliRequiresNonEmptyText(AFlag);
      Exit;
    end;
    HubSeen[AIdx] := True;
    Result := True;
  end;

begin
  AAddr := '127.0.0.1';
  APort := 0;
  AUds := '';
  AHasTcp := False;
  AErr := '';
  AddrSeen := False;
  PortSeen := False;
  UdsSeen := False;
  HubSeen[0] := False;
  HubSeen[1] := False;
  HubSeen[2] := False;
  Result := False;
  I := 0;
  while I <= High(ARest) do
  begin
    if ARest[I] = '--addr' then
    begin
      if AddrSeen then
      begin
        AErr := CliDuplicateText('--addr');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliRequiresValueText('--addr');
        Exit;
      end;
      Inc(I);
      if ARest[I] = '' then
      begin
        AErr := CliRequiresNonEmptyText('--addr');
        Exit;
      end;
      AAddr := ARest[I];
      AddrSeen := True;
    end
    else if ARest[I] = '--port' then
    begin
      if PortSeen then
      begin
        AErr := CliDuplicateText('--port');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliRequiresValueText('--port');
        Exit;
      end;
      Inc(I);
      APort := StrToUInt16Safe(ARest[I]);
      if APort = 0 then
      begin
        ZeroOK := ARest[I] <> '';
        for J := 1 to Length(ARest[I]) do
          if ARest[I][J] <> '0' then
            ZeroOK := False;
        if not ZeroOK then
        begin
          AErr := CliDaemonPortInvalidText;
          Exit;
        end;
      end;
      PortSeen := True;
    end
    else if ARest[I] = '--uds' then
    begin
      if UdsSeen then
      begin
        AErr := CliDuplicateText('--uds');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliUdsRequiresPathText;
        Exit;
      end;
      Inc(I);
      if ARest[I] = '' then
      begin
        AErr := CliUdsRequiresNonEmptyPathText;
        Exit;
      end;
      AUds := ARest[I];
      UdsSeen := True;
    end
    else if ARest[I] = '--hub-url' then
    begin
      if not SkipRelayFlag('--hub-url', 0) then
        Exit;
    end
    else if ARest[I] = '--hub-ticket' then
    begin
      if not SkipRelayFlag('--hub-ticket', 1) then
        Exit;
    end
    else if ARest[I] = '--tenant' then
    begin
      if not SkipRelayFlag('--tenant', 2) then
        Exit;
    end
    else
    begin
      AErr := CliUnknownOptionText(ARest[I]);
      Exit;
    end;
    Inc(I);
  end;
  if (AUds <> '') and (AddrSeen or PortSeen) then
  begin
    AErr := CliUdsTcpMutexText;
    Exit;
  end;
  AHasTcp := AddrSeen or PortSeen;
  Result := True;
end;

function ParseRelayOutboundOptions(const ARest: array of string; out AHubUrl,
  AHubTicket, ATenant, AErr: string): Boolean;
var
  I: Integer;
  UrlSeen, TicketSeen, TenantSeen: Boolean;

  function TakeRelayValue(const AFlag: string; var ASeen: Boolean;
    var AOut: string): Boolean;
  begin
    Result := False;
    if ASeen then
    begin
      AErr := CliDuplicateText(AFlag);
      Exit;
    end;
    if I >= High(ARest) then
    begin
      AErr := CliRequiresValueText(AFlag);
      Exit;
    end;
    Inc(I);
    if ARest[I] = '' then
    begin
      AErr := CliRequiresNonEmptyText(AFlag);
      Exit;
    end;
    AOut := ARest[I];
    ASeen := True;
    Result := True;
  end;

begin
  AHubUrl := '';
  AHubTicket := '';
  ATenant := '';
  AErr := '';
  UrlSeen := False;
  TicketSeen := False;
  TenantSeen := False;
  Result := False;
  I := 0;
  while I <= High(ARest) do
  begin
    if ARest[I] = '--hub-url' then
    begin
      if not TakeRelayValue('--hub-url', UrlSeen, AHubUrl) then
        Exit;
    end
    else if ARest[I] = '--hub-ticket' then
    begin
      if not TakeRelayValue('--hub-ticket', TicketSeen, AHubTicket) then
        Exit;
    end
    else if ARest[I] = '--tenant' then
    begin
      if not TakeRelayValue('--tenant', TenantSeen, ATenant) then
        Exit;
    end;
    { 外域旗标跳过：未知项由 ParseServerDaemonOptions fail-closed。 }
    Inc(I);
  end;
  Result := True;
end;

function IsAnalyzeForeignFlag(const A: string): Boolean;
begin
  Result := (A = '--out') or (A = '--addr') or (A = '--port') or
    (A = '--uds') or (A = '--ref') or (A = '--materializer') or
    (A = '--mode') or (A = '--stdio') or (A = '--hub-url') or
    (A = '--hub-ticket') or (A = '--tenant');
end;

function ParseWorktreeMaterializer(const S: string; out M: string): Boolean;
begin
  Result := True;
  if (S = '') or (S = 'auto') then
    M := 'auto'
  else if S = 'linked' then
    M := 'linked'
  else if S = 'copy' then
    M := 'copy'
  else if S = 'cow' then
    M := 'cow'
  else
  begin
    M := 'auto';
    Result := False;
  end;
end;

function ParseWorktreeApplyMode(const S: string; out M: TApplyMode): Boolean;
begin
  if S = '' then
  begin
    M := amCommits;
    Exit(True);
  end;
  Result := TryStrToApplyMode(S, M);
  if not Result then
    M := amCommits;
end;

function IsLoopbackAddress(const AAddr: string): Boolean;
var
  I, Octet, Dots: Integer;
  L: string;
begin
  L := LowerCase(AAddr);
  Result := (L = 'localhost') or (L = '::1');
  if Result then
    Exit;
  if Copy(L, 1, 7) = '::ffff:' then
    L := Copy(L, 8, Length(L) - 7);
  Result := False;
  if Copy(L, 1, 4) <> '127.' then
    Exit;
  if Length(L) <= 4 then
    Exit;
  { 127.x…x（inet_aton 短写：1-3 段，每段 1-3 位数字且值 ≤255；
    '127.1' 短回环仍认，'127.999.999.999' 不再误判回环） }
  Octet := -1;
  Dots := 0;
  for I := 5 to Length(L) do
    if L[I] = '.' then
    begin
      if (Octet < 0) or (Octet > 255) or (Dots >= 2) then
        Exit;
      Octet := -1;
      Inc(Dots);
    end
    else if (L[I] >= '0') and (L[I] <= '9') then
    begin
      if Octet < 0 then
        Octet := 0;
      Octet := Octet * 10 + (Ord(L[I]) - Ord('0'));
      if Octet > 255 then
        Exit;
    end
    else
      Exit;
  Result := (Dots <= 2) and (Octet >= 0);
end;

{ M14-L5-②：绑定分类单源（回环口径复用 IsLoopbackAddress，不写第二份
  127/8 判定；通配只认 '0.0.0.0' / '::' 全零字面量）。 }
function LanBindClass(const AAddr: string): TLanBindClass;
var
  L: string;
begin
  L := Trim(AAddr);
  if L = '' then
    Exit(lbEmpty);
  if IsLoopbackAddress(L) then
    Exit(lbLoopback);
  if (L = '0.0.0.0') or (L = '::') then
    Exit(lbWildcard);
  Exit(lbLan);
end;

{ M14-L5-②：同机可拨 host（通配 listener 本机拨回环；跨机对端拨绑定 IP，
  由调用方按组网填 CODE888_TEST_CROSS_HOST，不在本函数猜测）。 }
function LanDialHost(const ABind: string): string;
begin
  case LanBindClass(ABind) of
    lbWildcard, lbEmpty:
      Exit('127.0.0.1');
  end;
  Result := Trim(ABind);
end;

{ M14-L5-②：与 `not IsLoopbackAddress` 逐字同义（含空串），serverops
  非回环分支（拒启无 token + 监听提示）行为零变。 }
function LanBindIsNonLoopback(const AAddr: string): Boolean;
begin
  Result := LanBindClass(AAddr) <> lbLoopback;
end;

{ P3-bpcli：argv 断点命令预判实现。跳表与 RunCli 全局提取同源（值旗
  --format/--profile/--sandbox/--provider/--config/-r/--resume/-s/--session-id
  吞一值；裸开关 --tools/--local/--stdio/--output-last-message/-c/--continue
  吞零；--allow/--deny 吞一值——M11 对或 decide 开关与其后词，预判只关心
  命令候选词位置，两形同吞）；首个非旗标即命令候选（未知横杠词即 False）。 }
function ArgsHaveBreakpointCommand(const Args: array of string): Boolean;
var
  K: Integer;
  A: string;
begin
  Result := False;
  K := 0;
  while K <= High(Args) do
  begin
    A := Args[K];
    if (A = '--format') or (A = '--profile') or (A = '--sandbox') or
      (A = '--provider') or (A = '--config') or (A = '-r') or
      (A = '--resume') or (A = '-s') or (A = '--session-id') then
      Inc(K, 2)
    else if (A = '--tools') or (A = '--local') or (A = '--stdio') or
      (A = '--output-last-message') or (A = '-c') or (A = '--continue') then
      Inc(K)
    else if (A = '--allow') or (A = '--deny') then
      Inc(K, 2)
    else if (A <> '') and (A[1] = '-') then
      Exit
    else
    begin
      Result := A = 'breakpoint';
      Exit;
    end;
  end;
end;

function ParseCliCommand(const Args: array of string; out Cmd: TCliCommand;
  out Rest: TCliStringArray; out SessMode: TCliSessionMode;
  out SessId: string): Integer;
var
  I, N: Integer;
  A: string;
  Positional: TCliStringArray;
  PCount: Integer;
begin
  Cmd := ccNone;
  SetLength(Rest, 0);
  SessMode := csmNone;
  SessId := '';
  Result := 0;
  SetLength(Positional, 0);
  PCount := 0;
  I := 0;
  while I <= High(Args) do
  begin
    A := Args[I];
    if (A = '-r') or (A = '--resume') then
    begin
      if I >= High(Args) then
      begin
        Result := 1;
        Exit;
      end;
      Inc(I);
      if not SetSessionMode(csmResume, Args[I], True, SessMode, SessId) then
      begin
        Result := 1;
        Exit;
      end;
    end
    else if (A = '-c') or (A = '--continue') then
    begin
      if not SetSessionMode(csmContinue, '', False, SessMode, SessId) then
      begin
        Result := 1;
        Exit;
      end;
    end
    else if (A = '-s') or (A = '--session-id') then
    begin
      if I >= High(Args) then
      begin
        Result := 1;
        Exit;
      end;
      Inc(I);
      if not SetSessionMode(csmSessionId, Args[I], True, SessMode, SessId) then
      begin
        Result := 1;
        Exit;
      end;
    end
    else
    begin
      SetLength(Positional, PCount + 1);
      Positional[PCount] := A;
      Inc(PCount);
    end;
    Inc(I);
  end;
  if PCount = 0 then
  begin
    if SessMode = csmResume then
    begin
      Cmd := ccResume;
      Exit;
    end;
    if SessMode = csmContinue then
    begin
      Cmd := ccContinue;
      Exit;
    end;
    if SessMode = csmSessionId then
    begin
      Cmd := ccSessionId;
      Exit;
    end;
    Cmd := ccHelp;
    Exit;
  end;
  A := Positional[0];
  if (A = 'version') or (A = '--version') or (A = '-V') then
  begin
    Cmd := ccVersion;
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
    Exit;
  end;
  if A = 'tui' then
  begin
    Cmd := ccTui;
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
    Exit;
  end;
  if (A = 'help') or (A = '--help') or (A = '-h') then
  begin
    Cmd := ccHelp;
    Exit;
  end;
  if A = 'analyze' then
  begin
    Cmd := ccAnalyze;
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
    Exit;
  end;
  if A = 'doctor' then
  begin
    Cmd := ccDoctor;
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
    Exit;
  end;

  if A = 'models' then
  begin
    Cmd := ccModels;
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
    Exit;
  end;
  if A = 'init' then
  begin
    Cmd := ccInit;
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
    Exit;
  end;
  if A = 'login' then
  begin
    Cmd := ccLogin;
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
    Exit;
  end;
  if A = 'logout' then
  begin
    Cmd := ccLogout;
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
    Exit;
  end;
  if A = 'auth' then
  begin
    if (PCount >= 2) and ((Positional[1] = 'status') or
      (Positional[1] = 'migrate-keyring')) then
    begin
      Cmd := ccAuth;
      N := PCount - 1;
      SetLength(Rest, N);
      for I := 1 to PCount - 1 do
        Rest[I - 1] := Positional[I];
      Exit;
    end;
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;
  if A = 'config' then
  begin
    { LR-44：配置面工具。schema=键表机器可读出口；migrate=格式版本迁移。
      子式缺失/未知即 usage 错误（exit 1），不猜。 }
    if (PCount >= 2) and
      ((Positional[1] = 'schema') or (Positional[1] = 'migrate') or
       (Positional[1] = 'recover')) then
    begin
      Cmd := ccConfig;
      N := PCount - 1;
      SetLength(Rest, N);
      for I := 1 to PCount - 1 do
        Rest[I - 1] := Positional[I];
      Exit;
    end;
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;
  if A = 'errors' then
  begin
    if (PCount >= 2) and (Positional[1] = 'list') then
    begin
      Cmd := ccErrors;
      N := PCount - 1;
      SetLength(Rest, N);
      for I := 1 to PCount - 1 do
        Rest[I - 1] := Positional[I];
      Exit;
    end;
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;
  if A = 'completion' then
  begin
    Cmd := ccCompletion;
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
    Exit;
  end;
  if A = 'daemon' then
  begin
    { MC5 可观测面的用户入口：`daemon status`（UDS 默认，--addr/--port 远端）。
      无子式/未知子式即 1；`--format` 由 RunCli 全局抽取。 }
    if (PCount >= 2) and (Positional[1] = 'status') then
    begin
      Cmd := ccDaemonStatus;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;
  if A = 'server' then
  begin
    if (PCount >= 2) and (Positional[1] = 'lsp') then
    begin
      Cmd := ccServerLsp;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'daemon') then
    begin
      Cmd := ccServerDaemon;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'schema') then
    begin
      Cmd := ccServerSchema;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;
  if A = 'usage' then
  begin
    { A05：usage/cost 查询（本地只读汇总；--session/--format plain|json）。 }
    Cmd := ccUsage;
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
    Exit;
  end;
  if A = 'session' then
  begin
    if (PCount >= 2) and (Positional[1] = 'list') then
    begin
      Cmd := ccSessionList;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'state') then
    begin
      { L2-3：session state 快照短命令（旗标细解析下沉 ParseStateOptions） }
      Cmd := ccSessionState;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'rewind') then
    begin
      { T-32：session rewind --to <n>（保留前 n 个 user turn；旗标细解析
        下沉 ParseRewindOptions）。 }
      Cmd := ccSessionRewind;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'recover') then
    begin
      { T-32：session recover（运行层 journal 未收尾 turn：列表 / --retry /
        --abandon；旗标细解析下沉 ParseRecoverOptions）。 }
      Cmd := ccSessionRecover;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'verify') then
    begin
      { R910：session verify（会话完整性体检；旗标复用 ParseStateOptions）。 }
      Cmd := ccSessionVerify;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'import') then
    begin
      { R206：跨 agent 会话导入（codex rollout / 通用 jsonl）。
        导入后落成普通会话，-r <id> 直接接续。 }
      Cmd := ccSessionImport;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'migrate') then
    begin
      { LR-44：会话格式迁移（缺 session_format 的旧档补 1；未来版本拒绝）。 }
      Cmd := ccSessionMigrate;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'delete') then
    begin
      { P02：session delete <id> --yes（破坏性确认 + 活跃保护）。 }
      Cmd := ccSessionDelete;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'fork') then
    begin
      { 0.3.0：session fork <id> [--title <t>] [--message <msg-id>]
        TUI 早已支持在消息节点上 fork（session.nodemodal 经 ForkSessionEx），
        但 CLI 一直没有对应入口——同一能力在一个界面能用、另一个不能用。
        这里补上：不指定 --message 时从会话末尾 fork（= 完整副本另起一支）。 }
      Cmd := ccSessionFork;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'undo') then
    begin
      { R189：session undo --session <id> [--last] [--force] [--yes]
        只回最后一个 turn 的文件改动；不带 --yes 只出计划。 }
      Cmd := ccSessionUndo;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'gc') then
    begin
      { P02：session gc [--dry-run] [--older-than D] [--max-size S] [--yes]。 }
      Cmd := ccSessionGc;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'replay') then
    begin
      { R906：session replay（确定性重放：--list 列记录 / --turn 选条 /
        --verify 逐字节比对；旗标细解析下沉 ParseReplayOptions）。 }
      Cmd := ccSessionReplay;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;
  if A = 'worktree' then
  begin
    if (PCount >= 2) and (Positional[1] = 'list') then
    begin
      Cmd := ccWorktreeList;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'create') then
    begin
      Cmd := ccWorktreeCreate;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'remove') then
    begin
      Cmd := ccWorktreeRemove;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'apply') then
    begin
      Cmd := ccWorktreeApply;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;
  if A = 'export' then
  begin
    { Wave 4 刀 18：顶层导出命令（旗标细解析下沉 ParseExportOptions） }
    Cmd := ccExport;
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
    Exit;
  end;
  if A = 'permission' then
  begin
    { P2（surpass-final §5 刀 1）：permission rules 输出面（D33 审计导出行协议） }
    if (PCount >= 2) and (Positional[1] = 'rules') then
    begin
      Cmd := ccPermissionRules;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'explain') then
    begin
      { F01：权限解释（纯裁决；--tool/--class/--input/--mode）。 }
      Cmd := ccPermissionExplain;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;
  if A = 'breakpoint' then
  begin
    { P3-bpcli：断点 argv 管理入口（set/clear/list/decide；旗标细解析下沉
      ParseBreakpointOptions；裸词/未知子式即 1，用法错误先于副作用）。 }
    if PCount >= 2 then
    begin
      if Positional[1] = 'set' then
        Cmd := ccBreakpointSet
      else if Positional[1] = 'clear' then
        Cmd := ccBreakpointClear
      else if Positional[1] = 'list' then
        Cmd := ccBreakpointList
      else if Positional[1] = 'decide' then
        Cmd := ccBreakpointDecide
      else
        Cmd := ccUnknown;
      if Cmd <> ccUnknown then
      begin
        N := PCount - 2;
        SetLength(Rest, N);
        for I := 2 to PCount - 1 do
          Rest[I - 2] := Positional[I];
        Exit;
      end;
    end;
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;
  if A = 'acp' then
  begin
    if PCount > 1 then
    begin
      Cmd := ccUnknown;
      Result := 1;
      Exit;
    end;
    Cmd := ccAcp;
    Rest := nil;
    Exit;
  end;
  if A = 'bg' then
  begin
    { R01：后台会话控制面。子式/旗标由 CliBg 细解析（裸 bg → 1）。 }
    Cmd := ccBg;
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
    Exit;
  end;
  if A = 'jobs' then
  begin
    { P2-9：jobs 只读面 argv 入口（list 单式；旗标集与 breakpoint list
      同形：--session 必需 + --addr/--port 须成对；细解析复用
      ParseBreakpointOptions('list')，裸词/未知子式即 1，用法错误先于
      副作用；list 无 --deny/--approve 开关，与 M11 无同形歧义，
      不需 ArgsHave* 预判）。 }
    if (PCount >= 2) and (Positional[1] = 'list') then
    begin
      Cmd := ccJobsList;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;
  if A = 'mcp' then
  begin
    { T-24：MCP 只读探测面（list/status 双式；无子式/未知子式即 1）。
      无位置参数；`--format` 已由 RunCli 全局抽取。 }
    if PCount >= 2 then
    begin
      if Positional[1] = 'list' then
        Cmd := ccMcpList
      else if Positional[1] = 'status' then
        Cmd := ccMcpStatus
      else
      begin
        Cmd := ccUnknown;
        Result := 1;
        Exit;
      end;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;
  if A = 'workflow' then
  begin
    { T-31：workflow 面（list/run/status 三式；无子式/未知子式即 1）。
      `--format` 由 RunCli 全局抽取；`--provider` 由 RunCli 抽取；
      `--file/--session` 与 name 留在 Rest 由 CliWorkflow* 细解析。 }
    if PCount >= 2 then
    begin
      if Positional[1] = 'list' then
        Cmd := ccWorkflowList
      else if Positional[1] = 'run' then
        Cmd := ccWorkflowRun
      else if Positional[1] = 'status' then
        Cmd := ccWorkflowStatus
      else
      begin
        Cmd := ccUnknown;
        Result := 1;
        Exit;
      end;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;
  if A = 'turn' then
  begin
    { P2-40：turn 取消面 argv 入口（cancel 单式；旗标集与 jobs list
      同形：--session 必需 + --addr/--port 须成对；细解析复用
      ParseBreakpointOptions('list')（cancel 无 --id/--tool 开关，
      域外旗一律 1）；裸词/未知子式即 1，用法错误先于副作用）。 }
    if (PCount >= 2) and (Positional[1] = 'cancel') then
    begin
      Cmd := ccTurnCancel;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;
  if (SessMode = csmResume) or (SessMode = csmContinue) or
    (SessMode = csmSessionId) then
  begin
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;
  Cmd := ccUnknown;
  Result := 1;
end;

{ Wave 4 刀 18：export 旗标纯解析实现 }
function ParseExportOptions(const ARest: array of string; out ASession,
  AOut: string; out ASanitize, AShareLink: Boolean;
  out AErr: string): Boolean;
var
  I: Integer;
  SanSeen, RawSeen, ShareLinkSeen: Boolean;
begin
  Result := False;
  ASession := '';
  AOut := '';
  ASanitize := True;
  AShareLink := False;
  AErr := '';
  SanSeen := False;
  RawSeen := False;
  ShareLinkSeen := False;
  I := 0;
  while I <= High(ARest) do
  begin
    if ARest[I] = '--session' then
    begin
      if ASession <> '' then
      begin
        AErr := CliDuplicateText('--session');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliRequiresValueText('--session');
        Exit;
      end;
      Inc(I);
      if ARest[I] = '' then
      begin
        AErr := CliRequiresNonEmptyText('--session');
        Exit;
      end;
      ASession := ARest[I];
    end
    else if ARest[I] = '--out' then
    begin
      if AOut <> '' then
      begin
        AErr := CliDuplicateText('--out');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliRequiresValueText('--out');
        Exit;
      end;
      Inc(I);
      if ARest[I] = '' then
      begin
        AErr := CliRequiresNonEmptyText('--out');
        Exit;
      end;
      AOut := ARest[I];
    end
    else if ARest[I] = '--sanitize' then
    begin
      if SanSeen then
      begin
        AErr := CliDuplicateText('--sanitize');
        Exit;
      end;
      SanSeen := True;
    end
    else if ARest[I] = '--raw' then
    begin
      if RawSeen then
      begin
        AErr := CliDuplicateText('--raw');
        Exit;
      end;
      RawSeen := True;
    end
    else if ARest[I] = '--share-link' then
    begin
      if ShareLinkSeen then
      begin
        AErr := CliDuplicateText('--share-link');
        Exit;
      end;
      ShareLinkSeen := True;
      AShareLink := True;
    end
    else
    begin
      AErr := CliUnknownExportFlagText(ARest[I]);
      Exit;
    end;
    Inc(I);
  end;
  if SanSeen and RawSeen then
  begin
    AErr := CliSanitizeRawMutexText;
    Exit;
  end;
  ASanitize := not RawSeen;
  if ASession = '' then
  begin
    AErr := CliSessionRequiredText;
    Exit;
  end;
  Result := True;
end;

{ L2-3：state 旗标纯解析（--session 必需；export 同 strict 族） }
{ M14-L5-② T-X2：远端端点纯解析（只认 --addr/--port；空 Rest 即本地态
  AHasTcp=False；显式远端须双给（--addr + --port），单给即 False；
  未知项/重复/空值/非法端口一律 False + AErr）。 }
function ParseTcpEndpointOptions(const ARest: array of string;
  out AAddr: string; out APort: UInt16; out AHasTcp: Boolean;
  out AErr: string): Boolean;
var
  I: Integer;
  AddrSeen, PortSeen: Boolean;
begin
  Result := False;
  AAddr := '';
  APort := 0;
  AHasTcp := False;
  AErr := '';
  AddrSeen := False;
  PortSeen := False;
  I := 0;
  while I <= High(ARest) do
  begin
    if ARest[I] = '--addr' then
    begin
      if AddrSeen then
      begin
        AErr := CliDuplicateText('--addr');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliRequiresValueText('--addr');
        Exit;
      end;
      Inc(I);
      if Trim(ARest[I]) = '' then
      begin
        AErr := CliRequiresNonEmptyText('--addr');
        Exit;
      end;
      AAddr := Trim(ARest[I]);
      AddrSeen := True;
    end
    else if ARest[I] = '--port' then
    begin
      if PortSeen then
      begin
        AErr := CliDuplicateText('--port');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliRequiresValueText('--port');
        Exit;
      end;
      Inc(I);
      APort := StrToUInt16Safe(ARest[I]);
      if APort = 0 then
      begin
        AErr := CliPortInvalidText;
        Exit;
      end;
      PortSeen := True;
    end
    else
    begin
      AErr := CliUnknownTcpFlagText(ARest[I]);
      Exit;
    end;
    Inc(I);
  end;
  if AddrSeen <> PortSeen then
  begin
    AErr := CliTcpPairText;
    Exit;
  end;
  AHasTcp := AddrSeen and PortSeen;
  Result := True;
end;

{ P2-15 tui 跟随链路覆盖纯解析实现（见上注；`--uds` 路径原文直通，
  trim/空判由 `TuiUdsResolveSock` 单源收敛，不在此二次裁决；
  P2-30 TCP 臂：`--addr/--port` 复用 ParseTcpEndpointOptions 同语义
  同文案（重复/空值/非法端口/单给），`--uds` 与 TCP 臂互斥）。 }
function ParseTuiOptions(const ARest: array of string; out AUds, AAddr: string;
  out APort: UInt16; out AHasTcp: Boolean; out AErr: string): Boolean;
var
  I: Integer;
  UdsSeen, AddrSeen, PortSeen: Boolean;
begin
  Result := False;
  AUds := '';
  AAddr := '';
  APort := 0;
  AHasTcp := False;
  AErr := '';
  UdsSeen := False;
  AddrSeen := False;
  PortSeen := False;
  I := 0;
  while I <= High(ARest) do
  begin
    if ARest[I] = '--uds' then
    begin
      if UdsSeen then
      begin
        AErr := CliDuplicateText('--uds');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliUdsRequiresPathText;
        Exit;
      end;
      Inc(I);
      if Trim(ARest[I]) = '' then
      begin
        AErr := CliUdsRequiresNonEmptyPathText;
        Exit;
      end;
      AUds := ARest[I];
      UdsSeen := True;
    end
    else if ARest[I] = '--addr' then
    begin
      if AddrSeen then
      begin
        AErr := CliDuplicateText('--addr');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliRequiresValueText('--addr');
        Exit;
      end;
      Inc(I);
      if Trim(ARest[I]) = '' then
      begin
        AErr := CliRequiresNonEmptyText('--addr');
        Exit;
      end;
      AAddr := Trim(ARest[I]);
      AddrSeen := True;
    end
    else if ARest[I] = '--port' then
    begin
      if PortSeen then
      begin
        AErr := CliDuplicateText('--port');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliRequiresValueText('--port');
        Exit;
      end;
      Inc(I);
      APort := StrToUInt16Safe(ARest[I]);
      if APort = 0 then
      begin
        AErr := CliPortInvalidText;
        Exit;
      end;
      PortSeen := True;
    end
    else
    begin
      AErr := CliUnknownTuiFlagText(ARest[I]);
      Exit;
    end;
    Inc(I);
  end;
  if UdsSeen and (AddrSeen or PortSeen) then
  begin
    AErr := CliUdsTcpMutexText;
    Exit;
  end;
  if AddrSeen <> PortSeen then
  begin
    AErr := CliTcpPairText;
    Exit;
  end;
  AHasTcp := AddrSeen and PortSeen;
  Result := True;
end;

function ParseStateOptionsTcp(const ARest: array of string; out ASession: string;
  out AAddr: string; out APort: UInt16; out AHasTcp: Boolean;
  out AErr: string): Boolean;
var
  I: Integer;
  AddrSeen, PortSeen: Boolean;
begin
  Result := False;
  ASession := '';
  AAddr := '';
  APort := 0;
  AHasTcp := False;
  AErr := '';
  AddrSeen := False;
  PortSeen := False;
  I := 0;
  while I <= High(ARest) do
  begin
    if ARest[I] = '--session' then
    begin
      if ASession <> '' then
      begin
        AErr := CliDuplicateText('--session');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliRequiresValueText('--session');
        Exit;
      end;
      Inc(I);
      if ARest[I] = '' then
      begin
        AErr := CliRequiresNonEmptyText('--session');
        Exit;
      end;
      ASession := ARest[I];
    end
    else if ARest[I] = '--addr' then
    begin
      if AddrSeen then
      begin
        AErr := CliDuplicateText('--addr');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliRequiresValueText('--addr');
        Exit;
      end;
      Inc(I);
      if Trim(ARest[I]) = '' then
      begin
        AErr := CliRequiresNonEmptyText('--addr');
        Exit;
      end;
      AAddr := Trim(ARest[I]);
      AddrSeen := True;
    end
    else if ARest[I] = '--port' then
    begin
      if PortSeen then
      begin
        AErr := CliDuplicateText('--port');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliRequiresValueText('--port');
        Exit;
      end;
      Inc(I);
      APort := StrToUInt16Safe(ARest[I]);
      if APort = 0 then
      begin
        AErr := CliPortInvalidText;
        Exit;
      end;
      PortSeen := True;
    end
    else
    begin
      AErr := CliUnknownStateFlagText(ARest[I]);
      Exit;
    end;
    Inc(I);
  end;
  if ASession = '' then
  begin
    AErr := CliSessionRequiredText;
    Exit;
  end;
  if AddrSeen <> PortSeen then
  begin
    AErr := CliTcpPairText;
    Exit;
  end;
  AHasTcp := AddrSeen and PortSeen;
  Result := True;
end;

{ 旧签名薄转发（--session 环节单源经 Tcp 兼容体，行为零变）。 }
function ParseStateOptions(const ARest: array of string; out ASession: string;
  out AErr: string): Boolean;
var
  LAddr: string;
  LPort: UInt16;
  LHasTcp: Boolean;
begin
  Result := ParseStateOptionsTcp(ARest, ASession, LAddr, LPort, LHasTcp, AErr);
end;

{ R913：先剔除两个修复旗标（重复/互斥即拒），余下交 ParseStateOptions
  保持 strict 族不变；这样不会复制一份会话旗标解析。 }
function ParseVerifyOptions(const ARest: array of string; out ASession: string;
  out APlan, AApply: Boolean; out AErr: string): Boolean;
var
  Rest: array of string;
  I, N: Integer;
  PlanSeen, ApplySeen: Boolean;
begin
  Result := False;
  ASession := '';
  APlan := False;
  AApply := False;
  AErr := '';
  PlanSeen := False;
  ApplySeen := False;
  SetLength(Rest, Length(ARest));
  N := 0;
  for I := 0 to High(ARest) do
  begin
    if ARest[I] = '--repair-plan' then
    begin
      if PlanSeen then
      begin
        AErr := CliDuplicateText('--repair-plan');
        Exit;
      end;
      PlanSeen := True;
    end
    else if ARest[I] = '--apply' then
    begin
      if ApplySeen then
      begin
        AErr := CliDuplicateText('--apply');
        Exit;
      end;
      ApplySeen := True;
    end
    else
    begin
      Rest[N] := ARest[I];
      Inc(N);
    end;
  end;
  SetLength(Rest, N);
  if PlanSeen and ApplySeen then
  begin
    AErr := '--repair-plan and --apply are mutually exclusive';
    Exit;
  end;
  if not ParseStateOptions(Rest, ASession, AErr) then
    Exit;
  APlan := PlanSeen or ApplySeen;
  AApply := ApplySeen;
  Result := True;
end;

{ T-32：rewind 旗标纯解析实现（--session 必需 + --to 必需；n≥0）。
  与 ParseStateOptions 同 strict 族：值旗重复/缺值/空值/未知项一律
  False + AErr；--to 用内建 Val（E<>0 或负数即拒）。 }
function ParseRewindOptions(const ARest: array of string; out ASession: string;
  out AToTurn: Integer; out AErr: string): Boolean;
var
  I, E, N: Integer;
  ToSeen: Boolean;
begin
  Result := False;
  ASession := '';
  AToTurn := -1;
  AErr := '';
  ToSeen := False;
  I := 0;
  while I <= High(ARest) do
  begin
    if ARest[I] = '--session' then
    begin
      if ASession <> '' then
      begin
        AErr := CliDuplicateText('--session');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliRequiresValueText('--session');
        Exit;
      end;
      Inc(I);
      if ARest[I] = '' then
      begin
        AErr := CliRequiresNonEmptyText('--session');
        Exit;
      end;
      ASession := ARest[I];
    end
    else if ARest[I] = '--to' then
    begin
      if ToSeen then
      begin
        AErr := CliDuplicateText('--to');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliRequiresValueText('--to');
        Exit;
      end;
      Inc(I);
      if Trim(ARest[I]) = '' then
      begin
        AErr := CliRequiresNonEmptyText('--to');
        Exit;
      end;
      N := 0;
      Val(Trim(ARest[I]), N, E);
      if (E <> 0) or (N < 0) then
      begin
        AErr := CliRewindToInvalidText(Trim(ARest[I]));
        Exit;
      end;
      AToTurn := N;
      ToSeen := True;
    end
    else
    begin
      AErr := CliUnknownRewindFlagText(ARest[I]);
      Exit;
    end;
    Inc(I);
  end;
  if ASession = '' then
  begin
    AErr := CliSessionRequiredText;
    Exit;
  end;
  if not ToSeen then
  begin
    AErr := CliRewindToRequiredText;
    Exit;
  end;
  Result := True;
end;

{ T-32：recover 旗标纯解析实现（--session 必需；--retry/--abandon 互斥；
  turn 归一：'t12'/'12' → 't12'，非正整数即拒）。 }
function ParseRecoverOptions(const ARest: array of string;
  out ASession, AAction, ATurn: string; out AErr: string): Boolean;
var
  I, E, N: Integer;
  SessSeen, RetrySeen, AbandonSeen: Boolean;

  function TakeTurn(const AValue: string; out ANorm: string): Boolean;
  var
    S: string;
    V, EV: Integer;
  begin
    Result := False;
    ANorm := '';
    S := Trim(AValue);
    if (S <> '') and ((S[1] = 't') or (S[1] = 'T')) then
      S := Copy(S, 2, Length(S));
    if S = '' then
      Exit;
    V := 0;
    Val(S, V, EV);
    if (EV <> 0) or (V <= 0) then
      Exit;
    ANorm := 't' + IntToStr(V);
    Result := True;
  end;

begin
  Result := False;
  ASession := '';
  AAction := '';
  ATurn := '';
  AErr := '';
  SessSeen := False;
  RetrySeen := False;
  AbandonSeen := False;
  I := 0;
  while I <= High(ARest) do
  begin
    if ARest[I] = '--session' then
    begin
      if SessSeen then
      begin
        AErr := CliDuplicateText('--session');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliRequiresValueText('--session');
        Exit;
      end;
      Inc(I);
      if ARest[I] = '' then
      begin
        AErr := CliRequiresNonEmptyText('--session');
        Exit;
      end;
      ASession := ARest[I];
      SessSeen := True;
    end
    else if (ARest[I] = '--retry') or (ARest[I] = '--abandon') then
    begin
      if (ARest[I] = '--retry') and RetrySeen then
      begin
        AErr := CliDuplicateText('--retry');
        Exit;
      end;
      if (ARest[I] = '--abandon') and AbandonSeen then
      begin
        AErr := CliDuplicateText('--abandon');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliRequiresValueText(ARest[I]);
        Exit;
      end;
      Inc(I);
      if Trim(ARest[I]) = '' then
      begin
        AErr := CliRequiresNonEmptyText(ARest[I - 1]);
        Exit;
      end;
      if not TakeTurn(ARest[I], ATurn) then
      begin
        AErr := CliRecoverTurnInvalidText(Trim(ARest[I]));
        Exit;
      end;
      if ARest[I - 1] = '--retry' then
      begin
        RetrySeen := True;
        AAction := 'retry';
      end
      else
      begin
        AbandonSeen := True;
        AAction := 'abandon';
      end;
    end
    else
    begin
      AErr := CliUnknownRecoverFlagText(ARest[I]);
      Exit;
    end;
    Inc(I);
  end;
  if ASession = '' then
  begin
    AErr := CliSessionRequiredText;
    Exit;
  end;
  if RetrySeen and AbandonSeen then
  begin
    AErr := CliRecoverMutexText;
    Exit;
  end;
  Result := True;
end;

{ R906/R907：replay 旗标纯解析实现（见接口注）。 }
function ParseReplayOptions(const ARest: array of string;
  out ASession, ATurn: string; out AList, AVerify, AAll, AAgainst: Boolean;
  out AErr: string): Boolean;
var
  I: Integer;
  SessSeen, TurnSeen, ListSeen, VerifySeen, AllSeen, AgainstSeen: Boolean;
begin
  Result := False;
  ASession := '';
  ATurn := '';
  AList := False;
  AVerify := False;
  AAll := False;
  AAgainst := False;
  AErr := '';
  SessSeen := False;
  TurnSeen := False;
  ListSeen := False;
  VerifySeen := False;
  AllSeen := False;
  AgainstSeen := False;
  I := 0;
  while I <= High(ARest) do
  begin
    if ARest[I] = '--session' then
    begin
      if SessSeen then
      begin
        AErr := CliDuplicateText('--session');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliRequiresValueText('--session');
        Exit;
      end;
      Inc(I);
      if ARest[I] = '' then
      begin
        AErr := CliRequiresNonEmptyText('--session');
        Exit;
      end;
      ASession := ARest[I];
      SessSeen := True;
    end
    else if ARest[I] = '--turn' then
    begin
      if TurnSeen then
      begin
        AErr := CliDuplicateText('--turn');
        Exit;
      end;
      if I >= High(ARest) then
      begin
        AErr := CliRequiresValueText('--turn');
        Exit;
      end;
      Inc(I);
      if Trim(ARest[I]) = '' then
      begin
        AErr := CliRequiresNonEmptyText('--turn');
        Exit;
      end;
      ATurn := ARest[I];
      TurnSeen := True;
    end
    else if ARest[I] = '--list' then
    begin
      if ListSeen then
      begin
        AErr := CliDuplicateText('--list');
        Exit;
      end;
      ListSeen := True;
    end
    else if ARest[I] = '--verify' then
    begin
      if VerifySeen then
      begin
        AErr := CliDuplicateText('--verify');
        Exit;
      end;
      VerifySeen := True;
    end
    else if ARest[I] = '--all' then
    begin
      if AllSeen then
      begin
        AErr := CliDuplicateText('--all');
        Exit;
      end;
      AllSeen := True;
    end
    else if ARest[I] = '--against-session' then
    begin
      if AgainstSeen then
      begin
        AErr := CliDuplicateText('--against-session');
        Exit;
      end;
      AgainstSeen := True;
    end
    else if (ARest[I] <> '') and (ARest[I][1] <> '-') then
    begin
      if SessSeen then
      begin
        AErr := 'unexpected argument: ' + ARest[I];
        Exit;
      end;
      ASession := ARest[I];
      SessSeen := True;
    end
    else
    begin
      AErr := 'unknown replay flag: ' + ARest[I];
      Exit;
    end;
    Inc(I);
  end;
  if ASession = '' then
  begin
    AErr := CliSessionRequiredText;
    Exit;
  end;
  if ListSeen and VerifySeen then
  begin
    AErr := '--list and --verify are mutually exclusive';
    Exit;
  end;
  if AllSeen and ListSeen then
  begin
    AErr := '--list and --all are mutually exclusive';
    Exit;
  end;
  if AllSeen and TurnSeen then
  begin
    AErr := '--all and --turn are mutually exclusive';
    Exit;
  end;
  if AgainstSeen and ListSeen then
  begin
    AErr := '--against-session requires verify';
    Exit;
  end;
  AList := ListSeen;
  AVerify := VerifySeen or (not ListSeen);
  AAll := AllSeen;
  AAgainst := AgainstSeen;
  Result := True;
end;

{ P3-bpcli：断点旗标纯解析实现。值旗 (--session/--id/--tool/--input/
  --addr/--port) 重复/空值即 False；开关旗 (--disabled/--approve/--deny)
  重复即 False；--approve 与 --deny 互斥且 decide 下恰需其一；
  set 下 --approve/--deny 均为域外；未知项一律 False。
  AApprove：-1=未给，0=deny，1=approve（调用方据子式判必需）。 }
function ParseBreakpointOptions(const ASub: string; const ARest: array of string;
  out ASession, AId, ATool, AInput: string; out ADisabled: Boolean;
  out AApprove: Integer; out AAddr: string; out APort: UInt16;
  out AHasTcp: Boolean; out AErr: string): Boolean;
var
  I: Integer;
  SessSeen, IdSeen, ToolSeen, InputSeen, DisSeen: Boolean;
  ApprSeen, DenySeen, AddrSeen, PortSeen: Boolean;

  function TakeValue(const AFlag: string; var ASeen: Boolean;
    var AVal: string): Boolean;
  begin
    Result := False;
    if ASeen then
    begin
      AErr := CliDuplicateText(AFlag);
      Exit;
    end;
    if I >= High(ARest) then
    begin
      AErr := CliRequiresValueText(AFlag);
      Exit;
    end;
    Inc(I);
    if Trim(ARest[I]) = '' then
    begin
      AErr := CliRequiresNonEmptyText(AFlag);
      Exit;
    end;
    ASeen := True;
    AVal := ARest[I];
    Result := True;
  end;

  function TakeSwitch(const AFlag: string; var ASeen: Boolean): Boolean;
  begin
    Result := False;
    if ASeen then
    begin
      AErr := CliDuplicateText(AFlag);
      Exit;
    end;
    ASeen := True;
    Result := True;
  end;

begin
  Result := False;
  ASession := '';
  AId := '';
  ATool := '';
  AInput := '';
  ADisabled := False;
  AApprove := -1;
  AAddr := '';
  APort := 0;
  AHasTcp := False;
  AErr := '';
  SessSeen := False;
  IdSeen := False;
  ToolSeen := False;
  InputSeen := False;
  DisSeen := False;
  ApprSeen := False;
  DenySeen := False;
  AddrSeen := False;
  PortSeen := False;
  if (ASub <> 'set') and (ASub <> 'clear') and (ASub <> 'list') and
    (ASub <> 'decide') then
  begin
    AErr := CliUnknownBpSubcommandText(ASub);
    Exit;
  end;
  I := 0;
  while I <= High(ARest) do
  begin
    if ARest[I] = '--session' then
    begin
      if not TakeValue('--session', SessSeen, ASession) then
        Exit;
    end
    else if ARest[I] = '--id' then
    begin
      if not TakeValue('--id', IdSeen, AId) then
        Exit;
    end
    else if ARest[I] = '--tool' then
    begin
      if not TakeValue('--tool', ToolSeen, ATool) then
        Exit;
    end
    else if ARest[I] = '--input' then
    begin
      if not TakeValue('--input', InputSeen, AInput) then
        Exit;
    end
    else if ARest[I] = '--disabled' then
    begin
      if not TakeSwitch('--disabled', DisSeen) then
        Exit;
      ADisabled := True;
    end
    else if ARest[I] = '--approve' then
    begin
      if not TakeSwitch('--approve', ApprSeen) then
        Exit;
      AApprove := 1;
    end
    else if ARest[I] = '--deny' then
    begin
      if not TakeSwitch('--deny', DenySeen) then
        Exit;
      AApprove := 0;
    end
    else if ARest[I] = '--addr' then
    begin
      if not TakeValue('--addr', AddrSeen, AAddr) then
        Exit;
      AAddr := Trim(AAddr);
    end
    else if ARest[I] = '--port' then
    begin
      if I >= High(ARest) then
      begin
        AErr := CliRequiresValueText('--port');
        Exit;
      end;
      if PortSeen then
      begin
        AErr := CliDuplicateText('--port');
        Exit;
      end;
      Inc(I);
      APort := StrToUInt16Safe(ARest[I]);
      if APort = 0 then
      begin
        AErr := CliPortInvalidText;
        Exit;
      end;
      PortSeen := True;
    end
    else
    begin
      AErr := CliUnknownBpFlagText(ARest[I]);
      Exit;
    end;
    Inc(I);
  end;
  if ASession = '' then
  begin
    AErr := CliSessionRequiredText;
    Exit;
  end;
  if AddrSeen <> PortSeen then
  begin
    AErr := CliTcpPairText;
    Exit;
  end;
  AHasTcp := AddrSeen and PortSeen;
  if ApprSeen and DenySeen then
  begin
    AErr := CliApproveDenyMutexText;
    Exit;
  end;
  if (ASub = 'set') or (ASub = 'clear') or (ASub = 'decide') then
    if AId = '' then
    begin
      AErr := CliIdRequiredText;
      Exit;
    end;
  if ASub = 'set' then
  begin
    if ATool = '' then
    begin
      AErr := CliToolRequiredText;
      Exit;
    end;
    { P2-19：--input 可选（缺席即 tool-name-only 名键，与 server P2-18
      BreakpointServerKeyOf 同形；BpParamsJson 缺席即不送 input 键）。 }
    if ApprSeen or DenySeen then
    begin
      AErr := CliApproveDenyOnlyDecideText;
      Exit;
    end;
  end;
  if (ASub = 'clear') or (ASub = 'list') then
  begin
    if ToolSeen or InputSeen or DisSeen or ApprSeen or DenySeen then
    begin
      AErr := CliToolSetDecideOnlyText;
      Exit;
    end;
    if (ASub = 'list') and IdSeen then
    begin
      AErr := CliIdSetClearDecideOnlyText;
      Exit;
    end;
  end;
  if ASub = 'decide' then
  begin
    if ToolSeen or InputSeen or DisSeen then
    begin
      AErr := CliToolSetOnlyText;
      Exit;
    end;
    if AApprove < 0 then
    begin
      AErr := CliApproveOrDenyRequiredText;
      Exit;
    end;
  end;
  Result := True;
end;

end.
