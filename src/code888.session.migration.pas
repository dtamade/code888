unit code888.session.migration;
{**
 * session.migration — L3 git 域纯函数：Capture/Apply/Discard + Move 编排。
 * 职责：变更随迁三段式与会话重键编排，零持有 TSession。
 * 依赖 core（SessionPersistPath/Encode）+ project（TProjectRegistry）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.git.base,
  nextpas.core.git.intf,
  nextpas.core.text.builder,
  nextpas.core.text.view,
  code888.session.core,
  code888.session.project;

type
  TChangeSnapshot = record
    Patch: string;
    TrackedPaths: TStringArray;
    UntrackedPaths: TStringArray;
  end;

  TSessionMoveOutcome = (smoMoved, smoMovedSourceDirty, smoFailed);

function CaptureChangeSnapshot(const AMgr: IGitManager; const ADir: string): TChangeSnapshot;
procedure ApplyChangeSnapshot(const AMgr: IGitManager; const ADir: string; const ASnap: TChangeSnapshot);
procedure DiscardChangeSnapshot(const AMgr: IGitManager; const ADir: string; const ASnap: TChangeSnapshot);

function MoveSession(const AHome: string; const ARegistry: TProjectRegistry;
  const ASrcWorkspaceKey, ASessionId, ADstRoot: string;
  AWithChanges: Boolean = False): Boolean;

function MoveSessionWithChanges(const AHome: string;
  const ARegistry: TProjectRegistry; const AGit: IGitManager;
  const ASrcWorkspaceKey, ASessionId, ADstRoot, ASrcDir: string): TSessionMoveOutcome;

implementation

uses
  nextpas.core.collections.hashmap.swiss.str,
  nextpas.core.exception,
  nextpas.core.git,
  nextpas.core.json,
  code888.version;

function BytesContainNul(const ABytes: TBytes): Boolean;
var
  I: Integer;
begin
  for I := 0 to System.Length(ABytes) - 1 do
    if ABytes[I] = 0 then
      Exit(True);
  Result := False;
end;

function CaptureChangeSnapshot(const AMgr: IGitManager; const ADir: string): TChangeSnapshot;
var
  RepoRoot, Scope, Rel: string;
  Repo: IGitRepository;
  Ext: IGitRepositoryExt;
  Opt: TGitDiffOptions;
  StsFilter: TGitStatusFilter;
  D: TGitDiff;
  Sts: TGitStatusEntryArray;
  AbsP: string;
  Bytes: TBytes;
  LStart: Integer;
  I, J, N: Integer;
  TrackCap, TrackN: Integer;
  UntrackCap, UntrackN: Integer;
  Builder: IStringBuilder;
  TrackPatch: string;
  SliceLen: Integer;
  LenB: Integer;
begin
  Result.Patch := '';
  Result.TrackedPaths := nil;
  Result.UntrackedPaths := nil;
  if AMgr = nil then
    raise ESessionOpFailed.CreateEx('capture: no git manager', 'capture');
  RepoRoot := AMgr.DiscoverRepository(ADir);
  if RepoRoot = '' then
    raise ESessionOpFailed.CreateEx('capture: not a git repository', 'capture');
  Scope := PathRelative(RepoRoot, PathTrimSep(ADir));
  Repo := AMgr.OpenRepository(RepoRoot);
  Ext := Repo as IGitRepositoryExt;
  Opt := DefaultGitDiffOptions;
  if (Scope <> '') and (Scope <> '.') then
  begin
    SetLength(Opt.Paths, 1);
    Opt.Paths[0] := Scope;
  end;
  D := Ext.DiffWorkingTreeEx('HEAD', Opt);
  TrackN := 0;
  TrackCap := 0;
  for I := 0 to System.Length(D.Files) - 1 do
  begin
    Rel := D.Files[I].NewPath;
    if Rel = '' then
      Rel := D.Files[I].OldPath;
    if TrackN >= TrackCap then
    begin
      if TrackCap = 0 then
        TrackCap := 8
      else
        TrackCap := TrackCap * 2;
      SetLength(Result.TrackedPaths, TrackCap);
    end;
    Result.TrackedPaths[TrackN] := Rel;
    Inc(TrackN);
  end;
  if TrackN <> TrackCap then
    SetLength(Result.TrackedPaths, TrackN);
  TrackPatch := Ext.WorkdirPatchText('HEAD', Opt.Paths, True);
  if System.Length(TrackPatch) > CODE888_SESSION_PATCH_MAX_BYTES then
    raise ESessionOpFailed.CreateEx('capture: tracked patch too large (>10MB)', 'capture-too-large');
  Builder := MakeStringBuilder(SizeUInt(System.Length(TrackPatch) + 8192));
  if TrackPatch <> '' then
    Builder.AppendStr(TrackPatch);
  FillChar(StsFilter, SizeOf(StsFilter), 0);
  StsFilter.IncludeUntracked := True;
  Sts := Repo.StatusEntries(StsFilter);
  UntrackN := System.Length(Result.UntrackedPaths);
  UntrackCap := UntrackN;
  if UntrackCap = 0 then
    UntrackCap := 0
  else
    UntrackCap := UntrackN;
  for I := 0 to System.Length(Sts) - 1 do
  begin
    if not (gsWtNew in Sts[I].Flags) then
      Continue;
    if gsIgnored in Sts[I].Flags then
      Continue;
    Rel := Sts[I].Path;
    if (Scope <> '.') and (Scope <> '') and (Copy(Rel, 1, System.Length(Scope) + 1) <> Scope + '/') then
      Continue;
    AbsP := PathJoin2(RepoRoot, Rel);
    if IsFile(AbsP) then
    begin
      Bytes := ReadFile(AbsP);
      if System.Length(Bytes) > CODE888_SESSION_PATCH_MAX_BYTES then
        raise ESessionOpFailed.CreateEx('capture: untracked file too large (>10MB): ' + Rel, 'capture-too-large');
      if BytesContainNul(Bytes) then
        raise ESessionOpFailed.CreateEx('capture: binary untracked file: ' + Rel, 'capture-binary');
      Builder.AppendStr('diff --git a/' + Rel + ' b/' + Rel + #10 + 'new file mode 100644' + #10 + '--- /dev/null' + #10 + '+++ b/' + Rel + #10);
      LenB := System.Length(Bytes);
      if LenB > 0 then
      begin
        N := 0;
        for J := 0 to LenB - 1 do
          if Bytes[J] = 10 then
            Inc(N);
        if Bytes[LenB - 1] <> 10 then
          Inc(N);
        Builder.AppendStr('@@ -0,0 +1,' + IntToStr(N) + ' @@' + #10);
        LStart := Low(Bytes);
        for J := 0 to LenB do
          if (J = LenB) or (Bytes[J] = 10) then
          begin
            Builder.AppendChar('+');
            SliceLen := J - LStart;
            if (SliceLen > 0) and (Bytes[LStart + SliceLen - 1] = 13) then
              Dec(SliceLen);
            if SliceLen > 0 then
              Builder.AppendView(TStringView.Create(PAnsiChar(@Bytes[LStart]), SizeUInt(SliceLen)));
            Builder.AppendChar(#10);
            LStart := J + 1;
          end;
        if Bytes[LenB - 1] <> 10 then
          Builder.AppendStr('\ No newline at end of file' + #10);
      end;
      if UntrackN >= UntrackCap then
      begin
        if UntrackCap = 0 then
          UntrackCap := 8
        else
          UntrackCap := UntrackCap * 2;
        SetLength(Result.UntrackedPaths, UntrackCap);
      end;
      Result.UntrackedPaths[UntrackN] := Rel;
      Inc(UntrackN);
    end;
  end;
  if UntrackN <> UntrackCap then
    SetLength(Result.UntrackedPaths, UntrackN);
  Result.Patch := Builder.ToString;
  if System.Length(Result.Patch) > CODE888_SESSION_PATCH_MAX_BYTES then
    raise ESessionOpFailed.CreateEx('capture: patch too large (>10MB)', 'capture-too-large');
end;

procedure ApplyChangeSnapshot(const AMgr: IGitManager; const ADir: string; const ASnap: TChangeSnapshot);
var
  RepoRoot: string;
  Repo: IGitRepository;
  Ext: IGitRepositoryExt;
  Opt: TGitStatusFilter;
  Sts: TGitStatusEntryArray;
  I: Integer;
  LSet: specialize TSwissTableStr<Boolean>;
  LIsTracked: Boolean;
begin
  if ASnap.Patch = '' then
    Exit;
  if AMgr = nil then
    raise ESessionOpFailed.CreateEx('apply: no git manager', 'apply');
  RepoRoot := AMgr.DiscoverRepository(ADir);
  if RepoRoot = '' then
    raise ESessionOpFailed.CreateEx('apply: not a git repository', 'apply');
  Repo := AMgr.OpenRepository(RepoRoot);
  Ext := Repo as IGitRepositoryExt;
  FillChar(Opt, SizeOf(Opt), 0);
  Opt.IncludeUntracked := True;
  Sts := Repo.StatusEntries(Opt);
  LSet := specialize TSwissTableStr<Boolean>.Create(System.Length(ASnap.TrackedPaths) + System.Length(ASnap.UntrackedPaths) + 16);
  try
    for I := 0 to System.Length(ASnap.TrackedPaths) - 1 do
      LSet.Put(ASnap.TrackedPaths[I], True);
    for I := 0 to System.Length(ASnap.UntrackedPaths) - 1 do
      LSet.Put(ASnap.UntrackedPaths[I], False);
    for I := 0 to System.Length(Sts) - 1 do
      if LSet.TryGetValue(Sts[I].Path, LIsTracked) then
      begin
        if LIsTracked then
          raise ESessionOpFailed.CreateEx('apply: destination dirty: ' + Sts[I].Path, 'apply-dirty')
        else
          raise ESessionOpFailed.CreateEx('apply: destination dirty (untracked): ' + Sts[I].Path, 'apply-dirty');
      end;
  finally
    LSet.Free;
  end;
  try
    Ext.ApplyPatch(ASnap.Patch);
  except
    on E: EGitError do
      raise ESessionOpFailed.CreateEx('apply: ' + E.Message, 'apply-conflict');
  end;
end;

procedure DiscardChangeSnapshot(const AMgr: IGitManager; const ADir: string; const ASnap: TChangeSnapshot);
var
  RepoRoot: string;
  Repo: IGitRepository;
  Ext: IGitRepositoryExt;
  AbsP: string;
  I: Integer;
begin
  if (System.Length(ASnap.TrackedPaths) = 0) and (System.Length(ASnap.UntrackedPaths) = 0) then
    Exit;
  if AMgr = nil then
    raise ESessionOpFailed.CreateEx('discard: no git manager', 'discard');
  RepoRoot := AMgr.DiscoverRepository(ADir);
  if RepoRoot = '' then
    raise ESessionOpFailed.CreateEx('discard: not a git repository', 'discard');
  Repo := AMgr.OpenRepository(RepoRoot);
  Ext := Repo as IGitRepositoryExt;
  if System.Length(ASnap.TrackedPaths) > 0 then
    Ext.CheckoutPaths('HEAD', ASnap.TrackedPaths);
  for I := 0 to High(ASnap.UntrackedPaths) do
  begin
    AbsP := PathJoin2(RepoRoot, ASnap.UntrackedPaths[I]);
    if IsFile(AbsP) then
      DeleteFile(AbsP);
  end;
end;

function SameProjectPair(const ARegistry: TProjectRegistry; const ASrcKey, ADstKey: string): Boolean;
var
  Keys: TStringArray;
  I: Integer;
begin
  Result := False;
  if ARegistry = nil then
    Exit;
  Keys := ARegistry.ProjectKeys;
  for I := 0 to High(Keys) do
    if ARegistry.Contains(Keys[I], ASrcKey) and ARegistry.Contains(Keys[I], ADstKey) then
      Exit(True);
end;

{ B27 回滚改名（尽力；失败静默，调用方仍按未搬迁处理） }
procedure RollbackMoveDir(const ADstPath, ASrcPath: string);
begin
  try
    Rename(ADstPath, ASrcPath);
  except
    on E: ECore do
      ;
    on E: Exception do
      ;
  end;
end;

function MoveSession(const AHome: string; const ARegistry: TProjectRegistry;
  const ASrcWorkspaceKey, ASessionId, ADstRoot: string; AWithChanges: Boolean): Boolean;
var
  SrcPath, DstPath, DstKey: string;
  S: TSession;
begin
  Result := False;
  if (AHome = '') or (ASrcWorkspaceKey = '') or (ASessionId = '') or (ADstRoot = '') then
    Exit;
  DstKey := EncodeWorkspaceKey(ADstRoot);
  if ASrcWorkspaceKey = DstKey then
    Exit(True);
  if not SameProjectPair(ARegistry, ASrcWorkspaceKey, DstKey) then
    Exit;
  SrcPath := SessionPersistPath(AHome, ASrcWorkspaceKey, ASessionId);
  DstPath := SessionPersistPath(AHome, DstKey, ASessionId);
  if not IsDir(SrcPath) then
    Exit;
  if IsDir(DstPath) or Exists(DstPath) then
    Exit;
  if not IsDir(PathJoin([AHome, 'sessions', DstKey])) then
    MkdirAll(PathJoin([AHome, 'sessions', DstKey]));
  Rename(SrcPath, DstPath);
  { B27：改名后重键失败的原子性——旧代码只吞 ESessionOpFailed 并恒返 True：
    LoadSession 遇损坏会话（ESessionCorrupt，非 OpFailed 子类）直接逃逸，
    目录已搬、元数据未改、调用方按异常处理 = 半搬迁。现区分：
    加载失败（无法验证）→ 回滚改名返 False（源零损伤 fail-closed）；
    仅审计记账失败 → 维持 True（搬迁本身已完成）。 }
  try
    S := LoadSession(AHome, DstKey, ASessionId);
  except
    on E: ECore do
    begin
      RollbackMoveDir(DstPath, SrcPath);
      Exit;
    end;
    on E: ENextPasError do
    begin
      RollbackMoveDir(DstPath, SrcPath);
      Exit;
    end;
  end;
  try
    S.Root := ADstRoot;
    S.WorkspaceKey := DstKey;
    try
      S.RecordMoved(ASrcWorkspaceKey, ADstRoot, AWithChanges);
    except
      on E: ESessionError do
        ;
    end;
  finally
    S.Free;
  end;
  Result := True;
end;

function MoveSessionWithChanges(const AHome: string;
  const ARegistry: TProjectRegistry; const AGit: IGitManager;
  const ASrcWorkspaceKey, ASessionId, ADstRoot, ASrcDir: string): TSessionMoveOutcome;
var
  Snap: TChangeSnapshot;
  SameTarget, WithChanges: Boolean;
  function SourceDirty: Boolean;
  var
    Chk: TChangeSnapshot;
  begin
    try
      Chk := CaptureChangeSnapshot(AGit, ASrcDir);
      Result := (Chk.Patch <> '') or (System.Length(Chk.TrackedPaths) > 0) or (System.Length(Chk.UntrackedPaths) > 0);
    except
      on E: ECore do
        Result := True;
      on E: ENextPasError do
        Result := True;
    end;
  end;
begin
  Result := smoFailed;
  SameTarget := PathTrimSep(PathAbs(ASrcDir)) = PathTrimSep(PathAbs(ADstRoot));
  Snap.Patch := '';
  Snap.TrackedPaths := nil;
  Snap.UntrackedPaths := nil;
  if (AGit <> nil) and not SameTarget then
    Snap := CaptureChangeSnapshot(AGit, ASrcDir);
  WithChanges := Snap.Patch <> '';
  if WithChanges then
    ApplyChangeSnapshot(AGit, ADstRoot, Snap);
  if not MoveSession(AHome, ARegistry, ASrcWorkspaceKey, ASessionId, ADstRoot, WithChanges) then
  begin
    if WithChanges then
      DiscardChangeSnapshot(AGit, ADstRoot, Snap);
    Exit;
  end;
  if WithChanges then
  begin
    try
      DiscardChangeSnapshot(AGit, ASrcDir, Snap);
    except
      on E: ECore do
        ;
      on E: ENextPasError do
        ;
    end;
    if SourceDirty then
      Exit(smoMovedSourceDirty);
  end;
  Result := smoMoved;
end;

end.
