unit code888.tui.editor.lsp;

{**
 * T6.0 — 编辑器 LSP 窄口（L2 编辑器域，纯契约：零 IO、零线程、零文件策略）。
 *
 * 为什么单独一个 L2 单元（三方对照，AGENTS#3）：
 *   · grok-build `implementations/lsp/client.rs`：完整 async_lsp client（spawn/
 *     握手/请求超时/取消/诊断 store/能力策略），并用 Python mock server 覆盖
 *     full/incremental sync、push/pull diagnostics 等真实服务器形状；
 *   · opencode `docs/lsp.mdx`（本检出无实现）：产品面 LSP **默认关**、按扩展名
 *     自动起服务器、诊断作为 agent 反馈——「不启用时零开销」是产品级约束；
 *   · codex `codex-rs` 无编辑器 LSP 端口（只有 agent 工具面），说明「编辑器
 *     端口」与「agent 工具 LSP」应当分层，不能把同步工具调用塞进 UI 线程。
 *
 * 本单元只落**契约**，实现留给 T6.1：
 *   · `code888.lsp.*`（layer 3，runtime 同层）：transport（Content-Length
 *     framing/读写）+ client（生命周期/请求表/超时/取消/通知轮询）；
 *   · `code888.tui.lsp.bridge`（L4）：把本单元的 UTF-8 字节 change 转成
 *     LSP UTF-16 position 后注入页面。
 *
 * 不变量：
 *   · `DidOpen/DidChange/DidSave/DidClose` 只入队，不阻塞 UI；
 *   · `Request` 返回 id（可 `Cancel`），响应/通知经 `TryTake*` **非阻塞轮询**
 *     （无数据返回 False），绝不回调进 UI 线程；
 *   · 能力集是「服务器实际声明」的快照，编辑器据此决定菜单/补全面；
 *   · `TEditorLspNullPort` 是「LSP 未启用/服务器缺失」的零开销默认实现
 *     （opencode 默认关同形；T6.1 fail-soft 直接以 nil/本类兜底）。
 *}

{$mode objfpc}{$H+}

interface

type
  { 一次文档变更。坐标为 **UTF-8 字节**（与编辑器 buffer 单源一致）；
    T6.1 的 bridge 负责转 LSP 的 UTF-16 line/character。 }
  TEditorLspChange = record
    StartByte: Int64;        { 改动前起点（绝对字节） }
    OldLen: Int64;           { 被替换的旧字节数 }
    NewText: string;         { 新插入文本（UTF-8） }
  end;

  { 服务器能力（§6.3 精确集合；T6.1 从 initialize 结果映射）。 }
  TEditorLspCapability = (elcCompletion, elcHover, elcSignature, elcDefinition,
    elcReferences, elcRename, elcCodeAction, elcFormat, elcSemanticTokens,
    elcInlayHints, elcDiagnostics);
  TEditorLspCapabilities = set of TEditorLspCapability;

  { 编辑器 LSP 窄口。实现方（T6.1）持 IO/线程；消费方（页面/bridge）
    只做非阻塞轮询，UI 线程零等待。 }
  IEditorLspPort = interface
    ['{6C7E9B2A-4C1D-4E8F-9A31-2B5D7C0E8F14}']
    procedure DidOpen(const APath, AText, ALangId: string);
    procedure DidChange(const APath: string; AVersion: Int64;
      const AChange: TEditorLspChange);
    procedure DidSave(const APath: string);
    procedure DidClose(const APath: string);
    { 发起请求；返回单调递增 id（实现方定序）。参数/结果均为 JSON 串，
      端口不解释协议（codec 单源在 code888.lsp.codec，T6.1 落）。 }
    function Request(const AMethod, AParamsJson: string): Int64;
    procedure Cancel(ARequestId: Int64);
    { 非阻塞：有已完成响应则取出并返回 True；无则 False（出参不动）。 }
    function TryTakeResponse(out ARequestId: Int64;
      out APayloadJson: string): Boolean;
    { 非阻塞：诊断/日志/进度等服务器通知（method + params JSON）。 }
    function TryTakeNotification(out AMethod, APayloadJson: string): Boolean;
    function Capabilities: TEditorLspCapabilities;
  end;

{ 变更记录便捷构造（纯函数，测试/桥共用；字段顺序单源在此）。 }
function EditorLspChangeMake(AStartByte, AOldLen: Int64;
  const ANewText: string): TEditorLspChange;

{ 能力名（日志/帮助/门测；逐个映射，未知枚举值回 'unknown'）。 }
function EditorLspCapabilityName(ACap: TEditorLspCapability): string;

{ 能力集 → 稳定文本（枚举序、'|' 连接；空集回 ''）。 }
function EditorLspCapabilitySetToText(ACaps: TEditorLspCapabilities): string;

type
  { LSP 未启用 / 服务器缺失 / fail-soft 的零开销实现：写方法 no-op，
    轮询恒 False，能力空集。T6.1 的装配默认值。 }
  TEditorLspNullPort = class(TInterfacedObject, IEditorLspPort)
  public
    procedure DidOpen(const APath, AText, ALangId: string);
    procedure DidChange(const APath: string; AVersion: Int64;
      const AChange: TEditorLspChange);
    procedure DidSave(const APath: string);
    procedure DidClose(const APath: string);
    function Request(const AMethod, AParamsJson: string): Int64;
    procedure Cancel(ARequestId: Int64);
    function TryTakeResponse(out ARequestId: Int64;
      out APayloadJson: string): Boolean;
    function TryTakeNotification(out AMethod, APayloadJson: string): Boolean;
    function Capabilities: TEditorLspCapabilities;
  end;

implementation

function EditorLspChangeMake(AStartByte, AOldLen: Int64;
  const ANewText: string): TEditorLspChange;
begin
  Result.StartByte := AStartByte;
  Result.OldLen := AOldLen;
  Result.NewText := ANewText;
end;

function EditorLspCapabilityName(ACap: TEditorLspCapability): string;
begin
  Result := 'unknown';                { 枚举扩展时 fail-soft，不落未初始化 }
  case ACap of
    elcCompletion: Result := 'completion';
    elcHover: Result := 'hover';
    elcSignature: Result := 'signature';
    elcDefinition: Result := 'definition';
    elcReferences: Result := 'references';
    elcRename: Result := 'rename';
    elcCodeAction: Result := 'codeAction';
    elcFormat: Result := 'format';
    elcSemanticTokens: Result := 'semanticTokens';
    elcInlayHints: Result := 'inlayHints';
    elcDiagnostics: Result := 'diagnostics';
  end;
end;

function EditorLspCapabilitySetToText(ACaps: TEditorLspCapabilities): string;
var
  LC: TEditorLspCapability;
begin
  Result := '';
  for LC := Low(TEditorLspCapability) to High(TEditorLspCapability) do
    if LC in ACaps then
    begin
      if Result <> '' then
        Result := Result + '|';
      Result := Result + EditorLspCapabilityName(LC);
    end;
end;

{ ── TEditorLspNullPort：零开销兜底 ── }

procedure TEditorLspNullPort.DidOpen(const APath, AText, ALangId: string);
begin
end;

procedure TEditorLspNullPort.DidChange(const APath: string; AVersion: Int64;
  const AChange: TEditorLspChange);
begin
end;

procedure TEditorLspNullPort.DidSave(const APath: string);
begin
end;

procedure TEditorLspNullPort.DidClose(const APath: string);
begin
end;

function TEditorLspNullPort.Request(const AMethod, AParamsJson: string): Int64;
begin
  Result := 0;
end;

procedure TEditorLspNullPort.Cancel(ARequestId: Int64);
begin
end;

function TEditorLspNullPort.TryTakeResponse(out ARequestId: Int64;
  out APayloadJson: string): Boolean;
begin
  ARequestId := 0;
  APayloadJson := '';
  Result := False;
end;

function TEditorLspNullPort.TryTakeNotification(out AMethod, APayloadJson: string): Boolean;
begin
  AMethod := '';
  APayloadJson := '';
  Result := False;
end;

function TEditorLspNullPort.Capabilities: TEditorLspCapabilities;
begin
  Result := [];
end;

end.
