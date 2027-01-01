import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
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

  test('levelFromRms maps linear RMS to perceptual dBFS scale', () {
    expect(levelFromRms(0), 0);
    expect(levelFromRms(-1), 0);
    expect(levelFromRms(double.nan), 0);
    expect(levelFromRms(0.0025), 0); // room noise (~ -52 dBFS)
    expect(levelFromRms(0.015), inInclusiveRange(0.35, 0.45)); // desk speech (~ -36.5 dBFS)
    expect(levelFromRms(0.05), inInclusiveRange(0.65, 0.75)); // clear speech (~ -26 dBFS)
    expect(levelFromRms(1.0), 1.0);
  });

  test('AuraRingPainter paints live breathing pulse and respects reduceMotion', () {
    final palette = AuraPalette.fromAccent(const Color(0xFF3584E4), dark: true);
    void paintRing(AuraRing ring) {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      AuraRingPainter(ring: ring, palette: palette).paint(canvas, const Size.square(40));
      recorder.endRecording().dispose();
    }

    const quiet = AuraRing(show: 1, level: 0, pulse: 0.5);
    const active = AuraRing(show: 1, level: 0.8, pulse: 0.5);
    const reduced = AuraRing(show: 1, level: 0.3);
    expect(reduced.pulse, -1);
    expect(quiet, isNot(equals(reduced)));
    expect(AuraRingPainter(ring: quiet, palette: palette).shouldRepaint(AuraRingPainter(ring: reduced, palette: palette)), isTrue);

    paintRing(quiet);
    paintRing(active);
    paintRing(reduced);
    paintRing(const AuraRing(show: 1, ripple: 0.4, pulse: 0.2));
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

    testWidgets('breathing pulse runs while listening and stops under disableAnimations', (tester) async {
      AuraRingPainter ringPainter() {
        final paint = tester.widget<CustomPaint>(
          find.descendant(of: find.byType(MicButton), matching: find.byType(CustomPaint)).first,
        );
        return paint.foregroundPainter! as AuraRingPainter;
      }

      await pump(tester);
      await tester.tap(find.byKey(const ValueKey('voice-mic')));
      await settle(tester);
      final liveRing = ringPainter().ring;
      expect(liveRing.show, greaterThan(0.01));
      expect(liveRing.ripple, lessThan(0));
      expect(liveRing.pulse, greaterThanOrEqualTo(0));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: MicButton(appId: 'com.maprisma.Test', controller: controller),
            ),
          ),
        ),
      );
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('voice-mic')));
      await settle(tester);
      final reducedRing = ringPainter().ring;
      expect(reducedRing.show, greaterThan(0.01));
      expect(reducedRing.pulse, -1);
      expect(reducedRing.spin, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
    });
  });
}
