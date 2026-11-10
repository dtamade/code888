# 全量逐层/逐单元/逐文件审计（进行中）

> 目标（用户）：对 `[项目]` 逐层、逐单元、逐文件完整审计与优化；任何单元不跳过；
> 每文件实际检查并处理完才进下一个；充分理解上下文、优先复用/统一/完善已有能力、
> 避免重复实现；以模块化/性能/高级感/复用度/稳定性/完整性持续优化；发现问题直接
> 修复并验证；不机械重构、以当前框架整体最佳形态为准；**100% 覆盖**、进度明确。

## 结构与口径（单源，不另造）

- **层定义权威** = `scripts/check-modules.sh` `layer()`（与 `docs/module-registry.md`
  / `docs/plans/layer-mapping.md` 对齐）：
  - **L0** `code888.protocol*`
  - **L1** `diag/session/provider/config/context/hooks/version/shared`
  - **L2** `workspace/tools`
  - **L3** `runtime/lsp`
  - **L4** `cli/tui/server/promptlib`
- **文件集** = `src/*.pas`（平铺，unit 名 = 文件名）；按 `layer()` 升序 + 字典序推进。
- **规模实测**（2026-11-11）：**328 文件 / 207,505 行**；
  L0 5 / L1 47 / L2 42 / L3 32 / L4 202 单元。
- **复用既有门，不写第二套**：`check-modules`（分层+allowlist）、
  `check-followup`（后刀零容忍）、`check-duplication`（重复实现）、
  `check-editor-structure`（结构门）、`bench-check`（性能门，阈值零放宽）、
  `FULL=1 make check` / `release-check`（收口重门）。
- **每文件 5 维结论**：模块化 / 性能 / 复用度 / 稳定性 / 完整性 +
  「框架内已有可复用能力是否用上」。状态 `PENDING → REVIEWED`（无需改动，
  注明依据）或 `FIXED`（附发现+修复+门证）。
- **纪律**：不机械重构、不为凑数改代码；门跑期间不动工作区；重门对应最终 HEAD；
  显式 `git add` + `-F` 提交；`v0.1.0` tag 不动。

## 进度（活表，第一屏即答案）

| 层 | 单元数 | 已审 | REVIEWED | FIXED | 当前文件 |
|---|---|---|---|---|---|
| **L0** | **5** | **5** | **4** | **1** | **DONE** |
| L1 | 47 | 0 | 0 | 0 | `code888.config.pas`（起手） |
| L2 | 42 | 0 | 0 | 0 | — |
| L3 | 32 | 0 | 0 | 0 | — |
| L4 | 202 | 0 | 0 | 0 | — |
| **合计** | **328** | **5** | **4** | **1** | |

## 逐文件记录（按处理顺序追加，一行一文件）

格式：`L层 unit | 状态 | 5 维结论/依据 | 证据（命令输出或文件内容）`

（下表从 L0 第一个文件开始，处理完一个才加一行。）

1. `L0 code888.protocol` | **REVIEWED** | 825 行薄门面：113 处类型/常量重导出 +
   94 个单行 `Result := 子域.X(...)` 转发函数，**94 声明 = 94 实现、零悬空、零
   non-single-line 函数体**（脚本比对）；模块化=物理拆分 types/validate/fold/codec
   已到位、复用度=新代码直用子域（门面仅兼容）、性能=inline/const 原位透传零拷贝、
   稳定性=专属 `test-protocol` 81/0、完整性=无 TODO/FOLLOW-UP（check-followup RC=0）。
   **不机械重构**：门面本身就是「统一已有能力」的正解，无需改动。 | 证据：
   `python3` 比对输出 `declared 94 implemented 94 / declared-not-implemented: [] /
   bodies 94 non-single-line 0`；`make test-protocol` RC=0 `81 passed, 0 failed`；
   `sh scripts/check-followup.sh` RC=0。

2. `L0 code888.protocol.codec` | **FIXED** | 2184 行热路零拷贝解码器。
   **发现（复用度）**：`TryToolCapabilitiesFromJSON` 自持 `JsonParse + Root.IsObject`
   样板，而同单元 1448 行已有 `TryParseRootObject` 公共前奏（已收敛 delta/toolspec），
   属「框架内已有可复用能力没用上」。**修**：加 implementation 段 forward 声明，
   早段消费者改调公共前奏（`AName='capabilities'`，无 Err 出参故忽略 LErr），
   行为逐字不变；`JsonParse` 从 2 处降为公共前奏 1 处 + tool_input 合法性校验
   （后者 core 无「整份只验不建树」公开入口，保留、不造第二套）。
   **补门**：`TestToolCapabilitiesCodecRoundTrip` 加坏 JSON / 根非对象 / 空对象 / 默认值
   4 条负控。其余维 PASS：3 个 `*FromJSON` 全薄转发 `*FromView`、
   `ScanEventEnvelope` Canonical 快路 + Generic 单源、无 TODO/FOLLOW-UP。 | 证据：
   `make code888` RC=0；`make test-protocol` RC=0 `81 passed, 0 failed`；
   `grep TryParseRootObject` = forward + 3 消费点（capabilities/delta/toolspec）。

3. `L0 code888.protocol.fold` | **REVIEWED** | 632 行流折叠纯函数。
   **不机械重构的 2 个判断**：① 4 个 `Ensure*Cap` 同形但绑定不同动态数组，
   Pascal 无零成本泛型/开放数组抽象，收敛会破坏「容量倍增零拷贝」性能设计
   （`BuildNextCap` 单源已统一倍增策略）；② `ApplyStreamDelta` 与
   `ValidateStreamDelta` 两处 `case D.Kind` 均无 else，但 `TStreamDeltaKind`
   当前 7 值封闭且两处对称、门测全绿，加 else 会改「软检」语义且无触发路径
   ——记为「未来加 kind 须同步两处」，不为假设加防御。其余维 PASS：
   `JoinSegs` 单次 SetLength+Move O(total) 实测、7 种 kind 全覆盖 +
   `ValidateStreamDelta` 前置 + 终止态守卫、5 个测试套件共用同一路径
   （注释「禁止测试内重实现」属实）、无 TODO/FOLLOW-UP。 | 证据：
   `make test-protocol` RC=0 `81 passed, 0 failed`；`check-followup` RC=0；
   `grep 'case D.Kind of'` = fold:458 + validate:314 两处对称。

4. `L0 code888.protocol.types` | **REVIEWED** | 1213 行最底层（零 code888 依赖）。
   10 组 `*ToStr`/`TryStrTo*` 枚举编解码成对、round-trip 门测覆盖（1275-1385）；
   `Try*OfView` 只给事件/消息热路需要的 5 个枚举（PartKind/Role/Phase/ToolStatus/
   BodyKind），StreamDeltaKind 等走 DOM 路径——**有意非全量，不机械补 View 版**
   （无热路需求，补了是半成品）。文本环 `UnknownRoleText` 定义于 types、
   codec:1632 直取（零重复手写）；`kJsonParseErrorText` codec 单源。
   无 TODO/FOLLOW-UP。 | 证据：`make test-protocol` RC=0 `81 passed, 0 failed`；
   `check-followup` RC=0；`grep UnknownRoleText` = types:359/676/861 + codec:1632。


## 机器清单

全量 328 行的 `layer/unit/file/lines/status` 见 `scripts/audit-manifest.tsv`
（本仓内单源，随进度更新 status 列）；临时快照在
`~/.cache/gotmp/opencode/audit-manifest.tsv`，不进仓库。
