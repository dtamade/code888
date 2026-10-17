# focused-gate.md

> code888/version — 单元门测试

## 目标

钉住纯常量单源的值与不变量：任何常量漂移必须当场变红。覆盖 [CONTRACT.md](../CONTRACT.md) §3 全部不变量。

本门确保：

- 身份三件套与版本行组装一致
- 各家族代表值与源码一致（漂移即红，已用变异体验证辨别力）
- `MIN<=DEFAULT<=MAX` 有序与千级步进恒成立

## 前置条件

- FPC 工具链可用；`nextpas.core.test` 可用
- 已阅读 `CONTRACT.md` §2–§5

---

## 1. 编译测试

**TC-COMPILE-001**：version 单元独立编译

| 输入 | 预期 |
|------|------|
| 编译 `code888.version` | 成功，无错误 |

**TC-COMPILE-002**：零依赖

| 输入 | 预期 |
|------|------|
| 检查 `uses` | 无 code888 / core 引用（`check-modules` layer 1 佐证） |

---

## 2. Pin 测试（`make test-version` 21 条目）

| 条目 | 钉住内容 | 对应 CONTRACT |
|------|----------|---------------|
| identity | 名/版本/阶段/版本行 | §2 |
| interval clamp | 1/10/86400 + 有序 | §3.4 |
| status padding | 0/0/16 | §2 |
| status cmd | 10s/64KiB/3 次 | §2 |
| size caps | patch/fold/image/rpc/batch 等 | §2 |
| tool inject | 行数/字节/exec/todo/plan/注入 + 默认<=上限 | §3.4 |
| resilience | 重试帽/SSE 体帽/收敛 | §2 |
| mermaid motion | 宽/节点/边/行/fps | §2 |
| scroll tick | 滚轮/提示/todo/节拍/picker/折叠版 | §2 |
| token divisors | D1..D4 + 1000x 步进 | §3.4 |
| provider server | 默认模型/列表/预览/排空 | §2 |
| permission deprecation due | 缺键迁移截止 0.2.0 | §2 |
| mcp backoff pins | 退避 60s/租约 600s + 有序 | §2 |
| mcp icon pins | 图标 8/64KB/512KB + 总量等式 | §2 |
| theme modal | eps/对比度下限/动作数/框线字形 | §2 |
| workflow quant pins | K11/K14 常量护栏与 rollout | §2 |
| file pane caps pins (FM-G/FM-F) | 预览 32 行/行 32KiB/拍平 100K + 全正 | §2 |
| turn pool cap pin (D-T2) | turn 池帽 8 + 正数 | §2 |
| memo quota pins (M-memo) | 备忘录版 1/64KiB/1000 条 + 全正 | §2 |
| editor highlight slice pin (E2-T1) | 高亮泵分片步长 64 行 + 正数 | §E1.6 |
| editor file caps pins (R27/R28) | 文件帽 1MiB/高亮 1MiB(=文件帽)·10000 行·4KiB/占位阈 4KiB/tab 宽 4 + 并帽等式 + 全正 | §E1.6 |

> **口径注记**：上表 19 = 本门测**规范条目**（设计态）；实现态执行 = `tests/version/test_version.lpr`（2026-10-15 `grep -c T.Test(` 实测 19，逐一对应；2026-10-15 实跑 `build/bin/test_version` 19/0/0，见 round-61-verify.log；实测以 `make test-version` 为准）。两者不混算。

---

## 3. 错误与边界

本模块无错误路径（CONTRACT §4）。边界即不变量：零/负值不得出现在容量帽（当前全为正，`size caps` 覆盖）。

## 4. 不变量门

- 有序性与步进由 `interval clamp` / `tool inject` / `token divisors` 直接断言。
- 线程安全与无状态由构造保证（无变量），不单设用例。

## 5. 依赖门

- `check-modules`：version 不引用任何 code888/core。
- 新增常量无 pin 即门测不完整（CONTRACT §5）。
