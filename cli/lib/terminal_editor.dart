/// Raw-mode line editing with TAB completion, for `mpvault shell`.
///
/// # Why this exists
///
/// `mpvault completion <bash|zsh|fish>` writes a script for the *outer*
/// shell, and it can only ever complete command names and file paths: the
/// vault is still locked at that point, so entry titles are unknowable.
///
/// Inside `mpvault shell` the vault is **already unlocked** — titles are
/// completable there. That is the whole point of this file.
///
/// # Structure
///
/// The interesting parts are deliberately free of `dart:io`:
///
/// * [LineState] — the edit buffer (code points + cursor);
/// * [KeyDecoder] — bytes → [Key] (control codes, CSI sequences, UTF-8);
/// * [complete] helpers — longest common prefix, cycling.
///
/// Only [TerminalLineEditor] and [StdinConsole] touch the terminal, so the
/// editing behaviour is unit-tested from a plain `dart test` run (no pty).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'palette.dart';

/// Candidates for the word being completed, given the line typed so far.
typedef Completions = List<String> Function(String input);

/// A control key (as opposed to printable text).
enum ControlKey {
  enter,
  backspace,
  deleteForward,
  tab,
  left,
  right,
  up,
  down,
  home,
  end,
  clearLine,
  deleteWord,
}

/// One decoded key stroke: either printable [text] or a [ControlKey].
sealed class Key {
  const Key();
}

/// Printable input (one code point).
final class KeyText extends Key {
  const KeyText(this.text);
  final String text;

  @override
  bool operator ==(Object other) => other is KeyText && other.text == text;

  @override
  int get hashCode => Object.hash('KeyText', text);

  @override
  String toString() => 'KeyText($text)';
}

/// A control key.
final class KeyControl extends Key {
  const KeyControl(this.control);
  final ControlKey control;

  @override
  bool operator ==(Object other) =>
      other is KeyControl && other.control == control;

  @override
  int get hashCode => Object.hash('KeyControl', control);

  @override
  String toString() => 'KeyControl(${control.name})';
}

/// Decodes terminal bytes into [Key]s.
///
/// Kept as an explicit object because a chunk may hold **any number** of
/// strokes — a pty delivers one key per read when a human types, but a
/// piped or replayed stream can deliver hundreds of bytes at once, and an
/// escape sequence may straddle two chunks. [feed] therefore retains an
/// incomplete tail instead of guessing.
class KeyDecoder {
  final List<int> _pending = <int>[];

  /// Parses [bytes], returning the strokes completed so far.
  ///
  /// A trailing incomplete escape sequence or UTF-8 sequence is kept for the
  /// next [feed]; a byte that can never start a valid sequence is dropped.
  List<Key> feed(List<int> bytes) {
    _pending.addAll(bytes);
    final keys = <Key>[];
    while (_pending.isNotEmpty) {
      final b = _pending[0];

      // Escape / CSI sequence: ESC [ <params> <final 0x40..0x7E>.
      if (b == 0x1B) {
        if (_pending.length == 1) break; // need the next byte
        if (_pending[1] != 0x5B && _pending[1] != 0x4F) {
          _pending.removeAt(0); // bare ESC or Alt-x: not handled, drop
          continue;
        }
        var i = 2;
        while (i < _pending.length &&
            _pending[i] >= 0x20 &&
            _pending[i] <= 0x3F) {
          i++; // parameter / intermediate bytes
        }
        if (i >= _pending.length) break; // final byte not here yet
        // [i] IS the final byte: the body passed to _csiKey includes it.
        final control = _csiKey(_pending.sublist(2, i + 1));
        _pending.removeRange(0, i + 1);
        if (control != null) keys.add(KeyControl(control));
        continue;
      }

      if (b == 0x0D || b == 0x0A) {
        // In raw mode Enter sends CR; cooked mode (and ICRNL) sends LF.
        _pending.removeAt(0);
        keys.add(const KeyControl(ControlKey.enter));
        continue;
      }
      if (b == 0x09) {
        _pending.removeAt(0);
        keys.add(const KeyControl(ControlKey.tab));
        continue;
      }
      if (b == 0x7F || b == 0x08) {
        _pending.removeAt(0);
        keys.add(const KeyControl(ControlKey.backspace));
        continue;
      }
      if (b == 0x04) {
        // Ctrl-D: delete forward mid-line (EOF is handled by the caller on
        // an empty buffer).
        _pending.removeAt(0);
        keys.add(const KeyControl(ControlKey.deleteForward));
        continue;
      }
      if (b == 0x15) {
        // Ctrl-U: erase the whole line.
        _pending.removeAt(0);
        keys.add(const KeyControl(ControlKey.clearLine));
        continue;
      }
      if (b == 0x01) {
        _pending.removeAt(0);
        keys.add(const KeyControl(ControlKey.home));
        continue;
      }
      if (b == 0x05) {
        _pending.removeAt(0);
        keys.add(const KeyControl(ControlKey.end));
        continue;
      }
      if (b == 0x17) {
        // Ctrl-W: delete the previous word.
        _pending.removeAt(0);
        keys.add(const KeyControl(ControlKey.deleteWord));
        continue;
      }
      if (b < 0x20) {
        _pending.removeAt(0); // other control codes: ignore
        continue;
      }

      final width = _utf8Width(b);
      if (_pending.length < width) break; // sequence still arriving
      keys.add(KeyText(
        utf8.decode(_pending.sublist(0, width), allowMalformed: true),
      ));
      _pending.removeRange(0, width);
    }
    return keys;
  }

  /// Number of bytes in the UTF-8 sequence led by [b] (1 for a stray
  /// continuation or invalid lead byte, which is then passed through).
  static int _utf8Width(int b) {
    if (b < 0x80) return 1;
    if (b >= 0xC2 && b <= 0xDF) return 2;
    if (b >= 0xE0 && b <= 0xEF) return 3;
    if (b >= 0xF0 && b <= 0xF4) return 4;
    return 1;
  }

  /// Maps the body of a CSI sequence to a key, ignoring unknown ones.
  static ControlKey? _csiKey(List<int> body) {
    if (body.isEmpty) return null;
    final last = body.last;
    // Shift-Tab is CSI Z (or CSI <params> Z).
    if (last == 0x5A) return ControlKey.tab;
    if (body.length == 1) {
      switch (last) {
        case 0x41:
          return ControlKey.up;
        case 0x42:
          return ControlKey.down;
        case 0x43:
          return ControlKey.right;
        case 0x44:
          return ControlKey.left;
        case 0x48:
          return ControlKey.home;
        case 0x46:
          return ControlKey.end;
        case 0x33: // ESC [ 3 ~ : Delete
          return ControlKey.deleteForward;
      }
    }
    // Numeric forms: ESC [ 3 ~ (Delete), ESC [ 1|7 ~ (Home), ESC [ 4|8 ~ (End).
    final text = String.fromCharCodes(body);
    if (text.endsWith('~')) {
      final n = text.substring(0, text.length - 1);
      if (n == '3') return ControlKey.deleteForward;
      if (n == '1' || n == '7') return ControlKey.home;
      if (n == '4' || n == '8') return ControlKey.end;
    }
    return null;
  }
}

/// The edit buffer: code points plus a cursor.
///
/// Stored as **code points**, not UTF-16 units, so a title containing an
/// emoji or a CJK character moves the cursor one glyph per press instead of
/// splitting a surrogate pair.
class LineState {
  LineState([String initial = '']) {
    insert(initial);
  }

  final List<String> _chars = <String>[];
  int _cursor = 0;

  String get text => _chars.join();
  int get cursor => _cursor;
  bool get isEmpty => _chars.isEmpty;

  /// The word under the cursor: everything after the last space.
  String get currentWord {
    var start = _cursor;
    while (start > 0 && _chars[start - 1] != ' ') {
      start--;
    }
    return _chars.sublist(start, _cursor).join();
  }

  /// Everything typed **before** the cursor — what [Completions] receives.
  String get prefix => _chars.sublist(0, _cursor).join();

  void insert(String s) {
    for (final cp in s.runes) {
      _chars.insert(_cursor, String.fromCharCode(cp));
      _cursor++;
    }
  }

  /// Inserts [s] over the word under the cursor (TAB completion).
  void replaceCurrentWord(String s) {
    final start = _cursor - currentWord.length;
    _chars.removeRange(start, _cursor);
    // The cursor must follow the removed range, or [insert] would write past
    // the end of the buffer.
    _cursor = start;
    insert(s);
  }

  bool backspace() {
    if (_cursor == 0) return false;
    _chars.removeAt(_cursor - 1);
    _cursor--;
    return true;
  }

  bool deleteForward() {
    if (_cursor >= _chars.length) return false;
    _chars.removeAt(_cursor);
    return true;
  }

  /// Deletes the previous whitespace-delimited word (Ctrl-W).
  bool deleteWord() {
    var end = _cursor;
    while (end > 0 && _chars[end - 1] == ' ') {
      end--;
    }
    var start = end;
    while (start > 0 && _chars[start - 1] != ' ') {
      start--;
    }
    if (start == end && end == _cursor) return false;
    _chars.removeRange(start, end);
    _cursor = start;
    return true;
  }

  void moveLeft() {
    if (_cursor == 0) return;
    _cursor--;
  }

  void moveRight() {
    if (_cursor < _chars.length) _cursor++;
  }

  void moveToStart() => _cursor = 0;

  void moveToEnd() => _cursor = _chars.length;

  void clear() {
    _chars.clear();
    _cursor = 0;
  }
}

/// Longest common prefix of [values], ignoring an empty list.
String longestCommonPrefix(List<String> values) {
  if (values.isEmpty) return '';
  var prefix = values.first;
  for (final v in values.skip(1)) {
    var i = 0;
    while (i < prefix.length && i < v.length && prefix[i] == v[i]) {
      i++;
    }
    prefix = prefix.substring(0, i);
    if (prefix.isEmpty) return '';
  }
  return prefix;
}

/// Reads one line, completing it on TAB. Returns `null` at EOF.
abstract interface class LineEditor {
  /// Reads one command line. [complete] supplies the candidates for the word
  /// before the cursor.
  ///
  /// Implementations borrow their input rather than owning it: releasing the
  /// terminal is the caller's job (see `StdinConsole.cancel`).
  Future<String?> read(Completions complete);
}

/// Terminal mode control.
///
/// Injected so [TerminalLineEditor] can be exercised without a tty: the
/// editing behaviour is the interesting part and it does not need a real
/// terminal to be tested.
abstract interface class TerminalModes {
  /// `true` when raw editing is possible (a terminal), `false` otherwise.
  bool get rawAvailable;

  set lineMode(bool on);
  set echoMode(bool on);
}

/// [TerminalModes] backed by `dart:io`.
class IoTerminalModes implements TerminalModes {
  const IoTerminalModes();

  @override
  bool get rawAvailable {
    // Reading lineMode throws StdinException on a non-terminal. Note
    // `stdin.hasTerminal` is NOT a usable probe: it reports `true` for a
    // pipe on this SDK build (verified).
    try {
      return stdin.lineMode;
    } on StdinException {
      return false;
    }
  }

  @override
  set lineMode(bool on) => stdin.lineMode = on;

  @override
  set echoMode(bool on) => stdin.echoMode = on;
}

/// Owns the single subscription on stdin.
///
/// stdin is single-subscription and is shared by the master password and the
/// shell, so exactly one object may listen to it. This is that object: it
/// serves the cooked line reads ([readLine], used for the password and for
/// piped input) and the raw chunks the [TerminalLineEditor] needs.
class StdinConsole {
  StdinConsole._(this._chunks, this.modes);

  /// Console over the process stdin.
  factory StdinConsole() => StdinConsole._(
        StreamIterator<List<int>>(stdin),
        const IoTerminalModes(),
      );

  /// Console over an arbitrary byte source and mode controller (tests).
  factory StdinConsole.fromStream(
    Stream<List<int>> bytes, {
    TerminalModes modes = const _NullModes(),
  }) =>
      StdinConsole._(StreamIterator<List<int>>(bytes), modes);

  final StreamIterator<List<int>> _chunks;
  final List<int> _buffered = <int>[];

  /// Mode controller used by [TerminalLineEditor].
  final TerminalModes modes;

  /// Whether raw editing is possible on this console.
  bool get canEdit => modes.rawAvailable;

  /// Next raw chunk, or `null` at EOF.
  Future<List<int>?> readChunk() async {
    if (_buffered.isNotEmpty) {
      final out = List<int>.of(_buffered);
      _buffered.clear();
      return out;
    }
    if (!await _chunks.moveNext()) return null;
    return _chunks.current;
  }

  /// One cooked line (terminator removed), or `null` at EOF.
  ///
  /// A trailing partial line is returned rather than dropped, matching
  /// [LineSplitter] semantics.
  Future<String?> readLine() async {
    final bytes = <int>[];
    while (true) {
      final chunk = await readChunk();
      if (chunk == null) break;
      bytes.addAll(chunk);
      final end = _lineEnd(bytes);
      if (end >= 0) {
        final line = bytes.sublist(0, end);
        // Keep whatever followed the terminator for the next read.
        _buffered.insertAll(0, bytes.sublist(end + _terminatorWidth(bytes, end)));
        return const SystemEncoding().decoder.convert(line);
      }
    }
    if (bytes.isEmpty) return null;
    return const SystemEncoding().decoder.convert(bytes);
  }

  static int _lineEnd(List<int> bytes) =>
      bytes.indexWhere((b) => b == 0x0A || b == 0x0D);

  /// A CR-LF pair is one terminator, a lone CR or LF is one byte.
  static int _terminatorWidth(List<int> bytes, int end) =>
      bytes[end] == 0x0D && end + 1 < bytes.length && bytes[end + 1] == 0x0A
          ? 2
          : 1;

  /// Releases the subscription; otherwise the event loop never drains and the
  /// process would not exit.
  Future<void> cancel() => _chunks.cancel();
}

/// [LineEditor] over a real terminal: raw mode while reading, cooked
/// otherwise, with TAB completion and session history.
///
/// Raw mode is entered **per line** and left in a `finally`: output printed
/// between prompts is never at the mercy of a half-configured tty, and an
/// exception cannot leave the terminal unusable.
class TerminalLineEditor implements LineEditor {
  TerminalLineEditor({
    required StdinConsole console,
    required void Function(String) write,
    this.prompt = '',
    this.palette = const Palette(),
    this.maxHistory = 200,
  })  : _console = console,
        _write = write;

  final StdinConsole _console;
  final void Function(String) _write;
  final String prompt;
  final Palette palette;
  final int maxHistory;

  final KeyDecoder _decoder = KeyDecoder();
  final List<String> _history = <String>[];
  int _historyAt = 0;

  /// Line typed before the first history recall, so DOWN restores it.
  String _draft = '';

  /// Strokes left over when a line ended inside a chunk.
  List<Key> _unread = const <Key>[];

  /// Candidates offered by the last TAB, for cycling.
  List<String>? _cycleCandidates;
  int _cycleIndex = 0;

  /// Last frame written, to skip no-op repaints. `null` forces one.
  String? _drawn;

  @override
  Future<String?> read(Completions complete) async {
    // No tty (pipe, or a test): cook as before, no completion possible.
    if (!_console.canEdit) return _console.readLine();

    var raw = false;
    try {
      raw = _console.modes.rawAvailable;
      if (raw) {
        _console.modes.lineMode = false;
        _console.modes.echoMode = false;
      }
    } on StdinException {
      raw = false;
    }
    if (!raw) return _console.readLine();

    final state = LineState();
    _historyAt = _history.length;
    _drawn = null;
    // Strokes decoded but not yet acted on. A chunk can hold several lines
    // (pasted text, a replayed stream), and Enter ends a line mid-chunk: the
    // rest must survive to the next prompt instead of being dropped.
    var strokes = _unread;
    _unread = const <Key>[];
    var next = 0;
    try {
      while (true) {
        _redraw(state);
        if (next >= strokes.length) {
          final chunk = await _console.readChunk();
          if (chunk == null) {
            _write('\n');
            return null;
          }
          strokes = _decoder.feed(chunk);
          next = 0;
          // Nothing decoded yet (a split escape sequence or a split UTF-8
          // character): wait for the rest instead of redrawing.
          if (strokes.isEmpty) continue;
        }
        final key = strokes[next++];
        {
          if (key is KeyText) {
            state.insert(key.text);
            _historyAt = _history.length;
            // Typing invalidates an in-progress TAB cycle.
            _cycleCandidates = null;
            continue;
          }
          final action = (key as KeyControl).control;
          switch (action) {
            case ControlKey.enter:
              _write('\n');
              final line = state.text;
              _cycleCandidates = null;
              // Keep whatever this chunk held after the Enter.
              _unread = strokes.sublist(next);
              strokes = const <Key>[];
              next = 0;
              if (line.trim().isNotEmpty) {
                _history.add(line);
                if (_history.length > maxHistory) _history.removeAt(0);
              }
              _historyAt = _history.length;
              return line;
            case ControlKey.tab:
              _complete(state, complete);
            case ControlKey.backspace:
              state.backspace();
            case ControlKey.deleteForward:
              state.deleteForward();
            case ControlKey.deleteWord:
              state.deleteWord();
            case ControlKey.left:
              state.moveLeft();
            case ControlKey.right:
              state.moveRight();
            case ControlKey.home:
              state.moveToStart();
            case ControlKey.end:
              state.moveToEnd();
            case ControlKey.clearLine:
              state.clear();
            case ControlKey.up:
              _historyAt = _recall(state, _historyAt - 1, state.text);
            case ControlKey.down:
              _historyAt = _recall(state, _historyAt + 1, state.text);
          }
        }
      }
    } finally {
      try {
        _console.modes.lineMode = true;
        _console.modes.echoMode = true;
      } on StdinException {
        // Best effort: the process is ephemeral and the tty resets on exit.
      }
    }
  }


  /// TAB: completes the word before the cursor, cycling on repeat.
  ///
  /// First press inserts the longest common prefix and lists the candidates;
  /// further presses rotate through them (the active one is bold), so a
  /// repeated TAB is never a no-op — as in bash/readline.
  void _complete(LineState state, Completions complete) {
    final candidates = complete(state.prefix);
    if (candidates.isEmpty) {
      _cycleCandidates = null;
      return;
    }

    // Same candidate set as last time → the user is cycling, not typing.
    final cycling =
        _cycleCandidates != null && _sameCandidates(_cycleCandidates!, candidates);

    if (cycling) {
      _cycleIndex = (_cycleIndex + 1) % candidates.length;
      state.replaceCurrentWord(candidates[_cycleIndex]);
    } else {
      _cycleCandidates = candidates;
      _cycleIndex = 0;
      if (candidates.length == 1) {
        state.replaceCurrentWord(candidates.single);
      } else {
        // Insert only what every candidate agrees on; the rest is listed.
        final common = longestCommonPrefix(candidates);
        if (common.length > state.currentWord.length) {
          state.replaceCurrentWord(common);
        }
      }
    }

    _listCandidates(candidates, state);
  }

  /// Prints the candidates, then redraws the prompt so the user's typing
  /// stays visible. The candidate the next TAB will pick is bold.
  void _listCandidates(List<String> candidates, LineState state) {
    // The list moves the cursor off the prompt line: force a repaint even
    // though the line itself did not change.
    _write('\n');
    _drawn = null;
    for (var i = 0; i < candidates.length; i++) {
      final cell = '  ${candidates[i]}';
      final styled =
          i == _cycleIndex ? palette.bold(cell) : palette.dim(cell);
      _write('$styled\n');
    }
    _redraw(state);
  }

  /// Recalls history entry [target] into [state]; returns the new index.
  ///
  /// `_historyAt == _history.length` means "not in history": leaving that
  /// state stashes [current] in `_draft` so DOWN brings it back.
  int _recall(LineState state, int target, String current) {
    if (_history.isEmpty) return _historyAt;
    if (target < 0 || target > _history.length) return _historyAt;
    if (target == _historyAt) return _historyAt;
    if (_historyAt == _history.length) _draft = current;
    state.clear();
    state.insert(target == _history.length ? _draft : _history[target]);
    return target;
  }

  /// Renders prompt + buffer, cursor placed under the right glyph.
  ///
  /// Uses CR + erase-to-end-of-line rather than a full clear, so anything
  /// printed above survives. A buffer wider than the terminal wraps, which
  /// can leave the *cursor* misplaced (the text itself stays correct).
  void _redraw(LineState state) {
    final frame = _render(state);
    // An identical frame is a no-op: a chunk can carry several strokes, and
    // writing the same line twice would only flicker.
    if (frame == _drawn) return;
    _drawn = frame;
    _write(frame);
  }

  /// The escape sequence that paints [state] on one line.
  String _render(LineState state) {
    final text = state.text;
    final fromCursor = text.runes.skip(state.cursor).fold<int>(
      0,
      (n, r) => n + (isWideRune(r) ? 2 : 1),
    );
    final buffer = StringBuffer()
      ..write('\r\x1B[K')
      ..write(prompt)
      ..write(text);
    if (fromCursor > 0) buffer.write('\x1B[${fromCursor}D');
    return buffer.toString();
  }
}

/// Whether two candidate lists are identical (order included).
bool _sameCandidates(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Approximate display width of [s] in terminal columns: East-Asian wide
/// characters and emoji count as 2 (most terminals render them double-width).
/// Enough to align the `list` title column with CJK/emoji titles, and to
/// place the editor cursor after them.
int displayWidth(String s) {
  var width = 0;
  for (final r in s.runes) {
    width += isWideRune(r) ? 2 : 1;
  }
  return width;
}

bool isWideRune(int r) =>
    (r >= 0x1100 && r <= 0x115F) || // Hangul Jamo
    (r >= 0x2E80 && r <= 0x303E) || // CJK Radicals … CJK Symbols
    (r >= 0x3041 && r <= 0x33FF) || // Hiragana … CJK Compatibility
    (r >= 0x3400 && r <= 0x4DBF) || // CJK Unified Ideographs Ext-A
    (r >= 0x4E00 && r <= 0x9FFF) || // CJK Unified Ideographs
    (r >= 0xA000 && r <= 0xA4CF) || // Yi
    (r >= 0xAC00 && r <= 0xD7A3) || // Hangul Syllables
    (r >= 0xF900 && r <= 0xFAFF) || // CJK Compatibility Ideographs
    (r >= 0xFE30 && r <= 0xFE4F) || // CJK Compatibility Forms
    (r >= 0xFF00 && r <= 0xFF60) || // Fullwidth Forms
    (r >= 0xFFE0 && r <= 0xFFE6) ||
    (r >= 0x1F300 && r <= 0x1F64F) || // Emoji (symbols, pictographs…)
    (r >= 0x1F900 && r <= 0x1F9FF) || // Emoji Supplemental
    (r >= 0x20000 && r <= 0x3FFFD); // CJK Ext-B and beyond

/// Modes for a console with no terminal behind it (tests): never raw.
class _NullModes implements TerminalModes {
  const _NullModes();

  @override
  bool get rawAvailable => false;

  @override
  set lineMode(bool on) {}

  @override
  set echoMode(bool on) {}
}