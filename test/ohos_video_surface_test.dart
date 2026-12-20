import 'package:duanju_app/ohos_video_surface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

class _Player extends Fake implements NativePlayer {
  @override
  bool disposed = false;

  final properties = {'wid': '100', 'vo': 'gpu-next'};
  final writes = <String>[];
  String? reject;
  String? ignore;

  @override
  Future<String> getProperty(
    String property, {
    bool waitForInitialization = true,
  }) async {
    if (disposed) throw StateError('Already disposed');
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
    'rapid switches are serialized and restore the original texture',
    () async {
      await Future.wait([
        output.switchTo(player, '200'),
        output.switchTo(player, '200'),
        output.switchTo(player, '300'),
        output.switchTo(null, null),
        output.switchTo(null, null),
      ]);
      expect(player.writes, [
        for (final wid in [200, 300, 100]) ...[
          'vo=null',
          'wid=$wid',
          'vo=gpu-next',
        ],
      ]);
    },
  );

  test('the prior player is restored before rebinding', () async {
    final replacement = _Player()..properties['wid'] = '500';
    await output.switchTo(player, '200');
    await output.switchTo(replacement, '200');
    expect(player.properties['wid'], '100');
    expect(replacement.properties['wid'], '200');
    await output.switchTo(null, null);
    expect(replacement.properties['wid'], '500');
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

  test('direct mode binds without a media-kit controller', () async {
    final direct = OhosVideoSurface(direct: true);
    player.properties['wid'] = '0';
    player.properties['vo'] = 'null';
    await direct.switchTo(player, '200');
    expect(player.properties, {
      'vo': 'gpu-next',
      'wid': '200',
      'hwdec': 'auto',
      'vid': 'auto',
      'force-window': 'yes',
    });
    await direct.switchTo(null, null);
    expect(player.properties['wid'], '0');
  });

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
