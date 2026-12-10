package com.magicpassword.magicpassword

// FlutterFragmentActivity (et non FlutterActivity) : le plugin local_auth
// utilise BiometricPrompt, une API à base de fragments — avec une simple
// FlutterActivity, authenticate() lève PlatformException(no_fragment_activity)
// et la biométrie ne fonctionne jamais sur Android.
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // FLAG_SECURE : interdit les captures d'écran, l'enregistrement
        // d'écran et le partage, et remplace la vignette du coffre par un
        // écran noir dans le sélecteur d'applications récentes.
        //
        // Sans ce drapeau, un unlocked vault est capturable par une simple
        // capture d'écran (bouton matériel, assistant Google, malware
        // « screen scrape ») *et* par la vignette des récents — visible de
        // quiconque a la main sur l'appareil déverrouillé. C'est le contrôle
        // le plus rentable côté Android : il ne dépend ni de la root, ni d'un
        // permission, ni d'une action de l'utilisateur.
        //
        // Posé ici, et non depuis Dart : aucune frame ne peut être dessinée
        // avant que le canal de plateforme n'ait répondu (pas de fenêtre où
        // l'écran serait encore capturables).
        //
        // Le drapeau survive aux changements de configuration déclarés dans
        // le manifeste (l'activité n'est pas recréée) et est reposé à chaque
        // onCreate si l'activité est bien recréée.
        //
        // Conséquence assumée : aucune capture d'écran n'est possible, y
        // compris sur l'écran de déverrouillage. Si une capture devenait un
        // jour nécessaire (bouton « signaler un bug »), il faudrait la
        // retirer pour cette activité puis la reposer — jamais l'inverse.
        window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Nom d'appareil pour « Vos appareils » (voir
        // app/lib/platform/device_label.dart) : constructeur + modèle,
        // disponibles sans aucune permission (Build.MANUFACTURER/MODEL).
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "magicpassword/device_label",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "deviceInfo" -> result.success(
                    mapOf(
                        "manufacturer" to Build.MANUFACTURER,
                        "model" to Build.MODEL,
                    )
                )
                else -> result.notImplemented()
            }
        }
    }
}