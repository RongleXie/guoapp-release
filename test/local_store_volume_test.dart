import 'package:duanju_app/playback_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  group('player volume preference', () {
    for (final (label, value, expected) in <(String, Object?, double)>[
      ('missing', null, 100),
      ('integer zero', 0, 0),
      ('integer middle', 53, 53),
      ('integer maximum', 100, 100),
      ('fraction', 53.333333333, 53.333333333),
      ('double maximum', 100.0, 100),
      ('boosted integer', 150, 150),
      ('boosted fraction', 175.5, 175.5),
      ('boost limit', volumeBoostMax, volumeBoostMax),
      ('below range', -1, 0),
      ('above range', 1000, volumeBoostMax),
      ('string', '53', 100),
      ('boolean', true, 100),
      ('NaN', double.nan, 100),
      ('positive infinity', double.infinity, 100),
      ('negative infinity', double.negativeInfinity, 100),
    ]) {
      test('reads $label safely', () async {
        final store = await openStore({'playerVolume': ?value});

        expect(store.playerVolume, expected);
        expect(store.playerVolume, isA<double>());
      });
    }

    test('reading leaves stored values and listeners unchanged', () async {
      final store = await openStore({'playerVolume': 53});
      var notifications = 0;
      store.addListener(() => notifications++);

      expect(store.playerVolume, 53.0);
      expect(store.playerVolume, 53.0);
      expect(store.preferences.get('playerVolume'), isA<int>());
      expect(store.preferences.get('playerVolume'), 53);
      expect(notifications, 0);
    });

    test('writing keeps the queued double preference across reopen', () async {
      final store = await openStore({'playerVolume': 53});
      await store.setPlayerVolume(140.5);
      final reopened = await restartStore(store);

      expect(reopened.playerVolume, 140.5);
      expect(reopened.preferences.get('playerVolume'), isA<double>());
      expect(reopened.playbackPreferences.volumeBoost, isFalse);
      expect(clampVolume(reopened.playerVolume, boost: false), 100);
      expect(clampVolume(reopened.playerVolume, boost: true), 140.5);
    });
  });
}
