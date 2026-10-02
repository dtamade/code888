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
function CliSessionList(const Fmt: string): Integer;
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

function CliSessionList(const Fmt: string): Integer;
var
  Home, WKey: string;
  List: TSessionMetaArray;
  { L2：RPC 优先、本地兜底（daemon 缺席/不可达 → 本地直读；连上后硬错不回退）。
    daemon 列表口径（S16 既有）：本连接内存活会话（superset 行），非工作区
    磁盘全集——跨连接新连列表可为空（L3 双端闭环题，不在本刀改 daemon）。 }
  Sock, Tok, Txt, Err: string;
  Res: TUdsRpcResult;
  Rendered: Boolean;
begin
  Home := Code888Home;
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

{ P2（surpass-final §5 刀 1）：permission rules 输出面实现 }
function CliPermissionRules(const AAllowCls, ADenyCls: TPClassSet;
  const AProfile: TPermissionProfile; ACfg: TConfig): Integer;
begin
  Write(ExportPermRules(BuildAnalyzePermissionContext(AAllowCls, ADenyCls,
    AProfile, ACfg)));
  Result := 0;
end;

end.
