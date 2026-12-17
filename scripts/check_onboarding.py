#!/usr/bin/env python3
"""新用户旅程门：从零到「能登录、能指向真模型」。

这是 code888 与 opencode / codex / grok-build / dsh 正面竞争时最先被检验的一条路。
实测过的原始旅程（R71 开工前）：

    init --non-interactive  → provider: fake / model: fake-model
    analyze "hello"         → fake-reply（看起来成功，其实没连模型）
    login                   → error: provider required   ← 用户卡死
    login anthropic         → error:                  ← 空错误，彻底无路

本门钉住修好后的行为：

  ① init 落 fake 时自曝是冒烟档，并给出配置真 provider 的指引；
  ② `login` 不带参数时**列出可登录的 provider**（且不含 fake/replay）；
  ③ 非 TTY 下 `login <p>` 给出可执行的替代路径（管道喂 key / 环境变量）；
  ④ `--api-key-stdin` 真能登录，`auth status` 随后报 healthy=true；
  ⑤ 登录后 `auth status` 的 source 是 keyring 或 file（不是 none）；
  ⑥ 全程不出现空错误信息（`error: ` 后面必须有内容）。

用法：python3 scripts/check_onboarding.py [path-to-code888]
退出：0 全绿 / 非 0 首个失败用例号。
"""
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: onboarding {label}")
    else:
        fail = 1
        print(f"FAIL: onboarding {label}" + (f" — {detail}" if detail else ""))


def fresh():
    home = tempfile.mkdtemp(prefix="code888-onb-")
    os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
    return home


def run(home, *args, stdin=None, timeout=120, env_extra=None):
    # HOME 只隔离配置文件；系统 keyring 是全局的，会带着上一轮（或用户本人）
    # 的 anthropic key 进来，让 `login` 看起来已登录、跳过 provider 提示——
    # 本门就恒过了。强制 file 后端，凭据落在 $HOME/.code888/secrets 随 HOME 消失。
    #
    # env 也必须隔离：调用者自带的 CODE888_*_API_KEY 会让「零配置」用例假绿。
    # 默认剥掉所有 CODE888_*，只有用例显式要求时才注入。
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file"})
    if env_extra:
        env.update(env_extra)
    return subprocess.run([BIN, *args], capture_output=True, text=True,
                          env=env, input=stdin, timeout=timeout)


def has_empty_error(text):
    """`error: ` 后面没有内容 = 用户什么都不知道。"""
    for line in text.splitlines():
        s = line.strip()
        if s == "error:" or s.startswith("error: ") and s[len("error: "):].strip() == "":
            return True
    return False


def case_one_step_with_env_key(home):
    """有 env 凭据时，**一条命令**就必须到达厂商鉴权边界。

    这是与四家竞品唯一可量化领先的一项（见 findings R75）：注入一把故意无效
    的 key，code888 一步就发出真请求并拿到 401/403；其余家要么忽略 key、
    要么要额外配置。本用例用隔离 HOME + 无效 key，断言：
      ① 不输出 fake-reply（没有回落成假成功）
      ② 输出里出现鉴权拒绝的迹象（说明真的发到了厂商）
      ③ 只用了 1 步（这本身由调用次数决定）
    """
    import re
    p = run(home, "analyze", "hi",
            env_extra={"CODE888_CLAUDE_API_KEY": "sk-ant-e2e-invalid"})
    combined = p.stdout + p.stderr
    check("fake-reply" not in combined,
          "an env key prevents the fake fallback", combined[:200])
    reached = re.search(r"\b(401|403|unauthori[sz]ed|invalid[_ ]api[_ ]key|"
                        r"authenticat)", combined, re.I)
    check(bool(reached),
          "an env key reaches the vendor's auth boundary in one command",
          combined[-300:])


def case_analyze_says_when_it_is_fake(home):
    """零配置跑 analyze 必须说明「这不是模型回答」。

    四家里只有本仓在零配置下会输出一段看起来正常的文本（fake-reply）；
    不说明的话它就是假成功——比直接报错更糟，用户会以为自己配好了。
    """
    p = run(home, "analyze", "hello")
    combined = p.stdout + p.stderr
    check("note:" in p.stderr and "builtin" in p.stderr,
          "analyze names the builtin provider on stderr", p.stderr[:240])
    check("login" in p.stderr,
          "analyze says how to configure a real provider", p.stderr[:240])
    # stdout 必须纯净：脚本/管道只该拿到模型文本。
    check("note:" not in p.stdout,
          "analyze keeps stdout clean for pipes", p.stdout[:160])


def case_init_guidance(home):
    p = run(home, "init", "--non-interactive")
    out = p.stdout + p.stderr
    check(p.returncode == 0, "init exits 0", f"rc={p.returncode}")
    check("fake" in out, "init names the fake provider", out[:200])
    check("CODE888_" in out or "login" in out,
          "init tells the user how to configure a real provider", out[-400:])
    check("smoke" in out.lower(),
          "init labels it as a smoke-only default", out[-400:])


def case_login_lists_providers(home):
    p = run(home, "login", stdin="")
    out = p.stdout + p.stderr
    check(p.returncode != 0, "login without provider fails", f"rc={p.returncode}")
    check("choose one" in out.lower() or "anthropic" in out,
          "login lists the providers to choose from", out[:300])
    for real in ("anthropic", "openai", "gemini", "grok"):
        check(real in out, f"login offers {real}", out[:300])
    # builtin 不能登录，列进选项只会把用户引向同一个死胡同
    listed = out.split("choose one:")[-1].splitlines()[0] if "choose one:" in out else ""
    check("fake" not in listed,
          "login does not list the builtin fake as a choice", listed[:160])


def case_non_tty_hint(home):
    p = run(home, "login", "anthropic", stdin="")
    out = p.stdout + p.stderr
    check(p.returncode != 0, "non-TTY login without key fails", f"rc={p.returncode}")
    check(not has_empty_error(out), "non-TTY failure is not an empty error", out[:300])
    check("--api-key-stdin" in out,
          "non-TTY failure shows how to pipe a key", out[:300])
    check("CODE888_" in out,
          "non-TTY failure names the env var alternative", out[:300])


def case_login_works(home):
    p = run(home, "login", "anthropic", "--api-key-stdin",
            stdin="sk-onboarding-test\n")
    out = p.stdout + p.stderr
    check(p.returncode == 0, "api-key-stdin login succeeds", f"rc={p.returncode} {out[:200]}")
    check("logged in" in out.lower(), "login reports success", out[:200])

    st = run(home, "auth", "status")
    line = next((l for l in st.stdout.splitlines() if l.startswith("provider=anthropic")), "")
    check("healthy=true" in line, "auth status reports anthropic healthy", line[:200])
    check("source=none" not in line, "auth status shows a real credential source", line[:200])


def case_no_empty_errors(home):
    """把所有常见错误路径扫一遍，任何一条都不许出现空 error。"""
    probes = [
        ("login",),
        ("login", "anthropic"),
        ("login", "definitely-not-a-provider", "--api-key-stdin"),
        ("auth", "status"),
        ("logout", "definitely-not-a-provider"),
    ]
    for args in probes:
        p = run(home, *args, stdin="")
        out = p.stdout + p.stderr
        check(not has_empty_error(out), f"no empty error for {' '.join(args)}", out[:240])


def case_isolation(home):
    """先证明本门真的隔离了凭据。

    污染自检：若系统 keyring 里已有 anthropic key，`auth status` 会在一个全新
    HOME 里报 healthy=true——那样后面的「login 必须给出选择」就会恒过（跳过
    provider 提示直接走读 key 路径）。这条断言就是防止整份门失效。
    """
    st = run(home, "auth", "status")
    line = next((l for l in st.stdout.splitlines() if l.startswith("provider=anthropic")), "")
    check("source=none" in line,
          "fresh HOME starts with no stored credential (isolation holds)", line[:200])


def case_doctor_sees_stored_key(_shared_home):
    """doctor 的判据必须与装配层一致：写了凭据就 ok，没写就 warn。

    两向都钉住，且用**独立 HOME**——复用 case_login_works 的那个 home 会让
    「没写 key 时应 warn」恒假（前面已经登录过），这类顺序污染最容易让门变成
    半恒真。
    """
    home = fresh()
    try:
        d1 = run(home, "doctor")
        line = next((l for l in d1.stdout.splitlines() if "claude key" in l), "")
        check(line.startswith("warn"), "doctor warns when no claude key is stored", line[:200])

        p = run(home, "login", "anthropic", "--api-key-stdin", stdin="sk-doctor-test\n")
        check(p.returncode == 0, "login stores a key for the doctor case", f"rc={p.returncode}")

        d2 = run(home, "doctor")
        line2 = next((l for l in d2.stdout.splitlines() if "claude key" in l), "")
        check(line2.startswith("ok"),
              "doctor sees a stored key instead of only the env var", line2[:200])
    finally:
        shutil.rmtree(home, ignore_errors=True)


def case_doctor_failure_lines_are_actionable(home):
    d = run(home, "doctor")
    for line in d.stdout.splitlines():
        s = line.strip()
        if s.startswith("warn:") and "key" in s:
            check("login" in s or "CODE888_" in s,
                  "doctor warning names a way to fix it", s[:200])


def case_init_persists_provider(home):
    """`init` 必须把所选 provider 写进配置，否则下次运行认不出它。

    用非交互 + --api-key-stdin（门里没有 TTY）；交互档的同一写入路径由
    ConfigText 单源覆盖。
    """
    home2 = fresh()
    try:
        p = run(home2, "init", "--non-interactive", "--provider", "anthropic",
                "--api-key-stdin", "--skip-smoke", stdin="sk-init-test\n")
        out = p.stdout + p.stderr
        check(p.returncode == 0, "init with a real provider succeeds", f"rc={p.returncode} {out[:200]}")
        cfg = os.path.join(home2, ".code888", "config.toml")
        text = open(cfg, encoding="utf-8").read() if os.path.exists(cfg) else ""
        check('provider.name = "anthropic"' in text,
              "init persists the chosen provider", text[:240])

        # 关键：后续命令不传 --provider，也要认出 anthropic。
        m = run(home2, "models")
        rows = [l for l in m.stdout.splitlines() if l.startswith("anthropic")]
        check(bool(rows), "a later run picks the configured provider without --provider",
              m.stdout.splitlines()[0][:120] if m.stdout else "")
        check(any(r.rstrip().endswith("true") or "\ttrue" in r for r in rows),
              "the configured provider offers a default model", (rows[0][:160] if rows else ""))
    finally:
        shutil.rmtree(home2, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print(f"FAIL: onboarding binary not executable: {BIN}")
        return 91
    home = fresh()
    try:
        case_isolation(home)
        case_init_guidance(home)
        case_analyze_says_when_it_is_fake(home)
        case_one_step_with_env_key(fresh())
        case_init_persists_provider(home)
        case_login_lists_providers(home)
        case_non_tty_hint(home)
        case_login_works(home)
        case_doctor_sees_stored_key(home)
        case_doctor_failure_lines_are_actionable(home)
        case_no_empty_errors(home)
    finally:
        shutil.rmtree(home, ignore_errors=True)
    if fail:
        print("FAILED: check-onboarding")
        return 1
    print("PASS: check-onboarding (init guidance, login choices, non-TTY hint, "
          "real login, no empty errors)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
