# 长期机制第 39 轮（R-B47）：TCP 驾驶舱腿的端到端证据

## 来源
R-B42 登记了「TCP 臂缺端到端真机录屏」。这轮补齐证据。过程中连续
踩了三个坑，每个都对应 AGENTS 的一条纪律，一并记录。

## 证据（真 daemon + 真 TCP 客户端）

启动：`code888 server daemon --addr 127.0.0.1 --port <free> --tools`，
`<home>/server.auth` 预置 token。

协议是 LSP 风格 `Content-Length` 头（不是裸 JSON 行）：

```
Content-Length: 78\r\n\r\n{"jsonrpc":"2.0","id":1,"method":"code888/auth",...}
```

顺序：`auth` → `session/create`（或 `session/load`）→ 业务方法。

实测输出：

```
AUTH       → {"result": null}
CREATE     → {"result": {session...}} + 一条 code888/event 通知
LIST       → {"grants": []}
CLEAR-BAD  → {"error": {"code": -32602, "message": "no such grant"}}   ← R-B46 语义
CLEAR-ALL  → {"removed": 0}
```

再用**本仓真实的 TCP 客户端**（`TuiTcpFetchPermissionAlways`，与 loop 同一
函数）打同一个 daemon：

```
PROBE: route=1                     ← 1 = urDaemon（不是回退本地）
       json={"grants":[]}          ← 解析出的原始 JSON
       err=
```

`route=1` 是关键判据：`TUdsSnapRoute` 的 `urDaemon` 证明走了远端，而不是
回落本地桥。

## 三个坑（都对应 AGENTS 纪律）

### 坑 1：裸 JSON 行 → 零响应
我第一版探针用 `json + "\n"`，daemon 完全无响应（不报错、不断连）。
差点据此判断「daemon 方法不存在」。

正确 framing 是 `Content-Length` 头（`server.rpc.FramePayload`）。

**纪律对应**：「零信号不等于健康」——没响应不等于没实现。要去看协议
定义，不能靠「没有错误日志」推断健康。

### 坑 2：`tui --local` 不受支持
我为了让 TUI 不走跟随，加了 `--local`，结果进程立即退出且屏上无任何
输出。真实原因是该旗标只有 `analyze` 支持：

```
$ code888 tui --local
error: --local is only supported by analyze
```

**纪律对应**：进程存活才是判据。我当时看到「空屏 + 无日志」先怀疑产品
bug，实际是用法错误——直接前台跑一次就看得到错误行。

### 坑 3：`tmux send-keys -l "/permissions"` 不会输入完整命令
整串发送时，TUI 收到的第一个字符 `/` 就打开 slash 菜单，后续字符进了
**菜单过滤器**，最后 Enter 执行的是菜单当前选中项（实测落到了
`/resume`）。屏幕上是：

```
❯ /
▸ /resume  续跑会话
```

必须**逐字符发送**（每次 30ms）才会真正把 `/permissions` 打进 composer。

**纪律对应**：这是「测试脚本造成的假阴性」——不是产品缺陷。判别方法：
看 composer 里实际留下的是什么，而不是看最终有没有预期输出。

## 结论与登记更新
- R-B42 §观察项「TCP 臂缺端到端真机」→ **已闭合**（本轮证据）。
- 本地腿（R-B38 `[1] always:writefile:a.txt`）与 UDS 腿（R-B41
  `daemon ·` ×2）证据此前已落盘。
- 至此 `/permissions` 三条腿（本地 / UDS / TCP）**全部有可判别证据**。

## 改动
本轮为**验证**，无产品代码改动；只补文档与证据。因此不产生新 T.Test
（GEN 保持 3950），不触碰 `src/`。

## 观察项
- tmux 脚本里对 TUI 输入 slash 命令必须逐字符；后续所有真机脚本沿用。
- `tui` 不接受 `--local`（`analyze` 专属）；本地态就是不传任何跟随旗标。
- daemon 的 `session/create` 会额外推一条 `code888/event` 通知，短连接
  客户端必须跳过通知帧找自己的 id（`TcpTransact` 已处理，裸探针需注意）。

## 纪律
不放宽断言；证据必须可判别（`route=1` 而非「看起来对」）；
`v0.1.0` tag 不动。
