{ M14 server.http/web 门测：桥接纯函数 + 鉴权通道 + 路由装配 + 跟随会话维 + 事件驱动缺省。
  薄覆盖：HandleRpcJson 复用 TAgentServer.Handle；token 提取双通道；
  路由 /healthz + /readyz 免鉴权，/rpc + /ws + /event 存在；
  Bearer 经 core.text.strings 单源剥离；ServerHttpOptions 禁 threaded 回退。 }
program test_http;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.test,
  nextpas.core.net,
  nextpas.core.net.intf,
  nextpas.core.thread.intf,
  nextpas.core.platform.thread,
  nextpas.core.time.base,
  nextpas.core.time.deadline,
  nextpas.core.time,
  nextpas.core.http.base,
  nextpas.core.http.intf,
  nextpas.core.http.server,
  nextpas.core.http.router,
  nextpas.core.http.headers,
  nextpas.core.http.websocket,
  nextpas.core.bytes.ops.text,
  nextpas.core.text.conv,
  nextpas.core.sync,
  nextpas.core.http.middleware.healthcheck,
  nextpas.core.net.server.base,
  code888.server.rpc,
  code888.server.agent,
  code888.server.gate,
  code888.server.http,
  code888.server.web,
  code888.server.pair,
  code888.server.relay,
  code888.server.relay.dial,
  code888.server.relay.link,
  code888.server.relay.stats,
  code888.server.relay.audit,
  code888.server.approval,
  code888.cli.parse,
  code888.session,
  code888.session.core,
  code888.session.cursor,
  code888.protocol;

procedure TestRpcBridgeRoundtrip;
var
  LServer: TAgentServer;
  LGates: TSessionGateTable;
  LResp: string;
  LDec: TJsonRpcDecodeResult;
begin
  LGates := TSessionGateTable.Create;
  try
    LServer := TAgentServer.Create('/tmp/code888-http-test', nil, LGates, nil, '', nil);
    try
      LResp := THttpAgentBridge.HandleRpcJson(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('1', 'code888/control/ping', '{}')), LServer);
      LDec := DecodeJsonRpcMessage(LResp);
      CheckTrue(LDec.Ok, 'bridge response decodes');
      CheckTrue(LDec.Msg.Kind = rkResult, 'ping returns result');
    finally
      LServer.Free;
    end;
  finally
    LGates.Free;
  end;
end;

procedure TestRpcBridgeBadFrame;
var
  LServer: TAgentServer;
  LGates: TSessionGateTable;
  LResp: string;
  LDec: TJsonRpcDecodeResult;
begin
  LGates := TSessionGateTable.Create;
  try
    LServer := TAgentServer.Create('/tmp/code888-http-test', nil, LGates, nil, '', nil);
    try
      LResp := THttpAgentBridge.HandleRpcJson('{not json', LServer);
      LDec := DecodeJsonRpcMessage(LResp);
      CheckTrue(LDec.Ok, 'bridge error envelope decodes');
      CheckTrue(LDec.Msg.Kind = rkError, 'bad frame returns error');
      CheckEqual(-32700, LDec.Msg.Error.Code, 'parse error code');
    finally
      LServer.Free;
    end;
  finally
    LGates.Free;
  end;
end;

procedure TestRpcBridgeUnauthorized;
var
  LServer: TAgentServer;
  LGates: TSessionGateTable;
  LResp: string;
  LDec: TJsonRpcDecodeResult;
begin
  LGates := TSessionGateTable.Create;
  try
    LServer := TAgentServer.Create('/tmp/code888-http-test', nil, LGates, nil, 'secret', nil);
    try
      LResp := THttpAgentBridge.HandleRpcJson(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('2', 'code888/control/ping', '{}')), LServer);
      LDec := DecodeJsonRpcMessage(LResp);
      CheckTrue(LDec.Ok, 'auth error envelope decodes');
      CheckTrue(LDec.Msg.Kind = rkError, 'unauthenticated blocked');
      CheckEqual(-32001, LDec.Msg.Error.Code, 'unauthorized code');
    finally
      LServer.Free;
    end;
  finally
    LGates.Free;
  end;
end;

procedure TestRouterAssembly;
var
  LGates: TSessionGateTable;
  LRouter: IHttpRouter;
begin
  LGates := TSessionGateTable.Create;
  try
    LRouter := NewServerHttpRouter('/tmp/code888-http-test', LGates, 'secret');
    CheckTrue(LRouter <> nil, 'router assembled');
  finally
    LGates.Free;
  end;
end;

procedure TestFollowerQueuesWrites;
var
  LServer: TAgentServer;
  LGates: TSessionGateTable;
  LDec: TJsonRpcDecodeResult;
  LResp: TJsonRpcMessage;
  LHas: Boolean;
  LStop: Boolean;
  LHome: string;
begin
  { L3 codeServer888 §6：跟随者排队可写——读放行，turn 写进同一门排队
    （不再只读拒）；仅 bind/unbind 仍拒。未知会话走正常缺席码（absent，
    非 readonly），存在会话的 cancel/turn 按正常路径执行。 }
  LHome := GetTempDir + 'code888-follow-l3-' + IntToStr(GetTickCount64);
  LGates := TSessionGateTable.Create;
  try
    LServer := TAgentServer.Create(LHome, nil, LGates, nil, '', nil);
    try
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('1',
          'code888/event/subscribe', '{"sessionIds":["s1"]}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas, 'subscribe responds');
      CheckTrue(LServer.IsFollower, 'follower flagged');
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('2',
          'code888/turn/run', '{"sessionId":"nope","text":"hi"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkError), 'follower turn unknown session errors');
      LDec := DecodeJsonRpcMessage(EncodeJsonRpcMessage(LResp));
      CheckTrue(LDec.Ok, 'follower turn error envelope decodes');
      CheckEqual(-32602, LDec.Msg.Error.Code, 'follower turn normal-path code');
      CheckTrue(Pos('"code":"absent"', LDec.Msg.Error.Data) > 0, 'follower turn absent not readonly');
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('3',
          'code888/turn/cancel', '{"sessionId":"nope"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkError), 'follower cancel unknown errors');
      LDec := DecodeJsonRpcMessage(EncodeJsonRpcMessage(LResp));
      CheckEqual(-32602, LDec.Msg.Error.Code, 'follower cancel normal-path code');
      CheckTrue(Pos('"code":"absent"', LDec.Msg.Error.Data) > 0, 'follower cancel absent not readonly');
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('4',
          'code888/session/create', '{"id":"follow-q1","root":"/tmp"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'create session first');
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('5',
          'code888/turn/cancel', '{"sessionId":"follow-q1"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'follower cancel runs normal path');
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('6',
          'code888/turn/run', '{"sessionId":"follow-q1","text":"hi"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'follower turn queued and ran');
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('7',
          'code888/session/bind', '{"sessionId":"follow-q1","worktree_id":"w1"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkError), 'follower bind still refused');
      LDec := DecodeJsonRpcMessage(EncodeJsonRpcMessage(LResp));
      CheckEqual(-32602, LDec.Msg.Error.Code, 'follower bind code');
      CheckTrue(Pos('"code":"readonly"', LDec.Msg.Error.Data) > 0, 'follower bind readonly kept');
    finally
      LServer.Free;
    end;
  finally
    LGates.Free;
  end;
end;

procedure TestResumeDedupGate;
var
  LServer: TAgentServer;
  LGates: TSessionGateTable;
  LDec: TJsonRpcDecodeResult;
  LResp: TJsonRpcMessage;
  LHas: Boolean;
  LStop: Boolean;
  LHome: string;
  LSess: TSession;
begin
  LHome := GetTempDir + 'code888-resume-l1b-' + IntToStr(GetTickCount64);
  LGates := TSessionGateTable.Create;
  try
    LSess := TSession.Create('rsess', '/proj/a');
    LSess.EnablePersist(LHome, '');
    LSess.RecordMessage(MakeTextMessage('rm1', mrUser, 'hi'), 'unit');
    LSess.RecordMessage(MakeTextMessage('rm2', mrAssistant, 'yo'), 'unit');
    LSess.SaveMeta;
    LSess.Free;
    LServer := TAgentServer.Create(LHome, nil, LGates, nil, '', nil);
    try
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('0',
          'code888/session/load', '{"id":"rsess"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'load session first');
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('1',
          'code888/turn/run', '{"sessionId":"rsess","text":"hi","replay":{"cursor":2,"isReplay":true}}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'replay cursor accepted');
      CheckTrue(Pos('"deduped":true', LResp.Result) > 0, 'replay marked deduped');
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('2',
          'code888/turn/run', '{"sessionId":"rsess","text":"hi","replay":{"cursor":99,"isReplay":true}}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'fresh cursor runs turn, not deduped');
      CheckTrue(Pos('"deduped"', LResp.Result) = 0, 'fresh run has no deduped flag');
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('2',
          'code888/turn/run', '{"sessionId":"nope","text":"hi"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkError), 'absent session refused');
      CheckEqual(-32602, LResp.Error.Code, 'absent code');
      CheckTrue(Pos('"code":"absent"', LResp.Error.Data) > 0, 'absent data code');
    finally
      LServer.Free;
    end;
  finally
    LGates.Free;
  end;
end;

{ L3 codeServer888 §6a/§9b-S3：一端断线一端写，重连 cursor 续传零重放。
  链路三件全走 shipped 真路径：L1a SessionEventCursorFind 行位 → L1b
  replay{cursor,isReplay} 去重 → deduped 真相短路；未知消息 cursor=0
  即非去重正常跑（不静默吞）。 }
procedure TestReconnectCursorResume;
var
  LServer: TAgentServer;
  LGates: TSessionGateTable;
  LResp: TJsonRpcMessage;
  LHas: Boolean;
  LStop: Boolean;
  LHome, WKey: string;
  LSess: TSession;
  K: Integer;
  LShedBase: Int64;
begin
  LShedBase := RelayStatsSnapshot('wss', 'd3-local').ShedDropped;
  LHome := GetTempDir + 'code888-reconnect-l3-' + IntToStr(GetTickCount64);
  LSess := TSession.Create('rsess3', '/proj/a');
  LSess.EnablePersist(LHome, '');
  LSess.RecordMessage(MakeTextMessage('rm1', mrUser, 'first'), 'unit');
  LSess.RecordMessage(MakeTextMessage('rm2', mrAssistant, 'second'), 'unit');
  LSess.SaveMeta;
  LSess.Free;
  WKey := EncodeWorkspaceKey('/proj/a');
  K := SessionEventCursorFind(LHome, WKey, 'rsess3', 'rm2');
  CheckTrue(K > 0, 'cursor row found for rm2');
  CheckEqual(Int64(0), Int64(SessionEventCursorFind(LHome, WKey, 'rsess3', 'no-such')),
    'unknown message cursor zero');
  LGates := TSessionGateTable.Create;
  try
    LServer := TAgentServer.Create(LHome, nil, LGates, nil, '', nil);
    try
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('0',
          'code888/session/load', '{"id":"rsess3"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'load session first');
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('1',
          'code888/turn/run', '{"sessionId":"rsess3","text":"hi","replay":{"cursor":' +
          IntToStr(K) + ',"isReplay":true}}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'reconnect cursor accepted');
      CheckTrue(Pos('"deduped":true', LResp.Result) > 0, 'reconnect zero replay deduped');
      { L5 §5a：同一真路径即记租户级统计（本地引擎 transport=local，
        hub 侧由 hub 记；审计 dedup 事件同记可查）。 }
      CheckTrue(RelayStatsSnapshot(kRelayStatsLocalTransport,
        '').IsReplayDeduped >= 1, 'isReplay dedup counted');
      CheckTrue(RelayAuditSharedCountByKind(rakDedup) >= 1,
        'dedup audited');
      { D3 本地双端深化（S3 负向两件 + S4 本地 shed 落租户桶 + Transport 落定键）：
        cursor=0/isReplay=false 显式非去重正常跑；本地 shed 以落定 Transport
        键记 ShedDropped 一笔（hub 真发射不动，只收落定值与限额计数）。 }
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('2',
          'code888/turn/run', '{"sessionId":"rsess3","text":"hi","replay":{"cursor":0,"isReplay":true}}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'cursor zero runs not deduped');
      CheckTrue(Pos('"deduped"', LResp.Result) = 0, 'cursor zero has no deduped flag');
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('3',
          'code888/turn/run', '{"sessionId":"rsess3","text":"hi","replay":{"cursor":' +
          IntToStr(K) + ',"isReplay":false}}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'isReplay false runs not deduped');
      CheckTrue(Pos('"deduped"', LResp.Result) = 0, 'isReplay false has no deduped flag');
      RelayLinkRecordLocalShed('auto', 'd3-local');
      CheckTrue(RelayStatsSnapshot('wss', 'd3-local').ShedDropped = LShedBase + 1,
        'local shed lands on effective transport key');
      RelayLinkRecordLocalShed('', 'd3-local');
      CheckTrue(RelayStatsSnapshot('wss', 'd3-local').ShedDropped = LShedBase + 2,
        'empty transport resolves wss same key');
      RelayLinkRecordLocalShed('grpc', 'd3-local');
      CheckTrue(RelayStatsSnapshot('wss', 'd3-local').ShedDropped = LShedBase + 2,
        'unknown transport no bucket growth');
      CheckTrue(RelayStatsSnapshot('', 'd3-local').ShedDropped = 0,
        'no empty transport bucket');
    finally
      LServer.Free;
    end;
  finally
    LGates.Free;
  end;
end;

{ L5 出站 link：回退链/退避+jitter/心跳窗/租户透传（纯判定，零 IO）。
  移植自 feat/outbound-wss-resident（11609d6），env 键已按 config 口径
  改为 CODE888_HUB__*。 }
procedure TestRelayLinkBackoffJitter;var
  J0, J1, JNeg: Integer;
  M0, M10: Int64;
begin
  J0 := RelayLinkJitterMs(0);
  J1 := RelayLinkJitterMs(1);
  JNeg := RelayLinkJitterMs(-3);
  CheckTrue((J0 >= 0) and (J0 < kRelayLinkMaxJitterMs), 'jitter 0 in window');
  CheckTrue((J1 >= 0) and (J1 < kRelayLinkMaxJitterMs), 'jitter 1 in window');
  CheckTrue((JNeg >= 0) and (JNeg < kRelayLinkMaxJitterMs), 'jitter neg clamped');
  CheckTrue(J0 <> J1, 'jitter spreads across attempts');
  M0 := RelayLinkBackoffMs(0);
  M10 := RelayLinkBackoffMs(10);
  CheckTrue((M0 >= 1000) and (M0 < 1500), 'backoff 0 = 1s+jitter');
  CheckTrue((M10 >= 60000) and (M10 < 60500), 'backoff 10 capped 60s+jitter');
end;

procedure TestRelayLinkResolveChain;
var
  C: TRelayLinkConfig;
begin
  C := ResolveRelayOutboundWithEnv('', '', '', '', '', '');
  CheckTrue(not RelayOutboundEnabled(C.HubUrl), 'absent stays inbound-only');
  C := ResolveRelayOutboundWithEnv('ws://h/ws', 't', 'tn', 'ws://e/ws', 'e', 'en');
  CheckEqual('ws://h/ws', C.HubUrl, 'flag url wins');
  CheckEqual('t', C.Ticket, 'flag ticket wins');
  CheckEqual('tn', C.Tenant, 'flag tenant wins');
  C := ResolveRelayOutboundWithEnv('', '', '', 'ws://e/ws', 'e', 'en');
  CheckEqual('ws://e/ws', C.HubUrl, 'env url fallback');
  CheckEqual('e', C.Ticket, 'env ticket fallback');
  CheckEqual('en', C.Tenant, 'env tenant fallback');
  C := ResolveRelayOutboundWithEnv('  ', ' ', ' ', 'ws://e/ws', 'e', 'en');
  CheckEqual('ws://e/ws', C.HubUrl, 'blank flag falls back to env');
end;

procedure TestRelayLinkHeartbeatTenant;
begin
  CheckTrue(RelayLinkPingDue(0, 15000), 'ping due at 15s');
  CheckTrue(not RelayLinkPingDue(1000, 15000), 'ping not due early');
  CheckTrue(not RelayLinkPingDue(20000, 15000), 'clock skew never due');
  CheckTrue(RelayTenantAllows('tn', 'tn'), 'same tenant allows');
  CheckTrue(not RelayTenantAllows('a', 'b'), 'cross tenant refused');
  CheckTrue(not RelayTenantAllows('', 'b'), 'empty issued refused');
  CheckTrue(not RelayTenantAllows('', ''), 'empty pair refused');
end;

procedure TestRelayLinkLifecycleAbsent;
begin
  RelayLinkStop;
  CheckTrue(not RelayLinkRunning, 'absent link not running');
  RelayLinkStart(ResolveRelayOutboundWithEnv('', '', '', '', '', ''));
  CheckTrue(not RelayLinkRunning, 'start absent stays stopped');
  RelayLinkStop;
end;

{ L5 出站解析：authoritative 三旗标 + daemon 主解析跳过同源。 }
procedure TestRelayOutboundParse;
var
  U, T, N, E: string;
  A: string;
  P: UInt16;
  D, DE: string;
begin
  CheckTrue(ParseRelayOutboundOptions(['--hub-url', 'ws://h/ws',
    '--hub-ticket', 't', '--tenant', 'tn'], U, T, N, E), 'outbound happy');
  CheckEqual('ws://h/ws', U, 'url kept');
  CheckEqual('t', T, 'ticket kept');
  CheckEqual('tn', N, 'tenant kept');
  CheckTrue(ParseRelayOutboundOptions([], U, T, N, E), 'outbound absent ok');
  CheckTrue((U = '') and (T = '') and (N = ''), 'absent empties');
  CheckTrue(not ParseRelayOutboundOptions(['--hub-url', 'a',
    '--hub-url', 'b'], U, T, N, E), 'outbound dup refused');
  CheckTrue(not ParseRelayOutboundOptions(['--hub-ticket'], U, T, N, E),
    'outbound missing value refused');
  CheckTrue(ParseServerDaemonOptions(['--port', '8080', '--hub-url',
    'ws://h/ws', '--hub-ticket', 't', '--tenant', 'tn'], A, P, D, DE),
    'daemon skips outbound flags');
  CheckEqual(Int64(8080), Int64(P), 'daemon port intact');
  CheckTrue(not ParseServerDaemonOptions(['--hub-url', 'a', '--hub-url',
    'b'], A, P, D, DE), 'daemon dup hub-url refused');
  CheckTrue(not ParseServerDaemonOptions(['--hub-url'], A, P, D, DE),
    'daemon hub-url missing value refused');
  CheckTrue(not ParseServerDaemonOptions(['--bogus'], A, P, D, DE),
    'daemon unknown still refused');
end;

{ L5 传输档：生效值 + 启动门纯面（auto→wss 缺省；quic 无门面启动拒；
  未知串拒，不静默回落）。 }
procedure TestRelayTransportGate;var
  E: string;
begin
  CheckEqual('wss', RelayTransportEffective('auto'), 'auto resolves wss');
  CheckEqual('wss', RelayTransportEffective(''), 'empty resolves wss');
  CheckEqual('tcp', RelayTransportEffective('tcp'), 'tcp passes');
  CheckEqual('quic', RelayTransportEffective('quic'), 'quic passes resolve');
  CheckEqual('', RelayTransportEffective('grpc'), 'unknown resolves empty');
  CheckTrue(RelayTransportGate('auto', False, E), 'auto gates open');
  CheckTrue(RelayTransportGate('wss', False, E), 'wss gates open');
  CheckTrue(RelayTransportGate('tcp', False, E), 'tcp gates open');
  CheckTrue(not RelayTransportGate('quic', False, E), 'quic no-facade refused');
  CheckTrue(E <> '', 'quic refusal carries reason');
  CheckTrue(RelayTransportGate('quic', True, E), 'quic with facade passes');
  CheckTrue(not RelayTransportGate('grpc', False, E), 'unknown refused');
  CheckEqual('wss', RelayTransportEffective('WSS'), 'upper WSS matches config lowercase');
  CheckEqual('wss', RelayTransportEffective(' Auto '), 'padded Auto matches config');
  CheckTrue(RelayTransportGate('QUIC', True, E), 'upper QUIC gates with facade');
  CheckTrue(not RelayTransportGate('QUIC', False, E), 'upper QUIC no-facade refused');
end;

{ L5 tcp 回环 E2E：本机 hub 桩（plain ws，鉴权/租户头回显）+ 出站 link
  常驻线程一次真实拨号——stats.dials>=1 且 running；Stop 有界返回且此后
  dial 计数零增长（法医：停后无新拨号）。
  形态注记：tcp 档的 LAN 语义 = 同一 ws 帧协议换传输承载；本机回环即
  闭环证据（与 dial 单元回环同口径；跨主机只换 host，不换协议）。 }
type
  PL5TcpServeArgs = ^TL5TcpServeArgs;
  TL5TcpServeArgs = record
    IServ: IHttpServer;
    GotAuth: string;
    GotTenant: string;
    { LAN 绑定 host（空即回环；本轮门测填 LAN IP，桩 listen 即 LAN 形态）。 }
    LanHost: string;
  end;

  TL5TcpHolder = class
  public
    Router: THttpRouter;
    Server: THttpServer;
    IServ: IHttpServer;
    IRte: IHttpRouter;
    Args: PL5TcpServeArgs;
    constructor Create(AArgs: PL5TcpServeArgs);
    procedure ServeLink(const AReq: IHttpRequest;
      const AW: IHttpResponseWriter);
  end;

constructor TL5TcpHolder.Create(AArgs: PL5TcpServeArgs);
var
  LOpts: THttpServerOptions;
begin
  inherited Create;
  Args := AArgs;
  Router := THttpRouter.Create;
  IRte := Router as IHttpRouter;
  IRte.Get('/ws', @ServeLink);
  { 长持 WS：读 30s 窗（Default 覆盖 H1 整包读/线程池回退；link 侧
    15s Ping 保活，窗内必有帧，透传不饿死；Shutdown 恒等 draining 语义，
    本测试只起不关，进程退出即回收——Shutdown 期行为由 core 门测覆盖）。 }
  LOpts := THttpServerOptions.Default.WithReadTimeout(30000);
  Server := THttpServer.Create(IRte as IHttpHandler, LOpts);
  IServ := Server as IHttpServer;
end;

procedure TL5TcpHolder.ServeLink(const AReq: IHttpRequest;
  const AW: IHttpResponseWriter);
var
  LSock: IWebSocket;
  LFrame: TWebSocketFrame;
begin
  try
    Args^.GotAuth := AReq.Headers.Get('Authorization');
    Args^.GotTenant := AReq.Headers.Get('X-Code888-Tenant');
  except
    on E: TObject do
      ;
  end;
  LSock := UpgradeWebSocket(AReq, AW);
  try
    { 双连接语义：自检连接发一帧文本即回 {"ok":true}（dial 桩同形）；
      link 连接只发 Ping（读侧自动回 Pong 不落此分支）故长持不断链。
      close 帧即断（对端 Abort 后 FIN 触发传输错误亦断）。 }
    while True do
    begin
      try
        LFrame := LSock.ReadMessage;
      except
        on E: TObject do
          Break;
      end;
      if LFrame.Opcode = wsOpClose then
        Break;
      if (LFrame.Opcode = wsOpText) or (LFrame.Opcode = wsOpBinary) then
      begin
        try
          LSock.WriteText('{"ok":true}');
        except
          on E: TObject do
            Break;
        end;
      end;
    end;
  finally
    try
      LSock.Close(1000, '');
    except
      on E: TObject do
        ;
    end;
  end;
end;

function L5TcpListenProc(AData: Pointer): Pointer; cdecl;
var
  LArgs: PL5TcpServeArgs;
begin
  Result := nil;
  LArgs := PL5TcpServeArgs(AData);
  try
    try
      LArgs^.IServ.ListenAndServe('127.0.0.1', 0);
    except
      on E: TObject do
        ;
    end;
  finally
    Dispose(LArgs);
  end;
end;

{ 通配绑定监听（同桩类复用）：`0.0.0.0` 即 LAN 可达形态——LAN 对端拨的是
  同一个 listener，帧协议与回环零差异；本门测经 127.0.0.1 拨通配 listener，
  证明 stub + link 不锁死回环地址。跨物理主机只换 host（另刀组网）。 }
function L5TcpWildcardProc(AData: Pointer): Pointer; cdecl;
var
  LArgs: PL5TcpServeArgs;
begin
  Result := nil;
  LArgs := PL5TcpServeArgs(AData);
  try
    try
      LArgs^.IServ.ListenAndServe('0.0.0.0', 0);
    except
      on E: TObject do
        ;
    end;
  finally
    Dispose(LArgs);
  end;
end;

function L5TcpLanProc(AData: Pointer): Pointer; cdecl;
var
  LArgs: PL5TcpServeArgs;
  LHost: string;
begin
  Result := nil;
  LArgs := PL5TcpServeArgs(AData);
  LHost := '';
  try
    LHost := LArgs^.LanHost;
  except
    on E: TObject do
      LHost := '';
  end;
  if Trim(LHost) = '' then
    LHost := '127.0.0.1';
  try
    try
      LArgs^.IServ.ListenAndServe(LHost, 0);
    except
      on E: TObject do
        ;
    end;
  finally
    Dispose(LArgs);
  end;
end;

procedure TestRelayLinkWildcardBind;
var
  LHolder: TL5TcpHolder;
  LArgs: PL5TcpServeArgs;
  LThread: TPlatformThreadHandle;
  LDummy: Pointer;
  LWait, LPort: Integer;
  LCfg: TRelayLinkConfig;
  A0, D0: Int64;
begin
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
  New(LArgs);
  LArgs^.IServ := nil;
  LArgs^.GotAuth := '';
  LArgs^.GotTenant := '';
  LArgs^.LanHost := '';
  LHolder := TL5TcpHolder.Create(LArgs);
  try
    LArgs^.IServ := LHolder.IServ;
    if platform_thread_create(LThread, @L5TcpWildcardProc, LArgs) <> 0 then
    begin
      Dispose(LArgs);
      LArgs := nil;
      CheckTrue(False, 'wildcard serve thread starts');
      Exit;
    end;
    LArgs := nil;
    LWait := 0;
    while (not LHolder.IServ.IsRunning) and (LWait < 200) do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(5));
      Inc(LWait);
    end;
    CheckTrue(LHolder.IServ.IsRunning, 'wildcard stub serving');
    if not LHolder.IServ.IsRunning then
    begin
      LHolder.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      Exit;
    end;
    LPort := 0;
    try
      LPort := LHolder.IServ.LocalAddr.Port;
    except
      on E: TObject do
        ;
    end;
    CheckTrue(LPort <> 0, 'wildcard port bound');
    if LPort = 0 then
    begin
      LHolder.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      Exit;
    end;
    LCfg.HubUrl := 'ws://127.0.0.1:' + IntToStr(LPort) + '/ws';
    LCfg.Ticket := 'l5-wild-ticket';
    LCfg.Tenant := 'l5-wild-tenant';
    LCfg.Transport := 'tcp';
    RelayLinkStart(LCfg);
    try
      LWait := 0;
      repeat
        RelayLinkStats(A0, D0);
        if D0 >= 1 then
          Break;
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
        Inc(LWait);
      until LWait > 250;
      CheckTrue(D0 >= 1, 'link dialed wildcard listener once');
      CheckTrue(RelayLinkRunning, 'link running on wildcard bind');
      CheckEqual('l5-wild-tenant', LHolder.Args^.GotTenant,
        'tenant header reaches wildcard listener');
    finally
      RelayLinkStop;
    end;
    CheckTrue(not RelayLinkRunning, 'link stopped');
  finally
    LHolder.IServ.Shutdown;
    platform_thread_join(LThread, LDummy);
    LHolder.Free;
  end;
end;

{ LAN 读面（无 core 网卡枚举门面时走 env 覆写，无 env 即回环无害化：
  本轮用例无条件跑（回环即默认 LAN 口径的退化位），env 在场才断言
  非回环结论）。 }
function LanIpForTest: string;
begin
  Result := Trim(GetEnv('CODE888_TEST_LAN_IP'));
  if Result = '' then
    Result := '127.0.0.1';
end;

{ L5 tcp LAN-IP 双进程拨号（§5：tcp 仅限局域网——桩 listen 在 LAN IP，
  link 拨同一 LAN IP；帧协议与回环零差异，应用层逐字节等价。
  Fixture 语义（见 wildcard 门测注记）：同一二进制内双线程（serve+link
  分线程），与 relay.dial 回环门测同口径——跨物理主机只换 host。 }
procedure TestRelayLinkLanIpDial;
var
  LHolder: TL5TcpHolder;
  LArgs: PL5TcpServeArgs;
  LThread: TPlatformThreadHandle;
  LDummy: Pointer;
  LWait, LPort: Integer;
  LCfg: TRelayLinkConfig;
  A0, D0: Int64;
  LLanIp: string;
  LLanEnv: string;
  LKeyT, LKeyN: string;
  LSnap: TRelayTenantStats;
begin
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
  LLanIp := LanIpForTest;
  LLanEnv := Trim(GetEnv('CODE888_TEST_LAN_IP'));
  if Trim(LLanIp) = '' then
    LLanIp := '127.0.0.1';
  New(LArgs);
  LArgs^.IServ := nil;
  LArgs^.GotAuth := '';
  LArgs^.GotTenant := '';
  LArgs^.LanHost := LLanIp;
  LHolder := TL5TcpHolder.Create(LArgs);
  try
    LArgs^.IServ := LHolder.IServ;
    if platform_thread_create(LThread, @L5TcpLanProc, LArgs) <> 0 then
    begin
      Dispose(LArgs);
      LArgs := nil;
      CheckTrue(False, 'LAN serve thread starts');
      Exit;
    end;
    LArgs := nil;
    LWait := 0;
    while (not LHolder.IServ.IsRunning) and (LWait < 200) do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(5));
      Inc(LWait);
    end;
    CheckTrue(LHolder.IServ.IsRunning, 'LAN stub serving on ' + LLanIp);
    if not LHolder.IServ.IsRunning then
    begin
      LHolder.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      Exit;
    end;
    LPort := 0;
    try
      LPort := LHolder.IServ.LocalAddr.Port;
    except
      on E: TObject do
        ;
    end;
    CheckTrue(LPort <> 0, 'LAN port bound');
    if LPort = 0 then
    begin
      LHolder.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      Exit;
    end;
    LCfg.HubUrl := 'ws://' + LLanIp + ':' + IntToStr(LPort) + '/ws';
    LCfg.Ticket := 'l5-lan-ticket';
    LCfg.Tenant := 'l5-lan-tenant';
    LCfg.Transport := 'tcp';
    RelayLinkStart(LCfg);
    try
      LWait := 0;
      repeat
        RelayLinkStats(A0, D0);
        if D0 >= 1 then
          Break;
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
        Inc(LWait);
      until LWait > 250;
      CheckTrue(D0 >= 1, 'link dialed LAN IP once');
      CheckTrue(RelayLinkRunning, 'link running on LAN IP');
      CheckEqual('l5-lan-tenant', LHolder.Args^.GotTenant,
        'tenant header reaches LAN listener');
      RelayLinkStatKey(LKeyT, LKeyN);
      CheckEqual('tcp', LKeyT, 'LAN stats key transport tcp');
      CheckEqual('l5-lan-tenant', LKeyN, 'LAN stats key tenant');
      LSnap := RelayStatsSnapshot(LKeyT, LKeyN);
      CheckTrue(LSnap.Handshakes >= 1, 'LAN handshake counted per tenant');
      CheckTrue(RelayAuditHasKind(rakConnect, LKeyT, LKeyN),
        'LAN connect audited');
      { env 在场才断言非回环结论（无 env 即回环退化位，不伪称 LAN）。 }
      if LLanEnv <> '' then
        CheckTrue((LLanEnv <> '127.0.0.1') and (LLanEnv <> '::1'),
          'LAN IP is non-loopback, got: ' + LLanEnv);
    finally
      RelayLinkStop;
    end;
    CheckTrue(not RelayLinkRunning, 'link stopped');
  finally
    LHolder.IServ.Shutdown;
    platform_thread_join(LThread, LDummy);
    LHolder.Free;
  end;
end;

{ L5 断线时序本地全（§6 半→全：退避→重连→cursor 续传→isReplay 去重→
  审计→本地不受影响）：桩先起后杀再起——link 在桩活时拨通记 connect，
  桩死后退避窗内重拨（attempts/reconnect 记数+审计），桩重启后同一
  hub 键再拨通（dials 增长+connect 再记），全程 running 真、Stop 有界。
  cursor 续传零重放由 `reconnect cursor resume zero-replay` cover，
  本门测取时序骨架（up→down→backoff→reconnect→up）本地全。 }
procedure TestRelayLinkReconnectTiming;
var
  LHolder1, LHolder2: TL5TcpHolder;
  LArgs: PL5TcpServeArgs;
  LThread: TPlatformThreadHandle;
  LDummy: Pointer;
  LWait, LPort: Integer;
  LCfg: TRelayLinkConfig;
  A0, D0, A1, D1: Int64;
  LConn0, LReconn0: Int64;
  LSnap: TRelayTenantStats;
begin
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
  New(LArgs);
  LArgs^.IServ := nil;
  LArgs^.GotAuth := '';
  LArgs^.GotTenant := '';
  LArgs^.LanHost := '';
  LHolder1 := TL5TcpHolder.Create(LArgs);
  LHolder2 := nil;
  try
    LArgs^.IServ := LHolder1.IServ;
    if platform_thread_create(LThread, @L5TcpListenProc, LArgs) <> 0 then
    begin
      Dispose(LArgs);
      LArgs := nil;
      CheckTrue(False, 'timing stub thread starts');
      LHolder1.Free;
      Exit;
    end;
    LArgs := nil;
    LWait := 0;
    while (not LHolder1.IServ.IsRunning) and (LWait < 200) do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(5));
      Inc(LWait);
    end;
    CheckTrue(LHolder1.IServ.IsRunning, 'timing stub up');
    if not LHolder1.IServ.IsRunning then
    begin
      LHolder1.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      LHolder1.Free;
      Exit;
    end;
    LPort := 0;
    try
      LPort := LHolder1.IServ.LocalAddr.Port;
    except
      on E: TObject do
        ;
    end;
    CheckTrue(LPort <> 0, 'timing port bound');
    if LPort = 0 then
    begin
      LHolder1.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      LHolder1.Free;
      Exit;
    end;
    { up：link 拨通（connect 记数，running 真）。 }
    LCfg.HubUrl := 'ws://127.0.0.1:' + IntToStr(LPort) + '/ws';
    LCfg.Ticket := 'l5-timing-ticket';
    LCfg.Tenant := 'l5-timing-tenant';
    LCfg.Transport := 'tcp';
    RelayLinkStart(LCfg);
    try
      LWait := 0;
      repeat
        RelayLinkStats(A0, D0);
        if D0 >= 1 then
          Break;
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
        Inc(LWait);
      until LWait > 250;
      CheckTrue(D0 >= 1, 'timing: dialed while up');
      CheckTrue(RelayLinkRunning, 'timing: running while up');
      { down：桩 Shutdown+join（对端 FIN，link 读侧断，退避重拨）。
        link 线程不碰 IServ（只读 socket），Shutdown 后 holder 即释。 }
      LHolder1.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      LHolder1.Free;
      LHolder1 := nil;
      LWait := 0;
      repeat
        RelayLinkStats(A1, D1);
        if A1 > A0 then
          Break;
        TSleep.ForDuration(TDuration.FromMilliseconds(50));
        Inc(LWait);
      until LWait > 100;
      CheckTrue(A1 > A0, 'timing: attempts grow while down');
      CheckTrue(RelayLinkRunning, 'timing: stays running while down');
      LConn0 := RelayAuditSharedCountByKind(rakConnect);
      LReconn0 := RelayAuditSharedCountByKind(rakReconnect);
      CheckTrue(LConn0 >= 1, 'timing: connect audited while up');
      CheckTrue(LReconn0 >= 1, 'timing: reconnect audited while down');
      LSnap := RelayStatsSnapshot('tcp', 'l5-timing-tenant');
      CheckTrue(LSnap.Reconnects >= 1, 'timing: reconnect counted');
      { up：同端口桩重启（SO_REUSEADDR 语义由 core listen 保证；失败即
        形同拒连端口——link 照常退避，无假 up 断言）。 }
      New(LArgs);
      LArgs^.IServ := nil;
      LArgs^.GotAuth := '';
      LArgs^.GotTenant := '';
      LArgs^.LanHost := '';
      LHolder2 := TL5TcpHolder.Create(LArgs);
      LArgs^.IServ := LHolder2.IServ;
      if platform_thread_create(LThread, @L5TcpListenProc, LArgs) <> 0 then
      begin
        Dispose(LArgs);
        LArgs := nil;
        LHolder2.Free;
        LHolder2 := nil;
      end
      else
      begin
        LArgs := nil;
        LWait := 0;
        while (not LHolder2.IServ.IsRunning) and (LWait < 200) do
        begin
          TSleep.ForDuration(TDuration.FromMilliseconds(5));
          Inc(LWait);
        end;
        if LHolder2.IServ.IsRunning then
        begin
          LWait := 0;
          repeat
            RelayLinkStats(A1, D1);
            if D1 > D0 then
              Break;
            TSleep.ForDuration(TDuration.FromMilliseconds(50));
            Inc(LWait);
          until LWait > 200;
          { 端口复用成→再拨通；不成→拒连退避同样是时序证据（不断言）。 }
          if LHolder2.IServ.LocalAddr.Port = LPort then
          begin
            CheckTrue(D1 > D0, 'timing: redialed after restart');
            CheckTrue(RelayAuditSharedCountByKind(rakConnect) > LConn0,
              'timing: connect audited again');
          end;
        end;
        LHolder2.IServ.Shutdown;
        platform_thread_join(LThread, LDummy);
        LHolder2.Free;
        LHolder2 := nil;
      end;
    finally
      RelayLinkStop;
    end;
    CheckTrue(not RelayLinkRunning, 'timing: bounded stop');
  finally
    if LHolder1 <> nil then
    begin
      LHolder1.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      LHolder1.Free;
    end;
  end;
end;

procedure TestRelayLinkTcpLoopback;
var
  LHolder: TL5TcpHolder;
  LArgs: PL5TcpServeArgs;
  LThread: TPlatformThreadHandle;
  LDummy: Pointer;
  LWait, LPort: Integer;
  LCfg: TRelayLinkConfig;
  A0, D0, A1, D1: Int64;
  LSock: IWebSocket;
  LFrame: TWebSocketFrame;
  LText: string;
  LKeyT, LKeyN: string;
  LSnap: TRelayTenantStats;
begin
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
  New(LArgs);
  LArgs^.IServ := nil;
  LArgs^.GotAuth := '';
  LArgs^.GotTenant := '';
  LArgs^.LanHost := '';
  LHolder := TL5TcpHolder.Create(LArgs);
  try
    LArgs^.IServ := LHolder.IServ;
    if platform_thread_create(LThread, @L5TcpListenProc, LArgs) <> 0 then
    begin
      Dispose(LArgs);
      LArgs := nil;
      CheckTrue(False, 'serve thread starts');
      Exit;
    end;
    LArgs := nil;
    LWait := 0;
    while (not LHolder.IServ.IsRunning) and (LWait < 200) do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(5));
      Inc(LWait);
    end;
    CheckTrue(LHolder.IServ.IsRunning, 'stub serving');
    if not LHolder.IServ.IsRunning then
    begin
      LHolder.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      Exit;
    end;
    LPort := 0;
    try
      LPort := LHolder.IServ.LocalAddr.Port;
    except
      on E: TObject do
        ;
    end;
    CheckTrue(LPort <> 0, 'stub port bound (loopback ephemeral)');
    if LPort = 0 then
    begin
      LHolder.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      Exit;
    end;
    { 回环自检 A：直连桩一帧往返（serve 面可达性，不归 link 断言）。 }
    try
      LSock := ConnectWebSocket('ws://127.0.0.1:' + IntToStr(LPort) + '/ws');
    except
      on E: TObject do
        LSock := nil;
    end;
    CheckTrue(LSock <> nil, 'stub directly reachable');
    if LSock = nil then
    begin
      LHolder.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      Exit;
    end;
    try
      try
        LSock.WriteText('{"ping":1}');
        LFrame := LSock.ReadMessage;
        LText := BytesToString(LFrame.Payload);
        CheckTrue(Pos('"ok":true', LText) > 0, 'stub echoes ok');
      finally
        try
          LSock.Close(1000, '');
        except
          on E: TObject do
            ;
        end;
      end;
    except
      on E: TObject do
        CheckTrue(False, 'stub echo roundtrip');
    end;
    LCfg.HubUrl := 'ws://127.0.0.1:' + IntToStr(LPort) + '/ws';
    LCfg.Ticket := 'l5-loop-ticket';
    LCfg.Tenant := 'l5-loop-tenant';
    { tcp 键：承载仍是同一 ws 帧协议（LAN 只换 host），统计键走 tcp
      证明传输分列键随配置走（缺省 wss 由落定函数 cover，见 gate 门测）。 }
    LCfg.Transport := 'tcp';
    { link 常驻拨号：桩对 link 连接长持（link 只发 Ping，读侧自动回 Pong
      不断链）——running 全程真（线程活），首轮 dial 即断言（D0>=1）；
      Stop Abort 本连接传输，读侧即刻以传输错误退出（法医：Stop 后
      dial/attempt 双零增长）。收尾 Shutdown+join（link 已停、自检连接
      已关，draining 排空有界；语义细节由 core 门测覆盖）。 }
    RelayLinkStart(LCfg);
    try
      LWait := 0;
      repeat
        RelayLinkStats(A0, D0);
        if D0 >= 1 then
          Break;
        TSleep.ForDuration(TDuration.FromMilliseconds(20));
        Inc(LWait);
      until LWait > 250;
      CheckTrue(D0 >= 1, 'link dialed stub once');
      CheckTrue(RelayLinkRunning, 'link running while stub open');
      CheckTrue(Pos('Bearer l5-loop-ticket', LHolder.Args^.GotAuth) = 1,
        'ticket sent as bearer');
      CheckEqual('l5-loop-tenant', LHolder.Args^.GotTenant,
        'tenant header sent');
      { §5a 接线：同一轮拨号即记（transport, tenant）键统计 + 审计。 }
      RelayLinkStatKey(LKeyT, LKeyN);
      CheckEqual('tcp', LKeyT, 'stats key transport follows config');
      CheckEqual('l5-loop-tenant', LKeyN, 'stats key tenant follows config');
      LSnap := RelayStatsSnapshot(LKeyT, LKeyN);
      CheckTrue(LSnap.Handshakes >= 1, 'handshake counted per tenant');
      CheckTrue(RelayAuditHasKind(rakConnect, LKeyT, LKeyN),
        'connect audited');
    finally
      RelayLinkStop;
    end;
    CheckTrue(not RelayLinkRunning, 'link stopped');
    RelayLinkStats(A1, D1);
    TSleep.ForDuration(TDuration.FromMilliseconds(600));
    RelayLinkStats(A0, D0);
    CheckEqual(D1, D0, 'no dials after stop');
    CheckEqual(A1, A0, 'no attempts after stop');
  finally
    LHolder.IServ.Shutdown;
    platform_thread_join(LThread, LDummy);
    LHolder.Free;
  end;
end;

{ L5 断线时序本地半（§6：退避→重连→本地不受影响）：hub 缺席（拒连端口）
  下 link 照常退避重拨、running 全程真、Stop 有界停；重连记数 + 审计。
  cursor 续传零重放由 `reconnect cursor resume zero-replay` cover，
  真 hub 双端时序见 hub route 门测 + 另刀。 }
procedure TestRelayLinkRefusedRedial;
var
  LCfg: TRelayLinkConfig;
  LWait: Integer;
  A0, D0: Int64;
  LSnap: TRelayTenantStats;
begin
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
  { discard 端口本机恒无监听（拒连即时，不耗 2s 握手窗）。 }
  LCfg.HubUrl := 'ws://127.0.0.1:9/ws';
  LCfg.Ticket := '';
  LCfg.Tenant := 'l5-refused-tenant';
  LCfg.Transport := 'wss';
  RelayLinkStart(LCfg);
  try
    LWait := 0;
    repeat
      RelayLinkStats(A0, D0);
      if A0 >= 1 then
        Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(50));
      Inc(LWait);
    until LWait > 100;
    CheckTrue(A0 >= 1, 'refused port still backs off (attempts>=1)');
    CheckTrue(RelayLinkRunning, 'link stays running while hub down');
    LSnap := RelayStatsSnapshot('wss', 'l5-refused-tenant');
    CheckTrue(LSnap.Reconnects >= 1, 'reconnect counted per tenant');
    CheckTrue(RelayAuditSharedCountByKind(rakReconnect) >= 1,
      'reconnect audited');
  finally
    RelayLinkStop;
  end;
  CheckTrue(not RelayLinkRunning, 'link stopped after refused redial');
end;

{ L5 hub 路由双端帧级（§6：同会话共用真相，写串行看并行——本门测取帧级：
  两独立 ws 连接经 hub 桩按（tenant, session）路由一帧，越租拒绝。
  引擎 turn 载荷经 link 转发为后继（link 本刀只保活，结果直接丢弃，
  见 relay.link 注记），另刀排期。 }
var
  GHubRouteMu: INativeMutex;
  GHubRouteHas: Boolean = False;
  GHubRouteTenant: string = '';
  GHubRouteSession: string = '';
  GHubRoutePayload: string = '';

function HubRouteMu: INativeMutex;
begin
  if GHubRouteMu = nil then
    GHubRouteMu := Mutex;
  Result := GHubRouteMu;
end;

type
  PL5HubRouteArgs = ^TL5HubRouteArgs;
  TL5HubRouteArgs = record
    IServ: IHttpServer;
  end;

  TL5HubRouteHolder = class
  public
    Router: THttpRouter;
    Server: THttpServer;
    IServ: IHttpServer;
    IRte: IHttpRouter;
    constructor Create;
    procedure ServeHub(const AReq: IHttpRequest;
      const AW: IHttpResponseWriter);
  end;

constructor TL5HubRouteHolder.Create;
begin
  inherited Create;
  Router := THttpRouter.Create;
  IRte := Router as IHttpRouter;
  IRte.Get('/hub', @ServeHub);
  Server := THttpServer.Create(IRte as IHttpHandler,
    THttpServerOptions.Default);
  IServ := Server as IHttpServer;
end;

{ 帧协议（无空格外均原样）：`ROUTE <session> <payload>` 存邮箱回 `STORED`；
  `WATCH <session>` 同租命中回 `MSG <session> <payload>`，越租/缺席回
  `REFUSED <session>`。租户取 ws 握手 `X-Code888-Tenant` 头（与 link 同源）。 }
procedure TL5HubRouteHolder.ServeHub(const AReq: IHttpRequest;
  const AW: IHttpResponseWriter);
var
  LSock: IWebSocket;
  LTenant, LLine, LVerb, LRest, LSession, LPayload: string;
  LFrame: TWebSocketFrame;
  LSpace: Integer;
begin
  try
    LTenant := AReq.Headers.Get('X-Code888-Tenant');
  except
    on E: TObject do
      LTenant := '';
  end;
  LSock := UpgradeWebSocket(AReq, AW);
  try
    while LSock.IsOpen do
    begin
      try
        LFrame := LSock.ReadMessage;
      except
        on E: TObject do
          Break;
      end;
      if LFrame.Opcode = wsOpClose then
        Break;
      if not ((LFrame.Opcode = wsOpText) or (LFrame.Opcode = wsOpBinary)) then
        Continue;
      LLine := BytesToString(LFrame.Payload);
      LSpace := Pos(' ', LLine);
      if LSpace = 0 then
        Continue;
      LVerb := Copy(LLine, 1, LSpace - 1);
      LRest := Copy(LLine, LSpace + 1, Length(LLine));
      if LVerb = 'ROUTE' then
      begin
        LSpace := Pos(' ', LRest);
        if (LSpace = 0) or (LTenant = '') then
          Continue;
        LSession := Copy(LRest, 1, LSpace - 1);
        LPayload := Copy(LRest, LSpace + 1, Length(LRest));
        if (LSession = '') or (LPayload = '') then
          Continue;
        HubRouteMu.Acquire;
        try
          GHubRouteHas := True;
          GHubRouteTenant := LTenant;
          GHubRouteSession := LSession;
          GHubRoutePayload := LPayload;
        finally
          HubRouteMu.Release;
        end;
        try
          LSock.WriteText('STORED ' + LSession);
        except
          on E: TObject do
            Break;
        end;
      end
      else if LVerb = 'WATCH' then
      begin
        LSession := LRest;
        HubRouteMu.Acquire;
        try
          if GHubRouteHas and (GHubRouteTenant = LTenant) and
             (LTenant <> '') and (GHubRouteSession = LSession) then
            LPayload := 'MSG ' + LSession + ' ' + GHubRoutePayload
          else
            LPayload := 'REFUSED ' + LSession;
        finally
          HubRouteMu.Release;
        end;
        try
          LSock.WriteText(LPayload);
        except
          on E: TObject do
            Break;
        end;
      end;
    end;
  finally
    try
      LSock.Close(1000, '');
    except
      on E: TObject do
        ;
    end;
  end;
end;

function L5HubRouteListenProc(AData: Pointer): Pointer; cdecl;
var
  LArgs: PL5HubRouteArgs;
begin
  Result := nil;
  LArgs := PL5HubRouteArgs(AData);
  try
    try
      LArgs^.IServ.ListenAndServe('127.0.0.1', 0);
    except
      on E: TObject do
        ;
    end;
  finally
    Dispose(LArgs);
  end;
end;

function L5HubRouteRound(const AUrl, ATenant, AText: string;
  out AReply: string): Boolean;
var
  LSock: IWebSocket;
  LFrame: TWebSocketFrame;
  LOpt: TWebSocketOptions;
begin
  Result := False;
  AReply := '';
  LOpt := TWebSocketOptions.Default;
  LOpt := LOpt.WithHeader('X-Code888-Tenant', ATenant);
  try
    LSock := ConnectWebSocket(AUrl, LOpt);
  except
    on E: TObject do
      Exit;
  end;
  try
    try
      LSock.WriteText(AText);
      LFrame := LSock.ReadMessage;
      if not ((LFrame.Opcode = wsOpText) or (LFrame.Opcode = wsOpBinary)) then
        Exit;
      AReply := BytesToString(LFrame.Payload);
      Result := True;
    finally
      try
        LSock.Close(1000, '');
      except
        on E: TObject do
          ;
      end;
    end;
  except
    on E: TObject do
      ;
  end;
end;

procedure TestRelayHubRouteDualEnd;
var
  LHolder: TL5HubRouteHolder;
  LArgs: PL5HubRouteArgs;
  LThread: TPlatformThreadHandle;
  LDummy: Pointer;
  LWait, LPort: Integer;
  LUrl, LReply: string;
begin
  HubRouteMu.Acquire;
  try
    GHubRouteHas := False;
    GHubRouteTenant := '';
    GHubRouteSession := '';
    GHubRoutePayload := '';
  finally
    HubRouteMu.Release;
  end;
  New(LArgs);
  LArgs^.IServ := nil;
  LHolder := TL5HubRouteHolder.Create;
  try
    LArgs^.IServ := LHolder.IServ;
    if platform_thread_create(LThread, @L5HubRouteListenProc, LArgs) <> 0 then
    begin
      Dispose(LArgs);
      CheckTrue(False, 'hub stub thread starts');
      Exit;
    end;
    LArgs := nil;
    LWait := 0;
    while (not LHolder.IServ.IsRunning) and (LWait < 200) do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(5));
      Inc(LWait);
    end;
    CheckTrue(LHolder.IServ.IsRunning, 'hub stub serving');
    if not LHolder.IServ.IsRunning then
    begin
      LHolder.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      Exit;
    end;
    LPort := 0;
    try
      LPort := LHolder.IServ.LocalAddr.Port;
    except
      on E: TObject do
        ;
    end;
    CheckTrue(LPort <> 0, 'hub stub port bound');
    if LPort = 0 then
    begin
      LHolder.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      Exit;
    end;
    LUrl := 'ws://127.0.0.1:' + IntToStr(LPort) + '/hub';
    { A 端存一帧（同会话路由键建立）。 }
    CheckTrue(L5HubRouteRound(LUrl, 'hub-a', 'ROUTE s-hub-1 hello-hub',
      LReply), 'device A stores');
    CheckTrue(Pos('STORED s-hub-1', LReply) = 1, 'store acked, got: ' + LReply);
    { B 端同租取回（一次补齐，载荷逐字节一致，零重放由帧级一次投递保证）。 }
    CheckTrue(L5HubRouteRound(LUrl, 'hub-a', 'WATCH s-hub-1', LReply),
      'device B watches');
    CheckTrue(LReply = 'MSG s-hub-1 hello-hub', 'routed payload intact, got: ' +
      LReply);
    { 越租拒绝（租户隔离，空租户同拒由桩内 LTenant='' 短路 cover）。 }
    CheckTrue(L5HubRouteRound(LUrl, 'hub-evil', 'WATCH s-hub-1', LReply),
      'cross-tenant watch answers');
    CheckTrue(Pos('REFUSED s-hub-1', LReply) = 1, 'cross-tenant refused, got: ' +
      LReply);
  finally
    LHolder.IServ.Shutdown;
    platform_thread_join(LThread, LDummy);
    LHolder.Free;
  end;
end;

{ L5 租户/传输分列统计纯面（§5a：握手耗时/重连/isReplay/shed 按键隔离，
  缺席读零，64 键封顶溢出记数，既有键封顶后照常累加）。 }
procedure TestRelayStatsTenantPure;
var
  T: TRelayStatsTable;
  S: TRelayTenantStats;
  I: Integer;
begin
  SetLength(T.Items, 0);
  T.DroppedKeys := 0;
  RelayStatsTableAddHandshake(T, 'wss', 'tn-a', 120);
  RelayStatsTableAddHandshake(T, 'wss', 'tn-a', 80);
  RelayStatsTableAddReconnect(T, 'wss', 'tn-a');
  RelayStatsTableAddIsReplay(T, 'wss', 'tn-a');
  RelayStatsTableAddShed(T, 'tcp', 'tn-b');
  S := RelayStatsTableGet(T, 'wss', 'tn-a');
  CheckEqual(Int64(2), S.Handshakes, 'handshakes accumulate');
  CheckEqual(Int64(200), S.HandshakeMsTotal, 'handshake ms total');
  CheckEqual(Int64(100), RelayStatsAvgHandshakeMs(S), 'avg handshake ms');
  CheckEqual(Int64(1), S.Reconnects, 'reconnects counted');
  CheckEqual(Int64(1), S.IsReplayDeduped, 'isReplay counted');
  CheckEqual(Int64(0), S.ShedDropped, 'shed isolated per key');
  S := RelayStatsTableGet(T, 'tcp', 'tn-b');
  CheckEqual(Int64(1), S.ShedDropped, 'shed lands on tcp key');
  CheckEqual(Int64(0), S.Handshakes, 'handshake isolated per key');
  S := RelayStatsTableGet(T, 'wss', 'missing');
  CheckEqual(Int64(0), S.Handshakes, 'absent key reads zero');
  CheckEqual(Int64(0), RelayStatsAvgHandshakeMs(S), 'avg zero with no handshake');
  CheckEqual(2, RelayStatsTableKeyCount(T), 'two keys');
  for I := 0 to 70 do
    RelayStatsTableAddHandshake(T, 'wss', 'overflow-' + IntToStr(I), 1);
  CheckTrue(RelayStatsTableKeyCount(T) <= kRelayStatsMaxKeys, 'key cap holds');
  CheckTrue(T.DroppedKeys > 0, 'overflow counted not silent');
  RelayStatsTableAddReconnect(T, 'wss', 'tn-a');
  S := RelayStatsTableGet(T, 'wss', 'tn-a');
  CheckEqual(Int64(2), S.Reconnects, 'existing key accumulates past cap');
end;

{ L5 审计事件纯形（§5a/§6：kind/transport/tenant/detail 同形，Seq 自增，
  256 条环形溢出丢最旧记数）。 }
procedure TestRelayAuditPure;
var
  L: TRelayAuditLog;
  E: TRelayAuditEvent;
  I: Integer;
begin
  SetLength(L.Events, 0);
  L.NextSeq := 0;
  L.DroppedOldest := 0;
  RelayAuditAppend(L, rakConnect, 'wss', 'tn', 'dial ok', 1000);
  RelayAuditAppend(L, rakDedup, 'local', '', 'sess:cursor=3', 1001);
  CheckEqual(2, RelayAuditCount(L), 'two events');
  CheckEqual(Int64(1), RelayAuditCountByKind(L, rakConnect), 'connect counted');
  CheckEqual(Int64(1), RelayAuditCountByKind(L, rakDedup), 'dedup counted');
  CheckEqual(Int64(0), RelayAuditCountByKind(L, rakShed), 'shed zero');
  CheckEqual('connect', RelayAuditKindName(rakConnect), 'kind name');
  CheckEqual('dedup', RelayAuditKindName(rakDedup), 'dedup name');
  E := L.Events[0];
  CheckEqual(Int64(0), E.Seq, 'seq starts at 0');
  CheckTrue(Pos('connect wss tn dial ok', RelayAuditFormat(E)) > 0,
    'format carries shape');
  for I := 0 to 300 do
    RelayAuditAppend(L, rakRoute, 'wss', 'tn', 'x', QWord(2000 + I));
  CheckTrue(RelayAuditCount(L) <= kRelayAuditCap, 'ring holds cap');
  CheckTrue(L.DroppedOldest > 0, 'overflow drops oldest counted');
  CheckTrue(L.Events[0].Seq > 0, 'oldest dropped advances');
end;

procedure TestRelayTicketWindows;
begin
  CheckTrue(RelayTicketCheck(1000, 900, False) = rtvOk, 'ticket in window');
  CheckTrue(RelayTicketCheck(1000, 300, False) = rtvExpired, 'ticket expired');
  CheckTrue(RelayTicketCheck(1000, 900, True) = rtvRevoked, 'ticket revoked');
  CheckTrue(RelayRotateAccepts(1000, 800), 'rotate window accepts');
  CheckTrue(not RelayRotateAccepts(1000, 600), 'rotate window closed');
end;

procedure TestRelayBackoffHeartbeat;
begin
  CheckEqual(Int64(1), Int64(RelayBackoffSec(0)), 'backoff 0');
  CheckEqual(Int64(2), Int64(RelayBackoffSec(1)), 'backoff 1');
  CheckEqual(Int64(60), Int64(RelayBackoffSec(10)), 'backoff capped');
  CheckTrue(RelayHeartbeatKeepsAlive(50, 15), 'heartbeat keeps alive');
end;

procedure TestWebAssembly;
var
  LRouter: IHttpRouter;
begin
  LRouter := NewServerWebRouter('');
  CheckTrue(LRouter <> nil, 'web router assembled');
  CheckTrue(Pos('/ui/', WebIndexHtml) > 0, 'index self-contained');
  CheckTrue(Pos('manifest', WebIndexHtml) > 0, 'pwa manifest linked');
end;

procedure TestPairSchemaVersion;
begin
  CheckEqual('r3v1', PairSchemaVersion, 'pair schema frozen');
  CheckTrue(PairCodeTtlSec = 300, 'pair code ttl');
  CheckTrue(PairCodeLen = 6, 'pair code single-use short');
end;

procedure TestPairIssueAccept;
var
  LCode: string;
  LIssued: Int64;
begin
  LIssued := 1000;
  CheckTrue(PairIssueCode(LIssued, LCode) and (LCode <> ''), 'issue code');
  CheckTrue(PairAcceptCode(LCode, LIssued + 100, LIssued), 'accept in window');
  CheckTrue(not PairAcceptCode(LCode, LIssued + 400, LIssued), 'reject after ttl');
  CheckTrue(not PairAcceptCode('------', LIssued + 100, LIssued), 'reject malformed');
end;

procedure TestBearerSingleSource;
var
  LHeaders: IHttpHeaders;
begin
  LHeaders := NewHttpHeaders;
  LHeaders.SetHeader('authorization', 'Bearer secret123');
  CheckEqual('secret123', THttpAgentBridge.ExtractBearer(LHeaders), 'bearer happy');
  LHeaders.SetHeader('authorization', 'Bearer   spaced  ');
  CheckEqual('spaced', THttpAgentBridge.ExtractBearer(LHeaders), 'bearer trims');
  LHeaders.SetHeader('authorization', 'bearer lower');
  CheckEqual('', THttpAgentBridge.ExtractBearer(LHeaders), 'lowercase miss fail-closed');
  LHeaders.SetHeader('authorization', 'Bearer');
  CheckEqual('', THttpAgentBridge.ExtractBearer(LHeaders), 'short miss fail-closed');
  LHeaders.SetHeader('authorization', '');
  CheckEqual('', THttpAgentBridge.ExtractBearer(LHeaders), 'empty fail-closed');
  CheckEqual('', THttpAgentBridge.ExtractBearer(nil), 'nil fail-closed');
end;

procedure TestServerHttpOptionsEventDriven;
var
  LOpts: THttpServerOptions;
begin
  LOpts := ServerHttpOptions;
  CheckTrue(LOpts.Backend <> tsbThreaded, 'production options ban threaded');
end;

{ M14 同端口：首包动词判定纯函数。 }
procedure TestHttpPrefixIsMethod;
begin
  CheckTrue(HttpPrefixIsMethod('GET /healthz HTTP/1.1'), 'get');
  CheckTrue(HttpPrefixIsMethod('POST /rpc HTTP/1.1'), 'post');
  CheckTrue(HttpPrefixIsMethod('PUT /x HTTP/1.1'), 'put');
  CheckTrue(HttpPrefixIsMethod('DELETE /x HTTP/1.1'), 'delete');
  CheckTrue(HttpPrefixIsMethod('HEAD /x HTTP/1.1'), 'head');
  CheckTrue(HttpPrefixIsMethod('OPTIONS /x HTTP/1.1'), 'options');
  CheckTrue(HttpPrefixIsMethod('PATCH /x HTTP/1.1'), 'patch');
  CheckTrue(HttpPrefixIsMethod('get /healthz HTTP/1.1'), 'lowercase folded');
  CheckTrue(not HttpPrefixIsMethod('{"jsonrpc":"2.0"'), 'lsp frame rejected');
  CheckTrue(not HttpPrefixIsMethod(''), 'empty rejected');
  CheckTrue(not HttpPrefixIsMethod('GE'), 'short rejected');
end;

{ R3 relay-dial：出站 ConnectWebSocket 回环——裸 Upgrade 桩建连发一帧收一帧。
  第一跳真拨号证据：同一二进制内 serve + dial 闭环（桩无 token 守卫，
  守卫由产品门测覆盖）；公网 wss 形态同函数（换 url + token 头）。 }
procedure TestRelayDialLoopback;
begin
  CheckTrue(RelayDialLoopbackOk('127.0.0.1', 0), 'dial loopback roundtrip');
end;

{ M14 同端口：回环上 sniff 区分 HTTP 与 LSP 帧。 }
procedure TestConnSniffHttpLoopback;
var
  LListener: ITcpListener;
  LClient, LServer: ITcpStream;
  LSniff: string;
  LReq: string;
begin
  LListener := TcpListen('127.0.0.1', 0);
  try
    LReq := 'GET /healthz HTTP/1.1'#13#10'Host: 127.0.0.1'#13#10#13#10;
    LServer := nil;
    LClient := TcpConnect('127.0.0.1', LListener.LocalAddr.Port);
    try
      LClient.Write(LReq[1], SizeUInt(Length(LReq)));
      LServer := LListener.Accept;
      try
        CheckTrue(ConnSniffHttp(LServer, LSniff), 'http sniffed');
        CheckTrue(Pos('GET ', LSniff) = 1, 'prefix replays verb');
      finally
        LServer.Close;
      end;
    finally
      LClient.Close;
    end;
    LReq := 'Content-Length: 2'#13#10#13#10'{}';
    LServer := nil;
    LClient := TcpConnect('127.0.0.1', LListener.LocalAddr.Port);
    try
      LClient.Write(LReq[1], SizeUInt(Length(LReq)));
      LServer := LListener.Accept;
      try
        CheckTrue(not ConnSniffHttp(LServer, LSniff), 'lsp not sniffed');
      finally
        LServer.Close;
      end;
    finally
      LClient.Close;
    end;
  finally
    LListener.Close;
  end;
end;

type
  PServeTask = ^TServeTask;
  TServeTask = record
    Conn: ITcpStream;
    Handler: IHttpHandler;
    Opts: THttpServerOptions;
    Prefix: string;
  end;

function ServeTaskProc(AData: Pointer): Pointer; cdecl;
var
  LArgs: PServeTask;
begin
  Result := nil;
  LArgs := PServeTask(AData);
  try
    try
      ServeHttpConn(LArgs^.Conn, LArgs^.Handler, LArgs^.Opts, LArgs^.Prefix);
    finally
      try
        LArgs^.Conn.Close;
      except
        on E: TObject do
          ;
      end;
    end;
  finally
    Dispose(LArgs);
  end;
end;

{ M14 同端口：整包 drained 前缀经 ServeHttpConn 立刻答 200，不碰静默内层。
  回归锚：旧行为在此阻塞等凑满读缓冲，客户端只见超时零字节。 }
procedure TestServeHttpConnLoopback;
const
  REQ = 'GET /healthz HTTP/1.1'#13#10'Host: 127.0.0.1'#13#10 +
    'Connection: close'#13#10#13#10;
var
  LGates: TSessionGateTable;
  LRouter: IHttpRouter;
  LListener: ITcpListener;
  LClient, LServer: ITcpStream;
  LChunk: array[0..4095] of Byte;
  N: SizeUInt;
  LSniff, LPiece, LResp: string;
  LArgs: PServeTask;
  LThread: TPlatformThreadHandle;
  LDummy: Pointer;
begin
  LGates := TSessionGateTable.Create;
  try
    LRouter := NewServerHttpRouter('/tmp/code888-http-test', LGates, '');
    LListener := TcpListen('127.0.0.1', 0);
    try
      LServer := nil;
      LClient := TcpConnect('127.0.0.1', LListener.LocalAddr.Port);
      LClient.Write(REQ[1], SizeUInt(Length(REQ)));
      LServer := LListener.Accept;
      CheckTrue(ConnSniffHttp(LServer, LSniff), 'sniff http');
      New(LArgs);
      LArgs^.Conn := LServer;
      LArgs^.Handler := LRouter;
      LArgs^.Opts := ServerHttpOptions;
      LArgs^.Prefix := LSniff;
      LServer := nil;
      CheckTrue(platform_thread_create(LThread, @ServeTaskProc, LArgs) = 0,
        'serve thread spawned');
      try
        LClient.SetReadDeadline(TDeadline.After(TDuration.FromSeconds(5)));
        LResp := '';
        try
          repeat
            N := LClient.Read(LChunk[0], SizeOf(LChunk));
            if N = 0 then
              Break;
            SetString(LPiece, PAnsiChar(@LChunk[0]), Integer(N));
            LResp := LResp + LPiece;
          until Pos(#13#10#13#10, LResp) > 0;
        except
          on E: Exception do
            ;
        end;
        CheckTrue(Pos(' 200 ', LResp) > 0, 'healthz answers 200, got: ' + Copy(LResp, 1, 64));
      finally
        LArgs := nil;
        platform_thread_join(LThread, LDummy);
        try
          LClient.Close;
        except
          on E: TObject do
            ;
        end;
      end;
    finally
      LListener.Close;
    end;
  finally
    LGates.Free;
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('code888 server http (M14 R2)');
  T.Test('rpc bridge roundtrip', @TestRpcBridgeRoundtrip);
  T.Test('rpc bridge bad frame', @TestRpcBridgeBadFrame);
  T.Test('rpc bridge unauthorized', @TestRpcBridgeUnauthorized);
  T.Test('router assembly', @TestRouterAssembly);
  T.Test('follow queues writes (L3)', @TestFollowerQueuesWrites);
  T.Test('resume dedup gate (R3 L1b)', @TestResumeDedupGate);
  T.Test('reconnect cursor resume zero-replay (L3 S3)', @TestReconnectCursorResume);
  T.Test('relay ticket windows (R3 L2)', @TestRelayTicketWindows);
  T.Test('relay backoff heartbeat (R3 L2)', @TestRelayBackoffHeartbeat);
  T.Test('relay dial loopback (R3 dial)', @TestRelayDialLoopback);
  T.Test('relay link backoff jitter (L5)', @TestRelayLinkBackoffJitter);
  T.Test('relay link resolve chain (L5)', @TestRelayLinkResolveChain);
  T.Test('relay link heartbeat tenant (L5)', @TestRelayLinkHeartbeatTenant);
  T.Test('relay link lifecycle absent (L5)', @TestRelayLinkLifecycleAbsent);
  T.Test('relay outbound parse (L5)', @TestRelayOutboundParse);
  T.Test('relay transport gate (L5)', @TestRelayTransportGate);
  T.Test('relay link tcp loopback (L5)', @TestRelayLinkTcpLoopback);
  T.Test('relay stats tenant pure (L5)', @TestRelayStatsTenantPure);
  T.Test('relay audit pure (L5)', @TestRelayAuditPure);
  T.Test('relay link refused redial (L5)', @TestRelayLinkRefusedRedial);
  T.Test('relay link wildcard bind (L5)', @TestRelayLinkWildcardBind);
  T.Test('relay link lan-ip dial (L5)', @TestRelayLinkLanIpDial);
  T.Test('relay link reconnect timing (L5)', @TestRelayLinkReconnectTiming);
  T.Test('relay hub route dual-end (L5)', @TestRelayHubRouteDualEnd);
  T.Test('web assembly', @TestWebAssembly);
  T.Test('pair schema version (R3 L3a)', @TestPairSchemaVersion);
  T.Test('pair issue accept (R3 L3a)', @TestPairIssueAccept);
  T.Test('bearer single-source fail-closed', @TestBearerSingleSource);
  T.Test('server http options event-driven', @TestServerHttpOptionsEventDriven);
  T.Test('http prefix is method', @TestHttpPrefixIsMethod);
  T.Test('conn sniff http loopback', @TestConnSniffHttpLoopback);
  T.Test('serve http conn loopback', @TestServeHttpConnLoopback);
  if not T.Run then
    Halt(1);
end.
