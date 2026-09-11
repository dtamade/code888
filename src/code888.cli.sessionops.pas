unit code888.cli.sessionops;
{**
 * CLI 会话/运维命令单源：resume/continue/session-id/session-list/doctor/completion。
 * 只读会话 store + 诊断装配；落盘只经 session 门面；资源 try-finally 完整。
 *}

{$I nextpas.core.settings.inc}

interface

function CliResume(const SessId: string): Integer;
function CliContinue: Integer;
function CliSessionId(const SessId: string): Integer;
function CliSessionList(const Fmt: string): Integer;
function CliDoctor(const Fmt: string): Integer;
function CliCompletion(const ARest: array of string): Integer;

implementation

uses
  nextpas.core.exception,
  nextpas.core.fs,
  code888.session,
  code888.cli.types,
  code888.cli.format,
  code888.cli.support;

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
begin
  Home := Code888Home;
  WKey := EncodeWorkspaceKey(GetCwd);
  List := ListSessions(Home, WKey);
  if Fmt = 'json' then
    WriteLn('{"items":', SessionMetaToJSON(List), '}')
  else
    WriteLn(SessionMetaToPlain(List));
  Exit(0);
end;

function CliDoctor(const Fmt: string): Integer;
var
  Diag: TDiagItemArray;
  DCount, DIdx, Drc: Integer;
  DKey: string;
begin
  Diag := BuildDoctorDiag(ParamStr(0), Code888Home, GetCwd);
  DCount := System.Length(Diag);
  if Fmt = 'json' then
  begin
    Write('{"items":[');
    for DIdx := 0 to DCount - 1 do
    begin
      if DIdx > 0 then
        Write(',');
      if Diag[DIdx].Ok then
        DKey := 'true'
      else
        DKey := 'false';
      if Diag[DIdx].Severe then
        Write('{"name":"', Diag[DIdx].Name, '","ok":', DKey,
          ',"severe":true,"detail":"', Diag[DIdx].Detail, '"}')
      else
        Write('{"name":"', Diag[DIdx].Name, '","ok":', DKey,
          ',"severe":false,"detail":"', Diag[DIdx].Detail, '"}');
    end;
    WriteLn(']}');
  end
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

end.
