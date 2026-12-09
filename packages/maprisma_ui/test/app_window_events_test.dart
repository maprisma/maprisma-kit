import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ui/testing.dart';
import 'package:maprisma_ui/window.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppWindowEvents streams', () {
    late FakeWindowChannel window;
    late AppWindowEvents events;

    setUp(() {
      window = FakeWindowChannel();
      events = AppWindowEvents(window);
    });
    tearDown(() => events.dispose());

    test('registers the one handler on the channel', () {
      expect(window.hasHandler, isTrue);
    });

    test('open: the words as strings, delivered before send returns; non-lists ignored', () async {
      final got = <List<String>>[];
      events.open.listen(got.add);
      expect(await window.send('open', ['--page', 3, 'settings']), isNull);
      expect(got, [
        ['--page', '3', 'settings'],
      ]);
      await window.send('open', 'not a list');
      await window.send('open');
      expect(got, hasLength(1));
    });

    test('shown, hidden, closing, dragLeave are plain events', () async {
      final got = <String>[];
      events.shown.listen((_) => got.add('shown'));
      events.hidden.listen((_) => got.add('hidden'));
      events.closing.listen((_) => got.add('closing'));
      events.dragLeave.listen((_) => got.add('dragLeave'));
      for (final m in ['shown', 'hidden', 'closing', 'dragLeave']) {
        expect(await window.send(m), isNull);
      }
      expect(got, ['shown', 'hidden', 'closing', 'dragLeave']);
    });

    test('focus and blur: own streams and focusChanges true/false', () async {
      final got = <String>[];
      final changes = <bool>[];
      events.focus.listen((_) => got.add('focus'));
      events.blur.listen((_) => got.add('blur'));
      events.focusChanges.listen(changes.add);
      await window.send('focus');
      await window.send('blur');
      expect(got, ['focus', 'blur']);
      expect(changes, [true, false]);
    });

    test('dragMotion [x, y] becomes an Offset; malformed is ignored', () async {
      final got = <Offset>[];
      events.dragMotion.listen(got.add);
      await window.send('dragMotion', [12, 34]);
      await window.send('dragMotion', [1.5, 2]);
      await window.send('dragMotion', [1]);
      await window.send('dragMotion', ['a', 'b']);
      await window.send('dragMotion', {'x': 1});
      expect(got, [const Offset(12, 34), const Offset(1.5, 2)]);
    });

    test('drop {type, data} becomes a WindowDrop; malformed is ignored', () async {
      final got = <WindowDrop>[];
      events.drop.listen(got.add);
      final bytes = Uint8List.fromList([1, 2, 3]);
      await window.send('drop', {'type': 'text/uri-list', 'data': bytes});
      await window.send('drop', {'type': 'image/png', 'data': bytes});
      await window.send('drop', {'type': 'image/png'});
      await window.send('drop', {'data': bytes});
      await window.send('drop', [1, 2]);
      expect(got.map((d) => d.type), ['text/uri-list', 'image/png']);
      expect(got.first.data, bytes);
      expect(got.first.isUriList, isTrue);
      expect(got.last.isUriList, isFalse);
    });
  });

  group('AppWindowEvents requests', () {
    test('busy: onBusy answers (sync or async); unset answers false', () async {
      final window = FakeWindowChannel();
      final events = AppWindowEvents(window);
      addTearDown(events.dispose);
      expect(await window.send('busy'), isFalse);
      events.onBusy = () => true;
      expect(await window.send('busy'), isTrue);
      events.onBusy = () async => false;
      expect(await window.send('busy'), isFalse);
      events.onBusy = () async => true;
      expect(await window.send('busy'), isTrue);
    });

    test('close-request without a handler closes the window', () async {
      final window = FakeWindowChannel();
      final events = AppWindowEvents(window);
      addTearDown(events.dispose);
      expect(await window.send('close-request'), isNull);
      expect(window.methods, ['close']);
    });

    test('close-request with a handler awaits it and does not close by itself', () async {
      final window = FakeWindowChannel();
      final gate = Completer<void>();
      final order = <String>[];
      final events = AppWindowEvents(
        window,
        onCloseRequest: () async {
          order.add('start');
          await gate.future;
          order.add('end');
        },
      );
      addTearDown(events.dispose);
      var answered = false;
      final reply = window.send('close-request').then((_) => answered = true);
      await Future<void>.delayed(Duration.zero);
      expect(order, ['start']);
      expect(answered, isFalse, reason: 'the runner gets its answer only after the handler');
      gate.complete();
      await reply;
      expect(order, ['start', 'end']);
      expect(window.methods, isEmpty);
    });

    test('quit-request: awaits onQuitRequest, then quit-now', () async {
      final window = FakeWindowChannel();
      final gate = Completer<void>();
      final events = AppWindowEvents(window, onQuitRequest: () => gate.future);
      addTearDown(events.dispose);
      final reply = window.send('quit-request');
      await Future<void>.delayed(Duration.zero);
      expect(window.methods, isEmpty, reason: 'quit-now only after the flush');
      gate.complete();
      await reply;
      expect(window.methods, ['quit-now']);
    });

    test('quit-request: quit-now also when unset', () async {
      final window = FakeWindowChannel();
      final events = AppWindowEvents(window);
      addTearDown(events.dispose);
      await window.send('quit-request');
      expect(window.methods, ['quit-now']);
    });

    test('quit-request: quit-now also when onQuitRequest throws (the error still reaches the runner)', () async {
      final window = FakeWindowChannel();
      final events = AppWindowEvents(window, onQuitRequest: () => throw StateError('flush failed'));
      addTearDown(events.dispose);
      await expectLater(window.send('quit-request'), throwsStateError);
      expect(window.methods, ['quit-now']);
    });

    test('other methods go to onOther with their arguments; its answer is the reply', () async {
      final window = FakeWindowChannel();
      final seen = <MethodCall>[];
      final events = AppWindowEvents(
        window,
        onOther: (call) {
          seen.add(call);
          return call.method == 'control' ? 'ok:${call.arguments}' : null;
        },
      );
      addTearDown(events.dispose);
      expect(await window.send('control', 'play'), 'ok:play');
      expect(await window.send('check'), isNull);
      expect(seen.map((c) => c.method), ['control', 'check']);
      events.onOther = (call) async => 7;
      expect(await window.send('check'), 7);
    });

    test('unknown methods without onOther are not swallowed: MissingPluginException', () async {
      final window = FakeWindowChannel();
      final events = AppWindowEvents(window);
      addTearDown(events.dispose);
      await expectLater(window.send('check'), throwsA(isA<MissingPluginException>()));
    });

    test('known methods never reach onOther', () async {
      final window = FakeWindowChannel();
      final seen = <String>[];
      final events = AppWindowEvents(window, onOther: (call) => seen.add(call.method));
      addTearDown(events.dispose);
      for (final m in ['open', 'shown', 'hidden', 'focus', 'blur', 'closing', 'dragMotion', 'dragLeave', 'drop', 'busy', 'close-request', 'quit-request']) {
        await window.send(m);
      }
      expect(seen, isEmpty);
    });
  });

  group('AppWindowEvents dispose', () {
    test('a focus or blur listener that disposes the events: no error to the runner', () async {
      for (final method in ['focus', 'blur']) {
        final window = FakeWindowChannel();
        final events = AppWindowEvents(window);
        var changes = 0;
        events.focusChanges.listen((_) => changes++);
        var done = false;
        events.shown.listen((_) {}, onDone: () => done = true);
        (method == 'focus' ? events.focus : events.blur).listen((_) => events.dispose());
        final errors = <Object>[];
        await runZonedGuarded(() async {
          expect(await window.send(method), isNull);
        }, (e, _) => errors.add(e));
        await Future<void>.delayed(Duration.zero);
        expect(errors, isEmpty);
        expect(changes, 0, reason: 'disposed before focusChanges');
        expect(window.hasHandler, isFalse);
        expect(done, isTrue, reason: 'the streams are closed afterwards');
      }
    });

    test('removes the handler and closes the streams', () async {
      final window = FakeWindowChannel();
      final events = AppWindowEvents(window);
      var done = false;
      events.shown.listen((_) {}, onDone: () => done = true);
      events.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(window.hasHandler, isFalse);
      expect(done, isTrue);
      await expectLater(events.handle(const MethodCall('shown')), throwsA(isA<MissingPluginException>()));
      events.dispose(); // twice is fine
    });

    test('an older events object does not remove a newer one\'s handler', () async {
      final window = FakeWindowChannel();
      final old = AppWindowEvents(window);
      final fresh = AppWindowEvents(window);
      addTearDown(fresh.dispose);
      old.dispose();
      expect(window.hasHandler, isTrue);
      var shown = 0;
      fresh.shown.listen((_) => shown++);
      await window.send('shown');
      expect(shown, 1);
    });
  });

  testWidgets('over a real WindowChannel: runner messages reach the streams and the reply', (tester) async {
    final channel = WindowChannel('maprisma-test-events/window');
    final events = AppWindowEvents(channel, onBusy: () => true);
    addTearDown(events.dispose);
    final words = <List<String>>[];
    events.open.listen(words.add);
    const codec = StandardMethodCodec();
    Future<Object?> send(String method, [Object? args]) async {
      ByteData? reply;
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'maprisma-test-events/window',
        codec.encodeMethodCall(MethodCall(method, args)),
        (data) => reply = data,
      );
      return reply == null ? 'no reply' : codec.decodeEnvelope(reply!);
    }

    expect(await send('open', ['a']), isNull);
    expect(words, [
      ['a'],
    ]);
    expect(await send('busy'), isTrue);
    expect(await send('nothing-like-this'), 'no reply', reason: 'MissingPluginException: "not implemented"');
  });
}
