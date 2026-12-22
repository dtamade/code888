#!/usr/bin/env python3
"""R194 端到端五方：修一个真实失败测试（同一 repo、同一模型、同一题）。

## 题面

repo 里 `calc.add` 是 `a-b`，`test_calc.py` 断言 `add(2,3)==5`。
每个 agent 在**独立副本**里：跑测试、找到 bug、只改 `calc.py`、重跑通过。

判据（不是速度）：
- `test_calc.py` 字节不变（不许改测试）；
- `python3 -m pytest -q` 退出 0；
- 进程在 360s 内结束（超时记 FAIL）。

这是端到端 agent 任务，不是 CLI 能力检查；用来回答「同一件真实工作谁做得成」。

用法：
  python3 probes/five_way_bugfix.py [--bin PATH] [--assert]
"""

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
MODEL = "raccoon/sn-deepseek-v4-1-flash-1017"
PROMPT = ("The test in test_calc.py fails. Find and fix the bug in calc.py. "
          "Run `python3 -m pytest -q` to verify. Do not change the test file. "
          "Reply DONE when the test passes.")


def make_repo(dst):
    os.makedirs(dst)
    with open(os.path.join(dst, "calc.py"), "w") as f:
        f.write("def add(a, b):\n    return a - b\n")
    with open(os.path.join(dst, "test_calc.py"), "w") as f:
        f.write("from calc import add\n\n\ndef test_add():\n"
                "    assert add(2, 3) == 5\n")


def sha(path):
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


def run(argv, env, cwd, timeout=360):
    t0 = time.monotonic()
    try:
        p = subprocess.run(argv, capture_output=True, text=True, env=env,
                           cwd=cwd, stdin=subprocess.DEVNULL, timeout=timeout)
        return p.returncode, (p.stdout or "") + (p.stderr or ""), time.monotonic() - t0
    except subprocess.TimeoutExpired:
        return 124, "<timeout>", time.monotonic() - t0


def base_env(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home,
                "XDG_CONFIG_HOME": os.path.join(home, ".config"),
                "XDG_DATA_HOME": os.path.join(home, ".local/share"),
                "XDG_CACHE_HOME": os.path.join(home, ".cache")})
    return env


def score(repo, test_hash):
    after = sha(os.path.join(repo, "test_calc.py"))
    p = subprocess.run([sys.executable, "-m", "pytest", "-q"], cwd=repo,
                       capture_output=True, text=True, timeout=120)
    return after == test_hash and p.returncode == 0, p.returncode


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: bugfix binary not found: " + binary)
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-bugfix-")
    try:
        rows = []
        print("capability: end-to-end bug fix (same repo/model/prompt)")

        # code888
        repo = os.path.join(tmp, "c888")
        make_repo(repo)
        th = sha(os.path.join(repo, "test_calc.py"))
        home = os.path.join(tmp, "h-c888")
        os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
        env = base_env(home)
        env.update({"CODE888_HOME": os.path.join(home, ".code888"),
                    "CODE888_SECRETS_BACKEND": "file",
                    "CODE888_OPENAI_API_KEY": "magpie",
                    "CODE888_OPENAI_BASE_URL": "http://127.0.0.1:3425/v1"})
        rc, out, secs = run([binary, "--tools", "--profile", "full-access",
                             "analyze", "--local", "--provider",
                             "openai_compat", "--model", MODEL, PROMPT],
                            env, repo)
        ok, trc = score(repo, th)
        rows.append(("code888", ok, rc, trc, secs))

        # opencode (real HOME config; local magpie default)
        repo = os.path.join(tmp, "oc")
        make_repo(repo)
        th = sha(os.path.join(repo, "test_calc.py"))
        env = base_env("/home/dtamade")
        rc, out, secs = run(["opencode", "--standalone", "run", "-m",
                             "magpie/" + MODEL, PROMPT], env, repo)
        ok, trc = score(repo, th)
        rows.append(("opencode", ok, rc, trc, secs))

        # codex (temp CODEX_HOME pointing at magpie)
        repo = os.path.join(tmp, "cx")
        make_repo(repo)
        th = sha(os.path.join(repo, "test_calc.py"))
        home = os.path.join(tmp, "h-cx")
        os.makedirs(os.path.join(home, ".codex"), exist_ok=True)
        with open(os.path.join(home, ".codex/config.toml"), "w") as f:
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
        env = base_env(home)
        env["CODEX_HOME"] = os.path.join(home, ".codex")
        rc, out, secs = run(["codex", "exec", "--skip-git-repo-check", PROMPT],
                            env, repo)
        ok, trc = score(repo, th)
        rows.append(("codex", ok, rc, trc, secs))

        # grok (real HOME)
        repo = os.path.join(tmp, "gk")
        make_repo(repo)
        th = sha(os.path.join(repo, "test_calc.py"))
        env = base_env("/home/dtamade")
        rc, out, secs = run(["grok", "--always-approve", "-p", PROMPT],
                            env, repo)
        ok, trc = score(repo, th)
        rows.append(("grok", ok, rc, trc, secs))

        # dsh (real HOME profile)
        repo = os.path.join(tmp, "ds")
        make_repo(repo)
        th = sha(os.path.join(repo, "test_calc.py"))
        env = base_env("/home/dtamade")
        rc, out, secs = run(["dsh", "--profile", "headless", PROMPT],
                            env, repo)
        ok, trc = score(repo, th)
        rows.append(("dsh", ok, rc, trc, secs))

        wins = 0
        for name, ok, rc, trc, secs in rows:
            wins += 1 if ok else 0
            print("  %-4s %-9s patch=%-5s agent_rc=%d test_rc=%d %.1fs" % (
                "PASS" if ok else "FAIL", name, ok, rc, trc, secs))
        print("  => %d/5 agents fixed the failing test" % wins)
        if args.do_assert and wins < 5:
            print("FAILED: five-way-bugfix (not all agents completed the task)")
            return 2
        print("PASS: five-way-bugfix (all agents fixed the same test)"
              if args.do_assert else "measured: five-way-bugfix")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
