# 长期机制第 45 轮（R-B53）：项目层放宽规则的授权前审阅

## 来源
R-B52 的观察项里我登记过「`/permissions revoke` 裸词回执在窄终端常被状态行
宽度截断」。继续查这条时发现它不是展示层小瑕疵，而是一个**授权安全问题**：

`/permissions accept <n>` 原本**直接写盘生效**，唯一让用户看到规则内容的
地方是状态栏——而状态栏是单行、按显示列截断加 `…` 的。一条
`allow Exec "npm publish --access public --tag next"` 在 150 列终端里
只能看到前几十个字符。

用户在「只看到半条规则」的情况下点一下 `accept 1`，得到的是**跨会话、写进
磁盘、重启仍生效**的放行。这比「危险命令隐藏始终允许」更危险：

| | 危险命令 always | 项目层 accept |
|---|---|---|
| 授权范围 | 本会话 | 跨会话（落盘） |
| 下次是否再问 | 每次单次命令仍会问 | 不再问 |
| 用户看到的 | 完整命令行 | 状态栏截断的半行 |

两条都做「按风险分级、别让用户盲点」，那这条必须同样处理。

## 设计

### 分两段：打开审阅 ≠ 执行接受
新增 `efPermissionsReview`，`accept <n>` / `accept all` 先走它：

```
/permissions accept 1
  → efPermissionsReview('1')   ← 只开面板，零写盘
  → 面板（模态，键位独占）
  → Enter/y → efPermissionsAccept('1') → 写盘 + 重装上下文
  → Esc     → 关闭，什么都不做
```

**为什么不分两段就不行**：把「开面板」和「执行接受」合成一个 effect，面板
就永远只是一个提示，写盘已经发生了——又退回盲授权。

### 面板内容（`tui.port.TuiPermReviewRows`）
纯函数，逐条给**完整**规则原文，并写清后果：

```
项目配置 .code888/config.toml 请求放宽以下权限：

  [1] allow Exec "npm publish --access public --tag next"

接受后：写入本机 <code888 home>/project-accepts.json，
重启仍然生效（跨会话持久放行，不是只批准这一轮）。
不接受：这些规则继续被剔除，项目里的收紧规则照旧生效。

随时可撤销：/permissions revoke
```

标题按目标区分：「项目请求放宽第 N 条」/「项目请求放宽 N 条规则」。
始终带 `[n]` 编号——单条时也带，便于用户对照回执里的「第 n 条」。

### 面板是只读的
面板内不做规则编辑。要改规则去改项目的 `.code888/config.toml`——
在那改完会因「项目 + 规则原文」双键失配而重新询问，是本仓已有的正确路径。

### 键位独占（`keyroute.KeyPermReview`）
开着面板时：Enter/y = 接受；Esc = 不接受；**其余键一律吞掉**。
宁可多吞——这是持久放行口，任何漏到底层的按键都可能变相批准。

### 渲染
`view.modal.SessionViewPermReviewRender`，与 doctor 同解剖（标题 + 两道
分隔 + 可滚正文 + 居中按钮栏，四边闭合）。按钮栏直接写后果：
`Enter/y=接受并写入本机（重启仍生效）   Esc=不接受`。

## 四家对照（实现不 `uses` 对照仓）
- **codex**：项目/用户级 approval 持久化前有显式确认面。
- **opencode**：permission always 需要用户主动选择，且作用域可见。
- **grok-build**：`signed_policy` 项目策略签名不通过即拒——本仓无密钥
  分发，用「全文可见 + 显式确认 + 可撤销」达到同等强度。
- **deepseek-harness**：approval 决策持久化且可按请求撤销。

结论：**持久化授权必须在授权前让用户看到完整内容**，不能靠一行摘要。

## 改动文件
- `src/code888.tui.app.pas`：`TTuiPermReviewState` + `efPermissionsReview`
  + `accept` 分派改为先审阅
- `src/code888.tui.port.pas`：`TuiPermReviewRows`（纯正文构造）
- `src/code888.tui.loop.pas`：`efPermissionsReview` 落地（展开正文 + 开面板）
- `src/code888.tui.session.pas`：`PermReviewOpen/Close/IsOpen/Payload/
  RowsText/Title` + `RenderPermReviewPanel` + 渲染序
- `src/code888.tui.session.keyroute.pas`：`KeyPermReview`（独占 + 路由）
- `src/code888.tui.session.view.modal.pas`：`SessionViewPermReviewRender`
- 测试：`test_loop`（审阅不写盘、正文完整、键路 Esc 不授权）

## 门测
- `test_loop` **144/0**（+`permissions review before accept`：
  开面板零接受调用、正文含完整原文/去向/撤销方式/编号、越界不开、
  空清单不开、`all` 列出全部；+`permissions review key route`：
  Esc 不产生接受、其他键不关不批、Enter 才发且载荷正确）
- `test_config` 72/0、`test_protocol` 88/0、`test_permission` 136/0、
  `test_agent` 151/0、`test_tui_session` 255/0、`test_tools` 395/0、
  `test_layout` 15/0
- `check-modules`/`check-duplication`/`docs-check` PASS、GEN **3965**

## 负向验证（两处，均干净红）
1. 让 `efPermissionsReview` 跳过面板直接接受 → `panel opened` 红
2. 让 Esc 也发出接受 effect → `esc must not accept: expected 0, actual 1` 红

## 真 tmux 证据（150×44，隔离 HOME/workspace，mock provider）
项目层 `allow Exec "npm publish --access public --tag next"`（故意长于状态栏）：

1. `/permissions accept 1` → 弹出审阅面板，正文**完整**显示该条规则全长
2. 此时磁盘上 `project-accepts.json` **不存在**（只开面板，零写盘）
3. 按 Esc → 面板消失，磁盘**仍不存在**
4. 再次 `accept 1` → Enter → 磁盘出现文件，权限 **0600**，内容只含被审阅
   的那一条（`npm ci` 未被顺带接受）

截图要点：面板四边闭合、标题 1 行、两道分隔、正文可滚、按钮栏居中，
与既有模态解剖一致。

## 观察项
- 面板不显示「这条规则会影响哪些具体命令」。当前 Exec 规则的语义是命令
  前缀匹配，展示「会影响什么」需要真的跑一遍匹配器——本轮不做，避免给出
  可能过期的推断。规则原文 + 后果说明已经是可核对的充分信息。
- `accept all` 也走同一面板（列出全部）。规则很多时正文会超过一屏，靠
  `ModalGeom` 的可见高度 + 滚动条（右侧 `█`）承载。
- revoke 侧未加审阅面板：撤销是**收紧**方向，误操作不会扩权，且可用
  `accept` 重新授权，故不加阻断（与「危险级才二次确认」同一分级原则）。

## 纪律
负向验证逐条做且红因对齐；真机验证「不写盘」用文件是否存在作硬判据
（不靠抓屏推断）；正文断言直接比对完整规则字符串而不是「包含某个词」；
`v0.1.0` tag 不动。
