import 'dart:async';

import 'package:duanju_app/app_device.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:duanju_app/ui/player/swipe_controls.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';

class _LevelSession extends Fake implements PlaybackSession {
  @override
  final player = FakePlayer();

  @override
  bool volumeBoost = false;

  @override
  void setVolume(double value) => unawaited(player.setVolume(value));
}

class _Levels {
  final session = _LevelSession();
  final writes = <double>[];
  final pending = <Completer<num?>>[];
  num current = .5;
  bool delayed = false;
  int reads = 0;

  Future<void> mount(WidgetTester tester, {bool brightness = false}) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(AppDevice.channel, (call) async {
      if (call.method == (brightness ? 'getBrightness' : 'volume')) {
        reads++;
        if (!delayed) return current;
        final request = Completer<num?>();
        pending.add(request);
        return request.future;
      }
      if (call.method == (brightness ? 'setBrightness' : 'setVolume')) {
        final key = brightness ? 'brightness' : 'volume';
        final value = call.arguments[key] as double;
        writes.add(value);
        // 模拟鸿蒙标准编解码器，达到端点后下一次读取会收到整数。
        current = value == 0 || value == 1 ? value.toInt() : value;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(AppDevice.channel, null),
    );
    await tester.pumpWidget(view());
  }

  Widget view({bool enabled = true, bool levels = true}) => Directionality(
    textDirection: TextDirection.ltr,
    child: SwipeControls(
      session: session,
      enabled: enabled,
      levels: levels,
      child: const ColoredBox(color: Color(0xff000000)),
    ),
  );

  Future<TestGesture> start(
    WidgetTester tester, {
    bool brightness = false,
  }) async {
    final center = tester.getCenter(find.byType(SwipeControls));
    final drag = await tester.startGesture(
      center + Offset(brightness ? -200 : 200, 0),
    );
    await drag.moveBy(const Offset(0, -30));
    await tester.pump();
    return drag;
  }
}

void main() {
  for (final max in [true, false]) {
    testWidgets('右侧音量到达 ${max ? 100 : 0}% 后可立即反向，松手再滑仍有效', (tester) async {
      final levels = _Levels()..current = max ? 0.9 : 0.1;
      await levels.mount(tester);

      final edge = max ? 1 : 0;
      final towardEdge = Offset(0, max ? -120 : 120);
      final start =
          tester.getCenter(find.byType(SwipeControls)) + const Offset(200, 0);
      final drag = await tester.startGesture(start);
      await drag.moveBy(towardEdge / 4);
      await tester.pump();
      await drag.moveBy(towardEdge);
      await tester.pump();
      expect(levels.current, edge);
      await drag.moveBy(-towardEdge);
      await tester.pump();
      expect(levels.current, inExclusiveRange(0, 1));
      await drag.moveBy(towardEdge);
      await drag.up();
      await tester.pumpAndSettle();
      expect(levels.current, edge);

      await tester.dragFrom(start, -towardEdge);
      await tester.pumpAndSettle();
      expect(levels.current, inExclusiveRange(0, 1));
    });
  }

  for (final edge in [0, 1]) {
    testWidgets('亮度从整数端点 $edge 重新起手可反向调节', (tester) async {
      final levels = _Levels()..current = edge;
      await levels.mount(tester, brightness: true);
      final drag = await levels.start(tester, brightness: true);
      await drag.moveBy(Offset(0, edge == 1 ? 60 : -60));
      await drag.up();
      await tester.pumpAndSettle();
      expect(levels.writes.single, closeTo(edge == 1 ? .9 : .1, .001));
    });
  }

  testWidgets('短滑在读数返回前到顶并反向，松手后按最后档位只写一次', (tester) async {
    final levels = _Levels()..delayed = true;
    await levels.mount(tester);
    final drag = await levels.start(tester);
    await drag.moveBy(const Offset(0, -120));
    await drag.moveBy(const Offset(0, 60));
    await drag.up();
    expect(levels.writes, isEmpty);
    levels.pending.single.complete(.95);
    await tester.pumpAndSettle();
    expect(levels.writes.single, closeTo(.9, .001));
  });

  for (final olderFirst in [true, false]) {
    testWidgets('同侧快速反向只接受新手势读数，旧读数${olderFirst ? '先' : '后'}返回', (
      tester,
    ) async {
      final levels = _Levels()..delayed = true;
      await levels.mount(tester);
      final first = await levels.start(tester);
      await first.moveBy(const Offset(0, -60));
      await first.up();
      final second = await levels.start(tester);
      await second.moveBy(const Offset(0, 60));
      if (olderFirst) {
        levels.pending.first.complete(.9);
        await tester.pump();
        expect(levels.writes, isEmpty);
      }
      levels.pending.last.complete(.3);
      await tester.pump();
      if (!olderFirst) levels.pending.first.complete(.9);
      await second.up();
      await tester.pumpAndSettle();
      expect(levels.writes.single, closeTo(.2, .001));
    });
  }

  for (final reason in ['取消', '锁屏', '关闭手势', '更换会话', '销毁', '超时']) {
    testWidgets('$reason 后忽略迟到的系统读数', (tester) async {
      final levels = _Levels()..delayed = true;
      await levels.mount(tester);
      final drag = await levels.start(tester);
      await drag.moveBy(const Offset(0, -60));
      if (reason == '取消') {
        await drag.cancel();
      } else {
        await drag.up();
        switch (reason) {
          case '锁屏':
            await tester.pumpWidget(levels.view(enabled: false));
          case '关闭手势':
            await tester.pumpWidget(levels.view(levels: false));
          case '更换会话':
            await tester.pumpWidget(_Levels().view());
          case '销毁':
            await tester.pumpWidget(const SizedBox());
          case '超时':
            await tester.pump(const Duration(seconds: 2));
        }
      }
      levels.pending.single.complete(.4);
      await tester.pumpAndSettle();
      expect(levels.writes, isEmpty);
    });
  }

  testWidgets('系统读数失败时不写入，下一次滑动重新读取并恢复', (tester) async {
    final levels = _Levels()..delayed = true;
    await levels.mount(tester);
    final first = await levels.start(tester);
    await first.moveBy(const Offset(0, -60));
    levels.pending.single.complete(null);
    await tester.pump();
    await first.moveBy(const Offset(0, -60));
    await first.up();
    expect(levels.writes, isEmpty);
    levels.delayed = false;
    final second = await levels.start(tester);
    await second.moveBy(const Offset(0, -60));
    await second.up();
    await tester.pumpAndSettle();
    expect(levels.writes.single, closeTo(.6, .001));
  });

  testWidgets('关闭增强后从系统满档下滑，直接调低系统并移除旧增益', (tester) async {
    final levels = _Levels()..current = 1;
    levels.session.setVolume(150);
    await levels.mount(tester);
    final drag = await levels.start(tester);
    await drag.moveBy(const Offset(0, 60));
    await drag.up();
    await tester.pumpAndSettle();
    expect(levels.writes.single, closeTo(.9, .001));
    expect(levels.session.player.state.volume, 100);
  });

  testWidgets('增强开启后可跨越 100%、在 200% 反向、回到普通音量', (tester) async {
    final levels = _Levels()..current = .9;
    levels.session.volumeBoost = true;
    await levels.mount(tester);
    final drag = await levels.start(tester);
    await drag.moveBy(const Offset(0, -120));
    await tester.pump();
    expect(levels.writes.single, 1);
    expect(levels.session.player.state.volume, closeTo(110, .001));
    await drag.moveBy(const Offset(0, -600));
    await tester.pump();
    expect(levels.session.player.state.volume, 200);
    await drag.moveBy(const Offset(0, 300));
    await drag.up();
    await tester.pumpAndSettle();
    expect(levels.session.player.state.volume, closeTo(150, .001));
    final next = await levels.start(tester);
    await next.moveBy(const Offset(0, 60));
    await tester.pump();
    expect(levels.session.player.state.volume, closeTo(140, .001));
    expect(levels.writes, [1]);
    await next.moveBy(const Offset(0, 300));
    await next.up();
    await tester.pumpAndSettle();
    expect(levels.current, closeTo(.9, .001));
    expect(levels.session.player.state.volume, 100);
  });

  for (final boost in [true, false]) {
    testWidgets('增强${boost ? '开' : '关'}，实体键降至 25% 后下滑不能回写满档', (tester) async {
      final levels = _Levels()..current = .25;
      levels.session.volumeBoost = boost;
      levels.session.setVolume(150);
      await levels.mount(tester);
      final drag = await levels.start(tester);
      expect(levels.reads, 1);
      expect(levels.writes, isEmpty);
      await drag.moveBy(const Offset(0, 60));
      await drag.up();
      await tester.pumpAndSettle();
      expect(levels.writes.single, closeTo(.15, .001));
      expect(levels.session.player.state.volume, 100);
    });
  }

  group('上下滑换集防误触', () {
    test('鸿蒙与 Android/iOS 都启用滑动层', () {
      expect(
        platformSupportsSwipeControls(
          platform: TargetPlatform.android,
          harmonyOS: false,
        ),
        isTrue,
      );
      expect(
        platformSupportsSwipeControls(
          platform: TargetPlatform.iOS,
          harmonyOS: false,
        ),
        isTrue,
      );
      expect(
        platformSupportsSwipeControls(
          platform: TargetPlatform.linux,
          harmonyOS: true,
        ),
        isTrue,
      );
      expect(
        platformSupportsSwipeControls(
          platform: TargetPlatform.linux,
          harmonyOS: false,
        ),
        isFalse,
      );
    });

    test('默认关闭', () {
      expect(const PlaybackPreferences().swipeEpisodes, isFalse);
      expect(PlaybackPreferences.fromJson(const {}).swipeEpisodes, isFalse);
      expect(
        PlaybackPreferences.fromJson(
          const PlaybackPreferences(swipeEpisodes: true).toJson(),
        ).swipeEpisodes,
        isTrue,
      );
    });

    test('死区内不累计，小幅误碰不切集', () {
      expect(episodeSwipeDampedOffset(0), 0);
      expect(episodeSwipeDampedOffset(-episodeSwipeDeadZone), 0);
      expect(episodeSwipeProgress(20), 0);
      expect(episodeSwipeStep(-40), 0);
      expect(episodeSwipeStep(40), 0);
    });

    test('阻尼累计：约 110px 才触发，越滑阻力越大', () {
      expect(episodeSwipeStep(-100), 0);
      expect(episodeSwipeStep(-120), 1);
      expect(episodeSwipeStep(120), -1);
      // 阻尼后有效位移小于原始位移，且增量递减。
      final first = episodeSwipeDampedOffset(-80).abs();
      final second = episodeSwipeDampedOffset(-160).abs();
      final third = episodeSwipeDampedOffset(-240).abs();
      expect(second - first, lessThan(first));
      expect(third - second, lessThan(second - first));
      expect(episodeSwipeProgress(-120), 1);
      expect(episodeSwipeProgress(-80), inInclusiveRange(0.1, 0.9));
    });

    test('换集与亮度/音量共存：中间换集，两侧调亮度/音量', () {
      VerticalSwipeAction at(double fraction) => verticalSwipeAction(
        startXFraction: fraction,
        levels: true,
        episodes: true,
      );
      expect(at(.1), VerticalSwipeAction.brightness);
      expect(at(.5), VerticalSwipeAction.episode);
      expect(at(.9), VerticalSwipeAction.volume);
    });

    test('只开一个时整屏归它，都关时无手势', () {
      for (final fraction in [.1, .5, .9]) {
        expect(
          verticalSwipeAction(
            startXFraction: fraction,
            levels: false,
            episodes: true,
          ),
          VerticalSwipeAction.episode,
        );
        expect(
          verticalSwipeAction(
            startXFraction: fraction,
            levels: false,
            episodes: false,
          ),
          VerticalSwipeAction.none,
        );
      }
      expect(
        verticalSwipeAction(startXFraction: .25, levels: true, episodes: false),
        VerticalSwipeAction.brightness,
      );
      expect(
        verticalSwipeAction(startXFraction: .75, levels: true, episodes: false),
        VerticalSwipeAction.volume,
      );
    });
  });
}
