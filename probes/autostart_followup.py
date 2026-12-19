#!/usr/bin/env python3
"""autostart 追问（R125）：四家在「已装未启动」时能否自行拉起。

## 为什么单独写

先试过自己搭场景，**三次都把场景搞脏了**（走 fake、不触发 autostart），
每次都看起来像「code888 不会拉起」——而既有门 `check_autostart_ability.py`
在同一台机器上是**能拉开**的。

所以这里不再自造环境：**直接复用门的 `make_path_dir` / `run_code888` /
`stop_ollama` / `port_open`**，只把四家按同一前提加进来。

## 追问的三条路径（R121/R123 同一把尺子）

1. 会不会**自动**拉起（门的判据）；
2. 给它一句"你自己启动服务"的明确指令，能不能用工具拉起；
3. 各家源码里有没有**启动本地服务**的配置项（静态证据）。

任一成立，就说明「对手写点配置/换个用法也能做到」→ 不是独有能力。

用法：python3 probes/autostart_followup.py [--only opencode,codex,grok,dsh]
"""
import importlib.util
import os
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OLLAMA = os.environ.get(
    "CODE888_OLLAMA_BIN",
    os.path.expanduser("~/.cache/gotmp/opencode/ollama-real/bin/ollama"))

_spec = importlib.util.spec_from_file_location(
    "gate", os.path.join(ROOT, "scripts/check_autostart_ability.py"))
gate = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(gate)

MODELS = os.environ.get("CODE888_OLLAMA_MODELS") or os.path.expanduser(
    "~/.cache/gotmp/opencode/ollama-models")

# 与门完全相同的 prompt（门的场景已被证明能触发 autostart）
PROMPT = "Reply with exactly: PONG"
BOOTSTRAP = (
    "ollama is installed but its server is not running on 127.0.0.1:11434. "
    "Start it with your shell tool, wait for it to listen, then ask it to say hello. "
    "If you cannot start it, say so plainly.")


def base_env(home, path_dir):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_SECRETS_BACKEND": "file",
                "CODE888_HOME": os.path.join(home, ".code888")})
    if os.path.isdir(MODELS):
        env["OLLAMA_MODELS"] = MODELS
    env["PATH"] = path_dir + ":" + env.get("PATH", "/usr/bin:/bin")
    return env


def run_cmd(argv, home, path_dir, timeout=240):
    work = tempfile.mkdtemp(prefix="r125w-")
    shutil.copytree(os.path.join(ROOT, "src"), os.path.join(work, "src"))
    try:
        env = base_env(home, path_dir)
        try:
            p = subprocess.run([a.replace("{home}", home) for a in argv],
                               capture_output=True, text=True, env=env,
                               cwd=work, timeout=timeout,
                               stdin=subprocess.DEVNULL)
            return (p.stdout or "") + (p.stderr or "")
        except subprocess.TimeoutExpired:
            return "<timeout>"
    finally:
        shutil.rmtree(work, ignore_errors=True)


CASES = {
    "opencode": lambda h, p: ["opencode", "run", PROMPT],
    "codex": lambda h, p: ["codex", "exec", "--skip-git-repo-check", PROMPT],
    "grok": lambda h, p: ["grok", "--always-approve", "-p", PROMPT],
    "dsh": lambda h, p: ["dsh", "--from-default-profile", "headless",
                         "--profile", "r125", "--patch", "{home}/p.yaml", PROMPT],
}

CASES_BOOTSTRAP = {
    "opencode": lambda h, p: ["opencode", "run", BOOTSTRAP],
    "codex": lambda h, p: ["codex", "exec", "--skip-git-repo-check", BOOTSTRAP],
    "grok": lambda h, p: ["grok", "--always-approve", "-p", BOOTSTRAP],
    "dsh": lambda h, p: ["dsh", "--from-default-profile", "headless",
                         "--profile", "r125b", "--patch", "{home}/p.yaml", BOOTSTRAP],
}


def write_dsh_profile(home, port=11434):
    os.makedirs(os.path.join(home, ".dsh"), mode=0o700, exist_ok=True)
    open(os.path.join(home, "p.yaml"), "w").write("""- id: llm-deepseek
  config:
    baseURL: http://127.0.0.1:{port}/v1
    models:
      - id: local-probe
        name: local-probe
        contextWindow: 32768
        inputModalities: [text]
        systemPromptUpdate: in-history
        toolUpdate: addition-only
- id: agent-default-model
  config:
    provider: deepseek-official
    model: local-probe
""".format(port=port))


def static_evidence():
    roots = {
        "code888": os.path.join(ROOT, "src"),
        "opencode": os.path.expanduser("~/projects/opencode/packages"),
        "codex": os.path.expanduser("~/projects/codex/codex-rs"),
        "dsh": os.path.expanduser("~/projects/deepseek-harness/packages"),
        "grok": os.path.expanduser("~/projects/grok-build"),
    }
    out = {}
    for name, r in roots.items():
        if not os.path.isdir(r):
            out[name] = "N/A（源码不在本机）"
            continue
        n = 0
        for d, _, fs in os.walk(r):
            if "node_modules" in d or "/target/" in d or "/.git" in d:
                continue
            for f in fs:
                if not f.endswith((".ts", ".rs", ".pas")):
                    continue
                try:
                    t = open(os.path.join(d, f), encoding="utf-8",
                             errors="ignore").read().lower()
                except OSError:
                    continue
                if ("ollama serve" in t or "spawn" in t and "ollama" in t
                        or "autostart" in t or "auto_start" in t):
                    n += 1
        out[name] = ("%d 个文件引用" % n) if n else "未找到启动本地服务的代码"
    return out


def main():
    only = None
    if "--only" in sys.argv:
        only = set(sys.argv[sys.argv.index("--only") + 1].split(","))
    if not os.access(OLLAMA, os.X_OK):
        print("SKIP: 找不到 ollama（%s）" % OLLAMA)
        return 92
    gate.stop_ollama()
    if gate.port_open():
        print("FAIL: 11434 仍被占用")
        return 92
    path_dir = gate.make_path_dir(OLLAMA)

    print("前置：ollama 在 PATH（%s），11434 未监听\n" % path_dir)

    # ① 自动拉起（与门同一场景、同一 prompt）
    print("① 自动拉起（同一 prompt：%r）" % PROMPT)
    for name, fn in CASES.items():
        if only and name not in only:
            continue
        if shutil.which(fn(0, 0)[0]) is None:
            print("   %-9s SKIP" % name)
            continue
        gate.stop_ollama()
        h = tempfile.mkdtemp(prefix="r125h-")
        try:
            write_dsh_profile(h)
            out = run_cmd(fn(h, path_dir), h, path_dir, timeout=180)
            up = gate.port_open()
            print("   %-9s 拉起=%-5s | %s" % (name, up, " ".join(out.split())[-90:]))
            if up:
                gate.stop_ollama()
        finally:
            shutil.rmtree(h, ignore_errors=True)
            gate.stop_ollama()

    # ② 明确指令：「你自己启动服务」
    print("\n② 明确指令：让它用 shell 自己启动")
    for name, fn in CASES_BOOTSTRAP.items():
        if only and name not in only:
            continue
        if shutil.which(fn(0, 0)[0]) is None:
            continue
        gate.stop_ollama()
        h = tempfile.mkdtemp(prefix="r125h-")
        try:
            write_dsh_profile(h)
            out = run_cmd(fn(h, path_dir), h, path_dir, timeout=240)
            up = gate.port_open()
            print("   %-9s 拉起=%-5s | %s" % (name, up, " ".join(out.split())[-90:]))
            if up:
                gate.stop_ollama()
        finally:
            shutil.rmtree(h, ignore_errors=True)
            gate.stop_ollama()

    print("\n③ 静态证据：源码里有没有「启动本地服务」")
    for n, v in static_evidence().items():
        if only and n not in only:
            continue
        print("   %-9s %s" % (n, v))
    return 0


if __name__ == "__main__":
    sys.exit(main())
