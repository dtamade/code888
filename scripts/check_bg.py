#!/usr/bin/env python3
"""R01 daemon background-session lifecycle gate (real CLI + daemon).

Covers: start -> list -> running rm refusal -> attach stream -> completed ->
respawn -> stop idempotent -> rm -> empty list; daemon SIGKILL journal ->
restart -> interrupted -> respawn; invalid input negative controls; 10-job cap.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
fail = []


def start_daemon(home, sock, delay_ms=1500):
    cfg = os.path.join(home, ".code888")
    os.makedirs(cfg, exist_ok=True)
    os.chmod(cfg, 0o700)
    env = dict(os.environ, HOME=home, CODE888_HOME=cfg)
    if delay_ms:
        env["CODE888_FAKE_DELAY_MS"] = str(delay_ms)
    p = subprocess.Popen([BIN, "server", "daemon", "--uds", sock],
                         stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, env=env)
    for _ in range(300):
        if os.path.exists(sock):
            time.sleep(0.15)
            return p, env
        if p.poll() is not None:
            err = p.stderr.read().decode(errors="replace")
            fail.append(f"daemon failed rc={p.returncode}: {err[-300:]}")
            return p, env
        time.sleep(0.05)
    fail.append("daemon socket not ready")
    return p, env


def cli(env, *args, timeout=30):
    r = subprocess.run([BIN] + list(args), cwd=ROOT, env=env,
                       capture_output=True, text=True, timeout=timeout)
    return r


def job_id(out):
    m = re.search(r"jobId=([^\s]+)", out)
    return m.group(1) if m else None


def states(out):
    return re.findall(r"state=([^\s]+)", out)


def main():
    home = tempfile.mkdtemp(prefix="code888-r01-", dir=os.path.join(ROOT, "build"))
    sock = os.path.join(home, ".code888", "codeServer888.sock")
    p = None
    try:
        p, env = start_daemon(home, sock, 2500)
        if p.poll() is None:
            # 1. start/list/attach lifecycle.
            r = cli(env, "bg", "start", "--session", "bg-e2e", "--root", home,
                    "--text", "hello")
            if r.returncode != 0:
                fail.append(f"bg start rc={r.returncode}: {r.stderr[:200]}")
            jid = job_id(r.stdout)
            if not jid:
                fail.append(f"bg start missing jobId: {r.stdout[:200]}")
            else:
                l = cli(env, "bg", "list")
                if l.returncode != 0 or jid not in l.stdout:
                    fail.append(f"bg list missing job: rc={l.returncode} {l.stdout[:200]}")
                if "state=running" not in l.stdout:
                    fail.append(f"bg list not running: {l.stdout[:200]}")
                # Negative control: running job cannot be removed.
                rm = cli(env, "bg", "rm", jid)
                if rm.returncode != 1:
                    fail.append(f"rm running rc={rm.returncode}: {rm.stderr[:200]}")
                # Attach follows to terminal and prints the fake turn.
                a = cli(env, "bg", "attach", jid, timeout=40)
                if a.returncode != 0:
                    fail.append(f"bg attach rc={a.returncode}: {a.stderr[:200]}")
                if "fake-reply" not in a.stdout:
                    fail.append("bg attach missing fake-reply")
                if not any(s in ("completed", "cancelled") for s in states(cli(env, "bg", "list").stdout)):
                    fail.append("bg attach did not reach terminal state")
                # Logs replay from zero + respawn + stop idempotent + rm.
                lg = cli(env, "bg", "logs", jid, "--after", "0")
                if lg.returncode != 0 or "fake-reply" not in lg.stdout:
                    fail.append(f"bg logs rc={lg.returncode} missing fake-reply")
                rs = cli(env, "bg", "respawn", jid)
                if rs.returncode != 0:
                    fail.append(f"bg respawn rc={rs.returncode}: {rs.stderr[:200]}")
                rid = job_id(rs.stdout)
                if rid and rid == jid:
                    fail.append("bg respawn reused job id")
                if rid:
                    cli(env, "bg", "attach", rid, timeout=40)
                st = cli(env, "bg", "stop", jid)
                if st.returncode != 0:
                    fail.append(f"bg stop completed rc={st.returncode}: {st.stderr[:200]}")
                rm2 = cli(env, "bg", "rm", jid)
                if rm2.returncode != 0:
                    fail.append(f"bg rm completed rc={rm2.returncode}: {rm2.stderr[:200]}")
                if rid:
                    cli(env, "bg", "rm", rid)
                l2 = cli(env, "bg", "list")
                if l2.stdout.strip():
                    fail.append(f"bg list not empty: {l2.stdout[:200]}")

            # 1b. stop on a running job cancels/idempotently terminates.
            rs = cli(env, "bg", "start", "--session", "bg-stop", "--root", home,
                     "--text", "hello")
            sid = job_id(rs.stdout) if rs.returncode == 0 else None
            if not sid:
                fail.append("bg stop-running start failed")
            else:
                cli(env, "bg", "stop", sid)
                sa = cli(env, "bg", "attach", sid, timeout=40)
                if sa.returncode != 0:
                    fail.append(f"bg stop attach rc={sa.returncode}: {sa.stderr[:200]}")
                ststates = states(cli(env, "bg", "list").stdout)
                if not any(x in ("cancelled", "completed") for x in ststates):
                    fail.append(f"bg stop state {ststates}")
                cli(env, "bg", "rm", sid)

            # 2. Invalid inputs fail closed.
            if cli(env, "bg", "start", "--text", "x").returncode != 1:
                fail.append("bg start without --session must rc1")
            if cli(env, "bg", "logs", "no-such-bg").returncode != 1:
                fail.append("bg logs unknown must rc1")
            if cli(env, "bg", "rm", "no-such-bg").returncode != 1:
                fail.append("bg rm unknown must rc1")

            # 3. 10-job cap (jobs still running under the 1.5s fake delay).
            ids = []
            for i in range(10):
                r = cli(env, "bg", "start", "--session", f"bg-cap-{i}",
                        "--root", home, "--text", "hello")
                jid = job_id(r.stdout) if r.returncode == 0 else None
                if not jid:
                    fail.append(f"bg cap start {i} failed rc={r.returncode}")
                    break
                ids.append(jid)
            if len(ids) == 10:
                r = cli(env, "bg", "start", "--session", "bg-cap-over",
                        "--root", home, "--text", "hello")
                if r.returncode != 1 or "limit" not in r.stderr:
                    fail.append(f"11th bg start not refused: rc={r.returncode} {r.stderr[:200]}")
                for jid in ids:
                    cli(env, "bg", "stop", jid)
                    cli(env, "bg", "attach", jid, timeout=40)
                    cli(env, "bg", "rm", jid)

        # 4. SIGKILL leaves a journal entry; restart marks it interrupted.
        r = cli(env, "bg", "start", "--session", "bg-restart", "--root", home,
                "--text", "hello")
        jid = job_id(r.stdout) if r.returncode == 0 else None
        if not jid:
            fail.append("restart phase start failed")
        else:
            p.kill()
            p.wait(timeout=10)
            p, env = start_daemon(home, sock, 2500)
            if p.poll() is None:
                l = cli(env, "bg", "list")
                if jid not in l.stdout or "state=interrupted" not in l.stdout:
                    fail.append(f"restart journal not interrupted: {l.stdout[:300]}")
                rs = cli(env, "bg", "respawn", jid)
                if rs.returncode != 0:
                    fail.append(f"restart respawn rc={rs.returncode}: {rs.stderr[:200]}")
                rid = job_id(rs.stdout)
                if rid:
                    cli(env, "bg", "attach", rid, timeout=40)
    finally:
        if p is not None and p.poll() is None:
            p.terminate()
            try:
                p.wait(timeout=10)
            except subprocess.TimeoutExpired:
                p.kill()
        shutil.rmtree(home, ignore_errors=True)

    if fail:
        print("FAIL: check-bg")
        for f in fail:
            print("  -", f)
        return 1
    print("PASS: check-bg (start/list/attach/logs/respawn/stop/rm, restart journal, cap, negative controls)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
