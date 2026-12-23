import 'dart:async';

import 'package:duanju_app/app_device.dart';
import 'package:duanju_app/ui/player/landscape_player_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(AppDevice.channel, null));

  Widget status({bool active = true, bool onStage = true, bool ohos = true}) =>
      MaterialApp(
        home: TickerMode(
          enabled: onStage,
          child: PlayerSystemStatus(
            active: active,
            showClock: false,
            isHarmonyOS: ohos,
          ),
        ),
      );

  testWidgets('鸿蒙控件持续显示时两秒刷新充拔电，其他平台维持二十秒间隔', (tester) async {
    for (final ohos in [true, false]) {
      var calls = 0;
      messenger.setMockMethodCallHandler(AppDevice.channel, (_) async {
        calls++;
        return {'level': 42, 'charging': calls == 2};
      });
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(status(ohos: ohos));
      final interval = Duration(seconds: ohos ? 2 : 20);
      await tester.pump(interval - const Duration(milliseconds: 1));
      expect(calls, 1);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(calls, 2);
      expect(find.byIcon(Icons.battery_charging_full_rounded), findsOneWidget);
      await tester.pump(interval);
      await tester.pump();
      expect(calls, 3);
      expect(find.byIcon(Icons.battery_charging_full_rounded), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('菜单隐藏、离开当前页和切后台时停止读取，重新可见时立即刷新', (tester) async {
    var calls = 0;
    var charging = false;
    messenger.setMockMethodCallHandler(AppDevice.channel, (call) async {
      expect(call.method, 'battery');
      calls++;
      return {'level': 42, 'charging': charging};
    });
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(status(active: false));
    expect(calls, 0);
    await tester.pumpWidget(status());
    await tester.pump();
    expect(calls, 1);
    expect(find.text('42%'), findsOneWidget);

    await tester.pumpWidget(status(active: false));
    await tester.pump(const Duration(minutes: 1));
    expect(calls, 1);
    charging = true;
    await tester.pumpWidget(status());
    await tester.pump();
    expect(calls, 2);
    expect(find.byIcon(Icons.battery_charging_full_rounded), findsOneWidget);

    await tester.pumpWidget(status(onStage: false));
    await tester.pump(const Duration(minutes: 1));
    expect(calls, 2);
    await tester.pumpWidget(status());
    expect(calls, 3);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump(const Duration(minutes: 1));
    expect(calls, 3);
    charging = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(calls, 4);
    expect(find.byIcon(Icons.battery_charging_full_rounded), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(minutes: 1));
    expect(calls, 4);
  });

  testWidgets('透明路由覆盖播放器时也停止读取，返回后立即刷新', (tester) async {
    var calls = 0;
    messenger.setMockMethodCallHandler(AppDevice.channel, (_) async {
      calls++;
      return {'level': 89, 'charging': false};
    });
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(status());
    await tester.pumpAndSettle();
    expect(calls, 1);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      navigator.push<void>(
        PageRouteBuilder<void>(
          opaque: false,
          pageBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 1));
    expect(calls, 1);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(calls, 2);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('切换可见性后，旧电量请求不能覆盖新值或重复启动定时器', (tester) async {
    var calls = 0;
    final stale = Completer<Object?>();
    messenger.setMockMethodCallHandler(AppDevice.channel, (_) async {
      if (++calls == 1) return stale.future;
      return {'level': 80, 'charging': false};
    });
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(status());
    await tester.pumpWidget(status(active: false));
    await tester.pumpWidget(status());
    await tester.pump();
    expect(find.text('80%'), findsOneWidget);
    stale.complete({'level': 20, 'charging': true});
    await tester.pump();
    expect(find.text('80%'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(calls, 3);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('电量读取超时后可自行恢复，迟到结果不会重写显示', (tester) async {
    var calls = 0;
    final stale = Completer<Object?>();
    messenger.setMockMethodCallHandler(AppDevice.channel, (_) async {
      if (++calls == 1) return stale.future;
      return {'level': 100, 'charging': true};
    });
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(status());
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(calls, 2);
    expect(find.text('100%'), findsOneWidget);
    stale.complete({'level': 0, 'charging': false});
    await tester.pump();
    expect(find.text('100%'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
