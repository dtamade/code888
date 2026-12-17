#!/usr/bin/env python3
"""从冒烟输出到首个真实回复的人工步骤门（R81）。

## 度量的是什么

零配置下 `analyze` 给出冒烟输出（fake-reply）加三路径引导。本门度量
「**按引导做之后，还要几步才能拿到真实回复**」——这是用户真实会走的路，
也是 R74–R80 一直落后于 opencode 的那一格的具体形状。

两条路径（对应引导里的 B 与 A）：

  B. 已有厂商 key：`echo $KEY | code888 login <p> --api-key-stdin` → `analyze`
     计 2 步。断言：**登录后同一个工作目录里再 analyze，必须到达厂商**。
  A. 本机模型：`ollama serve` → `analyze`
     计 2 步（服务已在跑时 1 步）。断言：必须真出结果。

## 为什么这条门重要

R81 之前，路径 B 是**两步走不通**：第一次 analyze 会把 `provider=fake`
写进会话记录，之后登录真凭据，同一个工作目录里 analyze 仍返回 fake-reply。
用户照着我们给的引导做，却拿不到结果。本门钉住这条不回归。

用法：python3 scripts/check_first_reply_steps.py <path-to-code888>
"""
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
STUB = os.path.join(ROOT, "e2e", "ollama_stub.py")
PORT = 11434

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: first-reply-steps {label}")
    else:
        fail = 1
        print(f"FAIL: first-reply-steps {label}" + (f" — {detail}" if detail else ""))


def port_open():
    s = socket.socket()
    s.settimeout(0.3)
    try:
        return s.connect_ex(("127.0.0.1", PORT)) == 0
    finally:
        s.close()


def clean_env(home, extra=None):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file"})
    if extra:
        env.update(extra)
    return env


def fresh():
    h = tempfile.mkdtemp(prefix="frs-")
    w = tempfile.mkdtemp(prefix="frsw-")
    os.makedirs(os.path.join(h, ".code888"), mode=0o700, exist_ok=True)
    return h, w


def run(env, cwd, *args, stdin=None, timeout=120):
    return subprocess.run([BIN, *args], capture_output=True, text=True,
                          env=env, cwd=cwd, input=stdin, timeout=timeout)


def reached_vendor(text):
    return re.search(r"\b(401|403|unauthori[sz]ed|invalid[_ ]api[_ ]key|"
                     r"authenticat)", text, re.I) is not None


def case_path_b_one_command():
    """R83：有 key 的用户**第一条命令**就该拿到真实结果。

    这是与 opencode 持平的形状：一条命令、零前置配置。
    判据不是「没报错」，而是「到达厂商鉴权边界」——用一把故意无效的 key，
    真请求必然被拒，但被拒本身就证明请求发出去了。

    两个入口都要测：
      · `--api-key-stdin`（全新 HOME，之前什么都没跑过）
      · `CODE888_*_API_KEY` 环境变量（同样全新 HOME）
    """
    # 入口一：stdin 提供 key，全新 HOME
    home, work = fresh()
    try:
        env0 = clean_env(home)
        p = subprocess.run([BIN, "analyze", "--provider", "anthropic",
                            "--api-key-stdin", "hi"],
                           capture_output=True, text=True, env=env0, cwd=work,
                           input="sk-ant-e2e-invalid\n", timeout=120)
        out = (p.stdout or "") + (p.stderr or "")
        check("stored API key" in out,
              "[1-command] stdin key is stored by the first command", out[:240])
        check(reached_vendor(out),
              "[1-command] stdin key reaches the vendor on the first command",
              out[-300:])
        check("fake-reply" not in out,
              "[1-command] the smoke reply never appears when a key is supplied",
              out[:200])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)

    # 入口二：环境变量，全新 HOME，不传任何 analyze 旗标
    home, work = fresh()
    try:
        env = clean_env(home, {"CODE888_CLAUDE_API_KEY": "sk-ant-e2e-invalid"})
        r = run(env, work, "analyze", "hi")
        out = (r.stdout or "") + (r.stderr or "")
        check(reached_vendor(out),
              "[1-command] an env key reaches the vendor on the first command",
              out[-300:])
        check("fake-reply" not in out,
              "[1-command] the smoke reply never appears with an env key",
              out[:200])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def case_path_b_two_commands():
    """R82 新增：路径 B 现在可以 2 条命令走通。

    第一条 `analyze` 拿冒烟输出 + 引导；第二条
    `analyze --provider X --api-key-stdin` 同时完成「存 key」与「发真请求」。
    这比先 login 再 analyze（3 条）少一步，是 R82 的核心收益。
    """
    home, work = fresh()
    steps = 0
    try:
        env0 = clean_env(home)
        r1 = run(env0, work, "analyze", "hi")
        steps += 1
        check(r1.stdout.strip() == "fake-reply",
              "[2-step] step 1 gives the smoke reply", repr(r1.stdout[:120]))

        p = subprocess.run([BIN, "analyze", "--provider", "anthropic",
                            "--api-key-stdin", "hi"],
                           capture_output=True, text=True, env=env0, cwd=work,
                           input="sk-ant-e2e-invalid\n", timeout=120)
        steps += 1
        out = (p.stdout or "") + (p.stderr or "")
        check("stored API key" in out,
              "[2-step] step 2 stores the key in the same command", out[:240])
        check(reached_vendor(out),
              "[2-step] step 2 also makes the real request", out[-300:])
        check(steps == 2,
              "[2-step] exploring first then configuring still fits in 2 commands",
              f"counted {steps}")
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def case_two_step_requires_provider():
    """负控：不带 --provider 时必须拒绝并说明，不能静默猜一家。"""
    home, work = fresh()
    try:
        p = subprocess.run([BIN, "analyze", "--api-key-stdin", "hi"],
                           capture_output=True, text=True,
                           env=clean_env(home), cwd=work,
                           input="sk-e2e\n", timeout=60)
        out = (p.stdout or "") + (p.stderr or "")
        check(p.returncode != 0,
              "[2-step] --api-key-stdin without --provider is refused",
              out[:200])
        check("requires --provider" in out,
              "[2-step] the refusal says what is missing", out[:240])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def case_path_b():
    """路径 B：冒烟 → login → 再 analyze。共 2 步，且必须到达厂商。

    关键：登录**在同一个工作目录**里进行——这正是用户照着引导做的顺序，
    也正是 R81 之前坏掉的地方（会话已记下 fake）。
    """
    home, work = fresh()
    steps = 0
    try:
        env0 = clean_env(home)
        r1 = run(env0, work, "analyze", "hi")
        steps += 1
        check(r1.stdout.strip() == "fake-reply",
              "step 1 gives the smoke reply", repr(r1.stdout[:120]))
        check("no model is configured yet" in r1.stderr,
              "step 1 also gives the guide", r1.stderr[:200])

        r2 = run(env0, work, "login", "anthropic", "--api-key-stdin",
                 stdin="sk-ant-e2e-invalid\n")
        steps += 1
        check(r2.returncode == 0, "step 2 logs in", (r2.stdout + r2.stderr)[:200])

        r3 = run(clean_env(home), work, "analyze", "hi")
        steps += 1
        out = (r3.stdout or "") + (r3.stderr or "")
        check(reached_vendor(out),
              "the next analyze in the same workspace reaches the vendor "
              "(no stale builtin session pinning)",
              out[-300:])
        check("builtin" not in (r3.stderr or ""),
              "the builtin notice is gone after logging in",
              (r3.stderr or "")[:240])
        check(steps == 3,
              "path B costs 3 commands total: smoke, login, reply",
              f"counted {steps}")
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def case_path_a():
    """路径 A：本机模型已在跑 → analyze 直接出结果（1 步）。"""
    if port_open():
        check(False, "port %d free before path A" % PORT,
              "something is already listening")
        return
    stub = subprocess.Popen([sys.executable, STUB, str(PORT)],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(80):
            if port_open():
                break
            time.sleep(0.1)
        home, work = fresh()
        try:
            r = run(clean_env(home), work, "analyze", "Reply with exactly: PONG")
            check(r.stdout.strip() == "PONG",
                  "path A needs one command once a local model is running",
                  repr(r.stdout[:160]))
        finally:
            shutil.rmtree(home, ignore_errors=True)
            shutil.rmtree(work, ignore_errors=True)
    finally:
        stub.kill()
        try:
            stub.wait(timeout=5)
        except Exception:
            pass


def case_explicit_provider_still_wins():
    """负控：显式 --provider 行为不变（不被上面的改动影响）。"""
    home, work = fresh()
    try:
        env = clean_env(home, {"CODE888_CLAUDE_API_KEY": "sk-ant-e2e-invalid"})
        r = run(env, work, "analyze", "--provider", "fake", "hi")
        check(r.stdout.strip() == "fake-reply",
              "an explicit --provider fake is still honoured", repr(r.stdout[:120]))
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: first-reply-steps binary not executable: %s" % BIN)
        return 91
    case_path_b()
    case_path_b_one_command()
    case_path_b_two_commands()
    case_two_step_requires_provider()
    case_path_a()
    case_explicit_provider_still_wins()
    if fail:
        print("FAILED: check-first-reply-steps")
        return 1
    print("PASS: check-first-reply-steps (a key in hand needs one command; "
          "smoke-then-login still works; local model still one)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
