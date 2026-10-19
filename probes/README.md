# probes/ — 一次性探针与测量脚本

约定：

- 本目录放一次性/专用的探针与测量脚本（`.lpr` 真机探针、`.sh` 压测/时序探针）。
- **CPU 负载一律用 `./spin-load.sh`，禁止手写 `for i in $(seq 1 N); do yes >/dev/null & done`。**
  裸 `yes` 循环在控制 shell 被后台化/杀掉时不会执行结尾的 `kill`，残渣会持续吃满整机
  （2026-10-17 曾累积 510 个 `yes`，loadavg 556，拖垮隔壁 codehub888 的 A/B 探针）。

```sh
probes/spin-load.sh 60 600                    # 60 个 spinner，最多扛 600s 后自动全退
probes/spin-load.sh 380 3600 -- build/bin/test_session   # 负载下跑命令，退出码透传
probes/spin-load.sh --reap                    # 精确回收带 spinload-yes 标记的残渣
```

安全保证：每个 spinner 包在 `timeout DURATION` 里（父进程被 `kill -9` 也会到时自灭）、
trap 覆盖 EXIT/INT/TERM/HUP、标记 `spinload-yes` 精确回收不误伤。

## TUI 退出/卡死探针（R837 收编）

```sh
probes/spin-load.sh 60 600 -- python3 probes/tui_round81_exitprobe.py 12 mainload
```

`tui_round81_exitprobe.py`（原 R836 诊断期 `/tmp/r81repro.py`，内容一致收编）：按 smoke round8.1
相位表（hello / home-X / end-! / Enter / `/quit`）对 `build/bin/code888 tui` 跑 N 轮，逐轮打印
`exited rc/lat/rd/td`；未退出时快照 `/proc` + eu-stack 再探 `/quit`、Ctrl+C，仍需 kill 则记 `HUNG`
并留 `/tmp/<tag>reproN.raw|diag`，末行 `RESULT: ok/N clean exits`。加压一律经 `spin-load.sh`。

## 协作视图探针（T-61 收编）

```sh
probes/worktrees_probe.sh            # 缺省目标＝本仓；也可传 repo-root
```

验证 `scripts/worktrees.sh` 的契约：在一次性 fixture 仓（主仓 + 分支 worktree + detached worktree +
未跟踪文件）上逐项断言 `repo/wt/wip/sum` 记录形状与 `-uno` 过滤，再验边界（显式缺仓 rc=1、
非法 `--max-wip`/未知 flag rc=2、`--help` rc=0）、截断与 `--all`、真实仓的**只读性**
（跑前后 `git status --porcelain` 逐字节一致）与耗时（≤2 s），末行 `RESULT: pass=N fail=M`。

## core 检出解析探针（T-01/T-02 收编）

```sh
probes/core-resolve-probe.sh         # 缺省目标＝本仓；也可传 repo-root
```

验证 `scripts/core-resolve.sh` 的解析顺序（候选参数 → 显式 `NEXTPAS_CORE` → 专用 main 血缘检出 →
sibling → 纵深回退）、判据（纯存在性，与 Makefile `$(wildcard)` 同序）、输出契约（stdout 恰一行
绝对路径且已规范化）与只读性；并在真实仓上断言 **`make -n check-core` 展开的 `$(NEXTPAS_CORE)`
与解析器输出逐字节相同**（脚本侧与构建侧单一语义）。fixture 用假 app 树逐级加候选检出验证
「专用检出胜 sibling」与「缺 `src` 不算命中」，末行 `RESULT: pass=N fail=M`。

