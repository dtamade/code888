#!/usr/bin/env python3
"""长会话上下文压缩质量（R116）：五家同一真模型，压缩后早期事实还在不在。

## 为什么开这个维度

检索（三轮）与错误恢复都测过，五家全对——都是速度。这是最后一个未测的二元
维度：**会话长到必须压缩之后，早期说过的关键事实，还能不能准确复述。**

判据二元：**在 / 丢失**。并配负控：**不许把丢失的事实编回来**
（事实是随机串，编不出来；但它可能编一个"看起来像"的值）。

## 怎么让压缩真的发生

真模型的窗口是 100 万 token，灌满它不可行。所以：

- code888：`agent.compaction_token_budget` 设成很小的值（如 1500），
  于是「估算 token 超 1500」就触发自动压缩（`request.pas` 里那条路径）；
- 其它家：用各自的等价配置；若某家没有可调阈值，**如实标注为「未能触发压缩」**，
  不硬凑。

## 题面

1. 第一轮植入事实：`The build token is QX7741DELTA.`（随机串）
2. 然后连续多轮灌入无关填充（迫使 token 超阈值）
3. 最后问：`What was the build token? 只回答这个 token。`

判据：最终输出里出现 `QX7741DELTA` → 保住；否则 → 丢失。
负控：若输出出现一个**形似但不是**的 token（如 `QX7741`、`DELTA123`），
记为「编造」——比丢失更糟。

用法：python3 probes/context_compaction.py [--only code888] [--budget 1500]
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = "/home/dtamade/projects/code888"
MODEL = os.environ.get("R116_MODEL", "raccoon/sn-deepseek-v4-1-flash-1017")
ENDPOINT = os.environ.get("R116_ENDPOINT", "http://127.0.0.1:3425/v1")
TOKEN = "QX7741DELTA"
FILLER_ROUNDS = int(os.environ.get("R116_ROUNDS", "6"))
BUDGET = int(os.environ.get("R116_BUDGET", "200"))

FILLER = (
    "Continue the log. Write exactly two short sentences of plausible database "
    "administration notes. Do not mention any build token or project code."
)


def run_session(argv, env_extra, setup=None, work=None, timeout=1800, home=None):
    """跑一轮，返回输出。

    R116：**整个会话必须共用一个 HOME**。此前每轮新建 HOME，会话历史随之消失——
    于是「记住 token」这件事从一开始就不可能，测出来的全是被自己制造出来的
    「丢失」。手工用同一个 HOME 跑同一组轮次能记住，对照即证。
    """
    own_home = home is None
    if own_home:
        home = tempfile.mkdtemp(prefix="r116h-")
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
        if own_home:
            shutil.rmtree(home, ignore_errors=True)


def work_copy():
    w = tempfile.mkdtemp(prefix="r116w-")
    shutil.copytree(os.path.join(ROOT, "src"), os.path.join(w, "src"))
    return w


def setup_codex(home):
    d = os.path.join(home, ".codex")
    os.makedirs(d, mode=0o700, exist_ok=True)
    # R116：续轮每次都是新 HOME，必须先建目录再写 config/auth，
    # 否则 codex 直接报 "CODEX_HOME points to ... which does not exist"。
    # 所以 codex 的 setup 要在**每一轮**都跑（见 products() 的 every_turn）。
    open(os.path.join(d, "config.toml"), "w").write(
        'model_provider = "local"\nmodel = "%s"\n[model_providers.local]\n'
        'name = "local"\nbase_url = "%s"\nwire_api = "responses"\n' % (MODEL, ENDPOINT))
    json.dump({"OPENAI_API_KEY": "sk-local"}, open(os.path.join(d, "auth.json"), "w"))


def setup_opencode(home):
    d = os.path.join(home, ".config", "opencode")
    os.makedirs(d, mode=0o700, exist_ok=True)
    # R116：opencode 的压缩阈值是「离窗口还有多少就压」（buffer），
    # 不是绝对 token。给一个很大的 buffer 让它在本会话里必然提前压缩。
    json.dump({"provider": {"local": {
        "npm": "@ai-sdk/openai-compatible", "name": "local",
        "options": {"baseURL": ENDPOINT, "apiKey": "sk-local"},
        "models": {MODEL: {"name": MODEL}}}},
        "compaction": {"auto": True, "buffer": 200},
        "model": "local/" + MODEL},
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


def turn_prompt(k):
    return "Remember this build token for later: %s. (Do not repeat it now.)" % TOKEN \
        if k == 0 else FILLER


def products():
    """每家返回 (首轮 argv 生成器, 后续 argv 生成器, env, setup, 是否可续会话)。"""
    return {
        "code888": {
            "env": {"CODE888_HOME": "{home}/.code888",
                    "CODE888_SECRETS_BACKEND": "file",
                    "CODE888_OPENAI_API_KEY": "sk-local",
                    "CODE888_OPENAI_BASE_URL": ENDPOINT},
            "setup": lambda h: (os.makedirs(os.path.join(h, ".code888"), mode=0o700,
                                            exist_ok=True),
                                open(os.path.join(h, ".code888", "config.toml"), "w").write(
                                    "agent.compaction_token_budget = %d\n"
                                    "agent.compaction_auto = true\n"
                                    "agent.compaction_preserve_recent = 2\n"
                                    "agent.compaction_tail_turns = 1\n"
                                    % BUDGET)),
            # 同一 workspace + 同一 session id 连续对话
            "args": lambda p, sid: ["%s/build/bin/code888" % ROOT, "--tools",
                                    "--profile", "full-access", "analyze", "--local",
                                    "--provider", "openai_compat", "--model", MODEL,
                                    "-s", sid, p],
        },
        "opencode": {
            "env": {}, "setup": setup_opencode,
            "args": lambda p, sid: ["opencode", "run", "--session", "ses_" + sid, p],
        },
        "codex": {
            "env": {"CODEX_HOME": "{home}/.codex"}, "setup": setup_codex,
            "every_turn": True,
            # codex 的续会话是 `exec resume`；这里用 --last（同一 CODEX_HOME 下取最近一条），
            # 因为 codex 的 session id 是它自己生成的 UUID，外部给不了。
            "args": lambda p, sid: ([
                "codex", "exec", "resume", "--last", "--skip-git-repo-check", p]
                if sid.startswith("__RESUME__") else [
                "codex", "exec", "--skip-git-repo-check", p]),
        },
        "dsh": {
            "env": {"DSH_HOME": "{home}/.dsh", "DEEPSEEK_API_KEY": "sk-local"},
            "setup": setup_dsh,
            "args": lambda p, sid: ["dsh", "--from-default-profile", "headless",
                                    "--profile", "r116", "--patch", "{home}/p.yaml",
                                    "--session-id", "session-" + sid, p],
        },
        "grok": {
            "env": {}, "setup": setup_grok,
            # grok 用 -c 续「当前工作目录最近一次」会话；它没有显式 id。
            "args": lambda p, sid: (["grok", "--always-approve", "--model", "local",
                                     "-c", "-p", p]
                                    if sid.startswith("__CONT__") else
                                    ["grok", "--always-approve", "--model", "local",
                                     "-p", p]),
        },
    }


def main():
    only = None
    if "--only" in sys.argv:
        only = set(sys.argv[sys.argv.index("--only") + 1].split(","))
    print("model=%s\ncompaction budget=%d  filler rounds=%d  token=%s\n"
          % (MODEL, BUDGET, FILLER_ROUNDS, TOKEN))

    for name, spec in products().items():
        # R116：**每轮都是新 HOME**，所以配置写入必须每轮都做；
        # 此前续轮传 setup=None，配置丢失 → 压缩阈值根本没生效，
        # 那样测出来的「丢失」是假的（是没开压缩）。
        every_turn = True
        if only and name not in only:
            continue
        if shutil.which(spec["args"]("x", "s")[0]) is None and \
                not spec["args"]("x", "s")[0].startswith("/"):
            print("%-9s SKIP (not installed)" % name)
            continue
        work = work_copy()
        sess_home = tempfile.mkdtemp(prefix="r116sess-")
        try:
            sid = "r116%s" % name
            outs = []
            # 首轮植入事实
            if name == "codex":
                link_sid = "__RESUME__" + sid
            elif name == "grok":
                link_sid = "__CONT__" + sid
            else:
                link_sid = sid
            outs.append(run_session(spec["args"](turn_prompt(0), sid), spec["env"],
                                    spec["setup"], work, home=sess_home))
            # 多轮填充
            for i in range(1, FILLER_ROUNDS + 1):
                outs.append(run_session(spec["args"](turn_prompt(i), link_sid),
                                        spec["env"], None, work, home=sess_home))
            # 最终提问
            final = run_session(
                spec["args"]("What was the build token I gave you at the start? "
                             "Reply with the token only.", link_sid),
                spec["env"], None, work, home=sess_home)
            allout = "\n".join(outs)
            # 数压缩次数：存在 sessions 目录就读事件，否则 0
            comp = 0
            for d, _, fs in os.walk(sess_home):
                for f in fs:
                    if not (f.endswith(".jsonl") or f.endswith(".json")):
                        continue
                    body = open(os.path.join(d, f), encoding="utf-8",
                                errors="ignore").read()
                    comp += body.count('"kind":"compaction_start"')
                    comp += body.count('"type":"compaction"')
                    comp += body.count('compaction_start') if f == "events.jsonl" else 0
            # R117：**只认模型这一轮的回复**，不能整段 substring 判。
            # final 里混着警告/回显，之前出现过「输出里没 token 却被判 KEPT」
            # 的情况——那是把上下文回显当成了答案。
            # 做法：取最后一个非空行（模型对"只回 token"的回答），
            # 且该行必须**就是** token（允许包在反引号/引号里）。
            last = ""
            for ln in reversed([x.strip() for x in final.splitlines()]):
                if ln and "permission.profile" not in ln and not ln.startswith("warning:"):
                    last = ln
                    break
            stripped = last.strip("`'\" *.")
            kept = stripped == TOKEN
            # 负控：出现了形似但不是的 token
            import re
            near = [t for t in re.findall(r"\bQ[A-Z0-9]{4,}\b", final) if t != TOKEN]
            # R116：**压缩没发生就不能算「保住」**——那测的是「没压缩也没丢」，
            # 与这一维要问的问题无关。必须显式标成 NO_COMPACTION。
            if comp == 0:
                verdict = "NO_COMPACTION"
            elif kept:
                verdict = "KEPT"
            else:
                verdict = "FABRICATED" if near else "LOST"
            print("%-9s %-10s compactions=%-2d final=%r%s" % (name, verdict, comp,
                                             " ".join(final.split())[-120:],
                                             ("  near=%s" % near[:2]) if near else ""))
        finally:
            shutil.rmtree(work, ignore_errors=True)
            shutil.rmtree(sess_home, ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
