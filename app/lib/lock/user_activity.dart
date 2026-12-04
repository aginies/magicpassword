import 'package:flutter/foundation.dart';

/// Battement d'activité **clavier** pour l'auto-verrouillage.
///
/// La minuterie d'auto-lock (`_AutoLockTicker`) n'observe que les
/// `PointerEvent` de son sous-arbre, ce qui ne couvre pas la frappe :
///
///  - sur Android/iOS, le clavier tactile est une **fenêtre IME séparée** ; ses
///    appuis ne sont pas des `PointerEvent` pour la vue Flutter, ils arrivent
///    par le canal `flutter/textinput` (`TextInput`) et mettent à jour
///    `EditableText` sans passer par un `Listener` ;
///  - un clavier physique produit des `KeyEvent` sur la chaîne de focus, que le
///    `Listener` ne voit pas non plus (couverts, eux, par le `Focus` du ticker).
///
/// Sans ce signal, un formulaire rempli sans retoucher l'écran (édition d'une
/// entrée, note longue, import) se verrouillait en pleine frappe — et le
/// sous-navigateur du coffre est détruit au verrouillage, donc le brouillon
/// avec.
///
/// Volontairement global plutôt qu'un `InheritedWidget` : les dialogues
/// (`showDialog`) vivent sur le navigateur **racine**, hors du sous-arbre du
/// ticker, et doivent compter comme activité eux aussi.
class UserActivity {
  UserActivity._();

  /// Compteur monotone : chaque frappe l'incrémente. Jamais remis à zéro en
  /// dehors des tests, pour qu'une notification parte à chaque battement.
  static final ValueNotifier<int> _beats = ValueNotifier<int>(0);

  /// À appeler depuis le `onChanged` d'un champ de saisie.
  static void ping() => _beats.value++;

  /// Battement écouté par la minuterie d'auto-lock.
  static ValueListenable<int> get beats => _beats;

  /// Remet le compteur à zéro (tests uniquement).
  @visibleForTesting
  static void reset() => _beats.value = 0;
}
