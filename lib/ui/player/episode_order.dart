import 'dart:math';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../v3/v3_tokens.dart';

/// 选集正序/倒序的会话内共享状态：详情页、播放面板、TV 面板共用一份，
/// 一处切换、其他已打开的选集列表同步；不落盘，重启回正序。
///
/// TV 选集区间大小：TV 详情页与 TV 播放选集面板（及 TV 下载
/// 选集）共用同一常量（糖葫芦详情/播放面板均为「第 1–50 集」）；
/// 手机/PC 仍用 episodeGroupSize=20，不为对齐改动手机/PC。
const tvEpisodeRangeSize = 50;

/// 分组口径（长剧）：分组仍是绝对集号区间（手机/PC 1-20、21-40、
/// 41-45；TV 传 size=tvEpisodeRangeSize 即 1-50、51-100…），
/// 倒序只是把分组的展示顺序与组内集序同时翻转（41-45 组在前、
/// 组内 45→41），集的绝对下标不变，当前集高亮/定位/点选映射都
/// 以绝对下标为准，不会因倒序播错集。
class EpisodeOrder {
  EpisodeOrder._();

  static final ValueNotifier<bool> reversed = ValueNotifier<bool>(false);

  static void toggle() => reversed.value = !reversed.value;

  @visibleForTesting
  static void reset() => reversed.value = false;
}

/// 第 [group] 组的绝对起始下标（group 为绝对组号，与展示顺序无关）。
int episodeGroupStart(int group, {int size = episodeGroupSize}) =>
    group * size;

/// 第 [group] 组的绝对结束下标（不含）。
int episodeGroupEnd(int count, int group, {int size = episodeGroupSize}) =>
    min(episodeGroupStart(group, size: size) + size, count);

/// 分组在展示顺序中的绝对组号序列：正序 0,1,2…，倒序末组在前。
List<int> episodeGroupsInDisplayOrder(
  int count,
  bool reversed, {
  int size = episodeGroupSize,
}) {
  final groups = [
    for (var group = 0; group < episodeGroupCount(count, size: size); group++)
      group,
  ];
  return reversed ? groups.reversed.toList() : groups;
}

/// 绝对组号 [group] 在展示顺序中的位置（分页/胶囊下标）。
int episodeGroupDisplayPosition(
  int count,
  int group,
  bool reversed, {
  int size = episodeGroupSize,
}) => reversed ? episodeGroupCount(count, size: size) - 1 - group : group;

/// 展示位置 [position] 对应的绝对组号。
int episodeGroupAtDisplayPosition(
  int count,
  int position,
  bool reversed, {
  int size = episodeGroupSize,
}) => reversed ? episodeGroupCount(count, size: size) - 1 - position : position;

/// 组内展示偏移 [offset] 对应的绝对集下标。
int episodeIndexAtOffset(
  int count,
  int group,
  int offset,
  bool reversed, {
  int size = episodeGroupSize,
}) {
  final start = episodeGroupStart(group, size: size);
  if (!reversed) return start + offset;
  return episodeGroupEnd(count, group, size: size) - 1 - offset;
}

/// 绝对集下标 [index] 在其组内的展示偏移（定位当前集用）。
int episodeOffsetOfIndex(
  int count,
  int index,
  bool reversed, {
  int size = episodeGroupSize,
}) {
  final group = index ~/ size;
  return reversed
      ? episodeGroupEnd(count, group, size: size) - 1 - index
      : index - episodeGroupStart(group, size: size);
}

/// 某组按展示顺序排列的绝对集下标。
List<int> episodeIndicesInGroup(
  int count,
  int group,
  bool reversed, {
  int size = episodeGroupSize,
}) => [
  for (
    var offset = 0;
    offset <
        episodeGroupEnd(count, group, size: size) -
            episodeGroupStart(group, size: size);
    offset++
  )
    episodeIndexAtOffset(count, group, offset, reversed, size: size),
];

/// 分组胶囊文案：倒序写成 45-41，与组内展示方向一致。
String episodeGroupLabelOrdered(
  List<Episode> episodes,
  int group,
  bool reversed, {
  int size = episodeGroupSize,
}) {
  if (!reversed) return episodeGroupLabel(episodes, group, size: size);
  final start = episodeGroupStart(group, size: size);
  final end = episodeGroupEnd(episodes.length, group, size: size) - 1;
  return '${episodes[end].number}-${episodes[start].number}';
}

/// 正序/倒序切换胶囊：手机触摸、PC 鼠标、TV 遥控（InkWell 可聚焦确认）
/// 共用。文案显示当前顺序，点按翻转并同步所有选集列表。
class EpisodeOrderToggle extends StatelessWidget {
  const EpisodeOrderToggle({
    super.key,
    this.dark,
    this.focused = false,
    this.focusable = true,
    this.onTap,
  });

  /// 深色表面（播放面板/V3 详情）传 true；为空跟随主题亮度。
  final bool? dark;

  /// TV 自定义焦点模型（面板 zone/详情行）下由外部标焦点。
  final bool focused;

  /// TV 自定义焦点模型下传 false，避免 InkWell 抢走面板焦点；
  /// 遥控确认由外部调用 [EpisodeOrder.toggle]，鼠标点按仍可用。
  final bool focusable;

  /// 自定义点按（如 TV 面板先收焦点再切换）；为空直接切换顺序。
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<bool>(
        valueListenable: EpisodeOrder.reversed,
        builder: (context, reversed, _) {
          final theme = Theme.of(context);
          final isDark = dark ?? theme.brightness == Brightness.dark;
          final colors = theme.colorScheme;
          final label = reversed ? tr('倒序') : tr('正序');
          final radius = BorderRadius.circular(999);
          return Semantics(
            button: true,
            selected: reversed,
            label: tr('选集顺序，当前{0}，点按切换', [label]),
            excludeSemantics: true,
            child: Material(
              key: const ValueKey('episode-order-toggle'),
              color: isDark ? V3.glassCard : colors.surfaceContainerLowest,
              shape: RoundedRectangleBorder(
                borderRadius: radius,
                side: BorderSide(
                  color: focused
                      ? Colors.white
                      : isDark
                      ? V3.glassCardBorder
                      : colors.outlineVariant,
                  width: focused ? 2 : 1,
                ),
              ),
              child: InkWell(
                borderRadius: radius,
                canRequestFocus: focusable,
                onTap: onTap ?? EpisodeOrder.toggle,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 4,
                    children: [
                      Icon(
                        Icons.swap_vert_rounded,
                        size: 16,
                        color: isDark
                            ? V3.textSecondary
                            : colors.onSurfaceVariant,
                      ),
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: isDark
                              ? V3.textPrimary
                              : colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      );
}
