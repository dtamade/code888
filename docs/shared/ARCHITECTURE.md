# shared ARCHITECTURE

```text
tui.tree.tokens ──┐
server.superset ──┼──▶ shared.tokens ──▶ version（D1-D4 阈值） + core.text.conv
provider泵/feeder ┘         └─▶ core.async.cancellation/core.agent.resilience（等待）

tools.* ──┐
permission ┴──▶ shared.jsonscalar ──▶ core.json 值面 + protocol（TJsonValue）
```

- 分层：L2 底座，`guard layer()=1`，被所有外层依赖，零 code888 出边。
- 数据流：调用方传值进，纯函数返回值出，无事件、无落盘、无网络。
- 与 core 边界：通用文本/JSON 值面在 core；code888 显示口径（half-up 分级、缺字段默认）在本域；迁 core 另案。
