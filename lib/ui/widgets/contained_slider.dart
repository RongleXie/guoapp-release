import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_scope.dart';
import 'focus_ring.dart';

/// Slider 原生把上下键也当调值，遥控焦点会被滑杆困住
/// （如设置播放页倍速滑杆下不去默认画质）。遥控形态上下键
/// 改走焦点移动，左右键仍调值，左端再左退出滑杆（回左栏/
/// 相邻控件），右端再右停住。两道防线：①遥控形态给滑杆
/// directional 导航模式，Slider 原生快捷键只剩左右，上下
/// 键即使本层没接住也只会冒泡给页面段表移焦、绝不调值
/// （豆包二轮：虚化/倍速滑杆没设 directional，上键把值
/// 改小）；②HardwareKeyboard 层接上下移焦兜底与左端
/// 退出（该层在焦点分发之后跑，段表已移焦时本层让位，
/// 见 _sliderFocused），只在滑杆有焦点时生效。
///
/// 逃逸口径与 remotePageKey 一致（283 自审 P0 同类）：此前
/// 走 focusInDirection 全局遍历，候选只认屏内 4px，下一项
/// 隔着卡片间距/小节标题刚出屏就被过滤、失败还吞键，滑杆
/// 在设置详情/弹幕面板里照样卡死，绕开了详情页已修的
/// 「240 放宽 + 先滚再找」。这里在同一 FocusScope 子树内
/// （设置详情 scope 只含详情、弹窗/底单只含弹层，不串侧栏/
/// 分组列）按最近邻找，找不到先滚最近的竖向滚动祖先大半
/// 屏、下一帧再找；滚不动才是真边缘。
class SliderFocusEscape extends StatefulWidget {
  const SliderFocusEscape({super.key, required this.child});
  final Widget child;

  @override
  State<SliderFocusEscape> createState() => _SliderFocusEscapeState();
}

class _SliderFocusEscapeState extends State<SliderFocusEscape> {
  var _focused = false;
  var _remote = false;

  /// 先滚再找的代际：连按时旧重试作废，不抢回旧落点
  /// （与 focus_ring 里 remotePageKey 的重试同一口径）。
  static var _scrollRetryGeneration = 0;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  /// 滑杆当前是否真持焦：以 primaryFocus 是否在本子树内
  /// 为准，不信 onFocusChange 缓存标记。HardwareKeyboard
  /// 后注册的 handler 在焦点分发之后才跑（ServicesBinding
  /// 的分发 handler 最先注册）：页面段表已把焦点移出滑杆
  /// 时标记还没更新，信标记会再移一格（上下键跳两行）；
  /// 反之标记脱节为假时上下键漏给 Slider 原生调值。
  /// primary 是真实节点且在本子树外即未持焦；primary
  /// 悬空（scope）时才用标记兜底。
  bool get _sliderFocused {
    if (!mounted) return false;
    final primary = FocusManager.instance.primaryFocus;
    final primaryContext = primary?.context;
    if (primary == null ||
        primary is FocusScopeNode ||
        primaryContext == null) {
      return _focused;
    }
    var inside = false;
    primaryContext.visitAncestorElements((element) {
      if (element == context) {
        inside = true;
        return false;
      }
      return true;
    });
    return inside;
  }

  /// 子树里的 Slider 本体（读当前值/上下限判左端）。
  Slider? get _slider {
    Slider? found;
    void walk(Element element) {
      if (found != null) return;
      final widget = element.widget;
      if (widget is Slider) {
        found = widget;
        return;
      }
      element.visitChildElements(walk);
    }

    if (mounted) (context as Element).visitChildElements(walk);
    return found;
  }

  bool _onKey(KeyEvent event) {
    if (event is KeyUpEvent || !_sliderFocused) return false;
    // HardwareKeyboard handler 与焦点分发都会收到同一键
    // （返回 true 不拦焦点分发）：遥控形态先让焦点分发走
    // （directional 滑杆上下不调值，页面段表/默认遍历移
    // 焦一格），延后一帧确认焦点还停在滑杆（段表边缘/
    // 下一项屏外没移成）才兜底移焦/左端退出。同步移焦
    // 会与段表各移一格跳两行，左端同步退出到分组列还会
    // 让同一左键在分组列再触发退页。
    if (_remote) {
      final slider = _slider;
      if (slider == null) return false;
      switch (event.logicalKey) {
        case LogicalKeyboardKey.arrowUp:
          _defer(() => _escapeVertical(TraversalDirection.up));
          return true;
        case LogicalKeyboardKey.arrowDown:
          _defer(() => _escapeVertical(TraversalDirection.down));
          return true;
        case LogicalKeyboardKey.arrowLeft:
          if (slider.value > slider.min) return false;
          _defer(() {
            if (mounted && pageRouteCovered(context)) return;
            final current =
                intendedFocusNode() ?? FocusManager.instance.primaryFocus;
            if (current == null || current is FocusScopeNode) return;
            _exitLeft(current);
          });
          return true;
        case LogicalKeyboardKey.arrowRight:
          // 右端再右停住，不跳到无关控件；未到端调值。
          return slider.value >= slider.max;
        default:
          return false;
      }
    }
    // 非遥控（手机/PC 键盘）保持原行为：上下移焦优先，
    // 边缘无候选才放行 Slider 原生调值。
    final direction = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => TraversalDirection.up,
      LogicalKeyboardKey.arrowDown => TraversalDirection.down,
      _ => null,
    };
    if (direction == null) return false;
    return _escapeVertical(direction);
  }

  /// 延后一帧兜底：焦点分发已把焦点移出滑杆就不抢；
  /// 还停在滑杆才执行 [action]（移焦/左端退出）。
  void _defer(VoidCallback action) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_sliderFocused) return;
      action();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 上下逃逸：同 scope 最近邻，找不到先滚再找；返回是否
  /// 已受理（遥控真边缘吞键停住，非遥控放行调值）。
  bool _escapeVertical(TraversalDirection direction) {
    // 本页已被弹层盖住时不逃逸、更不滚底层页；遥控形态
    // 吞键防 Slider 原生调值，弹层内按键照常走弹层焦点。
    if (mounted && pageRouteCovered(context)) return _remote;
    // 连按时 primaryFocus 还停在上一格，认落焦意图目标，
    // 与 remotePageKey 一致，避免每下都从滑杆重算。
    final current = intendedFocusNode() ?? FocusManager.instance.primaryFocus;
    if (current == null || current is FocusScopeNode) return _remote;
    // 候选收窄到滑杆所在 FocusScope 子树：设置详情滑杆
    // 不串左侧分组列/壳层侧栏，弹层滑杆不出弹层；整页
    // scope（播放/音乐页）则全页可达。无 scope 时不限。
    final scope = current.nearestScope;
    bool inside(FocusNode node) {
      if (scope == null) return true;
      FocusNode? ancestor = node;
      while (ancestor != null) {
        if (ancestor == scope) return true;
        ancestor = ancestor.parent;
      }
      return false;
    }

    final moved = focusNearestInDirection(
      current,
      direction,
      focusSync,
      accept: inside,
      // 与 remotePageKey 同口径：下一项刚出屏（卡片间距/
      // 小节标题）仍是正确落点，落焦后 focusSync 滚入。
      viewportMargin: 240,
    );
    if (moved) return true;
    if (_scrollAndRetry(current, direction, inside)) return true;
    // 真边缘（该方向无候选且滚不动）：遥控停住，焦点留
    // 在滑杆上可见；手机/PC 键盘放行原生调值。
    return _remote;
  }

  /// 左端退出：先在滑杆所在 scope 内找左邻（倍速 − 钮、
  /// 弹层内控件）；scope 内没有（设置详情 scope 不含分组
  /// 列）再跨 scope 在当前路由内找几何左邻（分组列当前
  /// 组），被盖住路由的节点不进候选，不串回下层页。
  void _exitLeft(FocusNode current) {
    final scope = current.nearestScope;
    bool inside(FocusNode node) {
      if (scope == null) return true;
      FocusNode? ancestor = node;
      while (ancestor != null) {
        if (ancestor == scope) return true;
        ancestor = ancestor.parent;
      }
      return false;
    }

    if (focusNearestInDirection(
      current,
      TraversalDirection.left,
      focusSync,
      accept: inside,
      viewportMargin: 240,
    )) {
      return;
    }
    final currentContext = current.context;
    final currentBox = currentContext?.findRenderObject();
    if (currentContext == null ||
        currentBox is! RenderBox ||
        !currentBox.attached ||
        !currentBox.hasSize) {
      return;
    }
    final from = currentBox.localToGlobal(Offset.zero) & currentBox.size;
    FocusNode? best;
    var bestScore = double.infinity;
    FocusNode? bestSelected;
    var bestSelectedScore = double.infinity;
    for (final node in FocusManager.instance.rootScope.descendants) {
      if (node == current ||
          node is FocusScopeNode ||
          !node.canRequestFocus ||
          node.skipTraversal) {
        continue;
      }
      final nodeContext = node.context;
      if (nodeContext == null || !nodeContext.mounted) continue;
      final route = ModalRoute.of(nodeContext);
      if (route != null && !route.isCurrent) continue;
      var hidden = false;
      var selected = false;
      nodeContext.visitAncestorElements((element) {
        final widget = element.widget;
        if ((widget is ExcludeFocus && widget.excluding) ||
            (widget is Offstage && widget.offstage) ||
            (widget is Visibility && !widget.visible)) {
          hidden = true;
          return false;
        }
        if (widget is Semantics && widget.properties.selected == true) {
          selected = true;
        }
        return true;
      });
      if (hidden) continue;
      final box = nodeContext.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      if (box.size.isEmpty) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (rect.right > from.left + 1) continue;
      final score =
          (from.left - rect.right) +
          (rect.center.dy - from.center.dy).abs() * 2;
      // 左栏当前选中项优先（设置当前分组/模块当前组）：
      // 几何同行左邻可能是别的分组，落上去会触发切组，
      // 不是用户要的「回左栏」。
      if (selected) {
        if (score < bestSelectedScore) {
          bestSelectedScore = score;
          bestSelected = node;
        }
        continue;
      }
      // 其余只认纵向与滑杆行重叠的候选（同行左栏），
      // 不斜跳到上下行的控件。
      final overlap =
          math.min(rect.bottom, from.bottom) - math.max(rect.top, from.top);
      if (overlap <= 0) continue;
      if (score < bestScore) {
        bestScore = score;
        best = node;
      }
    }
    final target = bestSelected ?? best;
    if (target != null) focusSync(target);
  }

  /// 方向键无候选时先滚再找：滚滑杆最近的滚动祖先大半屏，
  /// 下一帧用同一节点重试最近邻（新候选已构建/进视口）。
  /// 返回 false 表示无可滚/已到边缘，调用方按真边缘处理。
  bool _scrollAndRetry(
    FocusNode current,
    TraversalDirection direction,
    bool Function(FocusNode node) accept,
  ) {
    final context = current.context;
    if (context == null || !context.mounted) return false;
    final scrollable = Scrollable.maybeOf(context);
    if (scrollable == null) return false;
    final position = scrollable.position;
    if (!position.hasContentDimensions || !position.hasViewportDimension) {
      return false;
    }
    // 只滚竖向祖先：横滑带里的滑杆上下键不该把整行横滚。
    if (scrollable.axisDirection != AxisDirection.down &&
        scrollable.axisDirection != AxisDirection.up) {
      return false;
    }
    final step = position.viewportDimension * 0.75;
    final target = direction == TraversalDirection.down
        ? math.min(position.pixels + step, position.maxScrollExtent)
        : math.max(position.pixels - step, position.minScrollExtent);
    if ((target - position.pixels).abs() < 1) return false;
    final generation = ++_scrollRetryGeneration;
    position.jumpTo(target);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (generation != _scrollRetryGeneration) return;
      if (!focusNodeAttached(current)) return;
      // 焦点已被用户/新链移走就不抢。
      final primary = FocusManager.instance.primaryFocus;
      if (intendedFocusNode() != current &&
          primary != current &&
          primary != null &&
          primary is! FocusScopeNode) {
        return;
      }
      focusNearestInDirection(
        current,
        direction,
        focusSync,
        accept: accept,
        viewportMargin: 240,
      );
    });
    // 静止画面无新帧时 postFrame 永远不跑：强制调度一帧。
    WidgetsBinding.instance.ensureVisualUpdate();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    // TV 与平板遥控形态同一套规则（与设置页 _remote 一致）；
    // 手机/PC 键盘边界上下仍调值。
    _remote =
        AppScope.televisionOf(context) ||
        AppScope.formFactorOf(context) == FormFactor.pad;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) => _focused = focused,
      // 遥控形态 directional：Slider 原生只认左右调值，上下
      // 键冒泡移焦（本层拦截只是第一道，漏接也不调值）。
      // 常驻 MediaQuery 包装只切 mode，形态切换不重挂滑杆。
      child: MediaQuery(
        data: MediaQuery.of(context).copyWith(
          navigationMode: _remote
              ? NavigationMode.directional
              : NavigationMode.traditional,
        ),
        child: widget.child,
      ),
    );
  }
}

class ContainedSlider extends StatelessWidget {
  const ContainedSlider({super.key, required this.slider, this.enabled});

  final Slider slider;

  /// 语义可用态覆盖：保焦滑杆 onChanged 非空拦动作时传
  /// false，读屏不报可操作；不传按 onChanged 是否为空。
  final bool? enabled;

  double _step(TargetPlatform platform) {
    final divisions = slider.divisions;
    if (divisions != null) return 1 / divisions;
    return switch (platform) {
      TargetPlatform.iOS || TargetPlatform.macOS => .1,
      _ => .05,
    };
  }

  double _fraction(double value) => slider.max > slider.min
      ? ((value - slider.min) / (slider.max - slider.min)).clamp(0.0, 1.0)
      : 0;

  double _lerp(double fraction) =>
      slider.min + (slider.max - slider.min) * fraction.clamp(0.0, 1.0);

  String _describe(double fraction) {
    final format = slider.semanticFormatterCallback;
    return format == null
        ? '${(fraction.clamp(0.0, 1.0) * 100).round()}%'
        : format(_lerp(fraction));
  }

  void _adjust(double fraction) {
    final target = _lerp(fraction);
    slider.onChangeStart?.call(slider.value);
    slider.onChanged?.call(target);
    slider.onChangeEnd?.call(target);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = this.enabled ?? slider.onChanged != null;
    final current = _fraction(slider.value);
    final step = _step(Theme.of(context).platform);
    return Semantics(
      container: true,
      slider: true,
      enabled: enabled,
      label: slider.label,
      value: _describe(current),
      increasedValue: _describe(current + step),
      decreasedValue: _describe(current - step),
      onIncrease: enabled ? () => _adjust(current + step) : null,
      onDecrease: enabled ? () => _adjust(current - step) : null,
      child: ExcludeSemantics(
        child: SliderFocusEscape(
          child: Overlay.wrap(
            clipBehavior: Clip.none,
            alwaysSizeToContent: true,
            child: slider,
          ),
        ),
      ),
    );
  }
}
