import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/download_overview.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/merge_queue.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/detail/detail_page.dart';
import 'package:duanju_app/ui/downloads/downloaded_drama_page.dart';
import 'package:duanju_app/ui/player/playback_handle.dart';
import 'package:duanju_app/ui/player/playback_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

class _Repository extends FakeRepository {
  @override
  Future<CoverAsset> cover(Drama drama, {bool force = false}) =>
      Completer<CoverAsset>().future;

  @override
  Future<PlaybackPlan?> localPlayback(Drama drama, Episode episode) async =>
      const PlaybackPlan(url: 'file:///download.mp4', local: true);
}

class _DelayedRepository extends _Repository {
  final detailGate = Completer<DramaDetail>();

  @override
  Future<DramaDetail> detail(Drama drama) => detailGate.future;
}

class _Controller extends Fake implements VideoController {
  _Controller(this.player);

  @override
  final Player player;

  @override
  final notifier = ValueNotifier<PlatformVideoController?>(null);

  @override
  Future<void> setSize({int? width, int? height}) async {}
}

class _Navigator extends Navigator {
  const _Navigator({super.key, required super.onGenerateRoute});

  @override
  NavigatorState createState() => _NavigatorState();
}

class _NavigatorState extends NavigatorState {
  bool rejectPush = false;
  Completer<void>? closeGate;

  @override
  Future<T?> push<T extends Object?>(Route<T> route) {
    if (rejectPush) throw StateError('navigation failed');
    final closed = super.push(route);
    final gate = closeGate;
    return gate == null
        ? closed
        : closed.then((result) async {
            await gate.future;
            return result;
          });
  }
}

Future<void> _pump(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
  await tester.pump();
}

Future<GlobalKey<_NavigatorState>> _mount(
  WidgetTester tester,
  _Repository repository,
  Widget page,
) async {
  tester.view.physicalSize = const Size(450, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
  final navigator = GlobalKey<_NavigatorState>();
  await tester.pumpWidget(
    AppScope(
      repository: repository,
      formFactor: FormFactor.phone,
      child: MaterialApp(
        theme: ThemeData.dark(),
        builder: (_, _) => _Navigator(
          key: navigator,
          onGenerateRoute: (_) => MaterialPageRoute<void>(builder: (_) => page),
        ),
      ),
    ),
  );
  await _pump(tester);
  return navigator;
}

Future<Widget> _downloads(
  LocalStore store,
  _Repository repository,
  Drama show,
) async {
  repository.jobs = [downloadJob(show, 1)];
  final overview = DownloadOverview(
    repository,
    store,
    interval: const Duration(hours: 1),
  );
  addTearDown(overview.dispose);
  final merges = MergeQueue(repository);
  addTearDown(merges.dispose);
  await overview.refresh();
  return DownloadedDramaPage(
    store: store,
    downloads: overview,
    merges: merges,
    drama: show,
  );
}

void main() {
  final controllers = <_Controller>[];
  setUp(() {
    PlaybackHandle.debugCreateVideoController =
        (player, {required configuration}) {
          final controller = _Controller(player);
          controllers.add(controller);
          return controller;
        };
    addTearDown(() {
      PlaybackHandle.debugCreatePlayer = null;
      PlaybackHandle.debugCreateVideoController = null;
      for (final controller in controllers) {
        controller.notifier.dispose();
      }
      controllers.clear();
    });
  });

  testWidgets('download initialization failure is visible and can retry', (
    tester,
  ) async {
    final store = await openStore({'playerVolume': 53});
    final repository = _Repository();
    var attempts = 0;
    PlaybackHandle.debugCreatePlayer = () {
      if (++attempts == 1) throw StateError('player initialization');
      return FakePlayer();
    };
    await _mount(
      tester,
      repository,
      await _downloads(store, repository, drama('download-retry')),
    );

    await tester.tap(find.text('第 1 集'));
    await _pump(tester);
    expect(find.text('无法打开播放器，请重试'), findsOneWidget);
    expect(find.text('复制诊断'), findsOneWidget);
    expect(attempts, 1);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('第 1 集'));
    await _pump(tester);
    expect(find.byType(PlaybackPage), findsOneWidget);
    expect(attempts, greaterThan(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('download navigation failure disposes the untransferred handle', (
    tester,
  ) async {
    final store = await openStore();
    final repository = _Repository();
    final players = <FakePlayer>[];
    PlaybackHandle.debugCreatePlayer = () {
      final player = FakePlayer();
      players.add(player);
      return player;
    };
    final navigator = await _mount(
      tester,
      repository,
      await _downloads(store, repository, drama('download-navigation')),
    );
    navigator.currentState!.rejectPush = true;

    await tester.tap(find.text('第 1 集'));
    await _pump(tester);
    expect(players, isNotEmpty);
    expect(players.every((player) => player.disposed), isTrue);
    expect(find.text('无法打开播放器，请重试'), findsOneWidget);

    navigator.currentState!.rejectPush = false;
    await tester.tap(find.text('第 1 集'));
    await _pump(tester);
    expect(find.byType(PlaybackPage), findsOneWidget);
    expect(players.last.disposed, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'download failure after leaving does not use a disposed context',
    (tester) async {
      final store = await openStore();
      final repository = _Repository();
      PlaybackHandle.debugCreatePlayer = FakePlayer.new;
      final navigator = await _mount(
        tester,
        repository,
        await _downloads(store, repository, drama('download-unmounted')),
      );
      final gate = Completer<void>();
      navigator.currentState!.closeGate = gate;
      await tester.tap(find.text('第 1 集'));
      await _pump(tester);
      expect(find.byType(PlaybackPage), findsOneWidget);

      navigator.currentState!.pop();
      await _pump(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      gate.completeError(StateError('navigation completion'));
      await _pump(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('detail preopen failure allows a successful manual retry', (
    tester,
  ) async {
    final store = await openStore();
    final show = drama('detail-retry');
    final repository = _Repository()
      ..details[show.id] = dramaDetail(show, count: 1);
    var attempts = 0;
    PlaybackHandle.debugCreatePlayer = () {
      if (++attempts == 1) throw StateError('preopen initialization');
      return FakePlayer();
    };
    await _mount(tester, repository, DetailPage(store: store, drama: show));
    expect(attempts, 1);
    expect(find.text('无法打开播放器，请重试'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('立即播放'));
    await _pump(tester);
    expect(find.byType(PlaybackPage), findsOneWidget);
    expect(attempts, greaterThan(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('detail navigation failure clears ownership and allows retry', (
    tester,
  ) async {
    final store = await openStore();
    final show = drama('detail-navigation');
    final repository = _Repository()
      ..details[show.id] = dramaDetail(show, count: 1);
    final players = <FakePlayer>[];
    PlaybackHandle.debugCreatePlayer = () {
      final player = FakePlayer();
      players.add(player);
      return player;
    };
    final navigator = await _mount(
      tester,
      repository,
      DetailPage(store: store, drama: show),
    );
    navigator.currentState!.rejectPush = true;

    await tester.tap(find.text('立即播放'));
    await _pump(tester);
    expect(players, isNotEmpty);
    expect(players.every((player) => player.disposed), isTrue);
    expect(find.text('无法打开播放器，请重试'), findsOneWidget);

    navigator.currentState!.rejectPush = false;
    await tester.tap(find.text('立即播放'));
    await _pump(tester);
    expect(find.byType(PlaybackPage), findsOneWidget);
    expect(players.last.disposed, isFalse);
    expect(tester.takeException(), isNull);
  });

  for (final (label, direct, autoplay) in [
    ('autoplay', false, true),
    ('direct play', true, false),
  ]) {
    testWidgets('detail $label failure clears the curtain and can retry', (
      tester,
    ) async {
      final store = await openStore({'playerVolume': 53});
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(directPlay: direct),
      );
      final show = drama('detail-$label-retry');
      final repository = _Repository()
        ..details[show.id] = dramaDetail(show, count: 1);
      var failInitialization = true;
      var attempts = 0;
      PlaybackHandle.debugCreatePlayer = () {
        attempts++;
        if (failInitialization) throw StateError('player initialization');
        return FakePlayer();
      };
      await _mount(
        tester,
        repository,
        DetailPage(store: store, drama: show, autoplay: autoplay),
      );

      expect(attempts, greaterThanOrEqualTo(2));
      expect(find.text('正在准备播放…'), findsNothing);
      expect(find.text('立即播放'), findsOneWidget);
      expect(find.text('无法打开播放器，请重试'), findsOneWidget);
      expect(tester.takeException(), isNull);

      final failedAttempts = attempts;
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(speed: 1.25),
      );
      await _pump(tester);
      expect(attempts, failedAttempts);

      failInitialization = false;
      await tester.tap(find.text('立即播放'));
      await _pump(tester);
      expect(find.byType(PlaybackPage), findsOneWidget);
      expect(attempts, greaterThan(failedAttempts));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('detail pending play failure clears the request and can retry', (
    tester,
  ) async {
    final store = await openStore({'playerVolume': 53});
    final show = drama('detail-pending-retry');
    final repository = _DelayedRepository();
    var failInitialization = true;
    var attempts = 0;
    PlaybackHandle.debugCreatePlayer = () {
      attempts++;
      if (failInitialization) throw StateError('player initialization');
      return FakePlayer();
    };
    await _mount(tester, repository, DetailPage(store: store, drama: show));
    expect(attempts, 0);
    await tester.tap(find.byKey(const ValueKey('detail-play')));

    repository.detailGate.complete(dramaDetail(show, count: 1));
    await _pump(tester);
    expect(attempts, greaterThanOrEqualTo(2));
    expect(find.text('正在准备播放…'), findsNothing);
    expect(find.text('立即播放'), findsOneWidget);
    expect(find.text('无法打开播放器，请重试'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final failedAttempts = attempts;
    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(speed: 1.25),
    );
    await _pump(tester);
    expect(attempts, failedAttempts);

    failInitialization = false;
    await tester.tap(find.text('立即播放'));
    await _pump(tester);
    expect(find.byType(PlaybackPage), findsOneWidget);
    expect(attempts, greaterThan(failedAttempts));
    expect(tester.takeException(), isNull);
  });
}
