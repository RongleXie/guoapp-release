import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../catalog_sort.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/slider_tile.dart';

/// 弹幕设置行焦点环：开关行/选项胶囊原来没有环，TV 遥控停在
/// 哪一行看不出来（滑杆行 SliderTile 自带环）。整行不放大
/// （scale 1），只描边，避免行与行重叠；手机点按不受影响
/// （环只在键盘/遥控高亮模式出现）。
Widget _focusRing(Widget child, {double radius = 12}) =>
    FocusRing(radius: radius, scale: 1, child: child);

List<String> get _colorLabels => [
  tr('白色'),
  tr('黄色'),
  tr('青色'),
  tr('粉色'),
  tr('绿色'),
];

class DanmakuSettingsList extends StatelessWidget {
  const DanmakuSettingsList({
    super.key,
    required this.session,
    required this.onFailure,
  });

  final PlaybackSession session;
  final VoidCallback onFailure;

  Future<void> _toggle() async {
    try {
      await session.toggleDanmaku();
    } catch (_) {
      onFailure();
    }
  }

  // 调用形态：TV 播放页 AlertDialog 内容（宿主「关闭」钮已
  // autofocus 落点）/ 非 TV 播放页右侧抽屉（showGeneralDialog，
  // 宿主只有标题栏 ×、无落点）。两者都是独立路由，不在
  // ExplicitFocusScope 内。只包这一层面板列表：遥控方向键
  // 在本面板子树内逐格走、先滚再找，不串播放页底下控件；
  // 内嵌的 DanmakuSettings（设置页详情/播放设置展开区）不包，
  // 它已在宿主的 remotePageKey 范围内，再包会把上/下出口
  // 困死在弹幕段内。滑杆上下逃逸在 SliderTile 的
  // HardwareKeyboard 层先拦截（focusInDirection），不经这里，
  // 左右调值由 Slider 自己 handled，也不到这里。
  // pageContext 用 builder context，是面板全部焦点节点的祖先。
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([session, session.danmaku]),
    builder: (context, _) {
      final form = AppScope.formFactorOf(context);
      final remote = form == FormFactor.television || form == FormFactor.pad;
      return Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, event) => remote
            ? remotePageKey(
                context,
                event,
                // 上边缘交宿主：抽屉标题栏 × 在面板外，靠全局
                // 最近邻（路由内过滤）上去，不困死在面板里；
                // TV 弹窗上方无可达项则停住，关闭靠返回键/
                // 宿主「关闭」钮（进面板前落点就在那）。
                onUpEdge: () =>
                    (intendedFocusNode() ?? FocusManager.instance.primaryFocus)
                        ?.focusInDirection(TraversalDirection.up),
              )
            : KeyEventResult.ignored,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            _focusRing(
              SwitchListTile(
                // 抽屉（pad 遥控）打开落首行；TV 弹窗不抢宿主
                // 「关闭」钮的 autofocus 落点，手机/PC 不动。
                autofocus: form == FormFactor.pad,
                contentPadding: EdgeInsets.zero,
                title: Text(tr('显示弹幕')),
                value: session.danmakuEnabled,
                onChanged: (_) => _toggle(),
              ),
            ),
            DanmakuSettings(
              session: session,
              onFailure: onFailure,
              dense: true,
            ),
          ],
        ),
      );
    },
  );
}

class DanmakuSettings extends StatelessWidget {
  const DanmakuSettings({
    super.key,
    this.session,
    this.preferences,
    this.save,
    this.onFailure,
    this.dense = false,
  }) : assert(
         session != null || (preferences != null && save != null),
         '需要 session，或者 preferences 与 save',
       );

  final PlaybackSession? session;
  final PlaybackPreferences? preferences;

  /// updater 形式：队列内读当前偏好 copyWith，不传整表快照。
  final void Function(
    PlaybackPreferences Function(PlaybackPreferences current),
  )?
  save;
  final VoidCallback? onFailure;

  final bool dense;

  PlaybackPreferences get _preferences =>
      preferences ?? session?.preferences ?? const PlaybackPreferences();

  Future<void> _apply(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      onFailure?.call();
    }
  }

  void _save(
    PlaybackPreferences Function(PlaybackPreferences current) update,
  ) => save?.call(update);

  double get _scale => _preferences.danmakuScale;
  double get _opacity => _preferences.danmakuOpacity;
  double get _stroke => _preferences.danmakuStroke;
  double get _shadow => _preferences.danmakuShadow;

  Widget _scaleTile() => SliderTile(
    title: tr('字号'),
    value: _scale,
    min: danmakuScaleMin,
    max: danmakuScaleMax,
    divisions: 14,
    label: (value) => '${(value * 100).round()}%',
    onChanged: (value) => _apply(
      () => session?.setDanmakuScale(value) ?? _asyncSave(scale: value),
    ),
  );

  Widget _opacityTile() => SliderTile(
    title: tr('透明度'),
    value: _opacity,
    min: .1,
    max: 1,
    divisions: 18,
    label: (value) => '${(value * 100).round()}%',
    onChanged: (value) => _apply(
      () => session?.setDanmakuOpacity(value) ?? _asyncSave(opacity: value),
    ),
  );

  Widget _strokeTile() => SliderTile(
    title: tr('描边'),
    value: _stroke,
    min: danmakuStrokeMin,
    max: danmakuStrokeMax,
    divisions: 12,
    label: (value) => value == 0 ? tr('关闭') : value.toStringAsFixed(1),
    onChanged: (value) => _apply(
      () => session?.setDanmakuStroke(value) ?? _asyncSave(stroke: value),
    ),
  );

  Widget _shadowTile() => SliderTile(
    title: tr('阴影'),
    value: _shadow,
    min: danmakuShadowMin,
    max: danmakuShadowMax,
    divisions: 12,
    label: (value) => value == 0 ? tr('关闭') : value.toStringAsFixed(1),
    onChanged: (value) => _apply(
      () => session?.setDanmakuShadow(value) ?? _asyncSave(shadow: value),
    ),
  );

  Widget _speedTile() => SliderTile(
    title: tr('滚动速度'),
    value: _preferences.danmakuSpeed,
    min: danmakuSpeedMin,
    max: danmakuSpeedMax,
    divisions: 15,
    label: (value) => '${value.toStringAsFixed(1)}x',
    onChanged: (value) => _apply(
      () => session?.setDanmakuSpeed(value) ?? _asyncSave(speed: value),
    ),
  );

  Future<void> _asyncSave({
    double? scale,
    int? color,
    double? opacity,
    double? stroke,
    double? shadow,
    bool? bold,
    DanmakuCoverage? coverage,
    double? speed,
    DanmakuMerge? merge,
    List<String>? words,
    bool? blockEnabled,
  }) async {
    _save(
      (p) => p.copyWith(
        danmakuScale: scale,
        danmakuColor: color,
        danmakuOpacity: opacity,
        danmakuStroke: stroke,
        danmakuShadow: shadow,
        danmakuBold: bold,
        danmakuCoverage: coverage,
        danmakuSpeed: speed,
        danmakuMerge: merge,
        danmakuWords: words,
        danmakuBlockEnabled: blockEnabled,
      ),
    );
  }

  Future<void> _editWords(BuildContext context) async {
    final words = await showDialog<List<String>>(
      context: context,
      builder: (_) => _WordsDialog(initial: _preferences.danmakuWords),
    );
    if (words == null) return;
    await _apply(
      () => session?.setDanmakuWords(words) ?? _asyncSave(words: words),
    );
  }

  @override
  Widget build(BuildContext context) {
    final preferences = _preferences;
    final colors = Theme.of(context).colorScheme;
    final label = TextStyle(fontSize: 14, color: colors.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _section(context, tr('弹幕屏蔽')),
        _focusRing(
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('屏蔽弹幕')),
            subtitle: Text(tr('隐藏含屏蔽词的弹幕，关闭后保留屏蔽词')),
            value: preferences.danmakuBlockEnabled,
            onChanged: (value) => _apply(
              () =>
                  session?.setDanmakuBlockEnabled(value) ??
                  _asyncSave(blockEnabled: value),
            ),
          ),
        ),
        Text(
          preferences.danmakuWords.isEmpty
              ? tr('添加屏蔽词后，含有这些词的弹幕将不再显示。')
              : tr('已设置 {0} 个屏蔽词', [preferences.danmakuWords.length]),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 13, height: 1.4, color: label.color),
        ),
        if (session != null && preferences.danmakuWords.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              tr('当前已加载的弹幕中，屏蔽了 {0} 条', [session!.danmaku.blockedCount]),
              style: TextStyle(fontSize: 13, color: label.color),
            ),
          ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: FocusRing(
            radius: 20,
            child: OutlinedButton.icon(
              onPressed: () => _editWords(context),
              icon: const Icon(Icons.filter_alt_outlined, size: 18),
              label: Text(tr('管理屏蔽词')),
            ),
          ),
        ),
        _section(context, tr('外观')),
        _scaleTile(),
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
          // 上/下进组落当前颜色 chip，不落几何最近的首个
          // chip（FocusEntryGroup）；播放页 dense 形态同规则。
          child: FocusEntryGroup(
            child: Wrap(
              spacing: 9,
              runSpacing: 9,
              children: [
                for (final (index, color) in danmakuColors.indexed)
                  Semantics(
                    selected: preferences.danmakuColor == color,
                    child: _focusRing(
                      ChoiceChip(
                        avatar: CircleAvatar(backgroundColor: Color(color)),
                        label: Text(_colorLabels[index]),
                        selected: preferences.danmakuColor == color,
                        showCheckmark: false,
                        shape: const StadiumBorder(),
                        onSelected: (_) => _apply(
                          () =>
                              session?.setDanmakuColor(color) ??
                              _asyncSave(color: color),
                        ),
                      ),
                      radius: 999,
                    ),
                  ),
              ],
            ),
          ),
        ),
        _opacityTile(),
        _focusRing(
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('加粗')),
            value: preferences.danmakuBold,
            onChanged: (value) => _apply(
              () => session?.setDanmakuBold(value) ?? _asyncSave(bold: value),
            ),
          ),
        ),
        _strokeTile(),
        _shadowTile(),
        _section(context, tr('滚动')),
        _speedTile(),
        _section(context, tr('合并重复')),
        Text(
          preferences.danmakuMerge == DanmakuMerge.off
              ? tr('每条弹幕单独滚动')
              : tr('相近时间的相同弹幕合为一条并计数'),
          style: TextStyle(fontSize: 12, height: 1.4, color: label.color),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 8, 0, 8),
          // 上/下进组落当前合并 chip，见颜色组。
          child: FocusEntryGroup(
            child: Wrap(
              spacing: 9,
              runSpacing: 9,
              children: [
                for (final merge in DanmakuMerge.values)
                  Semantics(
                    selected: preferences.danmakuMerge == merge,
                    child: _focusRing(
                      ChoiceChip(
                        label: Text(merge.label),
                        selected: preferences.danmakuMerge == merge,
                        showCheckmark: false,
                        shape: const StadiumBorder(),
                        onSelected: (_) => _apply(
                          () =>
                              session?.setDanmakuMerge(merge) ??
                              _asyncSave(merge: merge),
                        ),
                      ),
                      radius: 999,
                    ),
                  ),
              ],
            ),
          ),
        ),
        _section(context, tr('显示区域')),
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
          // 上/下进组落当前显示区域 chip，见颜色组。
          child: FocusEntryGroup(
            child: Wrap(
              spacing: 9,
              runSpacing: 9,
              children: [
                for (final coverage in DanmakuCoverage.values)
                  Semantics(
                    selected: preferences.danmakuCoverage == coverage,
                    child: _focusRing(
                      ChoiceChip(
                        label: Text(coverage.label),
                        selected: preferences.danmakuCoverage == coverage,
                        showCheckmark: false,
                        shape: const StadiumBorder(),
                        onSelected: (_) => _apply(
                          () =>
                              session?.setDanmakuCoverage(coverage) ??
                              _asyncSave(coverage: coverage),
                        ),
                      ),
                      radius: 999,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _section(BuildContext context, String title) => Padding(
    padding: EdgeInsets.fromLTRB(0, dense ? 18 : 24, 0, 8),
    child: Text(
      title,
      style: Theme.of(
        context,
      ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
    ),
  );
}

class _WordsDialog extends StatefulWidget {
  const _WordsDialog({required this.initial});
  final List<String> initial;

  @override
  State<_WordsDialog> createState() => _WordsDialogState();
}

class _WordsDialogState extends State<_WordsDialog> {
  late final _controller = TextEditingController();
  // 词表按规范化口径去重：行以词为稳定 key，重复词会撞 key。
  late List<String> _words = normalizeDanmakuWords(widget.initial);
  String? _error;
  final _wordsScrollController = ScrollController();
  final _inputFocus = FocusNode(debugLabel: 'danmaku-words-input');
  // 每词一行一个焦点节点：删词后焦点落相邻存活词行本身，
  // 不是其删除钮，连按确认不会误删下一个。
  final _rowFocus = <String, FocusNode>{};

  FocusNode _rowNode(String word) => _rowFocus.putIfAbsent(
    word,
    () => FocusNode(debugLabel: 'danmaku-word-row'),
  );

  @override
  void dispose() {
    _controller.dispose();
    _wordsScrollController.dispose();
    _inputFocus.dispose();
    for (final node in _rowFocus.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _delete(String word) {
    final index = _words.indexOf(word);
    if (index < 0) return;
    setState(() => _words = [..._words]..removeAt(index));
    final removedNode = _rowFocus.remove(word);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      removedNode?.dispose();
      if (!mounted) return;
      // 只在焦点悬空（正聚焦的删除钮随行卸载掉回 scope）时
      // 还焦：触摸删词而焦点在别处时不抢焦。落点是相邻存活
      // 词行本身（同位置的下一词，删末尾落上一词），删空
      // 落输入框可继续添加。
      final primary = FocusManager.instance.primaryFocus;
      if (primary != null && primary is! FocusScopeNode) return;
      if (_words.isEmpty) {
        _inputFocus.requestFocus();
        return;
      }
      final target = _rowNode(
        _words[index.clamp(0, _words.length - 1).toInt()],
      );
      if (focusNodeAttached(target)) {
        target.requestFocus();
        final box = target.context?.findRenderObject();
        if (box is RenderBox && box.hasSize) {
          box.showOnScreen(rect: (Offset.zero & box.size).inflate(4));
        }
      } else {
        _inputFocus.requestFocus();
      }
    });
  }

  void _add() {
    final word = _controller.text.trim();
    if (word.isEmpty) return;
    if (word.length > danmakuWordLength) {
      setState(() => _error = tr('单个屏蔽词最多 {0} 个字', [danmakuWordLength]));
      return;
    }
    final key = normalizedSearchText(word);
    if (key.isEmpty) {
      setState(() => _error = tr('只有标点或空格的词无法匹配弹幕'));
      return;
    }
    if (_words.any((entry) => normalizedSearchText(entry) == key)) {
      setState(() => _error = tr('这个词已经在列表里了'));
      return;
    }
    setState(() {
      _words = [..._words, word];
      _error = null;
    });
    _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(tr('弹幕屏蔽词')),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: FormTextField(
                      controller: _controller,
                      focusNode: _inputFocus,
                      autofocus: true,
                      maxLength: danmakuWordLength,
                      decoration: InputDecoration(
                        hintText: tr('输入要屏蔽的词'),
                        counterText: '',
                      ),
                      onSubmitted: (_) => _add(),
                    ),
                  ),
                  _focusRing(
                    FilledButton(onPressed: _add, child: Text(tr('添加'))),
                    radius: 20,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                tr('屏蔽词 {0} 条', [_words.length]),
                style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    error,
                    style: TextStyle(fontSize: 13, color: colors.error),
                  ),
                ),
              if (_words.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text(
                    tr('还没有屏蔽词'),
                    style: TextStyle(color: colors.onSurfaceVariant),
                  ),
                )
              else
                SizedBox(
                  height: (_words.length * 48).clamp(48, 288).toDouble(),
                  child: Container(
                    decoration: BoxDecoration(
                      color: colors.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Scrollbar(
                      controller: _wordsScrollController,
                      thumbVisibility: true,
                      child: ListView.builder(
                        controller: _wordsScrollController,
                        primary: false,
                        itemCount: _words.length,
                        itemExtent: 48,
                        itemBuilder: (context, index) {
                          final word = _words[index];
                          // 稳定 key 认词不认位置：无 key 时删词后
                          // 元素按下标复用，焦点停在下一词的删除
                          // 钮上，连按确认会误删下一个。
                          return Focus(
                            key: ValueKey(word),
                            focusNode: _rowNode(word),
                            // 只作删词后落点，不新增遥控/Tab 停靠点，
                            // 方向键从行出发照常到删除钮/下一行。
                            skipTraversal: true,
                            child: _focusRing(
                              Padding(
                                padding: const EdgeInsets.only(
                                  left: 12,
                                  right: 8,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Tooltip(
                                        message: word,
                                        child: Text(
                                          word,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ),
                                    _focusRing(
                                      IconButton(
                                        tooltip: tr('删除屏蔽词'),
                                        icon: const Icon(
                                          Icons.close_rounded,
                                          size: 20,
                                        ),
                                        onPressed: () => _delete(word),
                                      ),
                                      radius: 999,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            onPressed: () => Navigator.pop(context, _words),
            child: Text(tr('保存')),
          ),
        ),
      ],
    );
  }
}
