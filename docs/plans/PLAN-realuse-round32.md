# 长期机制第 32 轮（R-B40）：`/permissions` 人类可读条目

## 来源
R-B37 的驾驶舱直接吐内部键：

```
[1] always:writefile:a.txt | /permissions clear <n|all>
```

这有三个问题：

1. 用户看不出 `always:writefile:` 是什么——它既是实现细节又是英文小写；
2. `exec:git` 与 `always:writefile:a.txt` 混在同一列表里没有形状差异；
3. 删除回执同样吐原始键（`permissions: removed always:writefile:a.txt`）。

用户看到的是「我批准了什么」，不是「键值对」。

## 设计
新纯函数 `tui.port.TuiPermissionEntryText(AKey)`：

| 键形 | 展示 |
|---|---|
| `exec:<prefix>` | `Exec · <prefix>` |
| `always:<tool>:<scope>` | `<Tool> · <scope>` |
| 其他/未来键形 | 原样（不猜） |
| 空键 | `''` |

工具名按已知表做展示名映射（`writefile`→`WriteFile`、`readfile`、
`listdir`、`applypatch`、`grep`、`glob`、`fetchurl`），未知保持原样
（MCP `mcp__demo` 之类不硬造名字）。

`TuiPermissionsNote` 用该函数渲染每条，`[n]` 序号与 clear 索引不变；
`/permissions clear <n>` 的回执也走同一函数，列表与回执口径一致。

## 为什么不是「把键改成可读键」
键是审批表的匹配标识（`ApprovalStoreHas` 精确比对），改键会破坏
R-B33/R-B36/R-B38/R-B39 的沉淀与命中。展示层转换是唯一安全位置：
存储不变、匹配不变、只改人看到的字。

## 四家对照（实现不 `uses` 对照仓）
- **opencode**：权限项展示为「动作 + 范围」（`bash: git *`），不显示内部
  rule id。
- **codex**：approval overlay 展示命令/路径正文，规则内部 id 不上屏。
- **grok-build**：permission view 展示命令高亮 + 范围，不展示存储键。
- **deepseek-harness**：approval card 的 `subject`/`detail` 是结构化人类
  文案。
结论：内部键是存储层概念，展示层必须翻译。

## 改动文件
- `src/code888.tui.port.pas`：`TuiPermissionEntryText` + `TuiPermissionsNote`
  改用该函数
- `src/code888.tui.runtimeport.pas`：clear 回执用人读条目
- `tests/tui/test_session.lpr`：条目映射矩阵 + 「原始键不泄漏」断言

## 门测
- `test_tui_session` **254/0**（`RB37 permissions console` 加强：5 条映射
  断言 + 「列表不含 `exec:git` 原文」负向断言）
- `test_tools` 395/0、`test_permission` 130/0、`test_layout` 15/0、
  `test_loop` 137/0、`test_phase1` 240/0
- `FULL=1 make check` **RC=0**
- `check-modules` / `docs-check` / `gen-test-count` PASS（不加新 T.Test，
  GEN 保持 3943）

## 真 tmux 证据（120×40，隔离 HOME/workspace，mock provider）
Exec always 保存后：

- `/permissions` → 状态行 `[1] Exec · git | /permissions clear <n|all>`
  （修前：`[1] always:... ` / `[1] exec:git`）
- `/permissions clear 1` → `permissions: removed Exec · git`
  （修前：`permissions: removed exec:git`）

## 观察项
- 展示名表是显式白名单：新增路径类工具要同步加一行，否则显示小写原名
  （可读但不完美）。用「按已知表映射、未知原样」是 fail-soft 选择。
- `exec:<prefix>` 的 prefix 本身来自 `ExecApprovalPrefix`（`git`、
  `docker compose` 等），已是人读形态，无需再翻译。
- 未做分组/分节（按工具聚类）；当前规模（会话内几条）平铺足够，
  真需要时再加分组行。

## 纪律
不放宽功能断言/阈值；真 tmux 只写隔离 HOME/workspace；提交用显式
文件列表；`v0.1.0` tag 不动。
