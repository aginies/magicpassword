import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Guards the MSVC workaround in `windows/CMakeLists.txt`.
///
/// `local_auth_windows` (and possibly other plugins) still compile with
/// `/await`, which pulls in `<experimental/coroutine>`. MSVC 14.52 — shipped
/// with the Visual Studio 18 runner — turns that header into a hard error
/// (STL1011) unless `_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS` is
/// defined, which broke `flutter build windows` in CI. The definition has to
/// be applied *after* `include(flutter/generated_plugins.cmake)`, where the
/// `${plugin}_plugin` targets exist.
void main() {
  late String cmake;

  setUpAll(() {
    final file = File('windows/CMakeLists.txt');
    expect(
      file.existsSync(),
      isTrue,
      reason: 'windows/CMakeLists.txt must exist in the app package',
    );
    cmake = file.readAsStringSync();
  });

  test('silences the MSVC <experimental/coroutine> deprecation', () {
    expect(
      cmake,
      contains('_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS'),
      reason: 'MSVC 14.52+ refuses <experimental/coroutine> without it',
    );
  });

  test('applies it to every plugin target, after plugins are added', () {
    final include = cmake.indexOf('include(flutter/generated_plugins.cmake)');
    final definition = cmake.indexOf(
      'target_compile_definitions(\${plugin}_plugin PRIVATE',
    );
    expect(
      include,
      isNonNegative,
      reason: 'the generated plugin rules must be included',
    );
    expect(
      definition,
      isNonNegative,
      reason: 'the definition must be a target_compile_definitions call',
    );
    expect(
      definition,
      greaterThan(include),
      reason: 'the plugin targets only exist after the include',
    );

    // The loop must iterate the plugin list, not a hard-coded target.
    final loop = cmake.substring(include, definition);
    expect(loop, contains('foreach(plugin IN LISTS FLUTTER_PLUGIN_LIST)'));
  });
}
