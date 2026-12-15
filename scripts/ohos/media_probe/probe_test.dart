import 'dart:async';

import 'package:duanju_app/main.dart' show ProbePage;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const channel = MethodChannel('guoapp/media_probe');
  final calls = <String>[];
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  Future<void> start(
    WidgetTester tester, {
    Future<Object?> Function(MethodCall)? respond,
  }) async {
    // Keep the result rows in view below the 16:9 texture on a phone screen.
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (respond != null) return respond(call);
      return call.method == 'prepare' ? 6 : null;
    });
    await tester.pumpWidget(
      MaterialApp(home: ProbePage(sample: () async => '/cache/probe.mp4')),
    );
    await tester.tap(find.text('AVPlayer'));
    await tester.pumpAndSettle();
  }

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    calls.clear();
  });

  testWidgets('exclusive playback, manual stop and timed replay', (
    tester,
  ) async {
    await start(tester);
    expect(calls, ['prepare', 'play']);
    expect(tester.widget<Texture>(find.byType(Texture)).textureId, 6);
    expect(find.textContaining('开始渲染 '), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'MPV'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('停止'));
    await tester.pumpAndSettle();
    expect(find.byType(Texture), findsNothing);
    await tester.tap(find.text('AVPlayer'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 12));
    await tester.pumpAndSettle();
    expect(calls, ['prepare', 'play', 'release', 'prepare', 'play', 'release']);
    expect(find.textContaining('定时停止'), findsOneWidget);
  });

  testWidgets('invalid texture is released without playing', (tester) async {
    await start(
      tester,
      respond: (call) async => call.method == 'prepare' ? -1 : null,
    );
    expect(calls, ['prepare', 'release']);
    expect(find.textContaining('失败'), findsOneWidget);
  });

  testWidgets('hidden app interrupts a pending render signal', (tester) async {
    final render = Completer<void>();
    await start(
      tester,
      respond: (call) async {
        if (call.method == 'prepare') return 7;
        if (call.method == 'play') await render.future;
        return null;
      },
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    render.complete();
    await tester.pumpAndSettle();
    expect(calls, ['prepare', 'play', 'release']);
    expect(find.byType(Texture), findsNothing);
    expect(find.textContaining('切至后台'), findsOneWidget);
  });

  testWidgets('an error after first render is reported on stop', (
    tester,
  ) async {
    await start(
      tester,
      respond: (call) async {
        if (call.method == 'prepare') return 7;
        if (call.method == 'release') throw PlatformException(code: 'playback');
        return null;
      },
    );
    await tester.tap(find.text('停止'));
    await tester.pumpAndSettle();
    expect(calls, ['prepare', 'play', 'release']);
    expect(find.textContaining('播放错误'), findsOneWidget);
    expect(find.text('播放器已提前释放'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'AVPlayer'))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('render timeout and failed release prevent another run', (
    tester,
  ) async {
    await start(
      tester,
      respond: (call) async {
        if (call.method == 'prepare') return 7;
        if (call.method == 'release') throw PlatformException(code: 'release');
        return Completer<Object?>().future;
      },
    );
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(calls, ['prepare', 'play', 'release']);
    expect(find.textContaining('等待超时'), findsOneWidget);
    expect(find.text('释放未确认，请重启应用'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'AVPlayer'))
          .onPressed,
      isNull,
    );
  });
}
