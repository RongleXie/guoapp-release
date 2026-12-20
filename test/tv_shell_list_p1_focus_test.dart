import 'package:duanju_app/download_overview.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/merge_queue.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/calendar/calendar_page.dart';
import 'package:duanju_app/ui/downloads/downloaded_drama_page.dart';
import 'package:duanju_app/ui/history/history_page.dart';
import 'package:duanju_app/ui/ranking/ranking_page.dart';
import 'package:duanju_app/ui/search/search_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// 295 自查 P1（壳层/列表页焦点悬空与初始焦点）回归：
/// 预约成功保焦、历史 push 首焦、已下载剧集首焦+页键、
/// 搜索无结果无热搜空态落点。全部真实页面 + TV 六键。
void _tv(WidgetTester tester) {
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<LocalStore> _store(WidgetTester tester) async {
  final store = (await tester.runAsync(
    () => openStore({}, null, null, false),
  ))!;
  addTearDown(store.dispose);
  return store;
}

Widget _app(FakeRepository repository, LocalStore store, Widget home) =>
    AppScope(
      repository: repository,
      formFactor: FormFactor.television,
      // 与 app.dart 相同的遥控确认键映射。
      child: Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.gameButtonA): ActivateIntent(),
        },
        child: MaterialApp(home: home),
      ),
    );

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

/// 预约落盘走真实 IO，fake-async 的 pump 推进不了；有界等文本出现，
/// 超时仍按原断言报实际状态（不掩盖真失败）。
Future<void> _waitText(WidgetTester tester, String text) async {
  for (var i = 0; i < 50; i++) {
    if (find.text(text).evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
  }
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
  await tester.pump();
}

Rect _primaryRect() {
  final focus = FocusManager.instance.primaryFocus;
  expect(focus, isNotNull, reason: '焦点不应为 null');
  expect(focus, isNot(isA<FocusScopeNode>()), reason: '焦点不应悬空在 scope');
  final box = focus!.context!.findRenderObject()! as RenderBox;
  return box.localToGlobal(Offset.zero) & box.size;
}

void _expectFocusOn(WidgetTester tester, Finder finder, String reason) {
  final rect = _primaryRect();
  final center = tester.getCenter(finder);
  // 聚焦海报卡 AnimatedScale 1.08：焦点矩形是未缩放
  // 尺寸+缩放后左上角，标题中心会被缩放推出矩形底边；
  // 放宽一截再判包含，不误报落点错位。
  expect(
    rect.inflate(32).contains(center),
    isTrue,
    reason: '$reason（实际焦点矩形 $rect，目标中心 $center）',
  );
}

class _ReserveRankingRepository extends FakeRepository {
  _ReserveRankingRepository() {
    boardList = const [
      RankingBoard(
        id: 'hongguo-rank:all_subscribe',
        source: 'hongguo',
        name: '预约榜',
        group: 'all',
        groupName: '全部',
      ),
    ];
  }

  @override
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async => RankingPage(
    items: [
      for (var i = 1; i <= 2; i++)
        RankingItem(
          i,
          Drama(
            id: 'hongguo:soon-$i',
            source: 'hongguo',
            title: '预约剧$i',
            category: '真人剧',
            episodes: 80,
          ),
          metric: '100万人预约',
          metricType: 'expect',
        ),
    ],
    page: page,
    hasMore: false,
  );
}

class _ReserveCalendarRepository extends FakeRepository {
  @override
  Future<List<RankingBoard>> rankingBoards() async => const [
    RankingBoard(
      id: 'hongguo-rank:all:ranklist_subscribe',
      source: 'hongguo',
      name: '预约榜',
      group: 'all',
      groupName: '全部',
    ),
  ];

  @override
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async {
    final future = DateTime.now().add(const Duration(days: 3));
    String two(int v) => v.toString().padLeft(2, '0');
    return RankingPage(
      items: [
        RankingItem(
          1,
          Drama(
            id: 'hongguo:cal-soon',
            source: 'hongguo',
            title: '日历预约剧',
            category: '真人剧',
            episodes: 80,
            onlineDate:
                '${future.year}-${two(future.month)}-${two(future.day)}',
            releaseStatus: 'upcoming',
          ),
          metric: '100万人预约 · 预计${future.month}月${future.day}日上线',
          metricType: 'expect',
        ),
      ],
      page: page,
      hasMore: false,
    );
  }

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async => const [];

  @override
  Future<CatalogPage> recommendations(
    String source,
    String genre, {
    bool more = false,
    bool force = false,
  }) async => CatalogPage(const []);

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
  }) async => CatalogPage(const [], page: page);
}

class _EmptySearchRepository extends FakeRepository {
  int searchCalls = 0;

  @override
  CatalogPage pageFor(String source, String category, String query, int page) {
    if (query.isNotEmpty) searchCalls++;
    return CatalogPage(const [], page: page);
  }
}

void main() {
  testWidgets('排行榜预约成功：已预约钮保焦，左回行/右进钮/下走行列', (tester) async {
    _tv(tester);
    final store = await _store(tester);
    await tester.pumpWidget(
      _app(_ReserveRankingRepository(), store, RankingsPage(store: store)),
    );
    await _settle(tester);
    expect(find.text('预约剧1'), findsOneWidget);

    Focus.of(tester.element(find.text('预约').first)).requestFocus();
    await tester.pump();
    _expectFocusOn(tester, find.text('预约').first, '首焦在预约钮');

    await _key(tester, LogicalKeyboardKey.select);
    await _waitText(tester, '已预约');
    await _settle(tester);
    expect(find.text('已预约'), findsOneWidget);
    // 修复前已预约钮禁用、焦点掉回 scope 四方向全死。
    _expectFocusOn(tester, find.text('已预约'), '预约成功焦点保在已预约钮');

    await _key(tester, LogicalKeyboardKey.arrowLeft);
    _expectFocusOn(tester, find.text('预约剧1'), '左键回行主体');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectFocusOn(tester, find.text('已预约'), '右键再进已预约钮');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_primaryRect().top, greaterThan(0));
    _expectFocusOn(tester, find.text('预约').first, '下键落下一行预约钮');
    await tester.pump(const Duration(seconds: 5));
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('日历预约成功：已预约钮保焦，左回行/右进钮', (tester) async {
    _tv(tester);
    final store = await _store(tester);
    await tester.pumpWidget(
      _app(_ReserveCalendarRepository(), store, CalendarPage(store: store)),
    );
    await _settle(tester);
    if (find.text('日历预约剧').evaluate().isEmpty) {
      await tester.tap(find.textContaining('即将上线').first);
      await _settle(tester);
    }
    expect(find.text('日历预约剧'), findsOneWidget);

    Focus.of(tester.element(find.text('预约').first)).requestFocus();
    await tester.pump();
    await _key(tester, LogicalKeyboardKey.select);
    await _waitText(tester, '已预约');
    await _settle(tester);
    expect(find.text('已预约'), findsOneWidget);
    _expectFocusOn(tester, find.text('已预约'), '预约成功焦点保在已预约钮');

    await _key(tester, LogicalKeyboardKey.arrowLeft);
    _expectFocusOn(tester, find.text('日历预约剧'), '左键回行主体');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectFocusOn(tester, find.text('已预约'), '右键再进已预约钮');
    await tester.pump(const Duration(seconds: 5));
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('历史 push 进来落首项，方向键可走，返回还焦入口', (tester) async {
    _tv(tester);
    final store = await _store(tester);
    final now = DateTime.now();
    await tester.runAsync(
      () => store.restoreHistory([
        WatchEntry(
          drama: drama('h1', title: '历史剧一'),
          episode: 3,
          position: 10,
          duration: 100,
          updatedAt: now,
        ),
        WatchEntry(
          drama: drama('h2', title: '历史剧二'),
          episode: 1,
          position: 10,
          duration: 100,
          updatedAt: now.subtract(const Duration(days: 1)),
        ),
      ]),
    );
    await tester.pumpWidget(
      _app(
        FakeRepository(),
        store,
        Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              autofocus: true,
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => HistoryPage(store: store),
                ),
              ),
              child: const Text('打开历史'),
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    await _key(tester, LogicalKeyboardKey.select);
    await _settle(tester);
    expect(find.text('历史剧一'), findsOneWidget);
    _expectFocusOn(tester, find.text('历史剧一'), 'push 首焦落首项海报');

    final before = _primaryRect();
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_primaryRect(), isNot(before), reason: '右键焦点应移动');

    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await _settle(tester);
    _expectFocusOn(tester, find.text('打开历史'), '返回还焦入口钮');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('历史同组行中格右键逐格右移，左键逐格回', (tester) async {
    _tv(tester);
    final store = await _store(tester);
    final today = DateTime.now();
    // 固定今天正午起逐分钟递减：执行时刻在凌晨也不跨日
    // 分组，全部同一时段组（今天）、TV 5 列一行。行中格
    // 右键是常用路径，297 只覆盖了组末跨组，这条补行内。
    final now = DateTime(today.year, today.month, today.day, 12);
    await tester.runAsync(
      () => store.restoreHistory([
        for (var i = 1; i <= 5; i++)
          WatchEntry(
            drama: drama('same-$i', title: '同组剧$i'),
            episode: 1,
            position: 10,
            duration: 100,
            updatedAt: now.subtract(Duration(minutes: i)),
          ),
      ]),
    );
    await tester.pumpWidget(
      _app(FakeRepository(), store, HistoryPage(store: store)),
    );
    await _settle(tester);
    _expectFocusOn(tester, find.text('同组剧1'), '首焦落首项');

    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectFocusOn(tester, find.text('同组剧2'), '右键落第 2 格');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectFocusOn(tester, find.text('同组剧3'), '右键落行中第 3 格');
    // 行中格（index 2，非行首行尾）右键必须继续右移。
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectFocusOn(tester, find.text('同组剧4'), '行中格右键落第 4 格');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    _expectFocusOn(tester, find.text('同组剧3'), '左键回行中第 3 格');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('历史组末右键进屏外未挂载下一组，组首左键回上一组', (tester) async {
    // 矮屏：下一组首项在懒 sliver 屏外未挂载，旧
    // nextFocus traversal 撞不到它、吞键卡在组末。
    // 400 高 + 250 缓存仍够不到下一组网格顶（约 752），
    // 下一组首项确定未挂载；540 高会被缓存提前构建。
    tester.view.physicalSize = const Size(1920, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = await _store(tester);
    final now = DateTime.now();
    await tester.runAsync(
      () => store.restoreHistory([
        WatchEntry(
          drama: drama('today-1', title: '今天的剧'),
          episode: 1,
          position: 10,
          duration: 100,
          updatedAt: now,
        ),
        WatchEntry(
          drama: drama('yesterday-1', title: '昨天的剧'),
          episode: 1,
          position: 10,
          duration: 100,
          updatedAt: now.subtract(const Duration(days: 1)),
        ),
      ]),
    );
    await tester.pumpWidget(
      _app(FakeRepository(), store, HistoryPage(store: store)),
    );
    await _settle(tester);
    _expectFocusOn(tester, find.text('今天的剧'), '首焦落今天组首项');
    // 首焦 reveal 会把高卡滚入视口、连带缓存构建下一组；
    // 先滚回顶部让下一组退出缓存卸载，再验未挂载跨组。
    tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position
        .jumpTo(0);
    await _settle(tester);
    // 前提：下一组首项此时未挂载（屏外懒构建）。
    expect(
      find.text('昨天的剧', skipOffstage: false).evaluate(),
      isEmpty,
      reason: '下一组首项应未挂载，本用例才覆盖未挂载跨组',
    );

    await _key(tester, LogicalKeyboardKey.arrowRight);
    await _settle(tester);
    _expectFocusOn(tester, find.text('昨天的剧'), '组末右键滚入并落下一组首项');

    await _key(tester, LogicalKeyboardKey.arrowLeft);
    await _settle(tester);
    _expectFocusOn(tester, find.text('今天的剧'), '组首左键滚回并落上一组末项');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('历史空态 push 进来落搜索框', (tester) async {
    _tv(tester);
    final store = await _store(tester);
    await tester.pumpWidget(
      _app(
        FakeRepository(),
        store,
        Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              autofocus: true,
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => HistoryPage(store: store),
                ),
              ),
              child: const Text('打开历史'),
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    await _key(tester, LogicalKeyboardKey.select);
    await _settle(tester);
    expect(find.text('还没有观看记录'), findsOneWidget);
    _expectFocusOn(tester, find.text('搜索观看记录'), '空态首焦落搜索框');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _primaryRect(); // 方向键后仍有真实落点，不悬空。
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('已下载剧集 push 落首集，页键走格；空态落返回钮', (tester) async {
    _tv(tester);
    final store = await _store(tester);
    final target = drama('dl', title: '已下载的剧');
    final repository = FakeRepository()
      ..jobs = [for (var i = 1; i <= 12; i++) downloadJob(target, i)];
    final overview = DownloadOverview(
      repository,
      store,
      interval: const Duration(hours: 1),
    );
    addTearDown(overview.dispose);
    final merges = MergeQueue(repository);
    addTearDown(merges.dispose);
    await tester.runAsync(() => overview.refresh());

    Widget home(Drama drama) => Scaffold(
      body: Builder(
        builder: (context) => ElevatedButton(
          autofocus: true,
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => DownloadedDramaPage(
                store: store,
                downloads: overview,
                merges: merges,
                drama: drama,
              ),
            ),
          ),
          child: const Text('打开已下载'),
        ),
      ),
    );

    await tester.pumpWidget(_app(repository, store, home(target)));
    await _settle(tester);
    await _key(tester, LogicalKeyboardKey.select);
    await _settle(tester);
    expect(find.text('第 1 集'), findsOneWidget);
    _expectFocusOn(tester, find.text('第 1 集'), 'push 首焦落首集卡');

    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectFocusOn(tester, find.text('第 2 集'), '右键走页键落第 2 集');
    final before = _primaryRect();
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_primaryRect(), isNot(before), reason: '下键落下一行集卡');

    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await _settle(tester);
    _expectFocusOn(tester, find.text('打开已下载'), '返回还焦入口钮');

    // 空态：无已下载集的剧，落点是返回钮，右键可到详情。
    await tester.pumpWidget(
      _app(repository, store, home(drama('none', title: '没下载的剧'))),
    );
    await _settle(tester);
    await _key(tester, LogicalKeyboardKey.select);
    await _settle(tester);
    expect(find.text('没有已下载的剧集'), findsOneWidget);
    final rect = _primaryRect();
    expect(rect.left, lessThan(100), reason: '空态首焦落返回钮');
    expect(rect.top, lessThan(100), reason: '空态首焦落返回钮');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectFocusOn(tester, find.text('详情'), '右键落详情钮');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('搜索无结果且无热搜：重试钮落点，上键可走、重试后回落', (tester) async {
    _tv(tester);
    final store = await _store(tester);
    await tester.runAsync(() => store.setSearchAggregate(false));
    final repository = _EmptySearchRepository();
    await tester.pumpWidget(
      _app(
        repository,
        store,
        SearchPage(
          store: store,
          source: const SourceSite(
            'hongguo',
            '红果',
            '',
            pagedSearch: true,
            searchSuggestions: true,
          ),
          query: '不存在的剧',
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('没有找到「不存在的剧」'), findsOneWidget);
    expect(find.text('热搜'), findsNothing);
    // 修复前空态无 action，提交 unfocus 后焦点悬空 scope。
    _expectFocusOn(tester, find.text('重试'), '空态首焦落重试钮');

    final before = _primaryRect();
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(_primaryRect(), isNot(before), reason: '上键离开重试钮有去向');

    Focus.of(tester.element(find.text('重试'))).requestFocus();
    await tester.pump();
    final calls = repository.searchCalls;
    await _key(tester, LogicalKeyboardKey.select);
    await _settle(tester);
    expect(repository.searchCalls, greaterThan(calls), reason: '重试真重搜');
    _expectFocusOn(tester, find.text('重试'), '重试仍无结果焦点回落重试钮');
  }, timeout: const Timeout(Duration(seconds: 90)));
}
