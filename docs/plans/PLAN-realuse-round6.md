# 长期机制第 6 轮（状态行截断按显示列 + 省略标记）

## ① 真 tmux 观察（本地 mock、零真端点、零仓库写入）
`~/.cache/gotmp/opencode/ru6-observe.py` + `realuse-r6-screen.txt`：
隔离 HOME 起真 tmux TUI，mock 返回**普通文本问答**（不返 tool_call，
零 step-limit 刷屏），采集首屏 / 提交 / 一轮回复 / 两轮回复四时点。

屏上抓到（真人角度）：
1. 首屏两行 `warning:` stderr（`tmux-no-dcs` / `permission.profile`）——
   四家对照过，是**刻意设计**（`tui.launch` 进 alt screen 前写 stderr、
   退出后留 scrollback，不占 TUI 帧），**非缺陷**；本轮不动。
2. 普通文本 + 代码块渲染正常（列表、```pascal fence 原样显示——本仓
   不做通用 markdown 渲染，与四家纯文本策略一致，非本轮靶子）。
3. **状态栏尾部 `… ws=unavailable mode   ▍`**：`model=mock` 被砍成
   半截 label `mode`。**真产品缺陷，本轮靶子。**

深挖根因（确定性、非审美）：`statusbar.RenderLine` 用
`FLine.Truncate(LKeep)` **按字节**裁，而 `LKeep = LAvail - 7` 的 `LAvail`
是**显示列**——字节/列量纲混用。R-B12 刚把中文 banner（`✖ 1 工具失败 ·
action: …`）放上状态栏、工作台后缀 `kWBSuffix` 也含中文，窄屏超宽时
按字节裁会**撕开 UTF-8 汉字**；且 `view.status.RenderBody` 把
`ABodyLen`（字节）当**列**用，既判 cursor `▍` 显隐、又当 shimmer band
的字节偏移——中文/`…` 让字节 ≫ 列，cursor 误判消失、shimmer 从汉字
中间起笔写乱码。

## 四家对照（2026-11-11/12 只读）
| 仓 | 截断/省略 | 借鉴/拒绝 |
|---|---|---|
| opencode | `truncated-text.tsx` 检测 `scrollWidth > clientWidth` + CSS `text-overflow: ellipsis` | **借**：超宽必须显式标记（省略号），不能悄悄留半截 |
| dsh | API 结果 `truncated: boolean` 明确标记 | 借「截断态可观测」 |
| codex / grok-build | 纯文本输出，无状态行富渲染 | 本仓按 grok 状态行单源 |
| **本仓现状** | `view.status` 已有 core `TruncateToWidth`（`SessionViewFollowClip` 在用）、R-B6 有 `…` 惯例、`remediation.md` T3.8 规划「截断 helper 单源」——但状态行截断路径**没复用**，三处各砍各的 | 缺口 |

裁决：**按显示列整字素裁剪 + 明确 `…` 省略标记**；算法单源复用 core
`nextpas.core.text.width`（`StringDisplayWidth` + `TruncateToWidth`），
不新建 `TuiEllipsize`（`remediation.md` 规划仍待专项，本轮不摊）。

## 失败优先门（先红）
`tests/tui/test_session.lpr:TestStatusLineClipByDisplayColumns` 直驱
`SessionViewStatusTruncated`：
- 中文窄宽（20 列）→ 结果必须是**合法 UTF-8**（`UTF8IsValid`）+ 含 `…`；
- ASCII 超宽 → 含 `…`、不含裸半截 `012`；
- 短文本 / 短 CJK → 逐字节原样（零扰动负控）。
实现前 **245 passed / 1 failed**：`CJK narrow clip stays valid UTF-8:
✖ 1 工具<乱码>`（屏证据同款撕字节）。

## 落地（R-B13，一次一模块、复用优先、零跨子域边）
- **A 单源纯函数** `view.status.SessionViewStatusTruncated`：按显示列
  `StringDisplayWidth` 判超宽；超宽则 `TruncateToWidth(AText, LKeep-1) + '…'`
  （`…` 占 1 列）；不超宽逐字节原样（稳态零分配）。
- **B 生产热路径** `statusbar.RenderLine`：删 `FLine.Truncate`（字节硬砍）；
  稳态 `StringDisplayWidth(PByte(view), len)` 零分配判宽，超宽才复用 A
  重建 FLine（非稳态允许一次分配）。**零新增 code888 边**（statusbar
  已 uses view.status），仅加 core `nextpas.core.text.width`。
- **C 同语义面** `statusproc.StatusResolve`：feature 域**不能** uses
  session 域（`check-modules` `TUI-SUB-DEP` 红线，181–184 行），故就地
  复用同一 core 算法源（`StringDisplayWidth` / `TruncateToWidth` + `…`），
  语义漂移由 `test_statusproc` + `test_session` 双门夹住；同步更新既有
  断言 `'012'` → `'01…'`（同预算、更正确，非放宽）。
- **D 同源量纲修复** `view.status.RenderBody`：`SetStringP` 返回**实际
  写入列数**（按字素推进、零分配），cursor 显隐/位置与 shimmer band 全
  改用列量纲；shimmer 改 `SetStyle(TRect.Make(...))` 按**列区间**上色，
  不按字节偏移重写字串（保留字素、汉字不被切坏）。这是 B 暴露出的既有
  同源 bug，一并根治，不留半成品。

## 证据
- `make code888` RC=0；`test_tui_session` **246/0**（RB13 腿绿 +
  `status animation (M13 S16b)` 恢复绿）；`test_statusproc` **27/0**；
  `check-modules` PASS（edges=3223 registered=3223 dead=0）。
- **真 tmux 复验**：状态栏 `… ws=unavailable mode` →
  `… ws=unavailable mod…`（明确省略标记，不再半截 label）。
- **负控**（全部 RC=0 零回退）：R-B7 权限拒 banner
  `check_failure_visibility.py`；R-B10 ws note `check_tui_ws_note.py`；
  R-B8 无 SSL 日志 `check_tui_no_ssl_log.py`；R-B9
  `check_bench_repeat_best_of.sh`（`S3 thr<=20000 unchanged`）。
- `docs/tui/CONTRACT.md` leaf 两层契约同步（按显示列 + `…`）。

## 观察项（登记不摊，等真实使用再开刀）
- `remediation.md` T3.8 `TuiEllipsize` 单源：状态行部分已由本轮以 core
  算法源落地；页头/页脚/`TuiEllipsize` 统一包装仍待 T3.8 专项。
- 首屏 stderr 诊断（`tmux-no-dcs` / `permission.profile`）：刻意设计，
  非缺陷，不动。

## 纪律
不改阈、不放宽断言、零公网、零真 key、`v0.1.0` tag 不动。
