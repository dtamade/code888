unit code888.cli.worktreeops;
{**
 * CLI worktree 命令单源：list/create/remove/apply 分发执行。
 * lifecycle 短周期持有、分支内 Free；未知 id fail-closed；资源路径完整。
 *}

{$I nextpas.core.settings.inc}

interface

function CliWorktreeList(const ARest: array of string): Integer;
function CliWorktreeCreate(const ARest: array of string): Integer;
function CliWorktreeRemove(const ARest: array of string): Integer;
function CliWorktreeApply(const ARest: array of string): Integer;

implementation

uses
  code888.workspace.core,
  code888.workspace.worktree,
  code888.workspace.worktree.store,
  code888.cli.format,
  code888.cli.parse,
  code888.cli.support;

function CliWorktreeList(const ARest: array of string): Integer;
var
  WtLC: TWorktreeLifecycle;
  WtEntries: TWorktreeEntryArray;
begin
  if not RequireWorktreeLifecycle(WtLC) then
    Exit(1);
  try
    WtEntries := WtLC.ListWorktrees;
    WriteLn(WorktreeEntriesToPlain(WtEntries));
  finally
    WtLC.Free;
  end;
  Exit(0);
end;

function CliWorktreeCreate(const ARest: array of string): Integer;
var
  WtLC: TWorktreeLifecycle;
  WtFailed: TWorktreeOpFailed;
  WtName, WtRef, WtMat, WtId, WtPath, WtBase: string;
  WI: Integer;
  WtRefSeen, WtMatSeen: Boolean;
begin
  WtName := '';
  WtRef := '';
  WtMat := 'auto';
  WtRefSeen := False;
  WtMatSeen := False;
  WI := 0;
  while WI < Length(ARest) do
  begin
    if ARest[WI] = '--ref' then
    begin
      if RejectIfDuplicate(WtRefSeen, 'worktree create duplicate --ref') then
        Exit(1);
      if WI + 1 >= Length(ARest) then
      begin
        WriteLn(StdErr, 'error: worktree create --ref requires a value');
        Exit(1);
      end;
      Inc(WI);
      if ARest[WI] = '' then
      begin
        WriteLn(StdErr, 'error: worktree create --ref requires a non-empty value');
        Exit(1);
      end;
      WtRef := ARest[WI];
      WtRefSeen := True;
    end
    else if ARest[WI] = '--materializer' then
    begin
      if RejectIfDuplicate(WtMatSeen, 'worktree create duplicate --materializer') then
        Exit(1);
      if WI + 1 >= Length(ARest) then
      begin
        WriteLn(StdErr, 'error: worktree create --materializer requires a value (linked|copy|cow|auto)');
        Exit(1);
      end;
      Inc(WI);
      if ARest[WI] = '' then
      begin
        WriteLn(StdErr, 'error: worktree create --materializer requires a non-empty value (linked|copy|cow|auto)');
        Exit(1);
      end;
      if not ParseWorktreeMaterializer(ARest[WI], WtMat) then
      begin
        WriteLn(StdErr, 'error: worktree create --materializer must be linked|copy|cow|auto');
        Exit(1);
      end;
      WtMatSeen := True;
    end
    else if (Length(ARest[WI]) >= 2) and (Copy(ARest[WI], 1, 2) = '--') then
    begin
      WriteLn(StdErr, 'error: worktree create unknown option: ' + ARest[WI]);
      Exit(1);
    end
    else
    begin
      if WtName <> '' then
      begin
        WriteLn(StdErr, 'error: worktree create takes a single name');
        Exit(1);
      end;
      WtName := ARest[WI];
    end;
    Inc(WI);
  end;
  if WtName = '' then
  begin
    WriteLn(StdErr, 'error: worktree create requires a name');
    Exit(1);
  end;
  if not RequireWorktreeLifecycle(WtLC) then
    Exit(1);
  try
    if WtLC.CreateWorktree(WtName, WtRef, WtMat, WtId, WtPath, WtBase,
      WtFailed) then
    begin
      WriteLn('created ', WtId, ' ', WtPath);
      Exit(0);
    end;
    WriteLn(StdErr, 'error: worktree create: ', WtFailed.Format);
    Exit(2);
  finally
    WtLC.Free;
  end;
end;

function CliWorktreeRemove(const ARest: array of string): Integer;
var
  WtLC: TWorktreeLifecycle;
  WtEntry: TWorktreeEntry;
  WtFailed: TWorktreeOpFailed;
  WtName: string;
begin
  if Length(ARest) <> 1 then
  begin
    WriteLn(StdErr, 'error: worktree remove requires a worktree id');
    Exit(1);
  end;
  WtName := ARest[0];
  if not RequireWorktreeLifecycle(WtLC) then
    Exit(1);
  try
    if not WtLC.FindWorktree(WtName, WtEntry) then
    begin
      WriteLn(StdErr, 'error: unknown worktree id: ', WtName);
      Exit(1);
    end;
    if WtLC.RemoveWorktree(WtName, WtFailed) then
    begin
      WriteLn('removed ', WtName);
      Exit(0);
    end;
    WriteLn(StdErr, 'error: worktree remove: ', WtFailed.Format);
    Exit(2);
  finally
    WtLC.Free;
  end;
end;

function CliWorktreeApply(const ARest: array of string): Integer;
var
  WtLC: TWorktreeLifecycle;
  WtEntry: TWorktreeEntry;
  WtFailed: TWorktreeOpFailed;
  WtName: string;
  WtMode: TApplyMode;
  WtModeSeen: Boolean;
  WI: Integer;
begin
  WtName := '';
  WtMode := amCommits;
  WtModeSeen := False;
  WI := 0;
  while WI < Length(ARest) do
  begin
    if ARest[WI] = '--mode' then
    begin
      if RejectIfDuplicate(WtModeSeen, 'worktree apply duplicate --mode') then
        Exit(1);
      if WI + 1 >= Length(ARest) then
      begin
        WriteLn(StdErr, 'error: worktree apply --mode requires a value (commits|patch|dirty|three_way)');
        Exit(1);
      end;
      Inc(WI);
      if ARest[WI] = '' then
      begin
        WriteLn(StdErr, 'error: worktree apply --mode requires a non-empty value (commits|patch|dirty|three_way)');
        Exit(1);
      end;
      if not ParseWorktreeApplyMode(ARest[WI], WtMode) then
      begin
        WriteLn(StdErr, 'error: worktree apply --mode must be commits|patch|dirty|three_way');
        Exit(1);
      end;
      WtModeSeen := True;
    end
    else if (Length(ARest[WI]) >= 2) and (Copy(ARest[WI], 1, 2) = '--') then
    begin
      WriteLn(StdErr, 'error: worktree apply unknown option: ' + ARest[WI]);
      Exit(1);
    end
    else
    begin
      if WtName <> '' then
      begin
        WriteLn(StdErr, 'error: worktree apply takes a single id');
        Exit(1);
      end;
      WtName := ARest[WI];
    end;
    Inc(WI);
  end;
  if WtName = '' then
  begin
    WriteLn(StdErr, 'error: worktree apply requires a worktree id');
    Exit(1);
  end;
  if not RequireWorktreeLifecycle(WtLC) then
    Exit(1);
  try
    if not WtLC.FindWorktree(WtName, WtEntry) then
    begin
      WriteLn(StdErr, 'error: unknown worktree id: ', WtName);
      Exit(1);
    end;
    if not WtLC.BindWorktree(WtName, WtFailed) then
    begin
      WriteLn(StdErr, 'error: worktree apply: ', WtFailed.Format);
      Exit(2);
    end;
    if WtLC.Apply(WtMode, WtFailed) then
    begin
      WriteLn('applied ', WtName, ' ', ApplyModeToStr(WtMode));
      Exit(0);
    end;
    WriteLn(StdErr, 'error: worktree apply: ', WtFailed.Format);
    Exit(2);
  finally
    WtLC.Free;
  end;
end;

end.
