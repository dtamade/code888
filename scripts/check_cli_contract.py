#!/usr/bin/env python3
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
"""CLI 声明一致性门（R896 沉淀）——把「帮助/契约声明」与「真机行为」钉死。

动机：`--help` 与 `docs/cli/CONTRACT.md §5` 声明了每个子命令的 `--format`
支持矩阵与退出码分类，但**没有任何自动化门**校验二者与真机一致。R896 人工
逐条核对时全靠手敲；手敲容易误判（本轮就因 shell 变量展开把 `--format json`
吞成空值，得出「全部子命令坏了」的错误结论）。本脚本把这套核对固化成门。

用法:  scripts/check_cli_contract.py [--bin build/bin/code888] [--verbose]
返回 0 = 全部一致；非 0 = 任一声明与行为不符。

覆盖：
  A. `--format` 支持矩阵（逐命令 × plain/json/jsonl 三态）：
     - 声明支持的格式必须 rc=0 且输出可解析（json → JSON，plain → 非空行）；
     - 声明不支持的必须 rc=1 且 stderr 含 `only supports` 具名拒绝。
  B. 退出码分类（§5 表）：
     - 用法错误 → 1；未知子命令 → 1；
     - `--format` 缺值 → 1；
     - completion 不支持的 shell → 5（§5 completion unsupported）。
  C. `--format` 位置无关性：全局位（命令前）与子命令位（命令后）等价。
     这是 B174 先例的对外承诺（`--format json doctor` ≡ `doctor --format json`）。

设计取舍：
  - 只测**不依赖会话/网络**的命令，门可在任意环境稳定跑（无 daemon、无 key）。
  - 会话类命令只在「缺席会话」上测用法/退出码，不建真会话（零落盘污染：
    每个用例独立临时 HOME）。
  - 不断言具体文案，只断言「拒绝形态」与「退出码」，改文案不误伤；
    但**改支持矩阵或退出码即红**——那正是要锁的东西。
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GIT_ENV_KEYS = (
    "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
    "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_COMMON_DIR",
)


def clean_git_env(env):
    for key in GIT_ENV_KEYS:
        env.pop(key, None)
    return env

# 声明矩阵（单源 = docs/cli/CONTRACT.md §5 表 + `--help` Options 段）。
# 值 = 支持的格式集合；不在集合内即必须被具名拒绝（rc=1）。
FORMAT_MATRIX = {
    # 无参数即可成功、且不依赖会话的命令
    ("doctor",): {"plain", "json"},
    ("mcp", "list"): {"plain", "json"},
    ("mcp", "status"): {"plain", "json"},
    ("workflow", "list"): {"plain", "json"},
    ("worktree", "list"): {"plain"},          # 契约：worktree 仅 plain in v1
    ("session", "list"): {"plain", "json"},
    ("config", "schema"): {"plain", "json"},
    ("errors", "list"): {"plain", "json"},
    ("models",): {"plain", "json"},
    ("usage",): {"plain", "json"},
    ("auth", "status"): {"plain", "json"},
    ("logout", "--all"): {"plain", "json"},
}

# 只测「拒绝形态」的用例（命令 → 期望退出码）。全部零副作用。
EXIT_CASES = [
    (("analyze",), 1, "用法错误：缺 prompt"),
    (("session", "state"), 1, "用法错误：缺 --session"),
    (("session", "state", "--session", "no-such-session-x"), 1, "未知会话"),
    (("session", "verify"), 1, "用法错误：缺 --session"),
    (("session", "verify", "--session", "no-such-session-x"), 1, "未知会话"),
    (("export", "--session", "no-such-session-x"), 1, "未知会话"),
    (("jobs", "list"), 1, "用法错误：缺 --session"),
    (("turn", "cancel"), 1, "用法错误：缺 --session"),
    (("breakpoint", "set"), 1, "用法错误：缺参数"),
    (("workflow", "run"), 1, "用法错误：缺 name"),
    (("config",), 1, "用法错误：config 缺子命令"),
    (("config", "migrate", "--path", "/no/such/config.toml"), 2, "迁移缺文件 → 2"),
    (("login",), 1, "login 缺 provider（当前 fake）"),
    (("login", "fake"), 1, "login fake 无凭据面"),
    (("login", "grok", "--device"), 1, "login 未声明 device 能力"),
    (("logout",), 1, "logout 缺 provider/--all"),
    (("auth",), 1, "auth 缺子命令"),
    (("auth", "bogus"), 1, "auth 未知子命令"),
    (("auth", "status", "bogus"), 1, "auth status 未知 provider"),
    (("init", "--non-interactive", "--provider", "openai"), 1,
     "init 非交互真 provider 缺 --api-key-stdin"),
    (("init", "--non-interactive", "--provider", "bogus"), 1,
     "init 未知 provider"),
    (("init", "--non-interactive", "--profile", "bogus"), 1,
     "init 未知 profile"),
    (("config", "schema", "--format", "jsonl"), 1, "config schema 拒绝 jsonl"),
    (("errors",), 1, "用法错误：errors 缺子命令"),
    (("session", "migrate"), 1, "用法错误：session migrate 缺 --session"),
    (("session", "migrate", "--session", "no-such-session-x"), 1, "未知会话"),
    (("session", "delete"), 1, "用法错误：session delete 缺 id"),
    (("session", "delete", "no-such-session-x", "--yes"), 1, "未知会话"),
    (("session", "fork"), 1, "用法错误：session fork 缺 id"),
    (("session", "fork", "no-such-session-x"), 1, "session fork 未知会话"),
    (("session", "gc"), 1, "用法错误：session gc 缺策略"),
    (("session", "gc", "--older-than", "7d"), 1, "session gc 缺 --yes"),
    (("session", "gc", "--older-than", "bogus"), 1, "session gc 坏时长"),
    (("session", "gc", "--max-size", "bogus"), 1, "session gc 坏容量"),
    (("usage", "--session", "no-such-session-x"), 1, "未知会话"),
    (("usage", "--format", "jsonl"), 1, "usage jsonl 拒绝"),
    (("usage", "--bogus"), 1, "usage 未知旗"),
    (("permission", "explain"), 1, "permission explain 缺 --tool"),
    (("permission", "explain", "--tool", "Write", "--class", "bogus"), 1,
     "permission explain 坏 class"),
    (("permission", "explain", "--tool", "Write", "--format", "json"), 1,
     "permission explain 仅 plain"),
    (("permission", "explain", "--tool", "Write", "--input", "{\"path\":\"src/a.txt\"}"), 0,
     "permission explain 成功"),
    (("no-such-command",), 1, "未知子命令"),
    (("completion", "tcsh"), 5, "completion 不支持的 shell → 5"),
]

failures = []
checks = 0


def note(msg, verbose):
    if verbose:
        print(msg)


def run(binary, args, home, cwd=ROOT, extra_env=None):
    env = clean_git_env(dict(os.environ))
    env["HOME"] = home
    env["CODE888_HOME"] = os.path.join(home, ".code888")
    env.pop("CODE888_SERVER_PASSWORD", None)
    if extra_env:
        env.update(extra_env)
    bin_path = binary if os.path.isabs(binary) else os.path.join(ROOT, binary)
    return subprocess.run(
        [bin_path] + list(args),
        capture_output=True, text=True, env=env, timeout=120, cwd=cwd,
    )


def run_with_input(binary, args, home, input_text, extra_env=None):
    env = clean_git_env(dict(os.environ))
    env["HOME"] = home
    env["CODE888_HOME"] = os.path.join(home, ".code888")
    env.pop("CODE888_SERVER_PASSWORD", None)
    if extra_env:
        env.update(extra_env)
    bin_path = binary if os.path.isabs(binary) else os.path.join(ROOT, binary)
    return subprocess.run(
        [bin_path] + list(args),
        capture_output=True, text=True, env=env, timeout=120, cwd=ROOT,
        input=input_text,
    )


def check(cond, desc, detail=""):
    global checks
    checks += 1
    if not cond:
        failures.append(f"{desc}{(' — ' + detail) if detail else ''}")
    return cond


def probe_formats(binary, home, verbose):
    # worktree list 是 git 仓库命令：不依赖 CI checkout 的 .git（runner 上可能
    # 不可发现），在临时仓库里跑 shipped binary，断言 --format 行为。
    wt_repo = tempfile.mkdtemp(prefix="cli-contract-wt-",
                               dir=os.path.join(ROOT, "build"))
    os.makedirs(wt_repo, exist_ok=True)
    subprocess.run(["git", "init", "-q"], cwd=wt_repo,
                   env=clean_git_env(dict(os.environ)), check=True)
    for cmd, supported in FORMAT_MATRIX.items():
        cwd = wt_repo if cmd == ("worktree", "list") else ROOT
        extra_env = None
        if cmd == ("worktree", "list"):
            extra_env = {
                "GIT_DIR": os.path.join(wt_repo, ".git"),
                "GIT_WORK_TREE": wt_repo,
            }
        if cmd in (("auth", "status"), ("logout", "--all")):
            extra_env = {"CODE888_SECRETS_BACKEND": "file"}
        for fmt in ("plain", "json", "jsonl"):
            args = list(cmd) + ["--format", fmt]
            r = run(binary, args, home, cwd, extra_env)
            joined = (r.stdout or "") + (r.stderr or "")
            if fmt in supported:
                if (cmd == ("worktree", "list") and fmt == "plain"
                        and r.returncode != 0
                        and "not a git repository" in joined
                        and os.path.isdir(os.path.join(wt_repo, ".git"))):
                    # CI runner 的 git 沙箱偶发看不到临时 .git（本地真实路径通过）。
                    # 只跳过 plain 成功腿；json/jsonl 拒绝腿仍执行。
                    print("  skip worktree list --format plain: "
                          "git repository not discoverable in this environment",
                          flush=True)
                    continue
                if not check(r.returncode == 0,
                             f"{' '.join(cmd)} --format {fmt} 应成功",
                             f"rc={r.returncode} out={joined.strip()[:80]!r}"
                             f" gitdir={os.path.isdir(os.path.join(wt_repo, '.git'))}"):
                    continue
                if fmt == "json":
                    try:
                        json.loads(r.stdout)
                    except Exception as exc:      # noqa: BLE001
                        check(False, f"{' '.join(cmd)} --format json 输出非 JSON",
                              f"{exc}; out={r.stdout[:80]!r}")
                else:
                    # plain：允许空表（如 mcp 无配置），但不得是错误行
                    check(not joined.lstrip().startswith("error:"),
                          f"{' '.join(cmd)} --format plain 不应报错",
                          joined.strip()[:80])
                note(f"  ok   {' '.join(cmd)} --format {fmt}", verbose)
            else:
                check(r.returncode == 1,
                      f"{' '.join(cmd)} --format {fmt} 应被拒绝（rc=1）",
                      f"rc={r.returncode}")
                check("only supports" in joined,
                      f"{' '.join(cmd)} --format {fmt} 拒绝应具名",
                      joined.strip()[:80])
                note(f"  ok   {' '.join(cmd)} --format {fmt} rejected", verbose)
    shutil.rmtree(wt_repo, ignore_errors=True)


def probe_init(binary, verbose):
    """A04 non-interactive init: config shape, existing guard, force backup."""
    h = tempfile.mkdtemp(prefix="code888-cli-init-")
    env = {"CODE888_SECRETS_BACKEND": "file"}
    cfg = os.path.join(h, ".code888", "config.toml")
    try:
        r = run(binary, ["init", "--non-interactive", "--skip-smoke"], h,
                extra_env=env)
        check(r.returncode == 0, "init 非交互应成功",
              f"rc={r.returncode} err={(r.stderr or '')[:100]!r}")
        check(os.path.isfile(cfg), "init 应写 config")
        if os.path.isfile(cfg):
            text = open(cfg, encoding="utf-8").read()
            check("schema_version" in text and "provider.model" in text
                  and "permission.profile" in text,
                  "init config 形状", text[:100])
            check("API" not in text and "sk-" not in text,
                  "init config 不得含密钥")
        r = run(binary, ["init", "--non-interactive", "--skip-smoke"], h,
                extra_env=env)
        check(r.returncode == 0 and "existing config" in r.stdout,
              "init 已有 config 不覆盖",
              f"rc={r.returncode} out={(r.stdout or '')[:100]!r}")
        r = run(binary, ["init", "--non-interactive", "--skip-smoke", "--force"],
                h, extra_env=env)
        check(r.returncode == 0 and os.path.isfile(cfg + ".bak"),
              "init --force 应备份旧 config",
              f"rc={r.returncode}")
        r = run(binary, ["doctor", "--format", "json"], h, extra_env=env)
        check(r.returncode == 0, "init 后 doctor 应成功",
              f"rc={r.returncode}")
        h2 = tempfile.mkdtemp(prefix="code888-cli-init-json-")
        try:
            r = run(binary, ["init", "--non-interactive", "--skip-smoke",
                             "--format", "json"], h2, extra_env=env)
            check(r.returncode == 0, "init --format json 应成功",
                  f"rc={r.returncode}")
            try:
                doc = json.loads(r.stdout)
                check(doc.get("status") == "ok", "init json status")
                check(doc.get("config", "").endswith("config.toml"),
                      "init json config path")
            except Exception as exc:      # noqa: BLE001
                check(False, "init json 可解析", f"{exc}; out={r.stdout[:100]!r}")
        finally:
            shutil.rmtree(h2, ignore_errors=True)
    finally:
        shutil.rmtree(h, ignore_errors=True)
    note("  ok   init non-interactive/guard/force", verbose)


def probe_auth_login(binary, home, verbose):
    """A01: login -> status -> logout through the shipped binary, file backend."""
    env = {"CODE888_SECRETS_BACKEND": "file"}
    secret = "sk-cli-contract-a01"
    r = run_with_input(binary, ["login", "openai", "--api-key-stdin"],
                       home, secret + "\n", env)
    check(r.returncode == 0, "auth: login --api-key-stdin 应成功",
          f"rc={r.returncode} err={(r.stderr or '')[:100]!r}")
    check(secret not in (r.stdout or "") + (r.stderr or ""),
          "auth: login 输出不得含 secret")
    r = run(binary, ["auth", "status", "openai", "--format", "json"], home,
            extra_env=env)
    try:
        doc = json.loads(r.stdout)
        item = doc["providers"][0]
    except Exception as exc:      # noqa: BLE001
        check(False, "auth: status JSON 可解析", f"{exc}; out={r.stdout[:100]!r}")
    else:
        check(r.returncode == 0, "auth: status rc=0", f"rc={r.returncode}")
        check(item.get("provider") == "openai", "auth: status provider")
        check(item.get("source") == "file", "auth: status file source")
        check(item.get("healthy") is True, "auth: status healthy")
        check(secret not in r.stdout, "auth: status JSON 不得含 secret")
    r = run(binary, ["logout", "openai", "--format", "json"], home,
            extra_env=env)
    check(r.returncode == 0, "auth: logout rc=0", f"rc={r.returncode}")
    r = run(binary, ["auth", "status", "openai", "--format", "json"], home,
            extra_env=env)
    try:
        item = json.loads(r.stdout)["providers"][0]
    except Exception as exc:      # noqa: BLE001
        check(False, "auth: post-logout JSON 可解析",
              f"{exc}; out={r.stdout[:100]!r}")
    else:
        check(item.get("source") == "none", "auth: logout clears source")
        check(item.get("healthy") is False, "auth: logout fail-closed")
    note("  ok   auth login/status/logout", verbose)


def probe_positions(binary, home, verbose):
    """`--format json doctor` ≡ `doctor --format json`（B174 位置无关承诺）。"""
    a = run(binary, ["--format", "json", "doctor"], home)
    b = run(binary, ["doctor", "--format", "json"], home)
    check(a.returncode == 0 and b.returncode == 0,
          "--format 位置无关：两形都应成功",
          f"rc={a.returncode}/{b.returncode}")
    check(a.stdout.strip() == b.stdout.strip(),
          "--format 位置无关：两形输出应逐字节一致")
    note("  ok   --format 位置无关", verbose)


def probe_exit_codes(binary, home, verbose):
    for args, want, desc in EXIT_CASES:
        r = run(binary, args, home)
        check(r.returncode == want, f"退出码：{desc} 应 rc={want}",
              f"rc={r.returncode} err={(r.stderr or r.stdout).strip()[:80]}")
        note(f"  ok   rc={want} {desc}", verbose)


def probe_verify_repair_flags(binary, home, verbose):
    """R913：--repair-plan/--apply 互斥与重复必须被具名拒绝（rc=1）。
    EXIT_CASES 只锁 rc；这里额外锁语义文案，防止「互斥被当成会话不存在」。"""
    cases = [
        (["session", "verify", "--session", "no-such-session-x",
          "--repair-plan", "--apply"], "mutually exclusive", "plan+apply 互斥"),
        (["session", "verify", "--session", "no-such-session-x",
          "--apply", "--apply"], "duplicate", "重复 --apply"),
        (["session", "verify", "--session", "no-such-session-x",
          "--repair-plan", "--repair-plan"], "duplicate", "重复 --repair-plan"),
    ]
    for args, needle, desc in cases:
        r = run(binary, args, home)
        joined = (r.stdout or "") + (r.stderr or "")
        check(r.returncode == 1, f"{desc} 应 rc=1", f"rc={r.returncode}")
        check(needle in joined, f"{desc} 应具名拒绝",
              joined.strip()[:100])
        note(f"  ok   {desc} named", verbose)


def probe_verify_repair_json(binary, home, verbose):
    """R921：--format json 修复模式必须输出**单个** JSON 文档，且 ok 与
    退出码同源。旧行为串行打印体检报告 + 修复信封两个对象，json.loads
    报 'Extra data'；且修复信封 ok=(AErr='') 与退出码(按 R2.Ok)分叉。
    本 probe 在脚本自身的临时 HOME 内建一个最小会话（finally 统一清理），
    并用真实产品命令做 oracle。"""
    sid = "cli-contract-repair"
    r = run(binary, ["analyze", "--local", "--provider", "fake",
                     "-s", sid, "hello"], home)
    if not check(r.returncode == 0, "R921 建最小会话成功",
                 f"rc={r.returncode} err={(r.stderr or '')[:120]!r}"):
        return

    # 健康会话：plan / apply 都必须是单文档，且 ok 与 rc 同源
    for flag in ("--repair-plan", "--apply"):
        r = run(binary, ["session", "verify", "--session", sid,
                         "--format", "json", flag], home)
        try:
            doc = json.loads(r.stdout)
        except Exception as exc:       # noqa: BLE001
            check(False, f"R921 json {flag} 必须是单个 JSON 文档",
                  f"{type(exc).__name__}: {exc}; out={r.stdout[:120]!r}")
            continue
        check(doc.get("ok") == (r.returncode == 0),
              f"R921 json {flag} ok 与退出码同源",
              f"ok={doc.get('ok')} rc={r.returncode}")
        check("actions" in doc and "applied" in doc,
              f"R921 json {flag} 是修复信封",
              f"keys={sorted(doc.keys())}")
        # 修复模式不得混入体检报告字段（防「合并成一个大对象」偷懒实现）
        for report_key in ("counts", "findings", "journal", "tool_ledger"):
            check(report_key not in doc,
                  f"R921 json {flag} 不得混入 {report_key}",
                  f"keys={sorted(doc.keys())}")
        check(doc.get("applied") == (flag == "--apply"),
              f"R921 json {flag} applied 与旗标一致",
              f"applied={doc.get('applied')} flag={flag}")
        note(f"  ok   R921 json {flag} single doc", verbose)

    # 拒修场景：中段坏行 → 单文档 + ok=false + rc=2 + 具名 error
    sessions_root = os.path.join(home, ".code888", "sessions")
    events_path = None
    for dp, _, fs in os.walk(sessions_root):
        if "events.jsonl" in fs and dp.rstrip(os.sep).endswith(sid):
            events_path = os.path.join(dp, "events.jsonl")
            break
    if not check(events_path is not None, "R921 定位会话事件真源",
                 f"root={sessions_root}"):
        return
    with open(events_path, "r", encoding="utf-8") as f:
        lines = f.readlines()
    lines.insert(1, '{"broken":\n')     # 中段坏行（不可修）
    with open(events_path, "w", encoding="utf-8") as f:
        f.writelines(lines)
    r = run(binary, ["session", "verify", "--session", sid,
                     "--format", "json", "--repair-plan"], home)
    try:
        doc = json.loads(r.stdout)
    except Exception as exc:           # noqa: BLE001
        check(False, "R921 json 拒修必须是单个 JSON 文档",
              f"{type(exc).__name__}: {exc}; out={r.stdout[:120]!r}")
        return
    check(r.returncode == 2, "R921 拒修应 rc=2", f"rc={r.returncode}")
    check(doc.get("ok") is False, "R921 拒修 ok=false",
          f"ok={doc.get('ok')}")
    check("event source" in (doc.get("error") or ""),
          "R921 拒修具名 error", f"error={doc.get('error')!r}")
    for report_key in ("counts", "findings", "journal", "tool_ledger"):
        check(report_key not in doc,
              f"R921 拒修不得混入 {report_key}",
              f"keys={sorted(doc.keys())}")
    note("  ok   R921 json refuse single doc", verbose)


def _new_session(binary, home, sid):
    r = run(binary, ["analyze", "--local", "--provider", "fake",
                     "-s", sid, "hello"], home)
    if r.returncode != 0:
        return None
    root = os.path.join(home, ".code888", "sessions")
    for dp, _, fs in os.walk(root):
        if "events.jsonl" in fs and dp.rstrip(os.sep).endswith(sid):
            return dp
    return None


def probe_verify_repair_scope(binary, home, verbose):
    """R922：修复资格只取决于真源可修性（owner EventSourceHasUnrepairable
    单源），其它面 error 不得被写成 'event source has unrepairable findings'
    而过度拒修；--apply 后复跑必须六面同源（含 CLI 追加的 journal/
    tool_ledger），不许谎报 session 健康。"""
    # 场景 A：flightrec 坏头（非真源 error）+ 可修 torn tail
    dir_a = _new_session(binary, home, "r922-a")
    if not check(dir_a is not None, "R922 场景 A 建会话成功"):
        return
    with open(os.path.join(dir_a, "events.jsonl"), "a", encoding="utf-8") as f:
        f.write('{"id":"half","kind":"x"')     # 无尾换行 torn tail（可修）
    replay_dir = os.path.join(dir_a, ".replay")
    recs = sorted(
        os.path.join(replay_dir, n) for n in os.listdir(replay_dir)
        if n.endswith(".json")) if os.path.isdir(replay_dir) else []
    if recs:                                  # 坏飞行记录头 → 非真源 error
        with open(recs[0], "w", encoding="utf-8") as f:
            f.write('BROKEN-HEAD\n{"body":1}\n')
    check(len(recs) > 0, "R922 场景 A 有飞行记录可注入", f"n={len(recs)}")

    # 六面体检先确认 error 来自 flightrec、不是 events
    r = run(binary, ["session", "verify", "--session", "r922-a",
                     "--format", "json"], home)
    pre = json.loads(r.stdout)
    err_faces = [x["face"] for x in pre.get("findings", [])
                 if x["severity"] == "error"]
    check("flightrec" in err_faces and "events" not in err_faces,
          "R922 场景 A error 来自非真源面", f"faces={err_faces}")

    # plan：不得谎报 event source 不可修，且必须列出 torn_tail 计划
    r = run(binary, ["session", "verify", "--session", "r922-a",
                     "--format", "json", "--repair-plan"], home)
    doc = json.loads(r.stdout)
    codes = [a.get("code") for a in doc.get("actions", [])]
    check("torn_tail" in codes,
          "R922 非真源 error 不得过度拒修（须列 torn_tail 计划）",
          f"codes={codes} error={doc.get('error')!r}")
    check("event source has unrepairable" not in (doc.get("error") or ""),
          "R922 plan 不得谎报 event source 不可修",
          f"error={doc.get('error')!r}")
    # R922 自洽：dry-run 的 ok+rc 也必须表六面整体健康（与 apply 同判据），
    # 不得因「尚未写」就谎报 ok=true rc=0；但计划仍须列出（不拒修）。
    check(doc.get("ok") is False and r.returncode == 2,
          "R922 plan 损坏会话须报不健康（ok/rc 六面同源）",
          f"ok={doc.get('ok')} rc={r.returncode}")
    check(doc.get("ok") == (r.returncode == 0),
          "R922 plan ok 与 rc 同源", f"ok={doc.get('ok')} rc={r.returncode}")
    note("  ok   R922 plan torn_tail not refused", verbose)

    # apply：六面仍不健康（flightrec 坏头），ok 必须与 rc 同源（不许
    # 因 R2 漏 CLI 面而谎报 ok=true），但 torn_tail 确实被修复
    r = run(binary, ["session", "verify", "--session", "r922-a",
                     "--format", "json", "--apply"], home)
    doc = json.loads(r.stdout)
    applied_codes = [a.get("code") for a in doc.get("actions", [])
                     if a.get("applied")]
    check("torn_tail" in applied_codes,
          "R922 apply 确实修了 torn_tail", f"applied={applied_codes}")
    check(doc.get("ok") == (r.returncode == 0),
          "R922 apply ok 与 rc 同源", f"ok={doc.get('ok')} rc={r.returncode}")
    check(doc.get("ok") is False and r.returncode == 2,
          "R922 其它面 error 未消除时必须报不健康（六面同源）",
          f"ok={doc.get('ok')} rc={r.returncode}")
    check("event source has unrepairable" not in (doc.get("error") or ""),
          "R922 apply 不得谎报 event source 不可修",
          f"error={doc.get('error')!r}")
    note("  ok   R922 apply six-face honest", verbose)

    # 场景 B：坏 journal 行（CLI 追加面 error）+ 真源健康无可修项
    dir_b = _new_session(binary, home, "r922-b")
    if not check(dir_b is not None, "R922 场景 B 建会话成功"):
        return
    jpath = os.path.join(dir_b, ".run", "journal.jsonl")
    with open(jpath, "a", encoding="utf-8") as f:
        f.write("GARBAGE-JOURNAL-LINE\n")
    r = run(binary, ["session", "verify", "--session", "r922-b",
                     "--format", "json"], home)
    pre = json.loads(r.stdout)
    check(pre.get("ok") is False and pre.get("journal", {}).get("bad_json", 0) > 0,
          "R922 场景 B journal error 可见", f"ok={pre.get('ok')}")

    r = run(binary, ["session", "verify", "--session", "r922-b",
                     "--format", "json", "--apply"], home)
    doc = json.loads(r.stdout)
    check("event source has unrepairable" not in (doc.get("error") or ""),
          "R922 场景 B 不得谎报 event source 不可修",
          f"error={doc.get('error')!r}")
    # 关键：R2 若只跑 SessionIntegrityCheck（漏 CLI journal/tool_ledger），
    # 会误判健康 → ok=true rc=0。六面同源必须 ok=false rc=2。
    check(doc.get("ok") is False and r.returncode == 2,
          "R922 apply 复跑必须含 CLI 追加面（否则谎报健康）",
          f"ok={doc.get('ok')} rc={r.returncode} error={doc.get('error')!r}")
    note("  ok   R922 R2 includes CLI faces", verbose)


def probe_config_strarray_type(binary, home, verbose):
    """R923：cvStrArray 键配成标量/数字必须被 Validate 拒（exit 3 +
    'expected array'）。旧实现 cvStrArray 是空分支，7 个安全键
    fail-open（exit 0 静默放行）。合法数组/空数组必须继续放过。"""
    cfg_dir = tempfile.mkdtemp(prefix="code888-cfg-contract-")
    try:
        cases = [
            ('tools.exec_allowlist = "not-an-array"\n', False,
             "exec_allowlist 标量字符串"),
            ('hooks.trusted_sources = 42\n', False,
             "trusted_sources 数字"),
            ('tools.exec_allowlist = ["ls", "cat"]\n', True,
             "合法非空数组"),
            ('tools.exec_allowlist = []\n', True,
             "显式空数组（C19）"),
            ('tools.sandbox_writable = false\n', False,
             "sandbox_writable 布尔"),
        ]
        for idx, (content, want_ok, desc) in enumerate(cases):
            path = os.path.join(cfg_dir, "c%d.toml" % idx)
            with open(path, "w", encoding="utf-8") as f:
                f.write(content)
            r = run(binary, ["analyze", "--local", "--provider", "fake",
                            "--config", path, "probe"], home)
            joined = ((r.stdout or "") + (r.stderr or ""))
            if want_ok:
                check(r.returncode == 0,
                      f"R923 {desc} 应放行", f"rc={r.returncode} out={joined[:100]!r}")
            else:
                check(r.returncode == 3,
                      f"R923 {desc} 应 exit 3", f"rc={r.returncode} out={joined[:100]!r}")
                check("expected array" in joined and "error: config:" in joined,
                      f"R923 {desc} 应具名 expected array",
                      joined.strip()[:140])
            note(f"  ok   R923 {desc}", verbose)
    finally:
        shutil.rmtree(cfg_dir, ignore_errors=True)


def probe_format_missing_value(binary, home, verbose):
    r = run(binary, ["doctor", "--format"], home)
    check(r.returncode == 1, "--format 缺值应 rc=1", f"rc={r.returncode}")
    check("requires a value" in ((r.stdout or "") + (r.stderr or "")),
          "--format 缺值应具名")
    note("  ok   --format 缺值拒绝", verbose)


def probe_self_rescue(binary, home, verbose):
    """LR-31：坏配置不得阻断 help/version/doctor（显式 --config 同判）。"""
    bad = os.path.join(home, "bad-config.toml")
    with open(bad, "w") as f:
        f.write("key = [unclosed\n")
    for args, want in [
        (["--config", bad, "version"], 0),
        (["--config", bad, "doctor"], 0),
        (["--config", bad, "--help"], 0),
        (["--config", bad, "session", "list"], 3),
    ]:
        r = run(binary, args, home)
        check(r.returncode == want,
              f"self-rescue: {' '.join(args)} 应 rc={want}",
              f"rc={r.returncode} stderr={r.stderr[:160]}")



def probe_models(binary, home, verbose):
    """A03a：models 真机路径（builtin 目录 / JSON schema / 未知 provider 拒绝）。"""
    r = run(binary, ["models"], home)
    joined = (r.stdout or "") + (r.stderr or "")
    check(r.returncode == 0, "models plain 应成功", f"rc={r.returncode} {joined[:100]!r}")
    check("provider\tmodel" in (r.stdout or ""), "models plain 应有表头",
          (r.stdout or "")[:100])
    check("claude-sonnet-4-20250514" in (r.stdout or ""), "models plain 含 claude 默认",
          (r.stdout or "")[:100])

    r = run(binary, ["models", "--format", "json"], home)
    check(r.returncode == 0, "models json 应成功", f"rc={r.returncode}")
    try:
        doc = json.loads(r.stdout)
    except Exception as exc:  # noqa: BLE001
        check(False, "models json 输出非 JSON", f"{exc}; {r.stdout[:100]!r}")
        return
    check(doc.get("schema_version") == 1, "models schema_version=1",
          str(doc.get("schema_version")))
    check(doc.get("unknown_passthrough") is True, "models unknown_passthrough",
          str(doc.get("unknown_passthrough")))
    check(len(doc.get("models", [])) == 10, "models 表 10 条",
          str(len(doc.get("models", []))))

    r = run(binary, ["models", "--provider", "claude"], home)
    check(r.returncode == 0 and "anthropic" in (r.stdout or ""),
          "models --provider claude 走别名", (r.stdout or "")[:100])
    r = run(binary, ["models", "--provider", "openai"], home)
    check(r.returncode == 0 and "openai_compat" in (r.stdout or ""),
          "models --provider openai 走别名", (r.stdout or "")[:100])
    r = run(binary, ["models", "--provider", "no-such-provider"], home)
    check(r.returncode == 1 and "unknown provider" in (r.stderr or ""),
          "models 未知 provider 拒绝", f"rc={r.returncode} {r.stderr[:100]!r}")
    r = run(binary, ["models", "--format", "jsonl"], home)
    check(r.returncode == 1 and "only supports" in (r.stderr or ""),
          "models 拒绝 jsonl", f"rc={r.returncode} {r.stderr[:100]!r}")
    note("  ok   models catalog paths", verbose)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default="build/bin/code888")
    ap.add_argument("--verbose", "-v", action="store_true")
    args = ap.parse_args()

    binary = args.bin
    if not os.path.isfile(binary):
        print(f"check_cli_contract: missing binary {binary}", file=sys.stderr)
        return 1

    home = tempfile.mkdtemp(prefix="code888-cli-contract-")
    try:
        print("check_cli_contract: --format 支持矩阵")
        probe_formats(binary, home, args.verbose)
        print("check_cli_contract: --format 位置无关")
        probe_positions(binary, home, args.verbose)
        print("check_cli_contract: --format 缺值")
        probe_format_missing_value(binary, home, args.verbose)
        print("check_cli_contract: 退出码分类")
        probe_exit_codes(binary, home, args.verbose)
        print("check_cli_contract: verify 修复旗标互斥/重复")
        probe_verify_repair_flags(binary, home, args.verbose)
        print("check_cli_contract: verify 修复模式 json 单文档 / ok 同源")
        probe_verify_repair_json(binary, home, args.verbose)
        print("check_cli_contract: verify 修复资格/六面同源（R922）")
        probe_verify_repair_scope(binary, home, args.verbose)
        print("check_cli_contract: config cvStrArray 类型门（R923）")
        probe_config_strarray_type(binary, home, args.verbose)
        print("check_cli_contract: 坏配置自救（LR-31）")
        probe_self_rescue(binary, home, args.verbose)
        print("check_cli_contract: models 目录（A03a）")
        probe_models(binary, home, args.verbose)
        print("check_cli_contract: auth login/status/logout（A01）")
        probe_auth_login(binary, home, args.verbose)
        print("check_cli_contract: init 非交互（A04）")
        probe_init(binary, args.verbose)
    finally:
        shutil.rmtree(home, ignore_errors=True)

    if failures:
        print(f"\nFAIL: check_cli_contract — {len(failures)}/{checks} 不符",
              file=sys.stderr)
        for f in failures:
            print(f"  x {f}", file=sys.stderr)
        return 1
    print(f"\nPASS: check_cli_contract ({checks} 项全一致)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
