import 'dart:io';

import 'package:maprisma_core_kit/net.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

final class _EtagFetcher implements Fetcher {
  final etags = <String?>[];
  @override
  Future<Reply> get(String url, {Map<String, String> headers = const {}, int maxBytes = 8 << 20, String? etag}) async {
    etags.add(etag);
    return etag == '"e1"' ? Reply(304, '') : Reply(200, '{"a":1}', etag: '"e1"', next: 'https://api.example/p2');
  }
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
    expect(FileStat.statSync(cacheDir).mode & 0x1ff, 0x1c0);
  });

  test('Gate bounds concurrent executions to limit', () async {
    expect(() => Gate(0), throwsArgumentError);
    final gate = Gate(2);
    var running = 0, peak = 0;
    await Future.wait([
      for (var i = 0; i < 6; i++)
        gate.run(() async {
          running++;
          if (running > peak) peak = running;
          await Future<void>.delayed(const Duration(milliseconds: 10));
          running--;
        }),
    ]);
    expect(peak, 2);
  });
}
