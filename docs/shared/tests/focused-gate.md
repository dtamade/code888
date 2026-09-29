# shared focused gate

- TC-SHARED-001 紧凑串：`FormatTokensCompact` half-up 分级（`test_superset` + tree 边界钉住；`check-duplication.sh` 规则 3 看守无本地副本）。
- TC-SHARED-002 取消等待：`RetryWait` 取消感知（provider 泵/feeder 同源）。
- TC-SHARED-003 标量：`JsonScalarStr/Int/Bool` + `TryJsonScalarStr` 缺字段/坏类型默认（`test-tools` + `test-permission` 等价覆盖；`tools.lsp` 已委托，规则 6 看守）。
- TC-DEP-001 无 IO：本域禁止 `fs/http/git/tui`（`check-modules.sh` 分层看守）。
