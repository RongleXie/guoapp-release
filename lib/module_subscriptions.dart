import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'app_language.dart';

/// A repository is identified by its logical index URL, including its branch.
/// Known mirrors identify the same repository and remain transport details.
String normalizeModuleIndexUrl(String value) {
  var uri = Uri.tryParse(value.trim());
  if (uri == null ||
      !{'http', 'https'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      value.trim().contains(RegExp(r'[\s\\\x00-\x1f]'))) {
    throw FormatException(tr('请填写有效的 HTTP 或 HTTPS 仓库地址'));
  }
  const proxies = {
    'gh-proxy.org',
    'gh-proxy.com',
    'edgeone.gh-proxy.org',
    'ghfast.top',
  };
  if (proxies.contains(uri.host) && uri.path.startsWith('/https://')) {
    return normalizeModuleIndexUrl(
      uri.path.substring(1) + (uri.hasQuery ? '?${uri.query}' : ''),
    );
  }
  var parts = uri.pathSegments.toList();
  if (uri.host == 'github.com' &&
      parts.length >= 5 &&
      {'blob', 'raw'}.contains(parts[2])) {
    parts.removeAt(2);
    if (parts.length >= 6 && parts[2] == 'refs' && parts[3] == 'heads') {
      parts.removeRange(2, 4);
    }
    uri = uri.replace(host: 'raw.githubusercontent.com', pathSegments: parts);
  } else if ({
        'cdn.jsdelivr.net',
        'fastly.jsdelivr.net',
        'testingcf.jsdelivr.net',
      }.contains(uri.host) &&
      parts.length >= 4 &&
      parts[0] == 'gh') {
    final split = parts[2].lastIndexOf('@');
    if (split > 0 && split < parts[2].length - 1) {
      uri = uri.replace(
        host: 'raw.githubusercontent.com',
        pathSegments: [
          parts[1],
          parts[2].substring(0, split),
          parts[2].substring(split + 1),
          ...parts.skip(3),
        ],
      );
    }
  }
  parts = uri.pathSegments.toList();
  if (uri.host == 'raw.githubusercontent.com' &&
      parts.length >= 6 &&
      parts[2] == 'refs' &&
      parts[3] == 'heads') {
    parts.removeRange(2, 4);
    uri = uri.replace(pathSegments: parts);
  }
  return uri
      .replace(fragment: '')
      .normalizePath()
      .toString()
      .replaceFirst(RegExp(r'#$'), '');
}

String moduleRepositoryLabel(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return tr('未知来源');
  return '${uri.host}${uri.path}';
}

String _defaultModuleRepositoryName(String url) {
  final label = moduleRepositoryLabel(url);
  if (label.length <= 128) return label;
  var end = 128;
  final last = label.codeUnitAt(end - 1);
  if (last >= 0xd800 && last <= 0xdbff) end--;
  return label.substring(0, end);
}

bool shareableModuleRepository(String url) {
  final uri = Uri.tryParse(url);
  return uri != null && uri.userInfo.isEmpty && !uri.hasQuery;
}

class ModuleSubscription {
  const ModuleSubscription({
    required this.name,
    required this.url,
    this.enabled = true,
  });
  factory ModuleSubscription.fromJson(Map<String, dynamic> json) {
    final name = json['name'];
    if (name is! String ||
        name.trim().isEmpty ||
        name.length > 128 ||
        json['url'] is! String ||
        (json.containsKey('enabled') && json['enabled'] is! bool)) {
      throw FormatException(tr('仓库信息无效'));
    }
    return ModuleSubscription(
      name: name.trim(),
      url: normalizeModuleIndexUrl(json['url'] as String),
      enabled: json['enabled'] != false,
    );
  }
  final String name;
  final String url;
  final bool enabled;
  Map<String, Object> toJson() => {
    'name': name,
    'url': url,
    'enabled': enabled,
  };
}

class ModuleSubscriptions {
  ModuleSubscriptions(this.preferences);
  static const storageKey = 'moduleSubscriptions.v1';
  final SharedPreferences preferences;

  List<ModuleSubscription> get sources {
    final raw = preferences.getString(storageKey);
    if (raw != null) {
      try {
        final data = jsonDecode(raw);
        if (data is! Map || data['version'] != 1 || data['sources'] is! List) {
          return const [];
        }
        final result = <String, ModuleSubscription>{};
        for (final row in data['sources'] as List) {
          try {
            final source = ModuleSubscription.fromJson(
              Map<String, dynamic>.from(row as Map),
            );
            result.putIfAbsent(source.url, () => source);
          } catch (_) {}
        }
        return List.unmodifiable(result.values);
      } catch (_) {
        return const [];
      }
    }
    // Preserve a legacy URL even if its loaded flag is absent. It stays disabled
    // until the user loads it, matching the previous clear/default semantics.
    final legacy = preferences.getString('moduleIndexUrl');
    if (legacy == null || legacy.trim().isEmpty) return const [];
    try {
      final url = normalizeModuleIndexUrl(legacy);
      return [
        ModuleSubscription(
          name: _defaultModuleRepositoryName(url),
          url: url,
          enabled: preferences.getBool('moduleIndexLoaded') == true,
        ),
      ];
    } catch (_) {
      return const [];
    }
  }

  String? get selected {
    final raw = preferences.getString(storageKey);
    if (raw != null) {
      try {
        final data = jsonDecode(raw);
        if (data is Map &&
            data['selected'] is String &&
            sources.any(
              (source) => source.url == data['selected'] && source.enabled,
            )) {
          return data['selected'] as String;
        }
      } catch (_) {}
    }
    return sources.where((source) => source.enabled).firstOrNull?.url;
  }

  bool enabled(String url) =>
      sources.any((source) => source.url == url && source.enabled);
  // The full configuration is the revision token for asynchronous callers.
  String get revision =>
      preferences.getString(storageKey) ??
      jsonEncode([for (final source in sources) source.toJson()]);

  Future<void> save(List<ModuleSubscription> next, {String? selected}) async {
    final unique = <String, ModuleSubscription>{};
    for (final source in next) {
      final valid = ModuleSubscription.fromJson(source.toJson());
      if (unique.containsKey(valid.url)) {
        throw FormatException(tr('已经添加过这个仓库地址'));
      }
      unique[valid.url] = valid;
    }
    final active = unique[selected]?.enabled == true
        ? selected
        : unique.values.where((source) => source.enabled).firstOrNull?.url;
    var generation = 0;
    try {
      generation =
          (jsonDecode(preferences.getString(storageKey) ?? '{}')
                  as Map)['generation']
              as int? ??
          0;
    } catch (_) {}
    if (!await preferences.setString(
      storageKey,
      jsonEncode({
        'generation': generation + 1,
        'version': 1,
        'selected': active,
        'sources': [for (final source in unique.values) source.toJson()],
      }),
    )) {
      throw StateError(tr('仓库设置未能保存'));
    }
    // The versioned record above owns state. Keep legacy readers compatible.
    try {
      if (active == null) {
        await preferences.remove('moduleIndexUrl');
        await preferences.remove('moduleIndexLoaded');
      } else {
        await preferences.setString('moduleIndexUrl', active);
        await preferences.setBool('moduleIndexLoaded', true);
      }
    } catch (_) {}
  }

  Future<void> add(String address, {String? name}) async {
    final url = normalizeModuleIndexUrl(address);
    final old = sources;
    await save([
      for (final source in old)
        if (source.url != url) source,
      ModuleSubscription(
        name:
            name ??
            old.where((source) => source.url == url).firstOrNull?.name ??
            _defaultModuleRepositoryName(url),
        url: url,
      ),
    ], selected: url);
  }

  Future<void> clear() => save(const []);
}
