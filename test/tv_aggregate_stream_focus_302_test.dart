import 'dart:async';

import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/search/search_page.dart';
import 'package:duanju_app/ui/widgets/source_switch_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

/// 302 聚合搜索流式锚焦：结果流式到达会插入新组/新变体
/// 并重排（组按变体数、变体按集数排序），焦点必须按稳定
/// id（站源+剧 id / 组归一化标题 / 站源 id）留在原剧上，
/// 不串到占住原下标的新剧。TV 行/组头/追剧钮、pad 网格/
/// 站源栏、换源面板三处同口径。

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
        SingleActivator(LogicalKeyboardKey.space, includeRepeats: false):
            ActivateIntent(),
      },
      child: page,
    ),
  ),
);

void _size(WidgetTester tester) {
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

const _searchSource = SourceSite(
  'hongguo',
  '红果',
  '',
  pagedSearch: true,
  searchSuggestions: true,
);

/// 流式假仓储：红果立即回甲/乙两剧；韩小圈等 gate1 回
/// 甲剧变体（甲组变组头+展开行，插入焦点上方）；其余
/// 站源等 gate2 回丙剧（多变体组排到甲乙之间）。
class _StreamRepository extends FakeRepository {
  final gate1 = Completer<void>();
  final gate2 = Completer<void>();

  @override
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async => RankingPage(items: const [], page: page);

  @override
  Future<List<RankingBoard>> rankingBoards() async => const [];

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
  }) async {
    if (query.isEmpty) return CatalogPage(const [], page: page);
    if (source == 'hongguo') {
      return CatalogPage([
        Drama(
          id: 'hongguo:a',
          source: source,
          title: '甲剧',
          category: '真人剧',
          episodes: 20,
        ),
        Drama(
          id: 'hongguo:b',
          source: source,
          title: '乙剧',
          category: '真人剧',
          episodes: 10,
        ),
      ], page: page);
    }
    if (source == 'hanxiaoquan') {
      await gate1.future;
      return CatalogPage([
        Drama(
          id: 'hanxiaoquan:x',
          source: source,
          title: '甲剧',
          category: '真人剧',
          episodes: 20,
        ),
      ], page: page);
    }
    await gate2.future;
    return CatalogPage([
      Drama(
        id: '$source:c',
        source: source,
        title: '丙剧',
        category: '真人剧',
        episodes: 999,
      ),
    ], page: page);
  }
}

/// 换源假仓储：当前源红果被排除；韩小圈立即回甲剧变体，
/// 其余站源等 gate 回集数更多的甲剧变体（变体排序把新
/// 变体插到焦点行上方）。
class _SwitchRepository extends FakeRepository {
  final gate = Completer<void>();

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
  }) async {
    if (source == 'hanxiaoquan') {
      return CatalogPage([
        Drama(
          id: 'hanxiaoquan:x',
          source: source,
          title: '甲剧',
          category: '真人剧',
          episodes: 10,
        ),
      ], page: page);
    }
    await gate.future;
    return CatalogPage([
      Drama(
        id: '$source:y',
        source: source,
        title: '甲剧',
        category: '真人剧',
        episodes: 99,
      ),
    ], page: page);
  }
}

/// pad 组首顶替假仓储：韩小圈先到甲剧变体占网格首格，
/// 当前源红果后到同名变体成为组首，韩小圈变体在「全部」
/// 网格消失。
class _FirstVariantRepository extends FakeRepository {
  final gate = Completer<void>();

  @override
  Future<List<RankingBoard>> rankingBoards() async => const [];

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
  }) async {
    if (query.isEmpty) return CatalogPage(const [], page: page);
    if (source == 'hanxiaoquan') {
      return CatalogPage([
        Drama(
          id: 'hanxiaoquan:x',
          source: source,
          title: '甲剧',
          category: '真人剧',
          episodes: 20,
        ),
      ], page: page);
    }
    await gate.future;
    if (source == 'hongguo') {
      return CatalogPage([
        Drama(
          id: 'hongguo:a',
          source: source,
          title: '甲剧',
          category: '真人剧',
          episodes: 20,
        ),
        Drama(
          id: 'hongguo:b',
          source: source,
          title: '乙剧',
          category: '真人剧',
          episodes: 10,
        ),
      ], page: page);
    }
    return CatalogPage(const [], page: page);
  }
}

void main() {
  testWidgets('聚合 TV 流式插入组头/新组，焦点留原剧行与追剧钮', (tester) async {
    if (!allSourcesEnabled) return;
    _size(tester);
    final store = await openStore({'transformed': true, 'configLoaded': true});
    await tester.runAsync(() => store.setSearchAggregate(true));
    final repository = _StreamRepository();
    await tester.pumpWidget(
      _app(
        repository,
        store,
        SearchPage(store: store, source: _searchSource, query: '剧'),
      ),
    );
    await _settle(tester);
    expect(_label, 'aggRow|hongguo|hongguo:a', reason: '首结果落甲剧行');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'aggRow|hongguo|hongguo:b', reason: '下到乙剧行');

    // 第一波：甲组变组头+展开变体行，插入乙剧上方，
    // 乙剧下标 1→3，焦点必须仍在乙剧。
    repository.gate1.complete();
    await _settle(tester);
    expect(find.text('2 个站源可看'), findsOneWidget, reason: '甲组已成组头');
    expect(_label, 'aggRow|hongguo|hongguo:b', reason: '插入组头后焦点留乙剧');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(_label, 'aggRow|hanxiaoquan|hanxiaoquan:x', reason: '上键落当帧相邻变体行');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'aggRow|hongguo|hongguo:b', reason: '下键回乙剧');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_label, 'aggFollow|hongguo|hongguo:b', reason: '右进乙剧追剧钮');

    // 第二波：丙剧多变体组排到甲乙之间，乙剧再下移，
    // 追剧钮焦点仍在乙剧。
    repository.gate2.complete();
    await _settle(tester);
    expect(find.text('丙剧'), findsWidgets, reason: '丙组已插入');
    expect(_label, 'aggFollow|hongguo|hongguo:b', reason: '插入新组后焦点留乙剧追剧钮');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(_label, 'aggRow|hongguo|hongguo:b', reason: '左回乙剧行');
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('聚合 pad 流式重排，网格焦点与站源栏焦点留原 id', (tester) async {
    if (!allSourcesEnabled) return;
    _size(tester);
    final store = await openStore({'transformed': true, 'configLoaded': true});
    await tester.runAsync(() => store.setSearchAggregate(true));
    final repository = _StreamRepository();
    await tester.pumpWidget(
      _app(
        repository,
        store,
        SearchPage(store: store, source: _searchSource, query: '剧'),
        form: FormFactor.pad,
      ),
    );
    await _settle(tester);
    expect(_label, 'aggGrid|hongguo|hongguo:a', reason: 'pad 首格落甲剧');
    // 左回站源栏「全部」，下到红果（此时只有红果有结果）。
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(_label, 'rail|', reason: '左回全部');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'rail|hongguo', reason: '下到红果栏项');

    // 两波流式到达：站源计数变化栏序重排、网格插入丙组，
    // 栏焦点留红果；右回网格记忆格仍是甲剧。
    repository.gate1.complete();
    repository.gate2.complete();
    await _settle(tester);
    expect(_label, 'rail|hongguo', reason: '栏序重排后焦点留红果');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_label, 'aggGrid|hongguo|hongguo:a', reason: '右回网格记忆格甲剧');
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('聚合 pad 组首变体被顶替，还焦落同组新首变体不跳顶部', (tester) async {
    if (!allSourcesEnabled) return;
    _size(tester);
    final store = await openStore({'transformed': true, 'configLoaded': true});
    await tester.runAsync(() => store.setSearchAggregate(true));
    final repository = _FirstVariantRepository();
    await tester.pumpWidget(
      _app(
        repository,
        store,
        SearchPage(store: store, source: _searchSource, query: '剧'),
        form: FormFactor.pad,
      ),
    );
    await _settle(tester);
    expect(_label, 'aggGrid|hanxiaoquan|hanxiaoquan:x', reason: '先到变体占首格落焦');
    repository.gate.complete();
    await _settle(tester);
    await _settle(tester);
    expect(
      _label,
      'aggGrid|hongguo|hongguo:a',
      reason: '组首换当前源变体后还焦落同组新首变体',
    );
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('换源面板流式变体重排，焦点留原变体', (tester) async {
    if (!allSourcesEnabled) return;
    _size(tester);
    final store = await openStore({'transformed': true, 'configLoaded': true});
    final repository = _SwitchRepository();
    final opener = FocusNode(debugLabel: 'switch-opener');
    addTearDown(opener.dispose);
    await tester.pumpWidget(
      _app(
        repository,
        store,
        Scaffold(
          body: Builder(
            builder: (context) => IconButton(
              focusNode: opener,
              autofocus: true,
              onPressed: () => showSourceSwitchSheet(
                context,
                store: store,
                current: const Drama(
                  id: 'hongguo:a',
                  source: 'hongguo',
                  title: '甲剧',
                  episodes: 20,
                ),
              ),
              icon: const Icon(Icons.swap_horiz_rounded),
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    await _key(tester, LogicalKeyboardKey.enter);
    await _settle(tester);
    String? focusedDramaId() {
      String? id;
      FocusManager.instance.primaryFocus?.context?.visitAncestorElements((
        element,
      ) {
        final widget = element.widget;
        if (widget is AggregateDramaTile) {
          id = widget.drama.id;
          return false;
        }
        return true;
      });
      return id;
    }

    expect(focusedDramaId(), 'hanxiaoquan:x', reason: '首变体落焦');
    repository.gate.complete();
    await _settle(tester);
    expect(focusedDramaId(), 'hanxiaoquan:x', reason: '新变体插入上方后焦点留原变体');
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 90)));
}
