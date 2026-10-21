#!/usr/bin/env python3
"""T-24 MCP startup probe: config -> spawn -> handshake -> tools/list.

Gate (Plan T-24):
  * single stdio server startup assembly <= 50 ms (median, baseline-subtracted);
  * unconfigured `mcp list` adds no measurable cold-start cost.

The probe is hermetic: it builds a temp TOML pointing at the checked-in fake
stdio server and invokes the already-built `build/bin/code888`. It does not
touch the user config or the network.
"""

import json
import os
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, "build", "bin", "code888")
FAKE = os.path.join(ROOT, "tests", "tools", "fixtures", "mcp-fake-server", "server.py")
GATE_MS = 50.0
RUNS = 7


def run(args, env=None):
    t0 = time.perf_counter()
    p = subprocess.run(args, capture_output=True, text=True, timeout=60, env=env)
    return (time.perf_counter() - t0) * 1000.0, p


def main():
    if not os.path.isfile(BIN):
        print(f"SKIP: missing {BIN} (run `make code888`)", file=sys.stderr)
        return 2
    if not os.path.isfile(FAKE):
        print(f"SKIP: missing fixture {FAKE}", file=sys.stderr)
        return 2
    if not os.path.isfile("/usr/bin/python3") and not os.path.isfile("/usr/local/bin/python3"):
        print("SKIP: python3 not available", file=sys.stderr)
        return 2

    with tempfile.TemporaryDirectory(prefix="code888-mcp-probe.") as td:
        cfg = os.path.join(td, "code888.toml")
        payload = [{
            "name": "probe",
            "transport": "stdio",
            "command": sys.executable,
            # The fixture is stdlib-only; `-S` skips site-package discovery, whose
            # cost varies wildly on loaded shared machines and would otherwise
            # dominate the 50 ms assembly gate. The stdio protocol path is
            # identical.
            "args": ["-S", FAKE],
        }]
        with open(cfg, "w", encoding="utf-8") as f:
            f.write("[mcp]\nservers = '%s'\n" % json.dumps(payload, separators=(",", ":")))

        base = []
        empty = []
        full = []
        for _ in range(RUNS):
            ms, p = run([BIN, "version"])
            if p.returncode != 0:
                print(f"FAIL: version rc={p.returncode}: {p.stderr}", file=sys.stderr)
                return 1
            base.append(ms)

            ms, p = run([BIN, "mcp", "list"])
            if p.returncode != 0:
                print(f"FAIL: empty mcp list rc={p.returncode}: {p.stderr}", file=sys.stderr)
                return 1
            if "no MCP tools available" not in p.stdout:
                print(f"FAIL: empty mcp list text: {p.stdout!r}", file=sys.stderr)
                return 1
            empty.append(ms)

            ms, p = run([BIN, "--config", cfg, "mcp", "list"])
            if p.returncode != 0:
                print(f"FAIL: configured mcp list rc={p.returncode}: {p.stderr}", file=sys.stderr)
                return 1
            for name in ("probe__echo", "probe__add", "probe__boom"):
                if name not in p.stdout:
                    print(f"FAIL: configured mcp list missing {name}: {p.stdout!r}", file=sys.stderr)
                    return 1
            full.append(ms)

            ms, p = run([BIN, "--config", cfg, "mcp", "status", "--format", "json"])
            if p.returncode != 0 or '"state":"alive"' not in p.stdout:
                print(f"FAIL: status json rc={p.returncode}: {p.stdout!r} {p.stderr!r}", file=sys.stderr)
                return 1

        base_med = statistics.median(base)
        empty_med = statistics.median(empty)
        full_med = statistics.median(full)
        assembly = max(0.0, full_med - base_med)
        delta_empty = empty_med - base_med

        print(f"runs={RUNS} baseline_ms={base_med:.1f} empty_mcp_list_ms={empty_med:.1f} "
              f"configured_mcp_list_ms={full_med:.1f} assembly_est_ms={assembly:.1f}")
        ok = True
        if assembly > GATE_MS:
            print(f"FAIL: startup assembly {assembly:.1f} ms > {GATE_MS:.0f} ms", file=sys.stderr)
            ok = False
        if delta_empty > 5.0:
            print(f"FAIL: unconfigured mcp list adds {delta_empty:.1f} ms (>5 ms)", file=sys.stderr)
            ok = False
        print("MCP-STARTUP: PASS" if ok else "MCP-STARTUP: FAIL")
        return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
