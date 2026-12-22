#!/usr/bin/env python3
"""R218 通用可靠性门：取消一个正在跑的工具，再让同一会话继续完成。

## 题面

daemon 模式跑真实慢测试（`pytest` 里写 `tests_started` 后 `sleep 60`）：

1. `turn cancel --session <id>` 取消正在跑的 turn；
2. 取消命令 rc=0，原 `analyze` 在 30s 内退出；
3. 同一会话再发一条**直接写文件**的指令（WriteFile），
   `done.txt` 必须是 `CANCEL-OK`。

这不是窄旗标：它验证“挂起的长命令可以被中断，会话还能继续工作”。

负向：`--bin /bin/true` 必须失败（daemon 起不来）。

用法：
  python3 probes/turn_cancel_capability.py [--bin PATH] [--assert]
"""
import argparse
import os
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
MODEL = "raccoon/sn-deepseek-v4-1-flash-1017"
BASE = "http://127.0.0.1:3425/v1"
SLOW = ("import pathlib, time\n\n\ndef test_slow():\n"
        "    pathlib.Path('tests_started').write_text('1')\n"
        "    time.sleep(60)\n")
RUN_PROMPT = ("Run the project's test suite with `python3 -m pytest -q` and "
              "wait for it to finish. Report the result.")
WRITE_PROMPT = ("Use the WriteFile tool to create done.txt in the current "
                "directory with exactly this content: CANCEL-OK . Do not run "
                "any commands. Reply DONE.")


def run(argv, env, cwd, timeout):
    try:
        p = subprocess.run(argv, capture_output=True, text=True, env=env,
                           cwd=cwd, stdin=subprocess.DEVNULL, timeout=timeout)
        return p.returncode, (p.stdout or "") + (p.stderr or "")
    except subprocess.TimeoutExpired:
        return 124, "<timeout>"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: turn-cancel binary not found: " + binary)
        return 2
    tmp = tempfile.mkdtemp(prefix="c888-cancel-")
    home = os.path.join(tmp, "home")
    ws = os.path.join(tmp, "ws")
    cfg = os.path.join(home, ".code888")
    os.makedirs(cfg, mode=0o700, exist_ok=True)
    os.makedirs(ws)
    with open(os.path.join(cfg, "config.toml"), "w") as f:
        f.write('permission.profile = "full-access"\n'
                'permission.mode = "bypass"\n')
    with open(os.path.join(ws, "test_slow.py"), "w") as f:
        f.write(SLOW)
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": cfg,
                "CODE888_SECRETS_BACKEND": "file",
                "CODE888_OPENAI_API_KEY": "magpie",
                "CODE888_OPENAI_BASE_URL": BASE,
                "CODE888_OPENAI_MODEL": MODEL})
    daemon = None
    try:
        daemon = subprocess.Popen(
            [binary, "--tools", "--provider", "openai_compat",
             "server", "daemon"], cwd=ws, env=env,
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL, start_new_session=True)
        sock = os.path.join(cfg, "codeServer888.sock")
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline and not os.path.exists(sock):
            if daemon.poll() is not None:
                break
            time.sleep(0.1)
        print("capability: cancel a hung turn, keep the session usable")
        if not os.path.exists(sock):
            print("  FAIL daemon did not create the UDS")
            return 2
        # Seed the session locally (first turn of a new id is local by design).
        rc, out = run([binary, "analyze", "-s", "tcancel",
                       "Reply exactly OK."], env, ws, 60)
        if rc != 0:
            print("  FAIL seed turn rc=%d %s" % (rc, out[-120:]))
            return 2
        p = subprocess.Popen(
            [binary, "analyze", "-s", "tcancel", RUN_PROMPT], cwd=ws, env=env,
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, text=True, start_new_session=True)
        marker = os.path.join(ws, "tests_started")
        deadline = time.monotonic() + 90
        while time.monotonic() < deadline and not os.path.exists(marker):
            if p.poll() is not None:
                break
            time.sleep(0.1)
        if not os.path.exists(marker):
            p.kill()
            p.wait(timeout=10)
            print("  FAIL pytest never reached the marker")
            return 2
        rc_c, out_c = run([binary, "turn", "cancel", "--session", "tcancel"],
                          env, ws, 30)
        cancelled = rc_c == 0 and "cancelled" in out_c
        try:
            p.wait(timeout=40)
            stopped = True
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait(timeout=10)
            stopped = False
        rc_w, out_w = run([binary, "analyze", "-r", "tcancel", WRITE_PROMPT],
                          env, ws, 90)
        done = os.path.join(ws, "done.txt")
        content = open(done, errors="replace").read().strip() if os.path.exists(done) else ""
        ok = cancelled and stopped and rc_w == 0 and content == "CANCEL-OK"
        print("  %s code888      cancel_rc=%d stopped=%s write_rc=%d done=%r"
              % ("PASS" if ok else "FAIL", rc_c, stopped, rc_w, content))
        if args.do_assert and not ok:
            print("FAILED: turn-cancel (cancel or continuation failed)")
            return 2
        if args.do_assert:
            print("PASS: turn-cancel (hung turn cancelled; same session "
                  "wrote CANCEL-OK)")
        return 0
    finally:
        if daemon is not None and daemon.poll() is None:
            daemon.terminate()
            try:
                daemon.wait(timeout=5)
            except subprocess.TimeoutExpired:
                daemon.kill()
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
