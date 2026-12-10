#!/usr/bin/env python3
"""Run the shipped Makefile and closure generator in disposable source fixtures."""
import os
from pathlib import Path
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
        for name in ('dep-closure.sh', 'uses-graph.sh'):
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

    def make(self):
        result = subprocess.run(['make', '--no-print-directory', 'code888'],
                                cwd=self.root, text=True, capture_output=True, timeout=60)
        print(f'fixture make code888 rc={result.returncode}\n{result.stdout}{result.stderr}', flush=True)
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
                                 text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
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
        result = subprocess.run(['make', '--no-print-directory', '-n', 'code888'],
                                cwd=self.root, text=True, capture_output=True, timeout=60)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('src/code888.fixture.pas', result.stdout)
        self.assertEqual(list(self.fragment.parent.glob('closures.mk.*')), [])


if __name__ == '__main__':
    unittest.main()
