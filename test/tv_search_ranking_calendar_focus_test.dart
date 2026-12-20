import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/calendar/calendar_page.dart';
import 'package:duanju_app/ui/ranking/ranking_page.dart';
import 'package:duanju_app/ui/search/search_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

/// 搜索/排行榜/新剧日历 TV 显式段表逐边用例：真实页面、
/// 六键（方向+空格/回车=OK+ESC 返回），断言每下按键的
/// 落点（段表节点 debugLabel）与边缘停住/记忆落点。

Widget _app(
  FakeRepository repository,
  LocalStore store,
  Widget page, {
  FormFactor form = FormFactor.television,
}) => AppScope(
  repository: repository,
  formFactor: form,
  child: MaterialApp(
    home: Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.select, includeRepeats: false):
            ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.gameButtonA, includeRepeats: false):
            ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.enter, includeRepeats: false):
            ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.numpadEnter, includeRepeats: false):
            ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space, includeRepeats: false):
            ActivateIntent(),
      },
      child: page,
    ),
  ),
);

void _tv(WidgetTester tester) {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump();
}

/// 删除/清空最近词的落盘写链在 harness 里要真实异步才
/// 落（假时钟 pump 不推进），先 runAsync 放行写链再
/// settle 重建，否则词还没删、断言测的是未删状态。
Future<void> _flushStoreWrites(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 300)),
  );
  await _settle(tester);
}

Future<void> _key(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  int times = 1,
}) async {
  for (var i = 0; i < times; i++) {
    await tester.sendKeyEvent(key);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump();
  }
}

String? get _label => FocusManager.instance.primaryFocus?.debugLabel;

/// 同一用例内换场景：先卸载旧页再挂新页。直接 pumpWidget
/// 同类型页面会复用 State（旧榜单/旧失败态/旧焦点都在），
/// 测到的不是新场景。
Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
}

void _expectLabel(String? label, String reason) =>
    expect(_label, label, reason: reason);

// ---------- 排行榜 ----------

RankingBoard _board(String group, String groupName, String name) =>
    RankingBoard(
      id: 'hongguo-rank:$group:$name',
      source: 'hongguo',
      name: name,
      group: group,
      groupName: groupName,
    );

class _RankingRepository extends FakeRepository {
  Completer<void>? boardsGate;
  int boardsCalls = 0;

  @override
  Future<List<RankingBoard>> rankingBoards() async {
    boardsCalls++;
    final gate = boardsGate;
    if (gate != null) await gate.future;
    return boardList;
  }

  @override
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async {
    if (board.name == '坏榜') throw AppFailure('榜单接口挂了');
    if (board.name == '空榜') {
      return RankingPage(items: const [], page: page, hasMore: false);
    }
    return RankingPage(
      items: [
        for (var i = 1; i <= 3; i++)
          RankingItem(
            i,
            Drama(
              id: '${board.id}-$i',
              source: 'hongguo',
              title: '${board.groupName}${board.name}第$i名',
              category: '真人剧',
              episodes: 80,
            ),
          ),
      ],
      page: page,
      hasMore: false,
    );
  }
}

_RankingRepository _rankingRepo() => _RankingRepository()
  ..boardList = [
    _board('all', '全部', '热播'),
    _board('all', '全部', '新剧'),
    const RankingBoard(
      id: 'hongguo-rank:all:ranklist_subscribe',
      source: 'hongguo',
      name: '预约',
      group: 'all',
      groupName: '全部',
    ),
    _board('human', '真人', '热播'),
    _board('human', '真人', '新剧'),
  ];

// ---------- 日历 ----------

String _dateOffset(int days) {
  final date = DateTime.now().add(Duration(days: days));
  String two(int value) => value.toString().padLeft(2, '0');
  return '${date.year}-${two(date.month)}-${two(date.day)}';
}

Drama _dated(String id, String title, int offset, String category) => Drama(
  id: 'hongguo:$id',
  source: 'hongguo',
  title: title,
  category: category,
  episodes: 80,
  onlineDate: _dateOffset(offset),
);

class _CalendarRepository extends FakeRepository {
  bool fail = false;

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
  }) async {
    if (fail) throw AppFailure('目录接口挂了');
    return CatalogPage(
      page == 1
          ? [
              _dated('a', '今日真人甲', 0, '真人剧'),
              _dated('b', '今日真人乙', 0, '真人剧'),
              _dated('c', '今日漫剧甲', 0, '漫剧'),
              _dated('d', '即将真人甲', 2, '真人剧'),
              _dated('e', '即将漫剧甲', 3, '漫剧'),
            ]
          : const [],
      page: page,
    );
  }
}

// ---------- 搜索 ----------

class _SearchRepository extends FakeRepository {
  bool sameTitle = false;
  bool emptySearch = false;

  @override
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async => RankingPage(
    items: [
      RankingItem(1, drama('hot1', title: '热搜剧甲')),
      RankingItem(2, drama('hot2', title: '热搜剧乙')),
    ],
    page: page,
  );

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
  }) async {
    if (query.isEmpty || emptySearch) {
      return CatalogPage(const [], page: page);
    }
    return CatalogPage([
      for (var i = 0; i < 12; i++)
        Drama(
          id: '$source:s$i',
          source: source,
          title: sameTitle ? '同名剧' : '$source搜到第$i部',
          category: '真人剧',
          episodes: 80,
        ),
    ], page: page);
  }
}

const _hotBoard = RankingBoard(
  id: 'hongguo-rank:all:ranklist_hot_search_sc',
  source: 'hongguo',
  name: '热搜榜',
  group: 'all',
  groupName: '全部',
);

const _searchSource = SourceSite(
  'hongguo',
  '红果',
  '',
  pagedSearch: true,
  searchSuggestions: true,
);

void main() {
  testWidgets('排行榜段表：顶栏/单行胶囊/栅格逐边与选中记忆', (tester) async {
    _tv(tester);
    final repository = _rankingRepo();
    final store = await openStore();
    await tester.pumpWidget(
      _app(repository, store, RankingsPage(store: store)),
    );
    await _settle(tester);
    _expectLabel('rank|back', '入口落返回钮');
    expect(find.text('红果榜单'), findsOneWidget, reason: 'TV 标题站源名+榜单');
    // 单行扁平胶囊：全部组裸名 + 真人组前缀，一榜不丢、无内容组行。
    expect(find.text('热播'), findsOneWidget);
    expect(find.text('真人·热播'), findsOneWidget);
    expect(find.text('全部'), findsNothing);

    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectLabel('rank|view', '返回右到列表/栅格切换钮');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectLabel('rank|refresh', '切换钮右到刷新');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectLabel('rank|refresh', '刷新右边缘停住');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    _expectLabel('rank|refresh', '顶栏上边缘停住');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('rank|board|0', '顶栏下到单行选中榜胶囊');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectLabel('rank|board|1', '榜胶囊右移');
    await _settle(tester);
    expect(find.text('全部新剧第1名'), findsOneWidget, reason: '焦点落榜胶囊即选中切榜');
    await _key(tester, LogicalKeyboardKey.arrowRight, times: 2);
    _expectLabel('rank|board|3', '右移到真人组榜胶囊');
    await _settle(tester);
    expect(find.text('真人热播第1名'), findsOneWidget, reason: '前缀胶囊切到真人组热播');
    await _key(tester, LogicalKeyboardKey.arrowLeft, times: 3);
    _expectLabel('rank|board|0', '左移回全部热播并选中');
    await _settle(tester);
    expect(find.text('全部热播第1名'), findsOneWidget);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    _expectLabel('rank|board|0', '首胶囊左边缘停住');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    _expectLabel('rank|back', '胶囊上回返回钮');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('rank|board|0', '顶栏下回选中榜胶囊（记忆）');

    // 栅格逐格：3 张卡一行，左右逐格、末格右停、卡下键进追剧钮。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel(
      'rank|row|hongguo-rank:all:热播|hongguo|hongguo-rank:all:热播-1',
      '榜下到首卡',
    );
    await _key(tester, LogicalKeyboardKey.arrowRight, times: 2);
    _expectLabel(
      'rank|row|hongguo-rank:all:热播|hongguo|hongguo-rank:all:热播-3',
      '卡右移逐格',
    );
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectLabel(
      'rank|row|hongguo-rank:all:热播|hongguo|hongguo-rank:all:热播-3',
      '末卡右停住',
    );
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    _expectLabel(
      'rank|row|hongguo-rank:all:热播|hongguo|hongguo-rank:all:热播-2',
      '卡左移',
    );
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel(
      'rank|trailing|hongguo-rank:all:热播|hongguo|hongguo-rank:all:热播-2',
      '卡下键进追剧钮',
    );
    await _key(tester, LogicalKeyboardKey.arrowUp);
    _expectLabel(
      'rank|row|hongguo-rank:all:热播|hongguo|hongguo-rank:all:热播-2',
      '追剧钮上回本卡',
    );
    await _key(tester, LogicalKeyboardKey.arrowDown);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectLabel(
      'rank|row|hongguo-rank:all:热播|hongguo|hongguo-rank:all:热播-3',
      '追剧钮右到下一格卡',
    );
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel(
      'rank|trailing|hongguo-rank:all:热播|hongguo|hongguo-rank:all:热播-3',
      '末卡下键进追剧钮',
    );
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel(
      'rank|trailing|hongguo-rank:all:热播|hongguo|hongguo-rank:all:热播-3',
      '无下一行下停住',
    );
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    _expectLabel(
      'rank|row|hongguo-rank:all:热播|hongguo|hongguo-rank:all:热播-3',
      '追剧钮左回本卡',
    );
    await _key(tester, LogicalKeyboardKey.arrowUp);
    _expectLabel('rank|board|0', '首行卡上回选中榜胶囊（记忆）');

    // 预约榜：焦点右移即选中，卡下键进预约钮，预约后还焦留钮。
    await _key(tester, LogicalKeyboardKey.arrowRight, times: 2);
    await _settle(tester);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel(
      'rank|trailing|hongguo-rank:all:ranklist_subscribe|hongguo|hongguo-rank:all:ranklist_subscribe-1',
      '预约卡下键进预约钮',
    );
    await _key(tester, LogicalKeyboardKey.space);
    await _settle(tester);
    expect(find.text('已预约'), findsOneWidget);
    _expectLabel(
      'rank|trailing|hongguo-rank:all:ranklist_subscribe|hongguo|hongguo-rank:all:ranklist_subscribe-1',
      '预约成功还焦留预约钮',
    );
    await tester.pump(const Duration(seconds: 5));
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('排行榜刷新 busy 不禁用刷新钮，空榜/坏榜状态钮进段表', (tester) async {
    _tv(tester);
    final repository = _rankingRepo();
    final store = await openStore();
    await tester.pumpWidget(
      _app(repository, store, RankingsPage(store: store)),
    );
    await _settle(tester);
    await _key(tester, LogicalKeyboardKey.arrowRight, times: 2);
    _expectLabel('rank|refresh', '经切换钮落刷新钮');
    repository.boardsGate = Completer<void>();
    final calls = repository.boardsCalls;
    await _key(tester, LogicalKeyboardKey.space);
    await tester.pump();
    _expectLabel('rank|refresh', 'busy 期间刷新钮保焦不掉 scope');
    await _key(tester, LogicalKeyboardKey.space);
    expect(repository.boardsCalls, calls + 1, reason: 'busy 连按只拦动作');
    repository.boardsGate!.complete();
    repository.boardsGate = null;
    await _settle(tester);
    _expectLabel('rank|refresh', '刷新完成还焦刷新钮');

    // 空榜/坏榜：状态钮可达、上键回选中榜胶囊。
    final repository2 = _RankingRepository()
      ..boardList = [_board('all', '全部', '空榜'), _board('all', '全部', '坏榜')];
    await _unmount(tester);
    await tester.pumpWidget(
      _app(repository2, store, RankingsPage(store: store)),
    );
    await _settle(tester);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('rank|board|0', '单组时顶栏下到榜胶囊');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('rank|retry|hongguo-rank:all:空榜', '空榜下到刷新钮');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    _expectLabel('rank|board|0', '状态钮上回选中榜胶囊');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    await _key(tester, LogicalKeyboardKey.space);
    await _settle(tester);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('rank|retry|hongguo-rank:all:坏榜', '坏榜下到重试钮');
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('排行榜 pad 首键落选中组胶囊，无榜空态有落点', (tester) async {
    _tv(tester);
    final store = await openStore();
    await tester.pumpWidget(
      _app(
        _rankingRepo(),
        store,
        RankingsPage(store: store),
        form: FormFactor.pad,
      ),
    );
    await _settle(tester);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('rank|group|0', 'pad 首键落选中组胶囊（与日历段胶囊同口径）');

    await _unmount(tester);
    await tester.pumpWidget(
      _app(_RankingRepository(), store, RankingsPage(store: store)),
    );
    await _settle(tester);
    expect(find.text('当前站源没有排行榜'), findsOneWidget);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('rank|retry|page', '无榜空态下到刷新钮');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    _expectLabel('rank|back', '空态钮上回返回钮');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('日历段表：段/类型/汇总/行列逐边与预约还焦', (tester) async {
    _tv(tester);
    final repository = _CalendarRepository();
    final store = await openStore();
    await tester.pumpWidget(
      _app(repository, store, CalendarPage(store: store)),
    );
    await _settle(tester);
    _expectLabel('cal|segment|0', '入口落选中段胶囊');

    await _key(tester, LogicalKeyboardKey.arrowUp);
    _expectLabel('cal|back', '段上到返回钮');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectLabel('cal|refresh', '返回右到刷新');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('cal|segment|0', '顶栏下回选中段');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('cal|kind|0', '段下到类型选中胶囊');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectLabel('cal|kind|1', '类型右移只移焦不改选中');
    await _key(tester, LogicalKeyboardKey.space);
    _expectLabel('cal|kind|1', 'OK 才选中该类型');
    await _settle(tester);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('cal|row|today|hongguo|hongguo:a', '类型下到首行');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectLabel('cal|trailing|today|hongguo|hongguo:a', '行右进行尾追剧钮');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('cal|trailing|today|hongguo|hongguo:b', '行尾同列下移');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    _expectLabel('cal|row|today|hongguo|hongguo:b', '行尾左回行');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    _expectLabel('cal|kind|1', '首行上回类型选中胶囊');

    // 切即将上线段：段焦点右移只移焦，OK 才切段→类型→
    // 汇总→行→预约钮（豆包二轮：移焦不改选中）。
    await _key(tester, LogicalKeyboardKey.arrowUp);
    _expectLabel('cal|segment|0', '类型上回段选中');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectLabel('cal|segment|1', '段右移只移焦不切段');
    await _key(tester, LogicalKeyboardKey.space);
    await _settle(tester);
    _expectLabel('cal|segment|1', 'OK 切段后焦点留胶囊');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('cal|kind|0', '即将段下到类型');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('cal|summary|upcoming', '类型下到汇总我的预约');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('cal|row|upcoming|hongguo|hongguo:d', '汇总下到首行');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectLabel('cal|trailing|upcoming|hongguo|hongguo:d', '行右进预约钮');
    await _key(tester, LogicalKeyboardKey.space);
    await _settle(tester);
    expect(find.text('已预约'), findsWidgets);
    _expectLabel('cal|trailing|upcoming|hongguo|hongguo:d', '预约成功还焦留行尾钮');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    _expectLabel('cal|summary|upcoming', '首行行尾上回汇总钮');
    await tester.pump(const Duration(seconds: 5));
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('日历加载失败状态钮进段表，pad 首键落段胶囊', (tester) async {
    _tv(tester);
    final store = await openStore();
    final repository = _CalendarRepository()..fail = true;
    await tester.pumpWidget(
      _app(repository, store, CalendarPage(store: store)),
    );
    await _settle(tester);
    _expectLabel('cal|retry', '失败态入口落重试钮');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    _expectLabel('cal|back', '重试上回返回钮');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('cal|retry', '顶栏下回重试钮');

    await _unmount(tester);
    await tester.pumpWidget(
      _app(
        _CalendarRepository(),
        store,
        CalendarPage(store: store),
        form: FormFactor.pad,
      ),
    );
    await _settle(tester);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('cal|segment|0', 'pad 首键落选中段胶囊');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('搜索段表：键盘/输入框/模式/最近热搜逐边与删除还焦', (tester) async {
    _tv(tester);
    final store = await openStore({'transformed': true, 'configLoaded': true});
    await tester.runAsync(() async {
      await store.setSearchAggregate(false);
      await store.rememberSearch('旧词甲', source: 'hongguo');
      await store.rememberSearch('旧词乙', source: 'hongguo');
    });
    final repository = _SearchRepository()
      ..boardList = const [_hotBoard]
      ..suggestionList = const ['联想甲', '联想乙'];
    await tester.pumpWidget(
      _app(repository, store, SearchPage(store: store, source: _searchSource)),
    );
    await _settle(tester);
    _expectLabel('key|0', '入口落字母键盘 A');

    await _key(tester, LogicalKeyboardKey.arrowRight, times: 5);
    _expectLabel('key|5', '键盘行内右移');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectLabel('clear', '键盘右边缘进正文入口（清空钮）');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    if (allSourcesEnabled) {
      _expectLabel('mode|1', '正文上回模式选中胶囊（本站）');
      await _key(tester, LogicalKeyboardKey.arrowUp);
    }
    // ONLY_HONGGUO 单站源无聚合、模式胶囊不渲染，正文上
    // 直接回输入框。
    expect(_label, isNull, reason: '正文/模式上到输入框');
    expect(
      FocusManager.instance.primaryFocus,
      isNot(isA<FocusScopeNode>()),
      reason: '输入框有真实焦点',
    );
    await _key(tester, LogicalKeyboardKey.arrowDown);
    if (allSourcesEnabled) {
      _expectLabel('mode|1', '输入框下回模式选中');
      await _key(tester, LogicalKeyboardKey.arrowLeft);
      _expectLabel('mode|0', '模式左移聚合');
      await _key(tester, LogicalKeyboardKey.arrowLeft);
    } else {
      _expectLabel('clear', '输入框下回正文入口（清空钮）');
      await _key(tester, LogicalKeyboardKey.arrowLeft);
    }
    _expectLabel('key|5', '模式/正文左边缘回键盘记忆格');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('key|11', '键盘下移同列');
    await _key(tester, LogicalKeyboardKey.arrowLeft, times: 5);
    _expectLabel('key|6', '键盘左移');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    _expectLabel('key|6', '键盘左边缘停住');

    // 最近/热搜列表与删除还焦。
    await _key(tester, LogicalKeyboardKey.arrowUp);
    await _key(tester, LogicalKeyboardKey.arrowRight, times: 6);
    _expectLabel('clear', '键盘右边缘再进正文');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('recent|0', '清空下到最近首词');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectLabel('recentDel|0', '词行右进删除钮');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('recentDel|1', '删除钮同列下移');
    await _key(tester, LogicalKeyboardKey.space);
    await _flushStoreWrites(tester);
    _expectLabel('recent|0', '删除正聚焦词后落同下标词，不悬空');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('hot|0', '最近末词下到热搜首词');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('hot|1', '热搜下移');
    await _key(tester, LogicalKeyboardKey.arrowUp, times: 2);
    _expectLabel('recent|0', '热搜上回最近末词');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    _expectLabel('clear', '最近首词上回清空');
    await _key(tester, LogicalKeyboardKey.space);
    await _flushStoreWrites(tester);
    _expectLabel('hot|0', '清空后落热搜首词');
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('搜索联想与本站网格边缘：上回模式、左回键盘', (tester) async {
    _tv(tester);
    final store = await openStore({'transformed': true, 'configLoaded': true});
    await tester.runAsync(() => store.setSearchAggregate(false));
    final repository = _SearchRepository()
      ..boardList = const [_hotBoard]
      ..suggestionList = const ['联想甲', '联想乙'];
    await tester.pumpWidget(
      _app(repository, store, SearchPage(store: store, source: _searchSource)),
    );
    await _settle(tester);
    // 输入 A 出联想，键盘右边缘进联想首条。
    await _key(tester, LogicalKeyboardKey.space);
    await _settle(tester);
    expect(find.text('联想甲'), findsOneWidget);
    await _key(tester, LogicalKeyboardKey.arrowRight, times: 6);
    _expectLabel('suggest|0', '键盘右边缘进联想首条');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('suggest|1', '联想下移');
    await _key(tester, LogicalKeyboardKey.arrowUp, times: 2);
    expect(_label, isNull, reason: '联想首条上回输入框');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('suggest|0', '输入框下回联想首条');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    _expectLabel('key|5', '联想左回键盘记忆格');

    // 确定键搜索进本站网格，首行上回模式、首列左回键盘。
    await _key(tester, LogicalKeyboardKey.arrowDown, times: 5);
    _expectLabel('key|35', '键盘下到底行上一行');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('key|38', '底行确定键（占两列落点）');
    await _key(tester, LogicalKeyboardKey.space);
    await _settle(tester);
    expect(find.textContaining('搜到第0部'), findsWidgets);
    expect(_label, startsWith('grid-tile-'), reason: '结果首格落点');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    if (allSourcesEnabled) {
      _expectLabel('mode|1', '网格首行上回模式选中胶囊');
    } else {
      expect(_label, isNull, reason: '无模式胶囊时网格首行上回输入框');
    }
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, startsWith('grid-tile-'), reason: '模式下回网格首格');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    _expectLabel('key|38', '网格首列左回键盘记忆格（确定键）');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_label, startsWith('grid-tile-'), reason: '键盘右边缘回网格首格');
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('搜索无结果空态：重试钮与热搜上下链', (tester) async {
    _tv(tester);
    final store = await openStore({'transformed': true, 'configLoaded': true});
    await tester.runAsync(() => store.setSearchAggregate(false));
    final repository = _SearchRepository()
      ..boardList = const [_hotBoard]
      ..emptySearch = true;
    await tester.pumpWidget(
      _app(
        repository,
        store,
        SearchPage(store: store, source: _searchSource, query: '不存在'),
      ),
    );
    await _settle(tester);
    expect(find.text('没有找到「不存在」'), findsOneWidget);
    // 带词进来落点在正文（重试钮/热搜首词）；左回键盘
    // 记忆格，再右边缘进空态重试钮。
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    _expectLabel('key|5', '空态左回键盘记忆格');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectLabel('status', '键盘右边缘进空态重试钮');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('hot|0', '重试下到热搜首词');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    _expectLabel('status', '热搜上回重试钮');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    if (allSourcesEnabled) {
      _expectLabel('mode|1', '重试上回模式选中胶囊');
    } else {
      expect(_label, isNull, reason: '无模式胶囊时重试上回输入框');
    }
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('聚合 TV 组头展开收起与行列，pad 左栏网格', (tester) async {
    // ONLY_HONGGUO 单站源无聚合搜索，本用例不适用。
    if (!allSourcesEnabled) return;
    _tv(tester);
    final store = await openStore({'transformed': true, 'configLoaded': true});
    await tester.runAsync(() => store.setSearchAggregate(true));
    final repository = _SearchRepository()
      ..boardList = const [_hotBoard]
      ..sameTitle = true;
    await tester.pumpWidget(
      _app(
        repository,
        store,
        SearchPage(store: store, source: _searchSource, query: '同名'),
      ),
    );
    await _settle(tester);
    _expectLabel('aggHeader|同名剧', '聚合首组组头落点（组稳定键）');
    // 扁平序：组头在前，首个版本行是当前源变体（同集数
    // 变体序不作断言，记下稳定键断言行/钮往返同剧）。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    final firstRow = _label;
    expect(firstRow, startsWith('aggRow|hongguo|'), reason: '组头下到首个版本行');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectLabel(firstRow!.replaceFirst('aggRow|', 'aggFollow|'), '版本行右进追剧钮');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    final secondFollow = _label;
    expect(secondFollow, startsWith('aggFollow|'), reason: '追剧钮同列下移');
    expect(secondFollow, isNot(firstRow), reason: '下移到下一变体');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    _expectLabel(secondFollow!.replaceFirst('aggFollow|', 'aggRow|'), '追剧钮左回行');
    await _key(tester, LogicalKeyboardKey.arrowUp, times: 2);
    _expectLabel('aggHeader|同名剧', '版本行上回组头');
    await _key(tester, LogicalKeyboardKey.space);
    await _settle(tester);
    _expectLabel('aggHeader|同名剧', '收起后焦点留组头');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('aggHeader|同名剧', '收起后下键无子行停住');
    await _key(tester, LogicalKeyboardKey.enter);
    await _settle(tester);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel(firstRow, '展开后下到首个版本行');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    _expectLabel('key|5', '聚合行左回键盘记忆格');

    // pad 聚合：左站源栏 ↔ 右网格，卡下追剧钮再下同列。
    final repository2 = _SearchRepository()..boardList = const [_hotBoard];
    await _unmount(tester);
    await tester.pumpWidget(
      _app(
        repository2,
        store,
        SearchPage(store: store, source: _searchSource, query: '剧'),
        form: FormFactor.pad,
      ),
    );
    await _settle(tester);
    // 网格/站源栏键认稳定 id（剧/站源），不认下标：
    // 首格具体哪部随流式到达序定，记下断言往返同格。
    final firstCell = _label;
    expect(firstCell, startsWith('aggGrid|'), reason: 'pad 聚合网格首格落点');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    _expectLabel('rail|', '网格首列左回站源栏选中项（全部）');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, startsWith('rail|'), reason: '站源栏下移');
    expect(_label, isNot('rail|'), reason: '下移到具体站源');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectLabel(firstCell, '站源栏右回网格记忆格（原剧）');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('poster-follow', '卡下进追剧钮');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    _expectLabel(firstCell, '追剧钮上回卡');
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('字母键盘弹窗段表与 ESC 返回还焦输入框', (tester) async {
    _tv(tester);
    final store = await openStore({'transformed': true, 'configLoaded': true});
    await tester.runAsync(() => store.setSearchAggregate(false));
    final repository = _SearchRepository()
      ..boardList = const [_hotBoard]
      ..suggestionList = const ['联想甲', '联想乙'];
    await tester.pumpWidget(
      _app(repository, store, SearchPage(store: store, source: _searchSource)),
    );
    await _settle(tester);
    // 键盘右边缘进正文，上到模式、输入框，OK 打开字母弹窗。
    await _key(tester, LogicalKeyboardKey.arrowRight, times: 6);
    await _key(tester, LogicalKeyboardKey.arrowUp, times: 2);
    expect(_label, isNull, reason: '落输入框');
    await _key(tester, LogicalKeyboardKey.space);
    await _settle(tester);
    _expectLabel('dlg|key|0', '弹窗初始落 A 键');
    await _key(tester, LogicalKeyboardKey.space);
    await _settle(tester);
    await _key(tester, LogicalKeyboardKey.arrowRight, times: 6);
    _expectLabel('dlg|match|0', '弹窗键盘右边缘进联想首条');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectLabel('dlg|match|1', '弹窗联想下移');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    _expectLabel('dlg|key|5', '弹窗联想左回键盘记忆格');
    await _key(tester, LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(find.text('输入剧名拼音首字母，例如 BDZC'), findsNothing);
    expect(_label, isNull, reason: 'ESC 关弹窗还焦输入框');
    expect(
      FocusManager.instance.primaryFocus,
      isNot(isA<FocusScopeNode>()),
      reason: '还焦不是 scope',
    );
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 90)));
}
