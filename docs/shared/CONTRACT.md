# shared CONTRACT

## 1. 公开 API

- `shared.tokens.FormatTokensCompact(AValue: Int64): string`：≥1000 就近舍入 half-up，分级 K/M/B/T；`999999 → '1000K'` 属预期进位；负值钳 0。阈值单源 `CODE888_TUI_TOKENS_D1..D4`（见 `version` CONTRACT §5）。唯一消费方：`tui.tree.tokens` 薄包装转调、`server.superset` 直调。本地副本禁止（`check-duplication.sh` 规则 3 看守）。
- `shared.tokens.RetryWait(ACancel, ADelayMs)` + `kSSEWaitGranMs=50` + `kSSEErrSettleMs=CODE888_SSE_ERR_SETTLE_MS(5000)`：取消等待契约单源，经 core `WaitCancelMs`。`provider.adaptercommon` 重试泵与 `provider.http` feeder 收束唯一落点。
- `shared.jsonscalar.JsonScalarStr/Int/Bool(AInput, AName, ADefault)`：对象标量，缺字段/坏类型 → 默认值，不抛。`TryJsonScalarStr(Json, Field, out Value)`：文本入口，非 JSON/缺字段/非串 → False。调用方旧名（`StrField/GetStrField/NumField/TryJsonStrField`）保留一行转发；`tools.lsp.LspStrField/LspIntField` 已委托本单源（N3）。core 反哺另行登记，不强迁。
- `shared.shell`（X1）：shell 跨平台纯判定单源——`ShellKindNormalize/IsKnownShell/ShellStartArgs/ShellExeFor/BuildShellArgv/PosixShArgv/ShellChainSeparator/ShellHasUnixUtils/DefaultShellForPlatform/SelectShellCascade/SplitPathEnv/ShellGuidanceFor` + `kSharedPosixShPath='/bin/sh'`（启动表 + 级联选用 + 链分隔符 + PATH 切分 + 模型指引文案）；纯函数，无 IO、无线程、无 code888 依赖，仅 `core.base + core.text.conv`；环境读取由调用方经 core facade 完成，本单元不读 env。
- `shared.text`（X1/X4）：换行纯面（`TextDetectLineEnding/TextNormalizeToLF/TextConvertBackToEOL`：混合按首签、无则 `none`、孤立 CR→LF）+ 尾随单剥（`StripOneTrailingNewline`：LF/CRLF 各剥一层）+ BOM（`HasUtf8Bom/StripUtf8Bom`）+ 嗅探分级（`SniffTextKind`=ascii/utf8/binary，含 NUL 即 binary；UTF-16 含 NUL 亦 binary，与 fs 拒收一致）；线性单次预分配；纯函数，仅 `core.text.conv`。

## 2. 不变量

1. 纯函数，无 IO（`RetryWait` 为取消感知等待，阻塞语义见 §2.2，不在数学纯函数列）；`tokens` 仅 `core.text.conv` + `core.async.cancellation` + `core.agent.resilience` + `version`（阈值/settle 阈值单源；version 为零依赖底座常量）；`jsonscalar` 仅 `core.json` 值面（`json/json.value/json.types` 同族）+ `protocol` 中性类型；`shell` 仅 `core.base + core.text.conv`；`text` 仅 `core.text.conv`；四单元除 `tokens→version` 阈值引用与 `jsonscalar→protocol` 中性类型外无其它 code888 依赖。
2. 阈值走 version D1-D4；改值先改 pin（见 `version` CONTRACT §5）。`RetryWait(nil/非正)` 吸收返 `False`（零等待快返）；`True`=已取消（含进入前已取消），`False`=完整等待或无需等待；经 core `WaitCancelMs` 单源，无第二套切片。抖动/帽/预算在延迟计算侧收敛，本等待只等已算好的 `DelayMs`，不重算（见单元头注释；裁决面归 provider/runtime，本域只做等待）。
3. 调用方不得自算阈值/用量/标量语义（`check-duplication.sh` 规则 3/6 看守）。
4. `shell` 已知集：`IsKnownShell` 仅认 `zsh/bash/sh/powershell/pwsh/cmd`（`git-bash` 不在列，未知 fail-closed）；`ShellHasUnixUtils` 另把 `git-bash` 在 win32 下判 posix 真（半已知状态，调用方按平台分支处理）。未知壳 `ShellStartArgs=nil` fail-closed，`ShellChainSeparator=';'` 默认（调用方已知 cmd 走 `&`）。

## 3. 错误

- 缺字段/坏类型一律默认值，不抛异常；文本入口失败返 False。

## 4. 所有权

- owner：`shared` 域；消费方只读调用，不得反向依赖。

## 5. 线程安全

- 无状态纯函数；多线程可重入。
