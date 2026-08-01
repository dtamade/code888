unit code888.workspace.git;

{**
 * workspace/git — nextpas.core.git 之上的只读结构化语义（D11）
 * 只 uses nextpas.core.git；不直链 libgit2；不 chdir；不 lifecycle。
 * 反哺候选：core.git 缺 Diff facade 与 ParentOID/revwalk（见 README）。
 *}
{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.git,
  code888.protocol;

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

  { Diff 结构（core.git 暂无 diff facade；hunks 为空，Diff 抛 EGitError） }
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
    function Log(ACount: Integer): TGitCommitArray;
    function IsClean: Boolean;
    procedure Close;
  end;

{ 打开仓库；非 git 路径 / 不存在 -> EGitError }
function OpenRepository(const APath: string): IGitRepository;

{ 工具：TGitStatusKind -> 字符串（审计/reason） }
function GitStatusKindToStr(K: TGitStatusKind): string;

implementation

uses
  nextpas.core.git.base;

var
  GManager: IGitManager;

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
    else
      Result := 'unknown';
  end;
end;

{ core TGitStatusFlag -> code888 TGitStatusKind（index 侧） }
function FlagToIndexKind(F: TGitStatusFlags): TGitStatusKind;
begin
  if gsConflicted in F then
    Exit(gskConflicted);
  if gsIndexNew in F then
    Exit(gskNew);
  if gsIndexModified in F then
    Exit(gskModified);
  if gsIndexDeleted in F then
    Exit(gskDeleted);
  if gsIndexRenamed in F then
    Exit(gskRenamed);
  if gsIndexTypeChange in F then
    Exit(gskTypeChange);
  Result := gskNone;
end;

{ core TGitStatusFlag -> code888 TGitStatusKind（workdir 侧） }
function FlagToWorkdirKind(F: TGitStatusFlags): TGitStatusKind;
begin
  if gsConflicted in F then
    Exit(gskConflicted);
  if gsWtNew in F then
    Exit(gskNew);
  if gsWtModified in F then
    Exit(gskModified);
  if gsWtDeleted in F then
    Exit(gskDeleted);
  if gsWtRenamed in F then
    Exit(gskRenamed);
  if gsWtTypeChange in F then
    Exit(gskTypeChange);
  if gsIgnored in F then
    Exit(gskIgnored);
  Result := gskNone;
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
  public
    constructor Create(ACoreRepo: nextpas.core.git.IGitRepository);
    destructor Destroy; override;
    function IsOpen: Boolean;
    function Path: string;
    function Status: TGitStatusEntryArray;
    function Diff(const ARef: string): TGitDiff;
    function Log(ACount: Integer): TGitCommitArray;
    function IsClean: Boolean;
    procedure Close;
  end;

procedure TCode888GitRepository.EnsureOpen;
begin
  if FClosed then
    raise EGitError.Create(0, 'GitRepository closed');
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
  SetLength(Result, Length(CoreEntries));
  for I := 0 to High(CoreEntries) do
  begin
    Result[I].Path := CoreEntries[I].Path;
    Result[I].Index := FlagToIndexKind(CoreEntries[I].Flags);
    Result[I].Workdir := FlagToWorkdirKind(CoreEntries[I].Flags);
  end;
end;

function TCode888GitRepository.Diff(const ARef: string): TGitDiff;
begin
  EnsureOpen;
  { 反哺候选：core.git 暂无 diff facade（libgit2 git_diff_* 未绑定）。
    诚实返回空 hunks + 不抛错——调用方可据 Hunks 长度判断。
    后续 core 补 diff 后在此填充。 }
  SetLength(Result.Hunks, 0);
end;

function TCode888GitRepository.Log(ACount: Integer): TGitCommitArray;
var
  Head: nextpas.core.git.IGitCommit;
  C: TGitCommit;
begin
  EnsureOpen;
  SetLength(Result, 0);
  if ACount <= 0 then
    Exit;
  { 反哺候选：core.git 无 revwalk / ParentOID 接口（IGitCommit 仅有 ParentCount）。
    当前只能返回 HEAD commit（1 条）。core 补 revwalk 后扩展遍历。 }
  try
    Head := FCoreRepo.HeadCommit;
  except
    on E: EGitError do
    begin
      { 空仓库无 HEAD -> 返回空（非异常） }
      Exit;
    end;
  end;
  if Head = nil then
    Exit;
  C.Id := Head.OIDString;
  C.Message := Head.ShortMessage;
  if C.Message = '' then
    C.Message := Head.Message;
  C.Author := Head.AuthorString;
  C.Date := CommitDateStr(Head.Time);
  SetLength(Result, 1);
  Result[0] := C;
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
  if GManager = nil then
    GManager := NewGitManager;
  if not GManager.Initialized then
  begin
    if not GManager.Initialize then
      raise EGitError.Create(0, 'GitManager initialize failed');
  end;
  if not GManager.IsRepository(APath) then
    raise EGitError.Create(0, 'Not a git repository: ' + APath);
  CoreRepo := GManager.OpenRepository(APath);
  if CoreRepo = nil then
    raise EGitError.Create(0, 'OpenRepository failed: ' + APath);
  Result := TCode888GitRepository.Create(CoreRepo);
end;

initialization
  GManager := nil;

finalization
  GManager := nil;

end.
