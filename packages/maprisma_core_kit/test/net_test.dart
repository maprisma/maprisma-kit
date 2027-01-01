import 'dart:async';
import 'dart:io';

import 'package:maprisma_core_kit/net.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'hard_link.dart';
import 'private_expectations.dart';

final class _EtagFetcher implements Fetcher {
  final etags = <String?>[];
  @override
  Future<Reply> get(String url, {Map<String, String> headers = const {}, int maxBytes = 8 << 20, String? etag}) async {
    etags.add(etag);
    return etag == '"e1"' ? Reply(304, '') : Reply(200, '{"a":1}', etag: '"e1"', next: 'https://api.example/p2');
  }
}

SecurityContext _makeSelfSignedContext(Directory dir) {
  final certPath = p.join(dir.path, 'cert.pem');
  final keyPath = p.join(dir.path, 'key.pem');
  // Git for Windows includes OpenSSL outside the default PATH.
  var openssl = 'openssl';
  if (Platform.isWindows) {
    final git = Process.runSync('where.exe', ['git.exe']);
    for (final exe in git.stdout.toString().split('\n')) {
      if (exe.trim().isEmpty) continue;
      final bundled = p.join(File(exe.trim()).parent.parent.path, 'usr', 'bin', 'openssl.exe');
      if (File(bundled).existsSync()) {
        openssl = bundled;
        break;
      }
    }
  }
  final res = Process.runSync(openssl, [
    'req',
    '-x509',
    '-newkey',
    'rsa:2048',
    '-keyout',
    keyPath,
    '-out',
    certPath,
    '-days',
    '1',
    '-nodes',
    '-subj',
    '/CN=127.0.0.1',
  ]);
  if (res.exitCode != 0) {
    throw StateError('openssl failed: ${res.stderr}');
  }
  return SecurityContext()
    ..useCertificateChain(certPath)
    ..usePrivateKey(keyPath);
}

IoFetcher _loopbackFetcher({Duration timeout = const Duration(seconds: 5), int maxRedirects = 3}) {
  final client = HttpClient()..badCertificateCallback = (_, _, _) => true;
  return IoFetcher(timeout: timeout, maxRedirects: maxRedirects, client: client);
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('kit-net-'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('IoFetcher refuses non-https URLs and uses custom formatter', () async {
    final fetcher = IoFetcher(
      userAgent: 'maprisma-test/1.0',
      formatMessage: (tpl, vals) => 'CUSTOM: $tpl -> ${vals.join(",")}',
    );
    addTearDown(fetcher.close);

    await expectLater(
      fetcher.get('http://example.com/data'),
      throwsA(isA<FetchError>().having((e) => e.message, 'message', contains('CUSTOM:'))),
    );
    await expectLater(
      fetcher.get('file:///etc/passwd'),
      throwsA(isA<FetchError>()),
    );
  });

  group('IoFetcher loopback HTTPS invariants', () {
    late SecurityContext tls;
    setUp(() => tls = _makeSelfSignedContext(tmp));

    test('refuses https -> http redirect', () async {
      final server = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, tls);
      addTearDown(server.close);
      server.listen((req) {
        req.response.statusCode = HttpStatus.found;
        req.response.headers.set(HttpHeaders.locationHeader, 'http://127.0.0.1:80/insecure');
        req.response.close();
      });

      final fetcher = _loopbackFetcher();
      addTearDown(fetcher.close);
      await expectLater(
        fetcher.get('https://127.0.0.1:${server.port}/start'),
        throwsA(isA<FetchError>().having((e) => e.message, 'message', contains('Only https'))),
      );
    });

    test('strips Authorization, Proxy-Authorization, and Cookie on cross-origin redirect, keeps on same-origin', () async {
      final seenSame = <String, String?>{};
      final seenCross = <String, String?>{};

      final server2 = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, tls);
      addTearDown(server2.close);
      server2.listen((req) {
        seenCross['authorization'] = req.headers.value(HttpHeaders.authorizationHeader);
        seenCross['proxy-authorization'] = req.headers.value('proxy-authorization');
        seenCross['cookie'] = req.headers.value(HttpHeaders.cookieHeader);
        seenCross['x-custom'] = req.headers.value('x-custom');
        req.response.write('cross-ok');
        req.response.close();
      });

      final server1 = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, tls);
      addTearDown(server1.close);
      server1.listen((req) {
        if (req.uri.path == '/same') {
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set(HttpHeaders.locationHeader, '/same-dest');
          req.response.close();
        } else if (req.uri.path == '/same-dest') {
          seenSame['authorization'] = req.headers.value(HttpHeaders.authorizationHeader);
          seenSame['proxy-authorization'] = req.headers.value('proxy-authorization');
          seenSame['cookie'] = req.headers.value(HttpHeaders.cookieHeader);
          req.response.write('same-ok');
          req.response.close();
        } else {
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set(HttpHeaders.locationHeader, 'https://127.0.0.1:${server2.port}/final');
          req.response.close();
        }
      });

      final fetcher = _loopbackFetcher();
      addTearDown(fetcher.close);
      const authHeaders = {
        'Authorization': 'Bearer secret-token',
        'Proxy-Authorization': 'Basic proxy-creds',
        'Cookie': 'session=abc',
        'X-Custom': 'keep-me',
      };

      final sameReply = await fetcher.get('https://127.0.0.1:${server1.port}/same', headers: authHeaders);
      expect(sameReply.body, 'same-ok');
      expect(seenSame['authorization'], 'Bearer secret-token');
      expect(seenSame['proxy-authorization'], 'Basic proxy-creds');
      expect(seenSame['cookie'], 'session=abc');

      final crossReply = await fetcher.get('https://127.0.0.1:${server1.port}/cross', headers: authHeaders);
      expect(crossReply.body, 'cross-ok');
      expect(seenCross['authorization'], isNull);
      expect(seenCross['proxy-authorization'], isNull);
      expect(seenCross['cookie'], isNull);
      expect(seenCross['x-custom'], 'keep-me');
    });

    test('enforces redirect count limit', () async {
      final server = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, tls);
      addTearDown(server.close);
      server.listen((req) {
        final step = int.parse(req.uri.path.substring(1));
        if (step > 0) {
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set(HttpHeaders.locationHeader, '/${step - 1}');
        } else {
          req.response.write('reached');
        }
        req.response.close();
      });

      final fetcher = _loopbackFetcher(maxRedirects: 2);
      addTearDown(fetcher.close);
      expect((await fetcher.get('https://127.0.0.1:${server.port}/2')).body, 'reached');
      await expectLater(
        fetcher.get('https://127.0.0.1:${server.port}/3'),
        throwsA(isA<FetchError>().having((e) => e.message, 'message', contains('Too many redirects'))),
      );
    });

    test('enforces maxBytes cap and aborts on timeout', () async {
      final server = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, tls);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path == '/big') {
          req.response.write('x' * 500);
          await req.response.close();
        } else if (req.uri.path == '/slow') {
          req.response.write('start');
          await req.response.flush();
          await Future<void>.delayed(const Duration(seconds: 5));
          try {
            await req.response.close();
          } on Object {
            // client aborted
          }
        }
      });

      final fetcher = _loopbackFetcher(timeout: const Duration(milliseconds: 200));
      addTearDown(fetcher.close);

      await expectLater(
        fetcher.get('https://127.0.0.1:${server.port}/big', maxBytes: 100),
        throwsA(isA<FetchError>().having((e) => e.message, 'message', contains('too large'))),
      );
      await expectLater(
        fetcher.get('https://127.0.0.1:${server.port}/slow'),
        throwsA(isA<FetchError>().having((e) => e.message, 'message', contains('in time'))),
      );
    });
  });

  group('v0.3.2 round 2: bad addresses and redirect bodies', () {
    late SecurityContext tls;
    setUp(() => tls = _makeSelfSignedContext(tmp));

    test('no host or a bad port is a FetchError, never an ArgumentError', () async {
      final fetcher = IoFetcher();
      addTearDown(fetcher.close);
      for (final url in ['https://', 'https:///path', 'https://example.com:99999/']) {
        await expectLater(fetcher.get(url), throwsA(isA<FetchError>()), reason: url);
      }
    });

    test('a redirect to no host is refused without reading its endless body; a bad etag is ignored', () async {
      final server = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, tls);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path == '/nohost') {
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set(HttpHeaders.locationHeader, 'https:///path');
          req.response.bufferOutput = false;
          try {
            for (var i = 0; i < 400; i++) {
              req.response.add(List.filled(64 * 1024, 120));
              await req.response.flush();
            }
            await req.response.close();
          } on Object {
            // the client dropped the connection
          }
        } else {
          req.response.write('ok');
          await req.response.close();
        }
      });
      final fetcher = _loopbackFetcher(timeout: const Duration(seconds: 10));
      addTearDown(fetcher.close);
      final clock = Stopwatch()..start();
      await expectLater(
        fetcher.get('https://127.0.0.1:${server.port}/nohost'),
        throwsA(isA<FetchError>().having((e) => e.message, 'message', contains('invalid redirect address'))),
      );
      expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
      expect((await fetcher.get('https://127.0.0.1:${server.port}/x', etag: 'bad\netag')).body, 'ok');
    });
  });

  test('EtagCache: an unsafe cache file is not used', () async {
    final cache = EtagCache(p.join(tmp.path, 'cache2'));
    cache.write('https://api.example/x', '"e"', 'body');
    expect(cache.read('https://api.example/x')?.body, 'body');
    final file = Directory(p.join(tmp.path, 'cache2')).listSync().whereType<File>().single;
    if (Platform.isWindows) {
      createHardLink(file.path, p.join(tmp.path, 'alias'));
    } else {
      Process.runSync('chmod', ['0666', file.path]);
    }
    expect(cache.read('https://api.example/x'), isNull);
  });

  test('EtagCache stores entries privately and Net serves 304 from cache', () async {
    final cacheDir = p.join(tmp.path, 'cache');
    final f = _EtagFetcher();
    final net = Net(f, cache: EtagCache(cacheDir));

    final a = await net.get('https://api.github.com/x');
    final b = await net.get('https://api.github.com/x');

    expect(a.ok, isTrue);
    expect(a.cached, isFalse);
    expect(a.json, {'a': 1});
    expect(b.cached, isTrue);
    expect(b.body, a.body);
    expect(b.next, 'https://api.example/p2');
    expect(f.etags, [null, '"e1"']);
    expectPrivateDirectory(cacheDir);
  });

  test('Gate never exceeds limit even when newcomers arrive during waiter wakeup handoff', () async {
    expect(() => Gate(0), throwsArgumentError);
    final gate = Gate(2);
    var active = 0, peak = 0;

    final firstDone = Completer<void>();
    final futures = <Future<void>>[];

    // Start 2 jobs filling both slots, plus 2 queued waiters.
    for (var i = 0; i < 4; i++) {
      futures.add(
        gate.run(() async {
          active++;
          if (active > peak) peak = active;
          if (i == 0) {
            await firstDone.future;
          } else {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          active--;
        }),
      );
    }

    // Complete job 0 and synchronously enqueue a newcomer before microtasks flush.
    firstDone.complete();
    futures.add(
      gate.run(() async {
        active++;
        if (active > peak) peak = active;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        active--;
      }),
    );

    await Future.wait(futures);
    expect(peak, lessThanOrEqualTo(2));
    expect(active, 0);
  });
}
