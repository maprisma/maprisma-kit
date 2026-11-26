import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ui/voice.dart';

import 'voice_fake.dart';

void main() {
  test('insertDictatedText inserts spaces cleanly and replaces selection', () {
    TextEditingController at(String text, int start, [int? end]) =>
        TextEditingController(text: text)..selection = TextSelection(baseOffset: start, extentOffset: end ?? start);

    var c = at('Find', 4);
    insertDictatedText(c, ' photo editors ');
    expect(c.text, 'Find photo editors');
    expect(c.selection.baseOffset, c.text.length);

    c = at('Find X now', 5, 6);
    insertDictatedText(c, 'video');
    expect(c.text, 'Find video now');
    expect(c.selection.baseOffset, 10);

    c = at('Hello.', 5);
    insertDictatedText(c, 'world');
    expect(c.text, 'Hello world.');
  });

  test('AuraPalette derives dark/light lightness and accent-relative hues', () {
    final (l, c, h) = oklchOf(const Color(0xFF3584E4));
    expect(l, closeTo(0.6, 0.05));
    expect(c, greaterThan(0.1));
    final dark = AuraPalette.fromAccent(const Color(0xFF3584E4), dark: true);
    final light = AuraPalette.fromAccent(const Color(0xFF3584E4), dark: false);
    expect(oklchOf(dark.primary).$1, closeTo(0.74, 0.01));
    expect(oklchOf(light.primary).$1, closeTo(0.50, 0.01));
    expect(oklchOf(dark.primary).$3, closeTo(h, 2));
    expect(oklchOf(dark.secondary).$3, closeTo((h + 28) % 360, 3));
  });

  group('MicButton', () {
    late FakeVoice fake;
    late TextEditingController controller;
    late List<String> partials;

    setUp(() async {
      fake = await FakeVoice.create();
      controller = TextEditingController(text: 'Find')..selection = const TextSelection.collapsed(offset: 4);
      partials = [];
    });
    tearDown(() => fake.dispose());

    Future<void> pump(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Row(
              children: [
                Expanded(child: TextField(controller: controller)),
                // Uses default identity translator (no tr callback required).
                MicButton(appId: 'com.maprisma.Test', controller: controller, onPartial: partials.add),
              ],
            ),
          ),
        ),
      );
      await settle(tester);
    }

    testWidgets('hidden when voice service is not ready or disabled', (tester) async {
      fake.status(ready: false);
      await pump(tester);
      expect(find.byKey(const ValueKey('voice-mic')), findsNothing);
    });

    testWidgets('click starts listening, second click inserts text, Esc cancels', (tester) async {
      await pump(tester);
      expect(find.byTooltip('Dictate'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('voice-mic')));
      await settle(tester);
      expect(find.byTooltip('Stop and insert'), findsOneWidget);
      expect(partials, containsAllInOrder(['Listening…', 'hello']));
      await tester.tap(find.byKey(const ValueKey('voice-mic')));
      await settle(tester);
      expect(controller.text, 'Find hello world');
      expect(partials.last, '');
      expect(fake.stdinLines, ['finish']);

      // Esc cancels a running dictation without modifying text.
      await tester.tap(find.byKey(const ValueKey('voice-mic')));
      await settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(controller.text, 'Find hello world');
      expect(fake.stdinLines, ['finish', 'cancel']);
    });

    testWidgets('failed start displays translated reason and clears after 5s', (tester) async {
      await pump(tester);
      fake.failStart();
      await tester.tap(find.byKey(const ValueKey('voice-mic')));
      await settle(tester);
      expect(partials.last, 'Dictation is not available: No model');
      await tester.pump(const Duration(seconds: 6));
      expect(partials.last, '');
    });

    testWidgets('rapid cancel and immediate restart drops stale session cleanly', (tester) async {
      final oldDelay = VoiceInput.startDelay;
      VoiceInput.startDelay = const Duration(milliseconds: 120);
      addTearDown(() => VoiceInput.startDelay = oldDelay);

      await pump(tester);
      // Start #1, immediately cancel via Esc while starting, then immediately start #2.
      await tester.tap(find.byKey(const ValueKey('voice-mic')));
      await tester.pump();
      expect(find.byTooltip('Stop and insert'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byTooltip('Dictate'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('voice-mic')));
      await settle(tester, 800);
      expect(find.byTooltip('Stop and insert'), findsOneWidget);

      // Finish session #2 and verify its text is inserted cleanly (stale session #1 did not clobber it).
      await tester.tap(find.byKey(const ValueKey('voice-mic')));
      await settle(tester, 800);
      expect(controller.text, 'Find hello world');
      expect(find.byTooltip('Dictate'), findsOneWidget);
    });
  });
}
