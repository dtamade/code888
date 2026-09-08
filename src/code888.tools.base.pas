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
  code888.workspace.git;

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

  TToolContext = record
    LogicalRoot: string;
    GitRepo: IGitRepository;
    OnProgress: TToolProgressCallback;
    OnStream: TToolStreamCallback;
    ExecTimeoutMs: Int64;
    Sandbox: TSandboxSpec;
    { turn 取消令牌（nil = 无取消源，走旧 RunInTimeout 语义；非 nil 时 Exec
      经 TCommand 取消通道，取消即 Kill。对照 opencode shell abort 信号） }
    Cancel: ICancellationToken;
  end;

  TToolInvoke = function(const ACtx: TToolContext;
    const AInput: TJsonValue; out AResult: TToolResult): Boolean;

  TToolEntry = record
    Name: string;
    Spec: TToolSpec;
    Invoke: TToolInvoke;
  end;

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

  MAX_TOOL_OUTPUT_LINES = CODE888_TOOL_OUTPUT_MAX_LINES;
  MAX_TOOL_OUTPUT_BYTES = CODE888_TOOL_OUTPUT_MAX_BYTES;
  CODE888_TOOL_EXEC_DEFAULT_TIMEOUT_MS = CODE888_TOOL_EXEC_DEFAULT_TIMEOUT_MS;
  CODE888_TOOL_EXEC_MAX_TIMEOUT_MS = CODE888_TOOL_EXEC_MAX_TIMEOUT_MS;
  MAX_TODO_ITEMS = CODE888_TODO_MAX_ITEMS;
  MAX_PLAN_CONTENT = CODE888_PLAN_MAX_CHARS;

implementation

end.
