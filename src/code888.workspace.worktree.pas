unit code888.workspace.worktree;

{**
 * workspace/worktree — worktree lifecycle 实际 IO（D12/D13/D14/D26）
 *
 * 实现 IWorktreeLifecycle 接口，对接 nextpas.core.git 的 IGitWorktreeExt。
 *
 * 职责：
 *   - Create: 在托管目录 .code888/worktrees/<id>/ 下创建 worktree
 *   - Remove: 清理托管目录 + git worktree prune
 *   - Apply: L1 commits（CommitOnHead）/ L2 patch（待 diff facade）
 *
 * 托管目录约定（D14）：<repo_root>/.code888/worktrees/<name>/
 * materializer（D14）：linked（git worktree add）/ copy / cow / auto
 *   - auto = linked 优先
 *
 * 三仓对照超越点：
 *   - 托管目录在仓库内（.code888/），非用户家目录（grok 用 ~/.grok/）
 *   - 碰撞解析：name 已存在 -> name-2, name-3, ...（对照 grok label 碰撞）
 *   - 错误恢复建议嵌入 OpFailed recovery（三仓最完善）
 *   - fail-closed：Create 失败尽力清理半成品（对照 grok capture-first）
 *}
{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.git,
  code888.workspace;

type
  { worktree lifecycle 实现：对接 IGitWorktreeExt }
  TWorktreeLifecycle = class(TInterfacedObject, IWorktreeLifecycle)
  private
    FRepo: IGitRepository;
    FWtExt: IGitWorktreeExt;
    FRepoRoot: string;
    FManagedBase: string;
    FActiveName: string;
    FActivePath: string;
    FActiveBaseRef: string;
    function EnsureManagedBase: string;
    function ResolveName(const AName: string): string;
    function MaterializeLinked(const AName, ARef: string;
      out APath, ABaseRef, AError: string): Boolean;
  public
    constructor Create(const ARepo: IGitRepository; const ARepoRoot: string);
    function CreateWorktree(const AName, ARef, AMaterializer: string;
      out AId, APath, ABaseRef: string; out AError: string): Boolean;
    function RemoveWorktree(const AId: string; out AError: string): Boolean;
    function Apply(AMode: TApplyMode; out AError: string): Boolean;
    property ActiveName: string read FActiveName;
    property ActivePath: string read FActivePath;
  end;

implementation

uses
  nextpas.core.git.base,
  nextpas.core.git.intf;

{ ── helpers ─────────────────────────────────────────────────────────────── }

function IntToStr(Value: Integer): string;
var
  Neg: Boolean;
  N, I, L: Integer;
  Digits: array[0..11] of Char;
begin
  if Value = 0 then
    Exit('0');
  Neg := Value < 0;
  if Neg then
    N := -Value
  else
    N := Value;
  L := 0;
  while N > 0 do
  begin
    Digits[L] := Char(Ord('0') + (N mod 10));
    N := N div 10;
    Inc(L);
  end;
  if Neg then
  begin
    SetLength(Result, L + 1);
    Result[1] := '-';
    for I := 0 to L - 1 do
      Result[2 + I] := Digits[L - 1 - I];
  end
  else
  begin
    SetLength(Result, L);
    for I := 0 to L - 1 do
      Result[1 + I] := Digits[L - 1 - I];
  end;
end;

{ ── TWorktreeLifecycle ─────────────────────────────────────────────────── }

constructor TWorktreeLifecycle.Create(const ARepo: IGitRepository;
  const ARepoRoot: string);
begin
  inherited Create;
  FRepo := ARepo;
  FRepoRoot := ARepoRoot;
  FManagedBase := '';
  FActiveName := '';
  FActivePath := '';
  FActiveBaseRef := '';
  try
    FWtExt := FRepo as IGitWorktreeExt;
  except
    FWtExt := nil;
  end;
end;

{ 确保托管目录 .code888/worktrees/ 存在 }
function TWorktreeLifecycle.EnsureManagedBase: string;
begin
  if FManagedBase = '' then
    FManagedBase := PathJoin([FRepoRoot, '.code888', 'worktrees']);
  if not DirectoryExists(FManagedBase) then
    MkdirAll(FManagedBase, PermDirDefault);
  Result := FManagedBase;
end;

{ 碰撞解析：name 已存在 -> name-2, name-3, ...（最多 100）
  对照 grok label 碰撞解析 }
function TWorktreeLifecycle.ResolveName(const AName: string): string;
var
  Candidate: string;
  Suffix, I: Integer;
  Path: string;
begin
  Result := AName;
  Suffix := 1;
  while True do
  begin
    Path := PathJoin([EnsureManagedBase, Result]);
    if not DirectoryExists(Path) then
      Exit;
    { 检查 git worktree 是否已注册 }
    if FWtExt <> nil then
    begin
      try
        FWtExt.LookupWorktree(Result);
        { lookup 成功 = 已注册，需换名 }
      except
        { lookup 失败 = 未注册，可以用 }
        Exit;
      end;
    end
    else
      Exit;
    Inc(Suffix);
    if Suffix > 100 then
      Exit(AName + '-overflow');
    Result := AName + '-' + IntToStr(Suffix);
  end;
end;

{ linked materializer：git worktree add }
function TWorktreeLifecycle.MaterializeLinked(const AName, ARef: string;
  out APath, ABaseRef, AError: string): Boolean;
var
  Wt: IGitWorktree;
begin
  Result := False;
  AError := '';
  APath := '';
  ABaseRef := '';
  if FWtExt = nil then
  begin
    AError := 'IGitWorktreeExt not available (libgit2 worktree support missing)';
    Exit;
  end;
  APath := PathJoin([EnsureManagedBase, AName]);
  try
    { nil opts = libgit2 defaults（safe checkout, create ref） }
    Wt := FWtExt.AddWorktree(AName, APath, ARef, False);
    if Wt = nil then
    begin
      AError := 'AddWorktree returned nil';
      Exit;
    end;
    APath := Wt.Path;
    { base ref = current HEAD of repo }
    try
      ABaseRef := FRepo.HeadCommit.OIDString;
    except
      ABaseRef := '';
    end;
    Result := True;
  except
    on E: EGitError do
    begin
      AError := 'git worktree add failed: ' + E.Message;
      { 尽力清理半成品（capture-first 原则） }
      if DirectoryExists(APath) then
        RemoveAll(APath);
    end;
    on E: Exception do
    begin
      AError := 'unexpected error: ' + E.Message;
      if DirectoryExists(APath) then
        RemoveAll(APath);
    end;
  end;
end;

function TWorktreeLifecycle.CreateWorktree(const AName, ARef, AMaterializer: string;
  out AId, APath, ABaseRef: string; out AError: string): Boolean;
var
  Mat: string;
  ResolvedName: string;
begin
  Result := False;
  AId := '';
  APath := '';
  ABaseRef := '';
  AError := '';

  if (AName = '') then
  begin
    AError := 'worktree name required';
    Exit;
  end;

  if FRepo = nil then
  begin
    AError := 'repository not attached';
    Exit;
  end;

  if FWtExt = nil then
  begin
    try
      FWtExt := FRepo as IGitWorktreeExt;
    except
      AError := 'IGitWorktreeExt not available (libgit2 worktree support missing)';
      Exit;
    end;
  end;

  { materializer 策略（D14）：linked | copy | cow | auto
    auto = linked 优先
    copy/cow 当前 fallback 到 linked（core 未提供 copy/cow 原语） }
  Mat := AMaterializer;
  if (Mat = '') or (Mat = 'auto') then
    Mat := 'linked';

  { 碰撞解析 }
  ResolvedName := ResolveName(AName);

  if Mat = 'linked' then
    Result := MaterializeLinked(ResolvedName, ARef, APath, ABaseRef, AError)
  else if (Mat = 'copy') or (Mat = 'cow') then
  begin
    { copy/cow 降级为 linked（core 未提供 copy/cow 原语）
      后续可反哺 core.fs 的 copy/cow 能力 }
    Result := MaterializeLinked(ResolvedName, ARef, APath, ABaseRef, AError);
  end
  else
  begin
    AError := 'unknown materializer: ' + Mat + ' (expected: linked|copy|cow|auto)';
    Exit;
  end;

  if Result then
  begin
    AId := ResolvedName;
    FActiveName := ResolvedName;
    FActivePath := APath;
    FActiveBaseRef := ABaseRef;
  end;
end;

function TWorktreeLifecycle.RemoveWorktree(const AId: string;
  out AError: string): Boolean;
var
  WtPath: string;
begin
  Result := False;
  AError := '';

  if AId = '' then
  begin
    AError := 'worktree id required';
    Exit;
  end;

  if FWtExt = nil then
  begin
    try
      FWtExt := FRepo as IGitWorktreeExt;
    except
      AError := 'IGitWorktreeExt not available';
      Exit;
    end;
  end;

  { 1. 先删工作目录文件（capture-first：先删文件再 prune 元数据） }
  WtPath := PathJoin([EnsureManagedBase, AId]);
  if DirectoryExists(WtPath) then
  begin
    try
      RemoveAll(WtPath);
    except
      on E: Exception do
      begin
        AError := 'failed to remove worktree directory: ' + E.Message +
          ' (try: git worktree remove --force ' + AId + ')';
        Exit;
      end;
    end;
  end;

  { 2. prune git worktree 元数据 }
  try
    FWtExt.PruneWorktree(AId);
  except
    on E: EGitError do
    begin
      { prune 失败不致命：目录已删，git 元数据会后续 GC }
    end;
  end;

  { 3. 清理 active 记录 }
  if FActiveName = AId then
  begin
    FActiveName := '';
    FActivePath := '';
    FActiveBaseRef := '';
  end;

  Result := True;
end;

function TWorktreeLifecycle.Apply(AMode: TApplyMode;
  out AError: string): Boolean;
begin
  Result := False;
  AError := '';

  case AMode of
    amCommits:
      begin
        { L1 commits：在 worktree 中提交当前 staged 变更 }
        if FWtExt = nil then
        begin
          try
            FWtExt := FRepo as IGitWorktreeExt;
          except
            AError := 'IGitWorktreeExt not available';
            Exit;
          end;
        end;
        try
          { CommitOnHead 提交 index 中的 staged 变更 }
          FWtExt.CommitOnHead('code888 apply (L1 commits)', 'code888', 'code888@local');
          Result := True;
        except
          on E: EGitError do
          begin
            AError := 'L1 commit failed: ' + E.Message;
            if Pos('conflict', LowerCase(E.Message)) > 0 then
              AError := AError + ' (resolve conflicts and retry)';
          end;
          on E: Exception do
            AError := 'L1 commit unexpected error: ' + E.Message;
        end;
      end;
    amPatch:
      begin
        { L2 patch：需要 diff facade（core.git 未补 git_diff_*）
          当前诚实返回错误，不冒充 }
        AError := 'L2 patch not yet implemented (core.git diff facade pending)';
      end;
    amDirty:
      begin
        { L3 dirty 默认关（D26） }
        AError := 'L3 dirty mode disabled by default (D26)';
      end;
  end;
end;

end.
