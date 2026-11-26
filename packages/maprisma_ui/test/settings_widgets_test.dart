import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ui/settings.dart';

void main() {
  testWidgets('SettingsPage renders COSMIC-style sections, toggles, choices, sliders, and style extension', (
    tester,
  ) async {
    var toggleVal = false;
    var choiceVal = 'solid';
    var sliderCommitted = 0.0;

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark().copyWith(
          extensions: const [
            MaprismaStyleExtension(radius: 10, borderColor: Colors.cyan, borderWidth: 1.5),
          ],
        ),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => SettingsPage(
              title: 'Appearance',
              children: [
                SettingsSection(
                  title: 'Window',
                  note: 'Saved in ~/.config/maprisma/windows.json',
                  children: [
                    SettingsToggle(
                      title: 'F12 screenshot',
                      description: 'Save a picture of the window',
                      value: toggleVal,
                      onChanged: (v) => setState(() => toggleVal = v),
                    ),
                    SettingsChoice<String>(
                      title: 'App windows',
                      value: choiceVal,
                      choices: const [('solid', 'Solid'), ('glassy', 'Glassy')],
                      swatch: (v) => v == 'glassy' ? Colors.blue : Colors.grey,
                      onChanged: (v) => setState(() => choiceVal = v),
                    ),
                    SettingsSlider(
                      title: 'Volume',
                      value: 50,
                      min: 0,
                      max: 100,
                      divisions: 10,
                      label: (v) => '${v.round()}%',
                      onChangeEnd: (v) => sliderCommitted = v,
                    ),
                    const SettingsRow(title: 'About', trailing: Text('0.1.0')),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );

    expect(find.text('Appearance'), findsOneWidget);
    expect(find.text('Window'), findsOneWidget);
    expect(find.text('Saved in ~/.config/maprisma/windows.json'), findsOneWidget);
    expect(find.text('About'), findsOneWidget);

    // Tapping anywhere on SettingsToggle toggles the switch.
    await tester.tap(find.text('F12 screenshot'));
    await tester.pump();
    expect(toggleVal, isTrue);

    // Dropdown selection updates choiceVal.
    await tester.tap(find.text('Solid'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Glassy').last);
    await tester.pumpAndSettle();
    expect(choiceVal, 'glassy');

    // Slider label displays initial value.
    expect(find.text('50%'), findsOneWidget);
    expect(sliderCommitted, 0.0);
  });
}
