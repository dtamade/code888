{ code888.server.eventhub — 进程级会话事件环（P2-161 W4）。

  背景：daemon 每条连接各自持有一个 `TAgentServer`（见 server.daemon
  `ServeAgentConnection`），`EmitEvent` 只回本连接；长连接跟随者要看到
  别的连接产生的事件，必须有进程级共享点。本单元是唯一共享点：

    - 每 session 一条单调 seq（从 1 起） + 最近 256 条事件环；
    - `Publish` 由任意线程（turn hook / 连接线程）调用，锁内只做值拷贝；
    - `Since` 由任意连接线程调用，返回 cursor 之后的事件；
    - cursor 过期（环已覆盖）或服务端 seq 回退（daemon 重启）→ reset，
      调用方以快照重建，不静默补洞。

  口径：
    - 环按 session 隔离，上限 `kEventHubMaxSessions` 条会话环，LRU 淘汰；
      会话级 seq 不跨 session 混排（与 opencode per-aggregate seq 同形）。
    - payload 超过 `kEventHubMaxPayloadBytes` 即不存原文（只留 kind 触发），
      防单条巨型事件放大 256 环内存；TUI 消费面只依赖 kind/cursor。
    - 无监听者注册表、无后台线程、无定时器：读侧按 cursor 拉取（W4 决策，
      见 docs/server/CONTRACT.md §9.40 三仓对照）。

  对照：
    - codex app-server：借 per-stream cursor 身份（remote_control/protocol.rs
      `Ack` cursor）；拒 `Lagged → log and continue`（静默丢事件会让跟随端
      停在旧状态）。
    - opencode bus.ts：借 per-aggregate 单调 seq + live/durable 双路；拒把
      全量事件持久化进本环（磁盘真相仍归 events.jsonl，环只做热回放）。
    - grok-build events/lag.rs：借显式 lag/reset 信号；拒把 session 内部
      状态排除在总线外（本环只存 kind/payload 原文，不解释会话语义）。

  禁止 uses FPC RTL。 }
unit code888.server.eventhub;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.sync,
  nextpas.core.sync.base,
  nextpas.core.time,
  nextpas.core.id.uuid;

const
  { 每 session 回放窗（ROADMAP P2-161 定值 256）。 }
  kEventHubRingMax = 256;
  { 会话环上限（活跃会话通常个位数；LRU 淘汰防恶意建会话撑爆内存）。 }
  kEventHubMaxSessions = 32;
  { 单条 payload 原文上限；超出只留 kind（TUI 触发面不依赖大 payload）。 }
  kEventHubMaxPayloadBytes = 65536;

type
  TEventHubEvent = record
    Seq: Int64;
    Kind: string;
    Payload: string;
  end;

  TEventHubEvents = array of TEventHubEvent;

  { 线程安全；生命周期随 daemon 段（见 server.daemon ServeAcceptLoop）。 }
  TEventHub = class
  private
    type
      TSessionRing = record
        SessionId: string;
        Seq: Int64;
        Count: Integer;
        Head: Integer; { 下一条写入下标 }
        LastTouchMs: QWord;
        Events: array[0..kEventHubRingMax - 1] of TEventHubEvent;
      end;
    var
      FMut: INativeMutex;
      FRings: array of TSessionRing;
      { MC2：hub 实例代际（UUID v7）。daemon 重启后 seq 归零，单靠 cursor
        无法判别「旧同值 cursor」；客户端回送本 epoch 即显式 reset。 }
      FEpoch: string;
    function FindRing(const ASessionId: string; ACreate: Boolean): Integer;
    procedure EvictOldest;
  public
    constructor Create;
    destructor Destroy; override;
    { MC2：hub 代际（创建即定，永不变）。线程安全只读。 }
    property Epoch: string read FEpoch;
    { 追加一条事件；返回该 session 的新 seq（从 1 起）。线程安全。 }
    function Publish(const ASessionId, AKind, APayload: string): Int64;
    { 当前 seq（无环即 0）。线程安全。 }
    function CursorOf(const ASessionId: string): Int64;
    { 取 AAfter 之后的事件（最多 AMax 条，AMax<=0 取默认 64，上限 256）。
      AReset=True 表示 AAfter 已不在环内或大于服务端 seq（调用方须快照重建）。
      返回该 session 当前 seq。线程安全。 }
    function Since(const ASessionId: string; AAfter: Int64; AMax: Integer;
      out AEvents: TEventHubEvents; out AReset: Boolean): Int64;
    { 测试/段收尾：清空全部环。 }
    procedure Clear;
    { 只读诊断：当前环数。 }
    function SessionCount: Integer;
  end;

implementation

constructor TEventHub.Create;
begin
  inherited Create;
  FMut := Mutex;
  SetLength(FRings, 0);
  FEpoch := UuidV7;
end;

destructor TEventHub.Destroy;
begin
  SetLength(FRings, 0);
  inherited Destroy;
end;

function TEventHub.FindRing(const ASessionId: string; ACreate: Boolean): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FRings) do
    if FRings[I].SessionId = ASessionId then
      Exit(I);
  if not ACreate then
    Exit(-1);
  if Length(FRings) >= kEventHubMaxSessions then
    EvictOldest;
  I := Length(FRings);
  SetLength(FRings, I + 1);
  FRings[I].SessionId := ASessionId;
  FRings[I].Seq := 0;
  FRings[I].Count := 0;
  FRings[I].Head := 0;
  FRings[I].LastTouchMs := GetTickCount64;
  Result := I;
end;

procedure TEventHub.EvictOldest;
var
  I, Oldest: Integer;
  OldestMs: QWord;
begin
  if Length(FRings) = 0 then
    Exit;
  Oldest := 0;
  OldestMs := FRings[0].LastTouchMs;
  for I := 1 to High(FRings) do
    if FRings[I].LastTouchMs < OldestMs then
    begin
      Oldest := I;
      OldestMs := FRings[I].LastTouchMs;
    end;
  { 保序删除（≤32 条，搬移成本可忽略）。 }
  for I := Oldest to High(FRings) - 1 do
    FRings[I] := FRings[I + 1];
  SetLength(FRings, Length(FRings) - 1);
end;

function TEventHub.Publish(const ASessionId, AKind, APayload: string): Int64;
var
  I: Integer;
  R: ^TSessionRing;
  LPayload: string;
begin
  FMut.Acquire;
  try
    I := FindRing(ASessionId, True);
    R := @FRings[I];
    Inc(R^.Seq);
    if Length(APayload) <= kEventHubMaxPayloadBytes then
      LPayload := APayload
    else
      LPayload := '';
    R^.Events[R^.Head].Seq := R^.Seq;
    R^.Events[R^.Head].Kind := AKind;
    R^.Events[R^.Head].Payload := LPayload;
    R^.Head := (R^.Head + 1) mod kEventHubRingMax;
    if R^.Count < kEventHubRingMax then
      Inc(R^.Count);
    R^.LastTouchMs := GetTickCount64;
    Result := R^.Seq;
  finally
    FMut.Release;
  end;
end;

function TEventHub.CursorOf(const ASessionId: string): Int64;
var
  I: Integer;
begin
  FMut.Acquire;
  try
    I := FindRing(ASessionId, False);
    if I < 0 then
      Result := 0
    else
      Result := FRings[I].Seq;
  finally
    FMut.Release;
  end;
end;

function TEventHub.Since(const ASessionId: string; AAfter: Int64;
  AMax: Integer; out AEvents: TEventHubEvents; out AReset: Boolean): Int64;
var
  I, N, LMax, LStart, LOffset, LIdx: Integer;
  R: ^TSessionRing;
  LOldest, LSeqNo: Int64;
begin
  AEvents := nil;
  AReset := False;
  if AMax <= 0 then
    LMax := 64
  else if AMax > kEventHubRingMax then
    LMax := kEventHubRingMax
  else
    LMax := AMax;
  FMut.Acquire;
  try
    I := FindRing(ASessionId, False);
    if I < 0 then
      Exit(0);
    R := @FRings[I];
    Result := R^.Seq;
    if AAfter > R^.Seq then
    begin
      { 服务端 seq 回退（daemon 重启）：旧 cursor 已无意义。 }
      AReset := True;
      Exit;
    end;
    if AAfter >= R^.Seq then
      Exit;
    if R^.Count = 0 then
    begin
      { seq 只增不减，Count=0 仅初始化；保守按 reset 处理。 }
      AReset := True;
      Exit;
    end;
    LOldest := R^.Seq - R^.Count + 1;
    if AAfter < LOldest - 1 then
    begin
      AReset := True;
      Exit;
    end;
    LStart := (R^.Head - R^.Count + kEventHubRingMax) mod kEventHubRingMax;
    N := 0;
    LSeqNo := AAfter + 1;
    while (LSeqNo <= R^.Seq) and (N < LMax) do
    begin
      LOffset := Integer(LSeqNo - LOldest);
      LIdx := (LStart + LOffset) mod kEventHubRingMax;
      SetLength(AEvents, N + 1);
      AEvents[N] := R^.Events[LIdx];
      Inc(N);
      Inc(LSeqNo);
    end;
    { MC2：分页 cursor 必须落在「本页最后一条」而非高水位——否则一页被
      LMax 截断时后续事件整段跳过（cursor 越页）。0 条时保持 R^.Seq。 }
    if N > 0 then
      Result := AAfter + N;
  finally
    FMut.Release;
  end;
end;

procedure TEventHub.Clear;
var
  I: Integer;
begin
  FMut.Acquire;
  try
    for I := 0 to High(FRings) do
    begin
      FRings[I].Seq := 0;
      FRings[I].Count := 0;
      FRings[I].Head := 0;
      FRings[I].LastTouchMs := 0;
    end;
    SetLength(FRings, 0);
  finally
    FMut.Release;
  end;
end;

function TEventHub.SessionCount: Integer;
begin
  FMut.Acquire;
  try
    Result := Length(FRings);
  finally
    FMut.Release;
  end;
end;

end.
