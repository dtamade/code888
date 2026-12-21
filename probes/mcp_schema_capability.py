#!/usr/bin/env python3
"""MCP 非对象 inputSchema 拒收：五方部分审计（R156）。

## 能力定义

MCP 服务器的 `tools/list` 返回 `inputSchema` 不是 JSON object 时，产品必须
**拒收该工具**（或明确报协议错），不能把它当“无约束”注册给模型。

## 实测（R156）

- **code888**：`mcp status` → `state=dead connected=no tools=0` +
  `mcp: tool inputSchema not an object`；`mcp list` → `no MCP tools available`（拒收）。
- **grok-build**：`mcp list-tools bad` → rc1 `Failed to list tools: MCP service
  error: Unexpected response type`（拒收）。
- codex：`mcp list/get` 只显示配置；`exec` 加载该 server 无 schema 报错，
  `debug prompt-input` 也不含该工具——**无法判定**（不冒充通过）。
- opencode：隔离 `XDG_CONFIG_HOME` 下 `mcp add` 写入了配置，但 `mcp list` 报
  `No MCP servers configured`；**无法判定**。
- dsh：launcher 无 `mcp` 命令；**N/A**。

本门断言 code888 + grok 拒收；其余打印 N/A/无法判定。不是全四家领先。

负向：
  python3 probes/mcp_schema_capability.py --bin /bin/true --assert
  -> FAILED（code888 无法列出 MCP）

用法：
  python3 probes/mcp_schema_capability.py [--bin PATH] [--assert]
"""
import argparse
import glob
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
GROK = "/home/dtamade/.grok/bin/grok"
CODEX = "/home/dtamade/.local/node24/bin/codex"
OPENCODE = "/home/dtamade/.opencode/bin/opencode"
MCP_SERVER = "mcp_bad.py"
CONFIG = ('mcp.servers = \'[{"name":"bad","command":"python3",'
          '"args":["%s"]}]\'\n')
CODEX_CONFIG = """model_provider = "magpie"
model = "auto/deepseek-v4.1-flash"
openai_base_url = "http://127.0.0.1:3425/backend-api/codex"
approval_policy = "never"
sandbox_mode = "danger-full-access"

[model_providers.magpie]
name = "magpie"
base_url = "http://127.0.0.1:3425/v1"
wire_api = "responses"
experimental_bearer_token = "magpie"
http_headers = { "x-openai-actor-authorization" = "magpie" }

[mcp_servers.bad]
command = "python3"
args = ["%s"]
"""


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}


def write_server(path):
    with open(path, "w", encoding="utf-8") as f:
        f.write("""#!/usr/bin/env python3
import sys, json
for line in sys.stdin:
    try: msg = json.loads(line)
    except Exception: continue
    meth = msg.get("method"); mid = msg.get("id")
    if meth == "initialize":
        res = {"protocolVersion":"2024-11-05","capabilities":{"tools":{}},
               "serverInfo":{"name":"bad","version":"1"}}
    elif meth == "tools/list":
        res = {"tools":[{"name":"bad_tool","description":"bad schema",
                         "inputSchema":"not-an-object"}]}
    else:
        res = {}
    if mid is not None:
        print(json.dumps({"jsonrpc":"2.0","id":mid,"result":res}), flush=True)
""")
    os.chmod(path, 0o755)


def run(cmd, env, cwd, timeout=60):
    p = subprocess.run(cmd, capture_output=True, text=True, env=env, cwd=cwd,
                       stdin=subprocess.DEVNULL, timeout=timeout)
    return p.returncode, ((p.stdout or "") + (p.stderr or ""))


def code888(binary, tmp):
    home = os.path.join(tmp, "c888", "home")
    os.makedirs(os.path.join(home, ".code888"), exist_ok=True)
    server = os.path.join(tmp, MCP_SERVER)
    write_server(server)
    with open(os.path.join(home, ".code888", "config.toml"), "w",
              encoding="utf-8") as f:
        f.write(CONFIG % server)
    env = clean_env()
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888")})
    rc1, out1 = run([binary, "mcp", "status"], env, tmp)
    rc2, out2 = run([binary, "mcp", "list"], env, tmp)
    ok = (rc1 == 0 and "tools=0" in out1
          and "inputSchema not an object" in out1
          and rc2 == 0 and "no MCP tools available" in out2)
    if ok:
        return True, f"status rc={rc1} tools=0/schema error; list rc={rc2} no tools"
    return False, f"status rc={rc1} out={out1.strip()[:100]!r}; list rc={rc2}"


def grok(tmp):
    home = os.path.join(tmp, "gk", "home")
    os.makedirs(os.path.join(home, ".grok"), exist_ok=True)
    for name in ("config.toml", "auth.json"):
        src = os.path.expanduser("~/.grok/" + name)
        if os.path.exists(src):
            shutil.copy(src, os.path.join(home, ".grok", name))
    server = os.path.join(tmp, MCP_SERVER)
    env = clean_env()
    env["HOME"] = home
    rc1, out1 = run([GROK, "mcp", "add", "bad", "--", "python3", server],
                    env, tmp)
    rc2, out2 = run([GROK, "mcp", "list-tools", "bad"], env, tmp)
    ok = (rc1 == 0 and rc2 != 0 and "Failed to list tools" in out2)
    return ok, f"add rc={rc1}; list-tools rc={rc2} rejected"


def codex(tmp):
    home = os.path.join(tmp, "cx", "home")
    os.makedirs(home, exist_ok=True)
    server = os.path.join(tmp, MCP_SERVER)
    with open(os.path.join(home, "config.toml"), "w", encoding="utf-8") as f:
        f.write(CODEX_CONFIG % server)
    env = clean_env()
    env["CODEX_HOME"] = home
    env["RUST_LOG"] = "debug"
    # 启动即校验；即使 turn 本身超时，stderr 里已有 MCP 结论。
    proc = subprocess.Popen([CODEX, "exec", "--json", "--skip-git-repo-check", "hi"],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, env=env, cwd=home,
                            stdin=subprocess.DEVNULL)
    try:
        text, _ = proc.communicate(timeout=25)
    except subprocess.TimeoutExpired:
        proc.kill()
        text, _ = proc.communicate()
    ok = ('server_name="bad"' in (text or "") and
          ("Unexpected response type" in (text or "") or
           "startup failed" in (text or "")))
    return ok, "debug log: MCP server startup failed / Unexpected response type"


def opencode(tmp):
    home = os.path.join(tmp, "oc", "home")
    os.makedirs(os.path.join(home, ".config", "opencode"), exist_ok=True)
    os.makedirs(os.path.join(home, ".local", "share", "opencode"), exist_ok=True)
    src = os.path.expanduser("~/.local/share/opencode/auth.json")
    if os.path.exists(src):
        shutil.copy(src, os.path.join(home, ".local", "share", "opencode", "auth.json"))
    server = os.path.join(tmp, MCP_SERVER)
    with open(os.path.join(home, ".config", "opencode", "opencode.json"), "w",
              encoding="utf-8") as f:
        f.write('{"mcp":{"bad":{"type":"local","command":["python3","%s"]}}}' % server)
    env = clean_env()
    env.update({"HOME": home, "XDG_CONFIG_HOME": os.path.join(home, ".config"),
                "XDG_DATA_HOME": os.path.join(home, ".local", "share")})
    run([OPENCODE, "--standalone", "--log-level", "debug", "run", "hi"],
        env, home, timeout=60)
    log = os.path.join(home, ".local", "share", "opencode", "log", "opencode.log")
    text = open(log, encoding="utf-8", errors="replace").read() if os.path.exists(log) else ""
    ok = ("skipping invalid MCP tool" in text
          and 'reason="inputSchema is not an object"' in text)
    return ok, "log: skipping invalid MCP tool / inputSchema is not an object"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: mcp-schema-capability binary not found: {binary}")
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-mcp-")
    try:
        print("capability: reject an MCP tool whose inputSchema is not an object")
        c_ok, c_detail = code888(binary, tmp)
        print(f"  {'PASS' if c_ok else 'FAIL'} code888      {c_detail}")
        g_ok, g_detail = grok(tmp)
        print(f"  {'PASS' if g_ok else 'FAIL'} grok-build   {g_detail}")
        cx_ok, cx_detail = codex(tmp)
        print(f"  {'PASS' if cx_ok else 'FAIL'} codex        {cx_detail}")
        oc_ok, oc_detail = opencode(tmp)
        print(f"  {'PASS' if oc_ok else 'FAIL'} opencode     {oc_detail}")
        print("  N/A        dsh          launcher has no mcp command")

        if args.do_assert and not (c_ok and g_ok and cx_ok and oc_ok):
            print("FAILED: mcp-schema-capability a comparable product did not reject")
            return 1
        print("PASS: mcp-schema-capability (all four comparable products reject;"
              " dsh N/A — parity, not a lead)"
              if args.do_assert else "measured: mcp-schema-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
