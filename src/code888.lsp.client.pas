unit code888.lsp.client;

{**
 * T6.1 L2 — 异步 LSP client 服务（layer 3：协议状态 + worker，不碰 UI）。
 *
 * 职责（CONTRACT §86 D/E）：
 *   · 一个有界 worker 线程：出队写帧、带预算读帧、分派 JSON-RPC 信封、
 *     扫请求 deadline、排水 stderr、探测子进程退出；
 *   · 生命周期：initialize(id 1)/initialized → ready；shutdown/exit →
 *     stopping/stopped；异常退出合成 -32002 并按 250/500/1000/2000ms
 *     退避重启；
 *   · 请求表：`Request` 返回单调 id，`Cancel` 发 `$/cancelRequest` 并立即
 *     合成 -32800；超时合成 -32001；晚到的真响应按未知 id 丢弃；
 *   · 背压：出队 1024（满则 `Request` 返回 0，不静默丢已承诺 id；
 *     通知满时丢最旧**非生命周期**帧并计数）；响应 1024、通知 256
 *     （满则丢最旧 + 计数）；
 *   · didChange 合并：同 path 只保留最新 version 的未发帧（`NotifyVersioned`）；
 *   · 服务器请求（workspace/configuration 等）统一回空结果，并以
 *     `code888/serverRequest` 通知入队（可观测，不实现完整能力协商）；
 *   · 重启不重放文档：发 `code888/serverRestarted` 通知，由 L4 bridge 在
 *     UI 线程用影子文档重放 didOpen（worker 绝不跨线程读 UI 影子）。
 *
 * 线程契约：
 *   · worker 是唯一调用 transport 的线程；
 *   · UI 线程只调 Start/Stop/Request/Cancel/Notify/TryTake*/等待器；
 *   · 所有共享态一把 `INativeMutex`，持锁期间零 IO。
 *
 * 明确不做：JSON 业务解释（诊断/补全等 = T6.2/T6.3）、UTF-16（L4 bridge）、
 * 进程/管道机制（L1 transport）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.sync,
  nextpas.core.thread.base,
  nextpas.core.time,
  code888.lsp.transport;

const
  kLspClientOutboundCap = 1024;
  kLspClientResponseCap = 1024;
  kLspClientNotificationCap = 256;
  kLspClientInitTimeoutMs = 5000;
  kLspClientShutdownTimeoutMs = 2000;
  kLspClientExitTimeoutMs = 2000;
  kLspClientDefaultRequestTimeoutMs = 10000;
  kLspClientMaxRestarts = 4;
  { 重启退避序列（ms）；attempt 1..4 依次取。 }
  kLspClientRestartBackoff: array[0..3] of Integer = (250, 500, 1000, 2000);

type
  TLspClientState = (lcsStopped, lcsStarting, lcsHandshake, lcsReady,
    lcsStopping, lcsFailed);

  TLspClientResponse = record
    Id: Int64;
    ResultJson: string;
    ErrorCode: Integer;     { 0 = 成功；负值为 JSON-RPC 错误码/合成码 }
    ErrorMessage: string;
  end;

  { 出队项：Frame 已含 Content-Length 头；MergeKey/Version 用于同文档
    didChange 合并（空 MergeKey = 不合并）。 }
  TLspOutboundItem = record
    Frame: string;
    Method: string;
    MergeKey: string;
    Version: Int64;
  end;

  { 有界 FIFO：Push 满返回 False；PushOrDropOldest 满时丢最旧**非生命周期**
    帧（仍满则 False）；PushVersioned 同 MergeKey 只留更新版本。
    非线程安全——调用方（client）持锁使用；门测可独立直驱。 }
  TLspOutboundQueue = class
  private
    FItems: array of TLspOutboundItem;
    FHead, FCount, FCap: Integer;
    FDropped: Int64;
    { 每个 MergeKey 已入队/已发出的最后版本：即使旧帧已出队，后续更旧
      版本也不得再入队（LSP didChange 版本必须单调）。 }
    FVersionKeys: array of string;
    FVersionNums: array of Int64;
    procedure Append(const AItem: TLspOutboundItem);
    procedure RemoveAt(AIndex: Integer);
    function VersionIndexOf(const AKey: string): Integer;
    procedure RememberVersion(const AKey: string; AVersion: Int64);
  public
    constructor Create(ACap: Integer);
    function Push(const AItem: TLspOutboundItem): Boolean;
    function PushOrDropOldest(const AItem: TLspOutboundItem): Boolean;
    function PushVersioned(const AItem: TLspOutboundItem): Boolean;
    function Pop(out AItem: TLspOutboundItem): Boolean;
    procedure Clear;
    property Count: Integer read FCount;
    property Capacity: Integer read FCap;
    property Dropped: Int64 read FDropped;
  end;

  { 响应队：满则丢最旧 + 计数。 }
  TLspResponseQueue = class
  private
    FItems: array of TLspClientResponse;
    FHead, FCount, FCap: Integer;
    FDropped: Int64;
    procedure Append(const AItem: TLspClientResponse);
  public
    constructor Create(ACap: Integer);
    procedure Push(const AItem: TLspClientResponse);
    function Pop(out AItem: TLspClientResponse): Boolean;
    procedure Clear;
    property Count: Integer read FCount;
    property Capacity: Integer read FCap;
    property Dropped: Int64 read FDropped;
  end;

  { 通知队：满则丢最旧 + 计数。 }
  TLspNotificationItem = record
    Method: string;
    ParamsJson: string;
  end;
  TLspNotificationQueue = class
  private
    FItems: array of TLspNotificationItem;
    FHead, FCount, FCap: Integer;
    FDropped: Int64;
    procedure Append(const AItem: TLspNotificationItem);
  public
    constructor Create(ACap: Integer);
    procedure Push(const AItem: TLspNotificationItem);
    function Pop(out AItem: TLspNotificationItem): Boolean;
    procedure Clear;
    property Count: Integer read FCount;
    property Capacity: Integer read FCap;
    property Dropped: Int64 read FDropped;
  end;

{ 生命周期方法名：队列满时不允许丢弃（initialize/initialized/shutdown/
  exit/$/cancelRequest）。纯函数，门测直驱。 }
function LspClientIsLifecycleMethod(const AMethod: string): Boolean;

type
  TLspClient = class;

  TLspClientWorker = class(TWorkerThread)
  private
    FClient: TLspClient;
  protected
    procedure Execute; override;
  public
    constructor Create(AClient: TLspClient);
  end;

  { Client 窄口：L4 bridge 只依赖此抽象；门测用脚本化假 client 覆盖桥
    状态机（不启线程/进程）。所有方法在 UI 线程调用（实现内部自行锁）。 }
  TLspClientBase = class
  public
    function Start(out AErr: string): Boolean; virtual; abstract;
    procedure Stop; virtual; abstract;
    function WaitReady(ATimeoutMs: Int32): Boolean; virtual; abstract;
    function WaitStopped(ATimeoutMs: Int32): Boolean; virtual; abstract;
    function State: TLspClientState; virtual; abstract;
    function Request(const AMethod, AParamsJson: string): Int64;
      virtual; abstract;
    procedure Cancel(ARequestId: Int64); virtual; abstract;
    { 精确入队（满返回 False，不丢任何旧帧）；didChange/didOpen 等顺序
      敏感通知用它，不能用会丢旧帧的 Notify。 }
    function NotifyExact(const AMethod, AParamsJson: string): Boolean;
      virtual; abstract;
    function TryTakeResponse(out AResponse: TLspClientResponse): Boolean;
      virtual; abstract;
    function TryTakeNotification(out AMethod, AParamsJson: string): Boolean;
      virtual; abstract;
    function InitResultJson: string; virtual; abstract;
    function LastError: string; virtual; abstract;
    { 会话代际：每次新连接（首次 Start / 重启成功）单调 +1。L4 桥据此在
      任何入口发现「换了服务器」，丢弃上一连接的关闭墓碑并全量重放，
      不依赖 serverRestarted 通知的轮询时序。 }
    function SessionGeneration: Int64; virtual; abstract;
  end;

  TLspClient = class(TLspClientBase)
  private
    FFactory: ILspTransportFactory;
    FTransport: TLspTransportBase;
    FWorker: TLspClientWorker;
    FLock: INativeMutex;
    FState: TLspClientState;
    FLastError: string;
    FInitResultJson: string;
    FStopRequested: Boolean;
    FAutoRestart: Boolean;
    FRequestTimeoutMs: Int64;
    FInitTimeoutMs: Int32;
    FRootUri: string;
    FNextId: Int64;
    FOutbound: TLspOutboundQueue;
    FResponses: TLspResponseQueue;
    FNotifications: TLspNotificationQueue;
    FPending: array of record
      Id: Int64;
      Deadline: UInt64;
    end;
    FInitDone: Boolean;
    FInitOk: Boolean;
    FInitError: string;
    FShutdownId: Int64;
    FShutdownSeen: Boolean;
    FUnknownResponses: Int64;
    FBadFrames: Int64;
    FRestartCount: Integer;
    FSessionGeneration: Int64;
    procedure Lock;
    procedure Unlock;
    function StopRequested: Boolean;
    procedure SetState(AState: TLspClientState);
    procedure SetFailed(const AMsg: string);
    procedure SetLastError(const AMsg: string);
    procedure FailAllPending(ACode: Integer; const AMsg: string);
    procedure PushResponse(const AItem: TLspClientResponse);
    procedure PushNotification(const AMethod, AParamsJson: string);
    procedure ParseErrorJson(const AJson: string; out ACode: Integer;
      out AMessage: string);
    procedure DispatchResponse(AId: Int64; const AResultJson,
      AErrorJson: string);
    function HandleServerRequest(const AIdJson, AMethod,
      AParamsJson: string): Boolean;
    function DispatchFrame(const ABody: string): Boolean;
    function Handshake: Boolean;
    procedure ScanTimeouts;
    procedure GracefulStop;
    function RestartAfterLoss(const AReason: string): Boolean;
    procedure MainLoop;
    procedure RunWorker;
    procedure JoinWorker;
  public
    constructor Create(const AFactory: ILspTransportFactory;
      ARequestTimeoutMs: Int64 = kLspClientDefaultRequestTimeoutMs);
    destructor Destroy; override;

    { 启动子进程 + worker；握手在 worker 内异步进行。返回 False 仅表示
      创建/启动子进程失败（服务器未安装等）；握手失败经 State=Failed、
      LastError 暴露。重复调用在活动状态返回 True。 }
    function Start(out AErr: string): Boolean; override;
    { 请求异步停止（非阻塞）；worker 做 shutdown→exit→有界收尸。 }
    procedure Stop; override;
    function WaitReady(ATimeoutMs: Int32): Boolean; override;
    function WaitStopped(ATimeoutMs: Int32): Boolean; override;

    function Request(const AMethod, AParamsJson: string): Int64; override;
    procedure Cancel(ARequestId: Int64); override;
    function NotifyExact(const AMethod, AParamsJson: string): Boolean; override;
    function Notify(const AMethod, AParamsJson: string): Boolean;
    function NotifyVersioned(const AKey: string; AVersion: Int64;
      const AMethod, AParamsJson: string): Boolean;
    function TryTakeResponse(out AResponse: TLspClientResponse): Boolean;
      override;
    function TryTakeNotification(out AMethod, AParamsJson: string): Boolean;
      override;

    function State: TLspClientState; override;
    function InitResultJson: string; override;
    function LastError: string; override;
    function OutboundCount: Integer;
    function OutboundDropped: Int64;
    function ResponseDropped: Int64;
    function NotificationDropped: Int64;
    function UnknownResponses: Int64;
    function BadFrames: Int64;
    function RestartCount: Integer;
    function SessionGeneration: Int64; override;

    property AutoRestart: Boolean read FAutoRestart write FAutoRestart;
    property RequestTimeoutMs: Int64 read FRequestTimeoutMs
      write FRequestTimeoutMs;
    property InitTimeoutMs: Int32 read FInitTimeoutMs write FInitTimeoutMs;
    { initialize 的 rootUri（空 = null）。Start 前设置。 }
    property RootUri: string read FRootUri write FRootUri;
  end;

{ initialize 的 params JSON（纯函数，零 IO）。T6.3 L0：ClientCapabilities
  必须完整 asked-for 9 个编辑器特性，否则「asked-for ∧ server-advertised」
  交集恒空、TEditorLspCapabilities 对应位恒 false、菜单全灰。导出供门测
  逐键断言（见 tests/tui/test_lsp_client.lpr）。 }
function LspInitializeParams(const ARootUri: string): string;

{ M2（2026-11-26 全仓审查）：JoinWorker 超时 detach 后登记的 orphan worker 数。
  正常路径恒 0；非 0 表示曾发生「Stop 打不断 worker 写」的病态情形（已放弃
  join 以避免 UI 永久挂死）。导出供门测断言。 }
function OrphanWorkerCount: Integer;

implementation

uses
  nextpas.core.exception,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.value,
  code888.tools.lsp.codec;

{ ── 纯策略 ── }

{ 队列满时不可丢的「会话状态」帧：生命周期 + 文档打开/关闭。didOpen
  丢掉会让服务器永远不知道文档存在（后续 didChange/诊断全失效），
  didClose 丢掉会泄漏服务器文档状态；两者不是幂等可重放的。didSave 丢
  仅影响保存动作，didChange 走版本合并，故不在此列。 }
function LspClientIsLifecycleMethod(const AMethod: string): Boolean;
begin
  Result := (AMethod = 'initialize') or (AMethod = 'initialized') or
    (AMethod = 'shutdown') or (AMethod = 'exit') or
    (AMethod = '$/cancelRequest') or
    (AMethod = 'textDocument/didOpen') or
    (AMethod = 'textDocument/didClose');
end;

{ ── TLspOutboundQueue ── }

constructor TLspOutboundQueue.Create(ACap: Integer);
begin
  inherited Create;
  FCap := ACap;
  if FCap < 1 then
    FCap := 1;
  FHead := 0;
  FCount := 0;
  FDropped := 0;
end;

procedure TLspOutboundQueue.Append(const AItem: TLspOutboundItem);
var
  LLen, LI: Integer;
begin
  LLen := System.Length(FItems);
  if FHead + FCount >= LLen then
  begin
    if FHead > 0 then
    begin
      { 管理类型用赋值压缩（Move 会绕过引用计数）。 }
      for LI := 0 to FCount - 1 do
        FItems[LI] := FItems[FHead + LI];
      SetLength(FItems, FCount);
      FHead := 0;
      LLen := FCount;
    end;
    if FHead + FCount >= LLen then
      SetLength(FItems, LLen + 64);
  end;
  FItems[FHead + FCount] := AItem;
  Inc(FCount);
end;

procedure TLspOutboundQueue.RemoveAt(AIndex: Integer);
var
  LI: Integer;
begin
  for LI := AIndex to FHead + FCount - 2 do
    FItems[LI] := FItems[LI + 1];
  FItems[FHead + FCount - 1] := Default(TLspOutboundItem);
  Dec(FCount);
end;

function TLspOutboundQueue.Push(const AItem: TLspOutboundItem): Boolean;
begin
  Result := False;
  if FCount >= FCap then
    Exit;
  Append(AItem);
  Result := True;
end;

function TLspOutboundQueue.VersionIndexOf(const AKey: string): Integer;
var
  LI: Integer;
begin
  for LI := 0 to High(FVersionKeys) do
    if FVersionKeys[LI] = AKey then
      Exit(LI);
  Result := -1;
end;

procedure TLspOutboundQueue.RememberVersion(const AKey: string;
  AVersion: Int64);
var
  LI: Integer;
begin
  LI := VersionIndexOf(AKey);
  if LI >= 0 then
    FVersionNums[LI] := AVersion
  else
  begin
    SetLength(FVersionKeys, System.Length(FVersionKeys) + 1);
    SetLength(FVersionNums, System.Length(FVersionNums) + 1);
    FVersionKeys[High(FVersionKeys)] := AKey;
    FVersionNums[High(FVersionNums)] := AVersion;
  end;
end;

function TLspOutboundQueue.PushOrDropOldest(
  const AItem: TLspOutboundItem): Boolean;
var
  LI: Integer;
begin
  if FCount < FCap then
  begin
    Append(AItem);
    Exit(True);
  end;
  for LI := FHead to FHead + FCount - 1 do
    if not LspClientIsLifecycleMethod(FItems[LI].Method) then
    begin
      RemoveAt(LI);
      Inc(FDropped);
      Append(AItem);
      Exit(True);
    end;
  Result := False;
end;

function TLspOutboundQueue.PushVersioned(
  const AItem: TLspOutboundItem): Boolean;
var
  LI: Integer;
begin
  if AItem.MergeKey <> '' then
  begin
    for LI := FHead to FHead + FCount - 1 do
      if FItems[LI].MergeKey = AItem.MergeKey then
      begin
        { 同 key 未发帧：新版本覆盖旧帧；旧版本到达说明调用方乱序，丢弃。 }
        if AItem.Version >= FItems[LI].Version then
        begin
          FItems[LI] := AItem;
          RememberVersion(AItem.MergeKey, AItem.Version);
        end;
        Exit(True);
      end;
    { 旧帧可能已出队/已发出：用最后版本记录挡住回退。 }
    LI := VersionIndexOf(AItem.MergeKey);
    if (LI >= 0) and (AItem.Version <= FVersionNums[LI]) then
      Exit(True);
    RememberVersion(AItem.MergeKey, AItem.Version);
  end;
  Result := PushOrDropOldest(AItem);
end;

function TLspOutboundQueue.Pop(out AItem: TLspOutboundItem): Boolean;
begin
  Result := False;
  AItem := Default(TLspOutboundItem);
  if FCount = 0 then
    Exit;
  AItem := FItems[FHead];
  FItems[FHead] := Default(TLspOutboundItem);
  Inc(FHead);
  Dec(FCount);
  if FCount = 0 then
  begin
    FHead := 0;
    SetLength(FItems, 0);
  end;
  Result := True;
end;

procedure TLspOutboundQueue.Clear;
begin
  FItems := nil;
  FHead := 0;
  FCount := 0;
  FDropped := 0;
  FVersionKeys := nil;
  FVersionNums := nil;
end;

{ ── TLspResponseQueue ── }

constructor TLspResponseQueue.Create(ACap: Integer);
begin
  inherited Create;
  FCap := ACap;
  if FCap < 1 then
    FCap := 1;
  FHead := 0;
  FCount := 0;
  FDropped := 0;
end;

procedure TLspResponseQueue.Append(const AItem: TLspClientResponse);
var
  LLen, LI: Integer;
begin
  LLen := System.Length(FItems);
  if FHead + FCount >= LLen then
  begin
    if FHead > 0 then
    begin
      for LI := 0 to FCount - 1 do
        FItems[LI] := FItems[FHead + LI];
      SetLength(FItems, FCount);
      FHead := 0;
      LLen := FCount;
    end;
    if FHead + FCount >= LLen then
      SetLength(FItems, LLen + 64);
  end;
  FItems[FHead + FCount] := AItem;
  Inc(FCount);
end;

procedure TLspResponseQueue.Push(const AItem: TLspClientResponse);
begin
  if FCount >= FCap then
  begin
    { 满：丢最旧（响应是终态结果，旧结果让位新结果并计数）。 }
    FItems[FHead] := Default(TLspClientResponse);
    Inc(FHead);
    Dec(FCount);
    Inc(FDropped);
  end;
  Append(AItem);
end;

function TLspResponseQueue.Pop(out AItem: TLspClientResponse): Boolean;
begin
  Result := False;
  AItem := Default(TLspClientResponse);
  if FCount = 0 then
    Exit;
  AItem := FItems[FHead];
  FItems[FHead] := Default(TLspClientResponse);
  Inc(FHead);
  Dec(FCount);
  if FCount = 0 then
  begin
    FHead := 0;
    SetLength(FItems, 0);
  end;
  Result := True;
end;

procedure TLspResponseQueue.Clear;
begin
  FItems := nil;
  FHead := 0;
  FCount := 0;
  FDropped := 0;
end;

{ ── TLspNotificationQueue ── }

constructor TLspNotificationQueue.Create(ACap: Integer);
begin
  inherited Create;
  FCap := ACap;
  if FCap < 1 then
    FCap := 1;
  FHead := 0;
  FCount := 0;
  FDropped := 0;
end;

procedure TLspNotificationQueue.Append(const AItem: TLspNotificationItem);
var
  LLen, LI: Integer;
begin
  LLen := System.Length(FItems);
  if FHead + FCount >= LLen then
  begin
    if FHead > 0 then
    begin
      for LI := 0 to FCount - 1 do
        FItems[LI] := FItems[FHead + LI];
      SetLength(FItems, FCount);
      FHead := 0;
      LLen := FCount;
    end;
    if FHead + FCount >= LLen then
      SetLength(FItems, LLen + 64);
  end;
  FItems[FHead + FCount] := AItem;
  Inc(FCount);
end;

procedure TLspNotificationQueue.Push(const AItem: TLspNotificationItem);
begin
  if FCount >= FCap then
  begin
    { 诊断洪泛：丢最旧 + 计数；bridge 只看最新快照时不会看到无限增长。 }
    FItems[FHead] := Default(TLspNotificationItem);
    Inc(FHead);
    Dec(FCount);
    Inc(FDropped);
  end;
  Append(AItem);
end;

function TLspNotificationQueue.Pop(out AItem: TLspNotificationItem): Boolean;
begin
  Result := False;
  AItem := Default(TLspNotificationItem);
  if FCount = 0 then
    Exit;
  AItem := FItems[FHead];
  FItems[FHead] := Default(TLspNotificationItem);
  Inc(FHead);
  Dec(FCount);
  if FCount = 0 then
  begin
    FHead := 0;
    SetLength(FItems, 0);
  end;
  Result := True;
end;

procedure TLspNotificationQueue.Clear;
begin
  FItems := nil;
  FHead := 0;
  FCount := 0;
  FDropped := 0;
end;

{ ── TLspClient ── }

function LspInitializeParams(const ARootUri: string): string;
var
  LB: IJsonBuilder;
begin
  LB := JsonBuilder(512);
  LB.BeginObject;
  LB.Key('processId'); LB.RawJson('null');
  LB.Key('clientInfo');
  LB.BeginObject;
  LB.Key('name'); LB.Str('code888');
  LB.Key('version'); LB.Str('0.1.0');
  LB.EndObject;
  LB.Key('rootUri');
  if ARootUri = '' then
    LB.RawJson('null')
  else
    LB.Str(ARootUri);
  LB.Key('capabilities');
  LB.BeginObject;
  LB.Key('textDocument');
  LB.BeginObject;
  LB.Key('synchronization');
  LB.BeginObject;
  LB.Key('didSave'); LB.Bool(True);
  LB.EndObject;
  LB.Key('hover');
  LB.BeginObject;
  LB.Key('contentFormat');
  LB.BeginArray; LB.Str('plaintext'); LB.Str('markdown'); LB.EndArray;
  LB.EndObject;
  LB.Key('completion');
  LB.BeginObject;
  LB.Key('completionItem');
  LB.BeginObject;
  LB.Key('snippetSupport'); LB.Bool(False);
  LB.EndObject;
  LB.EndObject;
  { T6.3 L0：补齐 7 个从未 asked-for 的编辑器特性。按 LSP 3.17 各能力
    对象形状显式声明（不是空对象），server 才会在 initialize result 里
    回对应 *Provider；否则 LspCapabilitiesFromInitialize 的对应位恒 false。 }
  LB.Key('signatureHelp');
  LB.BeginObject;
  LB.Key('signatureInformation');
  LB.BeginObject;
  LB.Key('parameterInformation');
  LB.BeginObject;
  LB.Key('labelOffsetSupport'); LB.Bool(True);
  LB.EndObject;
  LB.EndObject;
  LB.EndObject;
  LB.Key('definition');
  LB.BeginObject;
  LB.Key('linkSupport'); LB.Bool(True);
  LB.EndObject;
  LB.Key('references');
  LB.BeginObject;
  LB.EndObject;
  LB.Key('rename');
  LB.BeginObject;
  LB.Key('prepareSupport'); LB.Bool(True);
  LB.EndObject;
  LB.Key('codeAction');
  LB.BeginObject;
  LB.Key('codeActionLiteralSupport');
  LB.BeginObject;
  LB.Key('codeActionKind');
  LB.BeginObject;
  LB.Key('valueSet');
  LB.BeginArray;
  LB.Str('quickfix'); LB.Str('refactor'); LB.Str('source.organizeImports');
  LB.EndArray;
  LB.EndObject;
  LB.EndObject;
  LB.EndObject;
  LB.Key('formatting');
  LB.BeginObject;
  LB.EndObject;
  LB.Key('documentSymbol');
  LB.BeginObject;
  LB.Key('hierarchicalDocumentSymbolSupport'); LB.Bool(True);
  LB.EndObject;
  { T6.4 L0：语义 token / inlay hints 的 ClientCapabilities。L0 当初只声明
    T6.3 的 9 项，这两项从未 asked-for → 位图里 elcSemanticTokens/
    elcInlayHints 恒 false、默认关开关永远打不开。按 LSP 3.17 形状补。 }
  LB.Key('semanticTokens');
  LB.BeginObject;
  LB.Key('requests');
  LB.BeginObject;
  LB.Key('full'); LB.Bool(True);
  LB.Key('range'); LB.Bool(False);
  LB.EndObject;
  LB.Key('tokenTypes');
  LB.BeginArray;
  LB.Str('namespace'); LB.Str('type'); LB.Str('class'); LB.Str('enum');
  LB.Str('interface'); LB.Str('struct'); LB.Str('typeParameter');
  LB.Str('parameter'); LB.Str('variable'); LB.Str('property');
  LB.Str('enumMember'); LB.Str('event'); LB.Str('function');
  LB.Str('method'); LB.Str('macro'); LB.Str('keyword');
  LB.Str('modifier'); LB.Str('comment'); LB.Str('string');
  LB.Str('number'); LB.Str('regexp'); LB.Str('operator');
  LB.EndArray;
  LB.Key('tokenModifiers');
  LB.BeginArray;
  LB.Str('declaration'); LB.Str('definition'); LB.Str('readonly');
  LB.Str('static'); LB.Str('deprecated'); LB.Str('abstract');
  LB.Str('async'); LB.Str('modification'); LB.Str('documentation');
  LB.Str('defaultLibrary');
  LB.EndArray;
  LB.Key('formats');
  LB.BeginArray;
  LB.Str('relative');
  LB.EndArray;
  LB.Key('overlappingTokenSupport'); LB.Bool(False);
  LB.Key('multilineTokenSupport'); LB.Bool(False);
  LB.Key('serverCancelSupport'); LB.Bool(True);
  LB.Key('augmentsSyntaxTokens'); LB.Bool(True);
  LB.EndObject;
  LB.Key('inlayHint');
  LB.BeginObject;
  LB.Key('dynamicRegistration'); LB.Bool(False);
  LB.Key('resolveSupport');
  LB.BeginObject;
  LB.Key('properties');
  LB.BeginArray;
  LB.Str('tooltip');
  LB.EndArray;
  LB.EndObject;
  LB.EndObject;
  LB.Key('publishDiagnostics');
  LB.BeginObject;
  LB.Key('relatedInformation'); LB.Bool(False);
  LB.EndObject;
  LB.EndObject;
  LB.Key('workspace');
  LB.BeginObject;
  { 已实现 workspace/configuration：必须声明能力，否则服务器不会请求。 }
  LB.Key('configuration'); LB.Bool(True);
  LB.Key('workspaceFolders'); LB.Bool(False);
  LB.EndObject;
  LB.EndObject;
  LB.EndObject;   { 根对象 }
  Result := LB.ToString;
end;

constructor TLspClient.Create(const AFactory: ILspTransportFactory;
  ARequestTimeoutMs: Int64);
begin
  inherited Create;
  FFactory := AFactory;
  FRequestTimeoutMs := ARequestTimeoutMs;
  FInitTimeoutMs := kLspClientInitTimeoutMs;
  FAutoRestart := True;
  FLock := Mutex;
  FOutbound := TLspOutboundQueue.Create(kLspClientOutboundCap);
  FResponses := TLspResponseQueue.Create(kLspClientResponseCap);
  FNotifications := TLspNotificationQueue.Create(kLspClientNotificationCap);
  FState := lcsStopped;
  FNextId := 2;
end;

destructor TLspClient.Destroy;
begin
  Stop;
  JoinWorker;
  if FTransport <> nil then
  begin
    FTransport.Stop;
    FTransport.Free;
    FTransport := nil;
  end;
  FOutbound.Free;
  FResponses.Free;
  FNotifications.Free;
  FLock := nil;
  inherited Destroy;
end;

procedure TLspClient.Lock;
begin
  FLock.Acquire;
end;

procedure TLspClient.Unlock;
begin
  FLock.Release;
end;

function TLspClient.StopRequested: Boolean;
begin
  Lock;
  try
    Result := FStopRequested;
  finally
    Unlock;
  end;
end;

procedure TLspClient.SetState(AState: TLspClientState);
begin
  Lock;
  try
    { Stop 与握手竞态：一旦请求停止，ready 不上报（直接 stopping）。 }
    if FStopRequested and (AState = lcsReady) then
      FState := lcsStopping
    else
      FState := AState;
  finally
    Unlock;
  end;
end;

procedure TLspClient.SetFailed(const AMsg: string);
begin
  Lock;
  try
    FState := lcsFailed;
    FLastError := AMsg;
  finally
    Unlock;
  end;
end;

procedure TLspClient.SetLastError(const AMsg: string);
begin
  Lock;
  try
    FLastError := AMsg;
  finally
    Unlock;
  end;
end;

procedure TLspClient.FailAllPending(ACode: Integer; const AMsg: string);
var
  LI: Integer;
  LItem: TLspClientResponse;
begin
  { 调用方持锁。 }
  for LI := 0 to High(FPending) do
  begin
    LItem := Default(TLspClientResponse);
    LItem.Id := FPending[LI].Id;
    LItem.ErrorCode := ACode;
    LItem.ErrorMessage := AMsg;
    FResponses.Push(LItem);
  end;
  FPending := nil;
end;

procedure TLspClient.PushResponse(const AItem: TLspClientResponse);
begin
  Lock;
  try
    FResponses.Push(AItem);
  finally
    Unlock;
  end;
end;

procedure TLspClient.PushNotification(const AMethod, AParamsJson: string);
var
  LItem: TLspNotificationItem;
begin
  LItem.Method := AMethod;
  LItem.ParamsJson := AParamsJson;
  Lock;
  try
    FNotifications.Push(LItem);
  finally
    Unlock;
  end;
end;

procedure TLspClient.ParseErrorJson(const AJson: string;
  out ACode: Integer; out AMessage: string);
var
  LDoc: IJsonDocument;
  LRoot: TJsonValue;
begin
  ACode := -32603;
  AMessage := 'unknown error';
  if AJson = '' then
    Exit;
  LDoc := JsonParse(AJson);
  if LDoc.HasError or (not LDoc.Root.IsObject) then
    Exit;
  LRoot := LDoc.Root;
  if LRoot.ObjectHas('code') then
    ACode := Integer(LRoot.ObjectGet('code').AsInt);
  if LRoot.ObjectHas('message') then
    AMessage := code888.tools.lsp.codec.ViewStr(LRoot.ObjectGet('message'));
end;

procedure TLspClient.DispatchResponse(AId: Int64;
  const AResultJson, AErrorJson: string);
var
  LI: Integer;
  LFound: Boolean;
  LItem: TLspClientResponse;
begin
  { 握手响应：id 1 只在握手未完成时有效。 }
  if (AId = 1) and (not FInitDone) then
  begin
    FInitDone := True;
    if AErrorJson <> '' then
    begin
      ParseErrorJson(AErrorJson, LItem.ErrorCode, LItem.ErrorMessage);
      FInitOk := False;
      FInitError := 'initialize error ' + IntToStr(LItem.ErrorCode) + ': ' +
        LItem.ErrorMessage;
    end
    else
    begin
      FInitOk := True;
      Lock;
      try
        FInitResultJson := AResultJson;
      finally
        Unlock;
      end;
    end;
    Exit;
  end;
  if (FShutdownId <> 0) and (AId = FShutdownId) then
  begin
    FShutdownSeen := True;
    Exit;
  end;

  LFound := False;
  Lock;
  try
    for LI := 0 to High(FPending) do
      if FPending[LI].Id = AId then
      begin
        FPending[LI] := FPending[High(FPending)];
        SetLength(FPending, System.Length(FPending) - 1);
        LFound := True;
        Break;
      end;
    if not LFound then
      Inc(FUnknownResponses);
  finally
    Unlock;
  end;
  if not LFound then
    Exit;

  LItem := Default(TLspClientResponse);
  LItem.Id := AId;
  LItem.ResultJson := AResultJson;
  if AErrorJson <> '' then
    ParseErrorJson(AErrorJson, LItem.ErrorCode, LItem.ErrorMessage);
  PushResponse(LItem);
end;

function TLspClient.HandleServerRequest(const AIdJson, AMethod,
  AParamsJson: string): Boolean;
var
  LB: IJsonBuilder;
  LResult, LErr, LNoteParams: string;
  LDoc: IJsonDocument;
  LItems: TJsonValue;
  LCount, LI: Integer;
begin
  { 不实现完整能力协商：workspace/configuration 按 items 数量回等长
    null 数组（LSP 要求一项一个配置；恒回 [] 会让严格服务器越界），
    上限 1024 防服务器用超大 items 打爆内存；其余请求回 null。请求
    本身以通知入队供观测。 }
  if AMethod = 'workspace/configuration' then
  begin
    LCount := 0;
    if AParamsJson <> '' then
    begin
      LDoc := JsonParse(AParamsJson);
      if (not LDoc.HasError) and LDoc.Root.IsObject and
        LDoc.Root.ObjectHas('items') then
      begin
        LItems := LDoc.Root.ObjectGet('items');
        if LItems.IsArray then
          LCount := Integer(LItems.ArrayLen);
      end;
    end;
    if LCount > 1024 then
      LCount := 1024;
    LB := JsonBuilder(64 + LCount * 5);
    LB.BeginArray;
    for LI := 1 to LCount do
      LB.RawJson('null');
    LB.EndArray;
    LResult := LB.ToString;
  end
  else
    LResult := 'null';

  LB := JsonBuilder(128);
  LB.BeginObject;
  LB.Key('jsonrpc'); LB.Str('2.0');
  LB.Key('id');
  if AIdJson <> '' then
    LB.RawJson(AIdJson)
  else
    LB.RawJson('null');
  LB.Key('result'); LB.RawJson(LResult);
  LB.EndObject;
  if not FTransport.SendFrame(LspFrameEncode(LB.ToString), LErr) then
  begin
    SetLastError('server request response failed: ' + LErr);
    Exit(False);
  end;

  LB := JsonBuilder(256);
  LB.BeginObject;
  LB.Key('id');
  if AIdJson <> '' then
    LB.RawJson(AIdJson)
  else
    LB.RawJson('null');
  LB.Key('method'); LB.Str(AMethod);
  LB.Key('params');
  if AParamsJson = '' then
    LB.RawJson('null')
  else
    LB.RawJson(AParamsJson);
  LB.EndObject;
  LNoteParams := LB.ToString;
  PushNotification('code888/serverRequest', LNoteParams);
  Result := True;
end;

function TLspClient.DispatchFrame(const ABody: string): Boolean;
var
  LKind: TLspEnvelopeKind;
  LId: Int64;
  LIdJson, LMethod, LParams, LResult, LError: string;
begin
  Result := True;
  if not LspParseEnvelopeEx(ABody, LKind, LId, LIdJson, LMethod, LParams,
    LResult, LError) then
  begin
    Lock;
    try
      Inc(FBadFrames);
    finally
      Unlock;
    end;
    Exit;
  end;
  case LKind of
    lekResponse:
      DispatchResponse(LId, LResult, LError);
    lekRequest:
      Result := HandleServerRequest(LIdJson, LMethod, LParams);
    lekNotification:
      PushNotification(LMethod, LParams);
  else
    Lock;
    try
      Inc(FBadFrames);
    finally
      Unlock;
    end;
  end;
end;

procedure TLspClient.ScanTimeouts;
var
  LNow: UInt64;
  LI: Integer;
  LItem: TLspClientResponse;
begin
  LNow := GetTickCount64;
  Lock;
  try
    LI := 0;
    while LI < System.Length(FPending) do
      if FPending[LI].Deadline <= LNow then
      begin
        LItem := Default(TLspClientResponse);
        LItem.Id := FPending[LI].Id;
        LItem.ErrorCode := -32001;
        LItem.ErrorMessage := 'Request timed out';
        FResponses.Push(LItem);
        FPending[LI] := FPending[High(FPending)];
        SetLength(FPending, System.Length(FPending) - 1);
      end
      else
        Inc(LI);
  finally
    Unlock;
  end;
end;

function TLspClient.Handshake: Boolean;
var
  LErr, LBody: string;
  LOutcome: TLspReadOutcome;
  LDeadline, LLeft: UInt64;
  LCode: Integer;
begin
  Result := False;
  FInitDone := False;
  FInitOk := False;
  FInitError := '';
  FInitResultJson := '';
  SetState(lcsHandshake);
  if not FTransport.SendFrame(LspBuildRequest(1, 'initialize',
    LspInitializeParams(FRootUri)), LErr) then
  begin
    FInitError := 'initialize send failed: ' + LErr;
    Exit;
  end;
  LDeadline := GetTickCount64 + UInt64(FInitTimeoutMs);
  while GetTickCount64 < LDeadline do
  begin
    if StopRequested then
      Exit;
    FTransport.PollStderr;
    LLeft := LDeadline - GetTickCount64;
    if LLeft > 20 then
      LLeft := 20;
    LOutcome := FTransport.ReadFrame(Int32(LLeft), LBody, LErr);
    case LOutcome of
      lroFrame:
        begin
          if not DispatchFrame(LBody) then
          begin
            FInitError := 'initialize response write failed';
            Exit;
          end;
          if FInitDone then
          begin
            if not FInitOk then
              Exit;
            if not FTransport.SendFrame(LspBuildNotify('initialized', '{}'),
              LErr) then
            begin
              FInitError := 'initialized send failed: ' + LErr;
              Exit;
            end;
            SetState(lcsReady);
            Exit(True);
          end;
        end;
      lroEof, lroError:
        begin
          FInitError := 'transport lost during initialize: ' + LErr;
          Exit;
        end;
    else
      ; { lroTimeout = 正常预算分支，继续握手循环。 }
    end;
    if FTransport.TryWait(LCode) then
    begin
      FInitError := 'server exited during initialize (' +
        IntToStr(LCode) + ')';
      Exit;
    end;
  end;
  FInitError := 'initialize timeout';
end;

procedure TLspClient.GracefulStop;
var
  LErr, LBody: string;
  LOutcome: TLspReadOutcome;
  LDeadline: UInt64;
  LCode: Integer;
  LId: Int64;
begin
  SetState(lcsStopping);
  if FTransport = nil then
    Exit;
  if not FTransport.IsRunning then
    Exit;
  Lock;
  try
    LId := FNextId;
    Inc(FNextId);
    FShutdownId := LId;
    FShutdownSeen := False;
  finally
    Unlock;
  end;
  FTransport.SendFrame(LspBuildRequest(Integer(LId), 'shutdown', 'null'),
    LErr);
  LDeadline := GetTickCount64 + UInt64(kLspClientShutdownTimeoutMs);
  while (not FShutdownSeen) and (GetTickCount64 < LDeadline) do
  begin
    if FTransport.TryWait(LCode) then
      Break;
    LOutcome := FTransport.ReadFrame(20, LBody, LErr);
    if LOutcome = lroFrame then
      DispatchFrame(LBody)
    else if (LOutcome = lroEof) or (LOutcome = lroError) then
      Break;
    FTransport.PollStderr;
  end;
  if FTransport.IsRunning then
  begin
    FTransport.SendFrame(LspBuildNotify('exit', 'null'), LErr);
    LDeadline := GetTickCount64 + UInt64(kLspClientExitTimeoutMs);
    while (GetTickCount64 < LDeadline) and (not FTransport.TryWait(LCode)) do
    begin
      FTransport.PollStderr;
      MsSleep(10);
    end;
  end;
  FTransport.Stop;
end;

function TLspClient.RestartAfterLoss(const AReason: string): Boolean;
var
  LI, LAttempt: Integer;
  LWasReady: Boolean;
  LErr: string;
  LTransport: TLspTransportBase;
begin
  Result := False;
  Lock;
  try
    LWasReady := FState = lcsReady;
    FState := lcsStarting;
    FailAllPending(-32002, 'Server exited');
    FOutbound.Clear;
  finally
    Unlock;
  end;
  if FTransport <> nil then
  begin
    FTransport.Stop;
    FTransport.Free;
    FTransport := nil;
  end;
  if StopRequested then
    Exit;
  if (not FAutoRestart) or (not LWasReady) then
  begin
    SetFailed('transport lost: ' + AReason);
    Exit;
  end;
  SetLastError('transport lost: ' + AReason);
  for LAttempt := 1 to kLspClientMaxRestarts do
  begin
    if StopRequested then
      Exit;
    { 可中断退避：Stop 最多等一个 20ms 片。 }
    LI := 0;
    while (LI < kLspClientRestartBackoff[LAttempt - 1]) and
      (not StopRequested) do
    begin
      MsSleep(20);
      Inc(LI, 20);
    end;
    if StopRequested then
      Exit;
    LTransport := FFactory.CreateTransport(LErr);
    if LTransport = nil then
      Continue;
    if not LTransport.Start(LErr) then
    begin
      LTransport.Free;
      Continue;
    end;
    FTransport := LTransport;
    if Handshake then
    begin
      Lock;
      try
        FRestartCount := LAttempt;
        Inc(FSessionGeneration);
      finally
        Unlock;
      end;
      PushNotification('code888/serverRestarted',
        '{"attempt":' + IntToStr(LAttempt) + '}');
      Exit(True);
    end;
    SetLastError(FInitError);
    FTransport.Stop;
    FTransport.Free;
    FTransport := nil;
  end;
  SetFailed('restart failed: ' + AReason);
end;

procedure TLspClient.MainLoop;
var
  LItem: TLspOutboundItem;
  LErr, LBody: string;
  LOutcome: TLspReadOutcome;
  LCode, LFlushed, LDrained: Integer;
  LHas: Boolean;
begin
  while True do
  begin
    if StopRequested then
    begin
      GracefulStop;
      Exit;
    end;

    { 出队突发写（最多 64 帧/拍，避免长写饿死读）。 }
    LFlushed := 0;
    while LFlushed < 64 do
    begin
      Lock;
      try
        LHas := FOutbound.Pop(LItem);
      finally
        Unlock;
      end;
      if not LHas then
        Break;
      if not FTransport.SendFrame(LItem.Frame, LErr) then
      begin
        if not RestartAfterLoss('send failed: ' + LErr) then
          Exit;
        Break;
      end;
      Inc(LFlushed);
    end;
    if StopRequested then
      Continue;

    { 非阻塞排空（最多 64 帧/拍），一次 read 可带回多帧。 }
    LDrained := 0;
    while LDrained < 64 do
    begin
      LOutcome := FTransport.ReadFrame(0, LBody, LErr);
      if LOutcome <> lroFrame then
        Break;
      if not DispatchFrame(LBody) then
      begin
        if not RestartAfterLoss('response write failed') then
          Exit;
        Break;
      end;
      Inc(LDrained);
    end;

    if (LFlushed = 0) and (LDrained = 0) then
    begin
      LOutcome := FTransport.ReadFrame(20, LBody, LErr);
      if LOutcome = lroFrame then
      begin
        if not DispatchFrame(LBody) then
          if not RestartAfterLoss('response write failed') then
            Exit;
      end
      else if (LOutcome = lroEof) or (LOutcome = lroError) then
      begin
        if not RestartAfterLoss('read failed: ' + LErr) then
          Exit;
      end;
    end;

    FTransport.PollStderr;
    ScanTimeouts;
    if FTransport.TryWait(LCode) then
      if not RestartAfterLoss('server exited (' + IntToStr(LCode) + ')') then
        Exit;
  end;
end;

procedure TLspClient.RunWorker;
begin
  try
    try
      if not Handshake then
      begin
        if not StopRequested then
          SetFailed(FInitError);
      end
      else
        MainLoop;
    except
      on E: Exception do
        SetFailed('worker exception: ' + E.Message);
    end;
  finally
    if FTransport <> nil then
      FTransport.Stop;
    Lock;
    try
      if FState <> lcsFailed then
        FState := lcsStopped;
      FStopRequested := True;
      FailAllPending(-32002, 'Client stopped');
    finally
      Unlock;
    end;
  end;
end;

{ M2：有界 orphan worker 表（JoinWorker 超时后 detach 的 worker）。
  上限 8：正常路径永不入表；只有 Stop 打不断写这种病态情形才会进来，
  且每个 worker 都会在 transport 读超时（20ms）后自行看到停止旗标并退出，
  因此表不会被长期占满。满了就丢掉最老的一个（尽力而为，绝不阻塞调用方）。 }
const
  kMaxOrphanWorkers = 8;
var
  GOrphanWorkers: array of TLspClientWorker = nil;

procedure RegisterOrphanWorker(AWorker: TLspClientWorker);
var
  I: Integer;
begin
  if AWorker = nil then
    Exit;
  { 先回收已自行退出的。 }
  I := 0;
  while I < Length(GOrphanWorkers) do
  begin
    if GOrphanWorkers[I].WaitForTimeout(0) then
    begin
      GOrphanWorkers[I].Free;
      GOrphanWorkers[I] := GOrphanWorkers[High(GOrphanWorkers)];
      SetLength(GOrphanWorkers, Length(GOrphanWorkers) - 1);
    end
    else
      Inc(I);
  end;
  if Length(GOrphanWorkers) >= kMaxOrphanWorkers then
  begin
    { 表满：丢掉最老（仍可能未退出，放弃 join 是既定取舍）。 }
    GOrphanWorkers[0].Free;
    GOrphanWorkers[0] := GOrphanWorkers[High(GOrphanWorkers)];
    SetLength(GOrphanWorkers, Length(GOrphanWorkers) - 1);
  end;
  SetLength(GOrphanWorkers, Length(GOrphanWorkers) + 1);
  GOrphanWorkers[High(GOrphanWorkers)] := AWorker;
end;

function OrphanWorkerCount: Integer;
begin
  Result := Length(GOrphanWorkers);
end;

procedure TLspClient.JoinWorker;
var
  LWorker: TLspClientWorker;
begin
  LWorker := FWorker;
  FWorker := nil;
  if LWorker = nil then
    Exit;
  { M2（2026-11-26 全仓审查，UI 永久挂死）：**不得回落无界 WaitFor**。
    旧实现：`if not WaitForTimeout(5000) then LWorker.WaitFor;` —— 一旦 worker
    因任何原因没在 5s 内退出（典型：服务端停止读 stdin、管道写满导致 worker
    阻塞在 Write，而 Stop 又没能打断它），这一行就把**调用线程（TUI 主线程）**
    永久挂住，UI 彻底失去响应，且没有任何超时/取消能救回来。
    现改为：超时后**放弃 join**（detach）——把 worker 登记到有界 orphan 表，
    由后续 Stop/Destroy 再尝试收尸；本次返回并留具名告警。
    取舍：宁可短暂泄漏一个 worker（它有界自终止：transport 读超时 20ms 会让它
    醒来看到停止旗标后退出），也不能让 UI 线程永久挂死。 }
  if not LWorker.WaitForTimeout(5000) then
  begin
    RegisterOrphanWorker(LWorker);
    LWorker := nil;   { 不 Free：worker 可能仍在栈上跑，交给 orphan 表 }
  end;
  if LWorker <> nil then
    LWorker.Free;
end;

constructor TLspClientWorker.Create(AClient: TLspClient);
begin
  inherited Create;
  FClient := AClient;
end;

procedure TLspClientWorker.Execute;
begin
  FClient.RunWorker;
end;

function TLspClient.Start(out AErr: string): Boolean;
var
  LTransport: TLspTransportBase;
begin
  Result := False;
  AErr := '';
  case State of
    lcsStarting, lcsHandshake, lcsReady:
      Exit(True);
    lcsStopping:
      begin
        AErr := 'lsp: client is stopping';
        Exit;
      end;
  else
    ; { lcsStopped / lcsFailed：允许重启会话。 }
  end;
  if FWorker <> nil then
    JoinWorker;
  if FTransport <> nil then
  begin
    FTransport.Stop;
    FTransport.Free;
    FTransport := nil;
  end;
  Lock;
  try
    FState := lcsStarting;
    FLastError := '';
    FInitResultJson := '';
    FStopRequested := False;
    FNextId := 2;
    FShutdownId := 0;
    FShutdownSeen := False;
    FUnknownResponses := 0;
    FBadFrames := 0;
    FRestartCount := 0;
    FPending := nil;
    FOutbound.Clear;
    FResponses.Clear;
    FNotifications.Clear;
  finally
    Unlock;
  end;
  LTransport := FFactory.CreateTransport(AErr);
  if LTransport = nil then
  begin
    if AErr = '' then
      AErr := 'lsp: transport factory returned nil';
    Lock;
    try
      FailAllPending(-32002, AErr);
    finally
      Unlock;
    end;
    SetFailed(AErr);
    Exit;
  end;
  if not LTransport.Start(AErr) then
  begin
    LTransport.Free;
    Lock;
    try
      FailAllPending(-32002, AErr);
    finally
      Unlock;
    end;
    SetFailed(AErr);
    Exit;
  end;
  FTransport := LTransport;
  Lock;
  try
    Inc(FSessionGeneration);
  finally
    Unlock;
  end;
  FWorker := TLspClientWorker.Create(Self);
  FWorker.Start;
  Result := True;
end;

procedure TLspClient.Stop;
begin
  Lock;
  try
    FStopRequested := True;
    if FState in [lcsStarting, lcsHandshake, lcsReady] then
      FState := lcsStopping;
  finally
    Unlock;
  end;
end;

function TLspClient.WaitReady(ATimeoutMs: Int32): Boolean;
var
  LStart: UInt64;
  LState: TLspClientState;
begin
  LStart := GetTickCount64;
  repeat
    LState := State;
    if LState = lcsReady then
      Exit(True);
    if LState in [lcsStopped, lcsStopping, lcsFailed] then
      Exit(False);
    MsSleep(10);
  until GetTickCount64 - LStart >= UInt64(ATimeoutMs);
  Result := False;
end;

function TLspClient.WaitStopped(ATimeoutMs: Int32): Boolean;
var
  LStart: UInt64;
  LState: TLspClientState;
begin
  LStart := GetTickCount64;
  repeat
    LState := State;
    if LState in [lcsStopped, lcsFailed] then
    begin
      JoinWorker;
      Exit(True);
    end;
    MsSleep(10);
  until GetTickCount64 - LStart >= UInt64(ATimeoutMs);
  Result := False;
end;

function TLspClient.Request(const AMethod, AParamsJson: string): Int64;
var
  LItem: TLspOutboundItem;
  LState: TLspClientState;
  LId: Int64;
begin
  Result := 0;
  Lock;
  try
    LState := FState;
    if not (LState in [lcsStarting, lcsHandshake, lcsReady]) then
      Exit;
    if FOutbound.Count >= FOutbound.Capacity then
      Exit;
    LId := FNextId;
    Inc(FNextId);
    LItem := Default(TLspOutboundItem);
    LItem.Method := AMethod;
    LItem.Frame := LspBuildRequest(Integer(LId), AMethod, AParamsJson);
    FOutbound.Push(LItem);
    SetLength(FPending, System.Length(FPending) + 1);
    FPending[High(FPending)].Id := LId;
    FPending[High(FPending)].Deadline :=
      GetTickCount64 + UInt64(FRequestTimeoutMs);
    Result := LId;
  finally
    Unlock;
  end;
end;

procedure TLspClient.Cancel(ARequestId: Int64);
var
  LI: Integer;
  LFound: Boolean;
  LItem: TLspClientResponse;
  LB: IJsonBuilder;
  LParams: string;
begin
  LFound := False;
  Lock;
  try
    for LI := 0 to High(FPending) do
      if FPending[LI].Id = ARequestId then
      begin
        FPending[LI] := FPending[High(FPending)];
        SetLength(FPending, System.Length(FPending) - 1);
        LFound := True;
        Break;
      end;
    if LFound then
    begin
      LItem := Default(TLspClientResponse);
      LItem.Id := ARequestId;
      LItem.ErrorCode := -32800;
      LItem.ErrorMessage := 'Request cancelled';
      FResponses.Push(LItem);
    end;
  finally
    Unlock;
  end;
  if not LFound then
    Exit;
  LB := JsonBuilder(64);
  LB.BeginObject;
  LB.Key('id'); LB.Int(ARequestId);
  LB.EndObject;
  LParams := LB.ToString;
  Notify('$/cancelRequest', LParams);
end;

function TLspClient.Notify(const AMethod, AParamsJson: string): Boolean;
var
  LItem: TLspOutboundItem;
  LState: TLspClientState;
begin
  LItem := Default(TLspOutboundItem);
  LItem.Frame := LspBuildNotify(AMethod, AParamsJson);
  LItem.Method := AMethod;
  Lock;
  try
    LState := FState;
    if not (LState in [lcsStarting, lcsHandshake, lcsReady]) then
      Exit(False);
    Result := FOutbound.PushOrDropOldest(LItem);
  finally
    Unlock;
  end;
end;

function TLspClient.NotifyExact(const AMethod,
  AParamsJson: string): Boolean;
var
  LItem: TLspOutboundItem;
  LState: TLspClientState;
begin
  LItem := Default(TLspOutboundItem);
  LItem.Frame := LspBuildNotify(AMethod, AParamsJson);
  LItem.Method := AMethod;
  Lock;
  try
    LState := FState;
    if not (LState in [lcsStarting, lcsHandshake, lcsReady]) then
      Exit(False);
    { 精确入队：满即 False，绝不丢旧帧（didChange 顺序/完整性优先）。 }
    Result := FOutbound.Push(LItem);
  finally
    Unlock;
  end;
end;

function TLspClient.NotifyVersioned(const AKey: string; AVersion: Int64;
  const AMethod, AParamsJson: string): Boolean;
var
  LItem: TLspOutboundItem;
  LState: TLspClientState;
begin
  LItem := Default(TLspOutboundItem);
  LItem.Frame := LspBuildNotify(AMethod, AParamsJson);
  LItem.Method := AMethod;
  LItem.MergeKey := AKey;
  LItem.Version := AVersion;
  Lock;
  try
    LState := FState;
    if not (LState in [lcsStarting, lcsHandshake, lcsReady]) then
      Exit(False);
    Result := FOutbound.PushVersioned(LItem);
  finally
    Unlock;
  end;
end;

function TLspClient.TryTakeResponse(out AResponse: TLspClientResponse): Boolean;
begin
  Lock;
  try
    Result := FResponses.Pop(AResponse);
  finally
    Unlock;
  end;
end;

function TLspClient.TryTakeNotification(out AMethod, AParamsJson: string): Boolean;
var
  LItem: TLspNotificationItem;
begin
  Lock;
  try
    Result := FNotifications.Pop(LItem);
  finally
    Unlock;
  end;
  if Result then
  begin
    AMethod := LItem.Method;
    AParamsJson := LItem.ParamsJson;
  end
  else
  begin
    AMethod := '';
    AParamsJson := '';
  end;
end;

function TLspClient.State: TLspClientState;
begin
  Lock;
  try
    Result := FState;
  finally
    Unlock;
  end;
end;

function TLspClient.InitResultJson: string;
begin
  Lock;
  try
    Result := FInitResultJson;
  finally
    Unlock;
  end;
end;

function TLspClient.LastError: string;
begin
  Lock;
  try
    Result := FLastError;
  finally
    Unlock;
  end;
end;

function TLspClient.OutboundCount: Integer;
begin
  Lock;
  try
    Result := FOutbound.Count;
  finally
    Unlock;
  end;
end;

function TLspClient.OutboundDropped: Int64;
begin
  Lock;
  try
    Result := FOutbound.Dropped;
  finally
    Unlock;
  end;
end;

function TLspClient.ResponseDropped: Int64;
begin
  Lock;
  try
    Result := FResponses.Dropped;
  finally
    Unlock;
  end;
end;

function TLspClient.NotificationDropped: Int64;
begin
  Lock;
  try
    Result := FNotifications.Dropped;
  finally
    Unlock;
  end;
end;

function TLspClient.UnknownResponses: Int64;
begin
  Lock;
  try
    Result := FUnknownResponses;
  finally
    Unlock;
  end;
end;

function TLspClient.BadFrames: Int64;
begin
  Lock;
  try
    Result := FBadFrames;
  finally
    Unlock;
  end;
end;

function TLspClient.RestartCount: Integer;
begin
  Lock;
  try
    Result := FRestartCount;
  finally
    Unlock;
  end;
end;

function TLspClient.SessionGeneration: Int64;
begin
  Lock;
  try
    Result := FSessionGeneration;
  finally
    Unlock;
  end;
end;

end.
