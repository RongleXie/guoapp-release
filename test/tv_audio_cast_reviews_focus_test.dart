import 'dart:async';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:duanju_app/review_models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/detail/reviews_sheet.dart';
import 'package:duanju_app/ui/player/audio_player_page.dart';
import 'package:duanju_app/ui/player/cast_page.dart';
import 'package:duanju_app/ui/player/playback_handle.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

/// 296 P2 残留真实页面用例：剧评加载更多 busy 保焦+首焦、
/// 音频页 TV 分区六键、投屏设备表段表首焦还焦。
String? get _label => FocusManager.instance.primaryFocus?.debugLabel;

Future<void> _pump(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 220));
  await tester.pump();
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await _pump(tester);
}

void _tvSize(WidgetTester tester, [Size size = const Size(1920, 1080)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

List<Episode> _episodes(int count) => [
  for (var number = 1; number <= count; number++)
    Episode({'currentEpisode': number}, number),
];

class _CastRepository extends FakeRepository {
  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async => const PlaybackPlan(
    url: 'https://media.test/audio.m3u8',
    session: 'audio-session',
    quality: 720,
    qualities: [720],
  );

  @override
  Future<List<CastDevice>> castDevices() async => const [
    (id: 'a', name: '客厅电视'),
    (id: 'b', name: '卧室盒子'),
  ];
}

void main() {
  testWidgets('剧评 TV：首焦首行，加载更多 busy 保焦，到底落末行', (tester) async {
    _tvSize(tester);
    final secondPage = Completer<DramaReviewPage>();
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        formFactor: FormFactor.television,
        child: MaterialApp(
          home: Scaffold(
            body: ReviewsSheet(
              drama: drama('show', title: '测试剧'),
              load: (cursor) async {
                if (cursor.isEmpty) {
                  return const DramaReviewPage(
                    items: [
                      DramaReview(id: '1', text: '第一页剧评', author: '甲'),
                    ],
                    cursor: 'next',
                    hasMore: true,
                  );
                }
                return secondPage.future;
              },
            ),
          ),
        ),
      ),
    );
    await _pump(tester);
    expect(_label, 'reviews-1', reason: '剧评到达首焦落首行');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'reviews-more', reason: '下1下到加载更多');
    await _key(tester, LogicalKeyboardKey.enter);
    expect(find.text('加载中…'), findsOneWidget);
    expect(_label, 'reviews-more', reason: 'busy 时钮不卸载、焦点不掉');
    secondPage.complete(
      const DramaReviewPage(
        items: [DramaReview(id: '2', text: '第二页剧评', author: '乙')],
      ),
    );
    await _pump(tester);
    expect(find.text('没有更多了'), findsOneWidget);
    expect(_label, 'reviews-2', reason: '钮卸载后落最后一行不掉 scope');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(_label, 'reviews-1', reason: '上1下回首行');
  });

  testWidgets('音频页 TV：首焦播放，控制行/进度/动作行六键可达', (tester) async {
    _tvSize(tester, const Size(800, 600));
    final store = await openStore();
    final repository = _CastRepository();
    final session = PlaybackSession(
      repository: repository,
      store: store,
      detail: DramaDetail(drama('audio', title: '听书剧'), _episodes(3)),
      player: FakePlayer(),
      index: 0,
    );
    addTearDown(session.dispose);
    await tester.pumpWidget(
      AppScope(
        repository: repository,
        formFactor: FormFactor.television,
        child: MaterialApp(
          home: AudioPlayerPage(
            store: store,
            handle: PlaybackHandle.forSession(session),
          ),
        ),
      ),
    );
    await _pump(tester);
    expect(tester.takeException(), isNull);
    expect(_label, 'audio-play', reason: '首焦落播放钮');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_label, 'audio-next', reason: '右1下到下一集');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(_label, 'audio-play', reason: '左1下回播放');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(_label, 'audio-progress', reason: '上1下到进度滑杆');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'audio-play', reason: '滑杆下键逃逸回播放');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'audio-cast', reason: '下1下到动作行投屏');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_label, 'audio-settings', reason: '右1下到播放设置');
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
    await tester.pump();
  });

  testWidgets('投屏设备表 TV：段表首焦逐行，关闭还焦开表钮', (tester) async {
    _tvSize(tester);
    final store = await openStore();
    final repository = _CastRepository();
    final session = PlaybackSession(
      repository: repository,
      store: store,
      detail: DramaDetail(drama('show', title: '测试剧'), _episodes(3)),
      player: FakePlayer(),
      index: 0,
    );
    addTearDown(session.dispose);
    final opener = FocusNode(debugLabel: 'cast-opener');
    addTearDown(opener.dispose);
    await tester.pumpWidget(
      AppScope(
        repository: repository,
        formFactor: FormFactor.television,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => IconButton(
                focusNode: opener,
                autofocus: true,
                onPressed: () => unawaited(startCast(context, session)),
                icon: const Icon(Icons.cast_rounded),
                tooltip: '投屏',
              ),
            ),
          ),
        ),
      ),
    );
    await _pump(tester);
    expect(_label, 'cast-opener');
    await _key(tester, LogicalKeyboardKey.enter);
    await _pump(tester);
    expect(find.text('客厅电视'), findsOneWidget);
    expect(_label, 'cast-device-0', reason: '设备到达首焦落首台');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'cast-device-1', reason: '下1下到第二台');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(_label, 'cast-device-0');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(_label, 'cast-refresh', reason: '上1下到重新搜索');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_label, 'cast-close', reason: '右1下到关闭');
    await _key(tester, LogicalKeyboardKey.enter);
    await _pump(tester);
    expect(find.text('客厅电视'), findsNothing);
    expect(_label, 'cast-opener', reason: '关表还焦开表钮');
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
    await tester.pump();
  });
}
