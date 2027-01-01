import 'package:material_ui/material_ui.dart';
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

  testWidgets('SettingsChoice keeps title readable when choice labels are very long', (tester) async {
    const longDevice = 'Navi 31 HDMI/DP Audio Digital Surround 7.1 (HDMI 2) [LG TV SSCR2]';
    var selected = 'hdmi';

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 560,
            child: StatefulBuilder(
              builder: (context, setState) => SettingsPage(
                title: 'Sound',
                children: [
                  SettingsSection(
                    title: 'Output',
                    children: [
                      SettingsChoice<String>(
                        title: 'Output device',
                        value: selected,
                        choices: const [
                          ('hdmi', longDevice),
                          ('usb', 'USB Audio Analog Stereo'),
                        ],
                        onChanged: (v) => setState(() => selected = v),
                      ),
                      SettingsChoice<String>(
                        title: 'With swatch',
                        value: selected,
                        choices: const [
                          ('hdmi', longDevice),
                          ('usb', 'USB Audio Analog Stereo'),
                        ],
                        swatch: (_) => Colors.orange,
                        onChanged: (v) => setState(() => selected = v),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    // No RenderFlex overflow and the title must not be squeezed into a vertical strip
    // (Ahem test font is 14 px/char so 13 chars may wrap to 2 lines at 560 px, never 10+ lines).
    expect(tester.takeException(), isNull);
    final titleSize = tester.getSize(find.text('Output device'));
    expect(titleSize.width, greaterThan(150));
    expect(titleSize.height, lessThan(48));

    // Selecting another item from the popup menu still works.
    await tester.tap(find.text(longDevice).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('USB Audio Analog Stereo').last);
    await tester.pumpAndSettle();
    expect(selected, 'usb');
  });

  testWidgets('SettingsChoice handles narrow viewports without overflow', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            child: SettingsPage(
              title: 'Sound',
              children: [
                SettingsSection(
                  children: [
                    SettingsChoice<String>(
                      title: 'Output device',
                      value: 'hdmi',
                      choices: const [
                        ('hdmi', 'Navi 31 HDMI/DP Audio Digital Surround 7.1 (HDMI 2) [LG TV SSCR2]'),
                      ],
                      onChanged: (_) {},
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.text('Output device')).width, greaterThan(70));
  });
}
