import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/ai.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

String _catalogText(int version, List<Object?> helpers) => jsonEncode({'version': version, 'helpers': helpers});

Map<String, Object?> _entry(
  String id, {
  List<Object?>? argv,
  bool stdin = false,
  bool verified = false,
  Object? ask = const {},
}) => {
  'id': id,
  'name': id.toUpperCase(),
  'command': id,
  'ask': ask == null ? null : {'argv': argv ?? [id, '-p', '{prompt}'], 'stdin': stdin},
  'verified': verified,
};

void main() {
  late Directory tmp;
  late String savedPath;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('kit-helpers-');
    savedPath = systemHelpersCatalog;
    systemHelpersCatalog = p.join(tmp.path, 'usr/lib/maprisma/data/helpers.json');
  });

  tearDown(() {
    systemHelpersCatalog = savedPath;
    tmp.deleteSync(recursive: true);
  });

  test('shippedHelpersCatalog parses cleanly with Claude Code and Codex first', () {
    final c = shippedHelpersCatalog;
    expect(c.version, greaterThanOrEqualTo(2));
    final ids = [for (final h in c.helpers) h.id];
    expect(ids.take(2), ['claude', 'codex']);
    expect(ids, isNot(contains('gemini')));
    expect(c.helpers.firstWhere((h) => h.id == 'claude').verified, isTrue);
  });

  test('parseHelpersCatalog filters broken and duplicate entries', () {
    final c = parseHelpersCatalog(_catalogText(3, [
      _entry('good', verified: true),
      _entry('noask', ask: null),
      _entry('../evil'),
      {'id': 'path', 'command': '/bin/sh', 'ask': {'argv': ['/bin/sh', '{prompt}']}},
      _entry('noprompt', argv: ['noprompt', '-p']),
      _entry('nul', argv: ['nul', 'a\x00b', '{prompt}']),
      _entry('piped', argv: ['piped', '-'], stdin: true),
      {'id': 'good', 'command': 'again', 'ask': {'argv': ['again', '{prompt}']}},
    ]))!;
    expect(c.version, 3);
    expect([for (final h in c.helpers) h.id], ['good', 'piped']);
    expect(parseHelpersCatalog('bad json'), isNull);
    expect(parseHelpersCatalog('{}'), isNull);
  });

  test('helpersCatalog picks newer or equal installed catalog over shipped', () {
    final shipped = shippedHelpersCatalog;
    expect(helpersCatalog().version, shipped.version);

    void writeSystem(String text) => File(systemHelpersCatalog)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);

    writeSystem(_catalogText(shipped.version, [_entry('newer')]));
    expect([for (final h in helpersCatalog().helpers) h.id], ['newer']);

    writeSystem(_catalogText(shipped.version - 1, [_entry('older')]));
    expect(helpersCatalog().helpers.first.id, 'claude');
  });

  test('catalogAskArgv escapes leading dashes, strips NULs, and handles stdin helpers', () {
    final c = parseHelpersCatalog(_catalogText(1, [
      _entry('a', argv: ['a', '-p', '{prompt}', '--x', 'y']),
      _entry('s', argv: ['s', '-p', '{prompt}', '-'], stdin: true),
    ]))!.helpers;
    expect(catalogAskArgv(c[0], '/bin/a', '--help'), ['/bin/a', '-p', ' --help', '--x', 'y']);
    expect(catalogAskArgv(c[0], '/bin/a', 'a\x00b'), ['/bin/a', '-p', 'ab', '--x', 'y']);
    expect(catalogAskArgv(c[1], '/bin/s', 'hi'), ['/bin/s', '-p', '-']);
  });

  test('findHelperCommand checks PATH, ~/.local/bin, ~/.npm-global/bin, and mise shims', () async {
    final home = p.join(tmp.path, 'home');
    final bin = p.join(tmp.path, 'bin');
    Directory(home).createSync();
    Directory(bin).createSync();
    final env = {'PATH': bin};

    expect(await findHelperCommand('toolx', home, env), isNull);
    final localBin = File(p.join(home, '.local', 'bin', 'toolx'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\n');
    chmodPath(localBin.path, 0x1ed);
    expect(await findHelperCommand('toolx', home, env), localBin.path);
    expect(await findHelperCommand('../bad', home, env), isNull);
    expect(miseShims(home, {'MISE_DATA_DIR': '/m'}), '/m/shims');
  });
}
