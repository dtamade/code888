# examples — code888 minimal runnable examples

> 入口：[`hello.pas`](./hello.pas) 使用 `code888.session` 创建/打开会话并追加一条文本。

## hello.pas

```bash
# 编译（FPC 3.3.1 + nextpas.core 同布局）
make code888        # 先确保 core 可达（NEXTPAS_CORE=../nextPas/core）
fpc -MObjFPC -Sh -O1 -gl -Fu src -Fu ../nextPas/core/src -o build/bin/hello examples/hello.pas
./build/bin/hello
```

说明：

- `Code888Home` / `EncodeWorkspaceKey` / `OpenOrCreateSession` 均来自 `code888.session`（落盘 `$CODE888_HOME/sessions/<workspace-key>/<session-id>/events.jsonl`）。
- 本例不依赖网络/LLM，仅落盘验证。

设计基准见 [`../docs/design-conventions.md`](../docs/design-conventions.md) §2 仓库布局。
