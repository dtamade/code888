# 长期机制第 27 轮（R-B35）：允许一次 / 拒绝只作用于本次

## 来源
R-B34 后真 tmux 验证「允许一次」语义：

- 首轮 `git config user.name tester` → `允许一次` → 执行成功。
- 次轮同一命令：**没有确认卡**，直接再次执行。
- 另一会话首轮选择 `拒绝`；次轮同一命令：**没有确认卡**，直接自动拒绝，
  而屏幕动作仍写着 `re-run and press y / Enter in the confirmation box to
  approve`——用户按提示重跑也永远看不到卡。

## 根因
`runtime.turn` 在交互确认后执行 `FApproval.ApprovalPut(ApproveKey, ApproveOk)`：
把 `tool + 完整 input` 的精确键写入会话审批表。下一次同调用先命中
`ApprovalHas(ApproveKey)`，于是：

- 批准 True → 静默放行（与“允许一次”文案冲突）；
- 拒绝 False → 静默自动拒绝（与“重跑再批准”提示冲突）。

`always` 前缀键是另一个显式机制（`ApprovalPutAlways`），不需要精确键缓存。

## 修法
1. 删除交互确认后的 `ApprovalPut(ApproveKey, ApproveOk)`：
   - `允许一次` 与 `拒绝` 都只影响本次调用；
   - 下一次同一 `tool + input` 重新进入 R-B33 操作台；
   - 只有显式 `始终允许` 才写 `exec:<prefix>` 前缀键（R-B34 仍禁止危险
     命令继承）。
2. 精确键分支保留，但只服务外部预置审批表（headless/server/测试种子）；
   交互路径不再写精确键。
3. 更新既有 S10 合同断言：交互批准后精确键 **不存在**。
4. 新增 `runtime once confirm not cached` 集成腿：同一命令连续两轮，
   首轮批准、次轮必须复问并拒绝；断言确认回调 2 次、首轮执行、次轮
   `user denied`、精确键表无条目。
5. 测试稳定性（非功能门）：B62 取消测试在高负载下 5s 等不到 worker 结束
   就 `Rt.Free`，会 use-after-free AV。把“等待 worker 结束”的安全等待放宽
   到 120s（启动等待 60s），`取消后 <1000ms 收敛` 的功能断言不动。

## 四家对照（实现不 `uses` 对照仓）
- **opencode**：`Allow once` 与 `Always allow` 是两个选项；once 不写
  always 的 `save` patterns，下一次同请求重新问。
- **codex**：普通 approval 是一次决策；`GrantForSession` 只用于显式
  session grant，不是“记住这次精确调用”。
- **grok-build**：Options / FollowupInput / PatternEdit 分离；session
  option 是独立显式选择，once 不沉淀。
- **deepseek-harness**：`onAllow`（once）与 `onAlways`（持久）是不同
  回调；once 不复制到持久选择。
结论：四家都把 once 与 always 分开；本仓此前把 once 写进精确键缓存，
与四家形态和按钮文案都不一致。

## 改动文件
- `src/code888.runtime.turn.pas`：删除交互确认后的精确键写入；注释更新
- `tests/phase1/test_phase1.lpr`：S10 断言翻转、新增 once 集成腿、
  B62 teardown 安全等待

## 门测
- `test_phase1 --filter "runtime once confirm not cached"` **1/0**
- `test_phase1 --filter "runtime always does not cover high risk"` **1/0**
- `test_phase1 --filter "runtime subagent cancel mid drain"` **1/0**
- 全量 `test_phase1`：**237/1**（仅 B62 在高负载下 1s 快收敛断言超时，ms=25903；B62 单独 `--filter` **1/0**；无 AV）；其余 237 条全绿
- `FULL=1 make check` **RC=0**；`check-modules` **PASS**；`GEN=3933`

## 真 tmux 证据（120×40，隔离 HOME/workspace，mock provider）
1. 修前：首轮 `允许一次` 后，次轮同一命令 `Done.`，无确认卡。
2. 修前：首轮 `拒绝` 后，次轮同一命令直接 `user denied: Exec`，无卡，
   与动作提示矛盾。
3. 修后：首轮 `允许一次`，次轮同一命令重新出现 `确认 · Exec` 三按钮。

## 观察项
- 同一 assistant 批内重复的完全相同调用现在会逐次确认（不再共享一次
  批准）。这是“允许一次”的直义；若将来要做批内去重，需要单独的批级
  契约，不得复用会话级精确缓存。
- 精确键接口 `ApprovalPut` 仍保留给外部预置审批表；当前生产无写入点。
- B62 的 1s 快收敛断言仍是功能门，高负载下可能红；本轮只消除了
  teardown AV，不放宽阈值。

## 纪律
不放宽功能断言/阈值；真 tmux 只写隔离 HOME/workspace；提交用显式文件列表；
`v0.1.0` tag 不动。
