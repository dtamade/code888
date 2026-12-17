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
sys.path.insert(0, os.path.join(ROOT, "scripts"))
import ollama_provider  # noqa: E402

# R84：优先真 ollama，没有才用替身，并且**在输出里标注**。
PROV = ollama_provider.make_provider()
STANDIN = ollama_provider.STANDIN
if PROV is None:
    print("FAIL: ollama-autostart CODE888_OLLAMA_REQUIRE_REAL=1 but no real "
          "ollama was found (set CODE888_OLLAMA_BIN or put ollama on PATH)")
    sys.exit(93)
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
    """返回一个含 `ollama` 可执行文件的目录（真二进制或替身包装）。"""
    return PROV.path_env_dir()


def cleanup_dir(d):
    """只清理**我们创建的**目录。

    真 ollama 模式下 path_env_dir 返回的是二进制真实所在的目录——
    删它等于删用户装的东西。这是实测踩到的破坏性 bug：门曾把解包好的
    ollama-real/bin 整个删掉。规则：只删替身包装目录（PROV.workdir），
    其余一律不碰。
    """
    if d and PROV.workdir and os.path.abspath(d) == os.path.abspath(PROV.workdir):
        shutil.rmtree(d, ignore_errors=True)


def kill_started_server():
    """杀掉**本门拉起的任何本地模型服务**（替身或真 ollama）。

    真 ollama 是常驻进程，拉起后不会自己退出。每条腿结束都必须清掉，
    否则下一条腿会发现 11434 仍被占用而误报「端口不干净」——实测踩到。
    只匹配本门相关路径，绝不误伤用户自己起的 ollama。
    """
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
        if pid == me or "check_ollama_autostart" in args:
            continue
        if STANDIN in args or (PROV.is_real and PROV.path in args):
            try:
                os.kill(int(pid), 15)
            except OSError:
                pass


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

        # 真 ollama 档不能用「必须回 PONG」判：小模型（tinyllama 等）不一定
        # 遵循指令，那测的是模型能力而不是我们的链路。判据改为「拿到了非空的
        # 真实回复」——替身档仍可用严格 PONG。
        if PROV.is_real:
            ok_reply = bool(r.stdout.strip()) and "fake-reply" not in r.stdout
            label = "an installed-but-stopped real ollama is started and replies"
        else:
            ok_reply = "PONG" in r.stdout
            label = "an installed-but-stopped ollama is started and answers"
        check(ok_reply, label, out[:300])
        check("started" in r.stderr and "ollama serve" in r.stderr,
              "it tells the user it started a background service", r.stderr[:300])
        check("pkill" in r.stderr or "stop" in r.stderr,
              "it tells the user how to stop it", r.stderr[:300])
        check(port_open(), "the started server is actually listening")
    finally:
        kill_started_server()
        wait_port(gone=True)
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)
        cleanup_dir(fake_dir)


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
        kill_started_server()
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
        kill_started_server()
        wait_port(gone=True)
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)
        cleanup_dir(fake_dir)


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: ollama-autostart binary not executable: %s" % BIN)
        return 91
    if not os.path.exists(STANDIN):
        print("FAIL: ollama-autostart standin missing: %s" % STANDIN)
        return 92
    print(PROV.banner())
    case_already_installed_not_running()
    case_not_installed()
    case_credential_beats_autostart()
    PROV.cleanup()
    if fail:
        print("FAILED: check-ollama-autostart")
        return 1
    print("PASS: check-ollama-autostart (starts a stopped ollama and says so, "
          "does not invent one when absent, credentials win) using %s"
          % PROV.label())
    return 0


if __name__ == "__main__":
    sys.exit(main())
