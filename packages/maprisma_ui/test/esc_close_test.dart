import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ui/window.dart';

void main() {
  test('escStep order: popup, field, side page, window', () {
    expect(escStep(overPage: true, inField: true, sidePage: true), EscStep.none);
    expect(escStep(overPage: true, inField: false, sidePage: true), EscStep.none);
    expect(escStep(overPage: false, inField: true, sidePage: true), EscStep.leaveField);
    expect(escStep(overPage: false, inField: false, sidePage: true), EscStep.back);
    expect(escStep(overPage: false, inField: false, sidePage: false), EscStep.close);
  });

  group('EscFallback', () {
    late int closed;
    late EscFallback esc;
    final navigator = GlobalKey<NavigatorState>();

    Future<void> pumpApp(WidgetTester tester, {bool side = false, VoidCallback? onBack}) async {
      closed = 0;
      esc = EscFallback(onClose: () => closed++, sidePage: () => side, onBack: onBack)..attach();
      addTearDown(esc.detach);
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          navigatorObservers: [esc],
          builder: (context, child) => esc.wrap(child!),
          home: const Scaffold(
            body: Focus(
              autofocus: true,
              child: Column(children: [TextField(key: ValueKey('field')), Text('main')]),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('main page with nothing open: Esc closes', (tester) async {
      await pumpApp(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(closed, 1);
    });

    testWidgets('dialog takes Esc itself; window stays', (tester) async {
      await pumpApp(tester);
      showDialog<void>(context: navigator.currentContext!, builder: (_) => const AlertDialog(content: Text('dialog')));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('dialog'), findsNothing);
      expect(closed, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(closed, 1);
    });

    testWidgets('field in a dialog: Esc closes the dialog, not the window', (tester) async {
      await pumpApp(tester);
      showDialog<void>(
        context: navigator.currentContext!,
        builder: (_) => const AlertDialog(content: TextField(key: ValueKey('note'), autofocus: true)),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('note')), findsNothing);
      expect(closed, 0);
    });

    testWidgets('non-dismissible dialog is left alone', (tester) async {
      await pumpApp(tester);
      showDialog<void>(
        context: navigator.currentContext!,
        barrierDismissible: false,
        builder: (_) => const PopScope(canPop: false, child: AlertDialog(content: Text('busy'))),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('busy'), findsOneWidget);
      expect(closed, 0);
    });

    testWidgets('pushed page route pops on Esc, then closes', (tester) async {
      await pumpApp(tester);
      navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('side'))));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('side'), findsNothing);
      expect(closed, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(closed, 1);
    });

    testWidgets('app-managed sidePage calls onBack', (tester) async {
      var back = 0;
      await pumpApp(tester, side: true, onBack: () => back++);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(back, 1);
      expect(closed, 0);
    });

    testWidgets('text field unfocuses on first Esc, window closes on second', (tester) async {
      await pumpApp(tester);
      await tester.tap(find.byKey(const ValueKey('field')));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(closed, 0);
      expect(FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>(), isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(closed, 1);
    });

    testWidgets('open MenuAnchor closes first', (tester) async {
      final menu = MenuController();
      EscFallback.menus.add(menu);
      addTearDown(() => EscFallback.menus.remove(menu));
      closed = 0;
      esc = EscFallback(onClose: () => closed++)..attach();
      addTearDown(esc.detach);
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [esc],
          builder: (context, child) => esc.wrap(child!),
          home: Scaffold(
            body: Focus(
              autofocus: true,
              child: MenuAnchor(controller: menu, menuChildren: const [Text('look menu')], child: const Text('anchor')),
            ),
          ),
        ),
      );
      menu.open();
      await tester.pumpAndSettle();
      expect(find.text('look menu'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('look menu'), findsNothing);
      expect(closed, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(closed, 1);
    });
  });
}
