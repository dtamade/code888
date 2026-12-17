#!/usr/bin/env python3
"""ollama 自动拉起门（R80）。

背景：R76 让 code888 发现**正在运行**的本机模型服务。但用户装了 ollama
却忘了 `ollama serve` 的情况更常见——那时 11434 是空的，我们回落到 fake。

本门验证两条：
  ① 已装未启动 → 自动拉起、真返回 PONG、**明确告知用户我们启动了后台服务**
  ② 未装（PATH 上无 ollama）→ 不虚报，走正常的 fake 提示

## 关于替身

本机没有真 ollama，且 ollama 上游已把 linux 资产改为 `.tar.zst`（安装脚本
仍取 `.tgz`，因此装不上）。这里用一个**名为 `ollama` 的可执行替身**
（e2e/ollama_standin.py）放在临时 PATH 前端。code888 的自动拉起只依赖
两件事：PATH 上找得到 `ollama`、执行 `ollama serve` 后 11434 可用。
替身精确复现这两点。

**边界**：验证的是「发现 + 拉起 + 等待 + 告知」这条逻辑，不是与某个具体
ollama 版本兼容。

用法：python3 scripts/check_ollama_autostart.py <path-to-code888>
"""
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
STANDIN = os.path.join(ROOT, "e2e", "ollama_standin.py")
PORT = 11434
PROMPT = "Reply with exactly: PONG"

fail = 0
started_pids = []


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: ollama-autostart {label}")
    else:
        fail = 1
        print(f"FAIL: ollama-autostart {label}" + (f" — {detail}" if detail else ""))


def port_open():
    s = socket.socket()
    s.settimeout(0.3)
    try:
        return s.connect_ex(("127.0.0.1", PORT)) == 0
    finally:
        s.close()


def make_fake_ollama_dir():
    """建一个只含 `ollama` 的目录，用于注入 PATH 前端。"""
    d = tempfile.mkdtemp(prefix="fake-ollama-")
    exe = os.path.join(d, "ollama")
    with open(exe, "w", encoding="utf-8") as f:
        f.write("#!/bin/sh\nexec %s %s \"$@\"\n" % (sys.executable, STANDIN))
    os.chmod(exe, 0o755)
    return d


def kill_standin():
    """按 cmdline 精确匹配杀替身，避免误伤执行本脚本的 shell。"""
    try:
        out = subprocess.run(["ps", "-eo", "pid,args"], capture_output=True,
                             text=True, timeout=10).stdout
    except Exception:
        return
    me = str(os.getpid())
    for line in out.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) != 2:
            continue
        pid, args = parts
        if pid == me:
            continue
        if STANDIN in args and "check_ollama_autostart" not in args:
            try:
                os.kill(int(pid), 15)
            except OSError:
                pass


def wait_port(gone=True, timeout=8.0):
    end = time.time() + timeout
    while time.time() < end:
        if port_open() != gone:
            return True
        time.sleep(0.1)
    return False


def clean_env(home, path_prefix=None, extra=None):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file"})
    if path_prefix:
        env["PATH"] = path_prefix + ":" + env.get("PATH", "/usr/bin:/bin")
    if extra:
        env.update(extra)
    return env


def fresh():
    h = tempfile.mkdtemp(prefix="oas-")
    w = tempfile.mkdtemp(prefix="oasw-")
    os.makedirs(os.path.join(h, ".code888"), mode=0o700, exist_ok=True)
    return h, w


def analyze(env, cwd, timeout=120):
    return subprocess.run([BIN, "analyze", PROMPT], capture_output=True,
                          text=True, env=env, cwd=cwd, timeout=timeout,
                          stdin=subprocess.DEVNULL)


def case_already_installed_not_running():
    """① 已装未启动 → 自动拉起并真出结果。"""
    if port_open():
        check(False, "port %d free before the autostart case" % PORT,
              "something is already listening")
        return
    fake_dir = make_fake_ollama_dir()
    home, work = fresh()
    try:
        env = clean_env(home, path_prefix=fake_dir,
                        extra={"PATH": fake_dir + ":" + os.environ.get("PATH", "")})
        r = analyze(env, work)
        out = r.stdout + r.stderr

        check("PONG" in r.stdout,
              "an installed-but-stopped ollama is started and answers", out[:300])
        check("started" in r.stderr and "ollama serve" in r.stderr,
              "it tells the user it started a background service", r.stderr[:300])
        check("pkill" in r.stderr or "stop" in r.stderr,
              "it tells the user how to stop it", r.stderr[:300])
        check(port_open(), "the started server is actually listening")
    finally:
        kill_standin()
        wait_port(gone=True)
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)
        shutil.rmtree(fake_dir, ignore_errors=True)


def case_not_installed():
    """② 未装（PATH 上没有 ollama）→ 不虚报，走 fake 提示。"""
    if port_open():
        check(False, "port %d free before the not-installed case" % PORT)
        return
    home, work = fresh()
    try:
        # PATH 里只留系统目录，确保没有 ollama（替身也不会被找到）
        env = clean_env(home, extra={"PATH": "/usr/bin:/bin"})
        r = analyze(env, work)
        out = r.stdout + r.stderr
        check("fake-reply" in out,
              "with no ollama installed it falls back to fake", out[:200])
        check("started" not in r.stderr,
              "it does not claim to have started anything", r.stderr[:300])
        check(not port_open(), "nothing was started as a side effect")
        check("no model is configured yet" in r.stderr,
              "the user still gets the three-path guide", r.stderr[:300])
    finally:
        kill_standin()
        wait_port(gone=True)
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def case_credential_beats_autostart():
    """③ 有凭据时不得去拉起本地服务——凭据优先。"""
    if port_open():
        check(False, "port %d free before the credential case" % PORT)
        return
    fake_dir = make_fake_ollama_dir()
    home, work = fresh()
    try:
        env = clean_env(home, path_prefix=fake_dir,
                        extra={"PATH": fake_dir + ":" + os.environ.get("PATH", ""),
                               "CODE888_CLAUDE_API_KEY": "sk-ant-e2e-invalid"})
        r = analyze(env, work)
        out = (r.stdout or "") + (r.stderr or "")
        check("started" not in (r.stderr or ""),
              "a configured credential does not trigger an autostart",
              (r.stderr or "")[:300])
        check(not port_open(), "no local server was started for a credential run")
        check("403" in out or "401" in out or "authenticat" in out.lower(),
              "the credential run went to its vendor", out[-200:])
    finally:
        kill_standin()
        wait_port(gone=True)
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)
        shutil.rmtree(fake_dir, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: ollama-autostart binary not executable: %s" % BIN)
        return 91
    if not os.path.exists(STANDIN):
        print("FAIL: ollama-autostart standin missing: %s" % STANDIN)
        return 92
    case_already_installed_not_running()
    case_not_installed()
    case_credential_beats_autostart()
    if fail:
        print("FAILED: check-ollama-autostart")
        return 1
    print("PASS: check-ollama-autostart (starts a stopped ollama and says so, "
          "does not invent one when absent, credentials win)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
