import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import ohos_playback_sample as sampler


class ParseErrorsTest(unittest.TestCase):
    def test_texture_counts_by_return_code(self):
        text = '\n'.join([
            'x ohos_external_texture.cpp(488)] failed, ret = 40601000',
            'y ohos_external_texture.cpp(488)] failed, ret = 40601000',
            'z ohos_external_texture.cpp(488)] failed, ret = 41210000',
            'unrelated',
        ])
        stats = sampler.parse_errors(text)
        self.assertEqual(stats['texture'], {'40601000': 2, '41210000': 1})
        self.assertEqual(stats['textureTotal'], 3)
        self.assertEqual(stats['crashHints'], 0)

    def test_buffer_queue_and_crash_hints(self):
        text = '\n'.join([
            'there is no dirty buffer ready, pid:1',
            'there is no dirty buffer, pid:1',
            'ReleaseBuffer failed: 41210000',
            'ReleaseBuffer failed: 41210000',
            'faultlogger: process exited',
            'cppcrash',
        ])
        stats = sampler.parse_errors(text)
        self.assertEqual(stats['noDirtyBuffer'], 2)
        self.assertEqual(stats['releaseFailed'], {'41210000': 2})
        self.assertEqual(stats['releaseFailedTotal'], 2)
        self.assertEqual(stats['crashHints'], 2)

    def test_blank_input(self):
        self.assertEqual(sampler.parse_errors('')['textureTotal'], 0)
        self.assertEqual(sampler.parse_errors('')['crashHints'], 0)


class ParsePidTest(unittest.TestCase):
    def test_single_pid(self):
        self.assertEqual(sampler.parse_pid('123\n'), 123)

    def test_ambiguous_or_missing_pid_is_rejected(self):
        self.assertIsNone(sampler.parse_pid('123\n456'))
        self.assertIsNone(sampler.parse_pid(''))


class CollectTest(unittest.TestCase):
    def test_fixed_window_records_delta_and_files(self):
        before = '\n'.join(['ohos_external_texture.cpp(488)] failed, ret = 40601000'])
        after = '\n'.join(['ohos_external_texture.cpp(488)] failed, ret = 40601000', 'ohos_external_texture.cpp(488)] failed, ret = 40601000', 'there is no dirty buffer'])
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(sampler, 'time') as fake_time, \
                patch.object(sampler, 'hdc_command') as command:
            fake_time.time.return_value = 123.0
            fake_time.sleep.return_value = None
            command.side_effect = ['123\n', before, after]
            output = Path(tmp)
            report = sampler.collect('device', output, 60, hdc='hdc-tool')
            self.assertEqual(command.call_args_list[0].args,
                             ('device', 'shell', 'pidof', sampler.BUNDLE))
            self.assertEqual(report['before']['textureTotal'], 1)
            self.assertEqual(report['after']['textureTotal'], 2)
            self.assertEqual(report['delta']['textureTotal'], 1)
            self.assertEqual(report['delta']['noDirtyBuffer'], 1)
            self.assertEqual((output / 'sample.json').read_text(encoding='utf-8'),
                             json.dumps(report, ensure_ascii=False, indent=2) + '\n')
            self.assertTrue((output / 'hilog-before.txt').is_file())
            self.assertTrue((output / 'hilog-after.txt').is_file())


if __name__ == '__main__':
    unittest.main()

