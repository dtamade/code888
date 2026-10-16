program k610_order_probe;

{$I nextpas.core.settings.inc}

{ K6.10 顺序抖动探针（E-EDITOR2 W2a 证据链；只读驱动 shipped 代码，零替身）。

背景：主工作区 `make FULL=1 test`（build/logs/r20-main-full-rerun2.log:1935）在
test_agent 的 `K6.10 foreign bounded metadata` 上转红，失败腿是 `title truncated`
（`Pos('…', F[0].Title) > 0`）。该断言隐含「长标题会话 = 最新」的位置假设。

本探针按同一路径（TSession.EnablePersist + SaveMeta + ForeignSessions）跑 R 轮，
逐轮记录：两个会话的 UpdatedAt 是否并列（同一秒）、F[0].Id、F[0].Title 是否带
'…'，以及 alpha 起写到 beta 落盘之间的耗时窗（跨秒概率 ≈ 窗/1000）。最后给列联
表，用实测区分两个候选根因：
  A. 秒边界跨越：alpha/beta 落在不同秒 → beta 严格更新 → F[0]=beta（无 '…'）
  B. 并列顺序不稳：同一秒内 quicksort 不保序 → 顺序随输入序翻转

R 与并发负载由调用方控制（负载越高写盘越慢、跨秒概率越大）；退出码恒 0（采样
完成即成功），结论只认 SUMMARY/CONTINGENCY/VERDICT 行。
}

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.system.sysutils,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.session,
  code888.server.presence;

const
  kTitle =
    'Deploy pipeline with a very long title that must be truncated at the ' +
    'foreign boundary because metadata only carries short fields';
  kWs = '/ws/demo';

var
  RootDir, WKey, Home: string;
  Rounds, R: Integer;
  S: TSession;
  F: TForeignSessionArray;
  I, LAlphaIdx: Integer;
  T0, T2: UInt64;
  DeltaMs, MaxDeltaMs, SumDeltaMs: UInt64;
  LEqual, HasEll: Boolean;
  LStr: string;
  StructBad, NTie, NStraddle, NAlphaFirst, NBetaFirst: Integer;
  NAlphaTie, NAlphaStraddle, NBetaTie, NBetaStraddle: Integer;
  NK610Red, NRedNoEll, NPassByLuck: Integer;

begin
  Rounds := Integer(StrToInt64Def(ParamStr(1), 300));
  if (Rounds < 1) or (Rounds > 20000) then
    Rounds := 300;
  RootDir := PathJoin2(GetTempDir, 'code888-k610probe-' + IntToStr(Int64(GetTickCount64)));
  WKey := EncodeWorkspaceKey(kWs);
  NTie := 0; NStraddle := 0; NAlphaFirst := 0; NBetaFirst := 0;
  NAlphaTie := 0; NAlphaStraddle := 0; NBetaTie := 0; NBetaStraddle := 0;
  NK610Red := 0; NRedNoEll := 0; NPassByLuck := 0; StructBad := 0;
  MaxDeltaMs := 0; SumDeltaMs := 0;

  for R := 1 to Rounds do
  begin
    Home := PathJoin2(RootDir, 'r' + IntToStr(R));
    T0 := GetTickCount64;
    S := TSession.Create('alpha', kWs);
    try
      S.Title := kTitle;
      S.EnablePersist(Home, WKey);
      S.SaveMeta;
    finally
      S.Free;
    end;
    S := TSession.Create('beta', kWs);
    try
      S.Title := 'lunch';
      S.EnablePersist(Home, WKey);
      S.SaveMeta;
    finally
      S.Free;
    end;
    T2 := GetTickCount64;
    DeltaMs := T2 - T0;
    SumDeltaMs := SumDeltaMs + DeltaMs;
    if DeltaMs > MaxDeltaMs then
      MaxDeltaMs := DeltaMs;

    F := ForeignSessions(Home, WKey, '', 0);
    if Length(F) <> 2 then
    begin
      Inc(StructBad);
      Continue;
    end;
    LAlphaIdx := -1;
    for I := 0 to High(F) do
      if F[I].Id = 'alpha' then
        LAlphaIdx := I;
    if LAlphaIdx < 0 then
    begin
      Inc(StructBad);
      Continue;
    end;
    LEqual := F[0].UpdatedAt = F[1].UpdatedAt;
    HasEll := Pos('…', F[0].Title) > 0;
    if LEqual then
      Inc(NTie)
    else
      Inc(NStraddle);
    if F[0].Id = 'alpha' then
    begin
      Inc(NAlphaFirst);
      if LEqual then Inc(NAlphaTie) else Inc(NAlphaStraddle);
    end
    else
    begin
      Inc(NBetaFirst);
      if LEqual then Inc(NBetaTie) else Inc(NBetaStraddle);
    end;
    if not HasEll then
    begin
      Inc(NK610Red);
      Inc(NRedNoEll);
      LStr := 'tie';
      if not LEqual then
        LStr := 'straddle';
      WriteLn('ROUND ' + IntToStr(R) + ' RED first=' + F[0].Id + ' ' + LStr +
        ' delta_ms=' + IntToStr(Int64(DeltaMs)) + ' upd0=' + F[0].UpdatedAt +
        ' upd1=' + F[1].UpdatedAt);
    end
    else if (not LEqual) and (F[0].Id <> 'alpha') then
      Inc(NPassByLuck);
    try
      RemoveAll(Home);
    except
    end;
  end;

  WriteLn('SUMMARY rounds=' + IntToStr(Rounds) + ' struct_bad=' +
    IntToStr(StructBad) + ' tie=' + IntToStr(NTie) + ' straddle=' +
    IntToStr(NStraddle) + ' alpha_first=' + IntToStr(NAlphaFirst) +
    ' beta_first=' + IntToStr(NBetaFirst) + ' k610_red=' + IntToStr(NK610Red) +
    ' red_no_ell=' + IntToStr(NRedNoEll) + ' pass_by_luck=' +
    IntToStr(NPassByLuck) + ' save_window_ms_sum=' + IntToStr(Int64(SumDeltaMs)) +
    ' max=' + IntToStr(Int64(MaxDeltaMs)));
  WriteLn('CONTINGENCY alpha_first: tie=' + IntToStr(NAlphaTie) + ' straddle=' +
    IntToStr(NAlphaStraddle) + ' | beta_first: tie=' + IntToStr(NBetaTie) +
    ' straddle=' + IntToStr(NBetaStraddle));
  if StructBad > 0 then
    WriteLn('VERDICT INVALID (struct_bad>0)')
  else if (NRedNoEll > 0) and (NBetaStraddle = NRedNoEll) and (NBetaTie = 0) then
    WriteLn('VERDICT CAUSE-A straddle (second-boundary): every red round is a straddle; ties never red')
  else if (NRedNoEll > 0) and (NRedNoEll = NBetaTie) and (NBetaStraddle = 0) then
    WriteLn('VERDICT CAUSE-B tie-order (unstable sort on equal keys)')
  else if NRedNoEll = 0 then
    WriteLn('VERDICT NO-FLAKE-OBSERVED in this sample (load-dependent)')
  else
    WriteLn('VERDICT MIXED (see contingency)');
  try
    RemoveAll(RootDir);
  except
  end;
end.
