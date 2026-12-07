{ version 四件套门测：纯常量单源 pin（值漂移即红）+ 不变量
  （区间有序/正数/千级步进）。零 IO，零 RTL。 }
program test_version;
{$mode objfpc}{$H+}
uses
  nextpas.core.test,
  code888.version;

procedure TestIdentity;
begin
  CheckEqual('code888', CODE888_NAME, 'product name');
  CheckEqual('0.2.0', CODE888_VERSION, 'version string');
  CheckEqual('phase6', CODE888_PHASE, 'phase tag');
  CheckTrue(Pos('code888 0.2.0 (', Code888VersionLine) = 1, 'version line prefix');
  CheckTrue(Pos(CODE888_BUILD_COMMIT_SHORT, Code888VersionLine) > 0,
    'version line commit');
  CheckTrue(Pos(CODE888_BUILD_CORE_SHORT, Code888VersionLine) > 0,
    'version line core');
  CheckTrue(Pos('"version":"0.2.0"', Code888VersionJson) > 0, 'json version');
  CheckTrue(Pos('"commit":"' + CODE888_BUILD_COMMIT + '"', Code888VersionJson) > 0,
    'json commit');
  CheckTrue(Pos('"core_rev":"' + CODE888_BUILD_CORE_REV + '"', Code888VersionJson) > 0,
    'json core rev');
end;

procedure TestIntervalClamp;
begin
  CheckTrue(CODE888_INTERVAL_MIN_SEC = 1, 'interval min 1s');
  CheckTrue(CODE888_INTERVAL_DEFAULT_SEC = 10, 'interval default 10s');
  CheckTrue(CODE888_INTERVAL_MAX_SEC = 86400, 'interval max 1 day');
  CheckTrue((CODE888_INTERVAL_MIN_SEC <= CODE888_INTERVAL_DEFAULT_SEC) and
    (CODE888_INTERVAL_DEFAULT_SEC <= CODE888_INTERVAL_MAX_SEC),
    'interval min<=default<=max');
end;

procedure TestStatusPadding;
begin
  CheckTrue(CODE888_STATUS_PADDING_MIN = 0, 'padding min 0');
  CheckTrue(CODE888_STATUS_PADDING_DEFAULT = 0, 'padding default 0');
  CheckTrue(CODE888_STATUS_PADDING_MAX = 16, 'padding max 16');
end;

procedure TestStatusCmd;
begin
  CheckTrue(CODE888_STATUS_CMD_TIMEOUT_MS = 10000, 'cmd timeout 10s');
  CheckTrue(CODE888_STATUS_CMD_MAX_BYTES = 65536, 'cmd output cap 64KiB');
  CheckTrue(CODE888_STATUS_CMD_FAIL_PAINT_AFTER = 3, 'fail paint after 3');
end;

procedure TestSizeCaps;
begin
  CheckTrue(CODE888_SESSION_PATCH_MAX_BYTES = 10 * 1024 * 1024, 'patch 10MB');
  CheckTrue(CODE888_FOLD_MAX_BYTES = 1024 * 1024, 'fold 1MiB');
  CheckTrue(CODE888_TUI_IMAGE_MAX_FILE_BYTES = Int64(50) * 1024 * 1024, 'paste 50MB');
  CheckTrue(CODE888_TUI_IMAGE_MAX_BYTES = 64 * 1024 * 1024, 'image 64MiB');
  CheckTrue(CODE888_RPC_MAX_FRAME_HEADER = 8 * 1024 * 1024, 'frame header 8MiB');
  CheckTrue(CODE888_EVENT_SYNC_BATCH = 64, 'event batch 64');
  CheckTrue(CODE888_FOLD_MAX_COUNT = 512, 'fold max 512');
end;

procedure TestToolInject;
begin
  CheckTrue(CODE888_TOOL_OUTPUT_MAX_LINES = 2000, 'tool lines 2000');
  CheckTrue(CODE888_TOOL_OUTPUT_MAX_BYTES = 65536, 'tool bytes 64KiB (L6 codeServer888 §5b revision knife)');
  CheckTrue(CODE888_TOOL_EXEC_DEFAULT_TIMEOUT_MS = 120000, 'exec default 2min');
  CheckTrue(CODE888_TOOL_EXEC_MAX_TIMEOUT_MS = 3600000, 'exec max 1h');
  CheckTrue(CODE888_TODO_MAX_ITEMS = 64, 'todo 64');
  CheckTrue(CODE888_PLAN_MAX_CHARS = 8192, 'plan 8K chars');
  CheckTrue(CODE888_INJECT_MAX_PER_FILE = 32768, 'inject per-file 32KiB');
  CheckTrue(CODE888_INJECT_MAX_TOTAL = 131072, 'inject total 128KiB');
  CheckTrue(CODE888_TOOL_EXEC_DEFAULT_TIMEOUT_MS <= CODE888_TOOL_EXEC_MAX_TIMEOUT_MS,
    'exec default<=max');
end;

procedure TestResilience;
begin
  CheckTrue(CODE888_LLM_RETRY_CAP_MS = 10000, 'retry cap 10s');
  CheckTrue(CODE888_SSE_ERR_BODY_CAP = 1048576, 'sse err body 1MiB');
  CheckTrue(CODE888_SSE_ERR_SETTLE_MS = 5000, 'sse settle 5s');
  CheckTrue(CODE888_SSE_IDLE_TIMEOUT_MS = 120000, 'sse idle 120s');
end;

procedure TestMermaidMotion;
begin
  CheckTrue(CODE888_MERMAID_MAX_WIDTH = 100, 'mermaid width 100');
  CheckTrue(CODE888_MERMAID_MAX_NODES = 128, 'mermaid nodes 128');
  CheckTrue(CODE888_MERMAID_MAX_EDGES = 512, 'mermaid edges 512');
  CheckTrue(CODE888_MOTION_FPS = 15, 'motion 15fps');
end;

procedure TestScrollTick;
begin
  CheckTrue(CODE888_TUI_SCROLL_WHEEL_LINES = 3, 'wheel 3 lines');
  CheckTrue(CODE888_TUI_COPY_HINT_SEC = 2.0, 'copy hint 2s');
  CheckTrue(CODE888_TUI_MAX_TODOS = 12, 'tui todos 12');
  CheckTrue(CODE888_TUI_TICK_STREAM_MS = 16, 'stream tick 16ms');
  CheckTrue(CODE888_TUI_TICK_RETRY_MS = 250, 'retry tick 250ms');
  CheckTrue(CODE888_TUI_PICKER_RECENT_MAX = 12, 'picker recent 12');
  CheckTrue(CODE888_TUI_FOLD_VERSION = 1, 'fold version 1');
end;

procedure TestTokenDivisors;
begin
  CheckTrue(CODE888_TUI_TOKENS_D1 = 1000, 'thousands');
  CheckTrue(CODE888_TUI_TOKENS_D2 = 1000000, 'millions');
  CheckTrue(CODE888_TUI_TOKENS_D3 = 1000000000, 'billions');
  CheckTrue((CODE888_TUI_TOKENS_D2 = 1000 * CODE888_TUI_TOKENS_D1) and
    (CODE888_TUI_TOKENS_D3 = 1000 * CODE888_TUI_TOKENS_D2) and
    (CODE888_TUI_TOKENS_D4 = 1000 * Int64(CODE888_TUI_TOKENS_D3)),
    'divisors step 1000x');
end;

procedure TestProviderServer;
begin
  CheckEqual('claude-sonnet-4-20250514', CODE888_PROVIDER_DEFAULT_CLAUDE_MODEL,
    'default claude model');
  CheckEqual('gpt-4o-mini', CODE888_PROVIDER_DEFAULT_OPENAI_MODEL,
    'default openai model');
  CheckTrue(CODE888_SERVER_LIST_LIMIT = 64, 'list limit 64');
  CheckTrue(CODE888_SERVER_PREVIEW_CHARS = 80, 'preview 80 chars');
  CheckTrue(CODE888_SERVER_WRITER_DRAIN_MS = 5000, 'writer drain 5s');
end;

procedure TestPermissionDeprecationDue;
begin
  { K1.1: 缺键迁移截止 pin；改值先改 pin（version CONTRACT §5） }
  CheckEqual('0.2.0', CODE888_PERMISSION_DEPRECATION_DUE, 'perm due 0.2.0');
end;

procedure TestMcpBackoffPins;
begin
  { K3: MCP 不可达退避阈值 pin（锚 grok-build 60s cooldown / 600s lease）；
    改值先改 pin（version CONTRACT §5） }
  CheckTrue(CODE888_MCP_COOLDOWN_MS = 60000, 'mcp cooldown 60s');
  CheckTrue(CODE888_MCP_LEASE_MS = 600000, 'mcp lease 600s');
  CheckTrue(CODE888_MCP_COOLDOWN_MS < CODE888_MCP_LEASE_MS, 'cooldown < lease');
end;

procedure TestMcpIconPins;
begin
  { K3: MCP 图标摄取配额 pin（锚 grok-build 8 图/每图 64KB/总量 512KB）；
    改值先改 pin（version CONTRACT §5） }
  CheckTrue(CODE888_MCP_ICON_MAX_COUNT = 8, 'mcp icons 8');
  CheckTrue(CODE888_MCP_ICON_MAX_BYTES = 64 * 1024, 'mcp icon 64KB');
  CheckTrue(CODE888_MCP_ICON_TOTAL_MAX_BYTES = 512 * 1024, 'mcp icons total 512KB');
  CheckTrue(CODE888_MCP_ICON_TOTAL_MAX_BYTES =
    CODE888_MCP_ICON_MAX_COUNT * CODE888_MCP_ICON_MAX_BYTES,
    'total = count * per-icon');
end;

procedure TestThemeModal;
begin
  CheckTrue(CODE888_TUI_THEME_EPS = 1e-9, 'theme eps');
  CheckTrue(CODE888_TUI_THEME_CONTRAST_MIN = 3.0, 'contrast floor 3.0');
  CheckTrue(CODE888_TUI_MODAL_ACT_COUNT = 10, 'modal actions 10 (P3-bptui: copy/export/search/fold/breakpoint/close/fork/xdiff/locate/diff)');
  CheckEqual('┌', CODE888_TUI_MERMAID_FRAME_TL, 'frame TL');
  CheckEqual('─', CODE888_TUI_MERMAID_FRAME_H, 'frame H');
end;

procedure TestWorkflowQuantPins;
begin
  { K11 常量护栏 pin（锚 grok MAX_WORKFLOW_PHASES=64/MAX_HOST_CALLS=10000；
    MAX_PARALLEL 收敛 8=team/jobs/sched 上限；改值先改 pin） }
  CheckTrue(CODE888_WORKFLOW_MAX_PHASES = 64, 'workflow phases 64');
  CheckTrue(CODE888_WORKFLOW_MAX_PARALLEL = 8, 'workflow parallel 8');
  CheckTrue(CODE888_WORKFLOW_MAX_HOST_CALLS = 10000, 'workflow host 10000');
  CheckTrue(CODE888_WORKFLOW_JOURNAL_MAX_BYTES = Int64(64) * 1024 * 1024, 'journal 64MiB');
  { K14 rollout/吞吐 pin（默认关零视觉变化；吞吐 ≤2000µs） }
  CheckTrue(CODE888_TUI_QUANT_ROLLOUT = 0, 'quant rollout off');
  CheckTrue(CODE888_TUI_QUANT_THROUGHPUT_MAX_US = 2000, 'quant throughput 2000us');
end;

procedure TestFilePanePins;
begin
  { FM-G/FM-F：文件预览封顶 + 拍平上限 pin（filepane 纯面配额单源）；
    改值先改 pin（version CONTRACT §5） }
  CheckTrue(CODE888_TUI_FILE_PREVIEW_MAX_ROWS = 32, 'file preview 32 rows');
  CheckTrue(CODE888_TUI_FILE_PREVIEW_MAX_BYTES = 32768, 'file preview 32KiB/line');
  CheckTrue(CODE888_TUI_FILE_FLATTEN_MAX = 100000, 'file flatten 100K rows');
  CheckTrue((CODE888_TUI_FILE_PREVIEW_MAX_ROWS > 0) and
    (CODE888_TUI_FILE_PREVIEW_MAX_BYTES > 0) and
    (CODE888_TUI_FILE_FLATTEN_MAX > 0), 'file caps positive');
end;

procedure TestTurnPoolCapPin;
begin
  { D 章 T2：turn 池容量护栏 pin（= sched TurnCaps.MaxRunning =
    daemon turn 池 workers；改值先改 pin，见 version CONTRACT §5） }
  CheckTrue(CODE888_TURN_POOL_CAP = 8, 'turn pool cap 8');
  CheckTrue(CODE888_TURN_POOL_CAP > 0, 'turn pool cap positive');
end;

procedure TestMemoPins;
begin
  { M-memo 备忘录配额单源 pin（tui.memo kMemo* 直引；改值先改 pin，见 version CONTRACT §5） }
  CheckTrue(CODE888_TUI_MEMO_VERSION = 1, 'memo version 1');
  CheckTrue(CODE888_TUI_MEMO_MAX_BYTES = 65536, 'memo max 64KiB');
  CheckTrue(CODE888_TUI_MEMO_MAX_COUNT = 1000, 'memo max 1000');
  CheckTrue((CODE888_TUI_MEMO_MAX_BYTES > 0) and
    (CODE888_TUI_MEMO_MAX_COUNT > 0), 'memo caps positive');
end;

procedure TestEditorHighlightSlicePin;
begin
  { E2-T1 高亮泵分片步长 pin（loop tick 每拍推进的 clean 前沿行数；改值先改 pin，
    见 version CONTRACT §5）——T2 收敛为时间预算时同改本 pin 与 CONTRACT §E1.6 }
  CheckTrue(CODE888_TUI_EDIT_HIGHLIGHT_SLICE = 64, 'highlight slice 64 lines');
  CheckTrue(CODE888_TUI_EDIT_HIGHLIGHT_SLICE > 0, 'highlight slice positive');
end;

procedure TestEditorFileCapsPin;
begin
  { R27：E-EDITOR 家族配额 pin 补齐（§5 每族至少一条；改值先改 pin）。
    撤销史上下限不在此列：core IInputEditor 自持（UNDO_MAX/UNDO_MAX_BYTES），
    app 侧 CODE888_TUI_UNDO_MAX_DEPTH 已随 editor.undo 退役删除。 }
  CheckTrue(CODE888_TUI_FILE_MAX_BYTES = 1024 * 1024, 'editor file cap 1MiB');
  { R28：高亮字节帽并文件帽（消灭 512KiB–1MiB「可开面但无升级面」死带）。
    两条一起：先钉帽值，再钉并帽等式——单一来源防两帽解耦复活死带。 }
  CheckTrue(CODE888_TUI_EDIT_HIGHLIGHT_MAX_BYTES = 1024 * 1024,
    'highlight bytes 1MiB');
  CheckTrue(CODE888_TUI_EDIT_HIGHLIGHT_MAX_BYTES = CODE888_TUI_FILE_MAX_BYTES,
    'no dead band (highlight bytes == file cap)');
  CheckTrue(CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES = 10000, 'highlight lines 10000');
  CheckTrue(CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINE_BYTES = 4096, 'highlight line bytes 4KiB');
  CheckTrue(CODE888_TUI_TAB_WIDTH = 4, 'tab width 4 cols');
  CheckTrue((CODE888_TUI_FILE_MAX_BYTES > 0) and
    (CODE888_TUI_EDIT_HIGHLIGHT_MAX_BYTES > 0) and
    (CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES > 0) and
    (CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINE_BYTES > 0) and
    (CODE888_TUI_TAB_WIDTH > 0), 'editor caps positive');
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('code888 version pins');
  T.Test('identity', @TestIdentity);
  T.Test('interval clamp', @TestIntervalClamp);
  T.Test('status padding', @TestStatusPadding);
  T.Test('status cmd', @TestStatusCmd);
  T.Test('size caps', @TestSizeCaps);
  T.Test('tool inject', @TestToolInject);
  T.Test('resilience', @TestResilience);
  T.Test('mermaid motion', @TestMermaidMotion);
  T.Test('scroll tick', @TestScrollTick);
  T.Test('token divisors', @TestTokenDivisors);
  T.Test('provider server', @TestProviderServer);
  T.Test('permission deprecation due', @TestPermissionDeprecationDue);
  T.Test('mcp backoff pins', @TestMcpBackoffPins);
  T.Test('mcp icon pins', @TestMcpIconPins);
  T.Test('theme modal', @TestThemeModal);
  T.Test('workflow quant pins', @TestWorkflowQuantPins);
  T.Test('file pane caps pins (FM-G/FM-F)', @TestFilePanePins);
  T.Test('turn pool cap pin (D-T2)', @TestTurnPoolCapPin);
  T.Test('memo quota pins (M-memo)', @TestMemoPins);
  T.Test('editor highlight slice pin (E2-T1)', @TestEditorHighlightSlicePin);
  T.Test('editor file caps pins (R27)', @TestEditorFileCapsPin);
  if not T.Run then Halt(1);
end.
