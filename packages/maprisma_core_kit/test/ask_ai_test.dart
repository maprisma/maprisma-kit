import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:maprisma_core_kit/ai.dart';
import 'package:maprisma_core_kit/errors.dart';
import 'package:maprisma_core_kit/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('netlink_sock_diag & port trust', () {
    test('portIsTrusted enforces own UID and system UIDs and fails closed', () {
      expect(portIsTrusted(8080, lister: (_) => null, uid: 1000), isFalse);
      expect(portIsTrusted(8080, lister: (_) => const [], uid: 1000), isNull);
      expect(portIsTrusted(8080, lister: (_) => const [(2, 1000)], uid: 1000), isTrue);
      expect(portIsTrusted(8080, lister: (_) => const [(2, 999)], uid: 1000), isTrue);
      expect(portIsTrusted(8080, lister: (_) => const [(2, 1000), (10, 2000)], uid: 1000), isFalse);
    });

    test('loopback port is reachable but trusted only with Linux ownership evidence', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      expect(portIsTrusted(server.port), Platform.isWindows ? isFalse : isTrue);
      expect(await portOpen(localHost, server.port), isTrue);
    });
  });

  group('local_servers & Ollama cloud filter', () {
    test('parseDirectLocalHelper and model name filters', () {
      expect(parseDirectLocalHelper('llama:qwen3-8b')?.$2, 'qwen3-8b');
      expect(parseDirectLocalHelper('ollama:llama3.2:latest')?.$2, 'llama3.2:latest');
      expect(parseDirectLocalHelper('llama:../etc/passwd'), isNull);
      expect(parseDirectLocalHelper('claude'), isNull);
      expect(isValidLocalChatModel('qwen3-8b'), isTrue);
      expect(isValidLocalChatModel('nomic-embed-text'), isFalse);
      expect(isValidLocalChatModel('whisper-large-v3'), isFalse);
    });

    test('Ollama cloud checks fail closed', () {
      expect(ollamaCloudName('gpt-oss:120b-cloud'), isTrue);
      expect(ollamaCloudName('glm-4.6:cloud'), isTrue);
      expect(ollamaCloudName('qwen3:8b'), isFalse);
      expect(ollamaRemoteEntry({'remote_host': 'https://ollama.com'}), isTrue);
      expect(ollamaRemoteEntry({'remote_host': ''}), isFalse);
      expect(ollamaShowIsLocal('qwen3:8b', {'details': {'family': 'qwen3'}}), isTrue);
      expect(ollamaShowIsLocal('qwen3:cloud', {'details': {'family': 'qwen3'}}), isFalse);
      expect(ollamaShowIsLocal('qwen3:8b', {'details': {'family': 'qwen3'}, 'remote_model': 'x'}), isFalse);
      expect(ollamaShowIsLocal('qwen3:8b', null), isFalse);

      final cloudRow = ollamaHelperState('glm:cloud', const {}, appName: 'Chords');
      expect(cloudRow['signed_in'], isFalse);
      expect(cloudRow['kind'], 'cloud');
      expect(cloudRow['note'], contains('Chords'));
    });

    test('llamaServerHelpers emits no_models row for unloadable presets and loadable models otherwise', () {
      final home = TempHome();
      addTearDown(home.dispose);
      final presetsOnly = [
        {
          'id': 'gemma-preset',
          'source': 'preset',
          'status': {'value': 'unloaded', 'args': ['--alias', 'gemma-preset']},
        },
      ];
      final noModels = llamaServerHelpers(presetsOnly, environment: home.environment, configHome: home.config);
      expect(noModels, hasLength(1));
      expect(noModels.first['no_models'], isTrue);
      expect(noModels.first['signed_in'], isFalse);

      final loadable = [
        {'id': 'qwen3-8b'},
        {'id': 'bge-embed-large'},
      ];
      final models = llamaServerHelpers(loadable, environment: home.environment, configHome: home.config);
      expect(models.map((m) => m['id']), ['llama:qwen3-8b']);
    });

    test('unchunk decodes valid chunked bodies and rejects malformed input', () {
      final body = Uint8List.fromList(utf8.encode('5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n'));
      expect(utf8.decode(unchunk(body)!), 'hello world');
      expect(unchunk(Uint8List.fromList(utf8.encode('zz\r\nbad\r\n'))), isNull);
      expect(unchunk(Uint8List.fromList(utf8.encode('7ffffffffffffffe\r\nhi\r\n'))), isNull);
    });

    test('piModels and hermesModel read loopback configs safely', () {
      final home = TempHome();
      addTearDown(home.dispose);
      File(p.join(home.path, '.pi/agent/models.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({
            'providers': {
              'local': {
                'baseUrl': 'http://127.0.0.1:8080/v1',
                'models': [
                  {'id': 'qwen3'},
                  {'id': 'nomic-embed'},
                ],
              },
              'cloud': {'baseUrl': 'https://api.example.com/v1', 'models': ['gpt-5']},
            },
          }),
        );
      File(p.join(home.path, '.pi/agent/settings.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync(jsonEncode({'defaultProvider': 'local', 'defaultModel': 'qwen3'}));
      final pi = piModels(home.path);
      expect(pi.provider, 'local');
      expect(pi.model, 'qwen3');
      expect(pi.local.map((m) => localHelperId(m)), ['pi:local/qwen3']);

      File(p.join(home.path, '.hermes/config.yaml'))
        ..createSync(recursive: true)
        ..writeAsStringSync('''
model:
  default: llama3.2
  provider: ollama
providers:
  ollama:
    api: http://127.0.0.1:11434
''');
      final hermes = hermesModel(home.path);
      expect(hermes.model, 'llama3.2');
      expect(hermes.local?.port, 11434);
    });

    test('discoverDirectLocalModels probes loopback servers and orders non-Ollama before Ollama', () async {
      final llamaSrv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final ollamaSrv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await llamaSrv.close(force: true);
        await ollamaSrv.close(force: true);
      });
      llamaSrv.listen((req) {
        req.response
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'data': [{'id': 'qwen3-8b'}, {'id': 'whisper-tiny'}]}))
          ..close();
      });
      ollamaSrv.listen((req) {
        req.response
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'models': [
                {'name': 'llama3.2:latest'},
                {'name': 'glm-4.6:cloud'},
              ],
            }),
          )
          ..close();
      });

      final servers = <DirectLocalServer>[
        (idPrefix: 'ollama', label: 'Ollama', port: ollamaSrv.port, listPath: '/api/tags', chatPath: '/api/chat', isOllama: true),
        (idPrefix: 'llama', label: 'llama.cpp', port: llamaSrv.port, listPath: '/v1/models', chatPath: '/v1/chat/completions', isOllama: false),
      ];
      final discovered = await discoverDirectLocalModels(
        servers: servers,
        filterOllamaCloud: true,
        trustPort: Platform.isWindows ? (port) => port == llamaSrv.port || port == ollamaSrv.port : null,
      );
      expect(discovered.map((e) => e['id']).toList(), ['llama:qwen3-8b', 'ollama:llama3.2:latest', 'ollama:glm-4.6:cloud']);
      expect(discovered[2]['signed_in'], isFalse);
    });
  });

  group('ask_helpers & AppAiSettings', () {
    test('withWebTools swaps off/on flags for Claude and leaves others unchanged', () {
      final claude = askHelperFor('claude')!;
      expect(canSearchWeb('claude'), isTrue);
      expect(canSearchWeb('pi'), isFalse);
      final withWeb = withWebTools(claude, claude.argv);
      expect(withWeb, contains('WebSearch,WebFetch'));
      expect(withWeb, isNot(contains('')));
    });

    test('AppAiSettings enforces 3-state enabled and fail-closed explicit helper', () {
      const auto = AppAiSettings();
      expect(auto.isEffectiveEnabled(anyReady: true), isTrue);
      expect(auto.isEffectiveEnabled(anyReady: false), isFalse);
      expect(auto.resolveHelper(['claude', 'ollama:m', 'llama:q']), 'llama:q');

      const explicit = AppAiSettings(enabled: true, helper: 'ollama:missing');
      expect(explicit.isEffectiveEnabled(anyReady: false), isTrue);
      expect(explicit.resolveHelper(['claude', 'llama:q']), isNull);
    });

    test('8-language askCatalog covers every template in all 8 languages', () {
      for (final lang in const ['en', 'de', 'fr', 'es', 'it', 'pt', 'nl', 'pl']) {
        expect(askCatalog[lang]?.keys.toSet(), askTemplates.toSet(), reason: lang);
      }
      expect(askText('de', '{0} is not running', ['Ollama']), 'Ollama läuft nicht');
    });
  });

  group('AskRunner, extractJsonObject & FakeAskRunner', () {
    test('helperEnv strips unrelated provider API keys', () {
      final claude = askHelperFor('claude')!;
      final env = helperEnv(
        claude,
        {'PATH': '/usr/bin', 'ANTHROPIC_API_KEY': 'ak', 'OPENAI_API_KEY': 'ok', 'SECRET': 'nope'},
        '/tmp/home',
      );
      expect(env['ANTHROPIC_API_KEY'], 'ak');
      expect(env.containsKey('OPENAI_API_KEY'), isFalse);
      expect(env.containsKey('SECRET'), isFalse);
      expect(env['HOME'], '/tmp/home');
    });

    test('extractJsonObject parses plain, fenced, and prose-wrapped JSON', () {
      expect(extractJsonObject('{"ok": true}'), {'ok': true});
      expect(extractJsonObject('```json\n{"a": 1}\n```'), {'a': 1});
      expect(extractJsonObject('Sure! Here it is: {"msg": "hi {x}"} thanks.'), {'msg': 'hi {x}'});
      expect(extractJsonObject('no json here'), isNull);
    });

    test('AskRunner direct local chat (OpenAI & Ollama + cloud rejection + error mapping)', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
        if (req.uri.path == '/v1/chat/completions') {
          req.response
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'choices': [{'message': {'content': 'reply:${body['model']}'}}]}))
            ..close();
        } else if (req.uri.path == '/api/show') {
          final isRemote = body['model'] == 'remote-alias';
          req.response
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'details': {'family': 'qwen'}, if (isRemote) 'remote_host': 'https://ollama.com'}))
            ..close();
        } else if (req.uri.path == '/api/chat') {
          req.response
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'message': {'content': 'ollama:${body['model']}'}}))
            ..close();
        }
      });

      final servers = <DirectLocalServer>[
        (idPrefix: 'llama', label: 'llama.cpp', port: server.port, listPath: '/v1/models', chatPath: '/v1/chat/completions', isOllama: false),
        (idPrefix: 'ollama', label: 'Ollama', port: server.port, listPath: '/api/tags', chatPath: '/api/chat', isOllama: true),
      ];
      final runner = AskRunner(
        home: '/',
        environment: const {},
        localServers: servers,
        rejectOllamaCloud: true,
        trustPort: Platform.isWindows ? (port) => port == server.port : null,
      );

      expect(await runner.run('llama:qwen3', 'hi'), 'reply:qwen3');
      expect(await runner.run('ollama:local-qwen', 'hi'), 'ollama:local-qwen');
      await expectLater(runner.run('ollama:glm:cloud', 'hi'), throwsA(isA<HelperNotLocal>()));
      await expectLater(runner.run('ollama:remote-alias', 'hi'), throwsA(isA<HelperNotLocal>()));

      // Untrusted port is refused cleanly and describes via describeError.
      final untrusted = AskRunner(home: '/', environment: const {}, localServers: servers, trustPort: (_) => false);
      try {
        await untrusted.run('llama:qwen3', 'hi');
        fail('expected AskError');
      } on AskError catch (e) {
        expect(describeError(e), contains('not your model server'));
      }

      // verifyPeer runs before any bytes are written to the socket.
      final raw = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(raw.close);
      final received = <int>[];
      raw.listen((s) {
        s.listen(received.addAll, onError: (_) {});
      });
      final peerRefused = AskRunner(
        home: '/',
        environment: const {},
        localServers: [
          (
            idPrefix: 'llama',
            label: 'llama.cpp',
            port: raw.port,
            listPath: '/v1/models',
            chatPath: '/v1/chat/completions',
            isOllama: false,
          ),
        ],
        trustPort: (_) => true,
        verifyPeer: (_, _) async => throw StateError('peer refused'),
      );
      await expectLater(
        peerRefused.run('llama:qwen3', 'secret'),
        throwsA(isA<AskError>().having((e) => e.message, 'message', contains('peer refused'))),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(received, isEmpty);
    });

    test('CLI runner refuses missing isolation tools and honors cancellation before launch', () async {
      final home = TempHome();
      addTearDown(home.dispose);
      final runner = AskRunner(home: home.path, environment: {'HOME': home.path, 'PATH': ''});
      await expectLater(
        runner.run('claude', 'ignored'),
        throwsA(isA<AskError>().having((e) => e.message, 'message', contains('setsid'))),
      );
      final session = runner.begin();
      runner.cancel();
      expect(session.cancelled, isTrue);
      await expectLater(runner.run('claude', 'ignored', session: session), throwsA(isA<AskError>()));
      runner.end(session);
      expect(runner.busy, isFalse);
    });

    test('AskRunner kills leftover group children on exit and enforces deadline on detached stdout', () async {
      final home = TempHome();
      addTearDown(home.dispose);
      final bin = Directory(p.join(home.path, 'bin'))..createSync(recursive: true);
      final fake = File(p.join(bin.path, 'claude'))
        ..writeAsStringSync('#!/bin/sh\ncat > /dev/null\nsleep 60 &\necho \$! > "\$HOME/child"\nprintf ok\n');
      Process.runSync('chmod', ['+x', fake.path]);

      final env = {'HOME': home.path, 'PATH': '${bin.path}:/usr/bin:/bin'};
      final runner = AskRunner(home: home.path, environment: env);
      expect(await runner.run('claude', 'q', timeout: const Duration(seconds: 5)), 'ok');
      final childPid = int.parse(File(p.join(home.path, 'child')).readAsStringSync().trim());
      addTearDown(() => Process.killPid(childPid, ProcessSignal.sigkill));
      var alive = true;
      for (var i = 0; i < 40; i++) {
        final stat = File('/proc/$childPid/stat');
        if (!stat.existsSync() || stat.readAsStringSync().contains(') Z ')) {
          alive = false;
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(alive, isFalse);

      // Detached child holding stdout open must still time out at the deadline.
      fake.writeAsStringSync('#!/bin/sh\ncat > /dev/null\nsetsid sleep 60 &\necho \$! > "\$HOME/detached"\nsleep 0.2\nprintf ok\n');
      await expectLater(
        runner.run('claude', 'q', timeout: const Duration(milliseconds: 800)),
        throwsA(isA<AskError>().having((e) => e.message, 'message', contains('no answer in time'))),
      );
      final detachedPid = int.tryParse(File(p.join(home.path, 'detached')).readAsStringSync().trim());
      if (detachedPid != null) Process.killPid(detachedPid, ProcessSignal.sigkill);
    }, skip: Platform.isWindows ? 'Linux process groups, setsid and /proc' : false);

    test('AskRunner runs a fake CLI helper on PATH and honors AskSession cancel', () async {
      final home = TempHome();
      addTearDown(home.dispose);
      final bin = Directory(p.join(home.path, 'bin'))..createSync(recursive: true);
      final fakeClaude = File(p.join(bin.path, 'claude'))
        ..writeAsStringSync('#!/bin/sh\ncat\n');
      Process.runSync('chmod', ['+x', fakeClaude.path]);

      final env = {'HOME': home.path, 'PATH': '${bin.path}:/usr/bin:/bin'};
      final runner = AskRunner(home: home.path, environment: env);
      expect(await runner.run('claude', 'hello-kit'), 'hello-kit');

      // Non-zero exit with partial stdout must fail, never return partial output.
      fakeClaude.writeAsStringSync('#!/bin/sh\necho partial; echo boom >&2; exit 2\n');
      await expectLater(runner.run('claude', 'hi'), throwsA(isA<AskError>()));

      // A helper without {answer} ignores an answer.txt dropped into its working directory.
      fakeClaude.writeAsStringSync('#!/bin/sh\necho hijacked > answer.txt; echo real-stdout\n');
      expect((await runner.run('claude', 'hi')).trim(), 'real-stdout');

      final session = runner.begin();
      runner.cancel();
      expect(session.cancelled, isTrue);
      await expectLater(runner.run('claude', 'ignored', session: session), throwsA(isA<AskError>()));
      runner.end(session);
      expect(runner.busy, isFalse);
    }, skip: Platform.isWindows ? 'CLI jail requires util-linux setsid and prlimit' : false);

    test('FakeAskRunner records calls and supports session cancel', () async {
      final fake = FakeAskRunner(onRun: (c) async => 'ok:${c.helperId}:${c.prompt}');
      expect(await fake.run('claude', 'ping', web: true), 'ok:claude:ping');
      expect(fake.calls.single.web, isTrue);
      final s = fake.begin();
      fake.cancel();
      await expectLater(fake.run('claude', 'nope', session: s), throwsA(isA<AskError>()));
      fake.end(s);
      expect(fake.busy, isFalse);
    });
  });
}
