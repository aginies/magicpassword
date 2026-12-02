# Linux fingerprint unlock via fprintd (D-Bus)

**Date:** 2026-12-02 · **rev 3** (deep implementation review)
**Scope:** `app/` (Flutter) — biometric unlock on Linux desktop
**Estimate:** ~1 day (backend ~4 h, UI/l10n ~2 h, tests/manual ~2 h)

## 0. Revision history

- **rev 1:** initial plan — assumed old `ClaimDevice`/`Verify` API, no web safety mechanism
- **rev 2:** corrected to fprintd 1.x API, added conditional-import web safety, documented polkit
  ordering quirk, found `VerifyStop` blocking behaviour, added l10n-generation flow
- **rev 3** (this one): added concrete code structure (files, classes, methods), D-Bus auth
  verified (EXTERNAL via SO_PEERCRED — any local user), signal-subscription lifecycle
  (AddMatch/RemoveMatch), Linux build already has libsecret via flutter_secure_storage,
  `ListEnrolledFingers` works without Claim (`STATE_ANYTIME`), complete error-mapping
  table, cancellation/cleanup ordering verified against fprintd source, test-table for
  the state machine

## 1. Why this is needed

`local_auth` 3.0.2 lists platforms: **Android, iOS, macOS, Windows** — no Linux. On Linux,
`canCheckBiometrics` throws `MissingPluginException` (caught by existing `try/catch` in
`unlock_screen.dart:47` and `settings_screen.dart:45`), so the biometric button never
shows. The app already builds for Linux desktop (`./build.sh linux`), supports unlocking
via `flutter_secure_storage` on Linux (libsecret + Secret Service over the session bus),
and has a full web+Android build matrix to preserve.

## 2. API — verified from source (fprintd 1.94.3)

All claims verified against the fprintd 1.94.3 tree (`src/net.reactivated.Fprint.{Manager,Device}.xml`,
`src/device.c`, `src/manager.c`, `src/fprintd.h`, `src/file_storage.c`, `data/*.policy.in`, `NEWS`).
Upstream GitLab is bot-protected; the FrameworkComputer mirror at the same version was checked.

### 2.1 Manager (`/net/reactivated/Fprint/Manager`, interface `net.reactivated.Fprint.Manager`)

```
GetDefaultDevice() → o     "→ device path, e.g. /net/reactivated/Fprint/Device/0"
GetDevices() → ao          "→ array of all device paths"

errors: NoSuchDevice (when no reader connected)
```

No polkit checks on Manager methods. Object paths built as `FPRINT_SERVICE_PATH "/Device/" device_index`
(`manager.c::get_device_path`).

### 2.2 Device (path from above, interface `net.reactivated.Fprint.Device`)

```
Claim(username: s)             — "" = calling user. Returns when device is open.
ListEnrolledFingers(username: s) → as  — STATE_ANYTIME (no Claim needed)
VerifyStart(finger_name: s)    — returns immediately; results via signals. "any" works.
VerifyStop()                   — blocks until action stops (~1 s grace period)
Release()                      — releases the claim
DeleteEnrolledFinger(s) / DeleteEnrolledFingers2() — phase 2 only

Signals:
  VerifyStatus(result: s, done: b)
  VerifyFingerSelected(finger_name: s)
  EnrollStatus(result: s, done: b)

Properties (read):
  name (s), scan-type (s: "press"|"swipe"), num-enroll-stages (i, -1 if not claimed),
  finger-present (b), finger-needed (b)
```

Status strings (`device.c::verify_result_to_name` + `report_verify_status`):
- `done = (error == NULL || error->domain != FP_DEVICE_RETRY)`
- terminal (done=true): `verify-match`, `verify-no-match`, `verify-unknown-error`,
  `verify-disconnected`
- non-terminal (done=false — just display hint, keep reading): `verify-retry-scan`,
  `verify-swipe-too-short`, `verify-finger-not-centered`, `verify-remove-and-retry`

### 2.3 polkit — the part that decides whether this feature works without a password dialog

Policy defaults (`data/net.reactivated.fprint.device.policy.in`):

| action | allow_any | allow_inactive | allow_active |
|---|---|---|---|
| `…device.verify` | no | no | **yes** |
| `…device.enroll` | no | no | **auth_self_keep** |
| `…device.setusername` | — | — | auth_admin_keep |

Per-method requirements (`device.c::get_permissions_for_invocation`):

| Method | Required permission flags |
|---|---|
| `Claim` | VERIFY \| ENROLL |
| `VerifyStart` | VERIFY |
| `ListEnrolledFingers` | VERIFY |
| `Release`, `VerifyStop`, `EnrollStop` | none |

`fprint_device_check_polkit_for_permissions` iterates flags **in numeric order and
returns on the first success**. The enum (`fprintd.h`):
```c
FPRINT_DEVICE_PERMISSION_VERIFY    = (1 << 0),  // nick=net.reactivated.fprint.device.verify
FPRINT_DEVICE_PERMISSION_ENROLL    = (1 << 1),  // nick=net.reactivated.fprint.device.enroll
FPRINT_DEVICE_PERMISSION_SETUSERNAME = (1 << 2),
```
**`Claim` is authorized by `verify` first (`1 < 2`) → `allow_active=yes` → no dialog.**

Two consequences:
1. In an **inactive session** (app run from TTY, or polkit doesn't recognise the session
   as active), `Claim` and `VerifyStart` fail with `PermissionDenied`. Map to a
   friendly message, not a crash.
2. In-app enrollment would trigger a password prompt (ENROLL = `auth_self_keep`, cached
   with `_keep`). One more concrete reason enrollment stays in the OS (§5).

Username handling: `_fprint_device_check_for_username` returns the caller's own name for
`""` without any `setusername` check → always pass `""`.

### 2.4 Robustness properties (free, from fprintd internals)

1. **Connection-loss auto-cleanup:** `_fprint_device_client_vanished` cancels the current
   action, unclaims the device, and cleans up when our D-Bus connection dies — even if
   the app crashes, the reader comes back to GDM/PAM automatically.
2. **`ListEnrolledFingers` works without Claim** — `get_claim_state_for_invocation`
   returns `STATE_ANYTIME`, and the authorization handler lets it through immediately
   (still polkit-checked, but no device claim needed).
3. **`"any"` finger** — `fprint_device_verify_start` handles it: one enrolled finger →
   that one; several + IDENTIFY capability → identify across all.

### 2.5 D-Bus auth — any local user can talk to the system bus

The system bus uses `EXTERNAL` authentication: the `dbus` package's `DBusAuthClient`
sends the hex-encoded UID (from FFI `getuid()` → UID in `/proc/…`), the D-Bus daemon
validates via `SO_PEERCRED`. No polkit, no password, works for any local user process.
The `dbus` package handles this transparently in `DBusClient.system()`.

Signal match rules: `DBusRemoteObjectSignalStream` resolves the well-known name
(`net.reactivated.Fprint`) → unique name via `getNameOwner`, then calls `AddMatch` on
the bus daemon. The `StreamController` is broadcast; `StreamSubscription.cancel()`
calls `RemoveMatch` and removes the stream from `_signalStreams`. We MUST cancel the
subscription to avoid leaking match rules.

## 3. Build-target reality

- `./build.sh {web, linux, android, server, extension, deploy}` — **web is a first-class
  target** (`app/build/web/main.dart.js` exists, 4.5 MB).
- The app already imports `dart:io` in 4 files — fine on web (stubs exist for
  `Platform.*`). But `package:dbus/dbus.dart` transitively imports `dart:io` AND
  `dart:ffi` **unconditionally** — this will break the web build if reachable.
- Linux build already has `flutter_secure_storage_linux` with `libsecret` via the
  auto-generated `flutter/generated_plugins.cmake` — the `-Wno-deprecated-literal-operator`
  flag in the app's `linux/CMakeLists.txt` confirms the plugin is active. No new native
  deps are needed (the `dbus` package is pure Dart).
- `l10n.yaml`: template = `app_fr.arb`, output = `lib/l10n/app_localizations*.dart`.
  Generated files are **committed** so the release build doesn't need a prior
  `flutter gen-l10n`. **Adding new keys → edit fr/en/de ARB files → run
  `flutter gen-l10n` from `app/` → commit the generated files.**
- SDK: `>=3.13.0 <4.0.0`; `dbus` 0.8.1 requires `>=3.0.0 <4.0.0` → compatible.
- The `dbus` package declares `platforms: linux, windows` (informative; it compiles on
  any io platform). `getuid` is conditionally exported (`getuid_stub.dart` when FFI is
  absent), so it compiles on macOS and Android too — but `DBusClient.system()` hardcodes
  the Unix socket path and would fail at runtime, safely behind our `Platform.isLinux`
  guard.

## 4. Architecture

### 4.1 File structure

```
app/lib/platform/                                   ← new directory
├── biometric_backend.dart                          ← abstract class + factory (conditional import)
├── local_auth_backend.dart                         ← wraps local_auth (current behaviour, unchanged logic)
└── fprintd/
    ├── fprintd_backend.dart                        ← Linux backend
    ├── fprintd_client.dart                         ← interface (test seam)
    ├── fprintd_client_real.dart                    ← real impl (package:dbus)
    └── fprintd_backend_web.dart                    ← web stub (compiled on non-io platforms)

app/pubspec.yaml                                     ← + dbus: ^0.8.1
```

### 4.2 Conditional import (compile-time, web-safe)

`biometric_backend.dart`:
```dart
import 'dart:io' show Platform;

import 'local_auth_backend.dart';
import 'fprintd/fprintd_backend_web.dart'              // non-io fallback
    if (dart.library.io) 'fprintd/fprintd_backend.dart'; // io platforms

Future<BiometricBackend> createBiometricBackend() async {
  if (Platform.isLinux) {
    final linux = FprintdBackend();
    // availability() is called separately — factory just constructs.
    return linux;
  }
  return LocalAuthBackend();
}
```

- `dart.library.io` is a compile-time constant: `true` on Linux/macOS/Windows/Android,
  `false` on web. The web compiler loads `fprintd_backend_web.dart` (never touches
  `package:dbus`); the io compilers load `fprintd_backend.dart` (imports `package:dbus`,
  but `Platform.isLinux` guards the actual D-Bus calls at runtime).
- On non-Linux io (macOS, Windows, Android): `fprintd_backend.dart` IS compiled and
  `package:dbus` IS linked, but `Platform.isLinux` returns false so `LocalAuthBackend`
  is used. The dead-code path containing D-Bus calls is never hit.

### 4.3 Abstraction classes

```dart
enum BiometricAvailability { unavailable, notEnrolled, ready }

/// Hints for VerifyStatus non-terminal states (finger placement guidance).
/// Strings come from l10n; the backend passes them to the caller's onHint callback.
///
/// State machine: while the caller is awaiting authenticate(), non-terminal
/// VerifyStatus strings flow through onHint (UI: update the status text).
/// The terminal state resolves the BiometricResult returned by authenticate().
enum BiometricResult {
  success,     // fprintd verify-match
  noMatch,     // fprintd verify-no-match
  busy,        // fprintd AlreadyInUse
  denied,      // fprintd PermissionDenied (inactive session)
  deviceError, // fprintd verify-unknown-error / verify-disconnected / Internal
  cancelled,   // user cancel, timeout, or local_auth returned false
}
abstract class BiometricBackend {
  /// Check whether biometric unlock is usable.
  /// - [unavailable]  → no hardware, no fprintd, polkit denied, or error
  /// - [notEnrolled]  → hardware present but no fingerprints registered (Linux only)
  /// - [ready]        → can authenticate
  Future<BiometricAvailability> availability();

  /// Start authentication, blocking until the terminal result.
  /// [onHint] receives non-terminal status strings for display (finger placement).
  /// Returns [BiometricResult.success] if a finger matched, or a specific
  /// failure code otherwise (see the error-mapping table in §6).
  Future<BiometricResult> authenticate({void Function(String hint)? onHint});

  /// Cancel an in-flight authenticate(), releasing the reader immediately.
  /// Idempotent; safe to call even if authenticating or never started.
  void cancel();

  /// The button should be shown even when notEnrolled, so the user can see
  /// the enrollment hint. Returns true always.
  bool get wantsUnlockButton => true;
}

// LocalAuthBackend: wraps local_auth (unchanged behaviour for Android/iOS/macOS/Windows)
// - availability(): delegate to LocalAuthentication.canCheckBiometrics
// - authenticate(): delegate to la.authenticate()
// - cancel(): no-op (local_auth is modal/blocking, handled by widget dispose)
// - wantsUnlockButton: true

// FprintdBackend: Linux fprintd via FprintdClient
// - availability(): GetDefaultDevice → ListEnrolledFingers → ready/notEnrolled/unavailable
// - authenticate(): Claim → VerifyStart("any") → wait for VerifyStatus terminal
// - cancel(): set a Completer, which triggers VerifyStop + Release + close
// - wantsUnlockButton: true (shows even when notEnrolled)
```

### 4.4 FprintdClient interface (test seam)

```dart
/// Thin wrapper around the D-Bus calls used by FprintdBackend.
/// Real impl = package:dbus; fake impl = unit tests.
abstract class FprintdClient {
  /// Get the default device path, or null if no reader.
  Future<String?> getDefaultDevice();

  /// List enrolled fingers for the current user. Throws NoEnrolledPrints.
  Future<List<String>> listEnrolledFingers(String devicePath);

  /// Get the scan type: "press" or "swipe".
  Future<String> getScanType(String devicePath);

  /// Claim the device for the calling user.
  Future<void> claim(String devicePath);

  /// Start verification with "any" finger.
  Future<void> verifyStart(String devicePath);

  /// Stop verification (call after a terminal status).
  Future<void> verifyStop(String devicePath);

  /// Release the device claim.
  Future<void> release(String devicePath);

  /// Stream of (result: String, done: bool) signals from the device.
  Stream<(String, bool)> verifyStatusStream(String devicePath);

  /// Close the D-Bus connection.
  Future<void> close();
}
```

**Real implementation** (`fprintd_client_real.dart`):
- Owns a `DBusClient.system()` in `_client`; creates `DBusRemoteObject` wrappers.
- `getDefaultDevice()`: calls `manager.callMethod('net.reactivated.Fprint.Manager', 'GetDefaultDevice', [], replySignature: DBusSignature('o'))`; returns the path string or null on `NoSuchDevice`.
- `listEnrolledFingers(devicePath)`: calls `device.callMethod('net.reactivated.Fprint.Device', 'ListEnrolledFingers', [DBusString('')], replySignature: DBusSignature('as'))`; returns the string array.
- `getScanType(devicePath)`: calls `device.getProperty('net.reactivated.Fprint.Device', 'scan-type', signature: DBusSignature('s'))`; returns `"press"` or `"swipe"`.
- `claim(devicePath)`: calls `device.callMethod('net.reactivated.Fprint.Device', 'Claim', [DBusString('')])`.
- `verifyStart(devicePath)`: calls `device.callMethod('net.reactivated.Fprint.Device', 'VerifyStart', [DBusString('any')])`.
- `verifyStop(devicePath)`: calls `device.callMethod('net.reactivated.Fprint.Device', 'VerifyStop', [])`; catches `NoActionInProgress` (the signal may have terminated it already).
- `release(devicePath)`: calls `device.callMethod('net.reactivated.Fprint.Device', 'Release', [])`.
- `verifyStatusStream(devicePath)`: creates `DBusRemoteObjectSignalStream(object: device, interface: 'net.reactivated.Fprint.Device', name: 'VerifyStatus', signature: DBusSignature('sb'))` and maps each `DBusSignal` to `(values[0].asString(), values[1].asBoolean())`.
- `close()`: `await _client.close()`.

All methods catch `DBusMethodResponseException` and re-throw with `errorName` preserved, catch `DBusServiceUnknownException` (fprintd not installed) and re-throw, catch `DBusClosedException` (connection lost mid-operation) and re-throw.

### 4.5 FprintdBackend verify state machine

```
availability():
  client = FprintdClientReal()
  path = client.getDefaultDevice()          → null/NoSuchDevice ⇒ unavailable
  fingers = client.listEnrolledFingers(path) → NoEnrolledPrints ⇒ notEnrolled
                                                empty list ⇒ notEnrolled (shouldn't happen)
  scanType = client.getScanType(path)        // cached for onHint wording
  client.close()
  ⇒ ready
  (Any D-Bus error → unavailable)

authenticate(onHint):
  client = FprintdClientReal()
  path = client.getDefaultDevice()           → null ⇒ throw (unavailable)
  signalSub = client.verifyStatusStream(path).listen(…)  // STEP 1: subscribe FIRST
  claimed = false; verifyStarted = false; _cancelCompleter = Completer<void>()
  try {
    client.claim(path)                       // STEP 2: claim
    claimed = true
    client.verifyStart(path)                 // STEP 3: start verify
    verifyStarted = true                     // ignore signals received before this point
    result = await _waitForResult(onHint)    // STEP 4: await terminal status (see below)
    return result == 'verify-match'
  } finally {
    signalSub.cancel()                       // RemoveMatch on the bus
    if (verifyStarted) {
      await client.verifyStop(path)          // ~1 s; fire-and-forget, swallow errors
    }
    if (claimed) {
      await client.release(path)
    }
    await client.close()
    _cancelCompleter.complete()
  }

_waitForResult(onHint):
  race against:
    - _cancelCompleter.future (user called cancel()) → return 'verify-no-match'
    - _timeout future (Timer, 60 s) → return 'verify-no-match'
    - signalStream events:
      if !verifyStarted: ignore (was from a prior claim or other client)
      onHint(result) for non-terminal statuses
      on terminal: return result

cancel():
  _cancelCompleter.complete() if not already completed
  (the finally block in authenticate() handles cleanup)
```

Key implementation details:
- **Signal-before-start race**: subscribe to `VerifyStatus` **before** `VerifyStart`.
  Track a `_verifyStarted` boolean; any signal arriving before `VerifyStart` returns is
  discarded. Same pattern as swaylock-fprintd.
- **Signal order**: fprintd emits `VerifyStatus("verify-match", true)` and then the
  next `VerifyStatus("verify-match", true)` is blocked by `session->verify_status_reported`
  so we get each terminal status at most once.
- **Cancellation**: `CancelableOperation` from `package:async` or a hand-rolled
  `Completer` + `Timer`. The `cancel()` method triggers the cleanup via the
  `_cancelCompleter`.
- **`VerifyStop` blocking**: fprintd waits `VERIFY_STOP_DEVICE_WAIT = 1` second so the
  real result wins. We call `VerifyStop` in the `finally` block — it blocks, but since
  `authenticate()` is already resolved by then, it's effectively fire-and-forget from the
  UI's point of view. The `Release()` and `close()` follow naturally.
- **Timeout**: 60-second `Timer`; on fire, it completes the `_cancelCompleter` so the
  same cleanup runs.
- **`_cancelCompleter` singleton**: only one verify in flight at a time (per backend
  instance). cancel() is idempotent.

### 4.6 Error mapping

All D-Bus errors caught and mapped:

| Source | Condition | BiometricAvailability | authenticate() result | UI message key |
|---|---|---|---|---|
| GetDefaultDevice | NoSuchDevice | unavailable | — | `fprintNoDevice` |
| GetDefaultDevice | DBusServiceUnknownException (no fprintd) | unavailable | — | `fprintNoDevice` |
| ListEnrolledFingers | NoEnrolledPrints | notEnrolled | — | `fprintNotEnrolled` |
| Claim | AlreadyInUse | — | false | `fprintBusy` |
| Claim/VerifyStart | PermissionDenied | unavailable¹ | — | `fprintDenied` |
| any call | DBusClosedException | unavailable | false | generic error |
| any call | DBusMethodResponseException (other) | unavailable | false | generic error |
| VerifyStatus | verify-no-match | — | false | `fprintNoMatch` |
| VerifyStatus | verify-unknown-error / verify-disconnected | — | false | `fprintDeviceError` |
| VerifyStatus | non-terminal (see §2.2) | — | keep waiting | onHint(status) |
| timeout | Timer elapsed | — | false | generic error |
| cancel() | user dismissed | — | false | — |

¹ `PermissionDenied` from `Claim` or `ListEnrolledFingers` should also set `unavailable`
  so the biometric toggle greys out properly. The inactive-session case is a genuine
  `unavailable` from the user's perspective.

### 4.7 UI integration

**`unlock_screen.dart`** (current state → after refactor):
- Replace `LocalAuthentication` + `Platform.isWindows` logic with `BiometricBackend`:
  ```dart
  final _biometric = createBiometricBackend(); // in initState or via Provider

  Future<void> _biometricUnlock() async {
    setState(() { _busy = true; _error = null; });
    try {
      final ok = await _biometric.authenticate(
        onHint: (hint) => setState(() => _error = hint),
      );
      if (!ok) {
        setState(() => _error = l10n.biometricDenied);
        return;
      }
      // same flow: read master password → unlock vault
      final stored = await _storage.read(key: 'master_password');
      await vault.unlock(stored!);
    } on Exception catch (e) {
      setState(() => _error = e.toString());
    } finally {
      setState(() => _busy = false);
    }
  }
  ```
- The `onHint` callback writes to `_error` (reusing the existing error display line).
  Non-terminal statuses like "Place your finger on the reader" appear as feedback.
- **When `notEnrolled`**: the biometric button still appears (because `wantsUnlockButton`
  is true), but with a secondary style. Tapping it opens `_showEnrollHintDialog()`, an
  `AlertDialog` with:
  - Title: "Fingerprint not set up"
  - Body: localized text listing: GNOME path, KDE path, `fprintd-enroll`
  - Actions: "Re-check" (re-runs `_checkBiometric()`) + "Close"
- On widget dispose: `_biometric.cancel()`.

**`settings_screen.dart`** (current state → after refactor):
- Replace the `LocalAuthentication` check in `_checkBiometric()` with
  `createBiometricBackend().availability()`:
  ```dart
  Future<void> _checkBiometric() async {
    try {
      final backend = createBiometricBackend();
      final avail = await backend.availability();
      if (mounted) setState(() => _biometricAvailable = avail == BiometricAvailability.ready);
    } catch (_) {
      if (mounted) setState(() => _biometricAvailable = false);
    }
  }
  ```
- The toggle subtitle already shows different text based on `_biometricAvailable`. On
  Linux with `notEnrolled`, the subtitle shows `fprintNotEnrolled` and the toggle remains
  enabled (the user can enable it now; it'll work once they enroll).
- **Only `ready` enables the toggle** — `notEnrolled` keeps the toggle greyed but shows
  the explanatory text.

### 4.8 l10n — new ARB keys

Template is `app_fr.arb` → add keys there first; copy to `app_en.arb` + `app_de.arb`;
run `flutter gen-l10n` from `app/`; commit the regenerated `app_localizations*.dart`.

New keys:

| Key | fr (template) | en | purpose |
|---|---|---|---|
| `fprintNoDevice` | "Aucun lecteur d'empreintes détecté." | "No fingerprint reader detected." | `unavailable` subtitle |
| `fprintNotEnrolled` | "Aucune empreinte enregistrée." | "No fingerprint enrolled." | `notEnrolled` subtitle |
| `fprintBusy` | "Lecteur d'empreintes occupé." | "Fingerprint reader is busy." | `AlreadyInUse` |
| `fprintDenied` | "Accès au lecteur refusé." | "Access to fingerprint reader denied." | `PermissionDenied` |
| `fprintNoMatch` | "Empreinte non reconnue." | "Fingerprint not recognized." | `verify-no-match` |
| `fprintDeviceError` | "Erreur du lecteur d'empreintes." | "Fingerprint reader error." | `verify-unknown-error` |
| `fprintPlacingFinger` | "Placez votre doigt sur le lecteur…" | "Place your finger on the reader…" | onHint (initial) |
| `fprintRetryScan` | "Veuillez réessayer." | "Please try again." | onHint |
| `fprintSwipeTooShort` | "Balayage trop court, réessayez." | "Swipe too short, try again." | onHint |
| `fprintNotCentered` | "Doigt mal centré, réessayez." | "Finger not centered, try again." | onHint |
| `fprintRemoveAndRetry` | "Retirez votre doigt et réessayez." | "Remove your finger and try again." | onHint |
| `fprintEnrollHint` | "Enregistrez une empreinte dans les paramètres système." | "Enroll a fingerprint in your system settings." | dialog title |
| `fprintEnrollWhere` | "GNOME : Paramètres → Système → Utilisateurs → Empreinte\nKDE : Configuration du système → Empreinte digitale\nou en terminal : fprintd-enroll [-f doigt]" | "GNOME: Settings → System → Users → Fingerprint\nKDE: System Settings → Fingerprint\nor in a terminal: fprintd-enroll [-f finger]" | dialog body |
| `fprintRecheck` | "Revérifier" | "Re-check" | dialog button |

### 4.9 pubspec change

```yaml
# app/pubspec.yaml — add under dependencies:
dbus: ^0.8.1
```

No Linux build-system changes needed (pure Dart dependency, no native code).

## 5. Enrollment decision (unchanged)

**v1 = OS enrollment only.** The app checks enrollment with `ListEnrolledFingers` and
shows a hint when empty. In-app enrollment would need:
1. A polkit password prompt (`enroll` = `auth_self_keep`)
2. Explicit finger selection (10 choices, no `"any"`)
3. A multi-touch progress UI (`EnrollStatus` + `num-enroll-stages`, 4–8 touches)
4. Handling `enroll-duplicate`, `enroll-data-full`, `enroll-disconnected`

All for zero isolation gain (prints are per-user, system-wide, root-owned in
`/var/lib/fprint/<user>/<driver>/<device_id>/<finger>`). The backend keeps
claim/release primitives, so in-app enrollment is an additive phase-2 feature.

## 6. Testing

### 6.1 Unit tests (no hardware — `FprintdClient` fake)

| Scenario | Expected outcome |
|---|---|
| `GetDefaultDevice` returns path, `ListEnrolledFingers` returns `['right-index-finger']` | availability = ready |
| `GetDefaultDevice` throws `NoSuchDevice` | availability = unavailable |
| `ListEnrolledFingers` throws `NoEnrolledPrints` | availability = notEnrolled |
| `Claim` throws `AlreadyInUse` | authenticate returns false |
| `Claim` throws `PermissionDenied` | authenticate returns false |
| Signal `("verify-retry-scan", false)` | onHint called, keeps waiting |
| Signal `("verify-finger-not-centered", false)` | onHint called, keeps waiting |
| Signal `("verify-match", true)` | authenticate returns true |
| Signal `("verify-no-match", true)` | authenticate returns false |
| Signal `("verify-unknown-error", true)` | authenticate returns false |
| Signal arriving before `VerifyStart` returns | ignored, doesn't resolve |
| cancel() called mid-wait | authenticate returns false, cleanup ran |
| timeout after 60 s | authenticate returns false, cleanup ran |
| `VerifyStop` + `Release` + `close` called on every terminal path | verify via fake recording |
| `VerifyStop` throws `NoActionInProgress` | swallowed, `Release` still called |

### 6.2 Manual testing (Linux + fprintd + reader)

| # | Scenario | Expected |
|---|---|---|
| 1 | fprintd not installed | `unavailable`, no crash, toggle greyed |
| 2 | fprintd installed, no reader | `unavailable`, subtitle shows `fprintNoDevice` |
| 3 | reader connected, no fingers enrolled | `notEnrolled`, button shown, dialog opens, Re-check works |
| 4 | enroll via `fprintd-enroll` (right index), enable biometric in settings | unlock with that finger, no password prompt |
| 5 | touch the wrong finger | `fprintNoMatch`, retry possible |
| 6 | lock screen (GDM) holding the reader, then launch app and try | `fprintBusy` |
| 7 | start unlock, unplug the USB reader mid-touch | `fprintDeviceError`, clean state |
| 8 | leave the reader idle > 60 s during unlock | timeout, clean state, reader usable by OS afterwards |
| 9 | `./build.sh web` | compiles successfully, web biometric still works via local_auth |
| 10 | `./build.sh android` | compiles, Android biometric unaffected |
| 11 | `./build.sh linux` | compiles, Linux build links fine (no new native deps) |

## 7. Milestones

| # | Task | Est. | Files |
|---|---|---|---|
| 1 | `dbus` dep + abstraction + conditional import + `local_auth` refactor (UI unchanged) | 2 h | `pubspec.yaml`, `biometric_backend.dart`, `local_auth_backend.dart`, `fprintd_backend_web.dart` |
| 2 | `FprintdClient` + real impl + `FprintdBackend` state machine + error mapping + cancel/timeout | 3–4 h | `fprintd_client.dart`, `fprintd_client_real.dart`, `fprintd_backend.dart` |
| 3 | ARB l10n de/en/fr + `flutter gen-l10n` + commit generated files | 1 h | `app_fr.arb`, `app_en.arb`, `app_de.arb`, generated `app_localizations*.dart` |
| 4 | UI: unlock screen + settings screen + enroll-hint dialog | 1.5 h | `unlock_screen.dart`, `settings_screen.dart` |
| 5 | Unit tests + manual pass + build check (web/linux/android) | 2 h | test file + real hardware |

## 8. Risks

- **Sensor coverage** is a libfprint driver issue — unsupported USB IDs simply don't
  show in `GetDevices` → `unavailable`. Nothing fixable app-side.
- **Inactive session** → `PermissionDenied` on Claim + VerifyStart. Handled as
  `unavailable` with a message.
- **fprintd 2.0** planned changes (interactive auth only on request) — we never request
  interactive auth, and the Claim/VerifyStart core is stable. Backend D-Bus layer is
  isolated for a localized fix.
- **`VerifyStop` blocks 1 s** — it's in the `finally` block, after the `authenticate()`
  `Future` has already resolved from the signal. The UI doesn't wait for it.
- **Multiple readers** — we always use `GetDefaultDevice()`. Multi-device selection is
  out of scope; the default device is what GDM/PAM use.
- **`flutter_secure_storage` on Linux** requires `libsecret` and a Secret Service — this
  is already a hard requirement of the app, independent of this feature.

## 9. Sources

- `local_auth` platforms (no Linux): https://pub.dev/packages/local_auth
- `dbus` 0.8.1 source (`dbus_client.dart`, `dbus_remote_object.dart`, `dbus_method_response.dart`,
  `dbus_match_rule.dart`, `dbus_auth_client.dart`, `getuid.dart`, `example/signals.dart`):
  https://pub.dev/packages/dbus · https://github.com/canonical/dbus.dart
- fprintd 1.94.3 source — interface XMLs, `device.c`, `manager.c`, `fprintd.h`,
  `file_storage.c`, `data/net.reactivated.fprint.device.policy.in`, `NEWS`:
  https://github.com/FrameworkComputer/fprintd (upstream GitLab mirror; upstream
  `gitlab.freedesktop.org/liveview/fprintd` is bot-protected)
- fprintd-enroll(1) man page (Debian 1.94.5): https://manpages.debian.org/testing/fprintd/fprintd-enroll.1.en.html
- ArchWiki Fprint (PAM/login, CVE-2024-37408): https://wiki.archlinux.org/title/Fprint
- Real-world fprintd D-Bus client (Claim→VerifyStart→VerifyStatus, signal-before-start race,
  status strings): https://github.com/SL-RU/swaylock-fprintd (`fingerprint/fingerprint.c`)
- `flutter_secure_storage` 11.2.0 Linux requirements (libsecret + Secret Service):
  https://pub.dev/packages/flutter_secure_storage
- GNOME fingerprint enrollment UI: https://help.gnome.org/gnome-help/session-fingerprint.html
- Rust fprintd replacement (D-Bus layout, matching signal strings, `VerifyFingerSelected`,
  GDM/PAM integration): https://www.prawesh.site/blog/rust-userspace-fingerprint-driver
- Dart conditional imports for platform backends (`if (dart.library.io)`):
  https://github.com/dart-lang/language/issues/2235