# version CONTRACT.md

> code888/version — 纯常量单源契约（L2）
> 决策：单源常量（ROADMAP §2 登记）；Truth **source-contract**（四件套 + `make test-version` 全绿）。

## 1. 模块职责

声明产品标识与全仓共享的魔法数字；除 `Code888VersionLine` 外无可执行逻辑。

## 2. 公开表面

```pascal
const
  CODE888_NAME = 'code888';
  CODE888_VERSION = '0.3.0';
  CODE888_PHASE = 'phase6';  // legacy phase tag; 版本线以 CODE888_VERSION/通道为准
  CODE888_* = ...;  // 完整清单见 README §2；以源码为准，本文只定规则不定值
function Code888VersionLine: string;  // 'code888 0.3.0 (dev, <sha>, core <sha>, fpc 3.3.1, <date>)'
function Code888VersionJson: string;   // 同源 JSON（name/version/channel/commit/core_rev/fpc/build_date/dirty）
```

**值权威**：具体数值以 `src/code888.version.pas` 为准；构建身份（commit/core/FPC/日期/通道）由 `scripts/gen-build-info.sh` 生成 `code888.buildinfo.generated.inc`，源码树 `src/code888.buildinfo.inc` 是 unknown 回退。语义分组见 [README §2](./README.md#2-常量家族)。

## 3. 不变量

1. **零依赖**：不 `uses` 任何 code888 / core 单元；无 IO、无全局变量、无初始化节。
2. **编译期**：除 `Code888VersionLine` 外全部为编译期常量；函数为纯字符串拼接。
3. **单源**：消费方禁止本地重定义同义常量（字面量也不行）；改值只改本模块。
4. **有序性**：`MIN <= DEFAULT <= MAX` 系列与 `D1<D2<D3<D4` 千级步进恒成立（门测钉住）。
5. **线程安全**：只读，无状态，任意线程可读。

## 4. 错误契约

无。本模块不抛异常（无输入、无 IO、无解析）。

## 5. Pin 政策

- 每个常量家族至少一个 `T.Test` 条目钉住代表值；改值必须同步改 pin（先红后绿）。
- 新增常量必须附带 pin 条目，否则门测视为不完整。
- 删除常量前必须全仓 grep 零引用（`design-conventions` §6 改依赖纪律）。

## 6. Truth 升格记录

- 2026-09-11：四件套补齐 + `make test-version` 17/17 绿 → Truth 由待定升格为 source-contract；新增 `uses` 解冻，但仍须遵守 §5 与改依赖纪律。
- 2026-10-06：D 章 T2 turn 池帽 + M-memo 备忘录配额 pin 补齐 → `make test-version` 19/19 绿（本轮深查：MEMO 家族零 pin 违反 §5，补 `memo quota pins`；`turn pool cap` 行此前已实现但本文与 focused-gate 未同步，本轮一并回写）。
- 2026-10-16：E-EDITOR2 E2-T1 高亮泵分片步长 `CODE888_TUI_EDIT_HIGHLIGHT_SLICE = 64` 落盘并补 pin（`editor highlight slice pin`）→ `make test-version` 20/20 绿；focused-gate §2 表同步加行。
- 2026-10-17：E-EDITOR 族 pin 补齐（`editor file caps pins (R27)`：文件帽 1MiB / 高亮三帽 512KiB·10000 行·4KiB / 占位阈 4KiB / tab 宽 4 + 全正）；同轮删除 `CODE888_TUI_UNDO_MAX_DEPTH`（全仓 grep 零引用后删，撤销史上限由 core `IInputEditor` 自持 `UNDO_MAX`/`UNDO_MAX_BYTES`）→ `make test-version` 21/21 绿；focused-gate §2 表同步加行。
- 2026-10-17：R28 高亮字节帽**并文件帽**（`CODE888_TUI_EDIT_HIGHLIGHT_MAX_BYTES = CODE888_TUI_FILE_MAX_BYTES`，消灭 512KiB–1MiB「可开面但无升级面」死带）。pin 先红后绿：仅改常量 → 红 `20 passed / 1 failed`（`highlight bytes 512KiB`，`build/logs/r28-test-version-red.log`）→ 改 pin（帽值 1MiB + `no dead band (highlight bytes == file cap)` 等式腿，同套件 +1 腿）→ `make test-version` **21/21** 绿；focused-gate §2 表同步改行（R27/R28）。
