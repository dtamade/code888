# shared 域

> **状态**：DONE · 门测 `make test-tools test-permission test-server`（superset/tree 覆盖） · 权威 CONTRACT · 进度 ROADMAP §1.3

纯函数底座二单元：`shared/tokens`（紧凑串 + 取消等待）与 `shared/jsonscalar`（JSON 标量）。
无 IO，无其它 code888 依赖，`guard layer()=1`，外→内被 tui/server/tools/permission 消费。

- 入口：`src/code888.shared.tokens.pas`、`src/code888.shared.jsonscalar.pas`
- 契约：`docs/shared/CONTRACT.md`
- 架构：`docs/shared/ARCHITECTURE.md`
- 门测：`docs/shared/tests/focused-gate.md`
