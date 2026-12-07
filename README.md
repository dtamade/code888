# code888

**Pascal 界旗舰级 AI coding agent 运行时** — 长在 [nextpas.core](../nextPas/core) 上。

**最新发布**：[code888 0.2.0 — Local GA (Linux x86_64)](https://github.com/dtamade/code888/releases/tag/v0.2.0)

```text
code888.*     = agent 语义 + 自写 LLM 协议（旗舰产品）
     ↓ 只 uses facade
nextpas.core.* = 唯一底层能力
```

**原则（详见 [`AGENTS.md`](AGENTS.md) / design-conventions §0）：**

1. 旗舰标准，不做玩具壳  
2. 实现只认 **nextpas.core**（**禁止 FPC RTL**；流用 **`IStream`**，不用 `Classes.TStream`）  
3. 关键设计对照 **codex · opencode · grok-build · deepseek-harness · t3code** 择优  
4. **按模块开发**（一模块一边界一门测；Phase 只是验收打包）

## Quickstart（0.2.0 Local GA）

**从 GitHub Release 安装**（Linux x86_64）：

```bash
VER=0.2.0
BASE="https://github.com/dtamade/code888/releases/download/v$VER"
curl -fsSLO "$BASE/code888-$VER.tar.gz"
curl -fsSLO "$BASE/code888-$VER.tar.gz.sha256"
curl -fsSLO "$BASE/code888-$VER.tar.gz.minisig"
curl -fsSLO "$BASE/code888.pub"
sha256sum -c "code888-$VER.tar.gz.sha256"
minisign -Vm "code888-$VER.tar.gz" -p code888.pub
FRESH=$(mktemp -d) && tar -xzf "code888-$VER.tar.gz" -C "$FRESH"
"$FRESH/install.sh" --from "$FRESH" --prefix "$HOME/.local"
```

> 仓库当前为 private：无 `gh` 凭据时用 `gh release download v0.2.0 -R dtamade/code888`
> 获取资产；owner 将仓库设为 public 后上述 `curl` 可直接使用。

**源码构建**：

```bash
make code888
./build/bin/code888 version
./build/bin/code888 analyze "hello"
./build/bin/code888 doctor --format json
./build/bin/code888 tui
```

首次真 provider 配置、TUI 打开文件/审阅补丁、升级/排障步骤见
[`docs/user/quickstart.md`](docs/user/quickstart.md) ·
[`docs/user/install.md`](docs/user/install.md) ·
[`docs/user/upgrade.md`](docs/user/upgrade.md) ·
[`docs/user/troubleshooting.md`](docs/user/troubleshooting.md)。

## 当前站位

**进度 / 下一刀**：见 [`docs/plans/ROADMAP.md`](docs/plans/ROADMAP.md) **§1.3**（当前站位）/ **§4**（推荐下一刀）；本页不复述模块状态、套件数与 Phase 数字。

## 先读

| 文档 | 用途 |
|------|------|
| [`AGENTS.md`](AGENTS.md) | **开工纪律 / 旗舰 + 对照方法论** |
| [`docs/plans/ROADMAP.md`](docs/plans/ROADMAP.md) | 开发路线图（下一刀） |
| [`docs/design-conventions.md`](docs/design-conventions.md) | §0 双公理 + D1–D37 |
| [`docs/reference-codebases.md`](docs/reference-codebases.md) | codex / opencode / grok-build 对照 |
| [`docs/nextpas-core-bridge.md`](docs/nextpas-core-bridge.md) | 如何 uses core、反哺 |
| [`docs/module-registry.md`](docs/module-registry.md) | 模块 × core facade |
| [`docs/README.md`](docs/README.md) | 文档全图 |

## 构建 / 测试 / 基准

```text
make code888                        # build/bin/code888（增量：指纹命中即毫秒级 SKIP）
make test TEST_ONLY=protocol        # 日常子集（模块过滤；秒级快跑：make test-quick MOD=protocol）
make check-quick                    # 日常静态子集
make bench-quick                    # 日常基准小窗（非门）
FULL=1 make test                    # 全量轻门（收尾/发布，需显式放行）
FULL=1 make test-full               # 全量重门（收尾/发布，需显式放行）
FULL=1 make bench-check             # 全量性能回归门（收尾/发布；BENCH_MIN_MS<300 降档硬拒绝）
FULL=1 make smoke-tui               # 全量冒烟（收尾/发布；日常用 make smoke-quick）
FULL=1 make stress-setmeta          # 全量压测（收尾/发布；日常用 make stress-quick）
FULL=1 make purge                   # 全清（需 FULL=1 并持锁独占；日常用 make clean）
make version
```

### 资源纪律（默认锁死全量，日常走增量子集）

- 全量默认拒绝：`test`（无子集时）/`test-full`/`bench-*`（运行）/`bench-check`/`smoke-tui`/`check-idle-cpu`/`check-server-e2e`/`stress-setmeta`/`check-cancel-feeder`/`e2e-move-changes`/`release-check`/`purge` 无 `FULL=1` 即 `exit 1` 拒绝并打印可用子集命令；`FULL=1` 显式下传子调用（`FULL=$(FULL)`）。
- 增量构建：每个 target 只依赖其传递 `uses` 闭包（`build/closures.mk`，由 `scripts/dep-closure.sh --all` 从 `scripts/uses-graph.sh` 同一张图生成；Makefile `include` 后在源文件/Makefile/生成器变更时自动重生成并重启重读）。指纹 = 该 target 闭包清单哈希（stat 纳秒快筛 + 命中后验全内容哈希） + 选项/编译器版本哈希 + 依赖 HEAD/脏状态/mtime；删文件/换选项/依赖脏/内容漂移全部失效；改动无关源文件不再触发重编。编译+指纹回写同一 `build/.build.lock` 内原子完成（锁内重读去重，SKIP 路径不回写），锁文件不被 `clean` 删除。
- 闭包生成成本：首轮全量约 4–5 s；结构输入未变时自动走 `--prev` 指纹复用（约 0.2–1 s，仅含变更文件的 target 重求闭包）；片段缺失/生成失败回退 `CODE888_SRC_ALL`（正确性优先，绝不静默漏依赖）。
- 清理分级：`clean` 只清二进制与临时并保留共享缓存（含 `lib`/`lib-bench`/`lib-stress`/指纹/锁）；`purge` 全清需 `FULL=1` 并持锁独占。
- 日常通道：`make test TEST_ONLY=<mod>`、`make test-quick MOD=<mod>`、`make test-parallel MOD=<mod> JOBS=1..8`（编译仍串行）、`make check-quick`、`make bench-quick`（ROUNDS=1..10 重复轮数，默认 1）、`make smoke-quick`、`make stress-quick`（2 进程×5 key，ROUNDS=1..10 重复轮数，默认 1）；非法 `JOBS`/`ROUNDS` 直接失败。
- 脚本节流：`--only`/`--quick`/`--seeds`（1..64）/`--events`（1..5000）/`--cycles`（1..5）子集参数，空输入/超限/缺二进制 `exit 2`；每轮独立临时目录（成功即删、失败保留并打印路径）；输出缓冲 8MB 上限（截断标注）；失败保留证据文件；可复用产物加文件锁（锁内重读去重）。

- unit path 默认 sibling `../nextPas/core/src`（覆盖：`NEXTPAS_CORE=/path/to/nextPas/core`）  
- **测试只认** `nextpas.core.test`；**基准只认** `nextpas.core.bench`  
- **禁止** code888 直链 libgit2 / 平台 HTTP / 厂商 SDK / 第二套 test·bench 框架  
