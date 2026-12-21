import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:duanju_app/ui/app.dart';
import 'package:duanju_app/ui/terms_page.dart';
import 'package:duanju_app/ui/v3/v3_home.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/pump_until.dart';

String? _label() => FocusManager.instance.primaryFocus?.debugLabel;

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pump();
}

void main() {
  test('TV 发现栅格列数：1920 与 1280 都是 5 列大海报', () {
    // 栅格宽 = 屏宽 - 窄侧栏（7.5% 钳 72–120）- 80 边距。
    expect(V3HomeState.tvDiscoverColumns(1920 - 120 - 80), 5);
    expect(V3HomeState.tvDiscoverColumns(1280 - 96 - 80), 5);
    expect(V3HomeState.tvDiscoverColumns(960 - 72 - 80), 4);
    expect(V3HomeState.tvDiscoverColumns(3840 - 120 - 80), 9);
  });

  testWidgets(
    'TV 发现真实页：顶栏四图标逐格/筛选生效/批量追剧闭环/…菜单/新剧预约胶囊',
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = (await tester.runAsync(
        () => openStore({'remoteReceiverEnabled': false}, null, null, false),
      ))!;
      addTearDown(store.dispose);
      await tester.runAsync(() => store.setAcceptedTerms(termsVersion));
      final repository = FakeRepository()
        ..boardList = const [
          RankingBoard(id: 'hongguo-hot', source: 'hongguo', name: '热播榜'),
          RankingBoard(
            id: 'hongguo-rank:all_subscribe',
            source: 'hongguo',
            name: '预约榜',
            group: 'all',
          ),
        ]
        ..recommended = [
          for (var i = 1; i <= 12; i++)
            Drama(
              id: 'hongguo:d$i',
              source: 'hongguo',
              title: '发现剧$i',
              category: '短剧',
              episodes: i * 10,
              releaseStatus: i.isEven ? 'finished' : 'ongoing',
            ),
        ];
      await tester.pumpWidget(
        DuanjuApp(
          repository: repository,
          store: store,
          television: true,
          touchscreen: false,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));
      expect(_label(), 'nav-explore');
      expect(find.text('发现剧1'), findsWidgets);

      // 顶栏逐格：侧栏右→站源，再右 4 键依次筛选/排行榜/批量/搜索。
      await _key(tester, LogicalKeyboardKey.arrowRight);
      expect(_label(), 'top-source');
      for (final expected in [
        'top-filter',
        'top-ranking',
        'top-batch',
        'top-search',
      ]) {
        await _key(tester, LogicalKeyboardKey.arrowRight);
        expect(_label(), expected);
      }
      // 右端停住不乱跳；左 3 键回筛选。
      await _key(tester, LogicalKeyboardKey.arrowRight);
      expect(_label(), 'top-search');
      for (var i = 0; i < 3; i++) {
        await _key(tester, LogicalKeyboardKey.arrowLeft);
      }
      expect(_label(), 'top-filter');

      // 筛选面板：集数多到少真实重排已加载列表，首图变 120 集剧；
      // 完成关闭后焦点还回筛选钮。
      await _key(tester, LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.text('筛选'), findsOneWidget);
      await tester.tap(find.text('集数多到少'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(_label(), 'top-filter');
      final firstTitle = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data)
          .where((t) => t != null && t.startsWith('发现剧'))
          .first;
      expect(firstTitle, '发现剧12');

      // 批量：右 2 键到批量钮，OK 进批量落首图；OK 选两部，
      // 下键逐行到末行再下进批量底栏，OK 批量追剧闭环退出。
      await _key(tester, LogicalKeyboardKey.arrowRight);
      await _key(tester, LogicalKeyboardKey.arrowRight);
      expect(_label(), 'top-batch');
      await _key(tester, LogicalKeyboardKey.select);
      await pumpUntil(
        tester,
        () => _label() == 'home-grid-first',
        reason: '进批量落栅格首图',
      );
      expect(find.text('已选 0 部'), findsOneWidget);
      await _key(tester, LogicalKeyboardKey.select);
      await tester.pump();
      expect(find.text('已选 1 部'), findsOneWidget);
      await _key(tester, LogicalKeyboardKey.arrowRight);
      await _key(tester, LogicalKeyboardKey.select);
      await tester.pump();
      expect(find.text('已选 2 部'), findsOneWidget);
      // 5 列：下标1 下→6 下→11 下→批量底栏首钮（各 1 键）。
      await _key(tester, LogicalKeyboardKey.arrowDown);
      expect(_label(), 'grid-tile-hongguo:d6');
      await _key(tester, LogicalKeyboardKey.arrowDown);
      expect(_label(), 'grid-tile-hongguo:d1');
      await _key(tester, LogicalKeyboardKey.arrowDown);
      expect(_label(), 'home-batch-follow');
      await _key(tester, LogicalKeyboardKey.select);
      // 批量追剧走真实落盘队列，须给真实异步时间再断言。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();
      expect(store.isFavorite('hongguo:d12'), isTrue);
      expect(store.isFavorite('hongguo:d11'), isTrue);
      expect(find.text('已选 2 部'), findsNothing);
      // 退出批量还焦原卡（下标 11）。
      expect(_label(), 'grid-tile-hongguo:d1');

      // 回首图：上上左；卡下键追剧胶囊、右键更多胶囊、OK 开菜单，
      // ESC 关菜单还焦首图。
      await _key(tester, LogicalKeyboardKey.arrowUp);
      await _key(tester, LogicalKeyboardKey.arrowUp);
      await _key(tester, LogicalKeyboardKey.arrowLeft);
      expect(_label(), 'home-grid-first');
      await _key(tester, LogicalKeyboardKey.arrowDown);
      expect(_label(), 'poster-follow');
      await _key(tester, LogicalKeyboardKey.arrowRight);
      expect(_label(), 'poster-more');
      await _key(tester, LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.text('查看详情'), findsOneWidget);
      expect(find.text('立即播放'), findsOneWidget);
      expect(find.text('取消追剧'), findsOneWidget);
      await _key(tester, LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('查看详情'), findsNothing);
      expect(_label(), 'home-grid-first');

      // 首图上键回分类胶囊，右走至行尾「新剧预约」胶囊可达，
      // 左回分类、下进栅格（分类切换后数据为分类页条目）。
      await _key(tester, LogicalKeyboardKey.arrowUp);
      expect(_label(), startsWith('home-category-'));
      var guard = 0;
      while (_label() != 'home-category-calendar' && guard++ < 10) {
        await _key(tester, LogicalKeyboardKey.arrowRight);
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(_label(), 'home-category-calendar');
      await tester.pumpAndSettle();
      expect(find.text('新剧预约', skipOffstage: false), findsOneWidget);
      await _key(tester, LogicalKeyboardKey.arrowLeft);
      expect(_label(), startsWith('home-category-'));
      expect(_label(), isNot('home-category-calendar'));

      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 1));
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );
}
