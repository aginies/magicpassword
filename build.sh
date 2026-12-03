#!/usr/bin/env bash
#
# MagicPassword — build multiplateformes (app) + serveur + extension.
#
# Constructions : app Flutter (web, linux, android), serveur de sync
# (binaire compilé), extension navigateur (dist + paquets Chrome/Firefox).
# Déploiement smartphone : APK release installé via adb (`deploy`).
# Lancement : serveur de sync (port 8888) et application Flutter.
#
# Usage :
#   ./build.sh                  # l'app sur les trois plateformes
#   ./build.sh all              # TOUT : app + serveur + extension
#   ./build.sh web              # une cible : web | linux | android | server |
#                               #   extension | chrome | firefox |
#                               #   extension-source | deploy
#   ./build.sh linux android    # plusieurs cibles
#   ./build.sh extension        # extension : dist + .zip Chrome + .xpi Firefox + sources
#   ./build.sh chrome           # paquet Chrome seul   → dist-artifacts/…-chrome.zip
#   ./build.sh firefox          # paquet Firefox seul  → dist-artifacts/…-firefox.xpi
#   ./build.sh extension-source # archive source propre → …-extension-source.tar.gz
#   ./build.sh deploy           # APK release + installe sur smartphone (adb)
#   ./build.sh run server       # lance le serveur de sync (port 8888)
#   ./build.sh run app          # lance l'application Flutter
#   ./build.sh help             # affiche cette aide
#
# Les artefacts de build vont dans app/build/<plateforme>/…, server/bin/…
# et extension/dist(-artifacts)/ ; un résumé des chemins est affiché en fin
# de script.

set -euo pipefail

# ---------------------------------------------------------------------------
# Chemins
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="${SCRIPT_DIR}"
APP_DIR="${ROOT_DIR}/app"
SERVER_DIR="${ROOT_DIR}/server"
EXT_DIR="${ROOT_DIR}/extension"

# ---------------------------------------------------------------------------
# Sous-commandes : help / run (traitées avant tout build)
# ---------------------------------------------------------------------------
if [ "${1:-}" = "help" ] || [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  # Tout le bloc de commentaires d'en-tête : aucun numéro de ligne à
  # maintenir quand l'aide s'allonge (le prochain `set` la termine).
  awk 'NR > 1 && /^set / { exit } NR > 1 { sub(/^# ?/, ""); print }' "${BASH_SOURCE[0]}"
  exit 0
fi

if [ "${1:-}" = "run" ]; then
  run_target="${2:-}"
  case "${run_target}" in
    app)
      command -v flutter >/dev/null 2>&1 || {
        echo "erreur : flutter introuvable dans le PATH" >&2
        exit 1
      }
      case "$(uname -s)" in
        Linux) device="linux" ;;
        Darwin) device="macos" ;;
        MINGW*|MSYS*|CYGWIN*) device="windows" ;;
        *)
          echo "erreur : plateforme non supportée pour 'run app'" >&2
          exit 1
          ;;
      esac
      echo "==> Lancement de l'application Flutter (device: ${device})"
      cd "${APP_DIR}"
      flutter pub get >/dev/null
      exec flutter run -d "${device}"
      ;;
    server)
      command -v dart >/dev/null 2>&1 || {
        echo "erreur : dart introuvable (requis pour le serveur)" >&2
        exit 1
      }
      echo "==> Lancement du serveur de sync (port ${PORT:-8888})"
      cd "${SERVER_DIR}"
      dart pub get >/dev/null
      exec dart run bin/server.dart
      ;;
    "")
      echo "erreur : cible de 'run' manquante (valeurs : app server)" >&2
      exit 2
      ;;
    *)
      echo "erreur : cible de 'run' inconnue « $run_target » (valeurs : app server)" >&2
      exit 2
      ;;
  esac
fi

# ---------------------------------------------------------------------------
# Cible(s)
# ---------------------------------------------------------------------------
targets=("$@")
if [ "${#targets[@]}" -eq 0 ]; then
  targets=(web linux android)
fi

# « all » = app (3 plateformes) + serveur + extension.
if printf '%s\n' "${targets[@]}" | grep -qx 'all'; then
  targets=(web linux android server extension)
fi

# Validation des cibles.
for t in "${targets[@]}"; do
  case "${t}" in
    web|linux|android|server|extension|chrome|firefox|extension-source|deploy) : ;;
    *)
      echo "erreur : cible inconnue « $t » (valeurs : web linux android server extension chrome firefox extension-source deploy all)" >&2
      exit 2
      ;;
  esac
done

# Dé-duplication en conservant l'ordre (ex. « all web »).
deduped=()
for t in "${targets[@]}"; do
  dup=0
  for u in ${deduped[@]+"${deduped[@]}"}; do
    [ "$u" = "$t" ] && dup=1
  done
  [ "$dup" -eq 0 ] && deduped+=("$t")
done
targets=("${deduped[@]}")

declare -A built=()

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
log()  { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m    ✓\033[0m %s\n' "$*"; }
fail() { printf '\033[1;31m    ✗ %s\033[0m\n' "$*" >&2; }

require() {
  # require <cmd> <message>
  if ! command -v "$1" >/dev/null 2>&1; then
    fail "$2"
    exit 1
  fi
}

find_adb() {
  # adb : dans le PATH, sinon dans l'Android SDK (ANDROID_HOME / ANDROID_SDK_ROOT).
  local adb sdk
  adb="$(command -v adb || true)"
  if [ -z "${adb}" ]; then
    for sdk in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}"; do
      if [ -n "${sdk}" ] && [ -x "${sdk}/platform-tools/adb" ]; then
        adb="${sdk}/platform-tools/adb"
        break
      fi
    done
  fi
  if [ -z "${adb}" ]; then
    return 1
  fi
  printf '%s' "${adb}"
}

pick_device() {
  # pick_device <adb> — sériel de l'appareil cible sur stdout.
  # ANDROID_SERIAL a priorité (comportement natif d'adb) ; sinon il faut
  # exactement un appareil connecté (état « device », pas « offline »).
  local adb="$1" devices count
  devices="$("${adb}" devices | awk 'NR>1 && $2=="device" {print $1}')"
  count="$(printf '%s\n' "${devices}" | grep -c '[^[:space:]]' || true)"
  if [ "${count}" -eq 0 ]; then
    fail "aucun appareil Android connecté (adb devices) — branchez le smartphone et activez le débogage USB"
    return 1
  fi
  if [ -n "${ANDROID_SERIAL:-}" ]; then
    printf '%s' "${ANDROID_SERIAL}"
    return 0
  fi
  if [ "${count}" -gt 1 ]; then
    fail "plusieurs appareils connectés — choisissez avec ANDROID_SERIAL=<serial> ./build.sh deploy"
    printf '%s\n' "${devices}" | sed 's/^/        /' >&2
    return 1
  fi
  printf '%s\n' "${devices}" | head -1
}

# ---------------------------------------------------------------------------
# Prérequis globaux (build app)
# ---------------------------------------------------------------------------
need_app=0
for t in "${targets[@]}"; do
  case "${t}" in
    web|linux|android|deploy) need_app=1 ;;
  esac
done

if [ "${need_app}" -eq 1 ]; then
  cd "${APP_DIR}"
  require flutter "flutter introuvable dans le PATH"
  log "Résolution des dépendances (flutter pub get)"
  flutter pub get >/dev/null
  ok "dépendances résolues"
fi

# ---------------------------------------------------------------------------
# Build web
# ---------------------------------------------------------------------------
build_web() {
  log "Build WEB (release)"
  flutter build web --release
  local out="build/web"
  if [ -d "${out}" ]; then
    ok "web → ${APP_DIR}/${out}/"
    built[web]="${APP_DIR}/${out}/"
  else
    fail "build web : sortie introuvable"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Build linux
# ---------------------------------------------------------------------------
build_linux() {
  require clang "clang introuvable (requis pour le build Linux)"
  require cmake "cmake introuvable (requis pour le build Linux)"
  require ninja "ninja introuvable (requis pour le build Linux)"
  if ! pkg-config --exists gtk+-3.0 2>/dev/null; then
    fail "gtk+-3.0 introuvable (installez libgtk-3-dev)"
    return 1
  fi
  # `flutter_secure_storage_linux` (trousseau du bureau) exige libsecret >= 0.18.4 ;
  # sans le fichier .pc, la génération CMake échoue sur
  # `pkg_check_modules(LIBSECRET REQUIRED libsecret-1>=0.18.4)`.
  if ! pkg-config --exists 'libsecret-1 >= 0.18.4' 2>/dev/null; then
    fail "libsecret-1 >= 0.18.4 introuvable (installez libsecret-1-dev)"
    return 1
  fi

  log "Build LINUX (release, x64)"
  flutter build linux --release
  local out="build/linux/x64/release/bundle"
  if [ -x "${out}/magicpassword" ]; then
    ok "linux → ${APP_DIR}/${out}/"
    built[linux]="${APP_DIR}/${out}/"
  else
    fail "build linux : binaire introuvable"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Build android
# ---------------------------------------------------------------------------
build_android() {
  require java "java introuvable (JDK requis pour le build Android)"
  if [ -z "${ANDROID_HOME:-}" ] && [ -z "${ANDROID_SDK_ROOT:-}" ]; then
    fail "ANDROID_HOME / ANDROID_SDK_ROOT non définis (Android SDK requis)"
    return 1
  fi

  log "Build ANDROID (release : APK + AAB)"
  # APK (installation directe) + AAB (store).
  flutter build apk --release
  flutter build appbundle --release
  local apk="build/app/outputs/flutter-apk/app-release.apk"
  local aab="build/app/outputs/bundle/release/app-release.aab"
  if [ -f "${apk}" ] && [ -f "${aab}" ]; then
    ok "android APK → ${APP_DIR}/${apk}"
    ok "android AAB → ${APP_DIR}/${aab}"
    built[android]="${APP_DIR}/${apk}"
  else
    fail "build android : artefacts introuvables"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Déployer sur smartphone (APK release + adb install)
# ---------------------------------------------------------------------------
build_deploy() {
  require java "java introuvable (JDK requis pour le build Android)"
  local adb serial
  if ! adb="$(find_adb)"; then
    fail "adb introuvable (ni dans le PATH, ni dans ANDROID_HOME/platform-tools)"
    return 1
  fi
  # Vérifie l'appareil AVANT le build (échec rapide).
  if ! serial="$(pick_device "${adb}")"; then
    return 1
  fi

  log "Build ANDROID (release : APK)"
  flutter build apk --release
  local apk="build/app/outputs/flutter-apk/app-release.apk"
  if [ ! -f "${apk}" ]; then
    fail "deploy : APK introuvable (${APP_DIR}/${apk})"
    return 1
  fi
  ok "APK → ${APP_DIR}/${apk}"

  log "Installation sur ${serial} (adb install -r)"
  if "${adb}" -s "${serial}" install -r "${apk}"; then
    ok "installé sur ${serial} — lancez « MagicPassword » sur le smartphone"
    built[deploy]="${serial} ← ${APP_DIR}/${apk}"
  else
    fail "deploy : adb install a échoué sur ${serial}"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Build serveur (binaire autonome)
# ---------------------------------------------------------------------------
build_server() {
  require dart "dart introuvable (requis pour le serveur)"
  log "Build SERVEUR (binaire autonome)"
  (
    cd "${SERVER_DIR}"
    dart pub get >/dev/null
    dart compile exe bin/server.dart -o bin/magicpassword-sync-server
  )
  local out="bin/magicpassword-sync-server"
  if [ -x "${SERVER_DIR}/${out}" ]; then
    ok "server → ${SERVER_DIR}/${out}"
    built[server]="${SERVER_DIR}/${out}"
  else
    fail "build server : binaire introuvable"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Extension : prérequis communs + derniers artefacts produits
# ---------------------------------------------------------------------------
ext_prepare() {
  # ext_prepare — node/npm, plus `npm ci` seulement si node_modules est absent.
  # Un `npm ci` systématique rendrait « ./build.sh chrome firefox » deux fois
  # plus lent qu'utile ; `npm run build` régénère de toute façon le bundle.
  require node "node introuvable (requis pour l'extension)"
  require npm "npm introuvable (requis pour l'extension)"
  if [ ! -d "${EXT_DIR}/node_modules" ]; then
    log "Installation des dépendances de l'extension (npm ci)"
    ( cd "${EXT_DIR}" && npm ci --no-audit --no-fund >/dev/null )
    ok "dépendances installées"
  fi
}

ext_artifact() {
  # ext_artifact <motif> — artefact le plus récent correspondant (vide si aucun).
  # Le motif est volontairement non quoté (c'est un glob) et `ls -t` donne le
  # dernier produit : deux cibles enchaînées (chrome puis firefox) gardent leurs
  # sorties distinctes.
  # shellcheck disable=SC2012,SC2086
  ls -t "${EXT_DIR}"/dist-artifacts/$1 2>/dev/null | head -1 || true
}

# ---------------------------------------------------------------------------
# Build extension : dist + paquets Chrome/Firefox + archive source
# ---------------------------------------------------------------------------
build_extension() {
  ext_prepare
  log "Build EXTENSION (dist + paquets Chrome/Firefox + archive source)"
  (
    cd "${EXT_DIR}"
    npm run build
    npm run package
  )
  local zip xpi tgz
  zip="$(ext_artifact '*-chrome.zip')"
  xpi="$(ext_artifact '*-firefox.xpi')"
  tgz="$(ext_artifact '*-extension-source.tar.gz')"
  if [ -d "${EXT_DIR}/dist" ] && [ -n "${zip}" ] && [ -n "${xpi}" ] && [ -n "${tgz}" ]; then
    ok "extension dist → ${EXT_DIR}/dist/"
    ok "extension chrome → ${zip}"
    ok "extension firefox → ${xpi}"
    ok "extension sources → ${tgz}"
    built[extension]="${EXT_DIR}/dist/"
  else
    fail "build extension : artefacts introuvables"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Paquet Chrome seul (.zip)
# ---------------------------------------------------------------------------
build_extension_chrome() {
  ext_prepare
  log "Paquet EXTENSION — Chrome (zip, mode production)"
  ( cd "${EXT_DIR}" && npm run package:chrome )
  local zip
  zip="$(ext_artifact '*-chrome.zip')"
  if [ -n "${zip}" ]; then
    ok "chrome → ${zip}  (à déposer sur le Chrome Web Store)"
    built[chrome]="${zip}"
  else
    fail "paquet Chrome : archive introuvable"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Paquet Firefox seul (.xpi)
# ---------------------------------------------------------------------------
build_extension_firefox() {
  ext_prepare
  log "Paquet EXTENSION — Firefox (xpi, mode production)"
  ( cd "${EXT_DIR}" && npm run package:firefox )
  local xpi
  xpi="$(ext_artifact '*-firefox.xpi')"
  if [ -n "${xpi}" ]; then
    ok "firefox → ${xpi}  (à déposer sur addons.mozilla.org)"
    built[firefox]="${xpi}"
  else
    fail "paquet Firefox : xpi introuvable"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Archive source propre (.tar.gz) : à joindre à une publication / revue AMO
# ---------------------------------------------------------------------------
build_extension_source() {
  ext_prepare
  log "Archive SOURCE de l'extension (tar.gz propre, sans node_modules/dist)"
  ( cd "${EXT_DIR}" && npm run package:source )
  local tgz
  tgz="$(ext_artifact '*-extension-source.tar.gz')"
  if [ -n "${tgz}" ]; then
    ok "sources → ${tgz}"
    built[extension-source]="${tgz}"
  else
    fail "archive source : tarball introuvable"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Exécution
# ---------------------------------------------------------------------------
status=0
for t in "${targets[@]}"; do
  case "${t}" in
    web)              build_web               || status=1 ;;
    linux)            build_linux             || status=1 ;;
    android)          build_android           || status=1 ;;
    deploy)           build_deploy            || status=1 ;;
    server)           build_server            || status=1 ;;
    extension)        build_extension         || status=1 ;;
    chrome)           build_extension_chrome  || status=1 ;;
    firefox)          build_extension_firefox || status=1 ;;
    extension-source) build_extension_source  || status=1 ;;
  esac
done

# ---------------------------------------------------------------------------
# Résumé
# ---------------------------------------------------------------------------
log "Résumé"
if [ "${status}" -eq 0 ]; then
  for t in "${targets[@]}"; do
    printf '    \033[1;32m✓\033[0m %-16s %s\n' "${t}" "${built[$t]:-}"
  done
  ok "tous les builds demandés ont réussi"
else
  fail "au moins un build a échoué (voir les erreurs ci-dessus)"
fi

exit "${status}"
