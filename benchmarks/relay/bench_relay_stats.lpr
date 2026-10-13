{ M14-L5-⑤ T-F6 relay stats/audit 测量占位（编译过不卡门，结果落盘，不设阈值；
  L4 三口径阈值零改动；T-Fcost 冻结：有界常量测量优先不分片）。
  手法：纯表直驱（无锁表级累加 + 缺席读零）与共享注册表（自锁记数/快照/审计
  发射）混合，输出 `relay-stats.*` iters 行走 bench-check 双层门（无阈值即放行）。
  只用 nextpas.core 门面（base/test/time），无平台特定调用。
  用法：bin/bench_relay_stats [rounds]（缺省 20000）。 }
program bench_relay_stats;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.time,
  nextpas.core.text.conv,
  code888.server.relay.stats,
  code888.server.relay.audit;

var
  T: TRelayStatsTable;
  L: TRelayAuditLog;
  S, SFull, SAgg, STn: TRelayTenantStats;
  I, Rounds: Integer;
  V: Int64;
  T0, T1, TFirstMs: QWord;

begin
  Rounds := 20000;
  if (ParamCount >= 1) and TryStrToInt64(ParamStr(1), V) and (V > 0) then
    Rounds := Integer(V);
  SetLength(T.Items, 0);
  T.DroppedKeys := 0;
  SetLength(L.Events, 0);
  L.NextSeq := 0;
  L.DroppedOldest := 0;

  T0 := QWord(GetTickCount64);
  for I := 1 to Rounds do
  begin
    RelayStatsTableAddHandshake(T, 'wss', 'bench-a', 3);
    RelayStatsTableAddIsReplay(T, 'local', 'bench-a');
    S := RelayStatsTableGet(T, 'wss', 'bench-a');
    if S.Handshakes < 0 then
      WriteLn('unreachable');
    RelayAuditAppend(L, rakRoute, 'wss', 'bench-a', 'bench', QWord(I));
  end;
  T1 := QWord(GetTickCount64);
  TFirstMs := QWord(Int64(T1 - T0));
  WriteLn('relay-stats.table-add-get: iters=' + IntToStr(Rounds) +
    ' elapsed_ms=' + IntToStr(Int64(TFirstMs)) +
    ' handshakes=' + IntToStr(RelayStatsTableGet(T, 'wss', 'bench-a').Handshakes));

  { M14-L5-⑤ G-G13/G-G14：最坏形态 + 租户双键占位段（满键 64 + 满环 256
    临界区代价 + ('local','') vs ('local',tenant) 双键混合，与 gated5 双记
    同形；单线程 shape-only，输出 iters/elapsed，不设阈值，THR 零改）。
    双键先播种再填满：聚合/分租户键为既有键，每轮累加（contention 形）；
    满键后新键 no-op 记 DroppedKeys（最坏形），两形同段可分。 }
  SetLength(T.Items, 0);
  T.DroppedKeys := 0;
  SetLength(L.Events, 0);
  L.NextSeq := 0;
  L.DroppedOldest := 0;
  RelayStatsTableAddIsReplay(T, 'local', '');
  RelayStatsTableAddIsReplay(T, 'local', 'bench-tenant');
  { 满键 64：已播种 2 键，再填 62 键填满；此后新键 no-op 记 DroppedKeys。 }
  for I := 1 to kRelayStatsMaxKeys - 2 do
    RelayStatsTableAddIsReplay(T, 'local', 'full-' + IntToStr(I));
  T0 := QWord(GetTickCount64);
  for I := 1 to Rounds do
  begin
    { 满键临界：新键 no-op + 既有键累加 }
    RelayStatsTableAddIsReplay(T, 'local', 'full-new');
    RelayStatsTableAddIsReplay(T, 'local', 'full-1');
    { 双键混合：聚合 + 分租户各半（既有键累加，非丢弃） }
    if (I mod 2) = 0 then
      RelayStatsTableAddIsReplay(T, 'local', '')
    else
      RelayStatsTableAddIsReplay(T, 'local', 'bench-tenant');
    { 满环临界：256 环前移 + 截断 }
    RelayAuditAppend(L, rakDedup, 'local', 'bench-tenant', 'bench', QWord(I));
  end;
  T1 := QWord(GetTickCount64);
  SFull := RelayStatsTableGet(T, 'local', 'full-1');
  SAgg := RelayStatsTableGet(T, 'local', '');
  STn := RelayStatsTableGet(T, 'local', 'bench-tenant');
  WriteLn('relay-stats.full-dualkey: iters=' + IntToStr(Rounds) +
    ' elapsed_ms=' + IntToStr(Int64(T1 - T0)) +
    ' dropped=' + IntToStr(T.DroppedKeys) +
    ' ring_dropped=' + IntToStr(L.DroppedOldest) +
    ' full1=' + IntToStr(SFull.IsReplayDeduped) +
    ' agg=' + IntToStr(SAgg.IsReplayDeduped) +
    ' tenant=' + IntToStr(STn.IsReplayDeduped));

  RelayStatsReset;
  RelayAuditReset;
  RelayStatsRecordHandshake('wss', 'bench-shared', 3);
  RelayStatsRecordIsReplay('local', 'bench-shared');
  S := RelayStatsSnapshot('wss', 'bench-shared');
  RelayAuditEmit(rakDedup, 'local', 'bench-shared', 'bench', QWord(T1));
end.
