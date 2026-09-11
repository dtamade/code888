unit code888.workspace.git;

{**
 * workspace/git — nextpas.core.git 之上的只读结构化语义（D11）
 * 只 uses nextpas.core.git；不直链 libgit2；不 chdir；不 lifecycle。
 * Diff/Log 走 core IGitRepositoryExt（DiffWorkingTree/RevWalk）。
 *}
{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.git,
  nextpas.core.git.base,
  nextpas.core.git.libgit2, { initialization 向 factory 注册 libgit2，否则 gbAuto 拒 }
  nextpas.core.exception;

type
  { code888 约定的状态分类（index / workdir 双视角） }
  TGitStatusKind = (gskNone, gskNew, gskModified, gskDeleted, gskRenamed,
    gskTypeChange, gskConflicted, gskIgnored);

  { Status 原子行：path + index 侧 + workdir 侧（CONTRACT §2） }
  TGitStatusEntry = record
    Path: string;
    Index: TGitStatusKind;
    Workdir: TGitStatusKind;
  end;
  TGitStatusEntryArray = array of TGitStatusEntry;

  { Diff 结构（M5+：core.git 提供参数化 DiffEx；hunks 为空，Diff 抛 EGitError） }
  TGitDiffHunk = record
    OldStart: Integer;
    OldCount: Integer;
    NewStart: Integer;
    NewCount: Integer;
    Header: string;
    Lines: TStringArray;
  end;
  TGitDiff = record
    Hunks: array of TGitDiffHunk;
  end;

  { 历史只读条目（CONTRACT §2；OID 40 hex） }
  TGitCommit = record
    Id: string;
    Message: string;
    Author: string;
    Date: string;
  end;
  TGitCommitArray = array of TGitCommit;

  { 本模块对外仓库句柄（委托 core.git，不暴露 libgit2 指针） }
  IGitRepository = interface
    ['{C8E8A1F0-1D2E-4A3B-9C4D-5E6F7A8B9C0D}']
    function IsOpen: Boolean;
    function Path: string;
    function Status: TGitStatusEntryArray;
    function Diff(const ARef: string): TGitDiff;
    function DiffEx(const AOldRef, ANewRef: string; AUnified: Integer; const APaths: array of string): TGitDiff;
    function Blame(const APath: string): TGitBlame;
    function Log(ACount: Integer): TGitCommitArray;
    function IsClean: Boolean;
    procedure Close;
  end;

{ 打开仓库；非 git 路径 / 不存在 -> EGitError }
function OpenRepository(const APath: string): IGitRepository;

{ B154: lifecycle 装配用 core 原生句柄（单例 GManager 持有，进程期有效）。
  非 git 路径 / 不存在 / 打开失败 -> EGitError（与 OpenRepository 同口径）。
  cli 不得直连 core.git（check-modules 门禁），经 workspace.restore 工厂消费。 }
function OpenCoreRepository(const APath: string): nextpas.core.git.IGitRepository;

{ 只读发现面（tui 装配点等经本包装查询仓库身份，不直连 core.git）：
  GitDiscoverRepository = 向上查找 .git，命中返回仓库根，否则 ''；
  GitIsRepository = 该路径是否在仓库内（含 worktree）。
  初始化失败等 core 异常一律收敛为 False/''（fail-closed 由调用方按
  unavailable 处理），不抛。 }
function GitDiscoverRepository(const AStartPath: string): string;
function GitIsRepository(const APath: string): Boolean;

{ B158: 主仓根归一——linked worktree 内启动时经 core.git 仓库 Path（gitdir 内
  `/worktrees/` 段）回到主仓根（托管注册表只在主仓一份；在树内 list/create/remove
  否则落空/嵌套），不 spawn git，不依赖其它 code888 单元。
  失败/统一目录尾段非 .git（bare/子模块等）→ fail-soft 回发现根。
  对照 TUI K95 common dir 归一（`ResolveProjectKeys.IdentityRoot`），cli 经工厂复用。 }
function GitMainRoot(const AStartPath: string): string;

{ 工具：TGitStatusKind -> 字符串（审计/reason） }
function GitStatusKindToStr(K: TGitStatusKind): string;

{ core 旗标 -> index/workdir 双视角分类（表序即优先级，conflicted 首位） }
function FlagToIndexKind(F: TGitStatusFlags): TGitStatusKind;
function FlagToWorkdirKind(F: TGitStatusFlags): TGitStatusKind;

implementation

uses
  nextpas.core.path,
  nextpas.core.process,
  nextpas.core.text,
  code888.workspace.worktree.util;

var
  GManager: IGitManager;

{ 单例装配（B154：OpenRepository 内嵌过程上提，core 句柄出口复用同一单例；
  进程期持有，lifecycle 接口引用仓库期间 manager 不释放） }
procedure EnsureManager;
begin
  if GManager = nil then
    GManager := NewGitManager;
  if not GManager.Initialized then
  begin
    if not GManager.Initialize then
      raise EGitError.Create('GitManager initialize failed');
  end;
end;

function GitStatusKindToStr(K: TGitStatusKind): string;
begin
  case K of
    gskNone: Result := 'none';
    gskNew: Result := 'new';
    gskModified: Result := 'modified';
    gskDeleted: Result := 'deleted';
    gskRenamed: Result := 'renamed';
    gskTypeChange: Result := 'typechange';
    gskConflicted: Result := 'conflicted';
    gskIgnored: Result := 'ignored';
  end;
end;

type
  TFlagKindMap = record
    Flag: TGitStatusFlag;
    Kind: TGitStatusKind;
  end;

const
  IndexFlagMap: array[0..5] of TFlagKindMap = (
    (Flag: gsConflicted; Kind: gskConflicted),
    (Flag: gsIndexNew; Kind: gskNew),
    (Flag: gsIndexModified; Kind: gskModified),
    (Flag: gsIndexDeleted; Kind: gskDeleted),
    (Flag: gsIndexRenamed; Kind: gskRenamed),
    (Flag: gsIndexTypeChange; Kind: gskTypeChange)
  );
  WorkdirFlagMap: array[0..6] of TFlagKindMap = (
    (Flag: gsConflicted; Kind: gskConflicted),
    (Flag: gsWtNew; Kind: gskNew),
    (Flag: gsWtModified; Kind: gskModified),
    (Flag: gsWtDeleted; Kind: gskDeleted),
    (Flag: gsWtRenamed; Kind: gskRenamed),
    (Flag: gsWtTypeChange; Kind: gskTypeChange),
    (Flag: gsIgnored; Kind: gskIgnored)
  );

function LookupFlagKind(const F: TGitStatusFlags;
  const Map: array of TFlagKindMap): TGitStatusKind;
var
  I: Integer;
begin
  for I := 0 to High(Map) do
    if Map[I].Flag in F then
      Exit(Map[I].Kind);
  Result := gskNone;
end;

function FlagToIndexKind(F: TGitStatusFlags): TGitStatusKind;
begin
  Result := LookupFlagKind(F, IndexFlagMap);
end;

function FlagToWorkdirKind(F: TGitStatusFlags): TGitStatusKind;
begin
  Result := LookupFlagKind(F, WorkdirFlagMap);
end;

{ 日期格式化：core 暂未在 base 提供 DateTimeToStr（反哺候选）。
  当前存 AuthorString 中已含的时间文本；Date 留空。 }
function CommitDateStr(D: TDateTime): string;
begin
  if D <= 0 then
    Exit('');
  { 反哺候选：core.time.FormatDateTime / core.system.sysutils.DateTimeToStr
    未登记为本模块依赖；当前诚实留空，由 AuthorString 携带时间。 }
  Result := '';
end;

type
  { code888 仓库句柄实现：委托 core.IGitRepository }
  TCode888GitRepository = class(TInterfacedObject, IGitRepository)
  private
    FCoreRepo: nextpas.core.git.IGitRepository;
    FClosed: Boolean;
    procedure EnsureOpen;
    procedure FlattenDiff(const CoreDiff: nextpas.core.git.TGitDiff;
      out ADiff: TGitDiff);
  public
    constructor Create(ACoreRepo: nextpas.core.git.IGitRepository);
    destructor Destroy; override;
    function IsOpen: Boolean;
    function Path: string;
    function Status: TGitStatusEntryArray;
    function Diff(const ARef: string): TGitDiff;
    function DiffEx(const AOldRef, ANewRef: string; AUnified: Integer; const APaths: array of string): TGitDiff;
    function Blame(const APath: string): TGitBlame;
    function Log(ACount: Integer): TGitCommitArray;
    function IsClean: Boolean;
    procedure Close;
  end;

procedure TCode888GitRepository.EnsureOpen;
begin
  if FClosed then
    raise EGitError.Create('GitRepository closed');
end;

constructor TCode888GitRepository.Create(ACoreRepo: nextpas.core.git.IGitRepository);
begin
  inherited Create;
  FCoreRepo := ACoreRepo;
  FClosed := False;
end;

destructor TCode888GitRepository.Destroy;
begin
  Close;
  inherited;
end;

function TCode888GitRepository.IsOpen: Boolean;
begin
  Result := not FClosed;
end;

function TCode888GitRepository.Path: string;
begin
  EnsureOpen;
  Result := FCoreRepo.Path;
end;

function TCode888GitRepository.Status: TGitStatusEntryArray;
var
  CoreEntries: nextpas.core.git.base.TGitStatusEntryArray;
  Filter: TGitStatusFilter;
  I: Integer;
begin
  EnsureOpen;
  Filter.IncludeUntracked := True;
  Filter.IncludeIgnored := False;
  Filter.WorkingTreeOnly := False;
  Filter.IndexOnly := False;
  CoreEntries := FCoreRepo.StatusEntries(Filter);
  Result := nil;
  SetLength(Result, Length(CoreEntries));
  for I := 0 to High(CoreEntries) do
  begin
    Result[I].Path := CoreEntries[I].Path;
    Result[I].Index := FlagToIndexKind(CoreEntries[I].Flags);
    Result[I].Workdir := FlagToWorkdirKind(CoreEntries[I].Flags);
  end;
end;

procedure TCode888GitRepository.FlattenDiff(
  const CoreDiff: nextpas.core.git.TGitDiff; out ADiff: TGitDiff);
var
  F, H, N: Integer;
begin
  ADiff.Hunks := nil;
  { 扁平化：core 按文件分组（Files[].Hunks[]），code888 契约只有 hunks 数组 }
  for F := 0 to High(CoreDiff.Files) do
    for H := 0 to High(CoreDiff.Files[F].Hunks) do
    begin
      N := Length(ADiff.Hunks);
      SetLength(ADiff.Hunks, N + 1);
      ADiff.Hunks[N].OldStart := CoreDiff.Files[F].Hunks[H].OldStart;
      ADiff.Hunks[N].OldCount := CoreDiff.Files[F].Hunks[H].OldCount;
      ADiff.Hunks[N].NewStart := CoreDiff.Files[F].Hunks[H].NewStart;
      ADiff.Hunks[N].NewCount := CoreDiff.Files[F].Hunks[H].NewCount;
      ADiff.Hunks[N].Header := CoreDiff.Files[F].Hunks[H].Header;
      ADiff.Hunks[N].Lines := CoreDiff.Files[F].Hunks[H].Lines;
    end;
end;

function TCode888GitRepository.Diff(const ARef: string): TGitDiff;
var
  Ext: nextpas.core.git.IGitRepositoryExt;
  CoreDiff: nextpas.core.git.TGitDiff;
begin
  EnsureOpen;
  { core.git IGitRepositoryExt.DiffWorkingTree：tree-to-workdir_with_index，
    非法 ref 由 core 抛 EGitError（TC-EDGE-003）。统一转 EGitError 以匹配测试对 EGitError 的精确捕获。 }
  Ext := FCoreRepo as nextpas.core.git.IGitRepositoryExt;
  try
    CoreDiff := Ext.DiffWorkingTree(ARef);
  except
    on E: EGitError do raise;
    on E: Exception do raise EGitError.Create(E.Message);
  end;
  FlattenDiff(CoreDiff, Result);
end;

function TCode888GitRepository.DiffEx(const AOldRef, ANewRef: string;
  AUnified: Integer; const APaths: array of string): TGitDiff;
var
  Ext: nextpas.core.git.IGitRepositoryExt;
  CoreDiff: nextpas.core.git.TGitDiff;
  LOpts: TGitDiffOptions;
  I: Integer;
begin
  EnsureOpen;
  LOpts := DefaultGitDiffOptions;
  if AUnified >= 0 then
    LOpts.UnifiedLines := AUnified;   { 负值 = 保持默认 3 }
  SetLength(LOpts.Paths, Length(APaths));
  for I := 0 to High(APaths) do
    LOpts.Paths[I] := APaths[I];
  Ext := FCoreRepo as nextpas.core.git.IGitRepositoryExt;
  try
    CoreDiff := Ext.DiffEx(AOldRef, ANewRef, LOpts);
  except
    on E: EGitError do raise;
    on E: Exception do raise EGitError.Create(E.Message);
  end;
  FlattenDiff(CoreDiff, Result);
end;

function TCode888GitRepository.Blame(const APath: string): TGitBlame;
var
  Ext: nextpas.core.git.IGitRepositoryExt;
begin
  EnsureOpen;
  Result.Path := APath;
  Result.Hunks := nil;
  Ext := FCoreRepo as nextpas.core.git.IGitRepositoryExt;
  Result := Ext.Blame(APath);   { core：空路径/无历史 -> 空 hunks 非异常 }
end;

function TCode888GitRepository.Log(ACount: Integer): TGitCommitArray;
var
  Ext: nextpas.core.git.IGitRepositoryExt;
  CoreCommits: nextpas.core.git.TGitCommitArray;
  I: Integer;
  C: TGitCommit;
begin
  EnsureOpen;
  Result := nil;
  if ACount <= 0 then
    Exit;
  Ext := FCoreRepo as nextpas.core.git.IGitRepositoryExt;
  try
    { RevWalk('', ACount)：'' 起点 = HEAD，新→旧 }
    CoreCommits := Ext.RevWalk('', ACount);
  except
    { 空仓库无 HEAD / 非法 HEAD -> 返回空（非异常）；core 可能抛 EGitError 或通用 Exception，统一收口 }
    Exit;
  end;
  SetLength(Result, Length(CoreCommits));
  for I := 0 to High(CoreCommits) do
  begin
    C.Id := CoreCommits[I].OIDString;
    C.Message := CoreCommits[I].ShortMessage;
    if C.Message = '' then
      C.Message := CoreCommits[I].Message;
    C.Author := CoreCommits[I].AuthorString;
    C.Date := CommitDateStr(CoreCommits[I].Time);
    Result[I] := C;
  end;
end;

function TCode888GitRepository.IsClean: Boolean;
begin
  EnsureOpen;
  Result := FCoreRepo.IsClean;
end;

procedure TCode888GitRepository.Close;
begin
  { core.IGitRepository 是接口引用，置 nil 自动释放 }
  FCoreRepo := nil;
  FClosed := True;
end;

function OpenRepository(const APath: string): IGitRepository;
var
  CoreRepo: nextpas.core.git.IGitRepository;
begin
  EnsureManager;
  if not GManager.IsRepository(APath) then
    raise EGitError.Create('Not a git repository: ' + APath);
  CoreRepo := GManager.OpenRepository(APath);
  if CoreRepo = nil then
    raise EGitError.Create('OpenRepository failed: ' + APath);
  Result := TCode888GitRepository.Create(CoreRepo);
end;

function OpenCoreRepository(const APath: string): nextpas.core.git.IGitRepository;
begin
  EnsureManager;
  if not GManager.IsRepository(APath) then
    raise EGitError.Create('Not a git repository: ' + APath);
  Result := GManager.OpenRepository(APath);
  if Result = nil then
    raise EGitError.Create('OpenRepository failed: ' + APath);
end;

function GitDiscoverRepository(const AStartPath: string): string;
begin
  Result := '';
  if AStartPath = '' then
    Exit;
  try
    if GManager = nil then
      GManager := NewGitManager;
    if not GManager.Initialized then
      if not GManager.Initialize then
        Exit;
    Result := GManager.DiscoverRepository(AStartPath);
  except
    on E: ECore do
      Result := '';
    on E: Exception do
      Result := '';
  end;
end;

function GitIsRepository(const APath: string): Boolean;
begin
  Result := GitDiscoverRepository(APath) <> '';
end;

function GitMainRoot(const AStartPath: string): string;
var
  Found, Raw, CommonAbs: string;
  Out: TProcessOutput;
begin
  Found := GitDiscoverRepository(AStartPath);
  Result := Found;
  if Found = '' then
    Exit;
  try
    { git CLI 兜底路径与 worktree 物化一致（copy/cow/remove 同款 git 可执行单点）；
      linked worktree 须 common-dir 语义，core 句柄 Path 不透传 gitdir 间接层，
      纯 Path 解析在此断裂（B158 回归实证），故保留 CLI }
    Out := RunIn(GitExecutablePath, ['rev-parse', '--git-common-dir'], Found);
    if Out.ExitCode <> 0 then
      Exit;
    Raw := TextTrim(Out.Stdout);
    if Raw = '' then
      Exit;
    { 相对输出（主仓内 `.git`）以执行目录 Found 为基准 absolutize }
    if PathIsAbs(Raw) then
      CommonAbs := Raw
    else
      CommonAbs := PathJoinN([Found, Raw]);
    { 统一 gitdir 尾段为 .git → 上收一层得主仓根；
      其余（bare/子模块 admin 等）保持发现根 fail-soft }
    if PathBase(CommonAbs) = '.git' then
      Result := PathDir(CommonAbs);
  except
    { 探测失败不阻塞：注册表按发现根读写（B158 前行为） }
  end;
end;

initialization
  GManager := nil;

finalization
  GManager := nil;

end.
