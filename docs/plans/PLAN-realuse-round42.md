# 长期机制第 42 轮（R-B50）：项目层 `permission.rules` 分级放行

## 来源
R-B38 把 `permission.rules` 整键列入项目层禁键，命中即 **exit 3**。
我在 R-B39 之后把它登记为「需策略裁决」，R-B49 收尾时用户要求按我的
建议做完整。

先核清事实（这一步改变了判断）：

```
$ cat <repo>/.code888/config.toml   # 项目层
permission.rules = ["deny Exec \"rm *\""]
$ code888 tui
error: config: permission.rules: denied in project layer
→ exit 3，TUI 根本不启动
```

**不是「静默忽略」，是「配了就起不来」**。团队里一个人加了收紧规则，
其他人 clone 后工具直接不可用，而且错误只出现在 stderr（TUI 用户看不到）。

同时 `permission.rules` 能写 `allow Exec "*"` —— 直接放开等于任何
clone 来的仓库都能废掉用户收窄，也是真实的攻击面。

## 设计：按「收紧 / 放宽」分级，而不是按「谁写的」

`workspace.permission.ClassifyProjectRules(ARules, AAccepted, out AEffective,
out ANeedAccept)`：

| 规则 | 效果 | 处理 |
|---|---|---|
| `deny` / `confirm` | **收紧** | 立即生效，永不询问 |
| `allow` | **放宽**（可削弱用户收窄） | 须出现在 `AAccepted` 里才生效，否则进 `ANeedAccept` |

`AAccepted` 是「用户已显式接受过的规则」清单，按 `Tool + Match` 精确匹配
（`Decision` 必然是 `allow`）。空清单 = 尚未接受任何放宽。

装配点 `BuildDefaultPermissionContext(AProfile, ACfg,
AAcceptedProjectAllows = nil)`：

1. 合并规则（`ACfg.GetStrArray` 已是全层合并结果）→ `LMerged`
2. 用 `config.SetProjectConfigLayer` 登记的项目层路径定位项目层 →
   `GetStrArrayAt` 读**该层**的规则 → `LProject`
3. `ClassifyProjectRules(LProject, AAccepted, LEff, LNeed)`
4. 若 `LNeed` 非空（有未接受的放宽）：
   `Result.Rules := AppendRules(StripProjectRules(LMerged, LProject), LEff)`
   —— 先剔掉所有项目层规则，再把「收紧 + 已接受放宽」按原序拼回，
   保证项目层仍然后置（覆盖用户层，与既有 last-match-wins 一致）
5. `LNeed` 为空 → 走原合并结果（零行为变化）

## 关键实现细节

### 项目层怎么定位
`TConfig` 只知道层链、不知道哪层是「项目层」。方案：
`config.SetProjectConfigLayer(APath)` 全局登记一次（CLI 装配点在
`ValidateProjectLayerKeys` 旁边调），`runtime.env` 读它再
`LayerIndexOf`。**不在权限层猜路径**（猜错会把用户层当项目层）。

### 为什么需要按层取值
`GetStrArray` 返回的是合并后结果，无法区分「这条 allow 是用户写的还是
项目写的」。新增 `TConfig.GetStrArrayAt(AIndex, AKey)`（纯已加载数据、
不触发 IO），直接问该层的 `CoreTConfig.GetStringArray`。

### StripProjectRules 为什么要「每条只剔一次」
用户层和项目层可能写完全一样的一行。逐条配对（`LUsed` 标记）保证
只剔掉属于项目层的那一条，不会把用户层同名规则一起删掉。

### env overlay 仍然关闭
`EnvOverlayAllowed('permission.rules') = False` 保留。理由变了：
env 注入会**绕过「用户显式接受」这一步**，语义上等于静默放宽。

## 四家对照（实现不 `uses` 对照仓）
- **codex**：`approval_policy` 可来自项目层，但危险项仍走 approval；
  项目不能声明「永久允许」类。
- **opencode**：permission ruleset 支持项目级，但 `allow` 与用户交互
  审批打通（不是纯静态生效）。
- **grok-build**：`signed_policy` 项目策略需签名才生效——本仓没有密钥
  分发，不做假签名，改用「收紧免问 / 放宽须接受」的等价分级。
- **deepseek-harness**：approval 策略按来源分层，收紧与放宽处理不同。
结论：项目层规则要能落地（否则协作不可用），但放宽一侧必须有闸。

## 改动文件
- `src/code888.config.pas`：`permission.rules` 移出项目层禁键；
  `TConfig.GetStrArrayAt`（按层取数组；方法不受 D6 顶层函数门禁约束）
- `src/code888.workspace.permission.pas`：`ClassifyProjectRules`、
  `StripProjectRules`、`AppendRules`、`ProjectRuleAcceptText`、
  `SetProjectConfigPath` / `ProjectConfigPath`
- `src/code888.runtime.env.pas`：`BuildDefaultPermissionContext` 增
  `AAcceptedProjectAllows` 参 + 分级装配
- `src/code888.cli.pas`：装配点登记项目层路径
- 测试：`test_permission`（分级 / 剔除追加 / 端到端）、
  `test_config`（禁键表与 env 断言按新语义改写）

## 门测
- `test_permission` **133/0**（+3：`classify project rules`、
  `strip and append rules`、`project rules end to end`）
- `test_config` **72/0**（R-B38 的「禁入」断言反转为「允许」，
  env 关闭断言保留）
- `test_protocol` 88/0、`test_agent` 151/0、`test_tui_session` 254/0、
  `test_tools` 395/0、`test_layout` 15/0、`test_loop` 138/0、
  `test_phase1` 241/0
- `check-modules` / `docs-check` PASS、GEN **3955**
- **负向验证**：把「有未接受放宽时剔除重建」改回「直接用合并结果」→
  `unaccepted allow stripped: expected 1, actual 2` 红；还原绿
- `FULL=1 make check` **RC=0**
- **门禁教训**：首版把 `SetProjectConfigLayer`/`ProjectConfigLayer` 放在
  `code888.config.pas` 作顶层函数，被 D6 冻结门（`check-duplication` #11）
  拦下——该单元新增顶层函数必须同步 CONTRACT + focused-gate + 白名单。
  没有选择扩白名单（冻结单元应保持冻结），而是把登记点移到
  `workspace.permission`：**「哪一层算项目层」本来就是权限语义，不是
  配置格式语义**，归属更正确；`GetStrArrayAt` 作为 `TConfig` 方法不受
  该门约束。

## 观察项
- **UI 接受入口尚未接线**：本刀把分级与装配做完，`ANeedAccept` 目前
  由调用方决定怎么问；TUI 侧「首帧前弹确认台」是下一刀（需先定：
  一次问全部，还是一条一条问）。
- 当前若项目层放宽未被接受，规则会被**静默剔除**——用户看不出「这个
  项目本想放宽 X 但没生效」。下一刀应在状态行或首启提示里显式告知。
- 接受状态目前是调用方传入的内存清单，未持久化。持久化需要定存储位置
  （用户级 config？`<home>/project-accepts.toml`？）与失效策略（项目
  规则变了要不要重新问）——另刀，不夹带。

## 纪律
不自欺：先核实「exit 3 而非静默」这个事实再动设计；负向验证必做；
改既有断言时必须在文档里写明「为什么反转」；`v0.1.0` tag 不动。
