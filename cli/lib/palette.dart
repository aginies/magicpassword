/// ANSI styling for the CLI, shared by the command output and the interactive
/// line editor.
library;

import 'dart:io';

/// ANSI styling, enabled only on a real terminal without `NO_COLOR`.
/// Secrets printed on stdout (passwords) are NEVER styled: copy-paste
/// safety first.
class Palette {
  const Palette({this.enabled = false});

  /// Enabled when stdout is a TTY and `NO_COLOR` is unset/empty.
  ///
  /// Uses [stdioType] rather than `stdout.hasTerminal`: the latter is
  /// unreliable on some Dart SDK builds (reports false on a real pty).
  factory Palette.fromEnvironment(Map<String, String> environment) {
    var isTty = false;
    try {
      isTty = stdioType(stdout) == StdioType.terminal;
    } on FileSystemException {
      isTty = false;
    }
    return Palette(
      enabled: isTty && environment['NO_COLOR']?.isNotEmpty != true,
    );
  }

  final bool enabled;

  String _wrap(String code, String text) =>
      enabled && text.isNotEmpty ? '\x1B[${code}m$text\x1B[0m' : text;

  String bold(String text) => _wrap('1', text);
  String dim(String text) => _wrap('2', text);
  String green(String text) => _wrap('32', text);
  String red(String text) => _wrap('31', text);
  String cyan(String text) => _wrap('36', text);
}