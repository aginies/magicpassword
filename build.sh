#!/usr/bin/env bash
#
# MagicPassword — multi-platform build (app) + server + extension + CLI.
#
# Builds: Flutter app (linux, android), sync server (standalone binary),
# browser extension (dist/firefox + dist/chrome, Chrome/Firefox store packages,
# and a source archive), mpvault CLI (standalone binary), server admin tool
# (standalone binary).
# Phone deployment: release APK installed over adb (`deploy`).
# Runner: sync server (port 8888) and the Flutter app (`run`).
#
# Usage:
#   ./build.sh                  # the app on both platforms
#   ./build.sh all              # EVERYTHING: app + server + admin + extension + cli
#   ./build.sh linux            # one target: linux | android | android-debug |
#                               #   android-aab | server | admin | cli | extension |
#                               #   chrome | firefox | extension-source | deploy
#   ./build.sh android-aab      # release AAB (Play Store) only
#   ./build.sh admin            # server admin tool → server/bin/magicpassword-admin
#   ./build.sh android-debug    # release APK signed with the debug key —
#                               #   local test install, NOT distributable
#   ./build.sh linux android    # several targets
#   ./build.sh extension        # extension: dist/<navigateur> + Chrome .zip + Firefox .xpi + sources
#   ./build.sh chrome           # Chrome package only   → dist-artifacts/…-chrome.zip
#   ./build.sh firefox          # Firefox package only  → dist-artifacts/…-firefox.xpi
#   ./build.sh extension-source # clean source tarball  → …-extension-source.tar.gz
#   ./build.sh deploy           # release APK + install on a phone over adb
#   ./build.sh run server       # starts the sync server (port 8888)
#   ./build.sh run app          # runs the Flutter app
#   ./build.sh needed           # what must be installed (checks, builds nothing)
#   ./build.sh help             # prints this help
#
# Build artefacts land in app/build/<platform>/…, server/bin/…, cli/bin/… and
# extension/dist(-artifacts)/; a summary of the paths is printed at the end.
#
# Flutter itself is installed by hand:
#   https://docs.flutter.dev/install/manual

set -euo pipefail

# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="${SCRIPT_DIR}"
APP_DIR="${ROOT_DIR}/app"
SERVER_DIR="${ROOT_DIR}/server"
CLI_DIR="${ROOT_DIR}/cli"
EXT_DIR="${ROOT_DIR}/extension"

# ---------------------------------------------------------------------------
# Sub-commands: help / run (handled before any build)
# ---------------------------------------------------------------------------
if [ "${1:-}" = "help" ] || [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  # The whole header comment block: no line number to keep in sync when the
  # help grows (the next `set` line ends it).
  awk 'NR > 1 && /^set / { exit } NR > 1 { sub(/^# ?/, ""); print }' "${BASH_SOURCE[0]}"
  exit 0
fi

# ---------------------------------------------------------------------------
# Sub-commands: needed (handled before any build)
# ---------------------------------------------------------------------------
if [ "${1:-}" = "needed" ]; then
  # Lists what the build targets require on this machine and ticks off what is
  # already there. Nothing is installed and nothing is built: this is the
  # "why does `./build.sh linux` stop immediately?" command. Self-contained
  # (the shared helpers are defined further down, after the target parsing).
  #
  # Versions: Dart 3.13 is the floor in app/pubspec.yaml (Flutter 3.47+ is the
  # first stable SDK shipping it), Node 22 matches INSTALL.md and the CI, JDK 17
  # is what the Android Gradle plugin expects.
  MIN_FLUTTER="3.47"
  MIN_DART="3.13"
  MIN_NODE="22"
  MIN_JAVA="17"
  missing=0

  n_sec()  { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
  n_ok()   { printf '    \033[1;32m\u2713\033[0m %s\n' "$*"; }
  n_ko()   { printf '    \033[1;31m\u2717 %s\033[0m\n' "$*"; missing=$((missing + 1)); }
  n_note() { printf '    \033[1;36m\u2022\033[0m %s\n' "$*"; }
  n_ge()   { [ -n "${1:-}" ] && [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" = "$2" ]; }

  n_bin() { # n_bin <binary> <hint>
    if command -v "$1" >/dev/null 2>&1; then n_ok "$1"; else n_ko "$1 missing — $2"; fi
  }

  n_pc() { # n_pc <pkg-config module> <hint>
    if ! command -v pkg-config >/dev/null 2>&1; then
      n_ko "$1 — cannot check, pkg-config is missing"
    elif pkg-config --exists "$1" 2>/dev/null; then
      n_ok "$1 $(pkg-config --modversion "$1" 2>/dev/null)"
    else
      n_ko "$1 missing — $2"
    fi
  }

  printf '\033[1mMagicPassword — what the builds need\033[0m\n'
  printf '  Flutter (manual install): https://docs.flutter.dev/install/manual\n'

  # --- Flutter / Dart -------------------------------------------------------
  n_sec "flutter + dart — app and sync server"
  if command -v flutter >/dev/null 2>&1; then
    fv="$(flutter --version 2>/dev/null | awk 'NR==1 {print $2}')"
    if n_ge "${fv}" "${MIN_FLUTTER}"; then
      n_ok "flutter ${fv}"
    else
      n_ko "flutter ${fv:-?} < ${MIN_FLUTTER} — upgrade: https://docs.flutter.dev/install/manual"
    fi
  else
    n_ko "flutter missing — install the SDK: https://docs.flutter.dev/install/manual"
  fi
  if command -v dart >/dev/null 2>&1; then
    dv="$(dart --version 2>&1 | awk '{print $4}')"
    if n_ge "${dv}" "${MIN_DART}"; then
      n_ok "dart ${dv}"
    else
      n_ko "dart ${dv:-?} < ${MIN_DART} (app/pubspec.yaml floor — upgrade Flutter)"
    fi
  else
    n_ko "dart missing — it ships with Flutter (<flutter>/bin/dart); add it to PATH"
  fi
  n_bin git "needed by the Flutter SDK to fetch its dependencies"
  n_bin curl "needed by the Flutter SDK and its artefact downloads"

  # --- Linux desktop --------------------------------------------------------
  n_sec "linux — desktop app (compiled with CMake + GTK 3)"
  n_bin clang "install clang (C/C++ toolchain used by CMake)"
  n_bin cmake "install cmake"
  n_bin ninja "install ninja-build"
  n_pc gtk+-3.0 "install the GTK 3 development headers"
  n_pc 'libsecret-1 >= 0.18.4' "install libsecret (flutter_secure_storage_linux requires >= 0.18.4)"
  n_bin unzip "needed for the Linux release bundle and the store packages"
  n_bin zip "needed for the Linux release bundle and the store packages"

  os_id="$( ( . /etc/os-release 2>/dev/null && printf '%s %s' "${ID:-}" "${ID_LIKE:-}" ) || true)"
  case "${os_id}" in
    *debian*|*ubuntu*|*mint*) n_note "install: sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev libsecret-1-dev liblzma-dev zip unzip" ;;
    *fedora*|*rhel*|*centos*) n_note "install: sudo dnf install clang cmake ninja-build gcc-c++ pkgconf-pkg-config gtk3-devel libsecret-devel xz-devel zip unzip" ;;
    *suse*)                   n_note "install: sudo zypper install clang cmake ninja gcc-c++ pkg-config gtk3-devel libsecret-devel liblzma5 zip unzip" ;;
    *arch*)                   n_note "install: sudo pacman -S --needed clang cmake ninja pkgconf gtk3 libsecret zip unzip" ;;
    *) : ;;
  esac
  n_note "runtime only (unlock with a fingerprint): fprintd + a Secret Service such as gnome-keyring"

  # --- Android --------------------------------------------------------------
  n_sec "android — release APK (and deploy over adb)"
  if command -v java >/dev/null 2>&1; then
    jv="$(java -version 2>&1 | awk 'NR==1' | sed -E 's/.*"([0-9]+).*/\1/')"
    if n_ge "${jv}" "${MIN_JAVA}"; then
      n_ok "java ${jv}"
    else
      n_ko "java ${jv:-?} < ${MIN_JAVA} — install a JDK ${MIN_JAVA}+"
    fi
  else
    n_ko "java missing — install a JDK ${MIN_JAVA}+ (Android Gradle plugin requirement)"
  fi
  if [ -d "${ANDROID_HOME:-/nonexistent}" ] || [ -d "${ANDROID_SDK_ROOT:-/nonexistent}" ]; then
    n_ok "Android SDK (${ANDROID_HOME:-$ANDROID_SDK_ROOT})"
  else
    n_ko "Android SDK missing — install it and export ANDROID_HOME"
  fi
  if command -v adb >/dev/null 2>&1; then
    n_ok "adb (deploy)"
  else
    n_note "adb not in PATH — only 'deploy' needs it (found in \$ANDROID_HOME/platform-tools)"
  fi

  # --- Sync server / CLI ------------------------------------------------------
  n_sec "server + admin + cli — standalone binaries"
  n_note "nothing beyond dart: 'dart compile exe' bundles the runtime"

  # --- Browser extension ----------------------------------------------------
  n_sec "extension — dist + Chrome/Firefox/AMO packages"
  if command -v node >/dev/null 2>&1; then
    nv="$(node --version 2>/dev/null | sed 's/^v//')"
    if n_ge "${nv}" "${MIN_NODE}"; then
      n_ok "node ${nv}"
    else
      n_ko "node ${nv:-?} < ${MIN_NODE} — install Node ${MIN_NODE}+ (or nvm)"
    fi
  else
    n_ko "node missing — install Node ${MIN_NODE}+"
  fi
  n_bin npm "it ships with Node; add it to PATH"
  n_note "web-ext comes from 'npm ci' (devDependency), no global install needed"

  # --- Windows (informative) ------------------------------------------------
  n_sec "windows — not a build.sh target"
  n_note "flutter build windows --release needs Visual Studio 2022+ with the"
  n_note "'Desktop development with C++' workload (see INSTALL.md)"

  printf '\n'
  if [ "${missing}" -eq 0 ]; then
    printf '\033[1;32mEverything the builds need is installed.\033[0m\n'
  else
    printf '\033[1;31m%d item(s) missing.\033[0m\n' "${missing}"
  fi
  exit 0
fi

if [ "${1:-}" = "run" ]; then
  run_target="${2:-}"
  case "${run_target}" in
    app)
      command -v flutter >/dev/null 2>&1 || {
        echo "error: flutter not found in PATH" >&2
        exit 1
      }
      case "$(uname -s)" in
        Linux) device="linux" ;;
        Darwin) device="macos" ;;
        MINGW*|MSYS*|CYGWIN*) device="windows" ;;
        *)
          echo "error: unsupported platform for 'run app'" >&2
          exit 1
          ;;
      esac
      echo "==> Starting the Flutter app (device: ${device})"
      cd "${APP_DIR}"
      flutter pub get >/dev/null
      exec flutter run -d "${device}"
      ;;
    server)
      command -v dart >/dev/null 2>&1 || {
        echo "error: dart not found (required for the server)" >&2
        exit 1
      }
      echo "==> Starting the sync server (port ${PORT:-8888})"
      cd "${SERVER_DIR}"
      dart pub get >/dev/null
      exec dart run bin/server.dart
      ;;
    "")
      echo "error: missing 'run' target (values: app server)" >&2
      exit 2
      ;;
    *)
      echo "error: unknown 'run' target \"$run_target\" (values: app server)" >&2
      exit 2
      ;;
  esac
fi

# ---------------------------------------------------------------------------
# Target(s)
# ---------------------------------------------------------------------------
targets=("$@")
if [ "${#targets[@]}" -eq 0 ]; then
  targets=(linux android)
fi

# "all" = app (2 platforms) + server + admin + extension + cli.
if printf '%s\n' "${targets[@]}" | grep -qx 'all'; then
  targets=(linux android server admin extension cli)
fi

# Target validation.
for t in "${targets[@]}"; do
  case "${t}" in
    linux|android|android-debug|android-aab|server|admin|cli|extension|chrome|firefox|extension-source|deploy)
      : ;;
    *)
      echo "error: unknown target \"$t\" (values: linux android android-debug android-aab server admin cli extension chrome firefox extension-source deploy all)" >&2
      exit 2
      ;;
  esac
done

# De-duplicate while keeping the order (e.g. "all linux").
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
    printf '    run "./build.sh needed" for the full prerequisite list\n' >&2
    exit 1
  fi
}

find_adb() {
  # adb: in PATH, otherwise in the Android SDK (ANDROID_HOME / ANDROID_SDK_ROOT).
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
  # pick_device <adb> — serial of the target device on stdout.
  # ANDROID_SERIAL wins (adb's own behaviour); otherwise exactly one connected
  # device is required (state "device", not "offline").
  local adb="$1" devices count
  devices="$("${adb}" devices | awk 'NR>1 && $2=="device" {print $1}')"
  count="$(printf '%s\n' "${devices}" | grep -c '[^[:space:]]' || true)"
  if [ "${count}" -eq 0 ]; then
    fail "no Android device connected (adb devices) — plug the phone in and enable USB debugging"
    return 1
  fi
  if [ -n "${ANDROID_SERIAL:-}" ]; then
    printf '%s' "${ANDROID_SERIAL}"
    return 0
  fi
  if [ "${count}" -gt 1 ]; then
    fail "several devices connected — pick one with ANDROID_SERIAL=<serial> ./build.sh deploy"
    printf '%s\n' "${devices}" | sed 's/^/        /' >&2
    return 1
  fi
  printf '%s\n' "${devices}" | head -1
}

# ---------------------------------------------------------------------------
# Global prerequisites (app build)
# ---------------------------------------------------------------------------
need_app=0
for t in "${targets[@]}"; do
  case "${t}" in
    linux|android|android-debug|android-aab|deploy) need_app=1 ;;
  esac
done

if [ "${need_app}" -eq 1 ]; then
  cd "${APP_DIR}"
  require flutter "flutter not found in PATH"
  log "Resolving dependencies (flutter pub get)"
  flutter pub get >/dev/null
  ok "dependencies resolved"
fi

# ---------------------------------------------------------------------------
# Linux build
# ---------------------------------------------------------------------------
build_linux() {
  require clang "clang not found (required for the Linux build)"
  require cmake "cmake not found (required for the Linux build)"
  require ninja "ninja not found (required for the Linux build)"
  if ! pkg-config --exists gtk+-3.0 2>/dev/null; then
    fail "gtk+-3.0 not found (install libgtk-3-dev)"
    return 1
  fi
  # `flutter_secure_storage_linux` (desktop keyring) requires libsecret >= 0.18.4;
  # without the .pc file, CMake generation fails on
  # `pkg_check_modules(LIBSECRET REQUIRED libsecret-1>=0.18.4)`.
  if ! pkg-config --exists 'libsecret-1 >= 0.18.4' 2>/dev/null; then
    fail "libsecret-1 >= 0.18.4 not found (install libsecret-1-dev)"
    return 1
  fi

  log "LINUX build (release, x64)"
  flutter build linux --release
  local out="build/linux/x64/release/bundle"
  if [ -x "${out}/magicpassword" ]; then
    ok "linux → ${APP_DIR}/${out}/"
    built[linux]="${APP_DIR}/${out}/"
  else
    fail "linux build: binary not found"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Android build
# ---------------------------------------------------------------------------
# `android` produit l'APK (installation directe, `deploy`), `android-aab` le
# bundle AAB du Play Store, `android-debug` l'APK de test signé clé debug.
# L'AAB n'est construit qu'à la demande : il n'a pas sa place dans une Release
# GitHub (voir `.github/workflows/dart.yml`), il exige une signature de store,
# et sa construction coûte plusieurs minutes Gradle à chaque `./build.sh` sans
# argument. Vérifier la signature de l'APK plutôt que sa présence : Flutter
# recopie aussi un APK **non signé** sous ce nom.
#
# $1 = la cible : `android` (artefact publiable) ou `android-debug` (install de
# test sur son téléphone). La seconde pose MAGICPASSWORD_DEBUG_SIGN=1 pour la
# seule commande de build — la seule chose qui autorise Gradle à signer avec la
# clé debug en l'absence de `key.properties`. Pas de repli automatique : s'il
# existait, un job CI qui perd son keystore publierait un APK d'identité
# publique au lieu d'échouer.
build_android_apk() {
  local target="$1"
  local debug_sign=no
  [ "${target}" = android-debug ] && debug_sign=yes

  local has_keystore=no
  [ -f "${APP_DIR}/android/key.properties" ] && has_keystore=yes
  # Le repli clé debug ne joue que sans keystore : un vrai keystore garde la
  # main, donc `android-debug` n'a rien de « test » quand il est configuré.
  local use_debug=no
  if [ "${debug_sign}" = yes ] && [ "${has_keystore}" = no ]; then
    use_debug=yes
  fi

  require java "java not found (JDK required for the Android build)"
  if [ -z "${ANDROID_HOME:-}" ] && [ -z "${ANDROID_SDK_ROOT:-}" ]; then
    fail "ANDROID_HOME / ANDROID_SDK_ROOT unset (Android SDK required)"
    return 1
  fi

  if [ "${use_debug}" = yes ]; then
    log "ANDROID build (release: APK, signé clé debug — TEST)"
    # Portée à cette commande seulement : aucune autre cible n'y a accès.
    MAGICPASSWORD_DEBUG_SIGN=1 flutter build apk --release
  else
    # `app/android/key.properties` (modèle : key.properties.example) pointe
    # vers un keystore ; sans lui, Gradle produit des artefacts `*-unsigned.*`.
    # On ne signe plus avec la clé debug (mot de passe public) — et on l'ôte de
    # l'environnement : un `export` accidentel ferait sinon sortir un APK
    # d'identité publique présenté comme artefact de release.
    log "ANDROID build (release: APK)"
    unset MAGICPASSWORD_DEBUG_SIGN
    flutter build apk --release
  fi

  local apk="build/app/outputs/flutter-apk/app-release.apk"
  if [ ! -f "${apk}" ]; then
    fail "${target}: ${apk} not found"
    return 1
  fi
  local sdk apksigner
  sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
  apksigner="$(ls "${sdk}"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)"
  if [ -n "${apksigner}" ] && ! "${apksigner}" verify "${apk}" >/dev/null 2>&1; then
    if [ "${use_debug}" = yes ]; then
      fail "${target}: APK toujours non signé — ni key.properties, ni clé debug"
      fail "  (créez ~/.android/debug.keystore, ou un keystore de release)"
    else
      fail "${target} build: APK non signé — créer app/android/key.properties"
      fail "  (modèle : app/android/key.properties.example, voir app/README.md#release-signing)"
      fail "  (pour une simple installation de test : ./build.sh android-debug)"
    fi
    return 1
  fi
  # Qui a signé ? Le nom ne prouve rien : un APK non signé porte le même nom.
  if [ -n "${apksigner}" ]; then
    local dn
    dn="$("${apksigner}" verify --print-certs "${apk}" 2>/dev/null \
          | sed -n 's/^Signer #1 certificate DN: //p' | head -1)"
    [ -n "${dn}" ] && ok "signature : ${dn}"
  fi

  if [ "${use_debug}" = yes ]; then
    ok "${target} APK (TEST, clé debug) → ${APP_DIR}/${apk}"
    printf '    \033[1;33m!\033[0m %s\n' \
      "signed with the debug key: install it on your own device, do NOT distribute it"
  else
    ok "android APK → ${APP_DIR}/${apk}"
  fi
  built["${target}"]="${APP_DIR}/${apk}"
}

# AAB du Play Store (`./build.sh android-aab`).
build_android_aab() {
  require java "java not found (JDK required for the Android build)"
  if [ -z "${ANDROID_HOME:-}" ] && [ -z "${ANDROID_SDK_ROOT:-}" ]; then
    fail "ANDROID_HOME / ANDROID_SDK_ROOT unset (Android SDK required)"
    return 1
  fi

  log "ANDROID build (release: AAB, Play Store)"
  # Jamais de repli clé debug ici : un AAB part sur le Play Store.
  unset MAGICPASSWORD_DEBUG_SIGN
  flutter build appbundle --release
  local aab="build/app/outputs/bundle/release/app-release.aab"
  if [ ! -f "${aab}" ]; then
    fail "android build: ${aab} not found"
    return 1
  fi
  ok "android AAB → ${APP_DIR}/${aab}"
  built[android-aab]="${APP_DIR}/${aab}"
}

# ---------------------------------------------------------------------------
# Deploy to a phone (release APK + adb install)
# ---------------------------------------------------------------------------
build_deploy() {
  require java "java not found (JDK required for the Android build)"
  local adb serial
  if ! adb="$(find_adb)"; then
    fail "adb not found (neither in PATH nor in ANDROID_HOME/platform-tools)"
    return 1
  fi
  # Check the device BEFORE building (fail fast).
  if ! serial="$(pick_device "${adb}")"; then
    return 1
  fi

  log "ANDROID build (release: APK)"
  # Ni le debug ni un `export` hérité : `deploy` installe un artefact de release.
  unset MAGICPASSWORD_DEBUG_SIGN
  flutter build apk --release
  local apk="build/app/outputs/flutter-apk/app-release.apk"
  if [ ! -f "${apk}" ]; then
    fail "deploy: APK not found (${APP_DIR}/${apk})"
    return 1
  fi
  ok "APK → ${APP_DIR}/${apk}"

  log "Installing on ${serial} (adb install -r)"
  if "${adb}" -s "${serial}" install -r "${apk}"; then
    ok "installed on ${serial} — launch 'MagicPassword' on the phone"
    built[deploy]="${serial} ← ${APP_DIR}/${apk}"
  else
    fail "deploy: adb install failed on ${serial}"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Server build (standalone binary)
# ---------------------------------------------------------------------------
build_server() {
  require dart "dart not found (required for the server)"
  log "SERVER build (standalone binary)"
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
    fail "server build: binary not found"
    return 1
  fi
}

# Server admin tool (account listing / purge) — same runtime, no Flutter.
build_admin() {
  require dart "dart not found (required for the server admin tool)"
  log "ADMIN build (magicpassword-admin, standalone binary)"
  (
    cd "${SERVER_DIR}"
    dart pub get >/dev/null
    dart compile exe bin/admin.dart -o bin/magicpassword-admin
  )
  local out="bin/magicpassword-admin"
  if [ -x "${SERVER_DIR}/${out}" ]; then
    ok "admin → ${SERVER_DIR}/${out}"
    built[admin]="${SERVER_DIR}/${out}"
  else
    fail "admin build: binary not found"
    return 1
  fi
}

build_cli() {
  require dart "dart not found (required for the CLI)"
  log "CLI build (mpvault, standalone binary)"
  (
    cd "${CLI_DIR}"
    dart pub get >/dev/null
    dart compile exe bin/mpvault.dart -o bin/mpvault
  )
  local out="bin/mpvault"
  if [ -x "${CLI_DIR}/${out}" ]; then
    ok "cli → ${CLI_DIR}/${out}"
    built[cli]="${CLI_DIR}/${out}"
  else
    fail "cli build: binary not found"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Extension: shared prerequisites + newest artefact lookup
# ---------------------------------------------------------------------------
ext_prepare() {
  # ext_prepare — node/npm, plus `npm ci` only when node_modules is missing.
  # Running `npm ci` every time would make "./build.sh chrome firefox" twice as
  # slow as needed; `npm run build` regenerates the bundle anyway.
  require node "node not found (required for the extension)"
  require npm "npm not found (required for the extension)"
  if [ ! -d "${EXT_DIR}/node_modules" ]; then
    log "Installing the extension dependencies (npm ci)"
    ( cd "${EXT_DIR}" && npm ci --no-audit --no-fund >/dev/null )
    ok "dependencies installed"
  fi
}

ext_artifact() {
  # ext_artifact <pattern> — newest matching artefact (empty when none).
  # The pattern is deliberately unquoted (it is a glob) and `ls -t` returns the
  # most recent one: two chained targets (chrome then firefox) keep their own
  # outputs.
  # shellcheck disable=SC2012,SC2086
  ls -t "${EXT_DIR}"/dist-artifacts/$1 2>/dev/null | head -1 || true
}

# ---------------------------------------------------------------------------
# Extension build: dist + Chrome/Firefox packages + source archive
# ---------------------------------------------------------------------------
build_extension() {
  ext_prepare
  log "EXTENSION build (dist/firefox + dist/chrome + Chrome/Firefox packages + source archive)"
  (
    cd "${EXT_DIR}"
    npm run build
    npm run package
  )
  local zip xpi tgz
  zip="$(ext_artifact '*-chrome.zip')"
  xpi="$(ext_artifact '*-firefox.xpi')"
  tgz="$(ext_artifact '*-extension-source.tar.gz')"
  if [ -d "${EXT_DIR}/dist/firefox" ] && [ -d "${EXT_DIR}/dist/chrome" ] &&
     [ -n "${zip}" ] && [ -n "${xpi}" ] && [ -n "${tgz}" ]; then
    ok "dist firefox → ${EXT_DIR}/dist/firefox/"
    ok "dist chrome  → ${EXT_DIR}/dist/chrome/"
    ok "paquet chrome → ${zip}"
    ok "paquet firefox → ${xpi}"
    ok "sources → ${tgz}"
    built[extension]="${EXT_DIR}/dist/firefox/ ${EXT_DIR}/dist/chrome/"
  else
    fail "extension build: artefacts not found"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Chrome package only (.zip)
# ---------------------------------------------------------------------------
build_extension_chrome() {
  ext_prepare
  log "EXTENSION package — Chrome (zip, production mode)"
  ( cd "${EXT_DIR}" && npm run package:chrome )
  local zip
  zip="$(ext_artifact '*-chrome.zip')"
  if [ -n "${zip}" ]; then
    ok "chrome → ${zip}  (upload to the Chrome Web Store)"
    built[chrome]="${zip}"
  else
    fail "Chrome package: archive not found"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Firefox package only (.xpi)
# ---------------------------------------------------------------------------
build_extension_firefox() {
  ext_prepare
  log "EXTENSION package — Firefox (xpi, production mode)"
  ( cd "${EXT_DIR}" && npm run package:firefox )
  local xpi
  xpi="$(ext_artifact '*-firefox.xpi')"
  if [ -n "${xpi}" ]; then
    ok "firefox → ${xpi}  (upload to addons.mozilla.org)"
    built[firefox]="${xpi}"
  else
    fail "Firefox package: xpi not found"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Clean source archive (.tar.gz): ship it with a release / for store review
# ---------------------------------------------------------------------------
build_extension_source() {
  ext_prepare
  log "EXTENSION source archive (clean tar.gz, no node_modules/dist)"
  ( cd "${EXT_DIR}" && npm run package:source )
  local tgz
  tgz="$(ext_artifact '*-extension-source.tar.gz')"
  if [ -n "${tgz}" ]; then
    ok "sources → ${tgz}"
    built[extension-source]="${tgz}"
  else
    fail "source archive: tarball not found"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Execution
# ---------------------------------------------------------------------------
status=0
for t in "${targets[@]}"; do
  case "${t}" in
    linux)            build_linux             || status=1 ;;
    android)          build_android_apk android        || status=1 ;;
    android-debug)    build_android_apk android-debug  || status=1 ;;
    android-aab)      build_android_aab       || status=1 ;;
    deploy)           build_deploy            || status=1 ;;
    server)           build_server            || status=1 ;;
    admin)            build_admin             || status=1 ;;
    cli)              build_cli               || status=1 ;;
    extension)        build_extension         || status=1 ;;
    chrome)           build_extension_chrome  || status=1 ;;
    firefox)          build_extension_firefox || status=1 ;;
    extension-source) build_extension_source  || status=1 ;;
  esac
done

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
log "Summary"
if [ "${status}" -eq 0 ]; then
  for t in "${targets[@]}"; do
    printf '    \033[1;32m✓\033[0m %-16s %s\n' "${t}" "${built[$t]:-}"
  done
  ok "every requested build succeeded"
else
  fail "at least one build failed (see the errors above)"
fi

exit "${status}"
