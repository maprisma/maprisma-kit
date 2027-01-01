import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/ai.dart';
import 'package:maprisma_core_kit/files.dart' show PrivateFolder, makePrivateFolder, requirePrivateFolder;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'hard_link.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('kit-shared-ai-'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('reads, validates, resolves, and atomically writes shared helper preserving unknown keys', () {
    final file = sharedAiSettingsFile(p.join(tmp.path, 'config'));
    expect(readSharedHelper(file), sharedHelperAuto);
    expect(validSharedHelperId('claude'), isTrue);
    expect(validSharedHelperId('auto'), isFalse);
    expect(validSharedHelperId('../bad'), isFalse);

    writeSharedHelper(file, 'codex');
    expect(readSharedHelper(file), 'codex');
    if (!Platform.isWindows) {
      expect(FileStat.statSync(p.dirname(file)).mode & 0x1ff, 0x1c0);
      expect(FileStat.statSync(file).mode & 0x1ff, 0x180);
    }

    // Preserve unknown keys across updates.
    File(file).writeAsStringSync('${jsonEncode({'helper': 'codex', 'ask_ai': {'data': {'mail': true}}})}\n');
    writeSharedHelper(p.normalize(file), 'claude');
    expect(readSharedObject(file), {'helper': 'claude', 'ask_ai': {'data': {'mail': true}}});

    expect(() => writeSharedHelper(file, '../evil'), throwsArgumentError);
    expect(resolveSharedHelper('codex', ['claude', 'codex']), 'codex');
    expect(resolveSharedHelper('auto', []), isNull);
  });

  test('resolveSharedHelper: a chosen helper that is not ready is never replaced (0.3.2)', () {
    // a chosen Ollama model that is down never hands the question to a signed-in cloud agent
    expect(resolveSharedHelper('ollama:llama3.2', ['claude', 'codex']), isNull);
    expect(resolveSharedHelper('missing', ['claude', 'codex']), isNull);
    expect(resolveSharedHelper('codex', []), isNull);
    expect(resolveSharedHelper('ollama:llama3.2', ['claude', 'ollama:llama3.2']), 'ollama:llama3.2');
    // automatic: local model servers first (llama-server / LM Studio), then Ollama, agents last
    expect(resolveSharedHelper('auto', ['claude', 'pi', 'lmstudio:qwen', 'ollama:llama3.2']), 'lmstudio:qwen');
    expect(resolveSharedHelper('', ['claude', 'llama:gemma']), 'llama:gemma');
    expect(resolveSharedHelper('auto', ['claude', 'codex']), 'claude');
    // an agent is never local, also pi with a local provider
    expect(isLocalServerHelperId('pi:ollama/qwen'), isFalse);
    expect(isLocalServerHelperId('hermes'), isFalse);
  });

  group('0.3.3: Ollama is never local; one order: llama-server / LM Studio, Ollama, agents', () {
    test('only llama-server and LM Studio are local', () {
      expect(isLocalServerHelperId('llama:gemma'), isTrue);
      expect(isLocalServerHelperId('lmstudio:qwen'), isTrue);
      expect(isLocalServerHelperId('ollama:qwen'), isFalse);
      expect(isLocalServerHelperId('ollama:gpt-oss:120b-cloud'), isFalse);
      expect(isLocalServerHelperId('claude'), isFalse);
      expect(isOllamaServerHelperId('ollama:qwen'), isTrue);
      expect(isOllamaServerHelperId('pi:ollama/qwen'), isFalse, reason: 'an agent, whatever its provider');
      expect(isOllamaServerHelperId('llama:gemma'), isFalse);
      expect(
        [for (final id in ['llama:a', 'lmstudio:b', 'ollama:c', 'codex', 'pi:ollama/qwen']) sharedHelperTier(id)],
        [0, 0, 1, 2, 2],
      );
    });

    test('orderSharedHelperIds and automaticSharedOrder: tiers in order, stable within a tier', () {
      final ids = ['ollama:b', 'llama:x', 'claude', 'ollama:a', 'lmstudio:y', 'codex', 'pi:ollama/q'];
      expect(orderSharedHelperIds(ids), ['llama:x', 'lmstudio:y', 'ollama:b', 'ollama:a', 'claude', 'codex', 'pi:ollama/q']);
      expect(orderSharedHelperIds(const []), isEmpty);
      final states = [
        {'id': 'codex', 'signed_in': true},
        {'id': 42},
        {'id': 'ollama:a', 'signed_in': true},
        {'name': 'no id'},
        {'id': 'lmstudio:y', 'signed_in': false},
      ];
      expect([for (final s in automaticSharedOrder(states)) s['id']], ['lmstudio:y', 'ollama:a', 'codex']);
    });

    test('Automatic: local servers, then Ollama, agents last; a chosen helper is never replaced', () {
      expect(resolveSharedHelper('auto', ['codex', 'ollama:a', 'llama:x']), 'llama:x');
      expect(resolveSharedHelper('auto', ['codex', 'ollama:a']), 'ollama:a');
      expect(resolveSharedHelper('auto', ['codex', 'claude']), 'codex');
      // a chosen llama-server that is down is not replaced by Ollama or an agent
      expect(resolveSharedHelper('llama:x', ['ollama:a', 'codex']), isNull);
      // a chosen Ollama model that is down is not replaced by another Ollama model
      expect(resolveSharedHelper('ollama:a', ['ollama:b']), isNull);
      expect(resolveSharedHelper('ollama:a', ['claude', 'ollama:a']), 'ollama:a');
    });
  });

  test('helper ids up to the longest an app offers (pi:<provider>/<model>, 260 characters)', () {
    final longest = 'pi:${'p' * 128}/${'m' * 128}';
    expect(longest.length, maxSharedHelperIdLength);
    expect(validSharedHelperId(longest), isTrue);
    expect(validSharedHelperId('lmstudio:${'q' * 128}'), isTrue);
    expect(validSharedHelperId('x' * (maxSharedHelperIdLength + 1)), isFalse);
    expect(validSharedHelperId('${longest}m'), isFalse);
    // still no NUL, newline, space, leading separator or anything outside the set
    for (final bad in ['claude\x00', 'claude\n', 'pi:a b', '-claude', '/claude', 'pi:a\u00e9', '']) {
      expect(validSharedHelperId(bad), isFalse, reason: bad);
    }

    final file = sharedAiSettingsFile(p.join(tmp.path, 'config'));
    writeSharedHelper(file, longest);
    expect(readSharedHelper(file), longest);
    expect(() => writeSharedHelper(file, 'x' * (maxSharedHelperIdLength + 1)), throwsArgumentError);
    // a too-long id on disk reads as auto
    File(file).writeAsStringSync('${jsonEncode({'helper': 'x' * (maxSharedHelperIdLength + 1)})}\n');
    expect(readSharedHelper(file), sharedHelperAuto);
  });

  test('refuses to overwrite corrupt or symlinked settings.json', () {
    final file = sharedAiSettingsFile(p.join(tmp.path, 'config'));
    File(file)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('{not valid json');
    expect(readSharedObject(file), isNull);
    expect(() => writeSharedHelper(file, 'claude'), throwsA(isA<FileSystemException>()));

    final real = File(p.join(tmp.path, 'real.json'))..writeAsStringSync('{"helper":"claude"}');
    File(file).deleteSync();
    Link(file).createSync(real.path);
    expect(readSharedObject(file), isNull);
    expect(() => writeSharedHelper(file, 'codex'), throwsA(isA<FileSystemException>()));
  });

  group('v0.3.1 review: the shared folder and file belong to this account', () {
    String settings() => sharedAiSettingsFile(p.join(tmp.path, 'config'));
    int mode(String path) => FileStat.statSync(path).mode & 0x1ff;

    test('a hard-linked settings.json is not trusted, read or overwritten', () {
      final file = settings();
      File(file)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('{"helper":"claude"}');
      final other = p.join(tmp.path, 'other-link');
      createHardLink(file, other);
      expect(readSharedObject(file), isNull);
      expect(readSharedHelper(file), sharedHelperAuto);
      expect(() => writeSharedHelper(file, 'codex'), throwsA(isA<FileSystemException>()));
      expect(File(other).readAsStringSync(), '{"helper":"claude"}');
    });

    test('a folder writable by group or others is refused; an own 0755 folder becomes 0700', () {
      final file = settings();
      final dir = File(file).parent..createSync(recursive: true);
      Process.runSync('chmod', ['0777', dir.path]);
      expect(() => writeSharedHelper(file, 'codex'), throwsA(isA<FileSystemException>()));
      expect(File(file).existsSync(), isFalse);
      Process.runSync('chmod', ['0755', dir.path]);
      writeSharedHelper(file, 'codex');
      expect(mode(dir.path), 0x1c0);
      expect(mode(file), 0x180);
      expect(readSharedHelper(file), 'codex');
    }, skip: Platform.isWindows ? 'POSIX group permissions and directory search bits' : false);

    test('a symlinked folder is refused', () {
      final real = Directory(p.join(tmp.path, 'elsewhere'))..createSync();
      final file = settings();
      Directory(p.join(tmp.path, 'config')).createSync();
      Link(File(file).parent.path).createSync(real.path);
      expect(() => writeSharedHelper(file, 'codex'), throwsA(isA<FileSystemException>()));
      expect(real.listSync(), isEmpty);
    });

    test('a write that would pass the 64 KiB read cap is refused and the file stays', () {
      final file = settings();
      final big = '${jsonEncode({'helper': 'auto', 'notes': 'n' * 65400})}\n';
      File(file)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(big);
      expect(utf8.encode(big).length, lessThanOrEqualTo(65536));
      expect(() => writeSharedHelper(file, 'pi:${'p' * 128}/${'m' * 128}'), throwsA(isA<FileSystemException>()));
      expect(File(file).readAsStringSync(), big);
      expect(readSharedHelper(file), sharedHelperAuto);
    });

    test('deeply nested JSON is unreadable, so never rewritten', () {
      final file = settings();
      final deep = '${'[' * 5000}${']' * 5000}';
      File(file)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('{"helper":"claude","x":$deep}');
      expect(readSharedObject(file), isNull);
      expect(readSharedHelper(file), sharedHelperAuto);
      expect(() => writeSharedHelper(file, 'codex'), throwsA(isA<FileSystemException>()));
      // 64 levels are fine
      File(file).writeAsStringSync('{"helper":"claude","x":${'[' * 62}${']' * 62}}');
      expect(readSharedHelper(file), 'claude');
    });

    test('a NUL in the path or an unsearchable folder reads as auto, not as a missing file', () {
      expect(readSharedObject('${tmp.path}/a\x00b/settings.json'), isNull);
      expect(readSharedHelper('${tmp.path}/a\x00b/settings.json'), sharedHelperAuto);
      final file = settings();
      final dir = File(file).parent..createSync(recursive: true);
      File(file).writeAsStringSync('{"helper":"claude"}');
      if (Platform.isWindows) {
        createHardLink(file, p.join(tmp.path, 'alias'));
      } else {
        Process.runSync('chmod', ['0000', dir.path]);
        addTearDown(() => Process.runSync('chmod', ['0700', dir.path]));
      }
      expect(readSharedObject(file), isNull);
      // a missing folder is still a missing file
      expect(readSharedObject(p.join(tmp.path, 'nothing', 'settings.json')), <String, dynamic>{});
    });

    test('round 2: the folder decides missing vs unreadable by open(2) itself', () {
      final file = settings();
      final dir = File(file).parent..createSync(recursive: true);
      addTearDown(() => Process.runSync('chmod', ['0700', dir.path]));
      File(file).writeAsStringSync('{"helper":"claude"}');
      Process.runSync('chmod', ['0400', dir.path]); // listable, not searchable
      expect(readSharedObject(file), isNull);
      Process.runSync('chmod', ['0700', dir.path]);
      File(file).deleteSync();
      Process.runSync('chmod', ['0100', dir.path]); // searchable, not listable: the file is missing
      expect(readSharedObject(file), <String, dynamic>{});
    }, skip: Platform.isWindows ? 'POSIX group permissions and directory search bits' : false);

    test('round 2: a group- or world-writable settings.json is not trusted', () {
      final file = settings();
      File(file)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('{"helper":"claude"}');
      Process.runSync('chmod', ['0666', file]);
      expect(readSharedObject(file), isNull);
      expect(() => writeSharedHelper(file, 'codex'), throwsA(isA<FileSystemException>()));
      Process.runSync('chmod', ['0600', file]);
      expect(readSharedHelper(file), 'claude');
    }, skip: Platform.isWindows ? 'POSIX group permissions and directory search bits' : false);

    test('round 2: an infinite number is unreadable, never a JsonUnsupportedObjectError', () {
      final file = settings();
      File(file)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('{"helper":"claude","x":[1e500]}');
      expect(readSharedObject(file), isNull);
      expect(() => writeSharedHelper(file, 'codex'), throwsA(isA<FileSystemException>()));
    });

    test('round 2: a path without a plain file name is refused before any folder is touched', () {
      for (final bad in ['', '/', '${tmp.path}/x/', '${tmp.path}/x/..', '${tmp.path}/x/.', '${tmp.path}/a\x00b']) {
        expect(() => writeSharedHelper(bad, 'codex'), throwsArgumentError, reason: bad);
      }
      expect(Directory('${tmp.path}/x').existsSync(), isFalse);
    });

    test('round 2: a symlinked lock file is refused', () {
      final file = settings();
      final dir = File(file).parent..createSync(recursive: true);
      final elsewhere = File(p.join(tmp.path, 'elsewhere.lock'))..writeAsStringSync('');
      Link(p.join(dir.path, 'settings.lock')).createSync(elsewhere.path);
      expect(() => writeSharedHelper(file, 'codex'), throwsA(isA<FileSystemException>()));
      expect(File(file).existsSync(), isFalse);
    });

    test('round 3: a symlinked folder is refused also behind a trailing or doubled slash', () {
      final real = Directory(p.join(tmp.path, 'elsewhere'))..createSync();
      if (!Platform.isWindows) Process.runSync('chmod', ['0755', real.path]);
      final sym = p.join(tmp.path, 'sym');
      Link(sym).createSync(real.path);
      expect(() => writeSharedHelper('$sym//settings.json', 'codex'), throwsA(isA<FileSystemException>()));
      expect(() => PrivateFolder.open('$sym/'), throwsA(isA<FileSystemException>()));
      if (Platform.isWindows) {
        expect(() => makePrivateFolder('$sym\\\\'), throwsA(isA<FileSystemException>()));
        expect(() => requirePrivateFolder('$sym\\\\.\\\\'), throwsA(isA<FileSystemException>()));
      }
      expect(() => makePrivateFolder('$sym///'), throwsA(isA<FileSystemException>()));
      expect(() => PrivateFolder.open('$sym/.'), throwsA(isA<FileSystemException>()));
      expect(() => PrivateFolder.open('$sym/./'), throwsA(isA<FileSystemException>()));
      expect(() => writeSharedHelper('$sym/./settings.json', 'codex'), throwsA(isA<FileSystemException>()));
      final private = Directory(p.join(tmp.path, 'private'))..createSync();
      if (!Platform.isWindows) Process.runSync('chmod', ['0700', private.path]);
      final sym2 = p.join(tmp.path, 'sym2');
      Link(sym2).createSync(private.path);
      requirePrivateFolder(private.path);
      expect(() => requirePrivateFolder('$sym2/'), throwsA(isA<FileSystemException>()));
      expect(real.listSync(), isEmpty);
      if (!Platform.isWindows) expect(FileStat.statSync(real.path).mode & 0x1ff, 0x1ed, reason: 'the target keeps 0755');
    });

    test('round 3: a FIFO or hard-linked lock file is refused without waiting', () {
      final file = settings();
      final dir = File(file).parent..createSync(recursive: true);
      final lock = p.join(dir.path, 'settings.lock');
      if (!Platform.isWindows) {
        expect(Process.runSync('mkfifo', [lock]).exitCode, 0);
        expect(() => writeSharedHelper(file, 'codex'), throwsA(isA<FileSystemException>()));
        File(lock).deleteSync();
      }
      final other = File(p.join(tmp.path, 'other'))..writeAsStringSync('keep');
      if (!Platform.isWindows) Process.runSync('chmod', ['0644', other.path]);
      createHardLink(other.path, lock);
      expect(() => writeSharedHelper(file, 'codex'), throwsA(isA<FileSystemException>()));
      expect(other.readAsStringSync(), 'keep');
      if (!Platform.isWindows) {
        expect(FileStat.statSync(other.path).mode & 0x1ff, 0x1a4, reason: 'the other file keeps 0644');
      }
      expect(File(file).existsSync(), isFalse);
    });
  });
}
