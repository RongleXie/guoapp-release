import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../catalog_sort.dart';
import '../theme/app_skin.dart';
import '../v3/v3_tokens.dart';
import 'explicit_zone_focus.dart';
import 'focus_ring.dart';
import 'group_card.dart';
import 'motion/motion_widgets.dart';

typedef TitleMatches = Future<List<String>> Function(String query);

Future<String?> showLetterKeyboard(
  BuildContext context, {
  required String text,
  TitleMatches? matches,
}) => showDialog<String>(
  context: context,
  builder: (_) => _LetterKeyboard(text: text, matches: matches),
);

const _rows = ['ABCDEF', 'GHIJKL', 'MNOPQR', 'STUVWX', 'YZ1234', '567890'];

/// 字母键盘显式键位表：6 行 × 6 列字母数字（0-35）+ 底行
/// 退格/清空/确定（36-38，各占两列）。返回目标下标；
/// -1 = 右边缘出口（进右侧结果/联想区），-2 = 左边缘出口，
/// null = 该方向停住。搜索页内嵌面板与弹窗共用同一张表，
/// 不靠几何猜相邻键。
int? letterKeyboardTarget(int index, TraversalDirection direction) {
  if (index < 36) {
    final row = index ~/ 6;
    final column = index % 6;
    return switch (direction) {
      TraversalDirection.left => column > 0 ? index - 1 : -2,
      TraversalDirection.right => column < 5 ? index + 1 : -1,
      TraversalDirection.up => row > 0 ? index - 6 : null,
      TraversalDirection.down => row < 5 ? index + 6 : 36 + column ~/ 2,
    };
  }
  final slot = index - 36;
  return switch (direction) {
    TraversalDirection.left => slot > 0 ? index - 1 : -2,
    TraversalDirection.right => slot < 2 ? index + 1 : -1,
    TraversalDirection.up => 30 + slot * 2,
    TraversalDirection.down => null,
  };
}


/// 字母键盘面板（TV 搜索页左栏内嵌，与弹窗同一套键位）：
/// 遥控方向键在键间移动、确认键输入；退格/清空/确定在底行。
/// FongMi TV 搜索同布局：左键盘、右结果，输入即联想。
class LetterKeyboardPanel extends StatelessWidget {
  const LetterKeyboardPanel({
    super.key,
    required this.text,
    required this.onChanged,
    required this.onSubmit,
    this.autofocus = false,
    this.focusNodes,
  });
  final String text;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmit;
  final bool autofocus;

  /// 段表登记节点（39 个，与键位表下标一一对应）；
  /// 不传走按钮自带节点。
  final List<FocusNode>? focusNodes;

  @override
  Widget build(BuildContext context) => Column(
    spacing: 8,
    children: [
      for (final (row, keys) in _rows.indexed)
        Expanded(
          child: Row(
            spacing: 8,
            children: [
              for (final (column, key) in keys.split('').indexed)
                Expanded(
                  child: _Key(
                    focusNode: focusNodes?[row * 6 + column],
                    autofocus: autofocus && row == 0 && column == 0,
                    onPressed: () => onChanged(text + key),
                    child: Text(
                      key,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      Expanded(
        child: Row(
          spacing: 8,
          children: [
            Expanded(
              child: _Key(
                focusNode: focusNodes?[36],
                onPressed: () => onChanged(
                  text.isEmpty ? text : text.substring(0, text.length - 1),
                ),
                child: const Icon(Icons.backspace_outlined, size: 20),
              ),
            ),
            Expanded(
              child: _Key(
                focusNode: focusNodes?[37],
                onPressed: () => onChanged(''),
                child: Text(tr('清空')),
              ),
            ),
            Expanded(
              child: _Key(
                focusNode: focusNodes?[38],
                filled: true,
                onPressed: () => onSubmit(text.trim()),
                child: Text(tr('确定')),
              ),
            ),
          ],
        ),
      ),
    ],
  );
}

class _LetterKeyboard extends StatefulWidget {
  const _LetterKeyboard({required this.text, required this.matches});
  final String text;
  final TitleMatches? matches;

  @override
  State<_LetterKeyboard> createState() => _LetterKeyboardState();
}

class _LetterKeyboardState extends State<_LetterKeyboard> {
  late String _text = widget.text;
  List<String> _matches = const [];
  Timer? _debounce;
  int _generation = 0;

  /// 弹窗显式段表：左键盘（键位表）↔ 右联想列表。
  /// 键盘右边缘进首个联想，联想左键回离开键盘的那一格
  /// （记忆），上下逐条，边缘停住；初始落 A 键。
  final _pool = FocusNodePool();
  int _lastKeyIndex = 5;

  KeyEventResult _onRemoteKey(KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final direction = arrowDirectionOf(event);
    if (direction == null) return KeyEventResult.ignored;
    final current = zoneCurrentNode((node) => _pool.keyOf(node) != null);
    if (current == null) return KeyEventResult.ignored;
    final parts = _pool.keyOf(current)!.split('|');
    final index = int.tryParse(parts.last) ?? 0;
    void go(String key) => zoneFocus(_pool.node(key));
    if (parts[1] == 'key') {
      final target = letterKeyboardTarget(index, direction);
      if (target != null && target >= 0) {
        _lastKeyIndex = target;
        go('dlg|key|$target');
      } else if (target == -1 && _matches.isNotEmpty) {
        _lastKeyIndex = index;
        go('dlg|match|0');
      }
    } else {
      if (direction == TraversalDirection.left) {
        go('dlg|key|$_lastKeyIndex');
      } else if (direction == TraversalDirection.up && index > 0) {
        go('dlg|match|${index - 1}');
      } else if (direction == TraversalDirection.down &&
          index + 1 < _matches.length) {
        go('dlg|match|${index + 1}');
      }
    }
    return KeyEventResult.handled;
  }

  @override
  void initState() {
    super.initState();
    _match();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _generation++;
    _pool.dispose();
    super.dispose();
  }

  void _edit(String text) {
    setState(() => _text = text);
    _match();
  }

  void _match() {
    _debounce?.cancel();
    final generation = ++_generation;
    final query = _text.trim();
    final matches = widget.matches;
    if (matches == null || query.isEmpty) {
      setState(() => _matches = const []);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 250), () async {
      try {
        final items = await matches(query);
        if (mounted && generation == _generation) {
          setState(() => _matches = items);
        }
      } catch (_) {}
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Dialog(
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, event) => _onRemoteKey(event),
        child: SizedBox(
          width: 720,
          child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              Container(
                height: 48,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                alignment: Alignment.centerLeft,
                decoration: BoxDecoration(
                  color: glassDarkOf(context)
                      ? V3.glassCard
                      : colors.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Text(
                  _text.isEmpty ? tr('输入剧名拼音首字母，例如 BDZC') : _text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: _text.isEmpty ? colors.onSurfaceVariant : null,
                    letterSpacing: _text.isEmpty ? null : 2,
                  ),
                ),
              ),
              SizedBox(
                height: 328,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 20,
                  children: [
                    SizedBox(width: 360, child: _keyboard()),
                    Expanded(child: _results(theme)),
                  ],
                ),
              ),
            ],
          ),
          ),
        ),
      ),
    );
  }

  Widget _keyboard() => LetterKeyboardPanel(
    text: _text,
    autofocus: true,
    focusNodes: [for (var i = 0; i < 39; i++) _pool.node('dlg|key|$i')],
    onChanged: _edit,
    onSubmit: (text) => Navigator.pop(context, text),
  );

  Widget _results(ThemeData theme) => FadeSwitcher(
    child: SizedBox.expand(
      key: ValueKey(_matches.isEmpty),
      child: _resultList(theme),
    ),
  );

  Widget _resultList(ThemeData theme) {
    if (_matches.isEmpty) {
      return Center(
        child: Text(
          _text.trim().isEmpty
              ? tr('用左侧键盘输入')
              : tr('按「确定」搜索「{0}」', [_text.trim()]),
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return ListView(
      children: [
        for (final (index, item) in _matches.indexed)
          FocusRing(
            radius: 12,
            child: ListTile(
              focusNode: _pool.node('dlg|match|$index'),
              leading: const Icon(Icons.search_rounded),
              title: _highlightedTitle(context, item, _text),
              onTap: () => Navigator.pop(context, item),
            ),
          ),
      ],
    );
  }
}

Widget _highlightedTitle(BuildContext context, String item, String query) {
  final ranges = suggestionHighlightRanges(item, query);
  if (ranges.isEmpty) {
    return Text(item, maxLines: 1, overflow: TextOverflow.ellipsis);
  }
  final style = TextStyle(
    color: Theme.of(context).colorScheme.primary,
    fontWeight: FontWeight.w800,
  );
  final spans = <TextSpan>[];
  var cursor = 0;
  for (final (start, end) in ranges) {
    if (start > cursor) spans.add(TextSpan(text: item.substring(cursor, start)));
    spans.add(TextSpan(text: item.substring(start, end), style: style));
    cursor = end;
  }
  if (cursor < item.length) spans.add(TextSpan(text: item.substring(cursor)));
  return Text.rich(
    TextSpan(children: spans),
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
  );
}

class _Key extends StatelessWidget {
  const _Key({
    required this.onPressed,
    required this.child,
    this.autofocus = false,
    this.filled = false,
    this.focusNode,
  });
  final VoidCallback onPressed;
  final Widget child;
  final bool autofocus;
  final bool filled;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final skin = appSkinOf(context);
    final dark = glassDarkOf(context);
    final style = FilledButton.styleFrom(
      // 确定键 = 白胶囊黑字；字母键 = 玻璃底。每个键都接真实输入动作。
      backgroundColor: filled
          ? (dark ? V3.pillWhite : skin.primaryText.withValues(alpha: 0.84))
          : (dark ? V3.glassCard : skin.chipFill.withValues(alpha: 0.62)),
      foregroundColor: filled
          ? (dark ? V3.onPillWhite : skin.background)
          : (dark ? V3.textPrimary : skin.primaryText),
      side: BorderSide(color: dark ? V3.glassCardBorder : skin.border),
      padding: EdgeInsets.zero,
      minimumSize: Size.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    );
    return FocusRing(
      radius: 14,
      child: SizedBox.expand(
        child: filled
            ? FilledButton(
                autofocus: autofocus,
                focusNode: focusNode,
                style: style,
                onPressed: onPressed,
                child: child,
              )
            : FilledButton.tonal(
                autofocus: autofocus,
                focusNode: focusNode,
                style: style,
                onPressed: onPressed,
                child: child,
              ),
      ),
    );
  }
}
