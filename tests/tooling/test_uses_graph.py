#!/usr/bin/env python3
"""Exercise the shipped dependency extractor against Pascal lexical boundaries."""
import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
GRAPH = ROOT / 'scripts/uses-graph.sh'


class UsesGraphTests(unittest.TestCase):
    def deps(self, body):
        with tempfile.TemporaryDirectory(prefix='uses-graph-', dir=ROOT / 'build') as d:
            root = pathlib.Path(d)
            (root / 'src').mkdir()
            f = root / 'src/code888.fixture.pas'
            f.write_text(body)
            return subprocess.check_output(['sh', str(GRAPH), 'deps', str(f), str(root)], text=True).splitlines()

    def test_literal_metadata_is_not_dependency(self):
        self.assertEqual(self.deps("unit code888.fixture; uses nextpas.core.json; begin B.Key('code888.action'); end."),
                         ['code888.fixture', 'nextpas.core.json'])

    def test_literal_comment_markers_preserve_following_code(self):
        for text in ['{', '(*', '//']:
            with self.subTest(text=text):
                self.assertEqual(self.deps("unit code888.fixture; begin X := '" + text + "'; nextpas.core.json.Parse; end."),
                                 ['code888.fixture', 'nextpas.core.json'])

    def test_escaped_quote_and_comments(self):
        self.assertEqual(self.deps("unit code888.fixture;\n{ code888.hidden }\n(* nextpas.core.hidden *)\nbegin\n X := 'it''s code888.action'; // nextpas.core.fake\n nextpas.core.json.Parse;\nend."),
                         ['code888.fixture', 'nextpas.core.json'])

    def test_nested_comments_match_objfpc(self):
        self.assertEqual(self.deps("unit code888.fixture; { outer {nested} it's code888.fake }\nuses nextpas.core.json;"),
                         ['code888.fixture', 'nextpas.core.json'])

    def test_actual_replay_dependencies_survive_documented_json(self):
        deps = subprocess.check_output(['sh', str(GRAPH), 'deps', str(ROOT / 'src/code888.provider.replay.pas'), str(ROOT)], text=True).splitlines()
        self.assertTrue({'nextpas.core.fs', 'nextpas.core.json', 'nextpas.core.json.value',
                         'nextpas.core.os.env', 'nextpas.core.text.conv'}.issubset(set(deps)), deps)

    def test_actual_acp_closure_contains_projection(self):
        proc = subprocess.run(['sh', str(ROOT / 'scripts/dep-closure.sh'), 'code888'],
                              cwd=ROOT, text=True, capture_output=True)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn('src/code888.acp.toolresult.pas', proc.stdout.splitlines())
        self.assertNotIn('code888.action', proc.stdout)


if __name__ == '__main__':
    unittest.main()
