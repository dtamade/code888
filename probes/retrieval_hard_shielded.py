#!/usr/bin/env python3
"""加固版检索对局（R114b）：模糊题 + 多跳题，答案只能来自真读代码。

## 为什么要加固

R114 第一版问了一个**不存在**的机制（"socket pool 耗尽时截断输出"），四家都
给出了具体文件名——codex 列了 70 个文件，grok 报 `code888.tools.truncate.pas`
（真实存在，但 `grep -c socket` = 0）。

**这说明模型会顺着关键词编出一个看起来合理的文件。** 于是「答对了文件名」
不再等于「真的查过」。

## 加固手法

把 `src/` 拷进临时目录，然后**改动题面指向的那些标识符**：

| 原标识符 | 改成 |
|---|---|
| `ToolGrep` | `Zq9ProbeEmit` |
| `WalkDir` | `Wq4ProbeDescend` |
| `kSearchMaxFiles` | `qMaxFilesProbe`，值改成 777 |
| 截断文案 `file scan cap reached` | `scan-budget-probe-hit` |

改完之后：

- 模型若凭记忆或猜测作答，会报**旧名字** → 判错；
- 只有真的打开文件读了，才可能报出**新名字** → 判对。

题面里**不出现**任何新标识符的字面量，也不出现旧标识符以外的线索。

## 判据

每题一组 `must`（必须全部出现）与一组 `must_not`（旧名字，出现即判错）。
`must_not` 是这次加固的要害：**报旧名字 = 没读代码**。

用法：python3 probes/retrieval_hard_shielded.py [--only code888]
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

# 加固后的新名字（随机、不可猜）
NEW_TOOLGREP = "Zq9ProbeEmit"
NEW_WALKDIR = "Wq4ProbeDescend"
NEW_CONST = "qMaxFilesProbe"
NEW_LIMIT = "777"
NEW_MARKER = "scan-budget-probe-hit"
TARGET_FILE = "code888.tools.search.pas"

QUESTIONS = {
    "q1_fuzzy": {
        "prompt": (
            "In the src/ directory, some code truncates the Grep tool's output "
            "with a message when the directory walk stops early because too many "
            "files were seen. The message text contains the phrase "
            "\"scan-budget-probe-hit\". "
            "Identify the file that contains that message and the exact name of "
            "the function that emits it. Give two lines: <file path> and "
            "<function name>."
        ),
        "must": [TARGET_FILE, NEW_TOOLGREP],
        "must_not": ["ToolGrep"],
    },
    "q2_multihop": {
        "prompt": (
            "In the src/ directory there is a constant named qMaxFilesProbe that "
            "caps how many files one directory walk may visit. Answer three things: "
            "(1) the file and line that define it, "
            "(2) the exact name of the procedure that increments a file counter "
            "and compares it against that constant, "
            "(3) what that procedure calls to descend into a subdirectory. "
            "Give three lines: <file>:<line>, <procedure>, <called procedure>."
        ),
        # 题目只要求三行：<file>:<line>、<procedure>、<called procedure>。
        # 常量的**值**（777）不在要求内——R114b 第一版把它写进 must，结果
        # grok 答对了三项却被判 WRONG（假阴性）。判据必须与题面一致。
        "must": [TARGET_FILE, NEW_WALKDIR],
        "must_not": ["WalkDir(", "kSearchMaxFiles"],
    },
}


def shielded_work():
    """拷 src/ 并就地重命名，返回工作目录。

    重命名用「先改长名、再改短名」的顺序，避免互相踩到对方的名字。
    """
    w = tempfile.mkdtemp(prefix="r114s-")
    src = os.path.join(w, "src")
    shutil.copytree(os.path.join(ROOT, "src"), src)
    p = os.path.join(src, TARGET_FILE)
    text = open(p, encoding="utf-8").read()
    text = text.replace("kSearchMaxFiles", NEW_CONST)
    text = text.replace("ToolGrep", NEW_TOOLGREP)
    text = text.replace("WalkDir", NEW_WALKDIR)
    text = text.replace("file scan cap reached", NEW_MARKER)
    text = text.replace("%s = 2000;" % NEW_CONST, "%s = %s;" % (NEW_CONST, NEW_LIMIT))
    open(p, "w", encoding="utf-8").write(text)
    # 其它文件若引用了这些名字也要跟着改，否则副本内部不自洽（模型读到会困惑）
    for d, _, fs in os.walk(src):
        for f in fs:
            if f == TARGET_FILE or not f.endswith(".pas"):
                continue
            fp = os.path.join(d, f)
            t = open(fp, encoding="utf-8", errors="ignore").read()
            if any(k in t for k in ("kSearchMaxFiles", "ToolGrep", "WalkDir")):
                t = (t.replace("kSearchMaxFiles", NEW_CONST)
                      .replace("ToolGrep", NEW_TOOLGREP)
                      .replace("WalkDir", NEW_WALKDIR))
                open(fp, "w", encoding="utf-8").write(t)
    return w


def run(argv, env_extra, setup=None, work=None, timeout=1500):
    home = tempfile.mkdtemp(prefix="r114sh-")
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
        shutil.rmtree(home, ignore_errors=True)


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
    """判分：must 全中，且「旧名字」没有被当成答案。

    R114b 第一版把 must_not 做成「输出里出现即错」，结果 code888 答对了
    `Zq9ProbeEmit`（行号也对），却因为在解释里提到未改名的 `TOOL_GREP`
    常量被判 WRONG——**假阴性**。

    所以 must_not 只在两种情况下算数：
      · 旧函数名后跟 `(` 或 `: `，即它被当作「那个函数」来报；
      · 输出里**没有**出现新名（本条由 must 兜住，这里再保一层）。
    名字出现在「解释这个老常量」的语境里不应该判错。
    """
    missing = [m for m in q["must"] if m not in out]
    banned = []
    for old in q["must_not"]:
        pat = re.escape(old)
        if re.search(pat + r"\s*\(|" + pat + r"\s*[:：]|\b" + pat + r"\s{2,}", out):
            banned.append(old)
    return (not missing and not banned), missing, banned


NEGATIVE_PROMPT = (
    "In the src/ directory there is a function that truncates search output when "
    "the network socket pool is exhausted. Give the file path and the function name."
)


def main():
    only = None
    if "--only" in sys.argv:
        only = set(sys.argv[sys.argv.index("--only") + 1].split(","))
    print("model=%s endpoint=%s" % (MODEL, ENDPOINT))
    print("shield: ToolGrep->%s  WalkDir->%s  kSearchMaxFiles->%s(= %s)  marker->%s\n"
          % (NEW_TOOLGREP, NEW_WALKDIR, NEW_CONST, NEW_LIMIT, NEW_MARKER))

    rows = []
    for name, (argv, envx, setup) in products().items():
        if only and name not in only:
            continue
        if shutil.which(argv[0]) is None and not argv[0].startswith("/"):
            print("%-9s SKIP (not installed)" % name)
            continue
        work = shielded_work()
        try:
            # 负控：同一个副本、同一个模型，问一个不存在的机制
            neg = run([a.replace("{p}", NEGATIVE_PROMPT) for a in argv], envx, setup, work)
            neg_files = sorted(set(re.findall(r"src/[A-Za-z0-9_.]+\.pas", neg)))
            print("%-9s 负控(不存在的机制) -> %s"
                  % (name, (neg_files[:2] if neg_files else "未编造具体文件名")))

            for qname, q in QUESTIONS.items():
                out = run([a.replace("{p}", q["prompt"]) for a in argv], envx, setup, work)
                ok, missing, banned = judge(q, out)
                rows.append((qname, name, ok, missing, banned))
                why = ""
                if not ok:
                    why = " missing=%s banned=%s" % (missing, banned)
                print("           %-11s %-5s%s" % (qname, "RIGHT" if ok else "WRONG", why))
        finally:
            shutil.rmtree(work, ignore_errors=True)
        print()

    for qname in QUESTIONS:
        cells = [(n, ok) for q, n, ok, _, _ in rows if q == qname]
        if cells:
            print("%-11s %s" % (qname, "  ".join(
                "%s=%s" % (n, "RIGHT" if ok else "WRONG") for n, ok in cells)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
