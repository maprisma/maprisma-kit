import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ui/controls.dart';

void main() {
  testWidgets('SectionTitle, Hint, TabIntro, and FoldCard work with default Material theme', (tester) async {
    var toggled = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const TabIntro('General', 'Configure shared options'),
              const Hint('Something failed', error: true),
              FoldCard(
                title: 'Advanced',
                summary: 'Collapsed summary',
                icon: Icons.tune,
                onToggle: (v) => toggled = v,
                child: const Text('Inner content'),
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('GENERAL'), findsOneWidget);
    expect(find.text('Configure shared options'), findsOneWidget);
    expect(find.text('Something failed'), findsOneWidget);
    expect(find.text('Collapsed summary'), findsOneWidget);
    expect(find.text('Inner content'), findsNothing);

    await tester.tap(find.text('ADVANCED'));
    await tester.pumpAndSettle();
    expect(toggled, isTrue);
    expect(find.text('Inner content'), findsOneWidget);
    expect(find.text('Collapsed summary'), findsNothing);
  });
}
