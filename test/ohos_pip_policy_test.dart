import 'package:duanju_app/picture_in_picture.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('HarmonyOS system PiP does not render a second Flutter video layer', () {
    final pip = PictureInPicture.instance;

    expect(
      pip.shouldRenderFlutterPipOverlay(shown: true, harmonyOS: true),
      isFalse,
    );
    expect(
      pip.shouldRenderFlutterPipOverlay(shown: true, harmonyOS: false),
      isTrue,
    );
  });
}
