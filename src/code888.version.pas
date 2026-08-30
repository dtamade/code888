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

function Code888VersionLine: string;

implementation

function Code888VersionLine: string;
begin
  Result := CODE888_NAME + ' ' + CODE888_VERSION + ' (' + CODE888_PHASE + ')';
end;

end.
