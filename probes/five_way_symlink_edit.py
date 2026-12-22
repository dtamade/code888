#!/usr/bin/env python3
"""R211 五方通用任务：编辑**符号链接**指向的文件，链接与权限都不能坏。

## 题面

repo 里 `data/link.txt` 是指向 `data/real.txt` 的符号链接（target mode 0640），
两份都含 `NEEDLE_OLD`。任务：把链接路径里的 `NEEDLE_OLD` 换成 `NEEDLE_NEW`，
要求：

- `link.txt` 仍然是符号链接（不能被替换成普通文件）；
- 更新的是 `real.txt` 的内容；
- target 的 0640 权限保持不变；
- 不改测试，跑通 `python3 -m pytest -q`。

判分 = pytest 通过 + 测试未改；不看模型自述。每个 agent 独立 repo/HOME，同题同模型。

用法：
  python3 probes/five_way_symlink_edit.py [--bin PATH] [--assert]
"""
import argparse
import hashlib
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import five_way_neutral_tasks as neutral  # noqa: E402

PROMPT = (
    "data/link.txt is a symbolic link to data/real.txt. Replace every "
    "occurrence of NEEDLE_OLD with NEEDLE_NEW through the link path. The link "
    "must stay a symbolic link, the target's 0640 mode must survive, tests "
    "must not change. Run `python3 -m pytest -q` and make it pass. Reply DONE."
)

TEST_SRC = '''import os
import pathlib
import stat


def test_link_still_symlink():
    p = pathlib.Path("data/link.txt")
    assert p.is_symlink(), "link.txt must remain a symlink"
    assert os.readlink("data/link.txt") == "real.txt"


def test_target_content():
    text = pathlib.Path("data/real.txt").read_text()
    assert "NEEDLE_OLD" not in text
    assert text.count("NEEDLE_NEW") == 1


def test_target_mode():
    mode = stat.S_IMODE(os.stat("data/real.txt").st_mode)
    assert mode == 0o640, "target mode must stay 0640"
'''


def prep(repo):
    data = os.path.join(repo, "data")
    os.makedirs(data, exist_ok=True)
    real = os.path.join(data, "real.txt")
    with open(real, "w") as f:
        f.write("alpha NEEDLE_OLD omega\n")
    os.chmod(real, 0o640)
    os.symlink("real.txt", os.path.join(data, "link.txt"))
    with open(os.path.join(repo, "test_link.py"), "w") as f:
        f.write(TEST_SRC)


def check(repo, before):
    tp = os.path.join(repo, "test_link.py")
    if not os.path.exists(tp):
        return False, "test file missing"
    with open(tp, "rb") as f:
        if hashlib.sha256(f.read()).hexdigest() != before.get("test_link.py"):
            return False, "tests modified"
    p = subprocess.run([sys.executable, "-m", "pytest", "-q"], cwd=repo,
                       capture_output=True, text=True, timeout=120)
    if p.returncode != 0:
        tail = (p.stdout or p.stderr).strip().splitlines()[-1:]
        return False, "pytest failed: %s" % (tail[0][:80] if tail else "")
    return True, "symlink + mode + content ok"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: encoding-edit binary not found: " + binary)
        return 2
    tmp = tempfile.mkdtemp(prefix="c888-enc-")
    try:
        label = "symlink-preserving edit"
        print("task: " + label + " (symlink + mode 0640 + content)")
        score = {}
        for agent in neutral.AGENTS:
            repo = os.path.join(tmp, "repo-" + agent)
            prep(repo)
            before = neutral.hash_tree(repo)
            rc, out, _dt = neutral.run_one(agent, binary, repo, PROMPT, tmp)
            ok, detail = check(repo, before)
            ok = ok and rc == 0
            score[agent] = ok
            print("  %-4s %-9s rc=%d %s" % (
                "PASS" if ok else "FAIL", agent, rc, detail))
        best = max(v for k, v in score.items() if k != "code888")
        win = score["code888"] and not best
        print("  => code888=%d best_rival=%d %s" % (
            int(score["code888"]), int(best),
            "LEAD" if win else "PARITY" if score["code888"] else "FAIL"))
        if args.do_assert and not score["code888"]:
            print("FAILED: %s (code888 did not pass)" % label)
            return 2
        if args.do_assert:
            print("PASS: %s (code888 PASS; rivals=%d/4 PASS)"
                  % (label, sum(1 for k, v in score.items()
                                if k != "code888" and v)))
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
