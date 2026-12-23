import 'package:duanju_app/app_device.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(AppDevice.channel, null));

  for (final (method, read) in [
    ('volume', AppDevice.volume),
    ('getBrightness', AppDevice.brightness),
  ]) {
    group(method, () {
      for (final input in <num>[1, 0, 0.75]) {
        test('通道返回 $input 时可作为下一次手势的初值', () async {
          messenger.setMockMethodCallHandler(AppDevice.channel, (call) async {
            return call.method == method ? input : null;
          });
          expect(await read(), input.toDouble());
        });
      }

      test('空值、错误类型和非有限数均返回 null', () async {
        for (final input in [null, '1', true, double.nan, double.infinity]) {
          messenger.setMockMethodCallHandler(
            AppDevice.channel,
            (_) async => input,
          );
          expect(await read(), isNull, reason: '通道返回 $input');
        }
      });

      test('平台读取失败时返回 null', () async {
        messenger.setMockMethodCallHandler(AppDevice.channel, (_) async {
          throw PlatformException(code: 'device');
        });
        expect(await read(), isNull);
      });
    });
  }
}
