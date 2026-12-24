import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pricebite/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('PriceBite smoke test: renders search bar, tabs, and theme toggle', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const PriceBiteApp());
    await tester.pump(const Duration(milliseconds: 500));

    // 1. Verify app title
    expect(find.text('PriceBite'), findsOneWidget);

    // 2. Verify search bar on home page
    expect(find.byType(TextField), findsWidgets);
    expect(find.textContaining('Search restaurant'), findsOneWidget);

    // 3. Verify navigation destinations (3 tabs: Restaurants, Saved, History)
    expect(find.text('Restaurants'), findsOneWidget);
    expect(find.text('Saved'), findsOneWidget);
    expect(find.text('History'), findsOneWidget);

    // 4. Navigate to History tab
    await tester.tap(find.text('History'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('No Saved Dine-Out Comparisons'), findsOneWidget);

    // 5. Navigate back to Restaurants tab
    await tester.tap(find.text('Restaurants'));
    await tester.pump(const Duration(milliseconds: 500));

    // 6. Test theme toggle
    final themeToggleFinder = find.byTooltip('Theme: System (tap for Light)');
    expect(themeToggleFinder, findsOneWidget);
    await tester.tap(themeToggleFinder);
    await tester.pump(const Duration(milliseconds: 500));
  });
}
