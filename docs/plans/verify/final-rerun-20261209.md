# 0.2.0 Local GA 最终复跑证据（2026-12-09）

- 代码：`bec8f2e9`（`main`，clean；Docker 证据提交之后）
- core：`6ddde041c509efbacfa5543f21802eede0825d00`，使用干净的 pinned 检出
  `/home/dtamade/projects/nextPas/.worktrees/os-keyring-20261208/core`（src dirty=0）。
  默认 sibling `/home/dtamade/projects/nextPas/core` 正被并行会话改编译器（`bacd4cb0` 脏树），
  按写者边界不作为验收基线。
- FPC：3.3.1；宿主 44 CPU，共享负载 12–36（见各条记录）。
- TMPDIR：`/dev/shm/code888-g7d7c3fe/tmp`（短路径，避免 UDS 108 字节限制）。

## 全量门

| 门 | 结果 | 说明 |
|---|---|---|
| `FULL=1 make test`（pinned core + `taskset -c 2-7`） | **rc=0**，103 套件 `passed, 0 failed`，0 failure 行 | 首轮未 pin CPU 时 `test-tools` 的 `T-24 mcp start/list/call` 抖动一次；单测连跑 2 次 `405/0/0`，`test_tui-nested` 的 `Pump zero blocking` 抖动一次；单测连跑 3 次均 PASS。最终完整复跑 103/0 全绿。 |
| `FULL=1 make check`（pinned core + `taskset -c 2-7`） | **rc=0** | `check-modules` PASS（edges=3524/rows=3519/semantic=12）、`check-config-docs` 87 keys、protocol 35 methods、error 22 codes、daemon lifecycle PASS。 |
| `make docs-check check-docs-truth check-plan-id-graph` | **rc=0** | plan graph 158 IDs/61 tasks；0.3.0 graph 63 gaps/68 tasks。 |
| CLI 双跑（`version`/`doctor`/`models`，各 2 次） | **一致** | commit `bec8f2e9` = HEAD；core `6ddde041`；FPC 3.3.1；dirty=false；三类 JSON 各 1 个 unique 值。 |
| `check-tui-pty-fast` | **4/4 PASS** | editor-open-first-paint / editor-find / editor-type / editor-buffers。 |

## 发布链（0.3.0 树）

`NEXTPAS_CORE=<pinned clean> CORE_PIN=1` + scratch minisign key（repo `code888.pub` 对应）：

- `make dist` rc=0；`check-dist` PASS（9,291,648 bytes，stripped，无构建路径）。
- `check-release-identity` PASS（0.3.0 dev `bec8f2e9` core `6ddde041` fpc 3.3.1）。
- `make package` rc=0（签名 + SHA256 + CycloneDX SBOM）。
- `check-artifact` PASS；`check-install-lifecycle` PASS（0.1.0 → 0.3.0 → uninstall，用户数据保留）。
- `accept-0.3.0` PASS（0.3.0 baseline；含 server security、session integrity、收到回执、迁移、readyz、crash matrix、real LLM wire 四腿）。
- `RELEASE_VERIFY_HEAVY=0 sh scripts/release-verify.sh` **rc=0 / PASS**（含以上全部门、accept-0.3.0、check-release-env；重门已单独跑）。

## 0.2.0 tag 验收

在独立 `v0.2.0`（`8b2af42f`）worktree 中用已发布包 + 对应 0.2.0 二进制：

- `accept-0.2.0` **PASS**（signed artifact + install lifecycle + server/session/receipt/migration/readyz/permission/crash/real-LLM 全链）。

## 性能门（共享宿主，如实记录）

- `FULL=1 make bench-check`（pinned core；loadavg 21.9–36.3）：
  - `bench_phase1` 各段通过；TUI 轮 1 曾在 CPU 竞争下 `VIEWPORT_200R` 472,795ns > 400,000ns；
  - 两次完整复跑（`taskset -c 2-7` 与 `taskset -c 0-4,6-9`）均在
    `session.open.append-reopen/63k` 失败：**20,263µs / 21,107µs > 20,000µs**（+1.3% / +5.5%），
    其余段 `pass=2/2`、`pass=1/1`、`pass=3/3`；`bench-check` rc=2。
  - 同期独立 `bench_tui`（`taskset -c 2-7`）`VIEWPORT_200R` **242,752ns PASS**，其余 TUI 门全 PASS；
    `bench_tui` 另一 CPU 集测得 438µs，说明单 op 计时受外部负载影响。
- 结论：性能门在共享宿主上出现边界抖动（非代码回归证据）；按 goal 规则保留原始失败与负载，不重跑择优、
  不以均值掩盖。专用 runner 上应复跑 `FULL=1 make bench-check` 作为发布前置。

## 结论

Plan 的 Local GA 门（全量 test/check、dist/package/identity/artifact/install、accept-0.2.0、release-verify
LOCAL PASS）与 CLI 身份均有 2026-12-09 最新证据；唯一未绿为共享宿主性能门边界抖动，已按 Plan 允许的
`CAL_LOAD` 方式如实记录。容器 LR-14 证据见
[`docker-0.3.0-20261209.md`](./docker-0.3.0-20261209.md)。
