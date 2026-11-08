# shared CONTRACT

## 1. 公开 API

- `shared.tokens.FormatTokensCompact(AValue: Int64): string`：≥1000 就近舍入 half-up，分级 K/M/B/T；`999999 → '1000K'` 属预期进位；负值钳 0。阈值单源 `CODE888_TUI_TOKENS_D1..D4`（见 `version` CONTRACT §5）。唯一消费方：`tui.tree.tokens` 薄包装转调、`server.superset` 直调。本地副本禁止（`check-duplication.sh` 规则 3 看守）。
- `shared.tokens.RetryWait(ACancel, ADelayMs)` + `kSSEWaitGranMs=50` + `kSSEErrSettleMs=CODE888_SSE_ERR_SETTLE_MS(5000)`：取消等待契约单源，经 core `WaitCancelMs`。`provider.adaptercommon` 重试泵与 `provider.http` feeder 收束唯一落点。
- `shared.jsonscalar.JsonScalarStr/Int/Bool(AInput, AName, ADefault)`：对象标量，缺字段/坏类型 → 默认值，不抛。`TryJsonScalarStr(Json, Field, out Value)`：文本入口，非 JSON/缺字段/非串 → False。调用方旧名（`StrField/GetStrField/NumField/TryJsonStrField`）保留一行转发；`tools.lsp.LspStrField/LspIntField` 已委托本单源（N3）。core 反哺另行登记，不强迁。
- `shared.shell`（X1）：shell 跨平台纯判定单源——`ShellKindNormalize/IsKnownShell/ShellStartArgs/ShellExeFor/BuildShellArgv/PosixShArgv/ShellChainSeparator/ShellHasUnixUtils/DefaultShellForPlatform/SelectShellCascade/SplitPathEnv/ShellGuidanceFor` + `kSharedPosixShPath='/bin/sh'`（启动表 + 级联选用 + 链分隔符 + PATH 切分 + 模型指引文案）；纯函数，无 IO、无线程、无 code888 依赖，仅 `core.base + core.text.conv`；环境读取由调用方经 core facade 完成，本单元不读 env。
- `shared.text`（X1/X4）：换行纯面（`TextDetectLineEnding/TextNormalizeToLF/TextConvertBackToEOL`：混合按首签、无则 `none`、孤立 CR→LF）+ 尾随单剥（`StripOneTrailingNewline`：LF/CRLF 各剥一层）+ BOM（`HasUtf8Bom/StripUtf8Bom`）+ 嗅探分级（`SniffTextKind`=ascii/utf8/binary，含 NUL 即 binary；UTF-16 含 NUL 亦 binary，与 fs 拒收一致）；线性单次预分配；纯函数，仅 `core.text.conv`。

- `shared.redact.SanitizeText`（R933）：外发脱敏纯函数单源。`SanitizeText(S, out ACount)` 扫描：① **secret 键赋值**（`api_key/token/secret/password/client_secret/...` + `:`/`=` + 可选引号 + 值，含版本后缀归一 `api_key_2`→`api_key`）；② **Bearer** 令牌（留 scheme 标 token）；③ **PEM 私钥块**（原始换行 / JSON `\n` 转义双形，整块标 `[redacted:private-key]`）；④ **裸 provider/VCS/云密钥**（`sk-`/`sk_`/`xai-` 后 ≥20 token 字符、AWS `AKIA`/`ASIA`+16 大写数字、`gh[opusr]_` 与 `github_pat_` 后 ≥20、GitLab `glpat-`/Slack `xox[abp]-`/`xapp-` 后 ≥10、Google `AIza`+35；前缀要求词边界，形状相近的 `task-runner`/`disk-sk-...` 不误杀）与 **裸 JWT**（`eyJ` 三段各 ≥8）；⑤ **URL 整段优先处理**（`http(s)://` 到空白/引号/括号/逗号等边界）：userinfo 一律标（`[redacted]@host`），查询参数按 `IsSensitiveQueryKey` 名单标值（`access_token`/`api_key`/`token`/`password`/`state`/`session_id`/...），benign 参数/路径/host/片段原样保留。**R935**：`UrlEndAt` 对 authority 段内的 IPv6 方括号感知（`scheme://[addr]` 的 `[`/`]` 属 host，配对后恢复；段外方括号仍是边界；畸形未闭合方括号 fail-closed 不吞 JSON 结构），否则 `https://[2001:db8::1]/x?state=...` 在 `[` 处截断，回退通用 secret 键扫描，而 `state`/`code`/`id_token`/`assertion`/`auth`/`key`/`session_id`/`subject_token`/`code_verifier`/`requested_token` 这 10 个键只在 URL 敏感名单里、通用扫描不认 → 泄密。URL 无论是否改写都整段跳过通用 key 扫描，避免把 `&` 当值的一部分；替换恒保 JSON 合法。**R940**：畸形未闭合 IPv6 authority（`https://[2001:db8::1?state=...`）经 `InBracket` 畸形退出分支后仍须满足「JSON 合法 **且** 敏感值零出现」；`R940 malformed ipv6 query redacted` 独立腿钉住双面（负控：只泄密 / 只破坏结构各自红），防止未来有人让 fail-closed 分支保结构却不脱敏。对照 grok `xai-grok-secrets/sanitizer.rs` 的 10 组模式 + `SENSITIVE_QUERY_PARAMS`；本单元不 `uses` core.http（模块边界），URL 解析保留纯实现。干净文本引用计数零拷贝；纯函数无 IO。owner `shared.redact`；`session.export` / `workspace.permission.RedactSecrets` / `tui.statusproc` 三方同源消费（`tui.statusproc.FinishRun` 自 R936 起对 `AText` 与 `AErr` 双字段同门，错误面与输出面都不落原文）。**R937 热路径纪律**：主循环每个未跳过字符都调用 `TryVendorTokenAt`、每个 `IsWordChar` 词都调用 `IsSecretKey`，故三处词首快门是性能契约的一部分——① vendor 前缀首字母 `s/x/A/g/e`、② secret-key 词干首字母 `a/c/p/r/s/t/x`（`StripSecretVersionSuffix` 只剥尾部、首字母不变）、③ Bearer `b`；不在集合内直接短路，避免每字符 `Copy(S,APos,11)` / 每词 `Copy(Slow,I,J-I)` 的堆分配。集合必须与本单元前缀表/词表同步，改动即由 `R937 vendor prefix gate equivalence`（12 条前缀 + 7 个词首 + 版本后缀 + Bearer + 大小写/误杀正控）钉红；基准 `make bench-redact`（core.bench 单源、1.3MB 固定语料、干净/含密钥双 case + 终态完整性门）记录吞吐，关快门 A/B 为 149ms→421ms（2.8x）。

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
