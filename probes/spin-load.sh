#!/usr/bin/env bash
# spin-load.sh — bounded, self-cleaning CPU load generator ("spinners").
#
# Why: ad-hoc `for i in $(seq 1 N); do yes >/dev/null & spins="$spins $!"; done`
# loops leak their `yes` workers whenever the controlling shell dies before its
# trailing `kill $spins` (backgrounded/killed runs, lost PID list). On 2026-10-17
# such leftovers accumulated to 510 `yes` (~44 cores pinned, loadavg 556) for
# 40+ minutes and starved the codehub888 r84 A/B probe (its wait_load(<=32)
# timed out after 1200s).
#
# Guarantees:
#   1. Every spinner runs under `timeout DURATION`, so even a SIGKILLed
#      controller leaves nothing behind past DURATION.
#   2. EXIT/INT/TERM/HUP trap kills all spinners on any normal exit.
#   3. Spinners carry the argv marker below, so leftovers are reaped precisely
#      without touching unrelated `yes` processes.
#   4. Start-up reap is on by default: each run clears previous leftovers.
#
# Usage:
#   probes/spin-load.sh N DURATION              # hold load for DURATION, then exit
#   probes/spin-load.sh N DURATION -- CMD...    # run CMD under load, propagate rc
#   probes/spin-load.sh --reap                  # kill leftover spinners, exit
#
#   N          spinner count, integer 1..4096
#   DURATION   hard upper bound for the load (timeout(1) syntax: seconds, 10m, 1h)
#
# Examples:
#   probes/spin-load.sh 60 600 -- python3 /tmp/r81repro.py 12 qb3
#   probes/spin-load.sh 380 3600 -- build/bin/test_session
set -euo pipefail

MARK='spinload-yes'

reap() { pkill -f "$MARK" 2>/dev/null || true; }

case "${1:-}" in
  --reap)
    reap
    echo "spin-load: reaped (left=$(pgrep -f "$MARK" 2>/dev/null | wc -l))"
    exit 0
    ;;
  -h|--help)
    sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
    ;;
esac

count=${1:?usage: spin-load.sh N DURATION [-- CMD...]}
dur=${2:?usage: spin-load.sh N DURATION [-- CMD...]}
case "$count" in (*[!0-9]*|'') echo "spin-load: N must be an integer" >&2; exit 2;; esac
[ "$count" -ge 1 ] && [ "$count" -le 4096 ] || { echo "spin-load: N out of range 1..4096" >&2; exit 2; }
case "$dur" in (0|0s|0m|0h|0d) echo "spin-load: DURATION must be > 0 (0 disables timeout(1), i.e. leaks)" >&2; exit 2;; esac
timeout "$dur" true 2>/dev/null || { echo "spin-load: bad DURATION '$dur'" >&2; exit 2; }

shift 2
[ "${1:-}" = "--" ] && shift
payload=("$@")

reap   # clear leftovers from previous runs (marker-precise)

pids=""
cleanup() {
  trap - EXIT INT TERM HUP
  [ -n "$pids" ] && kill $pids 2>/dev/null || true
  reap
  wait 2>/dev/null || true
}
trap cleanup EXIT INT TERM HUP

n=0
for _ in $(seq 1 "$count"); do
  # nice -n 5 (relative +5): exercises scheduler contention while keeping the box usable.
  timeout "$dur" nice -n 5 bash -c "exec -a $MARK yes >/dev/null" &
  pids="$pids $!"
  n=$((n + 1))
done
echo "spinners: $n up (dur=$dur, nproc=$(nproc), loadavg=$(cut -d' ' -f1 /proc/loadavg))"

rc=0
if [ ${#payload[@]} -gt 0 ]; then
  "${payload[@]}" || rc=$?
else
  wait 2>/dev/null || true
fi
echo "spinners: done (payload rc=$rc)"
exit "$rc"
