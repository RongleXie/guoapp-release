import 'package:duanju_app/android_spiders.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:duanju_app/ui/mine/vod_config_loader.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const _configuration = 'https://example.com/config.json';

class _Repository extends FakeRepository {
  _Repository(this.origin);
  final String origin;
  int installs = 0;
  String get id => androidSpiderSiteId('example');

  @override
  Future<List<SourceModule>> modules() async => [
    SourceModule(
      id: id,
      name: 'Existing configuration site',
      version: '1',
      installed: true,
      runtime: 'catvod-js',
      configUrl: _configuration,
      indexUrl: origin,
    ),
  ];

  @override
  Future<List<CatvodSite>> catvodSites({
    String url = '',
    String text = '',
  }) async => const [
    CatvodSite(
      raw: {},
      key: 'example',
      name: 'Example',
      api: '',
      supported: true,
    ),
  ];

  @override
  Future<SourceModule> prepareCatvod(CatvodSite site) async => SourceModule(
    id: id,
    name: 'Prepared configuration site',
    version: '2',
    installed: true,
    token: 'configuration',
    runtime: 'catvod-js',
    configUrl: _configuration,
    previousIndexUrl: origin,
  );

  @override
  Future<String> installModule(String token) async {
    installs++;
    return id;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('configuration reload preserves existing CatVod site updates', () async {
    final store = await openStore({'transformed': true});
    final repository = _Repository('');
    await loadVodConfigUrl(repository, store, _configuration);
    expect(repository.installs, 1);
    expect(store.vodConfigAddress, _configuration);
  });

  test(
    'configuration loading cannot claim a repository-bound module',
    () async {
      final store = await openStore({'transformed': true});
      final repository = _Repository('https://example.com/index.json');
      await expectLater(
        loadVodConfigUrl(repository, store, _configuration),
        throwsA(isA<Exception>()),
      );
      expect(repository.installs, 0);
      expect(store.vodConfigAddress, isEmpty);
    },
  );
}
