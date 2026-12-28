import 'package:duanju_app/playback_session.dart';
import 'package:duanju_app/ui/player/mini_player.dart';
import 'package:duanju_app/ui/player/playback_handle.dart';
import 'package:duanju_app/ui/player/player_video.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'support/fake_player.dart';

class _Session extends Fake implements PlaybackSession {
  @override
  bool get audio => false;
}

class _Output extends PlatformVideoController {
  _Output(Player player) : super(player, const VideoControllerConfiguration()) {
    id.value = 23;
    rect.value = const Rect.fromLTWH(0, 0, 1280, 720);
  }

  @override
  Future<void> setSize({int? width, int? height}) async {}
}

class _Controller extends Fake implements VideoController {
  _Controller(this.player);

  @override
  final Player player;

  @override
  late final notifier = ValueNotifier<PlatformVideoController?>(
    _Output(player),
  );

  @override
  Future<void> setSize({int? width, int? height}) async {}
}

class _Handle extends PlaybackHandle {
  _Handle(Player player)
    : controller = _Controller(player),
      super.forSession(_Session());

  final _Controller controller;

  @override
  VideoController video(Player player) => controller;
}

void main() {
  testWidgets('OHOS keeps the original texture offstage until restoration', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final player = FakePlayer()
      ..state = const PlayerState(width: 1280, height: 720)
      ..setTracks(hasVideo: true);
    final handle = _Handle(player);
    Future<void> show(
      Size size, {
      required bool pip,
      bool leaving = false,
    }) async {
      tester.view.physicalSize = size;
      final layout = pipPageLayout(
        harmonyOS: true,
        shown: pip,
        leaving: leaving,
        sizeChanged: leaving,
      );
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: MediaQueryData(size: size),
            child: Offstage(
              offstage: layout.offstage,
              child: TickerMode(
                enabled: !layout.offstage,
                child: PlayerVideo(
                  handle: handle,
                  player: player,
                  visible: layout.mountVideo,
                ),
              ),
            ),
          ),
        ),
      );
    }

    const portrait = Size(400, 800);
    const landscape = Size(800, 400);
    await show(portrait, pip: false);
    final video = tester.state(find.byType(Video));
    final texture = tester.element(find.byType(Texture));
    for (final size in [landscape, portrait]) {
      await show(size, pip: true);
      expect(find.byType(Texture), findsNothing);
      expect(find.byType(Texture, skipOffstage: false), findsOneWidget);
      expect(video.mounted, isTrue);
      await show(size, pip: false, leaving: true);
      expect(tester.element(find.byType(Texture)), same(texture));
      expect(tester.state(find.byType(Video)), same(video));
    }
    await tester.pumpWidget(const SizedBox.shrink());
    expect(video.mounted, isFalse);
    handle.controller.notifier.value?.dispose();
    handle.controller.notifier.dispose();
    await player.dispose();
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('only OHOS reveals the restored page before window size settles', () {
    for (final ohos in [true, false]) {
      final hidden = pipPageLayout(
        harmonyOS: ohos,
        shown: true,
        leaving: false,
        sizeChanged: false,
      );
      expect(hidden.offstage, isTrue);
      expect(hidden.mountVideo, ohos);
      final restored = pipPageLayout(
        harmonyOS: ohos,
        shown: false,
        leaving: true,
        sizeChanged: true,
      );
      expect(restored.offstage, !ohos);
      expect(restored.mountVideo, ohos);
    }
  });
}
