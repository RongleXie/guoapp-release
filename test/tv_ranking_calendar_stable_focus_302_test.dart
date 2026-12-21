import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/calendar/calendar_page.dart';
import 'package:duanju_app/ui/ranking/ranking_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// 302 G 路：排行榜/日历行锚焦改稳定 id（站源+剧 id）。
/// 整批快照刷新重排时焦点留原剧（行与行尾钮同列），
/// 方向键按当帧序走；原剧消失还焦落原下标相邻剧，
/// 不跳顶部首行。真实页面、TV 六键。

Widget _app(FakeRepository repository, LocalStore store, Widget page) =>
    AppScope(
      repository: repository,
      formFactor: FormFactor.television,
      child: MaterialApp(
        home: Shortcuts(
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.enter, includeRepeats: false):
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

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 60));
  await tester.pump();
}

String? get _label => FocusManager.instance.primaryFocus?.debugLabel;

const _titles = {'a': '甲剧', 'b': '乙剧', 'c': '丙剧', 'd': '丁剧'};

Drama _drama(String id, {String heat = '', String onlineDate = ''}) => Drama(
  id: 'hongguo:$id',
  source: 'hongguo',
  title: _titles[id]!,
  category: '真人剧',
  episodes: 80,
  heat: heat,
  onlineDate: onlineDate,
);

/// 排行榜假仓储：order 可变，刷新整批按新序回（模拟
/// 快照重排/原剧下榜消失）。
class _RankingRepository extends FakeRepository {
  List<String> order = ['a', 'b', 'c', 'd'];

  @override
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async => RankingPage(
    items: [
      for (var i = 0; i < order.length; i++)
        RankingItem(i + 1, _drama(order[i])),
    ],
    page: page,
  );
}

String _today() {
  final now = DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${now.year}-${two(now.month)}-${two(now.day)}';
}

/// 日历假仓储：今日段按热度排序，heats 可变模拟刷新
/// 整批重排；ids 可变模拟原剧消失。
class _CalendarRepository extends FakeRepository {
  List<String> ids = ['a', 'b', 'c', 'd'];
  Map<String, String> heats = {'a': '400', 'b': '300', 'c': '200', 'd': '100'};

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
  }) async => CatalogPage(
    page == 1
        ? [
            for (final id in ids)
              _drama(id, heat: heats[id] ?? '', onlineDate: _today()),
          ]
        : const [],
    page: page,
  );
}

void main() {
  testWidgets('排行榜刷新重排焦点留原剧行尾钮，原剧消失落相邻不跳顶部', (tester) async {
    _tv(tester);
    final repository = _RankingRepository()
      ..boardList = const [
        RankingBoard(
          id: 'hongguo-rank:all:热播',
          source: 'hongguo',
          name: '热播',
          group: 'all',
          groupName: '全部',
        ),
      ];
    final store = await openStore();
    await tester.pumpWidget(
      _app(repository, store, RankingsPage(store: store)),
    );
    await _settle(tester);
    expect(_label, 'rank|back');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(
      _label,
      'rank|row|hongguo-rank:all:热播|hongguo|hongguo:a',
      reason: '下下到首卡甲剧',
    );
    await _key(tester, LogicalKeyboardKey.arrowRight);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(
      _label,
      'rank|trailing|hongguo-rank:all:热播|hongguo|hongguo:b',
      reason: '乙剧卡下键进追剧钮',
    );

    // 整批刷新逆序重排：乙剧下标 1→2，焦点仍在乙剧钮，
    // 不串到占住原下标的丙剧。
    repository.order = ['d', 'c', 'b', 'a'];
    await tester.tap(find.byTooltip('刷新'));
    await _settle(tester);
    expect(find.text('丁剧'), findsOneWidget, reason: '新批已上屏');
    expect(
      _label,
      'rank|trailing|hongguo-rank:all:热播|hongguo|hongguo:b',
      reason: '重排后焦点留乙剧追剧钮',
    );
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(
      _label,
      'rank|row|hongguo-rank:all:热播|hongguo|hongguo:b',
      reason: '钮左回乙剧卡',
    );
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(
      _label,
      'rank|row|hongguo-rank:all:热播|hongguo|hongguo:a',
      reason: '右键落当帧相邻甲剧（新序末位）',
    );

    // 原剧消失：甲/乙下榜，只剩丁/丙，还焦落原下标
    // 钳制的相邻丙剧，不跳顶部丁剧。
    repository.order = ['d', 'c'];
    await tester.tap(find.byTooltip('刷新'));
    await _settle(tester);
    await _settle(tester);
    expect(find.text('甲剧'), findsNothing, reason: '甲剧已下榜');
    expect(
      _label,
      'rank|row|hongguo-rank:all:热播|hongguo|hongguo:c',
      reason: '原剧消失落相邻丙剧不跳顶部',
    );
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('日历刷新重排焦点留原剧行尾钮，原剧消失落相邻不跳顶部', (tester) async {
    _tv(tester);
    final repository = _CalendarRepository();
    final store = await openStore();
    await tester.pumpWidget(
      _app(repository, store, CalendarPage(store: store)),
    );
    await _settle(tester);
    expect(_label, 'cal|segment|0', reason: '入口落今日段胶囊');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'cal|row|today|hongguo|hongguo:a', reason: '段下到首行甲剧');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_label, 'cal|trailing|today|hongguo|hongguo:b', reason: '乙剧行右进追剧钮');

    // 整批刷新热度逆序：乙剧下标 1→2，焦点仍在乙剧钮。
    repository.heats = {'a': '100', 'b': '200', 'c': '300', 'd': '400'};
    await tester.tap(find.byTooltip('刷新'));
    await _settle(tester);
    expect(
      _label,
      'cal|trailing|today|hongguo|hongguo:b',
      reason: '重排后焦点留乙剧追剧钮',
    );
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(_label, 'cal|row|today|hongguo|hongguo:b', reason: '钮左回乙剧行');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(
      _label,
      'cal|row|today|hongguo|hongguo:a',
      reason: '下键落当帧相邻甲剧（新序末行）',
    );

    // 原剧消失：甲/乙不再上新，只剩丁/丙，还焦落相邻
    // 丙剧，不跳顶部丁剧/段胶囊。
    repository.ids = ['d', 'c'];
    await tester.tap(find.byTooltip('刷新'));
    await _settle(tester);
    await _settle(tester);
    expect(find.text('甲剧'), findsNothing, reason: '甲剧已消失');
    expect(_label, 'cal|row|today|hongguo|hongguo:c', reason: '原剧消失落相邻丙剧不跳顶部');
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 90)));
}
