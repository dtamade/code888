{ code888.server.schema — server JSON-RPC 面 schema 生成（M12 后置刀）

 * 借鉴 codex `generate-json-schema --out` 的 CLI 形态（编译期 derive + 静态
 * 输出，无运行时反射）；code888 侧为静态 JsonBuilder 构造的 JSON Schema
 * draft 2020-12 文档，覆盖方法面 / 参数 / 错误码 / 事件 kinds。
 * 禁止 uses FPC SysUtils。
 }
unit code888.server.schema;

{$I nextpas.core.settings.inc}

interface

{ 返回服务器 JSON-RPC 面 schema 文本（JsonBuilder 构造）。 }
function BuildServerSchema: string;

implementation

uses
  nextpas.core.json.builder,
  code888.version;

{ 单个方法元素（B 处于数组元素上下文之外；本过程写完一个完整元素）}
procedure WriteMethod(const B: IJsonBuilder; const AName: string;
  const AFields: array of string);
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
    B.Key(AFields[I]);
    B.BeginObject;
    B.Key('type');
    { 数组类字段（subscribe kinds / files 注入 / initialize 订阅声明）}
    if (AFields[I] = 'kinds') or (AFields[I] = 'files') or
       (AFields[I] = 'code888_events') then
      B.Str('array')
    else
      B.Str('string');
    B.EndObject;
  end;
  B.EndObject;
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
  B.Key('transport');
  B.Str('JSON-RPC 2.0 over TCP / Unix domain socket / stdio, LSP framing');

  B.Key('methods');
  B.BeginArray;
  { LSP 基础（initialize 声明一次：code888_events 可选订阅字段内联） }
  WriteMethod(B, 'initialize', ['code888_events']);
  WriteMethod(B, 'shutdown', []);
  WriteMethod(B, 'exit', []);
  { 鉴权 }
  WriteMethod(B, 'code888/auth', ['token']);
  { 会话 }
  WriteMethod(B, 'code888/session/create', ['id', 'root', 'worktree_id', 'profile', 'sandbox']);
  WriteMethod(B, 'code888/session/bind', ['sessionId', 'worktree_id']);
  WriteMethod(B, 'code888/session/unbind', ['sessionId']);
  { B185: 补刀 17 load + 刀 18 fork（agent 已分发、CONTRACT §31 +
    方法表承诺；此前静态 schema 漏行，客户端代码生成失真）。
    参数对齐 agent 冻结语义：id 必填，beforeMessageId 可选 fork。 }
  WriteMethod(B, 'code888/session/load', ['id', 'beforeMessageId']);
  WriteMethod(B, 'code888/turn/run', ['sessionId', 'text', 'files', 'profile', 'sandbox']);
  WriteMethod(B, 'code888/turn/cancel', ['sessionId']);
  WriteMethod(B, 'code888/state/get', ['sessionId']);
  { 文档 }
  WriteMethod(B, 'code888/documents', []);
  WriteMethod(B, 'textDocument/didOpen', ['textDocument']);
  WriteMethod(B, 'textDocument/didChange', ['textDocument', 'contentChanges']);
  WriteMethod(B, 'textDocument/didClose', ['textDocument']);
  { Wave 4 刀 16：扩展面 Freeze（命令三源合并 + IDE 上下文收/查；
    扩展本体仓外实现，仓内只冻协议形） }
  WriteMethod(B, 'code888/commands/list', ['root']);
  WriteMethod(B, 'code888/ide/context',
    ['selections', 'openTabs', 'activeTab']);
  WriteMethod(B, 'code888/ide/context/get', []);
  { 事件订阅（per-connection）}
  WriteMethod(B, 'code888/event/subscribe', ['kinds']);
  WriteMethod(B, 'code888/event/unsubscribe', ['kinds']);
  { 控制面 }
  WriteMethod(B, 'code888/control/ping', []);
  WriteMethod(B, 'code888/control/status', []);
  WriteMethod(B, 'code888/control/shutdown', []);
  B.EndArray;

  B.Key('errorCodes');
  B.BeginArray;
  B.BeginObject; B.Key('code'); B.Int(-32700); B.Key('name'); B.Str('Parse error'); B.EndObject;
  B.BeginObject; B.Key('code'); B.Int(-32601); B.Key('name'); B.Str('Method not found'); B.EndObject;
  B.BeginObject; B.Key('code'); B.Int(-32602); B.Key('name'); B.Str('Invalid params'); B.EndObject;
  B.BeginObject; B.Key('code'); B.Int(-32603); B.Key('name'); B.Str('Internal error'); B.EndObject;
  B.BeginObject; B.Key('code'); B.Int(-32001); B.Key('name'); B.Str('Unauthorized (code888/auth first)'); B.EndObject;
  B.EndArray;

  B.Key('eventKinds');
  B.BeginArray;
  B.BeginObject; B.Key('name'); B.Str('session_start'); B.EndObject;
  B.BeginObject; B.Key('name'); B.Str('session_end'); B.EndObject;
  B.BeginObject; B.Key('name'); B.Str('tool_use'); B.EndObject;
  B.BeginObject; B.Key('name'); B.Str('tool_result'); B.EndObject;
  B.BeginObject; B.Key('name'); B.Str('workspace_event'); B.EndObject;
  B.BeginObject; B.Key('name'); B.Str('budget_warning'); B.EndObject;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

end.