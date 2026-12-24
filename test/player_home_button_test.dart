import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/player/player_home_button.dart';

void main() {
  test('Android and HarmonyOS phones show the home button', () {
    expect(
      playerHomeButtonAvailable(
        platform: TargetPlatform.android,
        harmonyOS: false,
        formFactor: FormFactor.phone,
      ),
      isTrue,
    );
    expect(
      playerHomeButtonAvailable(
        platform: TargetPlatform.linux,
        harmonyOS: true,
        formFactor: FormFactor.phone,
      ),
      isTrue,
    );
  });

  test('tablets, TVs and desktop windows keep the button hidden', () {
    for (final form in [
      FormFactor.pad,
      FormFactor.television,
      FormFactor.window,
    ]) {
      expect(
        playerHomeButtonAvailable(
          platform: TargetPlatform.android,
          harmonyOS: true,
          formFactor: form,
        ),
        isFalse,
      );
    }
    expect(
      playerHomeButtonAvailable(
        platform: TargetPlatform.windows,
        harmonyOS: false,
        formFactor: FormFactor.phone,
      ),
      isFalse,
    );
  });
}
