import 'dart:io';

import 'package:duanju_app/download_converter.dart';
import 'package:duanju_app/download_overview.dart';
import 'package:duanju_app/merge_queue.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/downloads/downloads_page.dart';
import 'package:duanju_app/ui/settings/settings_page.dart';
import 'package:duanju_app/ui/widgets/desktop_drop_import.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// PC A 方案批4：设置两栏段表+旧 PC 形态开关、下载 pcTv
/// 版式首焦+右键菜单、拖放导入解析。真实页面/真实导入
/// 函数，不用合成节点。
Future<void> _pump(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 220));
  await tester.pump();
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await _pump(tester);
}

/// 测试宿主 defaultTargetPlatform 默认 android，PC 分支
/// （desktopPlatform）需显式切 windows 才走真路径。
void _windows() =>
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;

void _resetWindows() => debugDefaultTargetPlatformOverride = null;

bool _groupFocused(WidgetTester tester, String name) {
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

void main() {
  test('拖放解析：json/py/js 分类，不支持与隐藏文件跳过', () {
    expect(classifyDropFile(r'D:\配置\接口.JSON'), DropImportKind.config);
    expect(classifyDropFile('/home/u/spider.Py'), DropImportKind.python);
    expect(classifyDropFile(r'C:\a\b.js'), DropImportKind.javascript);
    expect(classifyDropFile('/tmp/movie.mp4'), DropImportKind.unsupported);
    expect(classifyDropFile('/tmp/.hidden.py'), DropImportKind.unsupported);
    final plan = planDropImport([
      '/a/one.json',
      '/a/two.py',
      '/a/three.txt',
      '/a/four.js',
    ]);
    expect(plan.configs, ['/a/one.json']);
    expect(plan.scripts, ['/a/two.py', '/a/four.js']);
    expect(plan.unsupported, ['/a/three.txt']);
  });

  test('拖放导入：不支持文件与不存在配置都报原因不假成功', () async {
    final store = await openStore();
    final repo = FakeRepository();
    final skipped = await importDroppedFiles(
      repository: repo,
      store: store,
      paths: ['/tmp/movie.mp4'],
    );
    expect(skipped, contains('已跳过 1 个不支持的文件'));
    final missing = await importDroppedFiles(
      repository: repo,
      store: store,
      paths: ['/tmp/no-such-config-xyz.json'],
    );
    expect(missing, contains('文件不存在'));
    expect(missing, contains('失败'));
  });

  testWidgets('设置 pcTv：两栏首焦分组，方向键切组，旧 PC 开关可切', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = await openStore();
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        formFactor: FormFactor.window,
        pcTvLayout: true,
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: SettingsPage(store: store),
        ),
      ),
    );
    await _pump(tester);
    await _pump(tester);
    expect(_groupFocused(tester, 'playback'), isTrue, reason: '首焦落当前分组');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_groupFocused(tester, 'appearance'), isTrue);
    await _pump(tester);
    expect(find.text('语言'), findsWidgets, reason: '详情随方向键切组');
    expect(find.text('旧 PC 形态'), findsOneWidget, reason: 'window 显示保险开关');
    expect(store.pcLegacyLayout, isFalse);
    final tile = find.ancestor(
      of: find.text('旧 PC 形态'),
      matching: find.byType(SwitchListTile),
    );
    await tester.ensureVisible(tile);
    await _pump(tester);
    await tester.tap(tile);
    await _pump(tester);
    expect(store.pcLegacyLayout, isTrue, reason: '开关真落盘');
    // 右键进详情、左边缘回分组（段表）。
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_groupFocused(tester, 'appearance'), isFalse, reason: '右键进详情');
    for (var i = 0; i < 8 && !_groupFocused(tester, 'appearance'); i++) {
      await _key(tester, LogicalKeyboardKey.arrowLeft);
    }
    expect(_groupFocused(tester, 'appearance'), isTrue, reason: '左边缘回分组');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('设置 pcTv：真键盘搜索出结果，搜索框左键不退页', (tester) async {
    _windows();
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = await openStore();
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        formFactor: FormFactor.window,
        pcTvLayout: true,
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: SettingsPage(store: store),
        ),
      ),
    );
    await _pump(tester);
    await _pump(tester);
    await tester.enterText(find.byType(TextField).first, '旧 PC');
    await _pump(tester);
    expect(find.text('旧 PC 形态'), findsWidgets, reason: '搜索命中保险开关');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(find.text('设置'), findsWidgets, reason: '左键移光标不退页');
    _resetWindows();
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('设置电视形态：不出现旧 PC 开关', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = await openStore();
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        formFactor: FormFactor.television,
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: SettingsPage(store: store, initialGroup: null),
        ),
      ),
    );
    await _pump(tester);
    await _pump(tester);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    await _pump(tester);
    expect(find.text('语言'), findsWidgets);
    expect(find.text('旧 PC 形态'), findsNothing);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('下载 pcTv：TV 版式首焦页签，右键菜单暂停真执行', (tester) async {
    _windows();
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = await openStore();
    final item = drama('d1', title: '下载中的剧');
    final repo = FakeRepository()
      ..jobs = [
        DownloadJob(
          id: '${item.id}:1',
          drama: item,
          episode: Episode(const {}, 1),
          state: 'downloading',
          progress: .5,
          bytes: 1024,
        ),
        DownloadJob(
          id: '${item.id}:2',
          drama: item,
          episode: Episode(const {}, 2),
          state: 'completed',
          progress: 1,
          bytes: 2048,
        ),
      ];
    final overview = DownloadOverview(
      repo,
      store,
      interval: const Duration(hours: 1),
    );
    final converter = DownloadConverter(repo, overview);
    final merges = MergeQueue(repo);
    await tester.runAsync(() => overview.refresh());
    await tester.pumpWidget(
      AppScope(
        repository: repo,
        formFactor: FormFactor.window,
        pcTvLayout: true,
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: DownloadsPage(
            store: store,
            downloads: overview,
            converter: converter,
            merges: merges,
          ),
        ),
      ),
    );
    await _pump(tester);
    await _pump(tester);
    expect(find.text('下载任务'), findsOneWidget, reason: 'pcTv 走 TV 下载版式');
    expect(find.text('全部'), findsWidgets);
    expect(find.text('已保留视频'), findsOneWidget);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'tv-downloads-tab-all',
      reason: '首焦落当前页签',
    );
    // 方向键下到搜索/列表段表可达。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      isNot('tv-downloads-tab-all'),
    );
    // 右键合集行出菜单，暂停复用批量命令真执行。
    await tester.tap(find.text('下载中的剧'), buttons: kSecondaryButton);
    await _pump(tester);
    expect(find.text('暂停下载'), findsOneWidget);
    expect(find.text('保留视频'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    await tester.tap(find.text('暂停下载'));
    await _pump(tester);
    await _pump(tester);
    expect(repo.controls, contains('pause|${item.id}:1'));
    overview.dispose();
    converter.dispose();
    merges.dispose();
    _resetWindows();
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('拖放遮罩：window 拖入高亮，落文件反馈跳过原因', (tester) async {
    _windows();
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = await openStore();
    final controller = DesktopDropImportController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        formFactor: FormFactor.window,
        pcTvLayout: true,
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: DesktopDropImport(
              store: store,
              controller: controller,
              child: const Center(child: Text('内容')),
            ),
          ),
        ),
      ),
    );
    await _pump(tester);
    controller.setDragging(true);
    await _pump(tester);
    expect(find.textContaining('松开导入'), findsOneWidget);
    final message = await tester.runAsync(
      () => controller.drop(['/tmp/movie.mp4']),
    );
    await _pump(tester);
    expect(message, contains('已跳过'));
    expect(find.textContaining('松开导入'), findsNothing);
    expect(find.textContaining('已跳过'), findsWidgets, reason: '结果 SnackBar 反馈');
    // 非 window 不接事件。
    expect(File('/tmp/movie.mp4').existsSync(), isFalse);
    _resetWindows();
  }, timeout: const Timeout(Duration(seconds: 90)));
}
