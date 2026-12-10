{ server.bg.intf — background session registry interface (R01).

  Kept separate from code888.server.bg so code888.server.agent can consume the
  interface without a unit cycle: server.bg implements it and may use
  TAgentServer, while agent only sees this declaration. }
unit code888.server.bg.intf;

{$I nextpas.core.settings.inc}

interface

type
  TServerBgState = (
    sbsRunning,
    sbsCompleted,
    sbsFailed,
    sbsCancelled,
    sbsInterrupted
  );

  TServerBgJobInfo = record
    JobId: string;
    SessionId: string;
    Root: string;
    Prompt: string;
    State: TServerBgState;
    StartedAt: string;
    EndedAt: string;
    Error: string;
    Cursor: Int64;       { last delivered frame ordinal (1-based; 0=none) }
    FrameCount: Int64;
  end;
  TServerBgJobInfos = array of TServerBgJobInfo;

  TServerBgFrame = record
    Seq: Int64;
    Json: string;        { raw JSON-RPC frame (notification or reply) }
  end;
  TServerBgFrames = array of TServerBgFrame;

  IServerBgRegistry = interface
    ['{C0DE8880-BA6C-4F01-9E11-000000000001}']
    { Start a detached turn. Returns immediately; AInfo describes the running
      job. ARoot is the session workspace root. }
    function Start(const ASessionId, APrompt, ARoot: string;
      out AInfo: TServerBgJobInfo; out AErr: string): Boolean;
    { Latest known state for every job (journal-loaded interrupted jobs
      included). Also refreshes terminal frames. }
    function List: TServerBgJobInfos;
    { Frames after AAfter (0 = from start). AInfo carries current state. }
    function Logs(const AJobId: string; AAfter: Int64;
      out AFrames: TServerBgFrames; out AInfo: TServerBgJobInfo;
      out AErr: string): Boolean;
    { Request cancellation; idempotent on terminal jobs. }
    function Stop(const AJobId: string; out AInfo: TServerBgJobInfo;
      out AErr: string): Boolean;
    { Remove a terminal job (running jobs are refused). }
    function Remove(const AJobId: string; out AErr: string): Boolean;
    { Start a fresh job on the same session/prompt as a terminal or interrupted
      job; returns the new job info. }
    function Respawn(const AJobId: string; out AInfo: TServerBgJobInfo;
      out AErr: string): Boolean;
    function Count: Integer;
    procedure Shutdown;
  end;

function ServerBgStateToStr(AState: TServerBgState): string;

implementation

function ServerBgStateToStr(AState: TServerBgState): string;
begin
  case AState of
    sbsCompleted: Result := 'completed';
    sbsFailed: Result := 'failed';
    sbsCancelled: Result := 'cancelled';
    sbsInterrupted: Result := 'interrupted';
    else Result := 'running';
  end;
end;

end.
