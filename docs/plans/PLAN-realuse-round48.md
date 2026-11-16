# 长期机制第 48 轮（R-B56）：接受回执不得虚报 + 落盘文件必须是合法 JSON

## 来源
R-B55 之后我检查「保存失败/不生效时会不会仍说成功」，顺着看 `accepted N 条`
的回执怎么算出来的。查出**两个独立缺陷**，都是「自己看不见、用户一定会撞」：

### 缺陷 1：`ProjectAcceptsAdd` 的失败被吞掉
`Add` 在 512 条上限处**静默返回 False**。bridge 三处调用点全部不看返回值：

```pascal
ProjectAcceptsAdd(LNext, LProjectPath, ARules[I]);   // 返回值丢弃
Inc(LAcceptedN);                                      // 却照单计数
```

结果：接受表满了以后，回执照说「accepted N 条」，磁盘一条没加。
用户以为授权成功，实际规则**从未生效**，而且没有任何提示。

`accept all` 分支更直接：`ANote := 'accepted ' + IntToStr(Length(LNeed))`——
连计数都省了，直接报待接受总数。

### 缺陷 2：落盘文件末尾多一个 NUL 字节
`TBytes(ProjectAcceptsRender(AItems))` —— FPC 的 `TBytes(AnsiString)` 强制
转换会把字符串末尾的 `#0` 一起写进文件。

实测：文件 257 字节，JSON 内容 256 字节，末位 `00`。

自测**一直是绿的**——因为本仓的 `ProjectAcceptsParse` 通过 core 的解析器读，
后者容忍尾随 NUL。但这不是合法 JSON 文件：

```
$ python3 -c "json.load(open('project-accepts.json'))"
json.decoder.JSONDecodeError: Extra data: line 1 column 257 (char 256)
```

jq、编辑器、任何别的实现读它都会失败。而 `R-B51` 的契约里写着「文件头已写
`# Delete an entry to be asked again`」——暗示用户可以手改，实际手改工具打不开。

## 修复

### 1. 计数收进单源（`ProjectAcceptsAddMany`）
```pascal
function ProjectAcceptsAddMany(var AItems; const AProject; const ARules;
  out AFailed: Integer): Integer;   // 返回实际新增
```
逐条走 `ProjectAcceptsAdd`（重复/空/越限判据仍在那一处定义），这里只负责
**如实计数**。bridge 三处调用改用它，回执按实际新增条数写。

三种非成功状态在回执里分别措辞，不混为一谈：
- `no longer pending, skipped` —— 用户审阅的规则已被项目删除
- `rejected: accept list is full` —— 表满，真的没写
- `already accepted` —— 重复，无变化（不是错误）

### 2. 写盘用 `StringToBytes`
生产其他写盘点（`session.core` / `session.checkpoint`）用的都是
`StringToBytes`，这里对齐。

## 改动文件
- `src/code888.workspace.permission.accepts.pas`：`ProjectAcceptsAddMany`；
  `Save` 改 `StringToBytes`（+`uses nextpas.core.bytes.ops`）
- `src/code888.tui.runtimeport.pas`：三处 `Add` 改为检查返回值 / 用 `AddMany`，
  回执按实际新增计数，新增 `LCapped` 措辞
- 测试：`test_permission`（`RB56 add failure observable` /
  `RB56 add many counts` / `RB56 full table never lies` /
  `RB56 file bytes are clean`）

## 门测
- `test_permission` **140/0**（+4 条 RB56）
- `test_config` 72/0、`test_protocol` 88/0、`test_agent` 151/0、
  `test_tui_session` 255/0、`test_tools` 395/0、`test_layout` 15/0、
  `test_loop` 146/0
- `check-modules`/`check-duplication`/`docs-check` PASS、GEN **3971**、
  `FULL=1 make check` RC=0

## 负向验证（两处，均干净红）
1. `AddMany` 改成不看返回值、全计入 added →
   `two added: expected 2, actual 3` 红
2. `Save` 改回 `TBytes(...)` →
   `no NUL byte in the written file: expected 0, actual 1` 红

## 真 tmux 证据（240×50，隔离 HOME/workspace，mock provider）
正常路径（未满表）：
- 回执 `permissions: accepted 2 project rule(s)`
- 磁盘 2 条，与回执一致

落盘洁净性：
- `xxd` 末尾 = `...}]}`（此前是 `...}]}` 后跟 `00`）
- `python3 -c "json.load(...)"` 直接成功，`entries = 2`
- 修复前同一份文件报 `Extra data: line 1 column 257`

## 观察项
- **满表时的回执在真机屏幕上没抓到**：`CopyHint` 只有 2 秒，且会被后续
  状态写覆盖。该路径由门测 `RB56 full table never lies`（回执计数与落盘
  条数一致性）覆盖，真机只确认了「磁盘确实一条没加（512→512）」。
  如实登记，不写成「已真机验证回执」。
- 512 条上限本身仍是硬限。当前没有「清理旧条目」入口（只有逐条/全部
  revoke）；积满后只能先撤销。这是既有设计，本轮未改，但回执现在会明说
  `accept list is full` 而不是假装成功。
- `ProjectAcceptsSave` 写空表会留下 `{"version":1,"accept":[]}` 文件（R-B52
  的决定）。空文件与空表语义等价，`Parse` 两者都返回空表。

## 纪律
「回执说的 == 磁盘上的」当作不变式写进门测；缺陷 2 属于**自测盲区**
（自家解析器容忍，外部工具不容忍）——这类问题只能靠「按文件格式本身的
合法性去断言」抓住，不能只跑自家 parser；`v0.1.0` tag 不动。
