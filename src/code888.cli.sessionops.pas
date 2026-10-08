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
{ Wave 4 刀 18：脱敏导出（ARest 旗标 + AShareCfg=配置 share 串，可空；
  脱敏默认开；--share-link 走三态门；--out 落盘否则 stdout） }
function CliExport(const ARest: array of string;
  const AShareCfg: string): Integer;
function CliDoctor(const Fmt: string; ACfg: TConfig = nil): Integer;
function CliCompletion(const ARest: array of string): Integer;
{ P2（surpass-final §5 刀 1）：permission rules 输出面（D33 审计导出行协议；
  M11 --allow/--deny 经 AAllowCls/ADenyCls 优先；零会话依赖，恒退出 0） }
function CliPermissionRules(const AAllowCls, ADenyCls: TPClassSet;
  const AProfile: TPermissionProfile; ACfg: TConfig): Integer;

implementation

uses
  nextpas.core.exception,
  nextpas.core.fs,
  code888.cli.parse,
  code888.session,
  code888.session.export,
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
  if Pos('refused', AErr) > 0 then
    Exit(3);
  if Pos('not found', AErr) > 0 then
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
      WriteLn(StdErr, 'error: session not found: ', SessId);
      Exit(1);
    end;
    on E: ESessionCorrupt do
    begin
      WriteLn(StdErr, 'error: session corrupt: ', E.Message);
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
      WriteLn(StdErr, 'error: session not found: ', Recent);
      Exit(1);
    end;
    on E: ESessionCorrupt do
    begin
      WriteLn(StdErr, 'error: session corrupt: ', E.Message);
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
      WriteLn(StdErr, 'error: session corrupt: ', E.Message);
      Exit(2);
    end;
    on E: ESessionError do
    begin
      WriteLn(StdErr, 'error: session: ', E.Message);
      Exit(1);
    end;
    on E: Exception do
    begin
      WriteLn(StdErr, 'error: session: ', E.Message);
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

function CliDoctor(const Fmt: string; ACfg: TConfig = nil): Integer;
var
  Diag: TDiagItemArray;
  DCount, DIdx, Drc: Integer;
begin
  Diag := BuildDoctorDiag(ParamStr(0), Code888Home, GetCwd, ACfg);
  DCount := System.Length(Diag);
  if Fmt = 'json' then
    WriteLn(DoctorDiagToJSON(Diag))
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
    Sess := LoadSessionById(Code888Home, SessId);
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

end.
