import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ui/settings.dart';

/// Regression test for a semantics crash ("Null check operator used on a null value" in
/// `_RenderObjectSemantics._updateSemanticsNodeGeometry`, Flutter 3.47).
///
/// SettingsPage is a ListView with one tall child. With ListView's default
/// `addSemanticIndexes: true` that child sits in an IndexedSemantics node that is no semantics
/// boundary. When the app's look changed from a drop-down (Maprisma Settings › Corners) the theme
/// cross-fades while the drop-down route is still closing; a button scrolled beyond
/// viewport + cacheExtent then made the semantics pass rebuild the list with a stale geometry.
void main() {
  ThemeData look(double radius) => ThemeData.light().copyWith(
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius))),
    ),
  );

  testWidgets('changing the look from a drop-down on a long SettingsPage keeps semantics intact', (tester) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(840, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // The app's look, applied a moment after the choice is saved (as Maprisma Settings does).
    final radius = ValueNotifier<double>(12);
    addTearDown(radius.dispose);
    var corners = 'rounded';

    await tester.pumpWidget(
      ValueListenableBuilder<double>(
        valueListenable: radius,
        builder: (context, r, _) => MaterialApp(
          theme: look(r), // default themeAnimationDuration: the theme cross-fades
          home: Scaffold(
            body: StatefulBuilder(
              // The page fills a Stack, as Maprisma Settings' pages do (tight constraints).
              builder: (context, setState) => Stack(
                children: [
                  Positioned.fill(
                    child: SettingsPage(
                      title: 'Settings',
                      children: [
                        SettingsSection(
                          title: 'Window',
                          children: [
                            SettingsChoice<String>(
                              title: 'Language',
                              value: 'en',
                              choices: const [('en', 'English'), ('de', 'Deutsch')],
                              onChanged: (_) {},
                            ),
                            SettingsChoice<String>(
                              title: 'Corners',
                              value: corners,
                              choices: const [('rounded', 'Rounded (12 px)'), ('square', 'Square')],
                              onChanged: (v) {
                                setState(() => corners = v);
                                Future<void>(() => radius.value = v == 'square' ? 0 : 12);
                              },
                            ),
                          ],
                        ),
                        const SizedBox(height: 1500),
                        SettingsItem(
                          title: 'Check for updates',
                          trailing: OutlinedButton(onPressed: () {}, child: const Text('Check now')),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Rounded (12 px)').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Square').last);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(corners, 'square');
    expect(radius.value, 0);
    semantics.dispose();
  });
}
