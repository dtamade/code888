#!/usr/bin/env python3
"""Probe: does a same-mtime app-source rewrite bypass Make's timestamp fast path?

Reproduces a disposable Makefile fixture (same shape as tests/tooling/test_closure_admission.py)
and answers one question: with core stable, does rewriting a source after a successful link,
while restoring its mtime, produce a stale binary on the next make?
"""
import os, shutil, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
temp = tempfile.TemporaryDirectory(prefix='probe-make-bypass-', dir=ROOT / 'build')
root = Path(temp.name)
shutil.copy2(ROOT / 'Makefile', root / 'Makefile')
(root / 'scripts').mkdir()
for name in ('dep-closure.sh', 'uses-graph.sh', 'build-inc.sh', 'compile-pas.sh'):
    shutil.copy2(ROOT / 'scripts' / name, root / 'scripts' / name)
for d in ('src', 'tests', 'benchmarks', 'programs', 'examples', 'probes'):
    (root / d).mkdir()
    for source in (ROOT / d).rglob('*'):
        if source.suffix == '.lpr' or (source.suffix == '.pas' and d == 'examples'):
            dest = root / source.relative_to(ROOT)
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_text('program fixture; uses code888.fixture; begin end.\n')
shutil.copy2(ROOT / 'src/code888.version.pas', root / 'src/code888.version.pas')
shutil.copy2(ROOT / 'NEXTPAS_CORE.rev', root / 'NEXTPAS_CORE.rev')
(root / 'src/code888.fixture.pas').write_text('unit code888.fixture; interface implementation end.\n')
for name in ('check-core.sh', 'gen-build-info.sh'):
    (root / 'scripts' / name).write_text('#!/bin/sh\nexit 0\n')
# compile facade is observable and writes the target
(root / 'scripts/compile-pas.sh').write_text(
    '#!/bin/sh\n'
    'printf "%s\\n" "$*" >> compile-invocations\n'
    'out="$2"; src="$3"\n'
    'cat "$src" > "$out"; chmod +x "$out"\n')

env = os.environ.copy()
env.pop('MAKEFLAGS', None); env.pop('MAKEOVERRIDES', None)
env['BUILD'] = str(root / 'build')

def make(targets=('code888',)):
    r = subprocess.run(['make', '--no-print-directory', *targets], cwd=root, text=True,
                       capture_output=True, timeout=120, env=env)
    print(f'  make {targets} rc={r.returncode} stdout={r.stdout!r} stderr={r.stderr!r}')
    return r

entry = root / 'programs/code888.lpr'
inv = root / 'compile-invocations'

entry.write_text('program p; const V = 1; begin WriteLn(V); end.\n')
first = make()
print('first rc=', first.returncode, 'calls=', inv.read_text().count('\n') if inv.exists() else 0)
st = entry.stat()
entry.write_text('program p; const V = 2; begin WriteLn(V); end.\n')
os.utime(entry, ns=(st.st_atime_ns, st.st_mtime_ns))
if inv.exists(): inv.unlink()
second = make()
calls = inv.read_text().count('\n') if inv.exists() else 0
print('second rc=', second.returncode, 'compile calls=', calls)
print('STALE' if calls == 0 else 'REBUILT')
print('second stdout:', second.stdout.strip()[:400])
temp.cleanup()
