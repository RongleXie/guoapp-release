import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/module_subscriptions.dart';
import 'package:duanju_app/module_updates.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:duanju_app/ui/modules/module_install.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

const sourceA = 'https://example.com/a/index.json';
const sourceB = 'https://example.com/b/index.json';

class _Repositories extends FakeRepository {
  final requests = <String>[];
  final ready = Completer<SourceModule>();
  final preparing = Completer<void>();
  List<SourceModule> installed = const [
    SourceModule(
      id: 'example',
      name: 'Example',
      version: '1.0.0',
      indexUrl: sourceA,
    ),
  ];
  int installs = 0;
  @override
  Future<List<SourceModule>> modules() async => installed;
  @override
  Future<ModuleStore> moduleIndex({String url = ''}) async {
    requests.add(url);
    if (url == sourceA) throw StateError('offline');
    return const ModuleStore([
      ModuleIndexEntry(id: 'example', name: 'Example', version: '2.0.0'),
    ]);
  }

  @override
  Future<SourceModule> prepareModule({
    String file = '',
    String url = '',
    String indexed = '',
    bool bundled = false,
  }) {
    preparing.complete();
    return ready.future;
  }

  @override
  Future<String> installModule(String token) async {
    installs++;
    return 'example';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('logical URLs share the Go fixture and preserve branch paths', () {
    final cases = jsonDecode(
      File('test/fixtures/module_repository_urls.json').readAsStringSync(),
    ) as List;
    for (final row in cases) {
      expect(
        normalizeModuleIndexUrl(row[0] as String),
        row[1],
        reason: row[0] as String,
      );
    }
    expect(
      normalizeModuleIndexUrl(
        'https://raw.githubusercontent.com/o/r/dev/index.json',
      ),
      isNot(
        normalizeModuleIndexUrl(
          'https://raw.githubusercontent.com/o/r/main/index.json',
        ),
      ),
    );
  });

  test(
    'legacy migration is durable and clear does not resurrect the old URL',
    () async {
      final store = await openStore({
        'moduleIndexUrl': sourceA,
        'moduleIndexLoaded': true,
      });
      final subscriptions = ModuleSubscriptions(store.preferences);
      expect(subscriptions.sources.single.url, sourceA);
      expect(
        store.preferences.containsKey(ModuleSubscriptions.storageKey),
        isTrue,
      );
      await subscriptions.add(sourceB);
      expect(subscriptions.sources.map((source) => source.url), [
        sourceA,
        sourceB,
      ]);
      await subscriptions.clear();
      expect(ModuleSubscriptions(store.preferences).sources, isEmpty);
      expect(subscriptions.selected, isNull);
    },
  );

  test(
    'subscriptions deduplicate mirrors without imposing a repository limit',
    () async {
      SharedPreferences.setMockInitialValues({});
      final subscriptions = ModuleSubscriptions(
        await SharedPreferences.getInstance(),
      );
      await subscriptions.add('https://github.com/o/r/blob/main/index.json');
      await subscriptions.add(
        'https://cdn.jsdelivr.net/gh/o/r@main/index.json',
      );
      expect(subscriptions.sources, hasLength(1));
      await subscriptions.save([
        for (var i = 0; i < 25; i++)
          ModuleSubscription(
            name: 'Repository $i',
            url: 'https://example.com/$i.json',
          ),
      ]);
      expect(subscriptions.sources, hasLength(25));
      final before = subscriptions.revision;
      await subscriptions.save([
        for (final source in subscriptions.sources)
          ModuleSubscription(
            name: source.name,
            url: source.url,
            enabled: false,
          ),
      ]);
      expect(subscriptions.selected, isNull);
      expect(subscriptions.revision, isNot(before));
    },
  );

  test('long legacy URLs migrate with a bounded automatic name', () async {
    final url =
        'https://example.com/${List.filled(160, 'a').join()}/index.json';
    final store = await openStore({
      'moduleIndexUrl': url,
      'moduleIndexLoaded': true,
    });
    final subscriptions = ModuleSubscriptions(store.preferences);
    expect(subscriptions.selected, url);
    expect(subscriptions.sources.single.url, url);
    expect(subscriptions.sources.single.name.length, lessThanOrEqualTo(128));
  });

  test('automatic names preserve Unicode within the name limit', () async {
    SharedPreferences.setMockInitialValues({});
    final subscriptions = ModuleSubscriptions(
      await SharedPreferences.getInstance(),
    );
    final url =
        'https://example.com/${List.filled(107, 'a').join()}'
        '${List.filled(20, '😀').join()}/index.json';
    await subscriptions.add(url);
    final source = subscriptions.sources.single;
    expect(source.url, normalizeModuleIndexUrl(url));
    expect(source.name.length, lessThanOrEqualTo(128));
    expect(utf8.decode(utf8.encode(source.name)), source.name);
  });

  test(
    'updates require a known identical origin and ignore records stay scoped',
    () {
      const a = SourceModule(
        id: 'example',
        name: 'Example',
        version: '1',
        indexUrl: sourceA,
      );
      const unknown = SourceModule(
        id: 'example',
        name: 'Example',
        version: '1',
      );
      const newerA = ModuleIndexEntry(
        id: 'example',
        name: 'Example',
        version: '2',
        indexUrl: sourceA,
      );
      const newerB = ModuleIndexEntry(
        id: 'example',
        name: 'Example',
        version: '9',
        indexUrl: sourceB,
      );
      expect(availableModuleUpdates([unknown], [newerA, newerB], {}), isEmpty);
      expect(availableModuleUpdates([a], [newerB], {}), isEmpty);
      expect(
        availableModuleUpdates([a], [newerA, newerB], {}).single.latest,
        same(newerA),
      );
      expect(
        availableModuleUpdates([a], [newerA], {newerB.reminderKey: '2'}),
        hasLength(1),
      );
      expect(
        availableModuleUpdates([a], [newerA], {newerA.reminderKey: '2'}),
        isEmpty,
      );
    },
  );

  test(
    'one repository failure leaves other enabled repositories available',
    () async {
      final store = await openStore();
      final subscriptions = ModuleSubscriptions(store.preferences);
      await subscriptions.add(sourceA);
      await subscriptions.add(sourceB);
      final repository = _Repositories();
      final entries = await subscribedModuleEntries(repository, subscriptions);
      expect(repository.requests, [sourceA, sourceB]);
      expect(entries.single.indexUrl, sourceB);
    },
  );

  test(
    'automatic installs never prepare unknown or different origins',
    () async {
      final store = await openStore({'transformed': true});
      await ModuleSubscriptions(store.preferences).add(sourceA);
      for (final origin in ['', sourceB]) {
        final repository = _Repositories()
          ..installed = [
            SourceModule(
              id: 'example',
              name: 'Example',
              version: '1',
              indexUrl: origin,
            ),
          ];
        final result = await installIndexedModules(repository, store, const [
          ModuleIndexEntry(
            id: 'example',
            name: 'Example',
            version: '2',
            indexUrl: sourceA,
          ),
        ], automatic: true);
        expect(repository.preparing.isCompleted, isFalse);
        expect(repository.installs, 0);
        expect(result.succeeded, 0);
      }
    },
  );

  for (final accepted in [false, true]) {
    test(
      'a manual origin replacement requires confirmation $accepted',
      () async {
        final store = await openStore({'transformed': true});
        await ModuleSubscriptions(store.preferences).add(sourceB);
        final repository = _Repositories();
        repository.ready.complete(
          const SourceModule(
            id: 'example',
            name: 'Example',
            version: '2',
            token: 'token',
            installed: true,
            indexUrl: sourceB,
            previousIndexUrl: sourceA,
          ),
        );
        var confirmations = 0;
        final result = await installIndexedModules(
          repository,
          store,
          const [
            ModuleIndexEntry(
              id: 'example',
              name: 'Example',
              version: '2',
              indexUrl: sourceB,
            ),
          ],
          confirmSourceChange: (preview) async {
            confirmations++;
            expect(preview.changesSource, isTrue);
            return accepted;
          },
        );
        expect(confirmations, 1);
        expect(repository.installs, accepted ? 1 : 0);
        expect(result.succeeded, accepted ? 1 : 0);
      },
    );
  }

  test(
    'local replacements with unknown origin still require consent',
    () async {
      final store = await openStore({'transformed': true});
      final repository = _Repositories();
      const preview = SourceModule(
        id: 'example',
        name: 'Example',
        token: 'local',
        installed: true,
      );
      expect(preview.changesSource, isTrue);
      await expectLater(
        applyModuleInstall(repository, store, preview),
        throwsA(isA<Exception>()),
      );
      expect(repository.installs, 0);
      await applyModuleInstall(
        repository,
        store,
        preview,
        allowSourceChange: true,
      );
      expect(repository.installs, 1);
    },
  );

  for (final change in ['disable', 'delete', 'edit', 'install', 'identity']) {
    test('late prepare cannot install after $change changes', () async {
      final store = await openStore({'transformed': true});
      final subscriptions = ModuleSubscriptions(store.preferences);
      await subscriptions.add(sourceA);
      final repository = _Repositories();
      var allowed = true;
      final result = installIndexedModules(
        repository,
        store,
        const [
          ModuleIndexEntry(
            id: 'example',
            name: 'Example',
            version: '2.0.0',
            indexUrl: sourceA,
          ),
        ],
        automatic: true,
        canContinue: () => allowed,
      );
      await repository.preparing.future;
      switch (change) {
        case 'disable':
          await subscriptions.save(const [
            ModuleSubscription(name: 'A', url: sourceA, enabled: false),
          ]);
        case 'delete':
          await subscriptions.clear();
        case 'edit':
          await subscriptions.save(const [
            ModuleSubscription(name: 'Edited', url: sourceB),
          ]);
        case 'install':
          repository.installed = const [
            SourceModule(
              id: 'example',
              name: 'Example',
              version: '3',
              indexUrl: sourceB,
            ),
          ];
        case 'identity':
          allowed = false;
      }
      repository.ready.complete(
        const SourceModule(
          id: 'example',
          name: 'Example',
          token: 'token',
          version: '2.0.0',
          installed: true,
          previous: '1.0.0',
          indexUrl: sourceA,
          previousIndexUrl: sourceA,
        ),
      );
      await result;
      expect(repository.installs, 0);
    });
  }

  test(
    'backups retain repository relationships and omit sensitive URLs',
    () async {
      final store = await openStore();
      final subscriptions = ModuleSubscriptions(store.preferences);
      await subscriptions.add(sourceA);
      await subscriptions.add(
        'https://example.com/private/index.json?token=secret',
      );
      final content = await store.exportBackup(
        modules: ['example', 'private'],
        moduleOrigins: {
          'example': sourceA,
          'private': 'https://example.com/private/index.json?token=secret',
        },
      );
      final data = jsonDecode(content) as Map;
      expect(data['moduleOrigins'], {'example': sourceA});
      expect(content, isNot(contains('secret')));
      expect(data['moduleSubscriptions'], hasLength(1));
    },
  );

  test(
    'restore and reopen preserve subscriptions and pending origins',
    () async {
      final store = await openStore();
      final subscriptions = ModuleSubscriptions(store.preferences);
      await subscriptions.save(const [
        ModuleSubscription(name: 'Original', url: sourceA),
        ModuleSubscription(name: 'Disabled', url: sourceB, enabled: false),
      ], selected: sourceA);
      store.recordModuleOrigins(const [
        SourceModule(id: 'example', name: 'Example', indexUrl: sourceA),
      ]);
      final content = await store.exportBackup(modules: ['example', 'legacy']);
      await subscriptions.add('https://example.com/temporary.json');
      await store.importBackup(content);
      final reopened = await restartStore(store);
      final restored = ModuleSubscriptions(reopened.preferences);
      expect(restored.sources.map((source) => source.url), [sourceA, sourceB]);
      expect(restored.sources.last.enabled, isFalse);
      expect(reopened.restoredModules, ['example', 'legacy']);
      expect(reopened.restoredModuleOrigin('example'), sourceA);
      expect(reopened.restoredModuleOrigin('legacy'), isEmpty);
      expect(restored.selected, sourceA);
    },
  );

  test(
    'old backups remain readable and retain unknown module origin',
    () async {
      final store = await openStore();
      final data = jsonDecode(
        await store.exportBackup(modules: ['legacy']),
      ) as Map<String, dynamic>;
      data.remove('moduleOrigins');
      data.remove('moduleSubscriptions');
      await store.importBackup(jsonEncode(data));
      final reopened = await restartStore(store);
      expect(reopened.restoredModules, ['legacy']);
      expect(reopened.restoredModuleOrigin('legacy'), isEmpty);
      expect(ModuleSubscriptions(reopened.preferences).sources, isEmpty);
    },
  );

  test(
    'installed unknown origins override pending backup relationships',
    () async {
      final store = await openStore();
      final backup = await store.exportBackup(
        modules: ['example'],
        moduleOrigins: {'example': sourceA},
      );
      await store.importBackup(backup);
      expect(store.restoredModuleOrigin('example'), sourceA);
      store.recordModuleOrigins(const [
        SourceModule(id: 'example', name: 'Local replacement'),
      ]);
      final exported =
          jsonDecode(await store.exportBackup(modules: ['example'])) as Map;
      expect(exported['moduleOrigins'], isEmpty);
    },
  );
}
