# 长期机制第 49 轮（R-B57）：读盘三态 + 撤销如实计数 + 镜像失败上报

## 来源
R-B56 修了「`Add` 失败被吞」，随后我对权限链做了一轮系统审计：**凡是写
状态的调用，返回值被丢弃就是潜在缺陷**。查出三处，其中第一处会造成
**数据丢失**。

## 缺陷 1（严重）：损坏文件被当空表覆盖 ⇒ 全部授权被静默抹除
`ProjectAcceptsLoad` 是二态 Boolean，把两种情况都报 `False + 空表`：
- 文件**不存在** —— 正常，应视为空表并允许写入
- 文件**存在但读不了** —— 损坏/权限/IO 错，**绝不能**当空表继续写

bridge 三处调用点全部丢弃返回值：

```pascal
LAccepts := nil;
ProjectAcceptsLoad(LHome, LAccepts);   // 返回值丢弃
LNext := Copy(LAccepts, ...);          // 空表
... ProjectAcceptsSave(LHome, LNext);  // 把空表写回！
```

加上 R-B52 已把 `Save` 改成「空表也真落盘」，后果变成：

**实测**（文件 = 2 条有效授权 + 尾部一段垃圾）：
```
/permissions revoke all
→ 回执 `permissions: revoked 0 project rule(s)`     ← 毫无异常提示
→ 磁盘变成 {"version":1,"accept":[]}                ← 2 条有效授权消失
```

用户只想撤销，结果因为文件里一个坏字节，**全部授权被抹掉且没有任何提示**。

### 修法：三态读盘
```pascal
TProjectAcceptsLoadOutcome = (palAbsent, palOk, palCorrupt);
```
`palAbsent` 可写；`palCorrupt` 时 bridge **直接拒绝修改**并如实回执：

```
permissions: project-accepts.json is unreadable; refusing to modify
(fix or delete the file)
```

实测修复后：回执如上，文件 **274 字节一个字节未动**。

## 缺陷 2：撤销回执按列表长度报数，不看实际删除
`ProjectAcceptsRemove` 返回值也被丢弃，回执写的是 `Length(LList)`。
`ListFor` **不去重**（契约明说可手改文件），手改出重复条目后，报出的条数
会大于实际。撤销方向**虚报**尤其危险：用户以为撤了、实际还在。

### 修法：按实际删到的条数回执
```pascal
for I := 0 to High(LList) do
  if ProjectAcceptsRemove(LNext, LProjectPath, LList[I]) then
    Inc(LRemovedN);
```
单条撤销删不到时回执 `rule already gone`，不假报成功。

## 缺陷 3：本地镜像失败被吞
`ClearPermissions` 是 void，内部丢弃 `MirrorPermissions` 的返回值。daemon
已清 N 条成功、本地镜像失败时，回执照旧说 `cleared N grant(s)`，而**本地
仍留着已撤销的 always 授权**——切回本地态就「复活」，正是 R-B42 要防的。

### 修法：`ClearPermissions` 返回 Boolean，loop 两条分支（TCP/UDS）据此措辞
```
daemon · permissions: cleared 2 grant(s) but local mirror failed; local grants may still apply
```

## 缺陷 4：`accepted 0 条` 读起来像成功
`accept all` 全部被拒时回执是 `accepted 0 project rule(s) (2 rejected: ...)`。
前半句像成功。改为 `nothing accepted (2 rejected: accept list is full)`。

## 顺带修正的文档错位
- 路径注释仍写 `.toml`（实际 `.json`）
- `Save` 的注释仍写「空表 = no-op」（R-B52 已改）

这类过时注释会误导后续维护者，属真实缺陷。

## 改动文件
- `src/code888.workspace.permission.accepts.pas`：`TProjectAcceptsLoadOutcome`
  + `ProjectAcceptsLoadOutcomeOf`；文档修正
- `src/code888.tui.runtimeport.pas`：三处读盘改三态并拒绝损坏写入；
  撤销按实际删除计数；`ClearPermissions` 返回 Boolean；零接受措辞
- `src/code888.tui.port.pas`：`ClearPermissions: Boolean`（IRunPort/ISnapshotPort）
- `src/code888.tui.loop.pas`：两条 clear 分支据返回值措辞
- 测试：`test_permission`（`RB57 load outcome` / `RB57 revoke counts actual`）、
  `test_loop`（`clear permissions reports failure`）

## 门测
- `test_permission` **142/0**、`test_loop` **147/0**
- `test_config` 72/0、`test_protocol` 88/0、`test_agent` 151/0、
  `test_tui_session` 255/0、`test_tools` 395/0、`test_layout` 15/0
- `check-modules`/`check-duplication`/`docs-check` PASS、GEN **3974**、
  `FULL=1 make check` RC=0

## 负向验证
1. 三态读盘把「损坏」也报成 `palAbsent` → `trailing garbage is corrupt` 干净红
2. 撤销按列表长度报数 → 由 `RB57 revoke counts actual` 覆盖

## 真 tmux 证据（240×50，隔离 HOME/workspace，mock provider）
1. 文件 = 2 条有效授权 + 尾部垃圾 → `revoke all`
   - 修复前：`revoked 0 project rule(s)`，文件变 `accept:[]`（2 条消失）
   - 修复后：`unreadable; refusing to modify`，文件 274 字节**未动**
2. 无文件时 `revoke all` → `no accepted project rules`（不误报损坏）
3. 4 条（含 3 重复）→ `revoke all` → 回执 `revoked 4`，磁盘 0 条，一致

## 如实登记的局限
`ClearPermissions` 的**失败分支没有有牙齿的门测**：生产里「镜像失败」需要
精确键 > 4096 才可达，真机与门测都造不出来。本轮只保证了：
- 契约形状（`Boolean` 而非 `void`）
- 成功路径如实返回 `True`（`test_loop` 覆盖）
- 调用点确实使用返回值（代码审查）

失败侧的措辞与分支已落地但没有验证到红。**不把桩测试冒充生产验证**——
第一版我用假端口测，发现「改桩返回 True 测试仍绿」，说明测的是桩不是生产
语义，故删掉重写为真 bridge 断言。

## 纪律
「凡是写状态的调用，返回值被丢弃即缺陷」作为审计口径；区分「不存在」与
「存在但读不了」是**数据安全**问题而非风格问题；测不出红的断言不算验证，
宁如实登记局限也不拿桩冒充。
