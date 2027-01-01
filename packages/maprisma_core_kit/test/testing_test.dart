import 'dart:io';

import 'package:maprisma_core_kit/ai.dart';
import 'package:maprisma_core_kit/clock.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:maprisma_core_kit/net.dart';
import 'package:maprisma_core_kit/testing.dart';
import 'package:test/test.dart';

import 'private_expectations.dart';

void main() {
  test('FakeFetcher: routes, functions, errors, fallback, records requests', () async {
    final fetcher = FakeFetcher({'https://a/1': Reply(200, 'one')})
      ..reply('https://a/2', 'two', etag: 'e2')
      ..fail('https://a/3')
      ..routes['https://a/4'] = (FakeFetch r) => Reply(201, 'etag was ${r.etag}');
    expect((await fetcher.get('https://a/1')).body, 'one');
    final two = await fetcher.get('https://a/2', headers: {'X': 'y'}, maxBytes: 5);
    expect((two.body, two.etag), ('two', 'e2'));
    await expectLater(fetcher.get('https://a/3'), throwsA(isA<FetchError>()));
    expect((await fetcher.get('https://a/4', etag: 'abc')).body, 'etag was abc');
    await expectLater(
      fetcher.get('https://a/5'),
      throwsA(isA<FetchError>().having((e) => e.status, 'status', 404)),
    );
    fetcher.fallback = Reply(204, '');
    expect((await fetcher.get('https://a/5')).status, 204);
    fetcher.routes['https://a/6'] = const SocketException('down');
    await expectLater(fetcher.get('https://a/6'), throwsA(isA<SocketException>()));
    expect(fetcher.requests.map((r) => r.url), [
      'https://a/1', 'https://a/2', 'https://a/3', 'https://a/4', 'https://a/5', 'https://a/5', 'https://a/6',
    ]);
    expect(fetcher.requests[1].headers, {'X': 'y'});
    expect(fetcher.requests[1].maxBytes, 5);
    expect(fetcher.requests[3].etag, 'abc');
  });

  test('FixedClock stands still until moved and is a Clock', () {
    final fixed = FixedClock(DateTime.utc(2026, 12, 9));
    final Clock clock = fixed.clock;
    expect(clock(), DateTime.utc(2026, 12, 9));
    expect(clock(), DateTime.utc(2026, 12, 9));
    fixed.advance(const Duration(hours: 2));
    expect(clock(), DateTime.utc(2026, 12, 9, 2));
    fixed.set(DateTime.utc(2030));
    expect(fixed.now(), DateTime.utc(2030));
    expect(FixedClock().now(), DateTime.utc(2026, 1, 1, 12));
    final before = DateTime.now();
    expect(systemClock().isBefore(before), isFalse);
  });

  test('TempHome: private, XDG folders, environment, dispose', () {
    final home = TempHome(extra: {'XDG_CURRENT_DESKTOP': 'KDE'});
    expectPrivateDirectory(home.dir.path);
    expect(home.environment['HOME'], home.path);
    expect(xdgConfigHome(home.environment), home.config);
    expect(xdgStateHome(home.environment), home.state);
    expect(xdgDataHome(home.environment), home.data);
    expect(xdgCacheHome(home.environment), home.cache);
    for (final dir in [home.config, home.state, home.data, home.cache]) {
      expect(Directory(dir).existsSync(), isTrue, reason: dir);
    }
    expect(home.environment['XDG_CURRENT_DESKTOP'], 'KDE');
    expect(() => home.environment['X'] = 'y', throwsUnsupportedError);
    home.dispose();
    expect(home.dir.existsSync(), isFalse);
    home.dispose(); // twice is fine
  });

  test('VoiceInput.clock ages the status cache', () async {
    final fake = await FakeVoice.create();
    final fixed = FixedClock(DateTime.utc(2026, 12, 9));
    VoiceInput.clock = fixed.clock;
    addTearDown(() async {
      VoiceInput.clock = systemClock;
      await fake.dispose();
    });
    expect((await VoiceInput.available()).ready, isTrue);
    final asked = fake.args.length;
    fake.status(ready: false); // also forgets the cache
    expect((await VoiceInput.available()).ready, isFalse);
    fake.status(ready: true);
    expect((await VoiceInput.available()).ready, isTrue);
    final afterFresh = fake.args.length;
    expect(afterFresh, greaterThan(asked));
    // within cacheFor on the fixed clock: no new ask, even though real time passes
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await VoiceInput.available();
    expect(fake.args.length, afterFresh);
    fixed.advance(VoiceInput.cacheFor + const Duration(milliseconds: 1));
    await VoiceInput.available();
    expect(fake.args.length, afterFresh + 1);
  });
}
