import 'package:flutter_test/flutter_test.dart';
import 'package:keep/backup.dart';

void main() {
  group('backup password standard', () {
    test('rejects short passwords', () {
      // Four emoji are four characters even though they are eight UTF-16 units.
      for (final p in ['', 'a', '1234567', 'seven77', '😀😁😀😁']) {
        expect(() => checkBackupPassword(p), throwsFormatException, reason: p);
      }
    });
    test('rejects a weak core with digits or punctuation appended', () {
      for (final p in [
        'aaaaaaa1',
        'abcdefgh!',
        'Abcdefgh',
        'abcd efgh',
        'password2024',
        'Password12',
        'qwerty12',
        '1qaz2wsx',
        '1q2w3e4r',
      ]) {
        expect(() => checkBackupPassword(p), throwsFormatException, reason: p);
      }
    });
    test('rejects common passwords including case and separator folding', () {
      for (final p in [
        'password',
        'Password1',
        'PASSWORD123',
        'PaSs WoRd!',
        '12345678',
        '1234567890',
        'qwertyuiop',
        'iloveyou',
        'letmein1',
        'trustno1',
        'keepvault',
        'p@ssw0rd',
      ]) {
        expect(() => checkBackupPassword(p), throwsFormatException, reason: p);
      }
    });
    test('rejects a single repeated character', () {
      for (final p in [
        'aaaaaaaa',
        '11111111',
        '!!!!!!!!',
        '💜💜💜💜💜💜💜💜',
      ]) {
        expect(() => checkBackupPassword(p), throwsFormatException, reason: p);
      }
    });
    test('rejects uniform ascending and descending sequences', () {
      for (final p in ['abcdefgh', '12345678', '98765432', 'zyxwvuts']) {
        expect(() => checkBackupPassword(p), throwsFormatException, reason: p);
      }
    });
    test('accepts passphrases, spaces, Unicode and punctuation', () {
      for (final p in [
        'greenhouse glass pane',
        'the north door sticks in winter',
        'café lumière été',
        '日本語のパスワードです',
        'Tr0ub4dor&3xtra',
        'correct horse battery staple',
        '  leading and trailing spaces  ',
        'mixed 12 words 34 here',
        'abc123def456', // non-uniform steps
        'aabbccdd', // repeated pairs, not one character or a sequence
        'Zürich Ölmühle 🌿 at dawn', // Unicode passphrase with spaces
        'harbor lights 1987', // a passphrase with a number appended
        'Zu\u0308rich harbor nights', // a decomposed ü
      ]) {
        expect(() => checkBackupPassword(p), returnsNormally, reason: p);
      }
    });
  });
}
