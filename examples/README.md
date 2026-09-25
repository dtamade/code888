# examples — code888 minimal runnable examples

> 入口：[`hello.pas`](./hello.pas) 使用 `code888.session` 创建/打开会话并追加一条文本。

## hello.pas

```bash
# 编译（复用主构建 FPC_FLAGS；NEXTPAS_CORE 覆盖同主构建，禁手写 fpc）
make hello          # examples/hello.pas -> build/bin/hello（session API 漂移即编译红）
CODE888_HOME=$(mktemp -d) ./build/bin/hello
make test-examples  # 门测：隔离家目录双跑 + events.jsonl 落盘断言
```

说明：

- `Code888Home` / `EncodeWorkspaceKey` / `OpenOrCreateSession` 均来自 `code888.session`（落盘 `$CODE888_HOME/sessions/<workspace-key>/<session-id>/events.jsonl`）。
- `GetCwd` 来自 `nextpas.core.fs`；`MakeTextMessage` / `mrUser` 来自 `code888.protocol`；写入经 `TSession.RecordMessage`（原子：消息轨 + `message_appended`）。
- 本例不依赖网络/LLM，仅落盘验证。

设计基准见 [`../docs/design-conventions.md`](../docs/design-conventions.md) §2 仓库布局。
