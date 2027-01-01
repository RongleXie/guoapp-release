import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as path_lib;
import 'package:path_provider/path_provider.dart';

import '../../core_bridge.dart';
import '../../diary_service.dart';
import '../../local_store.dart';
import '../../source_modules.dart';
import 'module_bundle.dart';
import 'module_hotload.dart';
import 'module_install.dart';

bool _restoreRunning = false;
bool _restoreDone = false;

/// 重装/清数据后恢复热加载已安装：启动扫描固定目录里的 zip，
/// 已装模块的本地更新留热加载页手动确认，自动更新只走启用的原仓库。
/// 同 id 多个包只装最高版本一个，不互相覆盖。
/// 未装过的新模块不静默自动执行：公共目录任何应用都能放 zip，
/// 必须经 [confirm] 用户确认后才装（重装恢复时一次确认即可）；
/// 无确认回调时不安装，新模块留热加载页手动装。
/// 安卓重装后 MediaStore 里旧安装写入的包看不见，必须有全部文件
/// 访问才能按路径读到；没权限时返回 false，授权回前台后重试。
Future<bool> restoreHotloadModules(
  AppRepository repository,
  LocalStore store, {
  Future<bool> Function(List<SourceModule> modules)? confirm,
}) async {
  // 未变身不弹窗、不自动装热加载包（热加载功能本身已隐藏）；
  // 不置 _restoreDone，变身重启后照常恢复。
  if (!store.transformed) return true;
  if (!store.profile.admin || store.locked) return true;
  if (_restoreRunning || _restoreDone) return true;
  _restoreRunning = true;
  final epoch = store.profileEpoch;
  bool allowed() =>
      store.transformed &&
      store.profile.admin &&
      !store.locked &&
      store.profileEpoch == epoch;
  try {
    if (Platform.isAndroid && await moduleArchiveAccess() != 'path') {
      DiaryService.add('[Modules] 热加载恢复等待文件访问授权');
      return false;
    }
    if (!allowed()) return true;
    final files = await listModuleArchives();
    if (!allowed()) return true;
    if (files.isEmpty) {
      _restoreDone = true;
      return true;
    }
    // 收集全部候选包（整包逐个拆开），先 prepare 拿到 id/版本，
    // 再按 id 只保留最高版本，避免同 id 多包互相覆盖。
    final candidates = <String, SourceModule>{};
    for (final file in files) {
      if (!allowed()) return true;
      try {
        // 读入内存前先查大小：公共目录里塞个几百 MB 的 zip
        // 不能在启动恢复时整包读进来。自动恢复上限 128MB，
        // 更大的整包留热加载页手动安装（上限更高且有中文提示）。
        // size 未知（0）时读后按实际长度再查。
        if (file.size > 128 * 1024 * 1024) {
          DiaryService.add('[Modules] 热加载恢复跳过 ${file.name}：包超过 128MB');
          continue;
        }
        final bytes = await readModuleArchiveBytes(file);
        if (!allowed()) return true;
        if (bytes.length > 128 * 1024 * 1024) {
          DiaryService.add('[Modules] 热加载恢复跳过 ${file.name}：包超过 128MB');
          continue;
        }
        // 整包逐层展开（含套文件夹/套整包）；已确认整包但
        // 过大/损坏抛中文 FormatException，由外层 catch 记日志跳过。
        final packages = expandModulePackages(bytes, file.name);
        for (final package in packages) {
          if (!allowed()) return true;
          try {
            final module = await _preparePackage(
              repository,
              package.name,
              package.bytes,
            );
            if (!allowed()) return true;
            if (module == null) continue;
            final existing = candidates[module.id];
            if (existing == null ||
                isNewerModuleVersion(module.version, existing.version)) {
              candidates[module.id] = module;
            }
          } catch (failure) {
            DiaryService.add('[Modules] 热加载恢复跳过 ${package.name}：$failure');
          }
        }
      } catch (failure) {
        DiaryService.add('[Modules] 热加载恢复跳过 ${file.name}：$failure');
      }
    }
    if (!allowed()) return true;
    if (candidates.isEmpty) {
      _restoreDone = true;
      return true;
    }
    final installed = {for (final m in await repository.modules()) m.id: m};
    if (!allowed()) return true;
    final fresh = <SourceModule>[];
    for (final module in candidates.values) {
      final current = installed[module.id];
      if (current == null) {
        fresh.add(module);
      } else if (isNewerModuleVersion(module.version, current.version)) {
        DiaryService.add('[Modules] 热加载本地更新留待手动确认');
      }
    }
    var restored = 0;
    Future<void> installAll(List<SourceModule> modules) async {
      for (final module in modules) {
        if (!allowed()) return;
        try {
          final current = await repository.modules();
          if (!allowed()) return;
          if (current.any((installed) => installed.id == module.id)) continue;
          await applyModuleInstall(
            repository,
            store,
            module,
            canContinue: allowed,
          );
          restored++;
        } catch (failure) {
          DiaryService.add('[Modules] 热加载恢复跳过 ${module.name}：$failure');
        }
      }
    }

    if (fresh.isNotEmpty) {
      final approved = confirm != null && await confirm(fresh);
      if (!allowed()) return true;
      if (approved) {
        await installAll(fresh);
      } else {
        DiaryService.add('[Modules] 热加载有 ${fresh.length} 个未确认的新模块，未自动安装');
      }
    }
    if (!allowed()) return true;
    if (restored > 0) {
      DiaryService.add('[Modules] 热加载自动恢复 $restored 个模块');
      store.sourcesChanged();
    }
    _restoreDone = true;
    return true;
  } catch (failure) {
    DiaryService.add('[Modules] 热加载恢复失败：$failure');
    return false;
  } finally {
    _restoreRunning = false;
  }
}

Future<SourceModule?> _preparePackage(
  AppRepository repository,
  String name,
  Uint8List bytes,
) async {
  if (bytes.length > 8 * 1024 * 1024) return null;
  final temp = File(
    path_lib.join(
      (await getApplicationCacheDirectory()).path,
      'hotload-restore-$name',
    ),
  );
  await temp.writeAsBytes(bytes, flush: true);
  try {
    return await repository.prepareModule(file: temp.path);
  } finally {
    try {
      await temp.delete();
    } catch (_) {}
  }
}
