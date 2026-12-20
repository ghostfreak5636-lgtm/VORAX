import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(__file__))
import lessons as L

DIFF = """diff --git a/lib/a.dart b/lib/a.dart
--- a/lib/a.dart
+++ b/lib/a.dart
@@ -3 +3 @@
-  final text = 'it's broken';
+  final text = "it's fixed";
"""


class T(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp()
        self.lib = os.path.join(self.d, 'lib')
        os.makedirs(self.lib)
        open(os.path.join(self.lib, 'a.dart'), 'w').write('void main() {\n  final text = "it\'s fixed";\n}\n')
        self.path = os.path.join(self.d, 'lessons.json')
        self.md = os.path.join(self.d, 'LESSONS.md')

    def test_parse_diff(self):
        p = L.parse_diff(DIFF)
        self.assertEqual(p['lib/a.dart']['removed'], ["  final text = 'it's broken';"])
        self.assertEqual(p['lib/a.dart']['added'], ['  final text = "it\'s fixed";'])

    def test_pattern_rules(self):
        self.assertTrue(L.pattern_ok(r"final text = '[^']*'[^']*';")[0])
        for bad in ['', '(?i)abc', '(?P<x>a)', 'a', '.*', 'x' * 200, '(unclosed', '\\Aabc']:
            self.assertFalse(L.pattern_ok(bad)[0], bad)

    def test_proof_good_pattern(self):
        ok, why = L.validate_pattern(r"final text = '[^']*'[^']*';", ["  final text = 'it's broken';"], self.lib)
        self.assertTrue(ok, why)

    def test_proof_rejects_pattern_that_misses_the_bug(self):
        ok, why = L.validate_pattern(r'nothing like it', ["  final text = 'it's broken';"], self.lib)
        self.assertFalse(ok)

    def test_proof_rejects_pattern_that_matches_good_code(self):
        ok, why = L.validate_pattern(r'final text', ["  final text = 'it's broken';"], self.lib)
        self.assertFalse(ok)
        self.assertIn('current code', why)

    def test_record_fix_with_ai(self):
        before = [{'file': 'lib/a.dart', 'line': 3, 'msg': "Expected ';'", 'code': 'expected_token'}]
        ask = lambda s, u: 'Sure: {"rule": "Never put an apostrophe inside a single-quoted string; use double quotes.", "pattern": "final text = \'[^\']*\'[^\']*\';"}'
        got = L.record_fix(before, [], DIFF, ask, 'abc1234', self.lib, self.path, self.md)
        self.assertEqual(len(got), 1)
        self.assertTrue(got[0]['pattern'])
        self.assertEqual(got[0]['status'], 'analyzer-clean')
        self.assertTrue(os.path.getsize(self.md) > 50)
        self.assertEqual(len(L.load(self.path)), 1)

    def test_record_fix_when_ai_is_down(self):
        before = [{'file': 'lib/a.dart', 'line': 3, 'msg': 'boom', 'code': 'x_code'}]
        def down(s, u):
            raise RuntimeError('no AI')
        got = L.record_fix(before, [], DIFF, down, 'abc1234', self.lib, self.path, self.md)
        self.assertEqual(got[0]['pattern'], '')
        self.assertIn('x_code', got[0]['rule'])
        self.assertTrue(got[0]['removed'])

    def test_bad_ai_pattern_is_dropped(self):
        before = [{'file': 'lib/a.dart', 'line': 3, 'msg': 'boom', 'code': 'x_code'}]
        ask = lambda s, u: '{"rule": "Never write bad code like this one.", "pattern": "final text"}'
        got = L.record_fix(before, [], DIFF, ask, 'abc1234', self.lib, self.path, self.md)
        self.assertEqual(got[0]['pattern'], '')
        self.assertIn('Never write bad code', got[0]['rule'])

    def test_not_fixed_errors_make_no_lesson(self):
        e = {'file': 'lib/a.dart', 'line': 3, 'msg': 'boom', 'code': 'x_code'}
        self.assertEqual(L.record_fix([e], [e], DIFF, None, 'abc', self.lib, self.path, self.md), [])

    def test_dedupe_and_cap(self):
        for i in range(70):
            L.add_lesson({'id': 'id%d' % i, 'rule': 'r%d' % i}, self.path)
        L.add_lesson({'id': 'id69', 'rule': 'again'}, self.path)
        ls = L.load(self.path)
        self.assertEqual(len(ls), L.MAX_LESSONS)
        self.assertEqual(sum(1 for l in ls if l['id'] == 'id69'), 1)

    def test_violations(self):
        ls = [{'id': 'k1', 'rule': 'Never use final text with a quote', 'pattern': r'final text = "it'}]
        v = L.violations(ls, self.lib)
        self.assertEqual(len(v), 1)
        self.assertIn('lib/a.dart:2', v[0].replace(os.sep, '/').split('..')[-1] if False else v[0].replace(self.d + os.sep, ''))

    def test_repo_lessons_are_clean(self):
        # the real lessons.json must not be violated by the real lib/ right now
        self.assertEqual(L.violations(), [])


if __name__ == '__main__':
    unittest.main()
