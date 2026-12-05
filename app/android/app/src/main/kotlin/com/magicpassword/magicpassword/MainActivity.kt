package com.magicpassword.magicpassword

// FlutterFragmentActivity (et non FlutterActivity) : le plugin local_auth
// utilise BiometricPrompt, une API à base de fragments — avec une simple
// FlutterActivity, authenticate() lève PlatformException(no_fragment_activity)
// et la biométrie ne fonctionne jamais sur Android.
import android.os.Build
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {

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