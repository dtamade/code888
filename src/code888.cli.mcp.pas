unit code888.cli.mcp;

{**
 * cli.mcp — `code888 mcp list|status` 只读探测面（T-24）。
 *
 * 语义：
 *   - 读取已校验的 `mcp.servers`，按启动装配单源（tools.mcp.runtime）
 *     连接 + 握手 + tools/list，再输出工具目录或 server 状态；
 *   - `list`  逐工具输出 `server__tool`（排除兼容 gateway `call`）；
 *   - `status` 逐 server 输出 state/ready/connected/tools/allow/command；
 *   - `--format plain|json`；jsonl 明确拒绝（单文档命令）。
 *
 * 退出码：0 = 枚举完成（单 server 失败仅 stderr 报告，不拖垮其它 server）；
 *         1 = 用法错误；3 = `mcp.servers` 语义错误（JSON/字段非法）。
 *
 * 性能：未配置（空串）零解析、零进程，直接输出空表。
 * 失败隔离：每 server 独立报告；不因一个 server 崩溃中止枚举。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.config,
  code888.cli.base;

function CliMcpList(const ARest: array of string; const Fmt: string;
  ACfg: TConfig): Integer;
function CliMcpStatus(const ARest: array of string; const Fmt: string;
  ACfg: TConfig): Integer;

implementation

uses
  nextpas.core.base,
  code888.tools.mcp.store,
  code888.tools.mcp.runtime;

{ 启动装配：空配置 no-op；逐 server 失败写 stderr（隔离）。返回 False
  仅当配置本身非法（调用方映射 exit 3）。 }
function ApplyMcpConfig(ACfg: TConfig): Boolean;
var
  LJson, LErr: string;
  LReports: TMcpRuntimeReportArray;
  I: Integer;
begin
  LJson := '';
  if ACfg <> nil then
    LJson := ACfg.GetStr(kConfigKeyMcpServers, '');
  LErr := '';
  LReports := nil;
  Result := McpApplyConfig(GetMcpStore, LJson, kMcpStartupTimeoutMs, nil,
    LErr, LReports);
  if not Result then
  begin
    WriteLn(StdErr, 'error: config: mcp.servers: ', LErr);
    Exit;
  end;
  for I := 0 to High(LReports) do
    if not LReports[I].Ok then
      WriteLn(StdErr, 'error: mcp server "', LReports[I].Name, '": ',
        LReports[I].Error);
end;

function RejectMcpArgs(const AName: string; const ARest: array of string;
  const Fmt: string): Boolean;
begin
  Result := False;
  if Length(ARest) > 0 then
  begin
    WriteLn(StdErr, 'error: mcp ', AName, ' takes no arguments');
    Exit;
  end;
  if (Fmt <> 'plain') and (Fmt <> 'json') then
  begin
    WriteLn(StdErr, 'error: mcp ', AName,
      ' only supports --format plain|json');
    Exit;
  end;
  Result := True;
end;

function CliMcpList(const ARest: array of string; const Fmt: string;
  ACfg: TConfig): Integer;
var
  LLines: TStringArray;
  I: Integer;
begin
  if not RejectMcpArgs('list', ARest, Fmt) then
    Exit(1);
  if not ApplyMcpConfig(ACfg) then
    Exit(3);
  if Fmt = 'json' then
  begin
    WriteLn(McpToolsJson(GetMcpStore));
    Exit(0);
  end;
  LLines := McpToolLines(GetMcpStore);
  for I := 0 to High(LLines) do
    WriteLn(LLines[I]);
  Result := 0;
end;

function CliMcpStatus(const ARest: array of string; const Fmt: string;
  ACfg: TConfig): Integer;
var
  LLines: TStringArray;
  I: Integer;
begin
  if not RejectMcpArgs('status', ARest, Fmt) then
    Exit(1);
  if not ApplyMcpConfig(ACfg) then
    Exit(3);
  if Fmt = 'json' then
  begin
    WriteLn(McpStatusJson(GetMcpStore));
    Exit(0);
  end;
  LLines := McpStatusLines(GetMcpStore);
  for I := 0 to High(LLines) do
    WriteLn(LLines[I]);
  Result := 0;
end;

end.
