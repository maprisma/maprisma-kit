import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_core_kit/testing.dart';
import 'package:maprisma_ui/update.dart';

void main() {
  late TempHome home;
  setUp(() => home = TempHome());
  tearDown(() => home.dispose());

  Updater make() => Updater(
    UpdateApp(id: 'kittest', repo: 'maprisma/kittest', assetPrefix: 'Kit-Test', version: '0.0.1'),
    fetcher: FakeFetcher(),
    environment: home.environment,
    processRunner: FakeProcessRunner(),
  );

  test('an own updater starts only with startUpdater and never under FLUTTER_TEST', () {
    for (final (start, env, expected) in [
      (true, <String, String>{}, true),
      (false, <String, String>{}, false),
      (true, {'FLUTTER_TEST': 'true'}, false),
      (true, {'FLUTTER_TEST': ''}, false),
    ]) {
      final started = <Updater>[];
      final s = UpdaterStarter(create: make, startUpdater: start, environment: env, startWith: (u) async => started.add(u));
      addTearDown(s.dispose);
      expect(s.ownsUpdater, isTrue);
      expect(s.willStart, expected);
      s.start();
      s.start();
      expect(started, expected ? [s.updater] : isEmpty, reason: '$start $env');
    }
  });

  test('a given updater is used, never started or disposed; create is not called', () {
    final given = make();
    addTearDown(given.dispose);
    final started = <Updater>[];
    final disposed = <Updater>[];
    final s = UpdaterStarter(
      given: given,
      create: () => throw StateError('not wanted'),
      startUpdater: true,
      environment: const {},
      startWith: (u) async => started.add(u),
      disposeWith: disposed.add,
    );
    expect(s.updater, same(given));
    expect(s.ownsUpdater, isFalse);
    expect(s.willStart, isFalse);
    s.start();
    s.dispose();
    expect(started, isEmpty);
    expect(disposed, isEmpty);
  });

  test('an own updater is disposed with the starter', () {
    final disposed = <Updater>[];
    final s = UpdaterStarter(create: make, disposeWith: (u) {
      disposed.add(u);
      u.dispose();
    });
    s.dispose();
    expect(disposed, [s.updater]);
  });

  test('defaults: startUpdater false, the real environment', () {
    final s = UpdaterStarter(create: make);
    addTearDown(s.dispose);
    expect(s.startUpdater, isFalse);
    expect(s.willStart, isFalse);
  });
}
