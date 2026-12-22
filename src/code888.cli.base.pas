unit code888.cli.base;
{**
 * CLI 共享类型单源（D22/D23）：命令枚举 + 会话模式 + 诊断行。
 * cli.parse/format/support/handlers 均经此单源，不回引 code888.cli。
 *}

{$I nextpas.core.settings.inc}

interface

type
  { 新增命令须同步 docs/cli/README.md §2.1 + cli.format 补全词表 + docs/cli/ARCHITECTURE.md §3/§4.2 }
  TCliCommand = (
    ccNone,
    ccVersion,
    ccTui,
    ccHelp,
    ccAnalyze,
    ccServerLsp,
    ccServerDaemon,
    ccServerSchema,
    ccDaemonStatus,
    ccResume,
    ccContinue,
    ccSessionId,
    ccDoctor,
    ccUsage,
    ccBg,          // code888 bg list/start/logs/attach/stop/rm/respawn (R01)
    ccAcp,         // code888 acp (I01a: ACP stdio agent)
    ccCompletion,
    ccSessionList,
    ccSessionState,
    ccSessionRewind,
    ccSessionRecover,
    ccSessionReplay,
    ccSessionVerify,
    ccSessionMigrate,
    ccSessionImport,
    ccSessionDelete,
    ccSessionFork,
    ccSessionUndo,
    ccSessionGc,
    ccExport,
    ccWorktreeList,
    ccWorktreeCreate,
    ccWorktreeRemove,
    ccWorktreeApply,
    ccPermissionRules,
    ccPermissionExplain,
    ccBreakpointSet,
    ccBreakpointClear,
    ccBreakpointList,
    ccBreakpointDecide,
    ccJobsList,
    ccTurnCancel,
    ccMcpList,
    ccMcpStatus,
    ccConfig,
    ccErrors,
    ccWorkflowList,
    ccWorkflowRun,
    ccWorkflowStatus,
    ccModels,
    ccLogin,
    ccLogout,
    ccAuth,
    ccInit,
    ccUnknown
  );

  TCliStringArray = array of string;

  TCliSessionMode = (
    csmNone,
    csmContinue,
    csmResume,
    csmSessionId
  );

  TDiagItem = record
    Name: string;
    Detail: string;
    Ok: Boolean;
    Severe: Boolean;
  end;
  TDiagItemArray = array of TDiagItem;

implementation

end.
