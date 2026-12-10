import 'dart:convert';

import 'package:mpvault_cli/mpvault_cli.dart';
import 'package:test/test.dart';

/// Tests for the interactive line editor.
///
/// Everything here is driven from synthetic byte streams and a fake
/// [TerminalModes]: no pty needed, so the editing behaviour (TAB cycling,
/// history, cursor) is covered by an ordinary `dart test` run.
void main() {
  List<int> bytes(String s) => utf8.encode(s);

  group('KeyDecoder', () {
    test('printable text becomes KeyText', () {
      expect(KeyDecoder().feed(bytes('ab')), [
        const KeyText('a'),
        const KeyText('b'),
      ]);
    });

    test('Enter is CR (raw) or LF (cooked)', () {
      for (final enter in [0x0D, 0x0A]) {
        expect(KeyDecoder().feed([enter]), [
          const KeyControl(ControlKey.enter),
        ], reason: 'byte $enter');
      }
    });

    test('backspace, tab and the control shortcuts', () {
      expect(KeyDecoder().feed([0x7F]), [const KeyControl(ControlKey.backspace)]);
      expect(KeyDecoder().feed(bytes('\t')), [const KeyControl(ControlKey.tab)]);
      expect(KeyDecoder().feed([0x15]), [const KeyControl(ControlKey.clearLine)]);
      expect(KeyDecoder().feed([0x17]), [const KeyControl(ControlKey.deleteWord)]);
      expect(KeyDecoder().feed([0x01]), [const KeyControl(ControlKey.home)]);
      expect(KeyDecoder().feed([0x05]), [const KeyControl(ControlKey.end)]);
    });

    test('arrow keys and Delete', () {
      expect(KeyDecoder().feed(bytes('\x1B[A')), [const KeyControl(ControlKey.up)]);
      expect(KeyDecoder().feed(bytes('\x1B[B')), [const KeyControl(ControlKey.down)]);
      expect(KeyDecoder().feed(bytes('\x1B[C')), [const KeyControl(ControlKey.right)]);
      expect(KeyDecoder().feed(bytes('\x1B[D')), [const KeyControl(ControlKey.left)]);
      expect(KeyDecoder().feed(bytes('\x1B[3~')), [const KeyControl(ControlKey.deleteForward)]);
      // Shift-Tab reports CSI Z.
      expect(KeyDecoder().feed(bytes('\x1B[Z')), [const KeyControl(ControlKey.tab)]);
    });

    test('an escape sequence split across chunks is not mangled', () {
      final d = KeyDecoder();
      expect(d.feed(bytes('\x1B')), isEmpty, reason: 'needs the next byte');
      expect(d.feed(bytes('[')), isEmpty);
      expect(d.feed(bytes('A')), [const KeyControl(ControlKey.up)]);
    });

    test('a multi-byte character split across chunks is reassembled', () {
      final d = KeyDecoder();
      final full = bytes('é€🦀');
      // Feed one byte at a time: nothing may be emitted before the sequence
      // is complete, and each character exactly once.
      final out = <Key>[];
      for (final b in full) {
        out.addAll(d.feed([b]));
      }
      expect(out.map((k) => (k as KeyText).text).join(), 'é€🦀');
    });

    test('several strokes in one chunk are all decoded', () {
      // A piped or replayed stream can deliver a whole line at once.
      final keys = KeyDecoder().feed(bytes('get Git\r'));
      expect(keys.length, 8);
      expect((keys.last as KeyControl).control, ControlKey.enter);
    });

    test('unknown control codes and unknown CSI are dropped', () {
      expect(KeyDecoder().feed([0x02]), isEmpty);
      expect(KeyDecoder().feed(bytes('\x1B[99Q')), isEmpty);
    });
  });

  group('LineState', () {
    test('inserts at the cursor, not only at the end', () {
      final s = LineState('ac');
      s.moveLeft();
      s.insert('b');
      expect(s.text, 'abc');
      expect(s.cursor, 2);
    });

    test('backspace and forward delete respect the cursor', () {
      final s = LineState('abc');
      s.moveLeft(); // cursor between 'b' and 'c'
      expect(s.backspace(), isTrue);
      expect(s.text, 'ac', reason: 'backspace deletes before the cursor');
      expect(s.deleteForward(), isTrue);
      expect(s.text, 'a');
      expect(s.deleteForward(), isFalse);
      s.moveToStart();
      expect(s.backspace(), isFalse, reason: 'nothing before the cursor');
    });

    test('moveLeft/Right clamp at both ends', () {
      final s = LineState('a');
      s.moveToStart();
      s.moveLeft();
      expect(s.cursor, 0);
      s.moveToEnd();
      s.moveRight();
      expect(s.cursor, 1);
    });

    test('deleteWord removes the previous word', () {
      final s = LineState('get GitHub');
      s.deleteWord();
      expect(s.text, 'get ');
      s.deleteWord();
      expect(s.text, ' ', reason: 'the space survives, as in bash');
    });

    test('currentWord and prefix stop at the last space', () {
      final s = LineState('get GitH');
      expect(s.currentWord, 'GitH');
      expect(s.prefix, 'get GitH');
      s.moveToStart();
      expect(s.currentWord, '', reason: 'no word before the cursor');
      expect(s.prefix, '');
    });

    test('replaceCurrentWord swaps the word under the cursor', () {
      final s = LineState('get Git');
      s.replaceCurrentWord('GitHub');
      expect(s.text, 'get GitHub');
      expect(s.cursor, 10);
    });

    test('an emoji is one cursor stop, not two', () {
      final s = LineState('🦀x');
      expect(s.cursor, 2);
      s.moveLeft();
      expect(s.cursor, 1, reason: 'left the whole emoji');
      expect(s.text, '🦀x', reason: 'no surrogate was split');
      s.backspace();
      expect(s.text, 'x');
    });

    test('clear empties the buffer', () {
      final s = LineState('abc');
      s.clear();
      expect(s.text, '');
      expect(s.cursor, 0);
      expect(s.isEmpty, isTrue);
    });
  });

  group('longestCommonPrefix', () {
    test('shared prefix', () {
      expect(longestCommonPrefix(['GitHub', 'GitLab']), 'Git');
      expect(longestCommonPrefix(['abc']), 'abc');
      expect(longestCommonPrefix(['ab', 'xyz']), '');
      expect(longestCommonPrefix([]), '');
    });
  });

  group('StdinConsole.readLine', () {
    test('splits lines and keeps the remainder buffered', () async {
      final console = StdinConsole.fromStream(Stream.fromIterable([
        bytes('one\ntwo\nthr'),
        bytes('ee\n'),
      ]));
      expect(await console.readLine(), 'one');
      expect(await console.readLine(), 'two');
      // The partial line arrives with the next chunk.
      expect(await console.readLine(), 'three');
    });

    test('returns a trailing line without a terminator at EOF', () async {
      final console = StdinConsole.fromStream(Stream.fromIterable([bytes('abc')]));
      expect(await console.readLine(), 'abc');
      expect(await console.readLine(), isNull);
    });

    test('a CR-LF pair is a single terminator', () async {
      final console = StdinConsole.fromStream(
          Stream.fromIterable([bytes('abc\r\ndef\r\n')]));
      expect(await console.readLine(), 'abc');
      expect(await console.readLine(), 'def');
    });

    test('does not treat a bare CR inside a line as EOF', () async {
      final console = StdinConsole.fromStream(
          Stream.fromIterable([bytes('a\rb\n')]));
      expect(await console.readLine(), 'a');
    });
  });

  group('TerminalLineEditor', () {
    /// Two candidates sharing a prefix, so completion has something to do.
    const candidates = ['GitHub', 'GitLab'];

    /// Chunks split one character at a time, as a human typing produces.
    List<List<int>> keys(String s) =>
        s.runes.map((r) => bytes(String.fromCharCode(r))).toList();

    /// Editor over a scripted byte stream, recording everything written.
    ({TerminalLineEditor editor, List<String> written}) setup(
      List<List<int>> chunks, {
      bool raw = true,
    }) {
      final written = <String>[];
      final editor = TerminalLineEditor(
        console: StdinConsole.fromStream(
          Stream.fromIterable(chunks),
          modes: _FakeModes(rawAvailable: raw),
        ),
        write: written.add,
        prompt: '> ',
      );
      return (editor: editor, written: written);
    }

    /// What the user would have seen: each redraw, cursor moved back off.
    List<String> rendered(List<String> written) => written
        .join()
        .split('\r\x1B[K')
        .skip(1)
        .map((s) {
          final i = s.indexOf('\x1B[D');
          final line = i < 0 ? s : s.substring(0, i);
          // A newline here is a line end (Enter, or a candidate list), not
          // part of the prompt content.
          return line.replaceAll('\n', '');
        })
        .where((s) => s.isNotEmpty)
        .toList();

    test('types a line and returns it on Enter', () async {
      final c = setup(keys('list\r'));
      expect(await c.editor.read((_) => const []), 'list');
      // Redrawn once per keystroke, ending on the finished line.
      expect(rendered(c.written), ['> ', '> l', '> li', '> lis', '> list']);
    });

    test('a unique TAB completes the word', () async {
      final c = setup(keys('li\t\r'));
      expect(await c.editor.read((_) => const ['list']), 'list');
    });

    test('a first TAB inserts the common prefix and lists the candidates',
        () async {
      final c = setup(keys('g\t\r'));
      expect(await c.editor.read((_) => candidates), 'Git');
      final out = c.written.join();
      expect(out, contains('GitHub'));
      expect(out, contains('GitLab'));
    });

    test('a repeated TAB cycles through the candidates', () async {
      // g TAB TAB: common prefix "Git", then rotate to the 2nd candidate.
      final c = setup(keys('g\t\t\r'));
      expect(await c.editor.read((_) => candidates), 'GitLab');
    });

    test('cycling wraps around', () async {
      final c = setup(keys('g\t\t\t\r'));
      expect(await c.editor.read((_) => candidates), 'GitHub');
    });

    test('typing after a TAB resets the cycle', () async {
      // Without the reset, the second TAB would rotate to GitLab and clobber
      // the "GitH" the user just typed.
      final c = setup(keys('g\tH\t\r'));
      expect(await c.editor.read((_) => candidates), 'GitH');
    });

    test('complete receives the text before the cursor, not the whole line',
        () async {
      // "get Gi" with the cursor moved back two: the argument is "get ".
      final c = setup(keys('get Gi\x1B[D\x1B[D\t\r'));
      final seen = <String>[];
      await c.editor.read((input) {
        seen.add(input);
        return const ['list'];
      });
      expect(seen, ['get ']);
    });

    test('up recalls history and replays it on Enter', () async {
      final c = setup([bytes('first\r\x1B[A\r')]);
      final editor = c.editor;
      expect(await editor.read((_) => const []), 'first');
      expect(await editor.read((_) => const []), 'first');
      expect(rendered(c.written), contains('> first'));
    });

    test('DOWN restores the line typed before the recall', () async {
      final c = setup([bytes('one\r\x1B[A\x1B[B\r')]);
      final editor = c.editor;
      await editor.read((_) => const []); // history: one
      expect(await editor.read((_) => const []), '');
    });

    test('UP on an empty history does nothing', () async {
      final c = setup([bytes('\x1B[A\r')]);
      expect(await c.editor.read((_) => const []), '');
    });

    test('backspace and Ctrl-U edit the buffer', () async {
      final c = setup([bytes('lit\x7F\x7Fs\r')]);
      expect(await c.editor.read((_) => const []), 'ls');

      final d = setup([bytes('abc\x15x\r')]);
      expect(await d.editor.read((_) => const []), 'x');
    });

    test('Ctrl-A / Ctrl-E move the cursor', () async {
      // "cd" then Ctrl-A, then "x" at the start.
      final c = setup([bytes('cd\x01x\r')]);
      expect(await c.editor.read((_) => const []), 'xcd');
    });

    test('Ctrl-W deletes the previous word', () async {
      final c = setup([bytes('get Git\x17\r')]);
      expect(await c.editor.read((_) => const []), 'get ');
    });

    test('Ctrl-D at the prompt is EOF', () async {
      final c = setup([bytes('\x04')]);
      expect(await c.editor.read((_) => const []), isNull);
    });

    test('Ctrl-D mid-line deletes the character under the cursor', () async {
      final c = setup([bytes('abc\x1B[D\x04\r')]);
      expect(await c.editor.read((_) => const []), 'ab');
    });

    test('EOF returns null', () async {
      final c = setup([bytes('abc')]);
      expect(await c.editor.read((_) => const []), isNull);
    });

    test('restores the terminal even after EOF', () async {
      final modes = _FakeModes(rawAvailable: true);
      final editor = TerminalLineEditor(
        console: StdinConsole.fromStream(
          Stream.fromIterable([bytes('x')]), // no Enter: EOF
          modes: modes,
        ),
        write: (_) {},
      );
      await editor.read((_) => const []);
      expect(modes.lineMode, isTrue, reason: 'must not leave raw mode on');
      expect(modes.echoMode, isTrue);
    });

    test('restores the terminal when the stream dies mid-line', () async {
      final modes = _FakeModes(rawAvailable: true);
      final editor = TerminalLineEditor(
        console: StdinConsole.fromStream(
          Stream<List<int>>.error(StateError('stdin broke')),
          modes: modes,
        ),
        write: (_) {},
      );
      await expectLater(editor.read((_) => const []), throwsA(isAnyViolation()));
      expect(modes.lineMode, isTrue);
    });

    test('falls back to a plain line read when there is no tty', () async {
      final c = setup([bytes('list\n')], raw: false);
      expect(await c.editor.read((_) => const []), 'list');
      // No redraw: the terminal did the echoing.
      expect(c.written.join(), isNot(contains('\x1B[K')));
    });
  });
}

/// True when the matcher accepts anything: used with [expectLater] for a
/// stream that is expected to fail.
Matcher isAnyViolation() => isA<StateError>();

/// [TerminalModes] that records what the editor asked for.
class _FakeModes implements TerminalModes {
  _FakeModes({required this.rawAvailable});

  @override
  final bool rawAvailable;

  bool _line = true;
  bool _echo = true;

  bool get lineMode => _line;

  @override
  set lineMode(bool on) => _line = on;

  bool get echoMode => _echo;

  @override
  set echoMode(bool on) => _echo = on;
}