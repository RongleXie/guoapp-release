import 'dart:async';

import 'package:duanju_app/app_device.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:duanju_app/ui/player/player_tap_gesture.dart';
import 'package:duanju_app/ui/player/swipe_controls.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';

class _LevelSession extends Fake implements PlaybackSession {
  @override
  final FakePlayer player = FakePlayer();

  @override
  bool volumeBoost = false;

  @override
  bool get ready => true;

  @override
  Future<bool> seekTo(Duration target) async {
    await player.seek(target);
    return true;
  }

  @override
  void setVolume(double value) => unawaited(player.setVolume(value));
}

class _Levels {
  _Levels({this.portrait = false});

  final bool portrait;
  final session = _LevelSession();
  final pages = PageController(initialPage: 1);
  final writes = <double>[];
  final readMethods = <String>[];
  final writeMethods = <String>[];
  final pending = <Completer<num?>>[];
  num current = .5;
  bool delayed = false;
  int reads = 0;

  Future<void> mount(WidgetTester tester) async {
    addTearDown(pages.dispose);
    if (portrait) {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
    }
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(AppDevice.channel, (call) async {
      if (call.method == 'getBrightness' || call.method == 'volume') {
        reads++;
        readMethods.add(call.method);
        if (!delayed) return current;
        final request = Completer<num?>();
        pending.add(request);
        return request.future;
      }
      if (call.method == 'setBrightness' || call.method == 'setVolume') {
        final key = call.method == 'setBrightness' ? 'brightness' : 'volume';
        final value = call.arguments[key] as double;
        writes.add(value);
        writeMethods.add(call.method);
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

  Widget view({
    bool enabled = true,
    bool levels = true,
    bool? portraitMode,
    Widget? child,
    PlaybackSession? playbackSession,
  }) {
    final controls = SwipeControls(
      session: playbackSession ?? session,
      enabled: enabled,
      levels: levels,
      portrait: portraitMode ?? portrait,
      child: child ?? const ColoredBox(color: Color(0xff000000)),
    );
    return Directionality(
      textDirection: TextDirection.ltr,
      child: portrait
          ? PageView(
              controller: pages,
              scrollDirection: Axis.vertical,
              physics: enabled ? null : const NeverScrollableScrollPhysics(),
              children: [
                const ColoredBox(color: Color(0xff222222)),
                controls,
                const ColoredBox(color: Color(0xff444444)),
              ],
            )
          : controls,
    );
  }

  Offset at(WidgetTester tester, double fraction) {
    final rect = tester.getRect(find.byType(SwipeControls));
    return Offset(rect.left + rect.width * fraction, rect.center.dy);
  }

  Future<TestGesture> start(
    WidgetTester tester, {
    bool brightness = false,
  }) async {
    final drag = await tester.startGesture(at(tester, brightness ? .1 : .9));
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
      final start = levels.at(tester, .9);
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
      await levels.mount(tester);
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

  group('竖屏边缘与纵向 PageView', () {
    for (final fraction in [.1, .199999, .800001, .9]) {
      testWidgets('从 $fraction 起手只调节对应边缘，不切集', (tester) async {
        final levels = _Levels(portrait: true);
        await levels.mount(tester);
        await tester.dragFrom(
          levels.at(tester, fraction),
          const Offset(0, -240),
        );
        await tester.pumpAndSettle();
        final brightness = fraction < .5;
        expect(levels.readMethods, [brightness ? 'getBrightness' : 'volume']);
        expect(levels.writeMethods, isNotEmpty);
        expect(levels.writeMethods.toSet(), {
          brightness ? 'setBrightness' : 'setVolume',
        });
        expect(levels.current, greaterThan(.5));
        expect(levels.pages.page, closeTo(1, .001));
      });
    }

    for (final fraction in [.2, .5, .8]) {
      testWidgets('从 $fraction 起手由 PageView 切集，包含 20% 和 80% 边界', (
        tester,
      ) async {
        final levels = _Levels(portrait: true);
        await levels.mount(tester);
        await tester.dragFrom(
          levels.at(tester, fraction),
          const Offset(0, -500),
        );
        await tester.pumpAndSettle();
        expect(levels.pages.page, closeTo(2, .001));
        expect(levels.readMethods, isEmpty);
        expect(levels.writes, isEmpty);
      });
    }

    for (final brightness in [true, false]) {
      testWidgets('边缘${brightness ? '亮度' : '音量'}跨过中间并移到另一侧，仍按按下区域调节', (
        tester,
      ) async {
        final levels = _Levels(portrait: true);
        await levels.mount(tester);
        final drag = await tester.startGesture(
          levels.at(tester, brightness ? .19 : .81),
        );
        // 在超过纵向识别阈值的这一步就进入中央，onStart 仍需使用按下坐标。
        await drag.moveBy(Offset(brightness ? 12 : -12, -30));
        await tester.pump();
        await drag.moveBy(Offset(brightness ? 270 : -270, -120));
        await drag.up();
        await tester.pumpAndSettle();
        expect(levels.readMethods, [brightness ? 'getBrightness' : 'volume']);
        expect(levels.writeMethods.toSet(), {
          brightness ? 'setBrightness' : 'setVolume',
        });
        expect(levels.pages.page, closeTo(1, .001));
      });
    }

    for (final fraction in [.21, .79]) {
      testWidgets('中央 $fraction 起手跨入边缘仍由 PageView 切集', (tester) async {
        final levels = _Levels(portrait: true);
        await levels.mount(tester);
        final drag = await tester.startGesture(levels.at(tester, fraction));
        await drag.moveBy(Offset(fraction < .5 ? -12 : 12, -30));
        await drag.moveBy(const Offset(0, -470));
        await drag.up();
        await tester.pumpAndSettle();
        expect(levels.pages.page, closeTo(2, .001));
        expect(levels.readMethods, isEmpty);
        expect(levels.writes, isEmpty);
      });
    }

    for (final fraction in [.1, .9]) {
      testWidgets('关闭亮度音量手势后 $fraction 边缘交还 PageView', (tester) async {
        final levels = _Levels(portrait: true);
        await levels.mount(tester);
        await tester.pumpWidget(levels.view(levels: false));
        await tester.dragFrom(
          levels.at(tester, fraction),
          const Offset(0, -500),
        );
        await tester.pumpAndSettle();
        expect(levels.pages.page, closeTo(2, .001));
        expect(levels.readMethods, isEmpty);
        expect(levels.writes, isEmpty);
      });
    }

    testWidgets('锁定或缩放期间禁用边缘调节与切集', (tester) async {
      final levels = _Levels(portrait: true);
      await levels.mount(tester);
      await tester.pumpWidget(levels.view(enabled: false));
      await tester.dragFrom(levels.at(tester, .1), const Offset(0, -240));
      await tester.dragFrom(levels.at(tester, .9), const Offset(0, -240));
      await tester.pumpAndSettle();
      expect(levels.pages.page, closeTo(1, .001));
      expect(levels.readMethods, isEmpty);
      expect(levels.writes, isEmpty);
    });

    testWidgets('短滑累积识别前的位移，读数迟到时到顶再反向只写一次', (tester) async {
      final levels = _Levels(portrait: true)..delayed = true;
      await levels.mount(tester);
      final drag = await levels.start(tester);
      await drag.moveBy(const Offset(0, -160));
      await drag.moveBy(const Offset(0, 80));
      await drag.up();
      expect(levels.writes, isEmpty);
      levels.pending.single.complete(.95);
      await tester.pumpAndSettle();
      expect(levels.writes.single, closeTo(.9, .001));
      expect(levels.pages.page, closeTo(1, .001));
    });

    testWidgets('仅超过触摸阈值的短滑也能调节', (tester) async {
      final levels = _Levels(portrait: true)..delayed = true;
      await levels.mount(tester);
      final drag = await levels.start(tester);
      await drag.up();
      levels.pending.single.complete(.5);
      await tester.pumpAndSettle();
      expect(levels.writes.single, closeTo(.5 + 30 / 800, .001));
      expect(levels.pages.page, closeTo(1, .001));
    });

    for (final max in [true, false]) {
      testWidgets('音量到 ${max ? 100 : 0}% 后同次和重新起手均可反向', (tester) async {
        final levels = _Levels(portrait: true)..current = max ? 1 : 0;
        await levels.mount(tester);
        final towardEdge = Offset(0, max ? -300 : 300);
        final start = levels.at(tester, .9);
        final drag = await tester.startGesture(start);
        await drag.moveBy(towardEdge);
        await tester.pump();
        expect(levels.current, max ? 1 : 0);
        await drag.moveBy(-towardEdge);
        await tester.pump();
        expect(levels.current, inExclusiveRange(0, 1));
        await drag.moveBy(towardEdge);
        await drag.up();
        await tester.pumpAndSettle();
        expect(levels.current, max ? 1 : 0);
        await tester.dragFrom(start, -towardEdge);
        await tester.pumpAndSettle();
        expect(levels.current, inExclusiveRange(0, 1));
        expect(levels.pages.page, closeTo(1, .001));
      });
    }

    testWidgets('音量增强跨越满档、在 200% 反向并回到系统音量', (tester) async {
      final levels = _Levels(portrait: true)..current = .9;
      levels.session.volumeBoost = true;
      await levels.mount(tester);
      final drag = await levels.start(tester);
      await drag.moveBy(const Offset(0, -160));
      await tester.pump();
      // down 保留首次短滑，跨过满档前已按该位移调高过一次系统音量。
      expect(levels.writes, [closeTo(.9 + 30 / 800, .001), 1]);
      expect(levels.session.player.state.volume, greaterThan(100));
      await drag.moveBy(const Offset(0, -800));
      await tester.pump();
      expect(levels.session.player.state.volume, 200);
      await drag.moveBy(const Offset(0, 400));
      await drag.up();
      await tester.pumpAndSettle();
      expect(levels.session.player.state.volume, closeTo(150, .001));
      final next = await tester.startGesture(levels.at(tester, .9));
      await next.moveBy(const Offset(0, 80));
      await tester.pump();
      expect(levels.session.player.state.volume, closeTo(140, .001));
      await next.moveBy(const Offset(0, 400));
      await next.up();
      await tester.pumpAndSettle();
      expect(levels.current, closeTo(.9, .001));
      expect(levels.session.player.state.volume, 100);
      expect(levels.pages.page, closeTo(1, .001));
    });

    for (final reason in ['取消', '锁定或缩放', '关闭手势', '更换会话', '横竖屏切换', '中央起手', '销毁']) {
      testWidgets('$reason 后旧边缘读数不能回写', (tester) async {
        final levels = _Levels(portrait: true)..delayed = true;
        await levels.mount(tester);
        final drag = await levels.start(tester);
        if (reason == '取消') {
          await drag.cancel();
        } else {
          await drag.up();
          switch (reason) {
            case '锁定或缩放':
              await tester.pumpWidget(levels.view(enabled: false));
            case '关闭手势':
              await tester.pumpWidget(levels.view(levels: false));
            case '更换会话':
              await tester.pumpWidget(
                levels.view(playbackSession: _LevelSession()),
              );
            case '横竖屏切换':
              await tester.pumpWidget(levels.view(portraitMode: false));
            case '中央起手':
              final center = await tester.startGesture(levels.at(tester, .5));
              await center.up();
            case '销毁':
              await tester.pumpWidget(const SizedBox());
          }
        }
        levels.pending.single.complete(.5);
        await tester.pumpAndSettle();
        expect(levels.writes, isEmpty);
      });
    }

    testWidgets('边缘水平拖动继续快进快退，不调节或切集', (tester) async {
      final levels = _Levels(portrait: true);
      levels.session.player.progress(
        const Duration(seconds: 30),
        duration: const Duration(minutes: 2),
      );
      await levels.mount(tester);
      await tester.dragFrom(levels.at(tester, .9), const Offset(-180, 0));
      await tester.pumpAndSettle();
      expect(levels.session.player.seeks, hasLength(1));
      expect(
        levels.session.player.seeks.single,
        lessThan(const Duration(seconds: 30)),
      );
      expect(levels.pages.page, closeTo(1, .001));
      expect(levels.readMethods, isEmpty);
      expect(levels.writes, isEmpty);
    });

    testWidgets('边缘点击与长按倍速继续工作，不触发调节或切集', (tester) async {
      final levels = _Levels(portrait: true);
      await levels.mount(tester);
      var taps = 0;
      var holds = 0;
      var releases = 0;
      await tester.pumpWidget(
        levels.view(
          child: PlayerTapGestureDetector(
            doubleTapEnabled: false,
            onSingleTap: () => taps++,
            onLongPressStart: (_) => holds++,
            onLongPressEnd: (_) => releases++,
          ),
        ),
      );
      await tester.tapAt(levels.at(tester, .1));
      await tester.pumpAndSettle();
      expect(taps, 1);
      final press = await tester.startGesture(levels.at(tester, .9));
      await tester.pump(const Duration(milliseconds: 600));
      expect(holds, 1);
      await press.moveBy(const Offset(0, -100));
      await press.up();
      await tester.pumpAndSettle();
      expect(releases, 1);
      expect(taps, 1);
      expect(levels.pages.page, closeTo(1, .001));
      expect(levels.readMethods, isEmpty);
      expect(levels.writes, isEmpty);
    });

    testWidgets('系统返回边缘的横向拖动继续交给父级', (tester) async {
      final levels = _Levels(portrait: true);
      await levels.mount(tester);
      var updates = 0;
      await tester.pumpWidget(
        GestureDetector(
          onHorizontalDragUpdate: (_) => updates++,
          child: levels.view(),
        ),
      );
      await tester.dragFrom(levels.at(tester, .025), const Offset(180, 0));
      await tester.pumpAndSettle();
      expect(updates, greaterThan(0));
      expect(levels.pages.page, closeTo(1, .001));
      expect(levels.readMethods, isEmpty);
    });
  });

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
      expect(at(.32), VerticalSwipeAction.brightness);
      expect(at(.320001), VerticalSwipeAction.episode);
      expect(at(.5), VerticalSwipeAction.episode);
      expect(at(.679999), VerticalSwipeAction.episode);
      expect(at(.68), VerticalSwipeAction.volume);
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
