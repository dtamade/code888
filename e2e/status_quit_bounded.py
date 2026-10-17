#!/usr/bin/env python3
"""R836 有界退出 e2e：在飞状态命令不得拖延 TUI 退出。

背景（本脚本固化本轮实测缺陷与修复判据）：
  修复前 `TStatusCmdRunner.Destroy` 无上限 join worker——退出时若状态命令
  在飞（最长 CODE888_STATUS_CMD_TIMEOUT_MS=10s），还原序列已打印但进程仍
  静默挂在收尾（实测 `status_line_command="sleep 20"` + 1.5s 退出 →
  还原后 td=8.70s）。修复后 Destroy 限时 kStatusDetachJoinMs=500ms：超限
  即有界让渡（对象不释放、线程句柄分离、打印 status_detach_timeout_500ms
  记因）后立即退出。

判据（两例，各自独立 HOME + config.toml）：
  A 控制组 `status_line_command="sleep 0"`：退出不等让渡——还原后
    td <= 1.0s，且输出不含让渡记因。
  B 在飞组 `status_line_command="sleep 20"` 且 /quit 落在命令在飞期内：
    还原后 td <= 3.0s（远小于 10s 命令上限），且输出含让渡记因
    `status_detach_timeout_500ms`（证明走的是有界让渡而非碰巧快退）。

用法：python3 e2e/status_quit_bounded.py [--bin build/bin/code888]
退出码：0=PASS；1=FAIL（证据落盘 /tmp/code888-status-quit-*.raw）
"""
import argparse
import fcntl
import os
import pty
import select
import shutil
import struct
import subprocess
import sys
import tempfile
import termios
import time

RESTORE_MARK = b"\x1b[?1049l"
DETACH_NOTE = b"status_detach_timeout_"
HANG_GUARD_S = 40.0


def run_case(binary, sleep_s, quit_at_s, tag):
    """PTY 跑一轮 TUI：/quit 落在状态命令在飞期，量还原延迟 rd / 退出延迟 td。"""
    home = tempfile.mkdtemp(prefix="code888-status-quit-%s-" % tag)
    cfgdir = os.path.join(home, ".code888")
    os.makedirs(cfgdir, exist_ok=True)
    with open(os.path.join(cfgdir, "config.toml"), "w") as f:
        f.write('status_line_command = "sleep %d"\n' % sleep_s)
        f.write('status_line_items = ["state", "session", "cwd", "command"]\n')
        f.write("status_line_refresh = 30\n")

    env = dict(os.environ)
    env["TERM"] = "xterm-256color"
    env["HOME"] = home
    env.pop("ANTHROPIC_API_KEY", None)
    env.pop("OPENAI_API_KEY", None)

    pid, fd = pty.fork()
    if pid == 0:
        os.execvpe(binary, ["code888", "tui"], env)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))

    data = b""
    t0 = time.time()
    t_quit = None
    t_restore = None
    t_exit = None
    quit_offset = None
    while time.time() - t0 < HANG_GUARD_S:
        now = time.time() - t0
        if t_quit is None and now >= quit_at_s:
            os.write(fd, b"/quit\n")
            t_quit = time.time()
            quit_offset = len(data)
        try:
            p, _st = os.waitpid(pid, os.WNOHANG)
        except ChildProcessError:
            t_exit = time.time()
            break
        if p != 0:
            t_exit = time.time()
            break
        r = []
        try:
            r, _, _ = select.select([fd], [], [], 0.05)
        except OSError:
            pass
        if r:
            try:
                d = os.read(fd, 65536)
            except OSError:
                d = b""
            if d:
                data += d
                if t_restore is None and RESTORE_MARK in data[quit_offset:]:
                    t_restore = time.time()

    hung = t_exit is None
    if hung:
        os.kill(pid, 9)
        try:
            os.waitpid(pid, 0)
        except ChildProcessError:
            pass
        subprocess.run(["ps", "-eLf"], check=False)
    else:
        shutil.rmtree(home, ignore_errors=True)

    rd = None if (t_restore is None or t_quit is None) else t_restore - t_quit
    td = None if (t_exit is None or t_restore is None) else t_exit - t_restore
    return {
        "tag": tag,
        "hung": hung,
        "data": data,
        "rd": rd,
        "td": td,
        "total": None if t_exit is None else t_exit - t0,
        "note": DETACH_NOTE in data,
        "exit_after_quit": None if (t_exit is None or t_quit is None) else t_exit - t_quit,
    }


def _fail(msg, res):
    path = "/tmp/code888-status-quit-%s.raw" % res["tag"]
    with open(path, "wb") as f:
        f.write(res["data"][-65536:])
    print("FAIL: %s (raw: %s)" % (msg, path), file=sys.stderr)
    print("  %s: rd=%s td=%s note=%s" % (
        res["tag"],
        "n/a" if res["rd"] is None else "%.2fs" % res["rd"],
        "n/a" if res["td"] is None else "%.2fs" % res["td"],
        res["note"]), file=sys.stderr)
    return 1


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default="build/bin/code888")
    args = ap.parse_args(argv)

    if not os.path.exists(args.bin):
        print("FAIL: binary not found: %s (run make release first)" % args.bin,
              file=sys.stderr)
        return 1

    # A 控制组：无在飞命令，退出不得等让渡
    a = run_case(args.bin, 0, 1.5, "control")
    if a["hung"]:
        return _fail("control: TUI hung past %.0fs" % HANG_GUARD_S, a)
    if a["td"] is None or a["td"] > 1.0:
        return _fail("control: exit not bounded after restore (td > 1.0s)", a)
    if a["note"]:
        return _fail("control: detach note printed without in-flight command", a)

    # B 在飞组：命令在飞期退出 → 有界让渡 + 记因
    b = run_case(args.bin, 20, 1.5, "inflight")
    if b["hung"]:
        return _fail("inflight: TUI hung past %.0fs" % HANG_GUARD_S, b)
    if b["td"] is None or b["td"] > 3.0:
        return _fail("inflight: exit not bounded far below 10s command cap (td > 3.0s)", b)
    if not b["note"]:
        return _fail("inflight: detach note missing (bounded path not taken)", b)

    print("A control : rd=%s td=%.2fs exit_after_quit=%.2fs note=%s" % (
        "n/a" if a["rd"] is None else "%.2fs" % a["rd"], a["td"],
        a["exit_after_quit"], a["note"]))
    print("B inflight: rd=%s td=%.2fs exit_after_quit=%.2fs note=%s" % (
        "n/a" if b["rd"] is None else "%.2fs" % b["rd"], b["td"],
        b["exit_after_quit"], b["note"]))
    print("PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
