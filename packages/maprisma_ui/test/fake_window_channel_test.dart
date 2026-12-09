import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ui/testing.dart';
import 'package:maprisma_ui/window.dart';

void main() {
  test('records outgoing calls with the runner\'s method names and arguments', () async {
    final WindowChannelApi w = FakeWindowChannel();
    await w.close();
    await w.hide();
    await w.quit();
    await w.present();
    await w.ready();
    await w.resize(800, 600);
    await w.maximize(true);
    await w.title('T');
    await w.busy(true);
    await w.keep(false);
    await w.guard(true);
    await w.titlebar(true);
    await w.titlebar(false, background: '#000000');
    await w.setHeaderColors(dark: true, foreground: '#ffffff', method: 'setHeaderColors');
    await w.call('quit-now');
    final fake = w as FakeWindowChannel;
    expect(fake.methods, [
      'close', 'hide', 'quit', 'present', 'ready', 'size', 'maximize', 'title', 'busy', 'keep', 'guard', //
      'titlebar', 'titlebar', 'setHeaderColors', 'quit-now',
    ]);
    expect([for (final c in fake.calls) c.arguments], [
      null, null, null, null, null, [800, 600], true, 'T', true, false, true, //
      true, {'dark': false, 'background': '#000000'}, {'dark': true, 'foreground': '#ffffff'}, null,
    ]);
    fake.clear();
    expect(fake.calls, isEmpty);
  });

  test('matches WindowChannel\'s encoding of the same calls', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final real = WindowChannel('maprisma-test-fake/window');
    final seen = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(real.channel, (c) async {
      seen.add(c);
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(real.channel, null));
    final fake = FakeWindowChannel();
    for (final WindowChannelApi w in [real, fake]) {
      await w.resize(10, 20);
      await w.titlebar(true, background: '#010203', border: '#040506');
      await w.titlebar(false);
      await w.busy(false);
    }
    expect([for (final c in fake.calls) '${c.method} ${c.arguments}'], [for (final c in seen) '${c.method} ${c.arguments}']);
  });

  test('geometry, maximized and other invokes answer from their fields', () async {
    final fake = FakeWindowChannel(answers: {'clipboard': 'text'});
    expect(await fake.geometry(), isNull);
    expect(await fake.maximized(), isFalse);
    fake.geometryAnswer = {'width': 900, 'height': 700, 'free': true};
    fake.maximizedAnswer = true;
    expect(await fake.geometry(), {'width': 900, 'height': 700, 'free': true});
    expect(await fake.maximized(), isTrue);
    expect(await fake.invoke<String>('clipboard'), 'text');
    expect(await fake.invoke<int>('clipboard'), isNull, reason: 'wrong type: null');
    expect(await fake.invoke<String>('unknown'), isNull);
    expect(fake.methods, ['geometry', 'maximized', 'geometry', 'maximized', 'clipboard', 'clipboard', 'unknown']);
  });

  test('send pushes a runner method to the handler and returns its answer', () async {
    final fake = FakeWindowChannel();
    await expectLater(fake.send('open'), throwsA(isA<MissingPluginException>()));
    fake.setHandler((call) async => '${call.method}:${call.arguments}');
    expect(fake.hasHandler, isTrue);
    expect(await fake.send('open', ['x']), 'open:[x]');
    fake.setHandler(null);
    expect(fake.hasHandler, isFalse);
  });
}
