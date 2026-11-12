#!/usr/bin/env python3
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
"""code888 TUI 真终端冒烟（S29/S30）。

用法: python3 scripts/smoke_tui.py [--home DIR]

全量 30 轮（轮次计数 = 各轮 PHASE 打印数；每轮自带门上限 _PHASE_WAIT_TIMEOUT
与退出预算 _EXIT_BUDGET_S，总时长随宿主负载浮动）：外层 timeout 不得低于
340s，120s 必在 round8.2 附近被杀（exit 124），属 harness 上限不足，非产品挂起。
退出预算（见 _EXIT_BUDGET_S）22s 只对真挂轮生效（正常轮毫秒级退出），
故外层 timeout 至少留 340s + 1×22s = 362s 余量。
实测量值（R836，2026-10-17 13:57）：全量 269s（44 核共享机 loadavg≈12；
含 8.4a/8.4b 两条 16s 长对话与全部 30 轮相位谓词同步）。

在 PTY 里启动 `code888 tui`（默认 fake provider，零网络），
验证端到端闭环：
  轮 1（对话）:
    1. 输入文本 → efRunRequest → bridge turn（fake 流式）→ 镜像 → 渲染
    2. 屏幕含用户输入回显与 fake-reply
    3. /quit → 干净退出（无 SIGKILL 兜底则失败）
  轮 2（会话恢复 /resume）:
    4. 同 HOME 重启 TUI → /resume → picker → Enter → 屏幕恢复历史 fake-reply
    5. /quit → 干净退出

已知坑（勿踩）：
- pty.fork 后必须 ioctl 设置 winsize（0x0 会渲染空屏）
- script(1) 不转发管道输入，别用它喂键
- 退出断言失败 ≠ 按键无效：先确认 winsize 与轮询时序
"""
from __future__ import annotations

import argparse
import fcntl
import os
import pty
import re
import shutil
import struct
import sys
import tempfile
import termios
import time



# --- throttle helper (stdlib only; no-arg default unchanged) ---
_THROTTLE_MAX_SEEDS = 64
_THROTTLE_MAX_EVENTS = 5000
_THROTTLE_MAX_CYCLES = 5
_THROTTLE_BUF_CAP = 8 * 1024 * 1024

def _throttle_add_args(ap):
    ap.add_argument("--only", default=None, help="subset selector (comma-separated; empty -> exit 2)")
    ap.add_argument("--quick", action="store_true", help="fast subset (round1 / scenario-A only)")
    ap.add_argument("--seeds", type=int, default=None, help="subset seed count (1..64)")
    ap.add_argument("--events", type=int, default=None, help="event cap (1..5000)")
    ap.add_argument("--cycles", type=int, default=None, help="repeat cycles (1..5)")

def _throttle_check(args):
    if args.only is not None and args.only.strip() == "":
        print("FAIL: --only empty (need non-empty selector)", flush=True)
        return 2
    for name, val, lo, hi in (("seeds", args.seeds, 1, _THROTTLE_MAX_SEEDS), ("events", args.events, 1, _THROTTLE_MAX_EVENTS), ("cycles", args.cycles, 1, _THROTTLE_MAX_CYCLES)):
        if val is not None and not (lo <= val <= hi):
            print("FAIL: --%s out of range %d..%d (got %r)" % (name, lo, hi, val), flush=True)
            return 2
    return 0

def _buf_append(buf, chunk):
    if len(buf) >= _THROTTLE_BUF_CAP:
        return buf, len(chunk)
    room = _THROTTLE_BUF_CAP - len(buf)
    if len(chunk) <= room:
        return buf + chunk, 0
    return buf + chunk[:room] + ("\n...[truncated %d bytes]...\n" % (len(chunk) - room)).encode(), len(chunk) - room

def _keep_evidence(prefix, data: bytes):
    import tempfile as _tf
    try:
        fd, path = _tf.mkstemp(prefix=prefix, suffix=".log")
        with open(fd, "wb") as f:
            f.write(data[-65536:])
        print("evidence kept at %s" % path, flush=True)
        return path
    except OSError as e:
        print("evidence write failed: %s" % e, flush=True)
        return ""

def render_screen(data: bytes) -> list:
    """迷你终端仿真：光标定位 + 清屏 + 文本 → 40x120 字符屏。"""
    d = data.decode("utf-8", errors="replace")
    scr = [[" "] * 120 for _ in range(40)]
    r = c = 0
    i = 0
    n = len(d)
    while i < n:
        ch = d[i]
        if ch == "\x1b":
            m = re.match(r"\x1b\[([0-9;?]*)([A-Za-z])", d[i:])
            if m:
                arg, fn = m.group(1), m.group(2)
                if fn == "H":
                    if ";" in arg:
                        a, b = arg.split(";")
                        r = int(a or "1") - 1
                        c = int(b or "1") - 1
                    else:
                        r = 0
                        c = 0
                elif fn == "J" and arg in ("2", "3"):
                    scr = [[" "] * 120 for _ in range(40)]
                i += len(m.group(0))
                continue
            i += 1
            continue
        if ch == "\n":
            r += 1
            c = 0
            i += 1
            continue
        if ch == "\r":
            c = 0
            i += 1
            continue
        if ch == "\x08":
            c = max(0, c - 1)
            i += 1
            continue
        if ord(ch) < 32:
            i += 1
            continue
        if 0 <= r < 40 and 0 <= c < 120:
            scr[r][c] = ch
        c += 1
        i += 1
    return ["".join(row).rstrip() for row in scr]


# --- 依赖相位同步（刀 25） ---------------------------------------------
# 补全面板在按键事件的下一拍才构建：'行'+Tab 同批注入时 Tab 看不见面板 →
# 什么也不采纳（2026-10-17 04:51 round6-zh 假红即外部编译风暴延迟一次
# 迭代/按键帧，把相邻相位并成一批连发）。带面板/菜单依赖的相位用 wait
# 谓词同步：写入前先等屏幕内容成立，慢机与高负载下不再有假红。
# 上限内仍不成立则照常写入——真故障由后续断言报红，不被这里掩盖。
_PHASE_WAIT_TIMEOUT = 10.0   # 自相位计划时刻起的最长等待（秒）

# --- 退出预算（刀 26）-----------------------------------------------------
# 恢复终端 → exit 之间是产品自己的收尾段；它自己的收敛预算比 harness 旧预算
# 长得多：
#   · bridge Destroy 的有界 join = 10s（kDestroyJoinTimeoutNs；超时记因后继续
#     等 worker 收束才释放 runtime，见 runtimeport Destroy 注释）
#   · 状态命令执行超时 = 10s（CODE888_STATUS_CMD_TIMEOUT_MS；退出时
#     TStatusCmdRunner.Destroy 等它在飞命令收尾）
# 两条腿先后发生即在最坏情况下把「还原序列已打印、进程仍在」拉长到 ~20s。
# 旧预算（idle_after + 2×2s 探针）短于产品自己的收敛窗口，会在产品收敛途中
# SIGKILL（2026-10-17 06:2x FULL 门 round8.1 假红即此形态：终屏输出以完整
# 还原序列结尾、进程在探针窗口后仍存活）；刀 10 记载的同类 flake（同轮零复现
# 45+30 轮）同属此预算口径。此预算只兜底慢收敛：子进程退出后 waitpid 立即
# 返回，快路径零额外开销；只有超预算才判红。
_EXIT_BUDGET_S = 22.0        # 恢复终端后等待 exit 的总预算（10s join + 10s 状态命令 + 余量）
_PROBE_WAIT_S = 2.0          # 单次探针（重发 /quit、再 Ctrl+C）各自的等待窗口


def _screen_text(data: bytes) -> str:
    return "\n".join(render_screen(data))


def _phase_wait_ok(wait, data: bytes) -> bool:
    """wait: 字符串（整屏包含）或 (整屏文本)->bool 谓词。"""
    if wait is None:
        return True
    txt = _screen_text(data)
    return bool(wait(txt)) if callable(wait) else (wait in txt)


def _boxed(text: str):
    """谓词：某行同时含框头 '╭' 与 text——消息框真上屏（刀 27）。

    为什么不判「纯文本在屏」：累计屏幕里 composer 的同名字节先于消息框出现
    （Enter 后 composer 清空与框上屏之间隔着运行时落账的一拍），纯文本判据
    会被 composer 提前满足、退化成旧截止期红（2026-10-17 10:12 round8.3 红
    即此形态：composer 里 'Xabc' 在、消息框迟到 2.0s 于 /quit 后）。框头
    '╭' 只有框渲染器会画、composer 行零 '╭'，故该判据等价「框已上屏」；
    超时上限内不成立则照常写入（见 _PHASE_WAIT_TIMEOUT 注释），真故障仍由
    后续断言报红，不被这里掩盖。
    """

    def _p(scr: str) -> bool:
        return any(("╭" in l) and (text in l) for l in scr.splitlines())

    return _p


def _composer_body(line: str):
    """composer 行正文（含 `❯`）；非 composer 行返回 None。

    R-B27 起工作台输入行带左边框（`│ ❯ ...`），旧谓词只认 lstrip 后直接
    `❯`；这里先剥一层边框/空格，窄档无框形态保持原语义。
    """
    s = line.lstrip()
    if s[:1] in ("│", "|"):
        s = s[1:].lstrip()
    if not s.startswith("❯"):
        return None
    return s


def _composer_has(text: str):
    """谓词：composer 首行（`│ ❯` 或 `❯`）含 text——粘贴/补全已落定。"""

    def _p(scr: str) -> bool:
        return any(
            (lambda b: b is not None and text in b)(_composer_body(l))
            for l in scr.splitlines()
        )

    return _p


def build_long_convo():
    """8.4a/8.4b 共用长对话相位表：6 条 6 行消息（1.5+6*1.2+5*1.5 = 16.2
    最后 Enter；composer 上行数上限 6，单条粘贴即满 → 42 行 >> 31 行视口，
    底视口时本帧对齐 mid-turn，Alt+↑ 才有看得见的位移）。

    模块级（非 main 内嵌）：probes/*.py 需要逐字复用同一张表做取证，
    内嵌会把「探针跑的相位」与「门跑的相位」分成两份实现。
    """
    def msg(kw):
        return kw + "\n" + "\n".join(
            "l%d" % i for i in range(2, 7)
        )  # 6 行 = composer 上限

    marks = ["one-marker", "two-marker", "three-marker",
             "four-marker", "five-marker", "six-marker"]
    ph = [(1.5, b"\x1b[200~" + msg(marks[0]).encode() + b"\x1b[201~")]
    t = 1.5
    for i in range(6):
        t += 1.2
        # 刀 27：粘贴先落 composer 才 Enter——相邻相位在高负载下并批
        # 连发会丢整条消息（后续导航断言假红），谓词把 Enter 钉在内容上
        ph.append((t, b"\n", _composer_has(marks[i])))
        if i < 5:
            t += 1.5
            ph.append(
                (t, b"\x1b[200~" + msg(marks[i + 1]).encode() +
                 b"\x1b[201~")
            )
    return ph


def round84a_phases():
    """8.4a：5 连按 Alt+↑ → 根 1 顶（one-marker 进视口、six-marker 掉出）。"""
    # S46：单按只走一根（行几何相关）——5 连按（间隔 settled）必达根 1
    return build_long_convo() + [
        (18.7, b"\x1b[1;3A", _tail_settled()),
        (19.5, b"\x1b[1;3A"),
        (20.3, b"\x1b[1;3A"),
        (21.1, b"\x1b[1;3A"),
        (21.9, b"\x1b[1;3A"),
        (23.8, b"/quit\n", "one-marker"),
    ]


def round84b_phases():
    """8.4b：同上 5 连按到根 1 顶后 Alt+↓ → 回根 2 顶。"""
    # Alt+↓ settled 间隔：与 8.4a 的 ↑ 链不同，本轮断言要求“5 次 ↑ 全
    # 部落定 + ↓ 生效”（全排空），而 8.4a 断言部分排空即满足。共享宿主
    # 高负载下（loadavg~18-30）单键帧排空约 1-2s：↓→quit 实测 1.8s 必红、
    # 2.5s/3.5s 双双绿（证据 v-58-gap-*.log），此处取 3.6s 留余量。
    return build_long_convo() + [
        (18.7, b"\x1b[1;3A", _tail_settled()),
        (19.5, b"\x1b[1;3A"),
        (20.3, b"\x1b[1;3A"),
        (21.1, b"\x1b[1;3A"),
        (21.9, b"\x1b[1;3A"),   # 到根 1 顶
        (22.7, b"\x1b[1;3B"),   # Alt+↓：回到根 2 顶
        (26.3, b"/quit\n", "two-marker"),
    ]


def _msg_line(text: str):
    """谓词：消息区出现该消息的裸内容行——行首即 text，其后是空白或行尾。

    排除两种同名字节来源：composer 首行带 '❯ ' 前缀、框头行以 '╭' 开头
    （startswith 均不命中）。行尾右侧余量可能是空格或滚动条残留字形
    （o/█/│），故只判行首前缀 + 后继空白。用于「Enter 后新消息已进对话区」
    的相位同步。
    """

    def _p(scr: str) -> bool:
        for l in scr.splitlines():
            s = l.lstrip()
            if s.startswith(text):
                rest = s[len(text):]
                if (rest == "") or (rest[0] in " \t"):
                    return True
        return False

    return _p


def _tail_settled():
    """谓词：尾窗就绪（8.4a/8.4b 根导航前置）——最近两条消息同屏可判。

    等价「对话已全部落账 + 视口停在文档尾」。判据取两行，均有 tmux 真终端
    取证的稳定形态（2026-10-17 round-836-realnav.log PRE-NAV 屏）：
      (1) 倒数第二条消息的框头 '╭─ ❯ five-marker…'（_boxed）；
      (2) 最新消息首行 'six-marker' 裸行（_msg_line）。
    为什么不是 _boxed("six-marker")：S46 边框只在 span 顶落在视口内且整窗
    放得下时发射顶行（viewport.pas Build：LSpanNeed <= LRowsLeft；注释
    「R1：放不下时舍顶保内容+底，见跟随尾」）——尾窗里最新 span 的整窗
    （内容 7 + 上下边框 2 = 9 行）总是放不下，其顶边框按设计不发，纯内容行
    入屏。用框头判最新消息在尾窗恒不可满足（10s 上限后相位全挤在末尾，
    2026-10-17 11:5x FULL 门 round8.4b 假红即此形态）。
    """

    def _p(scr: str) -> bool:
        return _boxed("five-marker")(scr) and _msg_line("six-marker")(scr)

    return _p


def _await_exit(pid: int, fd: int, data: bytes, budget: float):
    """等子进程退出（最多 budget 秒），期间持续排空 PTY。

    返回 (reaped_pid, status, data)；0 = 预算内未退出。
    排空是必须的：harness 不读时 PTY 输出缓冲（~64KB）写满会把产品卡在
    write 上——那是 harness 造出来的挂起，不是产品的挂起。
    """
    start = time.time()
    while True:
        try:
            p, st = os.waitpid(pid, os.WNOHANG)
        except ChildProcessError:
            return -1, 0, data      # 已被回收（照旧口径视为已退出）
        if p != 0:
            return p, st, data
        if time.time() - start >= budget:
            return 0, 0, data
        r = []
        try:
            import select as _sel

            r, _, _ = _sel.select([fd], [], [], 0.05)
        except (OSError, ValueError):
            time.sleep(0.05)
        if r:
            try:
                d = os.read(fd, 65536)
            except OSError:
                d = b""
            if d:
                data, _tr = _buf_append(data, d)
            else:
                time.sleep(0.05)    # EOF：从端已关（子进程退出或关 fd），继续等 waitpid


def run_tui(
    home: str,
    phases: list[tuple],
    idle_after: float = 3.0,
    expect_exit: bool = True,
) -> bytes:
    """启动 TUI，按时间表注入按键（秒 → 字节流），等退出；返回全部 PTY 输出。

    phases: 每项 (自启动起秒数, 写入字节[, wait])；最后一项写完后最多等
    idle_after。wait 为字符串（整屏包含）或 (整屏文本)->bool 谓词：写入前
    先等它成立（上限 _PHASE_WAIT_TIMEOUT 秒）——面板/菜单类相位必须用它
    同步（Tab 采纳、菜单选择），防止慢机/高负载下按键并批先于面板就绪。
    phase 偏移须严格递增（绝对秒数）——非递增会被同批连发（历史踩坑：8.4
    错写成相对间隔，enter/alt-up/quit 在 t=6 一起灌入形成竞态）。
    """
    for i in range(len(phases) - 1):
        if phases[i][0] >= phases[i + 1][0]:
            raise SystemExit(
                f"FAIL: phases must be strictly increasing, got "
                f"{phases[i][0]} >= {phases[i + 1][0]}"
            )
    env = dict(os.environ)
    env["TERM"] = "xterm-256color"
    env.pop("ANTHROPIC_API_KEY", None)
    env.pop("OPENAI_API_KEY", None)
    env["HOME"] = home

    pid, fd = pty.fork()
    if pid == 0:
        os.execvpe("build/bin/code888", ["code888", "tui"], env)
    # winsize 必设：0x0 会让 TUI 渲染空屏（S29 实测）
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))

    data = b""
    start = time.time()
    written = 0
    while written < len(phases) or time.time() - start < phases[-1][0] + idle_after:
        now = time.time() - start
        if written < len(phases):
            t_i, bytes_i = phases[written][0], phases[written][1]
            wait_i = phases[written][2] if len(phases[written]) > 2 else None
            # 一次迭代只写一个相位：慢机上一次延迟迭代曾把相邻相位并批连发
            if now >= t_i and (
                wait_i is None
                or now >= t_i + _PHASE_WAIT_TIMEOUT
                or _phase_wait_ok(wait_i, data)
            ):
                os.write(fd, bytes_i)
                written += 1
        try:
            import select

            r, _, _ = select.select([fd], [], [], 0.1)
            if r:
                d = os.read(fd, 65536)
                if not d:
                    break
                data, _tr = _buf_append(data, d)
        except OSError:
            break

    try:
        p, st = os.waitpid(pid, os.WNOHANG)
    except ChildProcessError:
        p, st = -1, 0
    if p == 0 and expect_exit:
        # 刀 26: 先让产品跑完自己的收敛窗口（见 _EXIT_BUDGET_S 注释），期间
        #   排空 PTY——退出即返回，毫秒级收尾的正常轮零额外开销。
        p, st, data = _await_exit(pid, fd, data, _EXIT_BUDGET_S)
    if p == 0:
        # 刀 10: quit 探针——黑盒 FAIL 无证据,先重发 /quit(容忍偶发输入
        #   吞帧/慢收尾),再 Ctrl+C;仍无退出 → dump 末屏 + 输出尾再 kill。
        #   实测 /quit→退出延迟 2.7-16ms(p50 4.8ms),探针分支正常轮零开销。
        if expect_exit:
            for probe in (b"/quit\n", b"\x03"):
                try:
                    os.write(fd, probe)
                except OSError:
                    pass
                # 探针窗口同样排空（同上：不排空会自造写阻塞）
                p, st, data = _await_exit(pid, fd, data, _PROBE_WAIT_S)
                if p != 0:
                    break
        if p == 0:
            os.kill(pid, 9)
            if expect_exit:
                raise SystemExit(
                    "FAIL: tui did not exit on /quit "
                    "(quit/ctrl-c probes failed; waited %.1fs exit "
                    "budget + %g s probes)\n"
                    "--- last screen ---\n" %
                    (_EXIT_BUDGET_S, _PROBE_WAIT_S) +
                    "\n".join(render_screen(data)[-15:]) + "\n"
                    "--- output tail ---\n" +
                    data[-1500:].decode("utf-8", "replace")
                )
    # S39+：子进程提前非零退出 = 崩溃（此前 EOF 静默返回，崩溃轮次
    #   可能靠内容断言侥幸放行——8.5 路径补全崩溃即属此类）
    if p != 0 and expect_exit and os.waitstatus_to_exitcode(st) != 0:
        raise SystemExit(
            "FAIL: tui crashed (exit=" +
            str(os.waitstatus_to_exitcode(st)) + ")"
        )
    try:
        os.close(fd)   # 刀 10: 每轮 pty master fd 关闭——长跑不得累计泄漏
    except OSError:
        pass
    return data


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--home", default=None, help="HOME 目录（会话落盘点）")
    ap.add_argument("--reply", default="fake-reply", help="期望的 fake 回显文本")
    _throttle_add_args(ap)
    args = ap.parse_args(argv)
    _rc = _throttle_check(args)
    if _rc:
        return 2
    if not os.path.exists("build/bin/code888"):
        print("FAIL: build/bin/code888 missing (run make code888)")
        return 2
    _lockf = None
    try:
        import fcntl as _fc
        _lockf = open("build/.smoke.lock", "w")
        _fc.flock(_lockf, _fc.LOCK_EX)
    except OSError as e:
        print("FAIL: cannot hold build/.smoke.lock (%s)" % e)
        try:
            if _lockf is not None:
                _lockf.close()
        except OSError:
            pass
        return 2
    temp_home = None
    home = args.home
    if not home:
        temp_home = tempfile.mkdtemp(prefix="code888-smoke-")
        home = temp_home
    _only = set((args.only.split(",") if args.only else []))
    _quick = bool(args.quick)
    _failed = False
    try:
        if args.only is not None and "round1" not in _only:
            print("FAIL: --only must include round1 (round1 is mandatory)", flush=True)
            return 2
        print("PHASE round1", flush=True)
        # 轮 1：对话闭环（起屏 → 输入 → 等回显 → /quit）。
        # 审计 2026-11-11：原实现只有固定秒、无 wait 谓词，共享机并发下
        # 2.5s 内未起屏时 "hi from smoke" 打在启动前 → 集成回显全丢，
        # 发布门 smoke-tui round1 假红（隔离 3× 全绿实证）。复用 run_tui
        # 既有 wait 机制（与 round8.x 同源）：输入前等 "[Idle]" 起屏，
        # /quit 前等框头回显——零放宽断言、零产品改动。
        d1 = run_tui(
            home,
            [
                (2.5, b"hi from smoke\n", "[Idle]"),
                (9.0, b"/quit\n", _boxed("hi from smoke")),
            ],
        )
        s1 = "\n".join(render_screen(d1))
        f1 = []
        if args.reply not in s1:
            f1.append(f"missing reply text: {args.reply!r}")
        if "hi from smoke" not in s1:
            f1.append("missing user echo: 'hi from smoke'")
        if "[Idle]" not in s1:
            f1.append("missing Idle status")
        if f1:
            raise SystemExit("FAIL(round1): " + "; ".join(f1) + "\n--- screen ---\n" + s1)

        if _quick:
            print("SMOKE OK: quick subset round1 only (clean exit)")
            return 0
        if _only and _only == {"round1"}:
            print("SMOKE OK: subset round1 only (clean exit)")
            return 0
        print("PHASE round2", flush=True)
        # 轮 2：重启 → /resume → picker → ↓（单段 ESC 序列，同真实 xterm）
        # 选第 1 条（round1 带历史的会话）→ Enter 恢复 → /quit
        d2 = run_tui(
            home,
            [
                (2.5, b"/resume\n"),
                (3.7, b"\x1b[B"),
                (4.5, b"\n"),
                (5.5, b"/quit\n", _boxed("hi from smoke")),
            ],
        )
        s2 = "\n".join(render_screen(d2))
        if (args.reply not in s2) or ("hi from smoke" not in s2):
            raise SystemExit(
                "FAIL(round2): history not rendered after /resume\n--- screen ---\n" + s2
            )

        print("PHASE round3", flush=True)
        # 轮 3：输入框自动补全（S33）——'./scr' 路径候选 → Tab 补全目录
        # 'scripts/' → 输入 'smo'（触发下一层目录列举）→ Tab 补全文件 →
        # Enter 提交回显（scrollback 出现完整路径）
        # 两处 Tab 都带候选谓词：面板未渲染前不注入（刀 25 同步）
        d3 = run_tui(
            home,
            [
                (2.5, b"./scr"),
                (2.9, b"\t", "scripts"),
                (3.3, b"smo"),
                (3.6, b"\t", "smoke_tui.py"),
                (4.2, b"\n"),
                (6.5, b"/quit\n", _boxed("./scripts/smoke_tui.py")),
            ],
        )
        s3 = "\n".join(render_screen(d3))
        if "./scripts/smoke_tui.py" not in s3:
            raise SystemExit(
                "FAIL(round3): path autocomplete failed\n--- screen ---\n" + s3
            )
        # 刀 21：渲染的补全路径应被 OSC 8 包裹（file:// 超链接字节）
        if b"\x1b]8;;file://" not in d3:
            raise SystemExit(
                "FAIL(round3): OSC 8 file link not emitted for autocompleted path"
            )

        print("PHASE round4", flush=True)
        # 轮 4：提示词优化 /optimize（S33b）——输入劣质提示词 → /optimize →
        # fake provider 回填固定文本（fake-reply）→ composer 输入框被替换
        # 轮 4：'/optimize 帮我…' 提交后不 /quit——保留回填帧做断言
        d4 = run_tui(
            home,
            [(2.5, "/optimize 帮我写个排序更好点\n".encode())],
            idle_after=4.0,
            expect_exit=False,
        )
        s4 = "\n".join(render_screen(d4))
        composer_lines = [
            b
            for l in render_screen(d4)
            if (b := _composer_body(l)) is not None
        ]
        backfilled = any(args.reply in l for l in composer_lines)
        if args.reply not in s4 and not backfilled:
            raise SystemExit(
                "FAIL(round4): optimize backfill failed\n--- screen ---\n" + s4
            )
        print("PHASE round4b", flush=True)
        # 轮 4b：一步 Undo（core ReplaceContent 单快照）——回填后 Ctrl+Z
        # composer 恢复回填前状态（slash 命令提交后 editor 本为空）
        d4b = run_tui(
            home,
            [
                (2.5, "/optimize 帮我写个排序更好点\n".encode()),
                (5.0, b"\x1a"),
            ],
            idle_after=3.0,
            expect_exit=False,
        )
        composer4b = [
            b.lstrip("❯").strip()
            for l in render_screen(d4b)
            if (b := _composer_body(l)) is not None
        ]
        last4b = composer4b[-1] if composer4b else ""
        if args.reply in last4b:
            raise SystemExit(
                "FAIL(round4b): one-step undo did not revert backfill\ncomposer="
                + repr(last4b)
                + "\n--- screen ---\n"
                + "\n".join(render_screen(d4b))
            )

        print("PHASE round5-pre", flush=True)
        # 轮 5：SS3 方向键（模拟应用模式终端，core ParseSS3 补 A-D 后可用）
        # 独立 home：2 条非空会话 → picker 列表 [空, second, hi]——默认选中
        # second（S31 跳过空会话）→ **ESC O B（SS3 下箭头，分块到达）** →
        # Enter → 命中 hi；SS3 丢失则停在默认 second → 红
        temp_home5 = tempfile.mkdtemp(prefix="code888-smoke5-")
        run_tui(temp_home5, [(2.5, b"hi from smoke\n"), (9.0, b"/quit\n")])
        run_tui(temp_home5, [(2.5, b"second round msg\n"), (7.0, b"/quit\n")])
        print("PHASE round5", flush=True)
        d5 = run_tui(
            temp_home5,
            [
                (2.5, b"/resume\n"),
                # 分块注入：ESC 先到，80ms 后才到余段——真实 PTY 会分块；
                # core 的 ESC 等待窗口若 <80ms 会误判「裸 ESC」并丢余段
                (3.7, b"\x1b"),
                (3.780, b"OB"),
                (4.5, b"\n"),
                (5.5, b"/quit\n", _boxed("hi from smoke")),
                (6.5, b"\n"),
            ],
        )
        s5 = "\n".join(render_screen(d5))
        # 默认选中第一个非空会话（S31：second round msg）——SS3 下箭头
        # 生效则移到第二条（hi from smoke）；SS3 丢失则停在默认 → 红
        if ("hi from smoke" not in s5) or ("second round msg" in s5):
            raise SystemExit(
                "FAIL(round5): SS3 arrow (ESC O B) did not move picker "
                "selection\n--- screen ---\n" + s5
            )
        # 轮 6：S34 提示词补全真实链路（多国语言）——输入意图词 → 补全面板
        # csPrompt 候选 → Tab 采纳（ReplaceContent 整体替换）→ Enter 发送 →
        # 用户消息回显完整任务提示 + fake-reply（独立 home 防会话列表干扰）
        # zh: 「行」1 字意图（refactor）；en: 'ex' 2 字符阈值（explain）；
        # ja: 「説明して」含假名 → 判 ja（explain）
        temp_home6 = tempfile.mkdtemp(prefix="code888-smoke6-")
        cases = [
            ("zh", "行", "重构这段代码"),
            ("en", "ex", "Explain what this code does"),
            ("ja", "説明して", "このコードを説明して"),
        ]
        # composer 就绪判据用共享 _composer_has（刀 27 抽公共；语义同旧内联）

        for lang, kw, expect in cases:
            print("PHASE round6-" + lang, flush=True)
            d6 = run_tui(
                temp_home6,
                [
                    (2.5, kw.encode()),
                    (3.0, b"\t", expect),                 # 面板出现候选后才采纳
                    (4.0, b"\n", _composer_has(expect)),  # composer 整体替换后才发送
                    (7.0, b"/quit\n", _boxed(expect)),    # 消息框上屏后才退出
                ],
            )
            s6 = "\n".join(render_screen(d6))
            if (expect not in s6) or (args.reply not in s6):
                raise SystemExit(
                    "FAIL(round6-" + lang + "): prompt completion did not "
                    "accept via Tab\n--- screen ---\n" + s6
                )
        # 轮 7.5：/help 打开命令菜单（S36b）——slash 执行后进入菜单态
        #         （保留 '/' + 菜单渲染全命令表）
        temp_home75 = tempfile.mkdtemp(prefix="code888-smoke75-")
        print("PHASE round7.5", flush=True)
        d75 = run_tui(
            temp_home75,
            [
                (2.5, b"/help\n"),
                (5.5, b"/quit\n"),
            ],
        )
        s75 = "\n".join(render_screen(d75))
        if ("↑↓ 选择" not in s75) or ("/quit" not in s75):
            raise SystemExit(
                "FAIL(round7.5): /help did not open command menu\n"
                "--- screen ---\n" + s75
            )
        # 轮 7.8：slash 菜单 ↑↓ 选择 + Enter 执行选中（S38）——键入 '/'
        #         → 菜单 → ↓↓ 选中 /continue → Enter 执行（新会话静默）
        #         → 菜单关闭 → /quit 退出（run_tui 干净退出 = 链路通；
        #         若 Enter 未执行选中，菜单残留 → '//quit' 无法解析 → 不退出）
        temp_home78 = tempfile.mkdtemp(prefix="code888-smoke78-")
        print("PHASE round7.8", flush=True)
        d78 = run_tui(
            temp_home78,
            [
                (2.5, b"/"),          # 打开 slash 菜单
                (3.1, b"\x1b[B"),    # ↓ 选中 /new
                (3.7, b"\x1b[B"),    # ↓ 再选（/continue 是第 3 项）
                (4.3, b"\n"),        # Enter 执行选中（菜单关）
                (7.3, b"/quit\n"),
            ],
        )
        s78 = "\n".join(render_screen(d78))
        if ("↑↓ 选择" in s78) and ("/quit" not in s78):
            raise SystemExit(
                "FAIL(round7.8): slash menu arrow+enter did not work\n"
                "--- screen ---\n" + s78
            )
        # 轮 7：/new 新建会话（S36）——消息后 /new → 换绑空会话：
        # 新会话视图不含旧消息（与轮 2 恢复历史语义对照）+ 干净退出
        temp_home7 = tempfile.mkdtemp(prefix="code888-smoke7-")
        print("PHASE round7", flush=True)
        d7 = run_tui(
            temp_home7,
            [
                (2.5, b"new session marker\n"),
                (5.5, b"/new\n"),
                (7.0, b"/quit\n"),
            ],
        )
        s7 = "\n".join(render_screen(d7))
        if ("new session marker" in s7) or (args.reply in s7):
            raise SystemExit(
                "FAIL(round7): /new did not switch to empty session\n"
                "--- screen ---\n" + s7
            )
        # 轮 8.0：Backspace(0x7f) 删字符 + Ctrl+Backspace(^H 0x08) 删词——
        # 键入 'hello world' →  删 'd' →  删词 'worl' → 剩 'hello '
        temp_home80 = tempfile.mkdtemp(prefix="code888-smoke80-")
        print("PHASE round8.0", flush=True)
        d80 = run_tui(
            temp_home80,
            [
                (1.5, b"hello world"),
                (2.3, b"\x7f"),          # Backspace 删 'd'
                (3.1, b"\x08"),          # ^H = Ctrl+Backspace 删词 'worl'
                (4.6, b"\n"),            # 发送后消息区渲染最终文本
                (7.6, b"/quit\n", _boxed("hello")),
            ],
        )
        s80 = "\n".join(render_screen(d80))
        # 画面渲染行 rstrip 会剥尾随空格：消息文本 'hello ' 显示为 'hello'；
        # 断言关键是否定的——'world' 不在（0x7f 删 d、0x08 删 worl 生效）
        if ("hello" not in s80) or ("worl" in s80) or ("world" in s80):
            raise SystemExit(
                "FAIL(round8.0): backspace/ctrl-backspace did not work\n"
                "--- screen ---\n" + s80
            )
        # 轮 7.9：终端 bracketed paste 整包 → composer 粘贴（core evPaste）
        # 200~ 起 / 201~ 止；提交后消息区含粘贴文本 + /quit 干净退出。
        # 历史坑（S39+ 实抓）：直接「粘贴后 /quit」——'/' 会接在末尾行形成
        # "print(i)/quit" 路径 token → 列不存在的目录 → ENotFoundError 崩
        # 或被当普通消息提交、永不退出（旧 run_tui 无崩溃检测还静默吞掉）。
        # 修正：先 Enter 提交粘贴内容（进消息区），再在空 composer 上 /quit。
        # 余量（2026-10-01 实抓）：Enter→/quit 间隔 2.0s 在共享高负载机
        # （loadavg 18-30，单键帧排空约 1-2s，见 8.4b/8.6b 注释）下偶发
        # composer 未落定 → /quit 被当聊天提交吞掉 → 终屏断言 flaky 红；
        # 与产品语义无关（孤立复现粘贴链全绿 + 终屏含文本 + exit 0）。
        # 取 8.4b/8.6b 同口径 3.5s 余量（Enter 后 2.5s→/quit 6.0s）。
        temp_home79 = tempfile.mkdtemp(prefix="code888-smoke79-")
        print("PHASE round7.9", flush=True)
        paste_payload = "for i in range(3):\n    print(i)"
        d79 = run_tui(
            temp_home79,
            [
                (1.5, b"\x1b[200~" + paste_payload.encode() + b"\x1b[201~"),
                (2.5, b"\n"),            # 提交粘贴内容 → 消息区
                (6.0, b"/quit\n", _boxed("for i in range(3):")),
            ],
        )
        s79 = "\n".join(render_screen(d79))
        if ("print(i)" not in s79) or ("range(3)" not in s79):
            raise SystemExit(
                "FAIL(round7.9): bracketed paste did not land in composer\n"
                "--- screen ---\n" + s79
            )
        # 轮 8.1：Home/End 编辑态行首/尾（S38+3 真实字节；上轮承诺缺轮补齐）——
        # 'hello' → \x1b[H 行首 → 'X' → \x1b[F 行尾 → '!' → 发送 'Xhello!'
        temp_home81 = tempfile.mkdtemp(prefix="code888-smoke81-")
        print("PHASE round8.1", flush=True)
        d81 = run_tui(
            temp_home81,
            [
                (1.5, b"hello"),
                (2.3, b"\x1b[HX"),
                (3.1, b"\x1b[F!"),
                (4.3, b"\n"),
                (7.3, b"/quit\n", _boxed("Xhello!")),
            ],
        )
        s81 = "\n".join(render_screen(d81))
        if "Xhello!" not in s81:
            raise SystemExit(
                "FAIL(round8.1): Home/End line start/end did not work\n"
                "--- screen ---\n" + s81
            )
        # 轮 8.2：Ctrl+Delete 前向删词（\x1b[3;5~）——'hello world' → Home
        # → Ctrl+Delete 删 'hello' → 发送 → 消息区 ' world'（'hello' 消失）
        temp_home82 = tempfile.mkdtemp(prefix="code888-smoke82-")
        print("PHASE round8.2", flush=True)
        d82 = run_tui(
            temp_home82,
            [
                (1.5, b"hello world"),
                (2.3, b"\x1b[H"),
                (3.1, b"\x1b[3;5~"),
                (4.3, b"\n"),
                (7.3, b"/quit\n", _boxed("world")),
            ],
        )
        s82 = "\n".join(render_screen(d82))
        if ("hello" in s82) or ("world" not in s82):
            raise SystemExit(
                "FAIL(round8.2): ctrl+delete word-forward did not work\n"
                "--- screen ---\n" + s82
            )
        # 轮 8.3：Ctrl+← 词移动（\x1b[1;5D）——'abc def' → Ctrl+←（光标到
        # 'def' 前）→ '!' → Ctrl+←（到 'abc' 前）→ 'X' → End → '?' →
        # 发送 → 消息区 'Xabc !def?'（Xabc 断言证明两次词移动 + 行尾）
        temp_home83 = tempfile.mkdtemp(prefix="code888-smoke83-")
        print("PHASE round8.3", flush=True)
        d83 = run_tui(
            temp_home83,
            [
                (1.5, b"abc def"),
                (2.3, b"\x1b[1;5D!"),
                (3.1, b"\x1b[1;5DX"),
                (3.9, b"\x1b[F?"),
                (5.1, b"\n"),
                (8.1, b"/quit\n", _boxed("Xabc")),
            ],
        )
        s83 = "\n".join(render_screen(d83))
        if "Xabc" not in s83:
            raise SystemExit(
                "FAIL(round8.3): ctrl+left word move did not work\n"
                "--- screen ---\n" + s83
            )
        # 轮 8.4：S39 Alt+↑/↓ 根级导航（真缺口验证：composer 上行数上限 6，
        # 单条粘贴即满——6 条 6 行消息 → 42 行 >> 31 行视口，底视口时本帧
        # 对齐 mid-turn，Alt+↑ 才有看得见的位移）：
        # A 跑：Alt+↑ → 跳到根 1 顶（one-marker 进视口、six-marker 掉出）；
        # B 跑：Alt+↑ 后 Alt+↓ → 回到根 2 顶（two/six-marker 可见、
        # one-marker 不可见——双向独立断言）。相位表见 round84a/round84b_phases
        # （模块级：probes 逐字复用同一张表取证，不再内嵌复制）。
        temp_home84a = tempfile.mkdtemp(prefix="code888-smoke84a-")
        print("PHASE round8.4a", flush=True)
        d84a = run_tui(temp_home84a, round84a_phases())
        s84a = "\n".join(render_screen(d84a))
        if ("one-marker" not in s84a) or ("six-marker" in s84a):
            raise SystemExit(
                "FAIL(round8.4a): alt+up root nav did not jump to first root\n"
                "--- screen ---\n" + s84a
            )
        temp_home84b = tempfile.mkdtemp(prefix="code888-smoke84b-")
        print("PHASE round8.4b", flush=True)
        d84b = run_tui(temp_home84b, round84b_phases())
        s84b = "\n".join(render_screen(d84b))
        if (("two-marker" not in s84b) or
                ("one-marker" in s84b)):
            raise SystemExit(
                "FAIL(round8.4b): alt+down root nav did not return to "
                "second root\n--- screen ---\n" + s84b
            )
        # 轮 8.5：路径补全 fail-soft（S39+）——composer 文本后按 '/' 形成
        # "c/" 路径 token → 列不存在的 c/ 目录 → 桥容错返回空候选，TUI 不得崩
        # （此前 ENotFoundError 从补全路径穿透主循环，真机打字即崩：
        #   'c' + '/' → opendir c/ 未捕获异常——run_tui 崩溃检测+内容双断言）
        temp_home85 = tempfile.mkdtemp(prefix="code888-smoke85-")
        print("PHASE round8.5", flush=True)
        d85 = run_tui(
            temp_home85,
            [
                (1.5, b"c"),           # 单字符，无补全
                (2.0, b"/"),           # "c/" → 路径 token → 列 c/（不存在）
                (2.5, b"\x7f\x7f"),    # 清空 composer
                (3.0, b"/quit\n"),
            ],
        )
        s85 = "\n".join(render_screen(d85))
        if ("ENotFoundError" in s85) or ("unhandled exception" in s85):
            raise SystemExit(
                "FAIL(round8.5): path completion crashed the TUI\n"
                "--- screen ---\n" + s85
            )
        # 轮 8.6a：多行 composer ↑↓ 编辑器光标优先（S40）——粘贴 3 行 → 普通
        # ↑（此前被快速路径吞成 taScrollBy）→ 落第 2 行 → 键入 X → Enter
        # 发送。若 ↑ 仍被吞成滚动，X 会落在第 3 行（m40lineCX）→ 判负断言。
        temp_home86a = tempfile.mkdtemp(prefix="code888-smoke86a-")
        print("PHASE round8.6a", flush=True)
        d86a = run_tui(
            temp_home86a,
            [
                (1.5, b"\x1b[200~m40lineA\nm40lineB\nm40lineC\x1b[201~"),
                (2.5, b"\x1b[A"),        # 普通 ↑：编辑器光标 → 第 2 行
                (3.0, b"X"),             # 字符落第 2 行
                (4.0, b"\n"),            # 发送多行消息
                (7.0, b"/quit\n", _boxed("m40lineA")),
            ],
        )
        s86a = "\n".join(render_screen(d86a))
        if ("m40lineBX" not in s86a) or ("m40lineCX" in s86a):
            raise SystemExit(
                "FAIL(round8.6a): plain up did not move editor caret to line 2\n"
                "--- screen ---\n" + s86a
            )
        # 轮 8.6b：空 composer 普通 ↑ 仍回落消息滚动（S38 语义在快速路径
        # 让位后不回归）——6 条消息后 ↑×20 → 视口上行 → 最早消息可见。
        # 分两批 settled（单 burst 大流在高负载下落地不全：20/30/40 同 burst
        # 均停在 two-marker，2×15/2×10 settled 批稳定到顶；证据 v-58-*86b*.log。
        # 总数仍 20，测的语义不变；quit 留 4s 落定余量）。
        temp_home86b = tempfile.mkdtemp(prefix="code888-smoke86b-")
        print("PHASE round8.6b", flush=True)
        d86b = run_tui(
            temp_home86b,
            build_long_convo() + [
                (18.0, b"\x1b[A" * 10, _tail_settled()),  # 空 composer 滚动上行（批 1）
                (22.0, b"\x1b[A" * 10),  # 空 composer 滚动上行（批 2）
                (26.0, b"/quit\n", "one-marker"),
            ],
        )
        s86b = "\n".join(render_screen(d86b))
        if "one-marker" not in s86b:
            raise SystemExit(
                "FAIL(round8.6b): empty-composer up no longer scrolls back\n"
                "--- screen ---\n" + s86b
            )
        # 轮 8.7a：折叠持久化（S41）——SGR 鼠标点击根块（core input 解析
        # CSI < b;x;y M/m）开模态 → ↓↓↓ 选「fold」→ Enter → Esc 关模态 →
        # 折叠摘要「❯」出现 → /quit 落盘 ui.json。树级折叠无键盘快捷键
        # （TREE.md §3.2 鼠标入口），故本轮引入 SGR 鼠标注入基建。
        temp_home87 = tempfile.mkdtemp(prefix="code888-smoke87-")
        print("PHASE round8.7a", flush=True)
        d87a = run_tui(
            temp_home87,
            [
                (1.5, b"persist-this\n"),            # 一轮对话（根块在 row 0）
                (3.0, b"\x1b[<0;6;1M\x1b[<0;6;1m", _boxed("persist-this")),  # SGR 左键单击根块 → 模态
                (3.8, b"\x1b[B\x1b[B\x1b[B"),        # ↓↓↓ → 选中「fold」
                (4.3, b"\n"),                        # Enter 执行折叠
                (4.8, b"\x1b"),                      # Esc 关模态
                (6.0, b"/quit\n"),
            ],
        )
        s87a = "\n".join(render_screen(d87a))
        if ("❯" not in s87a) or ("persist-this" not in s87a):
            raise SystemExit(
                "FAIL(round8.7a): tree fold via SGR mouse did not fold\n"
                "--- screen ---\n" + s87a
            )
        # 轮 8.7b：同 HOME 重启 → /resume → 折叠摘要「❯」无需任何鼠标即还原
        # （ui.json 随 /quit 落盘 → 绑定时 LoadUiFoldCache → RestoreFoldIds）
        print("PHASE round8.7b", flush=True)
        d87b = run_tui(
            temp_home87,
            [
                (2.5, b"/resume\n"),
                (3.7, b"\x1b[B"),
                (4.5, b"\n"),
                (6.0, b"/quit\n"),
            ],
        )
        s87b = "\n".join(render_screen(d87b))
        if ("❯" not in s87b) or ("persist-this" not in s87b):
            raise SystemExit(
                "FAIL(round8.7b): folded state not restored after /resume\n"
                "--- screen ---\n" + s87b
            )
        # 轮 8.8：子树搜索（S43）——SGR 点击根块开模态 → ↓↓ 选「search」
        # (索引 2) → Enter 进搜索子模态 → 零命中 Enter no-op / 空查询
        # Backspace no-op / 查询跳转：视口落命中根块、fake 回复在屏、
        # 搜索覆盖层不残留。树级搜索仅模态入口（TREE.md §3.2）。
        temp_home88 = tempfile.mkdtemp(prefix="code888-smoke88-")
        print("PHASE round8.8", flush=True)
        d88 = run_tui(
            temp_home88,
            [
                # 对话→模态间隔 1.5s→4.0s：turn 收尾（fake 流式 + SetMirror）
                # 落定后再点根块；此前 3.0s 在高负载下落点早于 turn 收尾，
                # 模态开在旧树上即空屏（wait=3.0/6.0 双绿，证据 v-58-88timed）。
                (1.5, b"find-me\n"),                    # 一轮对话（根块 row 0）
                (5.5, b"\x1b[<0;6;1M\x1b[<0;6;1m", _boxed("find-me")),  # SGR 左键单击根块 → 模态
                (6.3, b"\x1b[B\x1b[B"),                 # ↓↓ → 选中「search」
                (6.8, b"\n"),                           # Enter 进搜索子模态
                (7.3, b"zz"),                           # 零命中查询
                (7.8, b"\n"),                           # 零命中 Enter no-op
                (8.3, b"\x7f\x7f"),                     # Backspace 清查询
                (8.8, b"\x7f"),                         # 空查询 Backspace no-op
                (9.3, b"find-me"),                      # 唯一命中根块的查询
                (9.8, b"\n"),                           # Enter 跳转（先关模态）
                (10.5, b"/quit\n",
                 lambda scr: ("fake-reply" in scr) and (" search " not in scr)),
            ],
        )
        s88 = "\n".join(render_screen(d88))
        if (("find-me" not in s88) or ("fake-reply" not in s88)
                or (" search " in s88)):
            raise SystemExit(
                "FAIL(round8.8): subtree search jump did not land\n"
                "--- screen ---\n" + s88
            )
        # 轮 8.9：D36 slash 菜单 Esc 关菜单保输入——'/' 开菜单 → Esc →
        # 'quit\n' 拼成 '/quit' 直接退出。旧「清空」语义（或菜单根本没开
        # 导致 Esc 走 composer 清空）下 'quit' 会当聊天提交 → 回显出现即红。
        temp_home89 = tempfile.mkdtemp(prefix="code888-smoke89-")
        print("PHASE round8.9", flush=True)
        d89 = run_tui(
            temp_home89,
            [
                (1.5, b"/"),
                (3.0, b"\x1b"),
                (4.0, b"quit\n"),
            ],
        )
        s89 = "\n".join(render_screen(d89))
        if args.reply in s89:
            raise SystemExit(
                "FAIL(round8.9): slash esc did not keep '/' "
                "(quit sent as chat)\n--- screen ---\n" + s89
            )
        # 轮 8.10：干净 idle 下裸 Esc = no-op——TUI 存活且后续输入正常
        # （回显出现证明既没杀任务也没打坏 composer）。
        temp_home810 = tempfile.mkdtemp(prefix="code888-smoke810-")
        print("PHASE round8.10", flush=True)
        d810 = run_tui(
            temp_home810,
            [
                (1.5, b"\x1b"),
                (2.5, b"hi after esc\n"),
                (8.0, b"/quit\n", _boxed("hi after esc")),
            ],
        )
        s810 = "\n".join(render_screen(d810))
        if (args.reply not in s810) or ("hi after esc" not in s810):
            raise SystemExit(
                "FAIL(round8.10): idle esc broke the session\n"
                "--- screen ---\n" + s810
            )
        # 轮 8.11：/review 开复核 overlay（真仓真 diff）→ Esc 中止 →
        # 标题出现证明打开；干净退出证明 Esc 关了 overlay（键路被吞则
        # /quit 到不了 dispatch，探针失败会被 SIGKILL 判红）。
        # 注：review 框底锚会把标题画到 scrollback 上缘之外（真 diff 8 行
        # hunk 时 Y=22/40 的 0 基行 25 被 mini-renderer 的 120 列宽截断
        # 缩行）；标题判据放宽为三取一（标题 / (no changes)+not-a-git 提示
        # / diff 行），只判“overlay 打开”，关闭语义由干净退出覆盖。
        temp_home811 = tempfile.mkdtemp(prefix="code888-smoke811-")
        print("PHASE round8.11", flush=True)
        d811 = run_tui(
            temp_home811,
            [
                (1.5, b"/review\n"),
                (4.0, b"\x1b"),
                (5.0, b"/quit\n"),
            ],
        )
        s811 = "\n".join(render_screen(d811))
        # 原始字节判据（mini-renderer 对 0 基行 25 截断缩行时标题字节仍在
        # 流里）：标题字节 / 空态行+提示字节 / diff 行字节三取一。
        b811 = d811.decode("utf-8", errors="replace")
        if (" review (y accept" not in b811) and (
            ("(no changes)" not in b811) and ("not a git repository" not in b811)
        ) and ("diff --git" not in b811):
            raise SystemExit(
                "FAIL(round8.11): review overlay did not open\n"
                "--- screen ---\n" + s811
            )
        # 轮 8.12：/review → n 拒绝关闭（默认全接受 = 零恢复）→ 干净退出；
        # 前后 worktree 快照一致证明复核零误伤（恢复路径空转）。
        import subprocess as _sp

        _before = _sp.run(
            ["git", "status", "--porcelain"], capture_output=True, text=True
        ).stdout
        temp_home812 = tempfile.mkdtemp(prefix="code888-smoke812-")
        print("PHASE round8.12", flush=True)
        d812 = run_tui(
            temp_home812,
            [
                (1.5, b"/review\n"),
                (4.0, b"n"),
                (5.0, b"/quit\n"),
            ],
        )
        s812 = "\n".join(render_screen(d812))
        _after = _sp.run(
            ["git", "status", "--porcelain"], capture_output=True, text=True
        ).stdout
        # 与 8.11 同 widen 口径：原始字节三取一（标题 / 空态行+提示 / diff 行）。
        b812 = d812.decode("utf-8", errors="replace")
        if (" review (y accept" not in b812) and (
            ("(no changes)" not in b812) and ("not a git repository" not in b812)
        ) and ("diff --git" not in b812):
            raise SystemExit(
                "FAIL(round8.12): review overlay did not open\n"
                "--- screen ---\n" + s812
            )
        if _before != _after:
            raise SystemExit(
                "FAIL(round8.12): review reject mutated the worktree\n"
                "--- before ---\n" + _before + "--- after ---\n" + _after
            )
        print(
            "SMOKE OK: round1 dialogue + round2 resume history + round3 path "
            "autocomplete + round4 /optimize backfill + round4b one-step undo "
            "+ round5 SS3 arrows + round6 prompt completion (zh/en/ja) "
            "+ round7 /new + round7.5 /help menu + round7.8 "
            "arrow-select + round7.9 bracketed paste + round8.0 delete/word-delete + "
            "round8.1 home/end + round8.2 ctrl+delete + round8.3 ctrl+left-word "
            "+ round8.4a/b alt+up/down root nav (6-msg convo) "
            "+ round8.5 path-completion fail-soft "
            "+ round8.6a multiline-composer up caret "
            "+ round8.6b empty-composer up scroll "
            "+ round8.7a/b SGR-mouse fold + restore (S41) "
            "+ round8.8 SGR-mouse subtree search + jump (S43) "
            "+ round8.9 slash esc keeps input (D36) "
            "+ round8.10 idle esc no-op "
            "+ round8.11 /review open + esc abort "
            "+ round8.12 /review reject + worktree intact "
            "(clean exits on 1-3,5-7)"
        )
        return 0
    except SystemExit as e:
        _failed = True
        try:
            _keep_evidence("code888-smoke-evidence-", str(e).encode(errors="replace"))
        except Exception:
            pass
        raise
    except BaseException as e:
        _failed = True
        try:
            _keep_evidence("code888-smoke-evidence-", str(e).encode(errors="replace"))
        except Exception:
            pass
        raise
    finally:
        try:
            if _lockf is not None:
                _lockf.close()
        except OSError:
            pass
        if _failed:
            print("temp homes kept for debug: %s" % (temp_home if temp_home else home), flush=True)
            print("evidence: see paths above", flush=True)
        if "temp_home5" in dir() and not _failed:
            shutil.rmtree(temp_home5, ignore_errors=True)
        if "temp_home6" in dir() and not _failed:
            shutil.rmtree(temp_home6, ignore_errors=True)
        if "temp_home78" in dir() and not _failed:
            shutil.rmtree(temp_home78, ignore_errors=True)
        if "temp_home75" in dir() and not _failed:
            shutil.rmtree(temp_home75, ignore_errors=True)
        if "temp_home7" in dir() and not _failed:
            shutil.rmtree(temp_home7, ignore_errors=True)
        if "temp_home81" in dir() and not _failed:
            shutil.rmtree(temp_home81, ignore_errors=True)
        if "temp_home82" in dir() and not _failed:
            shutil.rmtree(temp_home82, ignore_errors=True)
        if "temp_home83" in dir() and not _failed:
            shutil.rmtree(temp_home83, ignore_errors=True)
        if "temp_home84a" in dir() and not _failed:
            shutil.rmtree(temp_home84a, ignore_errors=True)
        if "temp_home84b" in dir() and not _failed:
            shutil.rmtree(temp_home84b, ignore_errors=True)
        if "temp_home86a" in dir() and not _failed:
            shutil.rmtree(temp_home86a, ignore_errors=True)
        if "temp_home86b" in dir() and not _failed:
            shutil.rmtree(temp_home86b, ignore_errors=True)
        if "temp_home87" in dir() and not _failed:
            shutil.rmtree(temp_home87, ignore_errors=True)
        if "temp_home89" in dir() and not _failed:
            shutil.rmtree(temp_home89, ignore_errors=True)
        if "temp_home810" in dir() and not _failed:
            shutil.rmtree(temp_home810, ignore_errors=True)
        if "temp_home811" in dir() and not _failed:
            shutil.rmtree(temp_home811, ignore_errors=True)
        if "temp_home812" in dir() and not _failed:
            shutil.rmtree(temp_home812, ignore_errors=True)
        if temp_home and not _failed:
            shutil.rmtree(temp_home, ignore_errors=True)
        elif temp_home and _failed:
            print("kept temp_home=%s" % temp_home, flush=True)


if __name__ == "__main__":
    import sys as _s
    sys.exit(main(_s.argv[1:]))
