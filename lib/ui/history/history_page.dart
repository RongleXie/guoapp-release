import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../reserve/reserve_page.dart';
import '../../source_modules.dart';
import '../../watch_history.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../settings/settings_rows.dart';
import '../shell/app_shell.dart';
import '../theme/motion.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/page_header.dart';
import '../widgets/search_field.dart';
import '../widgets/cover_image.dart';
import '../widgets/status_view.dart';
import '../widgets/tv_focus_sections.dart';
import '../widgets/undo_bar.dart';
import '../v3/v3_header.dart';
import '../v3/v3_tokens.dart';

typedef _View = ({
  List<WatchEntry> history,
  List<WatchEntry> shown,
  Set<String>? selection,
});

class HistoryPage extends StatefulWidget {
  const HistoryPage({
    super.key,
    required this.store,
    this.root = false,
    this.entryFocus,
  });
  final LocalStore store;
  final bool root;

  /// 壳层侧栏右键/顶栏下键进历史的落点（首张海报，
  /// 空列表时搜索框）；不传则用本页自有节点。
  final FocusNode? entryFocus;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> with ShellTabBarHider {
  // 根页批量选择时底部删除栏占位，手机悬浮底栏让位隐藏；
  // 非根页走根路由整屏覆盖，无壳层祖先时同步为空操作。
  @override
  bool get shellTabBarHidden => _selection != null;

  final _query = TextEditingController();
  late final _firstPoster = widget.entryFocus ?? FocusNode();
  late final _ownsFirstPoster = widget.entryFocus == null;
  final _editButton = FocusNode(debugLabel: 'history-edit');
  final _clearButton = FocusNode(debugLabel: 'history-clear');
  final _selectAllFocus = FocusNode(debugLabel: 'history-select-all');
  final _deleteFocus = FocusNode(debugLabel: 'history-delete');
  final _doneFocus = FocusNode(debugLabel: 'history-done');
  final _searchField = FocusNode(debugLabel: 'history-search');
  // 每条记录一个稳定焦点节点（首项走 _firstPoster 壳层
  // 入口节点）：跨时段组落焦认显式目标节点，不靠
  // nextFocus traversal——下一组首项在懒 sliver 屏外
  // 未挂载时遍历里没有它，会吞键卡在组末。
  final _posterNodes = <String, FocusNode>{};
  final _scrollController = ScrollController();
  final _entered = <Object>{};
  final _gridColumns = GridColumnsRef();
  // 头行↔网格上下往返列记忆（302 F）：竖移保留期望列，
  // 网格内横移清记忆（_gridKey），头行横移段表更新。
  final _columnMemory = TvColumnMemory();
  Set<String>? _selection;

  bool get _v3 => widget.store.v3Ui;
  late Listenable _listenable = Listenable.merge([widget.store, _query]);

  @override
  void didUpdateWidget(HistoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      _listenable = Listenable.merge([widget.store, _query]);
    }
  }

  @override
  void initState() {
    super.initState();
    // push 进来落首项（空态落搜索框）：上一页残留焦点不在
    // 本页子树内时不能当「已有焦点」挡住首焦（P1）。
    if (!widget.root) {
      _keepFocus(_firstPoster, fallback: _searchField, entry: true);
    }
  }

  @override
  void dispose() {
    _query.dispose();
    if (_ownsFirstPoster) _firstPoster.dispose();
    _editButton.dispose();
    _clearButton.dispose();
    _selectAllFocus.dispose();
    _deleteFocus.dispose();
    _doneFocus.dispose();
    _searchField.dispose();
    for (final node in _posterNodes.values) {
      node.dispose();
    }
    _scrollController.dispose();
    super.dispose();
  }

  /// 遥控形态（TV/pad，与 _wide/_television 接页键口径
  /// 一致；此前只认 television，pad push 进来无首焦）把
  /// 焦点保到 [target]（不在树上退 [fallback]）。
  /// [entry] 为 push 首焦：当前焦点只要不在本页子树内
  /// （上一页残留/路由 scope）就落首项，不被残留挡住；
  /// 非 entry（删除/编辑切换）已有真实焦点时不抢。
  /// 返回上一页还焦走路由 scope 的 focusedChild，不受
  /// 首焦影响；从详情返回本页不重跑 initState，还焦到
  /// 原海报的既有逻辑不变。
  void _keepFocus(
    FocusNode target, {
    FocusNode? fallback,
    bool entry = false,
    int attempt = 0,
  }) => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    final form = AppScope.formFactorOf(context);
    if (!AppScope.tvLayoutOf(context) && form != FormFactor.pad) return;
    final focused = FocusManager.instance.primaryFocus;
    if (focused != null && focused is! FocusScopeNode) {
      if (!entry) return;
      var inside = false;
      focused.context?.visitAncestorElements((element) {
        if (element == context) {
          inside = true;
          return false;
        }
        return true;
      });
      if (inside) return;
    }
    for (final node in [target, ?fallback]) {
      if (node.context?.mounted ?? false) {
        revealFocus(node);
        return;
      }
    }
    // 首帧目标还没建出（懒网格/转场）时再等一帧，不静默放弃。
    if (attempt < 2) {
      _keepFocus(
        target,
        fallback: fallback,
        entry: entry,
        attempt: attempt + 1,
      );
    }
  });

  /// [entry] 的海报焦点节点：全表首项用壳层入口节点
  /// [_firstPoster]，其余用稳定节点表（跨组显式落焦与
  /// 重建还焦都认它，不随懒 sliver 挂载/卸载换节点）。
  FocusNode _nodeFor(WatchEntry entry, WatchEntry? first) => entry == first
      ? _firstPoster
      : _posterNodes.putIfAbsent(entry.drama.id, FocusNode.new);

  /// 跨时段组显式落焦：目标可能在懒 sliver 屏外未挂载，
  /// 先按方向滚半屏多、逐帧重试到构建出来再落焦
  /// （ensureFocus），不靠 nextFocus traversal 撞未挂载
  /// 节点吞键。恒返回 true 表示已受理落焦链。
  bool _focusAcrossGroup(WatchEntry target, WatchEntry? first, int direction) {
    final node = _nodeFor(target, first);
    // 目标已在缓存区构建但远在屏外时，revealFocus 的
    // ensureVisible(keepVisibleAtEnd) 对屏外上方目标不
    // 滚动（实测组首左键 offset 不动、焦点落屏外卡）；
    // 先按目标实际位置把列表跳到它附近，再走落焦链。
    final targetContext = node.context;
    if (targetContext != null &&
        targetContext.mounted &&
        _scrollController.hasClients) {
      final box = targetContext.findRenderObject();
      if (box is RenderBox && box.attached && box.hasSize) {
        final rect = box.localToGlobal(Offset.zero) & box.size;
        final position = _scrollController.position;
        if (rect.bottom < 0 || rect.top > position.viewportDimension) {
          final next = (position.pixels + rect.top - 80).clamp(
            position.minScrollExtent,
            position.maxScrollExtent,
          );
          if (next != position.pixels) _scrollController.jumpTo(next);
        }
      }
    }
    ensureFocus(
      node,
      scrollIntoView: () {
        if (!_scrollController.hasClients) return;
        final position = _scrollController.position;
        final next =
            (position.pixels + direction * position.viewportDimension * 0.6)
                .clamp(position.minScrollExtent, position.maxScrollExtent);
        if (next != position.pixels) _scrollController.jumpTo(next);
      },
    );
    return true;
  }

  /// 历史网格左右键显式逐格：组内落相邻项稳定节点
  /// （行中格右移不靠几何最近邻猜——同组行中右键曾
  /// 无用例覆盖、实测落不到下一格），组末/组首跨组
  /// 落相邻组首/末项；全表首尾停住。上下键交页键。
  KeyEventResult _gridKey(
    List<WatchEntry> entries,
    int index,
    int periodIndex,
    List<MapEntry<WatchPeriod, List<WatchEntry>>> periodGroups,
    WatchEntry? first,
    KeyEvent event,
  ) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowRight:
        _columnMemory.forget();
        if (index < entries.length - 1) {
          _focusAcrossGroup(entries[index + 1], first, 1);
        } else if (periodIndex < periodGroups.length - 1) {
          _focusAcrossGroup(
            periodGroups[periodIndex + 1].value.first,
            first,
            1,
          );
        }
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowLeft:
        _columnMemory.forget();
        if (index > 0) {
          _focusAcrossGroup(entries[index - 1], first, -1);
        } else if (periodIndex > 0) {
          _focusAcrossGroup(
            periodGroups[periodIndex - 1].value.last,
            first,
            -1,
          );
        } else {
          // 全表首项左键交外层（壳层回侧栏）。
          return KeyEventResult.ignored;
        }
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  void _startEditing() {
    setState(() => _selection = {});
    _keepFocus(_firstPoster);
  }

  void _finishEditing() {
    setState(() => _selection = null);
    _keepFocus(_editButton);
  }

  void _toggle(String id) => setState(() {
    final selection = {...?_selection};
    if (!selection.remove(id)) selection.add(id);
    _selection = selection;
  });

  Future<void> _remove(Set<String> ids, {required bool clear}) async {
    if (ids.isEmpty) return;
    // 单条删除傻瓜化：不弹确认，直接删 + SnackBar 撤销（进度
    // 原样恢复）；批量与清空影响大，保留确认框。
    if (!clear && ids.length == 1) {
      final entry = widget.store.watched(ids.single);
      final messenger = ScaffoldMessenger.of(context);
      await saveSetting(context, () => widget.store.removeHistory(ids));
      if (!mounted) return;
      setState(() => _selection = null);
      final message = entry == null
          ? tr('已删除 1 条观看记录')
          : tr('已删除「{0}」的观看记录', [entry.drama.title]);
      // TV/pad 撤销走遥控可达的撤销条（SnackBar 撤销钮
      // 六键够不着，假闭环）；关条还焦首项/搜索框。
      // 手机/PC 原 SnackBar 不变。
      if (entry != null && remoteUndoForm(context)) {
        await showUndoBar(
          context,
          message: message,
          // 空态时搜索框挂的也是 _firstPoster，同节点。
          returnFocus: _firstPoster,
          onUndo: () =>
              widget.store.restoreHistory([entry]).catchError((Object failure) {
                messenger.showSnackBar(SnackBar(content: Text('$failure')));
              }),
        );
        if (mounted) {
          _keepFocus(_firstPoster, fallback: _searchField);
        }
        return;
      }
      _keepFocus(_firstPoster, fallback: _searchField);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            persist: false,
            content: Text(message),
            action: entry == null
                ? null
                : SnackBarAction(
                    label: tr('撤销'),
                    onPressed: () => widget.store
                        .restoreHistory([entry])
                        .catchError(
                          (Object failure) => messenger.showSnackBar(
                            SnackBar(content: Text('$failure')),
                          ),
                        ),
                  ),
          ),
        );
      return;
    }
    final colors = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(clear ? tr('清空观看记录？') : tr('删除 {0} 条观看记录？', [ids.length])),
        content: Text(
          clear
              ? tr('将删除当前列出的 {0} 条观看记录，追剧不受影响。', [ids.length])
              : tr('追剧不受影响。'),
        ),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr('取消')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: colors.error,
                foregroundColor: colors.onError,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: Text(clear ? tr('清空') : tr('删除')),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await saveSetting(context, () => widget.store.removeHistory(ids));
    if (!mounted) return;
    setState(() => _selection = null);
    _keepFocus(_firstPoster, fallback: _searchField);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _listenable,
    builder: (context, _) {
      syncShellTabBar();
      final history = widget.store.history;
      final shown = [
        for (final entry in history)
          if (matchesWatchTitle(entry, _query.text)) entry,
      ];
      final view = (
        history: history,
        shown: shown,
        selection: _selection?.intersection({
          for (final entry in shown) entry.drama.id,
        }),
      );
      return PopScope(
        canPop: _selection == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _finishEditing();
        },
        // 版式认 tvLayout：PC A 方案走 TV 历史版式，
        // 搜索框真键盘（内置键盘只真 TV）。
        child: switch (
          AppScope.tvLayoutOf(context)
              ? FormFactor.television
              : AppScope.formFactorOf(context)
        ) {
          FormFactor.phone => _phone(context, view),
          FormFactor.pad || FormFactor.window => _wide(context, view),
          FormFactor.television => _television(context, view),
        },
      );
    },
  );

  Set<String> _ids(_View view) => {
    for (final entry in view.shown) entry.drama.id,
  };

  Widget _search({double height = 40, FocusNode? focusNode}) => SearchField(
    hint: tr('搜索观看记录'),
    controller: _query,
    focusNode: focusNode,
    height: height,
    onSubmitted: (_) {},
    letterKeyboard: widget.store.televisionKeyboard,
    matches: (query) async => {
      for (final entry in widget.store.history)
        if (matchesWatchTitle(entry, query)) entry.drama.title,
    }.toList(),
  );

  Widget _textButton(
    String label,
    VoidCallback? onPressed, {
    IconData? icon,
    FocusNode? focusNode,
  }) => FocusRing(
    radius: 20,
    child: icon == null
        ? TextButton(
            focusNode: focusNode,
            onPressed: onPressed,
            style: _v3
                ? TextButton.styleFrom(foregroundColor: Colors.white)
                : null,
            child: Text(label),
          )
        : TextButton.icon(
            focusNode: focusNode,
            onPressed: onPressed,
            style: _v3
                ? TextButton.styleFrom(foregroundColor: Colors.white)
                : null,
            icon: Icon(icon, size: 18),
            label: Text(label),
          ),
  );

  List<Widget> _browseActions(_View view, {bool icons = true}) => [
    _textButton(
      tr('编辑'),
      view.shown.isEmpty ? null : _startEditing,
      icon: icons ? Icons.check_box_outlined : null,
      focusNode: _editButton,
    ),
    _textButton(
      tr('清空'),
      view.shown.isEmpty ? null : () => _remove(_ids(view), clear: true),
      icon: icons ? Icons.delete_outline_rounded : null,
      focusNode: _clearButton,
    ),
  ];

  Widget _selectAll(_View view) {
    final all = _ids(view);
    final everything = view.selection!.length == all.length;
    return _textButton(
      everything ? tr('取消全选') : tr('全选'),
      () => setState(() => _selection = everything ? {} : all),
      focusNode: _selectAllFocus,
    );
  }

  Widget _deleteButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return FocusRing(
      radius: 20,
      child: FilledButton.icon(
        focusNode: _deleteFocus,
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: selection.isEmpty
            ? null
            : () => _remove(selection, clear: false),
        icon: const Icon(Icons.delete_outline_rounded, size: 18),
        label: Text(tr('删除')),
      ),
    );
  }

  // 宽屏头部已有 × 退出编辑，不再重复放「完成」；电视无 ×，保留。
  List<Widget> _editActions(_View view, {bool done = true}) => [
    _selectAll(view),
    _deleteButton(view),
    if (done) _textButton(tr('完成'), _finishEditing, focusNode: _doneFocus),
  ];

  Widget _title(_View view, double size) => Semantics(
    header: true,
    child: FadeSwitcher(
      duration: Motion.short,
      alignment: AlignmentDirectional.centerStart,
      child: Text(
        key: ValueKey(view.selection == null),
        view.selection == null
            ? tr('最近观看')
            : tr('已选择 {0} 部', [view.selection!.length]),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: size, fontWeight: FontWeight.w800),
      ),
    ),
  );

  Widget _trailing(
    _View view,
    Widget search, {
    double spacing = 8,
    bool done = true,
  }) => FadeSwitcher(
    duration: Motion.short,
    alignment: AlignmentDirectional.centerEnd,
    child: Row(
      key: ValueKey(view.selection == null),
      mainAxisSize: MainAxisSize.min,
      spacing: spacing,
      children: view.selection == null
          ? [search, ..._browseActions(view)]
          : _editActions(view, done: done),
    ),
  );

  /// 手机 V3 头部：返回圆钮 +「最近观看 · N」（参考图）。
  /// 编辑/清空入口在胶囊行与记录卡「更多/长按」，头部不放文字按钮。
  Widget _v3Header(_View view) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
    child: Row(
      children: [
        V3CircleButton(
          icon: Icons.arrow_back_rounded,
          tooltip: tr('返回'),
          onTap: () => AppShellState.of(context)?.selectTab(AppTab.explore),
        ),
        const SizedBox(width: 12),
        Semantics(
          header: true,
          child: Text.rich(
            TextSpan(
              text: tr('最近观看'),
              children: [
                TextSpan(
                  text: '  ·  ${view.history.length}',
                  style: const TextStyle(
                    fontSize: V3.fontCardTitle,
                    fontWeight: FontWeight.w600,
                    color: V3.textTertiary,
                  ),
                ),
              ],
            ),
            style: const TextStyle(
              fontSize: V3.fontTabTitle,
              fontWeight: FontWeight.w800,
              color: V3.textPrimary,
            ),
          ),
        ),
      ],
    ),
  );

  /// 清空记录 / 预约下一季玻璃胶囊行（参考图）。
  Widget _chips(_View view) {
    Widget chip(IconData icon, String label, VoidCallback? onTap) => Material(
      color: V3.glassCard,
      shape: const StadiumBorder(side: BorderSide(color: V3.glassCardBorder)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        splashColor: Colors.transparent,
        child: Container(
          height: V3.chipHeight,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: V3.chipPaddingH),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 15,
                color: onTap == null ? V3.textTertiary : V3.textSecondary,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: V3.fontChip,
                  fontWeight: FontWeight.w600,
                  color: onTap == null ? V3.textTertiary : Colors.white,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Row(
        spacing: V3.chipGap,
        children: [
          if (widget.store.historyAutoSwitchNote case final note?
              when view.history.isNotEmpty)
            chip(Icons.swap_horiz_rounded, note, null),
          chip(
            Icons.delete_outline_rounded,
            tr('清空记录'),
            view.shown.isEmpty ? null : () => _remove(_ids(view), clear: true),
          ),
          chip(
            Icons.event_available_outlined,
            tr('预约下一季'),
            () => openPage<void>(
              context,
              (_) => ReservePage(store: widget.store),
            ),
          ),
        ],
      ),
    );
  }

  String _clock(double seconds) {
    final total = seconds.round().clamp(0, 359999);
    final m = total ~/ 60;
    final sec = (total % 60).toString().padLeft(2, '0');
    return '$m:$sec';
  }

  String _remaining(WatchEntry entry) {
    final left = entry.duration - entry.position;
    if (entry.duration <= 0 || left <= 1) return tr('已看完');
    if (left < 60) return tr('还剩 {0} 秒', [left.ceil()]);
    return tr('还剩 {0} 分钟', [(left / 60).ceil()]);
  }

  String _watchedAt(DateTime time) {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final hm = '${two(time.hour)}:${two(time.minute)}';
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(time.year, time.month, time.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return tr('今天 {0} 看过', [hm]);
    if (diff == 1) return tr('昨天 {0} 看过', [hm]);
    return tr('{0}月{1}日看过', [time.month, time.day]);
  }

  /// 空态（与追剧页同形态）：大描边图标 + 标题 + 引导文案。
  Widget _v3Empty(_View view) {
    final empty = view.history.isEmpty;
    final message = empty
        ? missingSourceHint(
                widget.store.missingSourceRecords().history,
                tr('条观看记录'),
              ) ??
              tr('去发现页，挑一部喜欢的短剧。')
        : null;
    return Center(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(32, 40, 32, 90),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              empty ? Icons.history_rounded : Icons.search_off_rounded,
              size: 46,
              color: Colors.white,
            ),
            const SizedBox(height: 18),
            Text(
              empty ? tr('还没有观看记录') : tr('没有匹配的记录'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
            if (message != null) ...[
              const SizedBox(height: 10),
              Text(
                message,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 14, color: V3.textTertiary),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _phone(BuildContext context, _View view) {
    final selection = view.selection;
    final root = widget.root;
    return Scaffold(
      backgroundColor: _v3 ? V3.bgPrimary : null,
      appBar: root
          ? null
          : _v3
          ? GlassAppBar(
              title: selection == null
                  ? tr('最近观看')
                  : tr('已选择 {0} 部', [selection.length]),
              onBack: selection == null ? null : _finishEditing,
              actions: selection == null
                  ? _browseActions(view, icons: false)
                  : [_selectAll(view)],
            )
          : AppBar(
              leading: selection == null
                  ? null
                  : IconButton(
                      tooltip: tr('退出编辑'),
                      onPressed: _finishEditing,
                      icon: const Icon(Icons.close_rounded),
                    ),
              title: FadeSwitcher(
                duration: Motion.short,
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  key: ValueKey(selection == null),
                  selection == null
                      ? tr('最近观看')
                      : tr('已选择 {0} 部', [selection.length]),
                ),
              ),
              actions: [
                FadeSwitcher(
                  duration: Motion.short,
                  alignment: AlignmentDirectional.centerEnd,
                  child: Row(
                    key: ValueKey(selection == null),
                    mainAxisSize: MainAxisSize.min,
                    children: selection == null
                        ? _browseActions(view, icons: false)
                        : [_selectAll(view)],
                  ),
                ),
                const SizedBox(width: 8),
              ],
            ),
      body: SafeArea(
        top: root,
        bottom: false,
        // 底栏 tab 根页顶栏行锁定位置（与首页顶栏同高同边距），
        // 不随内容滚动移位/消失；搜索/胶囊等次级行仍随内容
        // 滚动。非根页已有 appBar 固定，不再叠顶栏行。
        child: Column(
          children: [
            if (root)
              if (_v3 && selection == null)
                _v3Header(view)
              else
                FadeSwitcher(
                  child: selection == null
                      ? PageHeader(
                          key: const ValueKey(false),
                          title: tr('最近观看'),
                          actions: _browseActions(view, icons: false),
                        )
                      : PageHeader(
                          key: const ValueKey(true),
                          title: tr('已选择 {0} 部', [selection.length]),
                          actions: [
                            _selectAll(view),
                            _textButton(tr('完成'), _finishEditing),
                          ],
                        ),
                ),
            Expanded(
              child: _content(
                context,
                view,
                inset: 16,
                header: [
                  if (_v3 && root && selection == null) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                      child: _search(height: 40),
                    ),
                    _chips(view),
                    if (view.shown.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 2),
                        child: _continueBanner(context, view.shown.first),
                      ),
                  ] else ...[
                    Padding(
                      padding: EdgeInsets.fromLTRB(16, root ? 0 : 4, 16, 8),
                      child: _search(),
                    ),
                    if (_v3 && selection == null && view.shown.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
                        child: _continueBanner(context, view.shown.first),
                      ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
      // 与追剧批量栏一致走 ShellActionBar，底栏让位后按钮
      // 完整落在系统安全区上方（见 ShellActionBar 说明）。
      bottomNavigationBar: selection == null
          ? null
          : ShellActionBar(
              child: SizedBox(
                key: const ValueKey('history-batch-bar'),
                height: 48,
                child: _deleteButton(view),
              ),
            ),
    );
  }

  // 显式分区：头行（搜索/编辑/清空或编辑动作）→ 时段
  // 网格逐行；海报左右内层 _gridKey 显式逐格/跨组先接，
  // 上下与头行走分区表，左边缘交壳层回侧栏。
  KeyEventResult _sectionKey(BuildContext context, KeyEvent event) {
    return tvSectionPageKey(
      context,
      event,
      leftEdgeIgnored: true,
      columnMemory: _columnMemory,
      // 编辑态已勾选海报的 selected 不劫持上下落点，恒记列。
      selectedPriority: false,
    );
  }

  Widget _wide(BuildContext context, _View view) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (node, event) =>
        AppScope.formFactorOf(context) == FormFactor.pad
        ? _sectionKey(context, event)
        : KeyEventResult.ignored,
    child: _wideBody(context, view),
  );

  Widget _wideBody(BuildContext context, _View view) {
    // 头部控件在 LayoutBuilder 外构建，缩放只重排搜索框宽度（上游 09683df）；
    // 编辑态不带「完成」按钮（左上角关闭图标即退出，与我方原版一致）。
    final leading = ToggleIconSwitcher(
      child: view.selection == null
          ? widget.root
                ? const SizedBox(key: ValueKey(false), width: 8)
                : const BackButton(key: ValueKey(false))
          : IconButton(
              key: const ValueKey(true),
              tooltip: tr('退出编辑'),
              onPressed: _finishEditing,
              icon: const Icon(Icons.close_rounded),
            ),
    );
    final title = _title(view, 28);
    // pad 空态首焦落点：搜索框挂 _searchField（此前宽屏
    // 搜索框无节点，空态 fallback 落不到、焦点悬空）。
    final search = _search(focusNode: _searchField);
    final actions = view.selection == null
        ? _browseActions(view)
        : _editActions(view, done: false);
    return Scaffold(
      backgroundColor: _v3 ? V3.bgPrimary : null,
      body: SafeArea(
        bottom: false,
        child: _content(
          context,
          view,
          inset: 24,
          header: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 24, 8),
              child: SizedBox(
                height: 48,
                child: LayoutBuilder(
                  builder: (context, constraints) => Row(
                    spacing: 8,
                    children: [
                      leading,
                      Expanded(child: title),
                      FadeSwitcher(
                        child: Row(
                          key: ValueKey(view.selection != null),
                          mainAxisSize: MainAxisSize.min,
                          spacing: 8,
                          children: [
                            if (view.selection == null)
                              SizedBox(
                                width: (constraints.maxWidth + 36 - 400).clamp(
                                  160.0,
                                  280.0,
                                ),
                                child: search,
                              ),
                            ...actions,
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  double get _tvInset => AppScope.pcTvLayoutOf(context)
      ? V3.pageInset(FormFactor.television)
      : televisionInset;

  Widget _television(BuildContext context, _View view) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, event) => _sectionKey(context, event),
    child: Scaffold(
      backgroundColor: _v3 ? V3.bgPrimary : null,
      body: SafeArea(
        child: _content(
          context,
          view,
          inset: _tvInset,
          top: 27,
          header: [
            Padding(
              padding: EdgeInsets.fromLTRB(_tvInset, 0, _tvInset, 8),
              child: SizedBox(
                height: 48,
                child: Row(
                  spacing: 12,
                  children: [
                    Expanded(child: _title(view, 24)),
                    _trailing(
                      view,
                      SizedBox(
                        width: 260,
                        child: _search(
                          focusNode: view.shown.isEmpty
                              ? _firstPoster
                              : _searchField,
                        ),
                      ),
                      spacing: 12,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _content(
    BuildContext context,
    _View view, {
    required double inset,
    double top = 0,
    required List<Widget> header,
  }) {
    final now = DateTime.now();
    final periods = <WatchPeriod, List<WatchEntry>>{};
    for (final entry in view.shown) {
      periods
          .putIfAbsent(WatchPeriod.of(entry.updatedAt, now), () => [])
          .add(entry);
    }
    final first = view.shown.firstOrNull;
    final periodGroups = periods.entries.toList();
    // TV 栅格密度跟进追剧口径（301）：卡宽 ~150 按内容宽
    // 算列，不再固定 5 列大卡留白。手机/平板/PC 不动。
    final SliverGridDelegate delegate;
    if (AppScope.tvLayoutOf(context)) {
      final width =
          MediaQuery.sizeOf(context).width -
          inset * 2 -
          (AppScope.pcTvLayoutOf(context) ? 72 : 0);
      final columns = AppScope.pcTvLayoutOf(context)
          ? pcTvGridColumns(width)
          : ((width + V3.cardGapTv) / 168).round().clamp(5, 16);
      _gridColumns.value = columns;
      final tileWidth = (width - V3.cardGapTv * (columns - 1)) / columns;
      delegate = SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        crossAxisSpacing: V3.cardGapTv,
        mainAxisSpacing: 24,
        mainAxisExtent: ProgressPoster.extentFor(context, tileWidth),
      );
    } else {
      delegate = AdaptivePosterGridDelegate.progress(
        context,
        columnsRef: _gridColumns,
      );
    }
    return CustomScrollView(
      controller: _scrollController,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.only(top: top),
          sliver: SliverList.list(children: header),
        ),
        if (view.shown.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: _v3 && AppScope.formFactorOf(context) == FormFactor.phone
                ? _v3Empty(view)
                : FadeSwitcher(
                    scale: true,
                    child: StatusView(
                      key: ValueKey(view.history.isEmpty),
                      title: view.history.isEmpty
                          ? tr('还没有观看记录')
                          : tr('没有匹配的记录'),
                      message: view.history.isEmpty
                          ? missingSourceHint(
                              widget.store.missingSourceRecords().history,
                              tr('条观看记录'),
                            )
                          : null,
                      icon: view.history.isEmpty
                          ? Icons.history_rounded
                          : Icons.search_off_rounded,
                    ),
                  ),
          )
        else ...[
          for (final (periodIndex, MapEntry(key: period, value: entries))
              in periodGroups.indexed) ...[
            // 手机 V3 参考图无时段分组标题，记录卡直接排列。
            if (!(_v3 && AppScope.formFactorOf(context) == FormFactor.phone))
              SliverPadding(
                padding: EdgeInsets.fromLTRB(inset, 12, inset, 10),
                sliver: SliverToBoxAdapter(
                  child: Semantics(
                    header: true,
                    child: Text(
                      period.label,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ),
            if (_v3 && AppScope.formFactorOf(context) == FormFactor.phone)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(inset, 10, inset, 0),
                sliver: SliverList.separated(
                  itemCount: entries.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 11),
                  itemBuilder: (context, index) {
                    final entry = entries[index];
                    return Focus(
                      key: ValueKey(entry.drama.id),
                      canRequestFocus: false,
                      skipTraversal: true,
                      child: EnterOnce(
                        id: entry.drama.id,
                        played: _entered,
                        index: index,
                        child: _recordCard(
                          context,
                          entry,
                          view.selection,
                          focusNode: entry == first ? _firstPoster : null,
                        ),
                      ),
                    );
                  },
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: inset),
                sliver: SliverGrid.builder(
                  gridDelegate: delegate,
                  itemCount: entries.length,
                  itemBuilder: (context, index) {
                    final entry = entries[index];
                    return Focus(
                      key: ValueKey(entry.drama.id),
                      canRequestFocus: false,
                      skipTraversal: true,
                      onKeyEvent: (_, event) => _gridKey(
                        entries,
                        index,
                        periodIndex,
                        periodGroups,
                        first,
                        event,
                      ),
                      child: EnterOnce(
                        id: entry.drama.id,
                        played: _entered,
                        index: index,
                        child: _poster(
                          context,
                          entry,
                          view.selection,
                          focusNode: _nodeFor(entry, first),
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
          SliverPadding(
            padding: EdgeInsets.only(
              bottom: AppScope.tvLayoutOf(context)
                  ? 27
                  : AppScope.formFactorOf(context) == FormFactor.phone &&
                        _v3 &&
                        widget.root
                  ? 110 + ShellTabBar.bottomInsetOf(context)
                  : 32,
            ),
          ),
        ],
      ],
    );
  }

  /// 继续观看横幅（参考图）：玻璃圆角条，右端「第N集 2:13」。
  Widget _continueBanner(BuildContext context, WatchEntry entry) => Material(
    color: V3.glassCard,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(20),
      side: const BorderSide(color: V3.glassCardBorder),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: () => openPage<void>(
        context,
        (_) =>
            DetailPage(store: widget.store, drama: entry.drama, autoplay: true),
      ),
      splashColor: Colors.transparent,
      child: SizedBox(
        height: 50,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              const Icon(
                Icons.play_arrow_rounded,
                size: 21,
                color: Colors.white,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  '${tr('继续观看')} · ${entry.drama.title}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Text(
                '${tr('第 {0} 集', [entry.episode])} ${_clock(entry.position)}',
                style: const TextStyle(fontSize: 12, color: V3.textTertiary),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  /// 历史记录卡（手机 V3，参考图）：玻璃卡 + 海报（共N集角标）+
  /// 看到第N集/共M集 + 集内进度条 + 还剩/看过时间 + 播放/更多。
  Widget _recordCard(
    BuildContext context,
    WatchEntry entry,
    Set<String>? selection, {
    FocusNode? focusNode,
  }) {
    final drama = entry.drama;
    final total = drama.displayEpisodes;
    // 参考图进度为本集内进度（第 2/119 集但条约八成），非集数比。
    final progress = entry.duration > 0
        ? entry.position / entry.duration
        : total > 0
        ? entry.episode / total
        : 0.0;
    final caption = total > 0 && entry.episode >= total && entry.finished
        ? tr('已看完')
        : total > 0
        ? tr('看到第 {0} 集 / {1}', [entry.episode, drama.episodeLabel])
        : tr('看到第 {0} 集', [entry.episode]);
    final selected = selection?.contains(drama.id);
    return FocusRing(
      radius: 22,
      child: Material(
        color: V3.glassCard,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: const BorderSide(color: V3.glassCardBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          focusNode: focusNode,
          onTap: selection == null
              ? () => openPage<void>(
                  context,
                  (_) => DetailPage(store: widget.store, drama: drama),
                )
              : () => _toggle(drama.id),
          onLongPress: selection == null
              ? () => setState(() => _selection = {drama.id})
              : null,
          splashColor: Colors.transparent,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                SizedBox(
                  width: 64,
                  height: 90,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      DramaCover(drama: drama, radius: 16, details: false),
                      if (total > 0)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: Container(
                            padding: const EdgeInsets.fromLTRB(6, 10, 6, 4),
                            decoration: const BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [Colors.transparent, Color(0xB3000000)],
                              ),
                              borderRadius: BorderRadius.vertical(
                                bottom: Radius.circular(16),
                              ),
                            ),
                            child: Text(
                              drama.episodeLabel,
                              maxLines: 1,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        drama.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        caption,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: V3.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 10),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: progress.clamp(0.0, 1.0),
                          minHeight: 3,
                          color: Colors.white,
                          backgroundColor: Colors.white.withValues(alpha: 0.18),
                          stopIndicatorColor: Colors.transparent,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '${_remaining(entry)} · ${_watchedAt(entry.updatedAt)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: V3.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                if (selected != null)
                  Icon(
                    selected
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 24,
                    color: selected ? Colors.white : V3.textTertiary,
                  )
                else ...[
                  IconButton(
                    tooltip: tr('继续观看'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => openPage<void>(
                      context,
                      (_) => DetailPage(
                        store: widget.store,
                        drama: drama,
                        autoplay: true,
                      ),
                    ),
                    icon: const Icon(
                      Icons.play_circle_outline_rounded,
                      size: 28,
                      color: V3.textSecondary,
                    ),
                  ),
                  IconButton(
                    tooltip: tr('编辑'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() => _selection = {drama.id}),
                    icon: const Icon(
                      Icons.more_horiz_rounded,
                      size: 22,
                      color: V3.textTertiary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _poster(
    BuildContext context,
    WatchEntry entry,
    Set<String>? selection, {
    FocusNode? focusNode,
  }) {
    final drama = entry.drama;
    final total = drama.displayEpisodes;
    final finished = total > 0 && entry.episode >= total && entry.finished;
    return ProgressPoster(
      drama: drama,
      focusNode: focusNode,
      progress: total > 0 ? entry.episode / total : 0,
      caption: finished ? tr('已看完') : tr('看到第 {0} 集', [entry.episode]),
      longCaption: !finished && total > 0
          ? tr('看到第 {0} 集 / {1}', [entry.episode, drama.episodeLabel])
          : null,
      tag: SourceSite.byId(drama.source).name,
      selected: selection?.contains(drama.id),
      onTap: selection == null
          ? () => openPage<void>(
              context,
              (_) => DetailPage(store: widget.store, drama: drama),
            )
          : () => _toggle(drama.id),
      onMore: selection == null
          ? () => setState(() => _selection = {drama.id})
          : null,
      contextActions: selection == null
          ? dramaContextActions(
              context,
              widget.store,
              drama,
              onDetail: () => openPage<void>(
                context,
                (_) => DetailPage(store: widget.store, drama: drama),
              ),
              onPlay: () => openPage<void>(
                context,
                (_) => DetailPage(
                  store: widget.store,
                  drama: drama,
                  autoplay: true,
                ),
              ),
            )
          : const [],
    );
  }
}
