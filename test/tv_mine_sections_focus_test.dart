import 'package:duanju_app/announcement.dart';
import 'package:duanju_app/download_converter.dart';
import 'package:duanju_app/download_overview.dart';
import 'package:duanju_app/merge_queue.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/downloads/downloads_page.dart';
import 'package:duanju_app/ui/follow/follow_page.dart';
import 'package:duanju_app/ui/history/history_page.dart';
import 'package:duanju_app/ui/mine/mine_page.dart';
import 'package:duanju_app/ui/music/music_page.dart';
import 'package:duanju_app/ui/settings/diary_view.dart';
import 'package:duanju_app/diary_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// TV 全量对齐「我的」批显式分区逐边用例：真实页面上按
/// 方向键数次数断言落点（段表/行分区，不靠几何猜）。
Future<void> _pump(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 220));
  await tester.pump();
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await _pump(tester);
}

Future<void> _keys(
  WidgetTester tester,
  LogicalKeyboardKey key,
  int count,
) async {
  for (var i = 0; i < count; i++) {
    await _key(tester, key);
  }
}

FocusNode? get _primary => FocusManager.instance.primaryFocus;
String? get _label => _primary?.debugLabel;

Rect _primaryRect() {
  final box = _primary!.context!.findRenderObject()! as RenderBox;
  // FocusRing 聚焦放大（AnimatedScale）后 localToGlobal&size
  // 左上移位、尺寸未缩放，卡底标题会被误判出界；按完整
  // 变换算真实视觉 rect。
  return MatrixUtils.transformRect(
    box.getTransformTo(null),
    Offset.zero & box.size,
  );
}

void _expectOn(WidgetTester tester, String text, String reason) {
  final center = tester.getCenter(find.text(text).first);
  expect(
    _primaryRect().contains(center),
    isTrue,
    reason: '$reason（当前 label=$_label rect=${_primaryRect()} '
        '目标「$text」中心=$center）',
  );
}

Future<void> _open(
  WidgetTester tester,
  Widget page, {
  FakeRepository? repository,
  Size size = const Size(1920, 1080),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    AppScope(
      repository: repository ?? FakeRepository(),
      formFactor: FormFactor.television,
      child: MaterialApp(theme: ThemeData.dark(), home: page),
    ),
  );
  await _pump(tester);
  await _pump(tester);
}

void main() {
  testWidgets('我的 TV：三段表逐边（海报行/瓷砖两行/边缘出口）', (tester) async {
    final store = await openStore();
    for (var i = 1; i <= 3; i++) {
      await tester.runAsync(
        () => store.saveWatch(watching(drama('m$i', title: '我的剧$i'))),
      );
    }
    final entry = FocusNode(debugLabel: 'shell-entry');
    addTearDown(entry.dispose);
    var exits = 0;
    final repository = FakeRepository();
    final overview = DownloadOverview(
      repository,
      store,
      interval: const Duration(hours: 1),
    );
    addTearDown(overview.dispose);
    final converter = DownloadConverter(repository, overview);
    addTearDown(converter.dispose);
    final merges = MergeQueue(repository);
    addTearDown(merges.dispose);
    await _open(
      tester,
      MinePage(
        store: store,
        downloads: overview,
        converter: converter,
        merges: merges,
        entryFocus: entry,
        onExitUp: () => exits++,
      ),
      repository: repository,
    );
    entry.requestFocus();
    await _pump(tester);
    _expectOn(tester, '我的剧1', '入口落首张海报');
    // 海报行右 3 下到「全部」，再右停住不绕行。
    await _keys(tester, LogicalKeyboardKey.arrowRight, 3);
    _expectOn(tester, '全部', '右3下到全部瓷砖');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectOn(tester, '全部', '右边缘停住');
    // 下到瓷砖行一末格（听歌），左 3 下回用户瓷砖。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'mine-music', reason: '下1下按列落听歌');
    await _keys(tester, LogicalKeyboardKey.arrowLeft, 3);
    expect(_label, 'mine-user', reason: '左3下回用户瓷砖');
    // 下到行二首格（手机遥控），右 3 下到观看统计，下停住。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'mine-remote');
    await _keys(tester, LogicalKeyboardKey.arrowRight, 3);
    expect(_label, 'mine-stats', reason: '右3下到观看统计');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'mine-stats', reason: '下边缘停住');
    // 上上回海报行末列（全部），上边缘交壳层出口。
    await _keys(tester, LogicalKeyboardKey.arrowUp, 2);
    _expectOn(tester, '全部', '上2下回全部瓷砖');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(exits, 1, reason: '上边缘交壳层回顶栏');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('追剧 TV：头行/页签行/网格逐边', (tester) async {
    final store = await openStore();
    // 追剧展示最新收藏在前（favorites reversed）：倒序收藏，
    // 展示序才是追剧剧1..6，首卡断言才对得上。
    for (var i = 6; i >= 1; i--) {
      await tester.runAsync(
        () => store.toggleFavorite(drama('f$i', title: '追剧剧$i')),
      );
    }
    final entry = FocusNode(debugLabel: 'follow-shell-entry');
    addTearDown(entry.dispose);
    var exits = 0;
    await _open(
      tester,
      FollowPage(store: store, entryFocus: entry, onExitUp: () => exits++),
    );
    entry.requestFocus();
    await _pump(tester);
    _expectOn(tester, '追剧剧1', '入口落首卡');
    // 上到页签行落选中签（全部），上到搜索框。
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(_label, 'follow-tab-0', reason: '上1下进页签行落选中签');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    _expectOn(tester, '搜索追剧', '上1下到搜索框');
    // 右到编辑，下回页签行选中签，右 3 下到有更新，
    // 左 3 下回全部，下回首卡。
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_label, 'follow-edit', reason: '搜索框右1下到编辑');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'follow-tab-0', reason: '下1下回选中页签');
    await _keys(tester, LogicalKeyboardKey.arrowRight, 3);
    expect(_label, 'follow-tab-3', reason: '右3下到有更新页签');
    await _keys(tester, LogicalKeyboardKey.arrowLeft, 3);
    expect(_label, 'follow-tab-0');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectOn(tester, '追剧剧1', '下1下回首卡');
    // 网格右 4 下到行尾第 5 格，再右绕下一行首格第 6 格。
    await _keys(tester, LogicalKeyboardKey.arrowRight, 4);
    _expectOn(tester, '追剧剧5', '右4下到行尾');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    _expectOn(tester, '追剧剧6', '行尾右1下绕下一行首格');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    _expectOn(tester, '追剧剧5', '左1下回行尾');
    expect(exits, 0);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('历史 TV：头行/时段网格逐边', (tester) async {
    final store = await openStore();
    final now = DateTime.now();
    await tester.runAsync(
      () => store.restoreHistory([
        for (var i = 1; i <= 6; i++)
          WatchEntry(
            drama: drama('h$i', title: '历史剧$i'),
            episode: 1,
            position: 10,
            duration: 100,
            updatedAt: now.subtract(Duration(minutes: i)),
          ),
      ]),
    );
    await _open(tester, HistoryPage(store: store));
    _expectOn(tester, '历史剧1', '首焦落首项');
    // 上到搜索框，右 2 下到清空，左 2 下回搜索框。
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(_label, 'history-search', reason: '上1下到搜索框');
    await _keys(tester, LogicalKeyboardKey.arrowRight, 2);
    expect(_label, 'history-clear', reason: '右2下到清空');
    await _keys(tester, LogicalKeyboardKey.arrowLeft, 2);
    expect(_label, 'history-search', reason: '左2下回搜索框');
    // 下回网格：搜索框右对齐（宽 260 + 编辑/清空在右），
    // 中心最近的是第 5 列，落第 5 格，左 4 下回首项。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectOn(tester, '历史剧5', '下1下按列落第5格');
    await _keys(tester, LogicalKeyboardKey.arrowLeft, 4);
    _expectOn(tester, '历史剧1', '左4下回首项');
    // 下到第二行首格（第 6 格），上回首项。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    _expectOn(tester, '历史剧6', '下1下到第二行');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    _expectOn(tester, '历史剧1', '上1下回首项');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('下载 TV：头行/页签行/内容逐边 + 行异步消失落相邻行', (tester) async {
    final store = await openStore();
    final pending = [
      for (var i = 1; i <= 3; i++) drama('p$i', title: '下载中剧$i'),
    ];
    final done = [for (var i = 1; i <= 3; i++) drama('d$i', title: '已下载剧$i')];
    final repository = FakeRepository()
      ..jobs = [
        for (final (i, item) in pending.indexed)
          downloadJob(item, 1, state: 'paused', progress: .5, created: i),
        for (final item in done) downloadJob(item, 1),
      ];
    final overview = DownloadOverview(
      repository,
      store,
      interval: const Duration(hours: 1),
    );
    addTearDown(overview.dispose);
    final converter = DownloadConverter(repository, overview);
    addTearDown(converter.dispose);
    final merges = MergeQueue(repository);
    addTearDown(merges.dispose);
    await tester.runAsync(() => overview.refresh());
    await _open(
      tester,
      DownloadsPage(
        store: store,
        downloads: overview,
        converter: converter,
        merges: merges,
      ),
      repository: repository,
    );
    expect(_label, 'downloads-back', reason: '首焦落返回钮');
    // 下到页签行首签，右 2 下到合并签（焦点切签），左 2 下回下载中。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'downloads-tab-0', reason: '下1下到下载中页签');
    await _keys(tester, LogicalKeyboardKey.arrowRight, 2);
    expect(_label, 'downloads-tab-2', reason: '右2下到合并页签');
    expect(find.text('没有合并任务'), findsOneWidget, reason: '焦点切签内容跟随');
    await _keys(tester, LogicalKeyboardKey.arrowLeft, 2);
    expect(_label, 'downloads-tab-0');
    // 下到第一行控制钮，下 1 下第二行；该行异步消失落相邻行。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'downloads-${pending[0].id}:1', reason: '下1下到首行控制钮');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'downloads-${pending[1].id}:1', reason: '下1下到第二行');
    repository.jobs = [
      for (final job in repository.jobs!)
        if (job.drama.id != pending[1].id) job,
    ];
    await tester.runAsync(() => overview.refresh());
    await _pump(tester);
    await _pump(tester);
    expect(
      _label,
      'downloads-${pending[2].id}:1',
      reason: '正聚焦行消失落原位置相邻行，不掉 scope',
    );
    // 上上回页签行，右到已下载，下到搜索框，下到海报网格。
    await _keys(tester, LogicalKeyboardKey.arrowUp, 2);
    expect(_label, 'downloads-tab-0', reason: '上2下回页签行');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_label, 'downloads-tab-1');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'downloads-search', reason: '下1下到已下载搜索框');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_primary, isNot(isA<FocusScopeNode>()), reason: '下1下进海报网格');
    // 海报节点 label 是 downloads-<drama.id>，id 带站源前缀
    // （hongguo:d3），按列落第 3 张已下载海报。
    expect(_label, startsWith('downloads-hongguo:d'), reason: '落已下载海报');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('音乐 TV：页签行焦点切签，三签内容逐边', (tester) async {
    final store = await openStore();
    await _open(tester, MusicPage(store: store), size: const Size(1280, 720));
    expect(_label, 'music-search-field', reason: '首焦落搜索框');
    // 上到搜索页签，右到歌单签（焦点切签），下到我的收藏，
    // 下到新建歌单，上上回歌单页签。
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(_label, 'music-tab-0', reason: '上1下到搜索页签');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_label, 'music-tab-1', reason: '右1下到歌单页签');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'music-favorites', reason: '下1下到我的收藏');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'music-new-playlist', reason: '下1下到新建歌单');
    await _keys(tester, LogicalKeyboardKey.arrowUp, 2);
    expect(_label, 'music-tab-1', reason: '上2下回歌单页签');
    // 右到音源签，下按列到文件导入，左 2 下到粘贴脚本。
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_label, 'music-tab-2');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'music-import-file', reason: '下1下按列到文件导入');
    // 左 2 下回粘贴，下到音质胶囊行。
    await _keys(tester, LogicalKeyboardKey.arrowLeft, 2);
    expect(_label, 'music-sources-first');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, startsWith('music-quality'), reason: '下1下到音质胶囊');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('公告长文 TV：上进正文滚动，到底下回知道了', (tester) async {
    await _open(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            autofocus: true,
            onPressed: () => showAnnouncementDialog(
              context,
              Announcement(
                revision: 1,
                title: '长公告',
                body: [for (var i = 1; i <= 60; i++) '公告第$i行'].join('\n'),
                publishedAt: '2026-12-20',
              ),
            ),
            child: const Text('打开公告'),
          ),
        ),
      ),
      size: const Size(1280, 720),
    );
    await _key(tester, LogicalKeyboardKey.select);
    await _pump(tester);
    _expectOn(tester, '知道了', '弹窗首焦知道了');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(_primary, isNot(isA<FocusScopeNode>()), reason: '上1下进正文区');
    expect(
      _primaryRect().contains(tester.getCenter(find.text('知道了'))),
      isFalse,
    );
    // 连按下滚到底后下键回按钮（至多 12 下，每下 160px）。
    var back = false;
    for (var i = 0; i < 12 && !back; i++) {
      await _key(tester, LogicalKeyboardKey.arrowDown);
      back = _primaryRect().contains(tester.getCenter(find.text('知道了')));
    }
    expect(back, isTrue, reason: '正文滚到底下键回知道了，不困死');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('日志 TV：滚到底下键出日志区', (tester) async {
    await DiaryService.clear();
    for (var i = 1; i <= 80; i++) {
      DiaryService.add('日志行$i');
    }
    addTearDown(() => DiaryService.clear());
    await _open(
      tester,
      Scaffold(
        body: Column(
          children: [
            const Expanded(child: DiaryView()),
            ElevatedButton(onPressed: () {}, child: const Text('日志下方钮')),
          ],
        ),
      ),
      size: const Size(1280, 720),
    );
    // 首焦给复制钮，下进日志区，连按下滚到底后下键出区
    // 具体落到日志下方钮，不只断言非 scope。
    final copy = find.text('复制全部（已脱敏）');
    Focus.of(tester.element(copy)).requestFocus();
    await _pump(tester);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_label, 'diary-log', reason: '下1下进日志区');
    var exited = false;
    for (var i = 0; i < 24 && !exited; i++) {
      await _key(tester, LogicalKeyboardKey.arrowDown);
      expect(_primary, isNot(isA<FocusScopeNode>()), reason: '滚动中焦点不掉');
      exited = _primaryRect().contains(
        tester.getCenter(find.text('日志下方钮')),
      );
      if (!exited) {
        expect(_label, 'diary-log', reason: '未到底仍在日志区滚动');
      }
    }
    expect(exited, isTrue, reason: '滚到底下键出日志区');
    _expectOn(tester, '日志下方钮', '出区具体落日志下方钮');
    expect(_label, isNot('diary-log'), reason: '焦点已离开日志区');
  }, timeout: const Timeout(Duration(seconds: 90)));
}
