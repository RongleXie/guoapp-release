import 'dart:async';

import 'package:duanju_app/resource_settings.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const interval = Duration(seconds: 4);
  const channel = MethodChannel('duanju/device');
  const direct = {'http': '', 'https': '', 'bypass': <String>[], 'pac': false};
  final configured = {...direct, 'http': 'http://proxy.test:8080'};

  testWidgets('timeout keeps the last route and ignores a late snapshot', (
    tester,
  ) async {
    final late = Completer<Map<String, dynamic>?>();
    final updates = <Map<String, dynamic>>[];
    var reads = 0;
    final monitor = SystemProxyMonitor.startForTesting(
      (value) async => updates.add(value),
      interval: interval,
      readProxy: () async => switch (++reads) {
        1 => configured,
        2 => late.future,
        _ => {...configured, 'http': 'http://fresh.test:8080'},
      },
    );
    await tester.pump();
    await tester.pump(interval);
    await monitor.refresh();
    expect(reads, 2);
    await tester.pump(const Duration(seconds: 3));
    expect(updates, [configured]);
    await tester.pump(const Duration(seconds: 1));
    late.complete(direct);
    await tester.pump();
    expect(reads, 3);
    expect(updates, hasLength(2));
    expect(updates.last['http'], 'http://fresh.test:8080');
    SystemProxyMonitor.stop();
  });

  testWidgets('resume and replacement discard older outstanding reads', (
    tester,
  ) async {
    final reads = <Completer<Map<String, dynamic>?>>[];
    final updates = <Map<String, dynamic>>[];
    final monitor = SystemProxyMonitor.startForTesting(
      (value) async => updates.add(value),
      readProxy: () {
        final read = Completer<Map<String, dynamic>?>();
        reads.add(read);
        return read.future;
      },
    );
    monitor.didChangeAppLifecycleState(AppLifecycleState.paused);
    await monitor.refresh();
    expect(reads, hasLength(1));
    monitor.didChangeAppLifecycleState(AppLifecycleState.resumed);
    reads.first.complete(direct);
    await tester.pump();
    await monitor.refresh();
    expect(reads, hasLength(2));
    SystemProxyMonitor.startForTesting(
      (value) async => updates.add(value),
      readProxy: () async => configured,
    );
    reads.last.complete(direct);
    await tester.pump();
    expect(updates, [configured]);
    SystemProxyMonitor.stop();
  });

  testWidgets('bad channel data and errors retain the proxy until cleared', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final previousPrint = debugPrint;
    final logs = <String?>[];
    final updates = <Map<String, dynamic>>[];
    var reads = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'systemProxy');
      return switch (++reads) {
        1 => configured,
        2 => throw PlatformException(code: 'device', message: 'private.test'),
        3 => null,
        4 => <String, dynamic>{},
        5 => {
          ...direct,
          'bypass': [null],
        },
        _ => direct,
      };
    });
    debugPrint = (message, {wrapWidth}) => logs.add(message);
    try {
      final monitor = SystemProxyMonitor.startForTesting(
        (value) async => updates.add(value),
      );
      await tester.pump();
      for (var i = 0; i < 4; i++) {
        await monitor.refresh();
        expect(updates, [configured]);
      }
      await monitor.refresh();
      expect(updates, [configured, direct]);
      expect(logs.join(), contains('PlatformException'));
      expect(logs.join(), isNot(contains('private.test')));
    } finally {
      debugPrint = previousPrint;
      messenger.setMockMethodCallHandler(channel, null);
      SystemProxyMonitor.stop();
    }
  });
}
