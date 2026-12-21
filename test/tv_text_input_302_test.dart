import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/widgets/form_text_field.dart';
import 'package:duanju_app/ui/widgets/letter_keyboard.dart';
import 'package:duanju_app/ui/widgets/search_field.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// 302 E 路 TV 文本输入闭环：统一内置键盘六键逐格、符号齐全、
/// 地址自动补 https/粘贴清洗、取消还原、失败保留、还焦。
void main() {
  group('地址自动补全与粘贴清洗', () {
    test('缺协议补 https，局域网补 http，已有协议不乱改', () {
      expect(
        normalizeTvUrlInput('example.com/config.json'),
        'https://example.com/config.json',
      );
      expect(normalizeTvUrlInput('example.com:8443/x'), 'https://example.com:8443/x');
      expect(normalizeTvUrlInput('192.168.1.8:48768'), 'http://192.168.1.8:48768');
      expect(normalizeTvUrlInput('localhost:7890'), 'http://localhost:7890');
      expect(normalizeTvUrlInput('nas:48768/dav'), 'http://nas:48768/dav');
      expect(
        normalizeTvUrlInput('https://example.com/a?x=1%202&y=2#top'),
        'https://example.com/a?x=1%202&y=2#top',
      );
      expect(normalizeTvUrlInput('socks5://127.0.0.1:1080'), 'socks5://127.0.0.1:1080');
      expect(normalizeTvUrlInput('https:/example.com/x'), 'https://example.com/x');
      expect(normalizeTvUrlInput('//example.com/x'), 'https://example.com/x');
    });

    test('相对路径与粘贴 JSON 原样保留，不误补网址', () {
      expect(normalizeTvUrlInput('config.json'), 'config.json');
      expect(normalizeTvUrlInput('py/config.json'), 'py/config.json');
      expect(normalizeTvUrlInput('./py/a.py'), './py/a.py');
      expect(normalizeTvUrlInput('/storage/emulated/0/Candy/config.json'),
          '/storage/emulated/0/Candy/config.json');
      expect(
        normalizeTvUrlInput('{"sites": []}', multiline: true),
        '{"sites": []}',
      );
    });

    test('粘贴清洗去引号/零宽/内部空白', () {
      expect(
        normalizeTvUrlInput('  "example.com/\n config.json"  '),
        'https://example.com/config.json',
      );
      expect(cleanPastedText('<https://example.com>'), 'https://example.com');
      expect(cleanPastedText('a​b c'), 'abc');
    });
  });

  group('键盘键位表', () {
    test('字符集含 URL 符号、大小写字母、数字与动作键', () {
      final labels = tvTextKeyboardKeyLabels(url: true, multiline: true)
          .expand((row) => row)
          .toSet();
      for (final symbol in [':', '/', '.', '-', '_', '?', '&', '=', '%', '#', '@']) {
        expect(labels, contains(symbol), reason: '缺符号 $symbol');
      }
      expect(labels, containsAll(['https://', '.com', 'shift', 'backspace',
          'clear', 'space', 'paste', 'cancel', 'confirm', 'newline']));
      expect(labels, containsAll('abcdefghijklmnopqrstuvwxyz0123456789'.split('')));
    });

    test('六键从首键出发逐格可达每一键，边缘停住', () {
      for (final variant in [(url: true, multiline: true), (url: false, multiline: false)]) {
        final rows = tvTextKeyboardKeyLabels(url: variant.url, multiline: variant.multiline);
        final lengths = [for (final row in rows) row.length];
        final seen = <(int, int)>{(0, 0)};
        final queue = [(0, 0)];
        while (queue.isNotEmpty) {
          final (row, column) = queue.removeLast();
          for (final direction in TraversalDirection.values) {
            final target = tvTextKeyboardTarget(lengths, row, column, direction);
            if (target != null && seen.add(target)) queue.add(target);
          }
        }
        expect(seen.length, lengths.fold(0, (a, b) => a + b),
            reason: '有键六键到不了: $variant');
        expect(tvTextKeyboardTarget(lengths, 0, 0, TraversalDirection.left), isNull);
        expect(tvTextKeyboardTarget(lengths, 0, 0, TraversalDirection.up), isNull);
        expect(
          tvTextKeyboardTarget(lengths, lengths.length - 1, 0, TraversalDirection.down),
          isNull,
        );
      }
    });
  });

  group('TV 表单真实页面', () {
    final channelCalls = <String>[];

    setUp(() {
      channelCalls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('duanju/text_input'),
            (call) async {
              channelCalls.add(call.method);
              // 无系统输入法：中文类字段也必须落内置键盘兜底。
              if (call.method == 'available') return false;
              return null;
            },
          );
    });
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('duanju/text_input'), null);
    });

    Future<void> pumpForm(
      WidgetTester tester,
      Widget field,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        AppScope(
          repository: FakeRepository(),
          formFactor: FormFactor.television,
          child: MaterialApp(
            home: Scaffold(body: Padding(padding: const EdgeInsets.all(24), child: field)),
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> key(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
    }

    Future<void> keys(WidgetTester tester, LogicalKeyboardKey pressed, int count) async {
      for (var i = 0; i < count; i++) {
        await key(tester, pressed);
      }
    }

    String? focusedLabel() =>
        FocusManager.instance.primaryFocus?.debugLabel;

    testWidgets('配置地址：首焦 https 快捷键，符号可输，确定补协议并还焦', (tester) async {
      final controller = TextEditingController(text: 'example.com/a');
      final fieldFocus = FocusNode(debugLabel: 'config-field');
      addTearDown(controller.dispose);
      addTearDown(fieldFocus.dispose);
      String? submitted;
      await pumpForm(
        tester,
        FormTextField(
          controller: controller,
          focusNode: fieldFocus,
          autofocus: true,
          url: true,
          decoration: const InputDecoration(labelText: '配置地址'),
          onSubmitted: (value) => submitted = value,
        ),
      );
      await key(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(TvTextKeyboardDialog), findsOneWidget);
      expect(channelCalls, isNot(contains('available')),
          reason: '地址字段不探系统输入法，直接内置键盘');
      expect(find.textContaining('确定后：https://example.com/a'), findsOneWidget);
      // 首键 1 → 下 4 行到符号行 → 右 8 格到 % → 确认输入。
      expect(focusedLabel(), 'tvkb-1');
      await keys(tester, LogicalKeyboardKey.arrowDown, 4);
      await keys(tester, LogicalKeyboardKey.arrowRight, 8);
      expect(focusedLabel(), 'tvkb-%');
      await key(tester, LogicalKeyboardKey.enter);
      // 下 3 行到动作行（列钳到确定）→ 确定。
      await keys(tester, LogicalKeyboardKey.arrowDown, 3);
      expect(focusedLabel(), 'tvkb-confirm');
      await key(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 300));
      expect(controller.text, 'https://example.com/a%');
      expect(submitted, 'https://example.com/a%');
      expect(focusedLabel(), 'config-field', reason: '键盘关闭还焦输入框');
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('空地址首焦 https:// 快捷键，一键填入', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await pumpForm(
        tester,
        FormTextField(
          controller: controller,
          autofocus: true,
          url: true,
          decoration: const InputDecoration(labelText: '配置地址'),
        ),
      );
      await key(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 300));
      expect(focusedLabel(), 'tvkb-https://');
      await key(tester, LogicalKeyboardKey.enter);
      expect(controller.text, 'https://');
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('取消还原原文不提交，焦点还回输入框', (tester) async {
      final controller = TextEditingController(text: 'example.com/old.json');
      final fieldFocus = FocusNode(debugLabel: 'config-field');
      addTearDown(controller.dispose);
      addTearDown(fieldFocus.dispose);
      var submitted = false;
      await pumpForm(
        tester,
        FormTextField(
          controller: controller,
          focusNode: fieldFocus,
          autofocus: true,
          url: true,
          decoration: const InputDecoration(labelText: '配置地址'),
          onSubmitted: (_) => submitted = true,
        ),
      );
      await key(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 300));
      await keys(tester, LogicalKeyboardKey.arrowRight, 8); // 到 9
      await key(tester, LogicalKeyboardKey.enter);
      expect(controller.text, endsWith('9'), reason: '输入实时回写');
      await keys(tester, LogicalKeyboardKey.arrowDown, 7);
      await key(tester, LogicalKeyboardKey.arrowLeft); // 确定左一格取消
      expect(focusedLabel(), 'tvkb-cancel');
      await key(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 300));
      expect(controller.text, 'example.com/old.json');
      expect(submitted, isFalse);
      expect(focusedLabel(), 'config-field');
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('密码字段内置键盘圆点显示，不探系统输入法', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await pumpForm(
        tester,
        FormTextField(
          controller: controller,
          autofocus: true,
          obscure: true,
          decoration: const InputDecoration(labelText: '密码'),
        ),
      );
      await key(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(TvTextKeyboardDialog), findsOneWidget);
      expect(channelCalls, isNot(contains('available')));
      await key(tester, LogicalKeyboardKey.enter); // 输入 1
      expect(controller.text, '1');
      expect(find.textContaining('•'), findsWidgets);
      expect(find.text('1'), findsOneWidget, reason: '只有键帽是 1，输入区圆点');
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('中文类字段无输入法时内置键盘兜底', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await pumpForm(
        tester,
        FormTextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '用户名称'),
        ),
      );
      await key(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 300));
      expect(channelCalls, contains('available'));
      expect(find.byType(TvTextKeyboardDialog), findsOneWidget);
      expect(find.textContaining('没有可用的输入法'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('长地址输入框显示尾部，键盘横滚看尾', (tester) async {
      final long = 'https://example.com/${'a' * 60}/config.json?token=tail9';
      final controller = TextEditingController(text: long);
      addTearDown(controller.dispose);
      await pumpForm(
        tester,
        FormTextField(
          controller: controller,
          autofocus: true,
          url: true,
          decoration: const InputDecoration(labelText: '配置地址'),
        ),
      );
      expect(find.textContaining('token=tail9'), findsOneWidget,
          reason: '闭合输入框显示尾部不截头');
      await key(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 300));
      final scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(TvTextKeyboardDialog),
          matching: find.byType(Scrollable),
        ).last,
      );
      expect(scrollable.position.pixels, greaterThan(0),
          reason: '键盘输入区横滚到尾，光标可见');
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('校验失败保留已输入并写明后果', (tester) async {
      final controller = TextEditingController(text: 'not a url');
      addTearDown(controller.dispose);
      var error = '';
      await pumpForm(
        tester,
        StatefulBuilder(
          builder: (context, setState) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FormTextField(
                controller: controller,
                autofocus: true,
                url: true,
                decoration: InputDecoration(
                  labelText: '配置地址',
                  errorText: error.isEmpty ? null : error,
                  errorMaxLines: 2,
                ),
              ),
              FilledButton(
                onPressed: () => setState(
                  () => error = '地址无效，未载入：当前接口不变，已输入保留，可改后再载入',
                ),
                child: const Text('载入'),
              ),
            ],
          ),
        ),
      );
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.enter);
      await tester.pump();
      expect(find.textContaining('未载入：当前接口不变，已输入保留'), findsOneWidget);
      expect(controller.text, 'not a url', reason: '失败不清空已输入');
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('账号确定后跳下一字段，还焦不抢回', (tester) async {
      final user = TextEditingController();
      final pass = TextEditingController();
      final userFocus = FocusNode(debugLabel: 'user-field');
      final passFocus = FocusNode(debugLabel: 'pass-field');
      addTearDown(user.dispose);
      addTearDown(pass.dispose);
      addTearDown(userFocus.dispose);
      addTearDown(passFocus.dispose);
      await pumpForm(
        tester,
        Column(
          children: [
            FormTextField(
              controller: user,
              focusNode: userFocus,
              autofocus: true,
              ascii: true,
              decoration: const InputDecoration(labelText: '账号'),
              onSubmitted: (_) => passFocus.requestFocus(),
            ),
            FormTextField(
              controller: pass,
              focusNode: passFocus,
              obscure: true,
              decoration: const InputDecoration(labelText: '密码'),
            ),
          ],
        ),
      );
      await key(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 300));
      await key(tester, LogicalKeyboardKey.enter); // 输入 1
      await keys(tester, LogicalKeyboardKey.arrowDown, 7);
      await keys(tester, LogicalKeyboardKey.arrowRight, 3); // 确定
      expect(focusedLabel(), 'tvkb-confirm');
      await key(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 300));
      expect(user.text, '1');
      expect(focusedLabel(), 'pass-field', reason: '跳下一字段不被还焦抢回');
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('搜索框无输入法落统一键盘，取消保留原词', (tester) async {
      final controller = TextEditingController(text: '旧词');
      addTearDown(controller.dispose);
      await pumpForm(
        tester,
        SearchField(
          hint: '搜索',
          controller: controller,
          autofocus: true,
          onSubmitted: (_) {},
        ),
      );
      await key(tester, LogicalKeyboardKey.enter);
      await tester.pump();
      // 原生侧回报无输入法。
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'duanju/text_input',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('unavailable'),
        ),
        (_) {},
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(TvTextKeyboardDialog), findsOneWidget);
      // 输入 1 后取消，原词保留。
      await key(tester, LogicalKeyboardKey.enter);
      await keys(tester, LogicalKeyboardKey.arrowDown, 7);
      await keys(tester, LogicalKeyboardKey.arrowRight, 2);
      expect(focusedLabel(), 'tvkb-cancel');
      await key(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 300));
      expect(controller.text, '旧词');
      debugDefaultTargetPlatformOverride = null;
    });
  });
}
