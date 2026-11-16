# 长期机制第 46 轮（R-B54）：项目层规则的运行期变更同步

## 来源
R-B52/R-B53 修的是「项目层放宽规则被静默剔除」。继续查这条链路时发现
同一个问题还有**第三处入口**没堵上：

`PendingProjectRules` 是 `EnableWithProfile` 时的快照，而 `TConfig` 的层实例
**不重读盘**（`GetStrArrayAt` 注释明写「按层取数组（不触发 IO）」）。所以 TUI
跑起来之后，用户在项目里新增一条 `allow` 规则——**永远不会被看见**：

- 待接受提示还是旧条数
- `/permissions accept` 列出的还是旧清单
- 新规则照旧被静默剔除

而且这不是理论推断，我先做了实测：项目从 1 条改到 2 条，界面仍显示
`widen 1 rule(s)`，新增的 `cargo publish` 在整屏上**从头到尾没出现过一次**。

## 为什么不做全量 config 热重载
`TConfig.Watch` / `CheckReload` 是一套完整的热重载机制，但**生产代码从未调用**
（只有 `test_config` 在驱动）。接上它意味着运行期替换主配置对象，会波及
provider / MCP / workflow / 沙箱等全部装配面——风险远大于收益，也不是本轮
要解决的问题。

本轮只解决**项目层权限规则**这一件事，且：

- 只在用户主动碰 `/permissions`（list / accept / revoke / review）时检查
- 指纹（`size + mtime ns`）没变就**零 IO、零重算**
- 待接受清单没变就**不重装权限上下文**（避免打断正在进行的 turn）

## 设计

### 1. 指纹 + 重读（`TRuntimeBridge.RefreshProjectRules`）
```
stat(项目 config) → 与 FProjCfgSize/FProjCfgMTime 比对
  相同 → 直接返回（零 IO）
  不同 → 读文件 → core TOML 前端解析 → 取 permission.rules
       → cluster.ApplyProjectRuleLines
```
为什么用 core 的 TOML 前端而不是自己写：**同一份语义**，不引入第二套解析。

### 2. `ApplyProjectRuleLines`（cluster）
用显式给出的规则原文重算待接受清单；清单没变就直接返回，不重装上下文。
比较走 `PermRuleToStr`（规则文本的**单源**序列化），不自建第二套等价判断。

### 3. fail-soft 的方向必须是「保留旧态」
读盘失败 / TOML 坏 / 解析异常 → 一律**保留旧态**，不把规则当「已删除」。
反过来的话，一次坏写入就会让待接受清单突然清空，用户会误以为项目撤了规则；
而「保留旧态」最多是晚一拍才发现新规则，方向更安全。

### 4. loop 侧一处 `PumpProjectRulesRefresh`
四个 `/permissions` 分支（list / review / accept / revoke）开头各调一次。
变化时同步刷新常驻提示（`SetProjectPendingNote`）。
`accept` 之前也必须调——否则会按**旧清单的索引**接受错条目。

## 改动文件
- `src/code888.runtime.cluster.pas`：`ApplyProjectRuleLines`（重算 + 条件重装）
- `src/code888.runtime.ports.pas`：透传
- `src/code888.tui.port.pas`：`ISnapshotPort.RefreshProjectRules`
- `src/code888.tui.runtimeport.pas`：`RefreshProjectRules` 实现（stat 指纹 +
  core TOML 解析 + fail-soft），`FProjCfgSize/FProjCfgMTime`
- `src/code888.tui.loop.pas`：`PumpProjectRulesRefresh` + 四分支接线
- 测试：`test_loop`（`project rules refresh on permissions`）

## 门测
- `test_loop` **145/0**（+`project rules refresh on permissions`：
  list 先刷新、新规则变为可见、提示条数更新、accept 也先刷新）
- `test_config` 72/0、`test_protocol` 88/0、`test_permission` 136/0、
  `test_agent` 151/0、`test_tui_session` 255/0、`test_tools` 395/0、
  `test_layout` 15/0
- `check-modules`/`check-duplication`/`docs-check` PASS、GEN **3966**、
  `FULL=1 make check` RC=0

## 负向验证（干净红）
去掉四处 `PumpProjectRulesRefresh` 调用 →
`list refreshes project rules first: expected 1, actual 0` 红，
指名道姓说「没有先刷新」。

## 真 tmux 证据（240×50，隔离 HOME/workspace，mock provider）
1. 启动时项目层 1 条 allow → 提示 `project wants to widen 1 rule(s)`
2. **运行期**把项目 config 改成 2 条（手工写文件，模拟用户编辑）
3. 执行 `/permissions accept` → 提示变为 `widen 2 rule(s)`，
   列表正文出现 `[2] allow Exec "cargo publish"`
4. `cargo publish` 在整屏抓屏中出现 12 次

修复前同一条链路：项目改到 2 条后界面仍显示 1 条，`cargo publish`
**从未出现**。

## 观察项
- 只覆盖**项目层**权限规则。用户层 / 环境变量的变更仍不热生效——那属于
  全量热重载范畴，本轮刻意不做（见「为什么不做全量」）。
- 只在 `/permissions` 被调用时检查，不做后台轮询。若用户改了 config 但
  从不碰 `/permissions`，提示会一直停在旧值。这是刻意取舍：无后台 IO，
  且「用户要看权限时才同步」足够符合直觉。
- 指纹用 `size + mtime(ns)`。同一秒内等长内容改写理论上有漏检可能；实际
  手工编辑几乎不可能命中，且漏检后果只是「这次没同步、下次再看」，不会
  误放行。

## 纪律
先做实测再动手（用真机证明缺陷存在，而不是读代码推断）；负向验证确认
测试有牙齿；fail-soft 方向写明理由（保留旧态 > 当成删除）；比较语义走
既有单源（`PermRuleToStr`）而不是另写一套；`v0.1.0` tag 不动。
