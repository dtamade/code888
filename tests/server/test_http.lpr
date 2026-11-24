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
  nextpas.core.system.sysutils,
  nextpas.core.http.middleware.healthcheck,
  nextpas.core.net.server.base,
  nextpas.core.thread,
  nextpas.core.thread.pool,
  code888.server.rpc,
  code888.server.agent,
  code888.server.conn,
  code888.server.daemon,
  code888.server.gate,
  code888.server.sessions,
  code888.server.eventhub,
  test_stream_fixture,
  test_daemon_fixture,
  code888.runtime.sched,
  code888.provider,
  code888.provider.fake,
  code888.server.http,
  code888.server.web,
  code888.server.pair,
  code888.server.relay,
  code888.server.relay.dial,
  code888.server.relay.link,
  code888.server.relay.envelope,
  code888.server.relay.stats,
  code888.server.relay.audit,
  code888.server.diag,
  code888.server.approval,
  code888.cli.parse,
  code888.cli.serverops,
  code888.config,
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
      CheckEqual(JSONRPC_PARSE_ERROR, LDec.Msg.Error.Code, 'parse error code');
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
      CheckEqual(JSONRPC_UNAUTHORIZED, LDec.Msg.Error.Code, 'unauthorized code');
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
      CheckEqual(JSONRPC_INVALID_PARAMS, LDec.Msg.Error.Code, 'follower turn normal-path code');
      CheckTrue(Pos('"code":"' + code888.server.agent.kResumeAbsentCode + '"', LDec.Msg.Error.Data) > 0, 'follower turn absent not readonly single-source');
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('3',
          'code888/turn/cancel', '{"sessionId":"nope"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkError), 'follower cancel unknown errors');
      LDec := DecodeJsonRpcMessage(EncodeJsonRpcMessage(LResp));
      CheckEqual(JSONRPC_INVALID_PARAMS, LDec.Msg.Error.Code, 'follower cancel normal-path code');
      CheckTrue(Pos('"code":"' + code888.server.agent.kResumeAbsentCode + '"', LDec.Msg.Error.Data) > 0, 'follower cancel absent not readonly single-source');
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
      CheckEqual(JSONRPC_INVALID_PARAMS, LDec.Msg.Error.Code, 'follower bind code');
      CheckTrue(Pos('"code":"' + code888.server.agent.kResumeReadonlyCode + '"', LDec.Msg.Error.Data) > 0, 'follower bind readonly kept single-source');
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
      CheckEqual(JSONRPC_INVALID_PARAMS, LResp.Error.Code, 'absent code');
      CheckTrue(Pos('"code":"' + code888.server.agent.kResumeAbsentCode + '"', LResp.Error.Data) > 0, 'absent data code single-source');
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
  { M14-L5-⑤ G-G8：负向计数不变基线 }
  LDedupBase: Int64;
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
      { M14-L5-⑤ G-G8：负向输入计数不变（快照前后等值） }
      LDedupBase := RelayStatsSnapshot(kRelayStatsLocalTransport, '').IsReplayDeduped;
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('2',
          'code888/turn/run', '{"sessionId":"rsess3","text":"hi","replay":{"cursor":0,"isReplay":true}}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'cursor zero runs not deduped');
      CheckTrue(Pos('"deduped"', LResp.Result) = 0, 'cursor zero has no deduped flag');
      CheckEqual(LDedupBase, RelayStatsSnapshot(kRelayStatsLocalTransport,
        '').IsReplayDeduped, 'cursor zero leaves dedup count unchanged');
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('3',
          'code888/turn/run', '{"sessionId":"rsess3","text":"hi","replay":{"cursor":' +
          IntToStr(K) + ',"isReplay":false}}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'isReplay false runs not deduped');
      CheckTrue(Pos('"deduped"', LResp.Result) = 0, 'isReplay false has no deduped flag');
      CheckEqual(LDedupBase, RelayStatsSnapshot(kRelayStatsLocalTransport,
        '').IsReplayDeduped, 'isReplay false leaves dedup count unchanged');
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

{ M14-L5-⑤ T-A：双租户同 cursor 各自去重互不串扰（内容键/统计键分离；
  同一磁盘真相 + 同一行位 cursor 下，tn-a 与 tn-b 各记 ('local', tenant) 一笔，
  本地聚合键 ('local','') 零增长）。 }
procedure TestDedupTenantIsolation;
var
  LA, LB: TAgentServer;
  LGA, LGB: TSessionGateTable;
  LResp: TJsonRpcMessage;
  LHas: Boolean;
  LStop: Boolean;
  LHome, WKey: string;
  LSess: TSession;
  K: Integer;
begin
  RelayStatsReset;
  RelayAuditReset;
  LHome := GetTempDir + 'code888-dedup-tn-' + IntToStr(GetTickCount64);
  LSess := TSession.Create('tnsess', '/proj/a');
  LSess.EnablePersist(LHome, '');
  LSess.RecordMessage(MakeTextMessage('rm1', mrUser, 'first'), 'unit');
  LSess.RecordMessage(MakeTextMessage('rm2', mrAssistant, 'second'), 'unit');
  LSess.SaveMeta;
  LSess.Free;
  WKey := EncodeWorkspaceKey('/proj/a');
  K := SessionEventCursorFind(LHome, WKey, 'tnsess', 'rm2');
  CheckTrue(K > 0, 'tenant cursor row found for rm2');
  LGA := TSessionGateTable.Create;
  LGB := TSessionGateTable.Create;
  try
    LA := TAgentServer.Create(LHome, nil, LGA, nil, '', nil);
    LB := TAgentServer.Create(LHome, nil, LGB, nil, '', nil);
    try
      LA.SetStatTenant('tn-a');
      LB.SetStatTenant('tn-b');
      CheckEqual('tn-a', LA.StatTenant, 'stat tenant sticks');
      LA.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('0',
          'code888/session/load', '{"id":"tnsess"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'tn-a load first');
      LB.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('0',
          'code888/session/load', '{"id":"tnsess"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'tn-b load first');
      LA.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('1',
          'code888/turn/run', '{"sessionId":"tnsess","text":"hi","replay":{"cursor":' +
          IntToStr(K) + ',"isReplay":true}}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'tn-a replay accepted');
      CheckTrue(Pos('"deduped":true', LResp.Result) > 0, 'tn-a replay deduped');
      CheckEqual(Int64(1), RelayStatsSnapshot('local', 'tn-a').IsReplayDeduped,
        'tn-a dedup isolated');
      CheckEqual(Int64(0), RelayStatsSnapshot('local', 'tn-b').IsReplayDeduped,
        'tn-b untouched by tn-a');
      CheckEqual(Int64(0), RelayStatsSnapshot('local', '').IsReplayDeduped,
        'aggregate untouched by tn-a');
      LB.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('1',
          'code888/turn/run', '{"sessionId":"tnsess","text":"hi","replay":{"cursor":' +
          IntToStr(K) + ',"isReplay":true}}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'tn-b replay accepted');
      CheckTrue(Pos('"deduped":true', LResp.Result) > 0, 'tn-b replay deduped');
      CheckEqual(Int64(1), RelayStatsSnapshot('local', 'tn-a').IsReplayDeduped,
        'tn-a stable after tn-b');
      CheckEqual(Int64(1), RelayStatsSnapshot('local', 'tn-b').IsReplayDeduped,
        'tn-b dedup isolated');
      CheckEqual(Int64(0), RelayStatsSnapshot('local', '').IsReplayDeduped,
        'aggregate untouched by both');
    finally
      LA.Free;
      LB.Free;
    end;
  finally
    LGA.Free;
    LGB.Free;
  end;
end;

{ M14-L5-⑤ T-A：空租户回退（缺省 '' + 全空白修整为 ''，恒记本地聚合键；
  老行为逐字节不变，S3 旧断言仍绿）。 }
procedure TestDedupEmptyTenantFallback;
var
  LServer: TAgentServer;
  LGates: TSessionGateTable;
  LResp: TJsonRpcMessage;
  LHas: Boolean;
  LStop: Boolean;
  LHome, WKey: string;
  LSess: TSession;
  K: Integer;
  LBase: Int64;
begin
  RelayStatsReset;
  LHome := GetTempDir + 'code888-dedup-empty-' + IntToStr(GetTickCount64);
  LSess := TSession.Create('emptysess', '/proj/a');
  LSess.EnablePersist(LHome, '');
  LSess.RecordMessage(MakeTextMessage('rm1', mrUser, 'first'), 'unit');
  LSess.RecordMessage(MakeTextMessage('rm2', mrAssistant, 'second'), 'unit');
  LSess.SaveMeta;
  LSess.Free;
  WKey := EncodeWorkspaceKey('/proj/a');
  K := SessionEventCursorFind(LHome, WKey, 'emptysess', 'rm2');
  CheckTrue(K > 0, 'empty cursor row found for rm2');
  LGates := TSessionGateTable.Create;
  try
    LServer := TAgentServer.Create(LHome, nil, LGates, nil, '', nil);
    try
      CheckEqual('', LServer.StatTenant, 'stat tenant defaults empty');
      LServer.SetStatTenant('   ');
      CheckEqual('', LServer.StatTenant, 'blank trims to aggregate');
      { M14-L5-⑤ G-G10：tab/换行归一（core AsciiWsCompat <= ' ' 规则实测，
        与空格同形；语义不符则转声明行，本断言即实测钉）。 }
      CheckEqual('tn-a', RelayNormalizeTenant(#9'tn-a'#10),
        'tab/newline trims to tenant');
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('0',
          'code888/session/load', '{"id":"emptysess"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'empty load first');
      LBase := RelayStatsSnapshot('local', '').IsReplayDeduped;
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('1',
          'code888/turn/run', '{"sessionId":"emptysess","text":"hi","replay":{"cursor":' +
          IntToStr(K) + ',"isReplay":true}}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'empty replay accepted');
      CheckTrue(Pos('"deduped":true', LResp.Result) > 0, 'empty replay deduped');
      CheckEqual(LBase + 1, RelayStatsSnapshot('local', '').IsReplayDeduped,
        'empty lands on aggregate key');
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
  I, Distinct, SeenLo, SeenHi: Integer;
  J: Integer;
begin
  J0 := RelayJitterMs(0);
  J1 := RelayJitterMs(1);
  JNeg := RelayJitterMs(-3);
  CheckTrue((J0 >= 0) and (J0 < kRelayLinkMaxJitterMs), 'jitter 0 in window');
  CheckTrue((J1 >= 0) and (J1 < kRelayLinkMaxJitterMs), 'jitter 1 in window');
  CheckTrue((JNeg >= 0) and (JNeg < kRelayLinkMaxJitterMs), 'jitter neg clamped');
  CheckEqual(kRelayLinkMaxJitterMs, kRelayJitterWindowMs, 'jitter window single source');
  { R-T7 分布形（替代尖锐 <>）：64 采样中 distinct >= 32 且触及上下半区；
    单点相等不再判红，散射不足才红。 }
  Distinct := 0;
  SeenLo := 0;
  SeenHi := 0;
  for I := 0 to 63 do
  begin
    J := RelayJitterMs(I);
    CheckTrue((J >= 0) and (J < kRelayLinkMaxJitterMs), 'jitter window holds');
    if J < kRelayLinkMaxJitterMs div 2 then
      SeenLo := 1
    else
      SeenHi := 1;
    if (I = 0) or (J <> RelayJitterMs(I - 1)) then
      Inc(Distinct);
  end;
  CheckTrue(Distinct >= 32, 'jitter spreads across attempts');
  CheckTrue((SeenLo = 1) and (SeenHi = 1), 'jitter reaches both half-windows');
  M0 := RelayReconnectDelayMs(0, -1);
  M10 := RelayReconnectDelayMs(10, -1);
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
  CheckTrue(not RelayTenantAllows('a', ''), 'issued but route empty refused');
end;

{ R-G15: link 缺省 ping 与参数化 15s 逐边一致 (分歧即红; 替换后委托单源,
  本断言由等价看守转为委托恒等). }
procedure TestLinkPingDueMatchesParam;
begin
  CheckTrue(RelayLinkPingDue(0, 15000) = RelayPingDueParam(0, 15000, 15), 'due at 15s matches');
  CheckTrue(RelayLinkPingDue(1000, 15000) = RelayPingDueParam(1000, 15000, 15), 'early matches');
  CheckTrue(RelayLinkPingDue(20000, 15000) = RelayPingDueParam(20000, 15000, 15), 'skew matches');
  CheckTrue(RelayLinkPingDue(0, 14999) = RelayPingDueParam(0, 14999, 15), 'boundary-1 matches');
  CheckTrue(RelayLinkPingDue(0, 15000) = RelayPingDueParam(0, 15000, 15), 'boundary matches');
  CheckTrue(RelayLinkPingDue(0, 0) = RelayPingDueParam(0, 0, 15), 'zero matches');
  CheckTrue(RelayLinkPingDue(100000, 115000) = RelayPingDueParam(100000, 115000, 15), 'offset matches');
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

{ P0-2 出站移交：传输门随出站同退役——生效值断言归 config 单源
  （`HubTransportEffective`，link 侧薄转调已删），门/门面断言整段删除
  （daemon 不再拨号，门不可达；CLI 拒出站后门不可达；R-T5 注记同退）。 }
procedure TestRelayTransportGate;
begin
  CheckEqual('wss', HubTransportEffective('auto'), 'auto resolves wss');
  CheckEqual('wss', HubTransportEffective(''), 'empty resolves wss');
  CheckEqual('tcp', HubTransportEffective('tcp'), 'tcp passes');
  CheckEqual('quic', HubTransportEffective('quic'), 'quic passes resolve');
  CheckEqual('', HubTransportEffective('grpc'), 'unknown resolves empty');
end;

{ P0-2 出站移交：daemon never dials——CLI 见出站即 fail-closed exit 3
 （出站主体归 codelink，daemon 只接回环；进程内直调，不起监听）。 }
procedure TestDaemonNeverDials;
begin
  CheckEqual(Int64(3),
    Int64(CliServerDaemon(['--hub-url', 'ws://127.0.0.1:9/ws'], nil, False)),
    'hub-url outbound refused exit 3 (moved to codelink)');
  CheckEqual(Int64(3),
    Int64(CliServerDaemon(['--hub-ticket', 't'], nil, False)),
    'hub-ticket outbound refused exit 3');
  CheckEqual(Int64(3),
    Int64(CliServerDaemon(['--tenant', 'tn'], nil, False)),
    'tenant outbound refused exit 3');
end;

{ P0-2 出站移交：门面单源函数随出站同退役（本过程整段删除；门面到达
  由 codelink 侧重建，不在本仓留恒 False 桩）。 }

{ L5-④ F-T3 生效值：参数化纯函数缺省一致 + 越界走缺省 + 偏置可观测；
  Normalize 落定三字段，旧缺省行为逐字节一致。 }
procedure TestRelayEffectiveValues;
var
  C: TRelayLinkConfig;
begin
  CheckEqual(Int64(RelayBackoffSec(0)), Int64(RelayBackoffSecParam(0, 1, 60)),
    'param defaults match backoff');
  CheckEqual(Int64(RelayBackoffSec(6)), Int64(RelayBackoffSecParam(6, 1, 60)),
    'param defaults match capped backoff');
  CheckEqual(RelayReconnectDelayMs(0, -1),
    RelayReconnectDelayMsParam(0, -1, 1, 60), 'param delay defaults match');
  CheckEqual(RelayReconnectDelayMs(10, 2500),
    RelayReconnectDelayMsParam(10, 2500, 1, 60), 'param delay hint defaults match');
  CheckTrue(RelayPingDueParam(0, 15000, 15) = RelayLinkPingDue(0, 15000),
    'param ping defaults match');
  CheckEqual(Int64(RelayBackoffSec(0)), Int64(RelayBackoffSecParam(0, 0, 0)),
    'zero base/max fall back to defaults');
  CheckEqual(Int64(RelayBackoffSec(0)), Int64(RelayBackoffSecParam(0, -5, 99999)),
    'out-of-range falls back to defaults');
  CheckTrue(RelayPingDueParam(0, 15000, 0) = RelayLinkPingDue(0, 15000),
    'zero heartbeat falls back to 15s');
  CheckTrue(RelayReconnectDelayMsParam(0, -1, 5, 5) >= 5000,
    'biased base shifts window up');
  CheckTrue(RelayReconnectDelayMsParam(0, -1, 5, 5) < 5500,
    'biased base keeps jitter window');
  C := ResolveRelayOutboundWithEnv('ws://h/ws', 't', 'tn', '', '', '');
  CheckEqual(Int64(1), Int64(C.BackoffBaseSec), 'resolve fills base default');
  CheckEqual(Int64(60), Int64(C.BackoffMaxSec), 'resolve fills max default');
  CheckEqual(Int64(15), C.HeartbeatSec, 'resolve fills heartbeat default');
  C.BackoffBaseSec := 0;
  C.BackoffMaxSec := 99999;
  C.HeartbeatSec := -3;
  RelayLinkNormalizeConfig(C);
  CheckEqual(Int64(1), Int64(C.BackoffBaseSec), 'normalize clamps base');
  CheckEqual(Int64(60), Int64(C.BackoffMaxSec), 'normalize clamps max');
  CheckEqual(Int64(15), C.HeartbeatSec, 'normalize clamps heartbeat');
  C.BackoffBaseSec := 5;
  C.BackoffMaxSec := 5;
  C.HeartbeatSec := 5;
  CheckTrue((RelayLinkBackoffMsFor(C, 0) >= 5000) and
    (RelayLinkBackoffMsFor(C, 0) < 5500), 'for-config bias observable');
  CheckTrue(not RelayLinkPingDueFor(C, 0, 4999),
    'for-config heartbeat 5s not due early');
  CheckTrue(RelayLinkPingDueFor(C, 0, 5000), 'for-config heartbeat 5s due');
  CheckTrue(not RelayLinkPingDueFor(C, 20000, 15000),
    'for-config clock skew never due');
end;

{ L5-④ F-T5 传输重建窗：200ms 起指数、base 2s 封顶 + 同窗确定性散射；
  hint 不适用（无 hint 参，结构免疫）；拒连轮收敛更快但记数语义不变
  （由既有 refused-redial 用例复核）。 }
procedure TestRelayRebuildWindow;
var
  L1, L2: Int64;
begin
  CheckTrue((RelayRebuildDelayMs(0) >= 200) and
    (RelayRebuildDelayMs(0) < 700), 'rebuild 0 in 200ms+jitter window');
  CheckTrue(RelayRebuildDelayMs(10) >= 2000, 'rebuild 10 base capped at 2s');
  CheckTrue(RelayRebuildDelayMs(10) < 2500,
    'rebuild 10 total capped at 2s+jitter window');
  { purity/determinism: same attempt yields same delay }
  L1 := RelayRebuildDelayMs(0);
  L2 := RelayRebuildDelayMs(0);
  CheckEqual(L1, L2,
    'rebuild deterministic per attempt');
  CheckEqual(Int64(RelayJitterMs(0)), RelayRebuildDelayMs(0) - 200,
    'rebuild reuses jitter nucleus over 200ms base');
  CheckTrue(RelayRebuildDelayMs(0) < RelayReconnectDelayMs(0, -1),
    'rebuild first round well under full backoff');
end;

{ L5-④ F-T4 补齐间隔纯算：后来 ≥ 先前即差值，回拨永 0。 }
procedure TestRelayAuditGap;
begin
  CheckEqual(Int64(1500), RelayAuditGapMs(1000, 2500),
    'gap is later minus prev');
  CheckEqual(Int64(0), RelayAuditGapMs(1000, 1000), 'same instant zero gap');
  CheckEqual(Int64(0), RelayAuditGapMs(2500, 1000), 'clock skew never negative');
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
    { 同端口重绑（L5-④ 确定性复用：0=系统分配首绑；非零=重启时显式重绑
      同一端口，core 监听默认 SO_REUSEADDR，即刻可重用，不靠运气等系统
      重新分配同一临时端口）。 }
    RebindPort: Integer;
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

{ 同端口重绑监听（L5-④ 确定性复用：重启桩显式绑定首绑端口，
  不再请求系统分配后比对运气；SO_REUSEADDR 由 core 监听保证）。 }
function L5TcpRebindProc(AData: Pointer): Pointer; cdecl;
var
  LArgs: PL5TcpServeArgs;
  LPort: Integer;
begin
  Result := nil;
  LArgs := PL5TcpServeArgs(AData);
  LPort := 0;
  try
    LPort := LArgs^.RebindPort;
  except
    on E: TObject do
      LPort := 0;
  end;
  try
    try
      LArgs^.IServ.ListenAndServe('127.0.0.1', LPort);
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

{ L5-④ 生效值显式化：手工构造的 link 配置必须显式填写退避/心跳三字段，
  不依赖记录零初始化（`RelayLinkNormalizeConfig` 只收敛越界值，界内残留
  按原样生效；显式缺省 1/60/15 与旧硬编码一致，见 F-T3）。 }
procedure FillLinkEffectiveDefaults(var C: TRelayLinkConfig);
begin
  C.BackoffBaseSec := kRelayBackoffBaseSec;
  C.BackoffMaxSec := kRelayBackoffMaxSec;
  C.HeartbeatSec := kRelayHeartbeatSec;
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
  LArgs^.RebindPort := 0;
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
      LHolder.Free;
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
      LHolder.Free;
      Exit;
    end;
    LCfg.HubUrl := 'ws://127.0.0.1:' + IntToStr(LPort) + '/ws';
    LCfg.Ticket := 'l5-wild-ticket';
    LCfg.Tenant := 'l5-wild-tenant';
    LCfg.Transport := 'tcp';
    FillLinkEffectiveDefaults(LCfg);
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
  LArgs^.RebindPort := 0;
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
      LHolder.Free;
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
      LHolder.Free;
      Exit;
    end;
    LCfg.HubUrl := 'ws://' + LLanIp + ':' + IntToStr(LPort) + '/ws';
    LCfg.Ticket := 'l5-lan-ticket';
    LCfg.Tenant := 'l5-lan-tenant';
    LCfg.Transport := 'tcp';
    FillLinkEffectiveDefaults(LCfg);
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
  LArgs^.RebindPort := 0;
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
    FillLinkEffectiveDefaults(LCfg);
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
      { up：同端口桩重启（L5-④ 确定性复用：显式重绑首绑端口，
        SO_REUSEADDR 由 core 监听保证；重绑失败即 Skip，down 段断言
        已在重绑前完成）。 }
      New(LArgs);
      LArgs^.IServ := nil;
      LArgs^.GotAuth := '';
      LArgs^.GotTenant := '';
      LArgs^.LanHost := '';
      LArgs^.RebindPort := LPort;
      LHolder2 := TL5TcpHolder.Create(LArgs);
      LArgs^.IServ := LHolder2.IServ;
      if platform_thread_create(LThread, @L5TcpRebindProc, LArgs) <> 0 then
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
          { 重绑端口必须等于首绑端口，否则显式 Skip（环境拒绝重绑）。 }
          CheckEqual(Int64(LPort), Int64(LHolder2.IServ.LocalAddr.Port),
            'timing: rebound to same port');
          CheckTrue(D1 > D0, 'timing: redialed after restart');
          CheckTrue(RelayAuditSharedCountByKind(rakConnect) > LConn0,
            'timing: connect audited again');
        end
        else
        begin
          LArgs := nil;
          LHolder2.IServ.Shutdown;
          platform_thread_join(LThread, LDummy);
          LHolder2.Free;
          LHolder2 := nil;
          Skip('timing: rebind failed, environment refused port');
        end;
        if LHolder2 = nil then
        begin
          RelayLinkStop;
          CheckTrue(not RelayLinkRunning, 'timing: bounded stop');
          if LHolder1 <> nil then
          begin
            LHolder1.IServ.Shutdown;
            platform_thread_join(LThread, LDummy);
            LHolder1.Free;
          end;
          Exit;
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

{ L5-④ F-T1 本地缝合 e2e（常驻）：up 拨通→写三条记 cursor→杀桩 down→
  down 窗本地 turn 照跑→同端口桩起 up→cursor 续传 deduped + IsReplay 推进→
  本地 turn 结果零影响；全程 Running 真、Stop 有界。
  分流注记（F-T5）：down 段首轮为握手后断（完整退避窗 1000ms+jitter），
  次轮起为拒连轮（重建窗）；gap 取首→次 attempts 间隔，下界 900ms。
  轮询预算文档化：up 5s（250×20ms）/ down 5s（100×50ms）/ restart 10s
  （200×50ms）；`CODE888_TEST_SLOW=1` 档三段同倍放宽（up/down/restart
  均×2：500×20ms / 200×50ms / 400×50ms）；link 等待走生效退避纯函数，
  预算只压测试轮询，不改产品语义。重绑失败显式 Skip（F-P4），down 段
  断言保留。 }
procedure TestRelayLinkStitchTimingCursorLocal;
var
  LHolder1, LHolder2: TL5TcpHolder;
  LArgs: PL5TcpServeArgs;
  LThread: TPlatformThreadHandle;
  LDummy: Pointer;
  LWait, LPort: Integer;
  LCfg: TRelayLinkConfig;
  A0, D0, A1, D1, A2: Int64;
  LHome, WKey: string;
  LSess: TSession;
  LGates: TSessionGateTable;
  LServer: TAgentServer;
  LResp: TJsonRpcMessage;
  LHas, LStop: Boolean;
  K: Integer;
  LReplayBase: Int64;
  LDownMs1, LDownMs2: QWord;
  LDownGapMs: Int64;
  LRestartBudget: Integer;
  LSlow: Boolean;
  LKeyT, LKeyN: string;
begin
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
  LSlow := Trim(GetEnv('CODE888_TEST_SLOW')) = '1';
  if LSlow then
    LRestartBudget := 400
  else
    LRestartBudget := 200;
  { 写三条：本地真相先落三消息，记 rm3 行位 cursor。 }
  LHome := GetTempDir + 'code888-stitch-l5-' + IntToStr(GetTickCount64);
  LSess := TSession.Create('stitch1', '/proj/a');
  LSess.EnablePersist(LHome, '');
  LSess.RecordMessage(MakeTextMessage('rm1', mrUser, 'first'), 'unit');
  LSess.RecordMessage(MakeTextMessage('rm2', mrAssistant, 'second'), 'unit');
  LSess.RecordMessage(MakeTextMessage('rm3', mrUser, 'third'), 'unit');
  LSess.SaveMeta;
  LSess.Free;
  WKey := EncodeWorkspaceKey('/proj/a');
  K := SessionEventCursorFind(LHome, WKey, 'stitch1', 'rm3');
  CheckTrue(K > 0, 'stitch cursor row found for rm3');
  LReplayBase := RelayStatsSnapshot(kRelayStatsLocalTransport, '').IsReplayDeduped;
  LGates := TSessionGateTable.Create;
  try
    LServer := TAgentServer.Create(LHome, nil, LGates, nil, '', nil);
    try
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('0',
          'code888/session/load', '{"id":"stitch1"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'stitch load session first');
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
          CheckTrue(False, 'stitch stub thread starts');
          LHolder1.Free;
          LHolder1 := nil;
          Exit;
        end;
        LArgs := nil;
        LWait := 0;
        while (not LHolder1.IServ.IsRunning) and (LWait < 200 + Ord(LSlow) * 200) do
        begin
          TSleep.ForDuration(TDuration.FromMilliseconds(5));
          Inc(LWait);
        end;
        CheckTrue(LHolder1.IServ.IsRunning, 'stitch stub up');
        if not LHolder1.IServ.IsRunning then
        begin
          LHolder1.IServ.Shutdown;
          platform_thread_join(LThread, LDummy);
          LHolder1.Free;
          LHolder1 := nil;
          Exit;
        end;
        LPort := 0;
        try
          LPort := LHolder1.IServ.LocalAddr.Port;
        except
          on E: TObject do
            ;
        end;
        CheckTrue(LPort <> 0, 'stitch port bound');
        if LPort = 0 then
        begin
          LHolder1.IServ.Shutdown;
          platform_thread_join(LThread, LDummy);
          LHolder1.Free;
          LHolder1 := nil;
          Exit;
        end;
        { up：link 拨通。 }
        LCfg.HubUrl := 'ws://127.0.0.1:' + IntToStr(LPort) + '/ws';
        LCfg.Ticket := 'l5-stitch-ticket';
        LCfg.Tenant := 'l5-stitch-tenant';
        LCfg.Transport := 'tcp';
        FillLinkEffectiveDefaults(LCfg);
        RelayLinkStart(LCfg);
        try
          LWait := 0;
          repeat
            RelayLinkStats(A0, D0);
            if D0 >= 1 then
              Break;
            TSleep.ForDuration(TDuration.FromMilliseconds(20));
            Inc(LWait);
          until LWait > 250 + Ord(LSlow) * 250;
          CheckTrue(D0 >= 1, 'stitch: dialed while up');
          CheckTrue(RelayLinkRunning, 'stitch: running while up');
          { down：杀桩；桩死后 link 读侧断，本轮为握手后断，走完整退避窗
            （F-T5 分流：首轮等待 1000ms+jitter；桩 Shutdown 后端口无监听，
            次轮起走重建窗）。attempts 在 DialOnce 返回后、睡眠前即递增，
            故 kill→首个 attempts 只量断链探测延迟；真正的退避等待以后续
            attempts 间隔度量（见下）。 }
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
          until LWait > 100 + Ord(LSlow) * 100;
          CheckTrue(A1 > A0, 'stitch: attempts grow while down');
          CheckTrue(RelayLinkRunning, 'stitch: stays running while down');
          { 退避等待下界（F-P7）：首个 attempts→次个 attempts 的间隔横跨
            首轮完整退避睡眠（1000ms+jitter），下界 900ms（留 100ms 轮询
            粒度宽容；只断言下界，不钉绝对值）。经 shipped 纯算
            RelayAuditGapMs 度量。 }
          LDownMs1 := QWord(GetTickCount64);
          LWait := 0;
          A2 := A1;
          repeat
            RelayLinkStats(A2, D1);
            if A2 > A1 then
              Break;
            TSleep.ForDuration(TDuration.FromMilliseconds(50));
            Inc(LWait);
          until LWait > 100 + Ord(LSlow) * 100;
          LDownMs2 := QWord(GetTickCount64);
          CheckTrue(A2 > A1, 'stitch: second backoff round advances');
          LDownGapMs := RelayAuditGapMs(LDownMs1, LDownMs2);
          CheckTrue(LDownGapMs >= 900, 'stitch: down gap meets first-round floor');
          { down 窗本地 turn 照跑（F-P2 隔离断言）：结果成功且无去重标记。 }
          LServer.Handle(DecodeJsonRpcMessage(
            EncodeJsonRpcMessage(MakeJsonRpcRequest('1',
              'code888/turn/run', '{"sessionId":"stitch1","text":"local while down"}'))).Msg,
            LResp, LHas, LStop);
          CheckTrue(LHas and (LResp.Kind = rkResult),
            'stitch: local turn runs while down');
          CheckTrue(Pos('"deduped"', LResp.Result) = 0,
            'stitch: local run carries no deduped flag');
          { up：同端口桩重启（L5-④ 确定性复用：显式重绑首绑端口；
            重绑失败即 Skip，down 段断言已在重绑前完成）。 }
          New(LArgs);
          LArgs^.IServ := nil;
          LArgs^.GotAuth := '';
          LArgs^.GotTenant := '';
          LArgs^.LanHost := '';
          LArgs^.RebindPort := LPort;
          LHolder2 := TL5TcpHolder.Create(LArgs);
          LArgs^.IServ := LHolder2.IServ;
          if platform_thread_create(LThread, @L5TcpRebindProc, LArgs) <> 0 then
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
            while (not LHolder2.IServ.IsRunning) and (LWait < 200 + Ord(LSlow) * 200) do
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
              until LWait > LRestartBudget;
              CheckEqual(Int64(LPort), Int64(LHolder2.IServ.LocalAddr.Port),
                'stitch: rebound to same port');
              CheckTrue(D1 > D0, 'stitch: redialed after restart');
              { R-T3 outbox/liveness observability (no absolute ms): link carries
                no forward payload in stitch, outbox stays drained; recent
                activity keeps liveness (15s beat, 60s deadline). }
              CheckEqual(0, RelayLinkOutboxDepth, 'stitch: outbox drains to zero');
              CheckTrue(not RelayLivenessShouldReap(QWord(GetTickCount64) - 1000,
                QWord(GetTickCount64), 15), 'stitch: liveness keeps recent activity');
              { 审计配对（补刀）：stitch 键 connect/disconnect/reconnect 全程可查，
                常驻路径不断言遗漏（gated 事后不断言替代）。 }
              CheckTrue(RelayAuditHasKind(rakConnect, 'tcp', 'l5-stitch-tenant'),
                'stitch: connect audited');
              CheckTrue(RelayAuditHasKind(rakDisconnect, 'tcp', 'l5-stitch-tenant'),
                'stitch: disconnect audited from kill');
              CheckTrue(RelayStatsSnapshot('tcp', 'l5-stitch-tenant').Reconnects >= 1,
                'stitch: reconnect counted');
              { L5-2+4 Z-T2: stat-key stable across rebind + reconnect audit
                monotonic (same transport/tenant key before/after restart;
                no new timing bound, observational only). }
              RelayLinkStatKey(LKeyT, LKeyN);
              CheckEqual('tcp', LKeyT, 'stitch: stat transport stable across rebind');
              CheckEqual('l5-stitch-tenant', LKeyN, 'stitch: stat tenant stable across rebind');
              CheckTrue(RelayAuditSharedCountByKind(rakReconnect) >= 1,
                'stitch: reconnect audit monotonic after rebind');
              { cursor 续传零重放（F-P1 缝合断言）：一次补齐，零重放。 }
              LServer.Handle(DecodeJsonRpcMessage(
                EncodeJsonRpcMessage(MakeJsonRpcRequest('2',
                  'code888/turn/run', '{"sessionId":"stitch1","text":"hi","replay":{"cursor":' +
                  IntToStr(K) + ',"isReplay":true}}'))).Msg,
                LResp, LHas, LStop);
              CheckTrue(LHas and (LResp.Kind = rkResult),
                'stitch: cursor replay accepted');
              CheckTrue(Pos('"deduped":true', LResp.Result) > 0,
                'stitch: cursor replay deduped');
              CheckTrue(RelayStatsSnapshot(kRelayStatsLocalTransport,
                '').IsReplayDeduped > LReplayBase,
                'stitch: isReplay advanced');
            end
            else
            begin
              LArgs := nil;
              LHolder2.IServ.Shutdown;
              platform_thread_join(LThread, LDummy);
              LHolder2.Free;
              LHolder2 := nil;
              Skip('stitch: rebind failed, environment refused port');
            end;
            if LHolder2 = nil then
            begin
              RelayLinkStop;
              CheckTrue(not RelayLinkRunning, 'stitch: bounded stop');
              if LHolder1 <> nil then
              begin
                LHolder1.IServ.Shutdown;
                platform_thread_join(LThread, LDummy);
                LHolder1.Free;
              end;
              Exit;
            end;
            if LHolder2 <> nil then
            begin
              LHolder2.IServ.Shutdown;
              platform_thread_join(LThread, LDummy);
              LHolder2.Free;
              LHolder2 := nil;
            end;
          end;
        finally
          RelayLinkStop;
        end;
        CheckTrue(not RelayLinkRunning, 'stitch: bounded stop');
      finally
        if LHolder1 <> nil then
        begin
          LHolder1.IServ.Shutdown;
          platform_thread_join(LThread, LDummy);
          LHolder1.Free;
        end;
      end;
    finally
      LServer.Free;
    end;
  finally
    LGates.Free;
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
  LArgs^.RebindPort := 0;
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
      LHolder.Free;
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
      LHolder.Free;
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
      LHolder.Free;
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
    FillLinkEffectiveDefaults(LCfg);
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
    { R-T7 慢机分档：CODE888_TEST_SLOW=1 时停机静默窗 600ms→2000ms；
      判据同形，只放宽等待，产品语义不变。 }
    if Trim(GetEnv('CODE888_TEST_SLOW')) = '' then
      TSleep.ForDuration(TDuration.FromMilliseconds(600))
    else
      TSleep.ForDuration(TDuration.FromMilliseconds(2000));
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
  FillLinkEffectiveDefaults(LCfg);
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
    { L-TD 建连失败审计键：拒连轮记 'dial fail'，与退避轮记数配对可查。 }
    CheckTrue(RelayAuditHasKind(rakReconnect, 'wss', 'l5-refused-tenant'),
      'dial fail audited under link key');
    CheckTrue(RelayAuditSharedCountByKind(rakReconnect) >= 2,
      'dial fail pairs with backoff round');
  finally
    RelayLinkStop;
  end;
  CheckTrue(not RelayLinkRunning, 'link stopped after refused redial');
end;

{ L5 hub 路由双端帧级（§6：同会话共用真相，写串行看并行——本门测取帧级：
  两独立 ws 连接经 hub 桩按（tenant, session）路由一帧，越租拒绝。
  引擎 turn 载荷经 link 转发为后继（link 本刀只保活，结果直接丢弃，
  见 relay.link 注记），另刀排期。
  R-T7 桩能力声明：每 session 单槽 map（上限 16 会话，超限 REFUSED；
  无并发声明，串行语义）；载荷上限 64KiB（超限桩侧 REFUSED 二次校验，
  调用方截断保证为主）；128 规模走 CODE888_TEST_TENANT_SCALE，不进默认门。 }
var
  GHubRouteMu: INativeMutex;
  GHubRouteCount: Integer = 0;
  GHubRouteTenants: array of string;
  GHubRouteSessions: array of string;
  GHubRoutePayloads: array of string;

const
  { 桩 map 上限（会话槽；超限 REFUSED，规模证据走 tenant-scale 开关）。 }
  kHubRouteMaxSessions = 16;

function HubRouteMu: INativeMutex;
begin
  if GHubRouteMu = nil then
    GHubRouteMu := Mutex;
  Result := GHubRouteMu;
end;

{ 桩 map 复位（门测套件内隔离；调用方已持 HubRouteMu 或单线程直驱）。 }
procedure HubRouteReset;
begin
  GHubRouteCount := 0;
  SetLength(GHubRouteTenants, 0);
  SetLength(GHubRouteSessions, 0);
  SetLength(GHubRoutePayloads, 0);
end;

{ 桩存一帧（True=STORED；False=REFUSED：超 16 会话槽或载荷超 64KiB；
  空租户/空键由调用方 Continue，桩内不回包）。 }
function HubRouteStore(const ATenant, ASession, APayload: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if Length(APayload) > kRelayForwardPayloadMaxBytes then
    Exit;
  for I := 0 to GHubRouteCount - 1 do
    if (GHubRouteTenants[I] = ATenant) and
       (GHubRouteSessions[I] = ASession) then
    begin
      GHubRoutePayloads[I] := APayload;
      Exit(True);
    end;
  if GHubRouteCount >= kHubRouteMaxSessions then
    Exit;
  SetLength(GHubRouteTenants, GHubRouteCount + 1);
  SetLength(GHubRouteSessions, GHubRouteCount + 1);
  SetLength(GHubRoutePayloads, GHubRouteCount + 1);
  GHubRouteTenants[GHubRouteCount] := ATenant;
  GHubRouteSessions[GHubRouteCount] := ASession;
  GHubRoutePayloads[GHubRouteCount] := APayload;
  Inc(GHubRouteCount);
  Result := True;
end;

{ 桩取一帧（True=MSG；False=REFUSED：缺席/越租/空租户空键）。 }
function HubRouteLookup(const ATenant, ASession: string;
  out APayload: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  APayload := '';
  if (ATenant = '') or (ASession = '') then
    Exit;
  for I := 0 to GHubRouteCount - 1 do
    if (GHubRouteTenants[I] = ATenant) and
       (GHubRouteSessions[I] = ASession) then
    begin
      APayload := GHubRoutePayloads[I];
      Exit(True);
    end;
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
          if HubRouteStore(LTenant, LSession, LPayload) then
            LPayload := 'STORED ' + LSession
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
      end
      else if LVerb = 'WATCH' then
      begin
        LSession := LRest;
        HubRouteMu.Acquire;
        try
          if HubRouteLookup(LTenant, LSession, LPayload) then
            LPayload := 'MSG ' + LSession + ' ' + LPayload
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

{ P0-2 出站移交：link 侧生效薄转调已删——本用例退役为 config 单源直断
  （值面零变，只换调用方；门/门面不复存）。 }
procedure TestHubTransportEffectiveSingleSource;
const
  KInputs: array[0..7] of string = ('', 'auto', 'AUTO', ' wss ', 'tcp',
    'quic', 'grpc', 'QUIC');
var
  I: Integer;
  LEff: string;
begin
  for I := Low(KInputs) to High(KInputs) do
  begin
    LEff := HubTransportEffective(KInputs[I]);
    CheckTrue((LEff <> '') or (Trim(KInputs[I]) = 'grpc'),
      'config single source resolves: <' + KInputs[I] + '>');
  end;
  CheckEqual('wss', HubTransportEffective('auto'), 'single source auto→wss');
  CheckEqual('wss', HubTransportEffective(''), 'single source empty→wss');
  CheckEqual('', HubTransportEffective('grpc'), 'single source unknown→empty');
end;

{ U-T1 响应准入（租户维恒放行，64KiB 唯一拒因；与请求侧三门同形唯无方法门）。 }
procedure TestRelayResponseAdmitted;
begin
  CheckTrue(RelayResponseAdmitted(True, 0), 'empty response admitted');
  CheckTrue(RelayResponseAdmitted(True, 100), 'small response admitted');
  CheckTrue(RelayResponseAdmitted(True, kRelayForwardPayloadMaxBytes),
    'cap boundary admitted');
  CheckTrue(not RelayResponseAdmitted(True, kRelayForwardPayloadMaxBytes + 1),
    'cap+1 refused');
  CheckTrue(not RelayResponseAdmitted(True, -1), 'negative refused');
  CheckTrue(not RelayResponseAdmitted(False, 100), 'tenant denied blocks');
end;

{ R-G22/R-T6 信封构造器（{v,id,op,payload}；id 由调用方经 TSession.NextId
  会话域分配，本构造器只装配不铸 id；未知字段策略 FROZEN（hub §3.3 已落地：
  v + 未知字段透传保留，id 沿 cursor 去重；未知 op 拒，未知 FIELDS 透传保留；
  seq/cursor/幂等键已决不加字段，id 即幂等键）。 }
procedure TestEnvelopeTapConstructor;
var
  LEnv: string;
begin
  CheckTrue(EnvelopeOpIsKnown(kEnvelopeOpAnswer), 'answer op known');
  CheckTrue(EnvelopeOpIsKnown(kEnvelopeOpApproval), 'approval op known');
  CheckTrue(EnvelopeOpIsKnown(kEnvelopeOpProgress), 'progress op known');
  CheckTrue(EnvelopeOpIsKnown(kEnvelopeOpEvent), 'event op known');
  CheckTrue(not EnvelopeOpIsKnown('bogus-op'), 'unknown op rejected');
  CheckEqual(Int64(1), Int64(kEnvelopeVersion), 'envelope version pinned 1');
  LEnv := MakeEnvelope(kEnvelopeOpAnswer, '{"assistant":"hi"}', 'id-1');
  CheckTrue(Pos('"v":1', LEnv) > 0, 'envelope carries v 1');
  CheckTrue(Pos('"id":"id-1"', LEnv) > 0, 'envelope carries id');
  CheckTrue(Pos('"op":"answer"', LEnv) > 0, 'envelope carries op');
  CheckTrue(Pos('"assistant":"hi"', LEnv) > 0, 'envelope carries payload');
  LEnv := MakeEnvelope(kEnvelopeOpAnswer, '', 'id-empty');
  CheckTrue(Pos('"payload":{}', LEnv) > 0, 'empty payload defaults {}');
end;

{ R-G22/R-T6 答案路 tap 端到端（scripted harness：fake 兜底 provider 跑一次
  本地 turn/run，结果帧经 MakeEnvelope + 既有 RelayLinkEnqueueResponse 入队；
  无真拨、无 wall-clock 断言；门拒/满拒语义沿响应准入）。 }
procedure TestEnvelopeTapAnswerEnqueues;
var
  LServer: TAgentServer;
  LGates: TSessionGateTable;
  LResp: TJsonRpcMessage;
  LHas: Boolean;
  LStop: Boolean;
  LHome: string;
  LId, LPay: string;
begin
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
  while RelayLinkDrain(LId, LPay) do
    ;
  LHome := GetTempDir + 'code888-envelope-tap-' + IntToStr(GetTickCount64);
  LGates := TSessionGateTable.Create;
  try
    LServer := TAgentServer.Create(LHome, nil, LGates, nil, '', nil);
    try
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('1',
          'code888/session/create', '{"id":"envtap1","root":"/tmp"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'tap session created');
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('2',
          'code888/turn/run', '{"sessionId":"envtap1","text":"hi"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'tap turn runs');
      CheckTrue(RelayLinkOutboxDepth >= 1, 'tap enqueues one envelope');
      CheckTrue(RelayLinkDrain(LId, LPay), 'tap frame drains');
      CheckTrue(Pos('"op":"answer"', LPay) > 0, 'tap payload is answer op');
      CheckTrue(Pos('"v":1', LPay) > 0, 'tap payload carries v 1');
      // session ids must not appear as the envelope id
      CheckTrue(Pos('"id":"2"', LPay) > 0, 'tap id echoes frame id 2 (not session id)');
      while RelayLinkDrain(LId, LPay) do
        ;
    finally
      LServer.Free;
    end;
  finally
    LGates.Free;
  end;
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
end;

{ L5-① T1 异步 answer tap（真异步路：sink + 池 + 泵经 RunTurnAsync 起机器，
  机器终态收尾钩子 tap answer 信封；best-effort；不真拨；sink 轮询有界等，
  无 wall-clock 单点断言）。 }
procedure TestRelayTapAsyncAnswer;
var
  LServer: TAgentServer;
  LGates: TSessionGateTable;
  LSink: IConnSink;
  LPool: IThreadPool;
  LPump: ILLMPumpSubmit;
  LResp: TJsonRpcMessage;
  LHas, LStop, LAsync: Boolean;
  LHome, LId, LPay: string;
  LWait: Integer;
begin
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
  while RelayLinkDrain(LId, LPay) do
    ;
  LHome := GetTempDir + 'code888-tap-async-' + IntToStr(GetTickCount64);
  LGates := TSessionGateTable.Create;
  LPool := ThreadPool(2);
  try
    LPump := NewPoolPump(LPool);
    LSink := TConnSink.Create(256);
    LServer := TAgentServer.Create(LHome, nil, LGates, LSink, '', nil);
    try
      LServer.SetAsyncPump(LPump, LPool);
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('1',
          'code888/session/create', '{"id":"tapasync1","root":"/tmp"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'async tap session created');
      while RelayLinkDrain(LId, LPay) do
        ;
      LServer.RunTurnAsync(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('2',
          'code888/turn/run', '{"sessionId":"tapasync1","text":"hi"}'))).Msg, LAsync);
      CheckTrue(LAsync, 'async tap turn handed to machine');
      LWait := 0;
      while (RelayLinkOutboxDepth < 1) and (LWait < 400) do
      begin
        TSleep.ForDuration(TDuration.FromMilliseconds(25));
        Inc(LWait);
      end;
      CheckTrue(RelayLinkOutboxDepth >= 1, 'async tap enqueues one envelope');
      CheckTrue(RelayLinkDrain(LId, LPay), 'async tap frame drains');
      CheckTrue(Pos('"op":"answer"', LPay) > 0, 'async tap payload is answer op');
      CheckTrue(Pos('"id":"2"', LPay) > 0, 'async tap id echoes frame id 2');
      CheckTrue(LPool.WaitAllTimeout(10000000000), 'async machine drains');
      while RelayLinkDrain(LId, LPay) do
        ;
    finally
      LServer.Free;
    end;
  finally
    LPool.Shutdown;
    LGates.Free;
  end;
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
end;

{ L5-① T1 approval 首决 tap（真 Handle 双调：首决 ok/first + approval 信封
  入队；后到 superseded 无新增 tap；仲裁语义零变）。 }
procedure TestRelayTapApprovalFirst;
var
  LServer: TAgentServer;
  LGates: TSessionGateTable;
  LResp: TJsonRpcMessage;
  LHas, LStop: Boolean;
  LHome, LId, LPay: string;
begin
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
  while RelayLinkDrain(LId, LPay) do
    ;
  LHome := GetTempDir + 'code888-tap-approval-' + IntToStr(GetTickCount64);
  LGates := TSessionGateTable.Create;
  try
    LServer := TAgentServer.Create(LHome, nil, LGates, nil, '', nil);
    try
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('1',
          'code888/session/create', '{"id":"tapappr1","root":"/tmp"}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'approval tap session created');
      while RelayLinkDrain(LId, LPay) do
        ;
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('2',
          'code888/approval/decide', '{"sessionId":"tapappr1","key":"tap-k1","approved":true}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkResult), 'approval first decides');
      CheckTrue(RelayLinkOutboxDepth >= 1, 'approval first enqueues one envelope');
      CheckTrue(RelayLinkDrain(LId, LPay), 'approval frame drains');
      CheckTrue(Pos('"op":"approval"', LPay) > 0, 'approval tap payload is approval op');
      LServer.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('3',
          'code888/approval/decide', '{"sessionId":"tapappr1","key":"tap-k1","approved":false}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(LHas and (LResp.Kind = rkError), 'approval second superseded');
      CheckEqual(0, RelayLinkOutboxDepth, 'superseded adds no tap');
      while RelayLinkDrain(LId, LPay) do
        ;
    finally
      LServer.Free;
    end;
  finally
    LGates.Free;
  end;
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
end;

{ L5-① T1 执行态强制门（不可重放执行帧永不经 RelayLinkEnqueue 请求侧三门；
  纯面直驱，不跑 turn；查询帧仍放行对照）。 }
procedure TestRelayTapUnreplayableRefused;
var
  LId, LPay: string;
begin
  RelayLinkStop;
  while RelayLinkDrain(LId, LPay) do
    ;
  CheckTrue(not RelayLinkEnqueue('code888/turn/run', 'f1', '{}', True), 'turn never enters request gate');
  CheckTrue(not RelayLinkEnqueue('code888/turn/cancel', 'f2', '{}', True), 'cancel never enters request gate');
  CheckTrue(not RelayLinkEnqueue('code888/approval/decide', 'f3', '{}', True), 'approval never enters request gate');
  CheckTrue(not RelayLinkEnqueue('code888/session/create', 'f4', '{}', True), 'session create never enters request gate');
  CheckTrue(not RelayLinkEnqueue('nope/unknown', 'f5', '{}', True), 'unknown never enters request gate');
  CheckEqual(0, RelayLinkOutboxDepth, 'refused gates enqueue nothing');
  CheckTrue(RelayLinkEnqueue('code888/control/ping', 'f6', '{}', True), 'query frame still admitted');
  CheckEqual(1, RelayLinkOutboxDepth, 'admitted query enqueues one');
  while RelayLinkDrain(LId, LPay) do
    ;
  RelayLinkStop;
end;

{ R-G28 合成文件 cursor（无 live turn、无 wall-clock：TSession 落三消息文件，
  只读 SessionEventCursorFind 直查；未知/空一律 0）。 }
procedure TestRelaySynthCursor;
var
  LSess: TSession;
  LHome, WKey: string;
  K: Integer;
begin
  LHome := GetTempDir + 'code888-synth-cursor-' + IntToStr(GetTickCount64);
  LSess := TSession.Create('synth1', '/proj/a');
  LSess.EnablePersist(LHome, '');
  LSess.RecordMessage(MakeTextMessage('rm1', mrUser, 'first'), 'unit');
  LSess.RecordMessage(MakeTextMessage('rm2', mrAssistant, 'second'), 'unit');
  LSess.RecordMessage(MakeTextMessage('rm3', mrUser, 'third'), 'unit');
  LSess.SaveMeta;
  LSess.Free;
  WKey := EncodeWorkspaceKey('/proj/a');
  K := SessionEventCursorFind(LHome, WKey, 'synth1', 'rm3');
  CheckTrue(K > 0, 'synth cursor row found for rm3');
  CheckEqual(Int64(0), Int64(SessionEventCursorFind(LHome, WKey, 'synth1', 'no-such')),
    'synth unknown message cursor zero');
  CheckEqual(Int64(0), Int64(SessionEventCursorFind(LHome, WKey, 'synth1', '')),
    'synth empty message cursor zero');
end;

{ R-G28 合成文件 stitch（同文件 cursor 行位 + cursor 头值单源 + outbox 空队
  零行为；不跑 turn，不碰 wall-clock）。 }
procedure TestRelaySynthStitch;
var
  LSess: TSession;
  LHome, WKey: string;
  K: Integer;
  LId, LPay: string;
begin
  RelayLinkStop;
  while RelayLinkDrain(LId, LPay) do
    ;
  LHome := GetTempDir + 'code888-synth-stitch-' + IntToStr(GetTickCount64);
  LSess := TSession.Create('synth2', '/proj/a');
  LSess.EnablePersist(LHome, '');
  LSess.RecordMessage(MakeTextMessage('rm1', mrUser, 'first'), 'unit');
  LSess.RecordMessage(MakeTextMessage('rm2', mrAssistant, 'second'), 'unit');
  LSess.SaveMeta;
  LSess.Free;
  WKey := EncodeWorkspaceKey('/proj/a');
  K := SessionEventCursorFind(LHome, WKey, 'synth2', 'rm2');
  CheckTrue(K > 0, 'synth stitch cursor row found');
  CheckEqual('abc', RelayCursorHeaderValue('abc'), 'synth cursor header passthrough');
  CheckEqual('', RelayCursorHeaderValue(''), 'synth empty cursor no header');
  CheckEqual(0, RelayLinkOutboxDepth, 'synth stitch carries no forward payload');
  RelayLinkStop;
end;

{ R-G28 合成文件 replay（纯面 replay/准入判定；turn 永不可重放，响应 64KiB
  唯一拒因；不跑 turn，不碰 wall-clock）。 }
procedure TestRelaySynthReplay;
begin
  CheckTrue(not RelayFrameReplayable('code888/turn/run'), 'synth turn never replays');
  CheckTrue(RelayFrameReplayable('code888/control/ping'), 'synth ping replays');
  CheckTrue(RelayResponseAdmitted(True, 10), 'synth small response admitted');
  CheckTrue(not RelayResponseAdmitted(True, kRelayForwardPayloadMaxBytes + 1),
    'synth oversize refused');
  CheckTrue(not RelayResponseAdmitted(False, 10), 'synth tenant denied blocks');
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
  LUrl, LReply, LBig, LChunk: string;
  LI: Integer;
begin
  HubRouteMu.Acquire;
  try
    HubRouteReset;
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
      LHolder.Free;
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
      LHolder.Free;
      Exit;
    end;
    LUrl := 'ws://127.0.0.1:' + IntToStr(LPort) + '/hub';
    { 64KiB+1 载荷（按 1KiB 块拼装，O(65) 次拼接，无二次方 blowup）。 }
    LChunk := '';
    for LI := 1 to 1024 do
      LChunk := LChunk + 'x';
    LBig := '';
    for LI := 1 to 65 do
      LBig := LBig + LChunk;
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
    { 超载荷拒绝（64KiB+1 经真 socket 即 REFUSED，不存不污染 map）。 }
    CheckTrue(L5HubRouteRound(LUrl, 'hub-a', 'ROUTE s-hub-big ' + LBig, LReply),
      'oversize route answers');
    CheckTrue(Pos('REFUSED s-hub-big', LReply) = 1, 'oversize refused, got: ' +
      Copy(LReply, 1, 32));
    CheckTrue(L5HubRouteRound(LUrl, 'hub-a', 'WATCH s-hub-big', LReply),
      'oversize never stored');
    CheckTrue(Pos('REFUSED s-hub-big', LReply) = 1, 'oversize watch refused');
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
  { M14-L5-⑤ G-G6：isReplay 溢出专锤（与 Handshake 溢出同形：满键 no-op
    丢数记 DroppedKeys，既有键照常累加；段内断言，见 T-G3“或”分支）。 }
  RelayStatsTableAddIsReplay(T, 'local', 'overflow-new');
  CheckTrue(T.DroppedKeys > 0, 'isReplay overflow counted not silent');
  RelayStatsTableAddIsReplay(T, 'wss', 'tn-a');
  S := RelayStatsTableGet(T, 'wss', 'tn-a');
  CheckEqual(Int64(2), S.IsReplayDeduped,
    'existing isReplay accumulates past cap');
  { M14-L5-⑤ A-F2：租户归一单源（Trim；空仍本地聚合键）。 }
  CheckEqual('', RelayNormalizeTenant(''), 'normalize empty stays aggregate');
  CheckEqual('', RelayNormalizeTenant('   '), 'normalize blank stays aggregate');
  CheckEqual('tn-a', RelayNormalizeTenant('  tn-a  '), 'normalize trims named');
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

{ M14-L5-③ quic 基线冻结（形状不变：stats 64 键 / audit 256 环；
  quic 键零值可读可记，未知串 no-op 不建桶；Transport 仅键用，拨号恒 WSS）。 }
procedure TestRelayQuicBaselineFrozen;
var
  S: TRelayTenantStats;
begin
  CheckEqual(64, kRelayStatsMaxKeys, 'stats shape frozen at 64 keys');
  CheckEqual(256, kRelayAuditCap, 'audit shape frozen at 256 ring');
  RelayStatsReset;
  RelayAuditReset;
  try
    S := RelayStatsSnapshot('quic', 'tn-q-absent');
    CheckEqual(Int64(0), S.Handshakes, 'quic absent key reads zero');
    CheckEqual(Int64(0), S.ShedDropped, 'quic absent shed reads zero');
    RelayLinkRecordLocalShed('quic', 'tn-q');
    S := RelayStatsSnapshot('quic', 'tn-q');
    CheckEqual(Int64(1), S.ShedDropped, 'quic key records shed');
    CheckEqual(Int64(0), S.Handshakes, 'quic key handshake isolated');
    RelayLinkRecordLocalShed('grpc', 'tn-x');
    S := RelayStatsSnapshot('grpc', 'tn-x');
    CheckEqual(Int64(0), S.ShedDropped, 'unknown transport builds no bucket');
    S := RelayStatsSnapshot('', 'tn-x');
    CheckEqual(Int64(0), S.ShedDropped, 'unknown builds no empty-transport bucket');
    RelayAuditEmit(rakConnect, 'quic', 'tn-q', 'dial ok', QWord(7001));
    CheckTrue(RelayAuditHasKind(rakConnect, 'quic', 'tn-q'), 'quic audit kind recorded');
  finally
    RelayStatsReset;
    RelayAuditReset;
  end;
end;

{ M14-L5-③ quic effective-key matrix (V-T3, 常驻零拨号)：以 `transport=quic`
  落定键跑握手/重连/isReplay/shed 记数 + 六形审计对等断言；未知串不建空桶
  但记 UnknownTransportDrops（一句语义）；形状 64/256 不变。 }
procedure TestRelayQuicEffectiveMatrix;
var
  S: TRelayTenantStats;
  LDrops0, LDrops1: Int64;
begin
  CheckEqual(64, kRelayStatsMaxKeys, 'matrix stats shape frozen at 64 keys');
  CheckEqual(256, kRelayAuditCap, 'matrix audit shape frozen at 256 ring');
  RelayStatsReset;
  RelayAuditReset;
  try
    RelayStatsRecordHandshake('quic', 'tn-m', 12);
    RelayStatsRecordReconnect('quic', 'tn-m');
    RelayStatsRecordIsReplay('quic', 'tn-m');
    RelayLinkRecordLocalShed('quic', 'tn-m');
    S := RelayStatsSnapshot('quic', 'tn-m');
    CheckEqual(Int64(1), S.Handshakes, 'quic key handshake counted');
    CheckEqual(Int64(1), S.Reconnects, 'quic key reconnect counted');
    CheckEqual(Int64(1), S.IsReplayDeduped, 'quic key isreplay counted');
    CheckEqual(Int64(1), S.ShedDropped, 'quic key shed counted');
    RelayAuditEmit(rakConnect, 'quic', 'tn-m', 'm connect', QWord(7101));
    RelayAuditEmit(rakDisconnect, 'quic', 'tn-m', 'm disconnect', QWord(7102));
    RelayAuditEmit(rakReconnect, 'quic', 'tn-m', 'm reconnect', QWord(7103));
    RelayAuditEmit(rakRoute, 'quic', 'tn-m', 'm route', QWord(7104));
    RelayAuditEmit(rakDedup, 'quic', 'tn-m', 'm dedup', QWord(7105));
    RelayAuditEmit(rakShed, 'quic', 'tn-m', 'm shed', QWord(7106));
    CheckTrue(RelayAuditHasKind(rakConnect, 'quic', 'tn-m'), 'quic audit connect');
    CheckTrue(RelayAuditHasKind(rakDisconnect, 'quic', 'tn-m'), 'quic audit disconnect');
    CheckTrue(RelayAuditHasKind(rakReconnect, 'quic', 'tn-m'), 'quic audit reconnect');
    CheckTrue(RelayAuditHasKind(rakRoute, 'quic', 'tn-m'), 'quic audit route');
    CheckTrue(RelayAuditHasKind(rakDedup, 'quic', 'tn-m'), 'quic audit dedup');
    CheckTrue(RelayAuditHasKind(rakShed, 'quic', 'tn-m'), 'quic audit shed');
    LDrops0 := RelayStatsUnknownTransportDrops;
    RelayLinkRecordLocalShed('grpc', 'tn-x');
    S := RelayStatsSnapshot('grpc', 'tn-x');
    CheckEqual(Int64(0), S.ShedDropped, 'unknown builds no bucket');
    LDrops1 := RelayStatsUnknownTransportDrops;
    CheckTrue(LDrops1 > LDrops0, 'unknown refusal counted');
  finally
    RelayStatsReset;
    RelayAuditReset;
  end;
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
  CheckTrue(not RelayLivenessExpired(0, 50000, 15), 'heartbeat keeps alive inside window');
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

type
  PAcceptServeTask = ^TAcceptServeTask;
  TAcceptServeTask = record
    Listener: ITcpListener;
    Handler: IHttpHandler;
    Err: string;
    Done: IEvent;
  end;

{ R905：后台 accept 一条连接并跑完 H1（WS 测试用：客户端先建连再握手）。
  异常保留在 task.Err（调用方 join 后读取并释放），不静默吞。 }
function AcceptServeProc(AData: Pointer): Pointer; cdecl;
var
  LArgs: PAcceptServeTask;
  LConn: ITcpStream;
  LSniff: string;
  LTry: Integer;
begin
  Result := nil;
  LArgs := PAcceptServeTask(AData);
  try
    try
      LConn := LArgs^.Listener.Accept;
      try
        { ConnSniffHttp 是非阻塞读：客户端可能还没发首包（WS 客户端
          Connect 后才写）。短轮询等首包，最多 2s；消费到的前缀交给
          ServeHttpConn 重放。 }
        LSniff := '';
        LTry := 0;
        while (LSniff = '') and (LTry < 400) do
        begin
          if ConnSniffHttp(LConn, LSniff) then
            Break;
          TSleep.ForDuration(TDuration.FromMilliseconds(5));
          Inc(LTry);
        end;
        if LSniff <> '' then
          ServeHttpConn(LConn, LArgs^.Handler, ServerHttpOptions, LSniff)
        else
          LArgs^.Err := 'sniff timeout';
      finally
        try
          LConn.Close;
        except
          on E: TObject do
            ;
        end;
      end;
    except
      on E: Exception do
        LArgs^.Err := E.ClassName + ': ' + E.Message;
    end;
  finally
    { 调用方释放：异常文本要留到 join 之后读 }
    if LArgs^.Done <> nil then LArgs^.Done.SetEvent;
  end;
end;

{ R905：响应是否已完整（头结束 + content-length 声明的 body 到齐）。
  无 content-length 即视为头结束即完整（本组 401/403 响应无 body）。 }
function HttpRespComplete(const AResp: string): Boolean;
var
  P, I, E, CL: Integer;
  S: string;
begin
  P := Pos(#13#10#13#10, AResp);
  if P = 0 then
    Exit(False);
  S := LowerCase(Copy(AResp, 1, P - 1));
  I := Pos('content-length:', S);
  if I = 0 then
    Exit(True);
  Inc(I, Length('content-length:'));
  E := I;
  while (E <= Length(S)) and (S[E] <> #13) and (S[E] <> #10) do
    Inc(E);
  CL := StrToIntDef(Trim(Copy(S, I, E - I)), 0);
  Result := (Length(AResp) - (P + 3)) >= CL;
end;

{ R905：单连接 HTTP 往返（accept → ServeHttpConn → 响应完整即停）。
  请求须自带 Host。返回原始响应（不依赖服务端关连接，避免 keep-alive 等待）。 }
function HttpRoundTrip(const ARouter: IHttpRouter; const AReq: string): string;
var
  LListener: ITcpListener;
  LClient, LServer: ITcpStream;
  LSniff, LPiece: string;
  LArgs: PServeTask;
  LThread: TPlatformThreadHandle;
  LDummy: Pointer;
  LChunk: array[0..4095] of Byte;
  N: SizeUInt;
begin
  Result := '';
  LListener := TcpListen('127.0.0.1', 0);
  try
    LServer := nil;
    LClient := TcpConnect('127.0.0.1', LListener.LocalAddr.Port);
    try
      LClient.Write(AReq[1], SizeUInt(Length(AReq)));
      LServer := LListener.Accept;
      CheckTrue(ConnSniffHttp(LServer, LSniff), 'sniff http');
      New(LArgs);
      LArgs^.Conn := LServer;
      LArgs^.Handler := ARouter;
      LArgs^.Opts := ServerHttpOptions;
      LArgs^.Prefix := LSniff;
      LServer := nil;
      CheckTrue(platform_thread_create(LThread, @ServeTaskProc, LArgs) = 0,
        'serve thread spawned');
      try
        { 负载硬化（K2 策略延续）：10s→30s——共享机 load 20+ 时 turn 请求
          可超 10s（实证 39s 测试）；只放宽时间上界，语义不变。 }
        LClient.SetReadDeadline(TDeadline.After(TDuration.FromSeconds(30)));
        try
          repeat
            N := LClient.Read(LChunk[0], SizeOf(LChunk));
            if N = 0 then
              Break;
            SetString(LPiece, PAnsiChar(@LChunk[0]), Integer(N));
            Result := Result + LPiece;
          until HttpRespComplete(Result);
        except
          on E: Exception do
            Result := Result + '<read-error: ' + E.ClassName + ': ' + E.Message + '>';
        end;
      finally
        { 先关客户端：服务端 keep-alive 读会立即 EOF 退出，join 不被
          60s 空闲超时拖住（旧序先 join 后关，实测整腿 60s）。 }
        try
          LClient.Close;
        except
          on E: TObject do
            ;
        end;
        LArgs := nil;
        platform_thread_join(LThread, LDummy);
      end;
    finally
      if LServer <> nil then
        LServer.Close;
    end;
  finally
    LListener.Close;
  end;
end;

{ R905：/rpc 的 bearer 必须真正放行普通方法。此前每请求新建 TAgentServer
  （FAuthed=False），传输门过了、消息层仍回 -32001，HTTP 面除 hello/auth
  外无方法可用。正控 + 反控双断言。 }
procedure TestHttpRpcBearerAllowsMethods;
const
  STATUS_BODY = '{"jsonrpc":"2.0","id":1,"method":"code888/control/status"}';
var
  LGates: TSessionGateTable;
  LRouter: IHttpRouter;
  LReq, LResp: string;
begin
  LGates := TSessionGateTable.Create;
  try
    LRouter := NewServerHttpRouter('/tmp/code888-http-test', LGates, 'secret');
    LReq := 'POST /rpc HTTP/1.1'#13#10'Host: 127.0.0.1'#13#10 +
      'Authorization: Bearer secret'#13#10 +
      'Content-Type: application/json'#13#10 +
      'Content-Length: ' + IntToStr(Length(STATUS_BODY)) + #13#10 +
      'Connection: close'#13#10#13#10 + STATUS_BODY;
    LResp := HttpRoundTrip(LRouter, LReq);
    CheckTrue(Pos(' 200 ', LResp) > 0, 'bearer rpc 200, got: ' + Copy(LResp, 1, 64));
    CheckTrue(Pos('"authed":true', LResp) > 0,
      'bearer auth reaches message layer, got: ' + Copy(LResp, 1, 200));

    LReq := 'POST /rpc HTTP/1.1'#13#10'Host: 127.0.0.1'#13#10 +
      'Authorization: Bearer nope'#13#10 +
      'Content-Type: application/json'#13#10 +
      'Content-Length: ' + IntToStr(Length(STATUS_BODY)) + #13#10 +
      'Connection: close'#13#10#13#10 + STATUS_BODY;
    LResp := HttpRoundTrip(LRouter, LReq);
    CheckTrue(Pos(' 401 ', LResp) > 0, 'bad bearer 401, got: ' + Copy(LResp, 1, 64));
  finally
    LGates.Free;
  end;
end;

{ MC1.1：同一 HTTP router 的独立请求必须访问同一会话；不能 create 成功后
  下一请求因 TAgentServer 已析构而报 absent。快 fake 只验证请求作用域，
  不用于证明生成期间 cancel。每次请求都是真 socket/H1，不直接调 Handle。 }
procedure TestHttpRpcSessionSurvivesRequest;
var
  LGates: TSessionGateTable;
  LRouter: IHttpRouter;
  LHome: string;
  LReply: TJsonRpcDecodeResult;
  SavedFake: TLLMProvider;
  Registry: IServerSessionRegistry;
  Options: TServerSessionOptions;
  Mode: Integer;
  ExpectedReply: string;

  function CallRpc(const AId, AMethod, AParams: string): TJsonRpcDecodeResult;
  var
    LBody, LRequest, LResponse: string;
    LBodyStart: Integer;
  begin
    LBody := EncodeJsonRpcMessage(MakeJsonRpcRequest(AId, AMethod, AParams));
    LRequest := 'POST /rpc HTTP/1.1'#13#10'Host: 127.0.0.1'#13#10 +
      'Authorization: Bearer secret'#13#10 +
      'Content-Type: application/json'#13#10 +
      'Content-Length: ' + IntToStr(Length(LBody)) + #13#10 +
      'Connection: close'#13#10#13#10 + LBody;
    LResponse := HttpRoundTrip(LRouter, LRequest);
    CheckTrue(Pos(' 200 ', LResponse) > 0,
      AId + ': HTTP request succeeds: ' + Copy(LResponse, 1, 128));
    LBodyStart := Pos(#13#10#13#10, LResponse);
    CheckTrue(LBodyStart > 0, AId + ': response has body boundary');
    Result := DecodeJsonRpcMessage(Copy(LResponse, LBodyStart + 4,
      Length(LResponse)));
    CheckTrue(Result.Ok, AId + ': JSON-RPC response decodes');
    CheckEqual(AId, Result.Msg.IdStr, AId + ': response id matches');
  end;

begin
  { Earlier peer tests replace the process fake registry; isolate this fixture.
    Exercise both router-owned defaults and daemon-supplied canonical options. }
  if ProviderRegistered('fake') then SavedFake := ResolveProvider('fake')
  else SavedFake := TFakeProvider.Create;
  RegisterProvider('fake', TFakeProvider.Create);
  try
  for Mode := 0 to 1 do
  begin
  LHome := GetTempDir + 'code888-mc1-http-' + NewSessionId;
  LGates := TSessionGateTable.Create;
  try
    if Mode = 0 then
    begin
      ExpectedReply := 'fake-reply';
      LRouter := NewServerHttpRouter(LHome, LGates, 'secret');
    end
    else
    begin
      ExpectedReply := 'mc1-canonical';
      Options := Default(TServerSessionOptions);
      Options.Gates := LGates;
      Options.ProviderOverride := TFakeProvider.Create(ExpectedReply);
      Registry := NewServerSessionRegistry(LHome, Options, @AgentSessionEventRoute);
      LRouter := NewServerHttpRouter(LHome, LGates, 'secret', nil, Registry);
    end;
    LReply := CallRpc('mc1-create', 'code888/session/create',
      '{"id":"mc1-scope","root":"/tmp"}');
    CheckTrue(LReply.Msg.Kind = rkResult,
      'create succeeds: ' + EncodeJsonRpcMessage(LReply.Msg));
    CheckEqual('mc1-scope',
      JsonParse(LReply.Msg.Result).Root.ObjectGet('id').AsStr.ToString,
      'created session identity');

    { 反控：不能用「缺席时自动创建」把作用域缺陷藏起来。 }
    LReply := CallRpc('mc1-missing', 'code888/turn/run',
      '{"sessionId":"mc1-missing","text":"must not run"}');
    CheckTrue(LReply.Msg.Kind = rkError, 'unknown session still rejected');
    CheckEqual(JSONRPC_INVALID_PARAMS, LReply.Msg.Error.Code,
      'unknown session keeps invalid-params error');

    LReply := CallRpc('mc1-turn', 'code888/turn/run',
      '{"sessionId":"mc1-scope","text":"scope-check"}');
    CheckTrue(LReply.Msg.Kind = rkResult,
      'known session survives independent requests: ' +
      EncodeJsonRpcMessage(LReply.Msg));
    CheckEqual(ExpectedReply,
      JsonParse(LReply.Msg.Result).Root.ObjectGet('assistant').AsStr.ToString,
      'turn executes on the created session');

    { 状态也必须来自同一个 runtime，不能每请求重读磁盘、重建为 Idle。
      这条约束能识别「自动 load」把上面的文本结果门糊绿的修法。 }
    LReply := CallRpc('mc1-cancel', 'code888/turn/cancel',
      '{"sessionId":"mc1-scope"}');
    CheckTrue(LReply.Msg.Kind = rkResult, 'cancel known session succeeds');
    LReply := CallRpc('mc1-state', 'code888/state/get',
      '{"sessionId":"mc1-scope"}');
    CheckTrue(LReply.Msg.Kind = rkResult, 'state request succeeds');
    CheckEqual('Cancelled',
      JsonParse(LReply.Msg.Result).Root.ObjectGet('state').AsStr.ToString,
      'later request observes the original runtime state');
  finally
    LRouter := nil;
    Registry := nil;
    LGates.Free;
  end;
  end;
  finally RegisterProvider('fake', SavedFake); end;
end;

{ R905：/ws 拒绝必须诚实——此前裸 Exit 让 core 默认回 200 OK（客户端以为
  握手成功，实际没升级）。未鉴权 401、Origin:null 403。 }
procedure TestHttpWsRejectStatuses;
const
  WS_REQ = 'GET /ws HTTP/1.1'#13#10'Host: 127.0.0.1'#13#10 +
    'Upgrade: websocket'#13#10'Connection: Upgrade'#13#10 +
    'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ=='#13#10 +
    'Sec-WebSocket-Version: 13'#13#10'Connection: close'#13#10#13#10;
var
  LGates: TSessionGateTable;
  LRouter: IHttpRouter;
  LResp: string;
begin
  LGates := TSessionGateTable.Create;
  try
    LRouter := NewServerHttpRouter('/tmp/code888-http-test', LGates, 'secret');
    LResp := HttpRoundTrip(LRouter, WS_REQ);
    CheckTrue(Pos(' 401 ', LResp) > 0, 'ws without token 401, got: ' + Copy(LResp, 1, 64));

    LResp := HttpRoundTrip(LRouter,
      'GET /ws?auth_token=secret HTTP/1.1'#13#10'Host: 127.0.0.1'#13#10 +
      'Upgrade: websocket'#13#10'Connection: Upgrade'#13#10 +
      'Origin: null'#13#10 +
      'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ=='#13#10 +
      'Sec-WebSocket-Version: 13'#13#10'Connection: close'#13#10#13#10);
    CheckTrue(Pos(' 403 ', LResp) > 0, 'ws origin null 403, got: ' + Copy(LResp, 1, 64));
  finally
    LGates.Free;
  end;
end;

{ R905：/ws 传输层 token 通过后，普通方法直接可用（不必再发 code888/auth）。 }
procedure TestHttpWsBearerAllowsMethods;
var
  LGates: TSessionGateTable;
  LRouter: IHttpRouter;
  LListener: ITcpListener;
  LTask: PAcceptServeTask;
  LThread: TPlatformThreadHandle;
  LDummy: Pointer;
  LWs: IWebSocket;
  LFrame: TWebSocketFrame;
  LResp: string;
begin
  LGates := TSessionGateTable.Create;
  try
    LRouter := NewServerHttpRouter('/tmp/code888-http-test', LGates, 'secret');
    LListener := TcpListen('127.0.0.1', 0);
    try
      New(LTask);
      LTask^.Listener := LListener;
      LTask^.Handler := LRouter;
      CheckTrue(platform_thread_create(LThread, @AcceptServeProc, LTask) = 0,
        'accept thread');
      try
        LWs := nil;
        try
          LWs := ConnectWebSocket('ws://127.0.0.1:' +
            IntToStr(LListener.LocalAddr.Port) + '/ws?auth_token=secret');
          try
            CheckTrue(LWs.IsOpen, 'ws upgraded with query token');
            LWs.WriteText('{"jsonrpc":"2.0","id":1,"method":"code888/control/status"}');
            LFrame := LWs.ReadMessage;
            LResp := BytesToString(LFrame.Payload);
            CheckTrue(Pos('"authed":true', LResp) > 0,
              'ws transport auth reaches message layer, got: ' + Copy(LResp, 1, 200));
          finally
            LWs.Abort;
          end;
        except
          on E: Exception do
            CheckTrue(False, 'ws bearer: ' + E.ClassName + ': ' + E.Message);
        end;
      finally
        platform_thread_join(LThread, LDummy);
      end;
      CheckTrue(LTask^.Err = '', 'ws server side: ' + LTask^.Err);
      Dispose(LTask);
    finally
      LListener.Close;
    end;
  finally
    LGates.Free;
  end;
end;

{ MC1.3：同一条 WS 在模型流未结束时响应 state/get与 turn/cancel。
  真 daemon 装配（ServeAcceptLoop：同端口 sniff → accepted evented H1 →
  /ws UpgradeWebSocketHandoff），turn 经 daemon 池异步、控制在会话 owner
  上下文同步回复、终态按原请求 ID 经 worker-push 回投。装配/收尾与
  daemon 双腿门同源（test_daemon_fixture），不另起第二套夹具。 }
procedure TestHttpWsCancelDuringOpenStream;
const
  IO_BOUND_MS = 5000;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  L: ITcpListener;
  Shut: TClient;
  Probe: TControlledStreamProbe;
  Keep: IInterface;
  PreviousProvider: TLLMProvider;
  Reply: TJsonRpcMessage;
  Home, Root, CleanupError, ReadError: string;
  Ws: IWebSocket;
  Frame: TWebSocketFrame;
  D: TJsonRpcDecodeResult;
  StateReply, CancelReply, TurnReply: TJsonRpcMessage;
  StateSeen, CancelSeen, TurnSeen, Started, Drained, ShutdownOk: Boolean;

  procedure Send(const Id, Method, Params: string);
  begin
    Ws.WriteText(EncodeJsonRpcMessage(MakeJsonRpcRequest(Id, Method, Params)));
  end;

  function ReadOne: Boolean;
  begin
    Result := False;
    try
      Frame := Ws.ReadMessage;
      D := DecodeJsonRpcMessage(BytesToString(Frame.Payload));
      CheckTrue(D.Ok, 'each WS message is native JSON-RPC without an LSP header');
      Result := True;
    except
      on E: Exception do ReadError := E.ClassName + ': ' + E.Message;
    end;
  end;

  { 两段式捕获：FPC 先求值拼接实参再调 ReadOne（probe 实证），直接
    CheckTrue(ReadOne, '…'+ReadError) 恒报旧值（空）——先调用再拼新值，
    读失败诊断不再被吞。 }
  procedure CheckRead(const AMsg: string);
  var
    Ok: Boolean;
  begin
    Ok := ReadOne;
    CheckTrue(Ok, AMsg + ReadError);
  end;

  procedure Collect;
  begin
    if not (D.Msg.Kind in [rkResult, rkError]) then Exit;
    case D.Msg.IdStr of
      'mc13-state': begin StateSeen := True; StateReply := D.Msg; end;
      'mc13-cancel': begin CancelSeen := True; CancelReply := D.Msg; end;
      'mc13-turn': begin TurnSeen := True; TurnReply := D.Msg; end;
    end;
  end;

  { 控制连接按 id 取响应（与 daemon 双腿门 CallId 同形：绝对 deadline
    覆盖收帧循环，通知不得延长等待）。 }
  function CallId(var C: TClient; const Id, Method,
    Params: string): TJsonRpcMessage;
  var
    Payload: string;
    LD: TJsonRpcDecodeResult;
    I: Integer;
  begin
    Result := Default(TJsonRpcMessage);
    C.Conn.SetWriteDeadline(TDeadline.After(TDuration.FromMilliseconds(IO_BOUND_MS)));
    C.Conn.SetReadDeadline(TDeadline.After(TDuration.FromMilliseconds(IO_BOUND_MS)));
    SendAsync(C, EncodeJsonRpcMessage(MakeJsonRpcRequest(Id, Method, Params)));
    for I := 1 to 128 do
    begin
      Payload := ClientRecv(C);
      CheckTrue(Payload <> '', 'MC1.3 bounded control response for ' + Id);
      LD := DecodeJsonRpcMessage(Payload);
      CheckTrue(LD.Ok, 'MC1.3 valid JSON-RPC while awaiting ' + Id);
      if (LD.Msg.Kind in [rkResult, rkError]) and LD.Msg.HasId and
        (not LD.Msg.IdIsInt) and (LD.Msg.IdStr = Id) then
        Exit(LD.Msg);
    end;
    CheckTrue(False, 'MC1.3 control response id not hidden by notifications: ' + Id);
  end;

begin
  Cfg := nil;
  Ctl := nil;
  L := nil;
  Shut.Conn := nil;
  Ws := nil;
  Started := False;
  Drained := False;
  ShutdownOk := False;
  StateSeen := False;
  CancelSeen := False;
  TurnSeen := False;
  Home := '';
  CleanupError := '';
  ReadError := '';
  Probe := TControlledStreamProbe.Create;
  Keep := Probe;
  EnsureFakeRegistered;
  PreviousProvider := ResolveProvider('fake');
  try
    RegisterProvider('fake', TControlledStreamProvider.Create(Probe));
    SetDaemonProviderName('fake');
    Home := GetTempDir + 'code888-mc13-ws-' + IntToStr(GetTickCount64);
    Root := Home + '/workspace';
    MkdirAll(Root);
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    Cfg := nil; { ServeAcceptTask owns and disposes the submitted configuration. }
    Started := True;
    { 先握手控制连接：任何断言失败仍可走产品 shutdown，不靠 Close listener。 }
    PoolClientOpen(Shut, L);
    Reply := CallId(Shut, 'mc13-ready', 'code888/control/ping', '{}');
    CheckTrue(Reply.Kind = rkResult, 'MC1.3 WS daemon control connection is ready');
    Ws := ConnectWebSocket('ws://127.0.0.1:' +
      IntToStr(L.LocalAddr.Port) + '/ws',
      TWebSocketOptions.Default.WithReadTimeout(15000).WithWriteTimeout(5000));
    Send('mc13-create', 'code888/session/create',
      '{"id":"mc13-open-stream","root":"' + Root + '"}');
    repeat
      CheckRead('create WS response: ');
    until D.Msg.Kind in [rkResult, rkError];
    CheckEqual('mc13-create', D.Msg.IdStr, 'create ID preserved');
    CheckTrue(D.Msg.Kind = rkResult, 'create succeeds before running the stream');
    Send('mc13-turn', 'code888/turn/run',
      '{"sessionId":"mc13-open-stream","text":"hold after first delta"}');
    CheckTrue(Probe.Entered.WaitTimeout(10000000000),
      'completion reaches second read after delivering first delta');
    CheckFalse(Probe.Exited.WaitTimeout(0), 'completion remains behind explicit end barrier');
    Send('mc13-state', 'code888/state/get', '{"sessionId":"mc13-open-stream"}');
    Send('mc13-cancel', 'code888/turn/cancel', '{"sessionId":"mc13-open-stream"}');
    while not (StateSeen and CancelSeen) do
    begin
      if not ReadOne then Break;
      Collect;
    end;
    CheckTrue(StateSeen, 'same WS state replies before stream release: ' + ReadError);
    CheckTrue(CancelSeen, 'same WS cancel replies before stream release: ' + ReadError);
    CheckTrue(StateReply.Kind = rkResult, 'state is a successful correlated response');
    CheckTrue(CancelReply.Kind = rkResult, 'cancel is a successful correlated response');
    CheckFalse(Probe.Exited.WaitTimeout(0), 'control responses did not release completion barrier');
    CheckEqual(1, Probe.Calls, 'controls do not restart the provider');
    Probe.Release.SetEvent;
    while not TurnSeen do
    begin
      CheckRead('terminal response after explicit release: ');
      Collect;
    end;
    CheckTrue(TurnReply.Kind = rkResult, 'cancelled turn returns original request ID once');
    CheckTrue(Probe.Exited.WaitTimeout(10000000000), 'completion exits after explicit release');
  finally
    { 失败也先解闩，再关 WS、控制关停、有界 drain；绝不无界 join。 }
    Probe.Release.SetEvent;
    try
      if Ws <> nil then Ws.Abort;
      if Started then
      begin
        try
          if Shut.Conn = nil then PoolClientOpen(Shut, L);
          Reply := CallId(Shut, 'mc13-shutdown', 'code888/control/shutdown', '{}');
          ShutdownOk := Reply.Kind = rkResult;
        except
          on E: Exception do CleanupError := E.ClassName + ': ' + E.Message;
        end;
        ClientClose(Shut);
        Drained := Ctl.WaitAllTimeout(20000000000);
      end;
    finally
      ClientClose(Shut);
      PoolReleaseBounded(Ctl, Drained);
      if Cfg <> nil then Dispose(Cfg);
      try
        if L <> nil then L.Close;
      finally
        SetDaemonProviderName('');
        RegisterProvider('fake', PreviousProvider);
        PreviousProvider := nil;
        Keep := nil;
      end;
      if (Home <> '') and ((not Started) or Drained) then RemoveAll(Home);
    end;
    if Started then
    begin
      CheckTrue(ShutdownOk, 'MC1.3 WS control shutdown succeeds: ' + CleanupError);
      CheckTrue(Drained, 'MC1.3 WS daemon drains within bound');
    end;
  end;
end;

{ MC1.4 K2b：同连接在飞重试附着。判别不靠时序猜测：turn 池上限注入 2，
  原 turn 占位 1 阻塞在探针屏障；同 opId 重试若**附着**即释放 worker，
  另一会话的 turn 便能过 daemon 门起跑（Probe.Calls 1→2 为槽位见证）；
  若重试排队占位（无附着），Calls 恒 1。operation-attached 事件是重试
  已 dispatch 的确定性见证（queue-changed 先例的 additive 通知种类）。
  终态后：原响应无 deduped、重试响应 deduped:true 同 assistant；
  新连接重放零 provider 调用；异 opId 正常执行（向后兼容）。 }
procedure TestHttpWsOperationIdAttachSameConn;
const
  IO_BOUND_MS = 5000;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  L: ITcpListener;
  Shut: TClient;
  Probe: TControlledStreamProbe;
  Keep: IInterface;
  PreviousProvider: TLLMProvider;
  Reply: TJsonRpcMessage;
  Home, Root, CleanupError, ReadError: string;
  Ws, Ws2: IWebSocket;
  Frame: TWebSocketFrame;
  D: TJsonRpcDecodeResult;
  OrigReply, RetryReply, BReply, ReplayReply, FreshReply: TJsonRpcMessage;
  OrigSeen, RetrySeen, BSeen, AttachSeen, Started, Drained, ShutdownOk: Boolean;
  I: Integer;

  procedure Send(const Id, Method, Params: string);
  begin
    Ws.WriteText(EncodeJsonRpcMessage(MakeJsonRpcRequest(Id, Method, Params)));
  end;

  function ReadOne: Boolean;
  begin
    Result := False;
    try
      Frame := Ws.ReadMessage;
      D := DecodeJsonRpcMessage(BytesToString(Frame.Payload));
      CheckTrue(D.Ok, 'each WS message is native JSON-RPC without an LSP header');
      Result := True;
    except
      on E: Exception do ReadError := E.ClassName + ': ' + E.Message;
    end;
  end;

  { 两段式捕获：FPC 先求值拼接实参再调 ReadOne（probe 实证），直接
    CheckTrue(ReadOne, '…'+ReadError) 恒报旧值（空）——先调用再拼新值，
    读失败诊断不再被吞。 }
  procedure CheckRead(const AMsg: string);
  var
    Ok: Boolean;
  begin
    Ok := ReadOne;
    CheckTrue(Ok, AMsg + ReadError);
  end;

  procedure Collect;
  begin
    if (D.Msg.Kind = rkNotification) and (D.Msg.Method = 'code888/event') then
    begin
      if (Pos('"operation-attached"', D.Msg.Params) > 0) and
        (Pos('"op-K"', D.Msg.Params) > 0) then
        AttachSeen := True;
      Exit;
    end;
    if not (D.Msg.Kind in [rkResult, rkError]) then Exit;
    case D.Msg.IdStr of
      'k2-orig': begin OrigSeen := True; OrigReply := D.Msg; end;
      'k2-retry': begin RetrySeen := True; RetryReply := D.Msg; end;
      'k2-b-turn': begin BSeen := True; BReply := D.Msg; end;
    end;
  end;

  function CallId(var C: TClient; const Id, Method,
    Params: string): TJsonRpcMessage;
  var
    Payload: string;
    LD: TJsonRpcDecodeResult;
    J: Integer;
  begin
    Result := Default(TJsonRpcMessage);
    C.Conn.SetWriteDeadline(TDeadline.After(TDuration.FromMilliseconds(IO_BOUND_MS)));
    C.Conn.SetReadDeadline(TDeadline.After(TDuration.FromMilliseconds(IO_BOUND_MS)));
    SendAsync(C, EncodeJsonRpcMessage(MakeJsonRpcRequest(Id, Method, Params)));
    for J := 1 to 128 do
    begin
      Payload := ClientRecv(C);
      CheckTrue(Payload <> '', 'K2b bounded control response for ' + Id);
      LD := DecodeJsonRpcMessage(Payload);
      CheckTrue(LD.Ok, 'K2b valid JSON-RPC while awaiting ' + Id);
      if (LD.Msg.Kind in [rkResult, rkError]) and LD.Msg.HasId and
        (not LD.Msg.IdIsInt) and (LD.Msg.IdStr = Id) then
        Exit(LD.Msg);
    end;
    CheckTrue(False, 'K2b control response id not hidden by notifications: ' + Id);
  end;

begin
  Cfg := nil;
  Ctl := nil;
  L := nil;
  Shut.Conn := nil;
  Ws := nil;
  Ws2 := nil;
  Started := False;
  Drained := False;
  ShutdownOk := False;
  OrigSeen := False;
  RetrySeen := False;
  BSeen := False;
  AttachSeen := False;
  Home := '';
  CleanupError := '';
  ReadError := '';
  Probe := TControlledStreamProbe.Create;
  Keep := Probe;
  EnsureFakeRegistered;
  PreviousProvider := ResolveProvider('fake');
  try
    RegisterProvider('fake', TControlledStreamProvider.Create(Probe));
    SetDaemonProviderName('fake');
    SetConnMaxTurnWorkers(2);
    Home := GetTempDir + 'code888-mc14-k2b-' + IntToStr(GetTickCount64);
    Root := Home + '/workspace';
    MkdirAll(Root);
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    Cfg := nil;
    Started := True;
    PoolClientOpen(Shut, L);
    Reply := CallId(Shut, 'k2-ready', 'code888/control/ping', '{}');
    CheckTrue(Reply.Kind = rkResult, 'K2b WS daemon control connection is ready');
    Ws := ConnectWebSocket('ws://127.0.0.1:' +
      IntToStr(L.LocalAddr.Port) + '/ws',
      TWebSocketOptions.Default.WithReadTimeout(15000).WithWriteTimeout(5000));
    Send('k2-create', 'code888/session/create',
      '{"id":"k2-sess-a","root":"' + Root + '"}');
    repeat
      CheckRead('create WS response: ');
    until D.Msg.Kind in [rkResult, rkError];
    CheckTrue(D.Msg.Kind = rkResult, 'session A created');
    Send('k2-b-create', 'code888/session/create',
      '{"id":"k2-sess-b","root":"' + Root + '"}');
    repeat
      CheckRead('create B WS response: ');
    until D.Msg.Kind in [rkResult, rkError];
    CheckTrue(D.Msg.Kind = rkResult, 'session B created');
    Send('k2-orig', 'code888/turn/run',
      '{"sessionId":"k2-sess-a","text":"hold","operationId":"op-K"}');
    CheckTrue(Probe.Entered.WaitTimeout(10000000000),
      'original turn reaches provider barrier');
    CheckEqual(1, Probe.Calls, 'original calls provider once');
    { 同键重试：必须附着（operation-attached 见证），不得排队占位。 }
    Send('k2-retry', 'code888/turn/run',
      '{"sessionId":"k2-sess-a","text":"hold","operationId":"op-K"}');
    for I := 1 to 64 do
    begin
      if AttachSeen then Break;
      if not ReadOne then Break;
      Collect;
    end;
    CheckTrue(AttachSeen, 'same-conn retry attaches in flight (operation-attached): ' + ReadError);
    { 槽位见证：重试附着释放 worker → 另一会话 turn 过 daemon 门起跑。
      无附着时重试占满 2 席，B 排队，Calls 恒 1。 }
    Send('k2-b-turn', 'code888/turn/run',
      '{"sessionId":"k2-sess-b","text":"other session","operationId":"op-Z"}');
    for I := 1 to 400 do
    begin
      if Probe.Calls >= 2 then Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(50));
    end;
    CheckEqual(2, Probe.Calls, 'attached retry frees turn slot for other sessions');
    Probe.Release.SetEvent;
    while not (OrigSeen and RetrySeen and BSeen) do
    begin
      CheckRead('terminal responses after release: ');
      Collect;
    end;
    CheckTrue(OrigReply.Kind = rkResult, 'original terminal is result; got code=' +
      IntToStr(OrigReply.Error.Code) + ' msg=' + OrigReply.Error.Message +
      ' data=' + OrigReply.Error.Data);
    CheckTrue(Pos('"assistant":"' + ControlledStreamText + '"', OrigReply.Result) > 0,
      'original carries stream assistant');
    CheckTrue(Pos('"deduped"', OrigReply.Result) = 0, 'original not marked deduped');
    CheckTrue(RetryReply.Kind = rkResult, 'attached retry terminal is result; got code=' +
      IntToStr(RetryReply.Error.Code) + ' msg=' + RetryReply.Error.Message +
      ' data=' + RetryReply.Error.Data);
    CheckTrue(Pos('"assistant":"' + ControlledStreamText + '"', RetryReply.Result) > 0,
      'attached retry carries original assistant');
    CheckTrue(Pos('"deduped":true', RetryReply.Result) > 0, 'attached retry marked deduped');
    CheckTrue(BReply.Kind = rkResult, 'other session turn completes; got code=' +
      IntToStr(BReply.Error.Code) + ' msg=' + BReply.Error.Message +
      ' data=' + BReply.Error.Data);
    CheckEqual(2, Probe.Calls, 'provider exactly once per operation across attach');
    { 完成后新连接重放：零 provider 调用（事件日志推导，跨连接同真相）。 }
    Ws2 := ConnectWebSocket('ws://127.0.0.1:' +
      IntToStr(L.LocalAddr.Port) + '/ws',
      TWebSocketOptions.Default.WithReadTimeout(15000).WithWriteTimeout(5000));
    Ws2.WriteText(EncodeJsonRpcMessage(MakeJsonRpcRequest('k2-load',
      'code888/session/load', '{"id":"k2-sess-a"}')));
    repeat
      Frame := Ws2.ReadMessage;
      D := DecodeJsonRpcMessage(BytesToString(Frame.Payload));
    until D.Msg.Kind in [rkResult, rkError];
    CheckTrue(D.Msg.Kind = rkResult, 'second connection loads shared session');
    Ws2.WriteText(EncodeJsonRpcMessage(MakeJsonRpcRequest('k2-replay',
      'code888/turn/run',
      '{"sessionId":"k2-sess-a","text":"hold","operationId":"op-K"}')));
    repeat
      Frame := Ws2.ReadMessage;
      D := DecodeJsonRpcMessage(BytesToString(Frame.Payload));
    until D.Msg.Kind in [rkResult, rkError];
    ReplayReply := D.Msg;
    CheckTrue(ReplayReply.Kind = rkResult, 'post-completion replay is result');
    CheckTrue(Pos('"deduped":true', ReplayReply.Result) > 0, 'replay marked deduped');
    CheckTrue(Pos('"assistant":"' + ControlledStreamText + '"', ReplayReply.Result) > 0,
      'replay carries original assistant');
    CheckEqual(2, Probe.Calls, 'replay never calls provider');
    { 异 opId 正常执行（缺席/新键不去重，向后兼容）。 }
    Send('k2-fresh', 'code888/turn/run',
      '{"sessionId":"k2-sess-a","text":"fresh","operationId":"op-K2"}');
    repeat
      CheckRead('fresh opId response: ');
    until (D.Msg.Kind in [rkResult, rkError]) and (D.Msg.IdStr = 'k2-fresh');
    FreshReply := D.Msg;
    CheckTrue(FreshReply.Kind = rkResult, 'fresh opId executes');
    CheckTrue(Pos('"deduped"', FreshReply.Result) = 0, 'fresh opId not deduped');
    CheckEqual(3, Probe.Calls, 'fresh opId calls provider');
  finally
    Probe.Release.SetEvent;
    try
      if Ws <> nil then Ws.Abort;
      if Ws2 <> nil then Ws2.Abort;
      if Started then
      begin
        try
          if Shut.Conn = nil then PoolClientOpen(Shut, L);
          Reply := CallId(Shut, 'k2-shutdown', 'code888/control/shutdown', '{}');
          ShutdownOk := Reply.Kind = rkResult;
        except
          on E: Exception do CleanupError := E.ClassName + ': ' + E.Message;
        end;
        ClientClose(Shut);
        Drained := Ctl.WaitAllTimeout(20000000000);
      end;
    finally
      ClientClose(Shut);
      PoolReleaseBounded(Ctl, Drained);
      if Cfg <> nil then Dispose(Cfg);
      try
        if L <> nil then L.Close;
      finally
        SetConnMaxTurnWorkers(0);
        SetDaemonProviderName('');
        RegisterProvider('fake', PreviousProvider);
        PreviousProvider := nil;
        Keep := nil;
      end;
      if (Home <> '') and ((not Started) or Drained) then RemoveAll(Home);
    end;
    if Started then
    begin
      CheckTrue(ShutdownOk, 'K2b WS control shutdown succeeds: ' + CleanupError);
      CheckTrue(Drained, 'K2b WS daemon drains within bound');
    end;
  end;
end;

{ MC1.4 K2b：跨连接在飞附着。Ws2 重试同 opId →附着见证后，Ws1 另会话
  turn 过门起跑（槽位见证 Calls=2，证跨连接附着同样释放 worker）；
  释放后 Ws2 收到原终态重投（deduped:true，请求 id 为 Ws2 自己的）。 }
procedure TestHttpWsOperationIdAttachCrossConn;
const
  IO_BOUND_MS = 5000;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  L: ITcpListener;
  Shut: TClient;
  Probe: TControlledStreamProbe;
  Keep: IInterface;
  PreviousProvider: TLLMProvider;
  Reply: TJsonRpcMessage;
  Home, Root, CleanupError, ReadError: string;
  Ws, Ws2: IWebSocket;
  Frame: TWebSocketFrame;
  D: TJsonRpcDecodeResult;
  OrigReply, XReply, BReply: TJsonRpcMessage;
  OrigSeen, XSeen, BSeen, AttachSeen, Started, Drained, ShutdownOk: Boolean;
  I: Integer;

  procedure Send(const Id, Method, Params: string);
  begin
    Ws.WriteText(EncodeJsonRpcMessage(MakeJsonRpcRequest(Id, Method, Params)));
  end;

  function ReadOne: Boolean;
  begin
    Result := False;
    try
      Frame := Ws.ReadMessage;
      D := DecodeJsonRpcMessage(BytesToString(Frame.Payload));
      CheckTrue(D.Ok, 'each WS message is native JSON-RPC without an LSP header');
      Result := True;
    except
      on E: Exception do ReadError := E.ClassName + ': ' + E.Message;
    end;
  end;

  { 两段式捕获：FPC 先求值拼接实参再调 ReadOne（probe 实证），直接
    CheckTrue(ReadOne, '…'+ReadError) 恒报旧值（空）——先调用再拼新值，
    读失败诊断不再被吞。 }
  procedure CheckRead(const AMsg: string);
  var
    Ok: Boolean;
  begin
    Ok := ReadOne;
    CheckTrue(Ok, AMsg + ReadError);
  end;

  procedure Collect;
  begin
    if not (D.Msg.Kind in [rkResult, rkError]) then Exit;
    case D.Msg.IdStr of
      'k2x-orig': begin OrigSeen := True; OrigReply := D.Msg; end;
      'k2x-b-turn': begin BSeen := True; BReply := D.Msg; end;
    end;
  end;

  function CallId(var C: TClient; const Id, Method,
    Params: string): TJsonRpcMessage;
  var
    Payload: string;
    LD: TJsonRpcDecodeResult;
    J: Integer;
  begin
    Result := Default(TJsonRpcMessage);
    C.Conn.SetWriteDeadline(TDeadline.After(TDuration.FromMilliseconds(IO_BOUND_MS)));
    C.Conn.SetReadDeadline(TDeadline.After(TDuration.FromMilliseconds(IO_BOUND_MS)));
    SendAsync(C, EncodeJsonRpcMessage(MakeJsonRpcRequest(Id, Method, Params)));
    for J := 1 to 128 do
    begin
      Payload := ClientRecv(C);
      CheckTrue(Payload <> '', 'K2b bounded control response for ' + Id);
      LD := DecodeJsonRpcMessage(Payload);
      CheckTrue(LD.Ok, 'K2b valid JSON-RPC while awaiting ' + Id);
      if (LD.Msg.Kind in [rkResult, rkError]) and LD.Msg.HasId and
        (not LD.Msg.IdIsInt) and (LD.Msg.IdStr = Id) then
        Exit(LD.Msg);
    end;
    CheckTrue(False, 'K2b control response id not hidden by notifications: ' + Id);
  end;

begin
  Cfg := nil;
  Ctl := nil;
  L := nil;
  Shut.Conn := nil;
  Ws := nil;
  Ws2 := nil;
  Started := False;
  Drained := False;
  ShutdownOk := False;
  OrigSeen := False;
  XSeen := False;
  BSeen := False;
  AttachSeen := False;
  Home := '';
  CleanupError := '';
  ReadError := '';
  Probe := TControlledStreamProbe.Create;
  Keep := Probe;
  EnsureFakeRegistered;
  PreviousProvider := ResolveProvider('fake');
  try
    RegisterProvider('fake', TControlledStreamProvider.Create(Probe));
    SetDaemonProviderName('fake');
    SetConnMaxTurnWorkers(2);
    Home := GetTempDir + 'code888-mc14-k2bx-' + IntToStr(GetTickCount64);
    Root := Home + '/workspace';
    MkdirAll(Root);
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    Cfg := nil;
    Started := True;
    PoolClientOpen(Shut, L);
    Reply := CallId(Shut, 'k2x-ready', 'code888/control/ping', '{}');
    CheckTrue(Reply.Kind = rkResult, 'K2b cross WS daemon control connection is ready');
    Ws := ConnectWebSocket('ws://127.0.0.1:' +
      IntToStr(L.LocalAddr.Port) + '/ws',
      TWebSocketOptions.Default.WithReadTimeout(15000).WithWriteTimeout(5000));
    Send('k2x-create', 'code888/session/create',
      '{"id":"k2x-sess-a","root":"' + Root + '"}');
    repeat
      CheckRead('create WS response: ');
    until D.Msg.Kind in [rkResult, rkError];
    CheckTrue(D.Msg.Kind = rkResult, 'session A created');
    Send('k2x-b-create', 'code888/session/create',
      '{"id":"k2x-sess-b","root":"' + Root + '"}');
    repeat
      CheckRead('create B WS response: ');
    until D.Msg.Kind in [rkResult, rkError];
    CheckTrue(D.Msg.Kind = rkResult, 'session B created');
    Send('k2x-orig', 'code888/turn/run',
      '{"sessionId":"k2x-sess-a","text":"hold","operationId":"op-K"}');
    CheckTrue(Probe.Entered.WaitTimeout(10000000000),
      'original turn reaches provider barrier');
    { 第二连接 load 同会话后重试同键：必须跨连接附着。 }
    Ws2 := ConnectWebSocket('ws://127.0.0.1:' +
      IntToStr(L.LocalAddr.Port) + '/ws',
      TWebSocketOptions.Default.WithReadTimeout(15000).WithWriteTimeout(5000));
    Ws2.WriteText(EncodeJsonRpcMessage(MakeJsonRpcRequest('k2x-load',
      'code888/session/load', '{"id":"k2x-sess-a"}')));
    repeat
      Frame := Ws2.ReadMessage;
      D := DecodeJsonRpcMessage(BytesToString(Frame.Payload));
    until D.Msg.Kind in [rkResult, rkError];
    CheckTrue(D.Msg.Kind = rkResult, 'Ws2 loads shared session');
    Ws2.WriteText(EncodeJsonRpcMessage(MakeJsonRpcRequest('k2x-attach',
      'code888/turn/run',
      '{"sessionId":"k2x-sess-a","text":"hold","operationId":"op-K"}')));
    for I := 1 to 64 do
    begin
      if AttachSeen then Break;
      try
        Frame := Ws2.ReadMessage;
        D := DecodeJsonRpcMessage(BytesToString(Frame.Payload));
        if (D.Msg.Kind = rkNotification) and (D.Msg.Method = 'code888/event') and
          (Pos('"operation-attached"', D.Msg.Params) > 0) and
          (Pos('"op-K"', D.Msg.Params) > 0) then
          AttachSeen := True;
      except
        on E: Exception do
        begin
          ReadError := E.ClassName + ': ' + E.Message;
          Break;
        end;
      end;
    end;
    CheckTrue(AttachSeen, 'cross-conn retry attaches in flight (operation-attached): ' + ReadError);
    { 槽位见证（附着见证之后发，dispatch 序确定）：Ws2 重试若占位则
      B 过不了 2 席 daemon 门，Calls 恒 1。 }
    Send('k2x-b-turn', 'code888/turn/run',
      '{"sessionId":"k2x-sess-b","text":"other session","operationId":"op-Z"}');
    for I := 1 to 400 do
    begin
      if Probe.Calls >= 2 then Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(50));
    end;
    CheckEqual(2, Probe.Calls, 'cross-conn attached retry frees turn slot');
    Probe.Release.SetEvent;
    while not (OrigSeen and BSeen) do
    begin
      CheckRead('Ws1 terminals after release: ');
      Collect;
    end;
    CheckTrue(OrigReply.Kind = rkResult, 'original terminal is result; got code=' +
      IntToStr(OrigReply.Error.Code) + ' msg=' + OrigReply.Error.Message +
      ' data=' + OrigReply.Error.Data);
    CheckTrue(Pos('"deduped"', OrigReply.Result) = 0, 'original not marked deduped');
    CheckTrue(BReply.Kind = rkResult, 'other session turn completes; got code=' +
      IntToStr(BReply.Error.Code) + ' msg=' + BReply.Error.Message +
      ' data=' + BReply.Error.Data);
    for I := 1 to 64 do
    begin
      if XSeen then Break;
      try
        Frame := Ws2.ReadMessage;
        D := DecodeJsonRpcMessage(BytesToString(Frame.Payload));
        if (D.Msg.Kind in [rkResult, rkError]) and (D.Msg.IdStr = 'k2x-attach') then
        begin
          XSeen := True;
          XReply := D.Msg;
        end;
      except
        on E: Exception do
        begin
          ReadError := E.ClassName + ': ' + E.Message;
          Break;
        end;
      end;
    end;
    CheckTrue(XSeen, 'cross-conn attached retry receives terminal: ' + ReadError);
    CheckTrue(XReply.Kind = rkResult, 'cross-conn attach terminal is result; got code=' +
      IntToStr(XReply.Error.Code) + ' msg=' + XReply.Error.Message +
      ' data=' + XReply.Error.Data);
    CheckTrue(Pos('"assistant":"' + ControlledStreamText + '"', XReply.Result) > 0,
      'cross-conn attach carries original assistant');
    CheckTrue(Pos('"deduped":true', XReply.Result) > 0, 'cross-conn attach marked deduped');
    CheckEqual(2, Probe.Calls, 'provider exactly once across connections');
  finally
    Probe.Release.SetEvent;
    try
      if Ws <> nil then Ws.Abort;
      if Ws2 <> nil then Ws2.Abort;
      if Started then
      begin
        try
          if Shut.Conn = nil then PoolClientOpen(Shut, L);
          Reply := CallId(Shut, 'k2x-shutdown', 'code888/control/shutdown', '{}');
          ShutdownOk := Reply.Kind = rkResult;
        except
          on E: Exception do CleanupError := E.ClassName + ': ' + E.Message;
        end;
        ClientClose(Shut);
        Drained := Ctl.WaitAllTimeout(20000000000);
      end;
    finally
      ClientClose(Shut);
      PoolReleaseBounded(Ctl, Drained);
      if Cfg <> nil then Dispose(Cfg);
      try
        if L <> nil then L.Close;
      finally
        SetConnMaxTurnWorkers(0);
        SetDaemonProviderName('');
        RegisterProvider('fake', PreviousProvider);
        PreviousProvider := nil;
        Keep := nil;
      end;
      if (Home <> '') and ((not Started) or Drained) then RemoveAll(Home);
    end;
    if Started then
    begin
      CheckTrue(ShutdownOk, 'K2b cross WS control shutdown succeeds: ' + CleanupError);
      CheckTrue(Drained, 'K2b cross WS daemon drains within bound');
    end;
  end;
end;

{ MC1.4 K2b：排队重试的 gate 后复检。确定性构造：blocker turn（无 opId）
  占会话票阻塞在探针屏障——Entered 见证⇒票已持（屏障在取票之后）；此后
  同 opId 的 orig/retry 入口判定必 miss（barrier 未放⇒orig 不可能 Admit），
  各推一条 queue-changed（入口判定之后、取票之前发射＝已跑入口判定的确定性
  见证）；cap=3 保证三者都过 daemon 门（席位先于入口判定）。放屏障后票 FIFO：
  先取票者执行（Admit→accepted→done），后取票者 gate 后复检命中 done→重放。
  池调度不保证 orig/retry 取票序⇒对称断言：恰一方 deduped、provider 恰 2 调
  （blocker+执行者）。撤复检则后者双跑：Calls=3、双方皆无 deduped，精确红。 }
procedure TestHttpWsOperationIdQueuedRecheck;
const
  IO_BOUND_MS = 5000;
var
  Cfg: PAcceptCfg;
  Ctl: IThreadPool;
  L: ITcpListener;
  Shut: TClient;
  Probe: TControlledStreamProbe;
  Keep: IInterface;
  PreviousProvider: TLLMProvider;
  Reply: TJsonRpcMessage;
  Home, Root, CleanupError, ReadError: string;
  Ws: IWebSocket;
  Frame: TWebSocketFrame;
  D: TJsonRpcDecodeResult;
  OrigReply, RetryReply: TJsonRpcMessage;
  OrigSeen, RetrySeen, Started, Drained, ShutdownOk: Boolean;
  OrigDeduped, RetryDeduped: Boolean;
  QueueSeen, I: Integer;

  procedure Send(const Id, Method, Params: string);
  begin
    Ws.WriteText(EncodeJsonRpcMessage(MakeJsonRpcRequest(Id, Method, Params)));
  end;

  function ReadOne: Boolean;
  begin
    Result := False;
    try
      Frame := Ws.ReadMessage;
      D := DecodeJsonRpcMessage(BytesToString(Frame.Payload));
      CheckTrue(D.Ok, 'each WS message is native JSON-RPC without an LSP header');
      Result := True;
    except
      on E: Exception do ReadError := E.ClassName + ': ' + E.Message;
    end;
  end;

  { 两段式捕获：FPC 先求值拼接实参再调 ReadOne（probe 实证），直接
    CheckTrue(ReadOne, '…'+ReadError) 恒报旧值（空）——先调用再拼新值，
    读失败诊断不再被吞。 }
  procedure CheckRead(const AMsg: string);
  var
    Ok: Boolean;
  begin
    Ok := ReadOne;
    CheckTrue(Ok, AMsg + ReadError);
  end;

  procedure Collect;
  begin
    if (D.Msg.Kind = rkNotification) and (D.Msg.Method = 'code888/event') then
    begin
      if (Pos('"kind":"queue-changed"', D.Msg.Params) > 0) and
        (Pos('"k2q-sess"', D.Msg.Params) > 0) then
        Inc(QueueSeen);
      Exit;
    end;
    if not (D.Msg.Kind in [rkResult, rkError]) then Exit;
    case D.Msg.IdStr of
      'q-orig': begin OrigSeen := True; OrigReply := D.Msg; end;
      'q-retry': begin RetrySeen := True; RetryReply := D.Msg; end;
    end;
  end;

  function CallId(var C: TClient; const Id, Method,
    Params: string): TJsonRpcMessage;
  var
    Payload: string;
    LD: TJsonRpcDecodeResult;
    J: Integer;
  begin
    Result := Default(TJsonRpcMessage);
    C.Conn.SetWriteDeadline(TDeadline.After(TDuration.FromMilliseconds(IO_BOUND_MS)));
    C.Conn.SetReadDeadline(TDeadline.After(TDuration.FromMilliseconds(IO_BOUND_MS)));
    SendAsync(C, EncodeJsonRpcMessage(MakeJsonRpcRequest(Id, Method, Params)));
    for J := 1 to 128 do
    begin
      Payload := ClientRecv(C);
      CheckTrue(Payload <> '', 'K2b bounded control response for ' + Id);
      LD := DecodeJsonRpcMessage(Payload);
      CheckTrue(LD.Ok, 'K2b valid JSON-RPC while awaiting ' + Id);
      if (LD.Msg.Kind in [rkResult, rkError]) and LD.Msg.HasId and
        (not LD.Msg.IdIsInt) and (LD.Msg.IdStr = Id) then
        Exit(LD.Msg);
    end;
    CheckTrue(False, 'K2b control response id not hidden by notifications: ' + Id);
  end;

begin
  Cfg := nil;
  Ctl := nil;
  L := nil;
  Shut.Conn := nil;
  Ws := nil;
  Started := False;
  Drained := False;
  ShutdownOk := False;
  OrigSeen := False;
  RetrySeen := False;
  QueueSeen := 0;
  Home := '';
  CleanupError := '';
  ReadError := '';
  Probe := TControlledStreamProbe.Create;
  Keep := Probe;
  EnsureFakeRegistered;
  PreviousProvider := ResolveProvider('fake');
  try
    RegisterProvider('fake', TControlledStreamProvider.Create(Probe));
    SetDaemonProviderName('fake');
    SetConnMaxTurnWorkers(3);
    Home := GetTempDir + 'code888-mc14-k2q-' + IntToStr(GetTickCount64);
    Root := Home + '/workspace';
    MkdirAll(Root);
    L := TcpListen('127.0.0.1', 0);
    New(Cfg);
    Cfg^.Listener := L;
    Cfg^.Home := Home;
    Ctl := CreateThreadPool(1);
    Ctl.SubmitDirect(Cfg, @ServeAcceptTask);
    Cfg := nil;
    Started := True;
    PoolClientOpen(Shut, L);
    Reply := CallId(Shut, 'k2q-ready', 'code888/control/ping', '{}');
    CheckTrue(Reply.Kind = rkResult, 'K2b queued-recheck WS daemon control connection is ready');
    Ws := ConnectWebSocket('ws://127.0.0.1:' +
      IntToStr(L.LocalAddr.Port) + '/ws',
      TWebSocketOptions.Default.WithReadTimeout(15000).WithWriteTimeout(5000));
    Send('k2q-create', 'code888/session/create',
      '{"id":"k2q-sess","root":"' + Root + '"}');
    repeat
      CheckRead('create WS response: ');
    until D.Msg.Kind in [rkResult, rkError];
    CheckTrue(D.Msg.Kind = rkResult, 'session created');
    Send('q-blocker', 'code888/turn/run',
      '{"sessionId":"k2q-sess","text":"block"}');
    CheckTrue(Probe.Entered.WaitTimeout(10000000000),
      'blocker turn reaches provider barrier');
    CheckEqual(1, Probe.Calls, 'blocker calls provider once');
    Send('q-orig', 'code888/turn/run',
      '{"sessionId":"k2q-sess","text":"hold","operationId":"op-Q"}');
    Send('q-retry', 'code888/turn/run',
      '{"sessionId":"k2q-sess","text":"hold","operationId":"op-Q"}');
    for I := 1 to 64 do
    begin
      if QueueSeen >= 2 then Break;
      CheckRead('queue witness read: ');
      Collect;
    end;
    CheckEqual(2, QueueSeen,
      'both same-key turns queued behind blocker (entry dedup missed)');
    CheckEqual(1, Probe.Calls, 'queued turns do not execute before barrier release');
    Probe.Release.SetEvent;
    while not (OrigSeen and RetrySeen) do
    begin
      CheckRead('terminal responses after release: ');
      Collect;
    end;
    CheckTrue(OrigReply.Kind = rkResult, 'orig terminal is result; got code=' +
      IntToStr(OrigReply.Error.Code) + ' msg=' + OrigReply.Error.Message +
      ' data=' + OrigReply.Error.Data);
    CheckTrue(RetryReply.Kind = rkResult, 'retry terminal is result; got code=' +
      IntToStr(RetryReply.Error.Code) + ' msg=' + RetryReply.Error.Message +
      ' data=' + RetryReply.Error.Data);
    CheckTrue(Pos('"assistant":"' + ControlledStreamText + '"', OrigReply.Result) > 0,
      'orig carries stream assistant');
    CheckTrue(Pos('"assistant":"' + ControlledStreamText + '"', RetryReply.Result) > 0,
      'retry carries original assistant');
    OrigDeduped := Pos('"deduped":true', OrigReply.Result) > 0;
    RetryDeduped := Pos('"deduped":true', RetryReply.Result) > 0;
    CheckTrue(OrigDeduped <> RetryDeduped,
      'exactly one queued same-key turn replays via post-gate recheck');
    CheckEqual(2, Probe.Calls,
      'queued same-key retries execute exactly once (blocker + executor)');
  finally
    Probe.Release.SetEvent;
    try
      if Ws <> nil then Ws.Abort;
      if Started then
      begin
        try
          if Shut.Conn = nil then PoolClientOpen(Shut, L);
          Reply := CallId(Shut, 'k2q-shutdown', 'code888/control/shutdown', '{}');
          ShutdownOk := Reply.Kind = rkResult;
        except
          on E: Exception do CleanupError := E.ClassName + ': ' + E.Message;
        end;
        ClientClose(Shut);
        Drained := Ctl.WaitAllTimeout(20000000000);
      end;
    finally
      ClientClose(Shut);
      PoolReleaseBounded(Ctl, Drained);
      if Cfg <> nil then Dispose(Cfg);
      try
        if L <> nil then L.Close;
      finally
        SetConnMaxTurnWorkers(0);
        SetDaemonProviderName('');
        RegisterProvider('fake', PreviousProvider);
        PreviousProvider := nil;
        Keep := nil;
      end;
      if (Home <> '') and ((not Started) or Drained) then RemoveAll(Home);
    end;
    if Started then
    begin
      CheckTrue(ShutdownOk, 'K2b queued-recheck WS control shutdown succeeds: ' + CleanupError);
      CheckTrue(Drained, 'K2b queued-recheck WS daemon drains within bound');
    end;
  end;
end;

var
  T: TTestSuite;

{ ---- R-series L5 深化门测（纯面单源 + 重入脚手架，见 docs/remediation.md R 章） ---- }

{ R-P1：存活到期四边（deadline = min(4×heartbeat,120s)；仅 RTT 重装；
  时钟回拨永假；heartbeat 越界走缺省 15s 即 60s 窗）。 }
procedure TestRelayLivenessPure;
begin
  CheckTrue(RelayLivenessExpired(1000, 1000 + 120000, 30), '30s beat expires at 120s cap');
  CheckTrue(not RelayLivenessExpired(1000, 1000 + 119999, 30), 'one ms inside survives');
  CheckTrue(not RelayLivenessExpired(5000, 4000, 15), 'clock skew never expires');
  CheckTrue(RelayLivenessExpired(0, 60000, 0), 'out-of-range heartbeat falls back to 15s window');
  CheckTrue(not RelayLivenessExpired(0, 59999, 0), 'fallback window inside survives');
  CheckTrue(RelayLivenessExpired(0, 60000, 15), '15s beat expires at 60s');
  CheckTrue(RelayLivenessExpired(0, 120000, 120), '120s beat expires at 120s cap');
  CheckTrue(RelayLivenessExpired(0, 120000, 31), '31s beat capped at 120s');
  CheckTrue(not RelayLivenessExpired(0, 3999, 1), '1s beat survives inside 4s');
end;

{ R-P4：完整重连等待五边（backoff + 散射 + hint 取严 + 60s cap + 300s 钳制）。 }
procedure TestRelayReconnectDelayPure;
var
  I: Integer;
  LMax: Int64;
  L1, L2: Int64;
begin
  { purity/determinism: same attempt+hint yields same delay }
  L1 := RelayReconnectDelayMs(0, -1);
  L2 := RelayReconnectDelayMs(0, -1);
  CheckEqual(L1, L2, 'backoff deterministic single source');
  CheckTrue((RelayReconnectDelayMs(0, -1) >= 1000) and
    (RelayReconnectDelayMs(0, -1) < 1500), 'attempt 0 in 1s+jitter window');
  CheckTrue(RelayReconnectDelayMs(10, -1) <= 61000, 'attempt 10 capped at 60s+jitter');
  CheckEqual(Int64(2500), RelayReconnectDelayMs(3, 2500), 'smaller server hint wins');
  CheckTrue(RelayReconnectDelayMs(0, 90000) < 90000, 'oversized hint loses to local backoff');
  CheckTrue(RelayReconnectDelayMs(0, -1) = RelayReconnectDelayMs(0, -99), 'negative hint means absent');
  LMax := 0;
  for I := 0 to 100 do
    if RelayReconnectDelayMs(I, 1000000000) > LMax then
      LMax := RelayReconnectDelayMs(I, 1000000000);
  CheckTrue(LMax <= 300000, 'global clamp holds across attempts and hints');
  { R-T1 end-slot stability (L5-④ full window): high attempts stay at cap,
    no pile-up past 60s+jitter; param variant same shape, thresholds unchanged. }
  CheckEqual(Int64(RelayBackoffSec(10)), Int64(RelayBackoffSec(100)), 'high attempt end-slot stable');
  CheckEqual(Int64(60), Int64(RelayBackoffSec(100)), 'end-slot base stays at 60s cap');
  CheckTrue((RelayReconnectDelayMs(100, -1) >= 60000) and
    (RelayReconnectDelayMs(100, -1) < 60500), 'end-slot stays in 60s+jitter window');
  CheckEqual(Int64(60), Int64(RelayBackoffSecParam(100, 1, 60)), 'param end-slot stable at cap');
  { L5-2+4 Z-T3: param-variant global clamp + hint edges, thresholds unchanged. }
  LMax := 0;
  for I := 0 to 30 do
    if RelayReconnectDelayMsParam(I, 1000000000, 1, 60) > LMax then
      LMax := RelayReconnectDelayMsParam(I, 1000000000, 1, 60);
  CheckTrue(LMax <= 300000, 'param global clamp holds across attempts and hints');
  CheckTrue(RelayReconnectDelayMsParam(0, 0, 1, 60) <= RelayReconnectDelayMsParam(0, -1, 1, 60),
    'zero hint wins over local backoff');
  CheckTrue(RelayReconnectDelayMsParam(0, -1, 1, 60) >= 1000, 'param attempt 0 keeps 1s floor');
  CheckTrue(RelayBackoffSecParam(-5, 1, 60) = RelayBackoffSec(0), 'param negative attempt clamped');
  CheckTrue(RelayRebuildDelayMs(100) < 2500, 'rebuild end-slot stays under 2s+jitter cap');
end;

{ R-S1：过载帧 data 单源（码字 `kRelayShedCode` + 源键单源双拼串；
  旧字面逐字节钉住在构造器内，门测只拼常量）。 }
procedure TestRelayShedDataSingleSource;
begin
  CheckEqual('{"code":"' + code888.server.relay.kRelayShedCode +
    '","retryable":true,"source":"' + code888.server.relay.kRelayShedSourceLocal + '"}',
    RelayShedData(kRelayShedSourceLocal), 'local wire bytes pinned');
  CheckEqual('{"code":"' + code888.server.relay.kRelayShedCode +
    '","retryable":true,"source":"local-d37"}',
    RelayShedData('local-d37'), 'literal spelling matches constant');
  CheckEqual('{"code":"' + code888.server.relay.kRelayShedCode +
    '","retryable":true,"source":"' + code888.server.relay.kRelayShedSourceTenant + '"}',
    RelayShedData(kRelayShedSourceTenant), 'tenant wire shape reserved');
end;

{ M14-L5-⑤ T-C：过载细节帧 additive（旧形逐字节不动；新形缺席省略 + 全字段顺序稳定）。 }
procedure TestRelayShedDetailsWire;
begin
  CheckEqual('{"code":"' + code888.server.relay.kRelayShedCode +
    '","retryable":true,"source":"' + code888.server.relay.kRelayShedSourceLocal + '"}',
    RelayShedData(kRelayShedSourceLocal), 'legacy bytes pinned');
  CheckEqual('{"code":"' + code888.server.relay.kRelayShedCode +
    '","retryable":true,"source":"local-d37"}',
    RelayShedDetailsData('local-d37', '', -1, -1, -1), 'absent details omitted');
  CheckEqual('{"code":"' + code888.server.relay.kRelayShedCode +
    '","retryable":true,"source":"tenant-relay"}',
    RelayShedDetailsData(' tenant-relay ', '   ', -1, -1, -1),
    'blank tenant omitted, source trimmed');
  CheckEqual('{"code":"' + code888.server.relay.kRelayShedCode +
    '","retryable":true,"source":"tenant-relay",' +
    '"tenant":"tn-a","limit":64,"remaining":32,"retryAfterMs":1500}',
    RelayShedDetailsData('tenant-relay', 'tn-a', 64, 32, 1500),
    'full detail order stable');
  CheckEqual('{"code":"' + code888.server.relay.kRelayShedCode +
    '","retryable":true,"source":"tenant-relay",' +
    '"tenant":"tn-a"}',
    RelayShedDetailsData('tenant-relay', 'tn-a', -1, -1, -1),
    'partial detail keeps order');
end;

{ R-S3：拨号头值单源（空值不组头，调用方凭 '' 跳过）。 }
procedure TestRelayDialHeadersSingleSource;
begin
  CheckEqual('Bearer secret123', RelayDialBearerValue('secret123'), 'bearer happy');
  CheckEqual('Bearer spaced', RelayDialBearerValue('  spaced  '), 'bearer trims');
  CheckEqual('', RelayDialBearerValue(''), 'empty ticket builds nothing');
  CheckEqual('', RelayDialBearerValue('   '), 'blank ticket builds nothing');
  CheckEqual('tn-a', RelayDialTenantValue(' tn-a '), 'tenant trims');
  CheckEqual('', RelayDialTenantValue(''), 'empty tenant builds nothing');
  CheckEqual('', RelayDialTenantValue('   '), 'blank tenant builds nothing');
end;

{ R-S2：转发可重放分类表（查询/订阅可重放；执行副作用不可重放；未知 fail-closed）。 }
procedure TestRelayFrameReplayableTable;
begin
  CheckTrue(RelayFrameReplayable('code888/state/get'), 'state reads replay');
  CheckTrue(RelayFrameReplayable('code888/event/subscribe'), 'subscribe replays');
  CheckTrue(RelayFrameReplayable('code888/event/unsubscribe'), 'unsubscribe replays');
  CheckTrue(RelayFrameReplayable('code888/control/ping'), 'ping replays');
  CheckTrue(RelayFrameReplayable('code888/control/status'), 'status replays');
  CheckTrue(not RelayFrameReplayable('code888/turn/run'), 'turn never replays');
  CheckTrue(not RelayFrameReplayable('code888/approval/decide'), 'approval never replays');
  CheckTrue(not RelayFrameReplayable('code888/session/create'), 'create never replays');
  CheckTrue(not RelayFrameReplayable('code888/session/load'), 'load never replays');
  CheckTrue(not RelayFrameReplayable('code888/turn/cancel'), 'cancel never replays');
  CheckTrue(not RelayFrameReplayable('code888/session/export'), 'export never replays');
  CheckTrue(not RelayFrameReplayable('code888/auth'), 'auth never replays');
  CheckTrue(not RelayFrameReplayable('code888/control/shutdown'), 'shutdown never replays');
  CheckTrue(not RelayFrameReplayable('bogus/method'), 'unknown fail-closed');
  CheckTrue(not RelayFrameReplayable(''), 'empty fail-closed');
end;

{ R-P5：审计 Detail 截断两边（256ch 内原样；超限截断加标记；计数行为不变）。 }
procedure TestRelayAuditClip;
var
  L: TRelayAuditLog;
  LLong, LBound: string;
  I: Integer;
begin
  CheckEqual('short detail', RelayAuditClipDetail('short detail'), 'short passes through');
  CheckEqual('', RelayAuditClipDetail(''), 'empty passes through');
  LBound := '';
  for I := 1 to kRelayAuditDetailMax do
    LBound := LBound + 'y';
  CheckEqual(LBound, RelayAuditClipDetail(LBound), 'exact cap passes through');
  CheckTrue(Pos('...[truncated]', RelayAuditClipDetail(LBound + 'z')) > 0, 'cap+1 truncates');
  LLong := '';
  for I := 1 to kRelayAuditDetailMax + 40 do
    LLong := LLong + 'x';
  CheckTrue(Pos('...[truncated]', RelayAuditClipDetail(LLong)) > 0, 'overflow carries marker');
  CheckTrue(Length(RelayAuditClipDetail(LLong)) < Length(LLong), 'overflow shrinks');
  SetLength(L.Events, 0);
  L.NextSeq := 0;
  L.DroppedOldest := 0;
  RelayAuditAppend(L, rakRoute, 'wss', 'tn', LLong, 7);
  CheckEqual(1, RelayAuditCount(L), 'clipped event still counted once');
  CheckTrue(Pos('...[truncated]', L.Events[0].Detail) > 0, 'stored detail clipped');
end;

{ M14-L5-⑤ T-B：溢出可观测（共享面：64 键填满 → DroppedKeys 自锁可查；
  256 环填满 → DroppedOldest 自锁可查；快照行携两列；复位归零；cap 值不动。
  纯表溢出由既有 TestRelayStatsTenantPure/TestRelayLocalClosedLoop 覆盖）。 }
procedure TestRelayOverflowSurfaced;
var
  I: Integer;
begin
  RelayStatsReset;
  RelayAuditReset;
  CheckEqual(Int64(0), RelayStatsDroppedKeys, 'dropped keys start zero');
  CheckEqual(Int64(0), RelayAuditDroppedOldest, 'dropped oldest starts zero');
  for I := 0 to kRelayStatsMaxKeys + 5 do
    RelayStatsRecordHandshake('wss', 'sovf-' + IntToStr(I), 1);
  for I := 0 to kRelayAuditCap + 43 do
    RelayAuditEmit(rakRoute, 'wss', 'sovf', 'x', QWord(3000 + I));
  CheckTrue(RelayStatsDroppedKeys > 0, 'key overflow surfaced');
  CheckTrue(RelayAuditDroppedOldest > 0, 'ring overflow surfaced');
  CheckTrue(Pos('stats_dropped_keys=', DiagOverflowLine(
    RelayStatsDroppedKeys, RelayAuditDroppedOldest)) > 0,
    'snapshot carries stats drops');
  CheckTrue(Pos('audit_dropped_oldest=', DiagOverflowLine(
    RelayStatsDroppedKeys, RelayAuditDroppedOldest)) > 0,
    'snapshot carries audit drops');
  RelayStatsReset;
  RelayAuditReset;
  CheckEqual(Int64(0), RelayStatsDroppedKeys, 'reset clears key drops');
  CheckEqual(Int64(0), RelayAuditDroppedOldest, 'reset clears ring drops');
end;

{ N-T4：daemon 本地 shed 落环/键（强制 shed 路：`TurnWaitShedLocked` 经
  `RecordDaemonShed` 记 `('local', tenant)` 统计 + `rakShed` 审计；
  与 link outbox 满记数同形；cap 值不动）。 }
procedure TestDaemonShedRecorded;
var
  W: TTurnWaiter;
  S0, S1: Int64;
  A0, A1: Int64;
begin
  RelayStatsReset;
  RelayAuditReset;
  W.Server := nil;
  W.Msg := MakeJsonRpcRequest('9', 'code888/turn/run', '{}');
  W.Sink := nil;
  W.DeadlineMs := 0;
  S0 := RelayStatsSnapshot(kRelayStatsLocalTransport, '').ShedDropped;
  A0 := RelayAuditSharedCountByKind(rakShed);
  TurnWaitShedLocked(W, 'n-t4 forced');
  S1 := RelayStatsSnapshot(kRelayStatsLocalTransport, '').ShedDropped;
  A1 := RelayAuditSharedCountByKind(rakShed);
  CheckEqual(S0 + 1, S1, 'daemon shed counted in local bucket');
  CheckEqual(A0 + 1, A1, 'daemon shed audited as shed kind');
  CheckEqual('route', RelayAuditHubCategory(rakShed), 'shed maps route');
  RelayStatsReset;
  RelayAuditReset;
end;

{ N-T4b：快路拒收臂真路径（`TurnFastSubmitRefused` 直驱：非空租户
  经值语义快照落 `('local', tenant)` 统计 + `rakShed` 审计；门席位与在飞
  双归还配对：调用前占一位 + 在飞 +1，调用后 Submitted 零动、在飞归零、
  响应 -32002 retryable；租户释放前快照，teardown 仍可读，防 UAF；
  cap 值不动）。 }
procedure TestDaemonFastShedRecorded;
var
  S0, S1: Int64;
  A0, A1: Int64;
  T0, T1: Int64;
  F0, F1: Integer;
  LGates: TSessionGateTable;
  LServer: TAgentServer;
  LResp: TJsonRpcMessage;
  LMsg: TJsonRpcMessage;
  LReason: string;
begin
  RelayStatsReset;
  RelayAuditReset;
  LGates := TSessionGateTable.Create;
  try
    LServer := TAgentServer.Create(GetTempDir + 'code888-shed-tn-' + IntToStr(GetTickCount64),
      nil, LGates, nil, '', nil);
    try
      LServer.SetStatTenant('n-t4b-tenant');
      LServer.RetainInFlight;
      LReason := '';
      CheckTrue(SharedSchedGate.TryEnter(scTurn, 1, LReason) = sdRun,
        'fast shed occupies one gate seat');
      LMsg := MakeJsonRpcRequest('10', 'code888/turn/run', '{}');
      S0 := RelayStatsSnapshot(kRelayStatsLocalTransport, 'n-t4b-tenant').ShedDropped;
      A0 := RelayAuditSharedCountByKind(rakShed);
      T0 := TurnStats.Submitted;
      F0 := LServer.InFlightCount;
      TurnFastSubmitRefused(LServer, LMsg, LResp, 'n-t4b fast refused');
      S1 := RelayStatsSnapshot(kRelayStatsLocalTransport, 'n-t4b-tenant').ShedDropped;
      A1 := RelayAuditSharedCountByKind(rakShed);
      T1 := TurnStats.Submitted;
      F1 := LServer.InFlightCount;
      CheckEqual(S0 + 1, S1, 'fast shed counted under tenant bucket');
      CheckEqual(A0 + 1, A1, 'fast shed audited as shed kind');
      CheckTrue(RelayAuditHasKind(rakShed, kRelayStatsLocalTransport, 'n-t4b-tenant'),
        'fast shed audit carries tenant');
      CheckEqual(T0, T1, 'fast shed leaves Submitted unchanged');
      CheckEqual(F0 - 1, F1, 'fast shed returns inflight');
      CheckEqual(JSONRPC_SERVER_BUSY, LResp.Error.Code, 'fast shed keeps -32002');
      CheckTrue(Pos('retryable', LowerCase(LResp.Error.Message)) > 0,
        'fast shed message retryable');
      CheckEqual('n-t4b-tenant', LServer.StatTenant, 'tenant readable after release');
    finally
      LServer.Free;
    end;
  finally
    LGates.Free;
  end;
  RelayStatsReset;
  RelayAuditReset;
end;

{ M14-L5-⑤ G-G17 分支A：等位满直拒与等位者 shed 同形（直驱分支动作过程
  DaemonShedWaitersFull，即等位满分支所调同体：TurnStatShed + 非空租户
  ('local', tenant) 统计 + rakShed 审计 + -32002 retryable 错帧；cap 值不动）。 }
procedure TestDaemonShedWaitersFull;
var
  LGates: TSessionGateTable;
  LServer: TAgentServer;
  LMsg, LResp: TJsonRpcMessage;
  S0, S1: Int64;
  A0, A1: Int64;
begin
  RelayStatsReset;
  RelayAuditReset;
  LGates := TSessionGateTable.Create;
  try
    LServer := TAgentServer.Create(GetTempDir + 'code888-shed-full-' + IntToStr(GetTickCount64),
      nil, LGates, nil, '', nil);
    try
      LServer.SetStatTenant('n-t4c-tenant');
      LMsg := MakeJsonRpcRequest('11', 'code888/turn/run', '{}');
      S0 := RelayStatsSnapshot(kRelayStatsLocalTransport, 'n-t4c-tenant').ShedDropped;
      A0 := RelayAuditSharedCountByKind(rakShed);
      DaemonShedWaitersFull(LServer, LMsg, 'n-t4c waiters full', LResp);
      S1 := RelayStatsSnapshot(kRelayStatsLocalTransport, 'n-t4c-tenant').ShedDropped;
      A1 := RelayAuditSharedCountByKind(rakShed);
      CheckEqual(S0 + 1, S1, 'waiters-full shed counted under tenant bucket');
      CheckEqual(A0 + 1, A1, 'waiters-full shed audited as shed kind');
      CheckTrue(RelayAuditHasKind(rakShed, kRelayStatsLocalTransport, 'n-t4c-tenant'),
        'waiters-full shed audit carries tenant');
      CheckEqual(JSONRPC_SERVER_BUSY, LResp.Error.Code, 'waiters-full keeps -32002');
      CheckTrue(Pos('retryable', LowerCase(LResp.Error.Message)) > 0,
        'waiters-full message retryable');
    finally
      LServer.Free;
    end;
  finally
    LGates.Free;
  end;
  RelayStatsReset;
  RelayAuditReset;
end;

{ M14-L5-⑤ T-F：未知 transport 拒绝记数（no-op 前记一笔，不建空桶；
  既有“无桶增长”语义不变）。 }
procedure TestRelayUnknownTransportCounted;
var
  LBase: Int64;
begin
  RelayStatsReset;
  RelayAuditReset;
  LBase := RelayStatsUnknownTransportDrops;
  RelayLinkRecordLocalShed('grpc', 'tf-unknown');
  CheckEqual(LBase + 1, RelayStatsUnknownTransportDrops,
    'unknown transport refused counted');
  CheckEqual(Int64(0), RelayStatsSnapshot('', 'tf-unknown').ShedDropped,
    'no empty transport bucket');
  CheckEqual(Int64(0), RelayStatsSnapshot('grpc', 'tf-unknown').ShedDropped,
    'no raw unknown bucket');
  CheckEqual(Int64(0), RelayStatsDroppedKeys, 'no key growth on unknown');
  CheckEqual(0, RelayStatsKeyCount, 'shared table still empty');
  { M14-L5-⑤ G-G7：RecordIsReplay 未知串现行语义钉住（Effective 门在
    Shed 层，IsReplay 直调现行建桶；生产不可达由规则 16 保证——唯一
    生产行记 local，行为零变，只钉现行）。 }
  RelayStatsRecordIsReplay('grpc', 'tf-unknown');
  CheckEqual(Int64(1), RelayStatsSnapshot('grpc', 'tf-unknown').IsReplayDeduped,
    'isReplay unknown transport current semantics pinned');
  RelayStatsReset;
end;

{ R-O1：本地可算闭环（一轮：64 键封顶 + 256 环 + 快照行配平 + hub 归类映射）。 }
procedure TestRelayLocalClosedLoop;
var
  T: TRelayStatsTable;
  S: TRelayTenantStats;
  L: TRelayAuditLog;
  I: Integer;
begin
  SetLength(T.Items, 0);
  T.DroppedKeys := 0;
  for I := 0 to kRelayStatsMaxKeys + 5 do
    RelayStatsTableAddHandshake(T, 'wss', 'loop-' + IntToStr(I), 10);
  CheckTrue(RelayStatsTableKeyCount(T) <= kRelayStatsMaxKeys, 'loop key cap holds');
  CheckTrue(T.DroppedKeys > 0, 'loop overflow counted');
  S := RelayStatsTableGet(T, 'wss', 'loop-0');
  CheckEqual(Int64(1), S.Handshakes, 'loop first key kept');
  SetLength(L.Events, 0);
  L.NextSeq := 0;
  L.DroppedOldest := 0;
  RelayAuditAppend(L, rakConnect, 'wss', 'loop', 'dial ok', 1);
  RelayAuditAppend(L, rakDedup, 'local', '', 'sess:cursor=3', 2);
  CheckEqual(Int64(1), RelayAuditCountByKind(L, rakConnect), 'loop connect counted');
  CheckEqual('access', RelayAuditHubCategory(rakConnect), 'connect maps access');
  CheckEqual('access', RelayAuditHubCategory(rakDisconnect), 'disconnect maps access');
  CheckEqual('route', RelayAuditHubCategory(rakRoute), 'route maps route');
  CheckEqual('route', RelayAuditHubCategory(rakReconnect), 'reconnect maps route');
  CheckEqual('route', RelayAuditHubCategory(rakDedup), 'dedup maps route');
  CheckEqual('route', RelayAuditHubCategory(rakShed), 'shed maps route');
end;

{ L-TA 心跳分工退役（R-G17：旧 KeepsAlive 死兼容已删，存活判定
  RelayLivenessExpired 单源；15s 心跳 60s 窗到期，越界心跳钳缺省 15s）。 }
procedure TestRelayHeartbeatDivision;
begin
  CheckTrue(not RelayLivenessExpired(0, 59999, 15), 'liveness keeps alive inside 60s window');
  CheckTrue(RelayLivenessExpired(0, 60000, 15), 'liveness expires same idle');
  CheckTrue(RelayLivenessExpired(0, 60000, -1), 'liveness clamps bad beat to 15s');
end;

{ P0-2 出站移交：传输三向一致退役为两向（schema 钳制 vs 生效落定；
  启动门随出站同退役，不再参一致；quic 有值不断言门行为）。 }
procedure TestRelayTransportThreeWay;
const
  KInputs: array[0..7] of string = ('', 'auto', 'AUTO', ' wss ', 'tcp',
    'quic', 'grpc', 'QUIC');
var
  I: Integer;
  LNorm, LEff: string;
  LNormEmpty, LEffEmpty: Boolean;
begin
  for I := Low(KInputs) to High(KInputs) do
  begin
    LNorm := HubTransportNormalize(KInputs[I]);
    LEff := HubTransportEffective(KInputs[I]);
    LNormEmpty := LNorm = '';
    LEffEmpty := LEff = '';
    CheckTrue(LNormEmpty = LEffEmpty, 'normalize/effective agree on: <' +
      KInputs[I] + '>');
    { 已知值经 normalize 仍落定一致；未知串 normalize 为空即拒，
      不与 Effective('') 的 wss 缺省混算（schema 值 vs 生效值语义不同）。 }
    if not LNormEmpty then
      CheckEqual(LEff, HubTransportEffective(LNorm),
        'effective stable through normalize: <' + KInputs[I] + '>');
  end;
  CheckEqual('auto', HubTransportNormalize(''), 'empty normalizes to auto');
  CheckEqual('wss', HubTransportEffective('auto'), 'auto effects to wss');
end;

{ L-TC 统计键稳定（拨号/统计/审计三处同键：同一配置下两次快照同键，
  且键等于落定值 + 修整租户；拒连端口亦可读，不依赖拨通）。 }
procedure TestRelayLinkStatKeyStable;
var
  LCfg: TRelayLinkConfig;
  LT1, LN1, LT2, LN2: string;
begin
  RelayLinkStop;
  LCfg := ResolveRelayOutboundWithEnv('ws://127.0.0.1:9/ws', '', '  key-tenant  ',
    '', '', '');
  LCfg.Transport := 'Tcp';
  RelayLinkStart(LCfg);
  try
    RelayLinkStatKey(LT1, LN1);
    RelayLinkStatKey(LT2, LN2);
    CheckEqual(LT1, LT2, 'stat transport key stable across reads');
    CheckEqual(LN1, LN2, 'stat tenant key stable across reads');
    CheckEqual('tcp', LT1, 'stat transport is effective value');
    CheckEqual('key-tenant', LN1, 'stat tenant is trimmed');
  finally
    RelayLinkStop;
  end;
  CheckTrue(not RelayLinkRunning, 'stat-key probe stopped');
end;

{ L-TE 转发准入八象限（hub 只转分界可测形态：三输入全真才转；
  边界 65536 收、65537 拒、负数拒）。 }
procedure TestRelayForwardDecision;
begin
  CheckTrue(RelayForwardDecision(True, True, 0), 'empty payload forwards');
  CheckTrue(RelayForwardDecision(True, True, 100), 'small payload forwards');
  CheckTrue(RelayForwardDecision(True, True, kRelayForwardPayloadMaxBytes),
    'cap boundary forwards');
  CheckTrue(not RelayForwardDecision(False, True, 100), 'tenant refused blocks');
  CheckTrue(not RelayForwardDecision(True, False, 100), 'unreplayable blocks');
  CheckTrue(not RelayForwardDecision(False, False, 100), 'both false blocks');
  CheckTrue(not RelayForwardDecision(True, True,
    kRelayForwardPayloadMaxBytes + 1), 'cap+1 refused');
  CheckTrue(not RelayForwardDecision(True, True, -1), 'negative refused');
  CheckTrue(RelayForwardDecision(RelayTenantAllows('a', 'a'),
    RelayFrameReplayable('code888/control/ping'), 10),
    'pure chain composes end to end');
  CheckTrue(not RelayForwardDecision(RelayTenantAllows('a', 'b'),
    RelayFrameReplayable('code888/turn/run'), 10),
    'untrusted chain refuses end to end');
end;

{ L-TE 桩 map 上限（16 会话槽直驱：16 存全 STORED，第 17 槽 REFUSED；
  同键重写不占新槽；越租同键名分槽）。 }
procedure TestRelayHubRouteMapCap;
var
  I: Integer;
  LPayload: string;
begin
  HubRouteMu.Acquire;
  try
    HubRouteReset;
    for I := 1 to kHubRouteMaxSessions do
      CheckTrue(HubRouteStore('cap-tn', 'cap-s-' + IntToStr(I), 'p'),
        'slot fills: ' + IntToStr(I));
    CheckTrue(not HubRouteStore('cap-tn', 'cap-overflow', 'p'),
      '17th slot refused');
    CheckTrue(HubRouteStore('cap-tn', 'cap-s-1', 'p2'), 'rewrite reuses slot');
    HubRouteReset;
    CheckTrue(HubRouteStore('cap-tn', 'cap-same', 'p-tn'), 'tenant slot stored');
    CheckTrue(HubRouteStore('cap-other', 'cap-same', 'p-other'),
      'cross-tenant same name separate slot');
    CheckTrue(HubRouteLookup('cap-tn', 'cap-same', LPayload), 'tenant lookup hits');
    CheckEqual('p-tn', LPayload, 'tenant payload isolated');
    CheckTrue(HubRouteLookup('cap-other', 'cap-same', LPayload),
      'other lookup hits');
    CheckEqual('p-other', LPayload, 'other payload isolated');
    HubRouteReset;
  finally
    HubRouteMu.Release;
  end;
end;

{ ---- 六项 DEFERRED 重入脚手架（缺席记 Skip，存在跑真检查） ---- }

{ ① auto/wss 真 hub 双端：CODE888_TEST_HUB_URL 在场即带票据头拨通验证，
  不可达记 Skip（hub 缺席）；缺席直接 Skip。
  U-T2 满 DoD（在场态：拨通 + 问答帧往返 + 审批帧透传 + cursor 头 +
  三条补齐零重放的本地配对断言；真 hub 侧只跑可达帧，不做 wall-clock
  单点断言；缺席零加时）。本地配对（无真 hub 可跑）：响应 tap 准入 +
  应用层 code 缝 + cursor 头单源三断言，与在场态同形（toward-DoD 映射，
  见 codeServer888 §13.1①）。 }
procedure TestReentryHubDualEnd;
var
  LUrl, LTicket, LTenant: string;
  LOpt: TWebSocketOptions;
  LSock: IWebSocket;
  LFrame: TWebSocketFrame;
  LText: string;
  LPairOk: Boolean;
  LPairId, LPairPay: string;
begin
  { 本地配对（无真 hub 可跑，toward-DoD）：与在场三件同形。 }
  LPairOk := RelayLinkEnqueueResponse('pair-q1', '{"jsonrpc":"2.0","id":"q1"}');
  CheckTrue(LPairOk, 'pair: Q&A-shaped response admitted via tap');
  CheckTrue(RelayResponseAdmitted(True, 3), 'pair: response admission live');
  RelayLinkNoteAppCode(code888.server.relay.kRelayAppAuthRejectedCode, False, False, 0);
  CheckTrue(RelayAuditSharedCountByKind(rakRoute) >= 1, 'pair: approval-shaped auth verdict routes');
  CheckEqual('rm1', RelayCursorHeaderValue('rm1'), 'pair: cursor header single source');
  while RelayLinkDrain(LPairId, LPairPay) do
    ;
  RelayStatsReset;
  RelayAuditReset;
  LUrl := Trim(GetEnv('CODE888_TEST_HUB_URL'));
  if LUrl = '' then
    Skip('no CODE888_TEST_HUB_URL: public hub peer absent (DEFERRED 1)');
  LTicket := Trim(GetEnv('CODE888_TEST_HUB_TICKET'));
  LTenant := Trim(GetEnv('CODE888_TEST_HUB_TENANT'));
  LOpt := TWebSocketOptions.Default;
  if RelayDialBearerValue(LTicket) <> '' then
    LOpt := LOpt.WithHeader(kRelayLinkAuthHeader, RelayDialBearerValue(LTicket));
  if RelayDialTenantValue(LTenant) <> '' then
    LOpt := LOpt.WithHeader(kRelayLinkTenantHeader, RelayDialTenantValue(LTenant));
  if RelayCursorHeaderValue('rm1') <> '' then
    LOpt := LOpt.WithHeader(kRelayCursorHeader, RelayCursorHeaderValue('rm1'));
  try
    LSock := ConnectWebSocket(LUrl, LOpt);
  except
    on E: TObject do
      Skip('hub unreachable at CODE888_TEST_HUB_URL (DEFERRED 1 re-entry pending)');
  end;
  try
    CheckTrue(LSock.IsOpen, 'hub outbound dial opens with bearer/tenant headers');
    CheckEqual(RelayDialTenantValue(LTenant), LTenant,
      'tenant header built from single source');
    CheckEqual('rm1', RelayCursorHeaderValue('rm1'),
      'cursor header carried on reconnect');
    try
      LSock.WriteText('{"jsonrpc":"2.0","id":"h1","method":"code888/control/ping","params":{}}');
      LFrame := LSock.ReadMessage;
      LText := BytesToString(LFrame.Payload);
      CheckTrue(Pos('jsonrpc', LText) > 0, 'hub answers Q&A round with jsonrpc frame');
    except
      on E: TObject do
        Skip('hub Q&A round unreachable (DEFERRED 1 peer speaks non-JSON-RPC)');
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


{ M14-L5-②：`tcp://host:port` 端点解析纯面（scheme/冒号/端口三件；任一坏形
  即 False，调用方 Skip，不抛）。 }
function CrossHostTcpEndpoint(const AUrl: string; out AHost: string;
  out APort: Integer): Boolean;
var
  LRest, LPortS: string;
  LColon, LCode: Integer;
begin
  Result := False;
  AHost := '';
  APort := 0;
  LRest := Trim(AUrl);
  if LowerCase(Copy(LRest, 1, 6)) <> 'tcp://' then
    Exit;
  Delete(LRest, 1, 6);
  LColon := LastDelimiter(':', LRest);
  if LColon <= 1 then
    Exit;
  AHost := Copy(LRest, 1, LColon - 1);
  LPortS := Copy(LRest, LColon + 1, Length(LRest));
  if (AHost = '') or (LPortS = '') then
    Exit;
  Val(LPortS, APort, LCode);
  if (LCode <> 0) or (APort <= 0) or (APort > 65535) then
  begin
    APort := 0;
    Exit;
  end;
  Result := True;
end;

{ M14-L5-② peer matrix（自供第二身份 + 真 ServeAcceptLoop：
  通配绑定独立 listener、独立 token、独立 home/会话命名空间，
  跨机拨号仅换 host（LanDialHost 单源），其余与跨机路径同构。
  S1 双连接 4 turn 串行 messages=8 / S2 双连接审批竞态
  `-32602 approval-superseded` / S3 真断开重连零重放 /
  S4 同端点洪泛具名 shed（`data.source=local-d37`）。
  缺席第二物理主机时本矩阵即 gate 内证据；
  `CODE888_TEST_CROSS_HOST` 在场另跑真远端门测。 }
type
  PPeerCfg = ^TPeerCfg;
  TPeerCfg = record
    Listener: ITcpListener;
    Home: string;
  end;
  TPeerConn = record
    Conn: ITcpStream;
    Buf: string;
    Pos: Integer;
  end;

const
  PEER_TOKEN = 'peer-matrix-token';

procedure ServePeerTask(AData: Pointer);
var
  C: PPeerCfg;
begin
  C := PPeerCfg(AData);
  ServeAcceptLoop(C^.Listener, C^.Home, PEER_TOKEN, nil, False);
  Dispose(C);
end;

procedure PeerOpen(var C: TPeerConn; const AHost: string; APort: UInt16);
begin
  C.Conn := TcpConnect(AHost, APort);
  C.Buf := '';
  C.Pos := 1;
end;

procedure PeerClose(var C: TPeerConn);
begin
  try
    C.Conn.Close;
  except
    on E: TObject do
      ;
  end;
  C.Conn := nil;
end;

function PeerRecvFrame(var C: TPeerConn): string;
var
  N: LongInt;
  Rem: Integer;
  Fatal: Boolean;
  LPayload: string;
begin
  Result := '';
  repeat
    if TryReadFrame(C.Buf, C.Pos, LPayload, Fatal) then
      Exit(LPayload);
    if Fatal then
      Exit('');
    C.Buf := Copy(C.Buf, C.Pos, Length(C.Buf) - C.Pos + 1);
    C.Pos := 1;
    Rem := Length(C.Buf);
    SetLength(C.Buf, Rem + 4096);
    try
      N := C.Conn.Read(C.Buf[Length(C.Buf) - 4096 + 1], 4096);
    except
      on E: Exception do
        Exit('');
    end;
    if N = 0 then
      Exit('');
    SetLength(C.Buf, Rem + N);
  until False;
end;

procedure PeerSendAsync(var C: TPeerConn; const AJson: string);
var
  F: string;
begin
  F := FramePayload(AJson);
  C.Conn.Write(F[1], Length(F));
end;

function PeerRpc(var C: TPeerConn; const AId: Integer;
  const AJson: string; ATimeoutMs: Integer = 30000): TJsonRpcDecodeResult;
var
  LPayload: string;
  LDeadline: QWord;
begin
  C.Conn.SetReadDeadline(TDeadline.After(TDuration.FromMilliseconds(ATimeoutMs)));
  PeerSendAsync(C, AJson);
  Result.Ok := False;
  { 有界往返： responding 侧 30s 内必回帧；超时即红，不无限阻塞。 }
  LDeadline := QWord(GetTickCount64) + QWord(ATimeoutMs);
  repeat
    LPayload := PeerRecvFrame(C);
    if LPayload = '' then
      Exit;
    Result := DecodeJsonRpcMessage(LPayload);
    if QWord(GetTickCount64) > LDeadline then
    begin
      Result.Ok := False;
      Exit;
    end;
  until Result.Ok and (Result.Msg.Kind in [rkResult, rkError]) and
    (Result.Msg.IdInt = AId);
end;

function PeerRpcAuth(var C: TPeerConn): TJsonRpcDecodeResult;
begin
  Result := PeerRpc(C, 0,
    '{"jsonrpc":"2.0","id":0,"method":"code888/auth","params":{"token":"' +
    PEER_TOKEN + '"}}');
end;

{ create 后 load 轮询（落轨异步可见性；20 × 0.5s 有界，超时返回末次）。
  成功回执须带请求 id（误连/错帧不认；回执 id 不符即「同 id 串话」视为失败）。 }
function PeerLoadUntilOk(var C: TPeerConn; const AId: Integer;
  const ASessId: string): TJsonRpcDecodeResult;
var
  I: Integer;
  Deadline, NowMs: QWord;
begin
  Result.Ok := False;
  Deadline := QWord(GetTickCount64) + 10000;
  for I := 1 to 20 do
  begin
    NowMs := QWord(GetTickCount64);
    if NowMs >= Deadline then Exit;
    Result := PeerRpc(C, AId,
      '{"jsonrpc":"2.0","id":' + IntToStr(AId) +
      ',"method":"code888/session/load","params":{"id":"' + ASessId + '"}}',
      Integer(Deadline - NowMs));
    if Result.Ok and (Result.Msg.Kind = rkResult) and
      (Result.Msg.IdInt = AId) and
      (Pos('"id":"' + ASessId + '"', Result.Msg.Result) > 0) then
      Exit
    else
      Result.Ok := False;
    TSleep.ForDuration(TDuration.FromMilliseconds(500));
  end;
end;

procedure PeerDrainTurn(var C: TPeerConn; const AId: Integer;
  const AWhat: string);
var
  LD: TJsonRpcDecodeResult;
  Skip: Integer;
  LPayload: string;
  LDeadline: QWord;
begin
  C.Conn.SetReadDeadline(TDeadline.After(TDuration.FromMilliseconds(60000)));
  LD.Ok := False;
  Skip := 0;
  { 有界排空：门排队在串行语义下 60s 内必到终态；超时即红，不无限阻塞。 }
  LDeadline := QWord(GetTickCount64) + 60000;
  repeat
    LPayload := PeerRecvFrame(C);
    if LPayload = '' then
      Break;
    LD := DecodeJsonRpcMessage(LPayload);
    Inc(Skip);
    if QWord(GetTickCount64) > LDeadline then
      Break;
  until (LPayload = '') or (Skip > 1024) or (LD.Ok and
    (LD.Msg.Kind in [rkResult, rkError]) and (LD.Msg.IdInt = AId));
  CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), AWhat + ' runs');
  CheckTrue(Pos('assistant', LD.Msg.Result) > 0, AWhat + ' has assistant');
end;

{ run-tagged 会话 id（防 stale：远端 home 在多次运行间复用时，
  固定 `gx-s1/s2/s3` 会撞上历史快照导致 counts 断言漂移）。tag 取
  pid × tick 混合（同毫秒连跑亦不撞；冲突窗口小时同 tag 重跑仍为红——
  此时门测如实红而非 Skip，属有效信号）。
  置于 peer matrix 之前：两门测共用同源 tag（gated-2 在后声明故不可前用）。 }
function GatedRunTag: string;
begin
  Result := IntToStr(GetProcessID) + 'x' +
    IntToStr(QWord(GetTickCount64) mod 1000000);
end;

procedure TestPeerMatrixLanFourBehaviors;
var
  L: ITcpListener;
  Cfg: PPeerCfg;
  Ctl: IThreadPool;
  CA, CB, CC: TPeerConn;
  FloodPeers: array of TPeerConn;
  LD: TJsonRpcDecodeResult;
  Home, DialHost: string;
  Port: UInt16;
  SlowP: TFakeProvider;
  N, ExpectRun, ExpectShed, K: Integer;
  Base: TTurnStats;
  S: TTurnStats;
  DoneN, ShedN: Int64;
  Drained: Boolean;
  LTag, LPS1, LPS2, LPS3, LPFx: string;
  LDeadline: QWord;
  CleanupServer: TAgentServer;
  CleanupResponse: TJsonRpcMessage;
  CleanupHas, CleanupStop, CleanupDeferred: Boolean;
begin
  { 本轮唯一会话 id（远端 home 在多次运行间复用，固定 id 撞历史快照；
    与 gated-2 同源，见 GatedRunTag）。 }
  LTag := GatedRunTag;
  LPS1 := 'gx-peer-s1-r' + LTag;
  LPS2 := 'gx-peer-s2-r' + LTag;
  LPS3 := 'gx-peer-s3-r' + LTag;
  LPFx := 'gx-peer-f' + LTag + '-';
  Home := '/tmp/code888-peer-' + IntToStr(GetTickCount64);
  L := TcpListen('0.0.0.0', 0);
  Port := L.LocalAddr.Port;
  DialHost := LanDialHost('0.0.0.0');
  CheckEqual('127.0.0.1', DialHost, 'peer dial host from single source');
  New(Cfg);
  Cfg^.Listener := L;
  Cfg^.Home := Home;
  Ctl := CreateThreadPool(1);
  Ctl.SubmitDirect(Cfg, @ServePeerTask);
  SlowP := TFakeProvider.Create('peer-slow');
  SlowP.SetDelayMs(200);
  RegisterProvider('fake', SlowP);
  try
    PeerOpen(CA, DialHost, Port);
    PeerOpen(CB, DialHost, Port);
    LD := PeerRpcAuth(CA);
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'peer A auth opens');
    LD := PeerRpcAuth(CB);
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'peer B auth opens');
    { S1：双连接同会话 4 turn 串行累积 messages=8。 }
    LD := PeerRpc(CA, 10,
      '{"jsonrpc":"2.0","id":10,"method":"code888/session/create","params":{"id":"' +
      LPS1 + '","root":"/tmp"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'peer S1 create');
    CheckTrue(Pos('"id":"' + LPS1 + '"', LD.Msg.Result) > 0, 'peer S1 create echoes id');
    LD := PeerLoadUntilOk(CB, 11, LPS1);
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'peer S1 B loads same session');
    CheckTrue(Pos('"id":"' + LPS1 + '"', LD.Msg.Result) > 0, 'peer S1 load echoes id');
    { S1：双连接同会话 4 turn 串行收发累积 messages=8（发送/接收穿插
      异步事件帧，逐条 id 匹配收齐；收不齐即红，不把半会话当证据。
      与 gated-2 同构：同会话门下突发 4 turn 会丢第 4 个终态，须串行）。 }
    PeerSendAsync(CA,
      '{"jsonrpc":"2.0","id":21,"method":"code888/turn/run","params":{"sessionId":"' +
      LPS1 + '","text":"qa-1"}}');
    PeerDrainTurn(CA, 21, 'peer S1 A turn 21');
    PeerSendAsync(CA,
      '{"jsonrpc":"2.0","id":22,"method":"code888/turn/run","params":{"sessionId":"' +
      LPS1 + '","text":"qa-2"}}');
    PeerDrainTurn(CA, 22, 'peer S1 A turn 22');
    PeerSendAsync(CB,
      '{"jsonrpc":"2.0","id":23,"method":"code888/turn/run","params":{"sessionId":"' +
      LPS1 + '","text":"qb-1"}}');
    PeerDrainTurn(CB, 23, 'peer S1 B turn 23');
    PeerSendAsync(CA,
      '{"jsonrpc":"2.0","id":24,"method":"code888/turn/run","params":{"sessionId":"' +
      LPS1 + '","text":"qa-3"}}');
    PeerDrainTurn(CA, 24, 'peer S1 A turn 24');
    LD := PeerRpc(CA, 25,
      '{"jsonrpc":"2.0","id":25,"method":"code888/state/get","params":{"sessionId":"' +
      LPS1 + '"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'peer S1 snapshot ok');
    CheckTrue(Pos('"messages":8', LD.Msg.Result) > 0, 'peer S1 four turns accumulate eight messages');
    { S2：双连接审批竞态先到为准，后到明确码。 }
    LD := PeerRpc(CA, 30,
      '{"jsonrpc":"2.0","id":30,"method":"code888/session/create","params":{"id":"' +
      LPS2 + '","root":"/tmp"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'peer S2 create');
    LD := PeerLoadUntilOk(CB, 31, LPS2);
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'peer S2 B loads same session');
    LD := PeerRpc(CA, 33,
      '{"jsonrpc":"2.0","id":33,"method":"code888/approval/decide","params":{"sessionId":"' +
      LPS2 + '","key":"gx-peer:exec-r' + LTag + '","approved":true}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'peer S2 first decides');
    CheckTrue(Pos('"first":true', LD.Msg.Result) > 0, 'peer S2 first flag carried');
    LD := PeerRpc(CB, 34,
      '{"jsonrpc":"2.0","id":34,"method":"code888/approval/decide","params":{"sessionId":"' +
      LPS2 + '","key":"gx-peer:exec-r' + LTag + '","approved":false}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkError), 'peer S2 second explicit error');
    CheckEqual(JSONRPC_INVALID_PARAMS, LD.Msg.Error.Code, 'peer S2 second code -32602');
    CheckTrue(Pos('"code":"' + code888.server.approval.kApprovalSupersededCode + '"', LD.Msg.Error.Data) > 0,
      'peer S2 second superseded single-source');
    { S3：真断开重连幂等快照零重放。 }
    LD := PeerRpc(CA, 40,
      '{"jsonrpc":"2.0","id":40,"method":"code888/session/create","params":{"id":"' +
      LPS3 + '","root":"/tmp"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'peer S3 create');
    PeerSendAsync(CA,
      '{"jsonrpc":"2.0","id":41,"method":"code888/turn/run","params":{"sessionId":"' +
      LPS3 + '","text":"once"}}');
    PeerDrainTurn(CA, 41, 'peer S3 first turn');
    PeerClose(CA);
    PeerOpen(CC, DialHost, Port);
    LD := PeerRpcAuth(CC);
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'peer S3 reconnect auth opens');
    LD := PeerRpc(CC, 42,
      '{"jsonrpc":"2.0","id":42,"method":"code888/session/create","params":{"id":"' +
      LPS3 + '","root":"/tmp"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'peer S3 reconnect create idempotent');
    LD := PeerRpc(CC, 43,
      '{"jsonrpc":"2.0","id":43,"method":"code888/state/get","params":{"sessionId":"' +
      LPS3 + '"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'peer S3 snapshot ok');
    CheckTrue(Pos('"messages":2', LD.Msg.Result) > 0, 'peer S3 zero replay');
    PeerClose(CC);
    PeerClose(CB);
    { S4：同端点洪泛具名 shed（N = 准入 + 24，帽跟实现走不手写数字）。 }
    ExpectRun := DefaultSchedLimits.TurnCaps.MaxRunning +
      DefaultSchedLimits.TurnCaps.MaxQueued;
    N := ExpectRun + 24;
    ExpectShed := 24;
    SetLength(FloodPeers, N);
    for K := 1 to N do
    begin
      PeerOpen(FloodPeers[K - 1], DialHost, Port);
      LD := PeerRpcAuth(FloodPeers[K - 1]);
      CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'peer S4 auth opens');
      LD := PeerRpc(FloodPeers[K - 1], 1000 + K,
        '{"jsonrpc":"2.0","id":' + IntToStr(1000 + K) +
        ',"method":"code888/session/create","params":{"id":"' + LPFx +
        IntToStr(K) + '","root":"/tmp"}}');
      CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'peer S4 session created');
    end;
    { Provisioning performs disk I/O and is not the offered turn load. Capture
      the baseline after setup, then burst on ready connections without reads. }
    Base := TurnStats;
    for K := 1 to N do
      PeerSendAsync(FloodPeers[K - 1],
        '{"jsonrpc":"2.0","id":' + IntToStr(2000 + K) +
        ',"method":"code888/turn/run","params":{"sessionId":"' + LPFx +
         IntToStr(K) + '","text":"hi"}}');
    { 回收全部终态：N 条 turn 经状态机计数收敛（ShedTurn 在发送侧同步
      记数、Completed 在执行侧记数，两者皆 GStatsMu 守护单调；60s 预算
      按 slow-fake 200ms×N/8worker 的 ~3s 常态留 20 倍余量，超时即红）。 }
    DoneN := 0;
    ShedN := 0;
    K := 0;
    LDeadline := QWord(GetTickCount64) + 60000;
    repeat
      S := TurnStats;
      if (S.Completed - Base.Completed) + (S.ShedTurn - Base.ShedTurn) >= N then
        Break;
      if (K > 3000) or (QWord(GetTickCount64) > LDeadline) then
        Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
      Inc(K);
    until False;
    CheckTrue((S.Completed - Base.Completed) + (S.ShedTurn - Base.ShedTurn) >= N,
      'peer S4 all flood turns terminal');
    S := TurnStats;
    DoneN := S.Completed - Base.Completed;
    ShedN := S.ShedTurn - Base.ShedTurn;
    CheckTrue((ShedN >= 1) and (ShedN <= ExpectShed),
      'peer S4 shed bounded and nonzero (shed=' + IntToStr(ShedN) +
      ' in 1..' + IntToStr(ExpectShed) + ')');
    CheckEqual(Int64(N), DoneN + ShedN, 'peer S4 counters account for all turns');
    { 具名 shed 断言：ShedTurn 增量即 shed 发射计数（发射点与 data.source
      单源见 `RelayShedData`，`test_daemon` C10 在同发射点逐帧钉住
      `"source":"local-d37"` 白名单；此处不断言第二份逐字节字面量）。 }
    PeerOpen(CA, DialHost, Port);
    LD := PeerRpcAuth(CA);
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'peer S4 shutdown auth opens');
    { 关停帧走同步 RoundTrip（fire-and-close 下帧可能随 FIN 同批到达被摘除
      路丢弃，导致 accept 循环收不到 shutdown 而 WaitAllTimeout 永久挂起；
      同步等待回执即确认帧已进分发，30s 有界超时即红）。 }
    LD := PeerRpc(CA, 99,
      '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'peer S4 shutdown acked');
    PeerClose(CA);
    Drained := Ctl.WaitAllTimeout(10000000000);
    CheckTrue(Drained, 'peer segment loop drained');
    Ctl := nil;
  finally
    for K := 0 to High(FloodPeers) do PeerClose(FloodPeers[K]);
    PeerClose(CA);
    PeerClose(CB);
    PeerClose(CC);
    if Ctl <> nil then
    begin
      { A failing assertion must not finalize a pool still running Accept.
        Use the existing internal control dispatcher, without a second socket
        round trip through the connection currently under investigation. }
      CleanupServer := TAgentServer.Create(Home);
      try
        CleanupHas := False;
        CleanupStop := False;
        CleanupDeferred := False;
        AgentHandlerDaemon(MakeJsonRpcRequest('peer-cleanup',
          'code888/control/shutdown', '{}'), CleanupResponse, CleanupHas,
          CleanupStop, CleanupDeferred, CleanupServer);
      finally CleanupServer.Free; end;
      if not Ctl.WaitAllTimeout(10000000000) then
      begin
        WriteLn('FAIL: peer daemon did not stop within cleanup bound');
        Halt(1);
      end;
      Ctl := nil;
    end;
    L.Close;
    EnsureFakeRegistered('fake-reply');
  end;
end;

{ ② tcp 跨物理主机：CODE888_TEST_CROSS_HOST 为 `tcp://host:port` 直拨端点
  （缺席 Skip；单机 NIC 绑定不等价跨主机）。
  M14-L5-② DEFERRED 重入中（2026-10-08 现行单源见 docs/remediation.md X 章）：
  第二主机在场即双连接 S1/S2 + 真断开重连 S3 绿（4 turn 串行 messages=8 /
  审批竞态 `-32602 approval-superseded` / 断开重连幂等零重放），S4 由
  e2e/cross_host_flood.py 同端点覆盖（具名 shed `data.source=local-d37`）；
  缺席即 Skip，单机 NIC 绿不等价跨主机；DONE 须以落盘 cross-host.log 为准。 }
procedure TestReentryCrossHostTcp;
var
  LUrl, LHost: string;
  LPort: Integer;
  LConn, LBConn: ITcpStream;
  LBuf, LFrame, LPayload: string;
  LPos: Integer;
  LBBuf: string;
  LBPos: Integer;
  LD: TJsonRpcDecodeResult;
  LAuthPayload: string;
  LTag, LS1, LS2, LS3: string;
  LKey: string;

  function RecvOneFrame: string;
  var
    N: LongInt;
    Rem: Integer;
    Fatal: Boolean;
  begin
    Result := '';
    repeat
      if TryReadFrame(LBuf, LPos, LPayload, Fatal) then
        Exit(LPayload);
      if Fatal then
        Exit('');
      LBuf := Copy(LBuf, LPos, Length(LBuf) - LPos + 1);
      LPos := 1;
      Rem := Length(LBuf);
      SetLength(LBuf, Rem + 4096);
      try
        N := LConn.Read(LBuf[Length(LBuf) - 4096 + 1], 4096);
      except
        on E: Exception do
          Exit('');
      end;
      if N = 0 then
        Exit('');
      SetLength(LBuf, Rem + N);
    until False;
  end;

  function RpcRoundTrip(const AId: Integer; const AJson: string): TJsonRpcDecodeResult;
  begin
    LFrame := FramePayload(AJson);
    LConn.Write(LFrame[1], Length(LFrame));
    Result.Ok := False;
    repeat
      LPayload := RecvOneFrame;
      if LPayload = '' then
        Exit;
      Result := DecodeJsonRpcMessage(LPayload);
    until Result.Ok and (Result.Msg.Kind in [rkResult, rkError]) and
      (Result.Msg.IdInt = AId);
  end;

  procedure SendAsync(const AJson: string);
  var
    F: string;
  begin
    F := FramePayload(AJson);
    LConn.Write(F[1], Length(F));
  end;

  procedure SendAsyncB(const AJson: string);
  var
    F: string;
  begin
    F := FramePayload(AJson);
    LBConn.Write(F[1], Length(F));
  end;

  function RecvOneFrameB: string;
  var
    N: LongInt;
    Rem: Integer;
    Fatal: Boolean;
  begin
    Result := '';
    repeat
      if TryReadFrame(LBBuf, LBPos, LPayload, Fatal) then
        Exit(LPayload);
      if Fatal then
        Exit('');
      LBBuf := Copy(LBBuf, LBPos, Length(LBBuf) - LBPos + 1);
      LBPos := 1;
      Rem := Length(LBBuf);
      SetLength(LBBuf, Rem + 4096);
      try
        N := LBConn.Read(LBBuf[Length(LBBuf) - 4096 + 1], 4096);
      except
        on E: Exception do
          Exit('');
      end;
      if N = 0 then
        Exit('');
      SetLength(LBBuf, Rem + N);
    until False;
  end;

  function RpcRoundTripB(const AId: Integer; const AJson: string): TJsonRpcDecodeResult;
  begin
    LFrame := FramePayload(AJson);
    LBConn.Write(LFrame[1], Length(LFrame));
    Result.Ok := False;
    repeat
      LPayload := RecvOneFrameB;
      if LPayload = '' then
        Exit;
      Result := DecodeJsonRpcMessage(LPayload);
    until Result.Ok and (Result.Msg.Kind in [rkResult, rkError]) and
      (Result.Msg.IdInt = AId);
  end;

  function RpcRoundTripBAuth: TJsonRpcDecodeResult;
  begin
    Result := RpcRoundTripB(0,
      '{"jsonrpc":"2.0","id":0,"method":"code888/auth","params":{"token":"' +
      LAuthPayload + '"}}');
  end;

  procedure DrainTurn(const AId: Integer; const AWhat: string);
  var
    Skip: Integer;
    LDeadline: QWord;
  begin
    LD.Ok := False;
    Skip := 0;
    { 有界排空：门排队在串行语义下 60s 内必到终态；超时即红，不无限阻塞。 }
    LDeadline := QWord(GetTickCount64) + 60000;
    repeat
      LPayload := RecvOneFrame;
      if LPayload = '' then
        Break;
      LD := DecodeJsonRpcMessage(LPayload);
      Inc(Skip);
      if QWord(GetTickCount64) > LDeadline then
        Break;
    until (LPayload = '') or (Skip > 1024) or (LD.Ok and
      (LD.Msg.Kind in [rkResult, rkError]) and (LD.Msg.IdInt = AId));
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult) and (LD.Msg.IdInt = AId),
      AWhat + ' runs');
    CheckTrue(Pos('assistant', LD.Msg.Result) > 0, AWhat + ' has assistant');
  end;

  procedure DrainTurnB(const AId: Integer; const AWhat: string);
  var
    Skip: Integer;
    LDeadline: QWord;
  begin
    LD.Ok := False;
    Skip := 0;
    LDeadline := QWord(GetTickCount64) + 60000;
    repeat
      LPayload := RecvOneFrameB;
      if LPayload = '' then
        Break;
      LD := DecodeJsonRpcMessage(LPayload);
      Inc(Skip);
      if QWord(GetTickCount64) > LDeadline then
        Break;
    until (LPayload = '') or (Skip > 1024) or (LD.Ok and
      (LD.Msg.Kind in [rkResult, rkError]) and (LD.Msg.IdInt = AId));
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult) and (LD.Msg.IdInt = AId),
      AWhat + ' runs');
    CheckTrue(Pos('assistant', LD.Msg.Result) > 0, AWhat + ' has assistant');
  end;

begin
  LUrl := Trim(GetEnv('CODE888_TEST_CROSS_HOST'));
  if LUrl = '' then
    Skip('no CODE888_TEST_CROSS_HOST: second physical host absent (DEFERRED 2)');
  if not CrossHostTcpEndpoint(LUrl, LHost, LPort) then
    Skip('CODE888_TEST_CROSS_HOST not tcp://host:port (want tcp://<host>:<port>)');
  try
    LConn := TcpConnect(LHost, UInt16(LPort));
  except
    on E: TObject do
      Skip('cross-host endpoint unreachable (DEFERRED 2 re-entry pending)');
  end;
  LBConn := nil;
  try
    CheckTrue(LConn <> nil, 'cross-host tcp dial opens');
    LBuf := '';
    LPos := 1;
    { 对端 token 经 CODE888_TEST_CROSS_HOST_TOKEN 注入（与 server.auth 同值；
      缺席即 Skip，不猜 token、不降鉴权门）。 }
    LAuthPayload := Trim(GetEnv('CODE888_TEST_CROSS_HOST_TOKEN'));
    if LAuthPayload = '' then
      Skip('no CODE888_TEST_CROSS_HOST_TOKEN: peer token absent (DEFERRED 2)');
    { 本轮唯一会话 id（远端 home 在多次运行间复用，固定 id 撞历史快照）。 }
    LTag := GatedRunTag;
    LS1 := 'gx-s1-r' + LTag;
    LS2 := 'gx-s2-r' + LTag;
    LS3 := 'gx-s3-r' + LTag;
    LKey := 'gx:exec-r' + LTag;
    LD := RpcRoundTrip(0,
      '{"jsonrpc":"2.0","id":0,"method":"code888/auth","params":{"token":"' +
      LAuthPayload + '"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'cross-host auth opens');
    { S1：双端同会话 4 turn 串行累积 messages=8。 }
    LD := RpcRoundTrip(10,
      '{"jsonrpc":"2.0","id":10,"method":"code888/session/create","params":{"id":"' +
      LS1 + '","root":"/tmp"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'cross-host S1 create');
    { create 回执须 echo 本轮 id（错帧/串话即红，不拿 stale 快照充数）。 }
    CheckTrue(Pos('"id":"' + LS1 + '"', LD.Msg.Result) > 0,
      'cross-host S1 create echoes run id');
    LD := RpcRoundTrip(11,
      '{"jsonrpc":"2.0","id":11,"method":"code888/session/load","params":{"id":"' +
      LS1 + '"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'cross-host S1 load same session');
    CheckTrue(Pos('"id":"' + LS1 + '"', LD.Msg.Result) > 0,
      'cross-host S1 load echoes run id');
    try
      LBConn := TcpConnect(LHost, UInt16(LPort));
    except
      on E: TObject do
        Skip('cross-host second connection unreachable (DEFERRED 2 re-entry pending)');
    end;
    LBBuf := '';
    LBPos := 1;
    LD := RpcRoundTripBAuth;
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'cross-host S1 B auth opens');
    LD := RpcRoundTripB(11,
      '{"jsonrpc":"2.0","id":11,"method":"code888/session/load","params":{"id":"' +
      LS1 + '"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'cross-host S1 B loads same session');
    CheckTrue(Pos('"id":"' + LS1 + '"', LD.Msg.Result) > 0, 'cross-host S1 B load echoes run id');
    { S1：双端同会话 4 turn 串行累积 messages=8（发送/接收穿插异步事件帧，
      逐条 id 匹配收齐；收不齐即红，不把半会话当证据）。 }
    SendAsync(
      '{"jsonrpc":"2.0","id":21,"method":"code888/turn/run","params":{"sessionId":"' +
      LS1 + '","text":"qa-1"}}');
    DrainTurn(21, 'cross-host S1 A turn 21');
    SendAsync(
      '{"jsonrpc":"2.0","id":22,"method":"code888/turn/run","params":{"sessionId":"' +
      LS1 + '","text":"qa-2"}}');
    DrainTurn(22, 'cross-host S1 A turn 22');
    SendAsyncB(
      '{"jsonrpc":"2.0","id":23,"method":"code888/turn/run","params":{"sessionId":"' +
      LS1 + '","text":"qb-1"}}');
    DrainTurnB(23, 'cross-host S1 B turn 23');
    SendAsync(
      '{"jsonrpc":"2.0","id":24,"method":"code888/turn/run","params":{"sessionId":"' +
      LS1 + '","text":"qa-3"}}');
    DrainTurn(24, 'cross-host S1 A turn 24');
    LD := RpcRoundTrip(25,
      '{"jsonrpc":"2.0","id":25,"method":"code888/state/get","params":{"sessionId":"' +
      LS1 + '"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'cross-host S1 snapshot ok');
    CheckTrue(Pos('"messages":8', LD.Msg.Result) > 0, 'cross-host S1 four turns accumulate eight messages');
    { S2：审批竞态先到为准，后到明确码。 }
    LD := RpcRoundTrip(30,
      '{"jsonrpc":"2.0","id":30,"method":"code888/session/create","params":{"id":"' +
      LS2 + '","root":"/tmp"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'cross-host S2 create');
    LD := RpcRoundTrip(31,
      '{"jsonrpc":"2.0","id":31,"method":"code888/session/load","params":{"id":"' +
      LS2 + '"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'cross-host S2 load');
    LD := RpcRoundTripB(31,
      '{"jsonrpc":"2.0","id":31,"method":"code888/session/load","params":{"id":"' +
      LS2 + '"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'cross-host S2 B loads same session');
    CheckTrue(Pos('"id":"' + LS2 + '"', LD.Msg.Result) > 0, 'cross-host S2 B load echoes run id');
    LD := RpcRoundTrip(33,
      '{"jsonrpc":"2.0","id":33,"method":"code888/approval/decide","params":{"sessionId":"' +
      LS2 + '","key":"' + LKey + '","approved":true}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'cross-host S2 first decides');
    LD := RpcRoundTripB(34,
      '{"jsonrpc":"2.0","id":34,"method":"code888/approval/decide","params":{"sessionId":"' +
      LS2 + '","key":"' + LKey + '","approved":false}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkError), 'cross-host S2 second explicit error');
    CheckEqual(JSONRPC_INVALID_PARAMS, LD.Msg.Error.Code, 'cross-host S2 second code -32602');
    CheckTrue(Pos('"code":"' + code888.server.approval.kApprovalSupersededCode + '"', LD.Msg.Error.Data) > 0,
      'cross-host S2 second superseded single-source');
    { S3：断开重连幂等快照零重放（回环之外第二身份上重放昨日真机证据链）。 }
    LD := RpcRoundTrip(40,
      '{"jsonrpc":"2.0","id":40,"method":"code888/session/create","params":{"id":"' +
      LS3 + '","root":"/tmp"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'cross-host S3 create');
    CheckTrue(Pos('"id":"' + LS3 + '"', LD.Msg.Result) > 0,
      'cross-host S3 create echoes run id');
    LD := RpcRoundTrip(41,
      '{"jsonrpc":"2.0","id":41,"method":"code888/turn/run","params":{"sessionId":"' +
      LS3 + '","text":"once"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'cross-host S3 turn ok');
    try
      LConn.Close;
    except
      on E: TObject do
        ;
    end;
    LConn := nil;
    try
      LConn := TcpConnect(LHost, UInt16(LPort));
    except
      on E: TObject do
        Skip('cross-host reconnect unreachable (DEFERRED 2 re-entry pending)');
    end;
    LBuf := '';
    LPos := 1;
    LD := RpcRoundTrip(0,
      '{"jsonrpc":"2.0","id":0,"method":"code888/auth","params":{"token":"' +
      LAuthPayload + '"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'cross-host S3 reconnect auth opens');
    LD := RpcRoundTrip(42,
      '{"jsonrpc":"2.0","id":42,"method":"code888/session/create","params":{"id":"' +
      LS3 + '","root":"/tmp"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'cross-host S3 reconnect idempotent');
    CheckTrue(Pos('"id":"' + LS3 + '"', LD.Msg.Result) > 0,
      'cross-host S3 reconnect echoes run id');
    LD := RpcRoundTrip(43,
      '{"jsonrpc":"2.0","id":43,"method":"code888/state/get","params":{"sessionId":"' +
      LS3 + '"}}');
    CheckTrue(LD.Ok and (LD.Msg.Kind = rkResult), 'cross-host S3 snapshot ok');
    CheckTrue(Pos('"messages":2', LD.Msg.Result) > 0, 'cross-host S3 zero replay');
    { S4 由洪泛 harness 在同端点上覆盖（e2e/cross_host_flood.py，TIER=160
      与 C10 同源；具名 shed `data.source=local-d37`；见本轮 cross-host.log；
      门测内只钉单连接可达，不重跑洪泛）。 }
  finally
    if LBConn <> nil then
    try
      LBConn.Close;
    except
      on E: TObject do
        ;
    end;
    if LConn <> nil then
    try
      LConn.Close;
    except
      on E: TObject do
        ;
    end;
  end;
end;

{ P0-2 出站移交：quic 真门面重入随出站同退役（门不可达；门面到达由
  codelink 侧重建。键隔离记数面保留——它断言 stats/audit 键行为，
  与门无关）。 }
procedure TestReentryQuicFacade;
begin
  if Trim(GetEnv('CODE888_TEST_QUIC_FACADE')) = '' then
    Skip('no CODE888_TEST_QUIC_FACADE: core QUIC facade absent (DEFERRED 3)');
  CheckEqual('quic', HubTransportEffective('quic'), 'quic resolves once facade lands');
  { L-TF③ toward-DoD：门面到达不影响 auto→wss 缺省路径（§9b 四场景 QUIC
    见证转验收列后继，见 §13.1③；门面清单指针见 bridge §4）。 }
  CheckEqual('wss', HubTransportEffective('auto'), 'auto still effects wss with facade');
  { V-T3 gated matrix (facade present only): effective-key accounting under
    the quic label stays isolated from wss keys. }
  RelayStatsReset;
  RelayAuditReset;
  try
    RelayStatsRecordHandshake('quic', 'tn-g3', 9);
    RelayStatsRecordIsReplay('quic', 'tn-g3');
    CheckEqual(Int64(1), RelayStatsSnapshot('quic', 'tn-g3').Handshakes, 'gated quic handshake isolated');
    CheckEqual(Int64(1), RelayStatsSnapshot('quic', 'tn-g3').IsReplayDeduped, 'gated quic isreplay isolated');
    CheckEqual(Int64(0), RelayStatsSnapshot('wss', 'tn-g3').Handshakes, 'gated wss key untouched');
    RelayAuditEmit(rakDedup, 'quic', 'tn-g3', 'gated dedup', QWord(7301));
    CheckTrue(RelayAuditHasKind(rakDedup, 'quic', 'tn-g3'), 'gated quic audit dedup');
  finally
    RelayStatsReset;
    RelayAuditReset;
  end;
end;

{ ④ 真重连时序（L5-④ F-T2 深化）：CODE888_TEST_CHAOS 为出站 URL，
  开关/Skip 不变；在场即三段：① 远端常驻记数/审计配对 → ② 受控重启
  up-down-up（Stop 有界 → 同配置重起 → 拨通过链路断言重拨通，全拒链路
  断言重连意图；Start 归零全局轮数，重起后按新零基断言） → ③ 本地真断线
  缝合（stitch：peer FIN 真 disconnect + cursor 续传抽查 + down 窗本地 turn
  抽查，键级事后断言防缝合空转）；缺席 Skip。 }
procedure TestReentryChaosReconnect;
var
  LUrl: string;
  LCfg: TRelayLinkConfig;
  A0, D0, A1, D1, A2, D2, A3, D3: Int64;
  LChaosT, LChaosN: string;
  LReconn0: Int64;
  LWait: Integer;
  LUp: Boolean;
  LSnap: TRelayTenantStats;
begin
  LUrl := Trim(GetEnv('CODE888_TEST_CHAOS'));
  if LUrl = '' then
    Skip('no CODE888_TEST_CHAOS: breakable hub link absent (DEFERRED 4)');
  LCfg := ResolveRelayOutboundWithEnv(LUrl, '', 'chaos-tenant', '', '', '');
  LCfg.Transport := 'wss';
  RelayLinkStats(A0, D0);
  LReconn0 := RelayAuditSharedCountByKind(rakReconnect);
  RelayLinkStart(LCfg);
  try
    TSleep.ForDuration(TDuration.FromMilliseconds(2000));
    RelayLinkStats(A1, D1);
    CheckTrue(RelayLinkRunning, 'chaos link stays resident');
    CheckTrue((A1 > A0) or (D1 > D0), 'chaos backoff counting advances');
    RelayLinkStatKey(LChaosT, LChaosN);
    CheckEqual('wss', LChaosT, 'chaos stat transport follows config');
    CheckEqual('chaos-tenant', LChaosN, 'chaos stat tenant follows config');
    CheckTrue(RelayAuditHasKind(rakReconnect, 'wss', 'chaos-tenant'),
      'chaos reconnect audited under link key');
    { 全时序配对（F-T2 六断言：在场链路首轮即分流语义——握手成功轮走
      完整退避，握手失败轮走重建窗；两者 attempts/reconnect 轴统一，
      统计键与审计键同 link 配置）。 }
    LSnap := RelayStatsSnapshot('wss', 'chaos-tenant');
    CheckTrue((LSnap.Reconnects >= 1) and
      (RelayAuditSharedCountByKind(rakReconnect) > LReconn0),
      'chaos reconnect counted and audited');
    { 传输事实配对：拨通轮（dials 增长）必有 connect 审计；零拨通轮
      （全拒）不断言 connect，只认 reconnect 意图（refused 同形）。 }
    LUp := D1 > D0;
    if LUp then
      CheckTrue(RelayAuditHasKind(rakConnect, 'wss', 'chaos-tenant'),
        'chaos connect audited when dialed');
    RelayLinkStats(A2, D2);
    CheckTrue((A2 >= A1) and (D2 >= D1), 'chaos counters monotonic');
    { ② 受控重启 up-down-up：Stop 有界 → 同配置重起（Start 归零轮数）。 }
    RelayLinkStop;
    CheckTrue(not RelayLinkRunning, 'chaos restart stops bounded');
    RelayLinkStart(LCfg);
    try
      LWait := 0;
      repeat
        RelayLinkStats(A3, D3);
        if (A3 > 0) or (D3 > 0) then
          Break;
        TSleep.ForDuration(TDuration.FromMilliseconds(50));
        Inc(LWait);
      until LWait > 100;
      CheckTrue(RelayLinkRunning, 'chaos running after restart');
      if LUp then
        CheckTrue(D3 > 0, 'chaos redials after restart when dialable')
      else
        CheckTrue(A3 > 0, 'chaos retries after restart when refused');
      { R-T4 stat-key consistency across restart: same transport/tenant key,
        switch/Skip unchanged, no new timing bound. }
      RelayLinkStatKey(LChaosT, LChaosN);
      CheckEqual('wss', LChaosT, 'chaos stat transport stable across restart');
      CheckEqual('chaos-tenant', LChaosN, 'chaos stat tenant stable across restart');
    finally
      RelayLinkStop;
    end;
    CheckTrue(not RelayLinkRunning, 'chaos bounded stop after restart');
  finally
    RelayLinkStop;
  end;
  CheckTrue(not RelayLinkRunning, 'chaos bounded stop');
  { ③ 本地真断线缝合抽查（确定性本地桩：peer FIN 真 disconnect + cursor
    续传抽查 + down 窗本地 turn 抽查，与远端常驻同 shipped 路径；
    本地重绑失败按 stitch 自身语义 Skip）。 }
  TestRelayLinkStitchTimingCursorLocal;
  { 键级事后断言：stitch 键重连记数 + 真 disconnect 审计 + connect 审计，
    任一缺席即缝合早退空转，本分支红（stitch 内部复位在先，本处只读
    stitch 键，不与其余键串扰）。 }
  LSnap := RelayStatsSnapshot('tcp', 'l5-stitch-tenant');
  CheckTrue(LSnap.Reconnects >= 1, 'chaos stitch reconnect counted');
  CheckTrue(RelayAuditHasKind(rakDisconnect, 'tcp', 'l5-stitch-tenant'),
    'chaos stitch true disconnect audited');
  CheckTrue(RelayAuditHasKind(rakConnect, 'tcp', 'l5-stitch-tenant'),
    'chaos stitch connect audited');
end;

type
  PScaleHammer = ^TScaleHammer;
  TScaleHammer = record
    Rounds: Integer;
    { M14-L5-⑤ T-E：本 worker 归属租户（偶 worker scale-a，奇 worker scale-b；
      双租户 contention 代替单键直锤）。 }
    Tenant: string;
  end;

{ M14-L5-⑤ T-E：审计混合配比形状注记（每 4 轮 route/dedup/shed = 2:1:1；
  256 环保真下残留构成非累计，见 TestReentryTenantScale 内断言）。
  （旧 ScaleAuditExpect 累计期望已随 ring 保真断言退役。） }

function ScaleHammerProc(AData: Pointer): Pointer; cdecl;
var
  LArgs: PScaleHammer;
  I: Integer;
begin
  Result := nil;
  LArgs := PScaleHammer(AData);
  try
    for I := 1 to LArgs^.Rounds do
    begin
      RelayStatsRecordHandshake('wss', LArgs^.Tenant, 3);
      RelayStatsRecordShed('wss', LArgs^.Tenant);
      RelayStatsRecordReconnect('wss', LArgs^.Tenant);
      { M14-L5-⑤ A-F5：分租户 isReplay contention（偶/奇 worker 各记归属租户；
        聚合总量由调用方另记，见下总量断言）。 }
      RelayStatsRecordIsReplay('local', LArgs^.Tenant);
      RelayStatsRecordIsReplay('local', '');
      case I mod 4 of
        0, 1:
          RelayAuditEmit(rakRoute, 'wss', LArgs^.Tenant, 'hammer', QWord(I));
        2:
          RelayAuditEmit(rakDedup, 'wss', LArgs^.Tenant, 'hammer', QWord(I));
        3:
          RelayAuditEmit(rakShed, 'wss', LArgs^.Tenant, 'hammer', QWord(I));
      end;
    end;
  finally
    Dispose(LArgs);
  end;
end;

{ ⑤ isReplay 租户级计数：CODE888_TEST_TENANT_SCALE 为每线程轮数（缺省 32），
  在场即 4 线程双租户 contention 锤 stats/audit（偶 scale-a / 奇 scale-b），
  断言总量精确 + 双键互不串扰 + 端到端 dedup 隔离；缺席 Skip。
  审计 ring 保真（M14-L5-⑤ T-E：环只留最近 min(累计,256) 条；满环时按 kind
  配比断言残留构成，溢出事件本身由 TestRelayOverflowSurfaced 覆盖）。
  M14-L5-⑤ T-E toward-DoD：计数层 contention + T-A 端到端 + 审计混合；
  真桶 2×128 + A 超限 B 100% + 租户级等式列后继（见 §13.1⑤）。
  M14-L5-⑤ G-G5 分层冻结：toward-DoD 以 4 线程计数器 contention +
  串行 e2e 隔离为证据；门 FIFO 串行故不建并发 Handle harness。 }
procedure TestReentryTenantScale;
var
  LEnv: string;
  LCode, LRounds, LThreads, I: Integer;
  LWorkers: array[0..3] of TPlatformThreadHandle;
  LArgs: PScaleHammer;
  LDummy: Pointer;
  SA, SB, SL: TRelayTenantStats;
  { M14-L5-⑤ A-F5：hammer 后分租户基线（e2e 增量断言用）。 }
  SLA0, SLB0: TRelayTenantStats;
  LT0Ms, LT1Ms: QWord;
  LHome, LWKey: string;
  LSess: TSession;
  LK: Integer;
  LGA, LGB: TSessionGateTable;
  LEA, LEB: TAgentServer;
  LResp: TJsonRpcMessage;
  LHas: Boolean;
  LStop: Boolean;
begin
  LEnv := Trim(GetEnv('CODE888_TEST_TENANT_SCALE'));
  if LEnv = '' then
    Skip('no CODE888_TEST_TENANT_SCALE: hub tenant buckets absent (DEFERRED 5)');
  LRounds := 32;
  Val(LEnv, LRounds, LCode);
  if (LCode <> 0) or (LRounds <= 0) or (LRounds > 500) then
    LRounds := 32;
  LThreads := 4;
  RelayStatsReset;
  RelayAuditReset;
  LT0Ms := QWord(GetTickCount64);
  for I := 0 to LThreads - 1 do
  begin
    New(LArgs);
    LArgs^.Rounds := LRounds;
    if (I mod 2) = 0 then
      LArgs^.Tenant := 'scale-a'
    else
      LArgs^.Tenant := 'scale-b';
    if platform_thread_create(LWorkers[I], @ScaleHammerProc, LArgs) <> 0 then
    begin
      Dispose(LArgs);
      LArgs := nil;
      CheckTrue(False, 'scale worker spawns');
    end
    else
      LArgs := nil;
  end;
  for I := 0 to LThreads - 1 do
    platform_thread_join(LWorkers[I], LDummy);
  LT1Ms := QWord(GetTickCount64);
  { M14-L5-⑤ A-F5（耗时只记录不卡门；R-T2 教训：时序断言不钉单点值）。 }
  WriteLn(StdErr, 'tenant-scale: threads=4 rounds=' + IntToStr(LRounds) +
    ' elapsed_ms=' + IntToStr(Int64(LT1Ms - LT0Ms)));
  SA := RelayStatsSnapshot('wss', 'scale-a');
  SB := RelayStatsSnapshot('wss', 'scale-b');
  SL := RelayStatsSnapshot('local', '');
  SLA0 := RelayStatsSnapshot('local', 'scale-a');
  SLB0 := RelayStatsSnapshot('local', 'scale-b');
  CheckEqual(Int64(2 * LRounds), SA.Handshakes, 'scale-a handshakes contention');
  CheckEqual(Int64(2 * LRounds), SA.ShedDropped, 'scale-a shed contention');
  CheckEqual(Int64(2 * LRounds), SA.Reconnects, 'scale-a reconnects contention');
  CheckEqual(Int64(2 * LRounds), SB.Handshakes, 'scale-b handshakes contention');
  CheckEqual(Int64(2 * LRounds), SB.ShedDropped, 'scale-b shed contention');
  CheckEqual(Int64(2 * LRounds), SB.Reconnects, 'scale-b reconnects contention');
  CheckEqual(Int64(LThreads * LRounds), SL.IsReplayDeduped, 'scale isReplay total');
  { M14-L5-⑤ A-F5：分租户 isReplay contention（各记归属租户；总量 = 聚合，
    分租户与聚合可加；总量精确不等同分租户 contention，见 focused-gate 口径）。 }
  CheckEqual(Int64(2 * LRounds), SLA0.IsReplayDeduped, 'scale-a isReplay contention');
  CheckEqual(Int64(2 * LRounds), SLB0.IsReplayDeduped, 'scale-b isReplay contention');
  CheckEqual(Int64(0), SL.Handshakes, 'local carries no handshakes');
  CheckEqual(Int64(0), SL.ShedDropped, 'local carries no shed');
  CheckEqual(Int64(0), RelayStatsSnapshot('wss', 'scale-c-missing').Handshakes,
    'absent tenant reads zero');
  { 审计 ring 保真：满环后只留最近 256 条（总量恒 min(累计,256)，非累计）；
    满环时按 kind 配比断言残留构成（route/dedup/shed 残留和 = min(累计,256)；
    溢出事件本身由 TestRelayOverflowSurfaced 以 DroppedOldest 覆盖）。 }
  if (Int64(LThreads) * Int64(LRounds)) <= Int64(kRelayAuditCap) then
  begin
    CheckEqual(Int64(LThreads * LRounds), RelayAuditSharedCount,
      'audit holds all below cap');
    CheckEqual(Int64(LThreads * LRounds),
      RelayAuditSharedCountByKind(rakRoute) +
      RelayAuditSharedCountByKind(rakDedup) +
      RelayAuditSharedCountByKind(rakShed), 'audit kinds sum below cap');
    { M14-L5-⑤ G-G9：审计租户隔离（每 worker 首轮 I=1 即 route，
      cap 下全留存故两租户各真；超 cap 尾部驱逐非确定故只在 cap 下断言，
      残留构成仍受 min(累计,256) 约束）。 }
    CheckTrue(RelayAuditHasKind(rakRoute, 'wss', 'scale-a'),
      'audit route isolated scale-a');
    CheckTrue(RelayAuditHasKind(rakRoute, 'wss', 'scale-b'),
      'audit route isolated scale-b');
  end
  else
  begin
    CheckEqual(Int64(kRelayAuditCap),
      Int64(RelayAuditSharedCount), 'audit ring holds cap');
    CheckEqual(Int64(kRelayAuditCap),
      RelayAuditSharedCountByKind(rakRoute) +
      RelayAuditSharedCountByKind(rakDedup) +
      RelayAuditSharedCountByKind(rakShed), 'ring kinds sum to cap');
  end;
  { T-A 端到端段：双租户同 cursor 各自 dedup（真 Handle 路径，非直锤 Record）。
    M14-L5-⑤ A-F5：hammer 已在同键记分租户 contention，故 e2e 前对两键取基线，
    断言增量为 1（总量精确 + 分租户可加同立）。 }
  LHome := GetTempDir + 'code888-scale-e2e-' + IntToStr(GetTickCount64);
  LSess := TSession.Create('scalesess', '/proj/a');
  LSess.EnablePersist(LHome, '');
  LSess.RecordMessage(MakeTextMessage('rm1', mrUser, 'first'), 'unit');
  LSess.RecordMessage(MakeTextMessage('rm2', mrAssistant, 'second'), 'unit');
  LSess.SaveMeta;
  LSess.Free;
  LWKey := EncodeWorkspaceKey('/proj/a');
  LK := SessionEventCursorFind(LHome, LWKey, 'scalesess', 'rm2');
  CheckTrue(LK > 0, 'scale e2e cursor row found');
  LGA := TSessionGateTable.Create;
  LGB := TSessionGateTable.Create;
  try
    LEA := TAgentServer.Create(LHome, nil, LGA, nil, '', nil);
    LEB := TAgentServer.Create(LHome, nil, LGB, nil, '', nil);
    try
      LEA.SetStatTenant('scale-a');
      LEB.SetStatTenant('scale-b');
      LEA.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('0',
          'code888/session/load', '{"id":"scalesess"}'))).Msg,
        LResp, LHas, LStop);
      LEB.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('0',
          'code888/session/load', '{"id":"scalesess"}'))).Msg,
        LResp, LHas, LStop);
      LEA.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('1',
          'code888/turn/run', '{"sessionId":"scalesess","text":"hi","replay":{"cursor":' +
          IntToStr(LK) + ',"isReplay":true}}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(Pos('"deduped":true', LResp.Result) > 0, 'scale-a e2e deduped');
      LEB.Handle(DecodeJsonRpcMessage(
        EncodeJsonRpcMessage(MakeJsonRpcRequest('1',
          'code888/turn/run', '{"sessionId":"scalesess","text":"hi","replay":{"cursor":' +
          IntToStr(LK) + ',"isReplay":true}}'))).Msg,
        LResp, LHas, LStop);
      CheckTrue(Pos('"deduped":true', LResp.Result) > 0, 'scale-b e2e deduped');
      SA := RelayStatsSnapshot('local', 'scale-a');
      SB := RelayStatsSnapshot('local', 'scale-b');
      CheckEqual(SLA0.IsReplayDeduped + 1, SA.IsReplayDeduped, 'scale-a e2e dedup isolated');
      CheckEqual(SLB0.IsReplayDeduped + 1, SB.IsReplayDeduped, 'scale-b e2e dedup isolated');
    finally
      LEA.Free;
      LEB.Free;
    end;
  finally
    LGA.Free;
    LGB.Free;
  end;
  RelayStatsReset;
  RelayAuditReset;
end;

{ M14-L5-⑤ T-E④：六环→四类纯映射前移默认门（DB 本体仍 gated6；
  issue/revoke 为 hub 侧签发面，无环来源）。 }
procedure TestRelayAuditHubMapping;
begin
  CheckEqual('access', RelayAuditHubCategory(rakConnect), 'connect maps access');
  CheckEqual('route', RelayAuditHubCategory(rakDedup), 'dedup maps route');
  CheckEqual('route', RelayAuditHubCategory(rakShed), 'shed maps route');
end;

{ H-T1：退避复位四象限（短连不复/健康复位/鉴权拒不复/握手成功不复；
  复位只在接受证明时，握手≠接受）。 }
procedure TestRelayBackoffShouldReset;
begin
  CheckTrue(not RelayBackoffShouldReset(60000, False), 'unaccepted never resets');
  CheckTrue(not RelayBackoffShouldReset(60000 - 1, False), 'short unhealthy never resets');
  CheckTrue(not RelayBackoffShouldReset(0, True), 'handshake-only never resets');
  CheckTrue(not RelayBackoffShouldReset(kRelayHealthyResetMs - 1, True), 'short session never resets');
  CheckTrue(RelayBackoffShouldReset(kRelayHealthyResetMs, True), 'healthy accepted resets');
  CheckTrue(RelayBackoffShouldReset(kRelayHealthyResetMs + 1, True), 'longer healthy resets');
end;

{ H-T2：存活驱逐转调四边（到期/窗内/空闲/回拨；公式复用 LivenessExpired）。 }
procedure TestRelayLivenessShouldReap;
begin
  CheckTrue(RelayLivenessShouldReap(0, 60000, 15), 'expired reaps');
  CheckTrue(not RelayLivenessShouldReap(59000, 60000, 15), 'in-window keeps');
  CheckTrue(RelayLivenessShouldReap(0, 60000, -1), 'bad beat clamps then reaps');
  CheckTrue(not RelayLivenessShouldReap(60000, 0, 15), 'clock skew never reaps');
end;

{ H-T3a：outbox 有界（满则 shed 不丢旧；空 id/超 64KiB 不记；FIFO +
  回补；深度）。 }
procedure TestRelayOutboxBounded;
var
  Q: TRelayOutbox;
  I: Integer;
  LId, LPayload: string;
  LBig: string;
begin
  SetLength(Q.Items, 0);
  Q.ShedRefused := 0;
  CheckTrue(not RelayOutboxEnqueue(Q, '', 'p'), 'empty id refused without count');
  CheckEqual(Int64(0), Q.ShedRefused, 'empty id leaves shed count');
  LBig := '';
  for I := 1 to kRelayForwardPayloadMaxBytes + 1 do
    LBig := LBig + 'x';
  CheckTrue(not RelayOutboxEnqueue(Q, 'big', LBig), 'cap+1 payload refused');
  CheckEqual(Int64(0), Q.ShedRefused, 'oversize leaves shed count');
  for I := 1 to kRelayOutboxCap do
    CheckTrue(RelayOutboxEnqueue(Q, 'f' + IntToStr(I), 'p' + IntToStr(I)), 'fills to cap');
  CheckEqual(kRelayOutboxCap, RelayOutboxDepth(Q), 'depth at cap');
  CheckTrue(not RelayOutboxEnqueue(Q, 'overflow', 'p'), 'cap+1 shed');
  CheckEqual(Int64(1), Q.ShedRefused, 'overflow counted once');
  CheckEqual('f1', Q.Items[0].FrameId, 'oldest kept, nothing dropped');
  CheckTrue(RelayOutboxDequeue(Q, LId, LPayload), 'dequeue drains');
  CheckEqual('f1', LId, 'fifo order');
  CheckEqual('p1', LPayload, 'payload carried');
  RelayOutboxPrependFront(Q, LId, LPayload);
  CheckTrue(RelayOutboxDequeue(Q, LId, LPayload), 'requeued drains first');
  CheckEqual('f1', LId, 'prepend restores front');
  for I := 2 to kRelayOutboxCap do
    CheckTrue(RelayOutboxDequeue(Q, LId, LPayload), 'drains to empty');
  CheckTrue(not RelayOutboxDequeue(Q, LId, LPayload), 'empty dequeue false');
end;

{ H-T3b：不可重放永不入队（门执行：turn/cancel/approval/create 未知一律拒；
  查询帧才放；超 64KiB 永拒）。门测只钉门，不建 socket。 }
procedure TestRelayOutboxForwardGate;
var
  Q: TRelayOutbox;
begin
  SetLength(Q.Items, 0);
  Q.ShedRefused := 0;
  CheckTrue(RelayForwardDecision(RelayTenantAllows('a', 'a'),
    RelayFrameReplayable('code888/control/ping'), 10), 'replayable small forwards');
  CheckTrue(not RelayForwardDecision(RelayTenantAllows('a', 'a'),
    RelayFrameReplayable('code888/turn/run'), 10), 'turn never forwards');
  CheckTrue(not RelayForwardDecision(RelayTenantAllows('a', 'a'),
    RelayFrameReplayable('code888/approval/decide'), 10), 'approval never forwards');
  CheckTrue(not RelayForwardDecision(RelayTenantAllows('a', 'a'),
    RelayFrameReplayable('code888/turn/cancel'), 10), 'cancel never forwards');
  CheckTrue(not RelayForwardDecision(RelayTenantAllows('a', 'a'),
    RelayFrameReplayable('code888/session/create'), 10), 'create never forwards');
  CheckTrue(not RelayForwardDecision(RelayTenantAllows('a', 'a'),
    RelayFrameReplayable('bogus/method'), 10), 'unknown never forwards');
  CheckTrue(not RelayForwardDecision(True, True,
    kRelayForwardPayloadMaxBytes + 1), 'cap+1 never forwards');
  CheckTrue(RelayOutboxDepth(Q) = 0, 'gate test leaves no queue residue');
  CheckEqual(RelayShedData(kRelayShedSourceTenant),
    '{"code":"' + code888.server.relay.kRelayShedCode +
    '","retryable":true,"source":"tenant-relay"}',
    'full outbox sheds named tenant-relay');
end;

{ H-T4：cursor 头单源 + 未 ack 窗（空不组头/修整；窗有界 32 超界 shed；
  ack 命中截断/未命中假）。 }
procedure TestRelayCursorWindow;
var
  W: TRelayUnackedWindow;
  I: Integer;
begin
  CheckEqual('', RelayCursorHeaderValue(''), 'empty cursor builds nothing');
  CheckEqual('', RelayCursorHeaderValue('   '), 'blank cursor builds nothing');
  CheckEqual('rm42', RelayCursorHeaderValue('  rm42  '), 'cursor trims');
  CheckEqual(kRelayCursorHeader, 'X-Code888-Cursor', 'header name pinned');
  SetLength(W.Ids, 0);
  W.ShedOldest := 0;
  CheckTrue(not RelayUnackedAck(W, 'rm1'), 'empty window ack misses');
  for I := 1 to kRelayUnackedCap do
  begin
    RelayUnackedSent(W, 'rm' + IntToStr(I));
  end;
  CheckEqual(kRelayUnackedCap, RelayUnackedDepth(W), 'window at cap');
  RelayUnackedSent(W, 'rm-overflow');
  CheckEqual(Int64(1), W.ShedOldest, 'overflow sheds oldest once');
  CheckEqual(kRelayUnackedCap, RelayUnackedDepth(W), 'window stays capped');
  CheckTrue(W.Ids[0] = 'rm2', 'oldest dropped, order kept');
  CheckTrue(RelayUnackedAck(W, 'rm2'), 'ack hits and truncates');
  CheckTrue(RelayUnackedDepth(W) < kRelayUnackedCap, 'ack shrinks window');
  CheckTrue(not RelayUnackedAck(W, 'rm-missing'), 'unknown ack misses');
end;

{ H-T5：首帧 verdict 三分（鉴权拒/关闭帧正常关/余下网络错；码值见 `kRelayAppAuthRejectedCode`）。 }
procedure TestRelayFirstVerdict;
begin
  CheckTrue(RelayFirstVerdictOf(code888.server.relay.kRelayAppAuthRejectedCode, False) = rfvAuthRejected, 'auth error classed single-source');
  CheckTrue(RelayFirstVerdictOf(code888.server.relay.kRelayAppAuthRejectedCode, True) = rfvAuthRejected, 'auth wins over close single-source');
  CheckTrue(RelayFirstVerdictOf(1000, True) = rfvCleanClose, 'close frame clean');
  CheckTrue(RelayFirstVerdictOf(0, False) = rfvNetworkError, 'plain failure network');
  CheckTrue(RelayFirstVerdictOf(JSONRPC_INTERNAL_ERROR, False) = rfvNetworkError, 'other code network');
end;

{ H-T3c：link 接线（复位消费 + outbox 满 shed 记数 + cursor 组头单源；
  默认关闭行为零变由既有 lifecycle 覆盖）。 }
procedure TestRelayLinkWiring;
var
  LCfg: TRelayLinkConfig;
  LT, LN, LId, LPay: string;
  LSnap: TRelayTenantStats;
begin
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
  while RelayLinkDrain(LId, LPay) do
    ;
  LCfg := ResolveRelayOutboundWithEnv('ws://127.0.0.1:9/ws', '', 'h-t3-tenant', '', '', '');
  LCfg.Transport := 'wss';
  RelayLinkSetCursor('rm7');
  CheckEqual('rm7', RelayCursorHeaderValue('rm7'), 'cursor header single source');
  CheckTrue(RelayLinkEnqueue('code888/control/ping', 'ping-1',
    '{"jsonrpc":"2.0"}', True), 'outbox accepts while open');
  CheckEqual(1, RelayLinkOutboxDepth, 'outbox depth visible');
  RelayLinkStart(LCfg);
  try
    RelayLinkStatKey(LT, LN);
    CheckEqual('wss', LT, 'stat key follows effective transport');
    CheckEqual('h-t3-tenant', LN, 'stat key follows tenant');
  finally
    RelayLinkStop;
  end;
  RelayStatsReset;
  RelayAuditReset;
  CheckTrue(RelayLinkEnqueue('code888/control/ping', 'x', '{}', True),
    'enqueue pure path without link');
  LSnap := RelayStatsSnapshot('wss', 'h-t3-tenant');
  CheckEqual(Int64(0), LSnap.ShedDropped, 'no shed on open enqueue');
  while RelayLinkDrain(LId, LPay) do
    ;
  CheckEqual(0, RelayLinkOutboxDepth, 'wiring leaves no residue');
end;

{ H-T3d：link 入队三门（turn/approval/cancel/create/未知/超限/租户拒一律
  False 零残留；满才 shed tenant-relay 记数审计）。 }
procedure TestRelayLinkEnqueueGate;
var
  I: Integer;
  LId, LPay, LT, LN: string;
  LSnap: TRelayTenantStats;
  LAud: Int64;
begin
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
  RelayLinkStatKey(LT, LN);
  while RelayLinkDrain(LId, LPay) do
    ;
  CheckTrue(not RelayLinkEnqueue('code888/turn/run', 't1', '{}', True), 'turn refused');
  CheckTrue(not RelayLinkEnqueue('code888/approval/decide', 'a1', '{}', True), 'approval refused');
  CheckTrue(not RelayLinkEnqueue('code888/turn/cancel', 'c1', '{}', True), 'cancel refused');
  CheckTrue(not RelayLinkEnqueue('code888/session/create', 's1', '{}', True), 'create refused');
  CheckTrue(not RelayLinkEnqueue('bogus/method', 'b1', '{}', True), 'unknown refused');
  CheckTrue(not RelayLinkEnqueue('code888/control/ping', 'big', StringOfChar('x', 65537), True), 'oversize refused');
  CheckTrue(not RelayLinkEnqueue('code888/control/ping', 'nt', '{}', False), 'tenant denied refused');
  CheckEqual(0, RelayLinkOutboxDepth, 'gate refuses leave zero residue');
  LSnap := RelayStatsSnapshot('wss', '');
  CheckEqual(Int64(0), LSnap.ShedDropped, 'gate refuses record no shed');
  for I := 1 to kRelayOutboxCap do
    CheckTrue(RelayLinkEnqueue('code888/control/ping', 'g' + IntToStr(I), '{}', True), 'fills');
  CheckTrue(not RelayLinkEnqueue('code888/control/ping', 'g-overflow', '{}', True), 'full sheds');
  RelayLinkStatKey(LT, LN);
  LSnap := RelayStatsSnapshot(LT, LN);
  CheckEqual(Int64(1), LSnap.ShedDropped, 'full shed counted');
  LAud := RelayAuditSharedCountByKind(rakShed);
  CheckEqual(1, LAud, 'full shed audited');
  CheckEqual(RelayShedData(kRelayShedSourceTenant),
    '{"code":"' + code888.server.relay.kRelayShedCode +
    '","retryable":true,"source":"tenant-relay"}',
    'shed names tenant-relay');
  while RelayLinkDrain(LId, LPay) do
    ;
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
end;

{ H-T3e：link 排空与 ack（Drain FIFO + 写成记窗 + ack 截断直驱；
  不真拨，驱动 shipped 共享态）。 }
procedure TestRelayLinkDrainAck;
var
  LId, LPay: string;
begin
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
  while RelayLinkDrain(LId, LPay) do
    ;
  CheckTrue(RelayLinkEnqueue('code888/control/ping', 'd1', 'p1', True), 'enqueue d1');
  CheckTrue(RelayLinkEnqueue('code888/state/get', 'd2', 'p2', True), 'enqueue d2');
  CheckTrue(RelayLinkDrain(LId, LPay), 'drain hits');
  CheckEqual('d1', LId, 'drain fifo');
  CheckEqual('p1', LPay, 'drain carries payload');
  RelayLinkNoteSent(LId);
  CheckTrue(RelayLinkDrain(LId, LPay), 'drain second');
  RelayLinkNoteSent(LId);
  CheckTrue(RelayLinkNoteAck('d1'), 'ack truncates to hit');
  CheckTrue(not RelayLinkNoteAck('d-missing'), 'unknown ack misses');
  RelayLinkRequeueFront('d0', 'p0');
  CheckTrue(RelayLinkDrain(LId, LPay), 'requeued drains first');
  CheckEqual('d0', LId, 'prepend restores front');
  while RelayLinkDrain(LId, LPay) do
    ;
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
end;

{ U-T1 响应 tap + 入站缝直驱（不真拨：响应准入无方法门；shipped
  RelayLinkDeliverInbound 以伪 TWebSocketFrame 直驱（文本/二进制/关闭 +
  缺席消费者/异常消费者）；缺席即旧保活；Stop 清槽；写半部空队零成本保持）。 }
function U1ConsumeFrame(const AFrameText: string): Boolean;
begin
  Result := Pos('jsonrpc', AFrameText) > 0;
end;
function U1ConsumeRaise(const AFrameText: string): Boolean;
begin
  Result := False;
  raise Exception.Create('u1 consumer boom');
end;
{ 伪帧构造（shipped 投递直驱用；载荷逐字节装配，不经服务端真拨）。 }
procedure U1MakeFrame(out AFrame: TWebSocketFrame;
  AOpcode: TWebSocketOpcode; const AText: string);
var
  LI: Integer;
begin
  AFrame.Fin := True;
  AFrame.Opcode := AOpcode;
  SetLength(AFrame.Payload, Length(AText));
  for LI := 1 to Length(AText) do
    AFrame.Payload[LI - 1] := Byte(AText[LI]);
end;
procedure TestRelayResponseTapInboundSeam;
var
  LId, LPay: string;
  LT, LN: string;
  LSnap: TRelayTenantStats;
  LFrame: TWebSocketFrame;
begin
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
  while RelayLinkDrain(LId, LPay) do
    ;
  CheckTrue(RelayLinkEnqueueResponse('r-turn-1', '{"jsonrpc":"2.0","id":"t1"}'),
    'response tap admits turn-shaped payload');
  CheckTrue(not RelayLinkEnqueueResponse('r-big', StringOfChar('x', 65537)),
    'response tap refuses oversize');
  CheckEqual(1, RelayLinkOutboxDepth, 'response tap enqueues one frame');
  { 缺席消费者：伪文本帧走 shipped 投递即 False（旧保活），队列不动。 }
  RelayLinkSetInboundFunc(nil);
  U1MakeFrame(LFrame, wsOpText, '{"jsonrpc":"2.0","id":"t1"}');
  CheckTrue(not RelayLinkDeliverInbound(LFrame), 'nil consumer keeps keepalive');
  CheckEqual(1, RelayLinkOutboxDepth, 'absent consumer leaves queue intact');
  { 在场消费者：文本/二进制帧经 shipped 投递交消费者，verdict 原样返回。 }
  RelayLinkSetInboundFunc(@U1ConsumeFrame);
  CheckTrue(RelayLinkDeliverInbound(LFrame), 'text frame reaches consumer');
  U1MakeFrame(LFrame, wsOpBinary, '{"jsonrpc":"2.0","id":"t1"}');
  CheckTrue(RelayLinkDeliverInbound(LFrame), 'binary frame reaches consumer');
  U1MakeFrame(LFrame, wsOpText, 'plain-noise');
  CheckTrue(not RelayLinkDeliverInbound(LFrame), 'consumer refusal propagates');
  { 关闭帧永不投递（传输面已处理），消费者在场亦然。 }
  U1MakeFrame(LFrame, wsOpClose, '{"jsonrpc":"2.0","id":"t1"}');
  CheckTrue(not RelayLinkDeliverInbound(LFrame), 'close frame never delivered');
  { 异常消费者：shipped 吞掉即 False，不抛穿门测。 }
  RelayLinkSetInboundFunc(@U1ConsumeRaise);
  U1MakeFrame(LFrame, wsOpText, '{"jsonrpc":"2.0","id":"t1"}');
  CheckTrue(not RelayLinkDeliverInbound(LFrame), 'raising consumer surfaces false');
  RelayLinkSetInboundFunc(nil);
  CheckTrue(RelayLinkDrain(LId, LPay), 'drain tap frame for payload check');
  CheckEqual('{"jsonrpc":"2.0","id":"t1"}', LPay, 'drained payload intact');
  RelayLinkStatKey(LT, LN);
  LSnap := RelayStatsSnapshot(LT, LN);
  CheckEqual(Int64(0), LSnap.ShedDropped, 'tap seam records no shed');
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
end;

{ U-T1 应用层 code 缝（鉴权拒记 route + 不复位，码值见 `kRelayAppAuthRejectedCode`；余下走传输三分；
  无帧消费者时 DialOnce 旧硬编码 0 行为保持）。 }
procedure TestRelayAppCodeVerdict;
begin
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
  RelayLinkNoteAppCode(code888.server.relay.kRelayAppAuthRejectedCode, False, False, 0);
  CheckTrue(RelayAuditSharedCountByKind(rakRoute) >= 1, 'auth refused routes');
  CheckTrue(not RelayLinkHealthyLatched, 'auth refused never latches healthy');
  RelayLinkNoteAppCode(0, True, False, 0);
  CheckTrue(RelayAuditSharedCountByKind(rakDisconnect) >= 1, 'close disconnects');
  RelayLinkNoteAppCode(0, False, False, 0);
  CheckTrue(RelayAuditSharedCountByKind(rakReconnect) >= 1, 'network reconnects');
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
end;

{ H-T2b：看守驱逐（零帧闲桩 + 心跳 override 1s → 到期先 Cancel 后 Abort
  拆环重拨，attempts 推进 + running 真；唤醒机制为 waitable token
  （Cancel 即醒，Abort 关 fd 唤不醒 parked poll）；重复重拨回归：
  退避轮次增长后退避睡眠（1→2→4→8s）超过 5s 看守切片，看守在睡眠窗内
  仍 Cancel 新 token，挂载时换新是唯一关口——D 需推进到 D0+4（四次 reap
  后重拨仍成功），睡眠窗毒化未修时 D 在 D0+3 即停滞（dial fail，
  无 connect，attempts 空转）；1s override 压缩周期（到期 4s），
  8s 睡眠窗必含看守切片，回归 90s 内收敛；Stop 复位缝）。
  闲桩：握手后只读（link 零数据帧；Ping/Pong 由 core 自动吞）。 }
procedure TestRelayLinkLivenessReap;
var
  LHolder: TL5TcpHolder;
  LArgs: PL5TcpServeArgs;
  LThread: TPlatformThreadHandle;
  LDummy: Pointer;
  LWait, LPort: Integer;
  LCfg: TRelayLinkConfig;
  A0, D0, A1, D1: Int64;
  LT0, LN0: string;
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
      CheckTrue(False, 'reap stub thread starts');
      LHolder.Free;
      Exit;
    end;
    LArgs := nil;
    LWait := 0;
    while (not LHolder.IServ.IsRunning) and (LWait < 200) do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(5));
      Inc(LWait);
    end;
    CheckTrue(LHolder.IServ.IsRunning, 'reap stub up');
    if not LHolder.IServ.IsRunning then
    begin
      LHolder.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      LHolder.Free;
      Exit;
    end;
    LPort := 0;
    try
      LPort := LHolder.IServ.LocalAddr.Port;
    except
      on E: TObject do
        ;
    end;
    CheckTrue(LPort <> 0, 'reap port bound');
    if LPort = 0 then
    begin
      LHolder.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      LHolder.Free;
      Exit;
    end;
    LCfg.HubUrl := 'ws://127.0.0.1:' + IntToStr(LPort) + '/ws';
    LCfg.Ticket := '';
    LCfg.Tenant := 'h-t2-reap';
    LCfg.Transport := 'tcp';
    RelayLinkSetHeartbeatSecForTest(1);
    RelayLinkStart(LCfg);
    RelayLinkStatKey(LT0, LN0);
    try
      LWait := 0;
      repeat
        RelayLinkStats(A0, D0);
        if D0 >= 1 then
          Break;
        TSleep.ForDuration(TDuration.FromMilliseconds(100));
        Inc(LWait);
      until LWait > 100;
      CheckTrue(D0 >= 1, 'reap: dialed while up');
      CheckTrue((LT0 = 'tcp') and (LN0 = 'h-t2-reap'), 'reap: stat key pinned');
      LWait := 0;
      repeat
        RelayLinkStats(A1, D1);
        if A1 > A0 then
          Break;
        TSleep.ForDuration(TDuration.FromMilliseconds(500));
        Inc(LWait);
      until LWait > 60;
      CheckTrue(A1 > A0, 'reap: attempts advance after deadline');
      CheckTrue(RelayLinkRunning, 'reap: stays running after reap');
      CheckTrue(RelayAuditSharedCountByKind(rakReconnect) >= 1, 'reap audited');
      LWait := 0;
      repeat
        RelayLinkStats(A1, D1);
        if D1 > D0 then
          Break;
        TSleep.ForDuration(TDuration.FromMilliseconds(500));
        Inc(LWait);
      until LWait > 60;
      CheckTrue(D1 > D0, 'reap: redialed after reap (stale token never blocks dial)');
      CheckTrue(RelayAuditSharedCountByKind(rakConnect) >= 2, 'reap: reconnected');
      { 重复重拨回归（H-T2 睡眠窗毒化）：退避睡眠超过 5s 看守切片后，
        看守在睡眠窗内仍 Cancel 新 token；D 需推进到 D0+4（四次 reap 后
        重拨仍成功），未修时 D 在 D0+3 停滞（dial fail，无 connect，
        attempts 空转）。周期约 5s 会话 + 退避，90s 预算覆盖四轮。 }
      LWait := 0;
      repeat
        RelayLinkStats(A1, D1);
        if D1 >= D0 + 4 then
          Break;
        TSleep.ForDuration(TDuration.FromMilliseconds(500));
        Inc(LWait);
      until LWait > 180;
      CheckTrue(D1 >= D0 + 4, 'reap: repeated redials succeed past 5s watch slice (sleep-window poison never blocks dial)');
      CheckTrue(RelayAuditSharedCountByKind(rakConnect) >= 5, 'reap: reconnected repeatedly');
    finally
      RelayLinkStop;
    end;
    CheckTrue(not RelayLinkRunning, 'reap: bounded stop');
    LHolder.IServ.Shutdown;
    platform_thread_join(LThread, LDummy);
    LHolder.Free;
  finally
    RelayLinkStop;
  end;
end;

{ H-T2d：生产算子心跳不被常量覆盖（无测试缝 + 配置 HeartbeatSec=2 →
  2s 节拍驱逐；旧缝函数无覆盖恒返 15s，看守与读循环双双走 15s，
  驱逐期限 beat×4=60s，本轮 12s 窗内无 reap；修后期限 2×4=8s，
  首个见闲超 8s 的 5s 看守切片（约 10s 刻）即拆环，必见 attempts
  推进 + rakReconnect；Stop 复位缝）。 }
procedure TestRelayLinkConfigHeartbeatHonored;
var
  LHolder: TL5TcpHolder;
  LArgs: PL5TcpServeArgs;
  LThread: TPlatformThreadHandle;
  LDummy: Pointer;
  LWait, LPort: Integer;
  LCfg: TRelayLinkConfig;
  A0, D0, A1, D1: Int64;
begin
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
  RelayLinkSetHeartbeatSecForTest(0);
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
      CheckTrue(False, 'cfgbeat stub thread starts');
      LHolder.Free;
      Exit;
    end;
    LArgs := nil;
    LWait := 0;
    while (not LHolder.IServ.IsRunning) and (LWait < 200) do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(5));
      Inc(LWait);
    end;
    CheckTrue(LHolder.IServ.IsRunning, 'cfgbeat stub up');
    if not LHolder.IServ.IsRunning then
    begin
      LHolder.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      LHolder.Free;
      Exit;
    end;
    LPort := 0;
    try
      LPort := LHolder.IServ.LocalAddr.Port;
    except
      on E: TObject do
        ;
    end;
    CheckTrue(LPort <> 0, 'cfgbeat port bound');
    if LPort = 0 then
    begin
      LHolder.IServ.Shutdown;
      platform_thread_join(LThread, LDummy);
      LHolder.Free;
      Exit;
    end;
    LCfg.HubUrl := 'ws://127.0.0.1:' + IntToStr(LPort) + '/ws';
    LCfg.Ticket := '';
    LCfg.Tenant := 'h-t2-cfgbeat';
    LCfg.Transport := 'tcp';
    LCfg.HeartbeatSec := 2;
    RelayLinkStart(LCfg);
    try
      LWait := 0;
      repeat
        RelayLinkStats(A0, D0);
        if D0 >= 1 then
          Break;
        TSleep.ForDuration(TDuration.FromMilliseconds(100));
        Inc(LWait);
      until LWait > 100;
      CheckTrue(D0 >= 1, 'cfgbeat: dialed while up');
      LWait := 0;
      repeat
        RelayLinkStats(A1, D1);
        if A1 > A0 then
          Break;
        TSleep.ForDuration(TDuration.FromMilliseconds(500));
        Inc(LWait);
      until LWait > 24;
      CheckTrue(A1 > A0, 'cfgbeat: config 2s heartbeat reaps inside 12s window (clobbered 15s would not)');
      CheckTrue(RelayAuditSharedCountByKind(rakReconnect) >= 1, 'cfgbeat: reap audited');
      CheckTrue(RelayLinkRunning, 'cfgbeat: stays running after reap');
    finally
      RelayLinkStop;
    end;
    CheckTrue(not RelayLinkRunning, 'cfgbeat: bounded stop');
    LHolder.IServ.Shutdown;
    platform_thread_join(LThread, LDummy);
    LHolder.Free;
  finally
    RelayLinkStop;
  end;
end;

{ H-T5c：verdict 直驱缝（伪帧直驱，不真拨：鉴权拒记 route 不复位，
  网络错记 reconnect，正常关记 disconnect；接受 + 健康达标即闩）。 }
procedure TestRelayLinkFirstVerdictWiring;
var
  LR, LN, LD: Int64;
begin
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
  RelayLinkNoteFirstVerdict(rfvAuthRejected, False, 0);
  RelayLinkNoteFirstVerdict(rfvNetworkError, False, 0);
  RelayLinkNoteFirstVerdict(rfvCleanClose, False, 0);
  LR := RelayAuditSharedCountByKind(rakRoute);
  LN := RelayAuditSharedCountByKind(rakReconnect);
  LD := RelayAuditSharedCountByKind(rakDisconnect);
  CheckEqual(Int64(1), LR, 'auth rejected audited as route');
  CheckTrue(LN >= 1, 'network error audited as reconnect');
  CheckEqual(Int64(1), LD, 'clean close audited as disconnect');
  CheckTrue(not RelayLinkHealthyLatched, 'rejected never latches healthy');
  RelayLinkNoteFirstVerdict(rfvNetworkError, True, kRelayHealthyResetMs);
  CheckTrue(RelayLinkHealthyLatched, 'accepted healthy latches');
  RelayLinkStop;
  RelayStatsReset;
  RelayAuditReset;
end;

{ H-T5b：auth 拒分类只走审计（verdict 纯三分已在 H-T5；本用例钉 kind 复用，
  不新增 kind：auth 拒记 route，hub 归类 route 不变）。 }
procedure TestRelayAuthAuditKind;
begin
  CheckEqual('route', RelayAuditHubCategory(rakReconnect), 'reconnect maps route');
  CheckEqual('route', RelayAuditHubCategory(rakRoute), 'route maps route');
  CheckTrue(RelayFirstVerdictOf(code888.server.relay.kRelayAppAuthRejectedCode, False) = rfvAuthRejected, 'auth verdict pinned single-source');
end;

{ ⑥ hub 审计 DB 落盘：CODE888_TEST_AUDIT_DB 在场即断言六环→四类映射
  （DB 实现归 codehub888，本仓只验映射）；缺席 Skip。
  分工（冻结 H-T5）：映射复核归 TestRelayLocalClosedLoop 常绿，本用例为重入指针；
  route/shed 零发射设计如此（发射随①后继）；溢出配对见 pure/clip/closed-loop。
  H-TF⑥ 注记：issue/revoke 为 hub 侧签发面，无环来源（见 §13.3）；
  落盘 + 90d 留存 + 写失败/背压/批策略列后继，见 §13.1⑥。 }
procedure TestReentryAuditDbMapping;
begin
  if Trim(GetEnv('CODE888_TEST_AUDIT_DB')) = '' then
    Skip('no CODE888_TEST_AUDIT_DB: hub external store absent (DEFERRED 6)');
  CheckEqual('access', RelayAuditHubCategory(rakConnect), 'db connect maps access');
  CheckEqual('access', RelayAuditHubCategory(rakDisconnect), 'db disconnect maps access');
  CheckEqual('route', RelayAuditHubCategory(rakRoute), 'db route maps route');
  CheckEqual('route', RelayAuditHubCategory(rakReconnect), 'db reconnect maps route');
  CheckEqual('route', RelayAuditHubCategory(rakDedup), 'db dedup maps route');
  CheckEqual('route', RelayAuditHubCategory(rakShed), 'db shed maps route');
end;

begin
  T := TTestSuite.Create('code888 server http (M14 R2)');
  T.Test('rpc bridge roundtrip', @TestRpcBridgeRoundtrip);
  T.Test('rpc bridge bad frame', @TestRpcBridgeBadFrame);
  T.Test('rpc bridge unauthorized', @TestRpcBridgeUnauthorized);
  T.Test('router assembly', @TestRouterAssembly);
  T.Test('follow queues writes (L3)', @TestFollowerQueuesWrites);
  T.Test('resume dedup gate (R3 L1b)', @TestResumeDedupGate);
  T.Test('reconnect cursor resume zero-replay (L3 S3)', @TestReconnectCursorResume);
  T.Test('dedup tenant isolation (L5-⑤)', @TestDedupTenantIsolation);
  T.Test('dedup empty tenant fallback (L5-⑤)', @TestDedupEmptyTenantFallback);
  T.Test('relay ticket windows (R3 L2)', @TestRelayTicketWindows);
  T.Test('relay backoff heartbeat (R3 L2)', @TestRelayBackoffHeartbeat);
  T.Test('relay dial loopback (R3 dial)', @TestRelayDialLoopback);
  T.Test('relay link backoff jitter (L5)', @TestRelayLinkBackoffJitter);
  T.Test('relay link resolve chain (L5)', @TestRelayLinkResolveChain);
  T.Test('relay link heartbeat tenant (L5)', @TestRelayLinkHeartbeatTenant);
  T.Test('link ping due matches param (R-G15)', @TestLinkPingDueMatchesParam);
  T.Test('relay link lifecycle absent (L5)', @TestRelayLinkLifecycleAbsent);
  T.Test('relay outbound parse (L5)', @TestRelayOutboundParse);
  T.Test('relay transport gate (L5)', @TestRelayTransportGate);
  T.Test('relay link tcp loopback (L5)', @TestRelayLinkTcpLoopback);
  T.Test('relay stats tenant pure (L5)', @TestRelayStatsTenantPure);
  T.Test('relay audit pure (L5)', @TestRelayAuditPure);
  T.Test('relay quic baseline frozen (M14-L5-3)', @TestRelayQuicBaselineFrozen);
  T.Test('relay quic effective matrix (M14-L5-3)', @TestRelayQuicEffectiveMatrix);
  T.Test('relay link refused redial (L5)', @TestRelayLinkRefusedRedial);
  T.Test('relay link wildcard bind (L5)', @TestRelayLinkWildcardBind);
  T.Test('relay link lan-ip dial (L5)', @TestRelayLinkLanIpDial);
  T.Test('relay link reconnect timing (L5)', @TestRelayLinkReconnectTiming);
  T.Test('relay link stitch timing-cursor-local (L5-4)', @TestRelayLinkStitchTimingCursorLocal);
  T.Test('relay effective values (L5-4)', @TestRelayEffectiveValues);
  T.Test('relay rebuild window (L5-4)', @TestRelayRebuildWindow);
  T.Test('relay audit gap (L5-4)', @TestRelayAuditGap);
  T.Test('relay hub route dual-end (L5)', @TestRelayHubRouteDualEnd);
  T.Test('relay liveness pure (R-P1)', @TestRelayLivenessPure);
  T.Test('relay reconnect delay pure (R-P4)', @TestRelayReconnectDelayPure);
  T.Test('relay shed data single-source (R-S1)', @TestRelayShedDataSingleSource);
  T.Test('relay audit hub mapping (L5-⑤)', @TestRelayAuditHubMapping);
  T.Test('relay shed details additive (L5-⑤)', @TestRelayShedDetailsWire);
  T.Test('relay overflow surfaced (L5-⑤)', @TestRelayOverflowSurfaced);
  T.Test('relay unknown transport counted (L5-⑤)', @TestRelayUnknownTransportCounted);
  T.Test('daemon shed recorded (N-T4)', @TestDaemonShedRecorded);
  T.Test('daemon waiters-full shed (G-G17 branch A)', @TestDaemonShedWaitersFull);
  T.Test('daemon fast shed recorded (N-T4b)', @TestDaemonFastShedRecorded);
  T.Test('relay dial headers single-source (R-S3)', @TestRelayDialHeadersSingleSource);
  T.Test('relay frame replayable table (R-S2)', @TestRelayFrameReplayableTable);
  T.Test('relay audit clip (R-P5)', @TestRelayAuditClip);
  T.Test('relay local closed-loop (R-O1)', @TestRelayLocalClosedLoop);
  T.Test('relay heartbeat division (L-TA)', @TestRelayHeartbeatDivision);
  T.Test('relay transport three-way (L-TB)', @TestRelayTransportThreeWay);
  T.Test('relay link stat-key stable (L-TC)', @TestRelayLinkStatKeyStable);
  T.Test('relay forward decision (L-TE)', @TestRelayForwardDecision);
  T.Test('relay hub route map cap (L-TE)', @TestRelayHubRouteMapCap);
  T.Test('relay backoff should reset (H-T1)', @TestRelayBackoffShouldReset);
  T.Test('relay liveness should reap (H-T2)', @TestRelayLivenessShouldReap);
  T.Test('relay outbox bounded (H-T3a)', @TestRelayOutboxBounded);
  T.Test('relay outbox forward gate (H-T3b)', @TestRelayOutboxForwardGate);
  T.Test('relay cursor window (H-T4)', @TestRelayCursorWindow);
  T.Test('relay first verdict (H-T5)', @TestRelayFirstVerdict);
  T.Test('relay link wiring (H-T3c)', @TestRelayLinkWiring);
  T.Test('relay link enqueue gate (H-T3d)', @TestRelayLinkEnqueueGate);
  T.Test('relay link drain ack (H-T3e)', @TestRelayLinkDrainAck);
  T.Test('relay response tap inbound seam (U-T1)', @TestRelayResponseTapInboundSeam);
  T.Test('relay app code verdict (U-T1)', @TestRelayAppCodeVerdict);
  T.Test('hub transport effective single-source (U-T3)', @TestHubTransportEffectiveSingleSource);
  T.Test('relay response admitted (U-T1)', @TestRelayResponseAdmitted);
  T.Test('envelope tap constructor (R-G22)', @TestEnvelopeTapConstructor);
  T.Test('envelope tap answer enqueues (R-G22)', @TestEnvelopeTapAnswerEnqueues);
  T.Test('relay tap async answer (L5-① T1)', @TestRelayTapAsyncAnswer);
  T.Test('relay tap approval first (L5-① T1)', @TestRelayTapApprovalFirst);
  T.Test('relay tap unreplayable refused (L5-① T1)', @TestRelayTapUnreplayableRefused);
  T.Test('relay synth cursor (R-G28)', @TestRelaySynthCursor);
  T.Test('relay synth stitch (R-G28)', @TestRelaySynthStitch);
  T.Test('relay synth replay (R-G28)', @TestRelaySynthReplay);
  T.Test('relay link liveness reap (H-T2b)', @TestRelayLinkLivenessReap);
  T.Test('relay link config heartbeat honored (H-T2d)', @TestRelayLinkConfigHeartbeatHonored);
  T.Test('relay link first verdict wiring (H-T5c)', @TestRelayLinkFirstVerdictWiring);
  T.Test('relay auth audit kind (H-T5b)', @TestRelayAuthAuditKind);
  T.Test('reentry hub dual-end (gated 1)', @TestReentryHubDualEnd);
  T.Test('peer matrix lan four behaviors (M14-L5-2 cross-host, self-provisioned)', @TestPeerMatrixLanFourBehaviors);
  T.Test('reentry cross-host tcp (gated 2)', @TestReentryCrossHostTcp);
  T.Test('reentry quic facade (gated 3)', @TestReentryQuicFacade);
  T.Test('reentry chaos reconnect (gated 4)', @TestReentryChaosReconnect);
  T.Test('reentry tenant scale (gated 5)', @TestReentryTenantScale);
  T.Test('reentry audit db mapping (gated 6)', @TestReentryAuditDbMapping);
  T.Test('web assembly', @TestWebAssembly);
  T.Test('pair schema version (R3 L3a)', @TestPairSchemaVersion);
  T.Test('pair issue accept (R3 L3a)', @TestPairIssueAccept);
  T.Test('bearer single-source fail-closed', @TestBearerSingleSource);
  T.Test('server http options event-driven', @TestServerHttpOptionsEventDriven);
  T.Test('http prefix is method', @TestHttpPrefixIsMethod);
  T.Test('conn sniff http loopback', @TestConnSniffHttpLoopback);
  T.Test('serve http conn loopback', @TestServeHttpConnLoopback);
  T.Test('rpc bearer allows methods (R905)', @TestHttpRpcBearerAllowsMethods);
  T.Test('http rpc session survives requests (MC1.1)', @TestHttpRpcSessionSurvivesRequest);
  T.Test('ws reject statuses honest (R905)', @TestHttpWsRejectStatuses);
  T.Test('ws bearer allows methods (R905)', @TestHttpWsBearerAllowsMethods);
  T.Test('ws cancel during open stream (MC1.3)', @TestHttpWsCancelDuringOpenStream);
  T.Test('ws operationId attach same conn (MC1.4 K2b)', @TestHttpWsOperationIdAttachSameConn);
  T.Test('ws operationId attach cross conn (MC1.4 K2b)', @TestHttpWsOperationIdAttachCrossConn);
  T.Test('ws operationId queued retry recheck (MC1.4 K2b)', @TestHttpWsOperationIdQueuedRecheck);
  T.Test('daemon never dials (P0-2)', @TestDaemonNeverDials);
  if not T.Run then
    Halt(1);
end.
