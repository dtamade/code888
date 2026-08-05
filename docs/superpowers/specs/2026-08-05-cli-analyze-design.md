# M11 cli analyze 真跑设计（runtime 首个 CLI 消费者）

> 2026-08-05 · 全链路串起：cli → session → provider → runtime（M1-M11 首次产品闭环）

## 1. 三仓对照

| 方案 | 机制 | 借鉴 | 拒绝 |
|------|------|------|------|
| codex | `codex exec "prompt"` 一次性非交互执行 | 单次 prompt → 打印回复 → 退出码 | — |
| opencode | `opencode run` 非交互 | 同上 | — |
| grok | — | — | — |

**落定**：`code888 analyze <prompt...>`（Rest 空格拼接）→ 绑定固定 session（`cli-analyze`，OpenOrCreateSession 复用）→ provider 注册表解析（空表 → `EnsureFakeRegistered` 兜底，零网络默认，无公网 CI 原则）→ `RunTurnText` → 打印 assistant 文本 → exit 0；`ERuntimeError`/session 错误 → stderr + 1（corrupt → 2 沿用）。

## 2. 实现（`code888.cli.pas` ccAnalyze 分支）

```
prompt = join(Rest, ' ')；空 → usage 1
Sess = OpenOrCreateSession(Code888Home, GetCwd, 'cli-analyze')
prov = 注册表首个 provider；无 → EnsureFakeRegistered('fake-reply')
Rt: BindSession(Sess, False) + SetProvider(prov) + SetTools([])
RunTurnText(prompt) → 打印最后一条 assistant 消息文本 → 0
```

- 工具/权限注入、`--provider` 旗标、workspace 绑定留后续刀
- 打印：最后消息（assistant）Parts 文本拼接

## 3. 验证

- phase1 +2：`analyze hello`（CODE888_HOME 隔离）→ 0 + 之后 LoadSessionById('cli-analyze').MessageCount ≥ 2；`analyze` 无参数 → 1
- 既有 `analyze foo → 2`（stub）改为 0？——旧测试断言 stub 2 需要更新（行为变更，明确改断言）

## 4. 文件

- `src/code888.cli.pas`（uses code888.provider/runtime；ccAnalyze 实现）
- `tests/phase1/test_phase1.lpr`：+2、改 1（TestCliExits analyze stub → 0）
- 文档：`docs/cli/CONTRACT.md`、ROADMAP

## 5. 不做

- 工具注入（analyze --tools）、--provider 旗标、流式输出到终端、workspace 逻辑根绑定
