import 'package:eazy_pos/features/kitchen/presentation/kitchen_action_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('removes and restores the same action across remounts', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    final pressed = <KitchenAction>[];
    Future<void> mount() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: KitchenActionPanel(
              compact: true,
              buildAction: (action) => TextButton(
                key: ValueKey(action),
                onPressed: () => pressed.add(action),
                child: Text(action.label),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    final draft = find.byKey(const ValueKey(KitchenAction.draft));
    await mount();
    await tester.tap(draft);
    await tester.tap(find.text('Edit actions'));
    await tester.pumpAndSettle();
    final remove = find.byTooltip('Remove action').first;
    await tester.ensureVisible(remove);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save layout'));
    await tester.pumpAndSettle();
    expect(draft, findsNothing);

    await tester.pumpWidget(const SizedBox());
    await mount();
    expect(draft, findsNothing);
    await tester.tap(find.text('Edit actions'));
    await tester.pumpAndSettle();
    final restore = find.byKey(const ValueKey('restore-draft'));
    await tester.ensureVisible(restore);
    await tester.tap(restore);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save layout'));
    await tester.pumpAndSettle();
    await tester.tap(draft);
    expect(pressed, [KitchenAction.draft, KitchenAction.draft]);
  });
  testWidgets('moves and resizes buttons in the preview', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: KitchenActionPanel(
            compact: true,
            buildAction: (action) => SizedBox(key: ValueKey(action)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit actions'));
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('edit-draft'));
    final original = tester.getRect(button);
    await tester.dragFrom(original.center, const Offset(75, 160));
    await tester.pumpAndSettle();
    final moved = tester.getRect(button);
    expect(moved.left, greaterThan(original.left));
    expect(moved.top, greaterThan(original.top));

    await tester.dragFrom(
      moved.bottomRight - const Offset(8, 8),
      const Offset(90, 35),
    );
    await tester.pumpAndSettle();
    final resized = tester.getSize(button);
    expect(resized.width, greaterThan(moved.width));
    expect(resized.height, greaterThan(moved.height));
  });
}
