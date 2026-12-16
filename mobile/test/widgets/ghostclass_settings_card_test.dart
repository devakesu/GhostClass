import 'package:flutter_test/flutter_test.dart';
import 'package:ghostclass/widgets/ghostclass/ghostclass_settings_card.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  group('GhostClassSettingsCard', () {
    testWidgets(
      'vertical scroll starting on rotated Switch scrolls view without toggling',
      (tester) async {
        var bunkEnabled = true;
        var toggleCalls = 0;
        var tapCalls = 0;
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) => CustomScrollView(
                  controller: scrollController,
                  physics: const BouncingScrollPhysics(),
                  slivers: [
                    SliverGrid(
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            mainAxisSpacing: 12,
                            crossAxisSpacing: 16,
                            childAspectRatio: 0.95,
                          ),
                      delegate: SliverChildListDelegate([
                        GhostClassSettingsCard(
                          icon: Icons.calculate,
                          label: 'Bunk',
                          value: bunkEnabled ? 'ON' : 'OFF',
                          color: Colors.blue,
                          isActive: bunkEnabled,
                          showToggle: true,
                          toggleValue: bunkEnabled,
                          onToggle: (val) {
                            toggleCalls++;
                            setState(() => bunkEnabled = val);
                          },
                          onTap: () {
                            tapCalls++;
                            setState(() => bunkEnabled = !bunkEnabled);
                          },
                        ),
                      ]),
                    ),
                    SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (_, i) => SizedBox(height: 100, child: Text('Row $i')),
                        childCount: 20,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        final switchFinder = find.byType(Switch);
        expect(switchFinder, findsOneWidget);

        // Dragging upward to scroll down from the Switch coordinates must
        // scroll the CustomScrollView rather than toggling the Switch.
        await tester.dragFrom(
          tester.getCenter(switchFinder),
          const Offset(0, -120),
        );
        await tester.pumpAndSettle();

        expect(bunkEnabled, isTrue);
        expect(toggleCalls, 0);
        expect(tapCalls, 0);
        expect(scrollController.offset, greaterThan(0));
      },
    );

    testWidgets('tapping on the Switch area still toggles the card via onTap', (
      tester,
    ) async {
      var bunkEnabled = true;
      var tapCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => SizedBox(
                width: 140,
                height: 140,
                child: GhostClassSettingsCard(
                  icon: Icons.calculate,
                  label: 'Bunk',
                  value: bunkEnabled ? 'ON' : 'OFF',
                  color: Colors.blue,
                  isActive: bunkEnabled,
                  showToggle: true,
                  toggleValue: bunkEnabled,
                  onToggle: (val) => setState(() => bunkEnabled = val),
                  onTap: () {
                    tapCalls++;
                    setState(() => bunkEnabled = !bunkEnabled);
                  },
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tapAt(tester.getCenter(find.byType(Switch)));
      await tester.pumpAndSettle();

      expect(bunkEnabled, isFalse);
      expect(tapCalls, 1);
    });
  });
}
