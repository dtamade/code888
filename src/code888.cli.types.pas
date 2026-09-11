unit code888.cli.types;
{**
 * CLI 共享类型单源（D22/D23）：命令枚举 + 会话模式 + 诊断行。
 * cli.parse/format/support/handlers 均经此单源，不回引 code888.cli。
 *}

{$I nextpas.core.settings.inc}

interface

type
  TCliCommand = (
    ccNone,
    ccVersion,
    ccTui,
    ccHelp,
    ccAnalyze,
    ccServerLsp,
    ccServerDaemon,
    ccServerSchema,
    ccResume,
    ccContinue,
    ccSessionId,
    ccDoctor,
    ccCompletion,
    ccSessionList,
    ccWorktreeList,
    ccWorktreeCreate,
    ccWorktreeRemove,
    ccWorktreeApply,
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
