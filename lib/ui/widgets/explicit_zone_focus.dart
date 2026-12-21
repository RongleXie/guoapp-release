import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'focus_ring.dart';

/// 显式焦点分区工具（搜索/排行榜/新剧日历共用，自写段表）：
/// 页面把每个可聚焦控件登记到确定的分区/行/列，方向键只按
/// 段表走——区内逐格、边缘走段表写明的出口、查不到停住，
/// 不再几何最近邻跨区乱跳（糖葫芦 Haw 机制口径，不搬代码）。
/// 手机/PC 不接段表，行为不变。

/// 方向键 → 遍历方向；非方向键返回 null。
TraversalDirection? arrowDirectionOf(KeyEvent event) =>
    switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => TraversalDirection.up,
      LogicalKeyboardKey.arrowDown => TraversalDirection.down,
      LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
      LogicalKeyboardKey.arrowRight => TraversalDirection.right,
      _ => null,
    };

/// 焦点节点池：按稳定键（分区+条目稳定 id）复用节点，懒列表屏外行
/// 的节点也预先存在，段表才能对未构建目标先滚再落焦。
/// 页面 dispose 时整池释放。
class FocusNodePool {
  final _nodes = <String, FocusNode>{};

  FocusNode node(String key) =>
      _nodes.putIfAbsent(key, () => FocusNode(debugLabel: key));

  FocusNode? existing(String key) => _nodes[key];

  /// 节点当前登记键（段表反查当前焦点位置用）。
  String? keyOf(FocusNode? node) {
    if (node == null) return null;
    for (final entry in _nodes.entries) {
      if (identical(entry.value, node)) return entry.key;
    }
    return null;
  }

  /// 释放匹配键的节点（换批/换搜索轮次清理稳定键节点，
  /// 池不随轮次累积）。正聚焦节点先 unfocus、下一帧
  /// dispose，不在还焦前抽掉。
  void pruneWhere(bool Function(String key) test) {
    final stale = [
      for (final key in _nodes.keys)
        if (test(key)) key,
    ];
    for (final key in stale) {
      final node = _nodes.remove(key);
      if (node == null) continue;
      if (node.hasFocus) {
        node.unfocus();
        WidgetsBinding.instance.addPostFrameCallback((_) => node.dispose());
      } else {
        node.dispose();
      }
    }
  }

  void dispose() {
    for (final node in _nodes.values) {
      node.dispose();
    }
    _nodes.clear();
  }
}

/// 按段表落焦：目标已构建先滚入视口再落（revealFocus），
/// 未构建（懒列表屏外）先按 [scrollIntoView] 滚向目标再重试
/// （ensureFocus），落不成回 [fallback]（通常是当前格），
/// 不静默吞键。返回是否已受理。
bool zoneFocus(
  FocusNode? node, {
  VoidCallback? scrollIntoView,
  VoidCallback? fallback,
}) {
  if (node == null) return false;
  if (focusNodeAttached(node)) {
    revealFocus(node, fallback: fallback);
    return true;
  }
  if (scrollIntoView == null) return false;
  ensureFocus(node, scrollIntoView: scrollIntoView, fallback: fallback);
  return true;
}

/// 当前段表位置：连按时认落焦意图（intended），意图不在本页
/// 段表时认真实焦点，不被陈旧意图劫持。
FocusNode? zoneCurrentNode(bool Function(FocusNode node) inTable) {
  final intended = intendedFocusNode();
  if (intended != null && inTable(intended)) return intended;
  final primary = FocusManager.instance.primaryFocus;
  if (primary == null || primary is FocusScopeNode) return null;
  return inTable(primary) ? primary : null;
}

/// 焦点悬空自救（预约/删除/异步换批/弹窗返回后焦点掉回
/// scope、还焦跳页首的根治）：页面曾经持有焦点、当前路由
/// 在最前、且焦点确实悬空时，下一帧落回 [target]（上次
/// 落点优先，段表入口兜底）。用户已自行移走/弹窗盖住时
/// 不抢。返回是否已排自救。
bool rescueZoneFocus(
  BuildContext context, {
  required bool pageHadFocus,
  required FocusNode? Function() target,

  /// 通用 build 自救延后一帧：删除/清空/预约等显式还焦
  /// 先落，通用自救看到真实焦点就让位，不抢回入口。
  bool deferred = false,
}) {
  if (!pageHadFocus || pageRouteCovered(context)) return false;
  final primary = FocusManager.instance.primaryFocus;
  if (primary != null && primary is! FocusScopeNode) return false;
  void schedule(void Function() callback) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (deferred) {
        WidgetsBinding.instance.addPostFrameCallback((_) => callback());
        WidgetsBinding.instance.ensureVisualUpdate();
      } else {
        callback();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  schedule(() {
    if (!context.mounted || pageRouteCovered(context)) return;
    final now = FocusManager.instance.primaryFocus;
    if (now != null && now is! FocusScopeNode) return;
    final node = target();
    if (node != null && focusNodeAttached(node) && node.canRequestFocus) {
      node.requestFocus();
    }
  });
  return true;
}
