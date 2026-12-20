import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:duanju_app/ui/player/episode_order.dart';
import 'package:duanju_app/ui/player/playback_handle.dart';
import 'package:duanju_app/ui/player/television_player_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

/// 295 自查播放页 P1：清晰度子菜单开着时档位变多越界红屏；
/// 选集面板开着时集表变短（自动换线/跨季）游标不归位，
/// 倒序越界崩、正序网格空白无高亮。
class _QualityRepository extends FakeRepository {
  List<int> qualities = const [720];
  var _sessions = 0;

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async {
    _sessions++;
    return PlaybackPlan(
      url: 'https://media.test/$_sessions.m3u8',
      session: 'session-$_sessions',
      quality: qualities.first,
      qualities: qualities,
    );
  }
}

List<Episode> _episodes(int count) => [
  for (var number = 1; number <= count; number++)
    Episode({'currentEpisode': number}, number),
];

Future<PlaybackSession> _pumpPlayer(
  WidgetTester tester, {
  required DramaDetail detail,
  required int index,
  _QualityRepository? repository,
}) async {
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final store = await openStore();
  final session = PlaybackSession(
    repository: repository ?? _QualityRepository(),
    store: store,
    detail: detail,
    player: FakePlayer(),
    index: index,
  );
  addTearDown(session.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: TelevisionPlayerPage(handle: PlaybackHandle.forSession(session)),
    ),
  );
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(tester.takeException(), isNull);
  return session;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// 当前焦点节点子树里的文案（菜单档位/设置行）。
List<String> _focusedTexts() {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return const [];
  final texts = <String>[];
  void visit(Element element) {
    final widget = element.widget;
    if (widget is Text && widget.data != null) texts.add(widget.data!);
    element.visitChildren(visit);
  }

  context.visitChildElements(visit);
  return texts;
}

/// 卸载页面并关会话，清掉隐藏/健康检查等定时器。
Future<void> _finish(WidgetTester tester, PlaybackSession session) async {
  await tester.pumpWidget(const SizedBox.shrink());
  session.dispose();
  await tester.pump();
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  tearDown(EpisodeOrder.reset);

  testWidgets('清晰度子菜单开着档位变多不崩，焦点仍停原档位', (tester) async {
    final repository = _QualityRepository();
    final session = await _pumpPlayer(
      tester,
      detail: DramaDetail(drama('show', title: '测试剧'), _episodes(3)),
      index: 0,
      repository: repository,
    );
    expect(session.ready, isTrue);

    await tester.tap(find.text('播放设置'));
    await _settle(tester);
    await tester.tap(find.text('清晰度'));
    await _settle(tester);
    expect(find.text('720P'), findsOneWidget);
    expect(find.text('自动'), findsOneWidget);
    // 初始落当前档（自动），上移到 720P。
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(_focusedTexts(), contains('720P'));

    // 自动连播下一集，档位表多了 1080P 且插在 720P 前面：
    // 旧代码 _options 按开菜单时档位数分配，build 直接
    // RangeError 红屏；焦点也不能被新档顶走。
    repository.qualities = const [1080, 720];
    await session.play(1);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('1080P'), findsOneWidget);
    expect(find.text('720P'), findsOneWidget);
    expect(_focusedTexts(), contains('720P'), reason: '焦点应跟随原档位归位');

    // 新档位可达且可确认：上移到 1080P 按确认生效并关菜单。
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(_focusedTexts(), contains('1080P'));
    await _key(tester, LogicalKeyboardKey.enter);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(session.quality, 1080);
    // 设置卡清晰度行值也是 1080P，用菜单独有的档位项判关菜单。
    expect(find.text('720P'), findsNothing, reason: '确认后子菜单关闭回设置卡');
    await _finish(tester, session);
  });

  for (final reversed in [false, true]) {
    testWidgets('选集面板开着换到集数更少的线路游标归位（${reversed ? '倒序' : '正序'}）', (
      tester,
    ) async {
      EpisodeOrder.reversed.value = reversed;
      final lineA = _episodes(45);
      final lineB = _episodes(10);
      final session = await _pumpPlayer(
        tester,
        detail: DramaDetail(
          drama('show', title: '测试剧'),
          lineA,
          playLines: [
            PlayLine(id: 'a', name: '线路A', episodes: lineA),
            PlayLine(id: 'b', name: '线路B', episodes: lineB),
          ],
          lineId: 'a',
        ),
        index: 44,
      );

      await tester.tap(find.text('选集'));
      await _settle(tester);
      expect(find.text('45'), findsOneWidget);

      // 面板外自动换线（报错回退）到只有 10 集的线路：
      // 旧代码游标/分组停在 41-45 组，倒序 build 越界崩、
      // 正序网格空白无高亮。
      session.switchLine('b', auto: true);
      await _settle(tester);
      expect(tester.takeException(), isNull);
      expect(session.index, 9);
      expect(find.text('10'), findsOneWidget, reason: '网格应显示新线路集表');
      expect(find.text('45'), findsNothing);
      expect(find.text('1'), findsOneWidget);

      // 游标归位到当前集（第 10 集）且方向键可动：
      // 向展示上的前一格移动（正序左、倒序右）落第 9 集。
      await _key(
        tester,
        reversed ? LogicalKeyboardKey.arrowRight : LogicalKeyboardKey.arrowLeft,
      );
      expect(tester.takeException(), isNull);
      await _key(tester, LogicalKeyboardKey.enter);
      await _settle(tester);
      expect(tester.takeException(), isNull);
      expect(session.index, 8, reason: '确认应播游标所在集');
      await _finish(tester, session);
    });
  }

  testWidgets('清晰度子菜单开着档位变少，焦点档消失落回当前档', (tester) async {
    final repository = _QualityRepository()..qualities = const [1080, 720];
    final session = await _pumpPlayer(
      tester,
      detail: DramaDetail(drama('show', title: '测试剧'), _episodes(3)),
      index: 0,
      repository: repository,
    );
    await tester.tap(find.text('播放设置'));
    await _settle(tester);
    await tester.tap(find.text('清晰度'));
    await _settle(tester);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(_focusedTexts(), contains('1080P'));

    // 下一集只有 720P：聚焦的 1080P 档消失，焦点不能停在
    // 顶上来的 720P 上误选，应落回当前档（自动）。
    repository.qualities = const [720];
    await session.play(1);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('1080P'), findsNothing);
    expect(_focusedTexts(), contains('自动'));
    await _finish(tester, session);
  });

  testWidgets('选集面板开着自动跨季到集数更少的季游标归位（倒序）', (tester) async {
    EpisodeOrder.reversed.value = true;
    final season1 = drama('show', title: '测试剧');
    final season2 = drama('show2', title: '测试剧第二季', episodes: 8);
    final seasons = [
      DramaSeason(number: 1, drama: season1),
      DramaSeason(number: 2, drama: season2),
    ];
    final repository = _QualityRepository()
      ..details[season2.id] = DramaDetail(season2, _episodes(8));
    final session = await _pumpPlayer(
      tester,
      detail: DramaDetail(season1, _episodes(45), seasons: seasons),
      index: 44,
      repository: repository,
    );
    await tester.tap(find.text('选集'));
    await _settle(tester);
    expect(find.text('45'), findsOneWidget);

    // 自动连播跨季：整表换成第二季 8 集，面板还开着。
    await session.playSeason(seasons[1]);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(session.index, 0);
    expect(find.text('8'), findsOneWidget);
    expect(find.text('45'), findsNothing);

    // 游标在当前集（第 1 集），倒序左移一格到第 2 集确认播放。
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    await _key(tester, LogicalKeyboardKey.enter);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(session.index, 1);
    await _finish(tester, session);
  });

  testWidgets('选集面板季表缩短后季区失效，焦点回网格确认可达', (tester) async {
    final season1 = drama('show', title: '测试剧');
    final season2 = drama('show2', title: '测试剧第二季', episodes: 8);
    final seasons = [
      DramaSeason(number: 1, drama: season1),
      DramaSeason(number: 2, drama: season2),
    ];
    final session = await _pumpPlayer(
      tester,
      detail: DramaDetail(season1, _episodes(45), seasons: seasons),
      index: 44,
    );
    await tester.tap(find.text('选集'));
    await _settle(tester);
    // 网格逐行上到分组行、再上到其他季行，右选第二季。
    await _key(tester, LogicalKeyboardKey.arrowUp);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    await _key(tester, LogicalKeyboardKey.arrowRight);

    // 季表异步刷新只剩当前季：季行消失，焦点不能停在
    // 不存在的区里确认成死键，应回网格。
    session.syncSeasons([seasons.first]);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    await _key(tester, LogicalKeyboardKey.enter);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('45'), findsNothing, reason: '确认应作用于网格游标并关面板');
    await _finish(tester, session);
  });

  testWidgets('菜单键呼菜单落下一集，左右移焦，长按确认不重复暂停', (tester) async {
    final session = await _pumpPlayer(
      tester,
      detail: DramaDetail(drama('show', title: '测试剧'), _episodes(3)),
      index: 0,
    );
    await _key(tester, LogicalKeyboardKey.contextMenu);
    await _settle(tester);
    final nextCenter = tester.getCenter(
      find.byIcon(Icons.skip_next_rounded),
    );
    final focusRect = FocusManager.instance.primaryFocus!.rect;
    expect(
      (focusRect.center - nextCenter).distance,
      lessThan(30),
      reason: '菜单键焦点应落下一集',
    );
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_focusedTexts(), contains('选集'));
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    // 长按确认：KeyDown 激活下一集一次，Repeat 不再触发。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await _settle(tester);
    expect(session.index, 1, reason: '长按确认只切一集');
    await _finish(tester, session);
  });
}
