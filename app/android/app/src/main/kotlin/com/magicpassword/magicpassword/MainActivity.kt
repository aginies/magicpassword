package com.magicpassword.magicpassword

// FlutterFragmentActivity (et non FlutterActivity) : le plugin local_auth
// utilise BiometricPrompt, une API à base de fragments — avec une simple
// FlutterActivity, authenticate() lève PlatformException(no_fragment_activity)
// et la biométrie ne fonctionne jamais sur Android.
import io.flutter.embedding.android.FlutterFragmentActivity

class MainActivity : FlutterFragmentActivity()
