import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/errors.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:maprisma_core_kit/testing.dart';
import 'package:test/test.dart';

/// An error whose text writes to the log again (an error while logging).
final class _Nested {
  _Nested(this.log);
  final ErrorLog log;
  bool? inner;
  @override
  String toString() {
    inner = log.write(StateError('nested'), null);
    return 'outer';
  }
}

void main() {
  late TempHome home;
  setUp(() => home = TempHome());
  tearDown(() => home.dispose());

  group('PrivateFolder.append / rename', () {
    test('append creates 0600, appends, never truncates', () {
      final folder = PrivateFolder.open('${home.path}/f');
      addTearDown(folder.close);
      folder.append('log', utf8.encode('one\n'));
      folder.append('log', utf8.encode('two\n'));
      folder.append('log', const []);
      final file = File('${home.path}/f/log');
      expect(file.readAsStringSync(), 'one\ntwo\n');
      expect(file.statSync().mode & 0x1ff, 0x180);
    });

    test('append removes group/other bits of an own file', () {
      final folder = PrivateFolder.open('${home.path}/f');
      addTearDown(folder.close);
      final file = File('${home.path}/f/log')..writeAsStringSync('a');
      chmodPath(file.path, 0x1a4); // 0644
      folder.append('log', utf8.encode('b'));
      expect(file.readAsStringSync(), 'ab');
      expect(file.statSync().mode & 0x1ff, 0x180);
    });

    test('append refuses a symlink, a second hard link, a FIFO (without blocking) and bad names', () {
      final folder = PrivateFolder.open('${home.path}/f');
      addTearDown(folder.close);
      final target = File('${home.path}/target')..writeAsStringSync('keep');
      Link('${home.path}/f/link').createSync(target.path);
      expect(() => folder.append('link', utf8.encode('x')), throwsA(isA<FileSystemException>()));
      expect(target.readAsStringSync(), 'keep');

      final other = File('${home.path}/other')..writeAsStringSync('keep');
      final ln = Platform.isWindows
          ? Process.runSync('fsutil.exe', ['hardlink', 'create', '${folder.path}\\hard', other.path])
          : Process.runSync('ln', [other.path, '${home.path}/f/hard']);
      expect(ln.exitCode, 0);
      expect(() => folder.append('hard', utf8.encode('x')), throwsA(isA<FileSystemException>()));
      expect(other.readAsStringSync(), 'keep');

      if (!Platform.isWindows) {
        expect(Process.runSync('mkfifo', ['${home.path}/f/fifo']).exitCode, 0);
        expect(() => folder.append('fifo', utf8.encode('x')), throwsA(isA<FileSystemException>()));
      }

      for (final bad in ['', '.', '..', 'a/b', if (Platform.isWindows) ...[r'..\other', 'log:stream']]) {
        expect(() => folder.append(bad, const [1]), throwsArgumentError);
        expect(() => folder.rename(bad, 'x'), throwsArgumentError);
        expect(() => folder.rename('x', bad), throwsArgumentError);
      }
    });

    test('rename moves inside the folder and replaces the target; a missing source throws', () {
      final folder = PrivateFolder.open('${home.path}/f');
      addTearDown(folder.close);
      folder.append('a', utf8.encode('new'));
      folder.append('b', utf8.encode('old'));
      folder.rename('a', 'b');
      expect(File('${home.path}/f/a').existsSync(), isFalse);
      expect(File('${home.path}/f/b').readAsStringSync(), 'new');
      expect(() => folder.rename('a', 'c'), throwsA(isA<FileSystemException>()));
    });
  });

  group('ErrorLog', () {
    test('forApp: \$XDG_STATE_HOME/<appId>/errors.log; plain app ids only', () {
      final log = ErrorLog.forApp('maprisma-chords', environment: home.environment);
      expect(log.folder, '${home.state}/maprisma-chords');
      for (final bad in ['', '.', '..', 'a/b', 'x\x00']) {
        expect(() => ErrorLog.forApp(bad, environment: home.environment), throwsArgumentError, reason: bad);
      }
    });

    test('an entry: UTC time, type, text, context and stack; private folder and file', () {
      final clock = FixedClock(DateTime.utc(2026, 12, 9, 10, 30));
      final log = ErrorLog('${home.state}/app', clock: clock.clock);
      final stack = StackTrace.fromString('#0 main (file:///a.dart:1:1)\n#1 run (file:///b.dart:2:2)');
      expect(log.write(const FormatException('bad\njson'), stack, context: 'while building\nThing'), isTrue);
      final text = File('${home.state}/app/errors.log').readAsStringSync();
      expect(
        text,
        '2026-12-09T10:30:00.000Z FormatException: FormatException: bad\n  json\n'
        '  context: while building Thing\n'
        '  #0 main (file:///a.dart:1:1)\n'
        '  #1 run (file:///b.dart:2:2)\n\n',
      );
      expect(Directory('${home.state}/app').statSync().mode & 0x1ff, 0x1c0);
      expect(File('${home.state}/app/errors.log').statSync().mode & 0x1ff, 0x180);
      expect(log.write(StateError('second'), null), isTrue);
      expect(File('${home.state}/app/errors.log').readAsStringSync(), endsWith('StateError: Bad state: second\n\n'));
    });

    test('an existing 0755 folder becomes 0700', () {
      final dir = Directory('${home.state}/app')..createSync(recursive: true);
      chmodPath(dir.path, 0x1ed);
      expect(ErrorLog(dir.path).write('x', null), isTrue);
      expect(dir.statSync().mode & 0x1ff, 0x1c0);
    });

    test('rotation: over maxBytes the log becomes errors.log.1 (replacing an older one)', () {
      final log = ErrorLog('${home.state}/app', maxBytes: 300);
      final file = File('${home.state}/app/errors.log');
      final old = File('${home.state}/app/errors.log.1');
      var n = 0;
      while (!old.existsSync()) {
        expect(log.write('entry ${n++} ${'x' * 40}', null), isTrue);
        expect(n, lessThan(20));
      }
      expect(file.lengthSync(), lessThanOrEqualTo(300));
      expect(old.lengthSync(), lessThanOrEqualTo(300));
      expect(file.readAsStringSync(), contains('entry ${n - 1} '));
      expect(old.readAsStringSync(), contains('entry ${n - 2} '));
      final firstOld = old.readAsStringSync();
      while (old.readAsStringSync() == firstOld) {
        expect(log.write('entry ${n++} ${'y' * 40}', null), isTrue);
        expect(n, lessThan(40));
      }
      expect(old.readAsStringSync(), isNot(contains('entry 0 ')));
      expect(old.statSync().mode & 0x1ff, 0x180);
    });

    test('a huge entry is cut at maxEntryBytes', () {
      final log = ErrorLog('${home.state}/app');
      expect(log.write('z' * 100000, null), isTrue);
      final text = File('${home.state}/app/errors.log').readAsStringSync();
      expect(utf8.encode(text).length, lessThanOrEqualTo(ErrorLog.maxEntryBytes));
      expect(text, endsWith('[cut]\n\n'));
    });

    test('an error while logging is dropped (re-entrancy guard), the outer entry is kept', () {
      final log = ErrorLog('${home.state}/app');
      final nested = _Nested(log);
      expect(log.write(nested, null), isTrue);
      expect(nested.inner, isFalse);
      final text = File('${home.state}/app/errors.log').readAsStringSync();
      expect(text, contains('_Nested: outer'));
      expect(text, isNot(contains('nested')));
      expect(log.writing, isFalse);
    });

    test('a hard-linked errors.log is refused, never rotated away', () {
      final dir = Directory('${home.state}/app')..createSync(recursive: true);
      final other = File('${home.path}/other')..writeAsStringSync('o' * 400);
      chmodPath(other.path, 0x180); // 0600: refused by the link count, not by a loose mode
      expect(Process.runSync('ln', [other.path, '${dir.path}/errors.log']).exitCode, 0);
      final log = ErrorLog(dir.path, maxBytes: 300);
      expect(log.write('x', null), isFalse);
      expect(File('${dir.path}/errors.log.1').existsSync(), isFalse);
      expect(File('${dir.path}/errors.log').readAsStringSync(), 'o' * 400);
      expect(other.readAsStringSync(), 'o' * 400);
    });

    test('a symlinked errors.log is refused even when its size would trigger a rotation', () {
      final dir = Directory('${home.state}/app')..createSync(recursive: true);
      final target = File('${home.path}/${'t' * 40}')..writeAsStringSync('keep');
      Link('${dir.path}/errors.log').createSync(target.path);
      final log = ErrorLog(dir.path, maxBytes: 120);
      expect(log.write('e' * 90, null), isFalse);
      expect(File('${dir.path}/errors.log.1').existsSync(), isFalse);
      expect(Link('${dir.path}/errors.log').existsSync(), isTrue);
      expect(target.readAsStringSync(), 'keep');
    });

    test('a directory named errors.log is refused, never rotated', () {
      final dir = Directory('${home.state}/app/errors.log')..createSync(recursive: true);
      File('${dir.path}/inside').writeAsStringSync('i' * 500);
      chmodPath(dir.path, 0x1c0); // 0700: refused as a directory, not by a loose mode
      final log = ErrorLog('${home.state}/app', maxBytes: 10);
      expect(log.write('x', null), isFalse);
      expect(Directory('${home.state}/app/errors.log.1').existsSync(), isFalse);
      expect(dir.existsSync(), isTrue);
    });

    test('a loose 0644 errors.log is tightened before it is rotated (errors.log.1 is 0600)', () {
      final dir = Directory('${home.state}/app')..createSync(recursive: true);
      final file = File('${dir.path}/errors.log')..writeAsStringSync('old ' * 100);
      chmodPath(file.path, 0x1a4);
      final log = ErrorLog(dir.path, maxBytes: 300);
      expect(log.write('new', null), isTrue);
      final old = File('${dir.path}/errors.log.1');
      expect(old.readAsStringSync(), 'old ' * 100);
      expect(old.statSync().mode & 0x1ff, 0x180);
      expect(file.statSync().mode & 0x1ff, 0x180);
      expect(file.readAsStringSync(), contains('new'));
      // a loose file that is not rotated is tightened too
      chmodPath(file.path, 0x1b6); // 0666
      expect(log.write('more', null), isTrue);
      expect(file.statSync().mode & 0x1ff, 0x180);
    });

    test('never through a symlink; a failure gives false and throws nothing', () {
      final target = File('${home.path}/target')..writeAsStringSync('keep');
      Directory('${home.state}/app').createSync(recursive: true);
      Link('${home.state}/app/errors.log').createSync(target.path);
      final log = ErrorLog('${home.state}/app');
      expect(log.write('x', null), isFalse);
      expect(target.readAsStringSync(), 'keep');
      // a symlinked log folder is refused too
      Link('${home.state}/linked').createSync('${home.path}/elsewhere');
      Directory('${home.path}/elsewhere').createSync();
      expect(ErrorLog('${home.state}/linked').write('x', null), isFalse);
      expect(Directory('${home.path}/elsewhere').listSync(), isEmpty);
    });
  });
}
