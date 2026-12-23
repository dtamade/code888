unit code888.cli.format;
{**
 * CLI 输出单源：session/worktree 纯格式化 + doctor 行文案 + 补全词表 + 执行上下文报告 + 帮助文本。
 * 纯数据无 IO（PrintHelp 除外）；零拷贝：预分配 builder + 引用共享，无逐元复制。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.session,
  code888.workspace.worktree.store,
  code888.version,
  code888.cli.base;

function SessionMetaToPlain(const AList: TSessionMetaArray): string;
function SessionMetaToJSON(const AList: TSessionMetaArray): string;
function WorktreeEntriesToPlain(const AList: TWorktreeEntryArray): string;
function DoctorRowText(const AItem: TDiagItem): string;
function DoctorDiagToJSON(const ADiag: TDiagItemArray;
  const ATerminalJson: string = ''): string;
function CompletionCommandWords: string;
function CompletionOptionWords: string;
function CompletionBashWords: string;
function CompletionZshText: string;
function ExecContextReportText(const AProfile, AMode, AProvider: string): string;
procedure PrintHelp;

implementation

uses
  nextpas.core.base,
  nextpas.core.text.builder,
  nextpas.core.text;

function SessionMetaToPlain(const AList: TSessionMetaArray): string;
var
  I: Integer;
  B: IStringBuilder;
  LCap: SizeUInt;
  LBind: string;
  LProv: string;
begin
  if Length(AList) = 0 then
    Exit('');
  LCap := 0;
  for I := 0 to High(AList) do
  begin
    if AList[I].BoundWorktreeId = '' then
      LCap := LCap + SizeUInt(Length(AList[I].Id) + Length(AList[I].UpdatedAt) +
        Length(AList[I].Title) + Length(AList[I].ProviderName) + 65)
    else
      LCap := LCap + SizeUInt(Length(AList[I].Id) + Length(AList[I].UpdatedAt) +
        Length(AList[I].BoundWorktreeId) + Length(AList[I].Title) +
        Length(AList[I].ProviderName) + 64);
  end;
  B := MakeStringBuilder(TBufEstimateWithMin(
    TBufEstimateForJoin(LCap, SizeUInt(Length(AList)), 1)));
  for I := 0 to High(AList) do
  begin
    if I > 0 then
      B.AppendChar(#10);
    LBind := AList[I].BoundWorktreeId;
    if LBind = '' then
      LBind := '-';
    LProv := AList[I].ProviderName;
    if LProv = '' then
      LProv := '-';
    B.AppendStr(AList[I].Id);
    B.AppendStr('  ');
    B.AppendStr(AList[I].UpdatedAt);
    B.AppendStr('  msgs=');
    B.AppendInt(AList[I].MessageCount);
    B.AppendStr('  events=');
    B.AppendInt(AList[I].EventCount);
    B.AppendStr('  bound=');
    B.AppendStr(LBind);
    B.AppendStr('  provider=');
    B.AppendStr(LProv);
    if AList[I].Title <> '' then
    begin
      B.AppendStr('  ');
      B.AppendStr(AList[I].Title);
    end;
  end;
  Result := B.ToString;
end;

function SessionMetaToJSON(const AList: TSessionMetaArray): string;
var
  I: Integer;
  B: IStringBuilder;
  LCap: SizeUInt;
begin
  if Length(AList) = 0 then
    Exit('[]');
  LCap := 0;
  for I := 0 to High(AList) do
    LCap := LCap + SizeUInt(Length(AList[I].Id) + Length(AList[I].WorkspaceKey) +
      Length(AList[I].Root) + Length(AList[I].Title) + Length(AList[I].UpdatedAt) +
      Length(AList[I].BoundWorktreeId) + Length(AList[I].SandboxProfile) +
      Length(AList[I].SandboxMode) + Length(AList[I].ParentSessionId) +
      Length(AList[I].ProjectId) + 256);
  B := MakeStringBuilder(TBufEstimateWithMin(
    TBufEstimateForJoin(LCap, SizeUInt(Length(AList)), 1) + 2));
  B.AppendChar('[');
  for I := 0 to High(AList) do
  begin
    if I > 0 then
      B.AppendChar(',');
    B.AppendStr(MetaToJSON(AList[I]));
  end;
  B.AppendChar(']');
  Result := B.ToString;
end;

function WorktreeEntriesToPlain(const AList: TWorktreeEntryArray): string;
var
  I: Integer;
  B: IStringBuilder;
  LCap: SizeUInt;
begin
  if Length(AList) = 0 then
    Exit('');
  LCap := 0;
  for I := 0 to High(AList) do
    LCap := LCap + SizeUInt(Length(AList[I].Id) + Length(AList[I].Path) + 2);
  B := MakeStringBuilder(TBufEstimateWithMin(
    TBufEstimateForJoin(LCap, SizeUInt(Length(AList)), 1)));
  for I := 0 to High(AList) do
  begin
    if I > 0 then
      B.AppendChar(#10);
    B.AppendStr(AList[I].Id);
    B.AppendStr('  ');
    B.AppendStr(AList[I].Path);
  end;
  Result := B.ToString;
end;

function DoctorRowText(const AItem: TDiagItem): string;
begin
  if AItem.Ok then
    Exit('ok:   ' + AItem.Name);
  if AItem.Severe then
    Result := 'fail: ' + AItem.Name
  else
    Result := 'warn: ' + AItem.Name;
  if AItem.Detail <> '' then
    Result := Result + ' — ' + AItem.Detail;
end;

{ JSON 串转义（引号/反斜杠/控制字符；诊断 Detail 常含路径分隔符与引号） }
procedure AppendJsonStr(AB: IStringBuilder; const S: string);
var
  I: Integer;
  C: Char;
begin
  AB.AppendChar('"');
  for I := 1 to Length(S) do
  begin
    C := S[I];
    case C of
      '"': AB.AppendStr('\"');
      '\': AB.AppendStr('\\');
      #8: AB.AppendStr('\b');
      #9: AB.AppendStr('\t');
      #10: AB.AppendStr('\n');
      #12: AB.AppendStr('\f');
      #13: AB.AppendStr('\r');
      else
        if Ord(C) < 32 then
          AB.AppendStr('\u00' + IntToHex(Ord(C), 2))
        else
          AB.AppendChar(C);
    end;
  end;
  AB.AppendChar('"');
end;

function DoctorDiagToJSON(const ADiag: TDiagItemArray;
  const ATerminalJson: string = ''): string;
var
  I: Integer;
  B: IStringBuilder;
begin
  B := MakeStringBuilder(256);
  B.AppendStr('{"items":[');
  for I := 0 to High(ADiag) do
  begin
    if I > 0 then
      B.AppendChar(',');
    B.AppendStr('{"name":');
    AppendJsonStr(B, ADiag[I].Name);
    if ADiag[I].Ok then
      B.AppendStr(',"ok":true')
    else
      B.AppendStr(',"ok":false');
    if ADiag[I].Severe then
      B.AppendStr(',"severe":true')
    else
      B.AppendStr(',"severe":false');
    B.AppendStr(',"detail":');
    AppendJsonStr(B, ADiag[I].Detail);
    B.AppendChar('}');
  end;
  B.AppendChar(']');
  { P2-164：终端面为**追加**字段（不动物理 items；空串 = 旧输出逐字节不变）。 }
  if (ATerminalJson <> '') and (ATerminalJson[1] = '{') then
  begin
    B.AppendStr(',"terminal":');
    B.AppendStr(ATerminalJson);
  end;
  B.AppendChar('}');
  Result := B.ToString;
end;

function CompletionCommandWords: string;
begin
  Result := 'version help analyze session worktree tui server doctor usage bg acp daemon config errors models init login logout auth completion export permission breakpoint jobs turn mcp workflow';
end;

function CompletionOptionWords: string;
begin
  Result := '-r -c -s --resume --continue --session-id --config --tools --local --format ' +
    '--allow --deny --profile --sandbox --provider --model --effort ' +
    '--output-last-message ' +
    '--stdio --out --addr --port --uds --ref --materializer --mode ' +
    '--session --sanitize --raw --share-link ' +
    '--api-key-stdin --device --all --non-interactive --force --offline --skip-smoke ' +
    '--id --tool --input --disabled --approve';
end;

function CompletionBashWords: string;
begin
  Result := CompletionCommandWords + ' ' + CompletionOptionWords;
end;

function CompletionZshText: string;
var
  Words: TStringArray;
  B: IStringBuilder;
  I: Integer;
begin
  B := MakeStringBuilder;
  B.AppendStr('#compdef code888');
  B.AppendStr(#10'_arguments ''1:command:(' + CompletionCommandWords + ')'' \');
  Words := TextSplit(CompletionOptionWords, ' ');
  for I := 0 to High(Words) do
  begin
    B.AppendStr(#10'  ''' + Words[I] + '''');
    if I < High(Words) then
      B.AppendStr(' \');
  end;
  Result := B.ToString;
end;

function ExecContextReportText(const AProfile, AMode, AProvider: string): string;
begin
  if (AProfile = '') and (AMode = '') and (AProvider = '') then
    Exit('');
  Result := 'exec_context sandbox_profile=' + AProfile +
    ' sandbox_mode=' + AMode + ' provider=' + AProvider;
end;

procedure PrintHelp;
begin
  WriteLn(CODE888_NAME + ' ' + CODE888_VERSION + ' (' + CODE888_BUILD_CHANNEL +
    ', ' + CODE888_BUILD_COMMIT_SHORT + ')');
  WriteLn('Usage: code888 [session-flags] <command> [options]');
  WriteLn;
  WriteLn('Session flags (D23, mutually exclusive):');
  WriteLn('  -r, --resume <id>   Load existing session; missing → exit 1; corrupt → 2');
  WriteLn('  -c, --continue      Resume most recent under workspace-key; empty → 1; corrupt → 2');
  WriteLn('  -r/-c, no prompt    Auto-retry the latest interrupted turn (R213)');
  WriteLn('  -s, --session-id <id>  Load existing or create id under workspace-key');
  WriteLn;
  WriteLn('Commands:');
  WriteLn('  version          Print version and exit');
  WriteLn('  help, --help     Show this help');
  WriteLn('  analyze <prompt…>  Run a single analysis turn (RPC-first when daemon up, --local forces local)');
  WriteLn('  tui [--uds <path> | --addr <h> --port <p>]  Run the interactive TUI (follow link override: UDS path or TCP endpoint; default follows home daemon)');
  WriteLn('  doctor           Environment self-check (--format json)');
  WriteLn('  usage [--session <id>] [--format plain|json]');
  WriteLn('                   Token/cost usage and budget remaining (local read-only)');
  WriteLn('  bg list | start --session <id> --text <prompt> [--root <path>] | logs <id>');
  WriteLn('       | attach <id> [--after n] | stop <id> | rm <id> | respawn <id> | send <id> <text>');
  WriteLn('                   Daemon-held background sessions; logs/attach replay raw JSON events');
  WriteLn('  acp              Agent Client Protocol v1 over stdio (newline JSON)');
  WriteLn('  session list     List sessions under the current workspace');
  WriteLn('  session state --session <id>  Show one session snapshot (RPC-first when daemon up)');
  WriteLn('  session rewind --session <id> --to <n>  Drop trailing user turns (keep first n; --format plain|json)');
  WriteLn('  session undo --session <id> [--last] [--force] [--yes]');
  WriteLn('                   Revert file changes made by the latest user turn only');
  WriteLn('                   (create→remove, update/delete→restore old text; plan without --yes)');
  WriteLn('  session recover --session <id> [--retry <turn> | --abandon <turn>]');
  WriteLn('                   Inspect/retry/abandon turns left unfinished by a killed process');
  WriteLn('                   (--retry drops the partial tail and reruns the stored prompt; plain|json)');
  WriteLn('  session replay <id> [--list] [--turn <assistantId>] [--verify]');
  WriteLn('                   Deterministic replay: re-fold the recorded model stream offline and');
  WriteLn('                   byte-compare the assistant message (--list shows recorded turns;');
  WriteLn('                   --turn selects one; default = latest; --all verifies every turn;');
  WriteLn('                   --against-session also compares events.jsonl; plain|json)');
  WriteLn('  session verify --session <id>  Integrity check across event source, meta, index,');
  WriteLn('                   flight recorder and run journal (plain|json; exit 0/1/2)');
  WriteLn('                   --repair-plan: dry-run safe repairs; --apply: write (backups first)');
  WriteLn('  session migrate --session <id> [--write]  Add session_format=1 to a legacy');
  WriteLn('                   session meta (dry-run default; future formats refused)');
  WriteLn('  session import --from codex|opencode|grok|jsonl <file> [--session <id>] [--title <t>]');
  WriteLn('                   Import another agent''s transcript as a resumable');
  WriteLn('                   code888 session (codex rollout, opencode/grok transcripts, JSONL);');
  WriteLn('                   prints the imported session id for -r');
  WriteLn('  session fork <id> [--title <t>] [--message <msg-id>]');
  WriteLn('                   Branch a session (whole session, or from one message);');
  WriteLn('                   prints the new session id for -r');
  WriteLn('  session delete <id> --yes  Delete one session (active sessions refused; audited)');
  WriteLn('  session gc <--older-than 7d | --max-size 1g> [--dry-run] [--yes]');
  WriteLn('                   Delete inactive sessions by age/total size; at least one');
  WriteLn('                   policy is required (a bare gc must never mean "delete');
  WriteLn('                   everything"). Dry-run previews; active and unknown-age');
  WriteLn('                   sessions are never deleted');
  WriteLn('  export --session <id> [--out <file>] [--raw] [--share-link]');
  WriteLn('                   Sanitized full-session export (sanitize on by default;');
  WriteLn('                   --raw disables; --share-link always refused: no relay)');
  WriteLn('  permission rules   Print effective permission rules (D33 audit export)');
  WriteLn('  permission explain --tool <name> [--class C] [--input S] [--mode M]');
  WriteLn('                   Explain one allow/ask/deny verdict (pure; no execution)');
  WriteLn('  breakpoint set --session <id> --id <bid> --tool <name> [--input <json>] [--disabled]');
  WriteLn('                   Set a tool breakpoint on the engine (RPC-only, no local state;');
  WriteLn('                   no --input = tool-name-only key, hits every call of the tool)');
  WriteLn('  breakpoint clear --session <id> --id <bid>  Clear a tool breakpoint (idempotent)');
  WriteLn('  breakpoint list --session <id>  List tool breakpoints (id, enabled, key)');
  WriteLn('  breakpoint decide --session <id> --id <bid> (--approve|--deny)');
  WriteLn('                   Decide one pending breakpoint hit (first wins)');
  WriteLn('  jobs list --session <id>  List background jobs (id, state, beat, recorded)');
  WriteLn('  turn cancel --session <id>  Cancel the running turn + queued waiters (idempotent, daemon broadcast)');
  WriteLn('  mcp list         List configured MCP tools (server__tool; --format plain|json)');
  WriteLn('  daemon status    Show running daemon status incl. notify counters (--addr/--port for LAN; --format plain|json)');
  WriteLn('  mcp status       Show configured MCP servers (state/ready/connected/tools; --format plain|json)');
  WriteLn('  workflow list    List workflow specs under .code888/workflows (--format plain|json)');
  WriteLn('  workflow status [<name>] [--session <id>]  Show the latest workflow run state');
  WriteLn('  workflow run <name> [--file <path>] [--session <id>]');
  WriteLn('                   Run a workflow (requires workflow.enabled=true; --format plain|json)');
  WriteLn('  worktree list    List managed worktrees under the current repository');
  WriteLn('  worktree create <name> [--ref <ref>] [--materializer linked|copy|cow|auto]');
  WriteLn('                   Create a managed worktree (.code888/worktrees/)');
  WriteLn('  worktree remove <id>  Remove a managed worktree');
  WriteLn('  worktree apply <id> [--mode commits|patch|dirty|three_way]');
  WriteLn('                   Apply a managed worktree (default commits)');
  WriteLn('  completion <shell>  Generate shell completion (bash|zsh)');
  WriteLn('  server lsp       LSP server over stdio (--stdio; --tools enables built-in tool surface)');
  WriteLn('  server daemon    TCP JSON-RPC daemon (--addr [--port] [--uds <path>]; --uds exclusive);');
  WriteLn('                   auth: CODE888_SERVER_PASSWORD / home server.auth (0600)');
  WriteLn('                   --tools enables built-in tool surface');
  WriteLn('                   --provider <name> overrides the turn provider (default fake)');
  WriteLn('  server schema    Print server JSON-RPC schema (--out <file>)');
  WriteLn('  config schema    Print the effective config key table (--format plain|json)');
  WriteLn('  config migrate   Add schema_version=1 to a config file (--path <f> [--write])');
  WriteLn('  config recover [--path <f>] --yes  Restore a corrupt config from the');
  WriteLn('                   last-good copy kept after the last successful validation');
  WriteLn('  models [--provider <name>] [--format plain|json]');
  WriteLn('                   List the builtin model catalog (unknown models stay passthrough)');
  WriteLn('  init [--provider <name>] [--non-interactive] [--force] [--offline]');
  WriteLn('       [--import opencode]');
  WriteLn('                   First-run wizard: detect host, choose provider/model/profile,');
  WriteLn('                   atomically write ~/.code888/config.toml, fake smoke;');
  WriteLn('                   --import copies an OpenAI-compatible endpoint from another agent');
  WriteLn('  login [provider] [--api-key-stdin|--device]');
  WriteLn('                   Store a provider credential (hidden TTY input; --device uses RFC 8628)');
  WriteLn('  logout [provider|--all]  Delete local provider credentials (keyring/file)');
  WriteLn('  auth status [provider] [--format plain|json]');
  WriteLn('                   Show provider/source/scopes/expiry/healthy without leaking secrets');
  WriteLn('  auth migrate-keyring  Move 0600 fallback secrets into the OS keyring');
  WriteLn('  errors list      Print the stable error catalog (--format plain|json)');
  WriteLn;
  WriteLn('Options:');
  WriteLn('  --config <path>            Explicit config file (fail-closed exit 3)');
  WriteLn('  --tools                    Enable the built-in tool surface (analyze/server lsp/daemon)');
  WriteLn('  --session-id <-s> <id>     Load existing or create id under workspace-key');
  WriteLn('  --output-last-message      Compatibility flag for analyze (plain is already last-message)');
  WriteLn('  --stdio / --uds <path>     Server transport (server lsp / daemon; mutually exclusive with TCP)');
  WriteLn('  --format plain|json|jsonl  Output format (analyze: all three; doctor/session list/session rewind/session undo/session recover/session replay/session verify/mcp/workflow/init/login/logout/auth: plain|json; worktree: plain only)');
  WriteLn('  --allow/--deny <class>     Permission class override (read|write|exec|net|meta|pure)');
  WriteLn('  --profile <p>              Explicit exec identity (read-only|workspace|full-access; analyze/init/');
  WriteLn('                             permission explain; mismatch with session record -> reject);');
  WriteLn('                             full-access bypasses the default Exec allowlist; command chains are');
  WriteLn('                             judged per segment (explicit denylists and git risk gates still apply)');
  WriteLn('  --sandbox <s>              Explicit sandbox identity (none|workspace|devbox|read-only|strict; bwrap|off compat; analyze/init, same check)');
  WriteLn('  --provider <name>          Model provider (fake|anthropic|openai|openai_compat|gemini|grok|xai|');
  WriteLn('                             openai_responses|replay; analyze/workflow run/tui/server daemon; default from config/env)');
  WriteLn('  --model <name>             Model for this run (analyze/tui; family-qualified form');
  WriteLn('                             <family>/<model> accepted; invalid family -> fail-fast)');
  WriteLn('  --effort <low|medium|high> Reasoning effort (analyze/tui; empty = provider default)');
  WriteLn('  --local                    Force local execution (analyze only; default is RPC-first');
  WriteLn('                             when the daemon is reachable, silent fallback otherwise)');
  WriteLn;
  WriteLn('Exit codes: 0 ok | 1 usage/missing resume | 2 runtime/corrupt/unimplemented | 3 config error | 4 doctor env problem | 5 completion unsupported');
end;

end.
