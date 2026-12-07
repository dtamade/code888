{ code888.provider.types — provider 共享值类型（LR-49/LR-54 SCC 拆分）

  只放「多单元都要引用、且不依赖 provider 行为」的纯记录/枚举：
  tool_choice、stop sequences、单次生成控制。provider 单元 re-export 这些
  类型保持既有公开 API 不变；provider.sampling 直接依赖本单元，
  从而消除 provider ↔ provider.sampling 循环 uses。

  本单元零行为、零 IO、零 code888.* 依赖（仅 core.base）。
}
unit code888.provider.types;

{$I nextpas.core.settings.inc}

interface

type
  { tool_choice：tckUnset 不上送字段（勿臆造 auto） }
  TToolChoiceKind = (tckUnset, tckAuto, tckNone, tckRequired, tckNamed);
  TToolChoice = record
    Kind: TToolChoiceKind;
    Name: string; { tckNamed 时的工具名 }
  end;

  TStopSequences = array of string;

  { 单次生成控制（CONTRACT §2.1）。Temperature/TopP 哨兵 = CTempUnset 表示不上送。 }
  TCompletionOptions = record
    Model: string;
    Temperature: Double;
    MaxTokens: Integer; { 0 = 默认；Anthropic 适配器可强制默认 max_tokens }
    ToolChoice: TToolChoice;
    TopP: Double; { CTopPUnset = 不上送 }
    Stop: TStopSequences; { 空 = 不上送；OA→stop[]；Anthropic→stop_sequences[] }
    { OpenAI sampling extras；哨兵不上送 }
    Seed: Int64;
    FrequencyPenalty: Double;
    PresencePenalty: Double;
    { Anthropic top_k；0 = 不上送 }
    TopK: Integer;
    { T-P3/T-P9 末尾 additive：ReasoningEffort 原串（''=不上送）；
      ThinkingBudgetTokens（CThinkingBudgetUnset=不上送）；
      ReturnCitations（False=不上送） }
    ReasoningEffort: string;
    ThinkingBudgetTokens: Int64;
    ReturnCitations: Boolean;
  end;

implementation

end.
