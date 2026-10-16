# focused-gate.md

> code888/cli — 单元门测试（Phase 0）

## 目标

验证 CLI 命令解析、分发、退出码及错误处理，确保 cli 正确实现「只解析、只分发、不执行」原则（见 [CONTRACT.md](../CONTRACT.md)、[ARCHITECTURE.md](../ARCHITECTURE.md)）。

本门确保：

- `RunCli` / `PrintHelp` / `TCliCommand` 可编译且语义与契约一致
- 空参、`--help`、`version`、`analyze`、`server lsp` 路径正确
- 用法错误返回 1、成功返回 0、下层退出码透传
- cli **不**直接访问 fs / git / 业务状态

## 前置条件

- 编译工具链可用（FPC / 项目约定编译器）
- 依赖模块（runtime、server）桩函数可用
- 测试环境隔离：不依赖真实文件系统、git 仓库或网络
- 已阅读 `CONTRACT.md` 与 `ARCHITECTURE.md` §7 不变量

---

## 1. 编译测试

### 1.1 模块编译

**TC-COMPILE-001**：cli 模块独立编译

| 输入 | 预期 |
|------|------|
| 编译 `code888.cli.*`（或等价 unit） | 编译成功，无错误 |

**TC-COMPILE-002**：依赖检查

| 输入 | 预期 |
|------|------|
| 移除 `uses nextpas.core.process`（若实现依赖之） | 编译失败，报未定义符号；或静态审查确认仅允许 process |

**TC-COMPILE-003**：`TCliCommand` 枚举完整性

| 输入 | 预期 |
|------|------|
| 检查 `TCliCommand` / `CliCommand` 枚举 | 与 CONTRACT §2 全量一致（含 `ccTui` / `ccServerDaemon` / 会话旗标 `ccResume`/`ccContinue`/`ccSessionId` / 断点四式 `ccBreakpointSet`/`ccBreakpointClear`/`ccBreakpointList`/`ccBreakpointDecide`），无遗漏无冗余 |

---

## 2. 核心功能测试

### 2.1 RunCli 入口

**TC-FUNC-001**：空参数输出帮助

| 输入 | 预期 |
|------|------|
| `RunCli([])` | 输出帮助文本，返回 0 |

**TC-FUNC-002**：`--help` 标志

| 输入 | 预期 |
|------|------|
| `RunCli(['--help'])` | 输出帮助文本，返回 0 |

**TC-FUNC-003**：`version` 子命令

| 输入 | 预期 |
|------|------|
| `RunCli(['version'])` | 输出版本号字符串，返回 0 |

**TC-FUNC-004**：`analyze` 子命令分发

| 输入 | 预期 |
|------|------|
| `RunCli(['analyze', 'src/main.pas'])` | 返回 0（桩成功时）；桩收到 `TCliCommand.Analyze` 与文件参数 |

**TC-FUNC-005**：`server lsp` 子命令分发

| 输入 | 预期 |
|------|------|
| `RunCli(['server', 'lsp'])` | 返回 0（桩成功时）；桩收到 `TCliCommand.ServerLsp` |

**TC-FUNC-006**：`server lsp --stdio` 标志透传

| 输入 | 预期 |
|------|------|
| `RunCli(['server', 'lsp', '--stdio'])` | 返回 0；桩收到 `--stdio`（cli 不解读其语义） |

### 2.2 ParseCommand 解析

**TC-FUNC-007**：解析 `analyze`

| 输入 | 预期 |
|------|------|
| `ParseCommand(['analyze', 'test.pas'])` | 返回 `TCliCommand.Analyze` |

**TC-FUNC-008**：解析 `server lsp`

| 输入 | 预期 |
|------|------|
| `ParseCommand(['server', 'lsp'])` | 返回 `TCliCommand.ServerLsp` |

**TC-FUNC-009**：解析 `version`

| 输入 | 预期 |
|------|------|
| `ParseCommand(['version'])` | 返回 `TCliCommand.Version` |

### 2.3 PrintHelp 输出

**TC-FUNC-010**：帮助含用法行

| 输入 | 预期 |
|------|------|
| `PrintHelp()` | 输出包含 `Usage:` 或 `用法:` |

**TC-FUNC-011**：帮助含子命令列表

| 输入 | 预期 |
|------|------|
| `PrintHelp()` | 输出包含 `analyze`、`server lsp`、`version`、`tui` |

**TC-FUNC-012**：`tui` 子命令分发

| 输入 | 预期 |
|------|------|
| `RunCli(['tui'])` | 解析 → `ccTui`，下层桩收到 LaunchTui 调用返回 0 |

**TC-FUNC-013**：`tui` 会话旗标解析层

| 输入 | 预期 |
|------|------|
| `RunCli(['tui', '-r', '<id>'])` | `-r` 在解析层识别成功（不报用法错误）；ccTui 分支不接收 SessMode/SessId，旗标不向下传递 |

**TC-FUNC-014**：`analyze --format json` 事件流断言（M11 深化）

| 输入 | 预期 |
|------|------|
| `RunCli(['analyze', 'hi', '--format', 'json'])` | 输出为 protocol 编解码的事件流（JSON 数组或行），可被 `DecodeEvent` 逐条解析；final 事件含末条 assistant 文本 |

**TC-FUNC-015**：`--allow/--deny` 解析与冲突（M11 深化）

| 输入 | 预期 |
|------|------|
| `RunCli(['analyze', 'x', '--allow', 'Exec', '--deny', 'Exec'])` | 用法错误（同 class 冲突）→ 1；`--allow` 空集合 = 全拒不变；class 名非法 → 1 |

**TC-FUNC-016**：`doctor` JSON schema（M11 深化）

| 输入 | 预期 |
|------|------|
| `RunCli(['doctor', '--format', 'json'])` | 输出符合 doctor 诊断 schema（core 路径/构建/密钥/层链各字段）；发现问题环境 → 退出 4 |

**TC-FUNC-016b**：`doctor` cost 灰显行（L1-8）

| 输入 | 预期 |
|------|------|
| `BuildDoctorDiag` 直驱 | 8 行；第 8 行 `cost caps`（`Ok=True` 非 `Severe`；行文与 version `CODE888_COST_CAPS_NOTE` 逐字一致：服务端计费不支持，本地换算指 tools） |

**TC-FUNC-017**：`completion` 生成（M11 深化）

| 输入 | 预期 |
|------|------|
| `RunCli(['completion', 'bash'])` | 输出补全脚本，退出 0；`RunCli(['completion', 'fish'])`（不支持 shell）→ 退出 5 |

**TC-FUNC-018**：`worktree` 解析（B154）

| 输入 | 预期 |
|------|------|
| `ParseCliCommand(['worktree', 'list'/'create','feat'/'remove','feat'])` | 返回 0 且命令枚举为 `ccWorktreeList`/`ccWorktreeCreate`/`ccWorktreeRemove`（Rest 携带 name/id）；未知子命令与裸 `worktree` → 1 |

**TC-FUNC-019**：`worktree` 真仓端到端（B154）

| 输入 | 预期 |
|------|------|
| 真仓 cwd 下 `RunCli(['worktree', 'list'/'create','feat'/'remove','feat'])` | 全 0（`created <id> <path>` / `id  path` 行 / `removed <id>`）；`remove ghost` 未知 id → 1 |

**TC-FUNC-020**：`worktree` 非仓 fail-closed（B155）

| 输入 | 预期 |
|------|------|
| 非 git 目录 cwd 下 `RunCli(['worktree', 'list'/'create','x'/'remove','x'])` | 全 1（装配单点统一失败面，不透 lifecycle） |

**TC-FUNC-021**：`worktree` 树内启动归一主仓（B158）

| 输入 | 预期 |
|------|------|
| 托管树内 cwd 下 `OpenWorktreeLifecycle` / `GitMainRoot` | 根=主仓根（common-dir 归一；`list` 可见全表，`create` 落主仓注册表）；主仓自返；非仓回空 |

**TC-FUNC-022**：`worktree create` 重复旗标 strict 拒绝（B161）

| 输入 | 预期 |
|------|------|
| 真仓 cwd 下 `RunCli(['worktree','create','x','--ref','HEAD','--ref','HEAD'])` / `--materializer` 重复 | 全 1（对齐 `--profile` 先例；last-wins 静默覆盖是 bug） |

**TC-FUNC-023**：`worktree create` 显式空值 strict 拒绝（B162）

| 输入 | 预期 |
|------|------|
| 真仓 cwd 下 `RunCli(['worktree','create','x','--ref',''])` / `--materializer ''` | 全 1（显式空≠缺省：缺省 `--materializer` 为 auto，显式空是用法错误；空 `--ref`≠无 ref） |

**TC-FUNC-024**：`server schema --out` 重复/显式空 strict 拒绝（B163）

| 输入 | 预期 |
|------|------|
| `RunCli(['server','schema','--out',f1,'--out',f2])` / `--out ''` | 全 1（对齐 B161/B162 `--profile` 先例；重复 last-wins 写后者、显式空当 stdout 用是 bug） |

**TC-FUNC-026**：`server schema --out` 落盘失败 fail-closed（B165）

| 输入 | 预期 |
|------|------|
| `RunCli(['server','schema','--out','/nonexistent-dir-xyz/x.json'])` | 退出 2 + `error: server schema: …`（无未处理异常 backtrace；rc=217 崩溃是 bug） |

**TC-FUNC-027**：`doctor` / `session list --format jsonl` fail-closed（B166）

| 输入 | 预期 |
|------|------|
| `RunCli(['doctor','--format','jsonl'])` / `RunCli(['session','list','--format','jsonl'])` | 全 1（两命令无 jsonl 语义，纯格式化只覆 plain/JSON；静默打 plain 是 B154 同类 bug；help 按命令分档如实标注） |

**TC-FUNC-025**：`server daemon` 选项重复/显式空 strict 拒绝（B164）

| 输入 | 预期 |
|------|------|
| `ParseServerDaemonOptions` 直测（daemon 本体阻塞不可 e2e）：`--port a --port b` / `--addr a --addr b` / `--uds a --uds b` / `--addr ''` / `--uds ''` | 全 False（对齐 B161–B163 先例；重复 last-wins 会静默绑错地址/端口）；缺省 `127.0.0.1/0/''`、显式合法值、坏 port、未知选项行为不变 |
| `ParseServerDaemonOptions` 直测：`--port 0` / `--port 00` | 全 True 且 port=0（B183：显式零 ≡ 缺省 0，B174 explicit==default 放行先例；此前 `StrToUInt16Safe` 把 `'0'` 与垃圾同归 0 一律 invalid；空/字母/越界/负号仍 False；真二进制复探 `--port 0` 由 1 转起服务） |

**TC-FUNC-028**：`server daemon --uds` 与 `--addr`/`--port` 互斥（B167）

| 输入 | 预期 |
|------|------|
| `ParseServerDaemonOptions` 直测：`--uds x --addr y` / `--port n --uds x` | 全 False（UDS 分支恒胜，addr/port 静默变死旗标是 bug；fail-closed 同 B161–B166 口径） |

**TC-FUNC-030**：定长命令多余位置参数直接拒绝（B169）

| 输入 | 预期 |
|------|------|
| `RunCli(['version','junk'])` / `['doctor','junk']` / `['session','list','junk']` / `['completion','bash','extra']` / `['worktree','list','junk']` | 全 1（无位置参数语义的命令吞尾巴是 bug；`server lsp`/`tui` 同门但本体阻塞不可 e2e，由同门直测 + 二进制复探覆盖；`version`/`tui` 解析层透传尾巴，分发层统一判；B173 收敛 `worktree list`——B154 切 Rest 从不检查，create/remove/apply 消费位置参数不在门内） |

**TC-FUNC-031**：干净 `tui` 无可用终端 fail-closed（B170，探针覆盖）

| 输入 | 预期 |
|------|------|
| 真二进制 `tui </dev/null`（管道）/ pty-stdout + null-stdin | 全 2 无 backtrace（管道：`error: tui requires a terminal`；残余进入失败：core 原文 `error: tui: …`）。无单测直驱：`RunCli(['tui'])` 在真终端下会阻塞挂住门测，故以双探针 + pty 烟雾（真终端回归）为证；守卫在拥有模块 `tui.launch`（cli 只透传码） |

**TC-FUNC-029**：建会话 IO 失败 fail-closed（B168）

| 输入 | 预期 |
|------|------|
| `CODE888_HOME` 指向文件（建会话写盘必败）时 `RunCli(['analyze','hi'])` / `RunCli(['-s','x'])` | 全 2 + `error: session: …`（无未处理异常 backtrace；rc=217 崩溃是 bug；读路径 `-r` 早已 fail-closed 不动） |

**TC-FUNC-032**：turn 内会话持久 IO 失败 fail-closed（B171）

| 输入 | 预期 |
|------|------|
| 首轮 `RunCli(['analyze','hello'])` 建会话成功后将会话目录及 `events.jsonl`/`meta.json` chmod 只读，第二轮 `RunCli(['analyze','hi'])` | 返回 2 + `error: session: …`（open 成功、turn 内盘写 `RecordExecContext`/`SaveMeta` 与 `RunTurnText`/`AppendEvent` 必败；未处理 `ESessionOpFailed` + backtrace 即 bug；`ERuntimeError` 仍 → 1 不动） |

**TC-FUNC-033**：`worktree apply` 三件套补齐（B172）

| 输入 | 预期 |
|------|------|
| 真仓 `RunCli(['worktree','create','appfeat'])` 后 stage 变更，`RunCli(['worktree','apply','appfeat'])` | 返回 0 + `applied appfeat commits`（新鲜进程 active 为空，Find + Bind 寻回注册项；实现前未知子命令红） |
| `RunCli(['worktree','apply','ghost'])` / 缺 id / 多 id / 未知选项 / 重复 `--mode` / 缺值 / 显式空 / 坏词面 | 全 1（B161–B164 strict 同族；未知 id 文案齐 remove 口径） |
| `RunCli(['worktree','apply','appfeat','--mode','dirty'])` | 返回 2（透传 lifecycle 诚实禁用失败，CLI 不复制策略） |
| 提交相对 base 的变更后 `RunCli(['worktree','apply','appfeat','--mode','patch'])` | 返回 0 + `.code888/patches/appfeat.patch` 落盘含变更文件 |
| `ParseWorktreeApplyMode` 直测：`''→commits`/四词面/`bogus` | 前五 True（含缺省归一），末 False（词面单源 codec） |
| lifecycle 直测：新鲜实例 `BindWorktree('feat')` / `BindWorktree('ghost')` | 前 True（active 恢复），后 False（未知绑定成功即误报） |

**TC-FUNC-034**：`--format` 承诺域外直接拒绝（B174）

| 输入 | 预期 |
|------|------|
| `RunCli(['version','--format','json'])` / `['completion','bash','--format','json']` / `['server','schema','--format','json']` / 隔离 HOME `['-s','b174fmt','--format','json']` | 全 1（B154/B166 同族：承诺域外静默忽略是 bug；实现前全 0 红） |
| 真二进制（隔离 HOME）：`tui --format json` / `server daemon --format json`（5s 超时）/ `server lsp --stdio --format json` | 全 1 + 格式域错误（门测内阻塞不可跑；实现前 tui→2 环境错掩盖用法错、daemon→124 照常起服务、lsp→0 照常服务——daemon 监听套接字副作用是最锋利一腿） |
| 回归：`analyze --format jsonl` / `doctor --format json` | 仍 0（承诺域内零改） |

**TC-FUNC-035**：重复 `--format` 直接拒绝（B175）

| 输入 | 预期 |
|------|------|
| `RunCli(['analyze','foo','--format','json','--format','jsonl'])` | 返回 1（last-wins 静默吞首值是 bug；`--profile`/`--config`/`--ref`/`--mode` strict-dup 同族最后残留；Fmt 缺省 plain 故专用布尔守卫，同值重复亦拒） |

**TC-FUNC-036**：`--tools`/`--allow`/`--deny` 承诺域（B176）

| 输入 | 预期 |
|------|------|
| `RunCli(['version','--tools'])` / `['doctor','--tools']` / `['session','list','--tools']` / `['completion','bash','--tools']` / `['server','schema','--tools']` / `['version','--allow','exec']` / 隔离 HOME `['-s','b176tools','--tools']` / `['-s','b176tools','--deny','net']` / 真仓 `['worktree','list','--tools']` | 全 1（knife-7 `--profile`/`--sandbox` + B174 `--format` 同族：AllowCls/DenyCls 唯一消费点是 analyze，ToolsWanted 只被 analyze + server lsp/daemon 消费；实现前全 0 红） |
| 真二进制（隔离 HOME）：`tui --tools` / `server daemon --allow exec`（5s 超时）/ `server lsp --stdio --allow exec` | 全 1 + 域错误（门测内阻塞不可跑；实现前 daemon 带被忽略权限旗标照常起服务、tui→2、lsp→0） |
| 回归：`analyze --tools` / `analyze --allow exec` 仍 0，`server daemon --tools` 仍照常服务 | 承诺域内零改 |

**TC-FUNC-037**：`--output-last-message` 解析剥离（B177）

| 输入 | 预期 |
|------|------|
| 隔离 HOME `RunCli(['analyze','hi','--output-last-message'])` 后读 `cli-analyze` 会话首条用户消息 | 文本为 `hi`（实现前 `'hi --output-last-message'`——文档化旗标零实现，被拼进 prompt 喂模型；承诺语义恰为 plain 缺省，纯剥离零行为差） |
| 隔离 HOME `RunCli(['-s','b176tools','--output-last-message'])` | 返回 1（B176 门扩展同域；实现前 `-s` 族无视 Rest 新建成功 → 0） |
| `RunCli(['version','--output-last-message'])` | 返回 1（实现前 B169 位置参数门 → 1；提取后仍 → 1，pin 提取未意外放行） |

**TC-FUNC-038**：analyze 按会话旗标消解会话（B178）

| 输入 | 预期 |
|------|------|
| 隔离 HOME `RunCli(['-s','demo','analyze','hi'])` 后读 `demo` 会话 | 返回 0；首条用户消息文本为 `hi`，`cli-analyze` 不存在（实现前 turn 进 `cli-analyze`、`demo` 从未建盘——CONTRACT §6 + user-guide 多轮工作流被静默破坏；真二进制取证 `pain-red.log`） |
| 同 HOME `RunCli(['-r','demo','analyze','again'])` 后读 `demo` | 返回 0；消息数 +2 累积（实现前 → 0 但进 `cli-analyze`） |
| 同 HOME `RunCli(['-r','ghost','analyze','hi'])` | 返回 1 `session not found`（对齐 ccResume；实现前 → 0 静默进 `cli-analyze`） |
| 同 HOME `RunCli(['-c','analyze','yo'])` 后读 `demo` | 返回 0；消息数再 +2（落最近会话；实现前 → 0 进 `cli-analyze`） |
| 空 HOME `RunCli(['-c','analyze','hi'])` | 返回 1 `no recent session`（对齐 ccContinue） |
| 回归：无旗标 `analyze hi` 仍进 `cli-analyze` → 0 | 缺省路径零改 |

**TC-FUNC-039**：`-r`/`-c`/`-s` 承诺域收敛（B179）

| 输入 | 预期 |
|------|------|
| `RunCli(['-s','foo','doctor'])` / `session list` / `completion bash` / `worktree list` | 全 1 单行 `-r/-c/-s is only supported by analyze`（实现前全 0 照跑，旗标零效果） |
| `RunCli(['-r','foo','server','schema'])` / `(['-c','server','schema'])` | 全 1（同上） |
| `RunCli(['-s','foo','server','daemon','--port','18799'])`（门测内阻塞不可跑服务；只断言即时拒绝） | 返回 1（实现前起服务阻塞；真二进制复探：124 SERVING → 1） |
| `RunCli(['-s','foo','server','lsp','--stdio'])` | 返回 1（同门；实现前起 stdio 服务） |
| 回归：`-s foo version` / `help` → 0，裸 `-s foo` → 0，`-s demo analyze hi` → 0 | 契约明示忽略与合法组合零改（tui 豁免只由真二进制复探覆盖，门测内阻塞不直驱） |

**TC-FUNC-040**：analyze 拒绝外域旗标（B180）

| 输入 | 预期 |
|------|------|
| 隔离 HOME `RunCli(['analyze','hi','--out','f'])` / `--addr` / `--port` / `--uds` / `--ref` / `--materializer` / `--mode`（各带值）| 全 1 单行 `is not supported by analyze`（实现前全 0，原样拼进 prompt 喂模型；`pain-red.log` 真二进制取证） |
| 隔离 HOME `RunCli(['analyze','hi','--stdio'])` | 返回 1（实现前 → 0，旗标被全局提取后静默丢弃） |
| 拒绝后读 `cli-analyze` 会话 | 不存在（用法错误先于副作用） |
| 隔离 HOME `RunCli(['analyze','use --verbose please'])` 后读首条用户消息 | 返回 0，文本原样（精确词面匹配，合法含 `--` prompt 不误伤） |

**TC-FUNC-041**：analyze 精确单例 `--help`/`-h` 打印帮助（B181）

| 输入 | 预期 |
|------|------|
| 隔离 HOME `RunCli(['analyze','--help'])` / `(['analyze','-h'])` | 全 0 且 `cli-analyze` 不存在（实现前跑 turn 落盘 prompt `"--help"`，烧一次模型调用；`pain-red.log` 真二进制取证；各命令 `--help` 要么拒绝要么直达 help，analyze 是最后 holdout） |
| 隔离 HOME `RunCli(['analyze','help','me'])` 后读 `cli-analyze` | 返回 0 且 turn 落盘（多词照旧跑 turn，不误伤合法 prompt） |

**TC-FUNC-042**：analyze 精确单例 `--version`/`-V` 打印版本（B182）

| 输入 | 预期 |
|------|------|
| 隔离 HOME `RunCli(['analyze','--version'])` / `(['analyze','-V'])` | 全 0 且 `cli-analyze` 不存在（实现前跑 turn 落盘 prompt `"--version"`/`"-V"`，烧一次模型调用；`pain-red.log` 真二进制取证；别处 `--version` 要么拒绝要么本就是 version，B181 同卵双生） |
| 隔离 HOME `RunCli(['analyze','what','version'])` 后读 `cli-analyze` | 返回 0 且 turn 落盘（多词照旧跑 turn） |

**TC-FUNC-043**：analyze 空/全空白 prompt 直接拒绝（B184）

| 输入 | 预期 |
|------|------|
| 隔离 HOME `RunCli(['analyze',''])` / `(['analyze','   '])` / `(['analyze','',''])` | 全 1 单行 `analyze requires a non-empty prompt`（实现前全 0 跑完整 turn，会话用户文本为 `""`/`"   "`，烧模型调用；`pain-red.log` 真二进制取证；B162 显式空同族） |
| 拒绝后读 `cli-analyze` 会话 | 不存在（用法错误先于副作用） |
| 隔离 HOME `RunCli(['analyze','hi'])` 后读首条用户消息 | 返回 0，文本为 `hi`（正常 prompt 零改） |

**TC-FUNC-044**：断点 argv 管理面（P3-bpcli：RPC-only，无本地状态）

| 输入 | 预期 |
|------|------|
| `ParseCliCommand(['breakpoint','set',…])` / `clear` / `list` / `decide` | 进 `ccBreakpointSet`/`ccBreakpointClear`/`ccBreakpointList`/`ccBreakpointDecide`，Rest 原样透传；裸 `breakpoint`/坏子式 → 1 |
| `ParseBreakpointOptions` 子命令必需集/互斥/域外/重复/空值/未知/落单 addr-port | 全 False + AErr（set=session/id/tool/input，clear=session/id，list=session（`--id` 亦拒），decide=session/id+approve^deny） |
| `ArgsHaveBreakpointCommand` 预判 | 断点调用 True（含 decide `--deny` 开关形）；`analyze` prompt 含断点词/`--allow exec permission rules`/未知横杠词 → False（strict M11 路径零变） |
| `RunCli(['breakpoint','decide','--session','s','--id','b','--deny','--addr','127.0.0.1','--port','1'])` | 返回 2（关口 TCP 恒拒；实现前被全局 M11 吞作缺类值 → 1，到不了 RPC） |
| 四式全量用法错（空 Rest/缺旗/互斥/域外旗） | 全 1，不进 RPC；关口 TCP（`127.0.0.1:1`）四式 + decide 双开关全 2 |
| `--format` 非 plain / `-r` / `--allow` / `--tools` / `--local` / `--provider` / `--output-last-message` + 断点命令 | 全 1（B174/B176/B179 同族） |
| `BpParamsJson` 含引号/反斜杠的 tool/input | 真 JSON 解析回读一致（转义漂移在客户端杜绝）；`BpListToText` 坏形 → False（调用方 2）；`BpErrToExit(-32602)` → 1，其余 → 2 |

---

## 3. 边界测试

### 3.1 参数边界

**TC-EDGE-001**：`analyze` 无路径参数

| 输入 | 预期 |
|------|------|
| `RunCli(['analyze'])` | 返回 1（用法错误），输出缺少参数提示，不崩溃 |

**TC-EDGE-002**：`analyze` 多余参数

| 输入 | 预期 |
|------|------|
| `RunCli(['analyze', 'a.pas', 'b.pas'])` | 返回 0 或 1（以实现是否支持多文件为准），不崩溃、不执行业务 IO |

**TC-EDGE-003**：空字符串路径

| 输入 | 预期 |
|------|------|
| `RunCli(['analyze', ''])` | 返回 1（用法错误），不崩溃 |

**TC-EDGE-004**：超长路径参数

| 输入 | 预期 |
|------|------|
| `RunCli(['analyze', <长度≥1000 的路径字符串>])` | 不崩溃；正常分发或返回用法/运行时错误码 |

**TC-EDGE-005**：`server` 无 `lsp` 子命令

| 输入 | 预期 |
|------|------|
| `RunCli(['server'])` | 返回 1，提示需要 `lsp` 子命令 |

**TC-EDGE-006**：`server` 未知子命令

| 输入 | 预期 |
|------|------|
| `RunCli(['server', 'unknown'])` | 返回 1，输出未知子命令 |

### 3.2 标志边界

**TC-EDGE-007**：子命令级 `--help`（analyze）

| 输入 | 预期 |
|------|------|
| `RunCli(['analyze', '--help'])` | 输出 analyze 用法，返回 0 |

**TC-EDGE-008**：子命令级 `--help`（server lsp）

| 输入 | 预期 |
|------|------|
| `RunCli(['server', 'lsp', '--help'])` | 输出 server lsp 用法，返回 0 |

**TC-EDGE-009**：未知标志

| 输入 | 预期 |
|------|------|
| `RunCli(['analyze', '--unknown'])` | 返回 1，输出未知标志 |

---

## 4. 错误处理测试

**TC-ERR-001**：未知子命令

| 输入 | 预期 |
|------|------|
| `RunCli(['foobar'])` | 返回 1，输出未知命令错误，附带帮助提示 |

**TC-ERR-002**：拼写错误子命令

| 输入 | 预期 |
|------|------|
| `RunCli(['anaylze'])` | 返回 1，输出未知命令错误 |

**TC-ERR-003**：大小写敏感

| 输入 | 预期 |
|------|------|
| `RunCli(['Analyze'])` | 返回 1（子命令大小写敏感），输出未知命令 |

**TC-ERR-004**：`server` 拼写错误

| 输入 | 预期 |
|------|------|
| `RunCli(['servr', 'lsp'])` | 返回 1，输出未知命令错误 |

**TC-ERR-005**：成功退出码

| 输入 | 预期 |
|------|------|
| `RunCli(['version'])` | 返回 0 |

**TC-ERR-006**：用法错误退出码

| 输入 | 预期 |
|------|------|
| `RunCli(['unknown'])` | 返回 1 |

**TC-ERR-007**：运行时错误透传

| 输入 | 预期 |
|------|------|
| Analyze 桩返回 2 | `RunCli` 返回 2（不修改退出码语义） |

---

## 5. 不变量测试

**TC-INV-001**：唯一公开入口

| 验证方式 | 预期 |
|----------|------|
| API / 文档审查 | 用户主路径入口为 `RunCli(args)`；无平行「第二主入口」绕过解析 |

**TC-INV-002**：`TCliCommand` 为与下层唯一契约

| 输入 | 预期 |
|------|------|
| 分发 Analyze / ServerLsp | 下层桩只收到枚举（及约定透传参数），不感知原始 argv 全量语义 |

**TC-INV-003**：只分发不执行

| 验证方式 | 预期 |
|----------|------|
| 代码审查 + 桩 | cli 路径内无 agent 状态推进、无工具 Invoke、无 worktree 生命周期调用 |

**TC-INV-004**：退出码规范

| 输入 | 预期 |
|------|------|
| 成功 / 用法错误 / 下层失败 | 0 / 1 / 透传（含 2） 与 ARCHITECTURE §7.2 一致 |

**TC-INV-005**：LSP 控制权交接

| 输入 | 预期 |
|------|------|
| `RunCli(['server', 'lsp', '--stdio'])` | 解析后委托 server；cli 不实现 LSP 帧读写 |

---

## 6. 依赖约束测试

**TC-DEP-001**：无直接文件系统业务访问

| 验证方式 | 预期 |
|----------|------|
| 代码审查 | cli 单元无 `TFileStream` / `FileExists` / 业务路径读写作为职责 |

**TC-DEP-002**：无直接 git 调用

| 验证方式 | 预期 |
|----------|------|
| 代码审查 | cli 单元无 libgit2 / `git` 命令封装调用 |

**TC-DEP-003**：core 能力限制

| 验证方式 | 预期 |
|----------|------|
| `uses` 审查 | 仅允许 `nextpas.core.process`（ParamStr 等）；禁止 fs / git / http / tui 作为 cli 直接依赖 |

**TC-DEP-004**：不反向依赖 protocol / session / workspace 实现

| 验证方式 | 预期 |
|----------|------|
| module-registry + uses 图 | cli 分发目标为 runtime / server；不 uses tools 实现体做业务（registry 允许的编译依赖若存在，不得在 cli 内执行工具逻辑） |

---

## 测试矩阵

| 测试类别 | 用例 ID 前缀 | 用例数 | 优先级 |
|----------|--------------|--------|--------|
| 编译测试 | TC-COMPILE | 3 | P0 |
| 核心功能 | TC-FUNC | 44 | P0 |
| 边界测试 | TC-EDGE | 9 | P1 |
| 错误处理 | TC-ERR | 7 | P0 |
| 不变量 | TC-INV | 5 | P0 |
| 依赖约束 | TC-DEP | 4 | P1 |
| **合计** | — | **72** | — |

> **R711 全局旗标重复单源（2026-10-15）**：`test_phase1` 215→216（+1 `cli duplicate globals single-source`：六纯面全串钉住；首跑即绿；wire 零变）。
>
> **R827 daemon 错误行前缀单源（2026-10-16）**：`test_phase1` 216→217（+1 `R827 server-daemon err line single-source`：叶常量全串钉住 + 助手空/非空两腿 + 两真路（daemon 解析错 + exec 上限拒因）等值；failing-first 红转绿（5 unknown identifier）；wire 零变）。
>
> **R828 会话错误行前缀单源（2026-10-16）**：`test_phase1` 217→218（+1 `R828 cli session err line single-source`：三叶常量全串钉住 + 三助手空/样腿 + 真路（真实损坏会话加载抛 ESessionCorrupt，Message 行文等值）；failing-first 红转绿（7 unknown identifier）；wire 零变）。
>
> **R830 turn guard 文案单源（2026-10-16）**：`test_phase1` 218→219（+1 `R830 turn guard text single-source`：双常量全串钉住 + 四条真路腿（同步/机器 × 缺 provider / 非法态 Inferring）逐腿等值 ERuntimeError 文面；wire 零变）。
>
> **R832 hook kind 九常量单源（2026-10-16）**：`test_phase1` 219→220（+1 `R832 hook kind text single-source`：九常量全串钉住 + 三条真路腿（session_start/end 生命周期；cancel→turn_interrupt，wire payload 含 `"source":"cancel"`；工具轮 pre/post→tool_use/tool_result）；wire 零变）。
>
> **口径注记**：合计 72 = 本门测**规范用例数**（设计态）；实现态执行 = `tests/phase1/test_phase1.lpr` + `test_hooks.lpr`（2026-10-16 `grep -c T.Test(` 复验：220 / 48（2026-10-15 旧值 213 / 48）；2026-10-15 实跑 `build/bin/test_phase1` 213/0/0，见 round-53-verify.log；P2-134..159 单源收敛腿与 B161–B176 strict 族均在注册段内，明细以注册段为准；2026-10-16 R827 复验 216→217（round-827-phase1.log）实跑 217/0/0；2026-10-16 R828 复验 217→218（round-828-phase1.log）实跑 218/0/0；2026-10-16 收尾实跑 220/0/0（round-834-accept-testfull.log）；实测以 `make test-cli` 为准）。两者不混算。

### 覆盖对照（CONTRACT / ARCHITECTURE）

| 来源条款 | 覆盖用例 |
|----------|----------|
| CONTRACT §2 `CliCommand` 全枚举 | TC-COMPILE-003, TC-FUNC-003..012, TC-FUNC-018, TC-FUNC-044 |
| CONTRACT §3 `RunCli` / `PrintHelp` | TC-FUNC-001..011, TC-FUNC-018..031, TC-ERR-005..007, TC-FUNC-044 |
| CONTRACT §4 `--format` / `--allow` / `--deny` / `--output-last-message` | TC-FUNC-014/015/027 |
| CONTRACT §4 `doctor` / `completion` 运维子命令 | TC-FUNC-016/017 |
| CONTRACT §5 退出码 4/5 档（3=config 冻结） | TC-FUNC-016/017 |
| ARCHITECTURE §4 解析与分发数据流 | TC-FUNC-001..009, TC-EDGE-001..009 |
| ARCHITECTURE §4.3 非交互输出格式层 / 入口标签 | TC-FUNC-014/016 |
| ARCHITECTURE §7.1 唯一入口 / 只分发 | TC-INV-001..003 |
| ARCHITECTURE §7.2 退出码 0/1/透传 | TC-ERR-005..007, TC-INV-004 |
| ARCHITECTURE §7.3 无 fs/git、core 限制 | TC-DEP-001..003 |
| ARCHITECTURE §7.4 LSP 交接与 `--stdio` | TC-FUNC-005/006, TC-INV-005, TC-EDGE-008 |
| ARCHITECTURE §5 邻模块（runtime/server） | TC-FUNC-004..006, TC-DEP-004 |
| design-conventions VSCode CLI/LSP 入口 | TC-FUNC-004..006, TC-INV-005 |
| **D22** version/help 必达；analyze/lsp 可桩退出 2 | TC-FUNC-001..006, TC-ERR 退出码 |
| **D23** -c/-r/-s 互斥与语义 | 会话旗标相关 TC-FUNC/TC-EDGE/TC-ERR（解析层） |
| **D21** 真执行时只 Bind+RunTurn* | 分发到 runtime 的用例 |

---

本文件作为 cli 模块的 focused gate 测试规范。所有 P0 用例必须通过后方可进入下一阶段。
