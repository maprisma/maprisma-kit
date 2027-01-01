import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ui/actions.dart';

void main() {
  group('AsyncAction', () {
    test('a second run while busy is ignored; busy resets after completion', () async {
      final action = AsyncAction();
      addTearDown(action.dispose);
      final gate = Completer<void>();
      var runs = 0;
      final changes = <bool>[];
      action.busy.addListener(() => changes.add(action.running));
      final first = action.run(() async {
        runs++;
        await gate.future;
      });
      expect(action.running, isTrue);
      expect(await action.run(() async => runs++), isFalse);
      expect(runs, 1);
      gate.complete();
      expect(await first, isTrue);
      expect(action.running, isFalse);
      expect(changes, [true, false]);
      expect(await action.run(() => runs++), isTrue); // a sync callback works too
      expect(runs, 2);
    });

    test('errors: busy reset in finally, onError gets the error and its translated text', () async {
      final seen = <(Object, String)>[];
      var language = 'de';
      final action = AsyncAction(onError: (e, m) => seen.add((e, m)), language: () => language);
      addTearDown(action.dispose);
      const error = FileSystemException('write', '/x', OSError('No space left on device', 28));
      expect(await action.run(() async => throw error), isFalse);
      expect(action.running, isFalse);
      expect(seen.single.$1, same(error));
      expect(seen.single.$2, 'Der Datenträger ist voll.');
      language = 'fr';
      await action.run(() => throw const FormatException('x'));
      expect(seen.last.$2, 'Données illisibles : x');
      // the next run works again
      expect(await action.run(() async {}), isTrue);
    });

    test('fmt formats the English template instead (an app catalog)', () async {
      String? message;
      final action = AsyncAction(onError: (_, m) => message = m, fmt: (t, v) => 'app:$t');
      addTearDown(action.dispose);
      await action.run(() => throw TimeoutException('slow'));
      expect(message, 'app:This took too long and was stopped.');
    });

    test('without onError the error is rethrown (and busy still resets)', () async {
      final action = AsyncAction();
      addTearDown(action.dispose);
      await expectLater(action.run(() async => throw StateError('boom')), throwsStateError);
      expect(action.running, isFalse);
    });

    test('disposed while running: no notification, no onError, nothing thrown', () async {
      var errors = 0;
      final action = AsyncAction(onError: (_, _) => errors++);
      var notified = 0;
      action.busy.addListener(() => notified++);
      final gate = Completer<void>();
      final run = action.run(() async {
        await gate.future;
        throw StateError('late');
      });
      expect(notified, 1);
      action.dispose();
      expect(action.mounted, isFalse);
      gate.complete();
      expect(await run, isFalse);
      expect(errors, 0);
      expect(notified, 1);
      expect(await action.run(() async {}), isFalse); // ignored after dispose
      action.dispose(); // twice is fine
    });
  });

  testWidgets('AsyncActionBuilder: the call site keeps its button; disabled while busy', (tester) async {
    final action = AsyncAction();
    addTearDown(action.dispose);
    final gate = Completer<void>();
    var starts = 0;
    Future<void> start() async {
      starts++;
      await gate.future;
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AsyncActionBuilder(
            action: action,
            builder: (context, busy, run) => FilledButton.tonal(
              onPressed: busy ? null : () => run(start),
              child: Text(busy ? 'Starting…' : 'Start'),
            ),
          ),
        ),
      ),
    );
    expect(find.byType(FilledButton), findsOneWidget);
    await tester.tap(find.text('Start'));
    await tester.pump();
    expect(find.text('Starting…'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    await tester.tap(find.text('Starting…'));
    await tester.pump();
    expect(starts, 1);
    gate.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text('Start'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNotNull);
  });

  group('guarded', () {
    test('ignores calls while the previous one runs; reports errors with their text', () async {
      final gate = Completer<void>();
      var calls = 0;
      final seen = <String>[];
      var fail = false;
      final callback = guarded(() async {
        calls++;
        if (fail) throw const ProcessException('hyprctl', [], 'No such file or directory', 2);
        await gate.future;
      }, onError: (_, m) => seen.add(m), language: () => 'nl');
      callback();
      callback();
      callback();
      expect(calls, 1);
      gate.complete();
      await pumpEventQueue();
      fail = true;
      callback();
      await pumpEventQueue();
      expect(calls, 2);
      expect(seen, ['Programma niet gevonden: hyprctl']);
      callback(); // not stuck after an error
      await pumpEventQueue();
      expect(calls, 3);
    });

    test('without onError the error goes on to the zone', () async {
      final errors = <Object>[];
      await runZonedGuarded(() async {
        guarded(() async => throw StateError('loose'))();
        await pumpEventQueue();
      }, (e, _) => errors.add(e));
      expect(errors.single, isA<StateError>());
    });

    test('without onError a failed call does not block the next one', () async {
      var calls = 0;
      final callback = guarded(() async {
        calls++;
        throw StateError('again');
      });
      await runZonedGuarded(() async {
        callback();
        await pumpEventQueue();
        callback();
        await pumpEventQueue();
      }, (_, _) {});
      expect(calls, 2);
    });
  });
}
