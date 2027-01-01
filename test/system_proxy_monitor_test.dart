import 'dart:async';

import 'package:duanju_app/resource_settings.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Stop each monitor inside its widget callback before timer invariants run.
  const interval = Duration(seconds: 4);
  const channel = MethodChannel('duanju/device');
  const direct = {'http': '', 'https': '', 'bypass': <String>[], 'pac': false};
  final configured = {...direct, 'http': 'http://proxy.test:8080'};

  testWidgets('resume corrects an older proxy update that was already issued', (
    tester,
  ) async {
    final updating = Completer<void>();
    final updates = <Map<String, dynamic>>[];
    var reads = 0;
    final monitor = SystemProxyMonitor.startForTesting(
      (value) async {
        updates.add(value);
        if (value['http'] == configured['http']) await updating.future;
      },
      readProxy: () async => switch (++reads) {
        1 => {...direct, 'networkId': 100},
        2 => {...configured, 'networkId': 101},
        _ => {...direct, 'networkId': 102},
      },
    );
    addTearDown(SystemProxyMonitor.stop);
    try {
      await tester.pump();
      final pending = monitor.refresh();
      await tester.pump();
      expect(updates, [direct, configured]);
      monitor.didChangeAppLifecycleState(AppLifecycleState.paused);
      monitor.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      updating.complete();
      await pending;
      await tester.pump();
      await monitor.refresh();
      expect(updates, [direct, configured, direct]);
    } finally {
      SystemProxyMonitor.stop();
    }
  });

  testWidgets('network changes reset with an unchanged proxy only once', (
    tester,
  ) async {
    var networkId = 100;
    var resets = 0;
    final updates = <Map<String, dynamic>>[];
    final monitor = SystemProxyMonitor.startForTesting(
      (value) async => updates.add(value),
      readProxy: () async => {...configured, 'networkId': networkId},
      resetNetwork: () async {
        resets++;
      },
    );
    addTearDown(SystemProxyMonitor.stop);
    try {
      await tester.pump();
      await monitor.refresh();
      expect(updates, [configured]);
      expect(resets, 0);
      networkId = 101;
      await monitor.refresh();
      await monitor.refresh();
      expect(updates, [configured]);
      expect(resets, 1);
      networkId = 0;
      await monitor.refresh();
      expect(resets, 2, reason: 'disconnect is a valid network change');
      networkId = 102;
      await monitor.refresh();
      expect(resets, 3, reason: 'reconnection changes the default network');
    } finally {
      SystemProxyMonitor.stop();
    }
  });

  testWidgets('missing and failed network reads retain the known route', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    var reads = 0;
    var resets = 0;
    final updates = <Map<String, dynamic>>[];
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => switch (++reads) {
        1 => {...configured, 'networkId': 100},
        2 => throw PlatformException(code: 'device'),
        3 => {...direct, 'networkId': 'unknown'},
        4 => configured,
        _ => {...configured, 'networkId': 101},
      },
    );
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      SystemProxyMonitor.stop();
    });
    final monitor = SystemProxyMonitor.startForTesting(
      (value) async => updates.add(value),
      resetNetwork: () async {
        resets++;
      },
    );
    try {
      await tester.pump();
      for (var i = 0; i < 3; i++) {
        await monitor.refresh();
        expect(updates, [configured]);
        expect(resets, 0);
      }
      await monitor.refresh();
      expect(updates, [configured]);
      expect(resets, 1);
    } finally {
      messenger.setMockMethodCallHandler(channel, null);
      SystemProxyMonitor.stop();
    }
  });

  testWidgets('late network snapshots cannot replace the resumed network', (
    tester,
  ) async {
    final late = Completer<Map<String, dynamic>?>();
    var reads = 0;
    var resets = 0;
    final monitor = SystemProxyMonitor.startForTesting(
      (_) async {},
      readProxy: () async => switch (++reads) {
        1 => {...direct, 'networkId': 100},
        2 => late.future,
        _ => {...direct, 'networkId': 101},
      },
      resetNetwork: () async {
        resets++;
      },
    );
    addTearDown(SystemProxyMonitor.stop);
    try {
      await tester.pump();
      final pending = monitor.refresh();
      monitor.didChangeAppLifecycleState(AppLifecycleState.paused);
      monitor.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      late.complete({...direct, 'networkId': 999});
      await pending;
      await monitor.refresh();
      expect(resets, 1);
    } finally {
      SystemProxyMonitor.stop();
    }
  });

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
