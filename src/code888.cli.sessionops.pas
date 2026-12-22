unit code888.cli.sessionops;
{**
 * CLI 会话/运维命令单源：resume/continue/session-id/session-list/doctor/completion。
 * 只读会话 store + 诊断装配；落盘只经 session 门面；资源 try-finally 完整。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.config,
  code888.workspace.permission,
  code888.cli.base;

function CliResume(const SessId: string): Integer;
function CliContinue: Integer;
function CliSessionId(const SessId: string): Integer;
{ M14-L5-② T-X2：session list 短命令（ARest 只收 --addr/--port 远端；
  缺席即本地态旧语义；显式远端走 server.tcprpc，不回退本地）。 }
function CliSessionList(const ARest: array of string; const Fmt: string): Integer;
{ L2-3：session state 快照（--session 必需；Fmt=plain|json；缺席 1/损坏 2；
  RPC 优先本地兜底，与 CliSessionList/CliExport 同语义）。 }
function CliSessionState(const ARest: array of string; const Fmt: string): Integer;
{ T-32：session rewind --session <id> --to <n>（保留前 n 个 user turn；
  0 = 丢弃全部 turn；内部换算 RollbackTurns 的「丢末尾 N」）。
  回滚只追加 EK_CHECKPOINT_ROLLED_BACK（drop_messages 语义），不重写历史。
  退出码：0 成功；1 用法错/未知会话/越界/无可回滚；2 损坏或回滚失败。 }
function CliSessionRewind(const ARest: array of string;
  const Fmt: string): Integer;
{ R189：`session undo --session <id> [--last] [--force] [--yes]`——
  只回最后一个 user turn 的 file_changes（create→删除，update/delete→写回旧文）；
  不带 --yes 只出计划；冲突/缺旧文 fail-closed。 }
function CliSessionUndo(const ARest: array of string;
  const Fmt: string): Integer;
{ T-32：session recover（运行层 journal：kill -9 后的未收尾 turn）。
  缺省列出未收尾 turn；--retry <turn> 丢弃该 turn 的残留消息后重跑原始
  prompt（仅最新未收尾 turn；截断 prompt 拒跑）；--abandon <turn> 幂等退役。
  退出码：0 成功；1 用法错/会话不存在/无可恢复 turn/门禁拒绝；2 损坏或
  journal 读写失败。 }
function CliSessionRecover(const ARest: array of string;
  const Fmt: string; const ATools: Boolean = False;
  const AProfile: string = ''; const ASandbox: string = ''): Integer;
{ R906：确定性重放（本地只读；零网络）。`session replay <id> [--list]
  [--turn <assistantId>] [--verify]`。--list 列飞行记录；缺省/--verify
  重新折叠记录中的模型流并与记录时的消息 JSON 逐字节比对。
  退出码：0 通过/列表成功；1 用法错/会话不存在/比对不一致/记录缺席；
  2 会话损坏或记录损坏（crc/头/体/截断均 fail-closed）。 }
function CliSessionReplay(const ARest: array of string;
  const Fmt: string): Integer;
{ R910：会话完整性体检（本地只读；`session verify --session <id>`）。
  报告事件真源 / meta / 旁车索引 / 飞行记录 / 运行 journal 五面；
  plain 逐行，json 信封。退出码：0 无 error；1 用法/会话不存在；2 数据损坏。 }
function CliSessionVerify(const ARest: array of string;
  const Fmt: string): Integer;
{ LR-44：会话格式迁移（缺 session_format 的旧档补 1；未来版本拒绝；
  默认 dry-run，--write 才落盘）。 }
{ R206：`session import --from codex|opencode|grok|jsonl <file> [--session <id>] [--title <t>]`
  把别的 agent 的原生 transcript 落成普通会话；导入后 `-r <id>` 直接接续。
  退出码：0 成功；1 用法/文件缺失/解析失败；2 落盘失败。 }
{ R213：`analyze -c|-r` 未给新 prompt 时，若 journal 里有 latest 未收尾
  turn，就按 `session recover --retry <turn>` 重跑并等它完成；
  -1 = 没有可自动恢复的 turn（调用方仍按“缺 prompt”处理）。 }
function CliAutoRecover(ASessMode: TCliSessionMode;
  const ASessId: string; ATools: Boolean;
  const AProfile, ASandbox: string): Integer;
function CliSessionImport(const ARest: array of string;
  const Fmt: string): Integer;
function CliSessionMigrate(const ARest: array of string;
  const Fmt: string): Integer;
{ 0.3.0：`session fork <id> [--title <t>] [--message <msg-id>]`
  （整会复制或从指定消息分支；打印新会话 id 供 -r 接续）。
  退出码：0 成功；1 用法/源会话缺失；2 运行时失败。 }
function CliSessionFork(const ARest: array of string): Integer;
{ P02：`session delete <id> --yes`（破坏性确认；跨 workspace 按 id 删除；
  活跃租约（.session.lock）持有者拒绝；原子目录删除 + 索引清理 + 0600 审计）。
  退出码：0 全删；1 用法/未知会话/缺 --yes；2 活跃或删除失败。 }
function CliSessionDelete(const ARest: array of string): Integer;
{ P02：`session gc [--dry-run] [--older-than D] [--max-size S] [--yes]`
  （无策略拒绝；非 dry-run 必须 --yes；活跃/时间不可知候选永不删除；
  dry-run 零写盘零审计）。退出码：0 成功/计划；1 用法/缺确认；2 部分失败。 }
function CliSessionGc(const ARest: array of string): Integer;
{ Wave 4 刀 18：脱敏导出（ARest 旗标 + AShareCfg=配置 share 串，可空；
  脱敏默认开；--share-link 走三态门；--out 落盘否则 stdout） }
function CliExport(const ARest: array of string;
  const AShareCfg: string): Integer;
function CliDoctor(const Fmt: string; ACfg: TConfig = nil;
  const ATerminalJson: string = ''): Integer;
function CliCompletion(const ARest: array of string): Integer;
{ P2（surpass-final §5 刀 1）：permission rules 输出面（D33 审计导出行协议；
  M11 --allow/--deny 经 AAllowCls/ADenyCls 优先；零会话依赖，恒退出 0） }
function CliPermissionRules(const AAllowCls, ADenyCls: TPClassSet;
  const AProfile: TPermissionProfile; ACfg: TConfig): Integer;
{ P3-bpcli：断点 argv 管理入口（引擎 RPC-only，无本地状态；
  set=设点（--disabled 缺省启用，同 Id 覆盖），clear=清点（幂等），
  list=列表，decide=逐次命中一决（--approve^--deny）；
  UDS 缺省，--addr/--port 走 TCP；不可达/daemon 硬错 → 2；
  用法错 → 1；成功打印 ok/列表行 → 0） }
function CliBreakpointSet(const ARest: array of string): Integer;
function CliBreakpointClear(const ARest: array of string): Integer;
function CliBreakpointList(const ARest: array of string): Integer;
function CliBreakpointDecide(const ARest: array of string): Integer;
{ P2-9 jobs 只读面 argv 入口（引擎 RPC-only，无本地状态；
  list=在表快照只读（--session 必需，UDS 缺省，--addr/--port 走 TCP）；
  不可达/daemon 硬错 → 2；用法错 → 1；
  成功打印 id/state/beat/recorded 逐行 → 0） }
function CliJobsList(const ARest: array of string): Integer;
{ P2-40 turn 取消面 argv 入口（引擎 RPC-only，无本地状态；
  cancel=幂等广播（--session 必需，UDS 缺省，--addr/--port 走 TCP，
  预载组同连接 auth → load → cancel，见 BpCall 注）；
  不可达/daemon 硬错 → 2；用法错 → 1；成功打印 cancelled → 0） }
function CliTurnCancel(const ARest: array of string): Integer;
{ P2-40 turn 取消 params 文单源（与 JobsParamsJson 逐字等值：只送
  sessionId；独立命名供 cancel 语义直读，单测钉等值，分叉即红；
  与 server `UdsFollowParams` 读形同键，见 P2-34 单源注）。 }
function TurnCancelParamsJson(const ASession: string): string;
{ P2-9 jobs 只读面纯面（单测直测，不经 RPC）：JobsParamsJson=params 文单源
  （JsonBuilder 逐项编码，与 BpParamsJson 同形，jobs/list 只送 sessionId）；
  JobsListToText=list 结果渲染（坏形 False）；缺席类 -32602→1，其余→2
  （BpErrToExit 直用，不另立映射——同族同码同口径）。 }
function JobsParamsJson(const ASession: string): string;
function JobsListToText(const AResultJson: string; out AText: string): Boolean;
{ P3-bpcli 纯面（单测直测，不经 RPC）：BpParamsJson=params 文单源
  （JsonBuilder 逐项编码）；BpListToText=list 结果渲染（坏形 False）；
  BpErrToExit=daemon 硬错映射（-32602→1，其余→2）。 }
function BpParamsJson(const ASession, AId, ATool, AInput: string;
  AWithEnabled: Boolean; AEnabled: Boolean;
  AWithApproved: Boolean; AApproved: Boolean): string;
function BpListToText(const AResultJson: string; out AText: string): Boolean;
function BpErrToExit(AErrCode: Integer): Integer;
{ R01：daemon 通用 RPC 调用（UDS 缺省 / TCP 显式 --addr+--port）。返回
  AResultJson 或错误码；bgops 复用同一发现/鉴权路径。 }
function BpCall(const AMethod, AParamsJson, AAddr: string; APort: UInt16;
  AHasTcp: Boolean; out AResultJson, AErrText: string;
  out AErrCode: Integer): Boolean;

implementation

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  nextpas.core.process,
  nextpas.core.process.base,
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  nextpas.core.time,
  code888.cli.parse,
  code888.session.gc,
  code888.protocol,
  code888.protocol.codec,
  code888.session,
  code888.session.flightrec,
  code888.session.integrity,
  code888.session.export,
  code888.session.import,
  code888.runtime.sessionimport,
  code888.runtime.journal,
  code888.runtime.tooljournal,
  code888.session.undo,
  code888.cli.format,
  code888.server.discover,
  code888.server.udsrpc,
  code888.server.tcprpc,
  code888.server.superset,
  code888.cli.support;

{ 导出失败文案 → 退出码（本地直读与 daemon 远端同口径：拒→3，缺席→1，
  其余→2；两端文案同源 ExportSessionToJson，子串判定单源于此）。 }
function ExportErrToExit(const AErr: string): Integer;
begin
  if ExportErrIsRefused(AErr) then
    Exit(3);
  if ExportErrIsNotFound(AErr) then
    Exit(1);
  Exit(2);
end;

function CliResume(const SessId: string): Integer;
var
  Home: string;
  Sess: TSession;
begin
  Home := Code888Home;
  try
    Sess := LoadSessionById(Home, SessId);
  except
    on E: ESessionNotFound do
    begin
      WriteLn(StdErr, CliSessionNotFoundText(SessId));
      Exit(1);
    end;
    on E: ESessionCorrupt do
    begin
      WriteLn(StdErr, CliSessionCorruptText(E.Message));
      Exit(2);
    end;
  end;
  try
    WriteLn('resumed ', Sess.Id, ' messages=', Sess.MessageCount,
      ' events=', Sess.EventCount);
    ReportWorkspaceRestore(Sess);
    ReportExecContext(Sess);
    Exit(0);
  finally
    Sess.Free;
  end;
end;

function CliContinue: Integer;
var
  Home, WKey, Recent: string;
  Sess: TSession;
begin
  Home := Code888Home;
  WKey := EncodeWorkspaceKey(GetCwd);
  Recent := FindRecentSessionId(Home, WKey);
  if Recent = '' then
  begin
    WriteLn(StdErr, 'error: no recent session under workspace');
    Exit(1);
  end;
  try
    Sess := LoadSession(Home, WKey, Recent);
  except
    on E: ESessionNotFound do
    begin
      WriteLn(StdErr, CliSessionNotFoundText(Recent));
      Exit(1);
    end;
    on E: ESessionCorrupt do
    begin
      WriteLn(StdErr, CliSessionCorruptText(E.Message));
      Exit(2);
    end;
  end;
  try
    WriteLn('continued ', Sess.Id, ' messages=', Sess.MessageCount,
      ' events=', Sess.EventCount);
    ReportWorkspaceRestore(Sess);
    ReportExecContext(Sess);
    Exit(0);
  finally
    Sess.Free;
  end;
end;

function CliSessionId(const SessId: string): Integer;
var
  Home, WKey: string;
  Sess: TSession;
begin
  Home := Code888Home;
  WKey := EncodeWorkspaceKey(GetCwd);
  try
    Sess := OpenOrCreateSession(Home, GetCwd, SessId);
  except
    on E: ESessionCorrupt do
    begin
      WriteLn(StdErr, CliSessionCorruptText(E.Message));
      Exit(2);
    end;
    on E: ESessionError do
    begin
      WriteLn(StdErr, CliSessionErrText(E.Message));
      Exit(1);
    end;
    on E: Exception do
    begin
      WriteLn(StdErr, CliSessionErrText(E.Message));
      Exit(2);
    end;
  end;
  try
    WriteLn('session ', Sess.Id, ' messages=', Sess.MessageCount,
      ' events=', Sess.EventCount, ' dir=', Sess.PersistDir);
    ReportWorkspaceRestore(Sess);
    ReportExecContext(Sess);
    Exit(0);
  finally
    Sess.Free;
  end;
end;

function CliSessionList(const ARest: array of string; const Fmt: string): Integer;
var
  Home, WKey: string;
  List: TSessionMetaArray;
  { L2：RPC 优先、本地兜底（daemon 缺席/不可达 → 本地直读；连上后硬错不回退）。
    daemon 列表口径（S16 既有）：本连接内存活会话（superset 行），非工作区
    磁盘全集——跨连接新连列表可为空（L3 双端闭环题，不在本刀改 daemon）。
    M14-L5-② T-X2：显式远端（--addr/--port）走 server.tcprpc，不可达即
    明确退出 2 + doctor 指引，永不回退本地（回退即把远端真相吞成本地假象）。 }
  Sock, Tok, Txt, Err: string;
  TcpAddr: string;
  TcpPort: UInt16;
  HasTcp: Boolean;
  Res: TUdsRpcResult;
  Rendered: Boolean;
begin
  Home := Code888Home;
  if not ParseTcpEndpointOptions(ARest, TcpAddr, TcpPort, HasTcp, Err) then
  begin
    WriteLn(StdErr, 'error: session list: ', Err);
    Exit(1);
  end;
  if HasTcp then
  begin
    Tok := UdsLocalToken(Home);
    Res := TcpStateList(TcpAddr, TcpPort, Tok);
    if not Res.Reached then
    begin
      WriteLn(StdErr, 'error: session list: tcp ', TcpAddr, ':', TcpPort,
        ' unreachable (run `code888 doctor` and check `lan tcp probe`)');
      Exit(2);
    end;
    if not Res.Ok then
    begin
      WriteLn(StdErr, 'error: session list: daemon: ', Res.ErrorMessage,
        ' (code ', Res.ErrorCode, ')');
      Exit(2);
    end;
    if Fmt = 'json' then
      Rendered := DaemonListToJSON(Res.ResultJson, Txt, Err)
    else
      Rendered := DaemonListToPlain(Res.ResultJson, Txt, Err);
    if not Rendered then
    begin
      WriteLn(StdErr, 'error: session list: daemon: ', Err);
      Exit(2);
    end;
    WriteLn(Txt);
    Exit(0);
  end;
  Sock := DiscoverDefaultSockPath(Home);
  if Sock <> '' then
  begin
    Tok := UdsLocalToken(Home);
    Res := UdsStateList(Sock, Tok);
    if Res.Reached then
    begin
      if not Res.Ok then
      begin
        WriteLn(StdErr, 'error: session list: daemon: ', Res.ErrorMessage,
          ' (code ', Res.ErrorCode, ')');
        Exit(2);
      end;
      if Fmt = 'json' then
        Rendered := DaemonListToJSON(Res.ResultJson, Txt, Err)
      else
        Rendered := DaemonListToPlain(Res.ResultJson, Txt, Err);
      if not Rendered then
      begin
        WriteLn(StdErr, 'error: session list: daemon: ', Err);
        Exit(2);
      end;
      WriteLn(Txt);
      Exit(0);
    end;
  end;
  WKey := EncodeWorkspaceKey(GetCwd);
  List := ListSessions(Home, WKey);
  if Fmt = 'json' then
    WriteLn('{"items":', SessionMetaToJSON(List), '}')
  else
    WriteLn(SessionMetaToPlain(List));
  Exit(0);
end;

function CliDoctor(const Fmt: string; ACfg: TConfig = nil;
  const ATerminalJson: string = ''): Integer;
var
  Diag: TDiagItemArray;
  DCount, DIdx, Drc: Integer;
begin
  Diag := BuildDoctorDiag(ParamStr(0), Code888Home, GetCwd, ACfg);
  DCount := System.Length(Diag);
  if Fmt = 'json' then
    WriteLn(DoctorDiagToJSON(Diag, ATerminalJson))
  else
  begin
    for DIdx := 0 to DCount - 1 do
      WriteLn(DoctorRowText(Diag[DIdx]));
  end;
  Drc := 0;
  for DIdx := 0 to DCount - 1 do
    if (not Diag[DIdx].Ok) and Diag[DIdx].Severe then
      Inc(Drc);
  if Drc > 0 then
    Exit(4);
  Exit(0);
end;

function CliCompletion(const ARest: array of string): Integer;
var
  Shell: string;
begin
  if Length(ARest) = 0 then
  begin
    WriteLn(StdErr, 'error: completion requires a shell (bash|zsh)');
    Exit(1);
  end;
  Shell := ARest[0];
  if Shell = 'bash' then
  begin
    WriteLn('_code888_completion() {');
    WriteLn('    local cur="${COMP_WORDS[COMP_CWORD]}"');
    WriteLn('    COMPREPLY=( $(compgen -W "' + CompletionBashWords +
      '" -- "$cur") )');
    WriteLn('}');
    WriteLn('complete -F _code888_completion code888');
    Exit(0);
  end;
  if Shell = 'zsh' then
  begin
    WriteLn(CompletionZshText);
    Exit(0);
  end;
  WriteLn(StdErr, 'error: completion unsupported shell: ', Shell);
  Exit(5);
end;

{ Wave 4 刀 18：脱敏导出实现（退出码：0 成；1 用法/缺席；2 损坏/落盘失败；
  3 分享门拒绝）。脱敏默认开（--raw 显式关）；消毒失败零落盘。
  L2-2：RPC 优先、本地兜底（与 CliSessionList 同语义：daemon 缺席/不可达 →
  本地直读；连上后硬错不回退，退出码按远端文案同口径映射）。 }
function CliExport(const ARest: array of string;
  const AShareCfg: string): Integer;
var
  SessId, OutPath, Doc, Err: string;
  Sanitize, ShareLink: Boolean;
  Dest: TExportDestination;
  { L2-2：RPC 路径暂存 }
  Sock, Tok, DestS: string;
  Res: TUdsRpcResult;
begin
  if not ParseExportOptions(ARest, SessId, OutPath, Sanitize, ShareLink, Err) then
  begin
    WriteLn(StdErr, 'error: export: ', Err);
    Exit(1);
  end;
  Dest := edFile;
  if ShareLink then
    Dest := edLink;
  Sock := DiscoverDefaultSockPath(Code888Home);
  if Sock <> '' then
  begin
    if Dest = edLink then
      DestS := 'link'
    else
      DestS := 'file';
    Tok := UdsLocalToken(Code888Home);
    Res := UdsSessionExport(Sock, Tok, SessId, Sanitize, DestS);
    if Res.Reached then
    begin
      if not Res.Ok then
      begin
        WriteLn(StdErr, 'error: export: daemon: ', Res.ErrorMessage);
        Exit(ExportErrToExit(Res.ErrorMessage));
      end;
      Doc := Res.ResultJson;
      if OutPath <> '' then
      begin
        try
          WriteFileText(OutPath, Doc);
        except
          on E: Exception do
          begin
            WriteLn(StdErr, 'error: export: cannot write ', OutPath);
            Exit(2);
          end;
        end;
        Exit(0);
      end;
      WriteLn(Doc);
      Exit(0);
    end;
  end;
  if not ExportSessionToJson(Code888Home, SessId, Sanitize, Dest,
    EffectiveShareMode(AShareCfg), Doc, Err) then
  begin
    WriteLn(StdErr, 'error: export: ', Err);
    Exit(ExportErrToExit(Err));
  end;
  if OutPath <> '' then
  begin
    try
      WriteFileText(OutPath, Doc);
    except
      on E: Exception do
      begin
        WriteLn(StdErr, 'error: export: cannot write ', OutPath);
        Exit(2);
      end;
    end;
    Exit(0);
  end;
  WriteLn(Doc);
  Result := 0;
end;

{ P2（surpass-final §5 刀 1）：permission rules 输出面实现。
  L2-4 RPC 优先、本地兜底：无 override 旗（--allow/--deny/--profile 均缺省）
  且 daemon 可达 → 取 daemon 生效档位（`code888/permission/rules`，
  daemon 自身 config 单源）；连上后硬错/渲染失败 → 退出 2（不回退）；
  socket 缺席/不可达 → 本地同源计算；override 旗在场 → 走本地
  （旗是本地审计意图，daemon 方法无参，静默吞旗是 bug——B176 同族）。 }
function CliPermissionRules(const AAllowCls, ADenyCls: TPClassSet;
  const AProfile: TPermissionProfile; ACfg: TConfig): Integer;
var
  Sock, Tok, Txt, Err: string;
  Res: TUdsRpcResult;
begin
  if (AAllowCls = []) and (ADenyCls = []) and (AProfile = ppUnspecified) then
  begin
    Sock := DiscoverDefaultSockPath(Code888Home);
    if Sock <> '' then
    begin
      Tok := UdsLocalToken(Code888Home);
      Res := UdsPermissionRules(Sock, Tok);
      if Res.Reached then
      begin
        if not Res.Ok then
        begin
          WriteLn(StdErr, 'error: permission rules: daemon: ',
            Res.ErrorMessage);
          Exit(2);
        end;
        if not DaemonRulesToText(Res.ResultJson, Txt, Err) then
        begin
          WriteLn(StdErr, 'error: permission rules: daemon: ', Err);
          Exit(2);
        end;
        Write(Txt);
        Exit(0);
      end;
    end;
  end;
  Write(ExportPermRules(BuildAnalyzePermissionContext(AAllowCls, ADenyCls,
    AProfile, ACfg)));
  Result := 0;
end;

{ 快照失败文案 → 退出码（缺席 1，其余 2；与 ExportErrToExit 同族，
  子串判定各自单源——本函数专属 state 文案，避免跨命令误映射）。 }
function StateErrToExit(const AErr: string): Integer;
begin
  if (Pos('not found', AErr) > 0) or (Pos('unknown session', AErr) > 0) or
    (Pos('sessionId is required', AErr) > 0) then
    Exit(1);
  Exit(2);
end;

{ L2-3：session state 快照短命令（state/get 单快照形 RPC 优先、本地兜底）。
  本地形 = 内存运行时无 → 跨 workspace-key 全枚举定位（LoadSessionById，
  与 CliExport 同路径）→ SnapshotOf('Idle') 元信息；未知 id → 1，
  损坏/不可读 → 2。
  远端形 = UdsStateSnapshot 经通道取快照 Doc（id/messages/events/state/
  bound_worktree_id/sandbox_profile/sandbox_mode），原样打印 JSON。
  缺席 id 的远端文案（'unknown session' / 'sessionId is required'）映 1，
  其余硬错映 2（与 ExportErrToExit 同族，子串判定各自单源）。 }
function CliSessionState(const ARest: array of string; const Fmt: string): Integer;
var
  SessId, Err, Sock, Tok, Txt: string;
  TcpAddr: string;
  TcpPort: UInt16;
  HasTcp: Boolean;
  Res: TUdsRpcResult;
  Sess: TSession;
begin
  if not ParseStateOptionsTcp(ARest, SessId, TcpAddr, TcpPort, HasTcp, Err) then
  begin
    WriteLn(StdErr, 'error: session state: ', Err);
    Exit(1);
  end;
  if HasTcp then
  begin
    Tok := UdsLocalToken(Code888Home);
    Res := TcpStateSnapshot(TcpAddr, TcpPort, Tok, SessId);
    if not Res.Reached then
    begin
      WriteLn(StdErr, 'error: session state: tcp ', TcpAddr, ':', TcpPort,
        ' unreachable (run `code888 doctor` and check `lan tcp probe`)');
      Exit(2);
    end;
    if not Res.Ok then
    begin
      WriteLn(StdErr, 'error: session state: daemon: ', Res.ErrorMessage);
      Exit(StateErrToExit(Res.ErrorMessage));
    end;
    if Fmt = 'json' then
      WriteLn('{"snapshot":', Res.ResultJson, ',"source":"daemon-tcp"}')
    else
    begin
      if not DaemonSnapshotToPlain(Res.ResultJson, SessId, Txt, Err) then
      begin
        WriteLn(StdErr, 'error: session state: daemon: ', Err);
        Exit(2);
      end;
      WriteLn(Txt);
    end;
    Exit(0);
  end;
  Sock := DiscoverDefaultSockPath(Code888Home);
  if Sock <> '' then
  begin
    Tok := UdsLocalToken(Code888Home);
    Res := UdsStateSnapshot(Sock, Tok, SessId);
    if Res.Reached then
    begin
      if not Res.Ok then
      begin
        WriteLn(StdErr, 'error: session state: daemon: ', Res.ErrorMessage);
        { 远端缺席认文案认码值（-32602 'unknown session' /
          'sessionId is required' / 本地同源 'not found'；daemon 方法面
          发出，直驱/生产同源——缺席调用独占一条连接，帧必经方法面，
          见 test_daemon L2-3 注释）。 }
        Exit(StateErrToExit(Res.ErrorMessage));
      end;
      if Fmt = 'json' then
        WriteLn('{"snapshot":', Res.ResultJson, ',"source":"daemon"}')
      else
      begin
        if not DaemonSnapshotToPlain(Res.ResultJson, SessId, Txt, Err) then
        begin
          WriteLn(StdErr, 'error: session state: daemon: ', Err);
          Exit(2);
        end;
        WriteLn(Txt);
      end;
      Exit(0);
    end;
  end;
  try
    { R132：**读路径必须只读装载**。

      `session state` 原本用 `LoadSessionById`（可写装载），因此也要独占写锁——
      一次 `analyze` 正在跑时，用户连 `session state` 都查不了，
      「边跑边看」直接失效。

      实测：并发写改成独占锁后，`session state` 报 `session is busy`。
      读不需要独占，用只读装载（不建任何文件、不拿写锁）。 }
    Sess := LoadSessionByIdReadOnly(Code888Home, SessId);
  except
    on E: ESessionNotFound do
    begin
      WriteLn(StdErr, 'error: session state: session not found: ', SessId);
      Exit(1);
    end;
    on E: ESessionError do
    begin
      WriteLn(StdErr, 'error: session state: session unreadable: ', SessId);
      Exit(2);
    end;
  end;
  try
    if Fmt = 'json' then
      WriteLn('{"snapshot":', LocalSnapshotToJson(Sess.Id, Sess.WorkspaceKey),
        ',"source":"local"}')
    else
      WriteLn(LocalSnapshotToPlain(Sess.Id, Sess.WorkspaceKey));
    Exit(0);
  finally
    Sess.Free;
  end;
end;

{ T-32：session rewind（--to <n> = 保留前 n 个 user turn）。
  轨迹语义复用 TCheckpointManager.RollbackTurns（丢末尾 N 个 turn；先落
  pre-rollback 点；EK_CHECKPOINT_ROLLED_BACK 追加 + Load 折叠，不重写
  events.jsonl）。生产 CLI 无 checkpoint host → 只回滚轨迹，FS/git 标记
  false（诚实不装；host 接线归 runtime 装配面）。 }
function CliSessionUndo(const ARest: array of string;
  const Fmt: string): Integer;
var
  SessId, Arg, Err: string;
  I: Integer;
  HasYes, HasLast, Force: Boolean;
  Sess: TSession;
  Out: TUndoOutcome;
  B: IJsonBuilder;
begin
  SessId := '';
  HasYes := False;
  HasLast := False;
  Force := False;
  I := 0;
  while I <= High(ARest) do
  begin
    Arg := ARest[I];
    if (Arg = '--session') or (Arg = '-s') then
    begin
      if I >= High(ARest) then
      begin
        WriteLn(StdErr, 'error: session undo: --session requires a value');
        Exit(1);
      end;
      Inc(I);
      if SessId <> '' then
      begin
        WriteLn(StdErr, 'error: session undo: duplicate --session');
        Exit(1);
      end;
      SessId := ARest[I];
      if SessId = '' then
      begin
        WriteLn(StdErr, 'error: session undo: --session must not be empty');
        Exit(1);
      end;
    end
    else if Arg = '--yes' then
      HasYes := True
    else if Arg = '--last' then
      HasLast := True
    else if Arg = '--force' then
      Force := True
    else
    begin
      WriteLn(StdErr, 'error: session undo: unknown option: ', Arg);
      Exit(1);
    end;
    Inc(I);
  end;
  if SessId = '' then
  begin
    WriteLn(StdErr, 'error: session undo requires --session <id>');
    Exit(1);
  end;

  try
    Sess := LoadSessionByIdInWorkspace(Code888Home, EncodeWorkspaceKey(GetCwd),
      SessId);
  except
    on E: ESessionNotFound do
    begin
      WriteLn(StdErr, 'error: session undo: session not found: ', SessId);
      Exit(1);
    end;
    on E: ESessionError do
    begin
      WriteLn(StdErr, 'error: session undo: session unreadable: ', SessId);
      Exit(2);
    end;
  end;
  try
    if Sess.Root = '' then
    begin
      WriteLn(StdErr, 'error: session undo: session has no root');
      Exit(1);
    end;
    if not UndoLastTurnFiles(Sess, Sess.Root, Force, HasYes, Out, Err) then
    begin
      WriteLn(StdErr, 'error: session undo: ', Err);
      if Pos('no file changes', Err) > 0 then
        Exit(1)
      else
        Exit(2);
    end;
    if Fmt = 'json' then
    begin
      B := JsonBuilder(192);
      B.BeginObject;
      B.Key('session'); B.Str(Sess.Id);
      B.Key('last'); B.Bool(True);
      B.Key('applied'); B.Bool(HasYes);
      B.Key('files'); B.Int(Out.Files);
      B.Key('removed'); B.Int(Out.Removed);
      B.Key('restored'); B.Int(Out.Restored);
      B.Key('skipped'); B.Int(Out.Skipped);
      B.EndObject;
      WriteLn(B.ToString);
    end
    else
      WriteLn('undo ', Sess.Id, ' last turn: files=', Out.Files,
        ' removed=', Out.Removed, ' restored=', Out.Restored,
        ' skipped=', Out.Skipped, ' applied=', BoolToStr(HasYes, '1', '0'));
    if not HasYes then
    begin
      WriteLn(StdErr, 'refusing to write without --yes');
      Exit(1);
    end;
    Exit(0);
  finally
    Sess.Free;
  end;
end;

function CliSessionRewind(const ARest: array of string;
  const Fmt: string): Integer;
var
  SessId, Err, CpId: string;
  ToTurn, Total, I, Drop, Kept: Integer;
  Sess: TSession;
  Mgr: TCheckpointManager;
  B: IJsonBuilder;
begin
  if not ParseRewindOptions(ARest, SessId, ToTurn, Err) then
  begin
    WriteLn(StdErr, 'error: session rewind: ', Err);
    Exit(1);
  end;
  try
    Sess := LoadSessionByIdInWorkspace(Code888Home, EncodeWorkspaceKey(GetCwd),
      SessId);
  except
    on E: ESessionNotFound do
    begin
      WriteLn(StdErr, 'error: session rewind: session not found: ', SessId);
      Exit(1);
    end;
    on E: ESessionError do
    begin
      WriteLn(StdErr, 'error: session rewind: session unreadable: ', SessId);
      Exit(2);
    end;
  end;
  try
    Total := 0;
    for I := 0 to Sess.MessageCount - 1 do
      if Sess.GetMessage(I).Role = mrUser then
        Inc(Total);
    if ToTurn > Total then
    begin
      WriteLn(StdErr, 'error: session rewind: --to ', ToTurn,
        ' exceeds user turns (', Total, ')');
      Exit(1);
    end;
    if ToTurn = Total then
    begin
      WriteLn(StdErr, 'error: session rewind: nothing to drop at turn ',
        ToTurn);
      Exit(1);
    end;
    Drop := Total - ToTurn;
    Mgr := TCheckpointManager.Create(Sess.PersistDir, Sess.Id, nil);
    try
      if not Mgr.RollbackTurns(Sess, Drop, CpId, Err) then
      begin
        WriteLn(StdErr, 'error: session rewind: ', Err);
        Exit(2);
      end;
    finally
      Mgr.Free;
    end;
    Kept := Sess.MessageCount;
    if Fmt = 'json' then
    begin
      B := JsonBuilder(160);
      B.BeginObject;
      B.Key('session'); B.Str(Sess.Id);
      B.Key('to_turn'); B.Int(ToTurn);
      B.Key('dropped'); B.Int(Drop);
      B.Key('kept'); B.Int(Kept);
      B.Key('checkpoint_id'); B.Str(CpId);
      B.Key('fs_restored'); B.Bool(False);
      B.Key('git_restored'); B.Bool(False);
      B.EndObject;
      WriteLn(B.ToString);
    end
    else
      WriteLn('rewound ', Sess.Id, ' to turn ', ToTurn, ': dropped=',
        Drop, ' kept=', Kept, ' checkpoint=', CpId,
        ' fs_restored=0 git_restored=0');
    Exit(0);
  finally
    Sess.Free;
  end;
end;

{ T-32：未收尾 turn 的列表预览（单行、UTF-8 安全截断）。 }
function RecoverPromptPreview(const S: string; AMaxBytes: Integer): string;
var
  I: Integer;
  OneLine: string;
begin
  OneLine := '';
  for I := 1 to Length(S) do
  begin
    if (S[I] = #10) or (S[I] = #13) then
      Break;
    OneLine := OneLine + S[I];
  end;
  Result := UTF8SafeTruncate(OneLine, AMaxBytes);
end;

function RecoverFindEntry(const AList: TRunJournalUnfinishedArray;
  const ATurn: string; out AEntry: TRunJournalUnfinished): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(AList) do
    if AList[I].Turn = ATurn then
    begin
      AEntry := AList[I];
      Exit(True);
    end;
end;

{ T-32：session recover（运行层 journal）。kill -9 后 journal 里残留的
  turn_intent 是唯一恢复线索；恢复动作只在显式 --retry/--abandon 下执行，
  缺省只列清单（诚实展示，不自动重放）。--retry 走独立子进程
  `code888 --local -r <id> analyze <prompt>`：与手工续跑同一条本地路径，
  父进程先把该 intent 之后的残留消息按 DropRolledBack 折叠掉（不重写历史）。 }
{ R213：恢复子进程的参数单源。原会话可能带 --tools/--profile/--sandbox，
  不传就会用默认工具/权限重跑，语义与中断前不一致。 }
function BuildRecoverArgs(ATools: Boolean; const AProfile, ASandbox,
  ASessId, APrompt, AFmt: string): TStringArray;
var
  A: TStringArray;
  procedure P(const S: string);
  begin
    SetLength(A, Length(A) + 1);
    A[High(A)] := S;
  end;
begin
  A := nil;
  P('--local');
  if ATools then
    P('--tools');
  if AProfile <> '' then
  begin
    P('--profile');
    P(AProfile);
  end;
  if ASandbox <> '' then
  begin
    P('--sandbox');
    P(ASandbox);
  end;
  P('-r');
  P(ASessId);
  if AFmt = 'json' then
  begin
    P('--format');
    P('json');
  end;
  P('analyze');
  P(APrompt);
  Result := A;
end;

function CliSessionRecover(const ARest: array of string;
  const Fmt: string; const ATools: Boolean;
  const AProfile, ASandbox: string): Integer;
var
  SessId, Action, Turn, Err, Key: string;
  Sess: TSession;
  J: TRunJournal;
  L: TRunJournalUnfinishedArray;
  E: TRunJournalUnfinished;
  I, Rc: Integer;
  LedgerEntries: TToolLedgerEntryArray;
  LedgerSeq: Int64;
  B: IJsonBuilder;
  Outp: TProcessOutput;
begin
  if not ParseRecoverOptions(ARest, SessId, Action, Turn, Err) then
  begin
    WriteLn(StdErr, 'error: session recover: ', Err);
    Exit(1);
  end;
  try
    Sess := LoadSessionByIdInWorkspace(Code888Home, EncodeWorkspaceKey(GetCwd),
      SessId);
  except
    on ENotFound: ESessionNotFound do
    begin
      WriteLn(StdErr, 'error: session recover: session not found: ', SessId);
      Exit(1);
    end;
    on EUnreadable: ESessionError do
    begin
      WriteLn(StdErr, 'error: session recover: session unreadable: ', SessId);
      Exit(2);
    end;
  end;
  J := nil;
  try
    try
      J := TRunJournal.Create(Sess.Id, Sess.PersistDir);
      L := J.ScanUnfinished;
    except
      WriteLn(StdErr, 'error: session recover: journal unreadable');
      Exit(2);
    end;
    if Action = '' then
    begin
      if Fmt = 'json' then
      begin
        B := JsonBuilder(256);
        B.BeginObject;
        B.Key('session'); B.Str(Sess.Id);
        B.Key('unfinished'); B.BeginArray;
        for I := 0 to High(L) do
        begin
          B.BeginObject;
          B.Key('turn'); B.Str(L[I].Turn);
          B.Key('seq'); B.Int(L[I].Seq);
          B.Key('messages'); B.Int(L[I].Messages);
          B.Key('prompt_cut'); B.Bool(L[I].PromptCut);
          B.Key('latest'); B.Bool(L[I].Latest);
          B.Key('prompt'); B.Str(L[I].Prompt);
          B.EndObject;
        end;
        B.EndArray;
        B.EndObject;
        WriteLn(B.ToString);
      end
      else if Length(L) = 0 then
        WriteLn('no unfinished turns: ', Sess.Id)
      else
        for I := 0 to High(L) do
          WriteLn(L[I].Turn, '  messages=', L[I].Messages,
            '  latest=', Ord(L[I].Latest),
            '  prompt_cut=', Ord(L[I].PromptCut),
            '  prompt=', RecoverPromptPreview(L[I].Prompt, 120));
      Exit(0);
    end;
    if not RecoverFindEntry(L, Turn, E) then
    begin
      WriteLn(StdErr, 'error: session recover: no unfinished turn: ', Turn);
      Exit(1);
    end;
    if Action = 'abandon' then
    begin
      if not J.Abandon(Turn) then
      begin
        WriteLn(StdErr, 'error: session recover: abandon refused: ', Turn);
        Exit(1);
      end;
      if Fmt = 'json' then
      begin
        B := JsonBuilder(128);
        B.BeginObject;
        B.Key('session'); B.Str(Sess.Id);
        B.Key('action'); B.Str('abandon');
        B.Key('turn'); B.Str(Turn);
        B.EndObject;
        WriteLn(B.ToString);
      end
      else
        WriteLn('abandoned ', Turn);
      Exit(0);
    end;
    { retry 门禁：只有 journal 末条 intent 可续跑（其后已有新 turn 则须先
      rewind）；截断 prompt 不接受猜补。 }
    if not E.Latest then
    begin
      WriteLn(StdErr, 'error: session recover: turn ', Turn,
        ' is stale (newer turns exist); run session rewind first');
      Exit(1);
    end;
    if E.PromptCut then
    begin
      WriteLn(StdErr, 'error: session recover: turn ', Turn,
        ' prompt was truncated; retry refused');
      Exit(1);
    end;
    try
      if not J.ClaimResume(Turn, Key) then
      begin
        WriteLn(StdErr, 'error: session recover: retry refused: ', Turn);
        Exit(1);
      end;
      J.Flush;
    except
      WriteLn(StdErr, 'error: session recover: journal write failed');
      Exit(2);
    end;
    { R916：retry 是用户显式批准的重跑。把该 turn 的 in-flight 工具意图
      逐条标为 supersede（显式留痕、不猜副作用），否则旧未决会永久挂在
      session verify 的 warn 里，无法区分「未处理」与「已重试但仍未知」。
      失败只警告不阻断 retry——台账是凭证，不是恢复前提。 }
    try
      ToolLedgerInFlight(Sess.Id, Sess.PersistDir, LedgerEntries);
      LedgerSeq := ToolLedgerMaxSeq(Sess.Id, Sess.PersistDir);
      for I := 0 to High(LedgerEntries) do
        if LedgerEntries[I].Turn = Turn then
        begin
          Inc(LedgerSeq);
          ToolLedgerSupersede(Sess.PersistDir, Sess.Id, Turn,
            LedgerEntries[I].CallId, 'session recover --retry', LedgerSeq);
        end;
    except
      on Ex: TObject do
        ;
    end;
    { 残留折叠归 checkpoint 写侧单源（C1：cli 不直写消息轨）。 }
    try
      DropResumePartial(Sess, E.Messages, Turn);
    except
      WriteLn(StdErr, 'error: session recover: drop partial failed');
      Exit(2);
    end;
    { 交给独立进程：与手工 `--local -r` 续跑同一条路径；格式旗标透传，
      stdout/stderr 直连终端（结果归子进程，父进程只回传退出码）。 }
    Sess.Free;
    Sess := nil;
    J.Free;
    J := nil;
    try
      Outp := Command(Executable).Args(
        BuildRecoverArgs(ATools, AProfile, ASandbox, SessId, E.Prompt, Fmt))
        .Dir(GetCwd)
        .Stdin(stInherit).Stdout(stInherit).Stderr(stInherit).Status;
    except
      WriteLn(StdErr, 'error: session recover: failed to spawn continue process');
      Exit(2);
    end;
    if Outp.Status = psExited then
      Rc := Outp.ExitCode
    else
      Rc := 2;
    Exit(Rc);
  finally
    J.Free;
    J := nil;
    Sess.Free;
  end;
end;

{ R213：无新 prompt 的崩溃续跑。复用 session recover 的 claim/supersede/
  drop-partial/独立子进程路径，避免第二套恢复语义。 }
function CliAutoRecover(ASessMode: TCliSessionMode;
  const ASessId: string; ATools: Boolean;
  const AProfile, ASandbox: string): Integer;
var
  Home, WKey, Id, Turn: string;
  Sess: TSession;
  J: TRunJournal;
  L: TRunJournalUnfinishedArray;
  I: Integer;
begin
  Result := -1;
  Home := Code888Home;
  WKey := EncodeWorkspaceKey(GetCwd);
  case ASessMode of
    csmSessionId, csmResume: Id := ASessId;
    csmContinue: Id := FindRecentSessionId(Home, WKey);
    else
      Exit;
  end;
  if Id = '' then
    Exit;
  Turn := '';
  try
    Sess := LoadSessionByIdInWorkspace(Home, WKey, Id);
  except
    Exit;
  end;
  J := nil;
  try
    try
      J := TRunJournal.Create(Sess.Id, Sess.PersistDir);
      L := J.ScanUnfinished;
    except
      Exit;
    end;
    for I := 0 to High(L) do
      if L[I].Latest and (not L[I].PromptCut) then
      begin
        Turn := L[I].Turn;
        Break;
      end;
  finally
    J.Free;
    Sess.Free;
  end;
  { 先释放本进程的会话锁，再让 recover 的子进程装载同一会话（否则子进程
    看到父进程仍持锁 → session is busy）。 }
  if Turn = '' then
    Exit;
  Result := CliSessionRecover(['--session', Id, '--retry', Turn], 'plain',
    ATools, AProfile, ASandbox);
end;

{ P3-bpcli 断点请求内点：params 文单源（调用方经 JsonBuilder 构造逐项
  编码，转义漂移在客户端杜绝；key 仍由服务端 MakeApprovalKey 单源生成，
  客户端禁重序列化——此处只送 tool/input 原文）。 }
function BpParamsJson(const ASession, AId, ATool, AInput: string;
  AWithEnabled: Boolean; AEnabled: Boolean;
  AWithApproved: Boolean; AApproved: Boolean): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('sessionId');
  B.Str(ASession);
  if AId <> '' then
  begin
    B.Key('id');
    B.Str(AId);
  end;
  if ATool <> '' then
  begin
    B.Key('tool');
    B.Str(ATool);
  end;
  if AInput <> '' then
  begin
    B.Key('input');
    B.Str(AInput);
  end;
  if AWithEnabled then
  begin
    B.Key('enabled');
    B.Bool(AEnabled);
  end;
  if AWithApproved then
  begin
    B.Key('approved');
    B.Bool(AApproved);
  end;
  B.EndObject;
  Result := B.ToString;
end;

{ P3-bpcli 断点通道内点：UDS 缺省（DiscoverDefaultSockPath + UdsLocalToken，
  与 CliSessionState 同路径），--addr/--port 显式 TCP（与 state 远端同
  语义，不回退本地）。AReached=False 即通道缺席（调用方判 2），
  AErrText 带通道文案。 }
function BpCall(const AMethod, AParamsJson, AAddr: string; APort: UInt16;
  AHasTcp: Boolean; out AResultJson, AErrText: string;
  out AErrCode: Integer): Boolean;
var
  Sock, Tok: string;
  Res: TUdsRpcResult;
begin
  Result := False;
  AResultJson := '';
  AErrText := '';
  AErrCode := 0;
  if AHasTcp then
  begin
    Tok := UdsLocalToken(Code888Home);
    { P2-29：TCP 臂预载对齐（与 UDS 臂同形：短连接内存隔离下无预载
      则 daemon 侧 entry miss 即 'unknown session'；预载 miss 即真缺席，
      直接回该错不发主请求；decide/approve 系在飞语义禁预载，走直调旧路；
      P2-28 前 TCP 臂沿旧直调路 + TcpTransact 硬编码 'tcp-1' 致 bp-1
      主请求永等不到终态，双缺口本刀同收）。 }
    if (AMethod = 'code888/breakpoint/set') or
       (AMethod = 'code888/breakpoint/clear') or
       (AMethod = 'code888/breakpoint/list') or
       (AMethod = 'code888/jobs/list') or
       (AMethod = 'code888/turn/cancel') then
    begin
      Res := TcpSessionPrimeAndCall(AAddr, APort, Tok, AMethod, AParamsJson);
      if not Res.Reached then
      begin
        AErrText := 'tcp ' + AAddr + ':' + IntToStr(APort) +
          ' unreachable (run `code888 doctor` and check `lan tcp probe`)';
        Exit;
      end;
      if not Res.Ok then
      begin
        AErrText := Res.ErrorMessage;
        AErrCode := Res.ErrorCode;
        Exit;
      end;
      AResultJson := Res.ResultJson;
      Result := True;
      Exit;
    end;
    Res := TcpRpcCall(AAddr, APort, Tok,
      '{"jsonrpc":"2.0","id":"bp-1","method":"' + AMethod +
      '","params":' + AParamsJson + '}');
    if not Res.Reached then
    begin
      AErrText := 'tcp ' + AAddr + ':' + IntToStr(APort) +
        ' unreachable (run `code888 doctor` and check `lan tcp probe`)';
      Exit;
    end;
    if not Res.Ok then
    begin
      AErrText := Res.ErrorMessage;
      AErrCode := Res.ErrorCode;
      Exit;
    end;
    AResultJson := Res.ResultJson;
    Result := True;
    Exit;
  end;
  Sock := DiscoverDefaultSockPath(Code888Home);
  if Sock = '' then
  begin
    AErrText := 'no daemon socket (is the daemon running?)';
    Exit;
  end;
  Tok := UdsLocalToken(Code888Home);
  { P2-28：断点/任务面先 load 预载（短连接内存隔离：CLI 每调用新连接，
    无预载则 daemon 侧 entry miss 即 'unknown session'；预载 miss 即
    真缺席（不创建），直接回该错不发主请求——与 UdsAnalyzeTurn 暖加载
    同形；其余方法（decide/approve 系在飞语义）禁预载，走直调旧路）。
    预载与主请求须同拨号同连接，故 UDS 由 UdsSessionPrimeAndCall 组装
    （auth → load → 主请求三帧同连接）；TCP 臂由 TcpSessionPrimeAndCall
    同形组装（P2-29 对齐）。 }
  if (not AHasTcp) and ((AMethod = 'code888/breakpoint/set') or
     (AMethod = 'code888/breakpoint/clear') or
     (AMethod = 'code888/breakpoint/list') or
     (AMethod = 'code888/jobs/list') or
     (AMethod = 'code888/turn/cancel')) then
  begin
    Res := UdsSessionPrimeAndCall(Sock, Tok, AMethod, AParamsJson);
    if not Res.Reached then
    begin
      AErrText := 'daemon unreachable (is the daemon running?)';
      Exit;
    end;
    if not Res.Ok then
    begin
      AErrText := Res.ErrorMessage;
      AErrCode := Res.ErrorCode;
      Exit;
    end;
    AResultJson := Res.ResultJson;
    Result := True;
    Exit;
  end;
  Res := UdsRpcCall(Sock, Tok,
    '{"jsonrpc":"2.0","id":"bp-1","method":"' + AMethod +
    '","params":' + AParamsJson + '}');
  if not Res.Reached then
  begin
    AErrText := 'daemon unreachable (is the daemon running?)';
    Exit;
  end;
  if not Res.Ok then
  begin
    AErrText := Res.ErrorMessage;
    AErrCode := Res.ErrorCode;
    Exit;
  end;
  AResultJson := Res.ResultJson;
  Result := True;
end;

{ P3-bpcli 断点 daemon 硬错映射内点：远端码直通原则——缺席类 -32602 映 1
  （未知会话/无在飞命中/缺参同族，与 state 同源），其余硬错映 2（忙态
  breakpoint-busy 属 transient 但通道恒定，调用方按文案重试，不回退；
  shed 同理——不回退本地是铁律，见裁决）。
  P2-81 数字码直写收敛（P2-78/79 门测数字码具名单源先例；cli 叶 `uses`
  不扩，保持窄依赖，码值注释保留）： }
function BpErrToExit(AErrCode: Integer): Integer;
begin
  if AErrCode = -32602 then { = JSONRPC_INVALID_PARAMS，单源在 server.rpc }
    Exit(1);
  Exit(2);
end;

{ P3-bpcli 断点 list 渲染内点：纯（{breakpoints:[{id,enabled,key}]} → 行；
  坏 JSON/坏形即 False → 调用方 2，不编造行）。 }
function BpListToText(const AResultJson: string; out AText: string): Boolean;
var
  Doc: IJsonDocument;
  Root, L, Item, IdV, EnV, KeyV: TJsonValue;
  I: Integer;
  Line: string;
begin
  AText := '';
  Result := False;
  Doc := JsonParse(AResultJson);
  if Doc.HasError then
    Exit;
  Root := Doc.Root;
  if not Root.IsObject then
    Exit;
  L := Root.ObjectGet('breakpoints');
  if not (L.IsValid and (L.Kind = jnkArray)) then
    Exit;
  for I := 0 to Integer(L.ArrayLen) - 1 do
  begin
    Item := L.ArrayGet(I);
    if not Item.IsObject then
      Exit;
    IdV := Item.ObjectGet('id');
    EnV := Item.ObjectGet('enabled');
    KeyV := Item.ObjectGet('key');
    if not (IdV.IsValid and (IdV.Kind = jnkString)) then
      Exit;
    if not (EnV.IsValid and EnV.IsBool) then
      Exit;
    if not (KeyV.IsValid and (KeyV.Kind = jnkString)) then
      Exit;
    if EnV.AsBool then
      Line := 'enabled'
    else
      Line := 'disabled';
    AText := AText + IdV.AsStr.ToString + '  ' + Line + '  ' +
      KeyV.AsStr.ToString + #10;
  end;
  Result := True;
end;

function CliBreakpointSet(const ARest: array of string): Integer;
var
  Sess, Id, Tool, Input, Addr, Err, ResJson, ErrText: string;
  Dis: Boolean;
  Appr, ErrCode: Integer;
  Port: UInt16;
  HasTcp: Boolean;
begin
  if not ParseBreakpointOptions('set', ARest, Sess, Id, Tool, Input, Dis,
    Appr, Addr, Port, HasTcp, Err) then
  begin
    WriteLn(StdErr, 'error: breakpoint set: ', Err);
    Exit(1);
  end;
  if not BpCall('code888/breakpoint/set',
    BpParamsJson(Sess, Id, Tool, Input, True, not Dis, False, False),
    Addr, Port, HasTcp, ResJson, ErrText, ErrCode) then
  begin
    if (ResJson = '') and (ErrCode = 0) then
    begin
      WriteLn(StdErr, 'error: breakpoint set: ', ErrText);
      Exit(2);
    end;
    WriteLn(StdErr, 'error: breakpoint set: daemon: ', ErrText);
    Exit(BpErrToExit(ErrCode));
  end;
  WriteLn('ok');
  Result := 0;
end;

function CliBreakpointClear(const ARest: array of string): Integer;
var
  Sess, Id, Tool, Input, Addr, Err, ResJson, ErrText: string;
  Dis: Boolean;
  Appr, ErrCode: Integer;
  Port: UInt16;
  HasTcp: Boolean;
begin
  if not ParseBreakpointOptions('clear', ARest, Sess, Id, Tool, Input, Dis,
    Appr, Addr, Port, HasTcp, Err) then
  begin
    WriteLn(StdErr, 'error: breakpoint clear: ', Err);
    Exit(1);
  end;
  if not BpCall('code888/breakpoint/clear',
    BpParamsJson(Sess, Id, '', '', False, False, False, False),
    Addr, Port, HasTcp, ResJson, ErrText, ErrCode) then
  begin
    if (ResJson = '') and (ErrCode = 0) then
    begin
      WriteLn(StdErr, 'error: breakpoint clear: ', ErrText);
      Exit(2);
    end;
    WriteLn(StdErr, 'error: breakpoint clear: daemon: ', ErrText);
    Exit(BpErrToExit(ErrCode));
  end;
  WriteLn('ok');
  Result := 0;
end;

function CliBreakpointList(const ARest: array of string): Integer;
var
  Sess, Id, Tool, Input, Addr, Err, ResJson, ErrText, Txt: string;
  Dis: Boolean;
  Appr, ErrCode: Integer;
  Port: UInt16;
  HasTcp: Boolean;
begin
  if not ParseBreakpointOptions('list', ARest, Sess, Id, Tool, Input, Dis,
    Appr, Addr, Port, HasTcp, Err) then
  begin
    WriteLn(StdErr, 'error: breakpoint list: ', Err);
    Exit(1);
  end;
  if not BpCall('code888/breakpoint/list',
    BpParamsJson(Sess, '', '', '', False, False, False, False),
    Addr, Port, HasTcp, ResJson, ErrText, ErrCode) then
  begin
    if (ResJson = '') and (ErrCode = 0) then
    begin
      WriteLn(StdErr, 'error: breakpoint list: ', ErrText);
      Exit(2);
    end;
    WriteLn(StdErr, 'error: breakpoint list: daemon: ', ErrText);
    Exit(BpErrToExit(ErrCode));
  end;
  if not BpListToText(ResJson, Txt) then
  begin
    WriteLn(StdErr, 'error: breakpoint list: daemon: bad result shape');
    Exit(2);
  end;
  Write(Txt);
  Result := 0;
end;

function CliBreakpointDecide(const ARest: array of string): Integer;
var
  Sess, Id, Tool, Input, Addr, Err, ResJson, ErrText: string;
  Dis: Boolean;
  Appr, ErrCode: Integer;
  Port: UInt16;
  HasTcp: Boolean;
begin
  if not ParseBreakpointOptions('decide', ARest, Sess, Id, Tool, Input, Dis,
    Appr, Addr, Port, HasTcp, Err) then
  begin
    WriteLn(StdErr, 'error: breakpoint decide: ', Err);
    Exit(1);
  end;
  if not BpCall('code888/breakpoint/decide',
    BpParamsJson(Sess, Id, '', '', False, False, True, Appr = 1),
    Addr, Port, HasTcp, ResJson, ErrText, ErrCode) then
  begin
    if (ResJson = '') and (ErrCode = 0) then
    begin
      WriteLn(StdErr, 'error: breakpoint decide: ', ErrText);
      Exit(2);
    end;
    WriteLn(StdErr, 'error: breakpoint decide: daemon: ', ErrText);
    Exit(BpErrToExit(ErrCode));
  end;
  WriteLn('ok');
  Result := 0;
end;

{ P2-9 jobs 只读面纯面实现（见 interface 注）：params 只送 sessionId
  （JsonBuilder 逐项编码，与 BpParamsJson 同形）；通道复用 BpCall
  （UDS 缺省 + --addr/--port TCP，不回退本地）；渲染行文
  `id  state  beat  recorded`(recorded=true/false 小写，与 JSON 布尔字面
  同字，便于脚本 grep；行序 = server 快照序，原样透出不重排）。 }
function JobsParamsJson(const ASession: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(16);
  B.BeginObject;
  B.Key('sessionId');
  B.Str(ASession);
  B.EndObject;
  Result := B.ToString;
end;

function JobsListToText(const AResultJson: string; out AText: string): Boolean;
var
  Doc: IJsonDocument;
  Root, L, Item, IdV, StateV, BeatV, RecV: TJsonValue;
  I: Integer;
  RecTxt: string;
begin
  AText := '';
  Result := False;
  Doc := JsonParse(AResultJson);
  if Doc.HasError then
    Exit;
  Root := Doc.Root;
  if not Root.IsObject then
    Exit;
  L := Root.ObjectGet('jobs');
  if not (L.IsValid and (L.Kind = jnkArray)) then
    Exit;
  for I := 0 to Integer(L.ArrayLen) - 1 do
  begin
    Item := L.ArrayGet(I);
    if not Item.IsObject then
      Exit;
    IdV := Item.ObjectGet('id');
    StateV := Item.ObjectGet('state');
    BeatV := Item.ObjectGet('beat');
    RecV := Item.ObjectGet('recorded');
    if not (IdV.IsValid and (IdV.Kind = jnkString)) then
      Exit;
    if not (StateV.IsValid and (StateV.Kind = jnkString)) then
      Exit;
    if not (BeatV.IsValid and (BeatV.Kind = jnkInt)) then
      Exit;
    if not (RecV.IsValid and RecV.IsBool) then
      Exit;
    if RecV.AsBool then
      RecTxt := 'true'
    else
      RecTxt := 'false';
    AText := AText + IdV.AsStr.ToString + '  ' +
      StateV.AsStr.ToString + '  ' +
      IntToStr(BeatV.AsInt) + '  ' + RecTxt + #10;
  end;
  Result := True;
end;

function CliJobsList(const ARest: array of string): Integer;
var
  Sess, Id, Tool, Input, Addr, Err, ResJson, ErrText, Txt: string;
  Dis: Boolean;
  Appr, ErrCode: Integer;
  Port: UInt16;
  HasTcp: Boolean;
begin
  { 旗标集复用 ParseBreakpointOptions('list')（--session 必需 +
    --addr/--port 须成对；--id/--tool/--input/--disabled/--approve/
    --deny 一律域错 → 1，与 breakpoint list 同 strict 族）。 }
  if not ParseBreakpointOptions('list', ARest, Sess, Id, Tool, Input, Dis,
    Appr, Addr, Port, HasTcp, Err) then
  begin
    WriteLn(StdErr, 'error: jobs list: ', Err);
    Exit(1);
  end;
  if not BpCall('code888/jobs/list',
    JobsParamsJson(Sess),
    Addr, Port, HasTcp, ResJson, ErrText, ErrCode) then
  begin
    if (ResJson = '') and (ErrCode = 0) then
    begin
      WriteLn(StdErr, 'error: jobs list: ', ErrText);
      Exit(2);
    end;
    WriteLn(StdErr, 'error: jobs list: daemon: ', ErrText);
    Exit(BpErrToExit(ErrCode));
  end;
  if not JobsListToText(ResJson, Txt) then
  begin
    WriteLn(StdErr, 'error: jobs list: daemon: bad result shape');
    Exit(2);
  end;
  Write(Txt);
  Result := 0;
end;

{ P2-40 turn 取消 params 文实现（见上注；薄转发 jobs 读形单源，零直构）。 }
function TurnCancelParamsJson(const ASession: string): string;
begin
  Result := JobsParamsJson(ASession);
end;

{ P2-40 turn 取消面实现（见上注；旗标集复用 ParseBreakpointOptions('list')
  （--session 必需 + --addr/--port 须成对；域外旗一律 1）；
  通道复用 BpCall 预载组（UDS/TCP 双臂；cancel 幂等 null 不解析）；
  错码沿 BpErrToExit（缺席类 1，其余 2）。 }
function CliTurnCancel(const ARest: array of string): Integer;
var
  Sess, Id, Tool, Input, Addr, Err, ResJson, ErrText: string;
  Dis: Boolean;
  Appr, ErrCode: Integer;
  Port: UInt16;
  HasTcp: Boolean;
begin
  if not ParseBreakpointOptions('list', ARest, Sess, Id, Tool, Input, Dis,
    Appr, Addr, Port, HasTcp, Err) then
  begin
    WriteLn(StdErr, 'error: turn cancel: ', Err);
    Exit(1);
  end;
  if not BpCall('code888/turn/cancel',
    TurnCancelParamsJson(Sess),
    Addr, Port, HasTcp, ResJson, ErrText, ErrCode) then
  begin
    if (ResJson = '') and (ErrCode = 0) then
    begin
      WriteLn(StdErr, 'error: turn cancel: ', ErrText);
      Exit(2);
    end;
    WriteLn(StdErr, 'error: turn cancel: daemon: ', ErrText);
    Exit(BpErrToExit(ErrCode));
  end;
  WriteLn('cancelled');
  Result := 0;
end;

function ReplayListJson(const ASession: string;
  const ARecs: TFlightRecInfoArray): string;
var
  B: IJsonBuilder;
  I: Integer;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('session'); B.Str(ASession);
  B.Key('recordings');
  B.BeginArray;
  for I := 0 to High(ARecs) do
  begin
    B.BeginObject;
    B.Key('seq'); B.Int(ARecs[I].Seq);
    B.Key('turn'); B.Str(ARecs[I].Assistant);
    B.Key('site'); B.Str(ARecs[I].Site);
    B.Key('deltas'); B.Int(ARecs[I].DeltaCount);
    B.Key('bytes'); B.Int(ARecs[I].Bytes);
    B.Key('truncated'); B.Bool(ARecs[I].Truncated);
    B.Key('corrupt'); B.Bool(ARecs[I].Corrupt);
    if ARecs[I].Reason <> '' then
    begin
      B.Key('reason'); B.Str(ARecs[I].Reason);
    end;
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

function ReplayVerifyJson(const ASession: string; AOk: Boolean;
  const ADetail: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(128);
  B.BeginObject;
  B.Key('ok'); B.Bool(AOk);
  B.Key('session'); B.Str(ASession);
  B.Key('detail'); B.Str(ADetail);
  B.EndObject;
  Result := B.ToString;
end;

function ReplayBatchJson(const ASession: string;
  const ARecs: TFlightRecInfoArray; const ADetails: TStringArray;
  AAllOk: Boolean): string;
var
  B: IJsonBuilder;
  I: Integer;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('ok'); B.Bool(AAllOk);
  B.Key('session'); B.Str(ASession);
  B.Key('turns'); B.Int(Length(ARecs));
  B.Key('results');
  B.BeginArray;
  for I := 0 to High(ARecs) do
  begin
    B.BeginObject;
    B.Key('turn'); B.Str(ARecs[I].Assistant);
    B.Key('ok'); B.Bool(Pos('ok turn=', ADetails[I]) = 1);
    B.Key('corrupt'); B.Bool(ARecs[I].Corrupt);
    B.Key('detail'); B.Str(ADetails[I]);
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

{ 会话真源里按 id 找消息并编码（R907 对账用；只复制命中的一条）。 }
function SessionMessageJson(const S: TSession; const AId: string;
  out AJson: string): Boolean;
var
  I: Integer;
  M: TMessage;
begin
  Result := False;
  AJson := '';
  if AId = '' then
    Exit;
  for I := S.MessageCount - 1 downto 0 do
  begin
    M := S.GetMessage(I);
    if M.Id = AId then
    begin
      AJson := MessageToJSON(M);
      Exit(True);
    end;
  end;
end;

{ 记录损坏与记录缺席分家：缺席 = 用法/选择问题（1）；crc/头/体/截断/
  折叠失败 = 数据不可信（2），与 ESessionCorrupt 同口径 fail-closed。 }
function ReplayFailExit(const ADetail: string): Integer;
begin
  if ADetail = 'load_failed:absent' then
    Exit(1);
  if Pos('load_failed:', ADetail) = 1 then
    Exit(2);
  if Pos('fold_failed:', ADetail) = 1 then
    Exit(2);
  Exit(1);
end;

function CliSessionReplay(const ARest: array of string;
  const Fmt: string): Integer;
var
  SessId, Turn, Err, Detail, Cmp, FailDetail: string;
  ListMode, VerifyMode, AllMode, AgainstMode: Boolean;
  Sess: TSession;
  Recs: TFlightRecInfoArray;
  Details: TStringArray;
  I, FailExit: Integer;
begin
  if not ParseReplayOptions(ARest, SessId, Turn, ListMode, VerifyMode,
    AllMode, AgainstMode, Err) then
  begin
    WriteLn(StdErr, 'error: session replay: ', Err);
    Exit(1);
  end;
  try
    Sess := LoadSessionByIdInWorkspace(Code888Home, EncodeWorkspaceKey(GetCwd),
      SessId);
  except
    on E: ESessionNotFound do
    begin
      WriteLn(StdErr, 'error: session replay: session not found: ', SessId);
      Exit(1);
    end;
    on E: ESessionCorrupt do
    begin
      WriteLn(StdErr, CliSessionCorruptText(E.Message));
      Exit(2);
    end;
    on E: ESessionError do
    begin
      WriteLn(StdErr, CliSessionErrText(E.Message));
      Exit(2);
    end;
  end;
  try
    if ListMode then
    begin
      Recs := FlightRecList(Sess.PersistDir);
      if Fmt = 'json' then
        WriteLn(ReplayListJson(Sess.Id, Recs))
      else
        for I := 0 to High(Recs) do
        begin
          Write('seq=', Recs[I].Seq, ' turn=', Recs[I].Assistant,
            ' site=', Recs[I].Site, ' deltas=', Recs[I].DeltaCount,
            ' bytes=', Recs[I].Bytes, ' truncated=', Recs[I].Truncated);
          Write(' corrupt=', Recs[I].Corrupt);
          if Recs[I].Reason <> '' then
            Write(' reason=', Recs[I].Reason);
          WriteLn;
        end;
      Exit(0);
    end;

    { R907：批量校验全部记录（CI 用）。失败不早停：逐条报告，退出码取
      首条失败的分类。 }
    if AllMode then
    begin
      Recs := FlightRecList(Sess.PersistDir);
      SetLength(Details, Length(Recs));
      FailDetail := '';
      FailExit := 0;
      for I := 0 to High(Recs) do
      begin
        { R909：头损坏在列表中仍可见；批量校验必须显式失败，不能
          把坏档当可验记录，也不能把「有损坏」说成 ok turns=0。 }
        if Recs[I].Corrupt then
        begin
          Details[I] := 'corrupt:' + Recs[I].Reason;
          if FailDetail = '' then
          begin
            FailDetail := Details[I];
            FailExit := 2;
          end;
          Continue;
        end;
        Cmp := '';
        if AgainstMode and
          (not SessionMessageJson(Sess, Recs[I].Assistant, Cmp)) then
        begin
          Details[I] := 'not_in_track:' + Recs[I].Assistant;
          if FailDetail = '' then
          begin
            FailDetail := Details[I];
            FailExit := 1;
          end;
          Continue;
        end;
        if FlightRecVerify(Sess.PersistDir, Recs[I].Assistant, Details[I], Cmp) then
          Continue;
        if FailDetail = '' then
        begin
          FailDetail := Details[I];
          FailExit := ReplayFailExit(Details[I]);
        end;
      end;
      if Fmt = 'json' then
        WriteLn(ReplayBatchJson(Sess.Id, Recs, Details, FailDetail = ''))
      else if FailDetail = '' then
        WriteLn('ok turns=', Length(Recs))
      else
        for I := 0 to High(Recs) do
          if Pos('ok turn=', Details[I]) <> 1 then
            WriteLn(StdErr, 'error: session replay: turn=',
              Recs[I].Assistant, ' ', Details[I]);
      Exit(FailExit);
    end;

    Cmp := '';
    if AgainstMode and (not SessionMessageJson(Sess, Turn, Cmp)) then
    begin
      Detail := 'not_in_track:' + Turn;
      if Fmt = 'json' then
        WriteLn(ReplayVerifyJson(Sess.Id, False, Detail))
      else
        WriteLn(StdErr, 'error: session replay: ', Detail);
      Exit(1);
    end;
    if VerifyMode and FlightRecVerify(Sess.PersistDir, Turn, Detail, Cmp) then
    begin
      if Fmt = 'json' then
        WriteLn(ReplayVerifyJson(Sess.Id, True, Detail))
      else
        WriteLn(Detail);
      Exit(0);
    end;
    if Fmt = 'json' then
      WriteLn(ReplayVerifyJson(Sess.Id, False, Detail))
    else
      WriteLn(StdErr, 'error: session replay: ', Detail);
    Exit(ReplayFailExit(Detail));
  finally
    Sess.Free;
  end;
end;

function IntegrityReportJson(const R: TIntegrityReport;
  const AJournal: TRunJournalAudit; const ATool: TToolLedgerAudit): string;
var
  B: IJsonBuilder;
  I: Integer;
begin
  B := JsonBuilder(512);
  B.BeginObject;
  B.Key('ok'); B.Bool(R.Ok);
  B.Key('session'); B.Str(R.SessionId);
  B.Key('dir'); B.Str(R.PersistDir);
  B.Key('events'); B.Int(R.Events);
  B.Key('messages'); B.Int(R.Messages);
  B.Key('counts');
  B.BeginObject;
  B.Key('errors'); B.Int(R.ErrorCount);
  B.Key('warnings'); B.Int(R.WarnCount);
  B.Key('infos'); B.Int(R.InfoCount);
  B.EndObject;
  B.Key('journal');
  B.BeginObject;
  B.Key('exists'); B.Bool(AJournal.Exists);
  B.Key('lines'); B.Int(AJournal.Lines);
  B.Key('valid'); B.Int(AJournal.Valid);
  B.Key('bad_json'); B.Int(AJournal.BadJson);
  B.Key('bad_hash'); B.Int(AJournal.BadHash);
  B.Key('bad_version'); B.Int(AJournal.BadVersion);
  B.Key('bad_seq'); B.Int(AJournal.BadSeq);
  B.Key('foreign_session'); B.Int(AJournal.ForeignSession);
  B.Key('unfinished'); B.Int(AJournal.Unfinished);
  B.EndObject;
  B.Key('tool_ledger');
  B.BeginObject;
  B.Key('exists'); B.Bool(ATool.Exists);
  B.Key('intents'); B.Int(ATool.IntentCount);
  B.Key('commits'); B.Int(ATool.CommitCount);
  B.Key('committed'); B.Int(ATool.Committed);
  B.Key('in_flight'); B.Int(ATool.InFlight);
  B.Key('superseded'); B.Int(ATool.Superseded);
  B.Key('orphan_commit'); B.Int(ATool.OrphanCommit);
  B.Key('bad_json'); B.Int(ATool.BadJson);
  B.Key('bad_hash'); B.Int(ATool.BadHash);
  B.Key('bad_version'); B.Int(ATool.BadVersion);
  B.Key('bad_seq'); B.Int(ATool.BadSeq);
  B.Key('duplicate'); B.Int(ATool.Duplicate);
  B.EndObject;
  B.Key('findings');
  B.BeginArray;
  for I := 0 to High(R.Findings) do
  begin
    B.BeginObject;
    B.Key('severity'); B.Str(IntegritySeverityToStr(R.Findings[I].Severity));
    B.Key('face'); B.Str(R.Findings[I].Face);
    B.Key('code'); B.Str(R.Findings[I].Code);
    B.Key('detail'); B.Str(R.Findings[I].Detail);
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

function IntegrityRepairJson(const R: TIntegrityReport;
  const AApply, AOk: Boolean; const AActions: TIntegrityRepairActionArray;
  const AErr: string): string; forward;
procedure PrintRepairPlain(const AApply: Boolean;
  const AActions: TIntegrityRepairActionArray; const AErr: string); forward;

{ R922：六面体检单源。SessionIntegrityCheck（真源/meta/idx/flightrec）
  + CLI 追加的 journal / tool_ledger 两面，全部经 IntegrityAddFinding 入同一
  R.Findings/counts，Ok 单源重算。前置报告与 --apply 后复跑共用本过程，
  杜绝旧实现 R2 := SessionIntegrityCheck(...) 漏掉 CLI 追加面而谎报健康。 }
procedure BuildVerifyReport(const AHome, AWKey, ASessId, ADir: string;
  out AR: TIntegrityReport; out AJ: TRunJournalAudit;
  out ATL: TToolLedgerAudit; out ALedgerDamage: Integer);
var
  I, LedgerBad: Integer;
  BadJournal: Boolean;
  TLE: TToolLedgerEntryArray;
begin
  SessionIntegrityCheck(AHome, AWKey, ASessId, ADir, AR);
  if not RunJournalAudit(ASessId, ADir, AJ) then
  begin
    AJ := Default(TRunJournalAudit);
    if FileExists(RunJournalPath(ADir)) then
    begin
      AJ.Exists := True;
      AJ.BadJson := 1;
    end;
  end;
  BadJournal := (AJ.BadJson > 0) or (AJ.BadHash > 0) or
    (AJ.BadVersion > 0) or (AJ.BadSeq > 0);
  if BadJournal then
    IntegrityAddFinding(AR, isvError, 'journal', 'damaged',
      'damaged rows must not be silently skipped');
  ToolLedgerAudit(ASessId, ADir, ATL);
  LedgerBad := ATL.BadJson + ATL.BadHash + ATL.BadVersion + ATL.BadSeq +
    ATL.OrphanCommit + ATL.Duplicate;
  ALedgerDamage := LedgerBad;
  if ATL.InFlight > 0 then
  begin
    ToolLedgerInFlight(ASessId, ADir, TLE);
    for I := 0 to High(TLE) do
      IntegrityAddFinding(AR, isvWarn, 'toolledger', 'unresolved_call',
        'call=' + TLE[I].CallId + ' tool=' + TLE[I].Tool +
        ' params_hash=' + TLE[I].ParamsHash +
        ' (side-effect state UNDECIDED; reconcile manually)');
  end;
  if ATL.Superseded > 0 then
    IntegrityAddFinding(AR, isvInfo, 'toolledger', 'superseded',
      IntToStr(ATL.Superseded) +
      ' prior intent(s) replaced by explicit session recover --retry; ' +
      'side-effect state is still UNKNOWN (not reported as committed)');
  if LedgerBad > 0 then
    IntegrityAddFinding(AR, isvError, 'toolledger', 'damaged',
      'ledger has ' + IntToStr(LedgerBad) +
      ' bad/orphan/duplicate row(s); intent-commit evidence is not trustworthy');
  AR.Ok := AR.ErrorCount = 0;
end;

function CliSessionVerify(const ARest: array of string;
  const Fmt: string): Integer;
var
  SessId, Home, WKey, Dir, Err, RepairErr: string;
  Sess: TSession;
  R, R2: TIntegrityReport;
  J, J2: TRunJournalAudit;
  TL, TL2: TToolLedgerAudit;
  LedgerDamage, LedgerDamage2: Integer;
  A: TIntegrityRepairActionArray;
  I: Integer;
  Local, PlanMode, ApplyMode, RepairOk: Boolean;
  OwnerErr: string;
begin
  if not ParseVerifyOptions(ARest, SessId, PlanMode, ApplyMode, Err) then
  begin
    WriteLn(StdErr, 'error: session verify: ', Err);
    Exit(1);
  end;
  Home := Code888Home;
  WKey := EncodeWorkspaceKey(GetCwd);
  Dir := SessionPersistPath(Home, WKey, SessId);
  Local := DirectoryExists(Dir);
  if not Local then
  begin
    { 本地没有：沿用 R908 的跨工作区回退；异常不抢在体检前抛。 }
    try
      Sess := LoadSessionById(Home, SessId);
      try
        WKey := Sess.WorkspaceKey;
        Dir := Sess.PersistDir;
      finally
        Sess.Free;
      end;
    except
      on E: ESessionNotFound do
      begin
        WriteLn(StdErr, 'error: session verify: session not found: ', SessId);
        Exit(1);
      end;
      on E: ESessionError do
        ;
    end;
  end;
  BuildVerifyReport(Home, WKey, SessId, Dir, R, J, TL, LedgerDamage);
  { R921：json 修复模式只输出**修复信封**一个文档（原实现先无条件打印
    体检报告、再打印修复信封，stdout 两个 JSON 对象，json.load 报
    'Extra data'）。体检报告在非修复模式仍是唯一文档；plain 两种模式都
    保留完整报告 + 修复行（文本流不受单文档约束）。 }
  if Fmt = 'json' then
  begin
    if not PlanMode then
      WriteLn(IntegrityReportJson(R, J, TL));
  end
  else
  begin
    WriteLn('session ', SessId, ' ok=', R.Ok,
      ' events=', R.Events, ' messages=', R.Messages,
      ' errors=', R.ErrorCount, ' warnings=', R.WarnCount);
    for I := 0 to High(R.Findings) do
      WriteLn(IntegritySeverityToStr(R.Findings[I].Severity), ' ',
        R.Findings[I].Face, ' ', R.Findings[I].Code, ': ',
        R.Findings[I].Detail);
    if J.Exists then
      WriteLn('info journal lines=', J.Lines, ' valid=', J.Valid,
        ' bad_json=', J.BadJson, ' bad_hash=', J.BadHash,
        ' bad_version=', J.BadVersion, ' bad_seq=', J.BadSeq,
        ' unfinished=', J.Unfinished)
    else
      WriteLn('info journal absent');
    if TL.Exists then
      WriteLn('info tool_ledger intents=', TL.IntentCount,
        ' commits=', TL.CommitCount, ' committed=', TL.Committed,
        ' in_flight=', TL.InFlight, ' superseded=', TL.Superseded,
        ' damage=', LedgerDamage)
    else
      WriteLn('info tool_ledger absent (R914 前的会话或无工具调用)');
  end;
  { R913：修复模式在完成体检报告后执行；默认 dry-run 零写，--apply 显式写。
    修复后复跑只读体检，报告真实结果（不再沿用修复前的 error 计数）。 }
  if PlanMode then
  begin
    { R922：修复资格只取决于**真源**可修性，由 owner 层
      EventSourceHasUnrepairable 单源判定（R913 自己的 fail-closed 检查）。
      旧实现用 R.ErrorCount > 0 把 flightrec 坏头 / journal 坏行等非真源
      error 一律写成「event source has unrepairable findings」，既谎报理由
      又过度拒修一个不碰这些面的可修 torn tail。其它失败（备份已存在 /
      写失败 / 前缀不可解析）由 SessionIntegrityRepair 自带 AErr 如实回传。
      R921：ok 与退出码由同一 RepairOk 驱动。 }
    if EventSourceHasUnrepairable(Dir, OwnerErr) then
    begin
      RepairErr := 'event source has unrepairable findings; no safe repair: ' +
        OwnerErr;
      if Fmt = 'json' then
        WriteLn(IntegrityRepairJson(R, ApplyMode, False, A, RepairErr))
      else
        PrintRepairPlain(ApplyMode, A, RepairErr);
      Exit(2);
    end;
    if not SessionIntegrityRepair(Dir, ApplyMode, A, RepairErr) then
    begin
      if Fmt = 'json' then
        WriteLn(IntegrityRepairJson(R, ApplyMode, False, A, RepairErr))
      else
        PrintRepairPlain(ApplyMode, A, RepairErr);
      Exit(2);
    end;
    if ApplyMode then
      BuildVerifyReport(Home, WKey, SessId, Dir, R2, J2, TL2, LedgerDamage2)
    else
      R2 := R;
    { R922：ok + rc 一律表**六面整体健康**，与动作是否执行解耦——plan
      时 R2=R（修复前六面），apply 时 R2 为六面复跑。旧式
      `(not ApplyMode) or R2.Ok` 会让 dry-run 在损坏会话上谎报
      ok=true rc=0，与 R913（plan 遇 error 退出 2）及本轮契约矛盾。
      动作结果由 applied / actions[].applied 独立表达。 }
    RepairOk := R2.Ok;
    if Fmt = 'json' then
      WriteLn(IntegrityRepairJson(R2, ApplyMode, RepairOk, A, ''))
    else
      PrintRepairPlain(ApplyMode, A, '');
    if RepairOk then
      Exit(0);
    Exit(2);
  end;
  if R.Ok then
    Exit(0);
  Exit(2);
end;

{ meta.json 的 session_format 读取（缺失=旧档 0）。只认第一个键；坏形由
  调用方按损坏处理。 }
function MetaFormatOf(const AText: string; out AFormat: Integer;
  out AHas: Boolean): Boolean;
var
  P, Q: Integer;
  S: string;
begin
  AFormat := 0;
  AHas := False;
  Result := True;
  P := Pos('"session_format"', AText);
  if P = 0 then
    Exit;
  P := P + Length('"session_format"');
  while (P <= Length(AText)) and (AText[P] <> ':') do
    Inc(P);
  if P > Length(AText) then
    Exit(False);
  Inc(P);
  while (P <= Length(AText)) and ((AText[P] = ' ') or (AText[P] = #9)) do
    Inc(P);
  Q := P;
  while (Q <= Length(AText)) and (AText[Q] >= '0') and (AText[Q] <= '9') do
    Inc(Q);
  if Q = P then
    Exit(False);
  S := Copy(AText, P, Q - P);
  AFormat := Integer(StrToIntDef(S, -1));
  AHas := AFormat >= 0;
  Result := AFormat >= 0;
end;

function CliSessionImport(const ARest: array of string;
  const Fmt: string): Integer;
var
  I: Integer;
  From, Path, SessId, Title, Text, Err: string;
  Home, Root, NewId: string;
  N: Integer;
begin
  From := '';
  Path := '';
  SessId := '';
  Title := '';
  I := 0;
  while I <= High(ARest) do
  begin
    if (ARest[I] = '--from') or (ARest[I] = '--session') or
      (ARest[I] = '--title') then
    begin
      if I >= High(ARest) then
      begin
        WriteLn(StdErr, 'error: session import ', ARest[I], ' requires a value');
        Exit(1);
      end;
      Inc(I);
      if ARest[I - 1] = '--from' then
        From := ARest[I]
      else if ARest[I - 1] = '--session' then
        SessId := ARest[I]
      else
        Title := ARest[I];
    end
    else if (Length(ARest[I]) > 0) and (ARest[I][1] = '-') then
    begin
      WriteLn(StdErr, 'error: session import unknown option: ', ARest[I]);
      Exit(1);
    end
    else if Path = '' then
      Path := ARest[I]
    else
    begin
      WriteLn(StdErr, 'error: session import takes one transcript file');
      Exit(1);
    end;
    Inc(I);
  end;
  if (Fmt <> 'plain') and (Fmt <> 'json') then
  begin
    WriteLn(StdErr, 'error: session import only supports --format plain|json');
    Exit(1);
  end;
  if From = '' then
  begin
    WriteLn(StdErr, 'error: session import requires --from codex|opencode|grok|jsonl');
    Exit(1);
  end;
  if not ImportFormatSupported(From) then
  begin
    WriteLn(StdErr, 'error: session import unsupported format: ', From,
      ' (known: codex, opencode, grok, jsonl)');
    Exit(1);
  end;
  if Path = '' then
  begin
    WriteLn(StdErr, 'error: session import requires a transcript file');
    Exit(1);
  end;
  if not FileExists(Path) then
  begin
    WriteLn(StdErr, 'error: session import: file not found: ', Path);
    Exit(1);
  end;
  try
    Text := ReadFileText(Path);
  except
    on E: Exception do
    begin
      WriteLn(StdErr, 'error: session import: read: ', E.Message);
      Exit(2);
    end;
  end;
  Home := Code888Home;
  Root := GetCwd;
  case ImportTranscript(Home, Root, SessId, Title, From, Text, NewId, N, Err) of
    ioOk: ;
    ioParse:
      begin
        WriteLn(StdErr, 'error: session import: ', Err);
        Exit(1);
      end;
    ioBadId:
      begin
        WriteLn(StdErr, 'error: session import: ', Err);
        Exit(1);
      end;
    ioStore:
      begin
        WriteLn(StdErr, 'error: session import: store: ', Err);
        Exit(2);
      end;
  end;
  if Fmt = 'json' then
    WriteLn('{"status":"imported","sessionId":"', NewId, '","turns":', N,
      ',"source":"', From, '"}')
  else
    WriteLn('imported ', NewId, ' turns=', N, ' (from ', From, ')');
  Result := 0;
end;

function CliSessionMigrate(const ARest: array of string;
  const Fmt: string): Integer;
var
  SessId, Home, WKey, Dir, MetaPath, Text: string;
  I, V: Integer;
  HasFmt, WriteMode, DrySeen: Boolean;
  S: TSession;
begin
  SessId := '';
  WriteMode := False;
  DrySeen := False;
  I := 0;
  while I <= High(ARest) do
  begin
    if (ARest[I] = '--session') or (ARest[I] = '-s') then
    begin
      if I >= High(ARest) then
      begin
        WriteLn(StdErr, 'error: session migrate --session requires a value');
        Exit(1);
      end;
      Inc(I);
      if SessId <> '' then
      begin
        WriteLn(StdErr, 'error: session migrate duplicate --session');
        Exit(1);
      end;
      SessId := ARest[I];
    end
    else if ARest[I] = '--write' then
      WriteMode := True
    else if ARest[I] = '--dry-run' then
      DrySeen := True
    else
    begin
      WriteLn(StdErr, 'error: session migrate unknown option: ' + ARest[I]);
      Exit(1);
    end;
    Inc(I);
  end;
  if SessId = '' then
  begin
    WriteLn(StdErr, 'error: session migrate requires --session <id>');
    Exit(1);
  end;
  if WriteMode and DrySeen then
  begin
    WriteLn(StdErr, 'error: session migrate --write and --dry-run are mutually exclusive');
    Exit(1);
  end;
  if (Fmt <> 'plain') and (Fmt <> 'json') then
  begin
    WriteLn(StdErr, 'error: session migrate only supports --format plain|json');
    Exit(1);
  end;
  Home := Code888Home;
  WKey := EncodeWorkspaceKey(GetCwd);
  Dir := SessionPersistPath(Home, WKey, SessId);
  if not DirectoryExists(Dir) then
  begin
    try
      S := LoadSessionById(Home, SessId);
      try
        WKey := S.WorkspaceKey;
        Dir := S.PersistDir;
      finally
        S.Free;
      end;
    except
      on E: ESessionNotFound do
      begin
        WriteLn(StdErr, 'error: session migrate: session not found: ', SessId);
        Exit(1);
      end;
      on E: ESessionError do
      begin
        WriteLn(StdErr, 'error: session migrate: session unreadable: ', SessId);
        Exit(2);
      end;
    end;
  end;
  MetaPath := PathJoin2(Dir, 'meta.json');
  if not Exists(MetaPath) then
  begin
    WriteLn(StdErr, 'error: session migrate: meta missing: ', MetaPath);
    Exit(2);
  end;
  try
    Text := ReadFileText(MetaPath);
  except
    on E: Exception do
    begin
      WriteLn(StdErr, 'error: session migrate: read: ', E.Message);
      Exit(2);
    end;
  end;
  if not MetaFormatOf(Text, V, HasFmt) then
  begin
    WriteLn(StdErr, 'error: session migrate: meta session_format malformed');
    Exit(2);
  end;
  if HasFmt and (V > 1) then
  begin
    WriteLn(StdErr, 'error: session migrate: unsupported session_format ', V,
      ' (this build reads <= 1)');
    Exit(2);
  end;
  if HasFmt then
  begin
    if Fmt = 'json' then
      WriteLn('{"status":"current","sessionId":"' + SessId +
        '","sessionFormat":', V, '}')
    else
      WriteLn('session ', SessId, ': up to date (session_format=', V, ')');
    Exit(0);
  end;
  if not WriteMode then
  begin
    if Fmt = 'json' then
      WriteLn('{"status":"would-migrate","sessionId":"' + SessId +
        '","sessionFormat":1}')
    else
      WriteLn('session ', SessId, ': would add session_format=1 (run with --write)');
    Exit(0);
  end;
  try
    S := LoadSessionById(Home, SessId);
    try
      S.EnablePersist(Home, S.WorkspaceKey);
      S.FlushPersist;
    finally
      S.Free;
    end;
  except
    on E: Exception do
    begin
      WriteLn(StdErr, 'error: session migrate: ', E.Message);
      Exit(2);
    end;
  end;
  Text := ReadFileText(MetaPath);
  if not MetaFormatOf(Text, V, HasFmt) or (not HasFmt) or (V <> 1) then
  begin
    WriteLn(StdErr, 'error: session migrate: post-check failed');
    Exit(2);
  end;
  if Fmt = 'json' then
    WriteLn('{"status":"migrated","sessionId":"' + SessId +
      '","sessionFormat":1}')
  else
    WriteLn('session ', SessId, ': migrated -> session_format=1');
  Result := 0;
end;

function IntegrityRepairJson(const R: TIntegrityReport;
  const AApply, AOk: Boolean; const AActions: TIntegrityRepairActionArray;
  const AErr: string): string;
var
  B: IJsonBuilder;
  I: Integer;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  { R921：ok 由调用方单一 RepairOk 传入（与退出码同源），不再按
    AErr='' 自算——那会让「apply 成功但复跑体检不 ok」信封谎报成功。 }
  B.Key('ok'); B.Bool(AOk);
  B.Key('session'); B.Str(R.SessionId);
  B.Key('applied'); B.Bool(AApply);
  if AErr <> '' then
  begin
    B.Key('error'); B.Str(AErr);
  end;
  B.Key('actions');
  B.BeginArray;
  for I := 0 to High(AActions) do
  begin
    B.BeginObject;
    B.Key('face'); B.Str(AActions[I].Face);
    B.Key('code'); B.Str(AActions[I].Code);
    B.Key('applied'); B.Bool(AActions[I].Applied);
    B.Key('detail'); B.Str(AActions[I].Detail);
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

procedure PrintRepairPlain(const AApply: Boolean;
  const AActions: TIntegrityRepairActionArray; const AErr: string);
var
  I: Integer;
begin
  if AErr <> '' then
  begin
    WriteLn(StdErr, 'error: session verify: repair refused: ', AErr);
    Exit;
  end;
  if Length(AActions) = 0 then
  begin
    WriteLn('no safe repairs available');
    Exit;
  end;
  for I := 0 to High(AActions) do
    WriteLn('repair ', AActions[I].Face, ' ', AActions[I].Code,
      ' applied=', AActions[I].Applied, ': ', AActions[I].Detail);
  if not AApply then
    WriteLn('dry-run only (use --apply to write, backups are created first)');
end;

function ParseDeleteArgs(const ARest: array of string; out AId: string;
  out AYes: Boolean; out AErr: string): Boolean;
var
  I: Integer;
  SeenId: Boolean;
begin
  Result := False;
  AId := '';
  AYes := False;
  AErr := '';
  SeenId := False;
  for I := 0 to High(ARest) do
  begin
    if ARest[I] = '--yes' then
    begin
      if AYes then
      begin
        AErr := 'duplicate --yes';
        Exit;
      end;
      AYes := True;
    end
    else if (ARest[I] = '') or (ARest[I][1] = '-') then
    begin
      AErr := 'unknown option: ' + ARest[I];
      Exit;
    end
    else if not SeenId then
    begin
      AId := ARest[I];
      SeenId := True;
    end
    else
    begin
      AErr := 'session delete accepts one id';
      Exit;
    end;
  end;
  if not SeenId then
  begin
    AErr := 'session delete requires <id>';
    Exit;
  end;
  Result := True;
end;

{ 0.3.0：`session fork <id> [--title <t>] [--message <msg-id>]`。
  TUI 早已能在消息节点上 fork（session.nodemodal 经 ForkSessionEx），CLI 一直
  没有入口——同一能力一键可用、一命令不可用。此入口补齐：
    · 省略 --message：从会话末尾 fork（完整副本另起一支）；
    · 指定 --message：从该消息处分叉（等价 TUI 的节点 fork）；
    · --title 省略时由 ForkSessionEx 生成默认标题（"<原标题> (fork)"）。
  输出新会话 id（供 -r 直接接续）；跨 workspace 按 id 查找（与 delete 同口径）。
  退出码：0 成功；1 用法/找不到源会话；2 运行时失败。 }
function CliSessionFork(const ARest: array of string): Integer;
var
  Id, Title, MsgId, Home, W, NewId: string;
  WKeys: TStringArray;
  I, Rc: Integer;
  Src: TSession;
  Forked: TSession;
begin
  Id := '';
  Title := '';
  MsgId := '';
  I := 0;
  while I <= High(ARest) do
  begin
    if ARest[I] = '--title' then
    begin
      Inc(I);
      if I > High(ARest) then
      begin
        WriteLn(StdErr, 'error: session fork: --title needs a value');
        Exit(1);
      end;
      Title := ARest[I];
    end
    else if ARest[I] = '--message' then
    begin
      Inc(I);
      if I > High(ARest) then
      begin
        WriteLn(StdErr, 'error: session fork: --message needs a value');
        Exit(1);
      end;
      MsgId := ARest[I];
    end
    else if (Length(ARest[I]) > 0) and (ARest[I][1] = '-') then
    begin
      WriteLn(StdErr, 'error: session fork: unknown option: ', ARest[I]);
      Exit(1);
    end
    else if Id = '' then
      Id := ARest[I]
    else
    begin
      WriteLn(StdErr, 'error: session fork accepts one session id');
      Exit(1);
    end;
    Inc(I);
  end;
  if Id = '' then
  begin
    WriteLn(StdErr, 'error: session fork: missing session id');
    Exit(1);
  end;
  if not IsValidSessionId(Id) then
  begin
    WriteLn(StdErr, 'error: session fork: invalid session id: ', Id);
    Exit(1);
  end;
  Home := Code888Home;
  WKeys := FindSessionWorkspaces(Home, Id);
  if Length(WKeys) = 0 then
  begin
    WriteLn(StdErr, CliSessionNotFoundText(Id));
    Exit(1);
  end;
  { 跨 workspace 重名时按第一个可打开的源会话分叉（与 delete 的遍历口径同形）。 }
  Rc := 2;
  for I := 0 to High(WKeys) do
  begin
    W := WKeys[I];
    Src := nil;
    Forked := nil;
    try
      try
        Src := LoadSession(Home, W, Id);
      except
        on E: ESessionError do
        begin
          Continue;
        end;
      end;
      { ForkSessionEx 的 AMessageId 是分支点，必填：省略 --message 时取末条
        消息 id（= 整会另起一支）。空会话没有消息可分支，直接报用法错。 }
      if MsgId = '' then
      begin
        if Src.MessageCount <= 0 then
        begin
          WriteLn(StdErr, 'error: session fork: ', Id,
            ' has no messages to fork from');
          Exit(1);
        end;
        MsgId := Src.GetMessage(Src.MessageCount - 1).Id;
      end;
      Forked := ForkSessionEx(Home, Id, MsgId, Title);
      if Forked = nil then
      begin
        WriteLn(StdErr, 'error: session fork failed: ', Id);
        Continue;
      end;
      NewId := Forked.Id;
      WriteLn('forked ', Id, ' -> ', NewId);
      if Title <> '' then
        WriteLn('title: ', Title);
      { Exit 不会保留 Result——返回码必须显式写 Result（裸 Exit 会交出未定义值，
        实测 rc=255）。 }
      Result := 0;
      Exit;
    except
      on E: Exception do
      begin
        WriteLn(StdErr, 'error: session fork: ', E.Message);
        Continue;
      end;
    end;
  end;
  Result := Rc;
end;

function CliSessionDelete(const ARest: array of string): Integer;
var
  Id, Home, W: string;
  WKeys: TStringArray;
  I, Rc: Integer;
  Yes, Ok: Boolean;
  Err: string;
  Bytes: Int64;
begin
  if not ParseDeleteArgs(ARest, Id, Yes, Err) then
  begin
    WriteLn(StdErr, 'error: session delete: ', Err);
    Exit(1);
  end;
  if not IsValidSessionId(Id) then
  begin
    WriteLn(StdErr, 'error: session delete: invalid session id: ', Id);
    Exit(1);
  end;
  if not Yes then
  begin
    WriteLn(StdErr, 'error: session delete requires --yes (destructive)');
    Exit(1);
  end;
  Home := Code888Home;
  WKeys := FindSessionWorkspaces(Home, Id);
  if Length(WKeys) = 0 then
  begin
    WriteLn(StdErr, CliSessionNotFoundText(Id));
    Exit(1);
  end;
  Rc := 0;
  for I := 0 to High(WKeys) do
  begin
    W := WKeys[I];
    if SessionIsActive(Home, W, Id) then
    begin
      AppendSessionGcAudit(Home, 'delete', W, Id, 0, 'active', False);
      WriteLn(StdErr, 'error: session is active: ', Id);
      Rc := 2;
      Continue;
    end;
    Bytes := SessionBytesAt(Home, W, Id);
    Ok := DeleteSession(Home, W, Id);
    AppendSessionGcAudit(Home, 'delete', W, Id, Bytes, 'explicit', Ok);
    if Ok then
      WriteLn('deleted ', Id, ' (', Bytes, ' bytes)')
    else
    begin
      WriteLn(StdErr, 'error: session delete failed: ', Id);
      Rc := 2;
    end;
  end;
  Result := Rc;
end;

function ParseGcArgs(const ARest: array of string; out ADryRun, AYes: Boolean;
  out APolicy: TGcPolicy; out AErr: string): Boolean;
var
  I: Integer;
  V: Int64;
begin
  Result := False;
  ADryRun := False;
  AYes := False;
  APolicy.OlderThanSec := 0;
  APolicy.MaxBytes := 0;
  AErr := '';
  I := 0;
  while I <= High(ARest) do
  begin
    if ARest[I] = '--dry-run' then
    begin
      if ADryRun then
      begin
        AErr := 'duplicate --dry-run';
        Exit;
      end;
      ADryRun := True;
      Inc(I);
    end
    else if ARest[I] = '--yes' then
    begin
      if AYes then
      begin
        AErr := 'duplicate --yes';
        Exit;
      end;
      AYes := True;
      Inc(I);
    end
    else if ARest[I] = '--older-than' then
    begin
      if APolicy.OlderThanSec > 0 then
      begin
        AErr := 'duplicate --older-than';
        Exit;
      end;
      if (I + 1 > High(ARest)) or (ARest[I + 1] = '') then
      begin
        AErr := '--older-than requires a value';
        Exit;
      end;
      if not ParseGcDurationSec(ARest[I + 1], V) then
      begin
        { 单位必须列全：用户无从猜测支持哪些（实测 100y 被拒时只给了三个示例）。
          正值 + 单位 s/m/h/d/w；0 与其它单位仍拒（0 会让「删光」变成默认）。 }
        AErr := 'invalid --older-than (positive number + s/m/h/d/w, e.g. 7d)';
        Exit;
      end;
      APolicy.OlderThanSec := V;
      Inc(I, 2);
    end
    else if ARest[I] = '--max-size' then
    begin
      if APolicy.MaxBytes > 0 then
      begin
        AErr := 'duplicate --max-size';
        Exit;
      end;
      if (I + 1 > High(ARest)) or (ARest[I + 1] = '') then
      begin
        AErr := '--max-size requires a value';
        Exit;
      end;
      if not ParseGcSizeBytes(ARest[I + 1], V) then
      begin
        AErr := 'invalid --max-size (use e.g. 1g/512m/1048576)';
        Exit;
      end;
      APolicy.MaxBytes := V;
      Inc(I, 2);
    end
    else
    begin
      AErr := 'unknown option: ' + ARest[I];
      Exit;
    end;
  end;
  if (APolicy.OlderThanSec <= 0) and (APolicy.MaxBytes <= 0) then
  begin
    AErr := 'requires --older-than and/or --max-size';
    Exit;
  end;
  Result := True;
end;

function CliSessionGc(const ARest: array of string): Integer;
var
  DryRun, Yes, Ok, OverCap: Boolean;
  Policy: TGcPolicy;
  Err: string;
  Home: string;
  Cands: TGcCandidateArray;
  Plan: TGcPlan;
  Deleted, WouldDelete: Integer;
  Bytes: Int64;
  Errors: TStringArray;
  I: Integer;
begin
  if not ParseGcArgs(ARest, DryRun, Yes, Policy, Err) then
  begin
    WriteLn(StdErr, 'error: session gc: ', Err);
    Exit(1);
  end;
  if (not DryRun) and (not Yes) then
  begin
    WriteLn(StdErr, 'error: session gc requires --yes (destructive; use --dry-run to preview)');
    Exit(1);
  end;
  Home := Code888Home;
  if not CollectGcCandidates(Home, Cands) then
  begin
    WriteLn(StdErr, 'error: session gc: cannot scan sessions');
    Exit(2);
  end;
  Plan := PlanSessionGc(Cands, Policy, UnixNowMs);
  OverCap := Plan.OverCap;
  if DryRun then
  begin
    for I := 0 to High(Plan.Items) do
      WriteLn('would delete ', Plan.Items[I].Id, ' (', Plan.Items[I].Bytes,
        ' bytes, ', Plan.Items[I].Reason, ')');
    WriteLn('dry-run: delete=', Length(Plan.Items), ' keep=', Plan.Kept,
      ' total=', Plan.TotalBytes, ' remaining=', Plan.RemainingBytes);
    if OverCap then
      WriteLn('warning: target not reachable without deleting active/unknown-age sessions');
    Exit(0);
  end;
  Ok := ExecuteSessionGc(Home, Plan, False, Deleted, WouldDelete, Bytes, Errors);
  WriteLn('gc: deleted=', Deleted, ' bytes=', Bytes, ' keep=', Plan.Kept,
    ' remaining=', Plan.RemainingBytes);
  if OverCap then
    WriteLn(StdErr, 'warning: target not reachable without deleting active/unknown-age sessions');
  if not Ok then
  begin
    for I := 0 to High(Errors) do
      WriteLn(StdErr, 'error: session gc: ', Errors[I]);
    Exit(2);
  end;
  Result := 0;
end;

end.
