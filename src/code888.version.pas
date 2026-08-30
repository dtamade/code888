unit code888.version;
{**
 * code888 版本常量（产品 Phase 表见 docs/plans/ROADMAP.md §2）。
 *}

{$mode objfpc}{$H+}

interface

const
  CODE888_NAME = 'code888';
  CODE888_VERSION_MAJOR = 0;
  CODE888_VERSION_MINOR = 1;
  CODE888_VERSION_PATCH = 0;
  CODE888_VERSION = '0.1.0';
  CODE888_PHASE = 'phase3';
  // 区间钳制定量（复用单源：runner/launch/cli/statusproc 共用 1..86400 秒 = 1 日，缺省 10s 锚 grok）
  CODE888_INTERVAL_MIN_SEC = 1;
  CODE888_INTERVAL_MAX_SEC = 86400;
  CODE888_INTERVAL_DEFAULT_SEC = 10;
  // 状态行两侧留白 0..16/侧（复用单源：app/launch/cli 共用，锚 grok MAX_PADDING_PER_SIDE）
  CODE888_STATUS_PADDING_MIN = 0;
  CODE888_STATUS_PADDING_MAX = 16;
  CODE888_STATUS_PADDING_DEFAULT = 0;
  // command 段外进程执行上限（复用单源：statusproc/测试共用，锚 grok COMMAND_TIMEOUT/MAX_COMMAND_OUTPUT/POLL_FAILURES_TO_PAINT）
  CODE888_STATUS_CMD_TIMEOUT_MS = 10000;
  CODE888_STATUS_CMD_MAX_BYTES = 65536;
  CODE888_STATUS_CMD_FAIL_PAINT_AFTER = 3;
  // 会话补丁/未跟踪文件 10MB 帽（复用单源：session Capture tracked/untracked 共用，防超大 patch 内存风暴）
  CODE888_SESSION_PATCH_MAX_BYTES = 10 * 1024 * 1024;
  // 文件/帧上限（复用单源：fold 1MiB / tui image 50MB/64MiB / rpc 8MiB 帧头）
  CODE888_FOLD_MAX_BYTES = 1024 * 1024;
  CODE888_TUI_IMAGE_MAX_FILE_BYTES = Int64(50) * 1024 * 1024;
  CODE888_TUI_IMAGE_MAX_BYTES = 64 * 1024 * 1024;
  CODE888_RPC_MAX_FRAME_HEADER = 8 * 1024 * 1024;
  // 事件/布局上限（复用单源：session 64 攒批 / fold 512 截断 / tui image 40×24 占位 / runtime 16 缓存）
  CODE888_EVENT_SYNC_BATCH = 64;
  CODE888_FOLD_MAX_COUNT = 512;
  CODE888_TUI_IMAGE_MAX_COLS = 40;
  CODE888_TUI_IMAGE_MAX_ROWS = 24;
  CODE888_GIT_CFG_CACHE_CAP = 16;
  // 工具/注入/韧性上限（复用单源：tools 50KB/2000行/64/8192，server 32KB/128KB，provider/http 10s/1MiB/5s）
  CODE888_TOOL_OUTPUT_MAX_LINES = 2000;
  CODE888_TOOL_OUTPUT_MAX_BYTES = 51200;
  CODE888_TODO_MAX_ITEMS = 64;
  CODE888_PLAN_MAX_CHARS = 8192;
  CODE888_INJECT_MAX_PER_FILE = 32768;
  CODE888_INJECT_MAX_TOTAL = 131072;
  CODE888_LLM_RETRY_CAP_MS = 10000;
  CODE888_SSE_ERR_BODY_CAP = 1048576;
  CODE888_SSE_ERR_SETTLE_MS = 5000;

function Code888VersionLine: string;

implementation

function Code888VersionLine: string;
begin
  Result := CODE888_NAME + ' ' + CODE888_VERSION + ' (' + CODE888_PHASE + ')';
end;

end.
