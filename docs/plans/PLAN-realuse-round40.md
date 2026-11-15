# 长期机制第 40 轮（R-B48）：镜像预检不再因重复键误拒

## 来源
R-B45 给 `ApprovalStoreMirrorAlways` 加了「全成或全回滚」，实现用的是
**保守上界预检**：

```
LNeed := 非always条目数 + 键集非空元素数
if LNeed > 4096 then Exit(False)
```

我在 R-B45 的观察项里写明：这个上界**不去重**，键集含重复时会误拒。

当时的判断是「当前调用方传的是 `ApprovalStoreAlwaysKeys` 输出（天然
去重），不构成实际问题」。这轮把它当正式缺口处理，理由是：

1. API 契约本身不自洽——`ApprovalStorePutAlways` 对同键是**覆盖**（不占
   新槽），但预检按「每个元素一槽」算。同一个函数的两处规则不一致。
2. 误拒的后果是「远端有 3 条授权，本地一条都不同步」——用户看到的是
   镜像失败，而实际容量完全够。
3. 去重逻辑将来一定会被别处复用（MCP/permission 表也可能镜像），
   留一个「只对特定输入正确」的 API 是债。

## 设计：先写副本再判，而不是预算
放弃「先算需要多少槽」的预扫描（真去重是 O(n²)），改成**写临时副本 +
按实际结果判定**：

```
LKeep := EmptyApprovalStore
把非 always 条目搬进 LKeep，每搬一条判一次 > 4096 → Exit(False)
对每个非空 AKeys[i]：
   ApprovalStorePutAlways(LKeep, ...) 返回 False（满）→ Exit(False)
Store := LKeep        // 只有全部成功才提交
```

三个性质同时成立：

| 性质 | 为什么成立 |
|---|---|
| 全成或全回滚 | `Store` 只在最后一步赋值；任何 `Exit` 都丢弃 `LKeep` |
| 重复键不占额外槽 | 由 `ApprovalStorePutAlways` 的覆盖语义决定，与最终写入**同一套规则** |
| 不再有误拒 | 预检消失，判据只剩「实际写入是否成功」 |

副本是局部的，最坏多占一份 4096 条的内存（每条约几十字节），可接受。

## 四家对照（实现不 `uses` 对照仓）
- **codex / opencode / grok-build / deepseek-harness**：容量类限制都在
  实际插入点判定（插入失败即回滚事务），没有「先估算再插入」的两套规则。
结论：预检与执行用两套规则，必然出现「预检说不超/实际超」或反之；
本仓此前正是后者。

## 改动文件
- `src/code888.protocol.types.pas`：`ApprovalStoreMirrorAlways` 重写
  （删除保守预检，改副本提交）
- `tests/protocol/test_protocol.lpr`：`mirror rollback` 加「4096 个重复键
  应成功且只占一槽」腿

## 门测
- `test_protocol` **86/0**：原有 4097 拒 / 4096 收两腿保持；
  新增「4096 个 `exec:dup` → 成功，always 只 1 条，精确键存活」
- `test_agent` 151/0、`test_tui_session` 254/0、`test_permission` 130/0、
  `test_tools` 395/0、`test_layout` 15/0、`test_loop` 138/0、
  `test_phase1` 241/0
- `check-modules` PASS、`docs-check` PASS、GEN 保持 **3950**
  （只加断言，未加新 T.Test）
- **负向验证**：把实现改回「按元素数预算」（R-B45 的旧行为）→
  `duplicates collapse into one slot` 红；还原绿

## 观察项
- 副本方案在极端输入下（4096 个互异键）会先把它们全写进副本再提交，
  内存峰值约 2×；当前上限 4096，无实际影响。
- 若将来提高上限（如 65536），应改为先排序去重再判，避免 2× 内存。

## 纪律
不放宽功能断言/阈值；负向验证必做；提交用显式文件列表；
`v0.1.0` tag 不动。
