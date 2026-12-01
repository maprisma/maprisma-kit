import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/ai.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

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
    expect(FileStat.statSync(p.dirname(file)).mode & 0x1ff, 0x1c0);
    expect(FileStat.statSync(file).mode & 0x1ff, 0x180);

    // Preserve unknown keys across updates.
    File(file).writeAsStringSync('${jsonEncode({'helper': 'codex', 'ask_ai': {'data': {'mail': true}}})}\n');
    writeSharedHelper(file, 'claude');
    expect(readSharedObject(file), {'helper': 'claude', 'ask_ai': {'data': {'mail': true}}});

    expect(() => writeSharedHelper(file, '../evil'), throwsArgumentError);
    expect(resolveSharedHelper('codex', ['claude', 'codex']), 'codex');
    expect(resolveSharedHelper('missing', ['claude', 'codex']), 'claude');
    expect(resolveSharedHelper('auto', []), isNull);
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
}
