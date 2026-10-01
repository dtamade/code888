# shared CONTRACT

## 1. 公开 API

- `shared.tokens.FormatTokensCompact(AValue: Int64): string`：≥1000 就近舍入 half-up，分级 K/M/B/T；`999999 → '1000K'` 属预期进位；负值钳 0。阈值单源 `CODE888_TUI_TOKENS_D1..D4`（见 `version` CONTRACT §5）。唯一消费方：`tui.tree.tokens` 薄包装转调、`server.superset` 直调。本地副本禁止（`check-duplication.sh` 规则 3 看守）。
- `shared.tokens.RetryWait(ACancel, ADelayMs)` + `kSSEWaitGranMs=50` + `kSSEErrSettleMs=CODE888_SSE_ERR_SETTLE_MS(5000)`：取消等待契约单源，经 core `WaitCancelMs`。`provider.adaptercommon` 重试泵与 `provider.http` feeder 收束唯一落点。
- `shared.jsonscalar.JsonScalarStr/Int/Bool(AInput, AName, ADefault)`：对象标量，缺字段/坏类型 → 默认值，不抛。`TryJsonScalarStr(Json, Field, out Value)`：文本入口，非 JSON/缺字段/非串 → False。调用方旧名（`StrField/GetStrField/NumField/TryJsonStrField`）保留一行转发；`tools.lsp.LspStrField/LspIntField` 已委托本单源（N3）。core 反哺另行登记，不强迁。
- `shared.shell`（X1）：shell 跨平台纯判定单源（posix/powershell/cmd 启动表 + 级联选用 + 链分隔符 + PATH 切分 + 模型指引文案）；纯函数，无 IO、无线程、无 code888 依赖，仅 `core.base + core.text.conv`；环境读取由调用方经 core facade 完成，本单元不读 env。
- `shared.text`（X1）：换行纯面（`TextDetectLineEnding/TextNormalizeToLF/TextConvertBackToEOL`），线性单次预分配；纯函数，仅 `core.text.conv`。

## 2. 不变量

1. 纯函数，无 IO；`tokens` 仅 `core.text.conv` + `core.async.cancellation` + `core.agent.resilience` + `version`；`jsonscalar` 仅 `core.json` 值面 + `protocol` 中性类型；`shell` 仅 `core.base + core.text.conv`；`text` 仅 `core.text.conv`；四单元均无 code888 依赖。
2. 阈值走 version D1-D4；改值先改 pin（见 `version` CONTRACT §5）。
3. 调用方不得自算阈值/用量/标量语义（`check-duplication.sh` 规则 3/6 看守）。

## 3. 错误

- 缺字段/坏类型一律默认值，不抛异常；文本入口失败返 False。

## 4. 所有权

- owner：`shared` 域；消费方只读调用，不得反向依赖。

## 5. 线程安全

- 无状态纯函数；多线程可重入。
