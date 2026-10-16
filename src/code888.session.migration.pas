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
  code888.protocol,
  code888.session.core,
  code888.session.export,
  code888.session.project;

type
  TChangeSnapshot = record
    Patch: string;
    TrackedPaths: TStringArray;
    UntrackedPaths: TStringArray;
  end;

  TSessionMoveOutcome = (smoMoved, smoMovedSourceDirty, smoFailed);

const
  kCaptureNotGitText = 'capture: not a git repository';
function CaptureNotGitText: string;
const
  kCaptureTooLargeKind = 'capture-too-large';
function CaptureTooLargeKind: string;
const
  kCapturePrefix = 'capture: ';
function CaptureTooLargeText(const AWhat: string): string;
function CaptureTooLargePathText(const AWhat, APath: string): string;
const
  kApplyDirtyKind = 'apply-dirty';
function ApplyDirtyKind: string;
const
  kApplyConflictKind = 'apply-conflict';
function ApplyConflictKind: string;
const
  kDiscardNotGitText = 'discard: not a git repository';
function DiscardNotGitText: string;
const
  kApplyNotGitText = 'apply: not a git repository';
function ApplyNotGitText: string;
const
  kApplyDirtyPrefix = 'apply: destination dirty: ';
function ApplyDirtyText(const APath: string): string;
function ApplyDirtyUntrackedText(const APath: string): string;
const
  kNoGitManagerSuffix = ': no git manager';
function NoGitManagerText(const AOp: string): string;
const
  kApplyBinaryPrefix = 'apply: binary ';
function ApplyBinaryText(const AWhat, APath: string): string;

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
  nextpas.core.encoding,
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

{ R723 capture 非仓文案单源实现（与 kCaptureNotGitText 同词；改词即三腿同红）。 }
function CaptureNotGitText: string;
begin
  Result := kCaptureNotGitText;
end;
function CaptureTooLargeKind: string;
begin
  Result := kCaptureTooLargeKind;
end;
function CaptureTooLargeText(const AWhat: string): string;
begin
  Result := kCapturePrefix + AWhat;
end;
function CaptureTooLargePathText(const AWhat, APath: string): string;
begin
  Result := kCapturePrefix + AWhat + ': ' + APath;
end;
function ApplyDirtyKind: string;
begin
  Result := kApplyDirtyKind;
end;
function ApplyConflictKind: string;
begin
  Result := kApplyConflictKind;
end;
function DiscardNotGitText: string;
begin
  Result := kDiscardNotGitText;
end;
function ApplyNotGitText: string;
begin
  Result := kApplyNotGitText;
end;
function ApplyDirtyText(const APath: string): string;
begin
  Result := kApplyDirtyPrefix + APath;
end;
function ApplyDirtyUntrackedText(const APath: string): string;
begin
  Result := Copy(kApplyDirtyPrefix, 1, System.Length(kApplyDirtyPrefix) - 2) + ' (untracked): ' + APath;
end;
function NoGitManagerText(const AOp: string): string;
begin
  Result := AOp + kNoGitManagerSuffix;
end;
function ApplyBinaryText(const AWhat, APath: string): string;
begin
  Result := kApplyBinaryPrefix + AWhat + ': ' + APath;
end;

const
  { 二进制随迁段标记（单模块兜底，对齐 codex 全量内容思想）：
    native 后端行化视图以空 hunk 标记二进制腿（core 发二进制标记，
    文本补丁仅 "Binary files differ" 无内容）；此处对二进制腿追加
    全量 base64 段，Apply 直接落盘，文本仍走 core patch；
    超限与 capture-binary 语义不变。 }
  CBinPatchMark = 'GIT binary patch code888-v1 ';
  CBinDeleteMark = 'GIT binary delete code888-v1';

function TrackedContains(const APaths: TStringArray; const APath: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to System.Length(APaths) - 1 do
    if APaths[I] = APath then
      Exit(True);
  Result := False;
end;

{ 文本覆盖判定：任一 hunk 含行即文本补丁已载内容；全空 hunk 为
  二进制标记腿，须继续走 base64 段（不跳过） }
function HunksHaveText(const AHunks: array of TGitDiffHunk): Boolean;
var
  I: Integer;
begin
  for I := 0 to System.Length(AHunks) - 1 do
    if System.Length(AHunks[I].Lines) > 0 then
      Exit(True);
  Result := False;
end;

procedure TrackedAdd(var APaths: TStringArray; var AN, ACap: Integer; const APath: string);
begin
  if AN >= ACap then
  begin
    if ACap = 0 then
      ACap := 8
    else
      ACap := ACap * 2;
    SetLength(APaths, ACap);
  end;
  APaths[AN] := APath;
  Inc(AN);
end;

function CaptureChangeSnapshot(const AMgr: IGitManager; const ADir: string): TChangeSnapshot;
var
  RepoRoot, Scope, Rel: string;
  ProbeScope: string;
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
  B64: string;
  BI, BK: Integer;
begin
  Result.Patch := '';
  Result.TrackedPaths := nil;
  Result.UntrackedPaths := nil;
  if AMgr = nil then
    raise ESessionOpFailed.CreateEx(NoGitManagerText('capture'), 'capture');
  { W3 S8 单源：同源守卫收口 project.ResolveScopeRepoRoot；悬空 gitfile 即非仓分型 }
  if not code888.session.project.ResolveScopeRepoRoot(AMgr, ADir, RepoRoot) then
    raise ESessionOpFailed.CreateEx(CaptureNotGitText, 'capture');
  if (PathTrimSep(RepoRoot) <> PathTrimSep(ADir)) and
    not (DirectoryExists(PathJoin2(PathTrimSep(ADir), '.git')) or
      IsFile(PathJoin2(PathTrimSep(ADir), '.git'))) and
    (PathDir(PathTrimSep(ADir)) <> PathTrimSep(RepoRoot)) then
  begin
    ProbeScope := PathDir(PathTrimSep(ADir));
    while ProbeScope <> '' do
    begin
      if DirectoryExists(PathJoin2(ProbeScope, '.git')) then
        Break;
      if IsFile(PathJoin2(ProbeScope, '.git')) then
      begin
        { gitfile 祖先：worktree 归身份根（有效）/悬空（无效）；独立项
          自成仓；宿主 worktree gitfile 自身不回填。任一有效即停，
          悬空继续向上找自建仓，找不到才判非仓。 }
        if code888.session.project.WorktreeIdentityRoot(PathJoin2(ProbeScope, '.git')) <> '' then
          Break;
        if code888.session.project.GitfileTargetExists(PathJoin2(ProbeScope, '.git')) then
          Break;
      end;
      if PathDir(ProbeScope) = ProbeScope then
      begin
        ProbeScope := '';
        Break;
      end;
      ProbeScope := PathDir(ProbeScope);
    end;
    if ProbeScope <> '' then
    begin
      if (PathTrimSep(ProbeScope) = PathTrimSep(RepoRoot)) or
        IsFile(PathJoin2(ProbeScope, '.git')) then
        { 边界即上浮根（宿主 .git 目录）或任一 gitfile 祖先：不回填，
          沿用上浮根走宿主仓面；纯暂存的宿主误判到此已无自建仓可回填，
          按非仓分型 }
        raise ESessionOpFailed.CreateEx(CaptureNotGitText, 'capture');
      RepoRoot := ProbeScope;
    end
    else
      raise ESessionOpFailed.CreateEx(CaptureNotGitText, 'capture');
  end;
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
    code888.session.project.AppendStrGrow(Result.TrackedPaths, TrackN, TrackCap, Rel);
  end;
  if TrackN <> TrackCap then
    SetLength(Result.TrackedPaths, TrackN);
  TrackPatch := Ext.WorkdirPatchText('HEAD', Opt.Paths, True);
  if System.Length(TrackPatch) > CODE888_SESSION_PATCH_MAX_BYTES then
    raise ESessionOpFailed.CreateEx(CaptureTooLargeText('tracked patch too large (>10MB)'), CaptureTooLargeKind);
  Builder := MakeStringBuilder(SizeUInt(System.Length(TrackPatch) + 8192));
  if TrackPatch <> '' then
    Builder.AppendStr(TrackPatch);
  TrackCap := System.Length(Result.TrackedPaths);
  TrackN := TrackCap;
  for I := 0 to System.Length(D.Files) - 1 do
  begin
    Rel := D.Files[I].NewPath;
    if Rel = '' then
      Rel := D.Files[I].OldPath;
    if (Rel = '') or (Rel = 'index') then
      Continue;
    if (Scope <> '.') and (Scope <> '') and (Copy(Rel, 1, System.Length(Scope) + 1) <> Scope + '/') then
      Continue;
    if TrackedContains(Result.TrackedPaths, Rel) and HunksHaveText(D.Files[I].Hunks) then
      Continue;
    AbsP := PathJoin2(RepoRoot, Rel);
    if IsFile(AbsP) then
    begin
      Bytes := ReadFile(AbsP);
      if System.Length(Bytes) > CODE888_SESSION_PATCH_MAX_BYTES then
        raise ESessionOpFailed.CreateEx(CaptureTooLargePathText('tracked file too large (>10MB)', Rel), CaptureTooLargeKind);
      if not BytesContainNul(Bytes) then
        Continue;
      B64 := Base64Encode(Bytes);
      Builder.AppendStr('diff --git a/' + Rel + ' b/' + Rel + #10 + '--- a/' + Rel + #10 + '+++ b/' + Rel + #10 +
        CBinPatchMark + IntToStr(System.Length(Bytes)) + ' ' + IntToStr(System.Length(B64)) + #10);
      BI := 1;
      while BI <= System.Length(B64) do
      begin
        BK := BI + 64 - 1;
        if BK > System.Length(B64) then
          BK := System.Length(B64);
        Builder.AppendStr(Copy(B64, BI, BK - BI + 1) + #10);
        BI := BK + 1;
      end;
      if not TrackedContains(Result.TrackedPaths, Rel) then
        TrackedAdd(Result.TrackedPaths, TrackN, TrackCap, Rel);
    end
    else
    begin
      Builder.AppendStr('diff --git a/' + Rel + ' b/' + Rel + #10 + '--- a/' + Rel + #10 + '+++ /dev/null' + #10 +
        CBinDeleteMark + #10);
      if not TrackedContains(Result.TrackedPaths, Rel) then
        TrackedAdd(Result.TrackedPaths, TrackN, TrackCap, Rel);
    end;
  end;
  if TrackN <> TrackCap then
    SetLength(Result.TrackedPaths, TrackN);
  FillChar(StsFilter, SizeOf(StsFilter), 0);
  StsFilter.IncludeUntracked := True;
  Sts := Ext.StatusDetailed(StsFilter);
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
    if (Rel = '') or (Rel = 'index') then
      Continue;
    if (Scope <> '.') and (Scope <> '') and (Copy(Rel, 1, System.Length(Scope) + 1) <> Scope + '/') then
      Continue;
    AbsP := PathJoin2(RepoRoot, Rel);
    if IsFile(AbsP) then
    begin
      Bytes := ReadFile(AbsP);
      if System.Length(Bytes) > CODE888_SESSION_PATCH_MAX_BYTES then
        raise ESessionOpFailed.CreateEx(CaptureTooLargePathText('untracked file too large (>10MB)', Rel), CaptureTooLargeKind);
      { T6 二进制对称冻结：untracked 二进制与 tracked 二进制同策略——
        走 CBinPatchMark/CBinDeleteMark base64 全量段（apply 剥离直接落盘），
        不再直接拒。段头与 tracked 同形（标记恒在 I+3，空内容走文本腿）；
        文本腿保持 unified patch 不变。 }
      if BytesContainNul(Bytes) then
      begin
        B64 := Base64Encode(Bytes);
        Builder.AppendStr('diff --git a/' + Rel + ' b/' + Rel + #10 + 'new file mode 100644' + #10 + '--- /dev/null' + #10);
        Builder.AppendStr(CBinPatchMark + IntToStr(System.Length(Bytes)) + ' ' + IntToStr(System.Length(B64)) + #10);
        BI := 1;
        while BI <= System.Length(B64) do
        begin
          Builder.AppendStr(Copy(B64, BI, 76) + #10);
          BI := BI + 76;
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
        Continue;
      end;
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
      code888.session.project.AppendStrGrow(Result.UntrackedPaths, UntrackN, UntrackCap, Rel);
    end;
  end;
  if UntrackN <> UntrackCap then
    SetLength(Result.UntrackedPaths, UntrackN);
  Result.Patch := Builder.ToString;
  if System.Length(Result.Patch) > CODE888_SESSION_PATCH_MAX_BYTES then
    raise ESessionOpFailed.CreateEx(CaptureTooLargeText('patch too large (>10MB)'), CaptureTooLargeKind);
end;

procedure ApplyChangeSnapshot(const AMgr: IGitManager; const ADir: string; const ASnap: TChangeSnapshot);
var
  RepoRoot, WorkRoot, Rel, B64Acc, BPath: string;
  Repo: IGitRepository;
  Ext: IGitRepositoryExt;
  Opt: TGitStatusFilter;
  Sts: TGitStatusEntryArray;
  I, J, K, SPos: Integer;
  LSet: specialize TSwissTableStr<Boolean>;
  LIsTracked: Boolean;
  Lines: TStringArray;
  LCnt: Integer;
  Txt: IStringBuilder;
  TextPatch: string;
  BinPaths: TStringArray;
  BinB64s: TStringArray;
  BinDel: array of Boolean;
  BinN, BinCap: Integer;
  FullP: string;
  Raw: TBytes;
begin
  if ASnap.Patch = '' then
    Exit;
  if AMgr = nil then
    raise ESessionOpFailed.CreateEx(NoGitManagerText('apply'), 'apply');
  RepoRoot := AMgr.DiscoverRepository(ADir);
  if RepoRoot = '' then
    raise ESessionOpFailed.CreateEx(ApplyNotGitText, 'apply');
  Repo := AMgr.OpenRepository(ADir);
  Ext := Repo as IGitRepositoryExt;
  FillChar(Opt, SizeOf(Opt), 0);
  Opt.IncludeUntracked := True;
  Sts := Ext.StatusDetailed(Opt);
  LSet := specialize TSwissTableStr<Boolean>.Create(System.Length(ASnap.TrackedPaths) + System.Length(ASnap.UntrackedPaths) + 16);
  try
    for I := 0 to System.Length(ASnap.TrackedPaths) - 1 do
      LSet.Put(ASnap.TrackedPaths[I], True);
    for I := 0 to System.Length(ASnap.UntrackedPaths) - 1 do
      LSet.Put(ASnap.UntrackedPaths[I], False);
    for I := 0 to System.Length(Sts) - 1 do
      if LSet.TryGetValue(Sts[I].Path, LIsTracked) then
      begin
        if (Sts[I].Path = '') or (Sts[I].Path = 'index') then
          Continue;
        if LIsTracked then
          raise ESessionOpFailed.CreateEx(ApplyDirtyText(Sts[I].Path), ApplyDirtyKind)
        else
          raise ESessionOpFailed.CreateEx(ApplyDirtyUntrackedText(Sts[I].Path), ApplyDirtyKind);
      end;
  finally
    LSet.Free;
  end;
  LCnt := 0;
  { W3 S7 + T7 单源：行切分收口 export.SplitSessionLines（去 #13 同语义，
  单次预分配线性；migration 内同形循环已收口，T7 预分配要求由该单源满足） }
  Lines := code888.session.export.SplitSessionLines(ASnap.Patch);
  LCnt := System.Length(Lines);
  Txt := MakeStringBuilder(SizeUInt(System.Length(ASnap.Patch) + 64));
  BinN := 0;
  BinCap := 0;
  I := 0;
  while I < LCnt do
  begin
    if (Pos('diff --git ', Lines[I]) = 1) and (I + 3 < LCnt) then
    begin
      if (Pos(CBinPatchMark, Lines[I + 3]) = 1) or (Pos(CBinDeleteMark, Lines[I + 3]) = 1) then
      begin
        SPos := Pos(' b/', Lines[I]);
        if SPos > 0 then
          BPath := Copy(Lines[I], SPos + 3, 1000000)
        else
          BPath := '';
        if BinN >= BinCap then
        begin
          if BinCap = 0 then
            BinCap := 4
          else
            BinCap := BinCap * 2;
          SetLength(BinPaths, BinCap);
          SetLength(BinB64s, BinCap);
          SetLength(BinDel, BinCap);
        end;
        BinPaths[BinN] := BPath;
        if Pos(CBinDeleteMark, Lines[I + 3]) = 1 then
        begin
          BinB64s[BinN] := '';
          BinDel[BinN] := True;
          Inc(BinN);
          I := I + 4;
          Continue;
        end;
        B64Acc := '';
        J := I + 4;
        while (J < LCnt) and (Pos('diff --git ', Lines[J]) <> 1) do
        begin
          B64Acc := B64Acc + Lines[J];
          Inc(J);
        end;
        BinB64s[BinN] := B64Acc;
        BinDel[BinN] := False;
        Inc(BinN);
        I := J;
        Continue;
      end;
    end;
    Txt.AppendStr(Lines[I] + #10);
    Inc(I);
  end;
  TextPatch := Txt.ToString;
  if Repo.WorkDir <> '' then
    WorkRoot := Repo.WorkDir
  else
    WorkRoot := ADir;
  for K := 0 to BinN - 1 do
  begin
    Rel := BinPaths[K];
    if Rel = '' then
      Continue;
    FullP := PathJoin2(WorkRoot, Rel);
    if BinDel[K] then
    begin
      if IsFile(FullP) then
        DeleteFile(FullP);
      Continue;
    end;
    try
      Raw := Base64Decode(BinB64s[K]);
    except
      on E: Exception do
        raise ESessionOpFailed.CreateEx(ApplyBinaryText('section corrupt', Rel), ApplyConflictKind);
    end;
    if System.Length(Raw) > CODE888_SESSION_PATCH_MAX_BYTES then
      raise ESessionOpFailed.CreateEx(ApplyBinaryText('too large', Rel), ApplyConflictKind);
    try
      MkdirAll(PathDir(FullP), PermDirDefault);
      WriteFile(FullP, Raw);
    except
      on E: Exception do
        raise ESessionOpFailed.CreateEx(ApplyBinaryText('write failed', Rel), ApplyConflictKind);
    end;
  end;
  if TextPatch <> '' then
  try
    Ext.ApplyPatch(TextPatch);
  except
    on E: EGitError do
      raise ESessionOpFailed.CreateEx('apply: ' + E.Message, ApplyConflictKind);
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
    raise ESessionOpFailed.CreateEx(NoGitManagerText('discard'), 'discard');
  RepoRoot := AMgr.DiscoverRepository(ADir);
  if RepoRoot = '' then
    raise ESessionOpFailed.CreateEx(DiscardNotGitText, 'discard');
  Repo := AMgr.OpenRepository(ADir);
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
  { D4 目录改名 fail-closed：同盘 Rename 原子；跨盘（EXDEV）等失败无半态，
    一律转 False（不逃逸；源/目标同处 sessions/ 下，同设备构造）。
    补刀：只捕领域/IO 异常（ECore/ENextPasError 覆盖全部 FsRename 错误类），
    致命异常（EOutOfMemory/EAbort 等）不吞，继续抛给调用方。 }
  try
    Rename(SrcPath, DstPath);
  except
    on E: ECore do
      Exit;
    on E: ENextPasError do
      Exit;
  end;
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
      { 审计记账 best-effort：目录已搬，记账失败（IO/领域异常）维持 True；
        致命异常不吞。 }
      S.RecordMoved(ASrcWorkspaceKey, ADstRoot, AWithChanges);
    except
      on E: ESessionError do
        ;
      on E: ECore do
        ;
      on E: ENextPasError do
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
  RetrySrcPath, RetryDstPath: string;
  { D4 重试证据：目标桶会话事件轨含 from_key=源键的 session_moved 即上次已搬；
    手工预占的同 id 会话无此审计，不进重试面（碰撞语义不变）。 }
  function DstCarriesMovedFrom(const ADstKey, ASessionId, ASrcKey: string): Boolean;
  var
    S: TSession;
    I: Integer;
    Ev: TEvent;
    PL: string;
  begin
    Result := False;
    try
      S := LoadSession(AHome, ADstKey, ASessionId);
    except
      Exit;
    end;
    try
      for I := 0 to S.EventCount - 1 do
      begin
        Ev := S.GetEvent(I);
        if Ev.Kind <> 'session_moved' then
          Continue;
        PL := string(Ev.Payload);
        if (Pos('"from_key":"' + ASrcKey + '"', PL) > 0) or
          (Pos('"from_key": "' + ASrcKey + '"', PL) > 0) then
          Exit(True);
      end;
    finally
      S.Free;
    end;
  end;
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
  { D4 重跑幂等：会话目录已在目标且源已空 = 上次已搬（崩溃在 move 后）——
    跳 capture/apply/move，直查源残留定三态（不二次 apply，不抛错）。
    同项目守卫 + moved 审计双门：注册表不认或目标桶无 from_key=源键的
    session_moved 事件（手工预占碰撞）不进重试面，落正常路径 fail-closed。 }
  if (AHome <> '') and (ASrcWorkspaceKey <> '') and (ASessionId <> '') and (ADstRoot <> '') then
  begin
    RetrySrcPath := SessionPersistPath(AHome, ASrcWorkspaceKey, ASessionId);
    RetryDstPath := SessionPersistPath(AHome, EncodeWorkspaceKey(ADstRoot), ASessionId);
    if IsDir(RetryDstPath) and not IsDir(RetrySrcPath) and
      SameProjectPair(ARegistry, ASrcWorkspaceKey, EncodeWorkspaceKey(ADstRoot)) and
      DstCarriesMovedFrom(EncodeWorkspaceKey(ADstRoot), ASessionId, ASrcWorkspaceKey) then
    begin
      if (AGit <> nil) and SourceDirty then
        Exit(smoMovedSourceDirty);
      Exit(smoMoved);
    end;
  end;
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
