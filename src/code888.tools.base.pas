unit code888.tools.base;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.process.sandbox,
  nextpas.core.thread.intf,
  code888.version,
  code888.protocol,
  code888.workspace.permission;

type
  TToolProgressKind = (tpStarted, tpProgress, tpCompleted);
  TToolProgress = record
    Kind: TToolProgressKind;
    ToolName: string;
    Message: string;
    Percent: Integer;
  end;
  TToolProgressCallback = procedure(const AProgress: TToolProgress);

  TToolStreamKind = (tskText, tskFile, tskProgress, tskTerminal);
  TToolStreamItem = record
    Kind: TToolStreamKind;
    Text: string;
    FileData: string;
    FileMime: string;
    FileName: string;
    ProgressMsg: string;
    ProgressPct: Integer;
    TerminalOk: Boolean;
    TerminalError: string;
  end;
  TToolStreamCallback = procedure(const AItem: TToolStreamItem);

  { Wave 4 刀 14 (D35)：高风险命令第二模型复核通道。True=复核完成
    （AApproved 为 verdict）；False=通道故障（调用方 fail-closed 拒绝）。
    实现由装配点经 env 注入（provider 复核见 runtime.hosts）。 }
  TCommandReviewFunc = function(const ACmd: string;
    out AApproved: Boolean): Boolean of object;

  { git 端口（tools 拥有；workspace 经适配供给，不反向依赖） }
  TToolGitStatusKind = (tgskNone, tgskNew, tgskModified, tgskDeleted,
    tgskRenamed, tgskTypeChange, tgskConflicted, tgskIgnored);
  TToolGitStatusEntry = record
    Path: string;
    Index: TToolGitStatusKind;
    Workdir: TToolGitStatusKind;
  end;
  TToolGitStatusEntries = array of TToolGitStatusEntry;
  TToolGitDiffHunk = record
    OldStart: Integer;
    OldCount: Integer;
    NewStart: Integer;
    NewCount: Integer;
    Header: string;
    Lines: TStringArray;
  end;
  TToolGitDiff = record
    Hunks: array of TToolGitDiffHunk;
  end;
  IToolGitRepository = interface
    ['{7F3A9B1C-4D2E-4A5F-8C6D-1E2F3A4B5C6D}']
    function Status: TToolGitStatusEntries;
    function Diff(const ARef: string): TToolGitDiff;
  end;

  TToolContext = record
    LogicalRoot: string;
    GitRepo: IToolGitRepository;
    OnProgress: TToolProgressCallback;
    OnStream: TToolStreamCallback;
    ExecTimeoutMs: Int64;
    Sandbox: TSandboxSpec;
    { turn 取消令牌（nil = 无取消源，走旧 RunInTimeout 语义；非 nil 时 Exec
      经 TCommand 取消通道，取消即 Kill。对照 opencode shell abort 信号） }
    Cancel: ICancellationToken;
    { Wave 4 刀 14 (D35)：高风险命令先过第二模型复核（False=门禁关闭；
      生产 env 置 True，TOML tools.review_high_risk 可配关） }
    ReviewHighRisk: Boolean;
    { D35 复核通道（nil=无通道；门禁开且高风险时 nil 即 fail-closed 拒绝） }
    OnReviewCommand: TCommandReviewFunc;
    { K3 联网裁决面（runtime 每 turn 经 InjectToolContextPerTool 从
      TPermissionContext + fetch 配置帽盖章；空表=全 deny，零值=未配走内置缺省。
      同层 tools→workspace.permission 合法，无环：permission 仅 uses core+protocol） }
    NetAllowlist: TStringArray;
    NetDenylist: TStringArray;
    NetProfile: TPermissionProfile;
    FetchTimeoutMs: Int64;
    FetchMaxBytes: Int64;
  end;

  TToolInvoke = function(const ACtx: TToolContext;
    const AInput: TJsonValue; out AResult: TToolResult): Boolean;

  TToolEntry = record
    Name: string;
    Spec: TToolSpec;
    Invoke: TToolInvoke;
    { K6.1 三字段（registry taxonomy 最小子集；注册签名不动，缺省空/false） }
    Taxonomy: string;    { 分类（例 'fs'/'net'/'mcp/<server>'；空=未分类） }
    Version: string;     { 工具版本（例 '1.0'；空=未声明） }
    Persisted: Boolean;  { 是否可持久化（跨会话复用；默认 False） }
  end;

function ToolGitStatusKindToStr(K: TToolGitStatusKind): string;

const
  TOOL_READFILE   = 'ReadFile';
  TOOL_LISTDIR    = 'ListDir';
  TOOL_GITSTATUS  = 'GitStatus';
  TOOL_GITDIFF    = 'GitDiff';
  TOOL_WRITEFILE  = 'WriteFile';
  TOOL_EXEC       = 'Exec';
  TOOL_RUN_AGENT  = 'run_agent';
  TOOL_TODO       = 'todo';
  TOOL_PLAN       = 'plan';
  TOOL_PLAN_EXIT  = 'plan_exit';
  TOOL_GREP       = 'Grep';
  TOOL_GLOB       = 'Glob';
  TOOL_QUESTION   = 'Question';
  TOOL_APPLYPATCH = 'ApplyPatch';

  MAX_TOOL_OUTPUT_LINES = CODE888_TOOL_OUTPUT_MAX_LINES;
  MAX_TOOL_OUTPUT_BYTES = CODE888_TOOL_OUTPUT_MAX_BYTES;
  CODE888_TOOL_EXEC_DEFAULT_TIMEOUT_MS = CODE888_TOOL_EXEC_DEFAULT_TIMEOUT_MS;
  CODE888_TOOL_EXEC_MAX_TIMEOUT_MS = CODE888_TOOL_EXEC_MAX_TIMEOUT_MS;
  MAX_TODO_ITEMS = CODE888_TODO_MAX_ITEMS;
  MAX_PLAN_CONTENT = CODE888_PLAN_MAX_CHARS;

implementation

function ToolGitStatusKindToStr(K: TToolGitStatusKind): string;
begin
  case K of
    tgskNone: Result := 'none';
    tgskNew: Result := 'new';
    tgskModified: Result := 'modified';
    tgskDeleted: Result := 'deleted';
    tgskRenamed: Result := 'renamed';
    tgskTypeChange: Result := 'typechange';
    tgskConflicted: Result := 'conflicted';
    tgskIgnored: Result := 'ignored';
  end;
end;

end.
