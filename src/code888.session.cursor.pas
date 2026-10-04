unit code888.session.cursor;

{**
 * session/cursor — events.jsonl 只读 cursor 索引（R3 L1a，session 单模块）。
 *
 * 真源不动：`sessions/<wkey>/<id>/events.jsonl` append-only 不变；本面只读，
 * 不加载会话、不复制历史（fork 的写侧复制仍归 `ForkSession`）。
 *
 * 语义：`SessionEventCursorFind` 返回 message id 所在行的 1-based 行位
 * （Keep：续传时应保留的前缀行数，与 `ForkSession` 的分支点口径一致）；
 * `0` = 未找到（坏 id/无 events/空参/读错/坏行一律 0，不抛错——调用方按
 * 缺席处理；严格语义仍走 `ForkSession`/`LoadSessionById` 的抛错路径）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

{ cursor 查找（只读；未找到/坏参即 0） }
function SessionEventCursorFind(const AHome, AWorkspaceKey, ASessionId,
  AMessageId: string): Integer;

implementation

uses
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.text.conv,
  code888.protocol,
  code888.session.core;

function SessionEventCursorFind(const AHome, AWorkspaceKey, ASessionId,
  AMessageId: string): Integer;
var
  Path: string;
  Lines: TStringArray;
  Scan: TSessionScanResult;
begin
  Result := 0;
  if (AMessageId = '') or (not IsValidSessionId(ASessionId)) then
    Exit;
  Path := PathJoin2(SessionPersistPath(AHome, AWorkspaceKey, ASessionId), 'events.jsonl');
  if not Exists(Path) then
    Exit;
  try
    Lines := ReadFileLines(Path);
  except
    on E: ECore do
      Exit;
    on E: ENextPasError do
      Exit;
  end;
  { F-series Wave 1a: 同口径扫描单源（白名单不强制，只找分支点；
    坏行/坏参一律 0 不抛，严格语义仍走 ForkSession/LoadSession 抛错路径）。 }
  Scan := SessionEventScanLines(Lines, AMessageId, False);
  if Scan.Outcome <> ssoOk then
    Exit;
  Result := Scan.Keep;
end;

end.
