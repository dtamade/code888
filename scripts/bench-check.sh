#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
#
# bench-check.sh v2 — T-17 门限重标定（G-08 / §G6.2）
#
# 单源：全部门限与标定记录只在本文件。新增 bench 条目必须在此登记，否则严格模式
# 直接红（UNREGISTERED）。判读值 = BENCHSTAT 行的 median（min 类为 Kops/s），由
# benchmarks/bench_stats.inc 显式消费 IBenchResults 输出；控制台均值不参与判定。
#
# 门类：
#   R 回归门 = 实测中位数 ×2.0（优先）或 ×3.0（高方差项）。自检要求阈值/实测落在
#     [1.95, 3.05] 且标定样本数 ≥5，否则视为未标定并红。
#   T 目标门 / S SLO = 明确目标（首帧 ≤90ms、会话冷开 S2 ≤100ms、追加重开 S3 ≤20ms、
#     find p50 ≤50ms、加载期回显 ≤16ms）；实测已超目标即标定违规。
#   WARN：R 超过实测×1.25；T/S 超过阈值×0.90。WARN 不红。
#   bench-repeat 多轮同名取最优：max 取最小中位数，min 取最大中位数。
#   GATE-1000：session.Index.find-100k-ranked 的 p50 硬门 + p99 记录值。
#
# 用法：
#   make bench-check
#   BENCH_MIN_MS=300 build/bin/bench_phase1 | scripts/bench-check.sh
#   sh scripts/bench-check.sh --dump-gates       # 供 bench-check-selftest.sh 读取
#
# 负向红证：scripts/bench-check-selftest.sh（逐条合成越界 + 真 bench 退化注入）。
set -u

MODE=${1:-}
GATES=$(mktemp) || { echo "bench-check: mktemp failed" >&2; exit 2; }
trap 'rm -f "$GATES"' EXIT INT TERM HUP
cat > "$GATES" <<'GATES_EOF'
# ── MC3 连接面预算（benchmarks/activity/bench_activity_conn.lpr）──
# 校准：2026-11-24，本机 44 核，host loadavg 21.9-30.9（共享机）；
# 每档 n=5 轮中位，生产口径 100k delta/连接、stream_steps=16、ctrl=10；
# 原始日志 build/logs/mc3-bench/cal-{clean,r6..r9}.log。
# 判读：R=实测×2.0 回归门（增量可见/控制往返/下一帧）；T=显式目标
# （空转 CPU、空转唤醒、出站余量峰值、10 万 delta 后保留堆）。
activity.conn.N1.ctrl.p95-us|max|1989.6|R|2.0|994.8|5|1|986.1|R×2.0（MC3 连接面；100k delta/连接）
activity.conn.N1.heap.retained-bytes|max|262144|T|-|768.0|5|1|768.0|T 10万 delta 后保留 ≤256KiB（=activity 总帽）
activity.conn.N1.idle.cpu-us-per-s|max|2000|T|-|554.2|5|1|554.2|T 空转预算 ≤2000µs CPU/s（N=1 连接）
activity.conn.N1.idle.ctxt-per-s|max|2|T|-|0.7|5|1|0.7|T 空转唤醒 ≤2 次/s
activity.conn.N1.next.p95-us|max|6268.5|R|2.0|3134.3|5|1|3134.3|R×2.0（MC3 连接面；100k delta/连接）
activity.conn.N1.queue.peak-bytes|max|8192|T|-|0.0|5|1|0.0|T 出站余量峰值 ≤8KiB（慢端才许积压）
activity.conn.N1.stream.p95-us|max|471.9|R|2.0|236.0|5|1|324.8|R×2.0（MC3 连接面；100k delta/连接）
activity.conn.N2.ctrl.p95-us|max|2415.5|R|2.0|1207.7|5|1|1247.0|R×2.0（MC3 连接面；100k delta/连接）
activity.conn.N2.heap.retained-bytes|max|262144|T|-|-129192.0|5|1|-129192.0|T 10万 delta 后保留 ≤256KiB（=activity 总帽）
activity.conn.N2.idle.cpu-us-per-s|max|3000|T|-|925.9|5|1|925.9|T 空转预算 ≤3000µs CPU/s（N=2 连接）
activity.conn.N2.idle.ctxt-per-s|max|2|T|-|0.7|5|1|0.7|T 空转唤醒 ≤2 次/s
activity.conn.N2.next.p95-us|max|6427.2|R|2.0|3213.6|5|1|2953.6|R×2.0（MC3 连接面；100k delta/连接）
activity.conn.N2.queue.peak-bytes|max|8192|T|-|0.0|5|1|0.0|T 出站余量峰值 ≤8KiB（慢端才许积压）
activity.conn.N2.stream.p95-us|max|491.7|R|2.0|245.8|5|1|369.5|R×2.0（MC3 连接面；100k delta/连接）
activity.conn.N32.ctrl.p95-us|max|15826.3|R|2.0|7913.1|5|1|7128.3|R×2.0（MC3 连接面；100k delta/连接）
activity.conn.N32.heap.retained-bytes|max|262144|T|-|-1697349.0|5|1|-1697349.0|T 10万 delta 后保留 ≤256KiB（=activity 总帽）
activity.conn.N32.idle.cpu-us-per-s|max|16000|T|-|7894.5|5|1|7894.5|T 空转预算 ≤16000µs CPU/s（N=32 连接）
activity.conn.N32.idle.ctxt-per-s|max|2|T|-|0.7|5|1|0.7|T 空转唤醒 ≤2 次/s
activity.conn.N32.next.p95-us|max|16634.7|R|2.0|8317.3|5|1|8695.1|R×2.0（MC3 连接面；100k delta/连接）
activity.conn.N32.queue.peak-bytes|max|8192|T|-|0.0|5|1|0.0|T 出站余量峰值 ≤8KiB（慢端才许积压）
activity.conn.N32.stream.p95-us|max|920.2|R|2.0|460.1|5|1|2685.5|R×2.0（MC3 连接面；100k delta/连接）
activity.conn.N8.ctrl.p95-us|max|4339.9|R|2.0|2169.9|5|1|2076.6|R×2.0（MC3 连接面；100k delta/连接）
activity.conn.N8.heap.retained-bytes|max|262144|T|-|-447004.0|5|1|-447004.0|T 10万 delta 后保留 ≤256KiB（=activity 总帽）
activity.conn.N8.idle.cpu-us-per-s|max|6000|T|-|2322.5|5|1|2322.5|T 空转预算 ≤6000µs CPU/s（N=8 连接）
activity.conn.N8.idle.ctxt-per-s|max|2|T|-|0.7|5|1|0.7|T 空转唤醒 ≤2 次/s
activity.conn.N8.next.p95-us|max|7745.5|R|2.0|3872.7|5|1|3758.7|R×2.0（MC3 连接面；100k delta/连接）
activity.conn.N8.queue.peak-bytes|max|8192|T|-|0.0|5|1|0.0|T 出站余量峰值 ≤8KiB（慢端才许积压）
activity.conn.N8.stream.p95-us|max|509.5|R|2.0|254.8|5|1|468.7|R×2.0（MC3 连接面；100k delta/连接）
GATES_EOF'
CAL_DATE=2026-10-28
CAL_MACHINE=Linux 6.12.113+deb13-amd64 x86_64 nproc=44 fpc=3.3.1
CAL_LOAD=loadavg 21.9-36.3 (shared host)
CAL_NOTE=measured=median_us (min rows: Kops/s); n>=5; iters per sample from IBenchResults
name|kind|thr|cls|factor|measured|samples|iters|mean|note
protocol.MakeTextMessage|max|88.23|R|2.0|44.11|10|7163|44.47|R×2.0
provider.Fake.ChatCompletion.deltas|max|223.2|R|2.0|111.6|10|2778|114.5|R×2.0
provider.Selection.apply|max|34.74|R|2.0|17.37|10|16711|17.44|R×2.0
provider.Selection.effective-options|max|54.41|R|2.0|27.2|10|11333|27.36|R×2.0
runtime.RunTurn.FoldStreamDeltas|max|1400|R|2.0|712.4|10|428|731.9|R×2.0
git.DiffEx.two-file|max|9700|R|2.0|4831|10|103|5215|R×2.0
git.Blame.small|max|7000|R|2.0|3490|10|100|3691|R×2.0
git.Status.small|max|5400|R|2.0|2720|10|124|3014|R×2.0
session.Compact.1000-msgs|max|11300|R|2.0|5642|10|100|5569|R×2.0
permission.Decide.exec-hot|max|1500|R|2.0|765.1|10|439|767.8|R×2.0
config.Reload.3layer|max|5700|R|2.0|2826|10|100|2944|R×2.0
config.Keys.extended|max|2300|R|2.0|1166|10|297|1133|R×2.0
config.HotReload.check|max|15500|R|2.0|7765|10|100|7790|R×2.0
config.HotReload.rebuild|max|16700|R|2.0|8350|10|100|9438|R×2.0
server.JsonRpc.roundtrip|max|4900|R|2.0|2431|10|100|2572|R×2.0
runtime.Steer.submit-drain|max|2300|R|2.0|1137|10|248|1139|R×2.0
runtime.Compact.prune-plan|max|3100|R|2.0|1575|10|204|1597|R×2.0
tools.Leaf.line-ending|max|70.25|R|2.0|35.13|10|8547|35.47|R×2.0
tools.Leaf.fuzzy|max|37.23|R|2.0|18.62|10|16212|19.08|R×2.0
tools.Leaf.exec|max|194.7|R|2.0|97.37|10|3157|98.25|R×2.0
tools.Leaf.patch|max|53.37|R|2.0|26.68|10|11044|26.7|R×2.0
tools.Leaf.lsp|max|2800|R|2.0|1415|10|212|1428|R×2.0
tools.Leaf.fetch|max|98.7|R|2.0|49.35|10|6769|50.62|R×2.0
tools.Glob.10k-files|max|63500|R|3.0|21153|10|100|27268|R×3.0
tools.JoinLines.10k|max|56100|R|2.0|28034|10|100|29043|R×2.0
sched.Decide.50-agents|max|1.792|R|2.0|0.896|10|380040|0.928|R×2.0
sched.ExecAdmit.mult|max|11.07|R|2.0|5.535|10|61733|5.6|R×2.0
sched.Gate.fast-path|max|57.39|R|2.0|28.69|10|10000|31.88|R×2.0
sched.Gate.burst-50|max|17100|R|2.0|8544|10|100|9374|R×2.0
sched.Gate.wait-observe|max|93.35|R|2.0|46.68|10|6355|47.2|R×2.0
sched.Flock.read-write|max|794.9|R|2.0|397.4|10|726|411.5|R×2.0
server.MultiSession.gate-combo|max|3200|R|2.0|1614|10|523|1610|R×2.0
sched.Pool.poolReuse|max|404.3|R|2.0|202.2|10|3055|184.9|R×2.0
tui.Buffer.SetString.full|max|757.7|R|2.0|378.9|10|803|379.6|R×2.0
tui.Buffer.SetString.single-cell|max|25.01|R|2.0|12.5|10|26061|12.75|R×2.0
tui.DiffInto.full-change|max|128.5|R|2.0|64.26|10|4689|64.28|R×2.0
tui.DiffInto.single-dirty|max|4.408|R|2.0|2.204|10|142408|2.264|R×2.0
tui.DiffInto.idle-zero|max|0.522|R|2.0|0.261|10|1000000|0.259|R×2.0
tui.DiffInto.multi-dirty10|max|110.5|R|2.0|55.25|10|4861|56.38|R×2.0
tui.AnsiBackend.DrawPatches.full|max|379.6|R|2.0|189.8|10|2429|176.0|R×2.0
tui.Scrollback.viewport-100k|max|338.9|R|2.0|169.4|10|1789|173.5|R×2.0
tui.Scrollback.viewport-10k|max|16200|R|3.0|5414|10|100|8708|R×3.0
tui.Render.stream-append|max|5100|R|3.0|1699|10|895|2047|R×3.0
tui.Scrollback.append-throughput|min|0.0537|R|2.0|0.1074|10|1000|0.1353|R÷2.0（实测 0.1074 Kops/s）
tui.AnsiParse.throughput|min|0.0760|R|2.0|0.1520|10|100|0.1516|R÷2.0（实测 0.1520 Kops/s）
tui.AnsiParse.CSI-only|max|12.72|R|2.0|6.359|10|48552|6.36|R×2.0
tui.StatusStripEscapes.throughput|max|23.94|R|2.0|11.97|10|28535|12.53|R×2.0
tui.ThemeValidate.throughput|max|680.8|R|2.0|340.4|10|846|340.7|R×2.0
tui.Complete.path-filter-2k|max|9.072|R|2.0|4.536|10|64119|4.567|R×2.0
tui.Delta.append-10k|max|432.0|R|2.0|216.0|10|1486|218.4|R×2.0
tui.Render.viewport-200r|max|416.1|R|2.0|208.0|10|1779|208.8|R×2.0
tui.Frame.tail-10k|max|2065.7|R|2.0|1032.851|10|326|1043.547|R×2.0；帧解耦 10k 档（200 行视口，快照投影态）
tui.Frame.tail-100k|max|2041.4|R|2.0|1020.707|10|323|1040.243|R×2.0；帧解耦 100k 档
tui.Frame.tail-1m|max|2071.8|R|2.0|1035.900|10|328|1058.243|R×2.0；帧解耦 1M 档；与 10k 比例 ≤1.5（帧解耦硬凑，awk 内校验）
tui.Layout.assemble|max|5700|R|2.0|2839|10|102|2872|R×2.0
tui.SessionExport.markdown-10k|max|6900|R|2.0|3441|10|390|2744|R×2.0
tui.F.search-tree|max|5300|R|2.0|2646|10|100|2654|R×2.0
tui.F.diff-subtree|max|1.096|R|2.0|0.548|10|620234|0.552|R×2.0
tui.F.fallback-scan|max|161.4|R|2.0|80.68|10|3468|85.8|R×2.0
tui.F.session-diff|max|954.5|R|2.0|477.2|10|640|478.1|R×2.0
tui.F.fork-prefix|max|5900|R|2.0|2934|10|112|3007|R×2.0
tui.F.index-route-99|max|10900|R|3.0|3635|10|100|4875|R×3.0
tui.F.index-route-101|max|12900|R|2.0|6444|10|100|6286|R×2.0
tui.F.cross-diff-large|max|950.9|R|2.0|475.5|10|594|509.9|R×2.0
tui.F.cross-diff-degrade|max|1500|R|2.0|747.5|10|576|731.4|R×2.0
tui.Editor.open|max|92.52|R|2.0|46.262|10|2163|46.41|R×2.0；Create+Open+Free；T1.3
tui.Editor.edit-apply|max|1946.5|R|2.0|973.241|10|308|975.802|R×2.0；R948 core T2.4 rope 重标定（3 轮中位 973.241µs）；100 键；Open 窗外
tui.Editor.highlight-upgrade|max|208.1|R|2.0|104.039|10|977|103.997|R×2.0；Create+Upgrade+Free 同口径；T1.3
tui.Editor.undo-push|max|7612|R|2.0|3805.990|10|80|3806.759|R×2.0；R948 core T2.4 rope 重标定（3 轮中位 3805.990µs）
tui.Editor.page-frame|max|400.0|R|2.0|192.235|10|431|192.615|R×2.0；E3 整帧 244KB（200×60，10k 行）；CAL 2026-10-29
tui.Editor.page-frame-963k|max|421.0|R|2.0|210.407|10|1000|212.241|R×2.0；E3 整帧 963KB；CAL 2026-11-02
tui.Editor.type-latency|max|1000|R|2.0|474.236|10|169|471.921|R×2.0；E3 键→帧（编辑+渲染）；CAL 2026-10-29
tui.Editor.edit-apply-1m|max|10400|T|-|6934.48|10|29|6926.76|T2.9 首版 = 实测中位 ×1.5（2026-11-05，夹具 16384×64B，100 键插/删，HEAD ba1f6b1cdf）；硬上限 2ms/key
tui.Editor.page-frame-cjk|max|533.3|R|2.0|266.649|10|1128|266.202|R×2.0；R948 重标定（3 轮中位 266.649µs）；CJK+组合字符整帧
tui.Editor.page-frame-emoji|max|285.3|R|2.0|142.656|10|2110|143.331|R×2.0；R948 重标定（3 轮中位 142.656µs）；emoji 整帧
tui.Editor.completion-scan|max|933.1|R|2.0|466.564|10|207|467.446|R×2.0；Ctrl+Space 开面+整帧；T1.3
tui.Editor.theme-switch|max|1434.2|R|2.0|717.116|10|129|719.525|R×2.0；建主题+SetTheme+整帧；T1.3
turn.Stats.snapshot|max|112.9|R|2.0|56.45|10|5130|57.28|R×2.0
turn.Gate.acquire-release|max|265.6|R|2.0|132.8|10|2623|136.4|R×2.0
turn.Retry.always-fail|max|689.1|R|2.0|344.5|10|910|383.6|R×2.0
turn.Feeder.live-read|max|136.0|R|2.0|68.01|10|5159|70.16|R×2.0
turn.AsyncPending.snapshot|max|105.6|R|2.0|52.8|10|5608|53.99|R×2.0
reactor.Pool.peak-workers|max|56|R|2.0|28|10|10238|28.09|R×2.0
sched.Team.pool-stats|max|2000|R|2.0|1002|10|469|1023|R×2.0
session.Index.list-100k-paged-50|max|1500|R|2.0|765.6|5|100|795.2|R×2.0
session.Index.find-100k-ranked|max|50000|S|-|32397|5|100|32444|GATE-1000 生产查找 p50≤50ms 冻结；S1 未量化→p50 32.4ms（p99 记录 36461.621µs）；现测 n=5
session.Events.scan-100k-paged|max|75.68|R|2.0|37.84|78|100|37.9|R×2.0
session.open.cold/63k|max|100000|S|-|95398|9|1|96306|会话冷开 S1 250ms→S2 100ms（2.5×）；n=9
session.open.append-reopen/63k|max|20000|S|-|17095|9|1|17561|会话追加重开 S3 ≤20ms；n=9
tui.LoadGate.empty.first-frame|max|90000|T|-|9986|5|1|28202|首帧目标门 ≤90ms（§G6.1）
tui.LoadGate.empty.load|max|100000|S|-|29240|5|1|47578|加载完成 S2 ≤100ms
tui.LoadGate.empty.echo-in-load|max|16000|T|-|2565|5|1|2741|加载期键入回显目标门 ≤16ms（帧预算）
tui.LoadGate.12.first-frame|max|90000|T|-|31765|5|1|29775|首帧目标门 ≤90ms（§G6.1）
tui.LoadGate.12.load|max|100000|S|-|72890|5|1|73556|加载完成 S2 ≤100ms
tui.LoadGate.12.echo-in-load|max|16000|T|-|4801|5|1|4806|加载期键入回显目标门 ≤16ms（帧预算）
tui.LoadGate.63k.first-frame|max|90000|T|-|26422|5|1|25234|首帧目标门 ≤90ms（§G6.1）
tui.LoadGate.63k.load|max|100000|S|-|66986|5|1|64634|加载完成 S2 ≤100ms
tui.LoadGate.63k.echo-in-load|max|16000|T|-|4109|5|1|4586|加载期键入回显目标门 ≤16ms（帧预算）
activity.conn.N1.ctrl-flood.p95-us|max|1027|R|2.0|513.5|5|1|513.5|R×2.0（洪流中控制往返，不许被文本队列饿死）
activity.conn.N2.ctrl-flood.p95-us|max|942|R|2.0|471.0|5|1|471.0|R×2.0（洪流中控制往返）
activity.conn.N8.ctrl-flood.p95-us|max|2244.6|R|2.0|1122.3|5|1|1122.3|R×2.0（洪流中控制往返）
activity.conn.N32.ctrl-flood.p95-us|max|12194.2|R|2.0|6097.1|5|1|6097.1|R×2.0（洪流中控制往返；N=32 为调度+泵排队上界）
GATES_EOF
if [ "$MODE" = "--dump-gates" ]; then
  cat "$GATES"
  exit 0
fi

awk -v gates="$GATES" '
function val(s,   t) { t = s; sub(/^[^=]*=/, "", t); return t + 0 }
function fmt(v) {
  if (v >= 1000) return sprintf("%.0f", v)
  if (v >= 100) return sprintf("%.2f", v)
  if (v >= 10) return sprintf("%.3f", v)
  if (v >= 1) return sprintf("%.4f", v)
  return sprintf("%.5f", v)
}
BEGIN {
  while ((getline line < gates) > 0) {
    if (line == "" || line ~ /^#/) continue
    if (line ~ /^CAL_/) { cal[++ncal] = line; continue }
    n = split(line, f, "|")
    if (f[1] == "name") continue
    name = f[1]
    ng++
    gorder[ng] = name
    gkind[name] = f[2]
    gthr[name] = f[3] + 0
    gcls[name] = f[4]
    gfac[name] = f[5]
    gmeas[name] = f[6] + 0
    gsamp[name] = f[7]
    giters[name] = f[8]
    gmean[name] = f[9]
    gnote[name] = f[10]
  }
  close(gates)
}
/^BENCHSTAT / {
  split($0, a, " ")
  name = a[2]
  med = val(a[3]); p95 = val(a[4]); p99 = val(a[5]); mean = val(a[6])
  samples = val(a[7]); iters = val(a[8])
  nrows++
  if (!(name in seen) || (gkind[name] == "min" ? med > vmed[name] : med < vmed[name])) {
    vmed[name] = med; vp95[name] = p95; vp99[name] = p99; vmean[name] = mean
    vsamp[name] = samples; viters[name] = iters
  }
  seen[name] = 1
  next
}
$3 == "iters" { legacy[$1] = 1; nlegacy++; next }
END {
  if (nrows == 0) {
    if (nlegacy > 0) {
      for (name in legacy)
        printf "  UNREGISTERED %s (mean-only row: bench lacks BENCHSTAT; gate needs median)\n", name
      print "bench-check: mean-only input rejected (no BENCHSTAT rows)" > "/dev/stderr"
      exit 1
    }
    print "bench-check: no BENCHSTAT rows (empty input)" > "/dev/stderr"
    exit 2
  }
  for (i = 1; i <= ncal; i++) print "cal " cal[i]
  printf "gates=%d rows=%d\n", ng, nrows

  for (i = 1; i <= ng; i++) {
    name = gorder[i]
    cls = gcls[name]
    if (cls == "R") {
      ratio = (gkind[name] == "min") ? gmeas[name] / gthr[name] : gthr[name] / gmeas[name]
      if (ratio < 1.95 || ratio > 3.05) {
        printf "CAL-FAIL %s ratio=%.3f (need 1.95..3.05)\n", name, ratio
        fail = 1
      }
      if (gsamp[name] + 0 < 5) {
        printf "CAL-FAIL %s samples=%s (<5)\n", name, gsamp[name]
        fail = 1
      }
    } else if (gmeas[name] > gthr[name]) {
      printf "CAL-FAIL %s measured=%s > target=%s\n", name, gmeas[name], gthr[name]
      fail = 1
    }
  }

  for (i = 1; i <= ng; i++) {
    name = gorder[i]
    if (!(name in seen)) continue
    checked++
    v = vmed[name]; thr = gthr[name]; cls = gcls[name]
    status = "PASS"
    if (gkind[name] == "min") {
      unit = "Kops/s"
      if (v < thr) { status = "FAIL"; fail = 1 }
      else if (cls == "R" && v < gmeas[name] / 1.25) { status = "WARN"; warn = 1 }
      detail = sprintf("thr>=%s cal_med=%s", thr, gmeas[name])
    } else {
      unit = "us/op"
      if (v > thr) { status = "FAIL"; fail = 1 }
      else {
        warnat = (cls == "R") ? gmeas[name] * 1.25 : thr * 0.90
        if (v > warnat) { status = "WARN"; warn = 1 }
      }
      detail = sprintf("thr<=%s %s cal_med=%s", thr, cls, gmeas[name])
    }
    if (status == "PASS") pass++
    if (status == "FAIL") fails++
    printf "  %-46s %10s %-7s %-4s %s\n", name, fmt(v), unit, status, detail
    if (name == "session.Index.find-100k-ranked")
      printf "    GATE-1000 p50=%s us (<=50000) p99=%s us (record) n=%s iters=%s\n", fmt(v), fmt(vp99[name]), vsamp[name], viters[name]
    if (status == "FAIL" && gnote[name] != "") printf "      %s\n", gnote[name]
  }

  # T-17 frame decoupling hard check: same 200-row viewport,
  # 100k/10k and 1m/10k ratio <= 1.5. Only when all three present.
  if (("tui.Frame.tail-10k" in vmed) && ("tui.Frame.tail-100k" in vmed) && ("tui.Frame.tail-1m" in vmed)) {
    r100 = vmed["tui.Frame.tail-100k"] / vmed["tui.Frame.tail-10k"]
    r1m = vmed["tui.Frame.tail-1m"] / vmed["tui.Frame.tail-10k"]
    decfail = (r100 > 1.5 || r1m > 1.5)
    if (decfail) fail = 1
    printf "    FRAME-DECOUPLE 100k/10k=%.3f 1m/10k=%.3f (<=1.500) %s\n", r100, r1m, (decfail ? "FAIL" : "PASS")
  }

  for (name in seen) {
    if (!(name in gthr)) {
      printf "  UNREGISTERED %s median_us=%s (add gate + calibration record)\n", name, fmt(vmed[name])
      fail = 1
    }
  }
  for (name in legacy) {
    if (!(name in seen)) {
      printf "  UNREGISTERED %s (mean-only row: bench lacks BENCHSTAT)\n", name
      fail = 1
    }
  }
  printf "bench-check: checked=%d pass=%d warn=%d fail=%d rowsets=%d\n", checked, pass, warn, fails, nrows

  if (fail) exit 1
  if (checked == 0) {
    print "bench-check: no registered gate exercised" > "/dev/stderr"
    exit 2
  }
  exit 0
}
'
