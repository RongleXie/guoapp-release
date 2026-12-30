import 'package:duanju_app/ui/player/ohos_pip_restore_marker.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only explicit OHOS non-private visible restores allow diagnostics', () {
    const enabled = bool.fromEnvironment('GUOAPP_OHOS_PIP_DIAGNOSTICS');
    expect(ohosPipDiagnosticsEnabled, enabled);
    expect(
      showOhosPipRestoreDiagnostics(
        harmonyOS: true,
        incognito: false,
        shown: false,
        sequence: 1,
      ),
      enabled,
    );
    for (final values in [
      (false, false, false, 1),
      (true, true, false, 1),
      (true, false, true, 1),
      (true, false, false, 0),
    ]) {
      expect(
        showOhosPipRestoreDiagnostics(
          harmonyOS: values.$1,
          incognito: values.$2,
          shown: values.$3,
          sequence: values.$4,
        ),
        isFalse,
      );
    }
  });

  Future<void> show(
    WidgetTester tester, {
    int sequence = 1,
    bool tickers = true,
    required List<String> logs,
  }) => tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: TickerMode(
        enabled: tickers,
        child: OhosPipRestoreMarker(sequence: sequence, onTrace: logs.add),
      ),
    ),
  );

  testWidgets('marker updates locally and stops after its finite budget', (
    tester,
  ) async {
    final logs = <String>[];
    await show(tester, logs: logs);
    expect(find.text('PiP r1 f0'), findsOneWidget);
    expect(find.byType(IgnorePointer), findsOneWidget);
    expect(find.byType(ExcludeSemantics), findsOneWidget);
    expect(find.byType(RepaintBoundary), findsAtLeastNWidgets(1));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('PiP r1 f1'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(find.textContaining('PiP r'), findsNothing);
    final count = logs.length;
    await tester.pump(const Duration(seconds: 1));
    expect(logs, hasLength(count));
    expect(logs.every((line) => !line.contains('surface')), isTrue);
    expect(
      logs.any(
        (line) => line.contains('GUOAPP_OHOS_PIP_RESTORE_DIAGNOSTICS_V1'),
      ),
      isTrue,
    );
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('new restore invalidates the previous counter and callbacks', (
    tester,
  ) async {
    final logs = <String>[];
    await show(tester, logs: logs);
    await tester.pump(const Duration(milliseconds: 100));
    await show(tester, logs: logs, sequence: 2);
    expect(find.text('PiP r2 f0'), findsOneWidget);
    final previousCount = logs
        .where((line) => line.contains('restore=1 '))
        .length;
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('PiP r2 f1'), findsOneWidget);
    expect(
      logs.where((line) => line.contains('restore=1 ')),
      hasLength(previousCount),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    final count = logs.length;
    await tester.pump(const Duration(seconds: 1));
    expect(logs, hasLength(count));
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets(
    'a delayed Flutter frame only logs the counter it actually builds',
    (tester) async {
      final logs = <String>[];
      await show(tester, logs: logs);
      logs.clear();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('PiP r1 f3'), findsOneWidget);
      expect(logs, hasLength(1));
      expect(logs.single, contains('tick=3 '));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('background and muted tickers cancel without stale resumption', (
    tester,
  ) async {
    final logs = <String>[];
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await show(tester, logs: logs);
    await tester.pump(const Duration(milliseconds: 100));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    final count = logs.length;
    await tester.pump(const Duration(seconds: 1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(logs, hasLength(count));
    expect(find.textContaining('PiP r'), findsNothing);
    await show(tester, logs: logs, sequence: 2);
    expect(find.text('PiP r2 f0'), findsOneWidget);
    await show(tester, logs: logs, sequence: 2, tickers: false);
    final mutedCount = logs.length;
    await tester.pump(const Duration(seconds: 1));
    await show(tester, logs: logs, sequence: 2);
    expect(logs, hasLength(mutedCount));
    expect(find.textContaining('PiP r'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('first foreground starts a restore created before resumed', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    final logs = <String>[];
    await show(tester, logs: logs);
    expect(find.textContaining('PiP r'), findsNothing);
    expect(logs, isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text('PiP r1 f0'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('PiP r1 f1'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('diagnostic callback failures do not affect the widget', (
    tester,
  ) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: OhosPipRestoreMarker(
          sequence: 1,
          onTrace: (_) => throw StateError('diagnostic only'),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    expect(find.text('PiP r1 f1'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  }, timeout: const Timeout(Duration(seconds: 90)));
}
