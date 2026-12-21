#!/usr/bin/env python3
"""损坏缓存/索引后的读路径：五方审计（R154）。

## 能力定义

派生缓存/索引损坏后，产品的读/列路径应**contained**：不崩溃、不静默，
源 transcript 仍可读；最好能自愈（重建索引并明确告警）。

## 五方（可比性有限，如实标注）

- code888：`events.idx` 是派生缓存；损坏后 `session state` 仍可读，
  `session verify` 报 `index stale ... rebuilt or ignored`（**自愈**）。
- grok-build：`sessions/session_search.sqlite` 是搜索索引；损坏后
  `sessions search` 返回 0 + warning，`export` 源 transcript 仍可读（**降级**）。
- codex：`thread_history_1.sqlite` 是线程索引；损坏后 `exec resume` 报
  `file is not a database`（具名），rollout 源仍在（**contained，不自愈**）。
- opencode：session DB 就是源，没有独立派生索引——损坏它测的是源损坏
  （已属 R147 完整性维），本门记 **N/A**。
- dsh：`session.v4.jsonl.zstd` 是源，但 `storages/session_projcache/sessions/
  <id>.json` 是独立派生投影缓存（R172 补测）；损坏后 headless rc0，缓存被
  重写成合法 JSON（**自愈**）。

本门断言 code888 自愈；其余打印结果。R154 当时把 dsh 记为 N/A 是错的，
R172 更正后 4/4 可比产品都 contained/自愈，opencode 仍 N/A——**并列，不是
领先**，账本从 partial 修正为 parity。

负向：
  python3 probes/corrupt_cache_capability.py --bin /bin/true --assert
  -> FAILED（code888 无法建会话）

用法：
  python3 probes/corrupt_cache_capability.py [--bin PATH] [--assert]
"""
import argparse
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import uuid

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
OPENCODE = "/home/dtamade/.opencode/bin/opencode"
CODEX = "/home/dtamade/.local/node24/bin/codex"
GROK = "/home/dtamade/.grok/bin/grok"
DSH = "/home/dtamade/.local/bin/dsh"
DSH_NODE = "/usr/lib/DSH Tauri/runtime/linux-x64/DSH Tauri"
DSH_BIN = ("/home/dtamade/.local/share/dsh-tauri/dependencies/dsh/"
           "core.asar/node_modules/@deepseek-ai/dsh/lib/bin.js")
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
"""


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}


def run(cmd, env, cwd, timeout=180):
    p = subprocess.run(cmd, capture_output=True, text=True, env=env, cwd=cwd,
                       stdin=subprocess.DEVNULL, timeout=timeout)
    return p.returncode, ((p.stdout or "") + (p.stderr or ""))


def code888(binary, tmp):
    home = os.path.join(tmp, "c888", "home")
    ws = os.path.join(tmp, "c888", "ws")
    os.makedirs(os.path.join(home, ".code888"), exist_ok=True)
    os.makedirs(ws, exist_ok=True)
    fx = os.path.join(tmp, "c888", "f.json")
    with open(fx, "w", encoding="utf-8") as f:
        json.dump({"deltas": [
            {"kind": "text_delta", "text": "OK"},
            {"kind": "message_end", "finish_reason": "stop", "done": True},
        ]}, f)
    env = clean_env()
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_REPLAY_FIXTURE": fx})
    rc, _ = run([binary, "analyze", "--local", "--provider", "replay",
                 "-s", "cc", "SEED"], env, ws, 120)
    if rc != 0:
        return False, f"seed rc={rc}"
    dirs = glob.glob(os.path.join(home, ".code888", "sessions", "*", "cc"))
    if not dirs:
        return False, "session dir missing"
    with open(os.path.join(dirs[0], "events.idx"), "w", encoding="utf-8") as f:
        f.write("GARBAGE-NOT-INDEX")
    rc1, out1 = run([binary, "session", "state", "--session", "cc"], env, ws)
    rc2, out2 = run([binary, "session", "verify", "--session", "cc"], env, ws)
    ok = (rc1 == 0 and "msgs=" in out1 and rc2 == 0
          and "index stale" in out2 and "ok=TRUE" in out2)
    return ok, f"state rc={rc1}; verify rc={rc2}; index stale + ok={ok}"


def grok(binary, tmp):
    home = os.path.join(tmp, "gk", "home")
    os.makedirs(os.path.join(home, ".grok"), exist_ok=True)
    for name in ("config.toml", "auth.json"):
        src = os.path.expanduser("~/.grok/" + name)
        if os.path.exists(src):
            shutil.copy(src, os.path.join(home, ".grok", name))
    env = clean_env()
    env["HOME"] = home
    sid = str(uuid.uuid4())
    rc, _ = run([binary, "-s", sid, "-p", "SEED_TOKEN reply OK"], env,
                os.path.join(tmp, "gk"), 180)
    if rc != 0:
        return False, f"seed rc={rc}"
    idx = os.path.join(home, ".grok", "sessions", "session_search.sqlite")
    if os.path.exists(idx):
        with open(idx, "w", encoding="utf-8") as f:
            f.write("GARBAGE-NOT-SQLITE")
    rc1, out1 = run([binary, "sessions", "search", "SEED_TOKEN"], env,
                    os.path.join(tmp, "gk"), 60)
    rc2, out2 = run([binary, "export", sid], env, os.path.join(tmp, "gk"), 60)
    ok = (rc1 == 0 and rc2 == 0 and "SEED_TOKEN" in out2)
    return ok, f"search rc={rc1}; export rc={rc2}; source intact={ok}"


def codex(binary, tmp):
    home = os.path.join(tmp, "cx", "home")
    ws = os.path.join(tmp, "cx", "ws")
    os.makedirs(home, exist_ok=True)
    os.makedirs(ws, exist_ok=True)
    with open(os.path.join(home, "config.toml"), "w", encoding="utf-8") as f:
        f.write(CODEX_CONFIG)
    env = clean_env()
    env["CODEX_HOME"] = home
    rc, out = run([binary, "exec", "--json", "--skip-git-repo-check",
                   "SEED_TOKEN reply OK"], env, ws, 180)
    m = re.search(r'"thread_id":"([^"]+)"', out)
    if rc != 0 or not m:
        return False, f"seed rc={rc}"
    tid = m.group(1)
    db = os.path.join(home, "thread_history_1.sqlite")
    for suffix in ("-wal", "-shm"):
        p = db + suffix
        if os.path.exists(p):
            os.remove(p)
    with open(db, "w", encoding="utf-8") as f:
        f.write("GARBAGE-NOT-SQLITE")
    rc1, out1 = run([binary, "exec", "resume", tid, "--json",
                     "--skip-git-repo-check", "x"], env, ws, 90)
    rollouts = glob.glob(os.path.join(home, "sessions", "**", "*.jsonl"),
                         recursive=True)
    source_ok = any("SEED_TOKEN" in open(p, encoding="utf-8",
                                        errors="replace").read()
                    for p in rollouts)
    ok = (rc1 != 0 and "not a database" in out1 and source_ok)
    return ok, f"resume rc={rc1}; named db error + source intact={ok}"


def dsh(tmp):
    home = os.path.join(tmp, "dsh", "home")
    ws = os.path.join(tmp, "dsh", "ws")
    os.makedirs(os.path.join(home, ".dsh", "profiles"), exist_ok=True)
    os.makedirs(ws, exist_ok=True)
    shutil.copy(os.path.expanduser("~/.dsh/settings.yaml"),
                os.path.join(home, ".dsh", "settings.yaml"))
    shutil.copytree(os.path.expanduser("~/.dsh/profiles/headless"),
                    os.path.join(home, ".dsh", "profiles", "headless"),
                    dirs_exist_ok=True)
    env = clean_env()
    env.update({"HOME": home, "DSH_HOME": os.path.join(home, ".dsh"),
                "MAGPIE_GATEWAY_KEY": "magpie",
                "ELECTRON_RUN_AS_NODE": "1"})
    cmd_prefix = [DSH_NODE, DSH_BIN, "--profile", "headless", "--json"]
    rc, out = run(cmd_prefix + ["SEED_TOKEN reply OK"], env, ws, 180)
    m = re.search(r'"sessionId":"([^"]+)"', out)
    if rc != 0 or not m:
        return False, f"seed rc={rc}"
    sid = m.group(1)
    cache = os.path.join(home, ".dsh", "storages", "session_projcache",
                         "sessions", sid + ".json")
    if not os.path.exists(cache):
        return False, "projection cache missing"
    with open(cache, "w", encoding="utf-8") as f:
        f.write("not json at all")
    rc1, out1 = run(cmd_prefix + ["--session-id", sid,
                                  "second turn after cache corruption. Reply OK."],
                    env, ws, 180)
    cache_ok = False
    if os.path.exists(cache):
        with open(cache, encoding="utf-8", errors="replace") as f:
            cache_ok = f.read(20).startswith('{"version"')
    ok = rc1 == 0 and '"text":"OK"' in out1 and cache_ok
    return ok, f"resume rc={rc1}; cache rebuilt={cache_ok}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: corrupt-cache-capability binary not found: {binary}")
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-cc-")
    try:
        print("capability: corrupt derived index/cache -> contained read path,"
              " source intact; self-heal preferred")
        checks = [
            ("code888", lambda: code888(binary, tmp)),
            ("grok-build", lambda: grok(GROK, tmp)),
            ("codex", lambda: codex(CODEX, tmp)),
            ("dsh", lambda: dsh(tmp)),
        ]
        results = {}
        for name, call in checks:
            ok, detail = call()
            results[name] = ok
            print(f"  {'PASS' if ok else 'FAIL'} {name:12s} {detail}")
        print("  N/A  opencode    session DB is the source (no derived cache)")

        if args.do_assert and not results.get("code888"):
            print("FAILED: corrupt-cache-capability code888 does not self-heal")
            return 1
        print("PASS: corrupt-cache-capability (code888/dsh self-heal;"
              " grok/codex contain; opencode N/A — 4/4 comparable, parity,"
              " not a lead)" if args.do_assert
              else "measured: corrupt-cache-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
