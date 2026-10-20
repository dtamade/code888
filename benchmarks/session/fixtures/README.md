# benchmarks/session/fixtures — 会话夹具（合成，可复现）

本目录只放**生成物与指纹**：入库的仅 `README.md` 与本目录 `*.manifest.json`；
数据体 `session-*.jsonl` 由 `.gitignore`（`benchmarks/session/fixtures/*.jsonl`）挡在仓外，
绝不提交 ~11 MB 级夹具。夹具全部为**合成数据**，不来自任何真实用户会话。

## 夹具矩阵

| 夹具 | 事件数 | 字节 | 行数 | 用途 |
|---|---|---|---|---|
| `session-1k.jsonl` | 1,000 | 173,207 | 1,000 | 冒烟/小窗 |
| `session-10k.jsonl` | 10,000 | 1,731,750 | 10,000 | 中档标定 |
| `session-63k.jsonl` | 63,000 | 10,911,030 | 63,000 | S1 门（对齐实测会话规模） |
| `session-100k.jsonl` | 100,000 | 17,319,566 | 100,000 | 上界/线性校验 |
| `session-1m.jsonl` | 1,000,000 | ≈173 MB | — | 巨型，`BENCH_BIG=1` 才生成 |

63k 夹具指纹（`session-63k.manifest.json` 同步记录）：
`sha256=d72da3c4caee679203ee8d6d0fa98cfbbe785e607cc77e0a5bf07114ddb746d2`。

## 复现

一键（编译 + 缺夹具即生成 + 跑基准，结果落 `build/logs/bench-session-open-<ts>.log`）：

```sh
sh benchmarks/session/run_bench_open.sh 63k            # 冷开 + 追加重开
sh benchmarks/session/run_bench_open.sh 1k,10k cold   # 表驱动，自选 size/case
BENCH_BIG=1 sh benchmarks/session/run_bench_open.sh 1m cold
```

手工生成单个夹具（确定性：同 seed+count 字节一致 ≥60k 事件数秒级）：

```sh
build/bin/gen_session_fixture benchmarks/session/fixtures/session-63k.jsonl 63k --seed 20261019
```

生成器 CLI：`gen_session_fixture <dir-or-file> <event-count> [--seed N] [--profile P]`；
count 支持 `63k`/`1m` 后缀；目录目标会同时写 `events.jsonl` 与 `meta.json`。

## 事件构成（默认画像 `default`）

真实事件 envelope（与 `code888.protocol.codec` 的 `EventToJSON` 同键序：
`{"id","ts","source","kind","payload"}` + `\n`），payload 覆盖 fold 全分支：

- `message_appended`（有/无 `phase` 交替；`parts[{kind,text}]` + `budget`）
- `session_state`（Preparing/Inferring/Completing/Idle 循环，`Pos('Terminated')` 分支可用）
- `user_message_queued` / `user_message_promoted`（真实会话的主成分）
- `meta_compacted`（`{"kept":N,"dropped_hint":M}`）
- `checkpoint_rolled_back`（`checkpoint_id/label/drop_messages/kept/fs_restored/git_restored`）
- `workspace_changed`（`bind`/`unbind` + `worktree_id`）

每 8 事件一个回合（queued → Preparing → promoted → 用户消息 → Inferring → 助手消息 →
Completing → Idle），标记事件按固定相位插入（`default`：workspace_changed 每 23、
checkpoint_rolled_back 每 31、meta_compacted 每 10、unbind 每 37；相位由 seed 派生）。

形状标定（对照实测会话，**只读参照、绝不进门**）——量级与每类均字节对齐：

| 指标 | 实测会话（63,928 行 / 11,420,001 B） | 本夹具 63k（63,000 行 / 10,911,030 B） |
|---|---|---|
| 平均 B/行 | 178.6 | 173.2（−3%） |
| session_state | 32,156（50.3%） | 30,721（48.8%），123.0 B/条 |
| message_appended | 16,078（25.2%） | 15,360（24.4%），292.5 B/条（实测 288.3） |
| user_message_queued | 7,847（12.3%） | 7,681（12.2%），154.0 B/条（实测 155.1） |
| user_message_promoted | 7,847（12.3%） | 7,681（12.2%），158.0 B/条（实测 177.6） |

## 画像（`--profile`）

- `default`：标记事件为**形状保真但不缩窗**（`meta_compacted` 的 `kept` = 当前消息数、
  `checkpoint_rolled_back` 的 `drop_messages` = 0）——与真实追加型会话的成本形状一致，
  不给 S1 门引入人为 O(n²) 窗口拷贝。
- `fold-dense`：标记**真实缩窗**（每回合 drop 2 条），用于窗口收缩路径的成本测量。
- `terminated`：末尾追加一条 `Terminated` 的 `session_state`（只读夹具；追加重开用例会
  fail-closed 拒绝写入，用于负例）。

## 口径与注意

- **确定性**：生成器不读时钟（时间戳由事件序号推导）；同 seed+profile+count 输出字节一致，
  1k 与 63k 均已用双跑 sha256 验证（证据 `build/logs/t16a-fixture.txt`）。
- **manifest 刷新**：改用非默认 seed/profile 或改生成器后，须重跑生成并同步刷新
  `session-<size>.manifest.json` 的 `sha256/bytes/lines/kinds`；默认参数下 runner 自动生成的
  夹具与已登记 manifest 一致。
- **冷开语义**：`bench_session_open` 的 “cold” = 本进程从未打开过该会话目录（夹具经
  CopyFile 进独立目录，页缓存温热），不是磁盘冷读；prep 在计时窗口外并单独上报
  `prep_ms_total`。基线数字见 `build/logs/t16a-baseline.txt`。
