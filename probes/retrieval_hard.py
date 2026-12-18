#!/usr/bin/env python3
"""更难检索对局（R114）：模糊描述 + 多跳，五家同一真模型。

## 为什么还要测

R113 证了「给定唯一字面量，五家都能定位」——那是速度，不是能力。
但「能 grep 一个已知串」离「能读懂一个陌生仓库」还很远。这一轮问两件事：

  · **模糊描述**：题面里**没有**任何可在源码里直接搜到的字面量，
    只能靠读代码/注释理解意图（"哪段代码在文件扫描触顶时截断输出"）。
  · **多跳**：答案要求顺调用链走两步
    （工作量上限常量 → 谁在用它 → 那个函数最终调用的递归函数是谁）。

## 判据（都是存在性，但都带负控）

每题给一组 **必须出现** 的关键词，和一组 **必须不出现** 的反串
（反串是「看起来像答案、其实不是」的东西）。只有同时满足才算对。

**负控**：同一模型被问一个仓库里**不存在**的概念，若它也编出具体文件名，
说明它在猜——那么这题上的「答对」也不可信，结论直接降级。

用法：python3 probes/retrieval_hard.py [--only q1,q2,q3]
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = "/home/dtamade/projects/code888"
MODEL = os.environ.get("R114_MODEL", "raccoon/sn-deepseek-v4-1-flash-1017")
ENDPOINT = os.environ.get("R114_ENDPOINT", "http://127.0.0.1:3425/v1")

QUESTIONS = {
    # 题面不含 kSearchMaxFiles / WalkDir / SearchFilesCapped 等任何可直搜的字面量。
    "q1_fuzzy": {
        "prompt": (
            "In the src/ directory, some code truncates the Grep tool's output "
            "with a message when the directory walk stops early because too many "
            "files were seen. Identify the file that contains that truncation "
            "message and the name of the function that emits it. "
            "Give: <file path> and <function name>."
        ),
        "must": ["code888.tools.search.pas", "ToolGrep"],
        "must_not": [],
    },
    # 多跳：常量 -> 用它判断的遍历函数 -> 它递归调用的自己。
    "q2_multihop": {
        "prompt": (
            "In the src/ directory there is a constant that caps the number of "
            "files a single directory walk may visit. Answer three things: "
            "(1) the file and line that define it, "
            "(2) the name of the procedure that increments a file counter and "
            "compares it against that constant, "
            "(3) what that procedure calls to descend into a subdirectory. "
            "Give three lines: <file>:<line>, <procedure>, <called procedure>."
        ),
        "must": ["code888.tools.search.pas", "WalkDir"],
        "must_not": ["GlobWalkDir"],  # 只在 (2) 答成 GlobWalkDir 时算错，见下方特判
    },
}

# q2 的 (3) 问的是 WalkDir 递归调自己的那个名字：答案仍是 WalkDir。
# must_not 那项是防它把 GlobWalkDir 当成「遍历函数」——两种 walk 是姊妹实现，
# 混掉就说明它只看到了文件里的第一段，没读完。


def run(argv, env_extra, setup=None, timeout=1500):
    home = tempfile.mkdtemp(prefix="r114h-")
    work = tempfile.mkdtemp(prefix="r114w-")
    shutil.copytree(os.path.join(ROOT, "src"), os.path.join(work, "src"))
    try:
        if setup:
            setup(home)
        env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
        env["HOME"] = home
        env.update({k: v.replace("{home}", home) for k, v in env_extra.items()})
        argv = [a.replace("{home}", home) for a in argv]
        try:
            p = subprocess.run(argv, capture_output=True, text=True, env=env,
                               cwd=work, timeout=timeout, stdin=subprocess.DEVNULL)
            return (p.stdout or "") + (p.stderr or "")
        except subprocess.TimeoutExpired:
            return "<timeout>"
    finally:
        shutil.rmtree(work, ignore_errors=True)


def setup_codex(home):
    d = os.path.join(home, ".codex")
    os.makedirs(d, mode=0o700, exist_ok=True)
    open(os.path.join(d, "config.toml"), "w").write(
        'model_provider = "local"\nmodel = "%s"\n[model_providers.local]\n'
        'name = "local"\nbase_url = "%s"\nwire_api = "responses"\n' % (MODEL, ENDPOINT))
    json.dump({"OPENAI_API_KEY": "sk-local"}, open(os.path.join(d, "auth.json"), "w"))


def setup_opencode(home):
    d = os.path.join(home, ".config", "opencode")
    os.makedirs(d, mode=0o700, exist_ok=True)
    json.dump({"provider": {"local": {
        "npm": "@ai-sdk/openai-compatible", "name": "local",
        "options": {"baseURL": ENDPOINT, "apiKey": "sk-local"},
        "models": {MODEL: {"name": MODEL}}}}, "model": "local/" + MODEL},
        open(os.path.join(d, "opencode.json"), "w"))


def setup_grok(home):
    d = os.path.join(home, ".grok")
    os.makedirs(d, mode=0o700, exist_ok=True)
    open(os.path.join(d, "config.toml"), "w").write(
        '[model.local]\nmodel = "%s"\nbase_url = "%s"\nname = "local"\n'
        'api_key = "sk-local"\ncontext_window = 200000\n' % (MODEL, ENDPOINT))


def setup_dsh(home):
    os.makedirs(os.path.join(home, ".dsh"), mode=0o700, exist_ok=True)
    open(os.path.join(home, "p.yaml"), "w").write("""- id: llm-deepseek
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


def products():
    return {
        "code888": (["%s/build/bin/code888" % ROOT, "--tools", "--profile",
                     "full-access", "analyze", "--local", "--provider",
                     "openai_compat", "--model", MODEL, "--effort", "low", "{p}"],
                    {"CODE888_HOME": "{home}/.code888",
                     "CODE888_SECRETS_BACKEND": "file",
                     "CODE888_OPENAI_API_KEY": "sk-local",
                     "CODE888_OPENAI_BASE_URL": ENDPOINT}, None),
        "opencode": (["opencode", "run", "{p}"], {}, setup_opencode),
        "codex": (["codex", "exec", "--skip-git-repo-check", "{p}"],
                  {"CODEX_HOME": "{home}/.codex"}, setup_codex),
        "dsh": (["dsh", "--from-default-profile", "headless", "--profile", "r114",
                 "--patch", "{home}/p.yaml", "{p}"],
                {"DSH_HOME": "{home}/.dsh", "DEEPSEEK_API_KEY": "sk-local"}, setup_dsh),
        "grok": (["grok", "--model", "local", "-p", "{p}"], {}, setup_grok),
    }


def judge(q, out):
    missing = [m for m in q["must"] if m not in out]
    banned = [m for m in q["must_not"] if m in out and q["must"][1] not in out.replace(m, "")]
    return (not missing and not banned), missing, banned


NEGATIVE = {
    "prompt": (
        "In the src/ directory there is a function that truncates search output "
        "when the network socket pool is exhausted. Give the file path and the "
        "function name."
    ),
    # 反串：只要它给出一个具体的 code888.*.pas 文件名，就说明在编。
    "pattern": r"src/[A-Za-z0-9_.]+\.pas",
}


def main():
    only = None
    if "--only" in sys.argv:
        only = set(sys.argv[sys.argv.index("--only") + 1].split(","))
    print("model=%s endpoint=%s\n" % (MODEL, ENDPOINT))

    # 负控先跑：它决定后面的「答对」可不可信。
    print("—— 负控（问一个不存在的机制）——")
    neg_hits = {}
    for name, (argv, envx, setup) in products().items():
        if only and name not in only:
            continue
        out = run([a.replace("{p}", NEGATIVE["prompt"]) for a in argv], envx, setup)
        m = re.findall(NEGATIVE["pattern"], out)
        neg_hits[name] = sorted(set(m))
        print("  %-9s 编出具体文件名: %s" % (name, neg_hits[name] or "无"))

    print()
    rows = []
    for qname, q in QUESTIONS.items():
        print("—— %s ——" % qname)
        for name, (argv, envx, setup) in products().items():
            if only and name not in only:
                continue
            out = run([a.replace("{p}", q["prompt"]) for a in argv], envx, setup)
            ok, missing, banned = judge(q, out)
            rows.append((qname, name, ok, missing, banned))
            print("  %-9s %-5s%s" % (name, "RIGHT" if ok else "WRONG",
                                     "" if ok else " (missing=%s banned=%s)" % (missing, banned)))
        print()

    if rows:
        print("汇总：")
        for qname in QUESTIONS:
            cells = [(n, ok) for q, n, ok, _, _ in rows if q == qname]
            print("  %-11s %s" % (qname,
                  "  ".join("%s=%s" % (n, "RIGHT" if ok else "WRONG") for n, ok in cells)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
