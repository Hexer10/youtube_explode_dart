import 'package:test/test.dart';
import 'package:youtube_explode_dart/src/extensions/helpers_extension.dart';

void main() {
  group('StringUtility2.toDateTime', () {
    test('parses long relative dates', () {
      final dt = '3 years ago'.toDateTime();
      expect(dt, isNotNull);
      expect(DateTime.now().difference(dt!).inDays, closeTo(3 * 365, 1));
    });

    test('parses Streamed long relative dates', () {
      final dt = 'Streamed 3 years ago'.toDateTime();
      expect(dt, isNotNull);
      expect(DateTime.now().difference(dt!).inDays, closeTo(3 * 365, 1));
    });

    test('parses abbreviated relative dates', () {
      final dt = '3y ago'.toDateTime();
      expect(dt, isNotNull);
      expect(DateTime.now().difference(dt!).inDays, closeTo(3 * 365, 1));
    });

    test('parses Streamed abbreviated relative dates', () {
      final dt = 'Streamed 3y ago'.toDateTime();
      expect(dt, isNotNull);
      expect(DateTime.now().difference(dt!).inDays, closeTo(3 * 365, 1));
    });

    test('returns null for malformed relative dates', () {
      expect('Streamed nope ago'.toDateTime(), isNull);
      expect('recently'.toDateTime(), isNull);
    });
  });
}
