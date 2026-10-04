unit code888.shared.tokens;

{**
 * Token 紧凑串共享单源（S42 half-up；tui.tree.tokens 与 server.superset 唯一入口）。
 * 阈值单源 CODE888_TUI_TOKENS_D1..D4（见 code888.version）；纯函数，无 IO。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.text.conv,
  nextpas.core.async.cancellation,
  nextpas.core.agent.resilience,
  code888.version;

{ token 紧凑展示（对齐 codex helpers.rs：≥1000 就近舍入 half-up，分级 K/M/B/T；
  999999 → '1000K' 属预期进位；负值钳 0） }
function FormatTokensCompact(const AValue: Int64): string;

{**
 * 取消等待契约单源（P0-G3 前置；Phase0 契约先行）。
 * RetryWait + kSSEWaitGranMs + kSSEErrSettleMs 三件套，同源供给
 * provider.adaptercommon 重试泵与 provider.http feeder 收束（本单元为唯一落点）。
 *
 * - RetryWait(ACancel, ADelayMs)：取消感知退避等待，经 core WaitCancelMs
 *   单源（nil 令牌/非正延迟吸收返 False，零拷贝接口引用，无堆分配；
 *   True = 已取消含进入前已取消，False = 完整等待或无需等待）。
 * - kSSEWaitGranMs = 50：条件变量/退避切片粒度（http WaitForHeaders/
 *   WaitSettled 与本泵 nil 阻塞切片同源；取消一个切片内返回）。
 * - kSSEErrSettleMs = CODE888_SSE_ERR_SETTLE_MS(5000)：feeder 收束限时
 *   （http 非 200 排空 + WaitSettled 上限；泵侧不二次等待，避免双重计时）。
 *
 * 抖动与帽与预算联动（本契约只等待已算好的 DelayMs，零重复计算）：
 * - 抖动：退避数学单源 `provider.LLMBackoffCoreMs`（指数 + 确定性 hash ±10%，
 *   R-series T-PR1 收敛；runtime `BackoffMs` 为薄转发，同输入同输出可复现）；
 *   抖动在延迟计算侧收敛，本等待不重算。
 * - 帽：kLLMRetryCapMs = CODE888_LLM_RETRY_CAP_MS(10000) 为退避与
 *   Retry-After 提示同帽（LLMClampRetryHintMs/ClampHintMs 单源；>10s 窗
 *   宁烧预算不冻 UI；<0 哨兵透传回退退避）。
 * - 预算：AMaxRetries 为额外尝试次数（0 = 关闭）；401 经 AuthRefreshOnce
 *   单次刷新不占预算（就地补头零拷贝复用 body）；429/5xx 才占预算
 *   （LLMStatusIsRetryable）；头后中断绝不重试（K69 语义）。
 *}
const
  kSSEWaitGranMs = 50;
  kSSEErrSettleMs = CODE888_SSE_ERR_SETTLE_MS;

{ 取消感知等待单源（nil/非正吸收，零拷贝接口引用；语义与 runtime.retry 同源） }
function RetryWait(const ACancel: IAsyncCancellationToken;
  ADelayMs: Int64): Boolean;

implementation

{ 纯整数 half-up，避免 FPU 平局模式不确定性；单源 CODE888_TUI_TOKENS_D* }
function FormatTokensCompact(const AValue: Int64): string;
const
  kD1 = CODE888_TUI_TOKENS_D1;
  kD2 = CODE888_TUI_TOKENS_D2;
  kD3 = CODE888_TUI_TOKENS_D3;
  kD4 = CODE888_TUI_TOKENS_D4;
var
  LDiv, LV: Int64;
  LInt, LDec, LTenth: Int64;
  LSuffix: string;
begin
  if AValue <= 0 then
    Exit('0');
  if AValue < kD1 then
    Exit(IntToStr(AValue));
  LSuffix := 'K';
  LDiv := kD1;
  if AValue >= kD4 then
  begin
    LSuffix := 'T';
    LDiv := kD4;
  end
  else if AValue >= kD3 then
  begin
    LSuffix := 'B';
    LDiv := kD3;
  end
  else if AValue >= kD2 then
  begin
    LSuffix := 'M';
    LDiv := kD2;
  end;
  { 小数位：值 ≥ 100*LDiv→0 位；≥10*LDiv→1 位；否则 2 位 }
  if AValue >= 100 * LDiv then
    LV := (AValue + (LDiv div 2)) div LDiv
  else if AValue >= 10 * LDiv then
    LV := (AValue * 10 + (LDiv div 2)) div LDiv
  else
    LV := (AValue * 100 + (LDiv div 2)) div LDiv;
  { LV 现在带 d 位小数（d=0/1/2）的整数；拆整数与小数部分 }
  case LDiv of
    kD2, kD3, kD4:
      if AValue < 100 * LDiv then
      begin
        { d=1（值 [10,100)*LDiv） 或 d=2（值 <10*LDiv） }
        if AValue < 10 * LDiv then
        begin
          LInt := LV div 100;
          LDec := LV mod 100;
          LTenth := LDec mod 10;
          if LTenth = 0 then
            LDec := LDec div 10;
          Result := IntToStr(LInt);
          if LDec <> 0 then
          begin
            { 保持 2 位小数时 LDec<10 须左补零（closeout issue 1：1050→'1.05K'） }
            if (LTenth <> 0) and (LDec < 10) then
              Result := Result + '.0' + IntToStr(LDec)
            else
              Result := Result + '.' + IntToStr(LDec);
          end;
        end
        else
        begin
          LInt := LV div 10;
          LDec := LV mod 10;
          Result := IntToStr(LInt);
          if LDec <> 0 then
            Result := Result + '.' + IntToStr(LDec);
        end;
      end
      else
        Result := IntToStr(LV);
    else
      { LDiv = kD1（值 [1000,1e6)），同 0-2 位逻辑 }
      if AValue >= 100 * LDiv then
        Result := IntToStr(LV)
      else if AValue >= 10 * LDiv then
      begin
        LInt := LV div 10;
        LDec := LV mod 10;
        Result := IntToStr(LInt);
        if LDec <> 0 then
          Result := Result + '.' + IntToStr(LDec);
      end
      else
      begin
        LInt := LV div 100;
        LDec := LV mod 100;
        LTenth := LDec mod 10;
        if LTenth = 0 then
          LDec := LDec div 10;
        Result := IntToStr(LInt);
        if LDec <> 0 then
        begin
          { 保持 2 位小数时 LDec<10 须左补零（closeout issue 1：1050→'1.05K'） }
          if (LTenth <> 0) and (LDec < 10) then
            Result := Result + '.0' + IntToStr(LDec)
          else
            Result := Result + '.' + IntToStr(LDec);
        end;
      end;
  end;
  Result := Result + LSuffix;
end;

{ 取消感知等待单源：直调 core WaitCancelMs（单点固化 ms→ns 溢出守卫与
  nil 吸收；本单元无第二套切片/计时逻辑，防双实现漂移） }
function RetryWait(const ACancel: IAsyncCancellationToken;
  ADelayMs: Int64): Boolean;
begin
  Result := WaitCancelMs(ACancel, ADelayMs);
end;

end.
