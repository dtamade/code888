#!/usr/bin/env python3
"""Run the shipped Makefile and closure generator in disposable source fixtures."""
import hashlib
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class ClosureAdmissionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='closure-admission-', dir=ROOT / 'build')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        shutil.copy2(ROOT / 'Makefile', self.root / 'Makefile')
        (self.root / 'scripts').mkdir()
        for name in ('dep-closure.sh', 'uses-graph.sh', 'build-inc.sh'):
            shutil.copy2(ROOT / 'scripts' / name, self.root / 'scripts' / name)
        # The full production Makefile discovers every compiler entry point.
        # Minimal bodies keep the test focused on admission and dependency generation.
        for directory in ('src', 'tests', 'benchmarks', 'programs', 'examples', 'probes'):
            (self.root / directory).mkdir()
            for source in (ROOT / directory).rglob('*'):
                if source.suffix == '.lpr' or (source.suffix == '.pas' and directory == 'examples'):
                    dest = self.root / source.relative_to(ROOT)
                    dest.parent.mkdir(parents=True, exist_ok=True)
                    dest.write_text('program fixture; uses code888.fixture; begin end.\n')
        shutil.copy2(ROOT / 'src/code888.version.pas', self.root / 'src/code888.version.pas')
        shutil.copy2(ROOT / 'NEXTPAS_CORE.rev', self.root / 'NEXTPAS_CORE.rev')
        self.unit = self.root / 'src/code888.fixture.pas'
        self.unit.write_text('unit code888.fixture; interface implementation end.\n')
        # Only execution dependencies are replaced: a compile invocation is observable.
        for name in ('check-core.sh', 'gen-build-info.sh'):
            (self.root / 'scripts' / name).write_text('#!/bin/sh\nexit 0\n')
        (self.root / 'scripts/compile-pas.sh').write_text(
            '#!/bin/sh\nprintf "%s\\n" "$*" >> compile-invocations\n')
        self.fragment = self.root / 'build/closures.mk'
        self.invocations = self.root / 'compile-invocations'

    def make_env(self, env=None):
        run_env = (os.environ.copy() if env is None else env.copy())
        # An outer `make BUILD=... check-modules` propagates command-line
        # overrides through MAKEFLAGS; keep this disposable fixture isolated.
        run_env.pop('MAKEFLAGS', None)
        run_env.pop('MAKEOVERRIDES', None)
        run_env['BUILD'] = str(self.root / 'build')
        return run_env

    def make(self, target='code888', env=None):
        targets = target if isinstance(target, (list, tuple)) else [target]
        result = subprocess.run(['make', '--no-print-directory', *targets],
                                cwd=self.root, text=True, capture_output=True, timeout=60,
                                env=self.make_env(env))
        print(f'fixture make {targets} rc={result.returncode}\n{result.stdout}{result.stderr}', flush=True)
        return result

    def seed(self):
        result = self.make()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(self.invocations.exists(), 'normal build reaches compile facade')
        text = self.fragment.read_text()
        self.assertIn('CLOSURE_code888 :=', text)
        self.assertIn('src/code888.fixture.pas', text)
        self.invocations.unlink()
        return self.fragment.read_bytes()

    def break_dependency(self):
        self.unit.write_text('unit code888.fixture; interface uses code888.absent; implementation end.\n')
        # Ensure Make notices the refresh even on filesystems with coarse timestamps.
        if self.fragment.exists():
            ns = self.unit.stat().st_mtime_ns - 2_000_000_000
            os.utime(self.fragment, ns=(ns, ns))

    def core_source_fixture(self):
        shutil.copy2(ROOT / 'scripts' / 'compile-pas.sh', self.root / 'scripts' / 'compile-pas.sh')
        repo = self.root / 'core-repo'
        core = repo / 'core'
        (core / 'src').mkdir(parents=True)
        subprocess.run(['git', 'init', '-q'], cwd=repo, check=True)
        subprocess.run(['git', 'config', 'user.name', 'Build Fixture'], cwd=repo, check=True)
        subprocess.run(['git', 'config', 'user.email', 'build-fixture@example.invalid'],
                       cwd=repo, check=True)
        (core / '.git').mkdir()
        (core / '.git/mimocode-project-id').write_text('fixture marker\n')
        subprocess.run(['git', 'commit', '--allow-empty', '-qm', 'core baseline'],
                       cwd=core, check=True)

        unit = core / 'src/nextpas.core.fixture_untracked.pas'
        include = core / 'src/fixture extra.inc'
        include.write_text('const CoreFixtureRevision = 1;\n')
        (repo / '.git/info/exclude').write_text('/core/src/fixture extra.inc\n')
        unit.write_text('''unit nextpas.core.fixture_untracked;
interface
const CoreFixtureUnitRevision = 1;
{$I "fixture extra.inc"}
implementation
end.
''')
        app_source = self.root / 'tests/server/test_acp.lpr'
        app_source.write_text('''program test_acp_fixture;
uses code888.fixture, nextpas.core.fixture_untracked;
begin
  WriteLn(CoreFixtureUnitRevision, ':', CoreFixtureRevision);
end.
''')
        binary = self.root / 'build/bin/test_acp'
        (self.root / 'build/lib').mkdir(parents=True, exist_ok=True)
        return repo, core, unit, include, app_source, binary, str(binary)

    def assert_core_fixture_output(self, binary, expected):
        result = subprocess.run([binary], text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), expected)

    def recording_fpc(self, core, path=None, *, commit=False):
        # Real compiler, deterministic barrier: edit only after the link succeeded
        # and before compile-pas can sample the inputs for sealing.
        real_fpc = shutil.which('fpc')
        self.assertIsNotNone(real_fpc)
        wrapper = self.root / 'compiler' / 'fpc'
        wrapper.parent.mkdir()
        log = self.root / 'linked-values'
        wrapper.write_text(r'''#!/usr/bin/env python3
import os
from pathlib import Path
import subprocess
import sys

args = sys.argv[1:]
fpc = os.environ['FIXTURE_FPC']
if '-iV' in args:
    os.execv(fpc, [fpc, *args])
subprocess.run([fpc, *args], check=True)
out = next(a[2:] for a in args if a.startswith('-o'))
value = subprocess.check_output([out], timeout=10)
log = Path(os.environ['FIXTURE_LOG'])
first = not log.exists()
with log.open('ab') as stream:
    stream.write(value)
if os.environ.get('FIXTURE_FAIL') == 'compiler':
    raise SystemExit(73)
if first and os.environ['FIXTURE_EDIT']:
    path = Path(os.environ['FIXTURE_EDIT'])
    old = path.stat()
    path.write_text(path.read_text().replace(' = 1;', ' = 2;'))
    # A checkout may preserve timestamps; a retry must not trust rejected PPUs.
    os.utime(path, ns=(old.st_atime_ns, old.st_mtime_ns))
    if os.environ['FIXTURE_COMMIT'] == '1':
        subprocess.run(['git', '-C', os.environ['NEXTPAS_CORE'], 'commit', '-qm',
                        'advance core during compilation', '--', str(path)], check=True)
''')
        wrapper.chmod(0o755)
        return dict(self.make_env(), PATH=str(wrapper.parent) + os.pathsep + os.environ['PATH'],
                    NEXTPAS_CORE=str(core), FIXTURE_FPC=real_fpc, FIXTURE_LOG=str(log),
                    FIXTURE_EDIT=str(path or ''), FIXTURE_COMMIT=str(int(commit))), log

    def compile_fixture(self, env, source, binary, *inputs, force=False):
        cmd = ['sh', 'scripts/compile-pas.sh']
        if force:
            cmd.append('--force')
        cmd.extend([binary.name, binary, source, '-FUbuild/lib', '-Fusrc',
                    '-Fu' + env['NEXTPAS_CORE'] + '/src', '-Fibuild/generated'])
        if inputs:
            cmd.extend(['--', *inputs])
        return subprocess.run(cmd, cwd=self.root, env=env, text=True,
                              capture_output=True, timeout=60)

    def test_app_entry_drift_rejects_first_link_and_recovers(self):
        _, core, _, _, source, binary, _ = self.core_source_fixture()
        source.write_text('program app_revision; const AppRevision = 1; '
                          'begin WriteLn(AppRevision); end.\n')
        old = source.stat()
        env, log = self.recording_fpc(core, source)
        # Direct probe callers do not necessarily pass a separator or a source list.
        raced = self.compile_fixture(env, source, binary)
        self.assertEqual(log.read_text().splitlines(), ['1'])
        self.assertIn('AppRevision = 2;', source.read_text())
        self.assertEqual((source.stat().st_size, source.stat().st_mtime_ns),
                         (old.st_size, old.st_mtime_ns))
        self.assertNotEqual(raced.returncode, 0, 'accepted the old program under the new source hash')
        self.assertIn('application inputs changed', raced.stderr)
        for directory in (binary.parent, self.root / 'build/.fingerprints', self.root / 'build/lib'):
            self.assertEqual(list(directory.iterdir()), [])
        recovered = self.compile_fixture(env, source, binary)
        self.assertEqual(recovered.returncode, 0, recovered.stderr)
        self.assert_core_fixture_output(binary, '2')
        stable = self.compile_fixture(env, source, binary)
        self.assertEqual(stable.returncode, 0, stable.stderr)
        self.assertIn('SKIP test_acp', stable.stdout)
        self.assertEqual(log.read_text().splitlines(), ['1', '2'])

    def test_app_include_drift_preserves_make_outputs_and_rebuilds_old_ppu(self):
        _, core, _, _, source, binary, target = self.core_source_fixture()
        include = self.unit.with_suffix('.inc')
        include.write_text('const AppRevision = 1;\n')
        self.unit.write_text('unit code888.fixture; interface\n'
                             '{$I code888.fixture.inc}\nimplementation end.\n')
        source.write_text('program app_revision; uses code888.fixture;\n'
                          'begin WriteLn(AppRevision); end.\n')
        first = self.make([target, f'NEXTPAS_CORE={core}'])
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assertIn('src/code888.fixture.inc', first.stdout)
        self.assert_core_fixture_output(binary, '1')
        lib = self.root / 'build/lib'
        fp = self.root / 'build/.fingerprints/test_acp.fp'
        self.assertTrue((lib / 'code888.fixture.ppu').is_file())
        accepted = self.accepted_files(binary, fp, lib)
        # Re-link for an entry edit, then change only the include behind the warm PPU.
        source.write_text(source.read_text().replace('WriteLn(AppRevision)',
                                                    "WriteLn('new:', AppRevision)"))
        before = include.stat().st_mtime_ns
        env, log = self.recording_fpc(core, include)
        raced = self.make(target, env)
        self.assertEqual(log.read_text().splitlines(), ['new:1'])
        self.assertIn('AppRevision = 2;', include.read_text())
        self.assertEqual(include.stat().st_mtime_ns, before)
        self.assertNotEqual(raced.returncode, 0, 'Make accepted a raced include')
        self.assertIn('application inputs changed', raced.stderr)
        self.assertEqual(self.accepted_files(binary, fp, lib), accepted)
        recovered = self.make(target, env)
        self.assertEqual(recovered.returncode, 0, recovered.stderr)
        self.assert_core_fixture_output(binary, 'new:2')
        stable = self.make(target, env)
        self.assertEqual(stable.returncode, 0, stable.stderr)
        self.assertNotIn('compile-pas.sh test_acp', stable.stdout)
        self.assertEqual(log.read_text().splitlines(), ['new:1', 'new:2'])

    def test_generated_buildinfo_drift_rejects_forced_link(self):
        _, core, _, _, source, binary, _ = self.core_source_fixture()
        inc = self.root / 'build/generated/code888.buildinfo.generated.inc'
        inc.parent.mkdir()
        inc.write_text('const AppRevision = 1;\n')
        self.unit.write_text('unit code888.fixture; interface\n'
                             '{$I code888.buildinfo.generated.inc}\nimplementation end.\n')
        source.write_text('program app_revision; uses code888.fixture; '
                          'begin WriteLn(AppRevision); end.\n')
        env, log = self.recording_fpc(core, inc)
        original = dict(env, FIXTURE_EDIT='')
        first = self.compile_fixture(original, source, binary, self.unit)
        self.assertEqual(first.returncode, 0, first.stderr)
        lib = self.root / 'build/lib'
        fp = self.root / 'build/.fingerprints/test_acp.fp'
        accepted = self.accepted_files(binary, fp, lib)
        log.unlink()
        raced = self.compile_fixture(env, source, binary, self.unit, force=True)
        self.assertEqual(log.read_text().splitlines(), ['1'])
        self.assertIn('AppRevision = 2;', inc.read_text())
        self.assertNotEqual(raced.returncode, 0, 'accepted a build identity changed during --force')
        self.assertIn('application inputs changed', raced.stderr)
        self.assertEqual(self.accepted_files(binary, fp, lib), accepted)
        recovered = self.compile_fixture(env, source, binary, self.unit)
        self.assertEqual(recovered.returncode, 0, recovered.stderr)
        self.assert_core_fixture_output(binary, '2')
        self.assertIn('SKIP test_acp', self.compile_fixture(env, source, binary, self.unit).stdout)
        self.assertEqual(log.read_text().splitlines(), ['1', '2'])

    def test_shared_ppu_reuse_is_bound_to_application_content(self):
        _, core, _, _, source, binary, _ = self.core_source_fixture()
        env, log = self.recording_fpc(core)
        self.unit.write_text('unit code888.fixture; interface const AppRevision = 1; '
                             'implementation end.\n')
        source.write_text('program app_revision; uses code888.fixture, nextpas.core.fixture_untracked; '
                          'begin WriteLn(AppRevision); end.\n')
        lib = self.root / 'build/lib'
        first = self.compile_fixture(env, source, binary, self.unit)
        self.assertEqual(first.returncode, 0, first.stderr)
        app_ppu = lib / 'code888.fixture.ppu'
        core_ppu = lib / 'nextpas.core.fixture_untracked.ppu'
        original = app_ppu.stat().st_ino, core_ppu.stat().st_ino
        other = binary.with_name('another')
        other_source = source.with_name('another.lpr')
        other_source.write_text(source.read_text().replace('app_revision', 'another'))
        second = self.compile_fixture(env, other_source, other, self.unit)
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertEqual((app_ppu.stat().st_ino, core_ppu.stat().st_ino), original)
        old = self.unit.stat()
        self.unit.write_text(self.unit.read_text().replace(' = 1;', ' = 2;'))
        os.utime(self.unit, ns=(old.st_atime_ns, old.st_mtime_ns))
        rebuilt = self.compile_fixture(env, source, binary, self.unit)
        self.assertEqual(rebuilt.returncode, 0, rebuilt.stderr)
        self.assert_core_fixture_output(binary, '2')
        self.assertEqual(core_ppu.stat().st_ino, original[1], 'stable core units stay reusable')
        self.assertEqual(log.read_text().splitlines(), ['1', '1', '2'])

    def test_undeclared_unit_cannot_seed_a_later_declared_build(self):
        _, core, _, _, source, binary, _ = self.core_source_fixture()
        env, log = self.recording_fpc(core)
        self.unit.write_text('unit code888.fixture; interface const AppRevision = 1; '
                             'implementation end.\n')
        source.write_text('program app_revision; uses code888.fixture; '
                          'begin WriteLn(AppRevision); end.\n')
        # A probe can compile a unit without supplying a closure. Its PPU has no
        # accepted source hash when a later target declares that same dependency.
        first = self.compile_fixture(env, source, binary.with_name('probe'))
        self.assertEqual(first.returncode, 0, first.stderr)
        old = self.unit.stat()
        self.unit.write_text(self.unit.read_text().replace(' = 1;', ' = 2;'))
        os.utime(self.unit, ns=(old.st_atime_ns, old.st_mtime_ns))
        rebuilt = self.compile_fixture(env, source, binary, self.unit)
        self.assertEqual(rebuilt.returncode, 0, rebuilt.stderr)
        self.assert_core_fixture_output(binary, '2')
        self.assertEqual(log.read_text().splitlines(), ['1', '2'])

    def test_undeclared_entry_dependency_cannot_serve_a_stale_reuse(self):
        """An entry that reaches a unit without declaring it must not stay warm.

        The entry declares no `--` inputs, so the only protection is the entry
        itself. If the unit it pulls in changes (same size, restored mtime), a
        second invocation must not report success from the accepted fingerprint
        while the program still prints the old value.
        """
        _, core, _, _, source, binary, _ = self.core_source_fixture()
        env, log = self.recording_fpc(core)
        self.unit.write_text('unit code888.fixture; interface const AppRevision = 1; '
                             'implementation end.\n')
        source.write_text('program app_revision; uses code888.fixture; '
                          'begin WriteLn(AppRevision); end.\n')
        first = self.compile_fixture(env, source, binary)  # no declared inputs
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assert_core_fixture_output(binary, '1')
        old = self.unit.stat()
        self.unit.write_text(self.unit.read_text().replace(' = 1;', ' = 2;'))
        os.utime(self.unit, ns=(old.st_atime_ns, old.st_mtime_ns))
        second = self.compile_fixture(env, source, binary)
        # Either the build notices the changed dependency, or it must not claim
        # a successful reuse of the stale program.
        if second.returncode == 0:
            result = subprocess.run([binary], text=True, capture_output=True)
            self.assertEqual(result.stdout.strip(), '2',
                             'reused an accepted artifact while the unit it reads changed')

    def test_partial_declared_closure_is_outside_the_fingerprint(self):
        """Documented boundary: a declared list is trusted exactly as written.

        Make always passes `-- $(call CLOSURE,<target>)`, and that list comes
        from the uses graph (366 files for code888, includes included), so an
        incomplete list can only originate in a hand-written direct call. Those
        keep the established behaviour: only the named files are fingerprinted.
        R54 covers the other end — a caller that declares nothing has its whole
        -Fu source path fingerprinted instead.

        The test pins the boundary so a later change cannot widen it by
        accident. It is not a defect report.
        """
        _, core, _, _, source, binary, _ = self.core_source_fixture()
        env, log = self.recording_fpc(core)
        self.unit.write_text('unit code888.fixture; interface const AppRevision = 1; '
                             'implementation end.\n')
        source.write_text('program app_revision; uses code888.fixture; '
                          'begin WriteLn(AppRevision); end.\n')
        unrelated = self.root / 'src' / 'code888.version.pas'
        first = self.compile_fixture(env, source, binary, unrelated)
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assert_core_fixture_output(binary, '1')
        old = self.unit.stat()
        self.unit.write_text(self.unit.read_text().replace(' = 1;', ' = 2;'))
        os.utime(self.unit, ns=(old.st_atime_ns, old.st_mtime_ns))
        second = self.compile_fixture(env, source, binary, unrelated)
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertIn('SKIP test_acp', second.stdout,
                      'a declared list is trusted verbatim; widening it is a separate change')

    def test_same_include_under_different_path_rebuilds_warm_unit(self):
        _, core, _, _, source, binary, _ = self.core_source_fixture()
        env, _ = self.recording_fpc(core)
        include = self.unit.with_suffix('.inc')
        include.write_text('const AppRevision = 1;\n')
        self.unit.write_text('unit code888.fixture; interface\n'
                             '{$I code888.fixture.inc}\nimplementation end.\n')
        source.write_text('program app_revision; uses code888.fixture; '
                          'begin WriteLn(AppRevision); end.\n')
        first = self.compile_fixture(env, source, binary, self.unit, include.relative_to(self.root))
        self.assertEqual(first.returncode, 0, first.stderr)
        old = include.stat()
        include.write_text('const AppRevision = 2;\n')
        os.utime(include, ns=(old.st_atime_ns, old.st_mtime_ns))
        rebuilt = self.compile_fixture(env, source, binary, self.unit, include)
        self.assertEqual(rebuilt.returncode, 0, rebuilt.stderr)
        self.assert_core_fixture_output(binary, '2')

    def make_link_race(self, core, source, path):
        """FPC wrapper that rewrites `path` (restoring mtime) after a successful link.

        Unlike recording_fpc this keeps the value check on the program, so a stale
        reuse is observable in the binary rather than only in the link count.
        """
        real_fpc = shutil.which('fpc')
        self.assertIsNotNone(real_fpc)
        wrapper = self.root / 'compiler' / 'fpc'
        wrapper.parent.mkdir()
        counter = self.root / 'link-count'
        wrapper.write_text(r'''#!/usr/bin/env python3
import os
from pathlib import Path
import subprocess
import sys

args = sys.argv[1:]
fpc = os.environ['FIXTURE_FPC']
if '-iV' in args:
    os.execv(fpc, [fpc, *args])
subprocess.run([fpc, *args], check=True)
counter = Path(os.environ['FIXTURE_COUNTER'])
with counter.open('a') as stream:
    stream.write('link\n')
if counter.read_text().count('link') == 1 and os.environ['FIXTURE_EDIT']:
    path = Path(os.environ['FIXTURE_EDIT'])
    old = path.stat()
    path.write_text(path.read_text().replace(' = 1;', ' = 2;'))
    os.utime(path, ns=(old.st_atime_ns, old.st_mtime_ns))
''')
        wrapper.chmod(0o755)
        return dict(self.make_env(), PATH=str(wrapper.parent) + os.pathsep + os.environ['PATH'],
                    NEXTPAS_CORE=str(core), FIXTURE_FPC=real_fpc,
                    FIXTURE_COUNTER=str(counter), FIXTURE_EDIT=str(path)), counter

    def test_make_link_race_on_warm_target_rejects_and_recovers(self):
        """A same-mtime rewrite during a Make-driven link must not yield a stale binary.

        The probe under test: with core stable, make links a program, an FPC wrapper
        then rewrites the entry (restoring mtime) before make exits. If Make's file
        target were satisfied at that instant, the next make could reuse the old
        binary; the seal must reject the raced link and recovery must print the new value.
        """
        _, core, _, _, source, binary, target = self.core_source_fixture()
        source.write_text('program app_revision; const AppRevision = 1; '
                          'begin WriteLn(AppRevision); end.\n')
        env, counter = self.make_link_race(core, source, source)
        raced = self.make(target, env)
        self.assertIn('AppRevision = 2;', source.read_text())
        self.assertNotEqual(raced.returncode, 0, 'Make published a raced link')
        self.assertIn('application inputs changed', raced.stderr)
        self.assertFalse(binary.exists(), 'rejected link must not publish a binary')
        recovered = self.make(target, dict(env, FIXTURE_EDIT=''))
        self.assertEqual(recovered.returncode, 0, recovered.stderr)
        self.assert_core_fixture_output(binary, '2')
        self.assertEqual(counter.read_text().count('link'), 2)
        stable = self.make(target, dict(env, FIXTURE_EDIT=''))
        self.assertEqual(stable.returncode, 0, stable.stderr)
        self.assertEqual(stable.stdout, '', 'unchanged inputs reuse the binary without a link')
        self.assertEqual(counter.read_text().count('link'), 2, 'stable reuse must not re-link')
        self.assert_core_fixture_output(binary, '2')

    def test_core_commit_during_compile_rejects_seal_and_recovers(self):
        repo, core, unit, _, _, binary, target = self.core_source_fixture()
        subprocess.run(['git', 'add', str(unit)], cwd=repo, check=True)
        subprocess.run(['git', 'commit', '-qm', 'track unit'], cwd=repo, check=True)
        head = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=repo)
        env, log = self.recording_fpc(core, unit, commit=True)
        fp = self.root / 'build/.fingerprints/test_acp.fp'
        raced = self.make(target, env)
        self.assertEqual(log.read_text().splitlines(), ['1:1'])
        new_head = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=repo)
        self.assertNotEqual(head, new_head)
        self.assertNotEqual(raced.returncode, 0, 'Make accepted a stale binary on core HEAD drift')
        self.assertIn('core inputs changed', raced.stderr)
        self.assertFalse(binary.exists())
        self.assertFalse(fp.exists())
        self.assertEqual(list((self.root / 'build/lib').iterdir()), [])
        self.assertEqual(list(binary.parent.iterdir()), [])

        recovered = self.make(target, env)
        self.assertEqual(recovered.returncode, 0, recovered.stderr)
        self.assert_core_fixture_output(binary, '2:1')
        self.assertIn('corehead=' + new_head.decode().strip(), fp.read_text().splitlines())
        stable = self.make(target, env)
        self.assertEqual(stable.returncode, 0, stable.stderr)
        self.assertNotIn('compile-pas.sh test_acp', stable.stdout)
        self.assertEqual(log.read_text().splitlines(), ['1:1', '2:1'])

    def test_core_include_drift_preserves_last_good_pair(self):
        repo, core, unit, include, _, binary, target = self.core_source_fixture()
        first = self.make([target, f'NEXTPAS_CORE={core}'])
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assert_core_fixture_output(binary, '1:1')
        fp = self.root / 'build/.fingerprints/test_acp.fp'
        lib = self.root / 'build/lib'
        self.assertTrue((lib / 'nextpas.core.fixture_untracked.ppu').is_file())
        accepted = self.accepted_files(binary, fp, lib)
        old = unit.stat()
        unit.write_text(unit.read_text().replace(' = 1;', ' = 3;'))
        os.utime(unit, ns=(old.st_atime_ns, old.st_mtime_ns))
        head = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=repo)
        env, log = self.recording_fpc(core, include)
        raced = self.make(target, env)
        self.assertEqual(log.read_text().splitlines(), ['3:1'])
        self.assertIn(' = 2;', include.read_text())
        self.assertEqual(head, subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=repo))
        self.assertNotEqual(raced.returncode, 0, 'Make accepted a stale binary on dirty core drift')
        self.assertIn('core inputs changed', raced.stderr)
        self.assertTrue(self.accepted_files(binary, fp, lib) == accepted,
                        'a rejected build must leave the binary, fingerprint and units intact')
        recovered = self.make(target, env)
        self.assertEqual(recovered.returncode, 0, recovered.stderr)
        self.assert_core_fixture_output(binary, '3:2')
        self.assertEqual(log.read_text().splitlines(), ['3:1', '3:2'])

    def accepted_files(self, binary, fp, lib):
        for directory in (binary.parent, fp.parent, lib):
            self.assertFalse(any(p.is_dir() for p in directory.iterdir()),
                             f'private staging directory left in {directory}')
        return {f: hashlib.sha256(f.read_bytes()).hexdigest() for f in [binary, fp, *lib.iterdir()]}

    def test_compile_publication_failures_preserve_accepted_outputs(self):
        _, core, unit, _, source, binary, _ = self.core_source_fixture()
        env, log = self.recording_fpc(core)
        lib = self.root / 'build/lib'
        fp = self.root / 'build/.fingerprints/test_acp.fp'
        cmd = ['sh', 'scripts/compile-pas.sh', 'test_acp', binary, source,
               '-FUbuild/lib', '-Fusrc', f'-Fu{core}/src', '--', self.unit]

        def compile_once(**extra):
            return subprocess.run(cmd, cwd=self.root, env=dict(env, **extra),
                                  capture_output=True, text=True, timeout=60)

        first = compile_once()
        self.assertEqual(first.returncode, 0, first.stderr)
        accepted = self.accepted_files(binary, fp, lib)
        unit.write_text(unit.read_text().replace(' = 1;', ' = 3;'))
        # Fail once, after linking; match only the destination of each rename.
        marker = self.root / 'fault'
        for tool in ('git', 'mv'):
            shim = self.root / 'compiler' / tool
            shim.write_text(f"""#!/bin/sh
for last do :; done
case "{tool}:$*:$last" in
  git:*' hash-object '*) step=hash;;
  mv:*:{fp}) step=fingerprint;;
  mv:*:{binary}) step=binary;;
  mv:*:*/lib/.core-state) step=units;;
  *) step=none;;
esac
if [ "$step" = "$FIXTURE_FAIL" ] && [ -f fault ] && [ -s linked-values ]; then
  rm fault
  echo "injected $step failure" >&2
  exit 73
fi
exec {shlex.quote(shutil.which(tool))} "$@"
""")
            shim.chmod(0o755)
        for fault in ('compiler', 'hash', 'binary', 'fingerprint', 'units'):
            with self.subTest(fault=fault):
                marker.touch()
                log.write_text('')
                failed = compile_once(FIXTURE_FAIL=fault)
                self.assertNotEqual(failed.returncode, 0)
                self.assertEqual(log.read_text().splitlines(), ['3:1'])
                if fault == 'compiler':
                    self.assertEqual(failed.returncode, 73)
                else:
                    self.assertIn(f'injected {fault} failure', failed.stderr)
                self.assertEqual(self.accepted_files(binary, fp, lib), accepted)
                self.assert_core_fixture_output(binary, '1:1')
        recovered = compile_once()
        self.assertEqual(recovered.returncode, 0, recovered.stderr)
        self.assert_core_fixture_output(binary, '3:1')
        self.assertIn('SKIP test_acp', compile_once().stdout)

    def test_parallel_compile_rechecks_cache_and_force_reuses_units(self):
        _, core, _, _, source, _, _ = self.core_source_fixture()
        env, log = self.recording_fpc(core)
        build = self.root / 'build/alternate'
        env['BUILD'] = str(build)
        binary = build / 'bin/test_acp'
        # Direct probe-style invocations have relative paths and no closure separator.
        cmd = ['sh', 'scripts/compile-pas.sh', 'test_acp', binary.relative_to(self.root), source,
               '-FUbuild/alternate/lib', '-FEbuild/alternate/bin', '-Fusrc', f'-Fu{core}/src']
        jobs = [subprocess.Popen(cmd, cwd=self.root, env=env, text=True,
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE) for _ in range(2)]
        try:
            results = [job.communicate(timeout=60) for job in jobs]
            self.assertEqual([job.returncode for job in jobs], [0, 0], results)
        finally:
            for job in jobs:
                if job.poll() is None:
                    job.kill()
                    job.wait()
        self.assertEqual(sum('SKIP test_acp' in out for out, _ in results), 1, results)
        self.assertEqual(log.read_text().splitlines(), ['1:1'])
        self.assert_core_fixture_output(binary, '1:1')
        self.assertFalse((self.root / 'build/.fingerprints').exists())
        self.assertTrue((build / '.fingerprints/test_acp.fp').is_file())
        ppu = build / 'lib/nextpas.core.fixture_untracked.ppu'
        previous = ppu.stat()
        forced = subprocess.run([*cmd[:2], '--force', *cmd[2:]], cwd=self.root, env=env,
                                capture_output=True, text=True, timeout=60)
        self.assertEqual(forced.returncode, 0, forced.stderr)
        self.assertEqual(log.read_text().splitlines(), ['1:1', '1:1'])
        self.assertEqual((ppu.stat().st_ino, ppu.stat().st_mtime_ns),
                         (previous.st_ino, previous.st_mtime_ns))

    def test_dist_stops_on_compile_failure(self):
        # A successful final sed must not hide an error from compile-pas.
        self.fragment.parent.mkdir(exist_ok=True)
        (self.fragment.parent / 'core-head.txt').write_text('core_rev=fixture\n')
        (self.root / 'scripts/compile-pas.sh').write_text(
            '#!/bin/sh\necho "rejected compile" >&2\nexit 73\n')
        result = self.make('dist')
        self.assertIn('rejected compile', result.stderr)
        self.assertNotEqual(result.returncode, 0, 'dist continued after compile failure')
        self.assertFalse((self.root / 'build/dist/build-info.json').exists())

    def test_untracked_core_unit_content_change_rebuilds_binary(self):
        repo, core, unit, _, app_source, binary, target = self.core_source_fixture()
        app_hash = hashlib.sha256(app_source.read_bytes()).hexdigest()
        paths = subprocess.run(['git', 'ls-files', '--others', '--exclude-standard', '-z'],
                               cwd=repo, text=True, capture_output=True, check=True).stdout.split('\0')
        self.assertIn('core/src/nextpas.core.fixture_untracked.pas', paths)

        first = self.make([target, f'NEXTPAS_CORE={core}'])
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assert_core_fixture_output(binary, '1:1')
        stable = self.make([target, f'NEXTPAS_CORE={core}'])
        self.assertEqual(stable.returncode, 0, stable.stderr)
        self.assertNotIn('compile-pas.sh test_acp', stable.stdout,
                         'unchanged untracked core content keeps Make reuse')

        status_before = subprocess.run(['git', 'status', '--porcelain', '--untracked-files=all'],
                                       cwd=repo, text=True, capture_output=True, check=True).stdout
        unit.write_text(unit.read_text().replace('CoreFixtureUnitRevision = 1',
                                                'CoreFixtureUnitRevision = 2'))
        status_after = subprocess.run(['git', 'status', '--porcelain', '--untracked-files=all'],
                                      cwd=repo, text=True, capture_output=True, check=True).stdout
        self.assertEqual(status_after, status_before,
                         'same-path untracked source edits preserve Git status paths')
        self.assertEqual(hashlib.sha256(app_source.read_bytes()).hexdigest(), app_hash,
                         'only the core source changes')

        rebuilt = self.make([target, f'NEXTPAS_CORE={core}'])
        self.assertEqual(rebuilt.returncode, 0, rebuilt.stderr)
        self.assert_core_fixture_output(binary, '2:1')

    def test_ignored_core_include_content_change_rebuilds_binary(self):
        repo, core, _, include, app_source, binary, target = self.core_source_fixture()
        app_hash = hashlib.sha256(app_source.read_bytes()).hexdigest()
        status_before = subprocess.run(['git', 'status', '--porcelain', '--untracked-files=all'],
                                       cwd=repo, text=True, capture_output=True, check=True).stdout
        self.assertNotIn('fixture extra.inc', status_before)
        ignored = subprocess.run(['git', 'check-ignore', '--quiet', '--', 'core/src/fixture extra.inc'],
                                 cwd=repo)
        self.assertEqual(ignored.returncode, 0)

        first = self.make([target, f'NEXTPAS_CORE={core}'])
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assert_core_fixture_output(binary, '1:1')
        stable = self.make([target, f'NEXTPAS_CORE={core}'])
        self.assertEqual(stable.returncode, 0, stable.stderr)
        self.assertNotIn('compile-pas.sh test_acp', stable.stdout,
                         'unchanged ignored include content keeps Make reuse')

        include.write_text('const CoreFixtureRevision = 2;\n')
        status_after = subprocess.run(['git', 'status', '--porcelain', '--untracked-files=all'],
                                      cwd=repo, text=True, capture_output=True, check=True).stdout
        self.assertEqual(status_after, status_before,
                         'ignored include edits do not change Git status')
        self.assertEqual(hashlib.sha256(app_source.read_bytes()).hexdigest(), app_hash,
                         'only the ignored core include changes')

        rebuilt = self.make([target, f'NEXTPAS_CORE={core}'])
        self.assertEqual(rebuilt.returncode, 0, rebuilt.stderr)
        self.assert_core_fixture_output(binary, '1:2')

    def test_untracked_core_hash_failure_blocks_state_refresh(self):
        repo = self.root / 'core-repo'
        core = repo / 'core'
        (core / 'src').mkdir(parents=True)
        subprocess.run(['git', 'init', '-q'], cwd=repo, check=True)
        subprocess.run(['git', 'config', 'user.name', 'Build Fixture'], cwd=repo, check=True)
        subprocess.run(['git', 'config', 'user.email', 'build-fixture@example.invalid'],
                       cwd=repo, check=True)
        (core / '.git').mkdir()
        (core / '.git/mimocode-project-id').write_text('fixture marker\\n')
        (core / 'src/untracked.pas').write_text('unit untracked; interface implementation end.\\n')
        subprocess.run(['git', 'commit', '--allow-empty', '-qm', 'core baseline'],
                       cwd=core, check=True)

        fake_bin = self.root / 'fake-bin'
        fake_bin.mkdir()
        fake_git = fake_bin / 'git'
        real_git = shutil.which('git')
        self.assertIsNotNone(real_git)
        fake_git.write_text(f'''#!/bin/sh
for arg do
  if [ "$arg" = hash-object ]; then
    echo 'injected git hash-object failure' >&2
    exit 73
  fi
done
exec {shlex.quote(real_git)} "$@"
''')
        fake_git.chmod(0o755)
        temp_dir = self.root / 'tmp'
        temp_dir.mkdir()
        env = self.make_env()
        env['PATH'] = str(fake_bin) + os.pathsep + env['PATH']
        env['NEXTPAS_CORE'] = str(core)
        env['TMPDIR'] = str(temp_dir)
        stamp = self.root / 'build/.core-state'

        result = subprocess.run(['sh', 'scripts/build-inc.sh', '--refresh-core-state', str(stamp)],
                                cwd=self.root, text=True, capture_output=True, timeout=60, env=env)
        self.assertNotEqual(result.returncode, 0,
                            'a failed core input hash must reject the state refresh')
        self.assertIn('failed to hash untracked core inputs', result.stderr)
        self.assertFalse(stamp.exists(), 'a partial state must never be published')
        self.assertEqual(list(temp_dir.iterdir()), [],
                         'temporary untracked manifests are removed on hashing failure')

    def test_core_revision_change_rebuilds_binary_without_app_source_change(self):
        shutil.copy2(ROOT / 'scripts' / 'compile-pas.sh', self.root / 'scripts' / 'compile-pas.sh')
        core = self.root / 'core'
        (core / 'src').mkdir(parents=True)
        subprocess.run(['git', 'init', '-q'], cwd=core, check=True)
        subprocess.run(['git', 'config', 'user.name', 'Build Fixture'], cwd=core, check=True)
        subprocess.run(['git', 'config', 'user.email', 'build-fixture@example.invalid'],
                       cwd=core, check=True)
        state_file = core / 'src/revision.txt'
        state_file.write_text('core revision one\n')
        subprocess.run(['git', 'add', 'src/revision.txt'], cwd=core, check=True)
        subprocess.run(['git', 'commit', '-qm', 'core revision one'], cwd=core, check=True)

        fake_bin = self.root / 'fake-bin'
        fake_bin.mkdir()
        fpc_log = self.root / 'fpc-invocations'
        fpc = fake_bin / 'fpc'
        fpc.write_text('''#!/usr/bin/env python3
import os
from pathlib import Path
import sys

if '-iV' in sys.argv:
    print('3.3.1')
    raise SystemExit(0)
output = next(arg[2:] for arg in sys.argv[1:] if arg.startswith('-o'))
path = Path(output)
path.parent.mkdir(parents=True, exist_ok=True)
path.write_text('fixture binary\\n')
path.chmod(0o755)
with open(os.environ['FPC_LOG'], 'a', encoding='utf-8') as stream:
    stream.write(output + '\\n')
''')
        fpc.chmod(0o755)
        env = self.make_env()
        env['PATH'] = str(fake_bin) + os.pathsep + env['PATH']
        env['FPC_LOG'] = str(fpc_log)
        env['NEXTPAS_CORE'] = str(core)
        binary = self.root / 'build/bin/test_acp'
        target = str(binary)

        non_binary = self.make(['check-core'], env)
        self.assertEqual(non_binary.returncode, 0, non_binary.stderr)
        self.assertFalse((self.root / 'build/.core-state').exists(),
                         'non-binary checks do not refresh core build state')

        first = self.make([target, f'NEXTPAS_CORE={core}'], env)
        self.assertEqual(first.returncode, 0, first.stderr)
        staged, = fpc_log.read_text().splitlines()
        self.assertNotEqual(Path(staged), binary, 'compile into a private directory')
        self.assertFalse(Path(staged).exists(), 'staging output must be moved or removed')
        self.assertEqual(binary.read_text(), 'fixture binary\n')

        second = self.make([target, f'NEXTPAS_CORE={core}'], env)
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertEqual(fpc_log.read_text().splitlines(), [staged],
                         'unchanged core keeps the existing compiled output')
        compile_command = next(line for line in first.stdout.splitlines()
                               if line.startswith('sh scripts/compile-pas.sh '))
        fingerprint = subprocess.run(shlex.split(compile_command), cwd=self.root, text=True,
                                     capture_output=True, timeout=60, env=env)
        self.assertEqual(fingerprint.returncode, 0, fingerprint.stderr)
        self.assertIn('SKIP test_acp (incremental, fingerprint match)', fingerprint.stdout)
        self.assertEqual(fpc_log.read_text().splitlines(), [staged],
                         'fingerprint match must retain the binary')

        app_source = self.root / 'tests/server/test_acp.lpr'
        app_hash = hashlib.sha256(app_source.read_bytes()).hexdigest()
        state_file.write_text('core revision two\\n')
        subprocess.run(['git', 'add', 'src/revision.txt'], cwd=core, check=True)
        subprocess.run(['git', 'commit', '-qm', 'core revision two'], cwd=core, check=True)
        self.assertEqual(hashlib.sha256(app_source.read_bytes()).hexdigest(), app_hash,
                         'the Make invalidation must come from core state alone')

        after_core_change = self.make([target, f'NEXTPAS_CORE={core}'], env)
        self.assertEqual(after_core_change.returncode, 0, after_core_change.stderr)
        self.assertEqual(len(fpc_log.read_text().splitlines()), 2,
                         'a changed core revision must reach the compiler facade')

        state_file.write_text('core dirty change\\n')
        dirty_core = self.make([target, f'NEXTPAS_CORE={core}'], env)
        self.assertEqual(dirty_core.returncode, 0, dirty_core.stderr)
        self.assertEqual(len(fpc_log.read_text().splitlines()), 3,
                         'a changed tracked core source must reach the compiler facade')
        stable_dirty_core = self.make([target, f'NEXTPAS_CORE={core}'], env)
        self.assertEqual(stable_dirty_core.returncode, 0, stable_dirty_core.stderr)
        self.assertEqual(len(fpc_log.read_text().splitlines()), 3,
                         'unchanged dirty core state keeps the compiled output')

    def test_existing_refresh_failure_blocks_compile_and_recovers(self):
        previous = self.seed()
        self.break_dependency()
        result = self.make()
        self.assertNotEqual(result.returncode, 0, 'refresh failure must fail Make')
        self.assertIn('code888.absent', result.stderr)
        self.assertFalse(self.invocations.exists(), 'no compile or incremental skip after failed refresh')
        self.assertEqual(self.fragment.read_bytes(), previous, 'old fragment preserved for diagnosis')
        self.assertEqual(list(self.fragment.parent.glob('closures.mk.*')), [], 'failed temporary output cleaned')
        (self.root / 'src/code888.absent.pas').write_text(
            'unit code888.absent; interface implementation end.\n')
        result = self.make()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('src/code888.absent.pas', self.fragment.read_text(), 'recovery refreshes dependencies')
        self.assertIn('src/code888.absent.pas', self.invocations.read_text(), 'compile receives refreshed closure')

    def test_first_generation_failure_blocks_compile(self):
        self.break_dependency()
        result = self.make()
        self.assertNotEqual(result.returncode, 0, 'first generation failure must fail Make')
        self.assertFalse(self.invocations.exists(), 'first failure cannot reach compile')
        self.assertFalse(self.fragment.exists(), 'first failure cannot publish a fragment')

    def test_partial_generator_output_never_replaces_old_fragment(self):
        previous = self.seed()
        generator = self.root / 'scripts/dep-closure.sh'
        generator.write_text('''#!/bin/sh
while [ "$#" -gt 0 ]; do
  if [ "$1" = --out ]; then printf '# partial fragment\n' > "$2"; break; fi
  shift
done
echo 'injected generation failure after partial output' >&2
exit 73
''')
        ns = generator.stat().st_mtime_ns - 2_000_000_000
        os.utime(self.fragment, ns=(ns, ns))
        result = self.make()
        self.assertNotEqual(result.returncode, 0, 'partial generator failure must fail Make')
        self.assertFalse(self.invocations.exists(), 'partial failure cannot reach compile')
        self.assertEqual(self.fragment.read_bytes(), previous)
        self.assertEqual(list(self.fragment.parent.glob('closures.mk.*')), [])

    def test_valid_fragment_reuse_and_parallel_refresh(self):
        self.seed()
        previous = self.fragment.read_bytes()
        result = self.make()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.fragment.read_bytes(), previous, 'valid fragment unchanged')
        self.unit.write_text(self.unit.read_text() + '\n{ refresh dependency input }\n')
        ns = self.unit.stat().st_mtime_ns - 2_000_000_000
        os.utime(self.fragment, ns=(ns, ns))
        jobs = [subprocess.Popen(['make', '--no-print-directory', 'code888'], cwd=self.root,
                                 text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                 env=self.make_env())
                for _ in range(2)]
        try:
            for job in jobs:
                stdout, stderr = job.communicate(timeout=60)
                print(f'parallel make rc={job.returncode}\n{stdout}{stderr}', flush=True)
                self.assertEqual(job.returncode, 0, stderr)
        finally:
            for job in jobs:
                if job.poll() is None:
                    job.kill()
                    job.wait()
        self.assertNotEqual(self.fragment.read_bytes(), previous,
                            'parallel Make invocations refresh their isolated fixture closure')
        result = subprocess.run(['make', '--no-print-directory', '-n', 'code888'],
                                cwd=self.root, text=True, capture_output=True, timeout=60,
                                env=self.make_env())
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('src/code888.fixture.pas', result.stdout)
        self.assertEqual(list(self.fragment.parent.glob('closures.mk.*')), [])


if __name__ == '__main__':
    unittest.main()
