import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/calendar/calendar_page.dart';
import 'package:duanju_app/ui/follow/follow_page.dart';
import 'package:duanju_app/ui/settings/settings_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// 豆包第二轮（301 第五路）真实页面逐边用例：
/// 设置 BACK 一次退、虚化滑杆上下移焦左右调值左端回左栏、
/// 追剧首焦与栅格密度、日历移焦不改选中 OK 才切。

Future<void> _pump(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 220));
  await tester.pump();
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await _pump(tester);
}

void _tv(WidgetTester tester, {Size size = const Size(1280, 720)}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Widget _app(FakeRepository repository, LocalStore store, Widget home) =>
    AppScope(
      repository: repository,
      formFactor: FormFactor.television,
      child: MaterialApp(
        theme: ThemeData.dark(),
        home: Shortcuts(
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.select, includeRepeats: false):
                ActivateIntent(),
            SingleActivator(LogicalKeyboardKey.enter, includeRepeats: false):
                ActivateIntent(),
            SingleActivator(LogicalKeyboardKey.space, includeRepeats: false):
                ActivateIntent(),
          },
          child: home,
        ),
      ),
    );

bool _groupFocused(String name) {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return false;
  var found = false;
  context.visitAncestorElements((element) {
    if (element.widget.key == ValueKey('settings-$name')) {
      found = true;
      return false;
    }
    return true;
  });
  return found;
}

bool _onSlider() =>
    FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<Slider>() !=
    null;

class _CalendarRepository extends FakeRepository {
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
    String date(int offset) {
      final value = DateTime.now().add(Duration(days: offset));
      String two(int n) => n.toString().padLeft(2, '0');
      return '${value.year}-${two(value.month)}-${two(value.day)}';
    }

    Drama dated(String id, String title, int offset) => Drama(
      id: 'hongguo:$id',
      source: 'hongguo',
      title: title,
      category: '真人剧',
      episodes: 80,
      onlineDate: date(offset),
    );
    return CatalogPage(
      page == 1
          ? [dated('a', '今日甲', 0), dated('b', '今日乙', 0), dated('c', '即将甲', 2)]
          : const [],
      page: page,
    );
  }
}

void main() {
  testWidgets('设置 BACK 一次直退：详情焦点与搜索焦点都不挪焦', (tester) async {
    _tv(tester);
    final store = await openStore();
    await tester.pumpWidget(
      _app(
        FakeRepository(),
        store,
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                autofocus: true,
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => SettingsPage(store: store),
                  ),
                ),
                child: const Text('打开设置'),
              ),
            ),
          ),
        ),
      ),
    );
    await _pump(tester);
    await _key(tester, LogicalKeyboardKey.enter);
    await _pump(tester);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(_groupFocused('playback'), isTrue, reason: '初始落分组');

    // 右进详情，BACK 一次退整页（不回分组、不落搜索框）。
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_groupFocused('playback'), isFalse, reason: '已进详情');
    final navigator = Navigator.of(tester.element(find.byType(SettingsPage)));
    await navigator.maybePop();
    await _pump(tester);
    await tester.pump(const Duration(milliseconds: 500));
    await _pump(tester);
    expect(find.byType(SettingsPage), findsNothing, reason: 'BACK 一次退页');
    expect(find.text('打开设置'), findsOneWidget);

    // 再进设置，上键落搜索框，BACK 一次退页不弹输入法停留。
    await _key(tester, LogicalKeyboardKey.enter);
    await _pump(tester);
    expect(find.byType(SettingsPage), findsOneWidget);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    await Navigator.of(tester.element(find.byType(SettingsPage))).maybePop();
    await _pump(tester);
    await tester.pump(const Duration(milliseconds: 500));
    await _pump(tester);
    expect(find.byType(SettingsPage), findsNothing, reason: '搜索焦点 BACK 一次退');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('虚化滑杆：上下移焦不调值、左右调值、左端再左回左栏、环不压字', (tester) async {
    _tv(tester);
    final store = await openStore();
    await tester.pumpWidget(
      _app(FakeRepository(), store, SettingsPage(store: store)),
    );
    await _pump(tester);
    await _pump(tester);
    await _key(tester, LogicalKeyboardKey.arrowDown); // 外观
    expect(_groupFocused('appearance'), isTrue);
    await _key(tester, LogicalKeyboardKey.arrowRight); // 进详情
    for (var i = 0; i < 10 && !_onSlider(); i++) {
      await _key(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(_onSlider(), isTrue, reason: '滑杆可达');
    double value() => tester.widget<Slider>(find.byType(Slider)).value;
    expect(value(), 36, reason: '默认 36');

    // 环不压说明文字：滑杆顶边在说明文字底边之下留间距。
    final subtitle = tester.getRect(find.text('数值越大背景越糊，0 为不虚化；默认 36'));
    final sliderRect = tester.getRect(find.byType(Slider));
    expect(
      sliderRect.top - subtitle.bottom,
      greaterThanOrEqualTo(8),
      reason: '焦点环外扩不压上一行文字',
    );

    // 上键移焦不调值（豆包：上键 36→28）。
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(_onSlider(), isFalse, reason: '上键离开滑杆');
    expect(value(), 36, reason: '上键不调值');
    // 下键回滑杆不调值。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_onSlider(), isTrue, reason: '下键回滑杆');
    expect(value(), 36, reason: '下键不调值');

    // 左键逐格调值 36→32→…→0，焦点留在滑杆。
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(value(), 32);
    expect(_onSlider(), isTrue);
    for (var i = 0; i < 8; i++) {
      await _key(tester, LogicalKeyboardKey.arrowLeft);
    }
    expect(value(), 0, reason: '左到最小');
    expect(_onSlider(), isTrue, reason: '到端仍在滑杆');
    // 左端再左回左栏当前分组，不切组、不停死。
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(_onSlider(), isFalse, reason: '左端再左退出滑杆');
    expect(_groupFocused('appearance'), isTrue, reason: '回左栏当前分组');
    expect(value(), 0, reason: '退出不改值');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('追剧页进入首焦落首项，3 项栅格按 TV 卡宽密度', (tester) async {
    _tv(tester, size: const Size(1920, 1080));
    final store = await openStore();
    for (var i = 0; i < 3; i++) {
      await store.toggleFavorite(drama('f$i', title: '追剧剧$i'));
    }
    await tester.pumpWidget(
      _app(
        FakeRepository(),
        store,
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                autofocus: true,
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => FollowPage(store: store),
                  ),
                ),
                child: const Text('打开追剧'),
              ),
            ),
          ),
        ),
      ),
    );
    await _pump(tester);
    await _key(tester, LogicalKeyboardKey.enter);
    await _pump(tester);
    await _pump(tester);
    expect(find.byType(FollowPage), findsOneWidget);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'follow-entry',
      reason: '进页首焦落首项，不等方向键',
    );
    // 1920 宽 TV 卡宽对齐糖葫芦 ~150，不再固定 5 列大卡。
    final grid = tester.widget<SliverGrid>(find.byType(SliverGrid).first);
    final delegate =
        grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
    expect(delegate.crossAxisCount, greaterThan(5), reason: 'TV 栅格密度');
    // 右键逐格走 3 项。
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      isNot('follow-entry'),
      reason: '右键到第二项',
    );
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('追剧空态首焦落可见返回钮', (tester) async {
    _tv(tester);
    final store = await openStore();
    await tester.pumpWidget(
      _app(FakeRepository(), store, FollowPage(store: store)),
    );
    await _pump(tester);
    await _pump(tester);
    expect(find.text('还没有追剧'), findsOneWidget);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'follow-entry',
      reason: '空态首焦有落点',
    );
    expect(find.text('返回'), findsOneWidget, reason: '空态出口可见');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('日历：默认选中首段，移焦不改选中，OK 才切段', (tester) async {
    _tv(tester);
    final store = await openStore();
    for (var i = 0; i < 3; i++) {
      await store.toggleFavorite(drama('m$i', title: '我的追剧$i'));
    }
    await tester.pumpWidget(
      _app(_CalendarRepository(), store, CalendarPage(store: store)),
    );
    for (var i = 0; i < 10; i++) {
      await _pump(tester);
      if (find.text('今日已更新 2 部').evaluate().isNotEmpty) break;
    }
    String? label() => FocusManager.instance.primaryFocus?.debugLabel;
    expect(label(), 'cal|segment|0', reason: '默认落首段胶囊');
    expect(find.text('今日已更新 2 部'), findsOneWidget, reason: '默认选中今日上新');

    // 右移焦点到下一段胶囊：选中与内容不变。
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(label(), 'cal|segment|1', reason: '焦点右移一格');
    expect(find.text('今日已更新 2 部'), findsOneWidget, reason: '移焦不改选中');
    // 下移一格进内容：选中仍不回退/不切换。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(find.text('今日已更新 2 部'), findsOneWidget, reason: '下移不改选中');

    // 回段胶囊 OK 才切到即将上线。
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(label(), 'cal|segment|0', reason: '上回选中段胶囊');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(label(), 'cal|segment|1');
    await _key(tester, LogicalKeyboardKey.enter);
    await _pump(tester);
    expect(find.text('即将上线 1 部'), findsOneWidget, reason: 'OK 才切段');
    expect(label(), 'cal|segment|1', reason: '切段后焦点留胶囊');
  }, timeout: const Timeout(Duration(seconds: 90)));
}
