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

**编辑器接入**：`code888 acp` 支持 ACP v1 完整历史恢复；内部语义分页与全量预检保持消息顺序，Zed 1.32.0 已验证 4105 条历史冷启动及续答。load/resume与prompt共用单worker，读循环可处理 `$/cancel_request{requestId}`；load取消返回-32800，fresh owner在全部发送及完成裁决后发布。两遍固定快照保持全量预检与有界发送；单批4096 updates / 4 MiB源字段及编码，整段65536 updates / 64 MiB源字段及编码，WAL前缀64 MiB；具体边界见 [ACP 契约](docs/ide/ACP.md)。

## Quickstart（0.3.0）

**Linux x86_64 一条命令**（引导层做平台检测、下载、SHA256+minisign 验签、安装到 `~/.local`；只打印 PATH 提示）：

```bash
curl -fsSL https://raw.githubusercontent.com/dtamade/code888/main/scripts/install.sh | sh
# 固定版本：
curl -fsSL https://raw.githubusercontent.com/dtamade/code888/main/scripts/install.sh | sh -s -- --version 0.3.0
```

可选 `--prefix` / `--no-modify-path` / `--uninstall`；缺 minisign 时 fail-closed，可显式 `--insecure-skip-verify` 做本地无签名测试。macOS beta 资产未发布时脚本明确 `BLOCKED (external macOS runner)`，不冒充 GA。

> Release 资产仍含外层 SHA256、minisign 签名、CycloneDX SBOM 与 `code888.pub`；包内 `install.sh --from` 保留用于离线/兼容安装。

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
- 增量构建：Make 按目标的 `uses` 闭包跟踪源码。`build/closures.mk` 刷新失败时构建停止；仅缺少目标专属闭包变量时回退到 `CODE888_SRC_ALL`。
- 编译前后如果应用入口、声明的依赖、构建信息或所选 core 发生变化，构建会报错并保留上一份有效产物。等输入稳定后重跑原命令即可。缓存会自动升级，详见[构建与恢复说明 §7](docs/testing.md)。
- 清理分级：`clean` 只清二进制与临时并保留共享缓存（含 `lib`/`lib-bench`/`lib-stress`/指纹/锁）；`purge` 全清需 `FULL=1` 并持锁独占。
- 日常通道：`make test TEST_ONLY=<mod>`、`make test-quick MOD=<mod>`、`make test-parallel MOD=<mod> JOBS=1..8`（编译仍串行）、`make check-quick`、`make bench-quick`（ROUNDS=1..10 重复轮数，默认 1）、`make smoke-quick`、`make stress-quick`（2 进程×5 key，ROUNDS=1..10 重复轮数，默认 1）；非法 `JOBS`/`ROUNDS` 直接失败。
- 脚本节流：`--only`/`--quick`/`--seeds`（1..64）/`--events`（1..5000）/`--cycles`（1..5）子集参数，空输入/超限/缺二进制 `exit 2`；每轮独立临时目录（成功即删、失败保留并打印路径）；输出缓冲 8MB 上限（截断标注）；失败保留证据文件；可复用产物加文件锁（锁内重读去重）。

- unit path 默认 sibling `../nextPas/core/src`（覆盖：`NEXTPAS_CORE=/path/to/nextPas/core`）  
- **测试只认** `nextpas.core.test`；**基准只认** `nextpas.core.bench`  
- **禁止** code888 直链 libgit2 / 平台 HTTP / 厂商 SDK / 第二套 test·bench 框架  
