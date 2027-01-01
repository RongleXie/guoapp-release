"""Offline regressions for Flutter CI selection and reporting."""
import argparse
import datetime
import io
import json
import re
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path, PureWindowsPath
from unittest.mock import Mock, patch

import ci_checks as ci


FILE = 'test/resize_test.dart'
OTHER = 'test/other_test.dart'
BASE = 'resize (a+b) [0].'
FULL = BASE + ' (variant: TargetPlatform.windows)'
VARIANT = 'variant: TargetPlatformVariant.only(TargetPlatform.windows)'
SOURCE = f"testWidgets('{BASE}', (tester) async {{}}, {VARIANT},);"


class ManifestTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.manifest = self.root / 'flaky.txt'
        root = patch.object(ci, 'ROOT', self.root)
        root.start()
        self.addCleanup(root.stop)

    def parse(self, source, name=FULL, file=FILE):
        target = self.root / file
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(source, encoding='utf-8')
        self.manifest.write_text(f'flutter | {file} | {name} | 2026-01-01 | why\n',
                                 encoding='utf-8')
        return ci.parse_flaky(self.manifest)

    def test_platform_suffix_verified_in_same_declaration(self):
        for source in (SOURCE, f'testWidgets("{BASE}", /* ) */ {VARIANT}, (t) async {{}});'):
            with self.subTest(source=source):
                entries, errors = self.parse(source)
                self.assertEqual(errors, [])
                self.assertEqual([entry.name for entry in entries], [FULL])

    def test_missing_platform_suffix_rejected(self):
        self.assertTrue(self.parse(SOURCE, BASE)[1])

    def test_platform_never_inferred_from_non_arguments(self):
        ordinary = f"testWidgets('{BASE}', (t) async {{}});"
        for source in (
            SOURCE.replace('windows', 'linux'),
            ordinary.replace(BASE, FULL),  # 手写平台后缀不构成 variant 声明
            '// ' + SOURCE, '/* ' + SOURCE + ' */', f'print("{SOURCE}");',
            '/* outer /* inner */ ' + SOURCE + ' */',
            ordinary + SOURCE.replace(BASE, 'unrelated'),
            ordinary.replace('{}', f'{{ foo({VARIANT}); }}'),
            ordinary.replace('{}', f'{{ print("{VARIANT}"); }}'),
            ordinary.replace('{}', f'{{ /* {VARIANT} */ }}'),
        ):
            with self.subTest(source=source):
                self.assertTrue(self.parse(source)[1])

    def test_runtime_group_prefix_is_required_and_dynamic_names_fail_closed(self):
        source = "group('one', () { group('two', () { " + SOURCE + " }); });"
        self.assertEqual(self.parse(source, 'one two ' + FULL)[1], [])
        self.assertTrue(self.parse(source)[1])
        self.assertTrue(self.parse(source.replace("'one'", 'variable'), 'one two ' + FULL)[1])
        grouped = "group('组', () { test('中文', () {}); });"
        self.assertEqual(self.parse(grouped, '组 中文')[1], [])
        self.assertTrue(self.parse(grouped, '中文')[1])

    def test_preserve_plain_name_and_manifest_guards(self):
        source = "testWidgets('中文[1]', (t) async {});"
        self.assertEqual(self.parse(source, '中文[1]')[1], [])
        row = self.manifest.read_text(encoding='utf-8')
        for text in (row * 2, row.replace('2026-01-01', 'bad'), 'go | TestMissing | 2026-01-01 | x'):
            with self.subTest(text=text):
                self.manifest.write_text(text, encoding='utf-8')
                self.assertTrue(ci.parse_flaky(self.manifest)[1])
        for name in ('focus', 'television_remote', 'nested/file'):
            with self.subTest(name=name):
                self.assertTrue(self.parse(source, '中文[1]', f'test/{name}_test.dart')[1])

    def test_windows_paths_are_posix_before_sharding(self):
        files = []
        for file in (FILE, OTHER):
            path = Mock()
            path.relative_to.return_value = PureWindowsPath(file)
            files.append(path)
        with patch.object(Path, 'glob', return_value=files):
            self.assertEqual(ci.shard_files(0, 2), [OTHER])
            self.assertEqual(ci.shard_files(1, 2), [FILE])

    def test_round_robin_covers_each_file_once(self):
        files = [f'test/{i}_test.dart' for i in range(9)]
        (self.root / 'test').mkdir()
        for file in reversed(files):
            (self.root / file).touch()
        for index in range(4):
            self.assertEqual(ci.shard_files(index, 4), files[index::4])


def entry(name):
    return ci.Flaky('flutter', FILE, name, datetime.date(2026, 1, 1), 'why', 1)


class SelectionTests(unittest.TestCase):
    def run_mode(self, mode, entries, runner, files=(FILE, OTHER)):
        output = io.StringIO()
        args = argparse.Namespace(mode=mode, shard=0, shards=4, timeout_seconds=300)
        with (patch.object(ci, 'parse_flaky', return_value=(entries, [])),
              patch.object(ci, 'shard_files', return_value=list(files)),
              patch.object(ci, 'run_with_timeout', runner),
              redirect_stdout(output), redirect_stderr(output)):
            code = ci.run_flutter(args)
        return code, output.getvalue()

    @staticmethod
    def report(cmd, rows, file=FILE):
        reporter = next(arg for arg in cmd if arg.startswith('--file-reporter=json:'))
        path = Path(reporter.split(':', 1)[1])
        suite = {'type': 'suite', 'suite': {'id': 1, 'path': file}}
        path.write_text('\n'.join(json.dumps(row) for row in [suite, *rows]), encoding='utf-8')

    def test_only_this_file_and_full_name_excluded_in_both_main_modes(self):
        for mode in ('main', 'only-hongguo'):
            with self.subTest(mode=mode):
                run = Mock(return_value=0)
                self.assertEqual(self.run_mode(mode, [entry(FULL)], run)[0], 0)
                self.assertEqual(run.call_count, 2)
                self.assertCountEqual([call.args[0][-1] for call in run.call_args_list], [FILE, OTHER])
                for call in run.call_args_list:
                    cmd = call.args[0]
                    self.assertIn('--dart-define=DISABLE_REMOTE_IMAGES=true', cmd)
                    self.assertEqual('--dart-define=ONLY_HONGGUO=true' in cmd, mode == 'only-hongguo')
                    if OTHER in cmd:
                        self.assertNotIn('--name', cmd)
                        self.assertNotIn(FILE, cmd)
                    else:
                        self.assertIn(FILE, cmd)
                        pattern = cmd[cmd.index('--name') + 1]
                        self.assertIsNone(re.search(pattern, FULL))
                        for name in (BASE, FULL + 'x', 'x' + FULL, FULL.replace('windows', 'linux'),
                                     FULL.replace('.', '!'), 'unlisted'):
                            self.assertIsNotNone(re.search(pattern, name))

    def test_empty_shard_and_empty_isolation_are_distinct(self):
        run = Mock(return_value=0)
        self.assertNotEqual(self.run_mode('isolated', [], run, ())[0], 0)
        self.assertEqual(self.run_mode('isolated', [entry(FULL)], run, (OTHER,))[0], 0)
        run.assert_not_called()
        self.assertEqual(self.run_mode('main', [], run)[0], 0)
        self.assertNotIn('--name', run.call_args.args[0])

    def test_step_timeout_shared_and_first_main_failure_kept(self):
        run = Mock(side_effect=[1, 0])
        with patch('time.monotonic', side_effect=[0, 1, 200]):
            self.assertEqual(self.run_mode('main', [entry(FULL)], run)[0], 1)
        self.assertEqual(run.call_args_list[-1].args[1], 100)

    def test_no_match_in_filtered_main_still_blocks(self):
        for mode in ('main', 'only-hongguo'):
            with self.subTest(mode=mode):
                run = Mock(return_value=79)
                self.assertEqual(self.run_mode(mode, [entry(FULL)], run, (FILE,))[0], 79)
                run.assert_called_once()

    def test_budget_exhaustion_stops_subsequent_commands(self):
        run = Mock(return_value=0)
        with patch('time.monotonic', side_effect=[0, 1, 301]):
            self.assertEqual(self.run_mode('main', [entry(FULL)], run)[0], 124)
        self.assertEqual(run.call_count, 1)

    def test_isolation_runs_each_name_and_keeps_partial_failure(self):
        entries = [entry(FULL), entry('中文[1]')]
        for codes in ((0, 0), (1, 0), (79, 0), (0, 79), (0, 124)):
            with self.subTest(codes=codes):
                outcomes = iter(zip(entries, codes))

                def execute(cmd, timeout):
                    current, code = next(outcomes)
                    if not code:
                        self.report(cmd, [
                            {'type': 'testStart', 'test': {'name': current.name, 'id': 2, 'suiteID': 1}},
                            {'type': 'testDone', 'testID': 2, 'result': 'success', 'skipped': False,
                             'hidden': False},
                            {'type': 'done', 'success': True},
                        ])
                    return code

                run = Mock(side_effect=execute)
                result, output = self.run_mode('isolated', entries, run)
                self.assertEqual(result, max(codes))
                self.assertEqual(output.count('：通过'), codes.count(0))
                self.assertIn(str(max(codes)), output)
                self.assertEqual(run.call_count, 2)
                for call, expected in zip(run.call_args_list, entries):
                    cmd = call.args[0]
                    self.assertIn(FILE, cmd)
                    self.assertNotIn(OTHER, cmd)
                    pattern = cmd[cmd.index('--name') + 1]
                    self.assertIsNotNone(re.search(pattern, expected.name))
                    self.assertIsNone(re.search(pattern, BASE))
                    self.assertIsNone(re.search(pattern, expected.name + 'x'))

    def test_no_success_without_one_completed_unskipped_target(self):
        start = {'type': 'testStart', 'test': {'name': FULL, 'id': 2, 'suiteID': 1}}
        done = {'type': 'testDone', 'testID': 2, 'result': 'success', 'skipped': False, 'hidden': False}
        finish = {'type': 'done', 'success': True}
        for rows, ok in (([start, done, finish], True), ([], False), ([start, finish], False),
                         ([start, done], False), ([start, done, dict(finish, success=False)], False),
                         ([start, dict(done, skipped=True), finish], False),
                         ([start, dict(done, hidden=True), finish], False),
                         ([dict(start, test=dict(start['test'], name=BASE)), done, finish], False),
                         ([start, dict(done, result='failure'), finish], False),
                         ([start, dict(done, testID=9), finish], False),
                         ([start, done, start, done, finish], False)):
            with self.subTest(rows=rows):
                def run(cmd, timeout):
                    self.report(cmd, rows)
                    return 0

                self.assertEqual(self.run_mode('isolated', [entry(FULL)], run)[0] == 0, ok)

    def test_report_from_another_file_or_no_report_fails(self):
        def wrong_file(cmd, timeout):
            self.report(cmd, [
                {'type': 'testStart', 'test': {'name': FULL, 'id': 2, 'suiteID': 1}},
                {'type': 'testDone', 'testID': 2, 'result': 'success', 'skipped': False, 'hidden': False},
                {'type': 'done', 'success': True},
            ], OTHER)
            return 0

        self.assertEqual(self.run_mode('isolated', [entry(FULL)], wrong_file)[0], 79)
        self.assertNotEqual(self.run_mode('isolated', [entry(FULL)], Mock(return_value=0))[0], 0)


if __name__ == '__main__':
    unittest.main()
