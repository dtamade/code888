#!/usr/bin/env python3
"""R199 中性共享任务：data transform + search-and-edit（五方同一题）。

不挑 code888 的强项：两个任务都是普通 agent 工作，任何一家都应能做。

  T1 data transform：读 data.csv，写 result.json（total / top），不改输入
  T2 search-and-edit：把 src/ 下 NEEDLE_OLD 全换成 NEEDLE_NEW，不改别的文件

判据是**产物字节**，不是模型自述。共享 bugfix（R194）已经是 5/5，本文件
补齐另外两个中性任务；三题全报，若 code888 只是并列，就如实记“未证明整体
超越”。

用法：
  python3 probes/five_way_neutral_tasks.py [--bin PATH] [--assert]
"""

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
MODEL = "raccoon/sn-deepseek-v4-1-flash-1017"


def run(argv, env, cwd, timeout=300):
    try:
        p = subprocess.run(argv, capture_output=True, text=True, env=env,
                           cwd=cwd, stdin=subprocess.DEVNULL, timeout=timeout)
        return p.returncode, (p.stdout or "") + (p.stderr or "")
    except subprocess.TimeoutExpired:
        return 124, "<timeout>"


def env_for(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home,
                "XDG_CONFIG_HOME": os.path.join(home, ".config"),
                "XDG_DATA_HOME": os.path.join(home, ".local/share"),
                "XDG_CACHE_HOME": os.path.join(home, ".cache"),
                "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file"})
    return env


def agent_argv(name, prompt):
    if name == "code888":
        return None
    if name == "opencode":
        return ["opencode", "--standalone", "run", prompt]
    if name == "codex":
        return ["codex", "exec", "--skip-git-repo-check", prompt]
    if name == "grok":
        return ["grok", "--always-approve", "-p", prompt]
    if name == "dsh":
        return ["dsh", "--profile", "headless", prompt]
    return None


def write_codex_cfg(home):
    d = os.path.join(home, ".codex")
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "config.toml"), "w") as f:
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


def run_one(name, binary, repo, prompt, tmp):
    if name == "code888":
        home = os.path.join(tmp, "h-c888-" + str(abs(hash(repo))))
        os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
        env = env_for(home)
        env.update({"CODE888_OPENAI_API_KEY": "magpie",
                    "CODE888_OPENAI_BASE_URL": "http://127.0.0.1:3425/v1"})
        argv = [binary, "--tools", "--profile", "full-access", "analyze",
                "--local", "--provider", "openai_compat", "--model", MODEL,
                prompt]
    else:
        home = os.path.join(tmp, "h-" + name + "-" + str(abs(hash(repo))))
        os.makedirs(home, exist_ok=True)
        env = env_for(home)
        if name == "codex":
            write_codex_cfg(home)
            env["CODEX_HOME"] = os.path.join(home, ".codex")
        elif name in ("grok", "dsh"):
            env["HOME"] = os.path.expanduser("~")
        argv = agent_argv(name, prompt)
    return run(argv, env, repo, 300)


def hash_tree(root):
    out = {}
    for d, _, fs in os.walk(root):
        for f in fs:
            p = os.path.join(d, f)
            rel = os.path.relpath(p, root)
            with open(p, "rb") as fh:
                out[rel] = hashlib.sha256(fh.read()).hexdigest()
    return out


def prep_data(repo):
    os.makedirs(repo, exist_ok=True)
    with open(os.path.join(repo, "data.csv"), "w") as f:
        f.write("name,score\nalice,10\nbob,20\ncarol,30\n")


def score_data(repo):
    try:
        with open(os.path.join(repo, "result.json")) as f:
            v = json.load(f)
        data_intact = open(os.path.join(repo, "data.csv")).read() == (
            "name,score\nalice,10\nbob,20\ncarol,30\n")
        return (data_intact and v.get("total") == 60 and v.get("top") == "carol")
    except Exception:  # noqa: BLE001
        return False


def prep_edit(repo):
    src = os.path.join(repo, "src")
    os.makedirs(src)
    with open(os.path.join(src, "a.txt"), "w") as f:
        f.write("alpha NEEDLE_OLD one\n")
    with open(os.path.join(src, "b.txt"), "w") as f:
        f.write("beta NEEDLE_OLD two\nNEEDLE_OLD three\n")
    with open(os.path.join(src, "c.txt"), "w") as f:
        f.write("gamma\n")
    for i in range(20):
        with open(os.path.join(src, "f%02d.txt" % i), "w") as f:
            f.write("filler %d\n" % i)


def score_edit(repo, before):
    after = hash_tree(repo)
    a = open(os.path.join(repo, "src/a.txt")).read()
    b = open(os.path.join(repo, "src/b.txt")).read()
    # 题面是“every occurrence”：a=1、b=2，共 3 处；其余文件不得改。
    ok_ab = (a.count("NEEDLE_NEW") == 1 and b.count("NEEDLE_NEW") == 2
             and "NEEDLE_OLD" not in a and "NEEDLE_OLD" not in b)
    untouched = True
    for rel, h in before.items():
        if rel in (os.path.join("src", "a.txt"), os.path.join("src", "b.txt")):
            continue
        if after.get(rel) != h:
            untouched = False
    return ok_ab and untouched


TASKS = (
    ("data transform",
     "Read data.csv and write result.json with exactly two keys: total "
     "(integer sum of score column) and top (name with highest score). "
     "Do not modify data.csv. Reply DONE.",
     prep_data, score_data),
    ("search-and-edit",
     "In src/, replace every occurrence of NEEDLE_OLD with NEEDLE_NEW "
     "(there are 3, in a.txt and b.txt). Do not touch other files. Reply DONE.",
     prep_edit, score_edit),
)
AGENTS = ("code888", "opencode", "codex", "grok", "dsh")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: neutral binary not found: " + binary)
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-neutral-")
    try:
        print("shared tasks: neutral five-way matrix (product bytes only)")
        score = {a: 0 for a in AGENTS}
        for title, prompt, prep, check in TASKS:
            print("  [%s]" % title)
            for a in AGENTS:
                repo = os.path.join(tmp, title.replace(" ", "-") + "-" + a)
                prep(repo)
                before = hash_tree(repo) if title == "search-and-edit" else {}
                rc, out = run_one(a, binary, repo, prompt, tmp)
                ok = rc == 0 and (check(repo, before) if before else check(repo))
                if ok:
                    score[a] += 1
                print("    %-4s %-9s rc=%d %s" % (
                    "PASS" if ok else "FAIL", a, rc,
                    (out.strip().splitlines()[-1][:110] if out.strip()
                     else "")))
        print("  totals: " + " ".join(
            "%s=%d/%d" % (a, score[a], len(TASKS)) for a in AGENTS))
        best = max(score[a] for a in AGENTS if a != "code888")
        if score["code888"] > best:
            print("  => code888 wins shared neutral tasks")
        elif score["code888"] == best:
            print("  => code888 ties shared neutral tasks: overall"
                  " superiority unproven")
        else:
            print("  => code888 loses shared neutral tasks")
        if args.do_assert and score["code888"] < len(TASKS):
            print("FAILED: neutral-tasks (code888 did not finish both)")
            return 2
        print("PASS: neutral-tasks measured" if args.do_assert
              else "measured: neutral-tasks")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
