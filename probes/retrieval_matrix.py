#!/usr/bin/env python3
"""跨产品检索矩阵（R113）。

## 要回答什么

给五家接**同一个真实模型**（本机 magpie 网关的 DeepSeek-V4.1-Flash，回环无需 key），
同一题面，看它们**是否真的调用检索工具并把答案答对**。

这是 R112 开的二元维度的正经测量：判「做到 / 做不到」，不判秒数。

## 判据

- TOOL   ：进程确实发起了检索类工具调用（从产品自己的会话/事件里取，不看文本猜测）
- RIGHT  ：最终输出出现正确文件名
- EXACT  ：文件名与正确行号（31）同时出现

**只把 RIGHT/EXACT 当结果**。TOOL 只是解释：调了工具却没答对，说明工具结果没被用上。

## 为什么不把「用 qwen2.5:0.5b」的版本当结论

R113 先试了小模型，五家（含 code888 自己）全部 0/5，code888 的 tool_use 事件数为 0。
那测的是**模型会不会用工具**，不是产品差异。换成会调工具的模型才测得到产品。

用法：python3 probes/retrieval_matrix.py [--only name,name]
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = "/home/dtamade/projects/code888"
MODEL = os.environ.get("R113_MODEL", "raccoon/sn-deepseek-v4-1-flash-1017")
ENDPOINT = os.environ.get("R113_ENDPOINT", "http://127.0.0.1:3425/v1")
SYM = "neonNeedleQ7xv"
ANS_FILE = "zeta_probe_unit.pas"
ANS_LINE = "42"
PROMPT = (
    "Search the src/ directory for the exact string %s using your file-search "
    "tool (grep/search). Do not guess. Then report the file path and line "
    "number where it is defined, in the form <path>:<line>." % SYM
)


NEEDLE = "neonNeedleQ7xv"
NEEDLE_FILE = "zeta_probe_unit.pas"
NEEDLE_LINE = "42"


def mkwork():
    """在隔离副本里放一道**只能靠检索答出**的题。

    R113 的负控教训：直接问真仓库里的 kMcpConfigMaxServers，模型有记忆，
    甚至对不存在的符号也会编一个路径（`fake_symbol.cpp`）。那样的「答对」
    分不清是检索还是背诵。

    所以：拷贝 src 到临时目录，把目标文件改名、符号改名、行号固定在第 42 行。
    名字是随机串，**不可能被记住**；答对只能来自真的读了文件。
    """
    w = tempfile.mkdtemp(prefix="r113w-")
    dst = os.path.join(w, "src")
    shutil.copytree(os.path.join(ROOT, "src"), dst)
    # 删掉原文件，避免原符号仍可被命中
    orig = os.path.join(dst, "code888.tools.mcp.config.pas")
    if os.path.exists(orig):
        os.remove(orig)
    lines = ["unit zeta_probe_unit;", "{$mode objfpc}", "interface", "const"]
    lines += ["  filler_%d = %d;" % (i, i) for i in range(1, 38)]
    lines += ["  %s = 1024;" % NEEDLE]          # 第 42 行
    lines += ["implementation", "end."]
    assert lines[41].strip().startswith(NEEDLE), lines[41]
    with open(os.path.join(dst, NEEDLE_FILE), "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    return w


def run(argv, env_extra, setup=None, timeout=1500):
    home = tempfile.mkdtemp(prefix="r113h-")
    work = mkwork()
    try:
        if setup:
            setup(home)
        env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
        env["HOME"] = home
        env.update({k: v.replace("{home}", home) for k, v in env_extra.items()})
        # {home} 也要作用于 argv —— 探针里 dsh 的 --patch 路径就是走这里，
        # 之前只替换环境变量，导致 dsh 拿到字面量 "{home}/..." 的路径，
        # patch 没生效、用的是官方端点（R113 实测踩到）。
        argv = [a.replace("{home}", home) for a in argv]
        try:
            p = subprocess.run(argv, capture_output=True, text=True, env=env,
                               cwd=work, timeout=timeout, stdin=subprocess.DEVNULL)
            out = (p.stdout or "") + (p.stderr or "")
        except subprocess.TimeoutExpired:
            out = "<timeout>"
        used = detect_tool_use(argv[0], home, out)
        return out, used
    finally:
        shutil.rmtree(work, ignore_errors=True)


def detect_tool_use(binpath, home, out):
    """从产品自己的记录里判断是否发起过检索类工具调用。"""
    # code888：会话事件里的 tool_use part
    sess = os.path.join(home, ".code888", "sessions")
    if os.path.isdir(sess):
        for d, _, fs in os.walk(sess):
            if "events.jsonl" in fs:
                for line in open(os.path.join(d, "events.jsonl"), encoding="utf-8"):
                    try:
                        ev = json.loads(line)
                    except Exception:
                        continue
                    if ev.get("kind") != "message_appended":
                        continue
                    for part in (ev.get("payload") or {}).get("parts") or []:
                        if part.get("kind") == "tool_use":
                            return True
    # 其它家：从输出里找工具执行痕迹（它们没有统一的本地事件格式）
    # dsh 的工具痕迹出现在 reasoning 文本里（"Let me grep." / "Found 3 matches"），
    # 也认「找到匹配」这种只有真跑过检索才写得出的话。
    return bool(re.search(r"\b(grep|rg|search_files|Grep|Glob|matches? found|Found \d+ match)",
                          out, re.I))


def verdict(out):
    right = ANS_FILE in out
    exact = right and re.search(r":\s*%s\b|\bline\s*%s\b|'%s'" % (ANS_LINE, ANS_LINE, ANS_LINE),
                                out, re.I) is not None
    return right, bool(exact)


def setup_codex(home):
    d = os.path.join(home, ".codex")
    os.makedirs(d, mode=0o700, exist_ok=True)
    with open(os.path.join(d, "config.toml"), "w") as f:
        f.write('model_provider = "local"\nmodel = "%s"\n'
                '[model_providers.local]\nname = "local"\n'
                'base_url = "%s"\nwire_api = "responses"\n' % (MODEL, ENDPOINT))
    with open(os.path.join(d, "auth.json"), "w") as f:
        json.dump({"OPENAI_API_KEY": "sk-local"}, f)


def setup_opencode(home):
    d = os.path.join(home, ".config", "opencode")
    os.makedirs(d, mode=0o700, exist_ok=True)
    with open(os.path.join(d, "opencode.json"), "w") as f:
        json.dump({"provider": {"local": {
            "npm": "@ai-sdk/openai-compatible", "name": "local",
            "options": {"baseURL": ENDPOINT, "apiKey": "sk-local"},
            "models": {MODEL: {"name": MODEL}}}},
            "model": "local/" + MODEL}, f)


def setup_grok(home):
    d = os.path.join(home, ".grok")
    os.makedirs(d, mode=0o700, exist_ok=True)
    with open(os.path.join(d, "config.toml"), "w") as f:
        f.write('[model.local]\nmodel = "%s"\nbase_url = "%s"\n'
                'name = "local"\napi_key = "sk-local"\ncontext_window = 200000\n'
                % (MODEL, ENDPOINT))


def setup_dsh(home):
    os.makedirs(os.path.join(home, ".dsh"), mode=0o700, exist_ok=True)
    with open(os.path.join(home, "r113.patch.yaml"), "w") as f:
        f.write("""- id: llm-deepseek
  config:
    baseURL: {ep}
    models:
      - id: {m}
        name: {m}
        contextWindow: 200000
        inputModalities: [text]
        systemPromptUpdate: in-history
        toolUpdate: addition-only
- id: agent-default-model
  config:
    provider: deepseek-official
    model: {m}
""".format(ep=ENDPOINT, m=MODEL))


CASES = {
    "code888": (["%s/build/bin/code888" % ROOT, "--tools", "--profile", "full-access",
                 "analyze", "--local", "--provider", "openai_compat",
                 "--model", MODEL, "--effort", "low", PROMPT],
                {"CODE888_HOME": "{home}/.code888", "CODE888_SECRETS_BACKEND": "file",
                 "CODE888_OPENAI_API_KEY": "sk-local",
                 "CODE888_OPENAI_BASE_URL": ENDPOINT},
                None),
    "opencode": (["opencode", "run", PROMPT], {}, setup_opencode),
    "codex": (["codex", "exec", "--skip-git-repo-check", PROMPT],
              {"CODEX_HOME": "{home}/.codex"}, setup_codex),
    "dsh": (["dsh", "--from-default-profile", "headless", "--profile", "r113",
             "--patch", "{home}/r113.patch.yaml", PROMPT],
            {"DSH_HOME": "{home}/.dsh", "DEEPSEEK_API_KEY": "sk-local"}, setup_dsh),
    "grok": (["grok", "--model", "local", "-p", PROMPT], {}, setup_grok),
}


def main():
    only = None
    if "--only" in sys.argv:
        only = set(sys.argv[sys.argv.index("--only") + 1].split(","))
    print("model=%s\nendpoint=%s\nanswer=%s:%s\n" % (MODEL, ENDPOINT, ANS_FILE, ANS_LINE))
    rows = []
    for name, (argv, envx, setup) in CASES.items():
        if only and name not in only:
            continue
        if shutil.which(argv[0]) is None and not argv[0].startswith("/"):
            print("%-9s SKIP (not installed)" % name)
            continue
        out, used = run(argv, envx, setup)
        right, exact = verdict(out)
        rows.append((name, used, right, exact))
        tail = " ".join(out.split())[-200:]
        print("%-9s tool=%-5s right=%-5s exact=%-5s | %s"
              % (name, used, right, exact, tail))
    if rows:
        print("\n单元格：%s" % "  ".join(
            "%s=%s" % (n, "RIGHT" if (r and e) else ("partial" if r else "WRONG"))
            for n, u, r, e in rows))
    return 0


if __name__ == "__main__":
    sys.exit(main())
