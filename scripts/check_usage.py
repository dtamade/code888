#!/usr/bin/env python3
"""A05 usage/cost gate: real fake-provider session, twice-run JSON identity,
no-usage unknown, usage error paths. Zero network by construction (fake)."""
import json
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
fail = []


def run(home, args, extra=None):
    env = dict(os.environ, HOME=home, CODE888_HOME=os.path.join(home, ".code888"))
    if extra:
        env.update(extra)
    return subprocess.run([BIN] + args, cwd=ROOT, env=env,
                          capture_output=True, text=True, timeout=60)


def parse_usage(text):
    doc = json.loads(text)
    for key in ("input_tokens", "output_tokens", "total_tokens",
                "cache_read_tokens", "cache_write_tokens", "reasoning_tokens",
                "cost_nanos", "cost_source", "turns", "unknown",
                "budget_known", "budget_remaining_tokens", "budget_remaining_tools",
                "budget_tokens_used", "budget_tools_used",
                "budget_tokens_limit", "budget_tools_limit"):
        if key not in doc:
            fail.append(f"usage json missing {key}")
    return doc


def find_meta(home, session_id):
    base = os.path.join(home, ".code888", "sessions")
    for dp, _, fs in os.walk(base):
        if "meta.json" in fs and os.path.basename(dp) == session_id:
            return os.path.join(dp, "meta.json")
    return None


def add_cache_tokens(events_path, read_tokens, write_tokens):
    """Inject cache usage into the real usage_update event (A05h path)."""
    lines = []
    with open(events_path) as f:
        for line in f:
            if not line.strip():
                continue
            e = json.loads(line)
            if e.get("kind") == "usage_update":
                e["payload"]["cache_read_tokens"] = read_tokens
                e["payload"]["cache_write_tokens"] = write_tokens
            lines.append(json.dumps(e, separators=(",", ":")))
    with open(events_path, "w") as f:
        f.write("\n".join(lines) + "\n")


def main():
    home = tempfile.mkdtemp(prefix="code888-usage-")
    cfg = os.path.join(home, ".code888", "config.toml")
    os.makedirs(os.path.dirname(cfg), exist_ok=True)
    with open(cfg, "w") as f:
        f.write("[agent]\ntoken_budget = 100\ntool_budget = 5\n"
                "budget_warn_threshold = 18\n")
    r = run(home, ["analyze", "-s", "usage-a", "hello"])
    if r.returncode != 0:
        fail.append(f"analyze failed rc={r.returncode}: {r.stderr[:200]}")
    else:
        j1 = run(home, ["usage", "--session", "usage-a", "--format", "json"])
        j2 = run(home, ["usage", "--session", "usage-a", "--format", "json"])
        if j1.returncode != 0 or j2.returncode != 0:
            fail.append(f"usage rc {j1.returncode}/{j2.returncode}: {j1.stderr[:200]}")
        elif j1.stdout != j2.stdout:
            fail.append("usage json not byte-identical across runs")
        else:
            d = parse_usage(j1.stdout)
            if d["turns"] < 1:
                fail.append(f"turns={d['turns']}")
            if d["unknown"] is not False:
                fail.append("fake usage marked unknown")
            if d["input_tokens"] < 1 or d["output_tokens"] < 1:
                fail.append(f"token fields {d['input_tokens']}/{d['output_tokens']}")
            if d["total_tokens"] != d["input_tokens"] + d["output_tokens"]:
                fail.append(f"total mismatch {d['total_tokens']}")
            if d["cost_nanos"] < 0:
                fail.append("negative cost")
            if d.get("cost_source") != "unknown":
                fail.append(f"fake cost_source {d.get('cost_source')}")
            if d.get("budget_known") is not True:
                fail.append(f"budget_known {d.get('budget_known')}")
            if d.get("budget_remaining_tokens") != 59:
                fail.append(f"budget remaining tokens {d.get('budget_remaining_tokens')}")
            if d.get("budget_remaining_tools") != 5:
                fail.append(f"budget remaining tools {d.get('budget_remaining_tools')}")
            # A05g: used/limit must distinguish 100-41 from 18-0.
            if d.get("budget_tokens_used") != 41:
                fail.append(f"budget used tokens {d.get('budget_tokens_used')}")
            if d.get("budget_tools_used") != 0:
                fail.append(f"budget used tools {d.get('budget_tools_used')}")
            if d.get("budget_tokens_limit") != 100:
                fail.append(f"budget limit tokens {d.get('budget_tokens_limit')}")
            if d.get("budget_tools_limit") != 5:
                fail.append(f"budget limit tools {d.get('budget_tools_limit')}")
        # A05b: catalog price estimation when provider cost is absent.
        meta = find_meta(home, "usage-a")
        if not meta:
            fail.append("usage-a meta missing")
        else:
            doc = json.load(open(meta))
            # A05d: limits must be persisted by InitBudget, not invented by usage.
            if doc.get("budget_tokens_limit") != 100:
                fail.append(f"meta budget_tokens_limit {doc.get('budget_tokens_limit')}")
            if doc.get("budget_tools_limit") != 5:
                fail.append(f"meta budget_tools_limit {doc.get('budget_tools_limit')}")
            # A05e: the consumed weighted tokens (1 + 4*10) are persisted too.
            if doc.get("budget_tokens_used") != 41:
                fail.append(f"meta budget_tokens_used {doc.get('budget_tokens_used')}")
            if doc.get("budget_tools_used") != 0:
                fail.append(f"meta budget_tools_used {doc.get('budget_tools_used')}")
            doc["provider_name"] = "anthropic"
            doc["model"] = "claude-sonnet-4-20250514"
            # A05g: meta limit change is answered as limit - used; the event
            # snapshot remains the fallback only when meta has no limits.
            doc["budget_tokens_limit"] = 999
            doc["budget_tools_limit"] = 9
            json.dump(doc, open(meta, "w"))
            # A05h: real usage event gains cache tokens; catalog cache rates
            # (Sonnet read 0.30 / write 3.75 per MTok) must be applied.
            add_cache_tokens(os.path.join(os.path.dirname(meta), "events.jsonl"),
                             1000000, 1000000)
            e = run(home, ["usage", "--session", "usage-a", "--format", "json"])
            if e.returncode != 0:
                fail.append(f"estimated usage rc={e.returncode}")
            else:
                d = parse_usage(e.stdout)
                if d.get("cost_source") != "estimated":
                    fail.append(f"catalog estimate missing: {d}")
                expected_nanos = round(
                    ((1 / 1e6) * 3.0 + (10 / 1e6) * 15.0
                     + (1000000 / 1e6) * 0.30
                     + (1000000 / 1e6) * 3.75) * 1e10)
                if abs(d["cost_nanos"] - expected_nanos) > 1000:
                    fail.append(f"cache-aware cost {d['cost_nanos']} != {expected_nanos}")
                if d.get("cache_read_tokens") != 1000000 or d.get("cache_write_tokens") != 1000000:
                    fail.append(f"cache tokens not summed {d.get('cache_read_tokens')}/{d.get('cache_write_tokens')}")
                if d.get("budget_known") is not True:
                    fail.append(f"limit-change budget_known {d.get('budget_known')}")
                if d.get("budget_remaining_tokens") != 958:
                    fail.append(f"limit-change tokens {d.get('budget_remaining_tokens')}")
                if d.get("budget_remaining_tools") != 9:
                    fail.append(f"limit-change tools {d.get('budget_remaining_tools')}")
                if d.get("budget_tokens_used") != 41 or d.get("budget_tokens_limit") != 999:
                    fail.append(f"limit-change used/limit {d.get('budget_tokens_used')}/{d.get('budget_tokens_limit')}")

            p = run(home, ["usage", "--session", "usage-a"])
            if p.returncode != 0 or "unknown=false" not in p.stdout:
                fail.append(f"plain usage: rc={p.returncode} {p.stdout[:200]}")

            # A05d meta fallback: no budget_updated event (new/trimmed session),
            # remaining comes from the persisted limits and is not fabricated.
            before = open(meta, "rb").read()
            ev = os.path.join(os.path.dirname(meta), "events.jsonl")
            open(ev, "w").close()
            f = run(home, ["usage", "--session", "usage-a", "--format", "json"])
            if f.returncode != 0:
                fail.append(f"meta-fallback usage rc={f.returncode}: {f.stderr[:200]}")
            else:
                d = parse_usage(f.stdout)
                if d.get("budget_known") is not True:
                    fail.append(f"meta fallback budget_known {d.get('budget_known')}")
                if d.get("budget_remaining_tokens") != 958:
                    fail.append(f"meta fallback tokens {d.get('budget_remaining_tokens')}")
                if d.get("budget_remaining_tools") != 9:
                    fail.append(f"meta fallback tools {d.get('budget_remaining_tools')}")
                if d.get("budget_tokens_used") != 41 or d.get("budget_tools_limit") != 9:
                    fail.append(f"meta fallback used/limit {d.get('budget_tokens_used')}/{d.get('budget_tools_limit')}")
                if d.get("unknown") is not True:
                    fail.append("empty event track must stay unknown")
            after = open(meta, "rb").read()
            # usage is read-only: neither bytes nor updated_at may change.
            if before != after:
                fail.append("usage rewrote session meta")

            # Negative control: with limits cleared, budget must be unknown again.
            doc = json.load(open(meta))
            doc["budget_tokens_limit"] = 0
            doc["budget_tools_limit"] = 0
            json.dump(doc, open(meta, "w"))
            g = run(home, ["usage", "--session", "usage-a", "--format", "json"])
            if g.returncode != 0:
                fail.append(f"no-limit usage rc={g.returncode}")
            else:
                d = parse_usage(g.stdout)
                if d.get("budget_known") is not False:
                    fail.append(f"no-limit budget_known {d.get('budget_known')}")
                for key in ("budget_tokens_used", "budget_tools_used",
                            "budget_tokens_limit", "budget_tools_limit"):
                    if d.get(key) != 0:
                        fail.append(f"no-limit {key} {d.get(key)}")

            # A05e: a resumed session continues from persisted spend instead of
            # restarting the account. Two fake turns cost 41 weighted tokens each.
            r1 = run(home, ["analyze", "-s", "usage-resume", "hello"])
            if r1.returncode != 0:
                fail.append(f"resume analyze#1 rc={r1.returncode}: {r1.stderr[:200]}")
            else:
                u1 = run(home, ["usage", "--session", "usage-resume", "--format", "json"])
                d1 = parse_usage(u1.stdout) if u1.returncode == 0 else {}
                if u1.returncode != 0:
                    fail.append(f"resume usage#1 rc={u1.returncode}")
                elif (d1.get("budget_remaining_tokens") != 59
                      or d1.get("budget_tokens_used") != 41
                      or d1.get("budget_tokens_limit") != 100
                      or d1.get("turns") != 1):
                    fail.append(f"resume usage#1 {d1.get('budget_remaining_tokens')}/{d1.get('budget_tokens_used')}/{d1.get('turns')}")
                rm = find_meta(home, "usage-resume")
                if not rm:
                    fail.append("usage-resume meta missing")
                else:
                    md = json.load(open(rm))
                    if md.get("budget_tokens_used") != 41:
                        fail.append(f"resume meta used#1 {md.get('budget_tokens_used')}")
                    r2 = run(home, ["analyze", "-s", "usage-resume", "again"])
                    if r2.returncode != 0:
                        fail.append(f"resume analyze#2 rc={r2.returncode}: {r2.stderr[:200]}")
                    else:
                        u2 = run(home, ["usage", "--session", "usage-resume", "--format", "json"])
                        d2 = parse_usage(u2.stdout) if u2.returncode == 0 else {}
                        if u2.returncode != 0:
                            fail.append(f"resume usage#2 rc={u2.returncode}")
                        elif (d2.get("budget_remaining_tokens") != 18
                              or d2.get("budget_tokens_used") != 82
                              or d2.get("budget_tokens_limit") != 100
                              or d2.get("turns") != 2
                              or d2.get("input_tokens") != 2
                              or d2.get("output_tokens") != 20):
                            fail.append(f"resume usage#2 {d2}")
                        md = json.load(open(rm))
                        if md.get("budget_tokens_used") != 82:
                            fail.append(f"resume meta used#2 {md.get('budget_tokens_used')}")
                        # Meta fallback must agree with the last event snapshot.
                        before = open(rm, "rb").read()
                        rev = os.path.join(os.path.dirname(rm), "events.jsonl")
                        open(rev, "w").close()
                        u3 = run(home, ["usage", "--session", "usage-resume", "--format", "json"])
                        if u3.returncode != 0:
                            fail.append(f"resume fallback rc={u3.returncode}")
                        else:
                            d3 = parse_usage(u3.stdout)
                            if (d3.get("budget_known") is not True
                                    or d3.get("budget_remaining_tokens") != 18
                                    or d3.get("budget_tokens_used") != 82
                                    or d3.get("budget_tokens_limit") != 100):
                                fail.append(f"resume fallback {d3}")
                            if d3.get("unknown") is not True:
                                fail.append("resume fallback must stay unknown")
                        if before != open(rm, "rb").read():
                            fail.append("resume usage rewrote meta")

            # A05f: events are the truth; a stale meta (crash between event and
            # meta write) must not hand the session a fresh allowance.
            c1 = run(home, ["analyze", "-s", "usage-crash", "one"])
            c2 = run(home, ["analyze", "-s", "usage-crash", "two"])
            if c1.returncode != 0 or c2.returncode != 0:
                fail.append(f"crash analyze rc={c1.returncode}/{c2.returncode}")
            else:
                cm = find_meta(home, "usage-crash")
                if not cm:
                    fail.append("usage-crash meta missing")
                else:
                    cmdoc = json.load(open(cm))
                    if cmdoc.get("budget_tokens_used") != 82:
                        fail.append(f"crash meta used {cmdoc.get('budget_tokens_used')}")
                    cmdoc["budget_tokens_used"] = 41  # crash-window stale meta
                    json.dump(cmdoc, open(cm, "w"))
                    c3 = run(home, ["analyze", "-s", "usage-crash", "three"])
                    cu = run(home, ["usage", "--session", "usage-crash", "--format", "json"])
                    if cu.returncode != 0:
                        fail.append(f"crash usage rc={cu.returncode}")
                    else:
                        d = parse_usage(cu.stdout)
                        if d.get("turns") != 3:
                            fail.append(f"crash turns {d.get('turns')} (rc={c3.returncode})")
                        if d.get("budget_remaining_tokens") != 18:
                            fail.append(f"crash remaining {d.get('budget_remaining_tokens')}")
                        if d.get("budget_tokens_used") != 82 or d.get("budget_tokens_limit") != 100:
                            fail.append(f"crash used/limit {d.get('budget_tokens_used')}/{d.get('budget_tokens_limit')}")
                    # With reconciliation the third deduct cannot fit (82+41>100),
                    # so Deduct exits before the warn check: exactly one warning
                    # (emitted by the second turn at remaining=18). Without it the
                    # stale 41 leaves room and emits a second warning.
                    cev = os.path.join(os.path.dirname(cm), "events.jsonl")
                    warns = sum(1 for line in open(cev)
                                if json.loads(line).get("kind") == "budget_warning")
                    if warns != 1:
                        fail.append(f"crash budget warnings {warns} (reconcile missing?)")

    # No usage/session at all: explicit unknown, zero numbers.
    empty_home = tempfile.mkdtemp(prefix="code888-usage-empty-")
    n = run(empty_home, ["usage", "--format", "json"])
    if n.returncode != 0:
        fail.append(f"no-session usage rc={n.returncode}: {n.stderr[:200]}")
    else:
        d = parse_usage(n.stdout)
        if d["unknown"] is not True or d["turns"] != 0:
            fail.append(f"empty usage not unknown/zero: {d}")
        for key in ("budget_tokens_used", "budget_tools_used",
                    "budget_tokens_limit", "budget_tools_limit"):
            if d.get(key) != 0:
                fail.append(f"empty usage {key} {d.get(key)}")

    # Error paths.
    if run(home, ["usage", "--session", "no-such-usage-x", "--format", "json"]).returncode != 1:
        fail.append("unknown session must rc1")
    if run(home, ["usage", "--format", "jsonl"]).returncode != 1:
        fail.append("jsonl must rc1")
    if run(home, ["usage", "--bogus"]).returncode != 1:
        fail.append("unknown option must rc1")

    if fail:
        print("FAIL: check-usage")
        for f in fail:
            print("  -", f)
        return 1
    print("PASS: check-usage (fake usage, twice-run JSON identity, unknown, error paths)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
