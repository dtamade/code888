{ code888.server.schema — server JSON-RPC 面 schema 生成（M12 后置刀）

 * 借鉴 codex `generate-json-schema --out` 的 CLI 形态（编译期 derive + 静态
 * 输出，无运行时反射）；code888 侧为静态 JsonBuilder 构造的 JSON Schema
 * draft 2020-12 文档，覆盖方法面 / 参数 / 错误码 / 事件 kinds。
 * 禁止 uses FPC SysUtils。
 }
unit code888.server.schema;

{$I nextpas.core.settings.inc}

interface

{ Loopback freeze (P01): wire protocol version, single-sourced here.
  Independent of product version CODE888_VERSION ('0.2.0'): product may
  bump without breaking the loopback wire; wire breaks only when this
  constant bumps. Served via code888/hello (pre-auth).
  R-G25 pin (3 elements): current value = 1 + never-silent-bump (bump only
  with golden test_loopback_freeze table-length update + docs sync, silent
  bump is red) + wire-freeze pointer (freeze spec: tests/server/
  test_loopback_freeze.lpr + docs/server/CONTRACT.md loopback P01). }
const
  kServerProtocolVersion = 1;

{ Frozen method count (WriteMethod table length, hello included).
  Hello result echoes this; golden test_loopback_freeze pins table length. }
const
  kServerMethodCount = 41;

{ 返回服务器 JSON-RPC 面 schema 文本（JsonBuilder 构造）。 }
function BuildServerSchema: string;

type
  { Wave 4 刀 17：类型化字段描述（SDK 代码生成依据；类型/必填显式声明，
    不再按字段名推断）。FType 取 string|integer|boolean|array|object。 }
  TSchemaField = record
    Name: string;
    FType: string;
    Required: Boolean;
  end;

function SF(const AName, AType: string; ARequired: Boolean): TSchemaField;

implementation

uses
  nextpas.core.json.builder,
  code888.version,
  code888.server.rpc;

function SF(const AName, AType: string; ARequired: Boolean): TSchemaField;
begin
  Result.Name := AName;
  Result.FType := AType;
  Result.Required := ARequired;
end;

{ 单个方法元素（B 处于数组元素上下文之外；本过程写完一个完整元素）。
  形：{"name","params":{"f":{"type","required"}},"result":"<形名>"}。
  result 形名见 §9.2 结果形表（Null/Ack/Pong/NoResult 皆为冻结语义）。 }
procedure WriteMethod(const B: IJsonBuilder; const AName: string;
  const AFields: array of TSchemaField; const AResult: string);
var
  I: Integer;
begin
  B.BeginObject;
  B.Key('name');
  B.Str(AName);
  B.Key('params');
  B.BeginObject;
  for I := 0 to High(AFields) do
  begin
    B.Key(AFields[I].Name);
    B.BeginObject;
    B.Key('type');
    B.Str(AFields[I].FType);
    B.Key('required');
    B.Bool(AFields[I].Required);
    B.EndObject;
  end;
  B.EndObject;
  B.Key('result');
  B.Str(AResult);
  B.EndObject;
end;

function BuildServerSchema: string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(1024);
  B.BeginObject;
  B.Key('$schema');
  B.Str('https://json-schema.org/draft/2020-12/schema');
  B.Key('title');
  B.Str('code888 server JSON-RPC surface');
  B.Key('version');
  B.Str(CODE888_VERSION);
  B.Key('protocolVersion');
  B.Int(kServerProtocolVersion);
  B.Key('methodCount');
  B.Int(kServerMethodCount);
  B.Key('transport');
  B.Str('JSON-RPC 2.0 over TCP / Unix domain socket / stdio, LSP framing');

  B.Key('methods');
  B.BeginArray;
  { LSP 基础（initialize 声明一次：code888_events 可选订阅字段内联） }
  WriteMethod(B, 'initialize',
    [SF('code888_events', 'array', False)], 'InitCaps');
  WriteMethod(B, 'shutdown', [], 'NoResult');
  WriteMethod(B, 'exit', [], 'NoResult');
  { 鉴权 }
  WriteMethod(B, 'code888/auth', [SF('token', 'string', True)], 'Null');
  { Loopback freeze (P01): pre-auth hello. LR-40: protocol 1 only; a future
    protocolVersion is rejected with -32602 + minClientProtocol (structured
    fail-closed), while a compatible client gets serverVersion/capabilities.
    Reachable without prior
    code888/auth on TCP loopback / UDS / HTTP /rpc (agent + http gates). }
  WriteMethod(B, 'code888/hello',
    [SF('protocolVersion', 'integer', True),
     SF('client', 'string', False)], 'HelloInfo');
  { 会话 }
  WriteMethod(B, 'code888/session/create',
    [SF('id', 'string', False), SF('root', 'string', False),
     SF('worktree_id', 'string', False), SF('profile', 'string', False),
     SF('sandbox', 'string', False)], 'SessionRef');
  WriteMethod(B, 'code888/session/bind',
    [SF('sessionId', 'string', True),
     SF('worktree_id', 'string', True)], 'SessionRef');
  WriteMethod(B, 'code888/session/unbind',
    [SF('sessionId', 'string', True)], 'SessionRef');
  { B185: 补刀 17 load + 刀 18 fork（agent 已分发、CONTRACT §31 +
    方法表承诺；此前静态 schema 漏行，客户端代码生成失真）。
    参数对齐 agent 冻结语义：id 必填，beforeMessageId 可选 fork。 }
  WriteMethod(B, 'code888/session/load',
    [SF('id', 'string', True),
     SF('beforeMessageId', 'string', False)], 'SessionRef');
  { Wave 4 刀 18：脱敏全量导出（sanitize 缺省 true；destination=file|link，
    link 恒过三态门；响应导出文档 ExportDoc） }
  WriteMethod(B, 'code888/session/export',
    [SF('sessionId', 'string', True), SF('sanitize', 'boolean', False),
     SF('destination', 'string', False)], 'ExportDoc');
  { MC1.4 K1/K2：operationId = 客户端铸幂等键（optional；缺席=不去重，向后兼容）。
    去重键 (sessionId, operationId)，K2 经事件日志推导（accepted/done）+ owner
    在飞 admitted 单条目附着落地；K2a+K2b 行为门绿后 caps operationIdempotency=true。 }
  WriteMethod(B, 'code888/turn/run',
    [SF('sessionId', 'string', True), SF('text', 'string', False),
     SF('files', 'array', False), SF('profile', 'string', False),
     SF('sandbox', 'string', False), SF('operationId', 'string', False)],
    'TurnResult');
  { Wave 4 刀 17：取消 signal 语义冻结——幂等 + 可并发（不过 gate）+
    结果恒 null；未知会话在 scope 门 -32602（S6/S14 行为，SDK 可依赖） }
  WriteMethod(B, 'code888/turn/cancel',
    [SF('sessionId', 'string', True)], 'Null');
  { state/get 无 sessionId = 列表模式（S16 superset 行），有 = 快照；
    两形二选一，见 §9.2 结果形表 }
  WriteMethod(B, 'code888/state/get',
    [SF('sessionId', 'string', False)], 'StateSnapshot|SessionsList');
  { S2 双端审批仲裁（先到为准，后到 -32602 + data.code=approval-superseded；
    跟随端可决；key=MakeApprovalKey(tool,input)，session 域隔离；
    位置钉死：state/get 之后、documents 之前）。
    MC1.4 K3：generation=turn 代际（optional；在场失配→-32602 approval-stale
    先于 Claim 不录痕；缺席=盖当前代际，向后兼容）。 }
  WriteMethod(B, 'code888/approval/decide',
    [SF('sessionId', 'string', True), SF('key', 'string', True),
     SF('approved', 'boolean', True), SF('generation', 'integer', False)],
    'ApprovalRace');
  { P3-bpui1 断点管理三方法（key 服务端 BreakpointServerKeyOf 单源生成
    （P2-18：input 缺席即 tool-name-only 名键）；set/clear
    忙态 -32602 breakpoint-busy；单会话 64 封顶 -32002 breakpoint-shed；
    位置钉死：approval 后、permission 前）。 }
  WriteMethod(B, 'code888/breakpoint/set',
    [SF('sessionId', 'string', True), SF('id', 'string', True),
     SF('tool', 'string', True), SF('input', 'string', False),
     SF('enabled', 'boolean', False)], 'Ack');
  WriteMethod(B, 'code888/breakpoint/clear',
    [SF('sessionId', 'string', True), SF('id', 'string', True)], 'Ack');
  WriteMethod(B, 'code888/breakpoint/list',
    [SF('sessionId', 'string', True)], 'BreakpointList');
  { P3-bpui2 逐次命中裁决（等决中他端可决；首决 ApprovalRace 形，
    后到 -32602 breakpoint-superseded，无在飞 -32602 breakpoint-expired；
    不过 gate，位置钉死：list 后、permission 前）。 }
  WriteMethod(B, 'code888/breakpoint/decide',
    [SF('sessionId', 'string', True), SF('id', 'string', True),
     SF('approved', 'boolean', True)], 'ApprovalRace');
  { P2-8 jobs 只读面（会话域在表快照只读；结果形复用 BreakpointList
    行数组形（行键不同：id/state/beat/recorded）；位置钉死：decide 后、
    permission 前）。 }
  WriteMethod(B, 'code888/jobs/list',
    [SF('sessionId', 'string', True)], 'BreakpointList');
  { R01：daemon 后台会话控制面。start 立即返回 job；logs 按 cursor 拉帧；
    stop 幂等；rm 仅终态；respawn 以同 session/prompt 起新 job。 }
  WriteMethod(B, 'code888/bg/start',
    [SF('sessionId', 'string', True), SF('text', 'string', True),
     SF('root', 'string', True)], 'BgJob');
  WriteMethod(B, 'code888/bg/list', [], 'BgJobList');
  WriteMethod(B, 'code888/bg/logs',
    [SF('jobId', 'string', True), SF('after', 'int', False)], 'BgLogs');
  WriteMethod(B, 'code888/bg/stop',
    [SF('jobId', 'string', True)], 'BgJob');
  WriteMethod(B, 'code888/bg/rm',
    [SF('jobId', 'string', True)], 'NoResult');
  WriteMethod(B, 'code888/bg/respawn',
    [SF('jobId', 'string', True)], 'BgJob');
  { L2-4：daemon 生效档位查询（无参；响应 PermissionRules{rules:行协议}；
    CLI permission rules RPC-first 消费本方法；位置钉死：approval 后、
    documents 前）。 }
  WriteMethod(B, 'code888/permission/rules', [], 'PermissionRules');
  { 文档 }
  WriteMethod(B, 'code888/documents', [], 'DocumentsList');
  WriteMethod(B, 'textDocument/didOpen',
    [SF('textDocument', 'object', True)], 'NoResult');
  WriteMethod(B, 'textDocument/didChange',
    [SF('textDocument', 'object', True),
     SF('contentChanges', 'array', True)], 'NoResult');
  WriteMethod(B, 'textDocument/didClose',
    [SF('textDocument', 'object', True)], 'NoResult');
  { Wave 4 刀 16：扩展面 Freeze（命令三源合并 + IDE 上下文收/查；
    扩展本体仓外实现，仓内只冻协议形） }
  WriteMethod(B, 'code888/commands/list',
    [SF('root', 'string', False)], 'CommandsList');
  WriteMethod(B, 'code888/ide/context',
    [SF('selections', 'array', False), SF('openTabs', 'array', False),
     SF('activeTab', 'string', False)], 'Ack');
  WriteMethod(B, 'code888/ide/context/get', [], 'IdeContext');
  { 事件订阅（per-connection）}
  WriteMethod(B, 'code888/event/subscribe',
    [SF('kinds', 'array', False)], 'Null');
  WriteMethod(B, 'code888/event/unsubscribe',
    [SF('kinds', 'array', False)], 'Null');
  { P2-161 W4：事件流长连接读面（append-only 新方法；旧客户端忽略）。
    cursor 缺省 0=首帧快照；max 缺省 64、上限 256；MC2 epoch=hub 代际，
    旧 epoch 必 reset（daemon 重启同值 cursor 判别）。 }
  WriteMethod(B, 'code888/event/stream',
    [SF('sessionId', 'string', True), SF('cursor', 'integer', False),
     SF('max', 'integer', False), SF('epoch', 'string', False)],
    'EventStreamReply');
  { MC3：活动视图拉取面（内存生成内容；非持久事实）。 }
  WriteMethod(B, 'code888/activity/get',
    [SF('sessionId', 'string', True)], 'ActivitySnapshot');
  WriteMethod(B, 'code888/activity/stream',
    [SF('sessionId', 'string', True), SF('cursor', 'integer', False),
     SF('max', 'integer', False)], 'ActivityStreamReply');
  { 控制面 }
  WriteMethod(B, 'code888/control/ping', [], 'Pong');
  WriteMethod(B, 'code888/control/status', [], 'StatusInfo');
  WriteMethod(B, 'code888/control/shutdown', [], 'Null');
  B.EndArray;

  B.Key('errorCodes');
  B.BeginArray;
  B.BeginObject; B.Key('code'); B.Int(-32700); B.Key('name'); B.Str('Parse error'); B.EndObject;
  B.BeginObject; B.Key('code'); B.Int(-32601); B.Key('name'); B.Str('Method not found'); B.EndObject;
  B.BeginObject; B.Key('code'); B.Int(-32602); B.Key('name'); B.Str('Invalid params'); B.EndObject;
  B.BeginObject; B.Key('code'); B.Int(-32603); B.Key('name'); B.Str('Internal error'); B.EndObject;
  B.BeginObject; B.Key('code'); B.Int(-32001); B.Key('name'); B.Str('Unauthorized (code888/auth first)'); B.EndObject;
  { D2-T5：-32002 取 rpc 单源常量（值由 test_agent 钉顺序，见 server CONTRACT）。 }
  B.BeginObject; B.Key('code'); B.Int(JSONRPC_SERVER_BUSY); B.Key('name'); B.Str('Server busy (turn shed, retryable)'); B.EndObject;
  B.EndArray;

  B.Key('eventKinds');
  B.BeginArray;
  B.BeginObject; B.Key('name'); B.Str('session_start'); B.EndObject;
  B.BeginObject; B.Key('name'); B.Str('session_end'); B.EndObject;
  B.BeginObject; B.Key('name'); B.Str('tool_use'); B.EndObject;
  B.BeginObject; B.Key('name'); B.Str('tool_result'); B.EndObject;
  B.BeginObject; B.Key('name'); B.Str('workspace_event'); B.EndObject;
  B.BeginObject; B.Key('name'); B.Str('budget_warning'); B.EndObject;
  { P3-bpui2：逐次命中事件（订阅白名单可配，缺省全收即达；线面可携带）。 }
  B.BeginObject; B.Key('name'); B.Str('breakpoint-hit'); B.EndObject;
  B.EndArray;

  { Wave 4 刀 17：流式事件帧冻结（SDK 线序契约，见 CONTRACT §9.2）：
    通知 method 恒 `code888/event`；params 形恒
    {sessionId!, kind!, payload?}（payload 为协议事件原体，无则省略）；
    eventKinds 上表为核心集——线面可携带任意 protocol kind。 }
  B.Key('eventFrame');
  B.BeginObject;
  B.Key('method');
  B.Str('code888/event');
  B.Key('params');
  B.BeginObject;
  B.Key('sessionId');
  B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('required'); B.Bool(True); B.EndObject;
  B.Key('kind');
  B.BeginObject; B.Key('type'); B.Str('string');
  B.Key('required'); B.Bool(True); B.EndObject;
  B.Key('payload');
  B.BeginObject; B.Key('type'); B.Str('object');
  B.Key('required'); B.Bool(False); B.EndObject;
  B.EndObject;
  B.EndObject;
  B.EndObject;
  Result := B.ToString;
end;

end.