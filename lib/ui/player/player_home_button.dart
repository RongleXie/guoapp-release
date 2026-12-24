import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../app_scope.dart';

class PlayerHomeButton extends StatelessWidget {
  const PlayerHomeButton({super.key, this.size = 48});
  final double size;

  static bool available(BuildContext context) => playerHomeButtonAvailable(
    platform: defaultTargetPlatform,
    harmonyOS: AppDevice.isHarmonyOS,
    formFactor: AppScope.formFactorOf(context),
  );

  @override
  Widget build(BuildContext context) => IconButton(
    onPressed: () => Navigator.of(
      context,
      rootNavigator: true,
    ).popUntil((route) => route.isFirst),
    icon: const Icon(Icons.home_rounded),
    color: Colors.white,
    tooltip: tr('返回主页'),
    style: IconButton.styleFrom(
      fixedSize: Size.square(size),
      padding: EdgeInsets.zero,
    ),
  );
}

@visibleForTesting
bool playerHomeButtonAvailable({
  required TargetPlatform platform,
  required bool harmonyOS,
  required FormFactor formFactor,
}) =>
    formFactor == FormFactor.phone &&
    (platform == TargetPlatform.android || harmonyOS);
