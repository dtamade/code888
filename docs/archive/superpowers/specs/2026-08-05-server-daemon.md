# M12 S11 TCP daemon 设计

> 2026-08-05 · D24 收尾：长驻 socket 服务器（CONTRACT 未实现最后一项）

## 1. 三仓对照

| 方案 | 机制 | 借鉴 | 拒绝 |
|------|------|------|------|
| codex | daemon 模式（长驻 + socket） | 连接级会话 + 事件推送 | 多连接并发池 |
| opencode | server 进程 + IPC | 每连接独立处理上下文 | — |

**落定**：
- `code888.server.daemon`：`RunAgentDaemon(const AHome, AAddr, APort)` — `TcpListen` → Accept 循环 → 每连接：独立 `TAgentServer`（会话经 home 持久化共享）+ `TJsonRpcIo`（ITcpStream 适配）+ `RunJsonRpcLoop`
- 单连接串行（对齐 stdio 语义）；连接 EOF/坏帧 → 关闭该连接，继续 Accept
- 每连接独立 AgentServer → GAgentNotifier 不串扰（S4 进程全局的既有限制）
- cli：`server daemon [--addr 127.0.0.1] [--port N]`（缺端口 → 报错退出 1，对齐 server lsp 无旗标惯例）
- 测试：真实 TCP 回环（线程跑 daemon + 主线程 TcpConnect 客户端）

## 2. 验证

- 新门测 `tests/server/test_daemon.lpr`（+3）：连接 → create/turn → 响应；事件推送经连接；断连后 daemon 继续 Accept（第二次连接可复用）
- mutation：去 Accept 循环 → 测试挂
- cli 接线编译验证

## 3. 文件

- `src/code888.server.daemon.pas`（新）
- `src/code888.cli.pas`（daemon 子命令）
- `tests/server/test_daemon.lpr`（新）+ Makefile test-server 并入
- CONTRACT/ROADMAP

## 4. 不做

- 多连接并发、鉴权/TLS、systemd 集成、UNIX socket
