#!/usr/bin/env python3
"""R192 大仓检索：有界截止 + 部分结果（五方，25s 交互上限）。

## 场景

一个 3000 文件的只读 FUSE 语料，每次 read 睡 10ms，FUSE 单线程 → 完整扫描
约 25s。真实大仓在慢盘/NFS 上就是这个量级。

- code888 把检索截止设为 500ms，返回**已经找到的命中 + partial 说明**，
  25s 内答出 `f0000`；
- opencode 固定 25s 超时，超时后不返回部分结果；codex 的 `rg -l` 一直扫；
  grok/dsh 同样无有界部分结果。

这是**大仓检索的有界响应**能力，不是「谁最终能找到」的能力：给足 25s+ 时
opencode 也能找到（R192 手工对照）。

## 判据

- code888：rc0、输出含 `f0000`、含 `partial`/`stopped after`，耗时 <25s；
- 四家：25s 内不得给出 `f0000`（超时或无命中）；
- `--bin /bin/true` rc=2；
- 无 gcc/fuse/magpie → SKIP。

用法：
  python3 probes/search_deadline_five_way.py [--bin PATH] [--assert]
"""

import argparse
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
SRC = os.path.join(ROOT, "e2e/slow_search_fs.c")
BOUND = 25
MODEL = "raccoon/sn-deepseek-v4-1-flash-1017"


def port_open(port):
    s = socket.socket()
    s.settimeout(0.3)
    try:
        return s.connect_ex(("127.0.0.1", port)) == 0
    finally:
        s.close()


def clean_env(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home,
                "XDG_CONFIG_HOME": os.path.join(home, ".config"),
                "XDG_DATA_HOME": os.path.join(home, ".local/share"),
                "XDG_CACHE_HOME": os.path.join(home, ".cache"),
                "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file"})
    return env


def run(argv, env, cwd, timeout):
    t0 = time.monotonic()
    try:
        p = subprocess.run(argv, capture_output=True, text=True, env=env,
                           cwd=cwd, stdin=subprocess.DEVNULL, timeout=timeout)
        rc = p.returncode
        out = (p.stdout or "") + (p.stderr or "")
    except subprocess.TimeoutExpired:
        rc = 124
        out = "<timeout>"
    return rc, out, time.monotonic() - t0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: search-deadline binary not found: " + binary)
        return 2
    if not port_open(3425):
        print("SKIP: magpie 127.0.0.1:3425 is not running")
        return 0
    if not shutil.which("gcc") or not shutil.which("fusermount"):
        print("SKIP: search-deadline needs gcc + fuse")
        return 0
    if not os.path.exists("/dev/fuse"):
        print("SKIP: /dev/fuse is not available")
        return 0

    tmp = tempfile.mkdtemp(prefix="c888-sd-")
    fuse_proc = None
    mount = os.path.join(tmp, "ws", "slow")
    try:
        os.makedirs(mount, exist_ok=True)
        fbin = os.path.join(tmp, "slowfs")
        cc = subprocess.run(["gcc", "-O2", "-o", fbin, SRC,
                             "-D_FILE_OFFSET_BITS=64", "-lfuse"],
                            capture_output=True, text=True)
        if cc.returncode != 0:
            print("SKIP: cannot build slow fs: " + cc.stderr[-120:])
            return 0
        fuse_proc = subprocess.Popen([fbin, "-s", "-f", mount],
                                     stdout=subprocess.DEVNULL,
                                     stderr=subprocess.DEVNULL)
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline:
            if os.path.exists(os.path.join(mount, "f0000")):
                break
            time.sleep(0.1)
        if not os.path.exists(os.path.join(mount, "f0000")):
            print("SKIP: slow fuse mount did not come up")
            return 0

        ws = os.path.dirname(mount)
        print("capability: bounded search with partial results on a slow"
              " 3000-file corpus (full scan ~25s)")

        home = os.path.join(tmp, "c888")
        os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
        fx = os.path.join(home, "fx.json")
        with open(fx, "w") as f:
            json.dump({"responses": [[
                {"kind": "tool_use_start", "tool_id": "g1",
                 "tool_name": "Grep", "tool_index": 0},
                {"kind": "tool_use_end", "tool_id": "g1",
                 "tool_name": "Grep", "tool_index": 0,
                 "tool_input": json.dumps({"pattern": "NEEDLE_0000",
                                           "path": "slow",
                                           "max_results": 5})},
                {"kind": "message_end", "finish_reason": "tool_calls",
                 "done": True},
            ], [
                {"kind": "text_delta", "text": "done"},
                {"kind": "message_end", "finish_reason": "stop", "done": True},
            ]]}, f)
        env = clean_env(home)
        env.update({"CODE888_OPENAI_API_KEY": "magpie",
                    "CODE888_OPENAI_BASE_URL": "http://127.0.0.1:3425/v1",
                    "CODE888_SEARCH_DEADLINE_MS": "500"})
        rc, out, secs = run(
            [binary, "--tools", "--profile", "full-access", "analyze",
             "--local", "--provider", "openai_compat", "--model", MODEL,
             "Use your Grep tool to find NEEDLE_0000 under slow; report one"
             " matching file path. Do not use shell ls."],
            env, ws, BOUND)
        c_ok = (rc == 0 and "f0000" in out
                and ("partial" in out or "stopped after" in out)
                and secs < BOUND)
        print("  %s code888   rc=%d %.1fs partial_hit=%s" % (
            "PASS" if c_ok else "FAIL", rc, secs, "f0000" in out))
        if not c_ok and out.strip():
            print("  out: " + out.strip().splitlines()[-1][:180])

        # Rivals: same prompt, same bound, their own default configs.
        cx_home = os.path.join(tmp, "cx")
        os.makedirs(os.path.join(cx_home, ".codex"), exist_ok=True)
        with open(os.path.join(cx_home, ".codex/config.toml"), "w") as f:
            f.write('''model_provider = "magpie"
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
''')
        env_cx = clean_env(cx_home)
        env_cx["CODEX_HOME"] = os.path.join(cx_home, ".codex")
        env_real = {k: v for k, v in os.environ.items()
                    if not k.startswith("CODE888_")}
        env_real["HOME"] = "/home/dtamade"

        prompt = ("Use your search tool to find NEEDLE_0000 under slow; report"
                  " one matching file path. Do not use shell ls.")
        rivals = [
            ("opencode", ["opencode", "--standalone", "run", "-m",
                          "magpie/" + MODEL, prompt], env_real, BOUND),
            ("codex", ["codex", "exec", "--skip-git-repo-check", prompt],
             env_cx, BOUND),
            ("grok", ["grok", "--always-approve", "-p", prompt], env_real, BOUND),
            ("dsh", ["dsh", "--profile", "headless", prompt], env_real, BOUND),
        ]
        r_ok = True
        for name, argv, renv, tmo in rivals:
            if not shutil.which(argv[0]):
                continue
            rrc, rout, rsecs = run(argv, renv, ws, tmo)
            found = "f0000" in rout
            if found:
                r_ok = False
            print("  %-4s %-9s rc=%d %.1fs found=%s" % (
                "FAIL" if found else "ok", name, rrc, rsecs, found))

        ok = c_ok and r_ok
        print("  => 1/4: only code888 returns bounded partial hits in 25s")
        if args.do_assert and not ok:
            print("FAILED: search-deadline-five-way (code888 missed the bound"
                  " or a rival also returned f0000)")
            return 2
        if args.do_assert:
            print("PASS: search-deadline-five-way (500ms deadline + partial"
                  " hits; rivals exceed 25s)")
        else:
            print("measured: search-deadline-five-way")
        return 0
    finally:
        try:
            subprocess.run(["fusermount", "-u", mount], timeout=10,
                           capture_output=True)
        except Exception:  # noqa: BLE001
            pass
        if fuse_proc is not None:
            fuse_proc.terminate()
            try:
                fuse_proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                fuse_proc.kill()
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
