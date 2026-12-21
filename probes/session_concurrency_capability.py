#!/usr/bin/env python3
"""并发会话写入安全：五方对局（R152）。

## 判据

同一会话、两个同时启动的写者、各自带唯一 token。安全的结果只有两种：

- **两边都成功**（rc=0），且两个 token 都在会话存储里（串行化/合并）；
- **恰好一边成功**，另一边以**具名 busy/active-writer 错误**失败，且成功方的
  token 在存储里（明确拒绝，不静默丢）。

失败：两边都 rc=0 但有一边的 token 不在；或失败方 rc=0；或失败没有任何具名原因。

## 五方驱动

- code888：replay 夹具，`analyze --provider replay -s conc` ×2；
- opencode：`run -s ses_…` ×2，`session export` 读回；
- grok-build：`-s <uuid> -p` ×2，`export` 读回；
- dsh：先建种子会话，`headless --session-id` ×2，解压 `session.v4.jsonl.zstd`；
- codex：最小 `CODEX_HOME`（magpie），`exec` 建种子 thread，`exec resume` ×2，
  在 `thread_history*.sqlite` / rollout 里找 token。

这是**并列审计**：五家都应通过；任何一家出现静默丢失就该红。

负向：
  python3 probes/session_concurrency_capability.py --bin /bin/true --assert
  -> FAILED（code888 无法建会话）

用法：
  python3 probes/session_concurrency_capability.py [--bin PATH] [--assert]
                                                   [--skip RIVAL ...]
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
import time
import uuid

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
DEFAULT_RIVALS = {
    "opencode": "/home/dtamade/.opencode/bin/opencode",
    "codex": "/home/dtamade/.local/node24/bin/codex",
    "grok-build": "/home/dtamade/.grok/bin/grok",
    "dsh": "/home/dtamade/.local/bin/dsh",
}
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


def env_base():
    return {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}


def launch(cmd, env, cwd):
    return subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, env=env, cwd=cwd,
                            stdin=subprocess.DEVNULL)


def finish(procs, timeout=180):
    out = []
    for p in procs:
        try:
            text, _ = p.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            p.kill()
            text, _ = p.communicate()
            out.append((None, text or ""))
        else:
            out.append((p.returncode, text or ""))
    return out


def safe_outcome(results, token_a, token_b, store_text, busy_markers):
    (ra, oa), (rb, ob) = results
    if ra is None or rb is None:
        return False, "timeout"
    a = token_a in store_text
    b = token_b in store_text
    if ra == 0 and rb == 0:
        return (a and b), f"both rc=0 tokens A={a} B={b}"
    if ra == 0 and rb != 0:
        hit = any(m in ob for m in busy_markers)
        return (a and hit), f"one refused ({'busy' if hit else 'no named reason'}); A={a} B={b}"
    if rb == 0 and ra != 0:
        hit = any(m in oa for m in busy_markers)
        return (b and hit), f"one refused ({'busy' if hit else 'no named reason'}); A={a} B={b}"
    return False, f"no writer succeeded (rc {ra}/{rb})"


def read_tree(path):
    chunks = []
    for root, _, files in os.walk(path):
        for name in files:
            p = os.path.join(root, name)
            try:
                with open(p, "rb") as f:
                    chunks.append(f.read())
            except OSError:
                pass
    return b"\n".join(chunks).decode("utf-8", "replace")


def code888(binary, tmp, tokens):
    home = os.path.join(tmp, "c888-home")
    ws = os.path.join(tmp, "c888-ws")
    os.makedirs(os.path.join(home, ".code888"), exist_ok=True)
    os.makedirs(ws, exist_ok=True)
    fx = os.path.join(tmp, "c888.json")
    with open(fx, "w", encoding="utf-8") as f:
        json.dump({"deltas": [
            {"kind": "text_delta", "text": "OK"},
            {"kind": "message_end", "finish_reason": "stop", "done": True},
        ]}, f)
    env = env_base()
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_REPLAY_FIXTURE": fx})
    cmd = [binary, "analyze", "--local", "--provider", "replay", "-s", "conc"]
    ps = [launch(cmd + [tokens[0]], env, ws), launch(cmd + [tokens[1]], env, ws)]
    res = finish(ps, 120)
    evs = glob.glob(os.path.join(home, ".code888", "sessions", "*", "conc",
                                 "events.jsonl"))
    text = open(evs[0], encoding="utf-8", errors="replace").read() if evs else ""
    return safe_outcome(res, tokens[0], tokens[1], text,
                        ["session is busy", "another process is writing"])


def opencode(binary, tmp, tokens):
    env = env_base()
    ws = os.path.join(tmp, "oc-ws")
    os.makedirs(ws, exist_ok=True)
    sid = "ses_conc_" + uuid.uuid4().hex[:12]
    cmd = [binary, "run", "-s", sid, "{token} reply OK"]
    ps = [launch([c.replace("{token}", tokens[0]) for c in cmd], env, ws),
          launch([c.replace("{token}", tokens[1]) for c in cmd], env, ws)]
    res = finish(ps, 180)
    p = subprocess.run([binary, "session", "export", sid], capture_output=True,
                       text=True, env=env, cwd=ws, stdin=subprocess.DEVNULL,
                       timeout=60)
    text = (p.stdout or "") + (p.stderr or "")
    return safe_outcome(res, tokens[0], tokens[1], text,
                        ["busy", "active writer", "already"])


def grok(binary, tmp, tokens):
    env = env_base()
    ws = os.path.join(tmp, "grok-ws")
    os.makedirs(ws, exist_ok=True)
    sid = str(uuid.uuid4())
    cmd = [binary, "-s", sid, "-p", "{token} reply OK"]
    ps = [launch([c.replace("{token}", tokens[0]) for c in cmd], env, ws),
          launch([c.replace("{token}", tokens[1]) for c in cmd], env, ws)]
    res = finish(ps, 180)
    p = subprocess.run([binary, "export", sid], capture_output=True, text=True,
                       env=env, cwd=ws, stdin=subprocess.DEVNULL, timeout=60)
    text = (p.stdout or "") + (p.stderr or "")
    return safe_outcome(res, tokens[0], tokens[1], text,
                        ["busy", "active", "locked"])


def dsh(binary, tmp, tokens):
    env = env_base()
    ws = os.path.join(tmp, "dsh-ws")
    os.makedirs(ws, exist_ok=True)
    seed = subprocess.run([binary, "headless", "--json", "SEED reply OK"],
                          capture_output=True, text=True, env=env, cwd=ws,
                          stdin=subprocess.DEVNULL, timeout=180)
    sid = ""
    for line in (seed.stdout or "").splitlines():
        try:
            doc = json.loads(line)
        except Exception:  # noqa: BLE001
            continue
        if doc.get("type") == "session" and doc.get("sessionId"):
            sid = doc["sessionId"]
    if not sid:
        return False, f"seed failed rc={seed.returncode}"
    cmd = [binary, "headless", "--session-id", sid, "{token} reply OK"]
    ps = [launch([c.replace("{token}", tokens[0]) for c in cmd], env, ws),
          launch([c.replace("{token}", tokens[1]) for c in cmd], env, ws)]
    res = finish(ps, 180)
    files = glob.glob(os.path.expanduser(
        "~/.dsh/sessions/*/%s/*.zstd" % sid))
    text = ""
    if files:
        z = subprocess.run(["zstd", "-dc", files[0]], capture_output=True,
                           text=True, timeout=60)
        text = (z.stdout or "")
    return safe_outcome(res, tokens[0], tokens[1], text,
                        ["active write handle", "owned by", "busy"])


def codex(binary, tmp, tokens):
    home = os.path.join(tmp, "codex-home")
    ws = os.path.join(tmp, "codex-ws")
    os.makedirs(home, exist_ok=True)
    os.makedirs(ws, exist_ok=True)
    with open(os.path.join(home, "config.toml"), "w", encoding="utf-8") as f:
        f.write(CODEX_CONFIG)
    env = env_base()
    env["CODEX_HOME"] = home
    seed = subprocess.run([binary, "exec", "--json", "--skip-git-repo-check",
                           "SEED reply OK"], capture_output=True, text=True,
                          env=env, cwd=ws, stdin=subprocess.DEVNULL, timeout=180)
    tid = ""
    m = re.search(r'"thread_id":"([^"]+)"', seed.stdout or "")
    if m:
        tid = m.group(1)
    if not tid:
        return False, f"seed failed rc={seed.returncode}"
    cmd = [binary, "exec", "resume", tid, "--json", "--skip-git-repo-check",
           "{token} reply OK"]
    ps = [launch([c.replace("{token}", tokens[0]) for c in cmd], env, ws),
          launch([c.replace("{token}", tokens[1]) for c in cmd], env, ws)]
    res = finish(ps, 180)
    text = read_tree(home)
    return safe_outcome(res, tokens[0], tokens[1], text,
                        ["active writer", "conflict", "already"])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    ap.add_argument("--skip", action="append", default=[])
    for name, path in DEFAULT_RIVALS.items():
        ap.add_argument("--" + name, dest=name, default=path)
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: session-concurrency-capability binary not found: {binary}")
        return 2

    nonce = uuid.uuid4().hex[:8]
    tokens = [f"ALPHA_{nonce}", f"BETA_{nonce}"]
    tmp = tempfile.mkdtemp(prefix="c888-conc-")
    try:
        print("capability: two simultaneous writers on one session; no silent loss")
        checks = [("code888", lambda: code888(binary, tmp, tokens))]
        rivals = {n: getattr(args, n) for n in DEFAULT_RIVALS
                  if n not in args.skip}
        fn = {"opencode": opencode, "grok-build": grok, "dsh": dsh,
              "codex": codex}
        for name, path in rivals.items():
            if not os.path.exists(path):
                checks.append((name, lambda n=name: (False, "binary not found")))
            else:
                checks.append((name, lambda n=name, p=path: fn[n](p, tmp, tokens)))

        results = {}
        for name, call in checks:
            ok, detail = call()
            results[name] = ok
            print(f"  {'SAFE' if ok else 'FAIL'} {name:12s} {detail}")
        if args.do_assert and not all(results.values()):
            bad = [n for n, ok in results.items() if not ok]
            print(f"FAILED: session-concurrency-capability silent loss/unknown: {bad}")
            return 1
        print("PASS: session-concurrency-capability (all writers are safe:"
              " serialized or refused with a named reason)"
              if args.do_assert else "measured: session-concurrency-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
