import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ui/window.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('WindowChannel forwards standard calls and handles missing plugin gracefully', () async {
    final calls = <MethodCall>[];
    final win = WindowChannel('maprisma-test/window');

    // No handler registered yet: silently returns without throwing.
    await win.close();
    expect(await win.geometry(), isNull);
    expect(await win.maximized(), isFalse);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      win.channel,
      (call) async {
        calls.add(call);
        if (call.method == 'geometry') return {'width': 900, 'height': 700, 'free': true};
        if (call.method == 'maximized') return true;
        return null;
      },
    );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(win.channel, null),
    );

    await win.resize(1024, 768);
    await win.titlebar(true);
    await win.setHeaderColors(dark: true, background: colorToHex(const Color(0xFF1A2234)));
    expect(await win.geometry(), {'width': 900, 'height': 700, 'free': true});
    expect(await win.maximized(), isTrue);

    expect(calls.map((c) => c.method).toList(), ['size', 'titlebar', 'titlebar', 'geometry', 'maximized']);
    expect(calls[0].arguments, [1024, 768]);
    expect(calls[1].arguments, true);
    expect(calls[2].arguments, {'dark': true, 'background': '#1a2234'});
  });
}
