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
        env = os.environ.copy()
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
        env = os.environ.copy()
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
        self.assertEqual(fpc_log.read_text().splitlines(), [str(binary)])

        second = self.make([target, f'NEXTPAS_CORE={core}'], env)
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertEqual(fpc_log.read_text().splitlines(), [str(binary)],
                         'unchanged core keeps the existing compiled output')
        compile_command = next(line for line in first.stdout.splitlines()
                               if line.startswith('sh scripts/compile-pas.sh '))
        fingerprint = subprocess.run(shlex.split(compile_command), cwd=self.root, text=True,
                                     capture_output=True, timeout=60, env=env)
        self.assertEqual(fingerprint.returncode, 0, fingerprint.stderr)
        self.assertIn('SKIP test_acp (incremental, fingerprint match)', fingerprint.stdout)
        self.assertEqual(fpc_log.read_text().splitlines(), [str(binary)],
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
        self.assertEqual(fpc_log.read_text().splitlines(), [str(binary), str(binary)],
                         'a changed core revision must reach the compiler facade')

        state_file.write_text('core dirty change\\n')
        dirty_core = self.make([target, f'NEXTPAS_CORE={core}'], env)
        self.assertEqual(dirty_core.returncode, 0, dirty_core.stderr)
        self.assertEqual(fpc_log.read_text().splitlines(), [str(binary)] * 3,
                         'a changed tracked core source must reach the compiler facade')
        stable_dirty_core = self.make([target, f'NEXTPAS_CORE={core}'], env)
        self.assertEqual(stable_dirty_core.returncode, 0, stable_dirty_core.stderr)
        self.assertEqual(fpc_log.read_text().splitlines(), [str(binary)] * 3,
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
