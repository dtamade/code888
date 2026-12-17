#!/usr/bin/env python3
"""零配置引导门（R78）：三条路径必须完整，且每条都能照做。

背景：零配置且无本机模型时，code888 输出 fake-reply。opencode 在这一档有
内置免费档，能真出结果；我们不做免费档，所以这一档的正确目标不是「也成功」，
而是**失败可操作**：用户看完提示就能挑一条路照做。

本门不看文案写得好不好，只看两件事：
  ① 三条路径（本机模型 / 已有凭据 / 向导）都被提到；
  ② **每条路径给出的命令真的能执行**——照抄那条命令，得到可接受的结果。

②是最重要的：一条「建议你运行 code888 init」但实际报 `requires a TTY` 的
提示，比不给提示更糟（用户试了才知道没用）。

用法：python3 scripts/check_zero_config_guide.py <path-to-code888>
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
STUB = os.path.join(ROOT, "e2e", "ollama_stub.py")

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: zero-config-guide {label}")
    else:
        fail = 1
        print(f"FAIL: zero-config-guide {label}" + (f" — {detail}" if detail else ""))


def fresh_home():
    h = tempfile.mkdtemp(prefix="zcg-")
    os.makedirs(os.path.join(h, ".code888"), mode=0o700, exist_ok=True)
    return h


def clean_env(home, extra=None):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file"})
    if extra:
        env.update(extra)
    return env


def run(home, *args, stdin=None, cwd=None, timeout=90, extra=None):
    return subprocess.run([BIN, *args], capture_output=True, text=True,
                          env=clean_env(home, extra), cwd=cwd,
                          input=stdin, timeout=timeout)


def guide_text(home):
    """取零配置 analyze 的引导文本（stderr）。"""
    w = tempfile.mkdtemp(prefix="zcg-w-")
    try:
        r = run(home, "analyze", "hi", cwd=w)
        return r.stderr
    finally:
        shutil.rmtree(w, ignore_errors=True)


def case_lists_all_three(home):
    """① 三条路径都在。"""
    g = guide_text(home)
    check("A." in g and "B." in g and "C." in g,
          "the guide lists three labelled paths", g[:200])
    check(re.search(r"ollama", g, re.I) is not None,
          "path A names the local-model option", g[:300])
    check(re.search(r"code888 login", g) is not None,
          "path B names the login command", g[:300])
    check(re.search(r"code888 init", g) is not None,
          "path C names the guided setup", g[:300])


def case_path_b_executable(home):
    """② B：照抄 `echo $KEY | code888 login <p> --api-key-stdin` 必须成功。"""
    r = subprocess.run([BIN, "login", "anthropic", "--api-key-stdin"],
                       capture_output=True, text=True,
                       env=clean_env(home), input="sk-r78-guide\n", timeout=60)
    out = r.stdout + r.stderr
    check(r.returncode == 0, "path B command actually works", out[:200])
    check("logged in" in out.lower(), "path B reports success", out[:200])

    # 登录后同样的 analyze 不应再是 fake
    w = tempfile.mkdtemp(prefix="zcg-w2-")
    try:
        r2 = run(home, "analyze", "hi", cwd=w)
        check("builtin" not in r2.stderr,
              "after path B the builtin notice is gone", r2.stderr[:200])
    finally:
        shutil.rmtree(w, ignore_errors=True)


def case_path_c_executable(home):
    """② C：`init --non-interactive` 必须真能跑（无 TTY 场景）。"""
    r = run(home, "init", "--non-interactive", stdin="")
    out = r.stdout + r.stderr
    check(r.returncode == 0, "path C non-interactive command works without a TTY",
          out[:240])
    check("config" in out.lower(),
          "path C reports what it wrote", out[-300:])


def case_path_a_executable(home):
    """② A：给出 `ollama serve` 后，analyze 必须真能用上本机模型。

    本机没装 ollama 时，用等价的本机 OpenAI 兼容服务验证同一条路径可达
    （发现逻辑与 Ollama 无关，只认回环端口）。
    """
    port_open = False
    try:
        import socket
        s = socket.socket()
        s.settimeout(0.3)
        port_open = s.connect_ex(("127.0.0.1", 11434)) == 0
        s.close()
    except OSError:
        pass
    if port_open:
        check(False, "port 11434 free before path A", "something is listening")
        return
    stub = subprocess.Popen([sys.executable, STUB, "11434"],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        import time
        for _ in range(60):
            try:
                s = socket.socket()
                s.settimeout(0.2)
                ok = s.connect_ex(("127.0.0.1", 11434)) == 0
                s.close()
                if ok:
                    break
            except OSError:
                pass
            time.sleep(0.1)
        w = tempfile.mkdtemp(prefix="zcg-w3-")
        try:
            r = run(home, "analyze", "hi", cwd=w)
            check("builtin" not in r.stderr,
                  "path A: a local server makes the builtin notice disappear",
                  r.stderr[:240])
            check("local model server" in r.stderr,
                  "path A: the local server is named", r.stderr[:240])
        finally:
            shutil.rmtree(w, ignore_errors=True)
    finally:
        stub.kill()
        stub.wait(timeout=5)


def case_stdout_stays_clean(home):
    w = tempfile.mkdtemp(prefix="zcg-w4-")
    try:
        r = run(home, "analyze", "hi", cwd=w)
        check(r.stdout.strip() == "fake-reply",
              "the guide does not pollute stdout", repr(r.stdout[:80]))
    finally:
        shutil.rmtree(w, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: zero-config-guide binary not executable: %s" % BIN)
        return 91
    home = fresh_home()
    try:
        case_lists_all_three(home)
        case_stdout_stays_clean(home)
        case_path_c_executable(fresh_home())
        case_path_b_executable(fresh_home())
        case_path_a_executable(fresh_home())
    finally:
        shutil.rmtree(home, ignore_errors=True)
    if fail:
        print("FAILED: check-zero-config-guide")
        return 1
    print("PASS: check-zero-config-guide (three paths listed, each one runnable, "
          "stdout clean)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
