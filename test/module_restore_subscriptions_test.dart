import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:duanju_app/source_modules.dart';
import 'package:duanju_app/ui/modules/module_export.dart';
import 'package:duanju_app/ui/modules/module_restore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path_lib;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'support/fakes.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root;
  @override
  Future<String?> getDownloadsPath() async => root;
  @override
  Future<String?> getApplicationCachePath() async => root;
}

class _Repository extends FakeRepository {
  final installedTokens = <String>[];
  @override
  Future<List<SourceModule>> modules() async => const [
    SourceModule(id: 'existing', name: 'Existing', version: '1'),
  ];

  @override
  Future<SourceModule> prepareModule({
    String file = '',
    String url = '',
    String indexed = '',
    bool bundled = false,
  }) async {
    final existing = file.contains('existing');
    return SourceModule(
      id: existing ? 'existing' : 'fresh',
      name: existing ? 'Existing' : 'Fresh',
      version: '2',
      installed: existing,
      token: existing ? 'existing' : 'fresh',
    );
  }

  @override
  Future<String> installModule(String token) async {
    installedTokens.add(token);
    return token;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'hotload leaves installed updates manual and rechecks transformation',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'module-restore-origin-',
      );
      addTearDown(() => root.delete(recursive: true));
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      addTearDown(() => PathProviderPlatform.instance = previous);
      final packages = await Directory(
        path_lib.join(root.path, 'Candy', 'modules'),
      ).create(recursive: true);
      for (final id in ['existing', 'fresh']) {
        await File(path_lib.join(packages.path, '$id.zip')).writeAsBytes(
          buildStoreZip({
            'manifest.json': Uint8List.fromList(
              utf8.encode(jsonEncode({'id': id, 'name': id, 'version': '2'})),
            ),
            'main.js': Uint8List.fromList(utf8.encode('// fixture')),
          }),
        );
      }
      final store = await openStore({'transformed': true});
      final repository = _Repository();
      var confirmations = 0;
      await restoreHotloadModules(
        repository,
        store,
        confirm: (modules) async {
          confirmations++;
          expect(modules.map((module) => module.id), ['fresh']);
          await store.toggleTransformed();
          return true;
        },
      );
      expect(confirmations, 1);
      expect(repository.installedTokens, isEmpty);

      await store.toggleTransformed();
      await restoreHotloadModules(
        repository,
        store,
        confirm: (modules) async {
          confirmations++;
          expect(modules.map((module) => module.id), ['fresh']);
          return true;
        },
      );
      expect(confirmations, 2);
      expect(repository.installedTokens, ['fresh']);
    },
  );
}
