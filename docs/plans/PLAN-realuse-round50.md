# 长期机制第 50 轮（R-B58）：安全操作结果常驻 + 已接受列表可读

## 来源
前面四轮（R-B55～R-B57）的真机抓屏里，我反复抓不到权限操作的回执，三次
都归因于「抓屏时机」。这轮把它当缺陷查，量了一次：

**实测（240×50，accept all 后）**
- 连拍 10 帧（间隔 0.15s）：**10 帧都有** `permissions: accepted N ...`
- 隔 3 秒再拍：**0 帧**

回执走 `CopyHint`，TTL 2 秒。也就是「授权了哪些规则」这件事，**3 秒后
屏幕上再也找不到**。用户按 Enter、切走看一眼、回来——已经没有了。

安全状态变更的结果不是复制反馈那种瞬时消息，用户必须能回头确认。

## 缺陷 1：权限操作结果只有 2 秒
### 修法：结果进常驻槽位
R-B52 已经为「待接受提示」建了常驻槽位 `ProjectNote`（无 TTL）。把两者
合成**同一个槽位**是正确建模——它们互斥且有优先级：

```
①最近的权限操作结果（刚做完，用户最想确认「生效了吗」）
②待接受提示（项目想放宽 N 条，待决状态）
两者都空 → ''（零扰动）
```

单源函数 `TuiProjectNoteCompose(ALastResult, APendingCount)`，所有权限路径
统一走 `SyncProjectNote`。

`CopyHint` 仍然照发——它是即时的视觉反馈；常驻槽位负责「事后可查」。
两者并存，各司其职。

## 缺陷 2：已接受列表被状态栏截断，用户无从选择
`/permissions revoke`（裸词）走状态栏，单行按列截断。

**实测**：12 条已接受规则，状态栏只显示 **5 条**（`... filler0…`）。
用户看不到第 6 条以后，就**无法用 `revoke <n>` 定位**，积满 512 条后
等于没法清理。

### 修法：改用可滚动模态面板
与 R-B53 的审阅面板共用同一套解剖，`TuiAcceptedReviewRows` 给完整原文 +
操作提示。

判定下沉为纯函数 `TuiPermissionsRevokeWantsPanel(AArg)`：只有裸词走面板，
`revoke all` / `revoke <n>` 是动作走原路。**可直测**——这一点很关键，见
下面的负向验证。

## 顺带查出并修的两个真缺陷（面板本身）

### 缺陷 3：只读面板的按钮栏写错，且 Enter 真的会写盘
面板是两用的：接受前审阅（Enter 应写盘）与查看已接受清单（Enter **不该**
写盘）。原先两处共用同一句 `Enter/y=接受并写入本机（重启仍生效）`。

在查看模式下这句是错的，而且**按 Enter 真的会触发接受** —— 用户只是想
看一眼已授权什么，结果又提交了一次接受。

修法：状态加 `ReadOnly` 标记，按钮栏按用途分两套；只读模式下 Enter 只关闭、
`y` 被忽略。

### 缺陷 4：滚动条画了，但滚不动
`SessionViewPermReviewRender` 的 `LTop` 恒为 0，而右侧画了 `█` 滚动条。
实测 12 条只露出 7 条，**滑块存在但按键无效**——列了一半等于没列。

修法：加 `ATop` 参数 + `ModalClampOffset` 夹取；键路处理 `↑↓/PgUp/PgDn`
直接改状态（不碰 session，避免键路反向依赖聚合层）。

## 改动文件
- `src/code888.tui.port.pas`：`TuiProjectNoteCompose`、`TuiAcceptedReviewRows`、
  `TuiPermissionsRevokeWantsPanel`、端口 `PermissionsAcceptedRules`
- `src/code888.tui.app.pas`：`efPermissionsRevokeList`；`ProjectNote` 加
  `Top`/`ReadOnly`
- `src/code888.tui.loop.pas`：`SyncProjectNote` + `FPermLastResult`；accept/
  revoke 结果进常驻；`efPermissionsRevokeList` 落地
- `src/code888.tui.session.pas`：`PermReviewOpen` 加 `AReadOnly`；
  `RenderPermReviewPanel` 传 `Top`/`ReadOnly`
- `src/code888.tui.session.keyroute.pas`：滚动键；只读模式 Enter/y 守卫
- `src/code888.tui.session.view.modal.pas`：`ATop` 滚动 + 按用途的按钮栏
- `src/code888.tui.runtimeport.pas`：`PermissionsAcceptedRules`
- 测试：`test_loop`（`permission result persists` / `revoke list panel` /
  `read-only panel keys`）

## 门测
- `test_loop` **150/0**（+3 条 RB58）
- `test_config` 72/0、`test_protocol` 88/0、`test_permission` 142/0、
  `test_agent` 151/0、`test_tui_session` 255/0、`test_tools` 395/0、
  `test_layout` 15/0
- `check-modules`/`check-duplication`/`docs-check` PASS、GEN **3977**、
  `FULL=1 make check` RC=0

## 负向验证（三处，其中一处暴露了我自己的测试缺陷）
1. 结果只写 CopyHint 不写常驻 → `result survives after the copy hint expires` 红
2. 裸词判定恒 False → `bare revoke wants the panel` 红
3. 只读保护去掉 → `readonly enter must not go through the index path either:
   expected 0, actual 1` 红

**第 2 条第一版没红**：我的门测直接发 `efPermissionsRevokeList`，绕过了
app 的分派逻辑，所以改 app 判定根本不影响它——测的是 effect 不是「裸词是否
走面板」。把判定下沉成纯函数后才真正锁住。

这条与 R-B55 那次（字段重复让门测失去牙齿）是同一类问题：**门测必须覆盖
真正会出错的那一层**，否则改坏了也不会红。

## 真 tmux 证据（240×50，隔离 HOME/workspace，mock provider）
1. `accept all` 后 3 秒再抓屏：`permissions: accepted 1 project rule(s)` **仍在**
   （修复前 3 秒后 0 帧）
2. 12 条已接受 → `/permissions revoke`：面板标题 `已接受的项目规则 12 条`，
   按钮栏 `↑↓/PgUp/PgDn=滚动   Esc=关闭（只查看，不改任何东西）`
3. 按 20 次 ↓：正文滚到 `[10]/[11]/[12]`，滑块 `█` 位置随之下移
4. 只读面板中按 Enter：磁盘仍为 12 条，**一条未变**

## 观察项
- 常驻结果只保留**最近一次**（覆盖式）。若要保留历史，需要环形缓冲与
  对应 UI——当前「最近一次」已满足「确认刚才那下」的核心需求。
- `clear`（本会话 always 授权）的回执仍走 `CopyHint`。那是会话内瞬态授权、
  有独立入口 `/permissions` 可随时复查，暂不常驻；若后续发现同样问题再改。
- 滚动只按行/页步进，没有 Home/End。列表上限 512 条，PgUp/PgDn 足够定位。

## 纪律
「抓不到」先当缺陷查，别急着归因于时机——前四轮我三次归因时机，实际是
设计问题；门测必须覆盖真正出错的那一层（第 2 处负向验证没红暴露了这点）；
面板按钮栏必须与实际语义一致，两用面要显式分叉而非共用一句话。
