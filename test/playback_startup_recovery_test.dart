import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

class _StartupRepository extends FakeRepository {
  int resolves = 0;
  int fallbacks = 0;
  bool local = false;

  PlaybackPlan plan(int episode, {int route = 0}) => PlaybackPlan(
    url: local ? '/downloads/$episode.mp4' : 'https://media.test/$episode',
    session: 'episode-$episode-route-$route',
    routeCount: 8,
    routeIndex: route,
    local: local,
  );

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async {
    resolves++;
    return plan(episode.number);
  }

  @override
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
    int distance = 1,
  }) async => plan(episode.number);

  @override
  Future<PlaybackPlan> fallback(PlaybackPlan current) async {
    fallbacks++;
    return plan(2, route: current.routeIndex + 1);
  }
}

class _IdleStartupPlayer extends FakePlayer {
  bool idle = true;
  Duration? progressOnPlay;

  @override
  Future<void> play() {
    final position = progressOnPlay;
    if (position != null) progress(position);
    return idle ? super.pause() : super.play();
  }
}

Future<(PlaybackSession, FakePlayer, _IdleStartupPlayer)> _preopen(
  WidgetTester tester,
  _StartupRepository repository,
) async {
  final LocalStore store = await openStore();
  final player = FakePlayer();
  final standby = _IdleStartupPlayer();
  final session = PlaybackSession(
    repository: repository,
    store: store,
    detail: dramaDetail(drama('startup'), count: 3),
    index: 0,
    player: player,
    standby: standby,
    startupNow: tester.binding.clock.now,
  );
  addTearDown(session.dispose);
  await tester.pump();
  player.state = player.state.copyWith(buffer: const Duration(seconds: 80));
  player.progress(
    const Duration(seconds: 60),
    duration: const Duration(seconds: 100),
  );
  await tester.pump(const Duration(seconds: 1));
  await tester.pump();
  expect(session.standbyIndex, 1);
  return (session, player, standby);
}

Future<(PlaybackSession, FakePlayer)> _idleQueuedEpisode(
  WidgetTester tester,
  _StartupRepository repository,
) async {
  final platform = FakeSeamlessPlatform();
  final player = FakePlayer()..platform = platform;
  final session = PlaybackSession(
    repository: repository,
    store: await openStore(),
    detail: dramaDetail(drama('queued-startup'), count: 3),
    index: 0,
    player: player,
    startupNow: tester.binding.clock.now,
  );
  addTearDown(session.dispose);
  await tester.pump();
  player.state = player.state.copyWith(buffer: const Duration(seconds: 80));
  player.progress(
    const Duration(seconds: 60),
    duration: const Duration(seconds: 100),
  );
  await tester.pump(const Duration(seconds: 1));
  await tester.pump();
  expect(platform.queued, hasLength(1));
  // Match the platform transition contract before the session adopts it.
  player.state = player.state.copyWith(
    position: Duration.zero,
    completed: false,
    playing: false,
    buffering: false,
  );
  platform.emitTransition(platform.queued.single.tag);
  await tester.pump();
  expect(session.index, 1);
  return (session, player);
}

void main() {
  // Widget invariants run before addTearDown. Dispose inside each callback,
  // retaining helper teardown as a fallback if fixture setup fails.
  testWidgets('an idle queued episode uses the same startup recovery grace', (
    tester,
  ) async {
    final repository = _StartupRepository();
    final (session, _) = await _idleQueuedEpisode(tester, repository);
    try {
      await tester.pump(const Duration(seconds: 4));
      expect(repository.fallbacks, 0);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(repository.fallbacks, 1);
      expect(session.index, 1);
    } finally {
      session.dispose();
    }
  });

  testWidgets('brief queued progress disarms its startup recovery', (
    tester,
  ) async {
    final repository = _StartupRepository();
    final (session, player) = await _idleQueuedEpisode(tester, repository);
    try {
      player.progress(const Duration(seconds: 1));
      player.progress(Duration.zero);
      await tester.pump(const Duration(seconds: 8));
      expect(repository.fallbacks, 0);
    } finally {
      session.dispose();
    }
  });

  testWidgets('an idle preopened episode recovers after the startup grace', (
    tester,
  ) async {
    final repository = _StartupRepository();
    final (session, _, standby) = await _preopen(tester, repository);
    try {
      await session.next();
      expect(identical(session.player, standby), isTrue);
      await tester.pump(const Duration(seconds: 4));
      expect(repository.fallbacks, 0);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(repository.fallbacks, 1);
      expect(session.index, 1);
    } finally {
      session.dispose();
    }
  });

  testWidgets(
    'successful startup disarms recovery even if playback later stops',
    (tester) async {
      final repository = _StartupRepository();
      final (session, _, standby) = await _preopen(tester, repository);
      try {
        await session.next();
        standby.progress(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        await standby.pause();
        await tester.pump(const Duration(seconds: 8));
        expect(repository.fallbacks, 0);
      } finally {
        session.dispose();
      }
    },
  );

  testWidgets('manual pause and resume do not revive the startup deadline', (
    tester,
  ) async {
    final repository = _StartupRepository();
    final (session, _, _) = await _preopen(tester, repository);
    try {
      await session.next();
      session.setPlaying(false);
      await tester.pump(const Duration(seconds: 8));
      expect(repository.fallbacks, 0);
      expect(session.paused, isTrue);
      session.setPlaying(true);
      await tester.pump(const Duration(seconds: 4));
      expect(repository.fallbacks, 0);
    } finally {
      session.dispose();
    }
  });

  testWidgets('brief progress between health ticks disarms startup recovery', (
    tester,
  ) async {
    final repository = _StartupRepository();
    final (session, _, standby) = await _preopen(tester, repository);
    try {
      await session.next();
      standby.progress(const Duration(seconds: 1));
      standby.progress(Duration.zero);
      await tester.pump(const Duration(seconds: 8));
      expect(repository.fallbacks, 0);
    } finally {
      session.dispose();
    }
  });

  testWidgets('progress reported by play does not arm a second deadline', (
    tester,
  ) async {
    final repository = _StartupRepository();
    final (session, _, standby) = await _preopen(tester, repository);
    try {
      standby.progressOnPlay = const Duration(seconds: 1);
      await session.next();
      await tester.pump(const Duration(seconds: 8));
      expect(repository.fallbacks, 0);
    } finally {
      session.dispose();
    }
  });

  testWidgets('buffering retains the startup grace until playback progresses', (
    tester,
  ) async {
    final repository = _StartupRepository();
    final (session, _, standby) = await _preopen(tester, repository);
    try {
      await session.next();
      standby.buffer(true);
      await tester.pump(const Duration(seconds: 7));
      expect(repository.fallbacks, 0);
      standby.progress(const Duration(seconds: 1));
      standby.buffer(false);
      await tester.pump(const Duration(seconds: 2));
      expect(repository.fallbacks, 0);
    } finally {
      session.dispose();
    }
  });

  testWidgets('disposing an idle startup prevents later recovery', (
    tester,
  ) async {
    final repository = _StartupRepository();
    final (session, _, _) = await _preopen(tester, repository);
    try {
      await session.next();
      session.dispose();
      await tester.pump(const Duration(seconds: 8));
      expect(repository.fallbacks, 0);
    } finally {
      session.dispose();
    }
  });

  testWidgets(
    'rapid episode changes and old player callbacks cannot recover the new episode',
    (tester) async {
      final repository = _StartupRepository();
      final (session, previous, standby) = await _preopen(tester, repository);
      try {
        await session.next();
        await tester.pump(const Duration(seconds: 3));
        await session.play(2);
        previous.fail('late previous episode');
        standby.progress(const Duration(seconds: 2));
        await tester.pump(const Duration(seconds: 4));
        expect(session.index, 2);
        expect(repository.fallbacks, 0);
      } finally {
        session.dispose();
      }
    },
  );

  testWidgets('backgrounding cancels startup recovery and preserves pause', (
    tester,
  ) async {
    final repository = _StartupRepository();
    final (session, _, _) = await _preopen(tester, repository);
    try {
      await session.next();
      session.setForeground(false);
      await tester.pump(const Duration(seconds: 8));
      session.setForeground(true);
      await tester.pump(const Duration(seconds: 1));
      expect(session.paused, isTrue);
      expect(repository.fallbacks, 0);
    } finally {
      session.dispose();
    }
  });

  testWidgets('local preopened episodes never start network recovery', (
    tester,
  ) async {
    final repository = _StartupRepository()..local = true;
    final (session, _, _) = await _preopen(tester, repository);
    try {
      await session.next();
      await tester.pump(const Duration(seconds: 8));
      expect(repository.fallbacks, 0);
      expect(repository.resolves, 1);
    } finally {
      session.dispose();
    }
  });
}
