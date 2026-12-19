#!/usr/bin/env python3
"""会话并发写保护（R132）。

## 缺陷

两个进程同时对**同一会话**跑 `analyze`，两边都返回 0，事件文件也完整，
但**会话历史只剩最后一轮**（`msgs=2`），而串行跑 6 次是 `msgs=12`。

原因：写路径持有 `flkShared`，共享锁允许多个写者同时持有，后写的覆盖前面的。
**两边都"成功"，用户却少了历史**——这类缺陷最难被发现，因为没有任何报错。

## 门怎么判

1. **并发写同一会话**：只允许一个成功，其余必须**明确报错**（不能静默成功）；
2. **串行写**：必须全部成功且历史完整保留；
3. **写进行时读**：`session state` 必须仍能工作（读不该被写锁挡住）。

第 3 条是保护「边跑边看」——第一版改成独占锁时，把它误伤了（读也报 busy），
所以这里必须钉住。

用法：python3 scripts/check_session_concurrency.py <path-to-code888>
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else
                      os.path.join(ROOT, "build/bin/code888"))
PAR = 5

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print("ok: concurrency %s" % label)
    else:
        fail = 1
        print("FAIL: concurrency %s%s" % (label, (" — " + detail) if detail else ""))


def env_for(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    for k in ("ANTHROPIC_API_KEY", "OPENAI_API_KEY", "DEEPSEEK_API_KEY",
              "XAI_API_KEY"):
        env.pop(k, None)
    env.update({"HOME": home,
                "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file"})
    return env


def run(bin_path, home, work, sid, prompt, timeout=180):
    p = subprocess.run([bin_path, "analyze", "-s", sid, prompt],
                       capture_output=True, text=True, env=env_for(home),
                       cwd=work, timeout=timeout, stdin=subprocess.DEVNULL)
    return p.returncode, (p.stdout or "") + (p.stderr or "")


def state(bin_path, home, work, sid):
    p = subprocess.run([bin_path, "session", "state", "--session", sid],
                       capture_output=True, text=True, env=env_for(home),
                       cwd=work, timeout=60, stdin=subprocess.DEVNULL)
    return (p.stdout or "") + (p.stderr or "")


def msgs_of(text):
    m = re.search(r"msgs=(\d+)", text)
    return int(m.group(1)) if m else -1


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: concurrency binary not executable: %s" % BIN)
        return 91
    home = tempfile.mkdtemp(prefix="cc-")
    work = tempfile.mkdtemp(prefix="ccw-")
    os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
    try:
        # ---------- ① 并发写同一会话 ----------
        procs = [subprocess.Popen([BIN, "analyze", "-s", "par", "m%d" % i],
                                  stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, text=True,
                                  env=env_for(home), cwd=work,
                                  stdin=subprocess.DEVNULL)
                 for i in range(PAR)]
        results = []
        for p in procs:
            out, err = p.communicate(timeout=240)
            results.append((p.returncode, (out or "") + (err or "")))

        ok = [r for r in results if r[0] == 0]
        busy = [r for r in results if r[0] != 0]
        check(len(ok) >= 1, "at least one concurrent write succeeds",
              "%d ok / %d failed" % (len(ok), len(busy)))
        check(len(busy) == 0 or all("busy" in t for _, t in busy),
              "losers say the session is busy instead of failing silently",
              "; ".join(t.strip()[:120] for c, t in busy if c != 0)[:300])
        check(len(busy) > 0,
              "concurrent writers are actually rejected (not all silently allowed)",
              "all %d succeeded -- the shared-lock bug is back" % PAR)

        # ---------- ② 串行：历史必须完整 ----------
        for i in range(3):
            rc, _ = run(BIN, home, work, "ser", "s%d" % i)
            if rc != 0:
                break
        st = state(BIN, home, work, "ser")
        check(msgs_of(st) == 6,
              "serial runs keep the whole history (3 turns = 6 messages)",
              st.strip()[:160])

        # ---------- ③ 写进行时读 ----------
        p = subprocess.Popen([BIN, "analyze", "-s", "rw", "during"],
                             stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL,
                             env=env_for(home), cwd=work,
                             stdin=subprocess.DEVNULL)
        time.sleep(0.4)
        st_mid = state(BIN, home, work, "rw")
        p.wait(timeout=240)
        check("busy" not in st_mid,
              "reading a session works while a turn is writing it",
              st_mid.strip()[:200])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)

    if fail:
        print("FAILED: check-session-concurrency")
        return 1
    print("PASS: check-session-concurrency (writes excluded, reads still allowed)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
