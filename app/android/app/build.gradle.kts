import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Signature de release, lue depuis `android/key.properties` (git-ignoré).
//
// Présent → signature de release (identité stable) : c'est ce qu'il faut pour
// distribuer — voir `key.properties.example` et
// `app/README.md#release-signing`. La clé debug (mot de passe public `android`)
// ne garantit aucune identité : n'importe qui peut produire un APK de même
// identité.
//
// Absent → deux cas, via l'exception *explicite* `MAGICPASSWORD_DEBUG_SIGN=1`
// (repli sur la clé debug, pour un APK installable mais d'identité publique) :
// - posée par `./build.sh android-debug` (installation sur son téléphone) ;
// - posée par la CI **uniquement quand `key.properties` est absent** (fork,
//   dépôt sans keystore) : Android exige une signature pour installer, un APK
//   « unsigned » est publiquement ininstallable — la CI publie alors un APK
//   signé debug, au prix assumé d'un certificat différent à chaque release
//   (mise à jour impossible sans désinstallation) — voir le commentaire de
//   `.github/workflows/dart.yml` ; le packaging y échoue toujours sur un APK
//   non signé.
// - non posée (build local brut) → build release **non signé** : jamais
//   publié, la CI le refuse.
//
// Un keystore de release configuré garde toujours la main : la variable ne fait
// rien quand `key.properties` existe.
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseSigning = keystorePropertiesFile.exists()
val debugSignFallback = System.getenv("MAGICPASSWORD_DEBUG_SIGN") == "1"
val keystoreProperties = Properties().apply {
    if (hasReleaseSigning) {
        keystorePropertiesFile.inputStream().use { load(it) }
    }
}

android {
    namespace = "com.magicpassword.magicpassword"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.magicpassword.magicpassword"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = keystoreProperties.getProperty("storeFile")?.let { rootProject.file(it) }
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        // `debug` / `profile` gardent la clé debug (installation locale).
        release {
            signingConfig = when {
                hasReleaseSigning -> signingConfigs.getByName("release")
                // Clé debug fournie par AGP (~/.android/debug.keystore, mot de
                // passe public) : un APK de test, pas un artefact publiable.
                debugSignFallback -> signingConfigs.getByName("debug")
                else -> null
            }
        }
    }
}

if (!hasReleaseSigning && debugSignFallback) {
    logger.warn(
        "MagicPassword : APK de TEST signé avec la clé debug " +
            "(MAGICPASSWORD_DEBUG_SIGN) — à ne pas distribuer."
    )
} else if (!hasReleaseSigning) {
    logger.warn(
        "MagicPassword : pas de android/key.properties → build release non signé " +
            "(voir key.properties.example). Utiliser `./build.sh android-debug` " +
            "pour une installation de test."
    )
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
