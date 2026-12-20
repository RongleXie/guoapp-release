import 'dart:async';

import 'package:duanju_app/content_translation.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/drama_details.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/detail/television_detail.dart';
import 'package:duanju_app/ui/player/episode_order.dart';
import 'package:duanju_app/ui/widgets/status_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

Drama _drama(String key, {String? title}) => Drama(
  id: 'hongguo:$key',
  source: 'hongguo',
  title: title ?? '测试剧$key',
  description:
      '这是一段足够长的简介，用来验证左栏简介卡截断、展开简介入口与'
          '弹窗还焦。' *
      6,
  category: '都市',
  score: '8.5',
  views: '700849',
  onlineDate: '2024-01-01',
  vip: false,
  episodes: 80,
  tags: const ['甜宠', '逆袭', '都市', '爽剧', '豪门', '复仇'],
);

List<Episode> _episodes(int count) => [
  for (var number = 1; number <= count; number++)
    Episode({'currentEpisode': number}, number),
];

/// 详情加载门控：complete 前集数一直为空，验证加载期导航
/// 不被数据到达重置（287 审计 P0 时序）。
class _GatedRepository extends FakeRepository {
  final gate = Completer<void>();

  @override
  Future<DramaDetail> detail(Drama drama) async {
    await gate.future;
    return super.detail(drama);
  }

  // 封面保持加载中：假仓储 cover 抛错会在数据到达触发
  // 海报重试时变成未处理异步错误，与焦点时序无关。
  @override
  Future<CoverAsset> cover(Drama drama, {bool force = false}) =>
      Completer<CoverAsset>().future;
}

class _Harness {
  _Harness(
    this.key,
    this.details,
    this.store,
    this.drama,
    this.events,
    this.navigatorKey, {
    this.gate,
  });
  final Completer<void>? gate;
  final GlobalKey<TelevisionDetailState> key;
  final DramaDetails details;
  final LocalStore store;
  final Drama drama;
  final List<String> events;
  final GlobalKey<NavigatorState> navigatorKey;
  TelevisionDetailState get state => key.currentState!;
}

Future<void> _pump(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 220));
  await tester.pump();
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await _pump(tester);
}

/// 连按 [count] 次同一方向键（边表用例断言按键次数用）。
Future<void> _keys(
  WidgetTester tester,
  LogicalKeyboardKey key,
  int count,
) async {
  for (var i = 0; i < count; i++) {
    await _key(tester, key);
  }
}

/// 装配最小 TelevisionDetail：假仓储供集数、内存 store、status 仿
/// detail_page（加载中 loading、失败带重试钮不 autofocus）。
/// fullActions 时顶栏四功能钮+底栏下载钮齐全。
Future<_Harness> _open(
  WidgetTester tester, {
  Size size = const Size(1280, 720),
  int count = 80,
  bool fail = false,
  int? watchEpisode,
  bool withSeasons = false,
  bool withLines = false,
  bool fullActions = false,
  bool navigator = false,
  bool gated = false,
  bool unavailable = false,
  ValueNotifier<bool>? reviewsToggle,
  ValueNotifier<bool>? downloadToggle,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final store = await openStore();
  final drama = _drama('a', title: '这是一个很长很长的测试剧标题用来验证两行省略效果');
  if (watchEpisode != null) {
    await store.saveWatch(watching(drama, episode: watchEpisode));
  }
  final repository = gated ? _GatedRepository() : FakeRepository();
  final episodes = _episodes(count);
  repository.details[drama.id] = DramaDetail(
    drama,
    episodes,
    playLines: withLines
        ? [
            PlayLine(id: 'l1', name: '线路一', episodes: episodes),
            PlayLine(id: 'l2', name: '线路二', episodes: episodes),
          ]
        : const [],
    lineId: withLines ? 'l1' : '',
  );
  final season2 = _drama('b', title: '测试剧第二季');
  if (withSeasons) {
    repository.details[season2.id] = DramaDetail(season2, _episodes(50));
    repository.seasonLists[drama.id] = [
      DramaSeason(number: 1, drama: drama),
      DramaSeason(number: 2, drama: season2),
    ];
    repository.seasonLists[season2.id] = repository.seasonLists[drama.id]!;
  }
  if (fail) repository.detailFailure = '站源超时';
  final details = DramaDetails(repository, store, drama);
  addTearDown(details.dispose);
  final key = GlobalKey<TelevisionDetailState>();
  final navigatorKey = GlobalKey<NavigatorState>();
  final events = <String>[];

  Widget detailPage() => Scaffold(
    body: ListenableBuilder(
      listenable: Listenable.merge([
        details,
        store,
        EpisodeOrder.reversed,
        ?reviewsToggle,
        ?downloadToggle,
      ]),
      builder: (context, _) => TelevisionDetail(
        key: key,
        details: details,
        store: store,
        status: details.loading
            ? StatusView.loading(key: const ValueKey('loading'))
            : StatusView(
                key: const ValueKey('error'),
                title: unavailable ? '剧集已下架或不存在' : '剧集信息暂时不可用',
                message: details.error,
                icon: Icons.error_outline_rounded,
                action: unavailable ? null : '重试',
                onAction: unavailable ? null : details.load,
              ),
        onResume: details.episodes.isEmpty ? null : () => events.add('resume'),
        onEpisode: (index) => events.add('episode:$index'),
        onSeason: (season) => unawaited(details.selectSeason(season)),
        onLine: details.selectLine,
        onDescription: () => events.add('description'),
        onOtherFollows: fullActions ? () => events.add('other') : null,
        onReviews: reviewsToggle != null
            ? (reviewsToggle.value ? () => events.add('reviews') : null)
            : fullActions
            ? () => events.add('reviews')
            : null,
        onDownload: downloadToggle != null
            ? (downloadToggle.value ? () => events.add('download') : null)
            : fullActions
            ? () => events.add('download')
            : null,
        onSwitchSource: fullActions ? () => events.add('switch') : null,
        onRelated: fullActions ? () => events.add('related') : null,
      ),
    ),
  );

  await tester.pumpWidget(
    AppScope(
      repository: repository,
      formFactor: FormFactor.television,
      child: MaterialApp(
        navigatorKey: navigatorKey,
        theme: ThemeData.dark(),
        home: navigator
            ? Scaffold(
                body: Center(
                  child: ElevatedButton(
                    autofocus: true,
                    onPressed: () => navigatorKey.currentState!.push(
                      MaterialPageRoute<void>(builder: (_) => detailPage()),
                    ),
                    child: const Text('打开详情'),
                  ),
                ),
              )
            : detailPage(),
      ),
    ),
  );
  if (navigator) {
    await tester.tap(find.text('打开详情'));
    await _pump(tester);
  }
  await _pump(tester);
  await _pump(tester);
  return _Harness(
    key,
    details,
    store,
    drama,
    events,
    navigatorKey,
    gate: repository is _GatedRepository ? repository.gate : null,
  );
}

void main() {
  setUp(EpisodeOrder.reset);
  tearDown(EpisodeOrder.reset);

  test('左栏宽/列数/可见行数纯函数钳制（8 列固定）', () {
    expect(tvDetailLeftWidth(960), 336);
    expect(tvDetailLeftWidth(1280), 448);
    expect(tvDetailLeftWidth(1920), 540);
    expect(tvDetailLeftWidth(600), 270);
    // 1280 右栏 703、1920 右栏 1227 恒 8 列；960 右栏 519 钳 6。
    expect(tvDetailColumns(703), 8);
    expect(tvDetailColumns(1227), 8);
    expect(tvDetailColumns(519), 6);
    expect(tvDetailColumns(300), 6);
    expect(tvDetailVisibleRows(254), 3);
    expect(tvDetailVisibleRows(152, 52), 2);
    expect(tvDetailVisibleRows(62), 1);
    expect(tvDetailVisibleRows(0), 1);
  });

  testWidgets('Haw 版式：顶栏/左栏/季卡/区间/底栏齐全，三档尺寸不溢出', (tester) async {
    final small = await _open(
      tester,
      size: const Size(960, 540),
      watchEpisode: 35,
      withSeasons: true,
      withLines: true,
      fullActions: true,
    );
    expect(tester.takeException(), isNull);
    expect(small.state.debugColumns, 6);
    expect(small.state.debugVisibleRows, 2);

    final large = await _open(
      tester,
      size: const Size(1280, 720),
      watchEpisode: 35,
      withSeasons: true,
      withLines: true,
      fullActions: true,
    );
    expect(tester.takeException(), isNull);
    expect(large.state.debugColumns, 8);
    expect(large.state.debugVisibleRows, 3);
    // 顶栏功能钮、左栏徽标/标签/播放量/追剧/简介卡。
    expect(find.text('换源播放'), findsOneWidget);
    expect(find.text('相关作品'), findsOneWidget);
    expect(find.text('剧评'), findsOneWidget);
    expect(find.text('为其他用户追剧'), findsOneWidget);
    expect(find.text('免费'), findsOneWidget);
    expect(find.text('共80集'), findsOneWidget);
    expect(find.text('播放 70.1万'), findsOneWidget);
    expect(find.text('追剧'), findsOneWidget);
    expect(find.text('展开简介'), findsOneWidget);
    // 季卡面板：当前季标当前/正在浏览，另一季显剧名。
    expect(find.text('系列多季'), findsOneWidget);
    expect(find.text('共2季'), findsOneWidget);
    expect(find.text('第1季'), findsOneWidget);
    expect(find.text('当前'), findsOneWidget);
    expect(find.text('正在浏览'), findsOneWidget);
    expect(find.text('测试剧第二季'), findsWidgets);
    // 选集标题+区间+底栏。
    expect(find.text('选集 · 全80集'), findsOneWidget);
    expect(find.text('第 1–50 集'), findsOneWidget);
    expect(find.text('继续播放 第 35 集'), findsOneWidget);
    expect(find.bySemanticsLabel('下载选集'), findsOneWidget);
    expect(find.bySemanticsLabel('返回'), findsOneWidget);

    final huge = await _open(
      tester,
      size: const Size(1920, 1080),
      watchEpisode: 35,
      withSeasons: true,
      withLines: true,
      fullActions: true,
    );
    expect(tester.takeException(), isNull);
    expect(huge.state.debugColumns, 8);
    expect(huge.state.debugVisibleRows, 7);
  });

  testWidgets('无数据隐藏：无季/无线路/无功能钮/无下载不留假钮，播放整宽', (tester) async {
    final harness = await _open(tester, count: 30);
    expect(find.text('系列多季'), findsNothing);
    expect(find.text('线路'), findsNothing);
    expect(find.text('换源播放'), findsNothing);
    expect(find.bySemanticsLabel('下载选集'), findsNothing);
    expect(find.text('立即播放'), findsOneWidget);
    // 30 集不超区间，无区间行；上键直达网格。
    expect(find.textContaining('第 1–'), findsNothing);
    expect(harness.state.debugFocusId, 'bottom:play');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugZone, 'grid');
    expect(harness.state.debugCellIndex, 0);
  });

  testWidgets('进页落底栏播放，上进网格当前集，逐格走与区链上行', (tester) async {
    final harness = await _open(tester, watchEpisode: 35);
    expect(harness.state.debugFocusId, 'bottom:play');
    expect(
      FocusManager.instance.primaryFocus,
      isNot(isA<FocusScopeNode>()),
      reason: '主体应持有焦点',
    );
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'bottom:play', reason: '底栏下停住');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(
      harness.state.debugFocusId,
      'left:description',
      reason: '无下载左键续左栏简介',
    );
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'bottom:play', reason: '简介下回播放');

    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugZone, 'grid');
    expect(harness.state.debugCellIndex, 34, reason: '落续播集');
    // 左右线性逐集跨行往返，行首左键回上一行末集不踢左栏。
    for (var i = 0; i < 4; i++) {
      await _key(tester, LogicalKeyboardKey.arrowLeft);
    }
    expect(harness.state.debugCellIndex, 30);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugZone, 'grid');
    expect(harness.state.debugCellIndex, 29);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugCellIndex, 30);

    // 上行区链：网格行内上移→区间→排序→顶栏返回（无功能钮）。
    for (var i = 0; i < 4; i++) {
      await _key(tester, LogicalKeyboardKey.arrowUp);
    }
    expect(harness.state.debugZone, 'ranges');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugZone, 'order');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugFocusId, 'top:back');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugFocusId, 'top:back', reason: '顶栏上停住');
    // 顶栏返回下→左栏追剧，下→简介卡，下→底栏播放。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'left:follow');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'left:description');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'bottom:play');
  });

  testWidgets('左栏/底栏/顶栏功能钮全路径：下载与播放互达，功能钮逐个走', (tester) async {
    final harness = await _open(
      tester,
      watchEpisode: 35,
      fullActions: true,
    );
    // 底栏：播放左→下载，下载上→左栏末钮（简介卡），
    // 简介卡下→下载（左栏末下优先下载钮）。
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugFocusId, 'bottom:download');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(
      harness.state.debugFocusId,
      'left:description',
      reason: '下载左键续左栏简介',
    );
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'bottom:download');
    await _key(tester, LogicalKeyboardKey.enter);
    expect(harness.events, contains('download'));
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugFocusId, 'bottom:play');

    // 左栏右键跨栏落右栏记忆区（网格），展示首集左键回左栏。
    harness.state.focusEpisode(0);
    await _pump(tester);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugFocusId, 'left:follow');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugFocusId, 'left:follow', reason: '左栏左停住');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugZone, 'grid', reason: '右键恢复记忆区');

    // 顶栏功能钮：排序上→换源，右逐个走，边缘停，OK 触发，
    // 功能钮下→右栏记忆区。
    for (var i = 0; i < 3; i++) {
      await _key(tester, LogicalKeyboardKey.arrowUp);
    }
    expect(harness.state.debugFocusId, 'top:switchSource');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugFocusId, 'top:related');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugFocusId, 'top:reviews');
    await _key(tester, LogicalKeyboardKey.enter);
    expect(harness.events, contains('reviews'));
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugFocusId, 'top:other');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugFocusId, 'top:other', reason: '右边缘停');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugZone, 'order', reason: '功能钮下回记忆区');
    // 排序左键回左栏，OK 切倒序。
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugZone, 'left');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugZone, 'order');
    await _key(tester, LogicalKeyboardKey.enter);
    expect(EpisodeOrder.reversed.value, isTrue);
    await _key(tester, LogicalKeyboardKey.enter);
    expect(EpisodeOrder.reversed.value, isFalse);
  });

  testWidgets('区间切换：左右切区间同步游标，OK 进网格，组末下跨区间到底栏', (tester) async {
    final harness = await _open(tester, watchEpisode: 35);
    await _key(tester, LogicalKeyboardKey.arrowUp); // 网格 34
    for (var i = 0; i < 5; i++) {
      await _key(tester, LogicalKeyboardKey.arrowUp);
    }
    expect(harness.state.debugZone, 'ranges');
    expect(harness.state.debugRange, 0);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugRange, 1);
    expect(find.text('第 51–80 集'), findsOneWidget);
    expect(harness.state.debugCellIndex, 50, reason: '非续播区间落组首');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugRange, 1, reason: '末区间右停住');
    await _key(tester, LogicalKeyboardKey.enter);
    expect(harness.state.debugZone, 'grid', reason: '区间 OK 进网格');
    expect(harness.state.debugCellIndex, 50);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugZone, 'ranges');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugRange, 0);
    expect(harness.state.debugCellIndex, 34, reason: '续播区间落续播集');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugZone, 'left', reason: '首区间左回左栏');

    // 组末行下跨区间同列；最后一集行下到底栏播放。
    harness.state.focusEpisode(49);
    await _pump(tester);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugCellIndex, 51, reason: '下跨下一区间同列');
    harness.state.focusEpisode(79);
    await _pump(tester);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'bottom:play');
    // ep50/ep51 左右往返（区间界线性）。
    harness.state.focusEpisode(49);
    await _pump(tester);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugCellIndex, 50);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugCellIndex, 49);
  });

  testWidgets('季卡/线路区链：逐格走、OK 换季换线、记忆区恢复', (tester) async {
    final harness = await _open(
      tester,
      watchEpisode: 35,
      withSeasons: true,
      withLines: true,
      fullActions: true,
    );
    await _key(tester, LogicalKeyboardKey.arrowUp); // 网格
    for (var i = 0; i < 5; i++) {
      await _key(tester, LogicalKeyboardKey.arrowUp);
    }
    expect(harness.state.debugZone, 'ranges');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugZone, 'lines');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    await _key(tester, LogicalKeyboardKey.enter);
    await _pump(tester);
    expect(harness.details.lineId, 'l2');
    expect(harness.state.debugZone, 'lines', reason: '切线后仍在线路区');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugZone, 'left', reason: '线路首项左回左栏');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugZone, 'lines', reason: '记忆区恢复');

    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugZone, 'order');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugZone, 'seasons');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugFocusId, 'top:switchSource');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugZone, 'seasons', reason: '功能钮下回记忆区');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    await _key(tester, LogicalKeyboardKey.enter); // 换到第二季
    await _pump(tester);
    await _pump(tester);
    expect(harness.details.episodes, hasLength(50));
    expect(harness.state.debugZone, 'seasons', reason: '换季不瞬移');
    expect(find.text('正在浏览'), findsOneWidget);
    // 第二季 50 集无区间/线路：季卡下→排序→网格。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugZone, 'order');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugZone, 'grid');
  });

  testWidgets('返回一次直接退页（任意分区）与顶栏返回钮直出', (tester) async {
    // 网格分区 BACK 一次退，不先挪焦点回播放钮（豆包 P1-1）。
    final harness = await _open(tester, watchEpisode: 35, navigator: true);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugZone, 'grid');
    await harness.navigatorKey.currentState!.maybePop();
    await _pump(tester);
    expect(find.text('打开详情'), findsOneWidget, reason: '网格 BACK 一次退');
    await tester.pump(const Duration(milliseconds: 500));

    // 左栏分区同样一次退。
    await tester.tap(find.text('打开详情'));
    await _pump(tester);
    await _pump(tester);
    harness.state.focusEpisode(0);
    await _pump(tester);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugZone, 'left');
    await harness.navigatorKey.currentState!.maybePop();
    await _pump(tester);
    expect(find.text('打开详情'), findsOneWidget, reason: '左栏 BACK 一次退');
    await tester.pump(const Duration(milliseconds: 500));

    // 顶栏返回钮 OK 同口径直出。
    await tester.tap(find.text('打开详情'));
    await _pump(tester);
    await _pump(tester);
    await tester.tap(find.bySemanticsLabel('返回'));
    await _pump(tester);
    await _pump(tester);
    expect(find.text('打开详情'), findsOneWidget, reason: '返回钮直出');
  });

  testWidgets('空集失败：播放 OK 转重试，重试四向逃逸，左栏照常', (tester) async {
    final harness = await _open(tester, fail: true);
    expect(find.text('重试'), findsOneWidget);
    expect(harness.state.debugFocusId, 'bottom:play');
    expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()));

    await _key(tester, LogicalKeyboardKey.enter);
    expect(harness.state.debugZone, 'status', reason: '未 ready 播放转重试');
    final retryFocus = Focus.of(tester.element(find.text('重试')));
    expect(retryFocus.hasFocus, isTrue);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugFocusId, 'left:follow');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugZone, 'status', reason: '左栏右键直达重试');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'bottom:play');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugZone, 'status', reason: '播放上回重试');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugFocusId, 'top:back', reason: '重试上回顶栏');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'left:follow');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'left:description');
  });

  testWidgets('下架无重试：底栏有焦点，返回一次直接退', (tester) async {
    final harness = await _open(
      tester,
      fail: true,
      unavailable: true,
      navigator: true,
    );
    expect(find.text('剧集已下架或不存在'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()));
    await _key(tester, LogicalKeyboardKey.enter);
    expect(harness.state.debugFocusId, 'bottom:play', reason: '无重试停底栏');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugZone, 'left', reason: '无落点上回左栏');
    await harness.navigatorKey.currentState!.maybePop();
    await _pump(tester);
    expect(find.text('打开详情'), findsOneWidget, reason: '未 ready BACK 一次退');
  });

  testWidgets('倒序：区间标签与网格方向翻转，展示首集左回左栏', (tester) async {
    EpisodeOrder.reversed.value = true;
    final harness = await _open(tester, watchEpisode: 35);
    expect(find.text('第 50–1 集'), findsOneWidget);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugCellIndex, 34, reason: '倒序仍落续播集');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugCellIndex, 35, reason: '展示左移=集号+1');
    // 区间展示首集（第 50 集）左键线性跨区间到第 51 集，
    // 不踢左栏；全表展示首集是第 80 集，其左键才回左栏。
    harness.state.focusEpisode(49);
    await _pump(tester);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugZone, 'grid', reason: '区间首集左跨区间');
    expect(harness.state.debugCellIndex, 50);
    harness.state.focusEpisode(79);
    await _pump(tester);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugZone, 'left', reason: '展示首集左回左栏');
  });

  testWidgets('focusEpisode/focusPlay 与单集区链', (tester) async {
    final harness = await _open(tester, watchEpisode: 35);
    harness.state.focusEpisode(50);
    await _pump(tester);
    expect(harness.state.debugZone, 'grid');
    expect(harness.state.debugCellIndex, 50);
    harness.state.focusPlay();
    await _pump(tester);
    expect(harness.state.debugFocusId, 'bottom:play');

    final single = await _open(tester, count: 1);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(single.state.debugZone, 'grid');
    expect(single.state.debugCellIndex, 0);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(single.state.debugFocusId, 'bottom:play', reason: '单集下到底栏');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(single.state.debugZone, 'left');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(single.state.debugZone, 'grid', reason: '记忆区恢复网格');
  });

  testWidgets('点按：集数直达播放、追剧切换、简介卡、下载钮同一游标', (tester) async {
    final harness = await _open(tester, watchEpisode: 35, fullActions: true);
    await tester.tap(find.text('36'));
    await _pump(tester);
    expect(harness.events, contains('episode:35'));
    expect(harness.state.debugCellIndex, 35);

    await tester.tap(find.text('追剧'));
    await _pump(tester);
    expect(harness.store.isFavorite(harness.drama.id), isTrue);
    expect(find.text('已追剧'), findsOneWidget);
    expect(harness.state.debugFocusId, 'left:follow');

    await tester.tap(find.text('展开简介'));
    await _pump(tester);
    expect(harness.events, contains('description'));
    expect(harness.state.debugFocusId, 'left:description');
    harness.state.refocus();
    await _pump(tester);
    expect(harness.state.debugFocusId, 'left:description', reason: '弹窗还焦本卡');

    await tester.tap(find.bySemanticsLabel('下载选集'));
    await _pump(tester);
    expect(harness.events, contains('download'));
    expect(harness.state.debugFocusId, 'bottom:download');
  });

  testWidgets('更新已读：左栏露出、OK 标读后消失且焦点落最近存活项', (tester) async {
    final harness = await _open(tester);
    expect(find.textContaining('标为已读'), findsNothing);
    await harness.store.toggleFavorite(harness.drama);
    await harness.store.refreshDrama(
      Drama(
        id: harness.drama.id,
        source: harness.drama.source,
        title: harness.drama.title,
        episodes: 83,
      ),
    );
    await _pump(tester);
    expect(find.textContaining('标为已读'), findsOneWidget);
    harness.state.focusEpisode(0);
    await _pump(tester);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugFocusId, 'left:follow');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'left:update');
    await _key(tester, LogicalKeyboardKey.enter);
    await _pump(tester);
    await _pump(tester);
    expect(find.textContaining('标为已读'), findsNothing);
    expect(harness.state.debugFocusId, 'left:description', reason: '消失落最近存活项');
  });

  testWidgets('豆包301 左栏全路径：底栏左端续简介，已追剧下键不跳简介', (
    tester,
  ) async {
    // 有下载钮：播放左→下载，下载再左→简介卡（不装死），
    // 简介上→追剧，追剧下→简介，简介下→下载，下载右→播放。
    final harness = await _open(tester, watchEpisode: 35, fullActions: true);
    expect(harness.state.debugFocusId, 'bottom:play');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugFocusId, 'bottom:download', reason: '1键');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugFocusId, 'left:description', reason: '2键到简介');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugFocusId, 'left:follow');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'left:description', reason: '下键不跳简介');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'bottom:download');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugFocusId, 'bottom:play');

    // 已追剧+更新已读组合：追剧下→更新已读→简介→下载，
    // 逐项不跳（P2-4 条件钮组合）。
    await harness.store.toggleFavorite(harness.drama);
    await harness.store.refreshDrama(
      Drama(
        id: harness.drama.id,
        source: harness.drama.source,
        title: harness.drama.title,
        episodes: 83,
      ),
    );
    await _pump(tester);
    expect(find.text('已追剧'), findsOneWidget);
    expect(find.textContaining('标为已读'), findsOneWidget);
    await _keys(tester, LogicalKeyboardKey.arrowLeft, 2);
    expect(harness.state.debugFocusId, 'left:description');
    await _keys(tester, LogicalKeyboardKey.arrowUp, 2);
    expect(harness.state.debugFocusId, 'left:follow', reason: '已追剧钮');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'left:update');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'left:description', reason: '不跳简介');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'bottom:download');
  });

  testWidgets('豆包301 无下载钮：播放左键直达简介卡不装死', (tester) async {
    final harness = await _open(tester, watchEpisode: 35);
    expect(harness.state.debugFocusId, 'bottom:play');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugFocusId, 'left:description', reason: '1键到简介');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugFocusId, 'left:follow');
    await _keys(tester, LogicalKeyboardKey.arrowDown, 2);
    expect(harness.state.debugFocusId, 'bottom:play', reason: '简介下回播放');
  });

  testWidgets('条件钮异步插入/消失不变身：剧评与下载认 id', (tester) async {
    final reviews = ValueNotifier(false);
    final download = ValueNotifier(false);
    addTearDown(reviews.dispose);
    addTearDown(download.dispose);
    final harness = await _open(
      tester,
      reviewsToggle: reviews,
      downloadToggle: download,
    );
    // 下载钮插入：焦点仍在播放；左移下载后消失，落回播放。
    expect(harness.state.debugFocusId, 'bottom:play');
    download.value = true;
    await _pump(tester);
    expect(harness.state.debugFocusId, 'bottom:play', reason: '插入不换标签');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugFocusId, 'bottom:download');
    download.value = false;
    await _pump(tester);
    expect(harness.state.debugFocusId, 'bottom:play', reason: '消失落播放');

    // 剧评钮插入：顶栏返回焦点不变；右移剧评后消失，落回返回。
    harness.state.focusEpisode(0);
    await _pump(tester);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugFocusId, 'top:back');
    reviews.value = true;
    await _pump(tester);
    expect(harness.state.debugFocusId, 'top:back');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugFocusId, 'top:reviews');
    reviews.value = false;
    await _pump(tester);
    expect(harness.state.debugFocusId, 'top:back');
  });

  testWidgets('加载期已导航：集数到达保留游标，就绪落焦不抢', (tester) async {
    final harness = await _open(tester, gated: true, watchEpisode: 35);
    expect(harness.details.episodes, isEmpty, reason: '加载中');
    expect(harness.state.debugFocusId, 'bottom:play');
    expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()));
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugFocusId, 'left:follow', reason: '加载期上回左栏');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'left:description');
    harness.gate!.complete();
    await tester.pump();
    await tester.pump();
    expect(harness.details.episodes, hasLength(80));
    expect(harness.state.debugFocusId, 'left:description', reason: '数据到达不重置');
    harness.state.focusPlayIfIdle();
    await _pump(tester);
    expect(harness.state.debugFocusId, 'left:description', reason: '不抢已导航游标');
  });

  testWidgets('长按右键加速逐集；被弹窗遮盖松手后不空转', (tester) async {
    final harness = await _open(tester, watchEpisode: 35, navigator: true);
    harness.state.focusEpisode(0);
    await _pump(tester);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugZone, 'left');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 700));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await _pump(tester);
    expect(harness.state.debugCellIndex, greaterThan(0), reason: '长按跨栏逐集');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 650));
    final context = tester.element(find.byType(TelevisionDetail));
    unawaited(
      showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(content: Text('遮盖弹窗')),
      ),
    );
    await _pump(tester);
    final atCover = harness.state.debugCellIndex;
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 900));
    expect(harness.state.debugCellIndex, atCover, reason: '遮盖期不空转步进');
    harness.navigatorKey.currentState!.pop();
    await _pump(tester);
    await tester.pump(const Duration(milliseconds: 600));
    expect(harness.state.debugCellIndex, atCover, reason: '松手已清长按');
  });

  testWidgets('矮屏窗口随焦点滚动，翻译中与缩放不溢出不丢集', (tester) async {
    final small = await _open(
      tester,
      size: const Size(800, 420),
      withSeasons: true,
      withLines: true,
    );
    expect(tester.takeException(), isNull);
    expect(small.state.debugColumns, 6);
    expect(small.state.debugVisibleRows, 1);
    small.state.focusEpisode(0);
    await _pump(tester);
    for (var i = 0; i < 3; i++) {
      await _key(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(small.state.debugCellIndex, 18);
    expect(find.text('19-24'), findsOneWidget, reason: '可见窗提示随滚动');

    contentTranslation.active.value = true;
    addTearDown(() => contentTranslation.active.value = false);
    final harness = await _open(
      tester,
      size: const Size(960, 540),
      watchEpisode: 35,
      withSeasons: true,
      withLines: true,
      fullActions: true,
    );
    expect(tester.takeException(), isNull);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugCellIndex, 34);
    expect(harness.state.debugColumns, 6);
    tester.view.physicalSize = const Size(1920, 1080);
    await _pump(tester);
    expect(tester.takeException(), isNull);
    expect(harness.state.debugColumns, 8);
    expect(harness.state.debugCellIndex, 34, reason: '缩放后当前集不丢');
    expect(harness.state.debugZone, 'grid');
  });

  testWidgets('同集数外部换线：游标清掉跟随已选线路续播集', (tester) async {
    final harness = await _open(tester, watchEpisode: 35, withLines: true);
    harness.state.focusEpisode(60);
    await _pump(tester);
    expect(harness.state.debugCellIndex, 60);
    harness.details.selectLine('l2');
    await _pump(tester);
    expect(harness.details.lineId, 'l2');
    expect(harness.state.debugCellIndex, 34, reason: '换线不留陈旧格游标');
    expect(harness.state.debugRange, 0);
  });

  testWidgets('边表补全：顶栏边缘停/底栏左续左栏、功能钮与播放 OK、网格末集右停', (tester) async {
    final harness = await _open(tester, watchEpisode: 35, fullActions: true);
    // 底栏播放 OK=立即播放（1 键）；左续左栏、右边缘停。
    await _key(tester, LogicalKeyboardKey.enter);
    expect(harness.events, contains('resume'));
    await _keys(tester, LogicalKeyboardKey.arrowLeft, 2);
    expect(
      harness.state.debugFocusId,
      'left:description',
      reason: '左2键经下载到简介',
    );
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'bottom:download');
    await _keys(tester, LogicalKeyboardKey.arrowRight, 2);
    expect(harness.state.debugFocusId, 'bottom:play', reason: '右2键回播放并停');
    // 网格末集右停，OK 点集直达播放。
    harness.state.focusEpisode(79);
    await _pump(tester);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugCellIndex, 79, reason: '末集右停住');
    await _key(tester, LogicalKeyboardKey.enter);
    expect(harness.events, contains('episode:79'));
    // 顶栏：网格首行上3键到换源（区间→排序→顶栏），左到返回再左停；
    // 功能钮逐个 OK 触发；排序右停、下到区间。
    harness.state.focusEpisode(2);
    await _pump(tester);
    await _keys(tester, LogicalKeyboardKey.arrowUp, 3);
    expect(harness.state.debugFocusId, 'top:switchSource');
    await _keys(tester, LogicalKeyboardKey.arrowLeft, 2);
    expect(harness.state.debugFocusId, 'top:back', reason: '左2键到返回并停');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    await _key(tester, LogicalKeyboardKey.enter);
    expect(harness.events, contains('switch'));
    await _key(tester, LogicalKeyboardKey.arrowRight);
    await _key(tester, LogicalKeyboardKey.enter);
    expect(harness.events, contains('related'));
    await _keys(tester, LogicalKeyboardKey.arrowRight, 2);
    await _key(tester, LogicalKeyboardKey.enter);
    expect(harness.events, contains('other'));
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugZone, 'order', reason: '功能钮下回记忆区');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugZone, 'order', reason: '排序右停住');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugZone, 'ranges', reason: '排序下到区间');
  });

  testWidgets('边表补全：季卡/线路边缘停、当前季 OK 无-op、线路下到区间', (tester) async {
    final harness = await _open(
      tester,
      watchEpisode: 35,
      withSeasons: true,
      withLines: true,
      fullActions: true,
    );
    // 网格首行上4键到季卡（区间→线路→排序→季卡）。
    harness.state.focusEpisode(2);
    await _pump(tester);
    await _keys(tester, LogicalKeyboardKey.arrowUp, 4);
    expect(harness.state.debugZone, 'seasons');
    // 当前季 OK 不换季不瞬移；右到第二季再右停；左回第一季再左回左栏。
    await _key(tester, LogicalKeyboardKey.enter);
    await _pump(tester);
    expect(harness.details.episodes, hasLength(80));
    expect(harness.state.debugZone, 'seasons');
    await _keys(tester, LogicalKeyboardKey.arrowRight, 2);
    expect(harness.state.debugFocusId, 'seasons:1', reason: '右2键到末季并停');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugFocusId, 'seasons:0');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugZone, 'left', reason: '首季左回左栏');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugZone, 'seasons', reason: '记忆区恢复季卡');
    // 季卡下2键到线路（排序→线路），线路右2键到末线并停，下到区间。
    await _keys(tester, LogicalKeyboardKey.arrowDown, 2);
    expect(harness.state.debugZone, 'lines');
    await _keys(tester, LogicalKeyboardKey.arrowRight, 2);
    expect(harness.state.debugFocusId, 'lines:1', reason: '右2键到末线并停');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugZone, 'ranges', reason: '线路下到区间');
  });

  testWidgets('边表补全：空集有季卡链、重试右停、重试 OK 后焦点不丢', (tester) async {
    final harness = await _open(tester, fail: true, withSeasons: true);
    expect(harness.details.episodes, isEmpty);
    expect(find.text('系列多季'), findsOneWidget);
    // 底栏上1键到重试，重试上1键到季卡，季卡下1键回重试。
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugZone, 'status');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugZone, 'seasons');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugZone, 'status');
    // 重试右停（焦点仍在重试钮）。
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(
      Focus.of(tester.element(find.text('重试'))).hasFocus,
      isTrue,
      reason: 'status 右停住',
    );
    // 重试 OK 重新加载仍失败：按钮卸载重挂后焦点收回主体，
    // 方向键可逃逸，不掉 scope 死键。
    await _key(tester, LogicalKeyboardKey.enter);
    await _pump(tester);
    await _pump(tester);
    expect(find.text('重试'), findsOneWidget);
    expect(
      FocusManager.instance.primaryFocus,
      isNot(isA<FocusScopeNode>()),
      reason: '重试后焦点不丢',
    );
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugZone, 'left', reason: '重试后左键可达左栏');
  });

  testWidgets('边表补全：加载期季卡可达、集数到达保区；下架左栏右停；单集网格上到顶栏', (
    tester,
  ) async {
    final gated = await _open(tester, gated: true, withSeasons: true);
    expect(gated.details.episodes, isEmpty);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(gated.state.debugZone, 'seasons', reason: '加载期上到季卡');
    gated.gate!.complete();
    await tester.pump();
    await tester.pump();
    expect(gated.details.episodes, hasLength(80));
    expect(gated.state.debugZone, 'seasons', reason: '集数到达保区');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(gated.state.debugZone, 'order');

    final unavailable = await _open(tester, fail: true, unavailable: true);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(unavailable.state.debugZone, 'left');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(unavailable.state.debugZone, 'left', reason: '无重试无季卡右停左栏');

    final single = await _open(tester, count: 1);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(single.state.debugZone, 'grid');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(single.state.debugFocusId, 'top:back', reason: '单集网格上直达顶栏');
  });

  testWidgets('边表补全：弹窗遮盖不移游标关后还焦、返回一次退', (tester) async {
    final harness = await _open(
      tester,
      watchEpisode: 35,
      fullActions: true,
      navigator: true,
    );
    // 简介卡弹窗：遮盖期方向键不移游标，关闭 refocus 还焦本卡。
    await _key(tester, LogicalKeyboardKey.arrowUp); // 网格
    harness.state.focusEpisode(0);
    await _pump(tester);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'left:description');
    final context = tester.element(find.byType(TelevisionDetail));
    unawaited(
      showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(content: Text('简介弹窗')),
      ),
    );
    await _pump(tester);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'left:description', reason: '弹窗期不移游标');
    harness.navigatorKey.currentState!.pop();
    await _pump(tester);
    harness.state.refocus();
    await _pump(tester);
    expect(harness.state.debugFocusId, 'left:description', reason: '关弹窗还焦本卡');
    expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()));
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugFocusId, 'bottom:download', reason: '还焦后方向键可用');
    // 任意分区返回一次直接退，不先回播放钮。
    await harness.navigatorKey.currentState!.maybePop();
    await _pump(tester);
    expect(find.text('打开详情'), findsOneWidget, reason: 'BACK 一次退');
  });

  testWidgets('边表补全：重试钮持焦时返回一次退', (tester) async {
    final harness = await _open(tester, fail: true, navigator: true);
    await _key(tester, LogicalKeyboardKey.enter);
    expect(harness.state.debugZone, 'status');
    expect(Focus.of(tester.element(find.text('重试'))).hasFocus, isTrue);
    await harness.navigatorKey.currentState!.maybePop();
    await _pump(tester);
    expect(find.text('打开详情'), findsOneWidget, reason: '重试持焦 BACK 一次退');
  });
}
