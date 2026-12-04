import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword/state/master_password_policy.dart';

/// Règle du mot de passe maître (S6) : un minimum à la **création** seulement.
///
/// Le seuil est aligné sur celui du serveur (8 caractères). L'appliquer aussi
/// au déverrouillage enfermerait dehors les coffres créés avant la règle.
void main() {
  test('vide → empty', () {
    expect(checkMasterPassword(null), MasterPasswordIssue.empty);
    expect(checkMasterPassword(''), MasterPasswordIssue.empty);
  });

  test('moins de 8 caractères → tooShort', () {
    expect(checkMasterPassword('secret1'), MasterPasswordIssue.tooShort);
    expect(checkMasterPassword('a'), MasterPasswordIssue.tooShort);
  });

  test('8 caractères → accepté', () {
    expect(checkMasterPassword('secret12'), isNull);
    expect(checkMasterPassword('correct-horse-battery'), isNull);
  });

  test('le seuil est celui du serveur', () {
    expect(kMinMasterPasswordLength, 8);
  });
}
