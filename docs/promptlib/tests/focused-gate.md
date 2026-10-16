# focused-gate.md

> code888/promptlib — 单元门测试（契约结构面；消费侧行为见 `tests/tui/test_promptlib`）

## 目标

钉住词库规格与匹配语义（CONTRACT §3）。本门确保：24 条形状、条目规格、缓存、截断、
语言隔离、鲁棒早退。消费侧（tui）行为由 `test_promptlib`/`test_complete`/`test_session` 看守。

## 前置条件

- FPC 工具链；`nextpas.core.test`；已读 CONTRACT §2–§5 与设计文档 §3。

---

## 1. 编译测试

**TC-COMPILE-001**：promptlib 单元独立编译成功。

**TC-COMPILE-002**：依赖面——仅 `nextpas.core.text.utf8`，无 tui 引用（中性）。

---

## 2. 契约测试（`make test-promptlib-contract` 6 条目）

| 条目 | 钉住内容 | 对应 CONTRACT |
|------|----------|---------------|
| library shape | 24 条；组序 | §3.1 |
| library spec | en/zh 必配；keywords 3–6；Text/Hint 非空 | §3.1–§3.2 |
| library cached | 两次调用同值 | §3.5 |
| truncation | AMax 生效；en 单字符门限 | §3.3–§3.4 |
| lang isolation | 结果文本仅出自当前语言条目 | §3.3 |
| robustness | 空过滤空；畸形尾不崩；数字→en | §3.4/§3.6 |

> **口径注记**：上表 6 = 本门测**规范条目**（设计态）；实现态执行 = `tests/promptlib/test_promptlib_contract.lpr`（2026-10-15 `grep -c T.Test(` 实测 6，与表行逐一对应；2026-10-15 实跑 `build/bin/test_promptlib_contract` 6/0/0，见 round-61-promptlib.log；“实测 8”为 R33 误记（系消费侧 `tests/tui/test_promptlib` 的 8，本轮纠正），无差腿待认领；消费侧 8 另见；实测以 `make test-promptlib-contract` 为准）。两者不混算。

---

## 3. 历史红记录

- 2026-09-11 首跑红：6 词条 keywords 不足 3 个（与设计文档 §3 分叉）→ 补源码 keywords，
  复绿 6/6。教训：门测先行有效，规范以设计文档为准不弱化测试。
