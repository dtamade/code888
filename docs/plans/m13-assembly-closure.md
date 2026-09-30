# M13 装配一致性收口判定（刀 8–14，2026-08-17）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> **状态**：进程存档（收口工作流记录，非权威）。已落地状态以 ROADMAP.md §1.3/§8 + module-registry 为准。
> **主题**：cli analyze / TUI NewBound / server BindEntry **三入口装配语义一致**——config 全键、信任档位、工具面、逻辑根、canonical 防护五个维度全部同源；server 工具面从 cli 暴露；收口过程中发现并修复两处真实缺陷。

## 1. 结论摘要

| 维度 | cli analyze | TUI NewBound | server BindEntry | 同源机制 |
|------|-------------|--------------|------------------|----------|
| config 全键 | `ApplyConfig`（M11） | `ApplyConfig`（M13） | `ApplyConfig`（刀 12） | `TConfig` → `Rt.ApplyConfig`（agent.* 预算/循环/压缩、provider.retry_*、hooks.tool_gate、tools.* 超时/沙箱） |
| 信任档位 | `--profile`/`--sandbox` 旗标 + config（刀 7）；直跑打 warning | `ProfileOverride` + **交互确认**（刀 8，fail-closed 降级 read-only） | `ACfg` + `PermissionProfile` getter（刀 9）；`--tools` 时 warning（刀 13） | 单点 `PermissionProfileFromConfig` → `BuildDefaultPermissionContext` |
| 工具面 | `--tools` 装配（M11） | 常开（M13） | `--tools` 旗标透传（刀 13） | `SetTools(ListToolSpecs)` + 档位同源权限上下文 |
| 逻辑根 | `SetLogicalRoot(GetCwd)`（刀 5） | `FWs.Root` / `FSession.Root` / `FRoot`（刀 5） | `SetLogicalRoot(Sess.Root)`，非空才设（**刀 14**） | `runtime.SetLogicalRoot` 统一设 `FPermCtx`+`FToolCtx` |
| canonical 防护 | 经 SetLogicalRoot（刀 6） | 经 SetLogicalRoot（刀 6） | 经 SetLogicalRoot（**刀 14 随逻辑根装配生效**） | `SetLogicalRoot` 内 `PathRealPath`（core 反哺） |

**判定：三入口装配一致性全闭。** 五维度均落到 `runtime` 同一装配面，无第二套语义。

## 2. 主题范围（2026-08-17 七刀）

- **刀 8**（`20e46f8`）：TUI 信任档位交互确认——`ConfirmTrustedProfile`（y/yes 保留、其余 fail-closed read-only）+ `runtimeport.Create` 增 `AProfileOverride`（构造传入，无窗口期）；门测 phase1 89→90、test_loop 13→14。
- **刀 9**（`dedab7d`）：server.agent 档位注入——`TAgentServer.Create` 增 `ACfg`（不 owns）+ `PermissionProfile` getter + 权限上下文与 cli/TUI 同源；daemon 透传链 6 参；cli `WarnTrustedServerProfile`；test_agent 35→36。
- **刀 10**（`9e9152c`）：smoke-tui quit flake 排查——45+30 轮零复现、退出延迟 p50 4.8ms 证伪「退出慢」；探针化（重发 /quit → Ctrl+C → dump 末屏）+ fd 泄漏修复；测试基建挂账解除。
- **刀 11**（`3990be3`）：M13 空闲 CPU 挂账复核——`scripts/check_idle_cpu.py`（pty + stat ticks，关闸 <0.1%）+ Makefile `check-idle-cpu`；实测 0.000%/0.067%；文档四处置后闭环。
- **刀 12**（`a044943`）：server config 全键 `ApplyConfig`——BindEntry 装配点接线（BindSession 后、工具装配前，对齐 TUI）；test_agent 36→37（`max_rounds=1` + 永远 tool_use provider → CallCount=3）。
- **刀 13**（`27ce9b4`）：M12 S5 工具面从 cli 暴露——`--tools` 旗标透传 server（stdio + daemon 六层链）；warning 语义修正为工具装配时才打；PrintHelp + CONTRACT 同步。
- **刀 14**（本刀）：**收口判定 + e2e 沉淀 + 两处缺陷修复**（见 §3）。

## 3. 刀 14 发现并修复的真实缺陷

### 3.1 cli 退出码覆盖（daemon/schema 正常退出返回 1）

- **机制**：`RunCli` 主 case 尾部有兜底 `Result := 1;`——ccServerLsp 用 `Exit(Result)` 未受影响，但 ccServerDaemon 与 ccServerSchema 用裸 `Result := 0`，case 结束后被兜底覆盖 → **daemon shutdown 优雅关停退出 1、schema 正常生成退出 1**（应为 0）。M12 收口（2026-08-15）未覆盖此路径（当时验证只跑 schema 输出内容与 daemon 进程行为，未断言退出码）。
- **修复**：两处 `Result := 0` → `Exit(0)`（注释说明兜底原因）；门测 test-phase1 TestCliExits +3 断言（schema → 0 / schema --out → 0 / unknown option → 1）；e2e 断言 daemon shutdown 退出码 0。
- **实证**：修前 `server schema` exit=1、daemon shutdown exit=1；修后均 0。

### 3.2 server 工具逻辑根缺口

- **机制**：刀 5（cli/TUI 逻辑根装配）与刀 13（server 工具面开放）合流后，server 的 `SetLogicalRoot` 仍无调用点——`--tools` 开启后 server turn 若执行工具，exec cwd 落**进程 cwd** 而非 session root，与 cli/TUI 语义割裂。
- **修复**：BindEntry 内 `Rt.ApplyConfig` 后、`ApplyEntryTools` 前加 `if Sess.Root <> '' then SetLogicalRoot(Sess.Root)`（空 root=客户端未传 → 保持现状零变化；canonical 防护经 `SetLogicalRoot` 内 `PathRealPath` 随附生效）。
- **验证**：e2e 握手（create root=/tmp）覆盖装配不炸；`SetLogicalRoot` 语义复用 phase1 TestLogicalRootAssembly（runtime 层已有）。

## 4. 验证面（刀 14）

- 门测：13 套件全绿（phase1 90 passed，TestCliExits 内 +3 断言）。
- `scripts/check_server_e2e.py`（新，Makefile `check-server-e2e`）：7 项——stdio warning 语义矩阵 ×3（`--tools`+workspace → warning；无 `--tools` → 静默；无 config → 不误报）+ daemon `--tools` UDS 完整握手（auth → initialize → session/create + session_start → turn/run → status → shutdown）+ shutdown 退出码 0 + daemon 无 `--tools` 回归（静默 + 握手）。
- smoke-tui 28 轮 + check-idle-cpu（硬化后 min 0.067%；脚本改多轮取 min 过滤 tick 量化噪声——30s 实验证 tick 数不随窗口增长，非真实忙）+ check-modules 55 + docs-check 全绿。

## 5. 挂账

**全部清零。** M13 装配一致性三入口（config/档位/工具面/逻辑根/canonical）全闭；M12 server 工具面 cli 可达；smoke-tui quit 时序 flake 已自愈（刀 10 探针化）；无 NEXT。
