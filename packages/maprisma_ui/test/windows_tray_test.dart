import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ui/settings.dart';

void main() {
  const channel = MethodChannel('maprisma/tray/test');

  testWidgets('WindowsTraySettingsSection toggles permanent tray and autostart', (
    tester,
  ) async {
    var trayEnabled = false;
    var autostartEnabled = false;
    String? openLabel;
    String? quitLabel;

    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async {
        switch (call.method) {
          case 'getState':
            return {
              'trayEnabled': trayEnabled,
              'autostartEnabled': autostartEnabled,
              'supported': true,
            };
          case 'setTrayEnabled':
            trayEnabled = call.arguments == true;
            if (!trayEnabled) autostartEnabled = false;
            return {
              'trayEnabled': trayEnabled,
              'autostartEnabled': autostartEnabled,
              'supported': true,
            };
          case 'setAutostartEnabled':
            autostartEnabled = call.arguments == true;
            if (autostartEnabled) trayEnabled = true;
            return {
              'trayEnabled': trayEnabled,
              'autostartEnabled': autostartEnabled,
              'supported': true,
            };
          case 'setLabels':
            final args = call.arguments as Map<Object?, Object?>;
            openLabel = args['open'] as String?;
            quitLabel = args['quit'] as String?;
            return null;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WindowsTraySettingsSection(
            language: 'de',
            appTitle: 'TestApp',
            client: const WindowsTrayClient(channel),
            forceShowForTest: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Infobereich'), findsOneWidget);
    expect(find.text('Dauerhaftes Infobereich-Symbol'), findsOneWidget);
    expect(find.text('Autostart als Infobereich-Symbol'), findsOneWidget);
    expect(openLabel, 'Öffnen – TestApp');
    expect(quitLabel, 'Beenden');

    // Turning on autostart also enables permanent tray icon.
    await tester.tap(find.byKey(const ValueKey('settings-windows-tray-autostart')));
    await tester.pumpAndSettle();
    expect(trayEnabled, isTrue);
    expect(autostartEnabled, isTrue);

    // Turning off permanent tray icon also disables autostart.
    await tester.tap(find.byKey(const ValueKey('settings-windows-tray-permanent')));
    await tester.pumpAndSettle();
    expect(trayEnabled, isFalse);
    expect(autostartEnabled, isFalse);
  });
}
