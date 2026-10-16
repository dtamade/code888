unit code888.tools.git;

{**
 * tools.git — git 只读工具面（经 IToolGitRepository 端口消费，
 * 句柄由 runtime 门面注入；写操作走 worktree Apply 通道）。
 * T4：JSON 形状冻结（Status {path,index,workdir}；Diff hunk 六字段）；
 * DiffEx（路径过滤加 unified）书面 defer，见 tools CONTRACT 4.4。 }


{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  code888.protocol,
  code888.tools.base;

{ T4：Status JSON 形状冻结 {path,index,workdir}；
  index/workdir 经 ToolGitStatusKindToStr（与 workspace.git 真源同串）。 }
function ToolGitStatus(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
{ T4：Diff hunk 六字段冻结
  （old_start/old_count/new_start/new_count/header/lines）；
  ref 缺省空即工作区 diff；路径过滤加 unified 须 DiffEx，书面 defer。 }
function ToolGitDiff(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;

{ R819 no-repo 文面单源（本单元 `'no git repository attached (root='+root+')'` 两腿手写：
  ToolGitStatus + ToolGitDiff，改词须两改；此处叶常量唯一文本环 + 纯函数，
  两腿同词消费，门测同词钉住）。 }
const
  kGitNoRepoPrefix = 'no git repository attached (root=';
function GitNoRepoText(const ARoot: string): string;

implementation

uses
  nextpas.core.exception,
  nextpas.core.json.builder,
  code888.tools.errors;

{ R819 no-repo 文面单源实现（与 kGitNoRepoPrefix 同词；改词即两腿同红）。 }
function GitNoRepoText(const ARoot: string): string;
begin
  Result := kGitNoRepoPrefix + ARoot + ')';
end;

function ToolGitStatus(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  Entries: TToolGitStatusEntries;
  I: Integer;
  B: IJsonBuilder;
begin
  AResult := Default(TToolResult);
  if ACtx.GitRepo = nil then
  begin
    AResult := MakeErrResultSimple(TOOL_GITSTATUS, GitNoRepoText(ACtx.LogicalRoot));
    Exit(False);
  end;
  try
    Entries := ACtx.GitRepo.Status;
    B := JsonBuilder(256);
    B.BeginArray;
    for I := 0 to High(Entries) do
    begin
      B.BeginObject;
      B.Key('path'); B.Str(Entries[I].Path);
      B.Key('index'); B.Str(ToolGitStatusKindToStr(Entries[I].Index));
      B.Key('workdir'); B.Str(ToolGitStatusKindToStr(Entries[I].Workdir));
      B.EndObject;
    end;
    B.EndArray;
    AResult := MakeToolResultOkJson('', TOwnedJson(B.ToString));
    Result := True;
  except
    on E: Exception do
    begin
      AResult := MakeErrResultCtx(TOOL_GITSTATUS, ACtx.LogicalRoot, AInput, 'git status failed: ' + E.Message);
      Exit(False);
    end;
  end;
end;

function ToolGitDiff(const ACtx: TToolContext; const AInput: TJsonValue; out AResult: TToolResult): Boolean;
var
  RefVal: TJsonValue;
  Ref: string;
  Diff: TToolGitDiff;
  I, J: Integer;
  B: IJsonBuilder;
begin
  AResult := Default(TToolResult);
  if ACtx.GitRepo = nil then
  begin
    AResult := MakeErrResultSimple(TOOL_GITDIFF, GitNoRepoText(ACtx.LogicalRoot));
    Exit(False);
  end;
  if AInput.IsObject then
  begin
    RefVal := AInput.ObjectGet('ref');
    if (RefVal.IsValid) and (RefVal.Kind = jnkString) then Ref := RefVal.AsStr.ToString;
  end;
  try
    Diff := ACtx.GitRepo.Diff(Ref);
    B := JsonBuilder(256);
    B.BeginArray;
    for I := 0 to High(Diff.Hunks) do
    begin
      B.BeginObject;
      B.Key('old_start'); B.Int(Diff.Hunks[I].OldStart);
      B.Key('old_count'); B.Int(Diff.Hunks[I].OldCount);
      B.Key('new_start'); B.Int(Diff.Hunks[I].NewStart);
      B.Key('new_count'); B.Int(Diff.Hunks[I].NewCount);
      B.Key('header'); B.Str(Diff.Hunks[I].Header);
      B.Key('lines'); B.BeginArray;
      for J := 0 to High(Diff.Hunks[I].Lines) do B.Str(Diff.Hunks[I].Lines[J]);
      B.EndArray; B.EndObject;
    end;
    B.EndArray;
    AResult := MakeToolResultOkJson('', TOwnedJson(B.ToString));
    Result := True;
  except
    on E: Exception do
    begin
      AResult := MakeErrResultCtx(TOOL_GITDIFF, ACtx.LogicalRoot, AInput, 'git diff failed: ' + E.Message);
      Exit(False);
    end;
  end;
end;

end.
