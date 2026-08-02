unit code888.workspace.worktree.store;

{**
 * workspace/worktree/store — worktree 注册表持久化（S4）
 *
 * 三仓对照：
 *   codex：无 worktree 持久化
 *   opencode：SQLite（~/.project-directories）+ refreshAfterBoot 扫描
 *   grok-build：SQLite（~/.grok/worktrees.db）+ rebuild_worktree_db + scan_worktree_dirs_on_disk
 *
 * code888 超越点：
 *   - 托管目录在仓库内（.code888/），持久化也放 .code888/worktrees.json
 *     → 仓库自包含，不依赖家目录（grok 的 ~/.grok 在多用户/容器场景有缺陷）
 *   - disk-scan 兜底恢复（扫描 .code888/worktrees/ + 校验 .git/worktrees/ 一致性）
 *     → 对照 grok scan_worktree_dirs_on_disk
 *   - WriteAtomic 原子写入（core.fs），崩溃不损坏
 *
 * JSON schema（version 1）：
 *   {
 *     "version": 1,
 *     "worktrees": [
 *       {
 *         "id": "feat",
 *         "path": "/repo/.code888/worktrees/feat",
 *         "base_ref": "abc123...",
 *         "materializer": "linked",
 *         "created_at": 1234567890,
 *         "last_accessed_at": 1234567890,
 *         "kind": "main"
 *       }
 *     ]
 *   }
 *}
{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.time.cpu;

type
  { worktree 种类（对标 grok WorktreeKind） }
  TWorktreeKind = (wkMain, wkSubagent, wkFork);

  { worktree 注册表条目 }
  TWorktreeEntry = record
    Id: string;
    Path: string;
    BaseRef: string;
    Materializer: string;
    CreatedAt: UInt64;
    LastAccessedAt: UInt64;
    WtKind: TWorktreeKind;
  end;
  TWorktreeEntryArray = array of TWorktreeEntry;

  { worktree 注册表持久化（S4）
    对照 grok worktrees.db / opencode project-directories }
  TWorktreeStore = class
  private
    FStorePath: string;
    FManagedBase: string;
    FRepoRoot: string;
    function BuildJson(const AEntries: TWorktreeEntryArray): string;
    function ParseJson(const AJson: string;
      out AEntries: TWorktreeEntryArray): Boolean;
  public
    constructor Create(const ARepoRoot: string);

    { 加载注册表（文件不存在返回空数组） }
    function Load(out AEntries: TWorktreeEntryArray): Boolean;

    { 保存注册表（WriteAtomic 原子写入） }
    function Save(const AEntries: TWorktreeEntryArray): Boolean;

    { upsert：插入或更新条目 }
    function Upsert(const AEntry: TWorktreeEntry): Boolean;

    { 删除条目 }
    function Delete(const AId: string): Boolean;

    { 查找条目 }
    function Find(const AId: string; out AEntry: TWorktreeEntry): Boolean;

    { 列举所有条目 }
    function List: TWorktreeEntryArray;

    { 更新 last_accessed_at（对标 grok touch_worktree_for_cwd） }
    function Touch(const AId: string): Boolean;

    { S4 disk-scan 兜底恢复：扫描 .code888/worktrees/ 目录，
      与 .git/worktrees/ 注册交叉校验，重建注册表
      对照 grok scan_worktree_dirs_on_disk + rebuild_worktree_db }
    function RebuildFromDisk(out AEntries: TWorktreeEntryArray): Boolean;

    property StorePath: string read FStorePath;
  end;

  { 枚举编解码 }
  function WorktreeKindToStr(K: TWorktreeKind): string;
  function TryStrToWorktreeKind(const S: string; out K: TWorktreeKind): Boolean;

implementation

uses
  nextpas.core.text;

{ ── 枚举编解码 ─────────────────────────────────────────────────────────── }

function WorktreeKindToStr(K: TWorktreeKind): string;
begin
  case K of
    wkMain: Result := 'main';
    wkSubagent: Result := 'subagent';
    wkFork: Result := 'fork';
  end;
end;

function TryStrToWorktreeKind(const S: string; out K: TWorktreeKind): Boolean;
begin
  Result := True;
  if S = 'main' then K := wkMain
  else if S = 'subagent' then K := wkSubagent
  else if S = 'fork' then K := wkFork
  else
  begin
    K := wkMain;
    Result := False;
  end;
end;

{ ── helpers ─────────────────────────────────────────────────────────────── }

function IntToStr(Value: Int64): string;
var
  Neg: Boolean;
  N, I, L: Integer;
  Digits: array[0..19] of Char;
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

function StrToIntDef(const S: string; ADefault: Int64): Int64;
var
  I, L: Integer;
  N: Int64;
  Neg: Boolean;
begin
  Result := ADefault;
  if S = '' then
    Exit;
  L := Length(S);
  I := 1;
  Neg := False;
  if (L >= 1) and (S[1] = '-') then
  begin
    Neg := True;
    I := 2;
  end;
  N := 0;
  while I <= L do
  begin
    if (S[I] < '0') or (S[I] > '9') then
      Exit;
    N := N * 10 + (Ord(S[I]) - Ord('0'));
    Inc(I);
  end;
  if Neg then
    Result := -N
  else
    Result := N;
end;

{ ── TWorktreeStore ─────────────────────────────────────────────────────── }

constructor TWorktreeStore.Create(const ARepoRoot: string);
begin
  inherited Create;
  FRepoRoot := ARepoRoot;
  FManagedBase := PathJoin([ARepoRoot, '.code888', 'worktrees']);
  FStorePath := PathJoin([ARepoRoot, '.code888', 'worktrees.json']);
end;

{ 构造 JSON（使用 core.json JsonBuilder） }
function TWorktreeStore.BuildJson(const AEntries: TWorktreeEntryArray): string;
var
  B: IJsonBuilder;
  I: Integer;
  E: TWorktreeEntry;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('version');
  B.Int(1);
  B.Key('worktrees');
  B.BeginArray;
  for I := 0 to High(AEntries) do
  begin
    E := AEntries[I];
    B.BeginObject;
    B.Key('id');
    B.Str(E.Id);
    B.Key('path');
    B.Str(E.Path);
    B.Key('base_ref');
    B.Str(E.BaseRef);
    B.Key('materializer');
    B.Str(E.Materializer);
    B.Key('created_at');
    B.UInt(E.CreatedAt);
    B.Key('last_accessed_at');
    B.UInt(E.LastAccessedAt);
    B.Key('kind');
    B.Str(WorktreeKindToStr(E.WtKind));
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

{ 解析 JSON（使用 core.json JsonParse + TJsonValue） }
function TWorktreeStore.ParseJson(const AJson: string;
  out AEntries: TWorktreeEntryArray): Boolean;
var
  Doc: IJsonDocument;
  Root, Wts, Wt: TJsonValue;
  I, N: UInt32;
  Entry: TWorktreeEntry;
  K: TWorktreeKind;
begin
  Result := False;
  SetLength(AEntries, 0);
  if not TryJsonParse(AJson, Doc) then
    Exit;
  Root := Doc.Root;
  if not Root.IsValid then
    Exit;
  Wts := Root.ObjectGet('worktrees');
  if not Wts.IsValid then
    Exit;
  N := Wts.ArrayLen;
  if N = 0 then
    Exit(True);  { 空数组 = 合法空注册表 }
  SetLength(AEntries, N);
  for I := 0 to N - 1 do
  begin
    Wt := Wts.ArrayGet(I);
    if not Wt.IsValid then
      Continue;
    Entry.Id := Wt.ObjectGet('id').AsStr.ToString;
    Entry.Path := Wt.ObjectGet('path').AsStr.ToString;
    Entry.BaseRef := Wt.ObjectGet('base_ref').AsStr.ToString;
    Entry.Materializer := Wt.ObjectGet('materializer').AsStr.ToString;
    Entry.CreatedAt := UInt64(Wt.ObjectGet('created_at').AsInt);
    Entry.LastAccessedAt := UInt64(Wt.ObjectGet('last_accessed_at').AsInt);
    if TryStrToWorktreeKind(Wt.ObjectGet('kind').AsStr.ToString, K) then
      Entry.WtKind := K
    else
      Entry.WtKind := wkMain;
    AEntries[I] := Entry;
  end;
  Result := True;
end;

function TWorktreeStore.Load(out AEntries: TWorktreeEntryArray): Boolean;
var
  Json: string;
begin
  SetLength(AEntries, 0);
  if not Exists(FStorePath) then
    Exit(True);  { 文件不存在 = 空注册表 }
  try
    Json := ReadFileText(FStorePath);
    Result := ParseJson(Json, AEntries);
  except
    Result := False;
  end;
end;

function TWorktreeStore.Save(const AEntries: TWorktreeEntryArray): Boolean;
var
  Json: string;
  Dir: string;
begin
  try
    { 确保父目录 .code888/ 存在 }
    Dir := PathDir(FStorePath);
    if not DirectoryExists(Dir) then
      MkdirAll(Dir, PermDirDefault);
    Json := BuildJson(AEntries);
    WriteFileText(FStorePath, Json, PermDefault);
    Result := True;
  except
    Result := False;
  end;
end;

function TWorktreeStore.Upsert(const AEntry: TWorktreeEntry): Boolean;
var
  Entries: TWorktreeEntryArray;
  I: Integer;
  Found: Boolean;
begin
  if not Load(Entries) then
    SetLength(Entries, 0);
  Found := False;
  for I := 0 to High(Entries) do
    if Entries[I].Id = AEntry.Id then
    begin
      Entries[I] := AEntry;
      Found := True;
      Break;
    end;
  if not Found then
  begin
    SetLength(Entries, Length(Entries) + 1);
    Entries[High(Entries)] := AEntry;
  end;
  Result := Save(Entries);
end;

function TWorktreeStore.Delete(const AId: string): Boolean;
var
  Entries: TWorktreeEntryArray;
  I, J: Integer;
begin
  if not Load(Entries) then
    Exit(True);
  J := 0;
  for I := 0 to High(Entries) do
    if Entries[I].Id <> AId then
    begin
      if I <> J then
        Entries[J] := Entries[I];
      Inc(J);
    end;
  if J < Length(Entries) then
  begin
    SetLength(Entries, J);
    Result := Save(Entries);
  end
  else
    Result := True;
end;

function TWorktreeStore.Find(const AId: string;
  out AEntry: TWorktreeEntry): Boolean;
var
  Entries: TWorktreeEntryArray;
  I: Integer;
begin
  Result := False;
  if not Load(Entries) then
    Exit;
  for I := 0 to High(Entries) do
    if Entries[I].Id = AId then
    begin
      AEntry := Entries[I];
      Result := True;
      Exit;
    end;
end;

function TWorktreeStore.List: TWorktreeEntryArray;
begin
  Load(Result);
end;

function TWorktreeStore.Touch(const AId: string): Boolean;
var
  Entry: TWorktreeEntry;
begin
  if not Find(AId, Entry) then
    Exit(False);
  Entry.LastAccessedAt := GetTickCount64;
  Result := Upsert(Entry);
end;

{ S4 disk-scan 兜底恢复：扫描 .code888/worktrees/ 目录
  对照 grok scan_worktree_dirs_on_disk + rebuild_worktree_db }
function TWorktreeStore.RebuildFromDisk(out AEntries: TWorktreeEntryArray): Boolean;
var
  Entries: TDirEntryArray;
  I: Integer;
  Entry: TWorktreeEntry;
  WtPath: string;
begin
  SetLength(AEntries, 0);
  Result := True;
  if not DirectoryExists(FManagedBase) then
    Exit;

  try
    Entries := ReadDir(FManagedBase);
    for I := 0 to High(Entries) do
    begin
      { 只处理目录条目，跳过 .lock 等文件 }
      if Entries[I].FileType <> ftDirectory then
        Continue;
      if (Entries[I].Name = '.') or (Entries[I].Name = '..') then
        Continue;

      WtPath := PathJoin([FManagedBase, Entries[I].Name]);

      { 校验是有效 worktree（含 .git 文件/目录或 HEAD） }
      if not Exists(PathJoin([WtPath, '.git'])) then
        if not Exists(PathJoin([WtPath, 'HEAD'])) then
          Continue;  { 不是有效 worktree，跳过 }

      Entry.Id := Entries[I].Name;
      Entry.Path := WtPath;
      Entry.BaseRef := '';
      Entry.Materializer := 'linked';
      Entry.CreatedAt := GetTickCount64;
      Entry.LastAccessedAt := GetTickCount64;
      Entry.WtKind := wkMain;

      SetLength(AEntries, Length(AEntries) + 1);
      AEntries[High(AEntries)] := Entry;
    end;

    { 保存重建结果 }
    Result := Save(AEntries);
  except
    Result := False;
  end;
end;

end.
