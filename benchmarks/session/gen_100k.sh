#!/usr/bin/env sh
# Y-T6 十万行夹具复现脚本（落仓内可复现）。
# 生成：slim index-100k.json + 同条目同序 index-100k.jsonl + 100k 行 WAL，各一。
# 条目形与 bench_session_index.lpr 运行时夹具逐字节同源（6 键 slim；
# id/title/UpdatedAt 倒序/WAL 行形一致），S5 对齐（此前全形 json 与实测 slim
# 脱节）。slim 约 14MB（core JSON DOM 16MB 上限内，json 兼容路可解析）；
# jsonl 无尾换行（S2 写盘约定）。
# 用法：sh benchmarks/session/gen_100k.sh [outdir]
# 默认输出 benchmarks/session/fixtures/（.gitignore 忽略，不进仓）。
# 复现验证（2026-10-14）：0.8s 生成三文件；index-100k.jsonl 100k 行无尾换行
# （wc -l 99999），entries 与 jsonl 行逐一同一（100k 全对），events 100k 行，
# index-100k.json 14MB 级（core JSON DOM 16MB 上限内）；输出目录保持忽略。
set -u
OUT="${1:-benchmarks/session/fixtures}"
mkdir -p "$OUT"
python3 - "$OUT" <<'PY'
import json, sys
out = sys.argv[1]
n = 100000
lines = []
for i in range(n):
    sid = 's-bench-%06d' % i
    if i % 100 == 0:
        title = 'benchmark alpha target %d' % i
    else:
        title = 'bench note %d' % i
    lines.append('{"id":"%s","title":"%s",'
        '"event_count":1,"message_count":1,'
        '"updated_at":"2026-10-14T00:00:00.%06d","hidden":false}'
        % (sid, title, n - i))
with open(out + '/index-100k.jsonl', 'w', encoding='utf-8') as f:
    f.write('\n'.join(lines))
# .json 信封手拼（条目与 jsonl 逐字节同源；2026-10-14 cmp 实测：
# 本脚本三文件与 bench 运行时夹具逐字节一致，
# index-100k.json/jsonl 对现网 fixture 均为 BYTE_IDENTICAL）。
with open(out + '/index-100k.json', 'w', encoding='utf-8') as f:
    f.write('{"version":1,"entries":[' + ','.join(lines) + ']}')
with open(out + '/events-100k.jsonl', 'w', encoding='utf-8') as f:
    for i in range(1, n + 1):
        f.write(json.dumps({'seq': i, 'kind': 'user',
            'text': 'bench event line %d payload padding abcdefghijklmnopqrstuvwxyz' % i},
            ensure_ascii=False) + '\n')
print('gen_100k: wrote %s/index-100k.json + %s/index-100k.jsonl + %s/events-100k.jsonl (100k each)' % (out, out, out))
PY
