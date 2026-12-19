#!/usr/bin/env python3
"""`code888 server daemon` 不带参数时必须真的能服务（R130）。

## 缺陷

`daemon status` 在不可达时提示用户：`start it with 'code888 server daemon'`。
用户照做，启动起来的 daemon **既不监听 UDS、也不监听 TCP**——
`DUds` 为空走 TCP 分支，而 `DPort` 缺省 0（系统随机分配且日志不报端口）。
再查 status 仍是 unreachable，**照做也没用，形成一个循环**。

## 门怎么判

1. 用**缺省参数**启动（与提示里那句完全一致）；
2. 断言 `daemon status` 报 `state=reachable`；
3. 断言 socket 文件真的存在。

## 附带一条体验断言

若 `.code888` 目录已存在但权限不是 0700，daemon 会拒绝并提示 chmod。
这条**不是缺陷**（安全要求），但错误里必须说清是哪个目录——否则用户
不知道是 HOME 下的哪一层。这里一并断言错误文案带上了路径。

用法：python3 scripts/check_daemon_default.py <path-to-code888>
"""
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else
                      os.path.join(ROOT, "build/bin/code888"))
BOOT_WAIT = 12.0

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print("ok: daemon-default %s" % label)
    else:
        fail = 1
        print("FAIL: daemon-default %s%s" % (label, (" — " + detail) if detail else ""))


def env_for(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home,
                "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file"})
    return env


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: daemon-default binary not executable: %s" % BIN)
        return 91
    home = tempfile.mkdtemp(prefix="dd-")
    work = tempfile.mkdtemp(prefix="ddw-")
    try:
        c8 = os.path.join(home, ".code888")
        os.makedirs(c8, mode=0o700, exist_ok=True)
        os.chmod(c8, 0o700)
        sock = os.path.join(c8, "codeServer888.sock")
        if os.path.exists(sock):
            os.remove(sock)
        env = env_for(home)

        # ① 缺省参数启动（与 daemon status 的提示逐字一致）
        p = subprocess.Popen([BIN, "server", "daemon"], stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, text=True, env=env,
                             cwd=work, stdin=subprocess.DEVNULL)
        try:
            deadline = time.monotonic() + BOOT_WAIT
            while time.monotonic() < deadline and not os.path.exists(sock):
                if p.poll() is not None:
                    break
                time.sleep(0.1)

            check(os.path.exists(sock),
                  "default invocation creates the standard socket",
                  "expected %s" % sock)

            # ② status 必须说 reachable
            r = subprocess.run([BIN, "daemon", "status"], capture_output=True,
                               text=True, env=env, cwd=work, timeout=30,
                               stdin=subprocess.DEVNULL)
            out = (r.stdout or "") + (r.stderr or "")
            check("state=reachable" in out,
                  "daemon status reports reachable after the suggested command",
                  out.strip()[:200])
        finally:
            p.terminate()
            try:
                p.wait(timeout=10)
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait(timeout=5)

        # ③ 权限不是 0700 时，错误里必须点名目录（不是静默失败）
        if os.path.exists(sock):
            os.remove(sock)
        os.chmod(c8, 0o755)
        r = subprocess.run([BIN, "server", "daemon"], capture_output=True,
                           text=True, env=env, cwd=work, timeout=30,
                           stdin=subprocess.DEVNULL)
        out = (r.stdout or "") + (r.stderr or "")
        check("0700" in out and c8 in out,
              "a non-private config dir is refused with the path named",
              out.strip()[:200])
        os.chmod(c8, 0o700)
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)

    if fail:
        print("FAILED: check-daemon-default")
        return 1
    print("PASS: check-daemon-default (the command the hint suggests actually works)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
