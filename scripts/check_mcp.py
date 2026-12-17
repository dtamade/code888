#!/usr/bin/env python3
"""MCP 端到端门（真实 CLI + 真实 stdio server 子进程）。

`test_*` 覆盖 MCP 客户端进程内行为；本门覆盖**用户真正会走的那条路**：
在 config.toml 里配一个 `mcp.servers`（JSON 字符串），用 `mcp status` / `mcp list`
让 code888 去 spawn 那个 server、握手、列工具。

  ① 无配置：status/list 都明确说「没有」且 rc=0（不是错误）；
  ② 配一个不存在的命令：status 报 dead + 具名原因（executable not found），
     进程不挂；
  ③ 配**真实** server：`mcp list` 列出 `demo__add`，status 显示 connected、
     tools=1；
  ④ 配置不是合法 JSON：具名报错（mcp.servers: invalid JSON），不静默忽略；
  ⑤ 配置是 JSON 但不是数组：具名报错（expected a JSON array）；
  ⑥ server 名字重复：具名报错（不静默去重）。

用法：python3 scripts/check_mcp.py [path-to-code888]
退出：0 全绿 / 非 0 首个失败用例号。
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
DEMO = os.path.join(ROOT, "e2e", "mcp_demo_server.py")

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: mcp {label}")
    else:
        fail = 1
        print(f"FAIL: mcp {label}" + (f" — {detail}" if detail else ""))


def setup(servers_json=None, raw_config=None):
    home = tempfile.mkdtemp(prefix="code888-mcp-home-")
    repo = tempfile.mkdtemp(prefix="code888-mcp-repo-")
    cfgdir = os.path.join(home, ".code888")
    os.makedirs(cfgdir, mode=0o700, exist_ok=True)
    path = os.path.join(cfgdir, "config.toml")
    with open(path, "w", encoding="utf-8") as f:
        if raw_config is not None:
            f.write(raw_config)
        elif servers_json is not None:
            f.write("mcp.servers = '" + servers_json + "'\n")
    return home, repo


def run(home, repo, *args):
    env = dict(os.environ, HOME=home, CODE888_HOME=os.path.join(home, ".code888"))
    return subprocess.run([BIN, "mcp", *args], capture_output=True, text=True,
                          cwd=repo, env=env, timeout=120)


def demo_servers(name="demo"):
    return json.dumps([{"name": name,
                        "command": sys.executable,
                        "args": [DEMO]}])


def case_no_config():
    home, repo = setup()
    try:
        st = run(home, repo, "status")
        check(st.returncode == 0, "status without config exits 0", f"rc={st.returncode}")
        check("no mcp servers" in (st.stdout + st.stderr).lower(),
              "status says nothing is configured", st.stdout[:160])
        ls = run(home, repo, "list")
        check(ls.returncode == 0, "list without config exits 0", f"rc={ls.returncode}")
        check("no mcp tools" in (ls.stdout + ls.stderr).lower(),
              "list says no tools", ls.stdout[:160])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(repo, ignore_errors=True)


def case_missing_command():
    servers = json.dumps([{"name": "ghost",
                           "command": "definitely-not-a-real-command"}])
    home, repo = setup(servers)
    try:
        st = run(home, repo, "status")
        out = st.stdout + st.stderr
        check("ghost" in out, "missing command is reported by name", out[:200])
        check("not found" in out.lower() or "executable" in out.lower(),
              "missing command names the cause", out[:240])
        check(st.returncode in (0, 1, 2),
              "missing command does not hang or crash", f"rc={st.returncode}")
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(repo, ignore_errors=True)


def case_real_server():
    home, repo = setup(demo_servers())
    try:
        ls = run(home, repo, "list")
        out = ls.stdout + ls.stderr
        check(ls.returncode == 0, "list with real server exits 0", f"rc={ls.returncode}")
        check("demo__add" in out, "list exposes <server>__<tool>", out[:300])

        st = run(home, repo, "status")
        sout = st.stdout + st.stderr
        check(st.returncode == 0, "status with real server exits 0", f"rc={st.returncode}")
        check("connected=yes" in sout or "state=ready" in sout,
              "status reports the server as connected", sout[:300])
        check("tools=1" in sout, "status counts the discovered tool", sout[:300])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(repo, ignore_errors=True)


def case_invalid_json():
    home, repo = setup(raw_config="mcp.servers = '{not json'\n")
    try:
        st = run(home, repo, "status")
        out = st.stdout + st.stderr
        check("invalid json" in out.lower(), "invalid JSON is named", out[:240])
        check("mcp.servers" in out, "the error points at the config key", out[:240])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(repo, ignore_errors=True)


def case_not_array():
    home, repo = setup(raw_config='mcp.servers = \'{"name":"demo"}\'\n')
    try:
        st = run(home, repo, "status")
        out = st.stdout + st.stderr
        check("array" in out.lower(), "non-array config is named", out[:240])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(repo, ignore_errors=True)


def case_duplicate_name():
    servers = json.dumps([
        {"name": "demo", "command": sys.executable, "args": [DEMO]},
        {"name": "demo", "command": sys.executable, "args": [DEMO]}])
    home, repo = setup(servers)
    try:
        st = run(home, repo, "status")
        out = st.stdout + st.stderr
        check("duplicate" in out.lower(), "duplicate server name is named", out[:240])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(repo, ignore_errors=True)


def case_exec_allowlist_gate():
    """MCP stdio 工具归 Exec 类，受 allowlist 约束（fail-closed）。

    这是**正确**的安全姿态：stdio MCP server 就是本机进程，不设门等于给了
    任意命令执行。本用例钉住「默认 allowlist 不含该命令 → 拒绝」，并如实
    记录一个已知不足：拒绝信息里的 `command` 取的是工具 JSON 输入而非
    server 可执行路径，用户看不出该往 allowlist 里加什么。
    """
    home, repo = setup(demo_servers())
    try:
        fx = os.path.join(home, "fx.json")
        with open(fx, "w", encoding="utf-8") as f:
            json.dump({"deltas": [
                {"kind": "tool_use_start", "tool_id": "c1",
                 "tool_name": "demo__add", "tool_index": 0},
                {"kind": "tool_use_end", "tool_id": "c1", "tool_name": "demo__add",
                 "tool_index": 0, "tool_input": '{"a":19,"b":23}'},
                {"kind": "message_end", "finish_reason": "tool_calls", "done": True},
            ]}, f)
        env = dict(os.environ, HOME=home,
                   CODE888_HOME=os.path.join(home, ".code888"),
                   CODE888_REPLAY_FIXTURE=fx)
        p = subprocess.run(
            [BIN, "--tools", "--profile", "full-access", "analyze", "--local",
             "--provider", "replay", "--model", "replay", "--effort", "low", "add"],
            capture_output=True, text=True, cwd=repo, env=env, timeout=180)
        sessions = os.path.join(home, ".code888", "sessions")
        events = [os.path.join(d, f) for d, _, fs in os.walk(sessions)
                  for f in fs if f == "events.jsonl"]
        check(bool(events), "tool call produced an event trail", str(sessions))
        if events:
            body = open(events[0], encoding="utf-8").read()
            check("tool_result" in body, "the call reached a tool result", body[:200])
            check("PermissionDenied" in body,
                  "default allowlist denies the MCP server (fail-closed)",
                  body[:300])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(repo, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print(f"FAIL: mcp binary not executable: {BIN}")
        return 91
    if not os.path.exists(DEMO):
        print(f"FAIL: mcp demo server missing: {DEMO}")
        return 92
    case_no_config()
    case_missing_command()
    case_real_server()
    case_invalid_json()
    case_not_array()
    case_duplicate_name()
    case_exec_allowlist_gate()
    if fail:
        print("FAILED: check-mcp")
        return 1
    print("PASS: check-mcp (empty, spawn failure, real stdio roundtrip, "
          "invalid json, non-array, duplicate name, exec allowlist gate)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
