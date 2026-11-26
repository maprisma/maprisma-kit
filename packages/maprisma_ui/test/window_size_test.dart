import 'dart:ui' show AppLifecycleState;

import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ui/window.dart';

void main() {
  testWidgets('WindowSizeKeeper debounces resizes and skips unchanged sizes', (tester) async {
    final saves = <(int, int)>[];
    var width = 900;
    final keeper = WindowSizeKeeper(
      geometry: () async => {'width': width, 'height': 700, 'free': true},
      save: (w, h) async => saves.add((w, h)),
      notUsers: () async => false,
    );
    addTearDown(keeper.dispose);

    keeper.resized();
    await tester.pump(const Duration(milliseconds: 300));
    width = 950;
    keeper.resized();
    await tester.pump(const Duration(milliseconds: 300));
    expect(saves, isEmpty);
    await tester.pump(const Duration(milliseconds: 250));
    expect(saves, [(950, 700)]);

    keeper.resized();
    await tester.pump(const Duration(milliseconds: 600));
    expect(saves, [(950, 700)]);
  });

  testWidgets('WindowSizeKeeper flushes on close and skips tiled windows', (tester) async {
    final saves = <(int, int)>[];
    var geo = <String, Object>{'width': 1000, 'height': 760, 'free': true};
    var tiledNow = false;
    final keeper = WindowSizeKeeper(
      geometry: () async => geo,
      save: (w, h) async => saves.add((w, h)),
      saved: (900, 700),
      tiled: () => tiledNow,
      notUsers: () async => false,
    );
    addTearDown(keeper.dispose);

    keeper.resized();
    await tester.pump(const Duration(milliseconds: 20));
    geo = {'width': 1000, 'height': 760, 'free': false};
    await keeper.flush();
    expect(saves, [(1000, 760)]);

    tiledNow = true;
    geo = {'width': 1200, 'height': 800, 'free': true};
    keeper.resized();
    await tester.pump(const Duration(milliseconds: 600));
    expect(saves, hasLength(1));

    expect(AppLifecycleState.hidden.toLifecycleStateName(), AppLifecycleStateName.hidden);
  });
}
