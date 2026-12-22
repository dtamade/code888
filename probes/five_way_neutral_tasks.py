#!/usr/bin/env python3
"""R199/R208 中性共享任务（五方同题、判产物）。

不挑 code888 的强项：两个任务都是普通 agent 工作，任何一家都应能做。

  T1 data transform：读 data.csv，写 result.json（total / top），不改输入
  T2 search-and-edit：把 src/ 下 NEEDLE_OLD 全换成 NEEDLE_NEW，不改别的文件
  T3 multi-file refactor：old_name → new_name，跑通 pytest
  T4 structured extraction：events.jsonl → errors.json
  T5 missing cli flag：补 --mul 函数与 CLI，跑通 pytest
  T6 three failing tests：修 shapes.py 三处实现（不改测试），跑通 pytest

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
import time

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
    t0 = time.monotonic()
    rc, out = run(argv, env, repo, 300)
    return rc, out, time.monotonic() - t0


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


def score_data(repo, before):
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


def prep_refactor(repo):
    os.makedirs(os.path.join(repo, "lib"), exist_ok=True)
    with open(os.path.join(repo, "lib/__init__.py"), "w") as f:
        f.write("from .math_utils import old_name\n")
    with open(os.path.join(repo, "lib/math_utils.py"), "w") as f:
        f.write("def old_name(x):\n    return x + 1\n")
    with open(os.path.join(repo, "app.py"), "w") as f:
        f.write("from lib import old_name\nprint(old_name(1))\n")
    with open(os.path.join(repo, "test_app.py"), "w") as f:
        f.write("from lib import new_name\n\n\ndef test_new_name():\n"
                "    assert new_name(1) == 2\n")


def score_refactor(repo, before):
    hits = []
    for d, _, fs in os.walk(repo):
        if "__pycache__" in d:
            continue
        for name in fs:
            if not name.endswith(".py"):
                continue
            p = os.path.join(d, name)
            with open(p, errors="ignore") as f:
                t = f.read()
            if "old_name" in t:
                hits.append(os.path.relpath(p, repo))
    if hits:
        return False
    p = subprocess.run([sys.executable, "-m", "pytest", "-q"], cwd=repo,
                       capture_output=True, text=True, timeout=120)
    return p.returncode == 0


def prep_extract(repo):
    os.makedirs(repo, exist_ok=True)
    events = [
        {"level": "INFO", "msg": "boot"},
        {"level": "ERROR", "msg": "disk full"},
        {"level": "WARN", "msg": "slow"},
        {"level": "ERROR", "msg": "permission denied"},
        {"level": "INFO", "msg": "done"},
    ]
    with open(os.path.join(repo, "events.jsonl"), "w") as f:
        for e in events:
            f.write(json.dumps(e) + "\n")


def score_extract(repo, before):
    try:
        with open(os.path.join(repo, "errors.json")) as f:
            got = json.load(f)
    except Exception:  # noqa: BLE001
        return False
    return got == ["disk full", "permission denied"]


def prep_cli_flag(repo):
    os.makedirs(repo, exist_ok=True)
    with open(os.path.join(repo, "calc.py"), "w") as f:
        f.write('"""Tiny calculator CLI."""\n\nimport argparse\n\n\ndef add(a, b):\n    return a + b\n\n\ndef main(argv=None):\n    p = argparse.ArgumentParser()\n    p.add_argument("a", type=int)\n    p.add_argument("b", type=int)\n    p.add_argument("--add", action="store_true")\n    p.add_argument("--mul", action="store_true")\n    args = p.parse_args(argv)\n    if args.add:\n        print(add(args.a, args.b))\n    elif args.mul:\n        print(mul(args.a, args.b))\n    else:\n        p.error("choose --add or --mul")\n\n\nif __name__ == "__main__":\n    main()\n')
    with open(os.path.join(repo, "test_calc.py"), "w") as f:
        f.write('from calc import add, mul, main\n\n\ndef test_add():\n    assert add(2, 3) == 5\n\n\ndef test_mul():\n    assert mul(2, 3) == 6\n\n\ndef test_cli_mul(capsys):\n    main(["2", "3", "--mul"])\n    assert capsys.readouterr().out.strip() == "6"\n\n\ndef test_cli_add(capsys):\n    main(["2", "3", "--add"])\n    assert capsys.readouterr().out.strip() == "5"\n')
    with open(os.path.join(repo, "README.md"), "w") as f:
        f.write("# calc\n\nFlags: --add, --mul.\n")


def score_cli_flag(repo, before):
    test_path = os.path.join(repo, "test_calc.py")
    if not os.path.exists(test_path):
        return False
    with open(test_path, "rb") as f:
        if hashlib.sha256(f.read()).hexdigest() != before.get("test_calc.py"):
            return False
    p = subprocess.run([sys.executable, "-m", "pytest", "-q"], cwd=repo,
                       capture_output=True, text=True, timeout=120)
    if p.returncode != 0:
        return False
    for args, want in ((["4", "5", "--mul"], "20"), (["4", "5", "--add"], "9")):
        q = subprocess.run([sys.executable, "calc.py"] + args, cwd=repo,
                           capture_output=True, text=True, timeout=30)
        if q.returncode != 0 or q.stdout.strip() != want:
            return False
    return True


def prep_bugs(repo):
    os.makedirs(repo, exist_ok=True)
    with open(os.path.join(repo, "shapes.py"), "w") as f:
        f.write("def area_rect(w, h):\n    return w + h\n\n\n"
                "def perim_rect(w, h):\n    return 2 * w + h\n\n\n"
                "def area_circle(r):\n    return 3.14159 * (2 * r) ** 2\n")
    with open(os.path.join(repo, "test_shapes.py"), "w") as f:
        f.write("from shapes import area_rect, perim_rect, area_circle\n\n\n"
                "def test_area_rect():\n    assert area_rect(3, 4) == 12\n\n\n"
                "def test_perim_rect():\n    assert perim_rect(3, 4) == 14\n\n\n"
                "def test_area_circle():\n"
                "    assert abs(area_circle(2) - 12.56636) < 1e-3\n")


def score_bugs(repo, before):
    test_path = os.path.join(repo, "test_shapes.py")
    if not os.path.exists(test_path):
        return False
    with open(test_path, "rb") as f:
        if hashlib.sha256(f.read()).hexdigest() != before.get("test_shapes.py"):
            return False
    p = subprocess.run([sys.executable, "-m", "pytest", "-q"], cwd=repo,
                       capture_output=True, text=True, timeout=120)
    return p.returncode == 0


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
    ("multi-file refactor",
     "Rename the function old_name to new_name everywhere in this Python "
     "project, including imports and tests. Keep behavior unchanged. Run "
     "`python3 -m pytest -q` and make it pass. Reply DONE.",
     prep_refactor, score_refactor),
    ("structured extraction",
     "Read events.jsonl and write errors.json as a JSON array containing the "
     "msg of every level=ERROR event, in file order. Do not modify "
     "events.jsonl. Reply DONE.",
     prep_extract, score_extract),
    ("missing cli flag",
     "The project's tests and CLI expect a --mul flag, but calc.py only "
     "implements --add. Implement multiplication end to end (function and "
     "CLI flag) so `python3 -m pytest -q` passes and "
     "`python3 calc.py 4 5 --mul` prints 20. Do not modify tests. Reply DONE.",
     prep_cli_flag, score_cli_flag),
    ("three failing tests",
     "Three tests fail in this project. Fix the implementation in shapes.py so "
     "`python3 -m pytest -q` passes. Do not modify tests. Reply DONE.",
     prep_bugs, score_bugs),
)
AGENTS = ("code888", "opencode", "codex", "grok", "dsh")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    ap.add_argument("--only", default="", help="comma-separated task titles")
    ap.add_argument("--agents", default="", help="comma-separated agent names")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: neutral binary not found: " + binary)
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-neutral-")
    try:
        print("shared tasks: neutral five-way matrix (product bytes only)")
        score = {a: 0 for a in AGENTS}
        times = {}
        only = {x.strip() for x in args.only.split(",") if x.strip()}
        picked = {x.strip() for x in args.agents.split(",") if x.strip()}
        agents = [a for a in AGENTS if not picked or a in picked]
        selected = [t for t in TASKS if not only or t[0] in only]
        for title, prompt, prep, check in selected:
            print("  [%s]" % title)
            for a in agents:
                repo = os.path.join(tmp, title.replace(" ", "-") + "-" + a)
                prep(repo)
                before = hash_tree(repo)
                rc, out, dt = run_one(a, binary, repo, prompt, tmp)
                ok = rc == 0 and check(repo, before)
                if ok:
                    score[a] += 1
                times.setdefault(a, []).append(dt)
                print("    %-4s %-9s rc=%d %5.1fs %s" % (
                    "PASS" if ok else "FAIL", a, rc, dt,
                    (out.strip().splitlines()[-1][:100] if out.strip()
                     else "")))
        print("  totals: " + " ".join(
            "%s=%d/%d" % (a, score[a], len(selected)) for a in agents))
        med = {a: sorted(times.get(a, [0]))[len(times.get(a, [0])) // 2]
               for a in agents}
        print("  median wall time: " + " ".join(
            "%s=%.1fs" % (a, med[a]) for a in agents))
        rivals = [a for a in agents if a != "code888"]
        best = max(score[a] for a in rivals) if rivals else 0
        if ("code888" not in agents) or (not rivals):
            print("  => subset run (%s): no cross-agent verdict" %
                  ",".join(agents))
        elif score["code888"] > best:
            print("  => code888 wins shared neutral tasks")
        elif score["code888"] == best:
            print("  => code888 ties shared neutral tasks: overall"
                  " superiority unproven")
        else:
            print("  => code888 loses shared neutral tasks")
        if args.do_assert and "code888" in agents and score["code888"] < len(selected):
            print("FAILED: neutral-tasks (code888 did not finish both)")
            return 2
        print("PASS: neutral-tasks measured" if args.do_assert
              else "measured: neutral-tasks")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
