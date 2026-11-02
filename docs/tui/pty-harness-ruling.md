# K15 harness 裁决书（tmux / pty 二选一）

> 状态：已裁决（2026-09-29）。结论：**复用 tmux 链**（缺省建议）。
> 前置：remediation K15（开工前裁决）+ K14（本回合已落地）。

## 1. 对照

| 维度 | grok-build `xai-grok-pager-pty-harness`（实读） | codex | opencode |
|------|-----------------------------------------------|-------|----------|
| 后端 | 真 PTY（`pty_e2e/*.rs` 45 YAML 级场景 + mock inference server + env 指向 mock） | tmux `capture-pane`（像素双轨见 K123 注释 `paint_diagram_affordances`） | 无此域（tui 未测真终端） |
| 场景 | per-用例一文件（clipboard/config/queue/persistence/stall…） | 盒角/affordance 三像素 | 无 |
| 成本 | Rust harness 自建（mock server + content controller + turn expectation） | 脚本链（本仓既有 `check-tui-pixels/resize.sh` 同形） | 无 |

性能/UI 维度锚 grok-build：场景粒度（per-场景一 YAML）借 grok；后端不借
（本仓既有 tmux 脚本链已绿，复用零新增依赖）。

## 2. 二选一

| 维度 | A 真 pty（`pty.fork` 自建，如 `smoke_tui.py`） | B 复用 tmux 链（`check-tui-pixels/resize.sh`） |
|------|-----------------------------------------------|-----------------------------------------------|
| 保真 | 高（winsize ioctl + 分块注入 + SGR 鼠标，如 smoke 轮 5/8.7） | 中（capture-pane 文本层，无 SGR 时序） |
| 成本 | 高（每场景一 PTY 进程 + 时序调参，如 8.4b 3.6s settled） | 低（`tmux new-session -d -x W -y H` + sleep + 断言） |
| 现状 | `smoke_tui.py` 32 轮全绿（真 pty 已有，不重建） | `check-tui-pixels.sh` 三尺寸 + `check-tui-resize.sh` 三跳全绿 |
| 维护 | 时序脆弱（loadavg 18-30 下 settled 参数逐轮调） | 稳定（字节断言，无时序） |

## 3. 裁决：取 B（复用 tmux 链）

- 场景库 YAML + harness 脚本走 tmux（与既有双轨同后端，CI 零新增依赖）。
- 真 pty 路（`smoke_tui.py`）保留：交互时序面（SS3 分块/SGR 鼠标/bracketed
  paste）仍由它覆盖，场景库 YAML 注明 `backend: tmux` vs `backend: pty-smoke`
  分工，不重复建设。
- 三证据（stall/teardown/reader 分离）经 tmux 场景 + `tui.loop` 门测覆盖，
  名见 `docs/tui/CONTRACT.md §13`。

## 4. 落点

- `tests/tui/pty/*.yaml`（场景库，覆盖既有三脚本全场景 + 三证据）。
- `scripts/run-pty-scenes.sh`（tmux harness，任一红即停指名场景；捕获为
  0.5s 单拍 + **缺针重捕**（250ms 步进至多 4 次）——共享机负载下启动空帧曾致
  2/59 假红（W7 实测，同场景隔离 3/3 绿），重捕只在会判红时多等，正常时序不变）。
- `scripts/check-tui-snapshots.sh` / `scripts/run-pty-scenes.sh`：`tmux new-session`
  必须带 `-c "$ROOT"` 固定会话工作目录——tmux 缺省沿用 server cwd（本机常驻
  server 在主仓），worktree 门会误跑主仓 `build/bin/*`（R879 收口实测：旧脚本
  在 landing worktree 实际执行主仓探针）。
- `e2e/pty_scene_latency.py` + `make pty-latency`（§4.4 端到端延迟量测单源；
  缺省编辑器四场景 ×5 轮；`editor-type` 带 300ms 粗阈（≈4× 实测中位，只挡
  灾难级放大；真 p50/p99 门在探针内），其余场景量测非门、数字回写 PERFORMANCE §4.4）。
- `Makefile: check-tui-pty` 接入；`docs/tui/CONTRACT.md §13` 冻结名。

## 5. T1.5 场景字段与快速子集（2026-11-02）

场景 YAML 在 `name/backend/size/command/assert` 之外新增两个可选字段（只对
`backend: tmux` 生效；缺省不改变旧场景行为）：

| 字段 | 语义 |
|---|---|
| `exit_code: N` | 命令期望退出码。设置了才检查：harness 用临时脚本在命令后打印 `__PTY_EXIT__=N` 标记，未捕获标记（超时/中止）或值不符即红。**未设置 = 旧场景不查退出码**（常驻/长睡场景如 `stall-long-idle` 仍按缺针重捕）。 |
| `timeout_ms: N` | 单场景超时（缺省 10000；外层 `timeout <s>s`）。到点组杀 → 无标记 → 红。 |

快速子集：`PTY_ONLY="name1 name2"`（空格/逗号分隔）只跑指定场景；`make
check-tui-pty-fast` = `editor-open-first-paint editor-find editor-type`
（3 个编辑器场景，实测 ~6s），已接入 `test-full`。快照门仍跑全量 65 场景。
