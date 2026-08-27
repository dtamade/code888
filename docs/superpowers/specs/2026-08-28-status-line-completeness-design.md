# K106 设计：状态行完整性终章（D1·D3·D5·D6 收口）

> 日期 2026-08-28 · 基于 K105 · 目标：挂账 D1/D3/D5/D6 以对照择优方式收口，实现 100% 完整性

## 1. 目标与验收
- **性能**：stdin JSON 写入不阻塞 UI（<1ms，管道 4KB 内），BASH_ENV 移除零额外 fork，Strip 320MB/s 与 idle 190ns 保持
- **高级感**：command 脚本可读 stdin JSON（schema_version=1 + cwd + trigger=poll/state），与 grok 行为一致，脚本可在 poll 阶段走缓存、state 阶段走网络
- **复用度**：StatusPayloadBuilder 纯函数单源，StatusCmdExecute 与 runner 共享 env hygiene 工具函数
- **稳定性**：stdin 管道写失败静默不崩（fail-closed），BASH_ENV/ENV 移除防 BASH_ENV 注入，watchdog 30s 作为超时 10s 的纵深保险（单槽场景已由 timeout 覆盖，记录为过度工程不实现）
- **完整性**：D1 与 D3 兑现，D5/D6 维持挂账但给出对照结论与触发条件

## 2. 对照与裁决
| 点 | grok-build | codex | opencode | code888 |
|---|---|---|---|---|
| D1 stdin | 管道写 JSON（schema_version,cwd,session_id,workspace,trigger 等 18 字段，trigger= poll/state） | 无 | 无 | 最小可用 JSON：schema_version=1 + cwd + session_id + trigger(poll)，其余字段 None 时不序列化，保持与 grok 同 schema_version=1，脚本分支行为一致 |
| D3 BASH_ENV | 继承后移除 BASH_ENV/ENV + GIT 加固 | GIT_TERMINAL_PROMPT=0 | 无 | 继承 env → 过滤 BASH_ENV/ENV (case-sensitive) → Env(过滤后) 替换 + 再 EnvAdd GIT/COLUMNS/LINES；EnvRemove 能力由过滤模拟，零 core 反哺，小威胁增量诚实记录 |
| D5 watchdog | Idle/Running/Superseded/Abandoned 四态 + 30s watchdog | pending 布尔防重入 | 无 | 单命令单槽场景 watchdog 30s 为过度工程（timeout 10s 已覆盖），挂账 D5 触发条件=多命令段/多实例 |
| D6 来源限制 | 远程补丁剥离 ui.status_line | 无 | 无 | code888 无远程配置面，来源限制触发条件=远程配置立项，维持挂账但记录 fail-closed 原则 |

## 3. 架构
```
config → launch Configure → TStatusCmdRunner
        → UpdateViewport(COLS/LINES)
        → Pump → SpawnRealRun → StatusCmdExecute(cmd,root,cols,rows,trigger,payloadJson)
                → Command('/bin/sh').Arg('-c').Arg(cmd).Dir(root)
                  .Stdin(stPiped).Stdout(stPiped).Env(filteredEnv)
                  .NewProcessGroup(True).Timeout(10s).MaxOutput(64KiB)
                  .Spawn → WriteStdin(payload) → WaitWithOutput
                → Strip/FirstLine → FinishRun
```

## 4. 接口
- `function BuildStatusPayload(const ACwd, ASessionId, ATrigger: string): string;` 纯函数 JSON（schema_version=1）
- `function StatusCmdExecute(const ACmd,ARootDir: string; out AText,AErr: string; ACols,ARows: Integer; const APayload: string = ''): Boolean;` 新增 APayload 形参，空则 stNull， 非空则 stPiped+写
- `function FilterEnv(const AEnv: TStringArray): TStringArray;` 过滤 BASH_ENV/ENV

## 5. 风险
- stdin 4KB 管道写不阻塞；超 4KB 需分次写但 payload <1KB 安全
- Env 过滤保持 case-sensitive（Linux），Windows 需 case-insensitive 预留
- D5/D6 不实现不影响现有功能，文档明确触发条件
