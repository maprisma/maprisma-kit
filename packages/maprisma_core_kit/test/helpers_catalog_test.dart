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
  bool stdin = true,
  bool verified = false,
  Object? ask = const {},
}) => {
  'id': id,
  'name': id.toUpperCase(),
  'command': id,
  'ask': ask == null ? null : {'argv': argv ?? [id, '-p'], 'stdin': stdin},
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
    // 7: an installed helpers.json of Maprisma 2.2.5 or older (version 6, Copilot without
    // --deny-tool=read / --disable-builtin-mcps) is not picked over the shipped catalog.
    expect(c.version, greaterThanOrEqualTo(7));
    final ids = [for (final h in c.helpers) h.id];
    expect(ids.take(2), ['claude', 'codex']);
    expect(ids, isNot(contains('gemini')));
    expect(c.helpers.firstWhere((h) => h.id == 'claude').verified, isTrue);
  });

  test('shippedHelpersCatalog is memoized and parsed only once', () {
    final first = shippedHelpersCatalog;
    final second = shippedHelpersCatalog;
    expect(identical(first.helpers, second.helpers), isTrue);
  });

  test('parseHelpersCatalog filters broken and duplicate entries', () {
    final c = parseHelpersCatalog(_catalogText(3, [
      _entry('good', verified: true),
      _entry('noask', ask: null),
      _entry('../evil'),
      {'id': 'path', 'command': '/bin/sh', 'ask': {'argv': ['/bin/sh'], 'stdin': true}},
      _entry('argvprompt', argv: ['argvprompt', '-p', '{prompt}'], stdin: false),
      _entry('both', argv: ['both', '-p', '{prompt}']),
      _entry('inside', argv: ['inside', '--q={prompt}']),
      _entry('nostdin', argv: ['nostdin', '-p'], stdin: false),
      _entry('nul', argv: ['nul', 'a\x00b']),
      _entry('piped', argv: ['piped', '-']),
      {'id': 'good', 'command': 'again', 'ask': {'argv': ['again'], 'stdin': true}},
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

  test('every shipped helper gets the prompt on stdin, never in argv', () {
    const secret = '--secret-favorite-nickname\x00 my private question';
    for (final h in shippedHelpersCatalog.helpers) {
      expect(h.stdin, isTrue, reason: h.id);
      expect(h.argv.any((a) => a.contains(helperPrompt)), isFalse, reason: h.id);
      final argv = catalogAskArgv(h, '/x/${h.id}', secret);
      expect(argv.first, '/x/${h.id}', reason: h.id);
      for (final a in argv) {
        expect(a, isNot(contains('secret-favorite-nickname')), reason: h.id);
        expect(a, isNot(contains('my private question')), reason: h.id);
      }
      expect(argv.fold<int>(0, (n, a) => n + a.length), lessThan(256), reason: h.id);
    }
    expect(utf8.decode(catalogAskStdin(secret)), '--secret-favorite-nickname my private question');
    final big = 'y' * (argvPromptMax + 1);
    expect(catalogAskStdin(big).length, argvPromptMax + 1);

    List<String> argvOf(String id) =>
        catalogAskArgv(shippedHelpersCatalog.helpers.firstWhere((h) => h.id == id), '/x/$id', 'Q');
    expect(argvOf('agy'), [
      '/x/agy', '--input-format', 'stream-json', '--output-format', 'stream-json', '--mode=plan', '--sandbox',
    ]);
    expect(argvOf('cursor-agent'), ['/x/cursor-agent', '-p', '--mode', 'ask', '--sandbox', 'enabled', '--output-format', 'text']);
    expect(argvOf('copilot'), [
      '/x/copilot', '-s', '--no-ask-user', '--deny-tool=shell', '--deny-tool=write', '--deny-tool=read',
      '--deny-tool=url', '--deny-tool=memory', '--disable-builtin-mcps',
    ]);
    expect(argvOf('grok'), [
      '/x/grok', '--no-auto-update', '-p', '--output-format', 'plain', '--permission-mode', 'dontAsk', '--sandbox', 'read-only',
    ]);
    expect(argvOf('omp'), ['/x/omp', '-p', '--no-tools', '--no-extensions']);
    expect(argvOf('openclaw'), [
      '/x/openclaw', 'agent', 'exec', '--config-override', '{"tools":{"deny":["*"]}}', '--message-file', '-',
    ]);
    expect(argvOf('hermes'), ['/x/hermes', 'chat', '--query-file', '-', '--oneshot', '-t', 'todo', '--ignore-rules']);
    expect(argvOf('codex').last, '-');
  });

  test('agy (stream-json) gets one NDJSON user message and answers with a result event', () {
    final agy = shippedHelpersCatalog.helpers.firstWhere((h) => h.id == 'agy');
    expect(catalogAskFormat(agy), 'stream-json');
    final data = utf8.decode(catalogAskStdin('Say "hi"\nplease', helper: agy));
    expect(data.endsWith('\n'), isTrue);
    expect('\n'.allMatches(data).length, 1);
    expect(jsonDecode(data), {
      'event': 'user',
      'message': {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': 'Say "hi"\nplease'},
        ],
      },
    });
    const out = '{"event":"init","conversation_id":"c","init":{"cwd":"/tmp"}}\n'
        '{"event":"step_update","step_update":{"state":"ACTIVE","text_delta":"NDJSON_OK"}}\n'
        '{"event":"result","result":{"status":"SUCCESS","response":"NDJSON_OK\\n","num_turns":1}}\n';
    expect(catalogAskAnswer(agy, out), 'NDJSON_OK\n');
    expect(
      () => catalogAskAnswer(agy, '{"event":"result","result":{"status":"ERROR","error":"not signed in"}}'),
      throwsA(isA<StateError>().having((e) => e.message, 'message', 'not signed in')),
    );
    expect(() => catalogAskAnswer(agy, 'flag needs an argument: -p'), throwsFormatException);
    final claude = shippedHelpersCatalog.helpers.firstWhere((h) => h.id == 'claude');
    expect(catalogAskFormat(claude), 'text');
    expect(utf8.decode(catalogAskStdin('Q', helper: claude)), 'Q');
    expect(catalogAskAnswer(claude, 'plain answer'), 'plain answer');
  });

  test('catalogAskArgv refuses a helper that would put the prompt in argv', () {
    const noStdin = (id: 'bad1', name: 'Bad', command: 'bad', argv: ['bad', '-p'], stdin: false, verified: false);
    const placeholder = (id: 'bad2', name: 'Bad', command: 'bad', argv: ['bad', '-p', '{prompt}'], stdin: true, verified: false);
    const inside = (id: 'bad3', name: 'Bad', command: 'bad', argv: ['bad', '--q={prompt}'], stdin: true, verified: false);
    for (final h in [noStdin, placeholder, inside]) {
      expect(() => catalogAskArgv(h, '/x/bad', 'Q'), throwsArgumentError, reason: h.id);
    }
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
    expect(await findHelperCommand('toolx', home, env), predicate<String>((path) => p.equals(path, localBin.path)));
    expect(await findHelperCommand('../bad', home, env), isNull);
    expect(miseShims(home, {'MISE_DATA_DIR': '/m'}), p.join('/m', 'shims'));
  });

  test('effectiveHelperEnvironment and findHelperCommand load PATH from environment.d/*.conf', () async {
    final home = p.join(tmp.path, 'home');
    final customBin = p.join(tmp.path, 'shared-ai-bin');
    Directory(home).createSync();
    Directory(customBin).createSync();
    for (final name in ['agy', 'pi']) {
      final f = File(p.join(customBin, name))..writeAsStringSync('#!/bin/sh\n');
      chmodPath(f.path, 0x1ed);
    }
    File(p.join(home, '.config', 'environment.d', '90-shared-ai.conf'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('# Shared AI tools\nPATH=$customBin:\$PATH\n');

    final baseEnv = {'HOME': home, 'PATH': '/usr/bin:/bin'};
    final enriched = effectiveHelperEnvironment(baseEnv, home: home);
    expect(enriched['PATH'], '$customBin:/usr/bin:/bin');
    expect(baseEnv['PATH'], '/usr/bin:/bin', reason: 'caller map is not mutated');

    expect(await findHelperCommand('agy', home, baseEnv), p.join(customBin, 'agy'));
    expect(await findHelperCommand('pi', home, baseEnv), p.join(customBin, 'pi'));
  }, skip: Platform.isWindows ? 'systemd environment.d uses Unix PATH entries' : false);
}
