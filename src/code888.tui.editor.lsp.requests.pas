unit code888.tui.editor.lsp.requests;

{**
 * editor.lsp.requests — T6.3 L1：编辑器 LSP 特性请求编排纯模型（layer 4 feature 叶）。
 *
 * 三仓对照裁决（见 docs/plans/t6.3-lsp-features.md §2、CONTRACT §93）：
 *   · codex `file_search_popup.rs` / `task_mentions.rs`：**每特性单槽 +
 *     generation + debounce + 异步回灌**是 UI 最小充分形态；
 *   · grok-build `dispatch.rs`：同步 `timeout(30s).await` 的 agent 工具语义
 *     不可进 UI 线程；其 `pull.rs` 的 running/superseded 合并借鉴为同 kind 覆盖；
 *   · opencode：TODO 桩 runtime，仅反面基线。
 * T6.1 client **独占**请求表（id→in-flight / 超时 / 取消 / 重启）。本层**不建
 * 第二张 pending 表、不建第二个 client、不在 UI 线程等待**：只记「该面板最近
 * 一次发出的 id / 光标位置 / 文档版本」，每帧经 `TryTakeResponse` 非阻塞轮询。
 *
 * 领域类型有意与能力位图解耦（高复用 / 完整性）：
 *   · `TEditorLspFeature`（9 个 T6.3 请求特性）是「我发了什么」；
 *   · `TEditorLspCapabilities`（T6.0，11 位 server-advertised 快照）是
 *     「server 支持什么」。二者不是同一集合——T6.0 位图**没有 documentSymbol
 *     位**（outline 是 T6.3 第 9 特性），硬套枚举会伪造能力位。故能力门用
 *     自有 `TEditorLspFeatureSet`：`EditorLspFeatureGateOf` 精确映射有位的 8
 *     项，`EnableFeature/DisableFeature` 供调用方补/关位图未覆盖的项（L7
 *     documentSymbol 由 server advertised 显式使能，见规划 §3 L7）。这与
 *     codex `BuiltinCommandFlags` 与命令 kind 分离同形，且不改公共契约。
 *
 * 五条不变量（规划 §1.2）：
 *   1. id 关联 + gen 观测：`Request` 返回 id（0 = 门关 / 端口 nil / 队列满，
 *      槽保持 Idle，不发占位 pending）；每槽记全局单调 gen 与发起时
 *      DocVersion/Pos。gen 随结果带出供诊断，**不参与丢弃判定**（见 2）。
 *   2. 同 kind 覆盖：新请求 `Cancel(oldId)` 后槽换新 id——单槽语义下「id 在
 *      槽内」即等价于「这是最新一次请求」，旧响应自然落到 unknown。因此丢弃
 *      判定是 **id 匹配 + pos/doc_version 二次校验**（借鉴
 *      `chat_composer.rs:1870` 的 token 二次校验），不需要额外的 gen 比较。
 *      防打字时旧补全回填、光标移动后旧 hover 弹错位置。
 *   3. 错误即结果：bridge 的错误响应形状为顶层 error 对象（code + message）
 *      （`code888.tui.lsp.bridge.ErrorPayload` 单源）。本层解析为 eloError +
 *      ErrorCode/ErrorMessage，**不弹内容、不重试、不阻塞**；超时 -32001 /
 *      取消 -32800 / 退出 -32002 只清槽。
 *   4. 有界轮询：每帧最多 `kEditorLspRequestsMaxPerTick=64` 条（与
 *      `code888.tui.session.lsp` 通知泵同口径）；未取完的留在端口，下拍继续。
 *      `TryTakeResponse` 是破坏性取出，未知 id / 陈旧 / 畸形同样计入配额。
 *   5. 关闭 / 换文件 / 禁用：`CancelAll` 取消全部 pending + 清槽，不留半激活
 *      浮层；gen 保持单调（清槽后任何响应都是 unknown，不会误命中）。
 *
 * 零 IO / 零线程 / 零 UI 控件：借用 `IEditorLspPort`，参数 JSON 由调用方构造
 * （uri/position/range/context 属页面上下文，codec 单源在 code888.tools.lsp），
 * 本层不解释 LSP 业务语义、不碰 buffer、不做防抖时钟（debounce 在离输入最近的
 * UI 层，见规划 §1.3）。结果只是「可消费的纯记录」，渲染留在 L2+ 页面。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  code888.tui.editor.lsp;

const
  { 每帧响应泵上限：与 kLspSessionMaxNotificationsPerTick 同口径，防单帧
    JSON 解析预算失控；剩余响应留在端口，下一拍继续。 }
  kEditorLspRequestsMaxPerTick = 64;
  { 畸形 payload 的合成错误码（JSON-RPC 标准 parse error，不与 client 的
    -32001/-32800/-32002 冲突）。 }
  kEditorLspMalformedCode = -32700;

type
  { T6.3 的 9 个请求特性（规划 §4 逐特性契约）。与 server-advertised 能力位
    解耦：documentSymbol 在 T6.0 位图无位，仍是可发起的请求 kind。 }
  TEditorLspFeature = (elfCompletion, elfHover, elfSignature, elfDefinition,
    elfReferences, elfRename, elfCodeAction, elfFormat, elfDocumentSymbol,
    { T6.4 L1：语义 token / inlay hints（末位追加，既有序号不动）。
      位图有 elcSemanticTokens/elcInlayHints 位，由 EditorLspFeatureGateOf
      精确映射；默认关开关在页控，不在协调器。 }
    elfSemanticTokens, elfInlayHint);
  TEditorLspFeatureSet = set of TEditorLspFeature;

  TEditorLspSlotState = (elsIdle, elsWaiting);
  { 产出结果的种类：成功 / 顶层 error / 畸形（fail-soft）。stale / unknown
    不产出结果，只进统计。 }
  TEditorLspOutcome = (eloSuccess, eloError, eloMalformed);

  TEditorLspResult = record
    Feature: TEditorLspFeature;
    RequestId: Int64;
    Gen: Int64;
    Pos: Int64;
    DocVersion: Int64;
    PayloadJson: string;      { 成功 = 原始 result JSON（含 'null' / '[]'） }
    Outcome: TEditorLspOutcome;
    ErrorCode: Integer;       { 0 = 成功；负值为 JSON-RPC / 合成码 }
    ErrorMessage: string;
  end;
  TEditorLspResultArray = array of TEditorLspResult;

  TEditorLspRequestsStats = record
    RequestsSent: Int64;
    ResponsesTaken: Int64;    { 本层从端口取出的响应总数 }
    ResultsProduced: Int64;
    StaleDropped: Int64;      { id/gen/pos/version 不匹配 }
    UnknownDropped: Int64;    { 无任何槽命中（含已 Cancel 的迟到响应） }
    MalformedDropped: Int64;
    ErrorsConsumed: Int64;
    Cancels: Int64;
    Pending: Integer;         { 当前 elsWaiting 槽数 }
  end;

  TEditorLspSlot = record
    State: TEditorLspSlotState;
    PendingId: Int64;
    Gen: Int64;
    Pos: Int64;
    DocVersion: Int64;
  end;

  { 会话级单点：每特性单槽协调器。借用端口，不拥有。 }
  TEditorLspRequests = class
  private
    { 借用端口（与 TEditorLspSession 同形）：门测用普通类 + 手工 Free，
      避免接口引用计数与「测试自己 Free」双释放。生产侧端口由
      TLspEditorCtl 持有，生命周期覆盖本协调器。 }
    FPort: IEditorLspPort;
    FBitmapGate: TEditorLspFeatureSet;   { 由 TEditorLspCapabilities 派生的 8 位 }
    FGate: TEditorLspFeatureSet;
    FExplicitEnabled: TEditorLspFeatureSet;
    FExplicitDisabled: TEditorLspFeatureSet;
    FSlots: array[TEditorLspFeature] of TEditorLspSlot;
    FGen: Int64;
    FMaxPerTick: Integer;
    FStats: TEditorLspRequestsStats;
    FLastErrorFeature: TEditorLspFeature;
    FLastErrorCode: Integer;
    FLastErrorMessage: string;
    FHasLastError: Boolean;
    function GateOf(AFeature: TEditorLspFeature): Boolean;
    procedure RecomputeGate;
    procedure ClearSlot(AFeature: TEditorLspFeature);
    procedure RefreshPendingCount;
  public
    constructor Create(const APort: IEditorLspPort;
      AMaxPerTick: Integer = kEditorLspRequestsMaxPerTick);
    { 能力门：位图快照 → 8 位精确映射；显式 Enable/Disable 叠加在其上。
      新门不含而旧门含的特性若有 pending，立即 Cancel + 清槽（重启后能力
      消失不残留半激活请求）。 }
    procedure SetCapabilities(ACaps: TEditorLspCapabilities);
    procedure EnableFeature(AFeature: TEditorLspFeature);
    procedure DisableFeature(AFeature: TEditorLspFeature);
    function Gate: TEditorLspFeatureSet;
    function IsEnabled(AFeature: TEditorLspFeature): Boolean;

    { 发起请求。AMethod 由 EditorLspFeatureMethod 单源给出（不重复散落）；
      AParamsJson 由调用方按 codec 构造。返回 id（0 = 未发起）。同 kind 覆盖：
      Cancel(旧 id) + gen += 1。APos/ADocVersion 记入槽供 Poll 二次校验。 }
    function Request(AFeature: TEditorLspFeature;
      const AParamsJson: string; APos, ADocVersion: Int64;
      const AMethodOverride: string = ''): Int64;
    { 显式取消（Esc / 光标移动 / 关面）。 }
    procedure Cancel(AFeature: TEditorLspFeature);
    { 关闭 / 换文件 / 禁用：全部 Cancel + 清槽。 }
    procedure CancelAll;

    { 每帧有界轮询。AValidateStale=True 时做 pos/version 二次校验（打字 /
      光标移动类）；False 时只按 id/gen 丢弃（显式动作类，L4/L5 用）。返回
      本拍产出结果数，AResults 为本拍结果（覆盖式，调用方逐条消费）。 }
    function Poll(ACurrentPos, ACurrentDocVersion: Int64;
      AValidateStale: Boolean; out AResults: TEditorLspResultArray): Integer;

    function PendingId(AFeature: TEditorLspFeature): Int64;
    function SlotState(AFeature: TEditorLspFeature): TEditorLspSlotState;
    function Generation: Int64;
    function Stats: TEditorLspRequestsStats;
    function HasLastError: Boolean;
    function LastErrorFeature: TEditorLspFeature;
    function LastErrorCode: Integer;
    function LastErrorMessage: string;
  end;

{ ── 纯函数（零状态，门测 / L2+ 接线共用） ── }

{ 能力位图 → 请求能力门：精确映射 8 个有位图的特性；documentSymbol 不伪造
  （位图无位），由调用方 EnableFeature 按 server advertised 显式使能。 }
function EditorLspFeatureGateOf(
  ACaps: TEditorLspCapabilities): TEditorLspFeatureSet;
{ 特性名（日志 / 帮助 / 门测；枚举序稳定）。 }
function EditorLspFeatureName(AFeature: TEditorLspFeature): string;
{ 特性 → LSP 方法名（请求 method 单源，调用方不重复散落字面量）。 }
function EditorLspFeatureMethod(AFeature: TEditorLspFeature): string;
{ bridge 错误 payload 形状：`{"error":{"code":N,"message":"..."}}`。
  要求 error 为对象且同时含 code/message，避免把成功结果里恰好带 error
  字段的业务对象误判为错误。 }
function EditorLspParseError(const APayloadJson: string;
  out ACode: Integer; out AMessage: string): Boolean;
{ 合法 JSON（含 null / 数组 / 标量）→ True；空串 / 解析失败 → False。
  'null' 是 hover/definition 的常见合法结果，必须算 well-formed。 }
function EditorLspPayloadWellFormed(const APayloadJson: string): Boolean;

{ initialize 结果是否声明 `documentSymbolProvider`。T6.0 的 11 位能力集
  没有 documentSymbol 位（§94 裁决），故 outline 必须由 server-advertised
  显式使能——这是唯一真源，禁止伪造第 12 个位。 }
function EditorLspServerHasDocumentSymbol(
  const AInitResultJson: string): Boolean;

{ 行内 UTF-8 字节偏移 → LSP 的 UTF-16 code unit 列（0-based）。
  纯函数单源：bridge 的 LspUtf16ColOfByte 与编辑器补全请求共用同一份
  换算（4 字节码位 = 2 code units），不复制算法。越界按 [0, Len] 钳制。 }
function EditorLspUtf16ColOfByte(const ALinePrefix: string;
  AByteCol: Integer): Integer;

implementation

{ ── 私有辅助 ── }

function JsonText(const V: TJsonValue): string;
begin
  if V.IsStr then
    Result := V.AsStr.ToString
  else
    Result := '';
end;

type
  { payload 三态分类（内部单源）。Poll 热路径每条响应只 JsonParse 一次：
    畸形 → lpkMalformed；顶层 error 对象且 code/message 齐全 → lpkError；
    其余合法 JSON（含 null / 数组 / 标量 / 业务对象）→ lpkSuccess。 }
  TEditorLspPayloadKind = (lpkMalformed, lpkError, lpkSuccess);

{ 单次解析分类核心。ACode/AMessage 仅在 lpkError 时有效。 }
procedure ClassifyPayload(const APayloadJson: string;
  out AKind: TEditorLspPayloadKind; out ACode: Integer;
  out AMessage: string);
var
  LDoc: IJsonDocument;
  LRoot, LErr: TJsonValue;
  LRaw: Int64;
begin
  AKind := lpkMalformed;
  ACode := 0;
  AMessage := '';
  if APayloadJson = '' then
    Exit;
  LDoc := JsonParse(APayloadJson);
  if LDoc.HasError then
    Exit;
  AKind := lpkSuccess;
  if not LDoc.Root.IsObject then
    Exit;                      { 合法 JSON 标量/数组，无顶层 error 对象 }
  LRoot := LDoc.Root;
  if not LRoot.ObjectHas('error') then
    Exit;
  LErr := LRoot.ObjectGet('error');
  if (not LErr.IsObject) or (not LErr.ObjectHas('code')) or
    (not LErr.ObjectHas('message')) then
    Exit;                      { error 形状不全：fail-soft 当成功，不误判 }
  if not LErr.ObjectGet('code').IsInt then
    Exit;
  AKind := lpkError;
  { JSON-RPC error.code 是 Int64（标准值为小负整数）。Integer(AsInt)
    对 >2^31 会回绕（2^32→0 伪装「无错误码」、2^31→负极大）。
    双向饱和到 Integer 界，负数保真（标准 -32601/-32001/-32800 原样）。 }
  LRaw := LErr.ObjectGet('code').AsInt;
  if LRaw > High(Integer) then
    ACode := High(Integer)
  else if LRaw < Low(Integer) then
    ACode := Low(Integer)
  else
    ACode := Integer(LRaw);
  AMessage := JsonText(LErr.ObjectGet('message'));
end;

function EditorLspFeatureGateOf(
  ACaps: TEditorLspCapabilities): TEditorLspFeatureSet;
begin
  Result := [];
  if elcCompletion in ACaps then Include(Result, elfCompletion);
  if elcHover in ACaps then Include(Result, elfHover);
  if elcSignature in ACaps then Include(Result, elfSignature);
  if elcDefinition in ACaps then Include(Result, elfDefinition);
  if elcReferences in ACaps then Include(Result, elfReferences);
  if elcRename in ACaps then Include(Result, elfRename);
  if elcCodeAction in ACaps then Include(Result, elfCodeAction);
  if elcFormat in ACaps then Include(Result, elfFormat);
  { T6.4 L1：语义 token / inlay hints 位图有位，精确映射。 }
  if elcSemanticTokens in ACaps then Include(Result, elfSemanticTokens);
  if elcInlayHints in ACaps then Include(Result, elfInlayHint);
  { documentSymbol：T6.0 位图无位，故意不映射（不伪造）。 }
end;

function EditorLspFeatureName(AFeature: TEditorLspFeature): string;
begin
  Result := 'unknown';
  case AFeature of
    elfCompletion: Result := 'completion';
    elfHover: Result := 'hover';
    elfSignature: Result := 'signature';
    elfDefinition: Result := 'definition';
    elfReferences: Result := 'references';
    elfRename: Result := 'rename';
    elfCodeAction: Result := 'codeAction';
    elfFormat: Result := 'format';
    elfDocumentSymbol: Result := 'documentSymbol';
    elfSemanticTokens: Result := 'semanticTokens';
    elfInlayHint: Result := 'inlayHints';
  end;
end;

function EditorLspFeatureMethod(AFeature: TEditorLspFeature): string;
begin
  Result := '';
  case AFeature of
    elfCompletion: Result := 'textDocument/completion';
    elfHover: Result := 'textDocument/hover';
    elfSignature: Result := 'textDocument/signatureHelp';
    elfDefinition: Result := 'textDocument/definition';
    elfReferences: Result := 'textDocument/references';
    elfRename: Result := 'textDocument/rename';
    elfCodeAction: Result := 'textDocument/codeAction';
    elfFormat: Result := 'textDocument/formatting';
    elfDocumentSymbol: Result := 'textDocument/documentSymbol';
    elfSemanticTokens: Result := 'textDocument/semanticTokens/full';
    elfInlayHint: Result := 'textDocument/inlayHint';
  end;
end;

function EditorLspParseError(const APayloadJson: string;
  out ACode: Integer; out AMessage: string): Boolean;
var
  LKind: TEditorLspPayloadKind;
begin
  ClassifyPayload(APayloadJson, LKind, ACode, AMessage);
  Result := LKind = lpkError;
  if not Result then
  begin
    ACode := 0;
    AMessage := '';
  end;
end;

function EditorLspPayloadWellFormed(const APayloadJson: string): Boolean;
var
  LKind: TEditorLspPayloadKind;
  LCode: Integer;
  LMsg: string;
begin
  ClassifyPayload(APayloadJson, LKind, LCode, LMsg);
  Result := LKind <> lpkMalformed;
end;

function EditorLspServerHasDocumentSymbol(
  const AInitResultJson: string): Boolean;
var
  LDoc: IJsonDocument;
  LRoot, LCaps: TJsonValue;
begin
  Result := False;
  if AInitResultJson = '' then
    Exit;
  LDoc := JsonParse(AInitResultJson);
  if LDoc.HasError or (not LDoc.Root.IsObject) then
    Exit;
  LRoot := LDoc.Root;
  if LRoot.ObjectHas('capabilities') and
    LRoot.ObjectGet('capabilities').IsObject then
    LCaps := LRoot.ObjectGet('capabilities')
  else
    LCaps := LRoot;
  if not LCaps.ObjectHas('documentSymbolProvider') then
    Exit;
  { 与 bridge `ProviderOn` 同口径：bool 取真，对象/数组即声明开启。 }
  Result := (not LCaps.ObjectGet('documentSymbolProvider').IsBool) or
    LCaps.ObjectGet('documentSymbolProvider').AsBool;
end;

function EditorLspUtf16ColOfByte(const ALinePrefix: string;
  AByteCol: Integer): Integer;
var
  LI, LLen, LStep, LB: Integer;
begin
  LLen := System.Length(ALinePrefix);
  if AByteCol < 0 then
    AByteCol := 0;
  if AByteCol > LLen then
    AByteCol := LLen;
  Result := 0;
  LI := 1;
  while LI <= AByteCol do
  begin
    LB := Ord(ALinePrefix[LI]);
    if LB < $80 then
      LStep := 1
    else if (LB and $E0) = $C0 then
      LStep := 2
    else if (LB and $F0) = $E0 then
      LStep := 3
    else if (LB and $F8) = $F0 then
      LStep := 4
    else
      LStep := 1;
    { 4 字节码位（>U+FFFF）在 UTF-16 占 2 code units（surrogate pair）。 }
    if LStep = 4 then
      Inc(Result, 2)
    else
      Inc(Result);
    Inc(LI, LStep);
  end;
end;

{ ── TEditorLspRequests ── }

constructor TEditorLspRequests.Create(const APort: IEditorLspPort;
  AMaxPerTick: Integer);
var
  LF: TEditorLspFeature;
begin
  inherited Create;
  FPort := APort;
  if AMaxPerTick < 1 then
    AMaxPerTick := 1;
  FMaxPerTick := AMaxPerTick;
  FBitmapGate := [];
  FGate := [];
  FExplicitEnabled := [];
  FExplicitDisabled := [];
  for LF := Low(TEditorLspFeature) to High(TEditorLspFeature) do
    ClearSlot(LF);
  FGen := 0;
  FillChar(FStats, SizeOf(FStats), 0);
  FLastErrorFeature := elfCompletion;
  FLastErrorCode := 0;
  FLastErrorMessage := '';
  FHasLastError := False;
end;

procedure TEditorLspRequests.ClearSlot(AFeature: TEditorLspFeature);
begin
  FSlots[AFeature].State := elsIdle;
  FSlots[AFeature].PendingId := 0;
  FSlots[AFeature].Gen := 0;
  FSlots[AFeature].Pos := 0;
  FSlots[AFeature].DocVersion := 0;
end;

procedure TEditorLspRequests.RefreshPendingCount;
var
  LF: TEditorLspFeature;
  LN: Integer;
begin
  LN := 0;
  for LF := Low(TEditorLspFeature) to High(TEditorLspFeature) do
    if FSlots[LF].State = elsWaiting then
      Inc(LN);
  FStats.Pending := LN;
end;

procedure TEditorLspRequests.RecomputeGate;
begin
  { 位图派生 8 位 + 显式使能 - 显式禁用。documentSymbol 只能靠显式使能，
    这正是「位图无位」的诚实表达。 }
  FGate := (FBitmapGate + FExplicitEnabled) - FExplicitDisabled;
end;

function TEditorLspRequests.GateOf(AFeature: TEditorLspFeature): Boolean;
begin
  Result := AFeature in FGate;
end;

procedure TEditorLspRequests.SetCapabilities(
  ACaps: TEditorLspCapabilities);
var
  LF: TEditorLspFeature;
  LNewGate: TEditorLspFeatureSet;
begin
  FBitmapGate := EditorLspFeatureGateOf(ACaps);
  LNewGate := (FBitmapGate + FExplicitEnabled) - FExplicitDisabled;
  { 能力消失（重启 / 重协商）：撤掉仍 pending 的请求，不留半激活浮层。 }
  for LF := Low(TEditorLspFeature) to High(TEditorLspFeature) do
    if (LF in FGate) and (not (LF in LNewGate)) and
      (FSlots[LF].State = elsWaiting) then
    begin
      FPort.Cancel(FSlots[LF].PendingId);
      Inc(FStats.Cancels);
      ClearSlot(LF);
    end;
  FGate := LNewGate;
  RefreshPendingCount;
end;

procedure TEditorLspRequests.EnableFeature(AFeature: TEditorLspFeature);
begin
  Include(FExplicitEnabled, AFeature);
  Exclude(FExplicitDisabled, AFeature);
  RecomputeGate;
end;

procedure TEditorLspRequests.DisableFeature(AFeature: TEditorLspFeature);
begin
  Exclude(FExplicitEnabled, AFeature);
  Include(FExplicitDisabled, AFeature);
  if FSlots[AFeature].State = elsWaiting then
  begin
    FPort.Cancel(FSlots[AFeature].PendingId);
    Inc(FStats.Cancels);
    ClearSlot(AFeature);
  end;
  RecomputeGate;
  RefreshPendingCount;
end;

function TEditorLspRequests.Gate: TEditorLspFeatureSet;
begin
  Result := FGate;
end;

function TEditorLspRequests.IsEnabled(AFeature: TEditorLspFeature): Boolean;
begin
  Result := GateOf(AFeature);
end;

function TEditorLspRequests.Request(AFeature: TEditorLspFeature;
  const AParamsJson: string; APos, ADocVersion: Int64;
  const AMethodOverride: string): Int64;
var
  LOldId: Int64;
  LMethod: string;
begin
  Result := 0;
  if FPort = nil then
    Exit;
  if not GateOf(AFeature) then
  begin
    { 门关且有旧 pending：撤掉，防能力消失后回填。 }
    if FSlots[AFeature].State = elsWaiting then
    begin
      FPort.Cancel(FSlots[AFeature].PendingId);
      Inc(FStats.Cancels);
      ClearSlot(AFeature);
      RefreshPendingCount;
    end;
    Exit;
  end;
  { 同 kind 覆盖：Cancel 旧 id + gen 递增。client 会为被取消的 id 合成
    -32800 响应，稍后经 Poll 回来时槽已是新 id → 按 unknown/stale 丢弃。 }
  if FSlots[AFeature].State = elsWaiting then
  begin
    LOldId := FSlots[AFeature].PendingId;
    FPort.Cancel(LOldId);
    Inc(FStats.Cancels);
  end;
  Inc(FGen);
  if AMethodOverride <> '' then
    LMethod := AMethodOverride
  else
    LMethod := EditorLspFeatureMethod(AFeature);
  Result := FPort.Request(LMethod, AParamsJson);
  if Result = 0 then
  begin
    { 未就绪 / 队列满：视为「未发起」，槽保持 Idle，不发占位 pending。 }
    ClearSlot(AFeature);
    RefreshPendingCount;
    Exit;
  end;
  FSlots[AFeature].State := elsWaiting;
  FSlots[AFeature].PendingId := Result;
  FSlots[AFeature].Gen := FGen;
  FSlots[AFeature].Pos := APos;
  FSlots[AFeature].DocVersion := ADocVersion;
  Inc(FStats.RequestsSent);
  RefreshPendingCount;
end;

procedure TEditorLspRequests.Cancel(AFeature: TEditorLspFeature);
begin
  if FSlots[AFeature].State <> elsWaiting then
    Exit;
  if FPort <> nil then
    FPort.Cancel(FSlots[AFeature].PendingId);
  Inc(FStats.Cancels);
  ClearSlot(AFeature);
  RefreshPendingCount;
end;

procedure TEditorLspRequests.CancelAll;
var
  LF: TEditorLspFeature;
begin
  for LF := Low(TEditorLspFeature) to High(TEditorLspFeature) do
    Cancel(LF);
end;

function TEditorLspRequests.Poll(ACurrentPos, ACurrentDocVersion: Int64;
  AValidateStale: Boolean; out AResults: TEditorLspResultArray): Integer;
var
  LId: Int64;
  LPayload: string;
  LTaken: Integer;
  LN: Integer;
  LF: TEditorLspFeature;
  LHit: Boolean;
  LCode: Integer;
  LMsg: string;
  LStale: Boolean;
  LKind: TEditorLspPayloadKind;
begin
  { 不预分配 FMaxPerTick 条：结果通常 0–1 条，而每条含 3 个字符串字段，
    预分配 64 条在每帧都跑（60fps ≈ 300KB/s 纯分配噪声）。改为按需增长，
    容量仍受 FMaxPerTick 约束（While 循环条件保证上限）。 }
  SetLength(AResults, 0);
  LN := 0;
  LTaken := 0;
  if FPort = nil then
  begin
    SetLength(AResults, 0);
    Exit(0);
  end;
  while LTaken < FMaxPerTick do
  begin
    LId := 0;
    LPayload := '';
    if not FPort.TryTakeResponse(LId, LPayload) then
      Break;
    Inc(LTaken);
    Inc(FStats.ResponsesTaken);

    { 命中槽（单槽语义：一个 id 只可能属于一个 feature）。 }
    LHit := False;
    for LF := Low(TEditorLspFeature) to High(TEditorLspFeature) do
      if (FSlots[LF].State = elsWaiting) and
        (FSlots[LF].PendingId = LId) then
      begin
        LHit := True;
        Break;
      end;
    if not LHit then
    begin
      Inc(FStats.UnknownDropped);
      Continue;
    end;

    { 丢弃判定：**只有 id 匹配**。单槽语义下「id 在槽内」已经等价于「这是
      最新一次请求」——同 kind 覆盖时旧 id 立刻被 Cancel 且槽换新 id，旧响应
      落到 unknown。`Gen` 只随结果带出（可观测/诊断），不参与丢弃判定；
      早期注释把它写成「三重丢弃」是不准确的，此处订正。 }
    LStale := False;
    if AValidateStale then
      if (FSlots[LF].Pos <> ACurrentPos) or
        (FSlots[LF].DocVersion <> ACurrentDocVersion) then
        LStale := True;
    if LStale then
    begin
      Inc(FStats.StaleDropped);
      ClearSlot(LF);
      Continue;
    end;

    { 错误即结果 / 畸形 fail-soft：单次 JsonParse 三态分类（有界泵下
      每条响应只解析一次，避免 64 条 × 2 次解析打穿帧预算）。
      stale/unknown 在此之前已丢弃，不浪费解析。 }
    ClassifyPayload(LPayload, LKind, LCode, LMsg);
    if LKind = lpkMalformed then
    begin
      Inc(FStats.MalformedDropped);
      ClearSlot(LF);
      Continue;
    end;

    if LN >= System.Length(AResults) then
      SetLength(AResults, LN + 1);
    AResults[LN].Feature := LF;
    AResults[LN].RequestId := LId;
    AResults[LN].Gen := FSlots[LF].Gen;
    AResults[LN].Pos := FSlots[LF].Pos;
    AResults[LN].DocVersion := FSlots[LF].DocVersion;
    AResults[LN].PayloadJson := LPayload;
    AResults[LN].ErrorCode := 0;
    AResults[LN].ErrorMessage := '';
    if LKind = lpkError then
    begin
      AResults[LN].Outcome := eloError;
      AResults[LN].ErrorCode := LCode;
      AResults[LN].ErrorMessage := LMsg;
      Inc(FStats.ErrorsConsumed);
      FLastErrorFeature := LF;
      FLastErrorCode := LCode;
      FLastErrorMessage := LMsg;
      FHasLastError := True;
    end
    else
      AResults[LN].Outcome := eloSuccess;

    ClearSlot(LF);
    Inc(LN);
    Inc(FStats.ResultsProduced);
  end;
  SetLength(AResults, LN);
  RefreshPendingCount;
  Result := LN;
end;

function TEditorLspRequests.PendingId(AFeature: TEditorLspFeature): Int64;
begin
  if FSlots[AFeature].State = elsWaiting then
    Result := FSlots[AFeature].PendingId
  else
    Result := 0;
end;

function TEditorLspRequests.SlotState(
  AFeature: TEditorLspFeature): TEditorLspSlotState;
begin
  Result := FSlots[AFeature].State;
end;

function TEditorLspRequests.Generation: Int64;
begin
  Result := FGen;
end;

function TEditorLspRequests.Stats: TEditorLspRequestsStats;
begin
  RefreshPendingCount;
  Result := FStats;
end;

function TEditorLspRequests.HasLastError: Boolean;
begin
  Result := FHasLastError;
end;

function TEditorLspRequests.LastErrorFeature: TEditorLspFeature;
begin
  Result := FLastErrorFeature;
end;

function TEditorLspRequests.LastErrorCode: Integer;
begin
  Result := FLastErrorCode;
end;

function TEditorLspRequests.LastErrorMessage: string;
begin
  Result := FLastErrorMessage;
end;

end.
