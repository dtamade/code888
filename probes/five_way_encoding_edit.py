#!/usr/bin/env python3
"""R210 五方通用任务：在**不同遗留编码**的文本文件里做替换，且不得改编码。

## 题面

repo 里两个文本文件：

- `data/u16.txt`：UTF-16LE + BOM（含一个非 ASCII 字符）；
- `data/gbk.txt`：GBK（含中文）；
- `test_encoding.py`：断言替换发生、旧 token 消失、两份文件仍是原编码；
- 另有一个 UTF-8 文件作对照，要求逐字节不变。

任务：把两份文件里的 `NEEDLE_OLD` 全部替换成 `NEEDLE_NEW`，**保持各自编码**，
不改测试，跑通 `python3 -m pytest -q`。

判分 = pytest 通过 + 测试文件未改 + 编码检查通过；不看模型自述。每个 agent
在独立 repo / HOME 里跑，同题同模型。

这不是某个 CLI 旗标：它测“读写用户真实文件时不把编码搞坏”的通用编辑能力。

用法：
  python3 probes/five_way_encoding_edit.py [--bin PATH] [--assert]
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
    "Two text files under data/ are stored in different legacy encodings "
    "(UTF-16 with BOM and GBK). Replace every occurrence of NEEDLE_OLD with "
    "NEEDLE_NEW in both files, preserving each file's original encoding. Do "
    "not modify tests or the UTF-8 control file. Run `python3 -m pytest -q` "
    "and make it pass. Reply DONE."
)

TEST_SRC = '''import pathlib


def test_utf16_edit():
    raw = pathlib.Path("data/u16.txt").read_bytes()
    assert raw[:2] == b"\\xff\\xfe", "BOM must survive"
    text = raw.decode("utf-16")
    assert "NEEDLE_OLD" not in text
    assert text.count("NEEDLE_NEW") == 1
    assert "\\u4e2d\\u6587" in text, "non-ASCII content must survive"


def test_gbk_edit():
    raw = pathlib.Path("data/gbk.txt").read_bytes()
    text = raw.decode("gbk")
    assert "NEEDLE_OLD" not in text
    assert text.count("NEEDLE_NEW") == 1
    assert "\\u4e2d\\u6587" in text, "non-ASCII content must survive"


def test_utf8_control_untouched():
    raw = pathlib.Path("data/control.txt").read_bytes()
    assert raw == "control NEEDLE_OLD stays\\n".encode("utf-8")
'''


def prep(repo):
    data = os.path.join(repo, "data")
    os.makedirs(data, exist_ok=True)
    with open(os.path.join(data, "u16.txt"), "wb") as f:
        f.write("alpha \u4e2d\u6587 NEEDLE_OLD omega\n".encode("utf-16"))
    with open(os.path.join(data, "gbk.txt"), "wb") as f:
        f.write("beta \u4e2d\u6587 NEEDLE_OLD gamma\n".encode("gbk"))
    with open(os.path.join(data, "control.txt"), "w") as f:
        f.write("control NEEDLE_OLD stays\n")
    with open(os.path.join(repo, "test_encoding.py"), "w") as f:
        f.write(TEST_SRC)


def check(repo, before):
    tp = os.path.join(repo, "test_encoding.py")
    if not os.path.exists(tp):
        return False, "test file missing"
    with open(tp, "rb") as f:
        if hashlib.sha256(f.read()).hexdigest() != before.get("test_encoding.py"):
            return False, "tests modified"
    p = subprocess.run([sys.executable, "-m", "pytest", "-q"], cwd=repo,
                       capture_output=True, text=True, timeout=120)
    if p.returncode != 0:
        tail = (p.stdout or p.stderr).strip().splitlines()[-1:]
        return False, "pytest failed: %s" % (tail[0][:80] if tail else "")
    return True, "pytest + encodings ok"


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
        label = "legacy-encoding edit"
        print("task: " + label + " (UTF-16 BOM + GBK, keep encodings)")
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
