program p2_162b_mermaid_cost_probe;

{ P2-162b 触发条件取证探针（ROADMAP P2-162b：实测同步渲染单帧 >100ms 的
  样例入库）。

  **结论先行（2026-11-03 实测）：触发条件不成立。**
  在「源估判据放行（`MermaidInputRefused`=False 且
  `MermaidWorkerShouldOffload`=False）且真实渲染成功（`Art.OK` 且非
  TooWide）」的全域扫描里，最慢单帧 **≈993µs**，距 100ms 阈值约 100 倍。

  为什么必须**扫描**而不是挑几个大样例（本轮踩过的坑，写在这里防复发）：
  `TuiMermaidRowsLimitsOk` 事后钳在**产物**上（200 列 / 60 行 / 48000 像素），
  而估判据作用在**源**上。于是「源看着大、产物超帽」的输入直接落 TooWide
  回退 —— 它不画图，因而也不贵。手工挑「看着很大」的样例，量到的几乎全是
  回退路径（初版探针 7 个样例全员 toowide=yes，结论毫无意义）。真正耗时的面
  只存在于「产物高度贴近 60 行」这一薄带里，只能靠扫描定位。

  扫描面（三维）：
    - 竖直链 `graph TD` + 高扇出（布局与走线最贵的一族）；
    - 节点数 N（2..16）× 扇出 F（2..8）× 标签宽 W（6..40）；
    - 只统计「估判据放行 + 真渲染成功」的组合。

  用法（本仓根目录，build/lib 与 build/bin 已建）：
    make p2-162b-mermaid-cost-probe
    build/bin/p2_162b_mermaid_cost_probe [--report]

  `--report`：只打印最快/最慢与分布，不打印判定行（校准用）。
  退出码恒 0：P2-162b 是条件刀，**未触发是合法结果**，探针只负责取证。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.text.width,
  nextpas.core.time.base,
  nextpas.core.time.stopwatch,
  code888.tui.mermaid;

const
  kBudgetUs = 100000;   { P2-162b 触发阈值：单帧 100ms }
  kMaxUs = 5000000;     { 单档护栏：超过 5s 视为异常（防探针挂死） }

var
  W: TStopwatch;

function DenseGraph(AWidth, ANodes, AFanout: Integer): string;
var
  I, J: Integer;
  LLabel: string;
begin
  { 竖直 TD + 高扇出：节点标签定宽，边集按扇出连到后继节点。 }
  LLabel := StringOfChar('d', AWidth);
  Result := 'graph TD' + #10;
  for I := 0 to ANodes - 1 do
    Result := Result + '  g' + IntToStr(I) + '[' + LLabel +
      IntToStr(I) + ']' + #10;
  for I := 0 to ANodes - 1 do
    for J := 0 to AFanout - 1 do
      if (I + J + 1) < ANodes then
        Result := Result + '  g' + IntToStr(I) + ' --> g' +
          IntToStr(I + J + 1) + #10;
end;

function ArtCols(const A: TMermaidArt): Integer;
var
  I, LW: Integer;
begin
  Result := 0;
  for I := 0 to High(A.Rows) do
  begin
    LW := Integer(StringDisplayWidth(A.Rows[I]));
    if LW > Result then
      Result := LW;
  end;
end;

var
  A: TMermaidArt;
  I, J, N, F, LW, LCols, LRows, LScanned, LValid, LExcluded: Integer;
  Us, LSlowest, LFasted, LSum: Int64;
  LSlowDesc: string;
  LRefused, LOffloaded, LArtOk, LTriggered, LReportOnly, LOverBudget: Boolean;
begin
  LReportOnly := False;
  for I := 1 to ParamCount do
    if ParamStr(I) = '--report' then
      LReportOnly := True;

  LScanned := 0;
  LValid := 0;
  LExcluded := 0;
  LSlowest := 0;
  LFasted := High(Int64);
  LSum := 0;
  LSlowDesc := '';
  LTriggered := False;
  LOverBudget := False;

  WriteLn('scan: graph TD, N=2..16, fanout=2..8, label=6..40');
  WriteLn('budget_us=', kBudgetUs);

  for N := 2 to 16 do
    for F := 2 to 8 do
      for LW := 6 to 40 do
      begin
        A := Default(TMermaidArt);
        Inc(LScanned);
        MermaidEstimateDims(DenseGraph(LW, N, F), LCols, LRows);
        LRefused := MermaidInputRefused(LCols, LRows);
        LOffloaded := MermaidWorkerShouldOffload(LCols, LRows,
          Int64(System.Length(DenseGraph(LW, N, F))));
        { 估判据已拦下的面不测（它们本来就走 worker/拒收，不是 P2-162b 的靶）。 }
        if LRefused or LOffloaded then
        begin
          Inc(LExcluded);
          Continue;
        end;

        A := TuiMermaidRender(DenseGraph(LW, N, F));
        LArtOk := A.OK and (not A.TooWide) and (System.Length(A.Rows) > 1);
        if not LArtOk then
        begin
          Inc(LExcluded);
          Continue;
        end;

        { 预热一次（单元级缓存/页分配），再计时一次。 }
        A := TuiMermaidRender(DenseGraph(LW, N, F));
        W := TStopwatch.StartNew;
        A := TuiMermaidRender(DenseGraph(LW, N, F));
        W.Stop;
        Us := W.Elapsed.AsMicroseconds;

        Inc(LValid);
        Inc(LSum, Us);
        if Us > kMaxUs then
        begin
          LOverBudget := True;
          WriteLn('ABNORMAL: N=', N, ' F=', F, ' W=', LW, ' us=', Us);
        end;
        if Us > LSlowest then
        begin
          LSlowest := Us;
          LSlowDesc := 'N=' + IntToStr(N) + ' fanout=' + IntToStr(F) +
            ' label_w=' + IntToStr(LW) + ' art=' + IntToStr(ArtCols(A)) +
            'x' + IntToStr(System.Length(A.Rows));
        end;
        if Us < LFasted then
          LFasted := Us;

        if Us > kBudgetUs then
        begin
          LTriggered := True;
          WriteLn('OVER-BUDGET: N=', N, ' F=', F, ' W=', LW, ' us=', Us);
        end;
      end;

  WriteLn('scanned=', LScanned, ' valid_renders=', LValid,
    ' excluded=', LExcluded);
  if LValid > 0 then
    WriteLn('fastest_us=', LFasted, ' slowest_us=', LSlowest,
      ' mean_us=', LSum div LValid)
  else
    WriteLn('fastest_us=n/a slowest_us=n/a mean_us=n/a');
  WriteLn('slowest_case: ', LSlowDesc);

  if LReportOnly then
    Exit;

  if LOverBudget then
    WriteLn('NOTE: some cases exceeded the 5s safety rail (see ABNORMAL lines)');
  if LTriggered then
    WriteLn('RESULT=TRIGGERED (a within-limits render exceeds ', kBudgetUs,
      'us -> P2-162b is due)')
  else
    WriteLn('RESULT=NOT-TRIGGERED (all within-limits renders under ',
      kBudgetUs, 'us -> P2-162b trigger unmet)');
end.
