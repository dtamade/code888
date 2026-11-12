# 长期机制第 14 轮（轮次上限动作给真解法）

## 来源（真 tmux / 真 LLM 共同暴露）
R-B20 的真 LLM coding 流程里，agent 因本机 fpc 环境错误连续重试，最终
撞 `step limit reached: 10 rounds`，banner 动作是
`inspect error above, then retry or /help`。问题：

- `agent.max_rounds` 默认 **10**（`runtime.budget.FMaxToolRounds=10`），
  可由 config `agent.max_rounds` 覆盖（`runtime.config` 已接线）；
- banner 只说「retry」——在**同上限**下重试必然再撞（R-B18 的「动作必须
  可照做」同类）；
- `/continue` 是真实 slash 命令（`TuiSlashCommands` 第 114 项），能在
  轮次上限后继续，但动作没提。

真人照「retry」做会陷入 10 轮循环，不知道该调配置或续跑。

## 四家对照（只读）
| 仓 | 轮次上限提示 |
|---|---|
| codex | 明确配置项/继续语义 |
| opencode | 给出可继续动作 |
| grok-build / dsh | 错误分类 + 下一步 |
| **本仓现状** | 只 `retry or /help`，无配置键/续跑提示 |

## 失败优先 / 门测
`tests/tui/test_app.lpr:TestActionTextsReferenceRealCommands` 新增：
- `step limit` 动作必须含 `agent.max_rounds`（真实 config 键）；
- 必须含 `/continue`（真实 slash 命令，且已有「slash token 必须存在」
  门测兜底）。
`test_scrollback` 的 R-B15 腿（chain/allowlist/denylist/负控）保持绿。

## 落地（R-B21，一处文案 + 门测）
`scrollback.types.TuiToolFailureActionOf` 的 `step limit reached` 分支：
- 旧：`action: inspect error above, then retry or /help`
- 新：`action: inspect error above, then /continue or raise agent.max_rounds`

## 证据
- `make code888` RC=0；`test_app` **42/0**、`test_scrollback` **49/0**。
- **真 tmux 复验**（`ru5-observe.py` 恒定 mock 触发 step limit）：
  - 工具结果行 `✖ WriteFile · … action: inspect error above, then /continue
    or raise agent.max_rounds`；
  - 状态栏 `✖ 1 工具失败 · action: inspect error above, then /continue or
    raise agent.max_rounds`。

## 观察项（登记不摊）
- `agent.max_rounds` 默认 10 是安全网；是否调高属产品/任务策略，本轮只
  保证真人知道可调 + 可续跑。
- R-B20 的 `confirm callback failed` 竞态：默认未配 profile 的确认框
  实测点 y 可放行（`POPUP_AFTER False`、`LIST_OK True`、
  `CALLBACK_FAILED False`），故降级为竞态观察项。

## 纪律
不改默认值、不改阈、不放宽断言、零公网、`v0.1.0` tag 不动。
