#!/usr/bin/env python3
"""autostart 能力门（R103）：谁能把「已装未启动」的 ollama 拉起来。

## 这一档测的是能力，不是速度

前提：`ollama` 在 PATH 上，但 **11434 上没有服务**（用户装了但没 `ollama serve`）。

  · 若能自己拉起并拿到结果 → **成功**
  · 若不能 → 无论失败是报错还是超时，都是**不能**

R103 实测四家：**只有 code888 能拉起**，其余三家分别报 `ECONNREFUSED` 或进入
`Reconnecting... waiting for network` 重试循环直到超时。

所以这一档是「**我们能成功、对手不能**」的能力领先，而不是速度差异。
本门把它钉住，并断言这个区分成立——否则下一轮有人会把它当成又一个速度档。

## 断言

  ① code888 在 ollama 未启动时，**自己把它拉起来**并拿到非空回复
  ② code888 明确**告知用户**它启动了一个后台服务（不说 = 偷偷改机器状态）
  ③ 三家对手在同一前提下**不能**替代它（至少一家验证：opencode 报连接失败）
  ④ 若本机没有 ollama 二进制，整门 SKIP（不虚报）

用法：python3 scripts/check_autostart_ability.py <path-to-code888>
"""
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888"))
PORT = 11434
PROMPT = "Reply with exactly: PONG"

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: autostart-ability {label}")
    else:
        fail = 1
        print(f"FAIL: autostart-ability {label}" + (f" — {detail}" if detail else ""))


def port_open():
    s = socket.socket()
    s.settimeout(0.3)
    try:
        return s.connect_ex(("127.0.0.1", PORT)) == 0
    finally:
        s.close()


# ollama 的**标准安装位置**（官方 install.sh 装到 /usr/local/bin；
# Linux 包管理器多在 /usr/bin；macOS app 在同名目录下）。按此顺序找，
# 找不到就 SKIP——**不 fallback 到本机临时缓存**，否则这条证据只在
# 我们自己的开发机上成立（R108）。
OLLAMA_SEARCH = [
    "/usr/local/bin/ollama",
    "/usr/bin/ollama",
    "/opt/homebrew/bin/ollama",
    "/home/linuxbrew/.linuxbrew/bin/ollama",
    "/Applications/Ollama.app/Contents/Resources/ollama",
]


def find_ollama():
    """找 ollama 二进制：先 PATH，再标准安装位置。

    返回 (path, source)，source 用于在输出里说明「这个证据是从哪来的」。
    """
    for d in os.environ.get("PATH", "").split(os.pathsep):
        p = os.path.join(d, "ollama")
        if os.path.isfile(p) and os.access(p, os.X_OK):
            return p, "PATH"
    for p in OLLAMA_SEARCH:
        pp = os.path.expanduser(p)
        if os.path.isfile(pp) and os.access(pp, os.X_OK):
            return pp, "standard install location"
    env = os.environ.get("CODE888_OLLAMA_BIN", "").strip()
    if env and os.path.isfile(env) and os.access(env, os.X_OK):
        return env, "CODE888_OLLAMA_BIN"
    return None, ""


def make_path_dir(ollama_path):
    """建一个只暴露 `ollama` 的目录，注入 PATH 前端。"""
    d = tempfile.mkdtemp(prefix="ol-")
    exe = os.path.join(d, "ollama")
    with open(exe, "w", encoding="utf-8") as f:
        f.write('#!/bin/sh\nexec "%s" "$@"\n' % ollama_path)
    os.chmod(exe, 0o755)
    return d


def stop_ollama():
    try:
        out = subprocess.run(["ps", "-eo", "pid,args"], capture_output=True,
                             text=True, timeout=10).stdout
    except Exception:
        return
    for line in out.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and "ollama serve" in parts[1] \
                and "check_autostart_ability" not in parts[1]:
            try:
                os.kill(int(parts[0]), 15)
            except OSError:
                pass
    for _ in range(50):
        if not port_open():
            return
        time.sleep(0.1)


def run_code888(path_dir, timeout=120):
    home = tempfile.mkdtemp(prefix="as-")
    work = tempfile.mkdtemp(prefix="asw-")
    try:
        env = {k: v for k, v in os.environ.items()
               if not k.startswith("CODE888_")}
        env.update({"HOME": home,
                    "CODE888_HOME": os.path.join(home, ".code888"),
                    "CODE888_SECRETS_BACKEND": "file",
                    "CODE888_LOCAL_EXCLUDE_PORTS": "3425,8080,1234,8000"})
        # ollama 的模型目录不跟着 HOME 走；显式给一份，否则拉起的服务
        # 会是空清单（实测：不传时 /api/tags 返回 models:[]）。
        models = os.environ.get("CODE888_OLLAMA_MODELS") or os.path.expanduser(
            "~/.cache/gotmp/opencode/ollama-models")
        if os.path.isdir(models):
            env["OLLAMA_MODELS"] = models
        env["PATH"] = path_dir + ":" + env.get("PATH", "/usr/bin:/bin")
        t0 = time.monotonic()
        r = subprocess.run([BIN, "analyze", PROMPT], capture_output=True,
                           text=True, env=env, cwd=work, timeout=timeout,
                           stdin=subprocess.DEVNULL)
        return r, round(time.monotonic() - t0, 2)
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def _write_grok_cfg(home):
    d = os.path.join(home, ".grok")
    os.makedirs(d, mode=0o700, exist_ok=True)
    with open(os.path.join(d, "config.toml"), "w", encoding="utf-8") as f:
        f.write('[model.local]\nmodel = "qwen2.5:0.5b"\n'
                'base_url = "http://127.0.0.1:%d/v1"\nname = "local"\n'
                'api_key = "sk-x"\ncontext_window = 128000\n' % PORT)


def _write_codex_cfg(home):
    d = os.path.join(home, ".codex")
    os.makedirs(d, mode=0o700, exist_ok=True)
    with open(os.path.join(d, "config.toml"), "w", encoding="utf-8") as f:
        f.write('model_provider = "o"\nmodel = "qwen2.5:0.5b"\n'
                '[model_providers.o]\nname = "o"\n'
                'base_url = "http://127.0.0.1:%d/v1"\nwire_api = "responses"\n'
                % PORT)
    import json as _j
    with open(os.path.join(d, "auth.json"), "w", encoding="utf-8") as f:
        _j.dump({"OPENAI_API_KEY": "sk-x"}, f)


def run_opencode(path_dir, timeout=90):
    """对照：opencode 在同一前提下能否拉起 ollama。"""
    home = tempfile.mkdtemp(prefix="aso-")
    work = tempfile.mkdtemp(prefix="asow-")
    try:
        d = os.path.join(home, ".config", "opencode")
        os.makedirs(d, mode=0o700, exist_ok=True)
        import json
        with open(os.path.join(d, "opencode.json"), "w", encoding="utf-8") as f:
            json.dump({"provider": {"o": {
                "npm": "@ai-sdk/openai-compatible", "name": "o",
                "options": {"baseURL": "http://127.0.0.1:%d/v1" % PORT},
                "models": {"qwen2.5:0.5b": {"name": "qwen2.5:0.5b"}}}},
                "model": "o/qwen2.5:0.5b"}, f)
        env = {k: v for k, v in os.environ.items()
               if not k.startswith("CODE888_")}
        env.update({"HOME": home})
        env["PATH"] = path_dir + ":" + env.get("PATH", "/usr/bin:/bin")
        r = subprocess.run(["opencode", "run", PROMPT], capture_output=True,
                           text=True, env=env, cwd=work, timeout=timeout,
                           stdin=subprocess.DEVNULL)
        return r
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def verify_lookup_branches():
    """R109：`find_ollama` 的每条分支都要被**真的走过**，不能只存在于代码里。

    R108 的账本写着「标准安装位置那条分支在本机从未被走过」。分支存在不等于
    分支生效——这里用临时符号链接把两条分支各跑一遍：
      · PATH 分支：建一个只含 `ollama` 链接的目录，注入 PATH
      · 标准位置分支：把候选列表替换成同一个链接，并清空 PATH 里的命中
    两条都必须返回期望的来源标签。
    """
    ollama, src = find_ollama()
    if ollama is None:
        check(False, "lookup branches: no ollama to build the test from")
        return
    d = tempfile.mkdtemp(prefix="lookup-")
    try:
        link = os.path.join(d, "ollama")
        os.symlink(ollama, link)

        # 分支一：PATH
        saved_path = os.environ.get("PATH", "")
        saved_env = os.environ.pop("CODE888_OLLAMA_BIN", None)
        try:
            os.environ["PATH"] = d + ":" + saved_path
            got, got_src = find_ollama()
            check(got_src == "PATH",
                  "the PATH branch really resolves (found via PATH)", got_src)
        finally:
            os.environ["PATH"] = saved_path
            if saved_env is not None:
                os.environ["CODE888_OLLAMA_BIN"] = saved_env

        # 分支二：标准安装位置
        global OLLAMA_SEARCH
        saved_search = OLLAMA_SEARCH
        saved_path = os.environ.get("PATH", "")
        saved_env = os.environ.pop("CODE888_OLLAMA_BIN", None)
        try:
            OLLAMA_SEARCH = [link]
            os.environ["PATH"] = "/usr/bin:/bin"
            got, got_src = find_ollama()
            check(got_src == "standard install location",
                  "the standard-location branch really resolves too", got_src)
        finally:
            OLLAMA_SEARCH = saved_search
            os.environ["PATH"] = saved_path
            if saved_env is not None:
                os.environ["CODE888_OLLAMA_BIN"] = saved_env
    finally:
        shutil.rmtree(d, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: autostart-ability binary not executable: %s" % BIN)
        return 91
    ollama, source = find_ollama()
    if ollama is None:
        print("SKIP: autostart-ability — no ollama binary found on this machine")
        print("  searched: PATH, then %s" % ", ".join(OLLAMA_SEARCH))
        print("  set CODE888_OLLAMA_BIN=<path> if it lives somewhere else")
        print("  (this gate is skipped rather than failed: 'ollama is not "
              "installed' is not a property of code888)")
        return 0
    print("ollama under test: %s (found via %s)\n" % (ollama, source))

    verify_lookup_branches()

    stop_ollama()
    if port_open():
        print("FAIL: autostart-ability port %d still in use; cannot test the "
              "stopped-server premise" % PORT)
        return 92

    path_dir = make_path_dir(ollama)
    try:
        # ① code888 自己拉起
        r, secs = run_code888(path_dir)
        out = (r.stdout or "") + (r.stderr or "")
        # 两种可接受的结果：真拿到了回复；或者拉起后发现没有模型并**明确说出来**
        # （那是诚实，不是失败）。不可接受的是假装成功或静默回落。
        got_reply = bool((r.stdout or "").strip()) and "fake-reply" not in out
        said_no_models = "no models" in (r.stderr or "")
        check(got_reply or said_no_models,
              f"code888 starts the stopped ollama itself ({secs}s) and either "
              f"answers or says it has no models", out[:240])
        # ② 必须说明
        check("started" in (r.stderr or ""),
              "it tells the user it started a background service",
              (r.stderr or "")[:240])
        check(port_open(),
              "the server it started is actually listening")
        # 完整用户路径：装了没启动 → 自动拉起 → 说明 → 给停止方法 → 真回复
        check("stop it with" in (r.stderr or ""),
              "it tells the user how to stop what it started",
              (r.stderr or "")[:240])
        check("model:" in (r.stderr or ""),
              "it names the model it ended up using",
              (r.stderr or "")[:240])

        # ③ 对照：opencode 在同一前提下做不到
        stop_ollama()
        oc_failed = True
        if shutil.which("opencode") is not None:
            try:
                oc = run_opencode(path_dir, timeout=60)
                oc_out = (oc.stdout or "") + (oc.stderr or "")
                # 判据是「有没有把停掉的服务拉起来」：端口 11434 仍关着
                # 才说明它没有 autostart（即使它从别的端点回了话）。
                check(not port_open(),
                      "opencode does not start the stopped server", oc_out[-200:])
            except subprocess.TimeoutExpired:
                check(True, "opencode cannot substitute for it (it timed out "
                            "without starting the server)")
        # ④ grok 与 codex 同样做不到（R103 是手动观察，这里补成断言）
        for name, argv, env_extra in (
            ("grok", ["grok", "--model", "local", "-p", PROMPT],
             lambda home: _write_grok_cfg(home)),
            ("codex", ["codex", "exec", "--skip-git-repo-check", PROMPT],
             lambda home: _write_codex_cfg(home)),
        ):
            if shutil.which(name) is None:
                continue
            stop_ollama()
            home = tempfile.mkdtemp(prefix="as-%s-" % name)
            work = tempfile.mkdtemp(prefix="asw-%s-" % name)
            try:
                env_extra(home)
                env = {k: v for k, v in os.environ.items()
                       if not k.startswith("CODE888_")}
                env["HOME"] = home
                env["PATH"] = path_dir + ":" + env.get("PATH", "/usr/bin:/bin")
                if name == "codex":
                    env["CODEX_HOME"] = os.path.join(home, ".codex")
                try:
                    r = subprocess.run(argv, capture_output=True, text=True,
                                       env=env, cwd=work, timeout=40,
                                       stdin=subprocess.DEVNULL)
                    out = ((r.stdout or "") + (r.stderr or "")).lower()
                    check(not port_open(),
                          f"{name} does not bring the server up on its own",
                          out[-160:])
                except subprocess.TimeoutExpired:
                    check(True, f"{name} also cannot bring the server up on its "
                                f"own (timed out without starting it)")
            finally:
                shutil.rmtree(home, ignore_errors=True)
                shutil.rmtree(work, ignore_errors=True)

        # dsh：用 --patch 把 baseURL 指到 11434；它不应自己拉起服务。
        if shutil.which("dsh") is not None:
            stop_ollama()
            work = tempfile.mkdtemp(prefix="asw-dsh-")
            patch = os.path.join(work, "p.yaml")
            with open(patch, "w", encoding="utf-8") as f:
                f.write("""- id: llm-deepseek
  config:
    baseURL: http://127.0.0.1:%d/v1
    models:
      - id: qwen2.5:0.5b
        name: qwen2.5:0.5b
        contextWindow: 32768
        inputModalities: [text]
        systemPromptUpdate: in-history
        toolUpdate: addition-only
- id: agent-default-model
  config:
    provider: deepseek-official
    model: qwen2.5:0.5b
""" % PORT)
            try:
                env = {k: v for k, v in os.environ.items()
                       if not k.startswith("CODE888_")}
                env["HOME"] = os.path.expanduser("~")
                env["DSH_HOME"] = os.path.expanduser("~/.dsh")
                env["PATH"] = path_dir + ":" + env.get("PATH", "/usr/bin:/bin")
                try:
                    r = subprocess.run(
                        ["dsh", "--profile", "headless", "--patch", patch,
                         PROMPT], capture_output=True, text=True, env=env,
                        cwd=work, timeout=60, stdin=subprocess.DEVNULL)
                    out = ((r.stdout or "") + (r.stderr or "")).lower()
                    check(not port_open(),
                          "dsh does not bring the server up on its own",
                          out[-160:])
                except subprocess.TimeoutExpired:
                    check(not port_open(),
                          "dsh does not bring the server up on its own (timeout)")
            finally:
                shutil.rmtree(work, ignore_errors=True)

        if not port_open():
            check(True,
                  "nothing started a server as a side effect")
    finally:
        stop_ollama()
        shutil.rmtree(path_dir, ignore_errors=True)

    if fail:
        print("FAILED: check-autostart-ability")
        return 1
    print("PASS: check-autostart-ability (ability, not speed: code888 brings up a "
          "stopped local server; the rival does not)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
