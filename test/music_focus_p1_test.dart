import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/music/music_models.dart';
import 'package:duanju_app/music/music_player.dart';
import 'package:duanju_app/music/music_store.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/music/music_page.dart';
import 'package:duanju_app/ui/music/music_player_page.dart';
import 'package:duanju_app/ui/shell/app_shell.dart';
import 'package:duanju_app/ui/settings/settings_rows.dart';
import 'package:duanju_app/ui/widgets/form_text_field.dart';
import 'package:duanju_app/ui/widgets/tv_focus_sections.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// 296 P1：音乐三页首焦/空态落点、停止后可动、队列 tick
/// 不拆焦、删项还焦相邻行、busy 保焦。
MusicSong _song(String name) =>
    MusicSong(source: 'wy', name: name, singer: '歌手$name');

Future<void> _pump(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
  await tester.pump();
}

bool _focusLost() {
  final primary = FocusManager.instance.primaryFocus;
  return primary == null || primary is FocusScopeNode;
}

bool _focusedWithin(Finder finder) {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return false;
  // 目标子树全部 element（焦点节点常在行内 InkWell 上，
  // 与标题 Text 是兄弟，不能只查祖先链）。
  final targets = <Element>{};
  void collect(Element element) {
    targets.add(element);
    element.visitChildElements(collect);
  }

  for (final element in finder.evaluate()) {
    collect(element);
  }
  if (targets.contains(context)) return true;
  var found = false;
  context.visitAncestorElements((element) {
    if (targets.contains(element)) {
      found = true;
      return false;
    }
    return true;
  });
  return found;
}

/// 把焦点请求到 [finder] 内部控件上：Focus.of(IconButton/
/// ListTile 的 element) 只向上找祖先，会取到行节点而非
/// 按钮本身（连按 OK 打开行而不是删除）；行内 Icon/Text
/// 的祖先链才含目标控件自己的焦点节点。
void _requestFocusInside(WidgetTester tester, Finder finder) {
  final inner = find
      .descendant(
        of: finder,
        matching: find.byWidgetPredicate((w) => w is Icon || w is Text),
      )
      .first;
  Focus.of(tester.element(inner)).requestFocus();
}

Future<LocalStore> _seededStore({
  List<MusicPlaylist> playlists = const [],
  List<LxSourceScript> scripts = const [],
}) async {
  final store = await openStore();
  await store.files.write('users/${store.profile.id}/music.json', {
    'scripts': [for (final script in scripts) script.toJson()],
    'playlists': [for (final playlist in playlists) playlist.toJson()],
    'favorites': const [],
    'quality': '320k',
    'playMode': 'sequence',
    'lastSourceUrl': '',
  });
  return store;
}

Future<void> _pumpMusic(WidgetTester tester, LocalStore store) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    AppScope(
      repository: FakeRepository(),
      formFactor: FormFactor.television,
      child: MaterialApp(
        theme: ThemeData.dark(),
        home: MusicPage(store: store),
      ),
    ),
  );
  await _pump(tester);
  await _pump(tester);
}

Future<void> _tapTab(WidgetTester tester, String label) async {
  // 本文件是 TV 形态：页签行是 TvTabRow（焦点切签），
  // TabBar 只在手机/PC 保留，这里找不到是走法过期。
  await tester.tap(
    find.descendant(of: find.byType(TvTabRow), matching: find.text(label)),
  );
  await _pump(tester);
  await _pump(tester);
}

void main() {
  setUp(() {
    // openPage 防连点门是静态状态：上一用例打开过歌单页
    // 后 400ms 内同类型页面会被吞，跨用例必须重置。
    resetPagePushGate();
    final player = MusicPlayer.instance;
    player.queue = [];
    player.index = -1;
    player.loading = false;
    player.error = null;
    player.lyrics = [];
    player.lyricText = '';
  });

  testWidgets('音乐主页 TV 首焦落搜索框，方向键可动', (tester) async {
    final store = await _seededStore();
    await _pumpMusic(tester, store);
    expect(_focusLost(), isFalse, reason: '进页应有初始焦点');
    expect(
      _focusedWithin(
        find.ancestor(
          of: find.text('搜索歌曲、歌手'),
          matching: find.byType(FormTextField),
        ),
      ),
      isTrue,
      reason: '首焦落搜索框',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await _pump(tester);
    expect(_focusLost(), isFalse, reason: '下键后焦点仍在真实控件');
    expect(
      _focusedWithin(
        find.ancestor(
          of: find.text('搜索歌曲、歌手'),
          matching: find.byType(FormTextField),
        ),
      ),
      isFalse,
      reason: '下键应离开搜索框到下方控件',
    );
  });

  testWidgets('删歌单落相邻歌单行，连按 OK 不误删下一个', (tester) async {
    final store = await _seededStore(
      playlists: const [
        MusicPlaylist(id: 'a', name: '歌单甲'),
        MusicPlaylist(id: 'b', name: '歌单乙'),
        MusicPlaylist(id: 'c', name: '歌单丙'),
      ],
    );
    await _pumpMusic(tester, store);
    await _tapTab(tester, '歌单');
    final tileA = find.byKey(const ValueKey('playlist-a'));
    expect(tileA, findsOneWidget);
    final deleteA = find.descendant(
      of: tileA,
      matching: find.byType(IconButton),
    );
    _requestFocusInside(tester, deleteA);
    await _pump(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _pump(tester);
    expect(find.text('歌单甲'), findsNothing, reason: '甲已删');
    expect(find.text('歌单乙'), findsOneWidget);
    expect(
      _focusedWithin(find.byKey(const ValueKey('playlist-b'))),
      isTrue,
      reason: '焦点落相邻存活歌单行',
    );
    expect(
      _focusedWithin(
        find.descendant(
          of: find.byKey(const ValueKey('playlist-b')),
          matching: find.byType(IconButton),
        ),
      ),
      isFalse,
      reason: '不落乙的删除钮，连按不会误删',
    );
    // 再按 OK 应打开乙（行动作），不是删乙。
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _pump(tester);
    await _pump(tester);
    expect(find.text('歌单乙'), findsWidgets, reason: '乙仍在且已打开');
    expect(find.text('歌单是空的'), findsOneWidget);
    expect(_focusLost(), isFalse, reason: '空歌单页空态有落点');
  });

  testWidgets('歌单歌曲页首焦第一首，删歌落相邻行', (tester) async {
    final store = await _seededStore(
      playlists: [
        MusicPlaylist(
          id: 'p',
          name: '我的歌单',
          songs: [_song('一'), _song('二'), _song('三')],
        ),
      ],
    );
    await _pumpMusic(tester, store);
    await _tapTab(tester, '歌单');
    await tester.tap(find.text('我的歌单'));
    await _pump(tester);
    await _pump(tester);
    expect(_focusLost(), isFalse, reason: '歌曲页应有初始焦点');
    expect(
      _focusedWithin(
        find.ancestor(of: find.text('一'), matching: find.byType(ListTile)),
      ),
      isTrue,
      reason: '首焦第一首',
    );
    // 聚焦第一首的移除钮并删除。
    final firstTile = find.ancestor(
      of: find.text('一'),
      matching: find.byType(ListTile),
    );
    final remove = find.descendant(
      of: firstTile,
      matching: find.byType(IconButton),
    );
    _requestFocusInside(tester, remove);
    await _pump(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _pump(tester);
    expect(find.text('一'), findsNothing, reason: '删歌后列表即时更新');
    expect(find.text('二'), findsOneWidget);
    expect(
      _focusedWithin(
        find.ancestor(of: find.text('二'), matching: find.byType(ListTile)),
      ),
      isTrue,
      reason: '落相邻歌曲行',
    );
    expect(
      _focusedWithin(
        find.descendant(
          of: find.ancestor(
            of: find.text('二'),
            matching: find.byType(ListTile),
          ),
          matching: find.byType(IconButton),
        ),
      ),
      isFalse,
      reason: '不落下一首移除钮',
    );
  });

  testWidgets('播放页首焦播放钮，停止后空态落点方向键不死', (tester) async {
    final store = await openStore();
    final player = MusicPlayer.instance;
    player.queue = [_song('一')];
    player.index = 0;
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final music = MusicStore(store);
    addTearDown(music.dispose);
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        formFactor: FormFactor.television,
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: MusicPlayerPage(store: store, music: music),
        ),
      ),
    );
    await _pump(tester);
    expect(_focusLost(), isFalse, reason: '播放页应有初始焦点');
    final stop = find.byIcon(Icons.stop_circle_outlined);
    Focus.of(tester.element(stop)).requestFocus();
    await _pump(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _pump(tester);
    await _pump(tester);
    expect(find.text('还没有在播放的歌曲'), findsOneWidget);
    expect(_focusLost(), isFalse, reason: '停止后焦点落空态，不掉 scope');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await _pump(tester);
    expect(_focusLost(), isFalse, reason: '停止后方向键不全死');
  });

  testWidgets('队列底单进度 tick 不重置滚动不拆焦点', (tester) async {
    final store = await openStore();
    final player = MusicPlayer.instance;
    player.queue = [for (var i = 0; i < 30; i++) _song('歌$i')];
    player.index = 15;
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final music = MusicStore(store);
    addTearDown(music.dispose);
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        formFactor: FormFactor.television,
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: MusicPlayerPage(store: store, music: music),
        ),
      ),
    );
    await _pump(tester);
    await tester.tap(find.byIcon(Icons.queue_music));
    await _pump(tester);
    await _pump(tester);
    expect(
      find.descendant(of: find.byType(BottomSheet), matching: find.text('歌15')),
      findsOneWidget,
      reason: '当前曲预滚可见（播放页标题同名，限定底单）',
    );
    expect(_focusLost(), isFalse, reason: '底单打开有落点');
    // 浏览到靠后一项并聚焦。
    final target = find.byKey(ValueKey('queue-20-${_song('歌20').key}'));
    await tester.scrollUntilVisible(target, 64);
    await _pump(tester);
    _requestFocusInside(tester, target);
    await _pump(tester);
    final list = tester.widget<ListView>(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(ListView),
      ),
    );
    final offsetBefore = list.controller!.offset;
    // 模拟多秒进度 tick。
    for (var i = 0; i < 3; i++) {
      player.simulatePositionTick();
      await tester.pump(const Duration(seconds: 1));
    }
    await _pump(tester);
    expect(
      list.controller!.offset,
      offsetBefore,
      reason: 'tick 不重置队列滚动',
    );
    expect(_focusedWithin(target), isTrue, reason: 'tick 不拆正聚焦行');
  });

  testWidgets('busy 保焦：BusyButton 忙碌中焦点不掉、动作被拦', (tester) async {
    var busy = false;
    var taps = 0;
    late StateSetter setState;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setter) {
              setState = setter;
              return Column(
                children: [
                  BusyButton(
                    autofocus: true,
                    busy: busy,
                    onPressed: () => taps++,
                    child: const Text('搜索'),
                  ),
                  BusyButton(onPressed: () {}, child: const Text('其它')),
                ],
              );
            },
          ),
        ),
      ),
    );
    await _pump(tester);
    expect(
      _focusedWithin(
        find.ancestor(of: find.text('搜索'), matching: find.byType(BusyButton)),
      ),
      isTrue,
    );
    setState(() => busy = true);
    await _pump(tester);
    expect(_focusLost(), isFalse, reason: 'busy 不禁用正聚焦钮');
    expect(
      _focusedWithin(
        find.ancestor(of: find.text('搜索'), matching: find.byType(BusyButton)),
      ),
      isTrue,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _pump(tester);
    expect(taps, 0, reason: 'busy 拦动作防重入');
    setState(() => busy = false);
    await _pump(tester);
    expect(
      _focusedWithin(
        find.ancestor(of: find.text('搜索'), matching: find.byType(BusyButton)),
      ),
      isTrue,
      reason: 'busy 结束仍在原钮',
    );
  });
}
