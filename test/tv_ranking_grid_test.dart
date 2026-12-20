import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/detail/detail_page.dart';
import 'package:duanju_app/ui/ranking/ranking_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// TV 排行榜糖葫芦版式真实页面用例：单行扁平胶囊（全部组
/// 裸名+漫剧/AI 前缀一榜不丢）、6 列海报栅格 TOP 角标与
/// 真实指标、列表/栅格真实切换、栅格逐格六键与还焦。

RankingBoard _board(String group, String groupName, String name) =>
    RankingBoard(
      id: 'hongguo-rank:$group:$name',
      source: 'hongguo',
      name: name,
      group: group,
      groupName: groupName,
    );

class _Repo extends FakeRepository {
  @override
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async {
    RankingItem item(int i) {
      final drama = Drama(
        id: '${board.id}-$i',
        source: 'hongguo',
        title: '${board.groupName}${board.name}剧$i',
        category: '都市',
        episodes: 80,
        score: i == 3 ? '9.0' : '',
        heat: i == 4 ? '5020' : '',
        description: '第$i部简介，真实字段填充列表信息密度。',
      );
      return switch (i) {
        1 => RankingItem(i, drama, metric: '评分9.6', metricType: 'score'),
        2 => RankingItem(i, drama, metric: '125万收藏', metricType: 'collect'),
        _ => RankingItem(i, drama),
      };
    }

    return RankingPage(
      items: [for (var i = 1; i <= 14; i++) item(i)],
      page: page,
      hasMore: false,
      updatedText: '12月20日已更新·基于综合热度排序',
    );
  }
}

_Repo _repo() => _Repo()
  ..boardList = [
    for (final name in [
      '推荐榜',
      '热播榜',
      '臻果榜',
      '预约榜',
      '新剧榜',
      '热搜榜',
      '追更榜',
      '必看榜',
      '收藏榜',
    ])
      _board('all', '全部', name),
    _board('comic', '漫剧', '推荐榜'),
    _board('comic', '漫剧', '热播榜'),
    _board('comic', '漫剧', '新剧榜'),
    _board('comic', '漫剧', '预约榜'),
    _board('ai', 'AI剧', '热播榜'),
    _board('ai', 'AI剧', '新剧榜'),
  ];

Widget _app(_Repo repository, LocalStore store) => AppScope(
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
      child: RankingsPage(store: store),
    ),
  ),
);

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump();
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

void main() {
  testWidgets('TV 单行胶囊一榜不丢、6列栅格角标与真实指标', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = await openStore();
    await tester.pumpWidget(_app(_repo(), store));
    await _settle(tester);

    expect(find.text('红果榜单'), findsOneWidget, reason: '标题站源名+榜单');
    expect(find.text('排行榜'), findsNothing);
    // 单行：全部组裸名 + 漫剧/AI 前缀，无内容组第二行。
    expect(find.text('推荐榜'), findsOneWidget);
    expect(find.text('热播榜'), findsOneWidget);
    expect(find.text('漫剧·推荐榜'), findsOneWidget);
    expect(find.text('AI剧·热播榜'), findsOneWidget, reason: '末尾榜也在单行横滚里');
    expect(find.text('全部'), findsNothing);
    expect(find.text('漫剧'), findsNothing);
    // 说明一行只显接口原文一次。
    expect(find.text('12月20日已更新·基于综合热度排序'), findsOneWidget);
    // TOP 角标配色文案与集数徽标。
    expect(find.text('TOP 1'), findsOneWidget);
    expect(find.text('TOP 2'), findsOneWidget);
    expect(find.text('TOP 3'), findsOneWidget);
    expect(find.text('#4'), findsOneWidget);
    expect(find.text('全80集'), findsWidgets);
    // 真实指标：metric 原文评分/收藏，缺原文回退 score/heat 字段。
    expect(find.text('评分9.6'), findsOneWidget);
    expect(find.text('125万收藏'), findsOneWidget);
    expect(find.text('评分9.0'), findsOneWidget);
    expect(find.text('5020热度'), findsOneWidget);
    // 1280 宽 6 列：第 1-6 张同行，第 7 张下一行同列。
    final first = tester.getTopLeft(find.text('全部推荐榜剧1'));
    final sixth = tester.getTopLeft(find.text('全部推荐榜剧6'));
    final seventh = tester.getTopLeft(find.text('全部推荐榜剧7'));
    expect(sixth.dy, first.dy, reason: '前六张同一行');
    expect(seventh.dy, greaterThan(first.dy), reason: '第七张换行');
    expect(seventh.dx, first.dx, reason: '第七张与第一张同列');
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('TV 栅格逐格六键、追剧切换、进详情返回还焦', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = await openStore();
    await tester.pumpWidget(_app(_repo(), store));
    await _settle(tester);
    expect(_label, 'rank|back');

    await _key(tester, LogicalKeyboardKey.arrowDown, times: 2);
    expect(
      _label,
      'rank|row|hongguo-rank:all:推荐榜|hongguo|hongguo-rank:all:推荐榜-1',
      reason: '下下到首卡',
    );
    await _key(tester, LogicalKeyboardKey.arrowRight, times: 5);
    expect(
      _label,
      'rank|row|hongguo-rank:all:推荐榜|hongguo|hongguo-rank:all:推荐榜-6',
      reason: '右五下到行末卡',
    );
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(
      _label,
      'rank|row|hongguo-rank:all:推荐榜|hongguo|hongguo-rank:all:推荐榜-6',
      reason: '行末右停住不绕行',
    );
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(
      _label,
      'rank|trailing|hongguo-rank:all:推荐榜|hongguo|hongguo-rank:all:推荐榜-6',
      reason: '卡下键进追剧钮',
    );
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(
      _label,
      'rank|row|hongguo-rank:all:推荐榜|hongguo|hongguo-rank:all:推荐榜-12',
      reason: '追剧钮下到同列下一行卡（屏外先滚再落）',
    );
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(
      _label,
      'rank|row|hongguo-rank:all:推荐榜|hongguo|hongguo-rank:all:推荐榜-6',
      reason: '卡上回上一行同列',
    );
    await _key(tester, LogicalKeyboardKey.arrowLeft, times: 5);
    expect(
      _label,
      'rank|row|hongguo-rank:all:推荐榜|hongguo|hongguo-rank:all:推荐榜-1',
    );
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(
      _label,
      'rank|row|hongguo-rank:all:推荐榜|hongguo|hongguo-rank:all:推荐榜-1',
      reason: '行首左停住',
    );

    // 追剧钮空格切换真实落账。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(
      _label,
      'rank|trailing|hongguo-rank:all:推荐榜|hongguo|hongguo-rank:all:推荐榜-1',
    );
    await _key(tester, LogicalKeyboardKey.space);
    await _settle(tester);
    expect(store.favorites, isNotEmpty, reason: '加入追剧真实切换');
    expect(find.text('已追剧'), findsOneWidget);
    expect(
      _label,
      'rank|trailing|hongguo-rank:all:推荐榜|hongguo|hongguo-rank:all:推荐榜-1',
      reason: '切换后保焦',
    );
    await tester.pump(const Duration(seconds: 5));

    // 卡回车进详情，返回后还焦本卡。
    await _key(tester, LogicalKeyboardKey.arrowUp);
    await _key(tester, LogicalKeyboardKey.enter);
    await _settle(tester);
    expect(find.byType(DetailPage), findsOneWidget, reason: '卡 OK 进详情');
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await _settle(tester);
    expect(find.byType(DetailPage), findsNothing);
    expect(
      _label,
      'rank|row|hongguo-rank:all:推荐榜|hongguo|hongguo-rank:all:推荐榜-1',
      reason: '详情返回还焦原卡不跳页首',
    );
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('TV 胶囊横滚到末榜可见、列表栅格真实切换', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = await openStore();
    await tester.pumpWidget(_app(_repo(), store));
    await _settle(tester);

    // 右移 14 下到末榜（AI剧·新剧榜），选中胶囊滚入可见。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    await _key(tester, LogicalKeyboardKey.arrowRight, times: 14);
    await _settle(tester);
    expect(_label, 'rank|board|14');
    expect(find.text('AI剧新剧榜剧1'), findsOneWidget, reason: '落焦即选中切到末榜');
    final chip = tester.getRect(find.text('AI剧·新剧榜'));
    expect(chip.left, greaterThanOrEqualTo(0), reason: '末胶囊滚入可见');
    expect(chip.right, lessThanOrEqualTo(1280), reason: '末胶囊完整可见');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_label, 'rank|board|14', reason: '末胶囊右停住');

    // 切列表：名次行版式（无 TOP 角标、行尾追剧钮常显）。
    await _key(tester, LogicalKeyboardKey.arrowUp);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_label, 'rank|view');
    await _key(tester, LogicalKeyboardKey.space);
    await _settle(tester);
    expect(_label, 'rank|view', reason: '切换后焦点留切换钮');
    expect(find.text('TOP 1'), findsNothing, reason: '列表视图无栅格角标');
    expect(find.text('加入追剧'), findsWidgets, reason: '列表行尾追剧钮常显');
    expect(find.textContaining('真实字段填充列表信息密度'), findsWidgets);
    // 列表段表：下下到首行、右进行尾钮、下同列、左回行。
    await _key(tester, LogicalKeyboardKey.arrowDown, times: 2);
    expect(
      _label,
      'rank|row|hongguo-rank:ai:新剧榜|hongguo|hongguo-rank:ai:新剧榜-1',
    );
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(
      _label,
      'rank|trailing|hongguo-rank:ai:新剧榜|hongguo|hongguo-rank:ai:新剧榜-1',
    );
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(
      _label,
      'rank|trailing|hongguo-rank:ai:新剧榜|hongguo|hongguo-rank:ai:新剧榜-2',
    );
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(
      _label,
      'rank|row|hongguo-rank:ai:新剧榜|hongguo|hongguo-rank:ai:新剧榜-2',
    );
    await _key(tester, LogicalKeyboardKey.arrowUp, times: 2);
    expect(_label, 'rank|board|14', reason: '首行上回选中榜胶囊');

    // 切回栅格。
    await _key(tester, LogicalKeyboardKey.arrowUp);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    await _key(tester, LogicalKeyboardKey.space);
    await _settle(tester);
    expect(find.text('TOP 1'), findsOneWidget, reason: '切回栅格角标恢复');
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 90)));
}
