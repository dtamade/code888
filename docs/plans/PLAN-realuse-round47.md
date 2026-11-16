# 长期机制第 47 轮（R-B55）：审阅面板的索引竞态

## 来源
R-B53 加了「授权前审阅」，R-B54 让 `accept` 之前先同步磁盘。两处单独看
都对，合起来却留下一个我自己造的洞：

审阅面板只记**索引**（`'1'` / `'all'`），而接受时会先重读磁盘。面板打开
到用户按 Enter 之间，项目配置若变了——索引指向的已经不是他审阅过的那条。

`accept all` 更糟：**新增的规则会被顺带授权**。

## 实测（修复前）
1. 项目层 2 条 `allow`，打开 `accept all` 审阅面板
2. 面板开着时，配置新增第三条 `allow Exec "rm -rf /"`
3. 用户按 Enter（他审阅的是 2 条）
4. **落盘 3 条**，包括他从没见过的 `rm -rf /`

这正好把 R-B53 的目的抵消掉：审阅面板的全部意义是「你看到的即将变为
已授权」，而这里看到的和授权的不是同一个集合。

## 设计：按原文提交，不按索引

### 载荷形态（`tui.port`）
```
kPermReviewPayloadTag = 'rules'#10
payload = Tag + rule1 #10 rule2 #10 ...
```
- **为什么加 Tag**：形态自识别。不加 tag 就只能靠「非空、非 all、非纯数字」
  推断，那样 `'bogus'` 这类坏载荷会被误当原文提交、静默变成 no-op，破坏
  既有「坏载荷 → 当列出处理」的语义。
- **为什么不靠规则词法判**：`tui.port` 刻意不依赖 `workspace.permission`；
  而且在这里重实现规则语法是第二套解析。

### 接受（`TRuntimeBridge.PermissionsAcceptRules`）
逐条按**原文**在当前待接受清单里查找，找到才写；找不到的（项目删了 /
已被接受）**跳过并计数**，回执里如实说：

```
permissions: accepted 2 project rule(s) (1 no longer pending, skipped)
```

不静默当成功——那也是 R-B53 之后本仓的一贯口径。

### 状态单源
面板只保留**一个** `Payload` 字段（原文形态）。中途我曾同时存 `Pending`
（索引）和 `Reviewed`（原文），结果是负向验证**没红**——因为两个字段等值，
把载荷退回索引形态时测不出区别。字段重复让门测失去牙齿，已合并为一个。

## 改动文件
- `src/code888.tui.port.pas`：`kPermReviewPayloadTag` / `PayloadBuild` /
  `PayloadParse` / `PayloadIsList`（纯编解码）+ 端口 `PermissionsAcceptRules`
- `src/code888.tui.app.pas`：`TTuiPermReviewState.Payload`（合并原两字段）
- `src/code888.tui.session.pas`：`PermReviewOpen/Close/Payload` 收敛到单字段
- `src/code888.tui.session.keyroute.pas`：Enter/y 直接发 `Payload`
- `src/code888.tui.loop.pas`：`efPermissionsReview` 用 `PayloadBuild` 填面板；
  `efPermissionsAccept` 用 `PayloadIsList` 分流（原文 / 索引）
- `src/code888.tui.runtimeport.pas`：`PermissionsAcceptRules` 实现
- 测试：`test_loop`（`permissions review race`）+ 既有断言随新契约更新

## 门测
- `test_loop` **146/0**（+`permissions review race`：面板记下审阅原文、
  期间新增危险规则、Enter 只提交看过的 2 条、`rm -rf /` 仍留在待接受态）
- `test_config` 72/0、`test_protocol` 88/0、`test_permission` 136/0、
  `test_agent` 151/0、`test_tui_session` 255/0、`test_tools` 395/0、
  `test_layout` 15/0
- `check-modules`/`check-duplication`/`docs-check` PASS、GEN **3967**、
  `FULL=1 make check` RC=0

## 负向验证（两轮，第二轮才有牙齿）
1. 第一轮：把载荷退回索引形态 → **没红**。查出原因是 `Pending`/`Reviewed`
   两个字段等值，测不出区别 → 合并为单字段。
2. 第二轮（合并后）：把 Enter 的载荷改成 `'all'` →
   `accept-rules path used: expected 1, actual 0` 干净红。

这条记下来：**负向验证没红，本身就是缺陷信号**——要么测错了，要么设计有
冗余让错误路径仍能通过。

## 真 tmux 证据（240×50，隔离 HOME/workspace，mock provider）
1. 项目层 2 条 `allow`，打开 `accept all` 审阅面板
2. 面板开着时配置新增 `allow Exec "rm -rf /"`
3. 按 Enter
4. 落盘内容 = **2 条**（`npm publish`、`npm ci`），**没有** `rm -rf /`

修复前同样的序列落 3 条。

## 观察项
- 若用户审阅后、按 Enter 前，项目**删除**了他看到的那条规则：该条会因
  「已不在待接受清单」被跳过并计数（回执写明 skipped），不会误报成功。
- 索引形态（`''` / `'all'` / `<n>`）仍保留：面板之外的直接调用（旧测试、
  未来 CLI 面）仍可用。但**面板路径一律走原文**。
- `accept all` 的语义现在是「接受我审阅时看到的那批全部」，不是「接受
  当前所有待接受项」——这是为了消除竞态而刻意收窄。

## 纪律
负向验证没红时不放过（查出字段冗余并合并）；先做真机实测再改；
「看到的 == 授权的」作为不变式写进契约；`v0.1.0` tag 不动。
