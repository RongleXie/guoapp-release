import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/download_converter.dart';
import 'package:duanju_app/download_merge.dart';
import 'package:duanju_app/media_pipeline.dart';
import 'package:flutter_test/flutter_test.dart';

// Optional host smoke test. Requires ffmpeg with libx264, plus ffprobe.
void main() {
  test(
    'OHOS command line remuxes local MP4 and HLS then merges both',
    () async {
      final root = await Directory.systemTemp.createTemp('guoapp media ');
      addTearDown(() => root.delete(recursive: true));
      Future<String> execute(String program, List<String> args) async {
        final result = await Process.run(
          program,
          args,
          workingDirectory: root.path,
        );
        expect(result.exitCode, 0, reason: '$program $args\n${result.stderr}');
        return result.stdout as String;
      }

      Future<void> ffmpeg(List<String> args) async {
        await execute('ffmpeg', [
          '-hide_banner',
          '-loglevel',
          'error',
          '-nostdin',
          '-y',
          ...args,
        ]);
      }

      const local = ['-protocol_whitelist', 'file,crypto,data'];
      Future<void> checkOutput(String name, double seconds) async {
        final json = await execute('ffprobe', [
          '-v',
          'error',
          '-hide_banner',
          '-print_format',
          'json',
          '-show_format',
          '-show_streams',
          ...local,
          '-i',
          name,
        ]);
        final probe = MediaProbe(jsonDecode(json) as Map<String, dynamic>);
        verifyMediaDuration(probe, seconds);
        expect(probe.videoCodec, 'h264');
        expect(probe.audioCodec, 'aac');
        expect(probe.duration, closeTo(seconds, 0.3));
      }

      await ffmpeg([
        '-f',
        'lavfi',
        '-i',
        'testsrc=size=160x90:rate=12',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:sample_rate=44100',
        '-t',
        '2',
        '-c:v',
        'libx264',
        '-g',
        '12',
        '-pix_fmt',
        'yuv420p',
        '-c:a',
        'aac',
        'source.mp4',
      ]);
      await ffmpeg([
        '-i',
        'source.mp4',
        '-c',
        'copy',
        '-hls_time',
        '1',
        '-hls_list_size',
        '0',
        '-hls_segment_filename',
        'segment%03d.ts',
        'index.m3u8',
      ]);
      for (final entry in {
        'source.mp4': 'first clip.mp4',
        'index.m3u8': 'second clip.mp4',
      }.entries) {
        final work = (input: entry.key, key: '', output: entry.value);
        await ffmpeg([
          ...local,
          ...DownloadConverter.arguments(work, platform: 'ohos'),
        ]);
        await checkOutput(entry.value, 2);
      }
      await File.fromUri(root.uri.resolve('concat.txt')).writeAsString(
        "ffconcat version 1.0\nfile 'first clip.mp4'\nfile 'second clip.mp4'\n",
      );
      await ffmpeg([
        ...local,
        ...DownloadMerge.arguments('concat.txt', 'merged.mp4', faststart: true),
      ]);
      await checkOutput('merged.mp4', 4);
    },
    skip: !const bool.fromEnvironment('GUOAPP_FFMPEG_SMOKE'),
  );
}
