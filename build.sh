#!/usr/bin/env bash
#
# MagicPassword — multi-platform build (app) + server + extension.
#
# Builds: Flutter app (web, linux, android), sync server (standalone binary),
# browser extension (dist + Chrome/Firefox store packages + a source archive).
# Phone deployment: release APK installed over adb (`deploy`).
# Runner: sync server (port 8888) and the Flutter app (`run`).
#
# Usage:
#   ./build.sh                  # the app on all three platforms
#   ./build.sh all              # EVERYTHING: app + server + extension
#   ./build.sh web              # one target: web | linux | android | server |
#                               #   extension | chrome | firefox |
#                               #   extension-source | deploy
#   ./build.sh linux android    # several targets
#   ./build.sh extension        # extension: dist + Chrome .zip + Firefox .xpi + sources
#   ./build.sh chrome           # Chrome package only   → dist-artifacts/…-chrome.zip
#   ./build.sh firefox          # Firefox package only  → dist-artifacts/…-firefox.xpi
#   ./build.sh extension-source # clean source tarball  → …-extension-source.tar.gz
#   ./build.sh deploy           # release APK + install on a phone over adb
#   ./build.sh run server       # starts the sync server (port 8888)
#   ./build.sh run app          # runs the Flutter app
#   ./build.sh help             # prints this help
#
# Build artefacts land in app/build/<platform>/…, server/bin/… and
# extension/dist(-artifacts)/; a summary of the paths is printed at the end.

set -euo pipefail

# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="${SCRIPT_DIR}"
APP_DIR="${ROOT_DIR}/app"
SERVER_DIR="${ROOT_DIR}/server"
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
  targets=(web linux android)
fi

# "all" = app (3 platforms) + server + extension.
if printf '%s\n' "${targets[@]}" | grep -qx 'all'; then
  targets=(web linux android server extension)
fi

# Target validation.
for t in "${targets[@]}"; do
  case "${t}" in
    web|linux|android|server|extension|chrome|firefox|extension-source|deploy) : ;;
    *)
      echo "error: unknown target \"$t\" (values: web linux android server extension chrome firefox extension-source deploy all)" >&2
      exit 2
      ;;
  esac
done

# De-duplicate while keeping the order (e.g. "all web").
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
    web|linux|android|deploy) need_app=1 ;;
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
# Web build
# ---------------------------------------------------------------------------
build_web() {
  log "WEB build (release)"
  flutter build web --release
  local out="build/web"
  if [ -d "${out}" ]; then
    ok "web → ${APP_DIR}/${out}/"
    built[web]="${APP_DIR}/${out}/"
  else
    fail "web build: output not found"
    return 1
  fi
}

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
build_android() {
  require java "java not found (JDK required for the Android build)"
  if [ -z "${ANDROID_HOME:-}" ] && [ -z "${ANDROID_SDK_ROOT:-}" ]; then
    fail "ANDROID_HOME / ANDROID_SDK_ROOT unset (Android SDK required)"
    return 1
  fi

  log "ANDROID build (release: APK + AAB)"
  # APK (direct install) + AAB (store).
  flutter build apk --release
  flutter build appbundle --release
  local apk="build/app/outputs/flutter-apk/app-release.apk"
  local aab="build/app/outputs/bundle/release/app-release.aab"
  if [ -f "${apk}" ] && [ -f "${aab}" ]; then
    ok "android APK → ${APP_DIR}/${apk}"
    ok "android AAB → ${APP_DIR}/${aab}"
    built[android]="${APP_DIR}/${apk}"
  else
    fail "android build: artefacts not found"
    return 1
  fi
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
  log "EXTENSION build (dist + Chrome/Firefox packages + source archive)"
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
