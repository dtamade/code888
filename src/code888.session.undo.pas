unit code888.session.undo;

{**
 * R189：撤销**最后一个用户 turn**的文件改动（只回文件，不改消息轨）。
 *
 * 数据源是会话事件里工具结果的 `file_changes`（WriteFile/Edit/Patch 已发布
 * 的旧文/新文），因此不依赖 checkpoint 是否开启。逆序回放：
 *   create → 删除；update/delete → 写回 OldText。
 *
 * 安全：
 *   - `Truncated` / update/delete 缺 OldText → 整体拒绝（不做半截恢复）；
 *   - 路径必须落在会话根内，目标本身是 symlink → 拒绝（不跟链误删）；
 *   - 当前内容 != 记录的新文 → 冲突拒绝；`--force` 才覆盖；
 *   - 已经等于旧文/已不存在 → 跳过（幂等）；
 *   - 写回走 temp + rename，失败不截断目标。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.session;

type
  TUndoOutcome = record
    Files: Integer;
    Removed: Integer;
    Restored: Integer;
    Skipped: Integer;
  end;

function UndoLastTurnFiles(const Sess: TSession; const ARoot: string;
  AForce, AApply: Boolean; out AOutcome: TUndoOutcome;
  out AErr: string): Boolean;

implementation

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.time,
  nextpas.core.text.conv,
  code888.protocol.types,
  code888.protocol.filechanges;

type
  TUndoKind = (ukRemove, ukWrite, ukSkip);
  TUndoItem = record
    Full: string;
    Kind: TUndoKind;
    OldText: string;
  end;

function RealNearest(const APath: string): string;
var
  P: string;
begin
  Result := '';
  P := PathNormalize(APath);
  while (P <> '') and not Exists(P) do
    P := PathDir(P);
  if P = '' then
    Exit;
  Result := PathRealPath(P);
  if Result = '' then
    Result := P;
end;

function SafeUndoPath(const ARoot, ADisplay: string;
  out AFull, AErr: string): Boolean;
var
  Root, P, RealRoot, RealDir: string;
begin
  Result := False;
  AFull := '';
  AErr := '';
  Root := PathNormalize(ARoot);
  if Root = '' then
  begin
    AErr := 'session root is empty';
    Exit;
  end;
  if ADisplay = '' then
  begin
    AErr := 'file change has empty path';
    Exit;
  end;
  if PathIsAbsolute(ADisplay) then
    P := PathNormalize(ADisplay)
  else
    P := PathNormalize(PathJoinN([Root, ADisplay]));
  if not PathWithinRoot(Root, P) then
  begin
    AErr := 'refuse to restore outside session root: ' + ADisplay;
    Exit;
  end;
  if IsSymlink(P) then
  begin
    AErr := 'refuse to restore through symlink: ' + ADisplay;
    Exit;
  end;
  RealRoot := RealNearest(Root);
  RealDir := RealNearest(PathDir(P));
  if (RealRoot = '') or (RealDir = '') or
    (not PathWithinRoot(RealRoot, RealDir)) then
  begin
    AErr := 'refuse to restore outside real root: ' + ADisplay;
    Exit;
  end;
  AFull := P;
  Result := True;
end;

function ReadCurrent(const APath: string; out AText: string;
  out AExists: Boolean): Boolean;
begin
  AText := '';
  AExists := Exists(APath);
  if not AExists then
    Exit(True);
  try
    AText := ReadFileText(APath);
    Result := True;
  except
    on E: Exception do
      Result := False;
    on E: TObject do
      Result := False;
  end;
end;

function WriteAtomicText(const APath, AText: string; out AErr: string): Boolean;
var
  Tmp: string;
  Perm: TFilePermission;
begin
  Result := False;
  AErr := '';
  try
    MkdirAll(PathDir(APath), PermDirDefault);
    Perm := PermDefault;
    if Exists(APath) then
      Perm := Stat(APath).Permission;
    Tmp := APath + '.c888-undo-' + IntToStr(GetTickCount64);
    try
      WriteFileText(Tmp, AText, Perm);
      Rename(Tmp, APath);
      Tmp := '';
    finally
      if Tmp <> '' then
        try
          Remove(Tmp);
        except
        end;
    end;
    Result := True;
  except
    on E: Exception do
      AErr := E.Message;
    on E: TObject do
      AErr := 'restore write failed';
  end;
end;

function UndoLastTurnFiles(const Sess: TSession; const ARoot: string;
  AForce, AApply: Boolean; out AOutcome: TUndoOutcome;
  out AErr: string): Boolean;
var
  Items: array of TUndoItem;
  Ch: TFileChanges;
  Msg: TMessage;
  Part: TPart;
  LastUser, I, J, K, N: Integer;
  Full, Current, PathErr: string;
  ExistsNow: Boolean;
begin
  Result := False;
  AOutcome := Default(TUndoOutcome);
  AErr := '';
  Items := nil;
  N := 0;
  LastUser := -1;
  for I := 0 to Sess.MessageCount - 1 do
    if Sess.GetMessage(I).Role = mrUser then
      LastUser := I;
  if LastUser < 0 then
  begin
    AErr := 'no user turn in session';
    Exit;
  end;

  { 1) 收集最后 turn 的所有 file_changes（保持顺序）。 }
  for I := LastUser to Sess.MessageCount - 1 do
  begin
    Msg := Sess.GetMessage(I);
    for J := 0 to High(Msg.Parts) do
    begin
      Part := Msg.Parts[J];
      if (Part.Kind <> pkToolResult) or (Part.ToolResult.FileChanges = '') then
        Continue;
      Ch := Default(TFileChanges);
      if not TryFileChangesFromJSON(string(Part.ToolResult.FileChanges),
        Ch, PathErr) then
      begin
        AErr := 'bad file_changes in session: ' + PathErr;
        Exit;
      end;
      for K := 0 to High(Ch.Files) do
      begin
        SetLength(Items, N + 1);
        Items[N] := Default(TUndoItem);
        Items[N].Full := '';
        Items[N].OldText := Ch.Files[K].OldText;
        Items[N].Kind := ukSkip;
        Inc(N);
        if Ch.Files[K].Path = '' then
        begin
          AErr := 'file_changes entry has empty path';
          Exit;
        end;
        if not SafeUndoPath(ARoot, Ch.Files[K].Path, Full, PathErr) then
        begin
          AErr := PathErr;
          Exit;
        end;
        Items[N - 1].Full := Full;
        if Ch.Files[K].Truncated then
        begin
          AErr := 'cannot restore truncated change: ' + Ch.Files[K].Path;
          Exit;
        end;
        if (Ch.Files[K].Action in [fcaUpdate, fcaDelete]) and
          (not Ch.Files[K].OldKnown) then
        begin
          AErr := 'old content unavailable for: ' + Ch.Files[K].Path;
          Exit;
        end;
        if Ch.Files[K].Action = fcaCreate then
        begin
          if not Ch.Files[K].NewKnown then
          begin
            AErr := 'new content unavailable for created file: ' +
              Ch.Files[K].Path;
            Exit;
          end;
          if not ReadCurrent(Full, Current, ExistsNow) then
          begin
            AErr := 'cannot read current content: ' + Ch.Files[K].Path;
            Exit;
          end;
          if not ExistsNow then
            Items[N - 1].Kind := ukSkip
          else if (Current <> Ch.Files[K].NewText) and (not AForce) then
          begin
            AErr := 'conflict: file changed since turn: ' + Ch.Files[K].Path;
            Exit;
          end
          else
            Items[N - 1].Kind := ukRemove;
        end
        else if Ch.Files[K].Action = fcaUpdate then
        begin
          if not ReadCurrent(Full, Current, ExistsNow) then
          begin
            AErr := 'cannot read current content: ' + Ch.Files[K].Path;
            Exit;
          end;
          if ExistsNow and (Current = Ch.Files[K].OldText) then
            Items[N - 1].Kind := ukSkip
          else if (not ExistsNow) and (not AForce) then
          begin
            AErr := 'conflict: file missing since turn: ' + Ch.Files[K].Path;
            Exit;
          end
          else if ExistsNow and Ch.Files[K].NewKnown and
            (Current <> Ch.Files[K].NewText) and (not AForce) then
          begin
            AErr := 'conflict: file changed since turn: ' + Ch.Files[K].Path;
            Exit;
          end
          else
            Items[N - 1].Kind := ukWrite;
        end
        else if Ch.Files[K].Action = fcaDelete then
        begin
          if not ReadCurrent(Full, Current, ExistsNow) then
          begin
            AErr := 'cannot read current content: ' + Ch.Files[K].Path;
            Exit;
          end;
          if (not ExistsNow) or (Current = Ch.Files[K].OldText) then
            Items[N - 1].Kind := ukSkip
          else if not AForce then
          begin
            AErr := 'conflict: deleted file recreated: ' + Ch.Files[K].Path;
            Exit;
          end
          else
            Items[N - 1].Kind := ukWrite;
        end;
      end;
    end;
  end;

  if N = 0 then
  begin
    AErr := 'no file changes in the last turn';
    Exit;
  end;

  { 2) 逆序应用；校验已全部通过，正常不会中途冲突。AApply=False 只出计划。 }
  AOutcome.Files := N;
  for I := High(Items) downto 0 do
    case Items[I].Kind of
      ukSkip:
        Inc(AOutcome.Skipped);
      ukRemove:
        begin
          if AApply then
            try
              if Exists(Items[I].Full) then
                Remove(Items[I].Full);
            except
              on E: Exception do
              begin
                AErr := 'remove failed: ' + E.Message;
                Exit;
              end;
            end;
          Inc(AOutcome.Removed);
        end;
      ukWrite:
        begin
          if AApply and
            (not WriteAtomicText(Items[I].Full, Items[I].OldText, PathErr)) then
          begin
            AErr := 'restore failed: ' + PathErr;
            Exit;
          end;
          Inc(AOutcome.Restored);
        end;
    end;
  Result := True;
end;

end.
