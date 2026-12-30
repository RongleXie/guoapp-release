import 'dart:async';

import 'package:duanju_app/ohos_video_surface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

class _Player extends Fake implements NativePlayer {
  @override
  bool disposed = false;
  @override
  final release = <Future<void> Function()>[];
  final commands = <List<String>>[];

  final properties = {'wid': '100', 'vo': 'gpu-next'};
  final writes = <String>[];
  final reads = <String>[];
  Future<void> Function(String property)? beforeRead;
  Future<void> Function(String write)? beforeWrite;
  String? reject;
  String? ignore;

  @override
  Future<void> command(
    List<String> command, {
    bool waitForInitialization = true,
  }) async {
    commands.add(command);
    if (command.length != 3 || command[0] != 'set' || command[1] != 'vo') {
      throw StateError('Unexpected command');
    }
    await setProperty(command[1], command[2]);
  }

  @override
  Future<String> getProperty(
    String property, {
    bool waitForInitialization = true,
  }) async {
    if (disposed) throw StateError('Already disposed');
    if (beforeRead != null) await beforeRead!(property);
    reads.add('$property=${properties[property]}');
    return properties[property]!;
  }

  @override
  Future<void> setProperty(
    String property,
    String value, {
    bool waitForInitialization = true,
  }) async {
    if (disposed) throw StateError('Already disposed');
    final write = '$property=$value';
    writes.add(write);
    if (beforeWrite != null) await beforeWrite!(write);
    if (write == reject) throw StateError('Rejected $write');
    if (write != ignore) properties[property] = value;
  }
}

void main() {
  late _Player player;
  late OhosVideoSurface output;
  setUp(() {
    player = _Player();
    output = OhosVideoSurface();
  });

  test(
    'rapid switches keep the latest target and restore the original texture',
    () async {
      await output.switchTo(player, '200');
      await Future.wait([
        output.switchTo(player, '300'),
        output.switchTo(null, null),
      ]);
      expect(player.writes, [
        for (final wid in [200, 100]) ...['vo=null', 'wid=$wid', 'vo=gpu-next'],
      ]);
    },
  );

  test('returning to the last surface waits for an in-flight bind', () async {
    await output.switchTo(player, '200');
    final writing = Completer<void>();
    final resume = Completer<void>();
    player.beforeWrite = (write) async {
      if (write == 'wid=300') {
        writing.complete();
        await resume.future;
      }
    };

    final changing = output.switchTo(player, '300');
    await writing.future;
    player.reads.clear();
    final returning = output.switchTo(player, '200').then((_) {
      return (resume.isCompleted, player.reads.toList());
    });
    await Future<void>.delayed(Duration.zero);
    resume.complete();
    await changing;
    final (waited, reads) = await returning;
    expect(
      [waited, player.properties['wid'], player.properties['vo']],
      [true, '200', 'gpu-next'],
    );
    expect(reads, [
      'wid=300',
      'vo=gpu-next',
      'vo=null',
      'wid=200',
      'vo=gpu-next',
    ]);
    await output.switchTo(null, null);
    expect(player.properties, {'wid': '100', 'vo': 'gpu-next'});
  });

  test('vo uses commands without disclosing the surface ID', () async {
    await output.switchTo(player, '200');
    await output.switchTo(null, null);
    expect(player.commands, [
      for (var i = 0; i < 2; i++) ...[
        ['set', 'vo', 'null'],
        ['set', 'vo', 'gpu-next'],
      ],
    ]);
    expect(player.release, isEmpty);
  });

  test('restore during disable never writes a closed PiP surface', () async {
    final gate = Completer<void>();
    final begun = Completer<void>();
    player.beforeWrite = (write) async {
      if (write == 'vo=null' && !begun.isCompleted) {
        begun.complete();
        await gate.future;
      }
    };
    final start = output.switchTo(player, '200');
    await begun.future;
    final stop = output.switchTo(null, null);
    gate.complete();
    await Future.wait([start, stop]);
    expect(player.writes, ['vo=null', 'wid=100', 'vo=gpu-next']);
    expect(player.reads.last, 'vo=gpu-next');
    expect(player.release, isEmpty);
  });

  test('a silent disable rejection never changes wid', () async {
    player.ignore = 'vo=null';
    await expectLater(output.switchTo(player, '200'), throwsStateError);
    expect(player.writes.where((write) => write.startsWith('wid=')), isEmpty);
    expect(player.properties, {'wid': '100', 'vo': 'gpu-next'});
    expect(player.release, isEmpty);
    player.ignore = null;
    await output.switchTo(player, '300');
    await output.switchTo(null, null);
    expect(player.properties['wid'], '100');
  });

  test('dispose with a missing command reply frees the next player', () async {
    final gate = Completer<void>();
    final begun = Completer<void>();
    player.beforeWrite = (write) async {
      if (write == 'vo=null') {
        begun.complete();
        await gate.future;
      }
    };
    final pending = output.switchTo(player, '200');
    await begun.future;
    expect(player.release, hasLength(1));
    final failed = expectLater(pending, throwsStateError);
    final replacement = _Player();
    final next = output.switchTo(replacement, '300');
    player.disposed = true;
    for (final release in player.release) {
      await release();
    }
    await failed;
    await next.timeout(const Duration(seconds: 2));
    expect(replacement.properties['wid'], '300');
    gate.complete();
    await Future<void>.delayed(Duration.zero);
    expect(player.writes, ['vo=null']);
    expect(replacement.properties['wid'], '300');
  });

  for (final property in ['wid', 'vo']) {
    test(
      'stop during initial $property read leaves the original output intact',
      () async {
        final reading = Completer<void>();
        final resume = Completer<void>();
        player.beforeRead = (name) async {
          if (name != property || reading.isCompleted) return;
          reading.complete();
          await resume.future;
        };
        final start = output.switchTo(player, '200');
        await reading.future;
        final stop = output.switchTo(null, null);
        resume.complete();
        await Future.wait([start, stop]);
        expect(player.writes, isEmpty);
        expect(player.reads, ['wid=100', if (property == 'vo') 'vo=gpu-next']);

        // The abandoned read must not pin an old texture for the next window.
        player.properties['wid'] = '110';
        await output.switchTo(player, '300');
        await output.switchTo(null, null);
        expect(player.properties['wid'], '110');
      },
    );
  }

  test('an idle duplicate is skipped only for a live player', () async {
    await output.switchTo(player, '200');
    player.writes.clear();
    await output.switchTo(player, '200');
    await Future.wait([
      output.switchTo(player, '300'),
      output.switchTo(player, '200'),
    ]);
    expect(player.writes, isEmpty);
    player.disposed = true;
    await expectLater(output.switchTo(player, '200'), throwsStateError);
    expect(player.writes, isEmpty);
  });

  test('the prior player is restored before rebinding', () async {
    final replacement = _Player()..properties['wid'] = '500';
    await output.switchTo(player, '200');
    await output.switchTo(replacement, '200');
    expect(player.properties['wid'], '100');
    expect(replacement.properties['wid'], '200');
    await output.switchTo(null, null);
    expect(replacement.properties['wid'], '500');
  });

  test('one timing summary per switch excludes native property values', () async {
    final traces = <String>[];
    output = OhosVideoSurface(onTrace: traces.add);
    player.properties['wid'] = '949723465892354';
    await output.switchTo(player, '987654321012345');
    await output.switchTo(null, null);
    expect(traces, hasLength(2));
    expect(traces.first, contains('bind'));
    expect(traces.last, contains('restore'));
    for (final line in traces) {
      expect(
        line,
        contains(
          RegExp(
            r'disable=\d+ readDisabled=\d+ writeWid=\d+ enable=\d+ readWid=\d+ readVo=\d+',
          ),
        ),
      );
      expect(line, isNot(contains('949723465892354')));
      expect(line, isNot(contains('987654321012345')));
      expect(line, isNot(contains('gpu-next')));
    }
  });

  test('diagnostic failures do not block restoration', () async {
    output = OhosVideoSurface(onTrace: (_) => throw StateError('log failed'));
    await output.switchTo(player, '200');
    await output.switchTo(null, null).timeout(const Duration(seconds: 2));
    expect(player.properties, {'wid': '100', 'vo': 'gpu-next'});
  });

  test('rejected restore reports only actual property operations', () async {
    final traces = <String>[];
    output = OhosVideoSurface(onTrace: traces.add);
    await output.switchTo(player, '200');
    player.ignore = 'wid=100';
    await expectLater(output.switchTo(null, null), throwsStateError);
    expect(traces.last, contains('restore failed'));
    expect(traces.last, contains('readWid='));
    expect(traces.last, isNot(contains('readVo=')));
  });

  test(
    'released player does not block a new player or receive writes',
    () async {
      await output.switchTo(player, '200');
      player.disposed = true;
      final replacement = _Player();
      await output.switchTo(replacement, '200');
      expect(player.writes, hasLength(3));
      expect(replacement.properties['wid'], '200');
      replacement.disposed = true;
      await output.switchTo(null, null);
    },
  );

  test('invalid or unready surfaces do not change video properties', () async {
    for (final id in ['', '0', '-1', 'NaN']) {
      await expectLater(output.switchTo(player, id), throwsStateError);
    }
    await expectLater(output.switchTo(null, '200'), throwsStateError);
    player.properties['vo'] = 'null';
    await expectLater(output.switchTo(player, '200'), throwsStateError);
    player.properties.addAll({'vo': 'gpu-next', 'wid': '0'});
    await expectLater(output.switchTo(player, '200'), throwsStateError);
    expect(player.writes, isEmpty);
  });

  test(
    'failed replacement surface recovers original output and queue',
    () async {
      await output.switchTo(player, '200');
      player.reject = 'wid=300';
      await expectLater(output.switchTo(player, '300'), throwsStateError);
      expect(player.properties, {'vo': 'gpu-next', 'wid': '100'});
      await output.switchTo(player, '400');
      expect(player.properties['wid'], '400');
    },
  );

  test('silent libmpv write failure is detected and rolled back', () async {
    player.ignore = 'wid=200';
    await expectLater(output.switchTo(player, '200'), throwsStateError);
    expect(player.properties, {'vo': 'gpu-next', 'wid': '100'});
  });

  test('failed restoration can be retried after a transient failure', () async {
    await output.switchTo(player, '200');
    player.reject = 'wid=100';
    await expectLater(output.switchTo(null, null), throwsStateError);
    expect(player.properties['vo'], 'gpu-next');
    player.reject = null;
    await output.switchTo(null, null);
    expect(player.properties['wid'], '100');
  });
}
