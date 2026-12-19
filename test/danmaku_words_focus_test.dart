import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/player/danmaku_settings.dart';
import 'package:duanju_app/ui/widgets/form_text_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// 弹幕屏蔽词删除焦点：删正聚焦的词后焦点不能位置复用到
/// 下一词的删除钮（连按 OK 误删），也不能掉回 scope；
/// 应落相邻存活词行本身，删空落输入框。
void main() {
  Future<void> openWords(WidgetTester tester, List<String> words) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        formFactor: FormFactor.television,
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: DanmakuSettings(
                preferences: PlaybackPreferences(danmakuWords: words),
                save: (_) {},
                dense: true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('管理屏蔽词'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('弹幕屏蔽词'), findsOneWidget);
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  void focusDeleteButton(WidgetTester tester, int index) {
    // 删除钮的焦点节点在 IconButton 子树里（InkWell），
    // Focus.of(tooltip) 只会拿到祖先的 FocusRing 节点。
    final element = tester.element(find.byType(IconButton).at(index));
    FocusNode? node;
    void visit(Element child) {
      final widget = child.widget;
      if (widget is Focus && widget.canRequestFocus && node == null) {
        // Focus.of(Focus 元素本身) 拿到的是祖先节点；InkWell
        // 内部节点只能从 Focus 的 State 上取。
        node =
            widget.focusNode ??
            ((child as StatefulElement).state as dynamic).focusNode
                as FocusNode;
      }
      child.visitChildren(visit);
    }

    element.visitChildren(visit);
    expect(node, isNotNull);
    node!.requestFocus();
  }

  testWidgets('删正聚焦屏蔽词焦点落下一词行本身，连按确认不误删', (tester) async {
    await openWords(tester, ['甲词', '乙词', '丙词']);
    focusDeleteButton(tester, 0);
    await tester.pump();

    await key(tester, LogicalKeyboardKey.enter);
    expect(find.text('甲词'), findsNothing);
    expect(find.text('乙词'), findsOneWidget);
    final primary = FocusManager.instance.primaryFocus;
    expect(primary, isNotNull);
    expect(primary, isNot(isA<FocusScopeNode>()), reason: '焦点不能掉回 scope');
    // 焦点在乙词行本身：其子树有乙词文案，且不是删除钮
    // （删除钮子树只有图标、靠 tooltip 标识）。
    final focused = primary!.context!;
    var hasWord = false;
    void visit(Element element) {
      final widget = element.widget;
      if (widget is Text && widget.data == '乙词') hasWord = true;
      element.visitChildren(visit);
    }

    focused.visitChildElements(visit);
    expect(hasWord, isTrue, reason: '焦点应落相邻存活词行');

    // 连按确认不能把乙词也删掉。
    await key(tester, LogicalKeyboardKey.enter);
    await key(tester, LogicalKeyboardKey.space);
    expect(find.text('乙词'), findsOneWidget);
    expect(find.text('丙词'), findsOneWidget);
  });

  testWidgets('删末尾正聚焦屏蔽词焦点落上一词行', (tester) async {
    await openWords(tester, ['甲词', '乙词']);
    focusDeleteButton(tester, 1);
    await tester.pump();

    await key(tester, LogicalKeyboardKey.enter);
    expect(find.text('乙词'), findsNothing);
    final primary = FocusManager.instance.primaryFocus;
    expect(primary, isNot(isA<FocusScopeNode>()));
    var hasWord = false;
    void visit(Element element) {
      final widget = element.widget;
      if (widget is Text && widget.data == '甲词') hasWord = true;
      element.visitChildren(visit);
    }

    primary!.context!.visitChildElements(visit);
    expect(hasWord, isTrue);
    await key(tester, LogicalKeyboardKey.enter);
    expect(find.text('甲词'), findsOneWidget, reason: '连按确认不误删上一词');
  });

  testWidgets('删空屏蔽词焦点落输入框不悬空', (tester) async {
    await openWords(tester, ['甲词']);
    focusDeleteButton(tester, 0);
    await tester.pump();

    await key(tester, LogicalKeyboardKey.enter);
    expect(find.text('还没有屏蔽词'), findsOneWidget);
    final primary = FocusManager.instance.primaryFocus;
    expect(primary, isNotNull);
    expect(primary, isNot(isA<FocusScopeNode>()), reason: '空态焦点不能悬空');
    expect(
      primary!.context!.findAncestorWidgetOfExactType<FormTextField>(),
      isNotNull,
      reason: '空态落输入框，可继续添加',
    );
  });

  testWidgets('触摸删词不抢走别处焦点', (tester) async {
    await openWords(tester, ['甲词', '乙词']);
    // 焦点停在输入框（打开时 autofocus），点删甲词。
    final before = FocusManager.instance.primaryFocus;
    expect(before, isNot(isA<FocusScopeNode>()));
    await tester.tap(find.byTooltip('删除屏蔽词').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('甲词'), findsNothing);
    expect(
      FocusManager.instance.primaryFocus,
      same(before),
      reason: '焦点没悬空时删除不还焦、不抢焦',
    );
  });
}
