import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/services/api_key_rotator.dart';

void main() {
  group('ApiKeyRotator', () {
    test('accepts bare tokens, a key header and placeholders', () {
      final r = ApiKeyRotator()
        ..loadFromString('key\nREPLACE_ME_1\naaa\nbbb\n');
      expect(r.keyCount, 2);
    });

    test('accepts the sheet export format: label,token rows', () {
      final r = ApiKeyRotator()
        ..loadFromString('Key_1,aaa\r\nKey_2,"bbb"\r\nKey_3,ccc\r\n');
      expect(r.keyCount, 3);
      // The label must never be sent as part of the bearer token.
      expect([r.nextKey(), r.nextKey(), r.nextKey()], ['aaa', 'bbb', 'ccc']);
    });

    test('dedupes and round-robins evenly', () {
      final r = ApiKeyRotator()..loadFromString('Key_1,a\nKey_2,b\nKey_3,a\n');
      expect(r.keyCount, 2);
      final seq = [for (var i = 0; i < 6; i++) r.nextKey()];
      expect(seq, ['a', 'b', 'a', 'b', 'a', 'b']);
    });

    test('rate-limited keys are skipped, revoked keys leave rotation', () {
      final r = ApiKeyRotator()..loadFromString('Key_1,a\nKey_2,b\nKey_3,c\n');
      r.reportRateLimited('a');
      r.reportRevoked('b');
      expect(r.liveKeyCount, 2);
      expect(r.nextKey(), 'c');
      expect(r.nextKey(), 'c'); // a is cooling, b is gone
    });
  });
}
