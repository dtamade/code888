#!/usr/bin/env python3
"""跨产品首次成功基线：同一套步骤、同一套计时，测 code888 与四家竞品。

## 为什么要有这个脚本

在此之前，"code888 超越 opencode/codex/grok-build/dsh" 只是口头判断。
本脚本把**新用户从零到拿到第一次有效输出**变成一个可重复的数字：

    步数    做完这件事需要用户输入几条命令
    秒数    墙钟耗时
    结果    success / fail:<步骤名> / blocked:<原因>

## 公平性设计（读改这个脚本前先看）

1. **同一个全新 HOME**，不读任何已存的登录态/历史；每家都用空目录起跑。
2. **同一个工作目录**，同一个 prompt，同一套超时。
3. **零 API key**：不设任何 *_API_KEY。这是最能代表"刚装上"的状态。
4. **步数口径统一**：一步 = 一次 CLI 调用。探活（--version）不算一步。
5. **超时口径统一**：单步默认 120s，可用 --timeout 覆盖。
6. 竞品是否安装未知时标 `not-installed`，**不判失败**，也不假装测过。

## 输出

JSON（--json）供其他工具消费；默认打人类可读表。

用法：
  python3 scripts/check_first_run_baseline.py --bin <code888 路径> [--json]
  python3 scripts/check_first_run_baseline.py --bin ... --products code888,opencode
"""
import argparse
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "scripts"))
try:
    from actionability import score_failure_output
except ImportError:  # 脚本被单独拷走时也不该崩
    def score_failure_output(_text):
        return 0, {}

# 一次「有意义输出」的最小 prompt：让模型必须回一个确定串，
# 这样"成功"可判定，而不是只要不报错就算过。
PROMPT = "Reply with exactly: PONG"
EXPECT = "PONG"


def product_specs(bin_path):
    """每家的启动方式。step 列表 = 真实用户会依次做的事。"""
    return {
        "code888": {
            "cmd": lambda home, cwd: [bin_path, "analyze", PROMPT],
            "env": lambda home: {"CODE888_HOME": os.path.join(home, ".code888")},
            # 无前置：analyze 自己就能在零配置下起跑（缺凭据时明确说缺什么），
            # 与其余四家「一条命令跑一件事」的口径对齐。此前强加一步 init，
            # 是把本仓的内部流程当成用户必经步骤计进步数——不计入对等比较。
            "pre": [],
        },
        "opencode": {
            "cmd": lambda home, cwd: ["opencode", "run", PROMPT],
            "env": lambda home: {},
            "pre": [],
        },
        "codex": {
            # --skip-git-repo-check：临时工作目录不是 git 仓库。这是运行环境
            # 适配，不是绕过被测能力；不传它 codex 在起跑前就退出，测不到我们
            # 想测的东西。
            "cmd": lambda home, cwd: ["codex", "exec", "--skip-git-repo-check",
                                      PROMPT],
            "env": lambda home: {"CODEX_HOME": os.path.join(home, ".codex")},
            "pre": [],
        },
        "dsh": {
            # R89：headless 是 dsh 的非交互入口（实读 `--help` 与 shipped
            # profile 列表：acp/headless/sdk/sdk-minimal/sdk-preset/web）。
            # `--from-default-profile` 在首次运行时创建该 profile。
            "cmd": lambda home, cwd: ["dsh", "--from-default-profile", "headless",
                                      "--profile", "e2e", PROMPT],
            "env": lambda home: {},
            "pre": [],
        },
        "grok": {
            # R96/R97：`--model` 必须与 config.toml 里的 `[model.<name>]` 对得上。
            # same-input 用 `mock`；local-model 用 `local`。
            "cmd": lambda home, cwd: [
                "grok", "--model",
                "local" if os.path.exists(os.path.join(home, ".grok", "config.toml"))
                and "[model.local]" in open(os.path.join(home, ".grok", "config.toml"),
                                            encoding="utf-8").read()
                else "mock",
                "-p", PROMPT],
            "env": lambda home: {},
            "pre": [],
        },
    }


OLLAMA_PORT = 11434
# R97：协议转接层端口。codex 只说 responses、dsh 只说 messages，而 ollama 只提供
# chat/completions——转接层把前两者翻译成后者，让四家都能接同一个本机模型。
ADAPTER_PORT = 18090
# R87：同输入档的 mock 端口。与 ollama 的 11434 分开，避免互相干扰。
MOCK_PORT = 18080


def configure_rival_for_mock(name, home, port):
    """把一家竞品配到本地 mock，让它进入「同一输入」对比。

    这不是作弊：每个工具的 base URL 都是**用户可见、有文档**的配置项。
    配置它们 = 让对比测「能力」而不是「谁没被配置」。

    codex：`wire_api="responses"` 是它唯一支持的形状（`chat` 已被移除），
    且它要求 SSE 事件流，我们的 mock 提供完整的 Responses 事件序列。
    """
    if name == "codex":
        d = os.path.join(home, ".codex")
        os.makedirs(d, mode=0o700, exist_ok=True)
        with open(os.path.join(d, "config.toml"), "w", encoding="utf-8") as f:
            f.write(
                'model_provider = "mock"\n'
                'model = "local-test-model"\n\n'
                '[model_providers.mock]\n'
                'name = "mock"\n'
                'base_url = "http://127.0.0.1:%d/v1"\n'
                'wire_api = "responses"\n' % port)
        return True
    if name == "opencode":
        # R88：opencode 的 provider 段支持 OpenAI 兼容端点（实读
        # packages/core/src/config/plugin/provider.ts 的 settings.baseURL，
        # 并实测生效）。写进 $XDG_CONFIG_HOME/opencode/opencode.json。
        d = os.path.join(home, ".config", "opencode")
        os.makedirs(d, mode=0o700, exist_ok=True)
        cfg = {
            "$schema": "https://opencode.ai/config.json",
            "provider": {
                "mock": {
                    "npm": "@ai-sdk/openai-compatible",
                    "name": "mock",
                    "options": {"baseURL": "http://127.0.0.1:%d/v1" % port},
                    "models": {"local-test-model": {"name": "local-test-model"}},
                }
            },
            "model": "mock/local-test-model",
        }
        with open(os.path.join(d, "opencode.json"), "w", encoding="utf-8") as f:
            json.dump(cfg, f, indent=2)
        return True
    if name == "dsh":
        # R89 用 DeepSeek 官方端点；R97 改为经转接层接本机模型
        # （dsh 只说 Anthropic Messages，ollama 只有 chat/completions）。
        return True
    if name == "grok":
        # R96：grok 的**无浏览器**路径——`[model.<name>] api_key` 是最高优先级
        # （文档 Auth Precedence 第 1 条），配合同一段里的 `base_url` 指向本地端点。
        # 实测：无需任何登录，直接发出 chat/completions 并拿到回复。
        # 注意 `grok --model <name>` 必须显式指定，否则它仍走默认模型。
        d = os.path.join(home, ".grok")
        os.makedirs(d, mode=0o700, exist_ok=True)
        with open(os.path.join(d, "config.toml"), "w", encoding="utf-8") as f:
            f.write('[model.mock]\n'
                    'model = "local-test-model"\n'
                    'base_url = "http://127.0.0.1:%d/v1"\n'
                    'name = "mock"\n'
                    'api_key = "sk-mock-injected"\n'
                    'context_window = 128000\n' % port)
        return True
    if name == "code888":
        # code888 用环境变量（与它的 openai_compat 语义一致）。
        return True
    return False


def port_open(port):
    s = socket.socket()
    s.settimeout(0.3)
    try:
        return s.connect_ex(("127.0.0.1", port)) == 0
    finally:
        s.close()


# R91：本机 ollama 上可用的模型名。由 CODE888_LOCAL_MODEL 指定，
# 缺省用我们拉下来的 qwen2.5:0.5b（支持 tools，opencode 硬性要求）。
LOCAL_MODEL_NAME = os.environ.get("CODE888_LOCAL_MODEL", "qwen2.5:0.5b")


def start_adapter():
    """起协议转接层（responses/messages → chat/completions）。"""
    if port_open(ADAPTER_PORT):
        return None
    script = os.path.join(ROOT, "e2e", "protocol_adapter.py")
    if not os.path.exists(script):
        return None
    p = subprocess.Popen([sys.executable, script, str(ADAPTER_PORT)],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(120):
        if port_open(ADAPTER_PORT):
            return p
        time.sleep(0.1)
    p.kill()
    return None


def configure_rival_for_local(name, home):
    """把对手也指向**本机 ollama**（11434）。

    与 `same-input` 不同：这一档不是给它们一个 mock，而是让它们去用一个
    **真实在跑的本机模型**——这才是「谁能用上本机模型」的能力对比。

    协议限制（实测，不是推断）：
      · ollama 只有 `/v1/chat/completions`；`/v1/messages` 与 `/v1/responses`
        都返回 400。
      · opencode 用 openai-compatible（chat/completions）→ **能连**。
      · codex 只支持 `wire_api="responses"` → **结构上连不上**。
      · dsh 用 Anthropic Messages → **结构上连不上**。
    所以本档只把 opencode 配进来；另两家记为 `protocol-unsupported`。
    """
    if name == "codex":
        # R97：codex 只支持 wire_api="responses"，经转接层接到本机模型。
        d = os.path.join(home, ".codex")
        os.makedirs(d, mode=0o700, exist_ok=True)
        with open(os.path.join(d, "config.toml"), "w", encoding="utf-8") as f:
            f.write('model_provider = "adapter"\n'
                    'model = "%s"\n'
                    '[model_providers.adapter]\n'
                    'name = "adapter"\n'
                    'base_url = "http://127.0.0.1:%d/v1"\n'
                    'wire_api = "responses"\n' % (LOCAL_MODEL_NAME, OLLAMA_PORT_ADAPTER))
        with open(os.path.join(d, "auth.json"), "w", encoding="utf-8") as f:
            json.dump({"OPENAI_API_KEY": "sk-adapter"}, f)
        return True
    if name == "grok":
        # R97：grok 也说 chat/completions，直接指向本机模型。
        d = os.path.join(home, ".grok")
        os.makedirs(d, mode=0o700, exist_ok=True)
        with open(os.path.join(d, "config.toml"), "w", encoding="utf-8") as f:
            f.write('[model.local]\n'
                    'model = "%s"\n'
                    'base_url = "http://127.0.0.1:%d/v1"\n'
                    'name = "local"\n'
                    'api_key = "sk-adapter"\n'
                    'context_window = 128000\n' % (LOCAL_MODEL_NAME, OLLAMA_PORT))
        return True
    if name == "opencode":
        d = os.path.join(home, ".config", "opencode")
        os.makedirs(d, mode=0o700, exist_ok=True)
        cfg = {
            "$schema": "https://opencode.ai/config.json",
            "provider": {"ollama": {
                "npm": "@ai-sdk/openai-compatible",
                "name": "ollama",
                "options": {"baseURL": "http://127.0.0.1:%d/v1" % OLLAMA_PORT},
                "models": {LOCAL_MODEL_NAME: {"name": LOCAL_MODEL_NAME}},
            }},
            "model": "ollama/" + LOCAL_MODEL_NAME,
        }
        with open(os.path.join(d, "opencode.json"), "w", encoding="utf-8") as f:
            json.dump(cfg, f, indent=2)
        return True
    return False


# R97：codex 与 dsh 现在能经**协议转接层**接本机模型，不再算协议不支持。
# grok 走 chat/completions，本就能直连。
PROTOCOL_UNSUPPORTED = {}


OLLAMA_PORT_ADAPTER = ADAPTER_PORT


def start_mock_server():
    """同输入档的本地 OpenAI 兼容 mock（同时支持 chat/completions 与 responses）。"""
    if port_open(MOCK_PORT):
        print("error: port %d already in use; cannot run the same-input rung"
              % MOCK_PORT, file=sys.stderr)
        return None
    stub = os.path.join(ROOT, "e2e", "ollama_stub.py")
    p = subprocess.Popen([sys.executable, stub, str(MOCK_PORT)],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(80):
        if port_open(MOCK_PORT):
            return p
        time.sleep(0.1)
    p.kill()
    return None


def start_local_stub(log_path=None):
    """起 Ollama 形状的本机服务；已有人占用该端口时明确报错而不是悄悄跳过。"""
    if port_open(OLLAMA_PORT):
        print("error: port %d already in use; cannot run the local-model rung"
              % OLLAMA_PORT, file=sys.stderr)
        return None
    stub = os.path.join(ROOT, "e2e", "ollama_stub.py")
    if not os.path.exists(stub):
        print("error: missing %s" % stub, file=sys.stderr)
        return None
    argv = [sys.executable, stub, str(OLLAMA_PORT)]
    if log_path:
        argv.append(log_path)
    p = subprocess.Popen(argv, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL)
    for _ in range(80):
        if port_open(OLLAMA_PORT):
            return p
        time.sleep(0.1)
    p.kill()
    return None


def stop_local_stub(p):
    if p is None:
        return
    p.kill()
    try:
        p.wait(timeout=5)
    except Exception:
        pass


def which(exe):
    return shutil.which(exe)


def clean_env(home, extra):
    """只给最小环境：隔离 HOME，清掉所有 API key 与产品相关变量。"""
    env = {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": home,
        "TERM": "dumb",
        "LANG": "C.UTF-8",
        "LC_ALL": "C.UTF-8",
    }
    env.update(extra)
    return env


def run_step(argv, env, cwd, timeout):
    # 允许传相对可执行路径：脚本在临时 cwd 下执行，相对路径会 FileNotFoundError。
    # 只在首个参数看起来是路径时才绝对化（裸命令名必须继续走 PATH 查找）。
    if argv and (os.sep in argv[0] or os.path.isfile(argv[0])):
        argv = [os.path.abspath(argv[0])] + list(argv[1:])
    t0 = time.time()
    try:
        p = subprocess.run(argv, capture_output=True, text=True,
                           env=env, cwd=cwd, timeout=timeout, stdin=subprocess.DEVNULL)
        return {
            "rc": p.returncode,
            "secs": round(time.time() - t0, 2),
            "out": (p.stdout or "") + (p.stderr or ""),
            "timed_out": False,
        }
    except subprocess.TimeoutExpired:
        return {"rc": None, "secs": round(time.time() - t0, 2), "out": "",
                "timed_out": True}
    except FileNotFoundError as ex:
        return {"rc": None, "secs": 0.0, "out": str(ex), "missing": True}
    except Exception as ex:  # 权限、环境等
        return {"rc": None, "secs": round(time.time() - t0, 2), "out": str(ex)}


# 有凭据档：给每家注入一把**故意无效**的 key，只验证「能否一步把请求发出去」。
# 判据不是成功回答（假 key 必然被拒），而是「确实到达了厂商的鉴权边界」。
# 这与 --without-key 一起构成两档：零配置能不能跑通、有 key 时要不要额外步骤。
CRED = {
    "code888": {"CODE888_CLAUDE_API_KEY": "sk-ant-e2e-invalid"},
    "opencode": {"ANTHROPIC_API_KEY": "sk-ant-e2e-invalid"},
    "codex": {"OPENAI_API_KEY": "sk-e2e-invalid"},
    "dsh": {"DEEPSEEK_API_KEY": "sk-e2e-invalid"},
    "grok": {"XAI_API_KEY": "sk-e2e-invalid"},
}

# 到达厂商鉴权边界的外部迹象（各家措辞不同，统一收成一组可判别串）
REACHED_MARKERS = ("401", "403", "unauthorized", "invalid api key",
                   "invalid_api_key", "authentication", "incorrect api key")


# R86：竞品失败**原因**分类。R85 证明竞品可用性会随时间变化（opencode 免费档
# 触顶），而基线此前只记 success/fail——把一次结果当成永久事实。
# 现在每条失败都带上原因，配合 --json 里的时间戳，让对比自带前提。
REASON_PATTERNS = (
    # 顺序有意义：先判最有解释力的（额度/未登录），再判配置/环境。
    ("quota-exhausted", (
        "free usage limit reached", "usage limit", "quota", "out of credits",
        "insufficient quota", "billing", "subscribe to")),
    ("not-signed-in", (
        "not signed in", "not logged in", "sign in", "authenticate",
        "login required", "unauthenticated")),
    ("config-missing", (
        "does not exist", "not inside a trusted directory", "no such file",
        "profile \"", "config missing", "not configured", "missing")),
    # 地域限制是独立原因：它既不是额度也不是配置，重试与改配置都无效。
    ("geo-blocked", ("not available in your country", "not supported in your",
                     "region", "geo-restricted")),
    ("rate-limited", ("rate limit", "too many requests", "429")),
    ("network", ("connection refused", "timed out", "timeout", "dns",
                 "could not connect", "network")),
)


def classify_failure(text):
    """把一段失败输出归到一个原因上。无法归类时返回 'unknown'。

    只看**产品自己打印的文本**。这条分类的价值不在准确率多高，而在于它让
    「对方今天为什么不能用」成为一个被记录的事实，而不是我脑子里的印象。
    """
    low = (text or "").lower()
    for reason, needles in REASON_PATTERNS:
        for n in needles:
            if n in low:
                return reason
    return "unknown"


GUIDE_MARKERS = (
    "ollama",                 # 路径 A：本机模型
    "code888 login",          # 路径 B：已有凭据
    "code888 init",           # 路径 C：向导
)


def actionable_guide(text):
    """失败是否**可操作**：三条可行路径都给出，且各自带命令。

    只看有没有提到命令是不够的——还要它们确实出现在同一条引导里，
    否则任何含 "code888 login" 的无关报错都会被误判为「可操作」。
    """
    low = text.lower()
    return all(m.lower() in low for m in GUIDE_MARKERS)


def measure(name, spec, bin_path, timeout, mode="zero-config", fake_dir=None,
            local_running=False):
    if name != "code888" and not which(spec["cmd"]("", "")[0]):
        return {"product": name, "status": "not-installed", "steps": 0,
                "secs": 0.0, "detail": "executable not found on PATH"}

    home = tempfile.mkdtemp(prefix="frb-%s-" % name)
    cwd = tempfile.mkdtemp(prefix="frb-work-%s-" % name)
    steps = 0
    total = 0.0
    try:
        for i, pre in enumerate(spec["pre"]):
            env = clean_env(home, spec["env"](home))
            r = run_step(pre + ["--skip-smoke"] if name == "code888" else pre,
                         env, cwd, timeout)
            steps += 1
            total += r["secs"]
            if r["rc"] != 0:
                return {"product": name, "status": "fail:setup-%d" % i,
                        "steps": steps, "secs": round(total, 2),
                        "detail": r["out"][-400:]}

        extra = dict(spec["env"](home))
        if mode == "with-key" or mode == "local-sources":
            extra.update(CRED.get(name, {}))
        if mode == "local-model" and local_running:
            # R97：codex 与 dsh 经转接层接本机模型；grok 直连。
            if name in ("codex", "grok"):
                configure_rival_for_local(name, home)
            if name == "dsh":
                extra["DEEPSEEK_BASE_URL"] = (
                    "http://127.0.0.1:%d/v1" % ADAPTER_PORT)
        if mode == "local-model" and name == "opencode":
            # R91：把 opencode 也指向本机 ollama —— 这一档从「谁被配置了」
            # 变成「谁能用上本机模型」。
            configure_rival_for_local("opencode", home)
        if mode in ("local-sources", "with-key"):
            # R90/R106：机器上**已经有一把凭据**。grok 需要 config 里有一个
            # `[model.<name>]` 条目才能被 `--model` 选中（否则报
            # `unknown model id`）——那是它的使用方式，不是它的能力缺陷。
            # 给它配上 `env_key`，让它和其它家一样只依赖环境变量。
            if name == "grok" and not os.path.exists(
                    os.path.join(home, ".grok", "config.toml")):
                d = os.path.join(home, ".grok")
                os.makedirs(d, mode=0o700, exist_ok=True)
                with open(os.path.join(d, "config.toml"), "w",
                          encoding="utf-8") as f:
                    f.write('[model.mock]\nmodel = "grok-beta"\n'
                            # R106：这两档测的是「用注入的 key 到达真厂商」，
                            # 所以 grok 的 base_url 也要指向**它自己的真厂商**，
                            # 否则测的是两件不同的事（R106 实测：指 mock 会让
                            # 判据失去意义）。
                            'base_url = "https://api.x.ai/v1"\n'
                            'name = "mock"\nenv_key = "XAI_API_KEY"\n'
                            'context_window = 128000\n')
            extra.update(CRED.get(name, {}))
        if mode == "same-input":
            # 同一输入：给每家配好本地 mock + 一把 key，然后问「能不能出结果」。
            # code888 必须用 **OpenAI 兼容**那条注入通道（CODE888_OPENAI_*），
            # 不能用 anthropic 的 key 变量——那样它会走真厂商、绕过 mock，
            # 测到的就不是同一输入了（实测踩过：报 403 真鉴权）。
            if name == "code888":
                extra["CODE888_OPENAI_API_KEY"] = "sk-mock-injected"
                extra["CODE888_OPENAI_BASE_URL"] = (
                    "http://127.0.0.1:%d/v1" % MOCK_PORT)
            else:
                extra.update(CRED.get(name, {}))
                if name in ("codex", "opencode", "dsh", "grok"):
                    configure_rival_for_mock(name, home, MOCK_PORT)
                if name == "dsh":
                    extra["DEEPSEEK_BASE_URL"] = (
                        "http://127.0.0.1:%d/v1" % MOCK_PORT)
                    extra["DSH_HOME"] = os.path.join(home, ".dsh")
        if mode == "autostart" and name == "code888":
            extra["PATH"] = fake_dir + ":" + os.environ.get("PATH", "")
        env = clean_env(home, extra)
        argv = spec["cmd"](home, cwd)
        r = run_step(argv, env, cwd, timeout)
        steps += 1
        total += r["secs"]

        if r.get("missing"):
            return {"product": name, "status": "not-installed", "steps": 0,
                    "secs": 0.0, "detail": r["out"]}
        if r["timed_out"]:
            return {"product": name, "status": "fail:timeout", "steps": steps,
                    "secs": round(total, 2), "mode": mode,
                    "detail": "no output within %ss" % timeout,
                    "reason": "timeout",
                    "measured_at": time.strftime("%Y-%m-%dT%H:%M:%S%z")}

        out = r["out"]
        low = out.lower()
        if mode == "local-model" and local_running:
            # R91：本档的判据是「本机模型有没有真的答出来」，不是「有没有
            # 逐字回 PONG」——小模型（0.5B）不保证遵循指令，那测的是模型
            # 能力而不是我们的链路。判据：非空回复且不是冒烟文本。
            body = (r["out"] or "").strip()
            # 协议不支持的产品在这一档**结构上**拿不到回复；先判这个，
            # 否则它们的报错文本会被当成「非空回复」误判成功（实测踩到）。
            if name in PROTOCOL_UNSUPPORTED:
                status = "fail:protocol-unsupported"
            elif body and "fake-reply" not in body and \
                    "no model is configured" not in body:
                status = "success"
            else:
                status = "fail:no-local-reply"
            rec = {"product": name, "status": status, "steps": steps,
                   "secs": round(total, 2), "mode": mode,
                   "detail": "" if status == "success" else body[-300:],
                   "measured_at": time.strftime("%Y-%m-%dT%H:%M:%S%z")}
            if status == "fail:protocol-unsupported":
                rec["reason"] = "protocol-unsupported"
            elif status != "success":
                rec["reason"] = classify_failure(body)
            return rec
        if mode in ("with-key", "local-sources"):
            # 假 key 必然被拒。这里只问一件事：**这把 key 有没有被真的用到**。
            # 到达厂商鉴权边界 = 一步到位（选对厂商、发对请求）。
            # 中途要求额外命令/交互 = 不是一步。
            if any(m in low for m in REACHED_MARKERS):
                status = "reached-vendor"
            elif "fake-reply" in low:
                status = "fail:ignored-credential"
            else:
                status = "fail:no-vendor-contact"
            # opencode 在 with-key 档的真实原因是「忽略注入的 key，仍走自带模型」，
            # 而它的报错是额度耗尽。两者都该被记录——分类器看到的是完整 out。

        elif EXPECT in out:
            status = "success"
        elif r["rc"] != 0:
            status = "fail:first-run"
        else:
            # R78：零配置跑不出真回复是**产品定位**（我们不做免费档），不是
            # 缺陷——前提是失败必须**可操作**。判据：提示里给出三条完整路径
            # 且每条都写了可执行命令。达到就给 blocked:<原因>，否则仍是 fail。
            # 这个区分很重要：fail 说「它坏了」，blocked 说「它明确告诉你缺什么」。
            if actionable_guide(out):
                status = "blocked:no-model-configured"
            else:
                status = "fail:no-expected-output"
        good = status in ("success", "reached-vendor", "blocked:no-model-configured")
        rec = {"product": name, "status": status, "steps": steps,
               "secs": round(total, 2), "mode": mode,
               "detail": "" if good else out[-500:]}
        # R86：失败原因 + 时间戳。成功也记时间，因为「什么时候测的」同样重要。
        rec["measured_at"] = time.strftime("%Y-%m-%dT%H:%M:%S%z")
        if not good:
            # 超时没有文本可分类，但它本身就是一个明确原因。
            rec["reason"] = "timeout" if r.get("timed_out") else classify_failure(out)
        # R79：失败可操作性评分（0-3）。凡**没有真出结果**的都参与评分——
        # 包括 blocked（我们自己的状态）：blocked 只是"失败可操作"的一种
        # 已验证形态，不带分数就无法与别家比较。评分读产品自己打印的文本。
        if status != "success" and status != "reached-vendor":
            score, parts = score_failure_output(out)
            rec["actionability"] = score
            rec["actionability_parts"] = parts
        return rec
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(cwd, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=os.path.join(ROOT, "build", "bin", "code888"))
    ap.add_argument("--products", default="code888,opencode,codex,dsh,grok")
    ap.add_argument("--timeout", type=float, default=120.0)
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--with-key", action="store_true",
                    help="注入一把故意无效的 key，测「有凭据时能否一步到达厂商」")
    ap.add_argument("--local-model", action="store_true",
                    help="起一个本机 Ollama 形状的模型服务，测零配置能否真出结果")
    ap.add_argument("--autostart", action="store_true",
                    help="模拟「ollama 已装但未启动」，测能否自动拉起并真出结果")
    ap.add_argument("--same-input", action="store_true",
                    help="把竞品也配到本地 mock（同一输入），测能力而非配置状态")
    ap.add_argument("--local-sources", action="store_true",
                    help="零配置但机器上已有凭据（env key），测首轮能否用上")
    args = ap.parse_args()
    mode = ("with-key" if args.with_key else
            "local-model" if args.local_model else
            "autostart" if args.autostart else
            "same-input" if args.same_input else
            "local-sources" if args.local_sources else "zero-config")

    bin_path = os.path.abspath(args.bin)
    specs = product_specs(bin_path)
    wanted = [p.strip() for p in args.products.split(",") if p.strip()]

    stub = None
    mock = None
    fake_dir = None
    local_already_running = False
    adapter = None
    if mode == "same-input":
        mock = start_mock_server()
    stub_log = os.path.join(tempfile.mkdtemp(prefix="frb-log-"), "requests.log")
    if mode == "autostart":
        # 只放一个名为 ollama 的可执行替身到 PATH 前端：11434 保持空闲，
        # 模拟「装了但没 ollama serve」。
        fake_dir = tempfile.mkdtemp(prefix="frb-fake-ollama-")
        exe = os.path.join(fake_dir, "ollama")
        with open(exe, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexec %s %s \"$@\"\n"
                    % (sys.executable, os.path.join(ROOT, "e2e", "ollama_standin.py")))
        os.chmod(exe, 0o755)
    if mode == "local-model":
        # 起一个 Ollama 形状的本地服务。
        # R91：若 11434 上**已经有真 ollama 在跑**，就用它——这一档的意义
        # 正是「对手能不能用上真实本机模型」，此时不该再起替身把它挤掉。
        open(stub_log, "w").close()
        if port_open(OLLAMA_PORT):
            local_already_running = True
        else:
            stub = start_local_stub(stub_log)
        # R97：只要本机模型可用（真的或替身），就起转接层，
        # 让只说 responses/messages 的对手也能接上。
        if local_already_running:
            adapter = start_adapter()

    # R91：zero-config 与 autostart 测的是「**没有**本机模型」时的行为。
    # 若 11434 上已有真 ollama 在跑，这两档会被它污染，读数失去意义——
    # 实测踩到：zero-config 变成了「用上本机模型」。
    if mode in ("zero-config", "autostart") and port_open(OLLAMA_PORT):
        print("error: a local model server is already listening on port %d; "
              "the [%s] rung measures behaviour WITHOUT one, so it cannot run "
              "while one is up. Stop it (or run --local-model instead)."
              % (OLLAMA_PORT, mode), file=sys.stderr)
        return 3

    results = []
    for name in wanted:
        if name not in specs:
            print("unknown product: %s" % name, file=sys.stderr)
            continue
        results.append(measure(name, specs[name], bin_path, args.timeout, mode,
                               fake_dir, local_already_running))

    if adapter is not None:
        stop_local_stub(adapter)
    if mock is not None:
        stop_local_stub(mock)
    if stub is not None:
        stop_local_stub(stub)
    if fake_dir is not None:
        # 拉起的是后台进程，必须清掉，否则会污染后续档与宿主机
        try:
            out = subprocess.run(["ps", "-eo", "pid,args"], capture_output=True,
                                 text=True, timeout=10).stdout
        except Exception:
            out = ""
        for line in out.splitlines():
            parts = line.strip().split(None, 1)
            if len(parts) == 2 and "ollama_standin.py" in parts[1] \
                    and "check_first_run_baseline" not in parts[1]:
                try:
                    os.kill(int(parts[0]), 15)
                except OSError:
                    pass
        shutil.rmtree(fake_dir, ignore_errors=True)

    if mode == "local-model":
        # 来源证据：请求是**服务端**记录的，不依赖客户端采样
        # （本地请求几十毫秒就结束，采样会漏）。字节数用来把
        # 「数据不出机」说成一个数字而不是一句话。
        calls = []
        resp_bytes = 0
        try:
            for line in open(stub_log, encoding="utf-8"):
                parts = line.split()
                if len(parts) >= 2 and parts[0] != "RESP":
                    calls.append((parts[0], parts[1]))
                if len(parts) >= 4 and parts[0] == "RESP":
                    resp_bytes += int(parts[3])
        except OSError:
            pass
        for r in results:
            if r["product"] == "code888":
                r["source_requests"] = len(calls)
                r["completion_calls"] = sum(
                    1 for _, pth in calls if "chat/completions" in pth)
                r["local_resp_bytes"] = resp_bytes

    if args.json:
        print(json.dumps({"prompt": PROMPT, "expect": EXPECT,
                          "timeout_s": args.timeout, "results": results},
                         ensure_ascii=False, indent=2))
        return 0

    if mode == "with-key":
        print("first-run baseline [with-key] — an invalid key is injected; the "
              "question is whether one command reaches the vendor's auth boundary.\n")
        good = "reached-vendor"
    elif mode == "local-sources":
        print("first-run baseline [local-sources] -- the machine already holds a "
              "credential (env key); the question is whether the first turn uses "
              "it. The key is deliberately invalid, so reaching the vendor's "
              "auth boundary (a 401/403) is the pass condition, not a reply.\n")
        good = "reached-vendor"
    elif mode == "same-input":
        print("first-run baseline [same-input] -- every product is pointed at the "
              "same local mock (%d) with the same injected key; the question is "
              "capability, not who was left unconfigured.\n" % MOCK_PORT)
        good = "success"
    elif mode == "autostart":
        print("first-run baseline [autostart] — \"ollama\" is on PATH but not "
              "running; the question is whether one command brings it up.\n")
        good = "success"
    elif mode == "local-model":
        if local_already_running:
            print("first-run baseline [local-model] -- a real ollama is already "
                  "listening on 127.0.0.1:%d; every product that can speak "
                  "chat/completions is pointed at it.\n" % OLLAMA_PORT)
            good = "success"
            ok = [r for r in results if r["status"] == good]
            print("%-10s %-26s %5s %8s  %s"
                  % ("product", "status", "steps", "secs", "note"))
            print("-" * 96)
            for r in results:
                note = "" if r["status"] == good else r.get("detail", "")[:52]
                if r["product"] in PROTOCOL_UNSUPPORTED:
                    note = "protocol-unsupported: " + PROTOCOL_UNSUPPORTED[r["product"]]
                print("%-10s %-26s %5d %8.1f  %s"
                      % (r["product"], r["status"], r["steps"], r["secs"], note))
            print("\n%d/%d products got a real reply from the running local "
                  "ollama (the rest cannot speak chat/completions)."
                  % (len(ok), len(results)))
            return 0
        print("first-run baseline [local-model] — an Ollama-shaped server is "
              "listening on 127.0.0.1:%d; no API key, no config.\n" % OLLAMA_PORT)
        good = "success"
    else:
        print("first-run baseline [zero-config] — prompt=%r expect=%r timeout=%ss\n"
              % (PROMPT, EXPECT, args.timeout))
        good = "success"
    print("%-10s %-26s %5s %8s %5s %-16s  %s"
          % ("product", "status", "steps", "secs", "act", "reason", "note"))
    print("-" * 122)
    for r in results:
        if r["status"] == good:
            note = ""
        elif r["status"].startswith("blocked:"):
            note = "(actionable: three runnable paths shown)"
        else:
            note = r.get("detail", "").replace("\n", " ")[:52]
        act = r.get("actionability")
        act_s = "-" if act is None else "%d/3" % act
        reason = r.get("reason", "-") if r["status"] not in (
            "success", "reached-vendor") else "-"
        print("%-10s %-26s %5d %8.1f %5s %-16s  %s"
              % (r["product"], r["status"], r["steps"], r["secs"], act_s,
                 reason, note))

    # R79：失败可操作性 —— 失败时有没有告诉用户下一步做什么
    scored = [r for r in results if r.get("actionability") is not None]
    if scored:
        best = max(r["actionability"] for r in scored)
        top = [r["product"] for r in scored if r["actionability"] == best]
        print("\nfailure actionability (0-3: names what is missing / gives a "
              "runnable command / explains why):")
        for r in sorted(scored, key=lambda x: -x["actionability"]):
            parts = r.get("actionability_parts") or {}
            flags = "".join("Y" if parts.get(k) else "-"
                            for k in ("names_missing", "gives_command", "explains_why"))
            print("  %-10s %d/3  [%s]" % (r["product"], r["actionability"], flags))
        if len(top) == 1:
            print("  best: %s (%d/3)" % (top[0], best))
        else:
            print("  best: tie at %d/3 between %s"
                  % (best, ", ".join(sorted(top))))

    stamp = time.strftime("%Y-%m-%dT%H:%M:%S%z")
    print("\nmeasured at %s (external state changes; re-measure before "
          "concluding anything)" % stamp)

    ok = [r for r in results if r["status"] == good]
    if mode == "with-key":
        print("\n%d/%d products used an injected key within one command."
              % (len(ok), len(results)))
    elif mode == "local-model":
        c8 = next((r for r in results if r["product"] == "code888"), None)
        if c8 and c8.get("source_requests") is not None:
            print("\ncode888 provenance: %d request(s) reached the local server, "
                  "%d of them the completion endpoint, %d response bytes served "
                  "locally."
                  % (c8["source_requests"], c8["completion_calls"],
                     c8["local_resp_bytes"]))
        print("\n%d/%d products produced a real reply from the local server."
              % (len(ok), len(results)))
    else:
        print("\n%d/%d products reached first output with zero configuration."
              % (len(ok), len(results)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
