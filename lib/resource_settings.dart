import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'models.dart';

class ResourceSettings {
  const ResourceSettings({
    this.proxyMode = 'auto',
    this.proxyUrl = '',
    this.catalogConcurrency = 3,
    this.downloadConcurrency = 2,
    this.downloadBySource = false,
    this.filterHlsAds = true,
    this.warning = '',
    this.systemProxyStatus = '',
    this.sourceProxies = const {},
  });
  final String proxyMode, proxyUrl, warning, systemProxyStatus;
  final int catalogConcurrency, downloadConcurrency;
  final bool downloadBySource, filterHlsAds;
  final Map<String, SourceProxy> sourceProxies;

  factory ResourceSettings.fromJson(Map<String, dynamic> data) =>
      ResourceSettings(
        proxyMode: data['proxyMode'] as String? ?? 'auto',
        proxyUrl: data['proxyUrl'] as String? ?? '',
        catalogConcurrency: intValue(data['catalogConcurrency']),
        downloadConcurrency: intValue(data['downloadConcurrency']),
        downloadBySource: data['downloadBySource'] == true,
        filterHlsAds: data['filterHlsAds'] != false,
        warning: data['warning'] as String? ?? '',
        systemProxyStatus: data['systemProxyStatus'] as String? ?? '',
        sourceProxies: {
          for (final MapEntry(:key, :value)
              in (data['sourceProxies'] as Map? ?? const {}).entries)
            if (key is String && value is Map)
              key: SourceProxy(
                value['mode'] as String? ?? 'auto',
                value['url'] as String? ?? '',
              ),
        },
      );

  ResourceSettings copyWith({
    String? proxyMode,
    String? proxyUrl,
    int? catalogConcurrency,
    int? downloadConcurrency,
    bool? downloadBySource,
    bool? filterHlsAds,
    Map<String, SourceProxy>? sourceProxies,
  }) => ResourceSettings(
    proxyMode: proxyMode ?? this.proxyMode,
    proxyUrl: proxyUrl ?? this.proxyUrl,
    catalogConcurrency: catalogConcurrency ?? this.catalogConcurrency,
    downloadConcurrency: downloadConcurrency ?? this.downloadConcurrency,
    downloadBySource: downloadBySource ?? this.downloadBySource,
    filterHlsAds: filterHlsAds ?? this.filterHlsAds,
    warning: warning,
    systemProxyStatus: systemProxyStatus,
    sourceProxies: sourceProxies ?? this.sourceProxies,
  );

  ResourceSettings withSourceProxy(String group, SourceProxy? proxy) =>
      copyWith(
        sourceProxies: {
          for (final entry in sourceProxies.entries)
            if (entry.key != group) entry.key: entry.value,
          group: ?proxy,
        },
      );

  Map<String, dynamic> toJson() => {
    'proxyMode': proxyMode,
    'proxyUrl': proxyUrl,
    'catalogConcurrency': catalogConcurrency,
    'downloadConcurrency': downloadConcurrency,
    'downloadBySource': downloadBySource,
    'filterHlsAds': filterHlsAds,
    'sourceProxies': {
      for (final MapEntry(:key, :value) in sourceProxies.entries)
        key: {'mode': value.mode, if (value.mode == 'manual') 'url': value.url},
    },
  };
}

class SourceProxy {
  const SourceProxy(this.mode, [this.url = '']);
  final String mode, url;
}

class SystemProxyMonitor with WidgetsBindingObserver {
  SystemProxyMonitor._(
    this.update, {
    this.interval = _defaultInterval,
    Future<Map<String, dynamic>?> Function()? readProxy,
    this.resetNetwork,
  }) : _readProxy = readProxy ?? _defaultReadProxy;

  static const _defaultInterval = Duration(seconds: 60);
  static const _readTimeout = Duration(seconds: 3);
  final Future<void> Function(Map<String, dynamic>) update;
  final Duration interval;
  final Future<Map<String, dynamic>?> Function() _readProxy;
  final Future<void> Function()? resetNetwork;
  static SystemProxyMonitor? _current;
  Timer? _timer;
  Object? _pending;
  Map<String, dynamic>? _lastProxy;
  int? _networkId;
  static Future<void>? _updates;

  static Future<Map<String, dynamic>?> _defaultReadProxy() async {
    final snapshot = await const MethodChannel(
      'duanju/device',
    ).invokeMapMethod<String, dynamic>('systemProxy');
    // An incomplete response must not silently clear the last working route.
    final bypass = snapshot?['bypass'];
    if (snapshot?['http'] is! String ||
        snapshot?['https'] is! String ||
        snapshot?['pac'] is! bool ||
        bypass is! List ||
        bypass.any((entry) => entry is! String) ||
        (snapshot!.containsKey('networkId') &&
            (snapshot['networkId'] is! int || snapshot['networkId'] < 0))) {
      throw const FormatException('Invalid system proxy snapshot');
    }
    return snapshot;
  }

  static void start(
    Future<void> Function(Map<String, dynamic>) update, {
    Future<void> Function()? resetNetwork,
  }) {
    if (!Platform.isAndroid &&
        !Platform.isIOS &&
        !Platform.isMacOS &&
        Platform.operatingSystem != 'ohos') {
      return;
    }
    _start(
      update,
      interval: Platform.operatingSystem == 'ohos'
          ? const Duration(seconds: 4)
          : _defaultInterval,
      resetNetwork: resetNetwork,
    );
  }

  @visibleForTesting
  static SystemProxyMonitor startForTesting(
    Future<void> Function(Map<String, dynamic>) update, {
    Duration interval = _defaultInterval,
    Future<Map<String, dynamic>?> Function()? readProxy,
    Future<void> Function()? resetNetwork,
  }) => _start(
    update,
    interval: interval,
    readProxy: readProxy,
    resetNetwork: resetNetwork,
  );

  static SystemProxyMonitor _start(
    Future<void> Function(Map<String, dynamic>) update, {
    Duration interval = _defaultInterval,
    Future<Map<String, dynamic>?> Function()? readProxy,
    Future<void> Function()? resetNetwork,
  }) {
    stop();
    final monitor = SystemProxyMonitor._(
      update,
      interval: interval,
      readProxy: readProxy,
      resetNetwork: resetNetwork,
    );
    _current = monitor;
    WidgetsBinding.instance.addObserver(monitor);
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) {
      monitor._startTimer();
      unawaited(monitor.refresh());
    }
    return monitor;
  }

  static void stop() {
    final current = _current;
    if (current == null) return;
    _current = null;
    current._stopTimer();
    WidgetsBinding.instance.removeObserver(current);
  }

  @visibleForTesting
  bool get polling => _timer?.isActive ?? false;

  void _startTimer() {
    _timer ??= Timer.periodic(interval, (_) => unawaited(refresh()));
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
    _pending = null;
  }

  Future<void> refresh() async {
    if (_timer == null || _pending != null) return;
    final request = _pending = Object();
    try {
      final result = await _readProxy().timeout(_readTimeout);
      if (_pending != request) return;
      if (result == null) throw StateError('Missing system proxy snapshot');
      // Older hosts omit networkId. Keep their last known network until a
      // valid reading is available, including zero for a disconnected device.
      final networkId = result['networkId'] as int?;
      final proxy = Map<String, dynamic>.of(result)..remove('networkId');
      final applying = (_updates ?? Future<void>.value()).then((_) async {
        if (_pending != request) return;
        final previous = _lastProxy;
        final proxyChanged =
            previous == null ||
            previous['http'] != proxy['http'] ||
            previous['https'] != proxy['https'] ||
            previous['pac'] != proxy['pac'] ||
            !listEquals(previous['bypass'] as List?, proxy['bypass'] as List?);
        final networkChanged =
            networkId != null && _networkId != null && networkId != _networkId;
        if (proxyChanged) {
          await update(proxy);
          // An already issued native update can finish after backgrounding.
          // Record what it applied so the next queued snapshot can correct it.
          _lastProxy = proxy;
        }
        if (_pending != request) return;
        // Updating a changed proxy already resets native routing. A network
        // change with the same proxy needs an explicit reset as well.
        if (networkChanged && !proxyChanged) await resetNetwork?.call();
        if (_pending != request) return;
        if (networkId != null) _networkId = networkId;
      });
      final queued = _updates = applying.catchError((Object _) {});
      try {
        await applying;
      } finally {
        if (identical(_updates, queued)) _updates = null;
      }
    } catch (error) {
      // Keep the last known route. Raw platform errors can contain proxy URLs.
      if (_pending == request) {
        debugPrint('System proxy refresh failed (${error.runtimeType})');
      }
    } finally {
      if (_pending == request) _pending = null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _startTimer();
        unawaited(refresh());
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _stopTimer();
    }
  }
}
