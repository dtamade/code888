# code888 bg — daemon-held background sessions (R01)

`code888 bg` 把一个 turn 交给本机 daemon 执行；客户端进程退出后 turn 继续，
事件与终态可由后续 `bg logs/attach` 读取。后台 job 与普通会话共用
session id、事件真相（`events.jsonl`）与权限/预算策略。

## 命令

```bash
code888 bg start --session <id> --text <prompt> [--root <path>]
code888 bg list [--format plain|json]
code888 bg logs <jobId> [--after <n>] [--follow]
code888 bg attach <jobId> [--after <n>]
code888 bg stop <jobId>
code888 bg rm <jobId>
code888 bg respawn <jobId>
code888 bg send <jobId> <prompt>          # terminal jobs: new turn on same session
```

- `start` 立即返回 `jobId`（状态 `running`）；`--root` 缺省为当前目录。
- `logs/attach` 返回原始 JSON-RPC 帧（`code888/event` 通知 + turn reply）；
  `attach` 隐含 `--follow`，每 100ms 按 cursor 拉取，终态退出。
- `stop` 幂等：向 daemon session runtime 发 cancel；终态 job 上调用无副作用。
- `rm` 只允许终态 job；运行中拒绝（退出 1）。
- `respawn` 用原 session/root/prompt 起新 job；daemon 重启后 journal 中
  `running` job 显示为 `interrupted`，可直接 respawn。
- 上限 10 个 live job；11 个 start 退出 1。

## 状态

`running | completed | failed | cancelled | interrupted`

## 退出码

| 场景 | 码 |
|---|---|
| 成功 | 0 |
| 用法错 / 未知 job / 运行中 rm / 未知会话 | 1 |
| daemon 不可达或结果损坏 | 2 |

## 传输与宿主

- 默认发现本机 daemon UDS；无 daemon → 2。
- 后台 job 在 daemon 进程内持有独立 `TAgentServer`，与连接服务器共享
  session registry/gates/approvals/config；客户端断开不影响 turn。
- journal 位于 `$CODE888_HOME/bg/<jobId>.json`（0600；仅恢复提示，不是事件
  真源）。事件真相仍是会话 `events.jsonl`。
- `code888/bg/*` 是 daemon RPC 面（见 `docs/server/PROTOCOL.md`）；HTTP
  面当前不装配 bg registry，回落到方法未知/不可用。

## 对照

- Claude Code `--bg`/`agents`：job id + attach 思路；本仓复用 session id。
- codex app-server：方法面控制 + 事件流；本仓用现有 `code888/event` 帧，
  不新造 wire。
- grok leader：daemon 持有；本仓不复制 leader 选举/多端 leader。
