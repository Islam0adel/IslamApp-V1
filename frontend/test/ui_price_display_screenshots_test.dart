// test/ui_price_display_screenshots_test.dart
// صور مرجعية لاختيار «الأسعار المعروضة» (اللي بقى في صفحة الصلاحيات،
// كل قسم في تبويبه) في الدارك واللايت على 390 و1440. تُولَّد بـ:
// flutter test --update-goldens test/ui_price_display_screenshots_test.dart
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:islam_app/core/theme.dart';
import 'package:islam_app/services/price_types_service.dart';
import 'package:islam_app/views/widgets/price_display_selector.dart';

Future<void> _fonts() async {
  await (FontLoader('Cairo')
        ..addFont(rootBundle.load('assets/fonts/Cairo-Regular.ttf'))
        ..addFont(rootBundle.load('assets/fonts/Cairo-Bold.ttf')))
      .load();
  await (FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
      .load();
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_fonts);

  const types = [
    PriceTypeInfo(
        id: 1, key: 'selling_price', name: 'سعر البيع', sortOrder: 0, isLocked: true),
    PriceTypeInfo(
        id: 2, key: 'wholesale_price', name: 'سعر الجملة', sortOrder: 1, isLocked: true),
    PriceTypeInfo(
        id: 3, key: 'half_wholesale_price', name: 'نص الجملة', sortOrder: 2),
    PriceTypeInfo(id: 4, key: 'offer_price', name: 'عرض خاص', sortOrder: 3),
    PriceTypeInfo(id: 5, key: 'export_price', name: 'سعر التصدير', sortOrder: 4),
  ];

  for (final dark in [false, true]) {
    for (final size in [const Size(390, 900), const Size(1440, 900)]) {
      final label = '${dark ? 'dark' : 'light'}_${size.width.toInt()}';

      testWidgets('price display selector $label', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(MaterialApp(
          theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
          debugShowCheckedModeBanner: false,
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: PriceDisplaySelector(
                  section: 'sales',
                  selected: const [
                    'selling_price',
                    'wholesale_price',
                    'half_wholesale_price',
                    'offer_price',
                  ],
                  types: types,
                  enabled: true,
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        ));
        await _settle(tester);
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/ui_price_display_$label.png'));
      });
    }
  }
}
