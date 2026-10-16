# shared focused gate

- TC-SHARED-001 紧凑串：`FormatTokensCompact` half-up 分级（`test_superset` + tree 边界钉住；`check-duplication.sh` 规则 3 看守无本地副本；D5 等价覆盖 `999/1000` 边界见 `TestSharedTokensExtraBoundaries`）。
- TC-SHARED-002 取消等待：`RetryWait` 取消感知（provider 泵/feeder 同源；nil/非正零等待快返 `False`，D5 `TestSharedTokensExtraBoundaries` 钉住，不测时序）。
- TC-SHARED-003 标量：`JsonScalarStr/Int/Bool` + `TryJsonScalarStr` 缺字段/坏类型默认（`test-tools` + `test-permission` 等价覆盖；`tools.lsp` 已委托，规则 6 看守；D5 `TestSharedJsonScalarDefaults` 钉住命中/缺省/错型/坏 JSON/空串矩阵）。
- TC-SHARED-004 文本纯面：换行 detect/normalize/convert-back + 尾随单剥 + BOM + `SniffTextKind`（ascii/utf8/binary，NUL 即 binary；D5 `TestSharedTextPure` 钉住，`tools.truncate` 一行转发，规则 13 看守）。
- TC-SHARED-005 壳判定：`ShellKindNormalize/IsKnownShell/ShellStartArgs/ShellExeFor/BuildShellArgv/PosixShArgv/ShellChainSeparator/ShellHasUnixUtils/DefaultShellForPlatform/SelectShellCascade/SplitPathEnv/ShellGuidanceFor`（已知集 6 壳不含 `git-bash`，`HasUnixUtils` 另认 `git-bash` win32 真；未知 `StartArgs=nil` fail-closed，`ChainSeparator=';'` 默认；D5 `TestSharedShellPure` 钉住，`tools.exec` 已委托，规则 13 看守；本单元不读 env）。
- TC-DEP-001 无 IO：本域禁止 `fs/http/git/tui`（`check-modules.sh` 分层看守；`RetryWait` 阻塞语义见 CONTRACT §2.2，不在数学纯函数列）。

独立快门说明（D5）：本域暂无 `test-shared` 独立二进制（`Makefile` 新增目标先报主仓，不自改）；四单元 D5 等价覆盖暂寄 `tests/server/test_superset.lpr`（`TestSharedTokensExtraBoundaries/JsonScalarDefaults/TextPure/ShellPure`），`make test-server` 即跑。独立快门立项后门面迁移，覆盖语义不变。

> **口径注记**：上列 5+1 = 本门测**规范条目**（设计态：TC-SHARED-001…005 + TC-DEP-001）；实现态执行 = `tests/server/test_superset.lpr` 内 D5 四腿（TokensExtraBoundaries/JsonScalarDefaults/TextPure/ShellPure，注册段可查；2026-10-15 逐名复验 4/4 在位；2026-10-15 实跑 `build/bin/test_superset` 13/0/0 含 D5 四腿在内（round-58-verify.log）；TC-SHARED-002 取消等待由 D5 边界腿等价覆盖，不测时序；实测以 `make test-server` 为准）。两者不混算。
