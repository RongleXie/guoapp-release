import 'dart:convert';

import 'package:duanju_app/local_profiles.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/module_subscriptions.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/modules/modules_page.dart';
import 'package:duanju_app/ui/modules/module_subscriptions.dart';
import 'package:duanju_app/ui/widgets/form_text_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const _source = 'https://example.com/original/index.json';

class _Repository extends FakeRepository {
  int prepares = 0;
  int installs = 0;

  @override
  Future<ModuleStore> moduleIndex({String url = ''}) async => const ModuleStore(
    [ModuleIndexEntry(id: 'example', name: 'Example', version: '2')],
  );

  @override
  Future<SourceModule> prepareModule({
    String file = '',
    String url = '',
    String indexed = '',
    bool bundled = false,
  }) async {
    prepares++;
    return SourceModule(
      id: 'example',
      name: 'Example',
      version: '2',
      indexUrl: url,
      token: 'preview',
    );
  }

  @override
  Future<String> installModule(String token) async {
    installs++;
    return 'example';
  }
}

Future<void> _pump(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(milliseconds: 350));
}

void main() {
  Future<LocalStore> pumpPage(
    WidgetTester tester,
    _Repository repository, {
    FormFactor formFactor = FormFactor.television,
    bool subscribed = false,
  }) async {
    tester.view.physicalSize = formFactor == FormFactor.phone
        ? const Size(412, 915)
        : const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = await openStore({
      'transformed': true,
      'profiles': jsonEncode([
        const LocalProfile(id: 'default', name: '管理员', admin: true).toJson(),
        const LocalProfile(id: 'viewer', name: '访客').toJson(),
      ]),
    });
    if (subscribed) {
      await ModuleSubscriptions(store.preferences)
          .add(_source, name: 'Original');
    }
    await tester.pumpWidget(
      AppScope(
        repository: repository,
        formFactor: formFactor,
        child: MaterialApp(home: ModulesPage(store: store)),
      ),
    );
    await _pump(tester);
    await tester.tap(find.text('仓库与接口').first);
    await _pump(tester);
    return store;
  }

  for (final formFactor in [FormFactor.phone, FormFactor.television]) {
    testWidgets('repository management can add a source on $formFactor', (
      tester,
    ) async {
      final repository = _Repository();
      final store = await pumpPage(tester, repository, formFactor: formFactor);
      await tester.ensureVisible(find.text('管理模块仓库'));
      await tester.tap(find.text('管理模块仓库'));
      await _pump(tester);
      await tester.tap(find.text('新增仓库'));
      await _pump(tester);
      final editor = find.byType(ModuleRepositoryEditor);
      final textFields = find.descendant(
        of: editor,
        matching: find.byType(TextField),
      );
      if (formFactor == FormFactor.phone) {
        await tester.enterText(textFields.at(0), 'Original');
        await tester.enterText(textFields.at(1), _source);
      } else {
        final fields = tester
            .widgetList<FormTextField>(
              find.descendant(of: editor, matching: find.byType(FormTextField)),
            )
            .toList();
        fields[0].controller.text = 'Original';
        fields[1].controller.text = _source;
      }
      await tester.ensureVisible(find.text('保存'));
      await tester.tap(find.text('保存'));
      await _pump(tester);
      expect(ModuleSubscriptions(store.preferences).selected, _source);
      await tester.tap(find.text('完成'));
      await _pump(tester);
      expect(store.configLoaded, isTrue);
      expect(store.preferences.getBool('configLoaded'), isTrue);
      expect(repository.installs, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('batch confirmation is invalid after switching away and back', (
    tester,
  ) async {
    final repository = _Repository();
    final store = await pumpPage(tester, repository, subscribed: true);
    await tester.ensureVisible(find.text('安装全部站源'));
    await tester.tap(find.text('安装全部站源'));
    await _pump(tester);
    expect(find.text('全部安装'), findsOneWidget);
    await store.switchProfile('viewer');
    await store.switchProfile('default');
    await tester.tap(find.text('全部安装'));
    await _pump(tester);
    expect(repository.prepares, 0);
    expect(repository.installs, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('repository edits cannot cross a profile change', (tester) async {
    final repository = _Repository();
    final store = await pumpPage(tester, repository, subscribed: true);
    final subscriptions = ModuleSubscriptions(store.preferences);
    final before = subscriptions.revision;
    await tester.ensureVisible(find.text('管理模块仓库'));
    await tester.tap(find.text('管理模块仓库'));
    await _pump(tester);
    await tester.tap(find.text('编辑'));
    await _pump(tester);
    tester
            .widget<FormTextField>(
              find
                  .descendant(
                    of: find.byType(ModuleRepositoryEditor),
                    matching: find.byType(FormTextField),
                  )
                  .first,
            )
            .controller
            .text =
        'Changed';
    await store.switchProfile('viewer');
    await store.switchProfile('default');
    await tester.tap(find.text('保存'));
    await _pump(tester);
    expect(subscriptions.revision, before);
    expect(subscriptions.sources.single.name, 'Original');
    expect(repository.installs, 0);
    expect(tester.takeException(), isNull);
  });
}
