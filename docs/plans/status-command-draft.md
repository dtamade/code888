# K103 立项：command 型状态行（状态行域收官刀）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 裁决（2026-09-08）：**已落地转正**——实现为 `code888.tui.statusproc`
> + launch 装配接线 + config 键通道，本文件转档案保留设计过程。

> 三家对照（2026-08-26，三探查代理深读）：grok-build 唯一有 `type=command`；
> codex 无用户 command 型（内置 git/gh 探针先例）；opencode 无（formatter
> 输出丢弃、插件槽位是进程内 JS）。

## 0. 对照事实与裁决

| 设计点 | grok-build | codex / opencode | code888 裁决 |
|---|---|---|---|
| 形态 | type=command **整行替换**（items 忽略） | codex 固定枚举；opencode 无 | **第七段 slCommand 参与 items 混排**——复用刀 40/K102 段集机制，拒造第二形态；偏离理由：grok 二选一因其无段集混排需求 |
| 载体 | 先直接 exec 后 sh -c 回退 + setsid 脱离 | codex app-server exec 抽象 | **统一 `/bin/sh -c`** + core ICommand `.NewProcessGroup(True)`（超时 kill_group SIGKILL 全组已核实在 child.pas:196/690）；拒 ENOEXEC 探测回退（core 无此面、单消费者不反哺；≥1s 间隔下省一次 fork 不可感） |
| stdin | 管道写 JSON payload（schema_version=1） | — | **v1 不喂 stdin**（stNull）——payload 是 wire 兼容负担，需求驱动再开（挂账 D1） |
| env | 继承+移除 BASH_ENV/ENV+COLUMNS/LINES+GIT 加固 | codex GIT_TERMINAL_PROMPT=0 | `.EnvAdd` GIT_OPTIONAL_LOCKS=0/GIT_TERMINAL_PROMPT=0；**COLUMNS/LINES 随 resize 面一起做**（挂账 D2）；BASH_ENV 移除无对应能力（EnvMode 仅 Inherit/Replace/Overlay），威胁增量小（env 源=用户自shell），诚实记录（挂账 D3） |
| cwd | ctx.cwd→repo_root 取存在者 | codex cwd 键控缓存 | ICommand `.Dir(session root)`；root 空→继承进程 cwd |
| 刷新 | interval 从运行结束起算；到点重挂；忙跳过欠账合并；钳 1..86400s；事件驱动默认 | codex 事件驱动无定时器 | **全盘借鉴 grok cadence**；首拉立即（code888 无事件系统，等一个 interval 才有首帧反人类）；config `status_line_refresh` 缺省 10s 钳 1..86400；事件驱动触发挂账（D4） |
| 并发 | 单运行槽 Idle/Running/Superseded/Abandoned + watchdog 30s | codex pending 布尔防重入 | **单槽布尔**（in-flight 见忙跳过）——单消费者场景 watchdog/superseded 属过度工程，挂账 D5 |
| 超时 | COMMAND_TIMEOUT=10s 杀组 | codex 探针 5s/64KB | **10s 锚 grok** + MaxOutput 64KiB（截断视为 runaway 语义同 grok） |
| 输出 | 整包读剥尾换行保 5 行 sanitize（SGR 放行/OSC8 白名单/1024/行） | — | **取首行**（剥转义序列后第一行，TrimRight）——code888 段是单行拼装，5 行块属另一形态（偏离理由记录）；剥转义用本地纯函数 StripEscapeSequences（ParseAnsiLines 是整块终端仿真过重，段粒度只需丢 ESC 序列；多行块视图出现时再切 core） |
| 退出码 | 有输出优先于退出码 | — | 全盘借鉴（`printf ok; exit 3`→ok；空+非零→错误文案） |
| 失败 | `[status line: …]`；poll 失败保留 last-good 连续 3 次才画；不回退 builtin | codex best-effort 静默 | **3 次门锚 grok**（POLL_FAILURES_TO_PAINT）；错误文案段风格 `cmd_err=exit N/timed out/failed`；空输出=空段跳过（既有渲染语义天然一致≈grok「行让出」） |
| 安全 | 用户自配自担+来源限制（远程补丁剥离 ui.status_line） | codex formatter 同自担 | 用户自配自担（三家共识）；code888 无远程配置面故无剥离攻击面，随远程配置立项（挂账 D6） |
| K102 组合 | — | — | `/status command` token 合法（TryParse 第七名）；slmOff 或 items 无 slCommand 时 Pump 不 launch（性能纪律：隐藏≠继续烧进程）；默认段集不含 slCommand（零回归，opt-in） |

## 1. 架构

```text
config(status_line_command/status_line_refresh)
  └─ launch ── Configure ──▶ TStatusCmdRunner (code888.tui.statusproc 新单元)
                               │  决策核注入式（TStatusCmdExecFn 可替换假exec）
                               │  单线程槽 TPlatformThreadRecord（hooks.executor 同款）
                               ▼
loop OnTick ──▶ Runner.Pump(NowSec, Active)          ← 到期且闲→launch；吸收完成结果
            ──▶ ConsumeDisplay(out T) 变更才 True ──▶ Sess.ApplyStatusCommandOutput(T)
                                                      写 AState.Status.CommandSeg
                                                      （K102 reducer 真源纪律）
渲染 ──▶ TuiStatusLineItems case slCommand: LSeg := AInfo.CommandSeg（空跳过）
```

- 生产 exec：`Command('/bin/sh').Arg('-c').Arg(cmd).Dir(root).Stdin(stNull)
  .Stdout(stPiped).Stderr(stNull).NewProcessGroup(True)
  .Timeout(10s).MaxOutput(64KiB).Output`
- 门测：假 exec 注入（interval 门/in-flight 跳过/off 不launch/失败计门/变更去重）
  + 真 `/bin/sh -c echo` 往返一发（facade 接线实证）

## 2. NO-GO 归档（D1–D4 DONE，D5/D6 不做）

> 现状（2026-09-09 D73 收口）：D1 stdin JSON（刀 106）/ D2 COLUMNS/LINES（刀 104）/ D3 BASH_ENV/ENV 移除（刀 106）/ D4 事件驱动即刷（刀 104）均已兑现；D5/D6 + wire/capability 正式 NO-GO，触发条件见下表，本文件即归档家。

| # | 项 | 状态 | 触发条件 |
|---|---|---|---|
| D1 | stdin JSON payload（schema_version=1） | ✅ DONE（刀 106） | — |
| D2 | COLUMNS/LINES 注入 | ✅ DONE（刀 104） | — |
| D3 | BASH_ENV/ENV 移除 | ✅ DONE（刀 106） | — |
| D4 | 事件驱动触发（turn 结束即刷） | ✅ DONE（刀 104） | — |
| D5 | watchdog/superseded 槽位机 | ❌ NO-GO | 多命令段/多实例出现 |
| D6 | 来源限制（远程配置剥离） | ❌ NO-GO | 远程配置面立项 |

## 3. 验收

test_statusproc 新套件（决策核注入式全绿 + 真进程一发）· test_tui_session
扩展（七名解析/slCommand 渲染/reducer '/status command'/off 门）· make test
36 套件 + check-modules + docs-check · reference-codebases 状态行行划销
command 挂账 · ROADMAP §8 登记。
