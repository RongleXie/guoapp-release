import 'package:duanju_app/current_playback.dart';
import 'package:duanju_app/drama_skip_range.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/ui/player/playback_handle.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

class _Controller extends Fake implements VideoController {}

class _Repository extends FakeRepository {
  @override
  Future<PlaybackPlan?> localPlayback(Drama drama, Episode episode) async =>
      const PlaybackPlan(url: 'file:///volume.mp4', local: true);
}

class _Player extends FakePlayer {
  int disposeCalls = 0;
  Object? disposeError;
  bool synchronousDisposeError = false;

  @override
  Future<void> dispose() {
    disposeCalls++;
    final error = disposeError;
    if (error != null) {
      if (synchronousDisposeError) throw error;
      return Future<void>.error(error);
    }
    return super.dispose();
  }
}

class _BrokenVolumeStore extends Fake implements LocalStore {
  _BrokenVolumeStore(this.store, this.error);
  final LocalStore store;
  final Object error;

  @override
  int get profileEpoch => store.profileEpoch;

  @override
  PlaybackPreferences get playbackPreferences => store.playbackPreferences;

  @override
  DramaSkipRange dramaSkip(String dramaId) => store.dramaSkip(dramaId);

  @override
  double get playerVolume => throw error;
}

void main() {
  setUp(() {
    PlaybackHandle.debugCreatePlayer = null;
    PlaybackHandle.debugCreateVideoController =
        (player, {required configuration}) => _Controller();
    addTearDown(() {
      PlaybackHandle.debugCreatePlayer = null;
      PlaybackHandle.debugCreateVideoController = null;
      debugMediaKitInitializer = null;
      resetMediaKitInitialization();
    });
  });

  test('MediaKit initialization can retry after failure', () {
    resetMediaKitInitialization();
    final error = StateError('MediaKit initialization');
    var calls = 0;
    debugMediaKitInitializer = (_) {
      if (++calls == 1) throw error;
    };

    expect(ensureMediaKitInitialized, throwsA(same(error)));
    ensureMediaKitInitialized();
    ensureMediaKitInitialized();
    expect(calls, 2);
  });

  for (final stage in [
    'main player',
    'main video controller',
    'standby player',
    'standby video controller',
    'session',
  ]) {
    test('releases created players when $stage fails', () async {
      final store = await openStore();
      final error = StateError(stage);
      final players = <_Player>[];
      PlaybackHandle.debugCreatePlayer = () {
        if (stage == 'main player' ||
            (stage == 'standby player' && players.isNotEmpty)) {
          throw error;
        }
        final player = _Player();
        players.add(player);
        return player;
      };
      var videos = 0;
      PlaybackHandle.debugCreateVideoController =
          (player, {required configuration}) {
            videos++;
            if ((stage == 'main video controller' && videos == 1) ||
                (stage == 'standby video controller' && videos == 2)) {
              throw error;
            }
            return _Controller();
          };

      expect(
        () => PlaybackHandle(
          repository: FakeRepository(),
          store: stage == 'session' ? _BrokenVolumeStore(store, error) : store,
          detail: dramaDetail(drama('failure'), count: 1),
          index: 0,
        ),
        throwsA(same(error)),
      );
      await pumpEventQueue();

      final expectedPlayers = switch (stage) {
        'main player' => 0,
        'main video controller' || 'standby player' => 1,
        _ => 2,
      };
      expect(players, hasLength(expectedPlayers));
      for (final player in players) {
        expect(player.disposed, isTrue);
        expect(player.disposeCalls, 1);
      }
      expect(CurrentPlayback.session, isNull);
    });
  }

  for (final synchronous in [false, true]) {
    test(
      'preserves initialization error when disposal throws sync=$synchronous',
      () async {
        final store = await openStore();
        final error = StateError('session initialization');
        final players = <_Player>[];
        PlaybackHandle.debugCreatePlayer = () {
          final player = _Player()
            ..disposeError = StateError('disposal')
            ..synchronousDisposeError = synchronous;
          players.add(player);
          return player;
        };

        expect(
          () => PlaybackHandle(
            repository: FakeRepository(),
            store: _BrokenVolumeStore(store, error),
            detail: dramaDetail(drama('cleanup-failure'), count: 1),
            index: 0,
          ),
          throwsA(same(error)),
        );
        await pumpEventQueue();
        expect(players, hasLength(2));
        expect(players.map((player) => player.disposeCalls), [1, 1]);
      },
    );
  }

  for (final (volume, boost, expected) in [
    (0, false, 1.0),
    (53, false, 53.0),
    (100, false, 100.0),
    (150, false, 100.0),
    (150, true, 150.0),
  ]) {
    test(
      'successful session retains players at volume=$volume boost=$boost',
      () async {
        final store = await openStore({'playerVolume': volume});
        await store.setPlaybackPreferences(
          store.playbackPreferences.copyWith(volumeBoost: boost),
        );
        final players = <_Player>[];
        PlaybackHandle.debugCreatePlayer = () {
          final player = _Player();
          players.add(player);
          return player;
        };
        final handle = PlaybackHandle(
          repository: _Repository(),
          store: store,
          detail: dramaDetail(drama('success'), count: 1),
          index: 0,
          autoplay: false,
        );
        addTearDown(handle.dispose);
        await pumpEventQueue();

        expect(players, hasLength(2));
        expect(players.map((player) => player.disposeCalls), [0, 0]);
        expect(handle.video(players.first), isA<VideoController>());
        expect(players.first.state.volume, expected);
        expect(CurrentPlayback.session, isNull);

        handle.dispose();
        await pumpEventQueue();
        expect(players.map((player) => player.disposeCalls), [1, 1]);
      },
    );
  }
}
