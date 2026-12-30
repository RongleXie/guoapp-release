import 'dart:async';
import 'dart:ui' show AppLifecycleState;

import 'package:duanju_app/picture_in_picture.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

class _Native extends Fake implements NativePlayer {
  @override
  bool disposed = false;
  @override
  final release = <Future<void> Function()>[];

  @override
  Future<void> command(
    List<String> command, {
    bool waitForInitialization = true,
  }) => setProperty(command[1], command[2]);

  final props = {'wid': '100', 'vo': 'gpu-next'};
  int failures = 0;
  int restores = 0;
  final writes = <String>[];
  Completer<void>? binding;

  @override
  Future<String> getProperty(
    String property, {
    bool waitForInitialization = true,
  }) async => props[property]!;

  @override
  Future<void> setProperty(
    String property,
    String value, {
    bool waitForInitialization = true,
  }) async {
    writes.add('$property=$value');
    if (property == 'wid') {
      if (value == '100') {
        restores++;
        if (restores <= failures) {
          return; // Silent MPV rejection.
        }
      } else if (binding != null) {
        await binding!.future;
      }
    }
    props[property] = value;
  }
}

class _Player extends Fake implements Player {
  @override
  final _Native platform = _Native();
}

class _Host {
  static const channel = MethodChannel('guoapp/ohos/pip');
  static const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final player = _Player();
  final diagnostics = <String>[];
  final traceSettings = <bool>[];
  final updates = <bool>[];
  late final PictureInPicture pip;
  int queries = 0;
  int stops = 0;
  int requests = 0;
  Map<String, Object> status = {'supported': true, 'active': false};
  Completer<Object?>? query;
  Completer<Object?>? request;
  Completer<void>? automaticUpdate;

  Future<void> init(WidgetTester tester) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'pictureInPictureStatus':
          queries++;
          return query == null ? status : await query!.future;
        case 'enterPictureInPicture':
          requests++;
          return request == null ? {'requested': true} : await request!.future;
        case 'stopPictureInPicture':
          stops++;
        case 'updatePictureInPicture':
          if (call.arguments case {'traceEnabled': final bool enabled}) {
            traceSettings.add(enabled);
          }
          if (call.arguments case {'playing': final bool playing}) {
            updates.add(playing);
          }
          if (call.arguments case {'autoEnter': true}) {
            await automaticUpdate?.future;
          }
      }
      return null;
    });
    pip = PictureInPicture.forHarmonyOSTest()..onDiagnostic = diagnostics.add;
    // Audio-only or uninitialized playback may clear PiP before the initial
    // capability query completes. Do not drop that query.
    pip.clear();
    addTearDown(() {
      pip.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    });
    await tester.pump();
    pip.update(
      player: player,
      aspectRatio: 1.5,
      playing: false,
      hasPrevious: false,
      hasNext: true,
      autoEnter: false,
    );
    expect(pip.available, status['supported']);
  }

  void arm({void Function(String)? trace}) => pip.update(
    player: player,
    aspectRatio: 1.5,
    playing: true,
    hasPrevious: false,
    hasNext: true,
    autoEnter: true,
    onOhosTrace: trace,
  );

  Future<void> event(String name, [Object? args]) =>
      messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(MethodCall(name, args)),
        (reply) => codec.decodeEnvelope(reply!),
      );

  Future<void> changed(String? id, {int? sequence}) => event(
    'pictureInPictureChanged',
    {'active': id != null, 'surface': id, 'windowSequence': ?sequence},
  );

  Future<void> pending(String? id, {int sequence = 1}) => event(
    'pictureInPicturePending',
    {'surface': id, 'windowSequence': sequence},
  );
}

void main() {
  const timeout = Timeout(Duration(seconds: 90));

  for (final startedFirst in [false, true]) {
    testWidgets(
      'accepted entry prebinds once and waits for both completions, started first $startedFirst',
      (tester) async {
        final host = _Host();
        await host.init(tester);
        final native = host.player.platform;
        native.binding = Completer<void>();
        final pending = host.pending('200');
        await tester.pump();
        expect(native.props['vo'], 'null');
        expect(host.pip.active, isFalse);
        expect(host.pip.keepsPlaybackVisible, isTrue);
        Future<void>? started;
        if (startedFirst) {
          started = host.changed('200', sequence: 1);
          await tester.pump();
          expect(host.pip.active, isFalse);
        }
        native.binding!.complete();
        await pending;
        if (!startedFirst) {
          expect(host.pip.active, isFalse);
          host.status = {
            'supported': true,
            'active': false,
            'starting': true,
            'nativeStarting': true,
            'windowSequence': 1,
            'surfaceDetached': true,
          };
          await tester.pump(const Duration(seconds: 2));
          expect(native.props['wid'], '200');
          expect(host.pip.active, isFalse);
          started = host.changed('200', sequence: 1);
        }
        await started;
        expect(host.pip.active, isTrue);
        expect(native.writes.where((item) => item == 'wid=200').length, 1);
        expect(host.updates, [false]);
        host.pip.clear();
      },
      timeout: timeout,
    );
  }

  for (final clears in [false, true]) {
    testWidgets(
      'prebind completion cannot survive ${clears ? 'clear' : 'STOPPED'}',
      (tester) async {
        final host = _Host();
        await host.init(tester);
        final native = host.player.platform;
        native.binding = Completer<void>();
        final pending = host.pending('200');
        await tester.pump();
        Future<void>? stopped;
        if (clears) {
          host.pip.clear();
        } else {
          stopped = host.changed(null, sequence: 1);
        }
        native.binding!.complete();
        await pending;
        await stopped;
        await tester.pump();
        expect(host.pip.active, isFalse);
        expect(host.pip.shown, isFalse);
        expect(native.props, {'wid': '100', 'vo': 'gpu-next'});
        await host.changed('200', sequence: 1);
        expect(host.pip.shown, isFalse);
      },
      timeout: timeout,
    );
  }

  testWidgets(
    'old pending and terminal events cannot replace a newer accepted window',
    (tester) async {
      final host = _Host();
      await host.init(tester);
      await host.pending('200');
      await host.changed(null, sequence: 1);
      await host.pending('300', sequence: 2);
      await host.pending('200', sequence: 1);
      await host.changed(null, sequence: 1);
      await host.changed('200', sequence: 1);
      expect(host.player.platform.props['wid'], '300');
      expect(host.pip.shown, isTrue);
      expect(host.pip.active, isFalse);
      await host.changed('300', sequence: 2);
      expect(host.pip.active, isTrue);
      host.pip.clear();
    },
    timeout: timeout,
  );

  testWidgets(
    'prebound entry times out without STARTED and allows another window',
    (tester) async {
      final host = _Host();
      await host.init(tester);
      host.status = {
        'supported': true,
        'active': false,
        'starting': true,
        'nativeStarting': true,
        'surface': '200',
        'windowSequence': 1,
      };
      await host.pending('200');
      expect(host.player.platform.props['wid'], '200');
      await tester.pump(const Duration(seconds: 17));
      expect(host.stops, 1);
      expect(host.pip.shown, isFalse);
      expect(host.player.platform.props['wid'], '100');
      await host.pending('300', sequence: 2);
      await host.changed('300', sequence: 2);
      expect(host.pip.active, isTrue);
      host.pip.clear();
    },
    timeout: timeout,
  );

  testWidgets(
    'ordinary starting and invalid pending Surface wait for STARTED',
    (tester) async {
      final host = _Host();
      await host.init(tester);
      host.status = {
        'supported': true,
        'active': false,
        'starting': true,
        'nativeStarting': false,
        'surface': '200',
        'windowSequence': 1,
      };
      await host.event('refresh');
      await host.pending('0');
      expect(host.player.platform.writes, isEmpty);
      await host.changed('200', sequence: 1);
      expect(host.pip.active, isTrue);
      host.pip.clear();
    },
    timeout: timeout,
  );

  testWidgets(
    'a missing starting field during preparation is not a terminal status',
    (tester) async {
      final host = _Host();
      await host.init(tester);
      await host.pending('200');
      host.status = {
        'supported': false,
        'active': false,
        'surfaceDetached': true,
      };
      await host.event('refresh');
      expect(host.player.platform.props['wid'], '200');
      expect(host.pip.shown, isTrue);
      expect(host.pip.active, isFalse);
      await host.changed('200', sequence: 1);
      expect(host.pip.active, isTrue);
      host.pip.clear();
    },
    timeout: timeout,
  );

  testWidgets(
    'a cancelled pre-start advisory invalidates the prepared window',
    (tester) async {
      final host = _Host();
      await host.init(tester);
      final logs = <String>[];
      host.arm(trace: logs.add);
      await host.pending('987654321');
      expect(logs.first, '[GuoPiP] dart window=1 pending cancelled=false');
      expect(logs.any((line) => line.contains(' bind ok ')), isTrue);
      expect(logs.any((line) => line.contains('987654321')), isFalse);
      logs.clear();
      await host.event('pictureInPicturePending', {
        'cancelled': true,
        'windowSequence': 1,
      });
      expect(logs.first, '[GuoPiP] dart window=1 pending cancelled=true');
      expect(logs.any((line) => line.contains(' restore ok ')), isTrue);
      logs.clear();
      await host.changed('200', sequence: 1);
      expect(logs, isEmpty);
      expect(host.pip.shown, isFalse);
      expect(host.player.platform.props['wid'], '100');
      await host.pending('300', sequence: 2);
      await host.changed('300', sequence: 2);
      expect(host.pip.active, isTrue);
      host.pip.clear();
    },
    timeout: timeout,
  );

  testWidgets(
    'replacing the player while preparing cannot activate its old binding',
    (tester) async {
      final host = _Host();
      await host.init(tester);
      final old = host.player.platform;
      old.binding = Completer<void>();
      final pending = host.pending('200');
      await tester.pump();
      final replacement = _Player();
      host.pip.update(
        player: replacement,
        aspectRatio: 1.5,
        playing: false,
        hasPrevious: false,
        hasNext: true,
        autoEnter: false,
      );
      final started = host.changed('200', sequence: 1);
      old.binding!.complete();
      await pending;
      await started;
      expect(old.props, {'wid': '100', 'vo': 'gpu-next'});
      expect(replacement.platform.props, {'wid': '200', 'vo': 'gpu-next'});
      expect(host.pip.active, isTrue);
      host.pip.clear();
    },
    timeout: timeout,
  );

  testWidgets(
    'a rejected manual request restores preparation and rejects late STARTED',
    (tester) async {
      final host = _Host();
      await host.init(tester);
      host.request = Completer<Object?>();
      final entry = host.pip.enter(1.5);
      await host.pending('200');
      host.request!.completeError(PlatformException(code: 'pip'));
      await entry;
      await tester.pump();
      await host.changed('200', sequence: 1);
      expect(host.stops, 1);
      expect(host.pip.shown, isFalse);
      expect(host.player.platform.props['wid'], '100');
    },
    timeout: timeout,
  );

  testWidgets(
    'STARTED with a new Surface supersedes the prepared destination',
    (tester) async {
      final host = _Host();
      await host.init(tester);
      final native = host.player.platform;
      native.binding = Completer<void>();
      final pending = host.pending('200');
      await tester.pump();
      final started = host.changed('300', sequence: 1);
      native.binding!.complete();
      await pending;
      await started;
      expect(host.pip.active, isTrue);
      expect(native.props, {'wid': '300', 'vo': 'gpu-next'});
      host.pip.clear();
    },
    timeout: timeout,
  );

  test('HarmonyOS system PiP does not render a second Flutter video layer', () {
    final pip = PictureInPicture.instance;

    expect(
      pip.shouldRenderFlutterPipOverlay(shown: true, harmonyOS: true),
      isFalse,
    );
    expect(
      pip.shouldRenderFlutterPipOverlay(shown: true, harmonyOS: false),
      isTrue,
    );
  });

  testWidgets('OHOS timing probes can be silenced and cannot fail PiP', (
    tester,
  ) async {
    final host = _Host();
    await host.init(tester);
    final logs = <String>[];
    host.arm(trace: logs.add);
    await host.changed('987654321');
    expect(logs.any((line) => line.contains('mpv request=')), isTrue);
    expect(logs.any((line) => line.contains('987654321')), isFalse);
    logs.clear();
    host.arm();
    await host.changed(null);
    expect(host.traceSettings, [false, true, false]);
    expect(logs, isEmpty);
    host.arm(trace: (_) => throw StateError('logger unavailable'));
    await host.changed('300');
    expect(host.pip.active, isTrue);
    await host.changed(null);
    expect(host.player.platform.props['wid'], '100');
    expect(host.pip.shown, isFalse);
    expect(host.diagnostics, isEmpty);
    host.pip.clear();
  }, timeout: timeout);

  testWidgets(
    'entry protects playback before hiding the page and preserves pause',
    (tester) async {
      final host = _Host();
      await host.init(tester);
      final pip = host.pip;
      expect(pip.keepsPlaybackVisible, isFalse);
      host.request = Completer<Object?>();
      final entry = pip.enter(1.5);
      await pip.enter(1.5);
      expect(host.requests, 1);
      expect(pip.keepsPlaybackVisible, isTrue);
      expect(pip.shown, isFalse);
      host.status = {'supported': true, 'active': false, 'starting': true};
      await tester.pump(const Duration(seconds: 2));
      expect(pip.shown, isFalse);
      await host.event('pictureInPicturePending');
      expect(pip.shown, isTrue);
      expect(pip.keepsPlaybackVisible, isTrue);
      host.player.platform.binding = Completer<void>();
      final start = host.changed('200');
      await tester.pump();
      expect(pip.active, isFalse);
      expect(pip.keepsPlaybackVisible, isTrue);
      host.player.platform.binding!.complete();
      await start;
      host.request!.complete(null);
      await entry;
      expect(pip.active, isTrue);
      expect(host.updates, [false]);
      await host.changed(null);
      expect(pip.keepsPlaybackVisible, isTrue);
      await tester.pump(const Duration(milliseconds: 700));
      expect(pip.keepsPlaybackVisible, isFalse);
    },
    timeout: timeout,
  );

  testWidgets(
    'automatic entry protects playback before native pending callback',
    (tester) async {
      final host = _Host();
      await host.init(tester);
      host.arm();
      host.pip.handleLifecycleForTesting(AppLifecycleState.hidden);
      expect(host.pip.keepsPlaybackVisible, isTrue);
      expect(host.pip.shown, isFalse);
      host.status = {
        'supported': false,
        'active': false,
        'surfaceDetached': true,
      };
      await host.event('refresh');
      host.arm();
      expect(host.pip.keepsPlaybackVisible, isTrue);

      await host.event('pictureInPicturePending');
      expect(host.pip.keepsPlaybackVisible, isTrue);
      expect(host.pip.shown, isTrue);

      await host.changed('200');
      expect(host.pip.active, isTrue);
      host.pip.clear();
    },
    timeout: timeout,
  );

  testWidgets('automatic stop before pending releases protection and rearms', (
    tester,
  ) async {
    final host = _Host();
    await host.init(tester);
    host.arm();
    host.pip.handleLifecycleForTesting(AppLifecycleState.hidden);
    expect(host.pip.keepsPlaybackVisible, isTrue);
    final changes = <bool>[];
    host.pip.addListener(() => changes.add(host.pip.keepsPlaybackVisible));
    await host.changed(null);
    expect(changes, [false]);
    expect(host.pip.shown, isFalse);
    expect(host.player.platform.restores, 0);
    await tester.pump(const Duration(seconds: 5));
    expect(changes, [false]);
    host.pip.handleLifecycleForTesting(AppLifecycleState.resumed);
    await tester.pump();
    host.arm();
    expect(host.updates, [false, true, true]);
    host.pip.handleLifecycleForTesting(AppLifecycleState.hidden);
    await host.event('pictureInPicturePending');
    await host.changed('200');
    expect(host.pip.active, isTrue);
    host.pip.clear();
  }, timeout: timeout);

  testWidgets('late automatic stop after resume invalidates the last update', (
    tester,
  ) async {
    final host = _Host();
    await host.init(tester);
    host.arm();
    host.pip.handleLifecycleForTesting(AppLifecycleState.hidden);
    await tester.pump(const Duration(seconds: 4));
    host.pip.handleLifecycleForTesting(AppLifecycleState.resumed);
    await tester.pump();
    host.pip.addListener(host.arm);
    await host.changed(null);
    expect(host.updates, [false, true, true]);
    expect(host.player.platform.restores, 0);
    host.pip.removeListener(host.arm);
  }, timeout: timeout);

  testWidgets('unsupported automatic start does not delay background pause', (
    tester,
  ) async {
    final host = _Host()..status = {'supported': false, 'active': false};
    await host.init(tester);
    host.arm();
    host.pip.handleLifecycleForTesting(AppLifecycleState.hidden);
    expect(host.updates, isEmpty);
    expect(host.pip.keepsPlaybackVisible, isFalse);
  }, timeout: timeout);

  testWidgets('rejected automatic start releases protection without retrying', (
    tester,
  ) async {
    final host = _Host();
    await host.init(tester);
    host.automaticUpdate = Completer<void>();
    host.arm();
    host.pip.handleLifecycleForTesting(AppLifecycleState.hidden);
    host.pip.addListener(host.arm);
    host.automaticUpdate!.completeError(PlatformException(code: 'pip'));
    await tester.pump();
    host.pip.removeListener(host.arm);
    expect(host.updates, [false, true]);
    expect(host.pip.keepsPlaybackVisible, isFalse);
    host.pip.handleLifecycleForTesting(AppLifecycleState.paused);
    expect(host.pip.keepsPlaybackVisible, isFalse);
    host.automaticUpdate = null;
    host.arm();
    expect(host.updates, [false, true, true]);
  }, timeout: timeout);

  testWidgets('a stale failure cannot disarm a newer automatic update', (
    tester,
  ) async {
    final host = _Host();
    await host.init(tester);
    final old = host.automaticUpdate = Completer<void>();
    host.arm();
    host.automaticUpdate = null;
    await host.event('refresh');
    host.arm();
    old.completeError(PlatformException(code: 'pip'));
    await tester.pump();
    host.pip.handleLifecycleForTesting(AppLifecycleState.hidden);
    expect(host.pip.keepsPlaybackVisible, isTrue);
    host.pip.clear();
  }, timeout: timeout);

  testWidgets('paused playback does not arm automatic entry protection', (
    tester,
  ) async {
    final host = _Host();
    await host.init(tester);
    host.pip.handleLifecycleForTesting(AppLifecycleState.hidden);
    expect(host.pip.keepsPlaybackVisible, isFalse);
    expect(host.pip.shown, isFalse);
  }, timeout: timeout);

  testWidgets(
    'automatic entry protection expires and returns to background policy',
    (tester) async {
      final host = _Host();
      await host.init(tester);
      host.arm();
      host.pip.handleLifecycleForTesting(AppLifecycleState.hidden);
      expect(host.pip.keepsPlaybackVisible, isTrue);
      await tester.pump(const Duration(seconds: 4));
      expect(host.pip.keepsPlaybackVisible, isFalse);
      expect(host.pip.shown, isFalse);
    },
    timeout: timeout,
  );

  testWidgets(
    'requested before callback and detached STARTED reconcile on refresh',
    (tester) async {
      final host = _Host();
      await host.init(tester);
      await host.pip.enter(1.5);
      expect(host.pip.shown, isTrue);
      host.status = {'active': true, 'surfaceDetached': true};
      await tester.pump(const Duration(seconds: 2));
      expect(host.pip.active, isFalse);
      expect(host.pip.keepsPlaybackVisible, isTrue);
      expect(host.player.platform.props['wid'], '100');
      host.status = {'active': true, 'supported': true, 'surface': '300'};
      await host.event('refresh');
      expect(host.pip.active, isTrue);
      expect(host.player.platform.props['wid'], '300');
      final count = host.queries;
      await tester.pump(const Duration(seconds: 20));
      expect(host.queries, count);
      host.pip.clear();
    },
    timeout: timeout,
  );

  testWidgets('failed entry after pending cancels the watch and allows retry', (
    tester,
  ) async {
    final host = _Host();
    await host.init(tester);
    host.request = Completer<Object?>();
    final entry = host.pip.enter(1.5);
    await host.event('pictureInPicturePending');
    host.request!.completeError(PlatformException(code: 'pip'));
    await entry;
    expect(host.pip.shown, isFalse);
    expect(host.pip.keepsPlaybackVisible, isFalse);
    final queries = host.queries;
    await tester.pump(const Duration(seconds: 20));
    expect(host.queries, queries);
    host.request = null;
    await host.pip.enter(1.5);
    expect(host.requests, 2);
    host.pip.clear();
  }, timeout: timeout);

  testWidgets('final status read completes before pending can time out', (
    tester,
  ) async {
    final host = _Host();
    await host.init(tester);
    await host.event('pictureInPicturePending');
    await tester.pump(const Duration(seconds: 14));
    host.query = Completer<Object?>();
    await tester.pump(const Duration(seconds: 2));
    expect(host.pip.shown, isTrue);
    host.query!.complete({'supported': true, 'active': true, 'surface': '200'});
    await tester.pump();
    expect(host.pip.active, isTrue);
    expect(host.stops, 0);
    host.pip.clear();
  }, timeout: timeout);

  testWidgets(
    'no entry callback or status response times out and can be retried',
    (tester) async {
      final host = _Host();
      await host.init(tester);
      host.request = Completer<Object?>();
      host.query = Completer<Object?>();
      final entry = host.pip.enter(1.5);
      await tester.pump(const Duration(seconds: 21));
      await entry;
      expect(host.stops, 1);
      expect(host.pip.keepsPlaybackVisible, isFalse);
      expect(host.pip.shown, isFalse);
      expect(host.pip.available, isTrue);
      host.request!.complete({'requested': true});
      host.query!.complete({'active': true, 'surface': '300'});
      await tester.pump();
      expect(host.pip.shown, isFalse);
      expect(host.player.platform.props['wid'], '100');
    },
    timeout: timeout,
  );

  testWidgets('a stale status cannot resurrect PiP after STOPPED or clear', (
    tester,
  ) async {
    final host = _Host();
    await host.init(tester);
    await host.changed('200');
    host.query = Completer<Object?>();
    final query = host.event('refresh');
    await host.changed(null);
    host.query!.complete({'active': true, 'surface': '300'});
    await query;
    expect(host.pip.shown, isFalse);
    expect(host.player.platform.props['wid'], '100');
    host.query = Completer<Object?>();
    final next = host.event('refresh');
    await host.event('pictureInPicturePending');
    host.pip.clear();
    host.query!.complete({'active': true, 'surface': '400'});
    await next;
    await host.changed('500');
    expect(host.pip.shown, isFalse);
    expect(host.pip.keepsPlaybackVisible, isFalse);
    expect(host.player.platform.props['wid'], '100');
  }, timeout: timeout);

  testWidgets('older inactive status cannot undo a later STARTED event', (
    tester,
  ) async {
    final host = _Host();
    await host.init(tester);
    await host.changed('200');
    host.query = Completer<Object?>();
    final old = host.event('refresh');
    await host.changed('200');
    host.query!.complete({'supported': true, 'active': false});
    await old;
    expect(host.pip.active, isTrue);
    expect(host.player.platform.props['wid'], '200');
    host.pip.clear();
  }, timeout: timeout);

  testWidgets(
    'a stalled native write remains serialized with late restoration',
    (tester) async {
      final host = _Host();
      await host.init(tester);
      final player = host.player.platform;
      player.binding = Completer<void>();
      final start = host.changed('200');
      await tester.pump();
      await tester.pump(const Duration(seconds: 11));
      await start;
      expect(host.stops, 1);
      expect(host.pip.restoreFailed, isTrue);
      expect(host.pip.keepsPlaybackVisible, isFalse);
      expect(player.restores, 0);
      player.binding!.complete();
      await tester.pump();
      expect(player.props, {'wid': '100', 'vo': 'gpu-next'});
      expect(player.restores, 1);
      expect(host.pip.restoreFailed, isTrue);
      await host.pip.retryRestore();
      expect(host.pip.shown, isFalse);
    },
    timeout: timeout,
  );

  testWidgets('confirmed foreground return restores once before STOPPED', (
    tester,
  ) async {
    final host = _Host();
    await host.init(tester);
    await host.changed('200');
    host.status = {
      'supported': true,
      'active': true,
      'surface': '200',
      'returning': true,
    };
    await host.event('refresh');
    expect(host.pip.shown, isFalse);
    expect(host.player.platform.props['wid'], '100');
    expect(host.updates, [false]);
    await host.event('refresh');
    await host.changed(null);
    expect(host.player.platform.restores, 1);
    expect(host.stops, 0);
    await tester.pump(const Duration(milliseconds: 700));
  }, timeout: timeout);

  testWidgets('cancelled expand rebinds the active window on refresh', (
    tester,
  ) async {
    final host = _Host();
    await host.init(tester);
    await host.changed('200');
    host.status = {
      'supported': true,
      'active': true,
      'surface': '200',
      'returning': true,
    };
    await host.event('refresh');
    expect(host.player.platform.props['wid'], '100');
    host.status = {'supported': true, 'active': true, 'surface': '300'};
    await host.event('refresh');
    expect(host.pip.active, isTrue);
    expect(host.player.platform.props['wid'], '300');
    host.pip.clear();
  }, timeout: timeout);

  testWidgets(
    'STOPPED during early restore does not lose auto-entry or retry twice',
    (tester) async {
      final host = _Host();
      await host.init(tester);
      host.arm();
      await host.changed('200');
      host.status = {
        'supported': true,
        'active': true,
        'surface': '200',
        'returning': true,
      };
      host.player.platform.failures = 1;
      final restore = host.event('refresh');
      await tester.pump();
      expect(host.pip.shown, isTrue);
      await host.changed(null);
      await tester.pump(const Duration(milliseconds: 150));
      await restore;
      expect(host.player.platform.restores, 2);
      expect(host.pip.shown, isFalse);
      host.arm();
      await tester.pump(const Duration(milliseconds: 700));
      host.pip.handleLifecycleForTesting(AppLifecycleState.hidden);
      expect(host.pip.keepsPlaybackVisible, isTrue);
      await host.changed('300');
      expect(host.player.platform.props['wid'], '300');
      host.pip.clear();
    },
    timeout: timeout,
  );

  testWidgets('restoration stays covered until original output is read back', (
    tester,
  ) async {
    final host = _Host();
    await host.init(tester);
    await host.changed('200');
    host.player.platform.failures = 1;
    final stop = host.changed(null);
    await tester.pump();
    expect(host.pip.shown, isTrue);
    expect(host.player.platform.props['wid'], '200');
    await tester.pump(const Duration(milliseconds: 150));
    await stop;
    expect(host.pip.shown, isFalse);
    expect(host.player.platform.props, {'wid': '100', 'vo': 'gpu-next'});
    expect(host.diagnostics, isNotEmpty);
    await tester.pump(const Duration(milliseconds: 700));
  }, timeout: timeout);

  testWidgets(
    'persistent restore failure exposes a retry without reporting success',
    (tester) async {
      final host = _Host();
      await host.init(tester);
      await host.changed('200');
      host.player.platform.failures = 3;
      final stop = host.changed(null);
      await tester.pump();
      await host.changed(null);
      await tester.pump(const Duration(seconds: 1));
      await stop;
      await host.changed(null);
      expect(host.pip.shown, isTrue);
      expect(host.pip.restoreFailed, isTrue);
      expect(host.pip.systemWindowActive, isFalse);
      expect(host.pip.keepsPlaybackVisible, isFalse);
      expect(host.player.platform.restores, 3);
      await host.pip.retryRestore();
      expect(host.pip.shown, isFalse);
      expect(host.pip.restoreFailed, isFalse);
      expect(host.player.platform.props['wid'], '100');
      await tester.pump(const Duration(milliseconds: 700));
    },
    timeout: timeout,
  );

  testWidgets('reentry supersedes a scheduled restore retry', (tester) async {
    final host = _Host();
    await host.init(tester);
    await host.changed('200');
    host.player.platform.failures = 1;
    final stop = host.changed(null);
    await tester.pump();
    await host.changed('300');
    await tester.pump(const Duration(seconds: 1));
    await stop;
    expect(host.pip.active, isTrue);
    expect(host.player.platform.props['wid'], '300');
    expect(host.player.platform.restores, 1);
    host.pip.clear();
  }, timeout: timeout);
}
