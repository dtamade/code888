# shared ARCHITECTURE

```text
tui.tree.tokens ──┐
server.superset ──┼──▶ shared.tokens ──▶ version（D1-D4 阈值） + core.text.conv
provider泵/feeder ┘         └─▶ core.async.cancellation/core.agent.resilience（等待）

tools.* ──┐
permission ┴──▶ shared.jsonscalar ──▶ core.json 值面（json/json.value/json.types） + protocol（TJsonValue 中性类型）

tools.truncate ──▶ shared.text ──▶ core.text.conv（换行/BOM/嗅探；tui.cliptext 经 truncate 间接同源）
tools.exec ──▶ shared.shell ──▶ core.base + core.text.conv（壳判定/级联/PATH/文案；不读 env）
```

- 分层：L2 底座，`guard layer()=1`，被所有外层依赖；code888 出边仅 `tokens→version` 阈值引用与 `jsonscalar→protocol` 中性类型（见 CONTRACT §2.1），无其它出边。
- 数据流：调用方传值进，纯函数返回值出（`RetryWait` 为取消感知等待，阻塞语义见 CONTRACT §2.2），无事件、无落盘、无网络。
- 与 core 边界：通用文本/JSON 值面在 core；code888 显示口径（half-up 分级、缺字段默认、换行/BOM/嗅探、壳判定）在本域；迁 core 另案。
