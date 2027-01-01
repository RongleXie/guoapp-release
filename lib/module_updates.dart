import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'app_language.dart';
import 'models.dart';
import 'source_modules.dart';
import 'core_bridge.dart';
import 'module_subscriptions.dart';

class ModuleUpdate {
  const ModuleUpdate(this.module, this.latest);
  final SourceModule module;
  final ModuleIndexEntry latest;
}

List<ModuleUpdate> availableModuleUpdates(
  List<SourceModule> installed,
  List<ModuleIndexEntry> entries,
  Map<String, String> ignored,
) {
  final latest = <String, ModuleIndexEntry>{};
  for (final entry in entries) {
    final previous = latest[entry.reminderKey];
    if (previous == null ||
        isNewerModuleVersion(entry.version, previous.version) ||
        entry.version == previous.version &&
            previous.bundled &&
            !entry.bundled) {
      latest[entry.reminderKey] = entry;
    }
  }
  return [
    for (final module in installed)
      // 红果走内置热更新通道，不在这里重复弹更新。
      if (module.id != hongguoSourceId)
        if (latest['${module.indexUrl}|${module.id}'] case final entry?)
          if (entry.matches(module) &&
              module.error.isEmpty &&
              isNewerModuleVersion(entry.version, module.version) &&
              ignored[entry.reminderKey] != entry.version)
            ModuleUpdate(module, entry),
  ];
}

class ModuleUpdatePreferences {
  ModuleUpdatePreferences(this.preferences);
  static const storageKey = 'moduleUpdates.ignored.v2';
  final SharedPreferences preferences;

  Map<String, String> get ignored {
    try {
      final raw = preferences.getString(storageKey);
      if (raw == null) return const {};
      final value = jsonDecode(raw);
      if (value is! Map) return const {};
      return {
        for (final entry in value.entries)
          if (entry.key is String && entry.value is String)
            entry.key as String: entry.value as String,
      };
    } catch (_) {
      return const {};
    }
  }

  Future<void> ignore(List<ModuleUpdate> updates) async {
    final next = {
      ...ignored,
      for (final update in updates)
        update.latest.reminderKey: update.latest.version,
    };
    if (!await preferences.setString(storageKey, jsonEncode(next))) {
      throw StateError(tr('站源更新提醒偏好未能保存'));
    }
  }
}

/// Fetch independently so an unavailable repository cannot hide other updates.
Future<List<ModuleIndexEntry>> subscribedModuleEntries(
  AppRepository repository,
  ModuleSubscriptions subscriptions, {
  bool Function()? canContinue,
}) async {
  final result = <ModuleIndexEntry>[];
  for (final source in subscriptions.sources.where(
    (source) => source.enabled,
  )) {
    if (canContinue != null && !canContinue()) break;
    final revision = subscriptions.revision;
    try {
      final index = await repository.moduleIndex(url: source.url);
      if (subscriptions.revision != revision ||
          !subscriptions.enabled(source.url) ||
          (canContinue != null && !canContinue())) {
        continue;
      }
      result.addAll(
        index.entries.map((entry) => entry.fromRepository(source.url)),
      );
    } catch (_) {}
  }
  return result;
}
