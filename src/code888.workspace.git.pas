unit code888.workspace.git;

{**
 * workspace/git — nextpas.core.git 之上的只读结构化语义（D11）
 * 只 uses nextpas.core.git；不直链 libgit2；不 chdir；不 lifecycle。
 * Diff/Log 走 core IGitRepositoryExt（DiffWorkingTreeEx/DiffWithOptions/RevWalk）。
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

  { Diff 结构（T2 分片：Files 一等 + Hunks 扁平兼容视图；
    Files[] 对齐 core TGitDiffFile 展示子集，不泄漏 libgit2 类型） }
  TGitDiffHunk = record
    OldStart: Integer;
    OldCount: Integer;
    NewStart: Integer;
    NewCount: Integer;
    Header: string;
    Lines: TStringArray;
  end;
  { 文件分片：OldPath/NewPath/Status/Additions/Deletions/Hunks。
    Status 复用 core.git.base TGitDiffStatus（facade 类型，非 libgit2）。 }
  TGitDiffFile = record
    OldPath: string;
    NewPath: string;
    Status: TGitDiffStatus;
    Additions: Integer;
    Deletions: Integer;
    Hunks: array of TGitDiffHunk;
  end;
  TGitDiffFileArray = array of TGitDiffFile;
  TGitDiff = record
    Files: TGitDiffFileArray;
    { 扁平兼容视图：Files[].Hunks[] 拼接，新代码用 Files }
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

  { T7.4 L2：单行 blame 归属（作者/摘要来自 CommitByHash；Found=False 表示
    该行无归属/文件无历史/非仓库，调用方 fail-soft）。 }
  TGitBlameLineInfo = record
    Found: Boolean;
    CommitId: string;    { 40-hex }
    Author: string;      { core AuthorString: "Name <email> time" }
    Summary: string;     { core ShortMessage }
  end;

  { 本模块对外仓库句柄（委托 core.git，不暴露 libgit2 指针） }
  IGitRepository = interface
    ['{C8E8A1F0-1D2E-4A3B-9C4D-5E6F7A8B9C0D}']
    function IsOpen: Boolean;
    function Path: string;
    function Status: TGitStatusEntryArray;
    function Diff(const ARef: string): TGitDiff;
    function DiffEx(const AOldRef, ANewRef: string; AUnified: Integer; const APaths: array of string): TGitDiff;
    { 工作区 diff（`git diff <ref>` 语义：ref vs 工作区 + index），
      unified 行数/路径过滤可配；gutter 标记用 unified=0 + 单文件过滤。 }
    function DiffWorkdir(const ARef: string; AUnified: Integer;
      const APaths: array of string): TGitDiff;
    function Blame(const APath: string): TGitBlame;
    { 单行归属（ALine 1-based）：一次全文件 blame + 按 commit 取作者/摘要。
      无历史/越界/坏路径 → False；不抛（后端错误收敛为 False）。 }
    function BlameLine(const APath: string; ALine: Integer;
      out AInfo: TGitBlameLineInfo): Boolean;
    function Log(ACount: Integer): TGitCommitArray;
    function IsClean: Boolean;
    { T8 只读透出：core IGitRepository.CurrentBranch 薄透；空仓返回 ''，
      detached 返回 core 短名（libgit2 语义 'HEAD'），不抛；
      Closed 句柄再调 → EGitError（前缀 closed:）。 }
    function CurrentBranch: string;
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

{ B158: 主仓根归一——linked worktree 内启动时经 gitfile 内
  `/worktrees/` 段纯 Path 解析回到主仓根（托管注册表只在主仓一份；在树内
  list/create/remove 否则落空/嵌套），不 spawn git，不依赖其它 code888 单元。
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
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.text;

{ gitfile 主根归一（零进程/零 code888 依赖：与 session.project.WorktreeIdentityRoot
  同源解析——gitdir: 行 + /worktrees/ 容器锚定；submodule 的 modules 路径无此
  标记故不归一；悬空/非 gitfile 返回 '' 由调用方 fail-soft）。 }
function WorktreeIdentityRootOfGitFile(const AGitFile: string): string;
var
  S, GD: string;
  P, J: Integer;
begin
  Result := '';
  if not IsFile(AGitFile) then
    Exit;
  S := Trim(ReadFileText(AGitFile));
  if Copy(S, 1, 7) <> 'gitdir:' then
    Exit;
  GD := Trim(Copy(S, 8));
  if GD = '' then
    Exit;
  if not PathIsAbs(GD) then
    GD := PathJoin2(PathDir(AGitFile), GD);
  GD := PathTrimSep(GD);
  P := 0;
  for J := Length(GD) - Length('/worktrees/') + 1 downto 1 do
    if Copy(GD, J, Length('/worktrees/')) = '/worktrees/' then
    begin
      P := J;
      Break;
    end;
  if (P < 5) or (Copy(GD, P - 4, 4) <> '.git') then
    Exit;
  for J := P + Length('/worktrees/') to Length(GD) do
    if GD[J] = '/' then
      Exit;
  GD := Copy(GD, 1, P - 1);
  if PathBase(GD) = '.git' then
    Result := PathDir(GD)
  else
    Result := GD;
end;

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
      raise EGitError.Create('backend: GitManager initialize failed');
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
    function DiffWorkdir(const ARef: string; AUnified: Integer;
      const APaths: array of string): TGitDiff;
    function Blame(const APath: string): TGitBlame;
    function BlameLine(const APath: string; ALine: Integer;
      out AInfo: TGitBlameLineInfo): Boolean;
    function Log(ACount: Integer): TGitCommitArray;
    function IsClean: Boolean;
    function CurrentBranch: string;
    procedure Close;
  end;

procedure TCode888GitRepository.EnsureOpen;
begin
  if FClosed then
    raise EGitError.Create('closed: GitRepository closed');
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
  try
    Result := FCoreRepo.Path;
  except
    on E: EGitError do
      if (Pos('backend:', E.Message) = 1) or (Pos('closed:', E.Message) = 1) then
        raise
      else
        raise EGitError.Create('backend: ' + E.Message);
    on E: Exception do raise EGitError.Create('backend: ' + E.Message);
  end;
end;

function TCode888GitRepository.Status: TGitStatusEntryArray;
var
  Ext: nextpas.core.git.IGitRepositoryExt;
  CoreEntries: nextpas.core.git.base.TGitStatusEntryArray;
  Filter: TGitStatusFilter;
  I: Integer;
begin
  EnsureOpen;
  { T2：经 StatusDetailed 单源；DefaultGitStatusFilter
    （untracked 计入、ignored 不计入，双轴全扫）与 IsClean 同一单源。
    core 异常一律收敛 backend 前缀（Status 无 ref 参数，不用 invalid-ref；
    Closed 已由 EnsureOpen 前置）。 }
  Filter := DefaultGitStatusFilter;
  try
    Ext := FCoreRepo as nextpas.core.git.IGitRepositoryExt;
    CoreEntries := Ext.StatusDetailed(Filter);
  except
    on E: EGitError do
      if (Pos('backend:', E.Message) = 1) or (Pos('closed:', E.Message) = 1) then
        raise
      else
        raise EGitError.Create('backend: ' + E.Message);
    on E: Exception do raise EGitError.Create('backend: ' + E.Message);
  end;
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
  F, H, Total, Idx: Integer;
begin
  { T2：Files 一等分片 + Hunks 扁平兼容视图；两次单次 SetLength 预分配 }
  SetLength(ADiff.Files, Length(CoreDiff.Files));
  Total := 0;
  for F := 0 to High(CoreDiff.Files) do
    Total := Total + Length(CoreDiff.Files[F].Hunks);
  SetLength(ADiff.Hunks, Total);
  Idx := 0;
  for F := 0 to High(CoreDiff.Files) do
  begin
    ADiff.Files[F].OldPath := CoreDiff.Files[F].OldPath;
    ADiff.Files[F].NewPath := CoreDiff.Files[F].NewPath;
    ADiff.Files[F].Status := CoreDiff.Files[F].Status;
    ADiff.Files[F].Additions := CoreDiff.Files[F].Additions;
    ADiff.Files[F].Deletions := CoreDiff.Files[F].Deletions;
    SetLength(ADiff.Files[F].Hunks, Length(CoreDiff.Files[F].Hunks));
    for H := 0 to High(CoreDiff.Files[F].Hunks) do
    begin
      ADiff.Files[F].Hunks[H].OldStart := CoreDiff.Files[F].Hunks[H].OldStart;
      ADiff.Files[F].Hunks[H].OldCount := CoreDiff.Files[F].Hunks[H].OldCount;
      ADiff.Files[F].Hunks[H].NewStart := CoreDiff.Files[F].Hunks[H].NewStart;
      ADiff.Files[F].Hunks[H].NewCount := CoreDiff.Files[F].Hunks[H].NewCount;
      ADiff.Files[F].Hunks[H].Header := CoreDiff.Files[F].Hunks[H].Header;
      ADiff.Files[F].Hunks[H].Lines := CoreDiff.Files[F].Hunks[H].Lines;
      ADiff.Hunks[Idx].OldStart := CoreDiff.Files[F].Hunks[H].OldStart;
      ADiff.Hunks[Idx].OldCount := CoreDiff.Files[F].Hunks[H].OldCount;
      ADiff.Hunks[Idx].NewStart := CoreDiff.Files[F].Hunks[H].NewStart;
      ADiff.Hunks[Idx].NewCount := CoreDiff.Files[F].Hunks[H].NewCount;
      ADiff.Hunks[Idx].Header := CoreDiff.Files[F].Hunks[H].Header;
      ADiff.Hunks[Idx].Lines := CoreDiff.Files[F].Hunks[H].Lines;
      Inc(Idx);
    end;
  end;
end;

function TCode888GitRepository.Diff(const ARef: string): TGitDiff;
var
  Ext: nextpas.core.git.IGitRepositoryExt;
  CoreDiff: nextpas.core.git.TGitDiff;
begin
  EnsureOpen;
  { T2：经 DiffWorkingTreeEx + DefaultGitDiffOptions；非法 ref 由 core 抛
    EGitError，转 invalid-ref 前缀（TC-EDGE-003）。 }
  Ext := FCoreRepo as nextpas.core.git.IGitRepositoryExt;
  try
    CoreDiff := Ext.DiffWorkingTreeEx(ARef, DefaultGitDiffOptions);
  except
    on E: EGitError do raise EGitError.Create('invalid-ref: ' + E.Message);
    on E: Exception do raise EGitError.Create('backend: ' + E.Message);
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
    CoreDiff := Ext.DiffWithOptions(AOldRef, ANewRef, LOpts);
  except
    on E: EGitError do raise EGitError.Create('invalid-ref: ' + E.Message);
    on E: Exception do raise EGitError.Create('backend: ' + E.Message);
  end;
  FlattenDiff(CoreDiff, Result);
end;

function TCode888GitRepository.DiffWorkdir(const ARef: string;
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
    LOpts.UnifiedLines := AUnified;
  SetLength(LOpts.Paths, Length(APaths));
  for I := 0 to High(APaths) do
    LOpts.Paths[I] := APaths[I];
  Ext := FCoreRepo as nextpas.core.git.IGitRepositoryExt;
  try
    CoreDiff := Ext.DiffWorkingTreeEx(ARef, LOpts);
  except
    on E: EGitError do raise EGitError.Create('invalid-ref: ' + E.Message);
    on E: Exception do raise EGitError.Create('backend: ' + E.Message);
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
  { core：空路径/无历史 -> 空 hunks 非异常；其余后端失败收敛 backend 前缀，
    不向调用方泄漏裸异常（与 Diff/Log/CurrentBranch 同口径）。 }
  try
    Ext := FCoreRepo as nextpas.core.git.IGitRepositoryExt;
    Result := Ext.Blame(APath);
  except
    on E: EGitError do
      if (Pos('backend:', E.Message) = 1) or (Pos('closed:', E.Message) = 1) then
        raise
      else
        raise EGitError.Create('backend: ' + E.Message);
    on E: Exception do raise EGitError.Create('backend: ' + E.Message);
  end;
end;

function TCode888GitRepository.BlameLine(const APath: string; ALine: Integer;
  out AInfo: TGitBlameLineInfo): Boolean;
var
  LBlame: TGitBlame;
  LCommit: nextpas.core.git.IGitCommit;
  LId: string;
  I: Integer;
begin
  AInfo := Default(TGitBlameLineInfo);
  Result := False;
  if (APath = '') or (ALine <= 0) then
    Exit;
  try
    LBlame := Blame(APath);
    LId := '';
    for I := 0 to System.High(LBlame.Hunks) do
      if (ALine >= LBlame.Hunks[I].FinalStartLine) and
        (ALine < LBlame.Hunks[I].FinalStartLine +
          LBlame.Hunks[I].LinesInHunk) then
      begin
        LId := LBlame.Hunks[I].FinalCommitId;
        Break;
      end;
    if LId = '' then
      Exit;
    LCommit := FCoreRepo.CommitByHash(LId);
    if LCommit = nil then
      Exit;
    AInfo.Found := True;
    AInfo.CommitId := LId;
    AInfo.Author := LCommit.AuthorString;
    AInfo.Summary := LCommit.ShortMessage;
    Result := True;
  except
    AInfo := Default(TGitBlameLineInfo);
    Result := False;
  end;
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
  { T3：ACount<=0 返空保持；空仓无 HEAD 返空保持；其余 RevWalk 异常转
    EGitError 前缀 backend（空与错可分）。过渡版号 v0.9：Log 失败由静默
    空数组收紧为抛错。判据统一为 RevWalk 结果（不借 IsEmpty 探针：
    坏 HEAD 下 IsEmpty 亦错/亦真，不可作空/错判据）。 }
  try
    { 'HEAD' 显式起点（libgit2/native 双后端一致；'' 在 native 拒）。新→旧 }
    CoreCommits := Ext.RevWalk('HEAD', ACount);
  except
    on E: EGitError do
    begin
      if Pos('backend:', E.Message) = 1 then
        raise;
      { 空仓 RevWalk 返空不抛：core libgit2 后端已按 head_unborn 收敛为空
        历史（跨 libgit2 1.7/1.9）；native 后端无 HEAD 抛错但 IsEmpty=True
        可验：此处 EGitError 仍须二分。IsEmpty 探针自错（坏 HEAD）→ 直转
        backend；IsEmpty=True → 返空；否则抛 backend。 }
      try
        if FCoreRepo.IsEmpty then
          Exit;
      except
        on E2: EGitError do raise EGitError.Create('backend: ' + E2.Message);
        on E2: Exception do raise EGitError.Create('backend: ' + E2.Message);
      end;
      raise EGitError.Create('backend: ' + E.Message);
    end;
    on E: Exception do raise EGitError.Create('backend: ' + E.Message);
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
var
  Ext: nextpas.core.git.IGitRepositoryExt;
begin
  { T3 冻结：untracked 计入 dirty、ignored 不计入、staged 计入。
    实测 core IsClean 与默认 filter 不同口径（libgit2 后端 IsClean 经
    Status 字符串表计入 ignored：ignored-only 时 Status=1/Detail=0/
    IsClean=False），故显式组装 DefaultGitStatusFilter 走 StatusDetailed，
    不直委托 core IsClean。core 异常收敛 backend 前缀（与 Status 同口径）。 }
  EnsureOpen;
  try
    Ext := FCoreRepo as nextpas.core.git.IGitRepositoryExt;
    Result := Length(Ext.StatusDetailed(DefaultGitStatusFilter)) = 0;
  except
    on E: EGitError do
      if (Pos('backend:', E.Message) = 1) or (Pos('closed:', E.Message) = 1) then
        raise
      else
        raise EGitError.Create('backend: ' + E.Message);
    on E: Exception do raise EGitError.Create('backend: ' + E.Message);
  end;
end;

function TCode888GitRepository.CurrentBranch: string;
begin
  { T8 只读透出：core CurrentBranch 薄透；空仓 core 返回 ''；detached core
    返回 'HEAD'（libgit2 短名语义），门面如实透传不改写；
    core 抛错转 EGitError 前缀 backend（空与错可分）。 }
  EnsureOpen;
  try
    Result := FCoreRepo.CurrentBranch;
  except
    on E: EGitError do raise EGitError.Create('backend: ' + E.Message);
    on E: Exception do raise EGitError.Create('backend: ' + E.Message);
  end;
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
    raise EGitError.Create('not-a-repository: ' + APath);
  CoreRepo := GManager.OpenRepository(APath);
  if CoreRepo = nil then
    raise EGitError.Create('backend: OpenRepository failed: ' + APath);
  Result := TCode888GitRepository.Create(CoreRepo);
end;

function OpenCoreRepository(const APath: string): nextpas.core.git.IGitRepository;
begin
  EnsureManager;
  if not GManager.IsRepository(APath) then
    raise EGitError.Create('not-a-repository: ' + APath);
  Result := GManager.OpenRepository(APath);
  if Result = nil then
    raise EGitError.Create('backend: OpenRepository failed: ' + APath);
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
  Found, GitFile, IdentRoot: string;
begin
  { T5 裁决：commondir 归一经 gitfile 纯 Path 解析（零进程，与 session.project
    WorktreeIdentityRoot 同源，不 spawn git；core Discover 已含 commondir
    回链，见 nextpas.core.git.libgit2.adapter.manager 153-157）。
    linked worktree 内 <wt>/.git 为 gitfile（gitdir → 主仓 .git/worktrees/<id>），
    归一为主仓根；主仓/非 gitfile 路径回发现根；悬空 gitfile 回发现根
    （fail-soft，注册表按发现根读写为 B158 前行为）。 }
  Found := GitDiscoverRepository(AStartPath);
  Result := Found;
  if Found = '' then
    Exit;
  try
    GitFile := PathJoinN([Found, '.git']);
    if IsFile(GitFile) then
    begin
      IdentRoot := WorktreeIdentityRootOfGitFile(GitFile);
      if IdentRoot <> '' then
        Result := IdentRoot;
    end;
  except
    { 探测失败不阻塞：注册表按发现根读写（B158 前行为） }
  end;
end;

initialization
  GManager := nil;

finalization
  GManager := nil;

end.
