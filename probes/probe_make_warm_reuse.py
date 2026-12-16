#!/usr/bin/env python3
"""Probe: with an unchanged tree, does a second make reach compile-pas (i.e. is the
fast path really the facade's fingerprint SKIP, not Make's timestamp rule)?"""
import os, shutil, subprocess, tempfile
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
temp = tempfile.TemporaryDirectory(prefix='probe-make-warm-', dir=ROOT / 'build')
root = Path(temp.name)
shutil.copy2(ROOT / 'Makefile', root / 'Makefile')
(root / 'scripts').mkdir()
for n in ('dep-closure.sh', 'uses-graph.sh', 'build-inc.sh', 'compile-pas.sh'):
    shutil.copy2(ROOT / 'scripts' / n, root / 'scripts' / n)
for d in ('src','tests','benchmarks','programs','examples','probes'):
    (root / d).mkdir()
    for s in (ROOT / d).rglob('*'):
        if s.suffix == '.lpr' or (s.suffix == '.pas' and d == 'examples'):
            dest = root / s.relative_to(ROOT); dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_text('program fixture; uses code888.fixture; begin end.\n')
shutil.copy2(ROOT / 'src/code888.version.pas', root / 'src/code888.version.pas')
shutil.copy2(ROOT / 'NEXTPAS_CORE.rev', root / 'NEXTPAS_CORE.rev')
(root / 'src/code888.fixture.pas').write_text('unit code888.fixture; interface implementation end.\n')
for n in ('check-core.sh','gen-build-info.sh'):
    (root / 'scripts' / n).write_text('#!/bin/sh\nexit 0\n')
(root / 'scripts/compile-pas.sh').write_text(
    '#!/bin/sh\nprintf "%s\\n" "$*" >> compile-invocations\n'
    'out="$2"; src="$3"; cat "$src" > "$out"; chmod +x "$out"\n')
env = os.environ.copy(); env.pop('MAKEFLAGS', None); env.pop('MAKEOVERRIDES', None)
env['BUILD'] = str(root / 'build')
entry = root / 'programs/code888.lpr'; inv = root / 'compile-invocations'
entry.write_text('program p; const V = 1; begin WriteLn(V); end.\n')

def make():
    r = subprocess.run(['make','--no-print-directory','code888'], cwd=root, text=True,
                       capture_output=True, timeout=120, env=env)
    calls = inv.read_text().count('\n') if inv.exists() else 0
    print(f'rc={r.returncode} facade_calls_total={calls} stdout_len={len(r.stdout)}')
    return r
make(); make()
if inv.exists(): inv.unlink()
r = make()
print('third (no changes) reached facade:', inv.exists())
temp.cleanup()
