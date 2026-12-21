import 'package:duanju_app/stats/watch_stats_page.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/explore/explore_page.dart';
import 'package:duanju_app/ui/modules/modules_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// 301 BACK 直接退统一口径：模块详情持焦、分类页、
/// 统计柱上，遥控形态 BACK 一次退页，不再两段返回
/// （先回分组列/分类列/分段）。浮层关层保留见播放页
/// 与各弹窗用例。
Future<void> _pump(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

Future<void> _openPushed(WidgetTester tester, Widget page) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    AppScope(
      repository: FakeRepository(),
      formFactor: FormFactor.television,
      child: MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              autofocus: true,
              onPressed: () => Navigator.of(
                context,
              ).push(MaterialPageRoute<void>(builder: (_) => page)),
              child: const Text('打开页面'),
            ),
          ),
        ),
      ),
    ),
  );
  await _pump(tester);
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await _pump(tester);
  await _pump(tester);
}

Future<void> _backOnce(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('模块 TV：详情持焦 BACK 一次退页', (tester) async {
    final store = await openStore();
    await _openPushed(tester, ModulesPage(store: store));
    expect(find.byType(ModulesPage), findsOneWidget);
    // 右键进详情区持焦（旧口径此时 BACK 只回分组列）。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await _pump(tester);
    await _backOnce(tester);
    expect(find.byType(ModulesPage), findsNothing, reason: 'BACK 一次退页');
    expect(find.text('打开页面'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('分类页 TV：BACK 一次退页不先回分类列', (tester) async {
    final store = await openStore();
    await _openPushed(
      tester,
      ExplorePage(store: store, initialTabId: 'short_play'),
    );
    expect(find.byType(ExplorePage), findsOneWidget);
    await _pump(tester);
    await _backOnce(tester);
    expect(find.byType(ExplorePage), findsNothing, reason: 'BACK 一次退页');
    expect(find.text('打开页面'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('统计 TV：柱上 BACK 一次退页不先还焦分段', (tester) async {
    final store = await openStore();
    await _openPushed(tester, WatchStatsPage(store: store));
    expect(find.byType(WatchStatsPage), findsOneWidget);
    // 进本月柱区持焦（旧口径此时 BACK 只还焦分段）。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await _pump(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _pump(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await _pump(tester);
    final primary = FocusManager.instance.primaryFocus;
    expect(primary, isNotNull);
    expect(primary, isNot(isA<FocusScopeNode>()), reason: '焦点在柱上');
    await _backOnce(tester);
    expect(find.byType(WatchStatsPage), findsNothing, reason: 'BACK 一次退页');
    expect(find.text('打开页面'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 90)));
}
